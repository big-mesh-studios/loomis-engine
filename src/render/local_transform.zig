//! Parent-relative 3D transforms.
//!
//! Entities with a `render.LocalTransform3D` use it as their authoritative local-space TRS.
//! `updateWorld` resolves parent transforms first and writes the derived world-space
//! `render.Transform3D` and optional `render.Scale3D`. Parent rotation and uniform/non-uniform
//! scale are inherited; parent shear is not part of the TRS contract. Entities without a
//! `LocalTransform3D` keep their directly authored world transform and act as hierarchy roots
//! for local children.

const std = @import("std");
const components = @import("components.zig");
const math = @import("math.zig");
const ecs_world = @import("../ecs/world.zig");
const Entity = @import("../ecs/entity.zig").Entity;

const World = ecs_world.World;
const Allocator = std.mem.Allocator;

pub const UpdateStats = struct {
    local_entities: usize = 0,
    updated: usize = 0,
};

const identity_position = [3]f32{ 0, 0, 0 };
const identity_scale = [3]f32{ 1, 1, 1 };
const identity_rotation = math.Quat{};

fn same3(a: [3]f32, b: [3]f32) bool {
    return a[0] == b[0] and a[1] == b[1] and a[2] == b[2];
}

fn sameQuat(a: math.Quat, b: math.Quat) bool {
    return a.x == b.x and a.y == b.y and a.z == b.z and a.w == b.w;
}

fn resolve(world: *World, entity: Entity) !void {
    const local = world.get(entity, components.LocalTransform3D) orelse return;
    const local_copy = local.*;

    var parent_position = identity_position;
    var parent_rotation = identity_rotation;
    var parent_scale = identity_scale;
    if (world.parentOf(entity)) |parent| {
        if (world.isAlive(parent)) {
            if (world.has(parent, components.LocalTransform3D)) try resolve(world, parent);
            if (world.get(parent, components.Transform3D)) |transform| {
                parent_position = transform.position;
                parent_rotation = transform.rotation.normalized();
            }
            if (world.get(parent, components.Scale3D)) |scale| parent_scale = scale.scale;
        }
    }

    const scaled_local = [3]f32{
        local_copy.position[0] * parent_scale[0],
        local_copy.position[1] * parent_scale[1],
        local_copy.position[2] * parent_scale[2],
    };
    const offset = parent_rotation.rotate(scaled_local);
    const world_position = [3]f32{
        parent_position[0] + offset[0],
        parent_position[1] + offset[1],
        parent_position[2] + offset[2],
    };
    const world_rotation = parent_rotation.multiply(local_copy.rotation.normalized()).normalized();
    const world_scale = [3]f32{
        parent_scale[0] * local_copy.scale[0],
        parent_scale[1] * local_copy.scale[1],
        parent_scale[2] * local_copy.scale[2],
    };

    if (world.get(entity, components.Transform3D)) |existing| {
        if (!same3(existing.position, world_position) or !sameQuat(existing.rotation, world_rotation)) {
            try world.set(entity, components.Transform3D{ .position = world_position, .rotation = world_rotation });
        }
    } else {
        try world.set(entity, components.Transform3D{ .position = world_position, .rotation = world_rotation });
    }

    if (world.get(entity, components.Scale3D)) |existing| {
        if (!same3(existing.scale, world_scale)) try world.set(entity, components.Scale3D{ .scale = world_scale });
    } else if (!same3(world_scale, identity_scale)) {
        try world.set(entity, components.Scale3D{ .scale = world_scale });
    }
}

/// Resolve every `render.LocalTransform3D` in `world` into world-space transform components.
/// Call after game logic updates local/parent transforms and before rendering or spatial queries.
pub fn updateWorld(allocator: Allocator, world: *World) !UpdateStats {
    var entities: std.ArrayList(Entity) = .empty;
    defer entities.deinit(allocator);
    var query = try world.query(.{components.LocalTransform3D}, .{});
    while (query.next()) |item| try entities.append(allocator, item.entity);

    var stats = UpdateStats{ .local_entities = entities.items.len };
    for (entities.items) |entity| {
        const before = if (world.get(entity, components.Transform3D)) |t| t.* else null;
        try resolve(world, entity);
        if (before) |previous| {
            if (world.get(entity, components.Transform3D)) |after| {
                if (!same3(previous.position, after.position) or !sameQuat(previous.rotation, after.rotation)) stats.updated += 1;
            }
        } else {
            stats.updated += 1;
        }
    }
    return stats;
}

const testing = std.testing;

fn register(world: *World) !void {
    _ = try world.registerComponent(components.Transform3D, "render.Transform3D");
    _ = try world.registerComponent(components.LocalTransform3D, "render.LocalTransform3D");
    _ = try world.registerComponent(components.Scale3D, "render.Scale3D");
}

test "local transforms inherit parent position rotation and scale" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try register(&world);

    const parent = try world.spawn();
    const child = try world.spawn();
    const grandchild = try world.spawn();
    try world.setParent(child, parent);
    try world.setParent(grandchild, child);

    try world.set(parent, components.Transform3D{
        .position = .{ 10, 2, -3 },
        .rotation = math.Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi * 0.5),
    });
    try world.set(parent, components.Scale3D{ .scale = .{ 2, 2, 2 } });
    try world.set(child, components.LocalTransform3D{
        .position = .{ 1, 0, 0 },
        .scale = .{ 0.5, 0.5, 0.5 },
    });
    try world.set(grandchild, components.LocalTransform3D{ .position = .{ 0, 3, 0 } });

    const stats = try updateWorld(testing.allocator, &world);
    try testing.expectEqual(@as(usize, 2), stats.local_entities);
    const child_world = world.get(child, components.Transform3D).?;
    // Parent +90 degrees about Y maps local +X with parent scale 2 onto world -Z.
    try testing.expectApproxEqAbs(@as(f32, 10), child_world.position[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 2), child_world.position[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -5), child_world.position[2], 0.0001);
    // Identity world scale is represented by the component's absence, matching the renderer.
    const child_scale = if (world.get(child, components.Scale3D)) |scale| scale.scale[0] else 1;
    try testing.expectApproxEqAbs(@as(f32, 1), child_scale, 0.0001);

    const grandchild_world = world.get(grandchild, components.Transform3D).?;
    try testing.expectApproxEqAbs(@as(f32, 10), grandchild_world.position[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 5), grandchild_world.position[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -5), grandchild_world.position[2], 0.0001);

    // Moving the parent updates descendants on the next resolve.
    const parent_mut = (try world.getMut(parent, components.Transform3D)).?;
    parent_mut.position[0] = 20;
    _ = try updateWorld(testing.allocator, &world);
    try testing.expectApproxEqAbs(@as(f32, 20), world.get(grandchild, components.Transform3D).?.position[0], 0.0001);
}

test "local transform without parent resolves as world transform" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try register(&world);
    const entity = try world.spawn();
    try world.set(entity, components.LocalTransform3D{ .position = .{ 1, 2, 3 }, .scale = .{ 2, 1, 1 } });
    _ = try updateWorld(testing.allocator, &world);
    const transform = world.get(entity, components.Transform3D).?;
    try testing.expectApproxEqAbs(@as(f32, 1), transform.position[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 2), transform.position[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 3), transform.position[2], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 2), world.get(entity, components.Scale3D).?.scale[0], 0.0001);
}
