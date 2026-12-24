//! ECS-gated SDF solid renderer.
//!
//! Geometry exists only for entities carrying `render.Sdf3D`. Each entity owns a bounded chunk
//! stream focused around the active camera; chunks are meshed with Surface Nets at three LOD
//! bands and uploaded within a per-frame budget. Evicted or emptied chunks release their GPU
//! buffers immediately.

const std = @import("std");
const World = @import("../ecs/world.zig").World;
const Entity = @import("../ecs/entity.zig").Entity;
const math = @import("math.zig");
const rhi = @import("rhi.zig");
const types = @import("types.zig");
const components = @import("components.zig");
const sdf = @import("../world/sdf.zig");
const edits_mod = @import("../edits.zig");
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
    stream: sdf.SdfStream,
    gpu_chunks: std.AutoHashMapUnmanaged(u64, GpuChunk) = .empty,
    visible: bool = true,
};

fn finiteOr(value: f32, fallback: f32) f32 {
    return if (std.math.isFinite(value)) value else fallback;
}

fn primitiveFromFields(shape: u32, size: f32, secondary: f32, center: [3]f32) edits_mod.SdfPrimitive {
    return switch (shape) {
        0 => .{ .sphere = .{ .center = center, .radius = size } },
        2 => .{ .cylinder = .{ .center = center, .radius = size, .half_height = secondary } },
        3 => .{ .capsule = .{
            .a = .{ center[0], center[1] - secondary, center[2] },
            .b = .{ center[0], center[1] + secondary, center[2] },
            .radius = size,
        } },
        4 => .{ .torus = .{ .center = center, .major_radius = size, .minor_radius = secondary } },
        else => .{ .box = .{ .center = center, .half_extents = .{ size, size, size } } },
    };
}

fn paramsFromComponent(component: components.Sdf3D) sdf.Params {
    const defaults = components.Sdf3D{};
    const base_size = std.math.clamp(finiteOr(component.base_size, defaults.base_size), 0.1, 64.0);
    const base_secondary = std.math.clamp(finiteOr(component.base_secondary, defaults.base_secondary), 0.05, 64.0);
    const cell_size = std.math.clamp(finiteOr(component.cell_size, defaults.cell_size), 0.05, 4.0);
    var params = sdf.Params{
        .base = primitiveFromFields(
            component.base_shape,
            base_size,
            base_secondary,
            .{
                std.math.clamp(finiteOr(component.base_x, defaults.base_x), -512, 512),
                std.math.clamp(finiteOr(component.base_y, defaults.base_y), -512, 512),
                std.math.clamp(finiteOr(component.base_z, defaults.base_z), -512, 512),
            },
        ),
        .op_count = 0,
        .cell_size = cell_size,
        .chunk_cells = @intCast(std.math.clamp(component.chunk_cells, 4, 32)),
        .view_radius = @intCast(std.math.clamp(component.view_radius, 0, 8)),
        .lod_full = @intCast(std.math.clamp(component.lod_full, 0, 8)),
        .lod_coarse = 0,
        .sharp_edges = component.sharp_edges != 0,
        .max_mesh_jobs = 1,
        .max_uploads = @intCast(std.math.clamp(component.upload_budget, 1, 8)),
    };
    const coarse_lod: i32 = @intCast(std.math.clamp(component.lod_coarse, 0, 16));
    params.lod_coarse = @max(params.lod_full, coarse_lod);
    if (component.operand_shape <= 4) {
        const operand_size = std.math.clamp(finiteOr(component.operand_size, defaults.operand_size), 0.05, 64.0);
        const operand_secondary = std.math.clamp(finiteOr(component.operand_secondary, defaults.operand_secondary), 0.05, 64.0);
        const primitive = primitiveFromFields(
            component.operand_shape,
            operand_size,
            operand_secondary,
            .{
                std.math.clamp(finiteOr(component.operand_x, defaults.operand_x), -512, 512),
                std.math.clamp(finiteOr(component.operand_y, defaults.operand_y), -512, 512),
                std.math.clamp(finiteOr(component.operand_z, defaults.operand_z), -512, 512),
            },
        );
        const operation: edits_mod.SdfOperation = switch (component.operand_op) {
            0 => .union_,
            2 => .intersect,
            else => .subtract,
        };
        params.appendOp(.{ .operation = operation, .primitive = primitive });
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

pub const SdfRenderer = struct {
    allocator: Allocator,
    renderer: *rhi.Renderer,
    instances: ArrayList(Instance) = .empty,
    ready_buffer: ArrayList(sdf.ReadyMesh) = .empty,
    scratch_keys: ArrayList(u64) = .empty,
    world: ?*const World = null,
    frame_id: u64 = 0,
    stats: Stats = .{},

    pub fn init(allocator: Allocator, renderer: *rhi.Renderer) SdfRenderer {
        return .{ .allocator = allocator, .renderer = renderer };
    }

    pub fn deinit(self: *SdfRenderer) void {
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

    fn clearInstances(self: *SdfRenderer) void {
        for (self.instances.items) |*instance| destroyInstance(instance, self.allocator, self.renderer);
        self.instances.clearRetainingCapacity();
    }

    pub fn busy(self: *const SdfRenderer) bool {
        for (self.instances.items) |*instance| {
            if (instance.stream.busy()) return true;
        }
        return false;
    }

    pub fn render(
        self: *SdfRenderer,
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

        var query = world.query(.{ components.Transform3D, components.Sdf3D }, .{}) catch return;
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
            const params = paramsFromComponent(component);
            if (!found) {
                self.instances.append(self.allocator, .{
                    .entity = entity,
                    .stream = sdf.SdfStream.initPreferred(self.allocator, params),
                }) catch continue;
                instance = &self.instances.items[self.instances.items.len - 1];
            }
            instance.frame = frame;
            instance.visible = visible;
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
            instance.stream.update(
                local_eye[0] / safe_scale[0],
                local_eye[1] / safe_scale[1],
                local_eye[2] / safe_scale[2],
            );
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
                const key = sdf.packCoord(ready.coord);
                if (ready.mesh.triangles == 0 or ready.mesh.vertices.len == 0 or ready.mesh.indices.len == 0) {
                    if (instance.gpu_chunks.fetchRemove(key)) |removed| self.renderer.deleteMesh(removed.value.gpu);
                    ready.mesh.deinit(ready.allocator);
                    continue;
                }
                const gpu = self.renderer.createMesh(&ready.mesh.data()) catch {
                    ready.mesh.deinit(ready.allocator);
                    instance.stream.requeue(ready.coord);
                    continue;
                };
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

            self.scratch_keys.clearRetainingCapacity();
            var key_iterator = instance.gpu_chunks.keyIterator();
            while (key_iterator.next()) |key| {
                if (!instance.stream.contains(sdf.unpackCoord(key.*))) {
                    self.scratch_keys.append(self.allocator, key.*) catch break;
                }
            }
            for (self.scratch_keys.items) |key| {
                if (instance.gpu_chunks.fetchRemove(key)) |removed| self.renderer.deleteMesh(removed.value.gpu);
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
