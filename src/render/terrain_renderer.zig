//! ECS-gated terrain chunk renderer.
//!
//! Terrain geometry is fully optional: only entities carrying `render.Terrain3D` are streamed.
//! Each such entity owns a `world.terrain.TerrainStream` focused around the active camera, and
//! keeps a GPU mesh per resident chunk. Streaming jobs and GPU uploads are budgeted per frame;
//! evicted chunks release their GPU buffers immediately so scrolling does not leak buffers.

const std = @import("std");
const World = @import("../ecs/world.zig").World;
const Entity = @import("../ecs/entity.zig").Entity;
const math = @import("math.zig");
const rhi = @import("rhi.zig");
const types = @import("types.zig");
const components = @import("components.zig");
const terrain = @import("../world/terrain.zig");
const scene_runtime = @import("../scene_runtime.zig");
const shading = @import("shading.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const Stats = struct {
    chunks_drawn: u32 = 0,
    chunks_resident: u32 = 0,
    triangles_drawn: u32 = 0,
    pending: u32 = 0,
    mesh_builds: u64 = 0,
    uploads: u64 = 0,
    lod_drawn: [3]u32 = .{ 0, 0, 0 },
    lod_resident: [3]u32 = .{ 0, 0, 0 },
};

const GpuChunk = struct {
    gpu: rhi.GpuMesh,
    lod: u8,
    generation: u32,
    bounds_min: [3]f32,
    bounds_max: [3]f32,
    triangles: u32,
};

const Instance = struct {
    entity: Entity,
    frame: u64 = 0,
    stream: terrain.TerrainStream,
    gpu_chunks: std.AutoHashMapUnmanaged(u64, GpuChunk) = .empty,
    visible: bool = true,
};

fn finiteOr(value: f32, fallback: f32) f32 {
    return if (std.math.isFinite(value)) value else fallback;
}

fn paramsFromComponent(component: components.Terrain3D) terrain.Params {
    const defaults = components.Terrain3D{};
    const segments = std.math.clamp(@as(i64, @intCast(component.segments)), 4, 64);
    const view_radius = std.math.clamp(@as(i64, @intCast(component.view_radius)), 0, 16);
    const lod_full = std.math.clamp(@as(i64, @intCast(component.lod_full)), 0, 16);
    const lod_coarse = @max(lod_full, std.math.clamp(@as(i64, @intCast(component.lod_coarse)), 0, 32));
    const upload_budget = std.math.clamp(@as(i64, @intCast(component.upload_budget)), 1, 8);
    var params = terrain.Params{
        .seed = component.seed,
        .amplitude = std.math.clamp(finiteOr(component.amplitude, defaults.amplitude), 0.0, 128.0),
        .frequency = std.math.clamp(finiteOr(component.frequency, defaults.frequency), 0.0001, 2.0),
        .base_height = std.math.clamp(finiteOr(component.base_height, defaults.base_height), -256.0, 256.0),
        .chunk_size = std.math.clamp(finiteOr(component.chunk_size, defaults.chunk_size), 4.0, 256.0),
        .segments = @intCast(segments),
        .view_radius = @intCast(view_radius),
        .lod_full = @intCast(lod_full),
        .lod_coarse = @intCast(lod_coarse),
        .max_mesh_jobs = 2,
        .max_uploads = @intCast(upload_budget),
    };
    const delta = std.math.clamp(finiteOr(component.edit_delta, 0.0), -64.0, 64.0);
    if (delta != 0.0) {
        params.appendHeightEdit(.{
            .x = std.math.clamp(component.edit_x, -100000, 100000),
            .z = std.math.clamp(component.edit_z, -100000, 100000),
            .delta = delta,
        });
    }
    return params;
}

fn sphereInFrustum(planes: *const [6][4]f32, center: [3]f32, radius: f32) bool {
    for (planes.*) |plane| {
        const distance = plane[0] * center[0] + plane[1] * center[1] + plane[2] * center[2] + plane[3];
        if (distance < -radius) return false;
    }
    return true;
}

pub const TerrainRenderer = struct {
    allocator: Allocator,
    renderer: *rhi.Renderer,
    instances: ArrayList(Instance) = .empty,
    ready_buffer: ArrayList(terrain.ReadyMesh) = .empty,
    scratch_keys: ArrayList(u64) = .empty,
    world: ?*const World = null,
    frame_id: u64 = 0,
    stats: Stats = .{},

    pub fn init(allocator: Allocator, renderer: *rhi.Renderer) TerrainRenderer {
        return .{ .allocator = allocator, .renderer = renderer };
    }

    pub fn deinit(self: *TerrainRenderer) void {
        for (self.instances.items) |*instance| destroyInstance(instance, self.allocator, self.renderer);
        self.instances.deinit(self.allocator);
        for (self.ready_buffer.items) |*ready| ready.mesh.deinit(ready.allocator);
        self.ready_buffer.deinit(self.allocator);
        self.scratch_keys.deinit(self.allocator);
        self.* = undefined;
    }

    fn destroyInstance(instance: *Instance, allocator: Allocator, renderer: *rhi.Renderer) void {
        var iterator = instance.gpu_chunks.valueIterator();
        while (iterator.next()) |chunk| renderer.deleteMesh(chunk.gpu);
        instance.gpu_chunks.deinit(allocator);
        instance.stream.deinit();
        instance.* = undefined;
    }

    fn clearInstances(self: *TerrainRenderer) void {
        for (self.instances.items) |*instance| destroyInstance(instance, self.allocator, self.renderer);
        self.instances.clearRetainingCapacity();
    }

    pub fn busy(self: *const TerrainRenderer) bool {
        for (self.instances.items) |*instance| {
            if (instance.stream.busy()) return true;
        }
        return false;
    }

    /// Update all terrain components and draw their resident chunks. `frustum_planes` are the
    /// six world-space planes from the camera view-projection.
    pub fn render(
        self: *TerrainRenderer,
        world: *const World,
        camera: components.Camera3D,
        view_projection: math.Mat4,
        frustum_planes: *const [6][4]f32,
        lighting: types.Lighting,
    ) void {
        self.stats = .{};
        if (self.world == null or self.world.? != world) {
            self.clearInstances();
            self.world = world;
        }
        self.frame_id +%= 1;
        const frame = self.frame_id;

        var query = world.query(.{ components.Transform3D, components.Terrain3D }, .{}) catch return;
        while (query.next()) |item| {
            const entity = item.entity;
            const transform = item.values[0].*;
            const component = item.values[1].*;
            const visible = if (world.get(entity, scene_runtime.Visibility)) |visibility| visibility.visible else true;

            var instance: *Instance = undefined;
            var found = false;
            for (self.instances.items) |*existing| {
                if (existing.entity.eql(entity)) {
                    instance = existing;
                    found = true;
                    break;
                }
            }
            if (!found) {
                const params = paramsFromComponent(component);
                self.instances.append(self.allocator, .{
                    .entity = entity,
                    .stream = terrain.TerrainStream.initPreferred(self.allocator, params),
                }) catch continue;
                instance = &self.instances.items[self.instances.items.len - 1];
            }
            instance.frame = frame;
            instance.visible = visible;

            const params = paramsFromComponent(component);
            if (!instance.stream.params.eql(params)) instance.stream.setParams(params);

            const scale = if (world.get(entity, components.Scale3D)) |scale_component| scale_component.scale else [3]f32{ 1, 1, 1 };
            const safe_scale = [3]f32{
                if (@abs(scale[0]) > 0.0001) scale[0] else 1.0,
                if (@abs(scale[1]) > 0.0001) scale[1] else 1.0,
                if (@abs(scale[2]) > 0.0001) scale[2] else 1.0,
            };
            const rotation = transform.rotation.normalized();
            const inverse_rotation = math.Quat{ .x = -rotation.x, .y = -rotation.y, .z = -rotation.z, .w = rotation.w };
            const relative_eye = [3]f32{
                camera.eye[0] - transform.position[0],
                camera.eye[1] - transform.position[1],
                camera.eye[2] - transform.position[2],
            };
            const local_eye = inverse_rotation.rotate(relative_eye);
            instance.stream.update(local_eye[0] / safe_scale[0], local_eye[2] / safe_scale[2]);
            _ = instance.stream.processJobs(params.max_mesh_jobs);

            self.ready_buffer.clearRetainingCapacity();
            instance.stream.takeReadyMeshes(params.max_uploads, &self.ready_buffer);
            for (self.ready_buffer.items) |*ready| {
                const live_generation = instance.stream.slotGeneration(ready.coord) orelse {
                    ready.mesh.deinit(ready.allocator);
                    continue;
                };
                if (ready.generation != live_generation) {
                    ready.mesh.deinit(ready.allocator);
                    continue;
                }
                const gpu = self.renderer.createMesh(&ready.mesh.data()) catch {
                    ready.mesh.deinit(ready.allocator);
                    instance.stream.requeue(ready.coord);
                    continue;
                };
                const key = terrain.packCoord(ready.coord);
                const chunk = GpuChunk{
                    .gpu = gpu,
                    .lod = ready.lod,
                    .generation = ready.generation,
                    .bounds_min = ready.mesh.bounds_min,
                    .bounds_max = ready.mesh.bounds_max,
                    .triangles = ready.mesh.triangles,
                };
                if (instance.gpu_chunks.getPtr(key)) |existing| {
                    self.renderer.deleteMesh(existing.gpu);
                    existing.* = chunk;
                } else {
                    instance.gpu_chunks.put(self.allocator, key, chunk) catch {
                        self.renderer.deleteMesh(gpu);
                    };
                }
                self.stats.uploads += 1;
                ready.mesh.deinit(ready.allocator);
            }
            self.ready_buffer.clearRetainingCapacity();

            // Release GPU buffers for chunks evicted by the streaming window.
            self.scratch_keys.clearRetainingCapacity();
            var key_iterator = instance.gpu_chunks.keyIterator();
            while (key_iterator.next()) |key| {
                if (!instance.stream.contains(terrain.unpackCoord(key.*))) {
                    self.scratch_keys.append(self.allocator, key.*) catch break;
                }
            }
            for (self.scratch_keys.items) |key| {
                if (instance.gpu_chunks.fetchRemove(key)) |removed| {
                    self.renderer.deleteMesh(removed.value.gpu);
                }
            }

            self.stats.chunks_resident += @intCast(instance.gpu_chunks.count());
            self.stats.mesh_builds += instance.stream.stats.mesh_builds;
            self.stats.pending += if (instance.stream.busy()) 1 else 0;
            var resident_lods = instance.gpu_chunks.valueIterator();
            while (resident_lods.next()) |chunk| {
                if (chunk.lod < 3) self.stats.lod_resident[chunk.lod] += 1;
            }

            if (!visible) continue;
            const model = transform.modelMatrixWithShear(safe_scale, if (world.get(entity, components.Shear3D)) |shear| shear.* else components.Shear3D{});
            const material = shading.resolveMaterial(world, entity, .{ .tint = types.white, .texture = .{} });
            var chunk_iterator = instance.gpu_chunks.valueIterator();
            while (chunk_iterator.next()) |chunk| {
                const center_local = [3]f32{
                    (chunk.bounds_min[0] + chunk.bounds_max[0]) * 0.5,
                    (chunk.bounds_min[1] + chunk.bounds_max[1]) * 0.5,
                    (chunk.bounds_min[2] + chunk.bounds_max[2]) * 0.5,
                };
                const half = [3]f32{
                    (chunk.bounds_max[0] - chunk.bounds_min[0]) * 0.5,
                    (chunk.bounds_max[1] - chunk.bounds_min[1]) * 0.5,
                    (chunk.bounds_max[2] - chunk.bounds_min[2]) * 0.5,
                };
                const max_scale = @max(@abs(safe_scale[0]), @max(@abs(safe_scale[1]), @abs(safe_scale[2])));
                const radius = @sqrt(half[0] * half[0] + half[1] * half[1] + half[2] * half[2]) * max_scale;
                const center = math.transformPoint(model, center_local);
                if (!sphereInFrustum(frustum_planes, center, radius)) continue;
                self.renderer.drawMesh(chunk.gpu, material, view_projection, model, lighting);
                self.stats.chunks_drawn += 1;
                self.stats.triangles_drawn += chunk.triangles;
                if (chunk.lod < 3) self.stats.lod_drawn[chunk.lod] += 1;
            }
        }

        // Remove instances for terrain components that disappeared.
        var index: usize = 0;
        while (index < self.instances.items.len) {
            if (self.instances.items[index].frame != frame) {
                var removed = self.instances.swapRemove(index);
                destroyInstance(&removed, self.allocator, self.renderer);
            } else {
                index += 1;
            }
        }
    }
};
