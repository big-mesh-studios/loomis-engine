//! Authored scene documents.
//!
//! A scene document is the editor's authoritative authored state: stable node IDs, hierarchy,
//! node kinds, authoring transforms, script attachment, reflected component fields, an
//! optional editor-only reference-image annotation, and an embedded parametric model document.
//! It is not an ECS world; expansion/reconciliation into runtime entities happens elsewhere.
//!
//! The binary encoding is deterministic: node/component/field order is preserved, strings
//! and values are length-delimited, and the embedded model document is encoded by
//! `model_io.zig` using the same rules. Saving an unmodified document twice is byte-identical.

const std = @import("std");
const Id = @import("core/id.zig").Id;
const component = @import("ecs/component.zig");
const model = @import("model.zig");
const model_io = @import("model_io.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Value = component.Value;

pub const magic = "LMSCENE1";
pub const format_version: u32 = 2;
pub const legacy_format_version: u32 = 1;

pub const NodeKind = enum(u8) {
    group = 0,
    mesh = 1,
    camera2d = 2,
    camera3d = 3,
    script = 4,
    model_instance = 5,
    reference_image = 6,
    sprite = 7,
    tilemap = 8,
    prop = 9,
    terrain = 10,
    sdf = 11,
    voxel = 12,
};

pub const SceneNode = struct {
    id: Id,
    parent: ?Id = null,
    name: []const u8 = "",
    kind: NodeKind = .group,
    visible: bool = true,
    /// Authoring transform. 3D runtime orientation is converted to a quaternion at the
    /// editor/runtime boundary; authored Euler degrees are stored here.
    transform: model.Transform = .{},
    script: ?[]const u8 = null,
    /// Set for `.model_instance` nodes to reference an instance in the embedded model
    /// document.
    model_instance: ?Id = null,
    /// For `.tilemap` nodes: the project tilemap asset name.
    tilemap_asset: ?[]const u8 = null,
    components: []const model.GeneratedComponent = &.{},
};

/// Editor-only tracing aid. It is serialized with the scene so a session can be restored, but
/// it is never emitted as level geometry or passed to runtime play mode.
pub const ReferenceImage = struct {
    asset_path: []const u8 = "",
    position: [3]f32 = .{ 0, 0, 0 },
    yaw_degrees: f32 = 0,
    width: f32 = 20.0,
    opacity: f32 = 0.5,
    visible: bool = true,
};

pub const Error = error{
    OutOfMemory,
    DuplicateNodeId,
    NodeNotFound,
    ParentNotFound,
    HierarchyCycle,
    InvalidNode,
    InvalidComponent,
    InvalidReference,
};

pub const SceneDocument = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8 = "",
    nodes: std.ArrayListUnmanaged(SceneNode) = .empty,
    /// Parametric model instances live beside plain scene nodes and embed through `model_io`.
    models: model.Document,
    reference: ?ReferenceImage = null,

    pub fn init(backing_allocator: Allocator) SceneDocument {
        return .{
            .arena = std.heap.ArenaAllocator.init(backing_allocator),
            .models = model.Document.init(backing_allocator),
        };
    }

    pub fn deinit(self: *SceneDocument) void {
        self.models.deinit();
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn setName(self: *SceneDocument, name: []const u8) !void {
        self.name = try self.arena.allocator().dupe(u8, name);
    }

    pub fn findNode(self: *SceneDocument, id: Id) ?*SceneNode {
        for (self.nodes.items) |*node| {
            if (node.id.eql(id)) return node;
        }
        return null;
    }

    pub fn findNodeConst(self: *const SceneDocument, id: Id) ?*const SceneNode {
        for (self.nodes.items) |*node| {
            if (node.id.eql(id)) return node;
        }
        return null;
    }

    pub fn nodeIndex(self: *const SceneDocument, id: Id) ?usize {
        for (self.nodes.items, 0..) |node, index| {
            if (node.id.eql(id)) return index;
        }
        return null;
    }

    pub fn addNode(self: *SceneDocument, node: SceneNode) Error!void {
        try self.insertNode(self.nodes.items.len, node);
    }

    /// Insert a node at `index` in authored order. Parent existence is validated by
    /// `validate()`; `setNodeParent` is the normal editing path and rejects cycles eagerly.
    pub fn insertNode(self: *SceneDocument, index: usize, node: SceneNode) Error!void {
        if (self.findNode(node.id) != null) return error.DuplicateNodeId;
        if (node.id.isZero() or node.name.len == 0) return error.InvalidNode;
        const allocator = self.arena.allocator();
        var copy = node;
        copy.name = try allocator.dupe(u8, node.name);
        if (node.tilemap_asset) |tilemap_asset| {
            if (tilemap_asset.len == 0) return error.InvalidNode;
            copy.tilemap_asset = try allocator.dupe(u8, tilemap_asset);
        }
        if (node.script) |script_name| {
            if (script_name.len == 0) return error.InvalidNode;
            copy.script = try allocator.dupe(u8, script_name);
        }
        copy.components = try copyComponents(allocator, node.components);
        const clamped = @min(index, self.nodes.items.len);
        try self.nodes.insert(allocator, clamped, copy);
    }

    /// Remove one node without touching its children. Used by history replay; normal scene
    /// edits should prefer `removeNode` or `setNodeParent`.
    pub fn removeNodeAt(self: *SceneDocument, index: usize) SceneNode {
        return self.nodes.orderedRemove(index);
    }

    /// Remove a node and its full subtree. Returns the number of nodes removed.
    pub fn removeNode(self: *SceneDocument, id: Id) usize {
        if (self.findNode(id) == null) return 0;
        var removed: usize = 0;
        var index: usize = 0;
        while (index < self.nodes.items.len) {
            if (self.isInSubtree(self.nodes.items[index].id, id)) {
                _ = self.nodes.orderedRemove(index);
                removed += 1;
            } else {
                index += 1;
            }
        }
        return removed;
    }

    pub fn isInSubtree(self: *const SceneDocument, candidate: Id, root: Id) bool {
        var current: ?Id = candidate;
        var guard: usize = 0;
        while (current) |id| {
            if (id.eql(root)) return true;
            const node = self.findNodeConst(id) orelse return false;
            current = node.parent;
            guard += 1;
            if (guard > self.nodes.items.len + 1) return false;
        }
        return false;
    }

    pub fn setNodeName(self: *SceneDocument, id: Id, name: []const u8) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        const copy = try self.arena.allocator().dupe(u8, name);
        node.name = copy;
    }

    pub fn setNodeVisible(self: *SceneDocument, id: Id, visible: bool) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        node.visible = visible;
    }

    pub fn setNodeTransform(self: *SceneDocument, id: Id, transform: model.Transform) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        node.transform = transform;
    }

    pub fn setNodeTilemapAsset(self: *SceneDocument, id: Id, tilemap_asset: ?[]const u8) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        if (node.kind != .tilemap) return error.InvalidNode;
        if (tilemap_asset) |name| {
            if (name.len == 0) return error.InvalidNode;
            node.tilemap_asset = try self.arena.allocator().dupe(u8, name);
        } else {
            node.tilemap_asset = null;
        }
    }

    pub fn setNodeScript(self: *SceneDocument, id: Id, script_name: ?[]const u8) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        if (script_name) |name| {
            if (name.len == 0) return error.InvalidNode;
            node.script = try self.arena.allocator().dupe(u8, name);
        } else {
            node.script = null;
        }
    }

    pub fn setNodeParent(self: *SceneDocument, id: Id, parent: ?Id) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        if (parent) |parent_id| {
            if (parent_id.eql(id)) return error.HierarchyCycle;
            if (self.findNode(parent_id) == null) return error.ParentNotFound;
            var current: ?Id = parent_id;
            var guard: usize = 0;
            while (current) |ancestor_id| {
                if (ancestor_id.eql(id)) return error.HierarchyCycle;
                const ancestor = self.findNodeConst(ancestor_id) orelse break;
                current = ancestor.parent;
                guard += 1;
                if (guard > self.nodes.items.len + 1) return error.HierarchyCycle;
            }
        }
        node.parent = parent;
    }

    pub fn setNodeField(
        self: *SceneDocument,
        id: Id,
        component_name: []const u8,
        field_name: []const u8,
        value: Value,
    ) Error!void {
        if (component_name.len == 0 or field_name.len == 0) return error.InvalidComponent;
        const node = self.findNode(id) orelse return error.NodeNotFound;
        const allocator = self.arena.allocator();

        var component_index: ?usize = null;
        for (node.components, 0..) |comp, index| {
            if (std.mem.eql(u8, comp.name, component_name)) {
                component_index = index;
                break;
            }
        }

        if (component_index == null) {
            const new_components = try allocator.alloc(model.GeneratedComponent, node.components.len + 1);
            @memcpy(new_components[0..node.components.len], node.components);
            const fields = try allocator.alloc(model.FieldValue, 1);
            fields[0] = .{ .name = try allocator.dupe(u8, field_name), .value = try copyValue(allocator, value) };
            new_components[node.components.len] = .{
                .name = try allocator.dupe(u8, component_name),
                .fields = fields,
            };
            node.components = new_components;
            return;
        }

        const index = component_index.?;
        const existing = node.components[index];
        var field_index: ?usize = null;
        for (existing.fields, 0..) |field, i| {
            if (std.mem.eql(u8, field.name, field_name)) {
                field_index = i;
                break;
            }
        }
        const new_fields = try allocator.alloc(model.FieldValue, existing.fields.len + @intFromBool(field_index == null));
        for (existing.fields, 0..) |field, i| {
            new_fields[i] = .{
                .name = field.name,
                .value = try copyValue(allocator, field.value),
            };
            if (field_index != null and i == field_index.?) {
                new_fields[i].value = try copyValue(allocator, value);
            }
        }
        if (field_index == null) {
            new_fields[existing.fields.len] = .{
                .name = try allocator.dupe(u8, field_name),
                .value = try copyValue(allocator, value),
            };
        }
        const new_components = try allocator.alloc(model.GeneratedComponent, node.components.len);
        @memcpy(new_components, node.components);
        new_components[index] = .{ .name = existing.name, .fields = new_fields };
        node.components = new_components;
    }

    pub fn findNodeComponentConst(self: *const SceneDocument, id: Id, component_name: []const u8) ?*const model.GeneratedComponent {
        const node = self.findNodeConst(id) orelse return null;
        for (node.components) |*comp| {
            if (std.mem.eql(u8, comp.name, component_name)) return comp;
        }
        return null;
    }

    /// Replace or append an entire reflected component as one authored object. History uses
    /// this for whole-component add/remove commands; field edits still use `setNodeField`.
    pub fn setNodeComponent(self: *SceneDocument, id: Id, source: model.GeneratedComponent) Error!void {
        if (source.name.len == 0) return error.InvalidComponent;
        const node = self.findNode(id) orelse return error.NodeNotFound;
        const allocator = self.arena.allocator();
        const owned = try copyComponents(allocator, &.{source});
        var found: ?usize = null;
        for (node.components, 0..) |comp, index| {
            if (std.mem.eql(u8, comp.name, source.name)) {
                found = index;
                break;
            }
        }
        if (found) |index| {
            const next = try allocator.alloc(model.GeneratedComponent, node.components.len);
            @memcpy(next, node.components);
            next[index] = owned[0];
            node.components = next;
            return;
        }
        const next = try allocator.alloc(model.GeneratedComponent, node.components.len + 1);
        @memcpy(next[0..node.components.len], node.components);
        next[node.components.len] = owned[0];
        node.components = next;
    }

    pub fn removeNodeComponent(self: *SceneDocument, id: Id, component_name: []const u8) Error!bool {
        if (component_name.len == 0) return error.InvalidComponent;
        const node = self.findNode(id) orelse return error.NodeNotFound;
        const allocator = self.arena.allocator();
        var found: ?usize = null;
        for (node.components, 0..) |comp, index| {
            if (std.mem.eql(u8, comp.name, component_name)) {
                found = index;
                break;
            }
        }
        const index = found orelse return false;
        const next = try allocator.alloc(model.GeneratedComponent, node.components.len - 1);
        var write: usize = 0;
        for (node.components, 0..) |comp, i| {
            if (i == index) continue;
            next[write] = comp;
            write += 1;
        }
        node.components = next;
        return true;
    }

    /// Remove one reflected field. If the component becomes empty it is removed too.
    pub fn clearNodeField(self: *SceneDocument, id: Id, component_name: []const u8, field_name: []const u8) Error!bool {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        const allocator = self.arena.allocator();
        var component_index: ?usize = null;
        for (node.components, 0..) |comp, index| {
            if (std.mem.eql(u8, comp.name, component_name)) {
                component_index = index;
                break;
            }
        }
        const index = component_index orelse return false;
        const existing = node.components[index];
        var field_index: ?usize = null;
        for (existing.fields, 0..) |field, i| {
            if (std.mem.eql(u8, field.name, field_name)) {
                field_index = i;
                break;
            }
        }
        const found = field_index orelse return false;
        if (existing.fields.len == 1) {
            const new_components = try allocator.alloc(model.GeneratedComponent, node.components.len - 1);
            var write: usize = 0;
            for (node.components, 0..) |comp, i| {
                if (i == index) continue;
                new_components[write] = comp;
                write += 1;
            }
            node.components = new_components;
            return true;
        }
        const new_fields = try allocator.alloc(model.FieldValue, existing.fields.len - 1);
        var write: usize = 0;
        for (existing.fields, 0..) |field, i| {
            if (i == found) continue;
            new_fields[write] = .{
                .name = field.name,
                .value = try copyValue(allocator, field.value),
            };
            write += 1;
        }
        const new_components = try allocator.alloc(model.GeneratedComponent, node.components.len);
        @memcpy(new_components, node.components);
        new_components[index] = .{ .name = existing.name, .fields = new_fields };
        node.components = new_components;
        return true;
    }

    pub fn setReference(self: *SceneDocument, reference: ?ReferenceImage) Error!void {
        if (reference) |image| {
            if (image.asset_path.len == 0 and image.visible) return error.InvalidReference;
            var copy = image;
            copy.asset_path = try self.arena.allocator().dupe(u8, image.asset_path);
            self.reference = copy;
        } else {
            self.reference = null;
        }
    }

    pub fn addModelInstance(
        self: *SceneDocument,
        id: Id,
        definition: *const model.Definition,
        assignments: []const model.ParamAssignment,
    ) model.DocumentError!void {
        try self.models.addInstance(id, definition, assignments);
    }

    /// Validate hierarchy, component/field names, and model-instance references.
    pub fn validate(self: *const SceneDocument) Error!void {
        var seen = std.AutoHashMapUnmanaged([16]u8, void){};
        defer seen.deinit(std.heap.page_allocator);
        for (self.nodes.items) |node| {
            if (node.id.isZero()) return error.InvalidNode;
            if (node.name.len == 0) return error.InvalidNode;
            if (seen.contains(node.id.bytes)) return error.DuplicateNodeId;
            try seen.put(std.heap.page_allocator, node.id.bytes, {});
            for (node.components) |comp| {
                if (comp.name.len == 0) return error.InvalidComponent;
                for (comp.fields) |field| {
                    if (field.name.len == 0) return error.InvalidComponent;
                }
            }
            if (node.kind == .model_instance and node.model_instance == null) return error.InvalidNode;
            if (node.kind == .tilemap and node.tilemap_asset == null) return error.InvalidNode;
            if (node.tilemap_asset) |asset| {
                if (asset.len == 0) return error.InvalidNode;
            }
            if (node.model_instance) |instance_id| {
                var found = false;
                for (self.models.instances.items) |instance| {
                    if (instance.id.eql(instance_id)) {
                        found = true;
                        break;
                    }
                }
                if (!found) return error.InvalidNode;
            }
        }
        for (self.nodes.items) |node| {
            if (node.parent) |parent_id| {
                if (self.findNodeConst(parent_id) == null) return error.ParentNotFound;
                var current: ?Id = parent_id;
                var guard: usize = 0;
                while (current) |ancestor_id| {
                    if (ancestor_id.eql(node.id)) return error.HierarchyCycle;
                    const ancestor = self.findNodeConst(ancestor_id) orelse return error.ParentNotFound;
                    current = ancestor.parent;
                    guard += 1;
                    if (guard > self.nodes.items.len + 1) return error.HierarchyCycle;
                }
            }
        }
    }
};

fn copyValue(allocator: Allocator, value: Value) !Value {
    return switch (value) {
        .f32, .f64, .i64, .u64, .boolean => value,
        .bytes => |bytes| .{ .bytes = try allocator.dupe(u8, bytes) },
    };
}

fn copyComponents(allocator: Allocator, source: []const model.GeneratedComponent) ![]model.GeneratedComponent {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(model.GeneratedComponent, source.len);
    for (source, 0..) |entry, index| {
        if (entry.name.len == 0) return error.InvalidComponent;
        const fields = try allocator.alloc(model.FieldValue, entry.fields.len);
        for (entry.fields, 0..) |field, field_index| {
            if (field.name.len == 0) return error.InvalidComponent;
            fields[field_index] = .{
                .name = try allocator.dupe(u8, field.name),
                .value = try copyValue(allocator, field.value),
            };
        }
        result[index] = .{
            .name = try allocator.dupe(u8, entry.name),
            .fields = fields,
        };
    }
    return result;
}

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

    fn writeId(self: *Writer, id: Id) !void {
        try self.raw(&id.bytes);
    }

    fn writeTransform(self: *Writer, transform: model.Transform) !void {
        for (transform.position) |value| try self.writeF32(value);
        for (transform.rotation_degrees) |value| try self.writeF32(value);
        for (transform.scale) |value| try self.writeF32(value);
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

    fn writeComponents(self: *Writer, components: []const model.GeneratedComponent) !void {
        try self.writeU32(@intCast(components.len));
        for (components) |comp| {
            try self.writeString(comp.name);
            try self.writeU32(@intCast(comp.fields.len));
            for (comp.fields) |field| {
                try self.writeString(field.name);
                try self.writeValue(field.value);
            }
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
        if (length > self.bytes.len - self.cursor) return error.CorruptSceneDocument;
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

    fn readF32(self: *Reader) !f32 {
        return @bitCast(try self.readU32());
    }

    fn readF64(self: *Reader) !f64 {
        return @bitCast(try self.readU64());
    }

    fn readBool(self: *Reader) !bool {
        const value = try self.readU8();
        if (value > 1) return error.CorruptSceneDocument;
        return value != 0;
    }

    fn readString(self: *Reader) ![]const u8 {
        return self.take(try self.readU32());
    }

    fn readId(self: *Reader) !Id {
        var id: Id = undefined;
        @memcpy(&id.bytes, try self.take(16));
        return id;
    }

    fn readTransform(self: *Reader) !model.Transform {
        var transform: model.Transform = .{};
        for (&transform.position) |*value| value.* = try self.readF32();
        for (&transform.rotation_degrees) |*value| value.* = try self.readF32();
        for (&transform.scale) |*value| value.* = try self.readF32();
        return transform;
    }

    fn readValue(self: *Reader) !Value {
        return switch (try self.readU8()) {
            0 => .{ .f32 = try self.readF32() },
            1 => .{ .f64 = try self.readF64() },
            2 => .{ .i64 = @bitCast(try self.readU64()) },
            3 => .{ .u64 = try self.readU64() },
            4 => .{ .boolean = try self.readBool() },
            5 => .{ .bytes = try self.readString() },
            else => error.CorruptSceneDocument,
        };
    }

    fn readComponents(self: *Reader, allocator: Allocator) ![]model.GeneratedComponent {
        const count = try self.readU32();
        if (count > self.bytes.len) return error.CorruptSceneDocument;
        const components = try allocator.alloc(model.GeneratedComponent, count);
        for (components) |*comp| {
            const comp_name = try self.readString();
            const field_count = try self.readU32();
            if (field_count > self.bytes.len) return error.CorruptSceneDocument;
            const fields = try allocator.alloc(model.FieldValue, field_count);
            for (fields) |*field| {
                field.* = .{
                    .name = try self.readString(),
                    .value = try self.readValue(),
                };
            }
            comp.* = .{ .name = comp_name, .fields = fields };
        }
        return components;
    }
};

pub fn encode(allocator: Allocator, document: *const SceneDocument, definitions: []const model.Definition) ![]u8 {
    try document.validate();
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();

    try writer.raw(magic);
    try writer.writeU32(format_version);
    try writer.writeString(document.name);
    try writer.writeU32(@intCast(document.nodes.items.len));

    for (document.nodes.items) |node| {
        try writer.writeId(node.id);
        if (node.parent) |parent_id| {
            try writer.writeU8(1);
            try writer.writeId(parent_id);
        } else {
            try writer.writeU8(0);
        }
        try writer.writeString(node.name);
        try writer.writeU8(@backingInt(node.kind));
        try writer.writeBool(node.visible);
        try writer.writeTransform(node.transform);
        if (node.script) |script_name| {
            try writer.writeU8(1);
            try writer.writeString(script_name);
        } else {
            try writer.writeU8(0);
        }
        if (node.model_instance) |instance_id| {
            try writer.writeU8(1);
            try writer.writeId(instance_id);
        } else {
            try writer.writeU8(0);
        }
        if (node.tilemap_asset) |tilemap_asset| {
            try writer.writeU8(1);
            try writer.writeString(tilemap_asset);
        } else {
            try writer.writeU8(0);
        }
        try writer.writeComponents(node.components);
    }

    if (document.reference) |image| {
        try writer.writeU8(1);
        try writer.writeString(image.asset_path);
        for (image.position) |value| try writer.writeF32(value);
        try writer.writeF32(image.yaw_degrees);
        try writer.writeF32(image.width);
        try writer.writeF32(image.opacity);
        try writer.writeBool(image.visible);
    } else {
        try writer.writeU8(0);
    }

    const model_bytes = try model_io.encode(allocator, &document.models, definitions);
    defer allocator.free(model_bytes);
    try writer.writeU32(@intCast(model_bytes.len));
    try writer.raw(model_bytes);

    return writer.finish();
}

pub fn decode(allocator: Allocator, bytes: []const u8, definitions: []const model.Definition) !SceneDocument {
    var reader: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try reader.take(magic.len), magic)) return error.BadSceneDocumentMagic;
    const encoded_version = try reader.readU32();
    if (encoded_version != format_version and encoded_version != legacy_format_version) return error.UnsupportedSceneDocumentVersion;

    var document = SceneDocument.init(allocator);
    {
        errdefer document.deinit();

        const name = try reader.readString();
        try document.setName(name);

        var scratch = std.heap.ArenaAllocator.init(allocator);
        defer scratch.deinit();
        const temp = scratch.allocator();

        const node_count = try reader.readU32();
        if (node_count > bytes.len) return error.CorruptSceneDocument;
        for (0..node_count) |_| {
            const id = try reader.readId();
            const has_parent = try reader.readU8();
            if (has_parent > 1) return error.CorruptSceneDocument;
            const parent: ?Id = if (has_parent == 1) try reader.readId() else null;
            const node_name = try reader.readString();
            const kind_value = try reader.readU8();
            const kind = std.enums.fromInt(NodeKind, kind_value) orelse return error.CorruptSceneDocument;
            const visible = try reader.readBool();
            const transform = try reader.readTransform();
            const has_script = try reader.readU8();
            if (has_script > 1) return error.CorruptSceneDocument;
            const script_name: ?[]const u8 = if (has_script == 1) try reader.readString() else null;
            const has_model_instance = try reader.readU8();
            if (has_model_instance > 1) return error.CorruptSceneDocument;
            const model_instance: ?Id = if (has_model_instance == 1) try reader.readId() else null;
            var tilemap_asset: ?[]const u8 = null;
            if (encoded_version == format_version) {
                const has_tilemap_asset = try reader.readU8();
                if (has_tilemap_asset > 1) return error.CorruptSceneDocument;
                if (has_tilemap_asset == 1) {
                    tilemap_asset = try reader.readString();
                }
            }
            _ = scratch.reset(.retain_capacity);
            const components = try reader.readComponents(temp);
            try document.insertNode(document.nodes.items.len, .{
                .id = id,
                .parent = parent,
                .name = node_name,
                .kind = kind,
                .visible = visible,
                .transform = transform,
                .script = script_name,
                .model_instance = model_instance,
                .tilemap_asset = tilemap_asset,
                .components = components,
            });
        }

        const has_reference = try reader.readU8();
        if (has_reference > 1) return error.CorruptSceneDocument;
        if (has_reference == 1) {
            var image = ReferenceImage{};
            image.asset_path = try reader.readString();
            for (&image.position) |*value| value.* = try reader.readF32();
            image.yaw_degrees = try reader.readF32();
            image.width = try reader.readF32();
            image.opacity = try reader.readF32();
            image.visible = try reader.readBool();
            try document.setReference(image);
        }

        const model_length = try reader.readU32();
        const model_bytes = try reader.take(model_length);
        if (reader.cursor != reader.bytes.len) return error.CorruptSceneDocument;
        var decoded_models = try model_io.decode(allocator, model_bytes, definitions);
        errdefer decoded_models.deinit();
        document.models.deinit();
        document.models = decoded_models;
    }

    document.validate() catch |err| {
        document.deinit();
        return err;
    };
    return document;
}

const testing = std.testing;

const doc_specs = [_]model.ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 3.0 } },
};
fn sceneModelGenerator(allocator: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    _ = params;
    const children = try allocator.dupe(model.GeneratedNode, &.{
        .{ .key = "body", .material = "wood" },
    });
    return .{ .key = "", .children = children };
}
const scene_definition = model.Definition{ .name = "shed", .specs = &doc_specs, .generate = sceneModelGenerator };
const scene_definitions = [_]model.Definition{scene_definition};

test "scene document round-trips nodes, hierarchy, fields, reference, and embedded models" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    try document.setName("animal-hospital");

    const root_id = Id.fromWords(1, 1);
    const counter_id = Id.fromWords(1, 2);
    const camera_id = Id.fromWords(1, 3);
    const model_id = Id.fromWords(1, 4);

    try document.addNode(.{ .id = root_id, .name = "Level", .kind = .group });
    try document.addNode(.{
        .id = counter_id,
        .parent = root_id,
        .name = "Reception Counter",
        .kind = .mesh,
        .transform = .{ .position = .{ -1.13, 0.55, 1.55 } },
        .components = &.{.{
            .name = "render.MeshInstance3D",
            .fields = &.{
                .{ .name = "mesh", .value = .{ .u64 = 7 } },
                .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
            },
        }},
    });
    try document.addNode(.{
        .id = camera_id,
        .parent = root_id,
        .name = "Reception Camera",
        .kind = .script,
        .script = "reception_camera",
        .visible = false,
    });
    try document.addModelInstance(model_id, &scene_definition, &.{
        .{ .name = "width", .value = .{ .float = 6.5 } },
    });
    try document.addNode(.{
        .id = Id.fromWords(1, 5),
        .name = "Shed",
        .kind = .model_instance,
        .model_instance = model_id,
    });
    try document.addNode(.{ .id = Id.fromWords(1, 6), .name = "Standalone" });
    try document.setNodeField(counter_id, "game.Hud", "color", .{ .bytes = &.{ 1, 2, 3, 4 } });
    try document.setNodeParent(Id.fromWords(1, 5), root_id);
    try document.setReference(.{
        .asset_path = "assets/reception-plan.png",
        .position = .{ 2, 0, -3 },
        .yaw_degrees = 15,
        .width = 32,
        .opacity = 0.6,
        .visible = true,
    });

    const encoded = try encode(testing.allocator, &document, &scene_definitions);
    defer testing.allocator.free(encoded);

    var restored = try decode(testing.allocator, encoded, &scene_definitions);
    defer restored.deinit();
    try testing.expectEqualStrings("animal-hospital", restored.name);
    try testing.expectEqual(@as(usize, 5), restored.nodes.items.len);

    const restored_counter = restored.findNodeConst(counter_id).?;
    try testing.expectEqualStrings("Reception Counter", restored_counter.name);
    try testing.expect(restored_counter.parent.?.eql(root_id));
    try testing.expect(restored_counter.transform.position[0] == -1.13);
    try testing.expectEqual(@as(usize, 2), restored_counter.components.len);
    try testing.expectEqual(@as(u64, 7), restored_counter.components[0].fields[0].value.u64);
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, restored_counter.components[1].fields[0].value.bytes);

    const restored_camera = restored.findNodeConst(camera_id).?;
    try testing.expectEqualStrings("reception_camera", restored_camera.script.?);
    try testing.expect(!restored_camera.visible);

    const restored_models = &restored.models;
    try testing.expectEqual(@as(usize, 1), restored_models.instances.items.len);
    try testing.expectEqual(@as(f64, 6.5), restored_models.instances.items[0].values[0].float);
    try testing.expectEqualStrings("assets/reception-plan.png", restored.reference.?.asset_path);
    try testing.expectEqual(@as(f32, 0.6), restored.reference.?.opacity);

    const encoded_again = try encode(testing.allocator, &restored, &scene_definitions);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);

    // Mutations: clearing a field removes empty components; removing a node removes descendants.
    try testing.expect(try restored.clearNodeField(counter_id, "game.Hud", "color"));
    try testing.expectEqual(@as(usize, 1), restored.findNode(counter_id).?.components.len);
    try testing.expect(!try restored.clearNodeField(counter_id, "game.Hud", "color"));
    try testing.expectEqual(@as(usize, 4), restored.removeNode(root_id));
    try testing.expect(restored.findNodeConst(root_id) == null);
    try testing.expect(restored.findNodeConst(counter_id) == null);
    try testing.expectEqual(@as(usize, 1), restored.nodes.items.len);
    try testing.expect(restored.findNodeConst(Id.fromWords(1, 6)) != null);
}

test "scene document hierarchy rejects cycles and invalid references" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    const a = Id.fromWords(2, 1);
    const b = Id.fromWords(2, 2);
    try document.addNode(.{ .id = a, .name = "A" });
    try document.addNode(.{ .id = b, .parent = a, .name = "B" });
    try testing.expectError(error.HierarchyCycle, document.setNodeParent(a, b));
    try testing.expectError(error.HierarchyCycle, document.setNodeParent(a, a));
    try testing.expectError(error.ParentNotFound, document.setNodeParent(a, Id.fromWords(9, 9)));
    try testing.expectError(error.DuplicateNodeId, document.addNode(.{ .id = a, .name = "Duplicate" }));
    try testing.expectError(error.InvalidReference, document.setReference(.{ .asset_path = "", .visible = true }));
    try document.setReference(.{ .asset_path = "", .visible = false });
    try testing.expectError(error.InvalidNode, document.addNode(.{ .id = Id.fromWords(2, 3), .name = "", .kind = .group }));
    try testing.expectError(error.InvalidComponent, document.addNode(.{ .id = Id.fromWords(2, 4), .name = "Bad", .kind = .group, .components = &.{.{ .name = "", .fields = &.{} }} }));
}

test "scene document decoder rejects corrupt data and bad headers" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    try document.addNode(.{ .id = Id.fromWords(3, 1), .name = "Root" });
    const encoded = try encode(testing.allocator, &document, &.{});
    defer testing.allocator.free(encoded);

    try testing.expectError(error.BadSceneDocumentMagic, decode(testing.allocator, "NOTMAGIC", &.{}));
    try testing.expectError(error.CorruptSceneDocument, decode(testing.allocator, encoded[0 .. encoded.len - 1], &.{}));
    try testing.expectError(error.UnsupportedSceneDocumentVersion, blk: {
        var bad = try testing.allocator.dupe(u8, encoded);
        defer testing.allocator.free(bad);
        std.mem.writeInt(u32, bad[magic.len .. magic.len + 4], 99, .little);
        break :blk decode(testing.allocator, bad, &.{});
    });
}

test "scene document v2 stores tilemap node asset references and v1 still decodes" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    try document.addNode(.{ .id = Id.fromWords(9, 1), .name = "Map", .kind = .tilemap });
    const map_id = Id.fromWords(9, 1);
    try document.setNodeTilemapAsset(map_id, "tiles/main");
    const encoded = try encode(testing.allocator, &document, &.{});
    defer testing.allocator.free(encoded);

    var restored = try decode(testing.allocator, encoded, &.{});
    defer restored.deinit();
    const restored_map = restored.findNodeConst(map_id).?;
    try testing.expectEqualStrings("tiles/main", restored_map.tilemap_asset.?);

    // A v1 document has no per-node tilemap reference field.
    var legacy_source = SceneDocument.init(testing.allocator);
    defer legacy_source.deinit();
    const legacy = try encode(testing.allocator, &legacy_source, &.{});
    defer testing.allocator.free(legacy);
    var version_buffer: [4]u8 = undefined;
    std.mem.writeInt(u32, &version_buffer, legacy_format_version, .little);
    const version_slice = legacy[magic.len .. magic.len + 4];
    @memcpy(version_slice, version_buffer[0..4]);
    var legacy_document = try decode(testing.allocator, legacy, &.{});
    defer legacy_document.deinit();
}
