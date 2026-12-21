//! Semantic undo/redo for authored scene-document edits.
//!
//! Commands store intent with before/after values, not widget state or ECS diffs. Names,
//! script bindings, component fields, reference-image annotations, and node add/remove
//! operations all round-trip through the same `SceneDocument` editing API used by the editor.

const std = @import("std");
const Id = @import("../core/id.zig").Id;
const component = @import("../ecs/component.zig");
const model = @import("../model.zig");
const model_io = @import("../model_io.zig");
const scene_document = @import("../scene_document.zig");
const tile_assets = @import("../tile_assets.zig");

const Value = component.Value;
const SceneDocument = scene_document.SceneDocument;
const SceneNode = scene_document.SceneNode;
const ReferenceImage = scene_document.ReferenceImage;
const NodeKind = scene_document.NodeKind;
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const HistoryError = error{
    OutOfMemory,
    NothingToUndo,
    NothingToRedo,
    BadDocumentMagic,
    UnsupportedDocumentVersion,
    CorruptDocument,
    UnknownDefinition,
    ParameterCountMismatch,
    InstanceAlreadyExists,
    InstanceNotFound,
    UnknownParameter,
    InvalidParameterType,
    InvalidOverride,
    AddedChildExists,
    AddedChildNotFound,
    TilemapNotFound,
    TilemapPatchMismatch,
} || scene_document.Error || tile_assets.Error;

fn dupeValue(allocator: Allocator, value: Value) !Value {
    return switch (value) {
        .bytes => |bytes| .{ .bytes = try allocator.dupe(u8, bytes) },
        else => value,
    };
}

fn freeValue(allocator: Allocator, value: Value) void {
    if (value == .bytes) allocator.free(value.bytes);
}

fn valueEql(a: Value, b: Value) bool {
    if (a.kind() != b.kind()) return false;
    return switch (a) {
        .f32 => |value| b.f32 == value,
        .f64 => |value| b.f64 == value,
        .i64 => |value| b.i64 == value,
        .u64 => |value| b.u64 == value,
        .boolean => |value| b.boolean == value,
        .bytes => |value| std.mem.eql(u8, value, b.bytes),
    };
}

fn stringEql(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

fn dupeOptionalString(allocator: Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |text| return try allocator.dupe(u8, text);
    return null;
}

fn freeOptionalString(allocator: Allocator, value: ?[]u8) void {
    if (value) |text| allocator.free(text);
}

fn referenceEql(a: ?ReferenceImage, b: ?ReferenceImage) bool {
    if (a == null or b == null) return a == null and b == null;
    const first = a.?;
    const second = b.?;
    return std.mem.eql(u8, first.asset_path, second.asset_path) and
        std.mem.eql(f32, &first.position, &second.position) and
        first.yaw_degrees == second.yaw_degrees and
        first.width == second.width and
        first.opacity == second.opacity and
        first.visible == second.visible;
}

const OwnedReference = struct {
    image: ReferenceImage,

    fn init(allocator: Allocator, source: ReferenceImage) !OwnedReference {
        var copy = source;
        copy.asset_path = try allocator.dupe(u8, source.asset_path);
        return .{ .image = copy };
    }

    fn deinit(self: *OwnedReference, allocator: Allocator) void {
        allocator.free(self.image.asset_path);
        self.* = undefined;
    }

    fn view(self: *const OwnedReference) ReferenceImage {
        return self.image;
    }
};

const OwnedValue = struct {
    value: Value,

    fn init(allocator: Allocator, source: Value) !OwnedValue {
        return .{ .value = try dupeValue(allocator, source) };
    }

    fn deinit(self: *OwnedValue, allocator: Allocator) void {
        freeValue(allocator, self.value);
        self.* = undefined;
    }

    fn view(self: *const OwnedValue) Value {
        return self.value;
    }
};

/// Deep-owned copy of one reflected component for whole-component add/remove commands.
const OwnedComponent = struct {
    component: model.GeneratedComponent,

    fn init(allocator: Allocator, source: model.GeneratedComponent) !OwnedComponent {
        const name = try allocator.dupe(u8, source.name);
        errdefer allocator.free(name);
        const fields = try allocator.alloc(model.FieldValue, source.fields.len);
        var initialized: usize = 0;
        errdefer {
            for (fields[0..initialized]) |field| {
                allocator.free(field.name);
                freeValue(allocator, field.value);
            }
            allocator.free(fields);
        }
        for (source.fields, 0..) |field, index| {
            const field_name = try allocator.dupe(u8, field.name);
            errdefer allocator.free(field_name);
            const value = try dupeValue(allocator, field.value);
            fields[index] = .{ .name = field_name, .value = value };
            initialized = index + 1;
        }
        return .{ .component = .{ .name = name, .fields = fields } };
    }

    fn deinit(self: *OwnedComponent, allocator: Allocator) void {
        allocator.free(self.component.name);
        for (self.component.fields) |field| {
            allocator.free(field.name);
            freeValue(allocator, field.value);
        }
        if (self.component.fields.len != 0) allocator.free(self.component.fields);
        self.* = undefined;
    }

    fn view(self: *const OwnedComponent) model.GeneratedComponent {
        return self.component;
    }
};

/// Deep-owned copy of a scene node. Node slices use the history allocator, not the document
/// arena, so removed nodes survive until their history entry is discarded.
const OwnedNode = struct {
    node: SceneNode,

    fn init(allocator: Allocator, source: SceneNode) !OwnedNode {
        var copy = source;
        copy.name = try allocator.dupe(u8, source.name);
        errdefer allocator.free(copy.name);
        if (source.script) |script_name| {
            copy.script = try allocator.dupe(u8, script_name);
        } else {
            copy.script = null;
        }
        errdefer freeOptionalString(allocator, @constCast(copy.script));
        if (source.components.len == 0) {
            copy.components = &.{};
            return .{ .node = copy };
        }
        const components = try allocator.alloc(model.GeneratedComponent, source.components.len);
        errdefer allocator.free(components);
        for (source.components, 0..) |comp, index| {
            components[index] = .{
                .name = try allocator.dupe(u8, comp.name),
                .fields = &.{},
            };
        }
        var initialized: usize = 0;
        errdefer {
            for (components[0..initialized]) |comp| {
                allocator.free(comp.name);
                for (comp.fields) |field| {
                    allocator.free(field.name);
                    freeValue(allocator, field.value);
                }
                if (comp.fields.len != 0) allocator.free(comp.fields);
            }
        }
        for (source.components, 0..) |comp, index| {
            if (comp.fields.len == 0) {
                initialized = index + 1;
                continue;
            }
            const fields = try allocator.alloc(model.FieldValue, comp.fields.len);
            for (comp.fields, 0..) |field, field_index| {
                fields[field_index] = .{
                    .name = try allocator.dupe(u8, field.name),
                    .value = try dupeValue(allocator, field.value),
                };
            }
            components[index].fields = fields;
            initialized = index + 1;
        }
        copy.components = components;
        return .{ .node = copy };
    }

    fn deinit(self: *OwnedNode, allocator: Allocator) void {
        allocator.free(self.node.name);
        freeOptionalString(allocator, if (self.node.script) |script_name| @constCast(script_name) else null);
        for (self.node.components) |comp| {
            allocator.free(comp.name);
            for (comp.fields) |field| {
                allocator.free(field.name);
                freeValue(allocator, field.value);
            }
            if (comp.fields.len != 0) allocator.free(comp.fields);
        }
        if (self.node.components.len != 0) allocator.free(self.node.components);
        self.* = undefined;
    }
};

const RemovedNode = struct {
    index: usize,
    node: OwnedNode,
};

/// Host callback context used to apply sparse tilemap cell/sample patches during undo and
/// redo. The history module stays asset-store agnostic; the editor runtime resolves names to
/// live tilemap assets and marks them dirty.
pub const TilemapContext = struct {
    userdata: ?*anyopaque = null,
    resolve: ?*const fn (?*anyopaque, []const u8) ?*tile_assets.Tilemap = null,
    markDirty: ?*const fn (?*anyopaque, []const u8) void = null,
};

const TilemapPatch = struct {
    asset: []u8,
    layer_index: u32,
    kind: tile_assets.LayerKind,
    entries: []tile_assets.PatchEntry,
};

const Edit = union(enum) {
    set_name: struct { id: Id, before: []u8, after: []u8 },
    set_visible: struct { id: Id, before: bool, after: bool },
    set_parent: struct { id: Id, before: ?Id, after: ?Id },
    set_transform: struct { id: Id, before: model.Transform, after: model.Transform },
    set_script: struct { id: Id, before: ?[]u8, after: ?[]u8 },
    set_field: struct {
        id: Id,
        component_name: []u8,
        field_name: []u8,
        before: ?OwnedValue,
        after: ?OwnedValue,
    },
    set_component: struct {
        id: Id,
        component_name: []u8,
        before: ?OwnedComponent,
        after: ?OwnedComponent,
    },
    set_reference: struct { before: ?OwnedReference, after: ?OwnedReference },
    set_model: struct { before: []u8, after: []u8 },
    add_node: struct { index: usize, node: OwnedNode },
    remove_node: struct { root: Id, removed: []RemovedNode },
    tilemap_patch: TilemapPatch,

    fn deinit(self: *Edit, allocator: Allocator) void {
        switch (self.*) {
            .set_name => |*edit| {
                allocator.free(edit.before);
                allocator.free(edit.after);
            },
            .set_visible, .set_parent, .set_transform => {},
            .set_script => |*edit| {
                freeOptionalString(allocator, edit.before);
                freeOptionalString(allocator, edit.after);
            },
            .set_field => |*edit| {
                allocator.free(edit.component_name);
                allocator.free(edit.field_name);
                if (edit.before) |*value| value.deinit(allocator);
                if (edit.after) |*value| value.deinit(allocator);
            },
            .set_component => |*edit| {
                allocator.free(edit.component_name);
                if (edit.before) |*value| value.deinit(allocator);
                if (edit.after) |*value| value.deinit(allocator);
            },
            .set_reference => |*edit| {
                if (edit.before) |*ref| ref.deinit(allocator);
                if (edit.after) |*ref| ref.deinit(allocator);
            },
            .set_model => |*edit| {
                allocator.free(edit.before);
                allocator.free(edit.after);
            },
            .add_node => |*edit| edit.node.deinit(allocator),
            .remove_node => |*edit| {
                for (edit.removed) |*removed| removed.node.deinit(allocator);
                if (edit.removed.len != 0) allocator.free(edit.removed);
            },
            .tilemap_patch => |*edit| {
                allocator.free(edit.asset);
                if (edit.entries.len != 0) allocator.free(edit.entries);
            },
        }
        self.* = undefined;
    }
};

const Entry = struct {
    label: []u8,
    edit: Edit,

    fn deinit(self: *Entry, allocator: Allocator) void {
        allocator.free(self.label);
        self.edit.deinit(allocator);
        self.* = undefined;
    }
};

pub const SceneHistory = struct {
    allocator: Allocator,
    entries: ArrayList(Entry) = .empty,
    cursor: usize = 0,
    definitions: []const model.Definition = &.{},

    pub fn init(allocator: Allocator) SceneHistory {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *SceneHistory) void {
        for (self.entries.items) |*entry| entry.deinit(self.allocator);
        self.entries.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn setDefinitions(self: *SceneHistory, definitions: []const model.Definition) void {
        self.definitions = definitions;
    }

    pub fn canUndo(self: *const SceneHistory) bool {
        return self.cursor > 0;
    }

    pub fn canRedo(self: *const SceneHistory) bool {
        return self.cursor < self.entries.items.len;
    }

    pub fn undoLabel(self: *const SceneHistory) ?[]const u8 {
        if (self.cursor == 0) return null;
        return self.entries.items[self.cursor - 1].label;
    }

    pub fn redoLabel(self: *const SceneHistory) ?[]const u8 {
        if (self.cursor >= self.entries.items.len) return null;
        return self.entries.items[self.cursor].label;
    }

    pub fn clear(self: *SceneHistory) void {
        for (self.entries.items) |*entry| entry.deinit(self.allocator);
        self.entries.clearRetainingCapacity();
        self.cursor = 0;
    }

    fn discardRedo(self: *SceneHistory) void {
        if (self.cursor >= self.entries.items.len) return;
        for (self.entries.items[self.cursor..]) |*entry| entry.deinit(self.allocator);
        self.entries.items.len = self.cursor;
    }

    fn append(self: *SceneHistory, label: []const u8, edit: Edit) !void {
        const label_copy = try self.allocator.dupe(u8, label);
        errdefer self.allocator.free(label_copy);
        self.discardRedo();
        try self.entries.append(self.allocator, .{ .label = label_copy, .edit = edit });
        self.cursor += 1;
    }

    fn restoreModel(self: *SceneHistory, document: *SceneDocument, bytes: []const u8) !void {
        var decoded = try model_io.decode(self.allocator, bytes, self.definitions);
        errdefer decoded.deinit();
        document.models.deinit();
        document.models = decoded;
    }

    /// Record a parametric model document edit as one undoable snapshot. The caller mutated
    /// `document.models`; this validates the resulting bytes and stores before/after snapshots.
    pub fn recordModelEdit(
        self: *SceneHistory,
        document: *SceneDocument,
        definitions: []const model.Definition,
        label: []const u8,
        before: []const u8,
        after: []const u8,
    ) !bool {
        if (std.mem.eql(u8, before, after)) return false;
        self.definitions = definitions;
        const before_copy = try self.allocator.dupe(u8, before);
        errdefer self.allocator.free(before_copy);
        const after_copy = try self.allocator.dupe(u8, after);
        errdefer self.allocator.free(after_copy);
        try self.restoreModel(document, after);
        self.append(label, .{ .set_model = .{ .before = before_copy, .after = after_copy } }) catch |err| {
            self.restoreModel(document, before) catch {};
            return err;
        };
        return true;
    }

    pub fn setNodeName(self: *SceneHistory, document: *SceneDocument, id: Id, name: []const u8) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        if (std.mem.eql(u8, node.name, name)) return false;
        const before = try self.allocator.dupe(u8, node.name);
        errdefer self.allocator.free(before);
        const after = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(after);
        try document.setNodeName(id, name);
        self.append("Rename node", .{ .set_name = .{ .id = id, .before = before, .after = after } }) catch |err| {
            document.setNodeName(id, before) catch {};
            return err;
        };
        return true;
    }

    pub fn setNodeVisible(self: *SceneHistory, document: *SceneDocument, id: Id, visible: bool) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        if (node.visible == visible) return false;
        const before = node.visible;
        try document.setNodeVisible(id, visible);
        self.append("Toggle visibility", .{ .set_visible = .{ .id = id, .before = before, .after = visible } }) catch |err| {
            document.setNodeVisible(id, before) catch {};
            return err;
        };
        return true;
    }

    pub fn setNodeParent(self: *SceneHistory, document: *SceneDocument, id: Id, parent: ?Id) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        if (node.parent == null and parent == null) return false;
        if (node.parent != null and parent != null and node.parent.?.eql(parent.?)) return false;
        const before = node.parent;
        try document.setNodeParent(id, parent);
        self.append("Reparent node", .{ .set_parent = .{ .id = id, .before = before, .after = parent } }) catch |err| {
            document.setNodeParent(id, before) catch {};
            return err;
        };
        return true;
    }

    pub fn setNodeTransform(self: *SceneHistory, document: *SceneDocument, id: Id, transform: model.Transform) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        if (node.transform.eql(transform)) return false;
        const before = node.transform;
        try document.setNodeTransform(id, transform);
        self.append("Transform node", .{ .set_transform = .{ .id = id, .before = before, .after = transform } }) catch |err| {
            document.setNodeTransform(id, before) catch {};
            return err;
        };
        return true;
    }

    pub fn setNodeScript(self: *SceneHistory, document: *SceneDocument, id: Id, script_name: ?[]const u8) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        if (stringEql(node.script, script_name)) return false;
        const before = try dupeOptionalString(self.allocator, node.script);
        errdefer freeOptionalString(self.allocator, before);
        const after = try dupeOptionalString(self.allocator, script_name);
        errdefer freeOptionalString(self.allocator, after);
        try document.setNodeScript(id, script_name);
        self.append("Set script", .{ .set_script = .{ .id = id, .before = before, .after = after } }) catch |err| {
            document.setNodeScript(id, if (before) |value| value else null) catch {};
            return err;
        };
        return true;
    }

    pub fn setNodeField(
        self: *SceneHistory,
        document: *SceneDocument,
        id: Id,
        component_name: []const u8,
        field_name: []const u8,
        value: Value,
    ) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        const existing = findField(document, node, component_name, field_name);
        if (existing) |current| {
            if (valueEql(current, value)) return false;
        }
        var before: ?OwnedValue = if (existing) |current| try OwnedValue.init(self.allocator, current) else null;
        errdefer if (before) |*owned| owned.deinit(self.allocator);
        var after = try OwnedValue.init(self.allocator, value);
        errdefer after.deinit(self.allocator);
        const component_copy = try self.allocator.dupe(u8, component_name);
        errdefer self.allocator.free(component_copy);
        const field_copy = try self.allocator.dupe(u8, field_name);
        errdefer self.allocator.free(field_copy);

        try document.setNodeField(id, component_name, field_name, value);
        self.append("Edit field", .{ .set_field = .{
            .id = id,
            .component_name = component_copy,
            .field_name = field_copy,
            .before = before,
            .after = after,
        } }) catch |err| {
            if (before) |previous| {
                document.setNodeField(id, component_name, field_name, previous.value) catch {};
            } else {
                _ = document.clearNodeField(id, component_name, field_name) catch {};
            }
            return err;
        };
        return true;
    }

    pub fn clearNodeField(
        self: *SceneHistory,
        document: *SceneDocument,
        id: Id,
        component_name: []const u8,
        field_name: []const u8,
    ) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        const existing = findField(document, node, component_name, field_name) orelse return false;
        var before = try OwnedValue.init(self.allocator, existing);
        errdefer before.deinit(self.allocator);
        const component_copy = try self.allocator.dupe(u8, component_name);
        errdefer self.allocator.free(component_copy);
        const field_copy = try self.allocator.dupe(u8, field_name);
        errdefer self.allocator.free(field_copy);
        _ = try document.clearNodeField(id, component_name, field_name);
        self.append("Clear field", .{ .set_field = .{
            .id = id,
            .component_name = component_copy,
            .field_name = field_copy,
            .before = before,
            .after = null,
        } }) catch |err| {
            document.setNodeField(id, component_name, field_name, before.value) catch {};
            return err;
        };
        return true;
    }

    pub fn addNodeComponent(
        self: *SceneHistory,
        document: *SceneDocument,
        id: Id,
        source: model.GeneratedComponent,
    ) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        for (node.components) |comp| {
            if (std.mem.eql(u8, comp.name, source.name)) return false;
        }
        const name_copy = try self.allocator.dupe(u8, source.name);
        errdefer self.allocator.free(name_copy);
        var after = try OwnedComponent.init(self.allocator, source);
        errdefer after.deinit(self.allocator);

        try document.setNodeComponent(id, source);
        self.append("Add component", .{ .set_component = .{
            .id = id,
            .component_name = name_copy,
            .before = null,
            .after = after,
        } }) catch |err| {
            _ = document.removeNodeComponent(id, source.name) catch {};
            return err;
        };
        return true;
    }

    pub fn removeNodeComponent(
        self: *SceneHistory,
        document: *SceneDocument,
        id: Id,
        component_name: []const u8,
    ) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        var existing: ?*const model.GeneratedComponent = null;
        for (node.components) |*comp| {
            if (std.mem.eql(u8, comp.name, component_name)) {
                existing = comp;
                break;
            }
        }
        const source = existing orelse return false;
        const name_copy = try self.allocator.dupe(u8, component_name);
        errdefer self.allocator.free(name_copy);
        var before = try OwnedComponent.init(self.allocator, source.*);
        errdefer before.deinit(self.allocator);

        _ = try document.removeNodeComponent(id, component_name);
        self.append("Remove component", .{ .set_component = .{
            .id = id,
            .component_name = name_copy,
            .before = before,
            .after = null,
        } }) catch |err| {
            document.setNodeComponent(id, before.view()) catch {};
            return err;
        };
        return true;
    }

    pub fn setReference(self: *SceneHistory, document: *SceneDocument, reference: ?ReferenceImage) HistoryError!bool {
        if (referenceEql(document.reference, reference)) return false;
        var before: ?OwnedReference = if (document.reference) |image| try OwnedReference.init(self.allocator, image) else null;
        errdefer if (before) |*owned| owned.deinit(self.allocator);
        var after: ?OwnedReference = if (reference) |image| try OwnedReference.init(self.allocator, image) else null;
        errdefer if (after) |*owned| owned.deinit(self.allocator);

        try document.setReference(reference);
        self.append("Edit reference image", .{ .set_reference = .{ .before = before, .after = after } }) catch |err| {
            document.setReference(if (before) |owned| owned.view() else null) catch {};
            return err;
        };
        return true;
    }

    pub fn addNode(self: *SceneHistory, document: *SceneDocument, index: usize, node: SceneNode) HistoryError!void {
        const clamped = @min(index, document.nodes.items.len);
        try document.insertNode(clamped, node);
        var owned = OwnedNode.init(self.allocator, node) catch |err| {
            _ = document.removeNode(node.id);
            return err;
        };
        self.append("Add node", .{ .add_node = .{ .index = clamped, .node = owned } }) catch |err| {
            _ = document.removeNode(node.id);
            owned.deinit(self.allocator);
            return err;
        };
    }

    pub fn removeNode(self: *SceneHistory, document: *SceneDocument, id: Id) HistoryError!usize {
        if (document.findNode(id) == null) return 0;
        var removed: ArrayList(RemovedNode) = .empty;
        errdefer {
            for (removed.items) |*entry| entry.node.deinit(self.allocator);
            removed.deinit(self.allocator);
        }
        for (document.nodes.items, 0..) |node, index| {
            if (!document.isInSubtree(node.id, id)) continue;
            var owned = try OwnedNode.init(self.allocator, node);
            errdefer owned.deinit(self.allocator);
            try removed.append(self.allocator, .{ .index = index, .node = owned });
        }
        const count = document.removeNode(id);
        if (count == 0) return 0;
        const removed_slice = try removed.toOwnedSlice(self.allocator);
        self.append("Remove node", .{ .remove_node = .{
            .root = id,
            .removed = removed_slice,
        } }) catch |err| {
            // Reinsert the captured subtree if history allocation failed.
            for (removed_slice) |*entry| {
                document.insertNode(entry.index, entry.node.node) catch {};
                entry.node.deinit(self.allocator);
            }
            self.allocator.free(removed_slice);
            return err;
        };
        return count;
    }

    /// Record one sparse tilemap patch entry (one brush stroke, rectangle, or flood fill).
    /// Returns false and records nothing when `entries` is empty.
    pub fn recordTilemapPatch(
        self: *SceneHistory,
        asset: []const u8,
        layer_index: usize,
        kind: tile_assets.LayerKind,
        entries: []const tile_assets.PatchEntry,
        label: []const u8,
    ) HistoryError!bool {
        if (entries.len == 0) return false;
        const owned_asset = try self.allocator.dupe(u8, asset);
        errdefer self.allocator.free(owned_asset);
        const owned_entries = try self.allocator.dupe(tile_assets.PatchEntry, entries);
        errdefer self.allocator.free(owned_entries);
        try self.append(label, .{ .tilemap_patch = .{
            .asset = owned_asset,
            .layer_index = @intCast(layer_index),
            .kind = kind,
            .entries = owned_entries,
        } });
        return true;
    }

    fn applyTilemapEdit(
        self: *SceneHistory,
        entry: *const TilemapPatch,
        context: TilemapContext,
        document: *SceneDocument,
        forward: bool,
    ) HistoryError!void {
        _ = document;
        _ = self;
        const resolve = context.resolve orelse return error.TilemapNotFound;
        const tilemap = resolve(context.userdata, entry.asset) orelse return error.TilemapNotFound;
        if (entry.layer_index >= tilemap.layers.items.len) return error.TilemapPatchMismatch;
        if (tilemap.layers.items[entry.layer_index].kind != entry.kind) return error.TilemapPatchMismatch;
        try tile_assets.applyPatch(tilemap, entry.layer_index, entry.entries, forward);
        if (context.markDirty) |mark| mark(context.userdata, entry.asset);
    }

    pub fn undo(self: *SceneHistory, document: *SceneDocument) HistoryError!void {
        return self.undoContext(document, .{});
    }

    pub fn undoContext(self: *SceneHistory, document: *SceneDocument, context: TilemapContext) HistoryError!void {
        if (self.cursor == 0) return error.NothingToUndo;
        const edit = &self.entries.items[self.cursor - 1].edit;
        switch (edit.*) {
            .set_name => |entry| try document.setNodeName(entry.id, entry.before),
            .set_visible => |entry| try document.setNodeVisible(entry.id, entry.before),
            .set_parent => |entry| try document.setNodeParent(entry.id, entry.before),
            .set_transform => |entry| try document.setNodeTransform(entry.id, entry.before),
            .set_script => |entry| try document.setNodeScript(entry.id, if (entry.before) |value| value else null),
            .set_field => |entry| {
                if (entry.before) |value| {
                    try document.setNodeField(entry.id, entry.component_name, entry.field_name, value.view());
                } else {
                    _ = try document.clearNodeField(entry.id, entry.component_name, entry.field_name);
                }
            },
            .set_component => |entry| {
                if (entry.before) |value| {
                    try document.setNodeComponent(entry.id, value.view());
                } else {
                    _ = try document.removeNodeComponent(entry.id, entry.component_name);
                }
            },
            .set_reference => |entry| try document.setReference(if (entry.before) |value| value.view() else null),
            .set_model => |entry| try self.restoreModel(document, entry.before),
            .add_node => |entry| {
                const index = document.nodeIndex(entry.node.node.id) orelse return error.NodeNotFound;
                _ = document.removeNodeAt(index);
            },
            .remove_node => |entry| {
                for (entry.removed) |*removed_entry| {
                    try document.insertNode(removed_entry.index, removed_entry.node.node);
                }
            },
            .tilemap_patch => |*entry| try self.applyTilemapEdit(entry, context, document, false),
        }
        self.cursor -= 1;
    }

    pub fn redo(self: *SceneHistory, document: *SceneDocument) HistoryError!void {
        return self.redoContext(document, .{});
    }

    pub fn redoContext(self: *SceneHistory, document: *SceneDocument, context: TilemapContext) HistoryError!void {
        if (self.cursor >= self.entries.items.len) return error.NothingToRedo;
        const edit = &self.entries.items[self.cursor].edit;
        switch (edit.*) {
            .set_name => |entry| try document.setNodeName(entry.id, entry.after),
            .set_visible => |entry| try document.setNodeVisible(entry.id, entry.after),
            .set_parent => |entry| try document.setNodeParent(entry.id, entry.after),
            .set_transform => |entry| try document.setNodeTransform(entry.id, entry.after),
            .set_script => |entry| try document.setNodeScript(entry.id, if (entry.after) |value| value else null),
            .set_field => |entry| {
                if (entry.after) |value| {
                    try document.setNodeField(entry.id, entry.component_name, entry.field_name, value.view());
                } else {
                    _ = try document.clearNodeField(entry.id, entry.component_name, entry.field_name);
                }
            },
            .set_component => |entry| {
                if (entry.after) |value| {
                    try document.setNodeComponent(entry.id, value.view());
                } else {
                    _ = try document.removeNodeComponent(entry.id, entry.component_name);
                }
            },
            .set_reference => |entry| try document.setReference(if (entry.after) |value| value.view() else null),
            .set_model => |entry| try self.restoreModel(document, entry.after),
            .add_node => |entry| try document.insertNode(entry.index, entry.node.node),
            .remove_node => |entry| _ = document.removeNode(entry.root),
            .tilemap_patch => |*entry| try self.applyTilemapEdit(entry, context, document, true),
        }
        self.cursor += 1;
    }
};

fn findField(document: *const SceneDocument, node: *const SceneNode, component_name: []const u8, field_name: []const u8) ?Value {
    _ = document;
    for (node.components) |comp| {
        if (!std.mem.eql(u8, comp.name, component_name)) continue;
        for (comp.fields) |field| {
            if (std.mem.eql(u8, field.name, field_name)) return field.value;
        }
    }
    return null;
}

const testing = std.testing;

test "scene history adds and removes whole reflected components" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();
    const node_id = Id.derive(.{ .bytes = @splat(0x11) }, "node");
    try document.addNode(.{ .id = node_id, .name = "node" });

    const vector = [_]f32{ 0.1, 0.2, 0.3, 0.4, 0.5, 0.6 };
    const fields = [_]model.FieldValue{
        .{ .name = "shear", .value = .{ .bytes = std.mem.sliceAsBytes(&vector) } },
    };
    const component_value = model.GeneratedComponent{ .name = "render.Shear3D", .fields = &fields };
    try testing.expect(try history.addNodeComponent(&document, node_id, component_value));
    try testing.expect(!try history.addNodeComponent(&document, node_id, component_value));
    try testing.expect(document.findNodeComponentConst(node_id, "render.Shear3D") != null);

    try history.undo(&document);
    try testing.expect(document.findNodeComponentConst(node_id, "render.Shear3D") == null);
    try history.redo(&document);
    const restored = document.findNodeComponentConst(node_id, "render.Shear3D") orelse return error.TestExpectedEqual;
    try testing.expectEqual(@as(usize, 1), restored.fields.len);
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&vector), restored.fields[0].value.bytes);

    try testing.expect(try history.removeNodeComponent(&document, node_id, "render.Shear3D"));
    try testing.expect(!try history.removeNodeComponent(&document, node_id, "render.Shear3D"));
    try history.undo(&document);
    const after_undo = document.findNodeComponentConst(node_id, "render.Shear3D") orelse return error.TestExpectedEqual;
    try testing.expectEqual(@as(usize, 1), after_undo.fields.len);
    try history.redo(&document);
    try testing.expect(document.findNodeComponentConst(node_id, "render.Shear3D") == null);
}

test "scene history undoes/redoes names, transforms, fields, reference, and node add/remove" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();

    const root = Id.fromWords(10, 1);
    const child = Id.fromWords(10, 2);
    try history.addNode(&document, 0, .{ .id = root, .name = "Root" });
    try history.addNode(&document, 1, .{ .id = child, .parent = root, .name = "Child" });
    try testing.expectEqual(@as(usize, 2), document.nodes.items.len);

    try testing.expect(try history.setNodeName(&document, child, "Renamed"));
    try testing.expectEqualStrings("Renamed", document.findNode(child).?.name);
    try history.undo(&document);
    try testing.expectEqualStrings("Child", document.findNode(child).?.name);
    try history.redo(&document);
    try testing.expectEqualStrings("Renamed", document.findNode(child).?.name);

    const transform = model.Transform{ .position = .{ 1, 2, 3 }, .rotation_degrees = .{ 0, 45, 0 }, .scale = .{ 2, 2, 2 } };
    try testing.expect(try history.setNodeTransform(&document, child, transform));
    try testing.expect(try history.setNodeField(&document, child, "test.Health", "current", .{ .u64 = 5 }));
    try testing.expect(try history.setNodeField(&document, child, "test.Health", "current", .{ .u64 = 9 }));
    try testing.expectEqual(@as(u64, 9), document.findNode(child).?.components[0].fields[0].value.u64);
    try history.undo(&document);
    try testing.expectEqual(@as(u64, 5), document.findNode(child).?.components[0].fields[0].value.u64);
    try history.undo(&document);
    try testing.expectEqual(@as(usize, 0), document.findNode(child).?.components.len);
    try history.redo(&document);
    try history.redo(&document);
    try testing.expectEqual(@as(u64, 9), document.findNode(child).?.components[0].fields[0].value.u64);

    try testing.expect(try history.setReference(&document, .{ .asset_path = "plan.png", .opacity = 0.4 }));
    try history.undo(&document);
    try testing.expect(document.reference == null);
    try history.redo(&document);
    try testing.expectEqualStrings("plan.png", document.reference.?.asset_path);

    try testing.expect(try history.setNodeParent(&document, child, null));
    try history.undo(&document);
    try testing.expect(document.findNode(child).?.parent.?.eql(root));
    try history.redo(&document);
    try testing.expect(document.findNode(child).?.parent == null);

    // Remove a subtree and restore it at its original authored index.
    const grandchild = Id.fromWords(10, 3);
    try history.addNode(&document, 2, .{ .id = grandchild, .parent = child, .name = "Grandchild" });
    try testing.expectEqual(@as(usize, 2), try history.removeNode(&document, child));
    try testing.expect(document.findNode(child) == null);
    try history.undo(&document);
    try testing.expect(document.findNodeConst(child) != null);
    try testing.expect(document.findNodeConst(grandchild) != null);
    try testing.expectEqual(@as(usize, 3), document.nodes.items.len);
    try history.redo(&document);
    try testing.expect(document.findNode(child) == null);

    // New edits discard the redo branch.
    try testing.expect(try history.setNodeName(&document, root, "New Branch"));
    try testing.expect(!history.canRedo());
    try testing.expectEqualStrings("New Branch", document.findNode(root).?.name);
    try testing.expectError(error.NothingToRedo, history.redo(&document));
}

test "scene history rejects invalid edits without polluting history" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();
    const root = Id.fromWords(20, 1);
    const child = Id.fromWords(20, 2);
    try history.addNode(&document, 0, .{ .id = root, .name = "Root" });
    try history.addNode(&document, 1, .{ .id = child, .parent = root, .name = "Child" });
    try testing.expectError(error.HierarchyCycle, history.setNodeParent(&document, root, child));
    try testing.expect(!history.canUndo() == false);
    const cursor_entries = history.entries.items.len;
    try history.undo(&document);
    try testing.expectEqual(@as(usize, 1), document.nodes.items.len);
    // Reparenting failure did not create a history entry.
    var check = SceneHistory.init(testing.allocator);
    defer check.deinit();
    try check.addNode(&document, 1, .{ .id = Id.fromWords(20, 3), .name = "Other" });
    try testing.expectError(error.NodeNotFound, check.setNodeName(&document, Id.fromWords(99, 1), "No"));
    try testing.expectEqual(@as(usize, 1), check.entries.items.len);
    _ = cursor_entries;
}

test "scene history applies sparse tilemap patches through callback context and interleaves node edits" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();
    const node_id = Id.fromWords(40, 1);
    try history.addNode(&document, 0, .{ .id = node_id, .name = "Root" });

    var map = try tile_assets.Tilemap.init(testing.allocator, "tiles", 3, 2, 1.0);
    defer map.deinit();
    const layer = try map.addPlainLayer("ground");
    const auto_layer = try map.addAutoTileLayer("rock", "rock");
    var dirty_marks: usize = 0;

    const Resolve = struct {
        map: *tile_assets.Tilemap,
        marks: *usize,
    };
    var wrapper = Resolve{ .map = &map, .marks = &dirty_marks };
    const resolve_fn = struct {
        fn resolve(userdata: ?*anyopaque, asset: []const u8) ?*tile_assets.Tilemap {
            _ = asset;
            const state: *Resolve = @ptrCast(@alignCast(userdata.?));
            return state.map;
        }
    }.resolve;
    const mark_fn = struct {
        fn mark(userdata: ?*anyopaque, asset: []const u8) void {
            _ = asset;
            const state: *Resolve = @ptrCast(@alignCast(userdata.?));
            state.marks.* += 1;
        }
    }.mark;
    const context = TilemapContext{ .userdata = &wrapper, .resolve = resolve_fn, .markDirty = mark_fn };

    const updates = [_]tile_assets.CellUpdate{ .{ .index = 0, .value = 2 }, .{ .index = 4, .value = 2 } };
    const patch = (try tile_assets.applyLayerPatch(testing.allocator, &map, layer, &updates)).?;
    defer testing.allocator.free(patch);
    try testing.expect(try history.recordTilemapPatch("main", layer, .plain, patch, "Brush stroke"));
    try testing.expect(try history.setNodeName(&document, node_id, "Renamed"));
    const sample_updates = [_]tile_assets.CellUpdate{.{ .index = 1, .value = 1 }};
    const sample_patch = (try tile_assets.applyLayerPatch(testing.allocator, &map, auto_layer, &sample_updates)).?;
    defer testing.allocator.free(sample_patch);
    try testing.expect(try history.recordTilemapPatch("main", auto_layer, .auto_tile, sample_patch, "Auto-tile stroke"));
    try testing.expect(!try history.recordTilemapPatch("main", layer, .plain, &.{}, "Empty"));

    // Undo auto-tile sample, then node rename, then plain stroke.
    try history.undoContext(&document, context);
    try testing.expectEqual(@as(u8, 0), map.layers.items[auto_layer].samples[1]);
    try testing.expectEqualStrings("Renamed", document.findNode(node_id).?.name);
    try history.undoContext(&document, context);
    try testing.expectEqualStrings("Root", document.findNodeConst(node_id).?.name);
    try history.undoContext(&document, context);
    try testing.expectEqual(@as(u32, 0), map.layers.items[layer].plain_tiles[0]);
    try testing.expectEqual(@as(u32, 0), map.layers.items[layer].plain_tiles[4]);
    try testing.expectEqual(@as(usize, 2), dirty_marks);

    // Redo restores the plain stroke, rename, and auto-tile sample in order.
    try history.redoContext(&document, context);
    try testing.expectEqual(@as(u32, 2), map.layers.items[layer].plain_tiles[0]);
    try testing.expectEqualStrings("Root", document.findNode(node_id).?.name);
    try history.redoContext(&document, context);
    try testing.expectEqualStrings("Renamed", document.findNode(node_id).?.name);
    try history.redoContext(&document, context);
    try testing.expectEqual(@as(u8, 1), map.layers.items[auto_layer].samples[1]);
    try testing.expectEqual(@as(usize, 4), dirty_marks);

    // Missing resolver or wrong layer kind fails atomically and leaves the cursor intact.
    try testing.expectError(error.TilemapNotFound, history.undo(&document));
    var wrong_wrapper = Resolve{ .map = &map, .marks = &dirty_marks };
    const wrong_kind_context = TilemapContext{ .userdata = &wrong_wrapper, .resolve = resolve_fn };
    map.layers.items[auto_layer].kind = .plain;
    try testing.expectError(error.TilemapPatchMismatch, history.undoContext(&document, wrong_kind_context));
    map.layers.items[auto_layer].kind = .auto_tile;
    try testing.expect(history.canRedo() == false);
}
