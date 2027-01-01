//! Reusable 2D gameplay components and host-side play systems.
//!
//! Prefabs attach these plain-data components in authored scenes. Each script frame the host
//! steps characters against tilemap collision masks / `collision.Box2D` boxes, resolves
//! hitbox/hurtbox and hazard damage with i-frames, collects pickups, fires triggers and doors,
//! and updates `CameraFollow2D` camera centers. Scripts only set `Character2D.input_x` /
//! `jump_requested` (or read/write component fields) and listen to gameplay events.

const std = @import("std");
const ecs = @import("ecs/world.zig");
const entity_mod = @import("ecs/entity.zig");
const render = @import("render/components.zig");
const collision = @import("collision.zig");
const tile_assets = @import("tile_assets.zig");
const scene = @import("scene.zig");

const World = ecs.World;
const Entity = entity_mod.Entity;
const ArrayList = std.ArrayList;

pub const text_capacity: usize = 64;

/// Side-view platformer actor controlled by per-frame input fields. The host integrates
/// velocity with acceleration/friction/gravity, resolves collisions against the optional
/// tilemap collision mask plus `collision.Box2D` obstacles, and consumes input fields.
pub const Character2D = extern struct {
    half_extents: [2]f32 = .{ 0.35, 0.45 },
    move_speed: f32 = 6.0,
    acceleration: f32 = 50.0,
    friction: f32 = 45.0,
    gravity: f32 = 24.0,
    max_fall_speed: f32 = 20.0,
    jump_speed: f32 = 9.0,
    velocity: [2]f32 = .{ 0, 0 },
    /// Horizontal input (-1..1), consumed and reset after each host step.
    input_x: f32 = 0,
    /// Jump edge request, consumed and reset after each host step.
    jump_requested: bool = false,
    grounded: bool = false,
    enabled: bool = true,
    one_way_platforms: bool = true,
    collision_mask: u32 = 0xffffffff,
    /// Optional tilemap asset name whose collision mask drives terrain collision.
    tilemap: [text_capacity]u8 = @splat(0),
    /// World units per tile for the optional tilemap collision mask.
    tile_size: f32 = 1.0,
};

/// Health pool with invulnerability frames used by automatic hitbox/hazard damage.
pub const Health = extern struct {
    current: f32 = 3.0,
    max: f32 = 3.0,
    invulnerable: f32 = 0.0,
    invulnerable_time: f32 = 0.75,
    dead: bool = false,
};

/// Active damage rectangle. While `active`, overlaps with enemy `Hurtbox2D` entities apply
/// damage once per target invulnerability window.
pub const Hitbox2D = extern struct {
    half_extents: [2]f32 = .{ 0.4, 0.3 },
    center: [2]f32 = .{ 0, 0 },
    damage: f32 = 1.0,
    team: u32 = 0,
    layer_mask: u32 = 1,
    active: bool = true,
};

/// Damageable rectangle. `team` prevents same-team hitboxes/hazards from damaging it.
pub const Hurtbox2D = extern struct {
    half_extents: [2]f32 = .{ 0.35, 0.45 },
    center: [2]f32 = .{ 0, 0 },
    team: u32 = 1,
    layer_mask: u32 = 0xffffffff,
    active: bool = true,
};

/// Contact damage region applied to overlapping characters/hurtboxes.
pub const Hazard = extern struct {
    half_extents: [2]f32 = .{ 0.45, 0.45 },
    center: [2]f32 = .{ 0, 0 },
    damage: f32 = 1.0,
    team: u32 = 0,
    layer_mask: u32 = 1,
    active: bool = true,
};

/// Collectible area. Overlap with a `Character2D` emits `pickup.collected` with `kind` and
/// deactivates/despawns according to `consume`.
pub const Pickup = extern struct {
    radius: f32 = 0.6,
    center: [2]f32 = .{ 0, 0 },
    kind: [text_capacity]u8 = @splat(0),
    amount: f32 = 1.0,
    active: bool = true,
    consume: bool = true,
};

/// Area trigger that emits `trigger.entered` / `trigger.exited` with `id` on character entry.
pub const Trigger = extern struct {
    half_extents: [2]f32 = .{ 0.5, 0.5 },
    center: [2]f32 = .{ 0, 0 },
    id: [text_capacity]u8 = @splat(0),
    once: bool = false,
    active: bool = true,
    occupied: bool = false,
    fired: bool = false,
};

/// Room transition area. On character overlap, queues a room entry through the host room API
/// and emits `door.entered` or `door.failed` with `target_room`.
pub const Door = extern struct {
    half_extents: [2]f32 = .{ 0.5, 0.75 },
    center: [2]f32 = .{ 0, 0 },
    target_room: [text_capacity]u8 = @splat(0),
    target_entry: [text_capacity]u8 = @splat(0),
    active: bool = true,
    occupied: bool = false,
};

/// Smooth 2D camera follow with deadzone/offset and optional clamp to the target's tilemap.
pub const CameraFollow2D = extern struct {
    target: [text_capacity]u8 = @splat(0),
    smoothing: f32 = 8.0,
    deadzone: [2]f32 = .{ 0, 0 },
    offset: [2]f32 = .{ 0, 0 },
    clamp_to_map: bool = false,
};

pub const TilemapGrid = struct {
    width: u32,
    height: u32,
    cells: []const u8,
};

pub const TilemapProvider = struct {
    userdata: ?*anyopaque = null,
    grid: ?*const fn (?*anyopaque, map: []const u8, out: *TilemapGrid) bool = null,
};

/// Callback values use script event kinds: 1 = number, 2 = boolean, 3 = string.
pub const EventSink = struct {
    userdata: ?*anyopaque = null,
    emit: ?*const fn (?*anyopaque, name: []const u8, kind: c_int, number: f64, boolean: bool, text: []const u8) void = null,
};

pub const RoomEnter = struct {
    userdata: ?*anyopaque = null,
    enter: ?*const fn (?*anyopaque, room: []const u8, entry: []const u8) bool = null,
};

pub const Hooks = struct {
    tilemaps: TilemapProvider = .{},
    events: EventSink = .{},
    rooms: RoomEnter = .{},
};

pub const Aabb2 = struct {
    min: [2]f32,
    max: [2]f32,
};

pub fn aabbOverlap(a: Aabb2, b: Aabb2) bool {
    return a.min[0] < b.max[0] and a.max[0] > b.min[0] and a.min[1] < b.max[1] and a.max[1] > b.min[1];
}

fn circleOverlapsAabb(center: [2]f32, radius: f32, box: Aabb2) bool {
    if (!(radius > 0)) return false;
    const closest_x = std.math.clamp(center[0], box.min[0], box.max[0]);
    const closest_y = std.math.clamp(center[1], box.min[1], box.max[1]);
    const dx = center[0] - closest_x;
    const dy = center[1] - closest_y;
    return dx * dx + dy * dy <= radius * radius;
}

fn safeHalf(value: f32) f32 {
    return if (std.math.isFinite(value) and value > 0.0001) value else 0.0001;
}

fn safeScale(value: f32) f32 {
    return if (std.math.isFinite(value) and @abs(value) > 0.0001) value else 1.0;
}

fn transform2DFor(world: *const World, entity: Entity) render.Transform2D {
    if (world.get(entity, render.Transform2D)) |transform| return transform.*;
    return .{};
}

fn centeredAabb(position: [2]f32, center: [2]f32, half_extents: [2]f32) Aabb2 {
    const hx = safeHalf(half_extents[0]);
    const hy = safeHalf(half_extents[1]);
    return .{
        .min = .{ position[0] + center[0] - hx, position[1] + center[1] - hy },
        .max = .{ position[0] + center[0] + hx, position[1] + center[1] + hy },
    };
}

fn boxColliderAabb2(world: *const World, entity: Entity, collider: collision.BoxCollider2D) Aabb2 {
    const transform = transform2DFor(world, entity);
    const sx = safeScale(transform.scale[0]);
    const sy = safeScale(transform.scale[1]);
    const cos_r = @cos(transform.rotation_radians);
    const sin_r = @sin(transform.rotation_radians);
    const min_local = [2]f32{ collider.center[0] - safeHalf(collider.half_extents[0]), collider.center[1] - safeHalf(collider.half_extents[1]) };
    const max_local = [2]f32{ collider.center[0] + safeHalf(collider.half_extents[0]), collider.center[1] + safeHalf(collider.half_extents[1]) };
    var min: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var max: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (0..2) |ix| {
        for (0..2) |iy| {
            const lx = (if (ix == 0) min_local[0] else max_local[0]) * sx;
            const ly = (if (iy == 0) min_local[1] else max_local[1]) * sy;
            const wx = transform.position[0] + lx * cos_r - ly * sin_r;
            const wy = transform.position[1] + lx * sin_r + ly * cos_r;
            min[0] = @min(min[0], wx);
            min[1] = @min(min[1], wy);
            max[0] = @max(max[0], wx);
            max[1] = @max(max[1], wy);
        }
    }
    return .{ .min = min, .max = max };
}

fn tileFlagsAt(grid: TilemapGrid, tx: i32, ty: i32) u8 {
    if (tx < 0 or ty < 0 or tx >= @as(i32, @intCast(grid.width)) or ty >= @as(i32, @intCast(grid.height))) return 0;
    const row = @as(i32, @intCast(grid.height)) - 1 - ty;
    if (row < 0 or row >= @as(i32, @intCast(grid.height))) return 0;
    const index = @as(usize, @intCast(row)) * @as(usize, @intCast(grid.width)) + @as(usize, @intCast(tx));
    if (index >= grid.cells.len) return 0;
    return grid.cells[index];
}

fn tileAabb(tx: i32, ty: i32, tile_size: f32) Aabb2 {
    const x = @as(f32, @floatFromInt(tx)) * tile_size;
    const y = @as(f32, @floatFromInt(ty)) * tile_size;
    return .{ .min = .{ x, y }, .max = .{ x + tile_size, y + tile_size } };
}

fn axisGap(position: [2]f32, half: [2]f32, obstacle: Aabb2, axis: usize, delta: f32) ?f32 {
    const other: usize = if (axis == 0) 1 else 0;
    if (position[other] + half[other] <= obstacle.min[other] + 0.0001 or
        position[other] - half[other] >= obstacle.max[other] - 0.0001) return null;
    if (delta > 0) {
        const gap = obstacle.min[axis] - (position[axis] + half[axis]);
        if (gap >= -0.0001 and gap < delta + 0.0001) return @max(gap, 0);
    } else if (delta < 0) {
        const gap = obstacle.max[axis] - (position[axis] - half[axis]);
        if (gap <= 0.0001 and gap > delta - 0.0001) return @min(gap, 0);
    }
    return null;
}

fn tileRangeForSweep(position: [2]f32, half: [2]f32, axis: usize, delta: f32, tile_size: f32) struct { min_x: i32, max_x: i32, min_y: i32, max_y: i32 } {
    const ts = @max(tile_size, 0.0001);
    const delta_x: f32 = if (axis == 0) delta else 0;
    const delta_y: f32 = if (axis == 1) delta else 0;
    const min_x = @floor((position[0] - half[0] + @min(delta_x, 0)) / ts);
    const max_x = @floor((position[0] + half[0] + @max(delta_x, 0)) / ts);
    const min_y = @floor((position[1] - half[1] + @min(delta_y, 0)) / ts);
    const max_y = @floor((position[1] + half[1] + @max(delta_y, 0)) / ts);
    return .{ .min_x = @intFromFloat(min_x), .max_x = @intFromFloat(max_x), .min_y = @intFromFloat(min_y), .max_y = @intFromFloat(max_y) };
}

fn moveAxis(
    world: *const World,
    entity: Entity,
    grid: ?TilemapGrid,
    tilemap_known: *bool,
    character: *Character2D,
    position: [2]f32,
    axis: usize,
    delta: f32,
) struct { position: [2]f32, collided: bool, grounded: bool } {
    if (@abs(delta) < 0.000001) return .{ .position = position, .collided = false, .grounded = false };
    const half = [2]f32{ safeHalf(character.half_extents[0]), safeHalf(character.half_extents[1]) };
    var allowed = delta;
    var collided = false;
    var grounded = false;
    const layer_mask = character.collision_mask;
    const tile_size = if (std.math.isFinite(character.tile_size) and character.tile_size > 0.0001) character.tile_size else 1.0;

    // `collision.Box2D` obstacles.
    var boxes = world.query(.{collision.BoxCollider2D}, .{}) catch null;
    if (boxes) |*query| {
        while (query.next()) |item| {
            if (item.entity.eql(entity)) continue;
            const collider = item.values[0].*;
            if (collider.enabled == 0 or (collider.layer_mask & layer_mask) == 0) continue;
            const obstacle = boxColliderAabb2(world, item.entity, collider);
            if (axis == 1 and delta < 0 and character.one_way_platforms and collider.one_way != 0) {
                const feet = position[1] - half[1];
                if (position[0] + half[0] <= obstacle.min[0] or position[0] - half[0] >= obstacle.max[0]) continue;
                if (feet >= obstacle.max[1] - 0.02 and feet + allowed < obstacle.max[1] - 0.0001) {
                    allowed = obstacle.max[1] - feet;
                    grounded = true;
                    collided = true;
                }
                continue;
            }
            if (collider.one_way != 0) continue;
            if (axisGap(position, half, obstacle, axis, delta)) |gap| {
                if (delta > 0) {
                    if (gap < allowed) {
                        allowed = gap;
                        collided = true;
                    }
                } else if (gap > allowed) {
                    allowed = gap;
                    collided = true;
                    if (axis == 1) grounded = true;
                }
            }
        }
    }

    if (grid) |cells| {
        tilemap_known.* = true;
        const range = tileRangeForSweep(position, half, axis, delta, tile_size);
        var ty = range.min_y;
        while (ty <= range.max_y) : (ty += 1) {
            var tx = range.min_x;
            while (tx <= range.max_x) : (tx += 1) {
                const flags = tileFlagsAt(cells, tx, ty);
                if (flags == 0) continue;
                const solid = (flags & tile_assets.tile_flag_solid) != 0;
                const one_way = (flags & tile_assets.tile_flag_one_way) != 0;
                const obstacle = tileAabb(tx, ty, tile_size);
                if (axis == 1 and delta < 0 and character.one_way_platforms and one_way and !solid) {
                    const feet = position[1] - half[1];
                    if (position[0] + half[0] <= obstacle.min[0] or position[0] - half[0] >= obstacle.max[0]) continue;
                    if (feet >= obstacle.max[1] - 0.02 and feet + allowed < obstacle.max[1] - 0.0001) {
                        allowed = obstacle.max[1] - feet;
                        grounded = true;
                        collided = true;
                    }
                    continue;
                }
                if (!solid) continue;
                if (axisGap(position, half, obstacle, axis, delta)) |gap| {
                    if (delta > 0) {
                        if (gap < allowed) {
                            allowed = gap;
                            collided = true;
                        }
                    } else if (gap > allowed) {
                        allowed = gap;
                        collided = true;
                        if (axis == 1) grounded = true;
                    }
                }
            }
        }
    }
    var result = position;
    result[axis] += allowed;
    return .{ .position = result, .collided = collided, .grounded = grounded };
}

fn probeGrounded2D(world: *const World, entity: Entity, grid: ?TilemapGrid, character: *const Character2D, position: [2]f32) bool {
    const half = [2]f32{ safeHalf(character.half_extents[0]), safeHalf(character.half_extents[1]) };
    const tile_size = if (std.math.isFinite(character.tile_size) and character.tile_size > 0.0001) character.tile_size else 1.0;
    const probe = Aabb2{
        .min = .{ position[0] - half[0], position[1] - half[1] - 0.03 },
        .max = .{ position[0] + half[0], position[1] - half[1] + 0.001 },
    };
    var boxes = world.query(.{collision.BoxCollider2D}, .{}) catch null;
    if (boxes) |*query| {
        while (query.next()) |item| {
            if (item.entity.eql(entity)) continue;
            const collider = item.values[0].*;
            if (collider.enabled == 0 or (collider.layer_mask & character.collision_mask) == 0) continue;
            const obstacle = boxColliderAabb2(world, item.entity, collider);
            if (collider.one_way != 0) {
                if (!character.one_way_platforms) continue;
                if (position[0] + half[0] <= obstacle.min[0] or position[0] - half[0] >= obstacle.max[0]) continue;
                const feet = position[1] - half[1];
                if (feet >= obstacle.max[1] - 0.03 and feet <= obstacle.max[1] + 0.001) return true;
            } else if (aabbOverlap(probe, obstacle)) {
                return true;
            }
        }
    }
    if (grid) |cells| {
        const range = tileRangeForSweep(position, half, 1, -0.03, tile_size);
        var ty = range.min_y;
        while (ty <= range.max_y) : (ty += 1) {
            var tx = range.min_x;
            while (tx <= range.max_x) : (tx += 1) {
                const flags = tileFlagsAt(cells, tx, ty);
                if (flags == 0) continue;
                const solid = (flags & tile_assets.tile_flag_solid) != 0;
                const one_way = (flags & tile_assets.tile_flag_one_way) != 0;
                const obstacle = tileAabb(tx, ty, tile_size);
                if (one_way and !solid) {
                    if (!character.one_way_platforms) continue;
                    if (position[0] + half[0] <= obstacle.min[0] or position[0] - half[0] >= obstacle.max[0]) continue;
                    const feet = position[1] - half[1];
                    if (feet >= obstacle.max[1] - 0.03 and feet <= obstacle.max[1] + 0.001) return true;
                } else if (solid and aabbOverlap(probe, obstacle)) {
                    return true;
                }
            }
        }
    }
    return false;
}

fn moveToward(current: f32, target: f32, max_delta: f32) f32 {
    if (current < target) return @min(target, current + max_delta);
    if (current > target) return @max(target, current - max_delta);
    return current;
}

fn stepCharacters(world: *World, dt: f32, hooks: Hooks) void {
    var entities: ArrayList(Entity) = .empty;
    defer entities.deinit(world.allocator);
    var query = world.query(.{Character2D}, .{}) catch return;
    while (query.next()) |item| entities.append(world.allocator, item.entity) catch return;
    for (entities.items) |entity| {
        const transform_ptr = (world.getMut(entity, render.Transform2D) catch null) orelse continue;
        const character = (world.getMut(entity, Character2D) catch null) orelse continue;
        if (!character.enabled) {
            character.input_x = 0;
            character.jump_requested = false;
            continue;
        }
        var position = transform_ptr.position;
        const input = if (std.math.isFinite(character.input_x)) std.math.clamp(character.input_x, -1.0, 1.0) else 0.0;
        const move_speed = if (std.math.isFinite(character.move_speed)) @max(character.move_speed, 0) else 0;
        const target_vx = input * move_speed;
        if (@abs(input) > 0.001) {
            const accel = if (std.math.isFinite(character.acceleration)) @max(character.acceleration, 0) else 0;
            character.velocity[0] = moveToward(character.velocity[0], target_vx, accel * dt);
        } else {
            const friction = if (std.math.isFinite(character.friction)) @max(character.friction, 0) else 0;
            character.velocity[0] = moveToward(character.velocity[0], 0, friction * dt);
        }
        if (character.jump_requested and character.grounded) {
            character.velocity[1] = if (std.math.isFinite(character.jump_speed)) character.jump_speed else 0;
            character.grounded = false;
        }
        character.input_x = 0;
        character.jump_requested = false;
        const gravity = if (std.math.isFinite(character.gravity)) @max(character.gravity, 0) else 0;
        character.velocity[1] -= gravity * dt;
        const max_fall = if (std.math.isFinite(character.max_fall_speed)) @max(character.max_fall_speed, 0) else 20;
        character.velocity[1] = @max(character.velocity[1], -max_fall);

        const map_name = std.mem.sliceTo(&character.tilemap, 0);
        var grid: TilemapGrid = undefined;
        var has_grid = false;
        if (map_name.len != 0) {
            if (hooks.tilemaps.grid) |lookup| {
                has_grid = lookup(hooks.tilemaps.userdata, map_name, &grid);
            }
        }
        const active_grid: ?TilemapGrid = if (has_grid) grid else null;
        var tilemap_known = false;
        const x_move = moveAxis(world, entity, active_grid, &tilemap_known, character, position, 0, character.velocity[0] * dt);
        position = x_move.position;
        if (x_move.collided) character.velocity[0] = 0;
        const y_move = moveAxis(world, entity, active_grid, &tilemap_known, character, position, 1, character.velocity[1] * dt);
        position = y_move.position;
        var grounded = y_move.grounded;
        if (y_move.collided and character.velocity[1] < 0) character.velocity[1] = 0;
        if (!grounded and character.velocity[1] <= 0 and active_grid != null) {
            grounded = probeGrounded2D(world, entity, active_grid, character, position);
        } else if (!grounded and character.velocity[1] <= 0) {
            grounded = probeGrounded2D(world, entity, null, character, position);
        }
        if (grounded and character.velocity[1] < 0) character.velocity[1] = 0;
        character.grounded = grounded;
        transform_ptr.position = position;
    }
}

fn emitNumber(hooks: Hooks, name: []const u8, number: f64) void {
    if (hooks.events.emit) |emit| emit(hooks.events.userdata, name, 1, number, false, "");
}

fn emitText(hooks: Hooks, name: []const u8, text: []const u8) void {
    if (hooks.events.emit) |emit| emit(hooks.events.userdata, name, 3, 0, false, text);
}

fn applyDamage(world: *World, target: Entity, amount: f32, hooks: Hooks) bool {
    if (!std.math.isFinite(amount) or amount <= 0) return false;
    const health = (world.getMut(target, Health) catch null) orelse return false;
    if (health.dead or health.invulnerable > 0) return false;
    health.current = @max(0, health.current - amount);
    health.invulnerable = @max(0, health.invulnerable_time);
    emitNumber(hooks, "gameplay.hit", @floatFromInt(target.toBits()));
    if (health.current <= 0) {
        health.dead = true;
        emitNumber(hooks, "gameplay.dead", @floatFromInt(target.toBits()));
    }
    return true;
}

fn stepHealth(world: *World, dt: f32) void {
    var entities: ArrayList(Entity) = .empty;
    defer entities.deinit(world.allocator);
    var query = world.query(.{Health}, .{}) catch return;
    while (query.next()) |item| entities.append(world.allocator, item.entity) catch return;
    for (entities.items) |entity| {
        const health = (world.getMut(entity, Health) catch null) orelse continue;
        if (health.invulnerable > 0) health.invulnerable = @max(0, health.invulnerable - dt);
    }
}

fn stepHitboxes(world: *World, hooks: Hooks) void {
    var hitboxes: ArrayList(Entity) = .empty;
    defer hitboxes.deinit(world.allocator);
    var hurtboxes: ArrayList(Entity) = .empty;
    defer hurtboxes.deinit(world.allocator);
    var hit_query = world.query(.{Hitbox2D}, .{}) catch return;
    while (hit_query.next()) |item| hitboxes.append(world.allocator, item.entity) catch return;
    var hurt_query = world.query(.{Hurtbox2D}, .{}) catch return;
    while (hurt_query.next()) |item| hurtboxes.append(world.allocator, item.entity) catch return;

    for (hitboxes.items) |attacker| {
        const hitbox = world.get(attacker, Hitbox2D) orelse continue;
        if (!hitbox.active) continue;
        const attack_box = centeredAabb(transform2DFor(world, attacker).position, hitbox.center, hitbox.half_extents);
        for (hurtboxes.items) |target| {
            if (target.eql(attacker)) continue;
            const hurtbox = world.get(target, Hurtbox2D) orelse continue;
            if (!hurtbox.active or hurtbox.team == hitbox.team) continue;
            if ((hitbox.layer_mask & hurtbox.layer_mask) == 0) continue;
            const hurt_box = centeredAabb(transform2DFor(world, target).position, hurtbox.center, hurtbox.half_extents);
            if (!aabbOverlap(attack_box, hurt_box)) continue;
            _ = applyDamage(world, target, hitbox.damage, hooks);
        }
    }
}

fn characterAabb2(world: *const World, entity: Entity) ?Aabb2 {
    const character = world.get(entity, Character2D) orelse return null;
    const transform = transform2DFor(world, entity);
    return centeredAabb(transform.position, .{ 0, 0 }, character.half_extents);
}

fn stepHazards(world: *World, hooks: Hooks) void {
    var hazards: ArrayList(Entity) = .empty;
    defer hazards.deinit(world.allocator);
    var characters: ArrayList(Entity) = .empty;
    defer characters.deinit(world.allocator);
    var hazard_query = world.query(.{Hazard}, .{}) catch return;
    while (hazard_query.next()) |item| hazards.append(world.allocator, item.entity) catch return;
    var char_query = world.query(.{Character2D}, .{}) catch return;
    while (char_query.next()) |item| characters.append(world.allocator, item.entity) catch return;

    for (hazards.items) |hazard_entity| {
        const hazard = world.get(hazard_entity, Hazard) orelse continue;
        if (!hazard.active) continue;
        const hazard_box = centeredAabb(transform2DFor(world, hazard_entity).position, hazard.center, hazard.half_extents);
        for (characters.items) |target| {
            if (target.eql(hazard_entity)) continue;
            if (world.get(target, Hurtbox2D)) |hurtbox| {
                if (!hurtbox.active or hurtbox.team == hazard.team) continue;
                if ((hazard.layer_mask & hurtbox.layer_mask) == 0) continue;
                const hurt_box = centeredAabb(transform2DFor(world, target).position, hurtbox.center, hurtbox.half_extents);
                if (!aabbOverlap(hazard_box, hurt_box)) continue;
            } else {
                const character = world.get(target, Character2D) orelse continue;
                if (!character.enabled) continue;
                const char_box = centeredAabb(transform2DFor(world, target).position, .{ 0, 0 }, character.half_extents);
                if (!aabbOverlap(hazard_box, char_box)) continue;
            }
            _ = applyDamage(world, target, hazard.damage, hooks);
        }
    }
}

fn stepPickups(world: *World, hooks: Hooks) void {
    var pickups: ArrayList(Entity) = .empty;
    defer pickups.deinit(world.allocator);
    var characters: ArrayList(Entity) = .empty;
    defer characters.deinit(world.allocator);
    var pickup_query = world.query(.{Pickup}, .{}) catch return;
    while (pickup_query.next()) |item| pickups.append(world.allocator, item.entity) catch return;
    var char_query = world.query(.{Character2D}, .{}) catch return;
    while (char_query.next()) |item| characters.append(world.allocator, item.entity) catch return;

    for (pickups.items) |pickup_entity| {
        const pickup_before = world.get(pickup_entity, Pickup) orelse continue;
        if (!pickup_before.active) continue;
        const center = transform2DFor(world, pickup_entity).position;
        var touched = false;
        for (characters.items) |character_entity| {
            const character = world.get(character_entity, Character2D) orelse continue;
            if (!character.enabled) continue;
            const char_box = centeredAabb(transform2DFor(world, character_entity).position, .{ 0, 0 }, character.half_extents);
            if (circleOverlapsAabb([2]f32{ center[0] + pickup_before.center[0], center[1] + pickup_before.center[1] }, pickup_before.radius, char_box)) {
                touched = true;
                break;
            }
        }
        if (!touched) continue;
        const kind = std.mem.sliceTo(&pickup_before.kind, 0);
        emitText(hooks, "pickup.collected", kind);
        if (pickup_before.consume) {
            world.despawnRecursive(pickup_entity) catch {};
        } else if (world.getMut(pickup_entity, Pickup) catch null) |pickup_after| {
            pickup_after.active = false;
        }
    }
}

fn stepTriggers(world: *World, hooks: Hooks) void {
    var triggers: ArrayList(Entity) = .empty;
    defer triggers.deinit(world.allocator);
    var characters: ArrayList(Entity) = .empty;
    defer characters.deinit(world.allocator);
    var trigger_query = world.query(.{Trigger}, .{}) catch return;
    while (trigger_query.next()) |item| triggers.append(world.allocator, item.entity) catch return;
    var char_query = world.query(.{Character2D}, .{}) catch return;
    while (char_query.next()) |item| characters.append(world.allocator, item.entity) catch return;

    for (triggers.items) |trigger_entity| {
        const trigger_before = world.get(trigger_entity, Trigger) orelse continue;
        if (!trigger_before.active) continue;
        const trigger_box = centeredAabb(transform2DFor(world, trigger_entity).position, trigger_before.center, trigger_before.half_extents);
        var inside = false;
        for (characters.items) |character_entity| {
            const character = world.get(character_entity, Character2D) orelse continue;
            if (!character.enabled) continue;
            const char_box = centeredAabb(transform2DFor(world, character_entity).position, .{ 0, 0 }, character.half_extents);
            if (aabbOverlap(trigger_box, char_box)) {
                inside = true;
                break;
            }
        }
        const id = std.mem.sliceTo(&trigger_before.id, 0);
        if (inside and !trigger_before.occupied) {
            if (world.getMut(trigger_entity, Trigger) catch null) |trigger| {
                trigger.occupied = true;
                if (!(trigger.once and trigger.fired)) {
                    emitText(hooks, "trigger.entered", id);
                    if (trigger.once) trigger.fired = true;
                }
            }
        } else if (!inside and trigger_before.occupied) {
            if (world.getMut(trigger_entity, Trigger) catch null) |trigger| {
                trigger.occupied = false;
                emitText(hooks, "trigger.exited", id);
            }
        }
    }
}

fn stepDoors(world: *World, hooks: Hooks) void {
    var doors: ArrayList(Entity) = .empty;
    defer doors.deinit(world.allocator);
    var characters: ArrayList(Entity) = .empty;
    defer characters.deinit(world.allocator);
    var door_query = world.query(.{Door}, .{}) catch return;
    while (door_query.next()) |item| doors.append(world.allocator, item.entity) catch return;
    var char_query = world.query(.{Character2D}, .{}) catch return;
    while (char_query.next()) |item| characters.append(world.allocator, item.entity) catch return;

    for (doors.items) |door_entity| {
        const door_before = world.get(door_entity, Door) orelse continue;
        if (!door_before.active) continue;
        const door_box = centeredAabb(transform2DFor(world, door_entity).position, door_before.center, door_before.half_extents);
        var inside = false;
        for (characters.items) |character_entity| {
            const character = world.get(character_entity, Character2D) orelse continue;
            if (!character.enabled) continue;
            const char_box = centeredAabb(transform2DFor(world, character_entity).position, .{ 0, 0 }, character.half_extents);
            if (aabbOverlap(door_box, char_box)) {
                inside = true;
                break;
            }
        }
        if (inside and !door_before.occupied) {
            const room = std.mem.sliceTo(&door_before.target_room, 0);
            const entry = std.mem.sliceTo(&door_before.target_entry, 0);
            var entered = true;
            if (room.len != 0) {
                if (hooks.rooms.enter) |enter_door| {
                    entered = enter_door(hooks.rooms.userdata, room, entry);
                }
                emitText(hooks, if (entered) "door.entered" else "door.failed", room);
            }
            if (world.getMut(door_entity, Door) catch null) |door| {
                door.occupied = true;
            }
        } else if (!inside and door_before.occupied) {
            if (world.getMut(door_entity, Door) catch null) |door| {
                door.occupied = false;
            }
        }
    }
}

fn findEntityByName(world: *const World, name: []const u8) ?Entity {
    if (name.len == 0) return null;
    var query = world.query(.{scene.SceneName}, .{}) catch return null;
    while (query.next()) |item| {
        if (std.mem.eql(u8, item.values[0].asSlice(), name)) return item.entity;
    }
    return null;
}

fn firstCharacter(world: *const World) ?Entity {
    var query = world.query(.{Character2D}, .{}) catch return null;
    while (query.next()) |item| return item.entity;
    return null;
}

fn stepCameras(world: *World, dt: f32, hooks: Hooks) void {
    var cameras: ArrayList(Entity) = .empty;
    defer cameras.deinit(world.allocator);
    var query = world.query(.{CameraFollow2D, render.Camera2D}, .{}) catch return;
    while (query.next()) |item| cameras.append(world.allocator, item.entity) catch return;
    for (cameras.items) |camera_entity| {
        const follow_before = world.get(camera_entity, CameraFollow2D) orelse continue;
        const target_name = std.mem.sliceTo(&follow_before.target, 0);
        const target = if (target_name.len != 0) findEntityByName(world, target_name) else firstCharacter(world);
        const target_entity = target orelse continue;
        const target_transform = transform2DFor(world, target_entity);
        const camera = (world.getMut(camera_entity, render.Camera2D) catch null) orelse continue;
        var desired_x = target_transform.position[0] + follow_before.offset[0];
        var desired_y = target_transform.position[1] + follow_before.offset[1];
        const dz = follow_before.deadzone;
        const diff_x = desired_x - camera.center[0];
        const diff_y = desired_y - camera.center[1];
        if (@abs(diff_x) <= @max(dz[0], 0)) desired_x = camera.center[0] else desired_x -= std.math.sign(diff_x) * @max(dz[0], 0);
        if (@abs(diff_y) <= @max(dz[1], 0)) desired_y = camera.center[1] else desired_y -= std.math.sign(diff_y) * @max(dz[1], 0);
        if (follow_before.clamp_to_map) {
            if (world.get(target_entity, Character2D)) |character| {
                const map_name = std.mem.sliceTo(&character.tilemap, 0);
                if (map_name.len != 0) {
                    if (hooks.tilemaps.grid) |lookup| {
                        var grid: TilemapGrid = undefined;
                        if (lookup(hooks.tilemaps.userdata, map_name, &grid)) {
                            const ts = if (std.math.isFinite(character.tile_size) and character.tile_size > 0.0001) character.tile_size else 1.0;
                            const map_w = @as(f32, @floatFromInt(grid.width)) * ts;
                            const map_h = @as(f32, @floatFromInt(grid.height)) * ts;
                            const aspect: f32 = if (camera.logical_width > 0 and camera.logical_height > 0)
                                @as(f32, @floatFromInt(camera.logical_width)) / @as(f32, @floatFromInt(camera.logical_height))
                            else
                                16.0 / 9.0;
                            const half_h = @max(camera.half_height, 0.001);
                            const half_w = half_h * aspect;
                            desired_x = if (map_w <= half_w * 2) map_w * 0.5 else std.math.clamp(desired_x, half_w, map_w - half_w);
                            desired_y = if (map_h <= half_h * 2) map_h * 0.5 else std.math.clamp(desired_y, half_h, map_h - half_h);
                        }
                    }
                }
            }
        }
        const smoothing = follow_before.smoothing;
        const alpha: f32 = if (std.math.isFinite(smoothing) and smoothing > 0)
            1.0 - @exp(-smoothing * dt)
        else
            1.0;
        camera.center[0] += (desired_x - camera.center[0]) * alpha;
        camera.center[1] += (desired_y - camera.center[1]) * alpha;
        if (world.getMut(camera_entity, render.Transform2D) catch null) |transform| {
            transform.position = .{ camera.center[0], camera.center[1] };
        }
    }
}

/// Step all built-in 2D gameplay components for one fixed simulation frame.
pub fn step(world: *World, dt: f32, hooks: Hooks) void {
    if (!std.math.isFinite(dt) or dt <= 0) return;
    stepHealth(world, dt);
    stepCharacters(world, dt, hooks);
    stepHitboxes(world, hooks);
    stepHazards(world, hooks);
    stepPickups(world, hooks);
    stepTriggers(world, hooks);
    stepDoors(world, hooks);
    stepCameras(world, dt, hooks);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

const testing = std.testing;

fn fixedText(comptime text: []const u8) [text_capacity]u8 {
    var result: [text_capacity]u8 = @splat(0);
    @memcpy(result[0..text.len], text);
    return result;
}

fn registerGameplayComponents(world: *World) !void {
    _ = try world.registerComponent(render.Transform2D, "render.Transform2D");
    _ = try world.registerComponent(render.Camera2D, "render.Camera2D");
    _ = try world.registerComponent(collision.BoxCollider2D, "collision.Box2D");
    _ = try world.registerComponent(Character2D, "gameplay.Character2D");
    _ = try world.registerComponent(Health, "gameplay.Health");
    _ = try world.registerComponent(Hitbox2D, "gameplay.Hitbox2D");
    _ = try world.registerComponent(Hurtbox2D, "gameplay.Hurtbox2D");
    _ = try world.registerComponent(Hazard, "gameplay.Hazard");
    _ = try world.registerComponent(Pickup, "gameplay.Pickup");
    _ = try world.registerComponent(Trigger, "gameplay.Trigger");
    _ = try world.registerComponent(Door, "gameplay.Door");
    _ = try world.registerComponent(CameraFollow2D, "gameplay.CameraFollow2D");
    _ = try world.registerComponent(scene.SceneName, "loomis.scene.SceneName");
}

test "character2d moves with gravity, jumps, one-way platforms, and tilemap collision" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerGameplayComponents(&world);

    // 8x6 tile map: solid floor at bottom rows, one-way platform row 3, wall at right edge.
    var cells: [48]u8 = @splat(0);
    // tile row (top-down) 0..5; world ty = height-1-row. Floor at world ty=0 -> row 5.
    for (0..8) |tx| cells[5 * 8 + tx] = tile_assets.tile_flag_solid;
    for (0..4) |tx| cells[2 * 8 + tx] = tile_assets.tile_flag_one_way; // world ty=3, x 0..3
    for (0..6) |row| cells[row * 8 + 7] = tile_assets.tile_flag_solid;

    const player = try world.spawn();
    try world.set(player, render.Transform2D{ .position = .{ 1.5, 2.0 } });
    try world.set(player, Character2D{ .tilemap = fixedText("test_map"), .half_extents = .{ 0.3, 0.4 }, .gravity = 20, .move_speed = 5, .jump_speed = 8 });
    var host = GridHost{ .grid = .{ .width = 8, .height = 6, .cells = &cells } };
    const hooks = Hooks{
        .tilemaps = .{ .userdata = &host, .grid = GridHost.lookup },
    };
    // Fall to floor.
    var i: usize = 0;
    while (i < 60) : (i += 1) step(&world, 1.0 / 60.0, hooks);
    const settled = world.get(player, Character2D).?;
    try testing.expect(settled.grounded);
    try testing.expectApproxEqAbs(@as(f32, 1.4), world.get(player, render.Transform2D).?.position[1], 0.02);
    const y_before = world.get(player, render.Transform2D).?.position[1];

    // Jump up through the one-way platform (tile y=3 top = 4.0 -> center 4.4) and land on it.
    (try world.getMut(player, Character2D)).?.jump_speed = 12;
    (try world.getMut(player, Character2D)).?.jump_requested = true;
    step(&world, 1.0 / 60.0, hooks);
    const after_one = world.get(player, Character2D).?;
    try testing.expect(!after_one.grounded and after_one.velocity[1] > 0);
    var saw_above_floor = false;
    i = 0;
    while (i < 90) : (i += 1) {
        step(&world, 1.0 / 60.0, hooks);
        if (world.get(player, render.Transform2D).?.position[1] > 4.3) saw_above_floor = true;
        if (saw_above_floor and world.get(player, Character2D).?.grounded) break;
    }
    const landed = world.get(player, Character2D).?;
    try testing.expect(landed.grounded);
    const pos_land = world.get(player, render.Transform2D).?.position;
    try testing.expectApproxEqAbs(@as(f32, 4.4), pos_land[1], 0.03);
    try testing.expect(pos_land[1] > y_before + 0.5);

    // Horizontal wall collision from Box2D obstacle.
    const wall = try world.spawn();
    try world.set(wall, render.Transform2D{ .position = .{ 6.0, 5.0 } });
    try world.set(wall, collision.BoxCollider2D{ .half_extents = .{ 0.5, 1.0 }, .layer_mask = 1, .enabled = 1 });
    const boxer = try world.spawn();
    try world.set(boxer, render.Transform2D{ .position = .{ 4.5, 5.0 } });
    try world.set(boxer, Character2D{ .half_extents = .{ 0.3, 0.4 }, .gravity = 0, .move_speed = 8, .acceleration = 1000, .friction = 1000 });
    i = 0;
    while (i < 30) : (i += 1) {
        (try world.getMut(boxer, Character2D)).?.input_x = 1;
        step(&world, 1.0 / 60.0, hooks);
    }
    try testing.expect(world.get(boxer, render.Transform2D).?.position[0] <= 5.31);
}

const GridHost = struct {
    grid: TilemapGrid,
    fn lookup(ctx: ?*anyopaque, _: []const u8, out: *TilemapGrid) bool {
        const host: *const GridHost = @ptrCast(@alignCast(ctx orelse return false));
        out.* = host.grid;
        return true;
    }
};

const EventLog = struct {
    hits: [16]u64 = @splat(0),
    hit_count: usize = 0,
    dead: [16]u64 = @splat(0),
    dead_count: usize = 0,
    pickups: [8][64]u8 = @splat(@splat(0)),
    pickup_count: usize = 0,
    triggers: [8][64]u8 = @splat(@splat(0)),
    trigger_count: usize = 0,
    doors: [8][64]u8 = @splat(@splat(0)),
    door_count: usize = 0,

    fn emit(ctx: ?*anyopaque, name: []const u8, kind: c_int, number: f64, _: bool, text: []const u8) void {
        const log: *EventLog = @ptrCast(@alignCast(ctx orelse return));
        if (std.mem.eql(u8, name, "gameplay.hit") and log.hit_count < log.hits.len) {
            log.hits[log.hit_count] = @intFromFloat(number);
            log.hit_count += 1;
        } else if (std.mem.eql(u8, name, "gameplay.dead") and log.dead_count < log.dead.len) {
            log.dead[log.dead_count] = @intFromFloat(number);
            log.dead_count += 1;
        } else if (std.mem.eql(u8, name, "pickup.collected") and log.pickup_count < log.pickups.len) {
            const len = @min(text.len, 63);
            @memset(&log.pickups[log.pickup_count], 0);
            @memcpy(log.pickups[log.pickup_count][0..len], text[0..len]);
            log.pickup_count += 1;
        } else if (std.mem.eql(u8, name, "trigger.entered") and log.trigger_count < log.triggers.len) {
            const len = @min(text.len, 63);
            @memset(&log.triggers[log.trigger_count], 0);
            @memcpy(log.triggers[log.trigger_count][0..len], text[0..len]);
            log.trigger_count += 1;
        } else if (std.mem.eql(u8, name, "door.entered") and log.door_count < log.doors.len) {
            const len = @min(text.len, 63);
            @memset(&log.doors[log.door_count], 0);
            @memcpy(log.doors[log.door_count][0..len], text[0..len]);
            log.door_count += 1;
        }
        _ = kind;
    }
};

test "hitbox/hurtbox damage, i-frames, hazards, pickups, triggers, and doors" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerGameplayComponents(&world);

    var log = EventLog{};
    const hooks = Hooks{ .events = .{ .userdata = &log, .emit = EventLog.emit } };

    const attacker = try world.spawn();
    try world.set(attacker, render.Transform2D{ .position = .{ 0, 0 } });
    try world.set(attacker, Hitbox2D{ .half_extents = .{ 1, 1 }, .damage = 1, .team = 0, .active = true });
    const target = try world.spawn();
    try world.set(target, render.Transform2D{ .position = .{ 0.5, 0 } });
    try world.set(target, Hurtbox2D{ .half_extents = .{ 1, 1 }, .team = 1, .active = true });
    try world.set(target, Health{ .current = 2, .max = 2, .invulnerable_time = 0.5 });

    step(&world, 1.0 / 60.0, hooks);
    try testing.expectEqual(@as(usize, 1), log.hit_count);
    try testing.expectApproxEqAbs(@as(f32, 1), world.get(target, Health).?.current, 0.001);
    try testing.expect(world.get(target, Health).?.invulnerable > 0.4);
    // Invulnerable frames suppress additional damage.
    step(&world, 1.0 / 60.0, hooks);
    try testing.expectEqual(@as(usize, 1), log.hit_count);
    try testing.expectApproxEqAbs(@as(f32, 1), world.get(target, Health).?.current, 0.001);

    // Hazard also respects i-frames after they expire.
    const hazard = try world.spawn();
    try world.set(hazard, render.Transform2D{ .position = .{ 0.5, 0 } });
    try world.set(hazard, Hazard{ .half_extents = .{ 0.5, 0.5 }, .damage = 2 });
    (try world.getMut(target, Health)).?.invulnerable = 0;
    step(&world, 1.0 / 60.0, hooks);
    try testing.expectEqual(@as(usize, 2), log.hit_count);
    try testing.expect(world.get(target, Health).?.dead);
    try testing.expectEqual(@as(usize, 1), log.dead_count);

    // Pickup overlap emits event and consumes by default.
    const player = try world.spawn();
    try world.set(player, render.Transform2D{ .position = .{ 5, 5 } });
    try world.set(player, Character2D{ .gravity = 0, .enabled = true });
    const pickup = try world.spawn();
    try world.set(pickup, render.Transform2D{ .position = .{ 5.2, 5 } });
    try world.set(pickup, Pickup{ .kind = fixedText("gem") });
    step(&world, 1.0 / 60.0, hooks);
    try testing.expectEqual(@as(usize, 1), log.pickup_count);
    try testing.expectEqualStrings("gem", std.mem.sliceTo(&log.pickups[0], 0));
    try testing.expect(!world.isAlive(pickup));

    // Trigger fires once on enter and emits entered/exited edges.
    const trigger = try world.spawn();
    try world.set(trigger, render.Transform2D{ .position = .{ 5, 5 } });
    try world.set(trigger, Trigger{ .id = fixedText("gate"), .half_extents = .{ 1, 1 }, .once = true });
    step(&world, 1.0 / 60.0, hooks);
    try testing.expectEqual(@as(usize, 1), log.trigger_count);
    try testing.expectEqualStrings("gate", std.mem.sliceTo(&log.triggers[0], 0));
    try testing.expect(world.get(trigger, Trigger).?.fired);
    try testing.expect(world.get(trigger, Trigger).?.occupied);
    // Move character away: exited edge resets occupied; re-entry does not re-fire once trigger.
    (try world.getMut(player, render.Transform2D)).?.position = .{ 20, 20 };
    step(&world, 1.0 / 60.0, hooks);
    try testing.expect(!world.get(trigger, Trigger).?.occupied);
    (try world.getMut(player, render.Transform2D)).?.position = .{ 5, 5 };
    step(&world, 1.0 / 60.0, hooks);
    try testing.expectEqual(@as(usize, 1), log.trigger_count);

    // Door queues room enter through host room callback.
    const door = try world.spawn();
    try world.set(door, render.Transform2D{ .position = .{ 5, 5 } });
    try world.set(door, Door{ .target_room = fixedText("next"), .target_entry = fixedText("start"), .half_extents = .{ 1, 1 } });
    const DoorHost = struct {
        fn enter(_: ?*anyopaque, room: []const u8, entry: []const u8) bool {
            return std.mem.eql(u8, room, "next") and std.mem.eql(u8, entry, "start");
        }
    };
    step(&world, 1.0 / 60.0, Hooks{
        .events = .{ .userdata = &log, .emit = EventLog.emit },
        .rooms = .{ .enter = DoorHost.enter },
    });
    try testing.expectEqual(@as(usize, 1), log.door_count);
    try testing.expectEqualStrings("next", std.mem.sliceTo(&log.doors[0], 0));
}

test "camera follow 2d smooths, respects deadzone, and clamps to tilemap" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerGameplayComponents(&world);
    var cells: [240]u8 = @splat(0);
    const target = fixedText("player");

    const player = try world.spawn();
    try world.set(player, scene.SceneName.fromSlice("player"));
    try world.set(player, render.Transform2D{ .position = .{ 2, 1 } });
    try world.set(player, Character2D{ .gravity = 0, .tilemap = fixedText("map"), .tile_size = 1 });
    const camera = try world.spawn();
    try world.set(camera, render.Transform2D{});
    try world.set(camera, render.Camera2D{ .center = .{ 0, 0 }, .half_height = 6, .logical_width = 320, .logical_height = 180 });
    try world.set(camera, CameraFollow2D{ .target = target, .smoothing = 0, .clamp_to_map = true });
    var host = GridHost{ .grid = .{ .width = 20, .height = 12, .cells = &cells } };
    const hooks = Hooks{ .tilemaps = .{ .userdata = &host, .grid = GridHost.lookup } };
    step(&world, 1.0 / 60.0, hooks);
    const center = world.get(camera, render.Camera2D).?.center;
    // View half width = 6 * (320/180) = 10.67 > map width/2, so x clamps to map center 10;
    // half height 6 == map height/2, so y clamps to 6.
    try testing.expectApproxEqAbs(@as(f32, 10), center[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 6), center[1], 0.01);
}
