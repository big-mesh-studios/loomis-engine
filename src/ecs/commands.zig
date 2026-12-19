//! Deferred structural and component mutations.
//!
//! Systems iterate read-only queries and queue changes here. A command buffer reserves
//! spawn handles immediately, so later commands in the same buffer can target them, but the
//! entities remain invisible until `apply` activates them. Applying the buffer is the safe
//! point between systems.

const std = @import("std");
const Entity = @import("entity.zig").Entity;
const ComponentId = @import("component.zig").ComponentId;
const world_mod = @import("world.zig");
const World = world_mod.World;
const Error = world_mod.Error;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

const SetOp = struct {
    target: Entity,
    component: ComponentId,
    bytes: []u8,
};

const RemoveOp = struct {
    target: Entity,
    component: ComponentId,
};

const ParentOp = struct {
    child: Entity,
    parent: Entity,
};

const Op = union(enum) {
    spawn: Entity,
    despawn: Entity,
    despawn_recursive: Entity,
    set_parent: ParentOp,
    clear_parent: Entity,
    set: SetOp,
    remove: RemoveOp,
};

pub const Commands = struct {
    allocator: Allocator,
    world: *World,
    ops: ArrayList(Op) = .empty,
    published: ArrayList(Entity) = .empty,

    pub fn init(allocator: Allocator, world: *World) Commands {
        return .{ .allocator = allocator, .world = world };
    }

    pub fn deinit(self: *Commands) void {
        // Never leak a reserved entity if a buffer is discarded without being applied.
        for (self.ops.items) |op| {
            switch (op) {
                .spawn => |entity| {
                    if (self.world.isReserved(entity)) self.world.cancelReserved(entity) catch {};
                },
                .set => |set_op| self.allocator.free(set_op.bytes),
                else => {},
            }
        }
        self.ops.deinit(self.allocator);
        self.published.deinit(self.allocator);
        self.* = undefined;
    }

    /// Reserve a new entity. It is visible once the buffer is applied.
    pub fn spawn(self: *Commands) Error!Entity {
        const entity = try self.world.reserveEntity();
        errdefer self.world.cancelReserved(entity) catch {};
        try self.ops.append(self.allocator, .{ .spawn = entity });
        return entity;
    }

    pub fn despawn(self: *Commands, entity: Entity) Error!void {
        try self.ops.append(self.allocator, .{ .despawn = entity });
    }

    pub fn despawnRecursive(self: *Commands, entity: Entity) Error!void {
        try self.ops.append(self.allocator, .{ .despawn_recursive = entity });
    }

    pub fn setParent(self: *Commands, child: Entity, parent: Entity) Error!void {
        try self.ops.append(self.allocator, .{ .set_parent = .{ .child = child, .parent = parent } });
    }

    pub fn clearParent(self: *Commands, child: Entity) Error!void {
        try self.ops.append(self.allocator, .{ .clear_parent = child });
    }

    /// Queue an upsert of a plain-data component. The value is copied now; the caller may
    /// let the original storage die before `apply`.
    pub fn set(self: *Commands, entity: Entity, value: anytype) Error!void {
        const T = @TypeOf(value);
        const component = try self.world.componentId(T);
        const bytes = try self.allocator.alloc(u8, @sizeOf(T));
        errdefer self.allocator.free(bytes);
        const src: [*]const u8 = @ptrCast(&value);
        @memcpy(bytes, src[0..@sizeOf(T)]);
        try self.ops.append(self.allocator, .{ .set = .{
            .target = entity,
            .component = component,
            .bytes = bytes,
        } });
    }

    pub fn remove(self: *Commands, entity: Entity, comptime T: type) Error!void {
        const component = try self.world.componentId(T);
        try self.ops.append(self.allocator, .{ .remove = .{
            .target = entity,
            .component = component,
        } });
    }

    /// Apply queued operations in order. On failure the remaining reservations are
    /// cancelled, queued payloads are freed, and the error is returned. Operations already
    /// applied before the failure are not rolled back; use a document/world transaction when
    /// all-or-nothing behaviour is needed.
    pub fn apply(self: *Commands) Error!void {
        self.published.clearRetainingCapacity();

        var spawn_count: usize = 0;
        for (self.ops.items) |op| {
            switch (op) {
                .spawn => spawn_count += 1,
                else => {},
            }
        }
        // Publish capacity is acquired before any mutation, so recording a successfully
        // activated spawn cannot fail partway through `apply`.
        try self.published.ensureTotalCapacity(self.allocator, spawn_count);

        var index: usize = 0;
        while (index < self.ops.items.len) : (index += 1) {
            const op = self.ops.items[index];
            const result: Error!void = switch (op) {
                .spawn => |entity| blk: {
                    self.world.activateReserved(entity) catch |err| break :blk err;
                    self.published.appendAssumeCapacity(entity);
                    break :blk {};
                },
                .despawn => |entity| self.world.despawn(entity),
                .despawn_recursive => |entity| self.world.despawnRecursive(entity),
                .set_parent => |parent_op| self.world.setParent(parent_op.child, parent_op.parent),
                .clear_parent => |entity| self.world.clearParent(entity),
                .set => |set_op| self.world.setWithId(
                    set_op.target,
                    set_op.component,
                    @ptrCast(set_op.bytes.ptr),
                ),
                .remove => |remove_op| blk: {
                    if (!self.world.isAlive(remove_op.target)) break :blk error.EntityDead;
                    _ = self.world.removeWithId(remove_op.target, remove_op.component) catch |err| break :blk err;
                    break :blk {};
                },
            };

            result catch |err| {
                cancelUnappliedReservations(self, index);
                self.freePayloads();
                self.ops.clearRetainingCapacity();
                return err;
            };
        }

        self.freePayloads();
        self.ops.clearRetainingCapacity();
    }

    /// Entities spawned by the most recent successful `apply`.
    pub fn spawned(self: *const Commands) []const Entity {
        return self.published.items;
    }

    fn freePayloads(self: *Commands) void {
        for (self.ops.items) |op| {
            switch (op) {
                .set => |set_op| self.allocator.free(set_op.bytes),
                else => {},
            }
        }
    }

    fn cancelUnappliedReservations(self: *Commands, failed_index: usize) void {
        var index = failed_index;
        while (index < self.ops.items.len) : (index += 1) {
            switch (self.ops.items[index]) {
                .spawn => |entity| {
                    if (self.world.isReserved(entity)) {
                        self.world.cancelReserved(entity) catch {};
                    }
                },
                else => {},
            }
        }
    }
};

const testing = std.testing;
const Position = struct { x: f32, y: f32 };
const Velocity = struct { x: f32, y: f32 };

test "commands reserve, populate, and publish entities at apply" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    _ = try world.registerComponent(Velocity, "test.Velocity");

    var commands = Commands.init(testing.allocator, &world);
    defer commands.deinit();

    const first = try commands.spawn();
    try commands.set(first, Position{ .x = 3, .y = 4 });
    const second = try commands.spawn();
    try commands.set(second, Position{ .x = 5, .y = 6 });
    try commands.set(second, Velocity{ .x = 1, .y = 0 });

    try testing.expect(!world.isAlive(first));
    try testing.expect(world.isReserved(first));
    try testing.expectEqual(@as(usize, 0), world.entityCount());

    try commands.apply();
    try testing.expect(world.isAlive(first));
    try testing.expect(world.isAlive(second));
    try testing.expectEqual(@as(usize, 2), world.entityCount());
    try testing.expectEqual(@as(f32, 3), world.get(first, Position).?.x);
    try testing.expectEqual(@as(f32, 6), world.get(second, Position).?.y);
    try testing.expectEqual(@as(f32, 1), world.get(second, Velocity).?.x);
    try testing.expectEqual(@as(usize, 2), commands.spawned().len);
    try testing.expect(commands.spawned()[0].eql(first));
}

test "commands mutate existing entities and respect operation order" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    _ = try world.registerComponent(Velocity, "test.Velocity");

    const entity = try world.spawn();
    try world.set(entity, Position{ .x = 1, .y = 1 });
    try world.set(entity, Velocity{ .x = 2, .y = 2 });

    var commands = Commands.init(testing.allocator, &world);
    defer commands.deinit();
    try commands.set(entity, Position{ .x = 10, .y = 20 });
    try commands.remove(entity, Velocity);
    // Last write wins because operations are applied in queue order.
    try commands.set(entity, Position{ .x = 30, .y = 40 });
    try commands.apply();

    try testing.expectEqual(@as(f32, 30), world.get(entity, Position).?.x);
    try testing.expect(!world.has(entity, Velocity));

    const temporary = try commands.spawn();
    try commands.set(temporary, Position{ .x = 1, .y = 1 });
    try commands.despawn(temporary);
    try commands.apply();
    try testing.expect(!world.isAlive(temporary));
    try testing.expectEqual(@as(usize, 1), world.entityCount());
}

test "dropping a command buffer releases unapplied reservations" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");

    var first_index: u32 = 0;
    {
        var commands = Commands.init(testing.allocator, &world);
        defer commands.deinit();
        const entity = try commands.spawn();
        try commands.set(entity, Position{ .x = 7, .y = 8 });
        first_index = entity.index;
        try testing.expect(world.isReserved(entity));
    }

    try testing.expectEqual(@as(usize, 0), world.entityCount());
    const replacement = try world.spawn();
    try testing.expectEqual(first_index, replacement.index);
    try testing.expectEqual(@as(usize, 1), world.entityCount());
}

test "apply failure cancels later reservations and clears the queue" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");

    const dead = try world.spawn();
    try world.despawn(dead);

    var commands = Commands.init(testing.allocator, &world);
    defer commands.deinit();
    const first = try commands.spawn();
    try commands.set(first, Position{ .x = 1, .y = 1 });
    try commands.set(dead, Position{ .x = 2, .y = 2 });
    const later = try commands.spawn();
    try commands.set(later, Position{ .x = 3, .y = 3 });

    try testing.expectError(error.EntityDead, commands.apply());
    // The spawn before the failure was applied, as documented.
    try testing.expect(world.isAlive(first));
    // The spawn after the failure must not remain reserved or become visible.
    try testing.expect(!world.isAlive(later));
    try testing.expect(!world.isReserved(later));
    try testing.expectEqual(@as(usize, 0), commands.ops.items.len);

    // The failed buffer is reusable.
    const retry = try commands.spawn();
    try commands.set(retry, Position{ .x = 4, .y = 4 });
    try commands.apply();
    try testing.expect(world.isAlive(retry));
}

test "commands apply hierarchy and recursive despawn at the safe point" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    const root = try world.spawn();
    const child = try world.spawn();
    const grandchild = try world.spawn();

    var commands = Commands.init(testing.allocator, &world);
    defer commands.deinit();
    try commands.setParent(child, root);
    try commands.setParent(grandchild, child);
    try testing.expect(world.parentOf(child) == null);
    try commands.apply();
    try testing.expect(world.parentOf(grandchild).?.eql(child));

    try commands.despawnRecursive(child);
    try testing.expect(world.isAlive(child));
    try commands.apply();
    try testing.expect(world.isAlive(root));
    try testing.expect(!world.isAlive(child));
    try testing.expect(!world.isAlive(grandchild));
    try testing.expectEqual(@as(usize, 0), world.childrenOf(root).len);
}
