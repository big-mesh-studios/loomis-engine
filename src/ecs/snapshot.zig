//! Deterministic binary snapshots of ECS world state.
//!
//! Captured: entity-slot generations, live/reserved state, reflected component field values,
//! hierarchy parent links, present resources, and the world tick. Not captured: events and
//! external handles (asset tables, GPU resources); those belong to higher-level snapshot
//! sections.
//!
//! Restore requires the same logical component names to be registered in the destination
//! world. Components are matched by stable name and fields by field name/kind/size, so field
//! reordering or padding changes do not invalidate a snapshot. The destination must be empty.

const std = @import("std");
const component = @import("component.zig");
const resource = @import("resource.zig");
const world_mod = @import("world.zig");
const World = world_mod.World;
const Entity = @import("entity.zig").Entity;
const ComponentId = component.ComponentId;
const FieldMeta = component.FieldMeta;
const versioning = @import("../versioning.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const magic = "LMSNAP01";
pub const format_version: u32 = versioning.ecs_snapshot.current;

const Writer = struct {
    allocator: Allocator,
    bytes: ArrayList(u8) = .empty,

    fn deinit(self: *Writer) void {
        self.bytes.deinit(self.allocator);
    }

    fn raw(self: *Writer, data: []const u8) !void {
        try self.bytes.appendSlice(self.allocator, data);
    }

    fn writeU8(self: *Writer, value: u8) !void {
        try self.bytes.append(self.allocator, value);
    }

    fn writeU32(self: *Writer, value: u32) !void {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, value, .little);
        try self.raw(&buffer);
    }

    fn writeU64(self: *Writer, value: u64) !void {
        var buffer: [8]u8 = undefined;
        std.mem.writeInt(u64, &buffer, value, .little);
        try self.raw(&buffer);
    }

    fn writeString(self: *Writer, value: []const u8) !void {
        try self.writeU32(@intCast(value.len));
        try self.raw(value);
    }

    fn writeField(self: *Writer, meta: *const FieldMeta) !void {
        try self.writeString(meta.name);
        try self.writeU8(@backingInt(meta.kind));
        try self.writeU32(@intCast(meta.size));
    }

    fn writeValue(self: *Writer, field_meta: *const FieldMeta, value: component.Value) !void {
        switch (value) {
            .f32 => |number| try self.writeU32(@bitCast(number)),
            .f64 => |number| try self.writeU64(@bitCast(number)),
            .i64 => |number| try self.writeU64(@bitCast(number)),
            .u64 => |number| try self.writeU64(number),
            .boolean => |flag| try self.writeU8(if (flag) 1 else 0),
            .bytes => |data| {
                std.debug.assert(data.len == field_meta.size);
                try self.raw(data);
            },
        }
    }

    fn finish(self: *Writer) ![]u8 {
        return self.bytes.toOwnedSlice(self.allocator);
    }
};

const Reader = struct {
    bytes: []const u8,
    cursor: usize = 0,

    fn take(self: *Reader, length: usize) ![]const u8 {
        if (length > self.bytes.len - self.cursor) return error.CorruptSnapshot;
        const result = self.bytes[self.cursor .. self.cursor + length];
        self.cursor += length;
        return result;
    }

    fn readU8(self: *Reader) !u8 {
        return (try self.take(1))[0];
    }

    fn readU32(self: *Reader) !u32 {
        var buffer: [4]u8 = undefined;
        @memcpy(&buffer, try self.take(4));
        return std.mem.readInt(u32, &buffer, .little);
    }

    fn readU64(self: *Reader) !u64 {
        var buffer: [8]u8 = undefined;
        @memcpy(&buffer, try self.take(8));
        return std.mem.readInt(u64, &buffer, .little);
    }

    fn string(self: *Reader) ![]const u8 {
        const length = try self.readU32();
        return self.take(length);
    }

    fn value(self: *Reader, kind: component.FieldKind, size: usize) !component.Value {
        return switch (kind) {
            .f32 => .{ .f32 = @bitCast(try self.readU32()) },
            .f64 => .{ .f64 = @bitCast(try self.readU64()) },
            .i64 => .{ .i64 = @bitCast(try self.readU64()) },
            .u64 => .{ .u64 = try self.readU64() },
            .boolean => .{ .boolean = (try self.readU8()) != 0 },
            .bytes => .{ .bytes = try self.take(size) },
        };
    }
};

pub fn encode(allocator: Allocator, world: *const World) ![]u8 {
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();

    try writer.raw(magic);
    try writer.writeU32(format_version);
    try writer.writeU64(world.tick);

    try writer.writeU32(@intCast(world.slotCount()));
    for (0..world.slotCount()) |index| {
        const slot = world.slotState(index);
        try writer.writeU32(slot.generation);
        var flags: u8 = 0;
        if (slot.alive) flags |= 1;
        if (slot.reserved) flags |= 2;
        try writer.writeU8(flags);
    }

    var section_count: u32 = 0;
    for (world.components.items) |meta| {
        if (meta.runtime_only) continue;
        if (world.column(meta.id).len() != 0) section_count += 1;
    }
    try writer.writeU32(section_count);

    for (world.components.items) |meta| {
        if (meta.runtime_only) continue;
        const col = world.column(meta.id);
        if (col.len() == 0) continue;
        try writer.writeString(meta.name);
        try writer.writeU32(@intCast(meta.size));
        try writer.writeU32(@intCast(meta.fields.len));
        for (meta.fields) |*field| try writer.writeField(field);
        try writer.writeU32(@intCast(col.len()));

        for (0..col.len()) |dense_index| {
            const entity_index = col.entityIndexAt(dense_index);
            const entity = world.entityAtSlot(entity_index);
            try writer.writeU32(entity.index);
            try writer.writeU32(entity.generation);
            const raw_component = col.valuePtrConst(dense_index);
            for (meta.fields) |*field| {
                try writer.writeValue(field, component.readField(raw_component, field));
            }
        }
    }

    // Hierarchy is parent-grouped so each parent's child list preserves sibling order.
    // Parents are sorted by entity index to keep the byte stream deterministic.
    const parents = world.hierarchy.parents;
    var parent_entities: ArrayList(Entity) = .empty;
    defer parent_entities.deinit(allocator);
    var parent_iterator = parents.valueIterator();
    while (parent_iterator.next()) |parent| {
        var seen = false;
        for (parent_entities.items) |existing| {
            if (existing.eql(parent.*)) {
                seen = true;
                break;
            }
        }
        if (!seen) try parent_entities.append(allocator, parent.*);
    }
    std.mem.sort(Entity, parent_entities.items, {}, struct {
        fn lessThan(_: void, a: Entity, b: Entity) bool {
            return a.index < b.index;
        }
    }.lessThan);
    try writer.writeU32(@intCast(parent_entities.items.len));
    for (parent_entities.items) |parent| {
        try writer.writeU32(parent.index);
        try writer.writeU32(parent.generation);
        const children = world.hierarchy.childrenOf(parent);
        try writer.writeU32(@intCast(children.len));
        for (children) |child| {
            try writer.writeU32(child.index);
            try writer.writeU32(child.generation);
        }
    }

    var resources: ArrayList(resource.ResourceView) = .empty;
    defer resources.deinit(allocator);
    for (world.resources.metas.items) |meta| {
        if (world.resources.view(meta.id)) |present| try resources.append(allocator, present);
    }
    std.mem.sort(resource.ResourceView, resources.items, {}, struct {
        fn lessThan(_: void, a: resource.ResourceView, b: resource.ResourceView) bool {
            return std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.lessThan);
    try writer.writeU32(@intCast(resources.items.len));
    for (resources.items) |entry| {
        try writer.writeString(entry.name);
        try writer.writeU64(entry.changed_at);
        try writer.writeU32(@intCast(entry.bytes.len));
        try writer.raw(entry.bytes);
    }

    return writer.finish();
}

pub fn decode(allocator: Allocator, world: *World, bytes: []const u8) !void {
    var reader: Reader = .{ .bytes = bytes };

    if (!std.mem.eql(u8, try reader.take(magic.len), magic)) return error.BadSnapshotMagic;
    const version = try reader.readU32();
    if (!versioning.isSupported(.ecs_snapshot, version)) return error.UnsupportedSnapshotVersion;
    const saved_tick = try reader.readU64();

    const slot_count = try reader.readU32();
    const slots = try allocator.alloc(World.EntitySlotState, slot_count);
    defer allocator.free(slots);
    for (slots) |*slot| {
        slot.generation = try reader.readU32();
        const flags = try reader.readU8();
        slot.alive = (flags & 1) != 0;
        slot.reserved = (flags & 2) != 0;
        if (slot.alive and slot.reserved) return error.CorruptSnapshot;
    }
    try world.restoreEntitySlots(slots);
    // Restored components are recorded as changed at the restored tick; systems and tools
    // starting in the new world will see all loaded state on their first run.
    world.tick = saved_tick;

    const section_count = try reader.readU32();
    for (0..section_count) |_| {
        const component_name = try reader.string();
        const saved_size = try reader.readU32();
        const saved_field_count = try reader.readU32();

        const component_id = world.componentIdByName(component_name) orelse return error.UnknownSnapshotComponent;
        const meta = world.componentMeta(component_id);
        if (meta.runtime_only) return error.RuntimeOnlySnapshotComponent;

        const saved_fields = try allocator.alloc(FieldMeta, saved_field_count);
        defer allocator.free(saved_fields);
        for (saved_fields) |*field| {
            field.name = try reader.string();
            const kind_value = try reader.readU8();
            field.kind = std.enums.fromInt(component.FieldKind, kind_value) orelse return error.CorruptSnapshot;
            field.size = try reader.readU32();
            field.offset = 0;
        }

        const words = std.math.divCeil(usize, meta.size, @sizeOf(u128)) catch return error.CorruptSnapshot;
        const scratch = try allocator.alloc(u128, words);
        defer allocator.free(scratch);
        const component_bytes: [*]u8 = @ptrCast(scratch.ptr);

        const value_count = try reader.readU32();
        for (0..value_count) |_| {
            const entity: Entity = .{ .index = try reader.readU32(), .generation = try reader.readU32() };
            @memset(std.mem.sliceAsBytes(scratch), 0);

            // Decode in saved order and place into the currently registered field with the
            // same name. This permits field reordering and padding/layout changes.
            for (saved_fields) |*saved_field| {
                const decoded = try reader.value(saved_field.kind, saved_field.size);
                const registered_field = component.findField(meta.fields, saved_field.name) orelse {
                    return error.SnapshotFieldMismatch;
                };
                if (registered_field.kind != saved_field.kind or registered_field.size != saved_field.size) {
                    return error.SnapshotFieldMismatch;
                }
                component.writeField(component_bytes, registered_field, decoded) catch return error.SnapshotFieldMismatch;
            }
            try world.setWithId(entity, component_id, component_bytes);
        }
        _ = saved_size;
    }

    const parent_count = try reader.readU32();
    for (0..parent_count) |_| {
        const parent: Entity = .{ .index = try reader.readU32(), .generation = try reader.readU32() };
        const child_count = try reader.readU32();
        if (child_count > slot_count) return error.CorruptSnapshot;
        for (0..child_count) |_| {
            const child: Entity = .{ .index = try reader.readU32(), .generation = try reader.readU32() };
            try world.setParent(child, parent);
        }
    }

    const resource_count = try reader.readU32();
    world.resources.clearPresent();
    for (0..resource_count) |_| {
        const resource_name = try reader.string();
        const changed_at = try reader.readU64();
        const saved_size = try reader.readU32();
        const resource_bytes = try reader.take(saved_size);
        const resource_id = world.resources.idForName(resource_name) orelse return error.UnknownSnapshotResource;
        const meta = world.resources.meta(resource_id);
        if (meta.size != saved_size) return error.ResourceSizeMismatch;
        world.resources.restoreBytes(resource_id, resource_bytes, changed_at) catch return error.ResourceSizeMismatch;
    }

    if (reader.cursor != reader.bytes.len) return error.CorruptSnapshot;
    world.tick = saved_tick;
}

const testing = std.testing;

const Position = struct { x: f32, y: f32 };
const Health = struct { current: u32, alive: bool };

test "world snapshot round-trips slots, components, hierarchy, and tick" {
    var source = World.init(testing.allocator);
    defer source.deinit();
    _ = try source.registerComponent(Position, "test.Position");
    _ = try source.registerComponent(Health, "test.Health");

    const a = try source.spawn();
    const b = try source.spawn();
    const c = try source.spawn();
    const dead = try source.spawn();
    try source.set(a, Position{ .x = 1.5, .y = -2.0 });
    try source.set(b, Position{ .x = 3.0, .y = 4.0 });
    try source.set(b, Health{ .current = 75, .alive = true });
    try source.set(c, Health{ .current = 0, .alive = false });
    try source.setParent(b, a);
    try source.setParent(c, b);
    try source.despawn(dead);
    source.advanceTick();
    const saved_tick = source.tick;

    const bytes = try encode(testing.allocator, &source);
    defer testing.allocator.free(bytes);

    var restored = World.init(testing.allocator);
    defer restored.deinit();
    _ = try restored.registerComponent(Position, "test.Position");
    _ = try restored.registerComponent(Health, "test.Health");
    try decode(testing.allocator, &restored, bytes);

    try testing.expectEqual(saved_tick, restored.tick);
    try testing.expectEqual(source.slotCount(), restored.slotCount());
    try testing.expectEqual(source.entityCount(), restored.entityCount());
    try testing.expect(restored.isAlive(a));
    try testing.expect(restored.isAlive(b));
    try testing.expect(restored.isAlive(c));
    try testing.expect(!restored.isAlive(dead));
    try testing.expectEqual(@as(f32, 1.5), restored.get(a, Position).?.x);
    try testing.expectEqual(@as(f32, 4.0), restored.get(b, Position).?.y);
    try testing.expectEqual(@as(u32, 75), restored.get(b, Health).?.current);
    try testing.expect(!restored.get(c, Health).?.alive);
    try testing.expect(restored.parentOf(c).?.eql(b));
    try testing.expect(restored.parentOf(b).?.eql(a));
    try testing.expectEqual(@as(usize, 1), restored.childrenOf(a).len);
    try testing.expectEqual(@as(usize, 1), restored.childrenOf(b).len);

    // Stale handles stay stale and the restored free index is reusable.
    try testing.expect(!restored.isAlive(dead));
    const replacement = try restored.spawn();
    try testing.expectEqual(dead.index, replacement.index);
    try testing.expect(!replacement.eql(dead));
    try testing.expect(!restored.isAlive(dead));
}

test "snapshot bytes are deterministic and restore is lazy about field layout order" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    const entity = try world.spawn();
    try world.set(entity, Position{ .x = 7.0, .y = 8.0 });

    const first = try encode(testing.allocator, &world);
    defer testing.allocator.free(first);
    const second = try encode(testing.allocator, &world);
    defer testing.allocator.free(second);
    try testing.expectEqualSlices(u8, first, second);

    var wrong = World.init(testing.allocator);
    defer wrong.deinit();
    _ = try wrong.registerComponent(Health, "test.Position");
    try testing.expectError(error.SnapshotFieldMismatch, decode(testing.allocator, &wrong, first));
}

test "snapshot reader rejects corrupt headers, versions, and truncated data" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    try testing.expectError(error.BadSnapshotMagic, decode(testing.allocator, &world, "not a snapshot"));
    try testing.expectError(error.CorruptSnapshot, decode(testing.allocator, &world, "LMSNAP01"));

    var source = World.init(testing.allocator);
    defer source.deinit();
    _ = try source.registerComponent(Position, "test.Position");
    const entity = try source.spawn();
    try source.set(entity, Position{ .x = 1, .y = 2 });
    const bytes = try encode(testing.allocator, &source);
    defer testing.allocator.free(bytes);
    try testing.expectError(error.CorruptSnapshot, decode(testing.allocator, &world, bytes[0 .. bytes.len - 1]));
}

test "restored world records component changes at the restored tick" {
    var source = World.init(testing.allocator);
    defer source.deinit();
    _ = try source.registerComponent(Position, "test.Position");
    const entity = try source.spawn();
    try source.set(entity, Position{ .x = 1, .y = 1 });
    source.tick = 42;
    const bytes = try encode(testing.allocator, &source);
    defer testing.allocator.free(bytes);

    var restored = World.init(testing.allocator);
    defer restored.deinit();
    _ = try restored.registerComponent(Position, "test.Position");
    try decode(testing.allocator, &restored, bytes);
    try testing.expectEqual(@as(u64, 42), restored.tick);
    var query = try restored.query(.{Position}, .{ .since_tick = 41, .changed_mask = 1 });
    try testing.expect(query.next() != null);
    restored.advanceTick();
    _ = (try restored.getMut(entity, Position)).?;
    try testing.expectEqual(@as(u64, 43), restored.tick);
}

const TimeResource = struct { delta: f32, elapsed: f64 };
const ScoreResource = struct { points: u32 };

test "snapshot captures and restores present resources deterministically" {
    var source = World.init(testing.allocator);
    defer source.deinit();
    _ = try source.registerResource(TimeResource, "test.Time");
    _ = try source.registerResource(ScoreResource, "test.Score");

    source.tick = 4;
    try source.insertResource(TimeResource{ .delta = 0.016, .elapsed = 2.5 });
    try source.insertResource(ScoreResource{ .points = 42 });
    source.tick = 7;
    const score = (try source.resourceMut(ScoreResource)).?;
    score.points = 77;

    const first = try encode(testing.allocator, &source);
    defer testing.allocator.free(first);
    const second = try encode(testing.allocator, &source);
    defer testing.allocator.free(second);
    try testing.expectEqualSlices(u8, first, second);

    var restored = World.init(testing.allocator);
    defer restored.deinit();
    _ = try restored.registerResource(ScoreResource, "test.Score");
    _ = try restored.registerResource(TimeResource, "test.Time");
    const Extra = struct { flag: bool };
    _ = try restored.registerResource(Extra, "test.Extra");
    try restored.insertResource(Extra{ .flag = true });

    try decode(testing.allocator, &restored, first);
    try testing.expectEqual(@as(f64, 2.5), restored.resource(TimeResource).?.elapsed);
    try testing.expectEqual(@as(u32, 77), restored.resource(ScoreResource).?.points);
    try testing.expectEqual(@as(u64, 4), restored.resources.changedAt(TimeResource).?);
    try testing.expectEqual(@as(u64, 7), restored.resources.changedAt(ScoreResource).?);
    try testing.expect(restored.resource(Extra) == null);

    var unknown = World.init(testing.allocator);
    defer unknown.deinit();
    try testing.expectError(error.UnknownSnapshotResource, decode(testing.allocator, &unknown, first));
}

const Authoritative = struct { count: u32 };
const Derived = struct { value: u32 };

test "snapshot preserves sibling order and omits runtime-only components" {
    var source = World.init(testing.allocator);
    defer source.deinit();
    _ = try source.registerComponent(Authoritative, "test.Authoritative");
    _ = try source.registerRuntimeComponent(Derived, "test.Derived");

    const root = try source.spawn();
    const a = try source.spawn();
    const b = try source.spawn();
    const c = try source.spawn();
    try source.set(root, Authoritative{ .count = 3 });
    try source.set(root, Derived{ .value = 99 });
    try source.setParent(a, root);
    try source.setParent(b, root);
    try source.setParent(c, root);
    try source.clearParent(b);
    try source.setParent(b, root); // order is now a, c, b

    const bytes = try encode(testing.allocator, &source);
    defer testing.allocator.free(bytes);

    var restored = World.init(testing.allocator);
    defer restored.deinit();
    _ = try restored.registerComponent(Authoritative, "test.Authoritative");
    _ = try restored.registerRuntimeComponent(Derived, "test.Derived");
    try decode(testing.allocator, &restored, bytes);

    const children = restored.childrenOf(root);
    try testing.expectEqual(@as(usize, 3), children.len);
    try testing.expect(children[0].eql(a) and children[1].eql(c) and children[2].eql(b));
    try testing.expectEqual(@as(u32, 3), restored.get(root, Authoritative).?.count);
    try testing.expect(restored.get(root, Derived) == null);

    const reencoded = try encode(testing.allocator, &restored);
    defer testing.allocator.free(reencoded);
    try testing.expectEqualSlices(u8, bytes, reencoded);

    // A snapshot that contains a component later registered runtime-only is rejected.
    var authored = World.init(testing.allocator);
    defer authored.deinit();
    _ = try authored.registerComponent(Derived, "test.Derived");
    const authored_entity = try authored.spawn();
    try authored.set(authored_entity, Derived{ .value = 5 });
    const bad_bytes = try encode(testing.allocator, &authored);
    defer testing.allocator.free(bad_bytes);

    var rejecting = World.init(testing.allocator);
    defer rejecting.deinit();
    _ = try rejecting.registerRuntimeComponent(Derived, "test.Derived");
    try testing.expectError(error.RuntimeOnlySnapshotComponent, decode(testing.allocator, &rejecting, bad_bytes));
}
