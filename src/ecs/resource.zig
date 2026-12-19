//! World-level singleton values ("resources").
//!
//! Resources use the same plain-data rule as components. They are the place for clocks, input
//! snapshots, schedule configuration, and other owned state referenced by systems. Resources
//! have change timestamps but are not iterated by entity queries.

const std = @import("std");
const component = @import("component.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const ResourceId = enum(u32) {
    _,
};

pub const ResourceMeta = struct {
    id: ResourceId,
    name: []const u8,
    type_name: []const u8,
    size: usize,
    alignment: usize,
};

pub const Error = error{
    OutOfMemory,
    ResourceNotRegistered,
    ResourceNameInUse,
    ResourceTypeAlreadyRegistered,
    UnsupportedResource,
};

const ResourceSlot = struct {
    data: []u128,
    present: bool = false,
    changed_at: u64 = 0,
};

pub const Resources = struct {
    allocator: Allocator,
    metas: ArrayList(ResourceMeta) = .empty,
    slots: ArrayList(ResourceSlot) = .empty,
    by_name: std.StringHashMapUnmanaged(ResourceId) = .empty,
    by_type: std.StringHashMapUnmanaged(ResourceId) = .empty,

    pub fn init(allocator: Allocator) Resources {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Resources) void {
        for (self.slots.items) |slot| {
            if (slot.data.len != 0) self.allocator.free(slot.data);
        }
        self.slots.deinit(self.allocator);
        self.metas.deinit(self.allocator);
        self.by_name.deinit(self.allocator);
        self.by_type.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn register(self: *Resources, comptime T: type, name: []const u8) Error!ResourceId {
        comptime if (!component.isPlainData(T)) {
            @compileError("ECS resources must be plain data; use assets or handles for owned allocations: " ++ @typeName(T));
        };
        if (@sizeOf(T) == 0) return error.UnsupportedResource;
        if (@alignOf(T) > 16) return error.UnsupportedResource;

        const type_name = @typeName(T);
        if (self.by_type.get(type_name)) |existing| {
            if (std.mem.eql(u8, self.metas.items[@backingInt(existing)].name, name)) return existing;
            return error.ResourceTypeAlreadyRegistered;
        }
        if (self.by_name.contains(name)) return error.ResourceNameInUse;
        if (self.metas.items.len >= std.math.maxInt(u32)) return error.UnsupportedResource;

        const id: ResourceId = @fromBackingInt(@intCast(self.metas.items.len));
        const words = std.math.divCeil(usize, @sizeOf(T), @sizeOf(u128)) catch return error.OutOfMemory;
        const data = try self.allocator.alloc(u128, words);
        @memset(data, 0);
        errdefer self.allocator.free(data);

        try self.by_type.put(self.allocator, type_name, id);
        errdefer _ = self.by_type.remove(type_name);

        var name_inserted = false;
        if (!std.mem.eql(u8, name, type_name)) {
            try self.by_name.put(self.allocator, name, id);
            name_inserted = true;
        }
        errdefer if (name_inserted) {
            _ = self.by_name.remove(name);
        };

        try self.metas.append(self.allocator, .{
            .id = id,
            .name = name,
            .type_name = type_name,
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
        });
        errdefer _ = self.metas.pop();

        try self.slots.append(self.allocator, .{ .data = data });
        return id;
    }

    pub fn idFor(self: *const Resources, comptime T: type) ?ResourceId {
        return self.by_type.get(@typeName(T));
    }

    pub fn meta(self: *const Resources, id: ResourceId) *const ResourceMeta {
        return &self.metas.items[@backingInt(id)];
    }

    /// Insert or overwrite a resource and mark it changed at `tick`.
    pub fn insert(self: *Resources, value: anytype, tick: u64) Error!void {
        const T = @TypeOf(value);
        const id = self.idFor(T) orelse return error.ResourceNotRegistered;
        const slot = &self.slots.items[@backingInt(id)];
        const size = self.metas.items[@backingInt(id)].size;
        const dst: [*]u8 = @ptrCast(slot.data.ptr);
        const src: [*]const u8 = @ptrCast(&value);
        @memcpy(dst[0..size], src[0..size]);
        slot.present = true;
        slot.changed_at = tick;
    }

    pub fn get(self: *const Resources, comptime T: type) ?*const T {
        const id = self.idFor(T) orelse return null;
        const slot = &self.slots.items[@backingInt(id)];
        if (!slot.present) return null;
        return @ptrCast(@alignCast(slot.data.ptr));
    }

    /// Return a mutable pointer and mark the resource changed at `tick`.
    pub fn getMut(self: *Resources, comptime T: type, tick: u64) ?*T {
        const id = self.idFor(T) orelse return null;
        const slot = &self.slots.items[@backingInt(id)];
        if (!slot.present) return null;
        slot.changed_at = tick;
        return @ptrCast(@alignCast(slot.data.ptr));
    }

    pub fn remove(self: *Resources, comptime T: type) bool {
        const id = self.idFor(T) orelse return false;
        const slot = &self.slots.items[@backingInt(id)];
        const was_present = slot.present;
        slot.present = false;
        return was_present;
    }

    pub fn changedAt(self: *const Resources, comptime T: type) ?u64 {
        const id = self.idFor(T) orelse return null;
        const slot = &self.slots.items[@backingInt(id)];
        if (!slot.present) return null;
        return slot.changed_at;
    }

    pub fn count(self: *const Resources) usize {
        return self.metas.items.len;
    }
};

const testing = std.testing;
const Time = struct { delta_seconds: f32, elapsed_seconds: f64 };
const Score = struct { value: u32 };
const Unregistered = struct { value: u32 };

test "resource registration, insertion, mutation, and change timestamps" {
    var resources = Resources.init(testing.allocator);
    defer resources.deinit();

    const time_id = try resources.register(Time, "engine.Time");
    _ = try resources.register(Score, "game.Score");
    try testing.expectEqual(time_id, try resources.register(Time, "engine.Time"));

    try testing.expect(resources.get(Time) == null);
    try testing.expectError(error.ResourceNotRegistered, resources.insert(Unregistered{ .value = 1 }, 1));

    try resources.insert(Time{ .delta_seconds = 0.016, .elapsed_seconds = 0.016 }, 1);
    try testing.expectEqual(@as(u64, 1), resources.changedAt(Time).?);
    try testing.expectEqual(@as(f32, 0.016), resources.get(Time).?.delta_seconds);

    const mutable = resources.getMut(Time, 2).?;
    mutable.elapsed_seconds = 0.032;
    try testing.expectEqual(@as(u64, 2), resources.changedAt(Time).?);
    try testing.expect(resources.remove(Time));
    try testing.expect(!resources.remove(Time));
    try testing.expect(resources.get(Time) == null);
    try testing.expectEqual(@as(usize, 2), resources.count());
    try testing.expectEqualStrings("game.Score", resources.meta(resources.idFor(Score).?).name);
}

test "resource registration rejects conflicts" {
    var resources = Resources.init(testing.allocator);
    defer resources.deinit();
    _ = try resources.register(Time, "engine.Time");
    try testing.expectError(error.ResourceNameInUse, resources.register(Score, "engine.Time"));
    try testing.expectError(error.ResourceTypeAlreadyRegistered, resources.register(Time, "engine.OtherTime"));
}
