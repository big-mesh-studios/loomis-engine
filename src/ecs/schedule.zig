//! Deterministic, explicitly ordered system schedules.
//!
//! Systems are registered in the desired execution order and may declare named dependencies
//! that must already exist. Keeping ordering in code rather than in a hash map makes a frame
//! reproducible. Fixed-step and variable-step schedules will be separate `Schedule`
//! instances driven by the runtime loop; this module only owns ordered execution.

const std = @import("std");
const World = @import("world.zig").World;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const SystemFn = *const fn (*World) anyerror!void;

pub const ScheduleError = error{
    OutOfMemory,
    DuplicateSystem,
    UnknownDependency,
    InvalidName,
};

pub const AddOptions = struct {
    /// Systems that must already be registered. A dependency that has not been added is an
    /// error, so reordering registration cannot silently change results.
    after: []const []const u8 = &.{},
};

const System = struct {
    name: []const u8,
    run: SystemFn,
};

pub const Schedule = struct {
    allocator: Allocator,
    world: *World,
    systems: ArrayList(System) = .empty,

    pub fn init(allocator: Allocator, world: *World) Schedule {
        return .{ .allocator = allocator, .world = world };
    }

    pub fn deinit(self: *Schedule) void {
        self.systems.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn add(
        self: *Schedule,
        name: []const u8,
        execute: SystemFn,
        options: AddOptions,
    ) ScheduleError!void {
        if (name.len == 0) return error.InvalidName;
        if (self.indexOf(name) != null) return error.DuplicateSystem;
        for (options.after) |dependency| {
            if (self.indexOf(dependency) == null) return error.UnknownDependency;
        }
        try self.systems.append(self.allocator, .{ .name = name, .run = execute });
    }

    /// Run every system once in registration order. A system error stops the run; the
    /// caller decides whether to keep the partially advanced world.
    pub fn run(self: *Schedule) anyerror!void {
        for (self.systems.items) |system| {
            try system.run(self.world);
        }
    }

    pub fn systemCount(self: *const Schedule) usize {
        return self.systems.items.len;
    }

    fn indexOf(self: *const Schedule, name: []const u8) ?usize {
        for (self.systems.items, 0..) |system, index| {
            if (std.mem.eql(u8, system.name, name)) return index;
        }
        return null;
    }
};

const testing = std.testing;
const Sequence = struct { value: u32 };

fn appendOne(world: *World) anyerror!void {
    var query = try world.query(.{Sequence}, .{});
    while (query.next()) |item| {
        const mutable = (try world.getMut(item.entity, Sequence)).?;
        mutable.value = mutable.value * 10 + 1;
    }
}

fn appendTwo(world: *World) anyerror!void {
    var query = try world.query(.{Sequence}, .{});
    while (query.next()) |item| {
        const mutable = (try world.getMut(item.entity, Sequence)).?;
        mutable.value = mutable.value * 10 + 2;
    }
}

fn failingSystem(_: *World) anyerror!void {
    return error.DeliberateFailure;
}

test "systems run in registration order and observe earlier mutations" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Sequence, "test.Sequence");
    const entity = try world.spawn();
    try world.set(entity, Sequence{ .value = 0 });

    var schedule = Schedule.init(testing.allocator, &world);
    defer schedule.deinit();
    try schedule.add("one", appendOne, .{});
    try schedule.add("two", appendTwo, .{ .after = &.{"one"} });

    try schedule.run();
    try testing.expectEqual(@as(u32, 12), world.get(entity, Sequence).?.value);
    try schedule.run();
    try testing.expectEqual(@as(u32, 1212), world.get(entity, Sequence).?.value);
    try testing.expectEqual(@as(usize, 2), schedule.systemCount());
}

test "schedules reject duplicate names and unknown or forward dependencies" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    var schedule = Schedule.init(testing.allocator, &world);
    defer schedule.deinit();

    try schedule.add("one", appendOne, .{});
    try testing.expectError(error.DuplicateSystem, schedule.add("one", appendTwo, .{}));
    try testing.expectError(error.InvalidName, schedule.add("", appendTwo, .{}));
    try testing.expectError(error.UnknownDependency, schedule.add("two", appendTwo, .{ .after = &.{"missing"} }));
    try schedule.add("two", appendTwo, .{ .after = &.{"one"} });
    try testing.expectEqual(@as(usize, 2), schedule.systemCount());
}

test "system errors stop the schedule and propagate" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    var schedule = Schedule.init(testing.allocator, &world);
    defer schedule.deinit();

    try schedule.add("fail", failingSystem, .{});
    try testing.expectError(error.DeliberateFailure, schedule.run());
}
