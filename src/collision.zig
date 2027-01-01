//! Deterministic collision queries and a simple axis-aligned character controller.
//!
//! This is intentionally a query layer, not a rigid-body physics engine. Collider components
//! use conservative world-space AABBs derived from transforms and scale; rays and overlap
//! queries also evaluate voxel/SDF/terrain data directly, plus mesh bounds (and optional
//! triangle-precise mesh ray hits) supplied by the caller. Character movement resolves X/Z
//! then Y independently for wall sliding and grounded checks.

const std = @import("std");
const world_mod = @import("ecs/world.zig");
const Entity = @import("ecs/entity.zig").Entity;
const render_components = @import("render/components.zig");
const math = @import("render/math.zig");
const terrain_mod = @import("world/terrain.zig");
const sdf_mod = @import("world/sdf.zig");
const voxel_mod = @import("world/voxel.zig");
const edits_mod = @import("edits.zig");

const World = world_mod.World;
const Vec3 = [3]f32;

pub const BoxCollider3D = struct {
    half_extents: [3]f32 = .{ 0.5, 0.5, 0.5 },
    center: [3]f32 = .{ 0, 0, 0 },
    layer_mask: u32 = 1,
    enabled: u32 = 1,
};

pub const SphereCollider3D = struct {
    radius: f32 = 0.5,
    center: [3]f32 = .{ 0, 0, 0 },
    layer_mask: u32 = 1,
    enabled: u32 = 1,
};

pub const BoxCollider2D = struct {
    half_extents: [2]f32 = .{ 0.5, 0.5 },
    center: [2]f32 = .{ 0, 0 },
    layer_mask: u32 = 1,
    enabled: u32 = 1,
    /// Non-zero platforms only block downward movement from above (jump-through).
    one_way: u32 = 0,
};

pub const CharacterController3D = struct {
    half_extents: [3]f32 = .{ 0.4, 0.9, 0.4 },
    grounded: u32 = 0,
    collision_mask: u32 = 0xffffffff,
    enabled: u32 = 1,
    /// First-person camera eye height above the character's centre, in world units. The
    /// shared controller falls back to its default when no controller component is present.
    eye_offset: f32 = 0.75,
};

pub const Aabb = struct {
    min: Vec3,
    max: Vec3,

    pub fn center(self: Aabb) Vec3 {
        return .{ (self.min[0] + self.max[0]) * 0.5, (self.min[1] + self.max[1]) * 0.5, (self.min[2] + self.max[2]) * 0.5 };
    }

    pub fn size(self: Aabb) Vec3 {
        return .{ self.max[0] - self.min[0], self.max[1] - self.min[1], self.max[2] - self.min[2] };
    }
};

pub const Ray = struct {
    origin: Vec3,
    direction: Vec3,
};

pub const RayHitData = struct {
    distance: f32,
    point: Vec3,
    normal: Vec3,
};

pub const HitKind = enum(u8) {
    box = 1,
    sphere = 2,
    terrain = 3,
    sdf = 4,
    voxel = 5,
    mesh = 6,
};

pub const RayHit = struct {
    entity: ?Entity,
    distance: f32,
    point: Vec3,
    normal: Vec3,
    kind: HitKind,
};

pub const RayHit2D = struct {
    entity: Entity,
    distance: f32,
    point: [2]f32,
    normal: [2]f32,
};

pub const MeshBoundsFn = *const fn (context: ?*anyopaque, handle: u32) ?Aabb;
/// Fine-phase mesh pick callback. Receives a ray in mesh-local space and returns a local hit
/// (distance is the ray parameter; `point`/`normal` are in local space).
pub const MeshRayFn = *const fn (context: ?*anyopaque, handle: u32, origin: Vec3, direction: Vec3, max_distance: f32) ?RayHitData;

pub const QueryOptions = struct {
    include_colliders: bool = true,
    include_terrain: bool = true,
    include_sdf: bool = true,
    include_voxel: bool = true,
    include_meshes: bool = true,
    mesh_bounds: ?MeshBoundsFn = null,
    /// When provided, mesh raycasts use an AABB broad phase followed by this triangle-precise
    /// fine phase. Without it, mesh hits remain bounded by the local AABB.
    mesh_ray: ?MeshRayFn = null,
    mesh_context: ?*anyopaque = null,
};

pub const CharacterMoveOptions = struct {
    layer_mask: u32 = 0xffffffff,
    include_terrain: bool = true,
    mesh_bounds: ?MeshBoundsFn = null,
    mesh_context: ?*anyopaque = null,
};

pub const CharacterMoveResult = struct {
    position: Vec3,
    grounded: bool = false,
    collided: bool = false,
    hit_entity: ?Entity = null,
    hits: u32 = 0,
};

fn finiteOr(value: f32, fallback: f32) f32 {
    return if (std.math.isFinite(value)) value else fallback;
}

fn safeScale(value: f32) f32 {
    return if (@abs(value) > 0.0001 and std.math.isFinite(value)) value else 1.0;
}

fn entityScale3D(world: *const World, entity: Entity) Vec3 {
    if (world.get(entity, render_components.Scale3D)) |scale| {
        return .{ safeScale(scale.scale[0]), safeScale(scale.scale[1]), safeScale(scale.scale[2]) };
    }
    return .{ 1, 1, 1 };
}

fn transformForEntity(world: *const World, entity: Entity) render_components.Transform3D {
    if (world.get(entity, render_components.Transform3D)) |transform| return transform.*;
    return .{};
}

fn transformForEntity2D(world: *const World, entity: Entity) render_components.Transform2D {
    if (world.get(entity, render_components.Transform2D)) |transform| return transform.*;
    return .{};
}

fn transformLocalPoint(transform: render_components.Transform3D, scale: Vec3, point: Vec3) Vec3 {
    const scaled = Vec3{ point[0] * scale[0], point[1] * scale[1], point[2] * scale[2] };
    const rotated = transform.rotation.normalized().rotate(scaled);
    return .{ rotated[0] + transform.position[0], rotated[1] + transform.position[1], rotated[2] + transform.position[2] };
}

fn inverseTransformPoint(transform: render_components.Transform3D, scale: Vec3, point: Vec3) Vec3 {
    const relative = Vec3{ point[0] - transform.position[0], point[1] - transform.position[1], point[2] - transform.position[2] };
    const rotation = transform.rotation.normalized();
    const inverse_rotation = math.Quat{ .x = -rotation.x, .y = -rotation.y, .z = -rotation.z, .w = rotation.w };
    const local = inverse_rotation.rotate(relative);
    return .{ local[0] / scale[0], local[1] / scale[1], local[2] / scale[2] };
}

fn inverseTransformDir(transform: render_components.Transform3D, scale: Vec3, direction: Vec3) Vec3 {
    const rotation = transform.rotation.normalized();
    const inverse_rotation = math.Quat{ .x = -rotation.x, .y = -rotation.y, .z = -rotation.z, .w = rotation.w };
    const local = inverse_rotation.rotate(direction);
    return .{ local[0] / scale[0], local[1] / scale[1], local[2] / scale[2] };
}

fn transformLocalNormal(transform: render_components.Transform3D, scale: Vec3, normal: Vec3) Vec3 {
    const adjusted = Vec3{ normal[0] / scale[0], normal[1] / scale[1], normal[2] / scale[2] };
    const rotated = transform.rotation.normalized().rotate(adjusted);
    const length = @sqrt(rotated[0] * rotated[0] + rotated[1] * rotated[1] + rotated[2] * rotated[2]);
    if (!(length > 0.000001) or !std.math.isFinite(length)) return .{ 0, 1, 0 };
    return .{ rotated[0] / length, rotated[1] / length, rotated[2] / length };
}

fn transformLocalAabb(transform: render_components.Transform3D, scale: Vec3, min: Vec3, max: Vec3) Aabb {
    var result = Aabb{
        .min = .{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) },
        .max = .{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) },
    };
    for (0..2) |ix| {
        for (0..2) |iy| {
            for (0..2) |iz| {
                const local = Vec3{
                    if (ix == 0) min[0] else max[0],
                    if (iy == 0) min[1] else max[1],
                    if (iz == 0) min[2] else max[2],
                };
                const world = transformLocalPoint(transform, scale, local);
                for (0..3) |axis| {
                    result.min[axis] = @min(result.min[axis], world[axis]);
                    result.max[axis] = @max(result.max[axis], world[axis]);
                }
            }
        }
    }
    return result;
}

pub fn boxColliderAabb(world: *const World, entity: Entity, collider: BoxCollider3D) Aabb {
    const transform = transformForEntity(world, entity);
    const scale = entityScale3D(world, entity);
    const min = Vec3{ collider.center[0] - collider.half_extents[0], collider.center[1] - collider.half_extents[1], collider.center[2] - collider.half_extents[2] };
    const max = Vec3{ collider.center[0] + collider.half_extents[0], collider.center[1] + collider.half_extents[1], collider.center[2] + collider.half_extents[2] };
    return transformLocalAabb(transform, scale, min, max);
}

pub fn sphereColliderWorld(world: *const World, entity: Entity, collider: SphereCollider3D) struct { center: Vec3, radius: f32 } {
    const transform = transformForEntity(world, entity);
    const scale = entityScale3D(world, entity);
    const max_scale = @max(@abs(scale[0]), @max(@abs(scale[1]), @abs(scale[2])));
    return .{
        .center = transformLocalPoint(transform, scale, collider.center),
        .radius = @max(collider.radius, 0) * max_scale,
    };
}

pub fn rayAabb(origin: Vec3, direction_in: Vec3, box: Aabb, max_distance: f32) ?RayHitData {
    const direction_len = @sqrt(direction_in[0] * direction_in[0] + direction_in[1] * direction_in[1] + direction_in[2] * direction_in[2]);
    if (!(direction_len > 0.000001) or !std.math.isFinite(direction_len)) return null;
    const dir = Vec3{ direction_in[0] / direction_len, direction_in[1] / direction_len, direction_in[2] / direction_len };
    var t_min: f32 = 0;
    var t_max: f32 = max_distance;
    var normal: Vec3 = .{ 0, 0, 0 };
    for (0..3) |axis| {
        if (@abs(dir[axis]) < 0.000001) {
            if (origin[axis] < box.min[axis] or origin[axis] > box.max[axis]) return null;
            continue;
        }
        const inv = 1.0 / dir[axis];
        var t0 = (box.min[axis] - origin[axis]) * inv;
        var t1 = (box.max[axis] - origin[axis]) * inv;
        var axis_normal: f32 = -1;
        if (t0 > t1) {
            std.mem.swap(f32, &t0, &t1);
            axis_normal = 1;
        }
        if (t0 > t_min) {
            t_min = t0;
            normal = .{ 0, 0, 0 };
            normal[axis] = axis_normal;
        }
        t_max = @min(t_max, t1);
        if (t_min > t_max) return null;
    }
    if (t_min > max_distance) return null;
    if (t_min <= 0 and (origin[0] < box.min[0] or origin[0] > box.max[0] or origin[1] < box.min[1] or origin[1] > box.max[1] or origin[2] < box.min[2] or origin[2] > box.max[2])) return null;
    return .{
        .distance = t_min,
        .point = .{ origin[0] + dir[0] * t_min, origin[1] + dir[1] * t_min, origin[2] + dir[2] * t_min },
        .normal = normal,
    };
}

pub fn raySphere(origin: Vec3, direction_in: Vec3, center: Vec3, radius: f32, max_distance: f32) ?RayHitData {
    const direction_len = @sqrt(direction_in[0] * direction_in[0] + direction_in[1] * direction_in[1] + direction_in[2] * direction_in[2]);
    if (!(direction_len > 0.000001) or !std.math.isFinite(direction_len) or !(radius > 0)) return null;
    const dir = Vec3{ direction_in[0] / direction_len, direction_in[1] / direction_len, direction_in[2] / direction_len };
    const oc = Vec3{ origin[0] - center[0], origin[1] - center[1], origin[2] - center[2] };
    const b = oc[0] * dir[0] + oc[1] * dir[1] + oc[2] * dir[2];
    const c = oc[0] * oc[0] + oc[1] * oc[1] + oc[2] * oc[2] - radius * radius;
    const discriminant = b * b - c;
    if (discriminant < 0) return null;
    const sqrt_d = @sqrt(discriminant);
    var t = -b - sqrt_d;
    if (t < 0) t = -b + sqrt_d;
    if (t < 0 or t > max_distance) return null;
    const point = Vec3{ origin[0] + dir[0] * t, origin[1] + dir[1] * t, origin[2] + dir[2] * t };
    const normal = Vec3{ (point[0] - center[0]) / radius, (point[1] - center[1]) / radius, (point[2] - center[2]) / radius };
    return .{ .distance = t, .point = point, .normal = normal };
}

pub fn aabbOverlap(a: Aabb, b: Aabb) bool {
    for (0..3) |axis| {
        if (a.max[axis] < b.min[axis] or a.min[axis] > b.max[axis]) return false;
    }
    return true;
}

pub fn aabbSphereOverlap(box: Aabb, center: Vec3, radius: f32) bool {
    var distance_squared: f32 = 0;
    for (0..3) |axis| {
        const closest = std.math.clamp(center[axis], box.min[axis], box.max[axis]);
        const delta = center[axis] - closest;
        distance_squared += delta * delta;
    }
    return distance_squared <= radius * radius;
}

pub fn sphereOverlap(a: Vec3, radius_a: f32, b: Vec3, radius_b: f32) bool {
    const dx = a[0] - b[0];
    const dy = a[1] - b[1];
    const dz = a[2] - b[2];
    const sum = radius_a + radius_b;
    return dx * dx + dy * dy + dz * dz <= sum * sum;
}

fn terrainParamsFromComponent(component: render_components.Terrain3D) terrain_mod.Params {
    const defaults = render_components.Terrain3D{};
    var params = terrain_mod.Params{
        .seed = component.seed,
        .amplitude = std.math.clamp(finiteOr(component.amplitude, defaults.amplitude), 0.0, 128.0),
        .frequency = std.math.clamp(finiteOr(component.frequency, defaults.frequency), 0.0001, 2.0),
        .base_height = std.math.clamp(finiteOr(component.base_height, defaults.base_height), -256.0, 256.0),
        .chunk_size = std.math.clamp(finiteOr(component.chunk_size, defaults.chunk_size), 4.0, 256.0),
        .segments = @intCast(std.math.clamp(@as(i64, @intCast(component.segments)), 4, 64)),
        .view_radius = @intCast(std.math.clamp(@as(i64, @intCast(component.view_radius)), 0, 16)),
        .lod_full = @intCast(std.math.clamp(@as(i64, @intCast(component.lod_full)), 0, 16)),
        .lod_coarse = @intCast(@max(@as(i64, @intCast(component.lod_full)), @as(i64, @intCast(component.lod_coarse)))),
        .max_mesh_jobs = 1,
        .max_uploads = 1,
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

fn sdfPrimitiveFromFields(shape: u32, size: f32, secondary: f32, center: Vec3) edits_mod.SdfPrimitive {
    return switch (shape) {
        0 => .{ .sphere = .{ .center = center, .radius = size } },
        2 => .{ .cylinder = .{ .center = center, .radius = size, .half_height = @max(secondary, size * 0.5) } },
        3 => .{ .capsule = .{
            .a = .{ center[0], center[1] - secondary, center[2] },
            .b = .{ center[0], center[1] + secondary, center[2] },
            .radius = size,
        } },
        4 => .{ .torus = .{ .center = center, .major_radius = size, .minor_radius = secondary } },
        else => .{ .box = .{ .center = center, .half_extents = .{ size, size, size } } },
    };
}

fn sdfParamsFromComponent(component: render_components.Sdf3D) sdf_mod.Params {
    const defaults = render_components.Sdf3D{};
    const base_size = std.math.clamp(finiteOr(component.base_size, defaults.base_size), 0.1, 64.0);
    const base_secondary = std.math.clamp(finiteOr(component.base_secondary, defaults.base_secondary), 0.05, 64.0);
    var params = sdf_mod.Params{
        .base = sdfPrimitiveFromFields(component.base_shape, base_size, base_secondary, .{
            std.math.clamp(finiteOr(component.base_x, defaults.base_x), -512, 512),
            std.math.clamp(finiteOr(component.base_y, defaults.base_y), -512, 512),
            std.math.clamp(finiteOr(component.base_z, defaults.base_z), -512, 512),
        }),
        .op_count = 0,
        .cell_size = std.math.clamp(finiteOr(component.cell_size, defaults.cell_size), 0.05, 4.0),
        .chunk_cells = @intCast(std.math.clamp(component.chunk_cells, 4, 32)),
        .view_radius = 1,
        .lod_full = 0,
        .lod_coarse = 0,
        .sharp_edges = component.sharp_edges != 0,
        .max_mesh_jobs = 1,
        .max_uploads = 1,
    };
    if (component.operand_shape <= 4) {
        const operand_size = std.math.clamp(finiteOr(component.operand_size, defaults.operand_size), 0.05, 64.0);
        const operand_secondary = std.math.clamp(finiteOr(component.operand_secondary, defaults.operand_secondary), 0.05, 64.0);
        const primitive = sdfPrimitiveFromFields(component.operand_shape, operand_size, operand_secondary, .{
            std.math.clamp(finiteOr(component.operand_x, defaults.operand_x), -512, 512),
            std.math.clamp(finiteOr(component.operand_y, defaults.operand_y), -512, 512),
            std.math.clamp(finiteOr(component.operand_z, defaults.operand_z), -512, 512),
        });
        const operation: edits_mod.SdfOperation = switch (component.operand_op) {
            0 => .union_,
            2 => .intersect,
            else => .subtract,
        };
        params.appendOp(.{ .operation = operation, .primitive = primitive });
    }
    return params;
}

fn voxelParamsFromComponent(component: render_components.Voxel3D) voxel_mod.Params {
    const defaults = render_components.Voxel3D{};
    return .{
        .shape = if (component.shape == 0) 0 else 1,
        .size = std.math.clamp(finiteOr(component.size, defaults.size), 0.1, 64.0),
        .center = .{
            std.math.clamp(finiteOr(component.center_x, defaults.center_x), -512, 512),
            std.math.clamp(finiteOr(component.center_y, defaults.center_y), -512, 512),
            std.math.clamp(finiteOr(component.center_z, defaults.center_z), -512, 512),
        },
        .voxel_size = std.math.clamp(finiteOr(component.voxel_size, defaults.voxel_size), 0.05, 4.0),
        .chunk_voxels = @intCast(std.math.clamp(component.chunk_voxels, 4, 32)),
        .view_radius = 1,
        .lod_full = 0,
        .lod_coarse = 0,
        .greedy = component.greedy != 0,
        .max_mesh_jobs = 1,
        .max_uploads = 1,
    };
}

fn terrainWorldHeight(transform: render_components.Transform3D, scale: Vec3, component: render_components.Terrain3D, x: f32, z: f32) f32 {
    const field = terrain_mod.Field.init(terrainParamsFromComponent(component));
    // Transform world XZ into terrain-local space, then scale the sampled height back.
    const local_xz = inverseXz(transform, scale, x, z);
    return field.heightAt(local_xz[0], local_xz[1]) * scale[1] + transform.position[1];
}

fn inverseXz(transform: render_components.Transform3D, scale: Vec3, x: f32, z: f32) [2]f32 {
    const local = inverseTransformPoint(transform, scale, .{ x, transform.position[1], z });
    return .{ local[0], local[2] };
}

fn terrainHeightAtWorld(world: *const World, x: f32, z: f32, mesh_mask: u32) ?f32 {
    _ = mesh_mask;
    var best: ?f32 = null;
    var query = world.query(.{ render_components.Transform3D, render_components.Terrain3D }, .{}) catch return null;
    while (query.next()) |item| {
        const scale = entityScale3D(world, item.entity);
        const height = terrainWorldHeight(item.values[0].*, scale, item.values[1].*, x, z);
        best = if (best) |current| @max(current, height) else height;
    }
    return best;
}

fn terrainRaycast(transform: render_components.Transform3D, scale: Vec3, component: render_components.Terrain3D, origin: Vec3, direction: Vec3, max_distance: f32) ?RayHitData {
    const field = terrain_mod.Field.init(terrainParamsFromComponent(component));
    const local_origin = inverseTransformPoint(transform, scale, origin);
    const local_dir = inverseTransformDir(transform, scale, direction);
    var previous_t: f32 = 0;
    const initial_f = local_origin[1] - field.heightAt(local_origin[0], local_origin[2]);
    if (initial_f <= 0) return null;
    const steps: usize = 256;
    const dt = @max(max_distance / @as(f32, @floatFromInt(steps)), 0.02);
    var t = dt;
    var iteration: usize = 0;
    while (iteration < steps and t <= max_distance) : (iteration += 1) {
        const lx = local_origin[0] + local_dir[0] * t;
        const ly = local_origin[1] + local_dir[1] * t;
        const lz = local_origin[2] + local_dir[2] * t;
        const f = ly - field.heightAt(lx, lz);
        if (f <= 0) {
            var low = previous_t;
            var high = t;
            var got = high;
            for (0..14) |_| {
                const mid = (low + high) * 0.5;
                const mx = local_origin[0] + local_dir[0] * mid;
                const my = local_origin[1] + local_dir[1] * mid;
                const mz = local_origin[2] + local_dir[2] * mid;
                if (my - field.heightAt(mx, mz) <= 0) {
                    high = mid;
                    got = mid;
                } else {
                    low = mid;
                }
            }
            const hit_local = Vec3{ local_origin[0] + local_dir[0] * got, local_origin[1] + local_dir[1] * got, local_origin[2] + local_dir[2] * got };
            const local_normal = field.normalAt(hit_local[0], hit_local[2]);
            var world_normal = transform.rotation.normalized().rotate(.{
                local_normal[0] / scale[0],
                local_normal[1] / scale[1],
                local_normal[2] / scale[2],
            });
            const length = @sqrt(world_normal[0] * world_normal[0] + world_normal[1] * world_normal[1] + world_normal[2] * world_normal[2]);
            if (length > 0.0001) {
                world_normal = .{ world_normal[0] / length, world_normal[1] / length, world_normal[2] / length };
            }
            return .{
                .distance = got,
                .point = .{ origin[0] + direction[0] / directionLength(direction) * got, origin[1] + direction[1] / directionLength(direction) * got, origin[2] + direction[2] / directionLength(direction) * got },
                .normal = world_normal,
            };
        }
        previous_t = t;
        t += dt;
    }
    return null;
}

fn directionLength(direction: Vec3) f32 {
    return @sqrt(direction[0] * direction[0] + direction[1] * direction[1] + direction[2] * direction[2]);
}

fn normalize(direction: Vec3) Vec3 {
    const length = directionLength(direction);
    if (!(length > 0.000001) or !std.math.isFinite(length)) return .{ 0, 0, 0 };
    return .{ direction[0] / length, direction[1] / length, direction[2] / length };
}

fn sdfRaycast(transform: render_components.Transform3D, scale: Vec3, component: render_components.Sdf3D, origin: Vec3, direction: Vec3, max_distance: f32) ?RayHitData {
    const field = sdf_mod.Field.init(sdfParamsFromComponent(component));
    const local_origin = inverseTransformPoint(transform, scale, origin);
    const local_dir = inverseTransformDir(transform, scale, direction);
    const min_scale = @min(@abs(scale[0]), @min(@abs(scale[1]), @abs(scale[2])));
    const bounds_world = transformLocalAabb(transform, scale, .{ field.bounds_min[0], field.bounds_min[1], field.bounds_min[2] }, .{ field.bounds_max[0], field.bounds_max[1], field.bounds_max[2] });
    const bounds_hit = rayAabb(origin, direction, bounds_world, max_distance) orelse return null;
    var t = @max(bounds_hit.distance, 0.0);
    var iteration: usize = 0;
    while (iteration < 128 and t <= max_distance) : (iteration += 1) {
        const local = Vec3{ local_origin[0] + local_dir[0] * t, local_origin[1] + local_dir[1] * t, local_origin[2] + local_dir[2] * t };
        const distance = field.distanceAt(local);
        if (distance < 0.001) {
            const local_normal = field.normalAt(local);
            const world_normal = normalize(transform.rotation.normalized().rotate(.{
                local_normal[0] / scale[0],
                local_normal[1] / scale[1],
                local_normal[2] / scale[2],
            }));
            return .{
                .distance = t,
                .point = .{ origin[0] + direction[0] * t, origin[1] + direction[1] * t, origin[2] + direction[2] * t },
                .normal = world_normal,
            };
        }
        t += @max(distance * min_scale, 0.001);
    }
    return null;
}

fn voxelRaycast(transform: render_components.Transform3D, scale: Vec3, component: render_components.Voxel3D, origin: Vec3, direction: Vec3, max_distance: f32) ?RayHitData {
    const field = voxel_mod.Field.init(voxelParamsFromComponent(component));
    const bounds_world = transformLocalAabb(transform, scale, .{ field.bounds_min[0], field.bounds_min[1], field.bounds_min[2] }, .{ field.bounds_max[0], field.bounds_max[1], field.bounds_max[2] });
    const bounds_hit = rayAabb(origin, direction, bounds_world, max_distance) orelse return null;
    const local_origin = inverseTransformPoint(transform, scale, origin);
    const local_dir = inverseTransformDir(transform, scale, direction);
    const step = @max(field.params.voxel_size * 0.25, 0.02);
    var t = @max(bounds_hit.distance, 0.0);
    var iteration: usize = 0;
    while (iteration < 512 and t <= max_distance) : (iteration += 1) {
        const local = Vec3{ local_origin[0] + local_dir[0] * t, local_origin[1] + local_dir[1] * t, local_origin[2] + local_dir[2] * t };
        if (local[0] < field.bounds_min[0] or local[0] > field.bounds_max[0] or
            local[1] < field.bounds_min[1] or local[1] > field.bounds_max[1] or
            local[2] < field.bounds_min[2] or local[2] > field.bounds_max[2]) break;
        if (field.sampleAt(local).solid) {
            const probe = step * 0.75;
            const dirs = [_][3]f32{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } };
            var local_normal: Vec3 = .{ 0, 0, 0 };
            for (dirs) |axis| {
                const sample = Vec3{ local[0] + axis[0] * probe, local[1] + axis[1] * probe, local[2] + axis[2] * probe };
                if (!field.sampleAt(sample).solid) {
                    local_normal = axis;
                    break;
                }
            }
            var world_normal = normalize(transform.rotation.normalized().rotate(.{
                local_normal[0] / scale[0],
                local_normal[1] / scale[1],
                local_normal[2] / scale[2],
            }));
            if (world_normal[0] == 0 and world_normal[1] == 0 and world_normal[2] == 0) {
                world_normal = normalize(.{ -direction[0], -direction[1], -direction[2] });
            }
            return .{
                .distance = t,
                .point = .{ origin[0] + direction[0] * t, origin[1] + direction[1] * t, origin[2] + direction[2] * t },
                .normal = world_normal,
            };
        }
        t += step;
    }
    return null;
}

fn considerHit(best: *?RayHit, candidate: RayHit) void {
    if (candidate.distance < 0) return;
    if (best.*) |current| {
        if (candidate.distance >= current.distance) return;
    }
    best.* = candidate;
}

pub fn raycast3D(world: *const World, origin: Vec3, direction_in: Vec3, max_distance: f32, layer_mask: u32, options: QueryOptions) ?RayHit {
    const direction = normalize(direction_in);
    if (direction[0] == 0 and direction[1] == 0 and direction[2] == 0) return null;
    const max_dist = @max(max_distance, 0);
    var best: ?RayHit = null;

    if (options.include_colliders) {
        var boxes = world.query(.{BoxCollider3D}, .{}) catch null;
        if (boxes) |*query| {
            while (query.next()) |item| {
                const collider = item.values[0].*;
                if (collider.enabled == 0 or (collider.layer_mask & layer_mask) == 0) continue;
                const box = boxColliderAabb(world, item.entity, collider);
                if (rayAabb(origin, direction, box, max_dist)) |hit| {
                    considerHit(&best, .{ .entity = item.entity, .distance = hit.distance, .point = hit.point, .normal = hit.normal, .kind = .box });
                }
            }
        }
        var spheres = world.query(.{SphereCollider3D}, .{}) catch null;
        if (spheres) |*query| {
            while (query.next()) |item| {
                const collider = item.values[0].*;
                if (collider.enabled == 0 or (collider.layer_mask & layer_mask) == 0) continue;
                const sphere = sphereColliderWorld(world, item.entity, collider);
                if (raySphere(origin, direction, sphere.center, sphere.radius, max_dist)) |hit| {
                    considerHit(&best, .{ .entity = item.entity, .distance = hit.distance, .point = hit.point, .normal = hit.normal, .kind = .sphere });
                }
            }
        }
    }

    if (options.include_terrain) {
        var query = world.query(.{ render_components.Transform3D, render_components.Terrain3D }, .{}) catch null;
        if (query) |*terrain_query| {
            while (terrain_query.next()) |item| {
                const transform = item.values[0].*;
                const scale = entityScale3D(world, item.entity);
                if (terrainRaycast(transform, scale, item.values[1].*, origin, direction, max_dist)) |hit| {
                    considerHit(&best, .{ .entity = item.entity, .distance = hit.distance, .point = hit.point, .normal = hit.normal, .kind = .terrain });
                }
            }
        }
    }

    if (options.include_sdf) {
        var query = world.query(.{ render_components.Transform3D, render_components.Sdf3D }, .{}) catch null;
        if (query) |*sdf_query| {
            while (sdf_query.next()) |item| {
                const transform = item.values[0].*;
                const scale = entityScale3D(world, item.entity);
                if (sdfRaycast(transform, scale, item.values[1].*, origin, direction, max_dist)) |hit| {
                    considerHit(&best, .{ .entity = item.entity, .distance = hit.distance, .point = hit.point, .normal = hit.normal, .kind = .sdf });
                }
            }
        }
    }

    if (options.include_voxel) {
        var query = world.query(.{ render_components.Transform3D, render_components.Voxel3D }, .{}) catch null;
        if (query) |*voxel_query| {
            while (voxel_query.next()) |item| {
                const transform = item.values[0].*;
                const scale = entityScale3D(world, item.entity);
                if (voxelRaycast(transform, scale, item.values[1].*, origin, direction, max_dist)) |hit| {
                    considerHit(&best, .{ .entity = item.entity, .distance = hit.distance, .point = hit.point, .normal = hit.normal, .kind = .voxel });
                }
            }
        }
    }

    if (options.include_meshes) {
        if (options.mesh_bounds) |mesh_bounds| {
            var query = world.query(.{render_components.MeshInstance3D}, .{}) catch null;
            if (query) |*mesh_query| {
                while (mesh_query.next()) |item| {
                    const instance = item.values[0].*;
                    if ((instance.layer_mask & layer_mask) == 0) continue;
                    const local = mesh_bounds(options.mesh_context, instance.mesh) orelse continue;
                    const transform = transformForEntity(world, item.entity);
                    const scale = entityScale3D(world, item.entity);
                    const world_box = transformLocalAabb(transform, scale, local.min, local.max);
                    const broad = rayAabb(origin, direction, world_box, max_dist) orelse continue;
                    if (options.mesh_ray) |mesh_ray| {
                        const local_origin = inverseTransformPoint(transform, scale, origin);
                        const local_direction = inverseTransformDir(transform, scale, direction);
                        const local_hit = mesh_ray(options.mesh_context, instance.mesh, local_origin, local_direction, max_dist) orelse continue;
                        const distance = local_hit.distance;
                        if (!(distance >= 0) or distance > max_dist) continue;
                        const world_point = Vec3{
                            origin[0] + direction[0] * distance,
                            origin[1] + direction[1] * distance,
                            origin[2] + direction[2] * distance,
                        };
                        considerHit(&best, .{
                            .entity = item.entity,
                            .distance = distance,
                            .point = world_point,
                            .normal = transformLocalNormal(transform, scale, local_hit.normal),
                            .kind = .mesh,
                        });
                    } else {
                        considerHit(&best, .{ .entity = item.entity, .distance = broad.distance, .point = broad.point, .normal = broad.normal, .kind = .mesh });
                    }
                }
            }
        }
    }
    return best;
}

pub fn raycast2D(world: *const World, origin: [2]f32, direction_in: [2]f32, max_distance: f32, layer_mask: u32) ?RayHit2D {
    const length = @sqrt(direction_in[0] * direction_in[0] + direction_in[1] * direction_in[1]);
    if (!(length > 0.000001) or !std.math.isFinite(length)) return null;
    const dir = [2]f32{ direction_in[0] / length, direction_in[1] / length };
    var best: ?RayHit2D = null;
    var query = world.query(.{BoxCollider2D}, .{}) catch return null;
    while (query.next()) |item| {
        const collider = item.values[0].*;
        if (collider.enabled == 0 or (collider.layer_mask & layer_mask) == 0) continue;
        const transform = transformForEntity2D(world, item.entity);
        const cos_r = @cos(transform.rotation_radians);
        const sin_r = @sin(transform.rotation_radians);
        const min_local = [2]f32{ collider.center[0] - collider.half_extents[0], collider.center[1] - collider.half_extents[1] };
        const max_local = [2]f32{ collider.center[0] + collider.half_extents[0], collider.center[1] + collider.half_extents[1] };
        var min: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
        var max: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
        for (0..2) |ix| {
            for (0..2) |iy| {
                const lx = (if (ix == 0) min_local[0] else max_local[0]) * transform.scale[0];
                const ly = (if (iy == 0) min_local[1] else max_local[1]) * transform.scale[1];
                const wx = transform.position[0] + lx * cos_r - ly * sin_r;
                const wy = transform.position[1] + lx * sin_r + ly * cos_r;
                min[0] = @min(min[0], wx);
                min[1] = @min(min[1], wy);
                max[0] = @max(max[0], wx);
                max[1] = @max(max[1], wy);
            }
        }
        var t_min: f32 = 0;
        var t_max: f32 = max_distance;
        var normal: [2]f32 = .{ 0, 0 };
        var hit = true;
        for (0..2) |axis| {
            if (@abs(dir[axis]) < 0.000001) {
                if (origin[axis] < min[axis] or origin[axis] > max[axis]) hit = false;
                continue;
            }
            const inv = 1.0 / dir[axis];
            var t0 = (min[axis] - origin[axis]) * inv;
            var t1 = (max[axis] - origin[axis]) * inv;
            var axis_normal: f32 = -1;
            if (t0 > t1) {
                std.mem.swap(f32, &t0, &t1);
                axis_normal = 1;
            }
            if (t0 > t_min) {
                t_min = t0;
                normal = .{ 0, 0 };
                normal[axis] = axis_normal;
            }
            t_max = @min(t_max, t1);
            if (t_min > t_max) hit = false;
        }
        if (!hit or t_min > max_distance) continue;
        if (best == null or t_min < best.?.distance) {
            best = .{
                .entity = item.entity,
                .distance = t_min,
                .point = .{ origin[0] + dir[0] * t_min, origin[1] + dir[1] * t_min },
                .normal = normal,
            };
        }
    }
    return best;
}

fn appendUniqueEntity(out: []Entity, count: *usize, entity: Entity) void {
    for (out[0..count.*]) |existing| {
        if (existing.eql(entity)) return;
    }
    if (count.* >= out.len) return;
    out[count.*] = entity;
    count.* += 1;
}

pub fn overlapSphere3D(world: *const World, center: Vec3, radius: f32, layer_mask: u32, options: QueryOptions, out: []Entity) usize {
    var count: usize = 0;
    if (!(radius >= 0)) return 0;
    if (options.include_colliders) {
        var boxes = world.query(.{BoxCollider3D}, .{}) catch null;
        if (boxes) |*query| {
            while (query.next()) |item| {
                const collider = item.values[0].*;
                if (collider.enabled == 0 or (collider.layer_mask & layer_mask) == 0) continue;
                if (aabbSphereOverlap(boxColliderAabb(world, item.entity, collider), center, radius)) appendUniqueEntity(out, &count, item.entity);
            }
        }
        var spheres = world.query(.{SphereCollider3D}, .{}) catch null;
        if (spheres) |*query| {
            while (query.next()) |item| {
                const collider = item.values[0].*;
                if (collider.enabled == 0 or (collider.layer_mask & layer_mask) == 0) continue;
                const sphere = sphereColliderWorld(world, item.entity, collider);
                if (sphereOverlap(center, radius, sphere.center, sphere.radius)) appendUniqueEntity(out, &count, item.entity);
            }
        }
    }
    if (options.include_terrain) {
        var query = world.query(.{ render_components.Transform3D, render_components.Terrain3D }, .{}) catch null;
        if (query) |*terrain_query| {
            while (terrain_query.next()) |item| {
                const scale = entityScale3D(world, item.entity);
                if (center[1] - radius <= terrainWorldHeight(item.values[0].*, scale, item.values[1].*, center[0], center[2])) appendUniqueEntity(out, &count, item.entity);
            }
        }
    }
    if (options.include_sdf) {
        var query = world.query(.{ render_components.Transform3D, render_components.Sdf3D }, .{}) catch null;
        if (query) |*sdf_query| {
            while (sdf_query.next()) |item| {
                const transform = item.values[0].*;
                const scale = entityScale3D(world, item.entity);
                const field = sdf_mod.Field.init(sdfParamsFromComponent(item.values[1].*));
                const local = inverseTransformPoint(transform, scale, center);
                const max_scale = @max(@abs(scale[0]), @max(@abs(scale[1]), @abs(scale[2])));
                if (field.distanceAt(local) <= radius / @max(max_scale, 0.0001)) appendUniqueEntity(out, &count, item.entity);
            }
        }
    }
    if (options.include_voxel) {
        var query = world.query(.{ render_components.Transform3D, render_components.Voxel3D }, .{}) catch null;
        if (query) |*voxel_query| {
            while (voxel_query.next()) |item| {
                const transform = item.values[0].*;
                const scale = entityScale3D(world, item.entity);
                const field = voxel_mod.Field.init(voxelParamsFromComponent(item.values[1].*));
                const local = inverseTransformPoint(transform, scale, center);
                if (field.sampleAt(local).solid) appendUniqueEntity(out, &count, item.entity);
            }
        }
    }
    if (options.include_meshes) {
        if (options.mesh_bounds) |mesh_bounds| {
            var query = world.query(.{render_components.MeshInstance3D}, .{}) catch null;
            if (query) |*mesh_query| {
                while (mesh_query.next()) |item| {
                    const instance = item.values[0].*;
                    if ((instance.layer_mask & layer_mask) == 0) continue;
                    const local = mesh_bounds(options.mesh_context, instance.mesh) orelse continue;
                    const transform = transformForEntity(world, item.entity);
                    const scale = entityScale3D(world, item.entity);
                    if (aabbSphereOverlap(transformLocalAabb(transform, scale, local.min, local.max), center, radius)) appendUniqueEntity(out, &count, item.entity);
                }
            }
        }
    }
    return count;
}

fn axisBoxGap(position: Vec3, half: Vec3, obstacle: Aabb, axis: usize, delta: f32, skip_entity: Entity, obstacle_entity: Entity) ?f32 {
    if (obstacle_entity.eql(skip_entity)) return null;
    for (0..3) |other| {
        if (other == axis) continue;
        if (position[other] + half[other] <= obstacle.min[other] + 0.0001 or position[other] - half[other] >= obstacle.max[other] - 0.0001) return null;
    }
    if (delta > 0) {
        const gap = obstacle.min[axis] - (position[axis] + half[axis]);
        if (gap >= -0.0001 and gap < delta + 0.0001) return @max(gap, 0);
    } else if (delta < 0) {
        const gap = obstacle.max[axis] - (position[axis] - half[axis]);
        if (gap <= 0.0001 and gap > delta - 0.0001) return @min(gap, 0);
    }
    return null;
}

fn moveAxis(
    world: *const World,
    entity: Entity,
    half: Vec3,
    start: Vec3,
    axis: usize,
    delta: f32,
    options: CharacterMoveOptions,
    hit_entity: *?Entity,
    collided: *bool,
    grounded: *bool,
) Vec3 {
    if (@abs(delta) < 0.000001) return start;
    var position = start;
    var allowed = delta;
    var hit: ?Entity = null;

    var boxes = world.query(.{BoxCollider3D}, .{}) catch null;
    if (boxes) |*query| {
        while (query.next()) |item| {
            const collider = item.values[0].*;
            if (collider.enabled == 0 or (collider.layer_mask & options.layer_mask) == 0) continue;
            const obstacle = boxColliderAabb(world, item.entity, collider);
            if (axisBoxGap(position, half, obstacle, axis, allowed, entity, item.entity)) |gap| {
                allowed = gap;
                hit = item.entity;
            }
        }
    }
    var spheres = world.query(.{SphereCollider3D}, .{}) catch null;
    if (spheres) |*query| {
        while (query.next()) |item| {
            const collider = item.values[0].*;
            if (collider.enabled == 0 or (collider.layer_mask & options.layer_mask) == 0) continue;
            const sphere = sphereColliderWorld(world, item.entity, collider);
            const obstacle = Aabb{
                .min = .{ sphere.center[0] - sphere.radius, sphere.center[1] - sphere.radius, sphere.center[2] - sphere.radius },
                .max = .{ sphere.center[0] + sphere.radius, sphere.center[1] + sphere.radius, sphere.center[2] + sphere.radius },
            };
            if (axisBoxGap(position, half, obstacle, axis, allowed, entity, item.entity)) |gap| {
                allowed = gap;
                hit = item.entity;
            }
        }
    }
    if (options.mesh_bounds) |mesh_bounds| {
        var meshes = world.query(.{render_components.MeshInstance3D}, .{}) catch null;
        if (meshes) |*query| {
            while (query.next()) |item| {
                const instance = item.values[0].*;
                if ((instance.layer_mask & options.layer_mask) == 0) continue;
                const local = mesh_bounds(options.mesh_context, instance.mesh) orelse continue;
                const transform = transformForEntity(world, item.entity);
                const scale = entityScale3D(world, item.entity);
                const obstacle = transformLocalAabb(transform, scale, local.min, local.max);
                if (axisBoxGap(position, half, obstacle, axis, allowed, entity, item.entity)) |gap| {
                    allowed = gap;
                    hit = item.entity;
                }
            }
        }
    }
    if (axis == 1 and allowed < 0 and options.include_terrain) {
        const ground = terrainHeightAtWorld(world, position[0] + allowed * 0, position[2], options.layer_mask);
        if (ground) |height| {
            const min_center = height + half[1];
            if (position[1] + allowed < min_center and position[1] >= min_center - 0.01) {
                allowed = min_center - position[1];
                grounded.* = true;
                collided.* = true;
            }
        }
    }
    if (@abs(allowed - delta) > 0.00001) {
        collided.* = true;
        if (hit) |hit_id| hit_entity.* = hit_id;
        if (axis == 1 and delta < 0 and allowed > delta) grounded.* = true;
    }
    position[axis] += allowed;
    return position;
}

fn probeGrounded(world: *const World, entity: Entity, half: Vec3, position: Vec3, options: CharacterMoveOptions) bool {
    if (options.include_terrain) {
        if (terrainHeightAtWorld(world, position[0], position[2], options.layer_mask)) |height| {
            if (position[1] - half[1] <= height + 0.03) return true;
        }
    }
    const feet = position[1] - half[1];
    var boxes = world.query(.{BoxCollider3D}, .{}) catch return false;
    while (boxes.next()) |item| {
        const collider = item.values[0].*;
        if (collider.enabled == 0 or (collider.layer_mask & options.layer_mask) == 0 or item.entity.eql(entity)) continue;
        const obstacle = boxColliderAabb(world, item.entity, collider);
        var overlap_xz = true;
        for ([_]usize{ 0, 2 }) |axis| {
            if (position[axis] + half[axis] <= obstacle.min[axis] + 0.0001 or position[axis] - half[axis] >= obstacle.max[axis] - 0.0001) {
                overlap_xz = false;
                break;
            }
        }
        if (overlap_xz and @abs(feet - obstacle.max[1]) <= 0.03) return true;
    }
    return false;
}

pub fn moveCharacter3D(
    world: *const World,
    entity: Entity,
    half_extents: Vec3,
    start: Vec3,
    displacement: Vec3,
    options: CharacterMoveOptions,
) CharacterMoveResult {
    const half = Vec3{ @max(half_extents[0], 0.001), @max(half_extents[1], 0.001), @max(half_extents[2], 0.001) };
    var position = start;
    var result = CharacterMoveResult{ .position = start };
    position = moveAxis(world, entity, half, position, 0, displacement[0], options, &result.hit_entity, &result.collided, &result.grounded);
    position = moveAxis(world, entity, half, position, 2, displacement[2], options, &result.hit_entity, &result.collided, &result.grounded);
    position = moveAxis(world, entity, half, position, 1, displacement[1], options, &result.hit_entity, &result.collided, &result.grounded);
    if (result.collided) result.hits += 1;
    if (!result.grounded) result.grounded = probeGrounded(world, entity, half, position, options);
    result.position = position;
    return result;
}

const testing = std.testing;

test "ray and overlap primitives handle boxes and spheres" {
    const box = Aabb{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } };
    const hit = rayAabb(.{ -3, 0, 0 }, .{ 1, 0, 0 }, box, 10).?;
    try testing.expectApproxEqAbs(@as(f32, 2), hit.distance, 0.001);
    try testing.expectEqualSlices(f32, &.{ -1, 0, 0 }, &hit.normal);
    try testing.expect(rayAabb(.{ -3, 2, 0 }, .{ 1, 0, 0 }, box, 10) == null);
    try testing.expect(rayAabb(.{ -3, 0, 0 }, .{ 1, 0, 0 }, box, 1) == null);

    const sphere_hit = raySphere(.{ -3, 0, 0 }, .{ 1, 0, 0 }, .{ 0, 0, 0 }, 1, 10).?;
    try testing.expectApproxEqAbs(@as(f32, 2), sphere_hit.distance, 0.001);
    try testing.expectApproxEqAbs(@as(f32, -1), sphere_hit.normal[0], 0.001);
    try testing.expect(aabbSphereOverlap(box, .{ 2, 0, 0 }, 1.1));
    try testing.expect(!aabbSphereOverlap(box, .{ 2.5, 2.5, 2.5 }, 1.0));
    try testing.expect(aabbOverlap(box, .{ .min = .{ 0, 0, 0 }, .max = .{ 2, 2, 2 } }));
}

test "collision queries use ECS colliders, characters, and world geometry" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(render_components.Transform3D, "render.Transform3D");
    _ = try world.registerComponent(render_components.Scale3D, "render.Scale3D");
    _ = try world.registerComponent(BoxCollider3D, "collision.Box3D");
    _ = try world.registerComponent(SphereCollider3D, "collision.Sphere3D");
    _ = try world.registerComponent(BoxCollider2D, "collision.Box2D");
    _ = try world.registerComponent(render_components.Terrain3D, "render.Terrain3D");
    _ = try world.registerComponent(render_components.Sdf3D, "render.Sdf3D");
    _ = try world.registerComponent(render_components.Voxel3D, "render.Voxel3D");

    const wall = try world.spawn();
    try world.set(wall, render_components.Transform3D{ .position = .{ 2, 0, 0 } });
    try world.set(wall, BoxCollider3D{ .half_extents = .{ 0.5, 1, 2 }, .layer_mask = 1 });

    const ball = try world.spawn();
    try world.set(ball, render_components.Transform3D{ .position = .{ 0, 0, 1 } });
    try world.set(ball, SphereCollider3D{ .radius = 0.5, .layer_mask = 2 });

    const hit = raycast3D(&world, .{ -3, 0, 0 }, .{ 1, 0, 0 }, 20, 1, .{}).?;
    try testing.expect(hit.entity != null and hit.entity.?.eql(wall));
    try testing.expectEqual(HitKind.box, hit.kind);
    try testing.expectApproxEqAbs(@as(f32, 4.5), hit.distance, 0.001);
    const sphere_ray = raycast3D(&world, .{ -3, 0, 1 }, .{ 1, 0, 0 }, 20, 2, .{}) orelse return error.TestUnexpectedResult;
    try testing.expect(sphere_ray.entity != null and sphere_ray.entity.?.eql(ball) and sphere_ray.kind == .sphere);

    var overlaps: [8]Entity = undefined;
    const count = overlapSphere3D(&world, .{ 0.5, 0, 1 }, 0.6, 2, .{}, &overlaps);
    try testing.expectEqual(@as(usize, 1), count);
    try testing.expect(overlaps[0].eql(ball));

    const move = moveCharacter3D(&world, undefined_entity, .{ 0.4, 0.9, 0.4 }, .{ 0, 0.9, 0 }, .{ 4, 0, 0 }, .{ .include_terrain = false });
    try testing.expect(move.collided);
    try testing.expectApproxEqAbs(@as(f32, 1.1), move.position[0], 0.001);
    try testing.expect(move.hit_entity != null and move.hit_entity.?.eql(wall));

    // Terrain, SDF, and voxel geometry are queried directly from generator data.
    const ground = try world.spawn();
    try world.set(ground, render_components.Transform3D{ .position = .{ 0, 2, 0 } });
    try world.set(ground, render_components.Terrain3D{ .amplitude = 0, .base_height = 0 });
    const terrain_hit = raycast3D(&world, .{ 0, 6, 0 }, .{ 0, -1, 0 }, 20, 1, .{ .include_colliders = false }).?;
    try testing.expectEqual(HitKind.terrain, terrain_hit.kind);
    try testing.expectApproxEqAbs(@as(f32, 4), terrain_hit.distance, 0.05);

    const sdf_entity = try world.spawn();
    try world.set(sdf_entity, render_components.Transform3D{ .position = .{ 10, 0, 0 } });
    try world.set(sdf_entity, render_components.Sdf3D{ .base_shape = 0, .base_size = 1, .base_x = 0, .base_y = 2, .base_z = 0, .operand_shape = 0, .operand_op = 1, .operand_x = 20, .operand_y = 20 });
    const sdf_hit = raycast3D(&world, .{ 10, 2, 5 }, .{ 0, 0, -1 }, 20, 1, .{ .include_colliders = false, .include_terrain = false }).?;
    try testing.expectEqual(HitKind.sdf, sdf_hit.kind);
    try testing.expectApproxEqAbs(@as(f32, 4), sdf_hit.distance, 0.02);

    const voxel_entity = try world.spawn();
    try world.set(voxel_entity, render_components.Transform3D{ .position = .{ 20, 0, 0 } });
    try world.set(voxel_entity, render_components.Voxel3D{ .shape = 1, .size = 1, .center_x = 0, .center_y = 2, .center_z = 0, .voxel_size = 0.5, .chunk_voxels = 4 });
    const voxel_hit = raycast3D(&world, .{ 20, 2, 5 }, .{ 0, 0, -1 }, 20, 1, .{ .include_colliders = false, .include_terrain = false, .include_sdf = false }).?;
    try testing.expectEqual(HitKind.voxel, voxel_hit.kind);
    try testing.expect(voxel_hit.distance > 3.5 and voxel_hit.distance < 4.2);
}

const MeshRayTestState = struct {
    bounds_calls: usize = 0,
    ray_calls: usize = 0,
    emit_hit: bool = true,
    local_origin: Vec3 = .{ 0, 0, 0 },
    local_direction: Vec3 = .{ 0, 0, 0 },
};

fn meshRayTestBounds(context: ?*anyopaque, handle: u32) ?Aabb {
    _ = handle;
    const state: *MeshRayTestState = @ptrCast(@alignCast(context orelse return null));
    state.bounds_calls += 1;
    return .{ .min = .{ -1, -1, -1 }, .max = .{ 1, 1, 1 } };
}

fn meshRayTestRay(context: ?*anyopaque, handle: u32, origin: Vec3, direction: Vec3, max_distance: f32) ?RayHitData {
    _ = handle;
    _ = max_distance;
    const state: *MeshRayTestState = @ptrCast(@alignCast(context orelse return null));
    state.ray_calls += 1;
    state.local_origin = origin;
    state.local_direction = direction;
    if (!state.emit_hit) return null;
    return .{ .distance = 7.0, .point = .{ 0, 1, 0 }, .normal = .{ 0, 1, 0 } };
}

test "mesh raycasts use an AABB broad phase followed by triangle fine hits" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(render_components.Transform3D, "render.Transform3D");
    _ = try world.registerComponent(render_components.Scale3D, "render.Scale3D");
    _ = try world.registerComponent(render_components.MeshInstance3D, "render.MeshInstance3D");
    const mesh_entity = try world.spawn();
    try world.set(mesh_entity, render_components.Transform3D{ .position = .{ 0, 1, 0 } });
    try world.set(mesh_entity, render_components.Scale3D{ .scale = .{ 2, 2, 2 } });
    try world.set(mesh_entity, render_components.MeshInstance3D{ .mesh = 7, .layer_mask = 4 });

    var state = MeshRayTestState{};
    const options = QueryOptions{
        .include_colliders = false,
        .include_terrain = false,
        .include_sdf = false,
        .include_voxel = false,
        .mesh_bounds = meshRayTestBounds,
        .mesh_ray = meshRayTestRay,
        .mesh_context = &state,
    };
    const hit = raycast3D(&world, .{ 0, 10, 0 }, .{ 0, -1, 0 }, 100, 4, options).?;
    try testing.expect(hit.entity != null and hit.entity.?.eql(mesh_entity));
    try testing.expectEqual(HitKind.mesh, hit.kind);
    try testing.expectApproxEqAbs(@as(f32, 7.0), hit.distance, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 3.0), hit.point[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), hit.normal[1], 0.001);
    try testing.expectEqual(@as(usize, 1), state.bounds_calls);
    try testing.expectEqual(@as(usize, 1), state.ray_calls);
    try testing.expectApproxEqAbs(@as(f32, 4.5), state.local_origin[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, -0.5), state.local_direction[1], 0.001);

    // A broad AABB hit with no fine triangle hit is rejected.
    state.emit_hit = false;
    try testing.expect(raycast3D(&world, .{ 0, 10, 0 }, .{ 0, -1, 0 }, 100, 4, options) == null);
    try testing.expectEqual(@as(usize, 2), state.bounds_calls);
    try testing.expectEqual(@as(usize, 2), state.ray_calls);
}

const undefined_entity = Entity{ .index = std.math.maxInt(u32), .generation = 0 };
