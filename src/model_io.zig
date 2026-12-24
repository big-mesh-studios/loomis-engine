//! Deterministic persistence for parametric model documents.
//!
//! Definitions are registered code and are referenced by name; documents store instance
//! parameter assignments by parameter name, overrides, added children, and domain edits.
//! Encoding sorts override paths and otherwise preserves authored order, so saving the same
//! document twice is byte-identical.

const std = @import("std");
const model = @import("model.zig");
const edits_mod = @import("edits.zig");
const Id = @import("core/id.zig").Id;
const versioning = @import("versioning.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Value = model.Value;
const ParamValue = model.ParamValue;
const NodeOverride = model.NodeOverride;
const ComponentFieldOverride = model.ComponentFieldOverride;
const DomainEdit = edits_mod.DomainEdit;

pub const magic = "LMODDOC1";
pub const format_version: u32 = versioning.model_document.current;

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

    fn writeF32(self: *Writer, value: f32) !void {
        try self.writeU32(@bitCast(value));
    }

    fn writeF64(self: *Writer, value: f64) !void {
        try self.writeU64(@bitCast(value));
    }

    fn writeBool(self: *Writer, value: bool) !void {
        try self.writeU8(@intFromBool(value));
    }

    fn writeString(self: *Writer, value: []const u8) !void {
        try self.writeU32(@intCast(value.len));
        try self.raw(value);
    }

    fn writeTransform(self: *Writer, transform: model.Transform) !void {
        for (transform.position) |value| try self.writeF32(value);
        for (transform.rotation_degrees) |value| try self.writeF32(value);
        for (transform.scale) |value| try self.writeF32(value);
    }

    fn writeParamValue(self: *Writer, value: ParamValue) !void {
        switch (value) {
            .float => |number| {
                try self.writeU8(0);
                try self.writeF64(number);
            },
            .int => |number| {
                try self.writeU8(1);
                try self.writeU64(@bitCast(number));
            },
            .boolean => |flag| {
                try self.writeU8(2);
                try self.writeBool(flag);
            },
        }
    }

    fn writeValue(self: *Writer, value: Value) !void {
        switch (value) {
            .f32 => |number| {
                try self.writeU8(0);
                try self.writeF32(number);
            },
            .f64 => |number| {
                try self.writeU8(1);
                try self.writeF64(number);
            },
            .i64 => |number| {
                try self.writeU8(2);
                try self.writeU64(@bitCast(number));
            },
            .u64 => |number| {
                try self.writeU8(3);
                try self.writeU64(number);
            },
            .boolean => |flag| {
                try self.writeU8(4);
                try self.writeBool(flag);
            },
            .bytes => |bytes| {
                try self.writeU8(5);
                try self.writeString(bytes);
            },
        }
    }

    fn writeFields(self: *Writer, fields: []const FieldValue) !void {
        try self.writeU32(@intCast(fields.len));
        for (fields) |field| {
            try self.writeString(field.name);
            try self.writeValue(field.value);
        }
    }

    fn writeComponents(self: *Writer, components: []const model.GeneratedComponent) !void {
        try self.writeU32(@intCast(components.len));
        for (components) |entry| {
            try self.writeString(entry.name);
            try self.writeFields(entry.fields);
        }
    }

    fn writeOverride(self: *Writer, override: NodeOverride) !void {
        var flags: u8 = 0;
        if (override.local != null) flags |= 1;
        if (override.material != null) flags |= 2;
        if (override.visible != null) flags |= 4;
        try self.writeU8(flags);
        if (override.local) |transform| try self.writeTransform(transform);
        if (override.material) |material| try self.writeString(material);
        if (override.visible) |visible| try self.writeBool(visible);
        try self.writeBool(override.removed);
        try self.writeU32(@intCast(override.fields.len));
        for (override.fields) |field| {
            try self.writeString(field.component);
            try self.writeString(field.field);
            try self.writeValue(field.value);
        }
    }

    fn writeDomainEdit(self: *Writer, edit: DomainEdit) !void {
        switch (edit) {
            .height_delta => |delta| {
                try self.writeU8(0);
                try self.writeU32(@bitCast(delta.x));
                try self.writeU32(@bitCast(delta.z));
                try self.writeF32(delta.delta);
            },
            .tile_paint => |paint| {
                try self.writeU8(1);
                try self.writeU32(@bitCast(paint.x));
                try self.writeU32(@bitCast(paint.y));
                try self.writeU32(paint.tile);
            },
            .voxel_change => |change| {
                try self.writeU8(2);
                try self.writeU32(@bitCast(change.x));
                try self.writeU32(@bitCast(change.y));
                try self.writeU32(@bitCast(change.z));
                try self.writeBool(change.solid);
                try self.writeU32(change.material);
            },
            .sdf_edit => |sdf| {
                try self.writeU8(3);
                try self.writeU8(@backingInt(sdf.operation));
                switch (sdf.primitive) {
                    .sphere => |sphere| {
                        try self.writeU8(0);
                        for (sphere.center) |value| try self.writeF32(value);
                        try self.writeF32(sphere.radius);
                    },
                    .box => |box| {
                        try self.writeU8(1);
                        for (box.center) |value| try self.writeF32(value);
                        for (box.half_extents) |value| try self.writeF32(value);
                    },
                    .cylinder => |cylinder| {
                        try self.writeU8(2);
                        for (cylinder.center) |value| try self.writeF32(value);
                        try self.writeF32(cylinder.radius);
                        try self.writeF32(cylinder.half_height);
                    },
                    .capsule => |capsule| {
                        try self.writeU8(3);
                        for (capsule.a) |value| try self.writeF32(value);
                        for (capsule.b) |value| try self.writeF32(value);
                        try self.writeF32(capsule.radius);
                    },
                    .torus => |torus| {
                        try self.writeU8(4);
                        for (torus.center) |value| try self.writeF32(value);
                        try self.writeF32(torus.major_radius);
                        try self.writeF32(torus.minor_radius);
                    },
                }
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
        if (length > self.bytes.len - self.cursor) return error.CorruptDocument;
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

    fn readI32(self: *Reader) !i32 {
        return @bitCast(try self.readU32());
    }

    fn readF32(self: *Reader) !f32 {
        return @bitCast(try self.readU32());
    }

    fn readF64(self: *Reader) !f64 {
        return @bitCast(try self.readU64());
    }

    fn readBool(self: *Reader) !bool {
        const byte = try self.readU8();
        if (byte > 1) return error.CorruptDocument;
        return byte != 0;
    }

    fn readString(self: *Reader) ![]const u8 {
        return self.take(try self.readU32());
    }

    fn readId(self: *Reader) !Id {
        return .{ .bytes = (try self.take(16))[0..16].* };
    }

    fn readTransform(self: *Reader) !model.Transform {
        var transform: model.Transform = undefined;
        for (&transform.position) |*value| value.* = try self.readF32();
        for (&transform.rotation_degrees) |*value| value.* = try self.readF32();
        for (&transform.scale) |*value| value.* = try self.readF32();
        return transform;
    }

    fn readParamValue(self: *Reader) !ParamValue {
        return switch (try self.readU8()) {
            0 => .{ .float = try self.readF64() },
            1 => .{ .int = @bitCast(try self.readU64()) },
            2 => .{ .boolean = try self.readBool() },
            else => error.CorruptDocument,
        };
    }

    fn readValue(self: *Reader) !Value {
        return switch (try self.readU8()) {
            0 => .{ .f32 = try self.readF32() },
            1 => .{ .f64 = try self.readF64() },
            2 => .{ .i64 = @bitCast(try self.readU64()) },
            3 => .{ .u64 = try self.readU64() },
            4 => .{ .boolean = try self.readBool() },
            5 => .{ .bytes = try self.readString() },
            else => error.CorruptDocument,
        };
    }

    fn readFields(self: *Reader, allocator: Allocator) ![]FieldValue {
        const count = try self.readU32();
        if (count > self.bytes.len) return error.CorruptDocument;
        const fields = try allocator.alloc(FieldValue, count);
        for (fields) |*field| {
            field.* = .{ .name = try self.readString(), .value = try self.readValue() };
        }
        return fields;
    }

    fn readComponents(self: *Reader, allocator: Allocator) ![]model.GeneratedComponent {
        const count = try self.readU32();
        if (count > self.bytes.len) return error.CorruptDocument;
        const components = try allocator.alloc(model.GeneratedComponent, count);
        for (components) |*entry| {
            entry.* = .{
                .name = try self.readString(),
                .fields = try self.readFields(allocator),
            };
        }
        return components;
    }

    fn readOverride(self: *Reader, allocator: Allocator) !NodeOverride {
        const flags = try self.readU8();
        if ((flags & ~@as(u8, 7)) != 0) return error.CorruptDocument;
        var override: NodeOverride = .{};
        if ((flags & 1) != 0) override.local = try self.readTransform();
        if ((flags & 2) != 0) override.material = try self.readString();
        if ((flags & 4) != 0) override.visible = try self.readBool();
        override.removed = try self.readBool();
        const field_count = try self.readU32();
        if (field_count > self.bytes.len) return error.CorruptDocument;
        const fields = try allocator.alloc(ComponentFieldOverride, field_count);
        for (fields) |*field| {
            field.* = .{
                .component = try self.readString(),
                .field = try self.readString(),
                .value = try self.readValue(),
            };
        }
        override.fields = fields;
        return override;
    }

    fn readDomainEdit(self: *Reader) !DomainEdit {
        return switch (try self.readU8()) {
            0 => .{ .height_delta = .{
                .x = try self.readI32(),
                .z = try self.readI32(),
                .delta = try self.readF32(),
            } },
            1 => .{ .tile_paint = .{
                .x = try self.readI32(),
                .y = try self.readI32(),
                .tile = try self.readU32(),
            } },
            2 => .{ .voxel_change = .{
                .x = try self.readI32(),
                .y = try self.readI32(),
                .z = try self.readI32(),
                .solid = try self.readBool(),
                .material = @intCast(try self.readU32()),
            } },
            3 => blk: {
                const operation = std.enums.fromInt(edits_mod.SdfOperation, try self.readU8()) orelse return error.CorruptDocument;
                const primitive: edits_mod.SdfPrimitive = switch (try self.readU8()) {
                    0 => blk2: {
                        var center: [3]f32 = undefined;
                        for (&center) |*value| value.* = try self.readF32();
                        break :blk2 .{ .sphere = .{ .center = center, .radius = try self.readF32() } };
                    },
                    1 => blk2: {
                        var center: [3]f32 = undefined;
                        var extents: [3]f32 = undefined;
                        for (&center) |*value| value.* = try self.readF32();
                        for (&extents) |*value| value.* = try self.readF32();
                        break :blk2 .{ .box = .{ .center = center, .half_extents = extents } };
                    },
                    2 => blk2: {
                        var center: [3]f32 = undefined;
                        for (&center) |*value| value.* = try self.readF32();
                        break :blk2 .{ .cylinder = .{ .center = center, .radius = try self.readF32(), .half_height = try self.readF32() } };
                    },
                    3 => blk2: {
                        var a: [3]f32 = undefined;
                        var b: [3]f32 = undefined;
                        for (&a) |*value| value.* = try self.readF32();
                        for (&b) |*value| value.* = try self.readF32();
                        break :blk2 .{ .capsule = .{ .a = a, .b = b, .radius = try self.readF32() } };
                    },
                    4 => blk2: {
                        var center: [3]f32 = undefined;
                        for (&center) |*value| value.* = try self.readF32();
                        break :blk2 .{ .torus = .{ .center = center, .major_radius = try self.readF32(), .minor_radius = try self.readF32() } };
                    },
                    else => return error.CorruptDocument,
                };
                break :blk .{ .sdf_edit = .{ .operation = operation, .primitive = primitive } };
            },
            else => error.CorruptDocument,
        };
    }
};

const FieldValue = model.FieldValue;

fn overridePathLessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

pub fn encode(allocator: Allocator, document: *const model.Document, definitions: []const model.Definition) ![]u8 {
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();

    try writer.raw(magic);
    try writer.writeU32(format_version);
    try writer.writeU32(@intCast(document.instances.items.len));

    for (document.instances.items) |*instance| {
        const definition = model.findDefinition(definitions, instance.definition_name) orelse return error.UnknownDefinition;
        if (definition.specs.len != instance.values.len) return error.ParameterCountMismatch;
        try writer.raw(&instance.id.bytes);
        try writer.writeString(instance.definition_name);
        try writer.writeU32(@intCast(instance.values.len));
        for (definition.specs, instance.values) |spec, value| {
            try writer.writeString(spec.name);
            try writer.writeParamValue(value);
        }

        var keys: ArrayList([]const u8) = .empty;
        defer keys.deinit(allocator);
        var iterator = instance.overrides.iterator();
        while (iterator.next()) |entry| try keys.append(allocator, entry.key_ptr.*);
        std.mem.sort([]const u8, keys.items, {}, overridePathLessThan);
        try writer.writeU32(@intCast(keys.items.len));
        for (keys.items) |path| {
            try writer.writeString(path);
            try writer.writeOverride(instance.overrides.get(path).?);
        }

        try writer.writeU32(@intCast(instance.additions.items.len));
        for (instance.additions.items) |added| {
            try writer.writeString(added.parent_path);
            try writer.writeString(added.key);
            try writer.writeTransform(added.local);
            try writer.writeString(added.material);
            try writer.writeBool(added.visible);
            try writer.writeComponents(added.components);
        }

        try writer.writeU32(@intCast(instance.edit_layers.items.len));
        for (instance.edit_layers.items) |layer| {
            try writer.writeString(layer.name);
            try writer.writeU32(@intCast(layer.edits.items.len));
            for (layer.edits.items) |edit| try writer.writeDomainEdit(edit);
        }
    }

    return writer.finish();
}

pub fn decode(allocator: Allocator, bytes: []const u8, definitions: []const model.Definition) !model.Document {
    var reader: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try reader.take(magic.len), magic)) return error.BadDocumentMagic;
    const document_version = try reader.readU32();
    if (!versioning.isSupported(.model_document, document_version)) return error.UnsupportedDocumentVersion;

    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const temp = scratch.allocator();

    var document = model.Document.init(allocator);
    errdefer document.deinit();

    const instance_count = try reader.readU32();
    if (instance_count > bytes.len) return error.CorruptDocument;
    for (0..instance_count) |_| {
        const instance_id = try reader.readId();
        const definition_name = try reader.readString();
        const definition = model.findDefinition(definitions, definition_name) orelse return error.UnknownDefinition;

        const param_count = try reader.readU32();
        if (param_count > bytes.len) return error.CorruptDocument;
        const assignments = try temp.alloc(model.ParamAssignment, param_count);
        for (assignments) |*assignment| {
            assignment.* = .{ .name = try reader.readString(), .value = try reader.readParamValue() };
        }
        try document.addInstance(instance_id, definition, assignments);

        const override_count = try reader.readU32();
        if (override_count > bytes.len) return error.CorruptDocument;
        for (0..override_count) |_| {
            const path = try reader.readString();
            const override = try reader.readOverride(temp);
            try document.setOverride(instance_id, path, override);
        }

        const addition_count = try reader.readU32();
        if (addition_count > bytes.len) return error.CorruptDocument;
        for (0..addition_count) |_| {
            const parent_path = try reader.readString();
            const added = model.AddedChild{
                .key = try reader.readString(),
                .local = try reader.readTransform(),
                .material = try reader.readString(),
                .visible = try reader.readBool(),
                .components = try reader.readComponents(temp),
            };
            try document.addChild(instance_id, parent_path, added);
        }

        const layer_count = try reader.readU32();
        if (layer_count > bytes.len) return error.CorruptDocument;
        for (0..layer_count) |_| {
            const layer_name = try reader.readString();
            const edit_count = try reader.readU32();
            if (edit_count > bytes.len) return error.CorruptDocument;
            for (0..edit_count) |_| {
                try document.addDomainEdit(instance_id, layer_name, try reader.readDomainEdit());
            }
        }
    }

    if (reader.cursor != reader.bytes.len) return error.CorruptDocument;
    return document;
}

const testing = std.testing;

const doc_specs = [_]model.ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 3.0 } },
    .{ .name = "label", .kind = .int, .default = .{ .int = 4 } },
};
fn docGenerator(allocator: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    _ = params;
    const fields = try allocator.dupe(FieldValue, &.{
        .{ .name = "level", .value = .{ .u64 = 2 } },
    });
    const components = try allocator.dupe(model.GeneratedComponent, &.{
        .{ .name = "test.Component", .fields = fields },
    });
    const child = model.GeneratedNode{ .key = "body", .components = components };
    const children = try allocator.dupe(model.GeneratedNode, &.{child});
    return .{ .key = "", .children = children };
}
const doc_definition = model.Definition{ .name = "doc-thing", .specs = &doc_specs, .generate = docGenerator };
const doc_definitions = [_]model.Definition{doc_definition};

test "document encode/decode round trip is byte-stable and preserves all authored data" {
    const thing_id = Id.fromWords(1234, 5678);
    var original = model.Document.init(testing.allocator);
    defer original.deinit();
    try original.addInstance(thing_id, &doc_definition, &.{
        .{ .name = "width", .value = .{ .float = 6.5 } },
        .{ .name = "label", .value = .{ .int = 9 } },
    });
    const custom_transform = model.Transform{ .position = .{ 1, 2, 3 }, .rotation_degrees = .{ 4, 5, 6 }, .scale = .{ 7, 8, 9 } };
    try original.setOverride(thing_id, "body", .{ .local = custom_transform, .material = "paint", .visible = false, .removed = true });
    try original.setFieldOverride(thing_id, "body", "test.Component", "level", .{ .u64 = 42 });
    try original.setOverride(thing_id, "orphan/path", .{ .visible = true });
    try original.addChild(thing_id, "body", .{
        .key = "extra",
        .local = .{ .position = .{ 9, 8, 7 } },
        .material = "cloth",
        .components = &.{.{ .name = "test.Component", .fields = &.{.{ .name = "level", .value = .{ .u64 = 77 } }} }},
    });
    try original.addDomainEdit(thing_id, "tune", .{ .height_delta = .{ .x = -4, .z = 7, .delta = 1.25 } });
    try original.addDomainEdit(thing_id, "tiles", .{ .tile_paint = .{ .x = 3, .y = 4, .tile = 12 } });
    try original.addDomainEdit(thing_id, "voxels", .{ .voxel_change = .{ .x = 1, .y = 2, .z = 3, .solid = true, .material = 7 } });
    try original.addDomainEdit(thing_id, "shapes", .{ .sdf_edit = .{
        .operation = .subtract,
        .primitive = .{ .box = .{ .center = .{ 1, 2, 3 }, .half_extents = .{ 4, 5, 6 } } },
    } });

    const encoded = try encode(testing.allocator, &original, &doc_definitions);
    defer testing.allocator.free(encoded);

    var restored = try decode(testing.allocator, encoded, &doc_definitions);
    defer restored.deinit();

    const encoded_again = try encode(testing.allocator, &restored, &doc_definitions);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);

    try testing.expectEqual(@as(usize, 1), restored.instances.items.len);
    const instance = &restored.instances.items[0];
    try testing.expect(instance.id.eql(thing_id));
    try testing.expectEqualStrings("doc-thing", instance.definition_name);
    try testing.expectEqual(@as(f64, 6.5), instance.values[0].float);
    try testing.expectEqual(@as(i64, 9), instance.values[1].int);
    const override = restored.getOverride(thing_id, "body").?;
    try testing.expect(std.meta.eql(custom_transform, override.local.?));
    try testing.expectEqualStrings("paint", override.material.?);
    try testing.expect(!override.visible.?);
    try testing.expect(override.removed);
    try testing.expectEqualStrings("test.Component", override.fields[0].component);
    try testing.expectEqualStrings("level", override.fields[0].field);
    try testing.expectEqual(@as(u64, 42), override.fields[0].value.u64);
    try testing.expect(restored.getOverride(thing_id, "orphan/path") != null);
    try testing.expectEqual(@as(usize, 1), restored.addedChildCount(thing_id));
    try testing.expectEqual(@as(usize, 4), instance.edit_layers.items.len);
    try testing.expectEqual(@as(usize, 1), restored.domainEdits(thing_id, "tune").len);
    try testing.expectEqual(@as(f32, 1.25), restored.domainEdits(thing_id, "tune")[0].height_delta.delta);
    try testing.expectEqual(@as(u32, 12), restored.domainEdits(thing_id, "tiles")[0].tile_paint.tile);
    try testing.expect(restored.domainEdits(thing_id, "voxels")[0].voxel_change.solid);
    try testing.expectEqual(edits_mod.SdfOperation.subtract, restored.domainEdits(thing_id, "shapes")[0].sdf_edit.operation);
}

test "document decoder rejects corrupt and truncated data and missing definitions" {
    try testing.expectError(error.BadDocumentMagic, decode(testing.allocator, "NOTMAGIC", &doc_definitions));
    try testing.expectError(error.CorruptDocument, decode(testing.allocator, "LMODDOC1", &doc_definitions));

    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(Id.fromWords(1, 2), &doc_definition, &.{});
    const encoded = try encode(testing.allocator, &document, &doc_definitions);
    defer testing.allocator.free(encoded);
    try testing.expectError(error.CorruptDocument, decode(testing.allocator, encoded[0 .. encoded.len - 1], &doc_definitions));
    try testing.expectError(error.UnknownDefinition, decode(testing.allocator, encoded, &.{}));
}
