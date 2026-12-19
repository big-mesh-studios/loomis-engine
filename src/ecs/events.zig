//! Double-buffered event channels.
//!
//! Systems emit into the pending buffer and read the current buffer. `update` publishes the
//! pending batch for the next frame/step and discards the previously published one. Event
//! channels are plain values intended to live in a resource or alongside a schedule.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub fn Events(comptime T: type) type {
    return struct {
        const Self = @This();

        allocator: Allocator,
        current: ArrayList(T) = .empty,
        pending: ArrayList(T) = .empty,

        pub fn init(allocator: Allocator) Self {
            return .{ .allocator = allocator };
        }

        pub fn deinit(self: *Self) void {
            self.current.deinit(self.allocator);
            self.pending.deinit(self.allocator);
            self.* = undefined;
        }

        /// Queue an event for the next `update`.
        pub fn emit(self: *Self, event: T) error{OutOfMemory}!void {
            try self.pending.append(self.allocator, event);
        }

        /// Publish pending events. Call once per step at a defined point, before systems that
        /// read this channel. The previous batch is dropped.
        pub fn update(self: *Self) void {
            std.mem.swap(ArrayList(T), &self.current, &self.pending);
            self.pending.clearRetainingCapacity();
        }

        /// Events published by the most recent `update`.
        pub fn read(self: *const Self) []const T {
            return self.current.items;
        }

        pub fn pendingCount(self: *const Self) usize {
            return self.pending.items.len;
        }

        pub fn clear(self: *Self) void {
            self.current.clearRetainingCapacity();
            self.pending.clearRetainingCapacity();
        }
    };
}

const testing = std.testing;

test "event batches publish for one update and replace the previous batch" {
    var damage = Events(u32).init(testing.allocator);
    defer damage.deinit();

    try testing.expectEqual(@as(usize, 0), damage.read().len);
    try damage.emit(10);
    try damage.emit(20);
    try testing.expectEqual(@as(usize, 0), damage.read().len);
    try testing.expectEqual(@as(usize, 2), damage.pendingCount());

    damage.update();
    try testing.expectEqualSlices(u32, &.{ 10, 20 }, damage.read());
    try testing.expectEqual(@as(usize, 0), damage.pendingCount());

    damage.update();
    try testing.expectEqual(@as(usize, 0), damage.read().len);

    try damage.emit(30);
    damage.clear();
    damage.update();
    try testing.expectEqual(@as(usize, 0), damage.read().len);
}

test "event channel supports structured events and reuses allocations" {
    const Hit = struct { entity: u32, amount: f32 };
    var channel = Events(Hit).init(testing.allocator);
    defer channel.deinit();

    for (0..100) |index| {
        try channel.emit(.{ .entity = @intCast(index), .amount = 1.5 });
    }
    channel.update();
    try testing.expectEqual(@as(usize, 100), channel.read().len);
    try testing.expectEqual(@as(f32, 1.5), channel.read()[42].amount);
    channel.update();
    try testing.expectEqual(@as(usize, 0), channel.read().len);
}
