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
const prefab = @import("../prefab.zig");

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
    BadPrefabDocumentMagic,
    UnsupportedPrefabDocumentVersion,
    CorruptPrefabData,
    DuplicateInstanceId,
    BadSceneDocumentMagic,
    UnsupportedSceneDocumentVersion,
    CorruptSceneDocument,
    DataAssetContextMissing,
    LevelAssetContextMissing,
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
const TransformChange = struct {
    id: Id,
    before: model.Transform,
    after: model.Transform,
};

pub const TransformChangeRequest = struct {
    id: Id,
    transform: model.Transform,
};

const FieldChangeKind = enum { component_field, behavior_param };

const FieldChange = struct {
    id: Id,
    kind: FieldChangeKind,
    component_name: []u8 = &.{},
    field_name: []u8 = &.{},
    behavior_name: []u8 = &.{},
    param_name: []u8 = &.{},
    before: ?OwnedValue = null,
    after: ?OwnedValue = null,

    fn deinit(self: *FieldChange, allocator: Allocator) void {
        if (self.component_name.len != 0) allocator.free(self.component_name);
        if (self.field_name.len != 0) allocator.free(self.field_name);
        if (self.behavior_name.len != 0) allocator.free(self.behavior_name);
        if (self.param_name.len != 0) allocator.free(self.param_name);
        if (self.before) |*value| value.deinit(allocator);
        if (self.after) |*value| value.deinit(allocator);
        self.* = undefined;
    }
};

/// One requested change in a batched authored edit. `value == null` clears an authored
/// component field or behavior parameter override.
pub const FieldChangeRequest = struct {
    id: Id,
    component_name: ?[]const u8 = null,
    field_name: ?[]const u8 = null,
    behavior_name: ?[]const u8 = null,
    param_name: ?[]const u8 = null,
    value: ?Value = null,
};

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

fn dupeBehaviorParams(allocator: Allocator, source: []const scene_document.BehaviorParam) ![]scene_document.BehaviorParam {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(scene_document.BehaviorParam, source.len);
    var filled: usize = 0;
    errdefer {
        for (result[0..filled]) |param| {
            allocator.free(param.name);
            freeValue(allocator, param.value);
        }
        allocator.free(result);
    }
    for (source, 0..) |param, index| {
        const name = try allocator.dupe(u8, param.name);
        errdefer allocator.free(name);
        const value = try dupeValue(allocator, param.value);
        result[index] = .{ .name = name, .value = value };
        filled += 1;
    }
    return result;
}

fn freeBehaviorParamsOwned(allocator: Allocator, params: []const scene_document.BehaviorParam) void {
    for (params) |param| {
        allocator.free(param.name);
        freeValue(allocator, param.value);
    }
    if (params.len != 0) allocator.free(@constCast(params));
}

/// Deep-owned copy of one behavior attachment including explicit overrides and behavior data.
const OwnedBehavior = struct {
    attachment: scene_document.BehaviorAttachment,

    fn init(allocator: Allocator, source: scene_document.BehaviorAttachment) !OwnedBehavior {
        const name = try allocator.dupe(u8, source.name);
        errdefer allocator.free(name);
        const params = try dupeBehaviorParams(allocator, source.params);
        errdefer freeBehaviorParamsOwned(allocator, params);
        const data = try dupeBehaviorParams(allocator, source.data);
        return .{ .attachment = .{ .name = name, .params = params, .data = data } };
    }

    fn deinit(self: *OwnedBehavior, allocator: Allocator) void {
        allocator.free(self.attachment.name);
        freeBehaviorParamsOwned(allocator, self.attachment.params);
        freeBehaviorParamsOwned(allocator, self.attachment.data);
        self.* = undefined;
    }

    fn view(self: *const OwnedBehavior) scene_document.BehaviorAttachment {
        return self.attachment;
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
        copy.script = try dupeOptionalString(allocator, source.script);
        errdefer freeOptionalString(allocator, @constCast(copy.script));
        copy.tilemap_asset = try dupeOptionalString(allocator, source.tilemap_asset);
        errdefer freeOptionalString(allocator, @constCast(copy.tilemap_asset));
        copy.prefab_asset = try dupeOptionalString(allocator, source.prefab_asset);
        errdefer freeOptionalString(allocator, @constCast(copy.prefab_asset));
        copy.level_asset = try dupeOptionalString(allocator, source.level_asset);
        errdefer freeOptionalString(allocator, @constCast(copy.level_asset));

        copy.behaviors = &.{};
        if (source.behaviors.len != 0) {
            const behaviors = try allocator.alloc(scene_document.BehaviorAttachment, source.behaviors.len);
            var filled_behaviors: usize = 0;
            errdefer {
                for (behaviors[0..filled_behaviors]) |behavior| {
                    allocator.free(behavior.name);
                    freeBehaviorParamsOwned(allocator, behavior.params);
                    freeBehaviorParamsOwned(allocator, behavior.data);
                }
                allocator.free(behaviors);
            }
            for (source.behaviors, 0..) |behavior, index| {
                const bname = try allocator.dupe(u8, behavior.name);
                errdefer allocator.free(bname);
                const params = try dupeBehaviorParams(allocator, behavior.params);
                errdefer freeBehaviorParamsOwned(allocator, params);
                const data = try dupeBehaviorParams(allocator, behavior.data);
                errdefer freeBehaviorParamsOwned(allocator, data);
                behaviors[index] = .{ .name = bname, .params = params, .data = data };
                filled_behaviors = index + 1;
            }
            copy.behaviors = behaviors;
        }

        copy.components = &.{};
        if (source.components.len != 0) {
            const components = try allocator.alloc(model.GeneratedComponent, source.components.len);
            var filled_components: usize = 0;
            errdefer {
                for (components[0..filled_components]) |comp| {
                    allocator.free(comp.name);
                    for (comp.fields) |field| {
                        allocator.free(field.name);
                        freeValue(allocator, field.value);
                    }
                    if (comp.fields.len != 0) allocator.free(comp.fields);
                }
                allocator.free(components);
            }
            for (source.components, 0..) |comp, index| {
                const cname = try allocator.dupe(u8, comp.name);
                errdefer allocator.free(cname);
                var fields: []model.FieldValue = &.{};
                if (comp.fields.len != 0) {
                    const allocated_fields = try allocator.alloc(model.FieldValue, comp.fields.len);
                    var filled_fields: usize = 0;
                    errdefer {
                        for (allocated_fields[0..filled_fields]) |field| {
                            allocator.free(field.name);
                            freeValue(allocator, field.value);
                        }
                        allocator.free(allocated_fields);
                    }
                    for (comp.fields, 0..) |field, field_index| {
                        const fname = try allocator.dupe(u8, field.name);
                        errdefer allocator.free(fname);
                        const value = try dupeValue(allocator, field.value);
                        allocated_fields[field_index] = .{ .name = fname, .value = value };
                        filled_fields = field_index + 1;
                    }
                    fields = allocated_fields;
                }
                components[index] = .{ .name = cname, .fields = fields };
                filled_components = index + 1;
            }
            copy.components = components;
        }
        return .{ .node = copy };
    }

    fn deinit(self: *OwnedNode, allocator: Allocator) void {
        allocator.free(self.node.name);
        freeOptionalString(allocator, if (self.node.script) |script_name| @constCast(script_name) else null);
        freeOptionalString(allocator, if (self.node.tilemap_asset) |asset| @constCast(asset) else null);
        freeOptionalString(allocator, if (self.node.prefab_asset) |asset| @constCast(asset) else null);
        freeOptionalString(allocator, if (self.node.level_asset) |asset| @constCast(asset) else null);
        for (self.node.behaviors) |behavior| {
            allocator.free(behavior.name);
            freeBehaviorParamsOwned(allocator, behavior.params);
            freeBehaviorParamsOwned(allocator, behavior.data);
        }
        if (self.node.behaviors.len != 0) allocator.free(self.node.behaviors);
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

const AddedNode = struct {
    index: usize,
    node: OwnedNode,
};

/// Deep-owned snapshot of one or more selected subtrees. The clipboard is independent of any
/// scene, so copied nodes can be pasted into another scene with fresh IDs and remapped parents.
pub const Clipboard = struct {
    allocator: Allocator,
    nodes: ArrayList(OwnedNode) = .empty,

    pub fn init(allocator: Allocator) Clipboard {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Clipboard) void {
        self.clear();
        self.nodes.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clear(self: *Clipboard) void {
        for (self.nodes.items) |*entry| entry.deinit(self.allocator);
        self.nodes.clearRetainingCapacity();
    }

    fn hasId(self: *const Clipboard, id: Id) bool {
        for (self.nodes.items) |entry| {
            if (entry.node.id.eql(id)) return true;
        }
        return false;
    }

    fn indexOf(self: *const Clipboard, id: Id) ?usize {
        for (self.nodes.items, 0..) |entry, index| {
            if (entry.node.id.eql(id)) return index;
        }
        return null;
    }

    fn rootIndices(self: *const Clipboard, allocator: Allocator) ![]usize {
        var roots: ArrayList(usize) = .empty;
        errdefer roots.deinit(allocator);
        for (self.nodes.items, 0..) |entry, index| {
            if (entry.node.parent) |parent| {
                if (self.hasId(parent)) continue;
            }
            try roots.append(allocator, index);
        }
        return roots.toOwnedSlice(allocator);
    }

    /// Capture all descendants of the selected roots in document order.
    pub fn capture(self: *Clipboard, document: *const SceneDocument, selected: []const Id) HistoryError!usize {
        self.clear();
        for (document.nodes.items) |node| {
            var include = false;
            for (selected) |root_id| {
                if (document.isInSubtree(node.id, root_id)) {
                    include = true;
                    break;
                }
            }
            if (!include) continue;
            var owned = try OwnedNode.init(self.allocator, node);
            errdefer owned.deinit(self.allocator);
            try self.nodes.append(self.allocator, owned);
        }
        return self.nodes.items.len;
    }

    pub fn rootCount(self: *const Clipboard) usize {
        const roots = self.rootIndices(self.allocator) catch return 0;
        defer self.allocator.free(roots);
        return roots.len;
    }

    pub fn rootParentAt(self: *const Clipboard, ordinal: usize) ?Id {
        const roots = self.rootIndices(self.allocator) catch return null;
        defer self.allocator.free(roots);
        if (ordinal >= roots.len) return null;
        return self.nodes.items[roots[ordinal]].node.parent;
    }

    pub fn rootNameAt(self: *const Clipboard, ordinal: usize) ?[]const u8 {
        const roots = self.rootIndices(self.allocator) catch return null;
        defer self.allocator.free(roots);
        if (ordinal >= roots.len) return null;
        return self.nodes.items[roots[ordinal]].node.name;
    }
};

/// Host callback context used to apply sparse tilemap cell/sample patches during undo and
/// redo. The history module stays asset-store agnostic; the editor runtime resolves names to
/// live tilemap assets and marks them dirty.
pub const TilemapContext = struct {
    userdata: ?*anyopaque = null,
    resolve: ?*const fn (?*anyopaque, []const u8) ?*tile_assets.Tilemap = null,
    markDirty: ?*const fn (?*anyopaque, []const u8) void = null,
    dataRestore: ?*const fn (?*anyopaque, u8, []const u8, []const u8) void = null,
    levelRestore: ?*const fn (?*anyopaque, []const u8, []const u8) void = null,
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
    set_locked: struct { id: Id, before: bool, after: bool },
    set_parent: struct { id: Id, before: ?Id, after: ?Id },
    set_transform: struct { id: Id, before: model.Transform, after: model.Transform },
    transform_changes: []TransformChange,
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
    set_behavior: struct {
        id: Id,
        behavior_name: []u8,
        before: ?OwnedBehavior,
        after: ?OwnedBehavior,
        before_index: usize,
        after_index: usize,
    },
    set_behavior_param: struct {
        id: Id,
        behavior_name: []u8,
        param_name: []u8,
        before: ?OwnedValue,
        after: ?OwnedValue,
    },
    field_changes: []FieldChange,
    set_reference: struct { before: ?OwnedReference, after: ?OwnedReference },
    set_model: struct { before: []u8, after: []u8 },
    set_prefab: struct { before: []u8, after: []u8 },
    replace_document: struct { before: []u8, after: []u8 },
    add_node: struct { index: usize, node: OwnedNode },
    add_model_node: struct {
        index: usize,
        node: OwnedNode,
        before_model: []u8,
        after_model: []u8,
    },
    duplicate_node: struct { added: []AddedNode },
    remove_node: struct { root: Id, removed: []RemovedNode },
    remove_nodes: struct { roots: []Id, removed: []RemovedNode },
    data_asset: struct {
        kind: u8,
        name: []u8,
        before: []u8,
        after: []u8,
    },
    level_asset: struct {
        name: []u8,
        before: []u8,
        after: []u8,
    },
    move_node: struct {
        root_id: Id,
        before_parent: ?Id,
        after_parent: ?Id,
        before_index: usize,
        after_index: usize,
        nodes: []OwnedNode,
    },
    tilemap_patch: TilemapPatch,

    fn deinit(self: *Edit, allocator: Allocator) void {
        switch (self.*) {
            .set_name => |*edit| {
                allocator.free(edit.before);
                allocator.free(edit.after);
            },
            .set_visible, .set_locked, .set_parent, .set_transform => {},
            .transform_changes => |*changes| {
                if (changes.*.len != 0) allocator.free(changes.*);
            },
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
            .set_behavior => |*edit| {
                allocator.free(edit.behavior_name);
                if (edit.before) |*value| value.deinit(allocator);
                if (edit.after) |*value| value.deinit(allocator);
            },
            .set_behavior_param => |*edit| {
                allocator.free(edit.behavior_name);
                allocator.free(edit.param_name);
                if (edit.before) |*value| value.deinit(allocator);
                if (edit.after) |*value| value.deinit(allocator);
            },
            .field_changes => |*changes| {
                for (changes.*) |*change| change.deinit(allocator);
                if (changes.*.len != 0) allocator.free(changes.*);
            },
            .set_reference => |*edit| {
                if (edit.before) |*ref| ref.deinit(allocator);
                if (edit.after) |*ref| ref.deinit(allocator);
            },
            .set_model => |*edit| {
                allocator.free(edit.before);
                allocator.free(edit.after);
            },
            .set_prefab => |*edit| {
                allocator.free(edit.before);
                allocator.free(edit.after);
            },
            .replace_document => |*edit| {
                allocator.free(edit.before);
                allocator.free(edit.after);
            },
            .add_node => |*edit| edit.node.deinit(allocator),
            .add_model_node => |*edit| {
                edit.node.deinit(allocator);
                allocator.free(edit.before_model);
                allocator.free(edit.after_model);
            },
            .duplicate_node => |*edit| {
                for (edit.added) |*entry| entry.node.deinit(allocator);
                if (edit.added.len != 0) allocator.free(edit.added);
            },
            .remove_node => |*edit| {
                for (edit.removed) |*removed| removed.node.deinit(allocator);
                if (edit.removed.len != 0) allocator.free(edit.removed);
            },
            .remove_nodes => |*edit| {
                allocator.free(edit.roots);
                for (edit.removed) |*removed| removed.node.deinit(allocator);
                if (edit.removed.len != 0) allocator.free(edit.removed);
            },
            .data_asset => |*edit| {
                allocator.free(edit.name);
                allocator.free(edit.before);
                allocator.free(edit.after);
            },
            .level_asset => |*edit| {
                allocator.free(edit.name);
                allocator.free(edit.before);
                allocator.free(edit.after);
            },
            .move_node => |*edit| {
                for (edit.nodes) |*node| node.deinit(allocator);
                if (edit.nodes.len != 0) allocator.free(edit.nodes);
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

fn findStoredBehaviorParam(
    document: *const SceneDocument,
    id: Id,
    behavior_name: []const u8,
    param_name: []const u8,
) ?Value {
    const node = document.findNodeConst(id) orelse return null;
    for (node.behaviors) |behavior| {
        if (!std.mem.eql(u8, behavior.name, behavior_name)) continue;
        for (behavior.params) |param| {
            if (std.mem.eql(u8, param.name, param_name)) return param.value;
        }
        return null;
    }
    return null;
}

fn applyFieldChange(document: *SceneDocument, change: *const FieldChange, forward: bool) HistoryError!void {
    const maybe_value = if (forward) change.after else change.before;
    switch (change.kind) {
        .component_field => {
            if (maybe_value) |value| {
                try document.setNodeField(change.id, change.component_name, change.field_name, value.view());
            } else {
                _ = try document.clearNodeField(change.id, change.component_name, change.field_name);
            }
        },
        .behavior_param => {
            if (maybe_value) |value| {
                _ = try document.setNodeBehaviorParam(change.id, change.behavior_name, change.param_name, value.view());
            } else {
                _ = try document.clearNodeBehaviorParam(change.id, change.behavior_name, change.param_name);
            }
        },
    }
}

fn rollbackFieldChanges(document: *SceneDocument, changes: []const FieldChange) void {
    var index = changes.len;
    while (index > 0) {
        index -= 1;
        applyFieldChange(document, &changes[index], false) catch {};
    }
}

fn freeFieldChanges(allocator: Allocator, changes: []FieldChange) void {
    for (changes) |*change| change.deinit(allocator);
    if (changes.len != 0) allocator.free(changes);
}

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

    fn restorePrefab(self: *SceneHistory, document: *SceneDocument, bytes: []const u8) !void {
        var decoded = try prefab.decodeDocument(self.allocator, bytes);
        errdefer decoded.deinit();
        document.prefabs.deinit();
        document.prefabs = decoded;
    }

    fn restoreDocument(self: *SceneHistory, document: *SceneDocument, bytes: []const u8) !void {
        var decoded = try scene_document.decode(self.allocator, bytes, self.definitions);
        errdefer decoded.deinit();
        document.deinit();
        document.* = decoded;
    }

    pub fn recordPrefabEdit(
        self: *SceneHistory,
        document: *SceneDocument,
        label: []const u8,
        before: []const u8,
        after: []const u8,
    ) !bool {
        if (std.mem.eql(u8, before, after)) return false;
        const before_copy = try self.allocator.dupe(u8, before);
        errdefer self.allocator.free(before_copy);
        const after_copy = try self.allocator.dupe(u8, after);
        errdefer self.allocator.free(after_copy);
        try self.restorePrefab(document, after);
        self.append(label, .{ .set_prefab = .{ .before = before_copy, .after = after_copy } }) catch |err| {
            self.restorePrefab(document, before) catch {};
            return err;
        };
        return true;
    }

    pub fn recordDocumentEdit(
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
        try self.restoreDocument(document, after);
        self.append(label, .{ .replace_document = .{ .before = before_copy, .after = after_copy } }) catch |err| {
            self.restoreDocument(document, before) catch {};
            return err;
        };
        return true;
    }

    pub fn recordDataAssetEdit(
        self: *SceneHistory,
        kind: u8,
        name: []const u8,
        label: []const u8,
        before: []const u8,
        after: []const u8,
    ) HistoryError!bool {
        if (std.mem.eql(u8, before, after)) return false;
        const name_copy = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(name_copy);
        const before_copy = try self.allocator.dupe(u8, before);
        errdefer self.allocator.free(before_copy);
        const after_copy = try self.allocator.dupe(u8, after);
        errdefer self.allocator.free(after_copy);
        try self.append(label, .{ .data_asset = .{
            .kind = kind,
            .name = name_copy,
            .before = before_copy,
            .after = after_copy,
        } });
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

    pub fn setNodeLocked(self: *SceneHistory, document: *SceneDocument, id: Id, locked: bool) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        if (node.locked == locked) return false;
        const before = node.locked;
        try document.setNodeLocked(id, locked);
        self.append("Toggle edit lock", .{ .set_locked = .{ .id = id, .before = before, .after = locked } }) catch |err| {
            document.setNodeLocked(id, before) catch {};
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

    /// Apply several node transform changes as one undoable history entry.
    pub fn setTransformsBatch(
        self: *SceneHistory,
        document: *SceneDocument,
        label: []const u8,
        requests: []const TransformChangeRequest,
    ) HistoryError!bool {
        if (requests.len == 0) return false;
        var applied: ArrayList(TransformChange) = .empty;
        errdefer {
            var index = applied.items.len;
            while (index > 0) {
                index -= 1;
                document.setNodeTransform(applied.items[index].id, applied.items[index].before) catch {};
            }
            applied.deinit(self.allocator);
        }
        for (requests) |request| {
            const node = document.findNode(request.id) orelse return error.NodeNotFound;
            if (node.transform.eql(request.transform)) continue;
            const before = node.transform;
            try applied.append(self.allocator, .{ .id = request.id, .before = before, .after = request.transform });
            document.setNodeTransform(request.id, request.transform) catch |err| {
                _ = applied.pop();
                return err;
            };
        }
        if (applied.items.len == 0) {
            applied.deinit(self.allocator);
            return false;
        }
        const changes = self.allocator.alloc(TransformChange, applied.items.len) catch return error.OutOfMemory;
        @memcpy(changes, applied.items);
        applied.items.len = 0;
        applied.deinit(self.allocator);
        applied = .empty;
        self.append(label, .{ .transform_changes = changes }) catch |err| {
            var index = changes.len;
            while (index > 0) {
                index -= 1;
                document.setNodeTransform(changes[index].id, changes[index].before) catch {};
            }
            self.allocator.free(changes);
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

    pub fn addNodeBehavior(
        self: *SceneHistory,
        document: *SceneDocument,
        id: Id,
        behavior_name: []const u8,
    ) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        if (behavior_name.len == 0) return error.InvalidBehavior;
        for (node.behaviors) |behavior| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) return false;
        }
        var after = try OwnedBehavior.init(self.allocator, .{ .name = behavior_name });
        errdefer after.deinit(self.allocator);
        const appended_index = node.behaviors.len;
        const behavior_copy = try self.allocator.dupe(u8, behavior_name);
        errdefer self.allocator.free(behavior_copy);
        try document.putNodeBehavior(id, after.view(), null);
        const label = try std.fmt.allocPrint(self.allocator, "Add behavior {s}", .{behavior_name});
        defer self.allocator.free(label);
        self.append(label, .{ .set_behavior = .{
            .id = id,
            .behavior_name = behavior_copy,
            .before = null,
            .after = after,
            .before_index = appended_index,
            .after_index = appended_index,
        } }) catch |err| {
            _ = document.removeNodeBehavior(id, behavior_name) catch {};
            return err;
        };
        return true;
    }

    pub fn removeNodeBehavior(
        self: *SceneHistory,
        document: *SceneDocument,
        id: Id,
        behavior_name: []const u8,
    ) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        var index: ?usize = null;
        for (node.behaviors, 0..) |behavior, i| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) {
                index = i;
                break;
            }
        }
        const removed_index = index orelse return false;
        const source = node.behaviors[removed_index];
        var before = try OwnedBehavior.init(self.allocator, source);
        errdefer before.deinit(self.allocator);
        const behavior_copy = try self.allocator.dupe(u8, behavior_name);
        errdefer self.allocator.free(behavior_copy);
        _ = try document.removeNodeBehavior(id, behavior_name);
        const label = try std.fmt.allocPrint(self.allocator, "Remove behavior {s}", .{behavior_name});
        defer self.allocator.free(label);
        self.append(label, .{ .set_behavior = .{
            .id = id,
            .behavior_name = behavior_copy,
            .before = before,
            .after = null,
            .before_index = removed_index,
            .after_index = removed_index,
        } }) catch |err| {
            document.putNodeBehavior(id, before.view(), removed_index) catch {};
            return err;
        };
        return true;
    }

    pub fn setNodeBehaviorParam(
        self: *SceneHistory,
        document: *SceneDocument,
        id: Id,
        behavior_name: []const u8,
        param_name: []const u8,
        value: Value,
    ) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        var existing: ?Value = null;
        for (node.behaviors) |behavior| {
            if (!std.mem.eql(u8, behavior.name, behavior_name)) continue;
            for (behavior.params) |param| {
                if (std.mem.eql(u8, param.name, param_name)) {
                    existing = param.value;
                    break;
                }
            }
            break;
        }
        if (existing) |current| {
            if (valueEql(current, value)) return false;
        }
        var before: ?OwnedValue = if (existing) |current| try OwnedValue.init(self.allocator, current) else null;
        errdefer if (before) |*owned| owned.deinit(self.allocator);
        var after = try OwnedValue.init(self.allocator, value);
        errdefer after.deinit(self.allocator);
        const behavior_copy = try self.allocator.dupe(u8, behavior_name);
        errdefer self.allocator.free(behavior_copy);
        const param_copy = try self.allocator.dupe(u8, param_name);
        errdefer self.allocator.free(param_copy);
        _ = try document.setNodeBehaviorParam(id, behavior_name, param_name, value);
        const label = try std.fmt.allocPrint(self.allocator, "Set {s}.{s}", .{ behavior_name, param_name });
        defer self.allocator.free(label);
        self.append(label, .{ .set_behavior_param = .{
            .id = id,
            .behavior_name = behavior_copy,
            .param_name = param_copy,
            .before = before,
            .after = after,
        } }) catch |err| {
            if (before) |previous| {
                _ = document.setNodeBehaviorParam(id, behavior_name, param_name, previous.view()) catch {};
            } else {
                _ = document.clearNodeBehaviorParam(id, behavior_name, param_name) catch {};
            }
            return err;
        };
        return true;
    }

    pub fn clearNodeBehaviorParam(
        self: *SceneHistory,
        document: *SceneDocument,
        id: Id,
        behavior_name: []const u8,
        param_name: []const u8,
    ) HistoryError!bool {
        const node = document.findNode(id) orelse return error.NodeNotFound;
        var existing: ?Value = null;
        for (node.behaviors) |behavior| {
            if (!std.mem.eql(u8, behavior.name, behavior_name)) continue;
            for (behavior.params) |param| {
                if (std.mem.eql(u8, param.name, param_name)) {
                    existing = param.value;
                    break;
                }
            }
            break;
        }
        const current = existing orelse return false;
        var before = try OwnedValue.init(self.allocator, current);
        errdefer before.deinit(self.allocator);
        const behavior_copy = try self.allocator.dupe(u8, behavior_name);
        errdefer self.allocator.free(behavior_copy);
        const param_copy = try self.allocator.dupe(u8, param_name);
        errdefer self.allocator.free(param_copy);
        _ = try document.clearNodeBehaviorParam(id, behavior_name, param_name);
        const label = try std.fmt.allocPrint(self.allocator, "Reset {s}.{s}", .{ behavior_name, param_name });
        defer self.allocator.free(label);
        self.append(label, .{ .set_behavior_param = .{
            .id = id,
            .behavior_name = behavior_copy,
            .param_name = param_copy,
            .before = before,
            .after = null,
        } }) catch |err| {
            _ = document.setNodeBehaviorParam(id, behavior_name, param_name, before.view()) catch {};
            return err;
        };
        return true;
    }

    /// Apply several independent component-field and behavior-parameter changes as one undoable
    /// document edit. Requests that match current authored values are skipped.
    pub fn setFieldsBatch(
        self: *SceneHistory,
        document: *SceneDocument,
        label: []const u8,
        requests: []const FieldChangeRequest,
    ) HistoryError!bool {
        if (requests.len == 0) return false;
        var applied: ArrayList(FieldChange) = .empty;
        errdefer {
            rollbackFieldChanges(document, applied.items);
            freeFieldChanges(self.allocator, applied.items);
            applied.deinit(self.allocator);
        }
        for (requests) |request| {
            const node = document.findNode(request.id) orelse return error.NodeNotFound;
            if (request.component_name != null or request.field_name != null) {
                const component_name = request.component_name orelse return error.InvalidComponent;
                const field_name = request.field_name orelse return error.InvalidComponent;
                const existing = findField(document, node, component_name, field_name);
                if (existing == null and request.value == null) continue;
                if (existing != null and request.value != null and valueEql(existing.?, request.value.?)) continue;
                var before: ?OwnedValue = if (existing) |value| try OwnedValue.init(self.allocator, value) else null;
                errdefer if (before) |*value| value.deinit(self.allocator);
                var after: ?OwnedValue = if (request.value) |value| try OwnedValue.init(self.allocator, value) else null;
                errdefer if (after) |*value| value.deinit(self.allocator);
                var component_copy = try self.allocator.dupe(u8, component_name);
                errdefer if (component_copy.len != 0) self.allocator.free(component_copy);
                var field_copy = try self.allocator.dupe(u8, field_name);
                errdefer if (field_copy.len != 0) self.allocator.free(field_copy);
                try applied.append(self.allocator, .{
                    .id = request.id,
                    .kind = .component_field,
                    .component_name = component_copy,
                    .field_name = field_copy,
                    .before = before,
                    .after = after,
                });
                component_copy = &.{};
                field_copy = &.{};
                before = null;
                after = null;
                applyFieldChange(document, &applied.items[applied.items.len - 1], true) catch |err| {
                    var removed = applied.pop().?;
                    removed.deinit(self.allocator);
                    return err;
                };
            } else if (request.behavior_name != null or request.param_name != null) {
                const behavior_name = request.behavior_name orelse return error.InvalidBehavior;
                const param_name = request.param_name orelse return error.InvalidBehavior;
                const existing = findStoredBehaviorParam(document, request.id, behavior_name, param_name);
                if (existing == null and request.value == null) continue;
                if (existing != null and request.value != null and valueEql(existing.?, request.value.?)) continue;
                var before: ?OwnedValue = if (existing) |value| try OwnedValue.init(self.allocator, value) else null;
                errdefer if (before) |*value| value.deinit(self.allocator);
                var after: ?OwnedValue = if (request.value) |value| try OwnedValue.init(self.allocator, value) else null;
                errdefer if (after) |*value| value.deinit(self.allocator);
                var behavior_copy = try self.allocator.dupe(u8, behavior_name);
                errdefer if (behavior_copy.len != 0) self.allocator.free(behavior_copy);
                var param_copy = try self.allocator.dupe(u8, param_name);
                errdefer if (param_copy.len != 0) self.allocator.free(param_copy);
                try applied.append(self.allocator, .{
                    .id = request.id,
                    .kind = .behavior_param,
                    .behavior_name = behavior_copy,
                    .param_name = param_copy,
                    .before = before,
                    .after = after,
                });
                behavior_copy = &.{};
                param_copy = &.{};
                before = null;
                after = null;
                applyFieldChange(document, &applied.items[applied.items.len - 1], true) catch |err| {
                    var removed = applied.pop().?;
                    removed.deinit(self.allocator);
                    return err;
                };
            }
        }
        if (applied.items.len == 0) {
            applied.deinit(self.allocator);
            applied = .empty;
            return false;
        }
        const changes = self.allocator.alloc(FieldChange, applied.items.len) catch return error.OutOfMemory;
        @memcpy(changes, applied.items);
        applied.items.len = 0;
        applied.deinit(self.allocator);
        applied = .empty;
        self.append(label, .{ .field_changes = changes }) catch |err| {
            rollbackFieldChanges(document, changes);
            freeFieldChanges(self.allocator, changes);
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

    /// Insert a model-instance node and its embedded model-document instance as one undoable
    /// edit. Undo removes the node and restores the previous model snapshot.
    pub fn addModelNode(
        self: *SceneHistory,
        document: *SceneDocument,
        definitions: []const model.Definition,
        index: usize,
        node: SceneNode,
        instance_id: Id,
        definition: *const model.Definition,
        label: []const u8,
    ) HistoryError!void {
        if (document.findNodeConst(node.id) != null) return error.DuplicateNodeId;
        self.definitions = definitions;
        const before = try model_io.encode(self.allocator, &document.models, definitions);
        errdefer self.allocator.free(before);
        document.addModelInstance(instance_id, definition, &.{}) catch |err| return err;
        const after = model_io.encode(self.allocator, &document.models, definitions) catch |err| {
            self.restoreModel(document, before) catch {};
            return err;
        };
        errdefer self.allocator.free(after);
        const clamped = @min(index, document.nodes.items.len);
        document.insertNode(clamped, node) catch |err| {
            self.restoreModel(document, before) catch {};
            return err;
        };
        var owned = OwnedNode.init(self.allocator, node) catch |err| {
            _ = document.removeNode(node.id);
            self.restoreModel(document, before) catch {};
            return err;
        };
        self.append(label, .{ .add_model_node = .{
            .index = clamped,
            .node = owned,
            .before_model = before,
            .after_model = after,
        } }) catch |err| {
            _ = document.removeNode(node.id);
            self.restoreModel(document, before) catch {};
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

    /// Remove several selected roots (normalized to avoid descendant duplicates) as one undoable
    /// edit. The caller normally captures the clipboard before cutting.
    pub fn removeNodes(self: *SceneHistory, document: *SceneDocument, ids: []const Id, label: []const u8) HistoryError!usize {
        if (ids.len == 0) return 0;
        var roots: ArrayList(Id) = .empty;
        defer roots.deinit(self.allocator);
        for (ids, 0..) |id, id_index| {
            if (document.findNodeConst(id) == null) continue;
            var covered = false;
            for (ids, 0..) |other, other_index| {
                if (id_index == other_index) continue;
                if (id.eql(other)) {
                    if (other_index < id_index) covered = true;
                    continue;
                }
                if (document.isInSubtree(id, other)) {
                    covered = true;
                    break;
                }
            }
            if (covered) continue;
            var duplicate = false;
            for (roots.items) |existing| {
                if (existing.eql(id)) {
                    duplicate = true;
                    break;
                }
            }
            if (!duplicate) try roots.append(self.allocator, id);
        }
        if (roots.items.len == 0) return 0;

        var removed: ArrayList(RemovedNode) = .empty;
        defer removed.deinit(self.allocator);
        errdefer for (removed.items) |*entry| entry.node.deinit(self.allocator);
        for (document.nodes.items, 0..) |node, index| {
            var include = false;
            for (roots.items) |root_id| {
                if (document.isInSubtree(node.id, root_id)) {
                    include = true;
                    break;
                }
            }
            if (!include) continue;
            var owned = try OwnedNode.init(self.allocator, node);
            errdefer owned.deinit(self.allocator);
            try removed.append(self.allocator, .{ .index = index, .node = owned });
        }
        const roots_slice = try self.allocator.dupe(Id, roots.items);
        errdefer self.allocator.free(roots_slice);
        const removed_slice = try removed.toOwnedSlice(self.allocator);
        removed = .empty;
        errdefer {
            for (removed_slice) |*entry| entry.node.deinit(self.allocator);
            self.allocator.free(removed_slice);
        }
        var count: usize = 0;
        for (roots_slice) |root_id| count += document.removeNode(root_id);
        self.append(label, .{ .remove_nodes = .{ .roots = roots_slice, .removed = removed_slice } }) catch |err| {
            for (removed_slice) |*entry| document.insertNode(entry.index, entry.node.node) catch {};
            return err;
        };
        return count;
    }

    /// Move one authored node subtree to a new parent and sibling position as one undoable edit.
    /// `before_id` inserts before that sibling; null appends after the target parent's subtree.
    pub fn moveNode(
        self: *SceneHistory,
        document: *SceneDocument,
        root_id: Id,
        new_parent: ?Id,
        before_id: ?Id,
    ) HistoryError!bool {
        const root = document.findNodeConst(root_id) orelse return error.NodeNotFound;
        if (new_parent) |parent_id| {
            if (parent_id.eql(root_id) or document.isInSubtree(parent_id, root_id)) return error.HierarchyCycle;
            if (document.findNodeConst(parent_id) == null) return error.ParentNotFound;
        }
        if (before_id) |before| {
            if (before.eql(root_id) or document.isInSubtree(before, root_id)) return error.HierarchyCycle;
            if (document.findNodeConst(before) == null) return error.NodeNotFound;
        }
        const before_parent = root.parent;
        const before_index = document.nodeIndex(root_id).?;
        var moved: ArrayList(OwnedNode) = .empty;
        defer moved.deinit(self.allocator);
        errdefer for (moved.items) |*entry| entry.deinit(self.allocator);
        for (document.nodes.items) |node| {
            if (!document.isInSubtree(node.id, root_id)) continue;
            var owned = try OwnedNode.init(self.allocator, node);
            errdefer owned.deinit(self.allocator);
            try moved.append(self.allocator, owned);
        }
        _ = document.removeNode(root_id);
        var insert_at: usize = document.nodes.items.len;
        if (before_id) |before| {
            insert_at = document.nodeIndex(before) orelse {
                try insertMovedNodes(document, moved.items, before_index, root_id, before_parent);
                return error.NodeNotFound;
            };
        } else if (new_parent) |parent_id| {
            var last_index: ?usize = null;
            for (document.nodes.items, 0..) |node, index| {
                if (document.isInSubtree(node.id, parent_id)) last_index = index;
            }
            insert_at = if (last_index) |last| last + 1 else (document.nodeIndex(parent_id) orelse document.nodes.items.len) + 1;
        }
        if (before_parent == null and new_parent == null and insert_at == before_index) {
            try insertMovedNodes(document, moved.items, before_index, root_id, before_parent);
            return false;
        }
        if (before_parent != null and new_parent != null and before_parent.?.eql(new_parent.?) and insert_at == before_index) {
            try insertMovedNodes(document, moved.items, before_index, root_id, before_parent);
            return false;
        }
        try insertMovedNodes(document, moved.items, insert_at, root_id, new_parent);
        const nodes_slice = try moved.toOwnedSlice(self.allocator);
        moved = .empty;
        errdefer {
            for (nodes_slice) |*entry| entry.deinit(self.allocator);
            self.allocator.free(nodes_slice);
        }
        self.append("Move node", .{ .move_node = .{
            .root_id = root_id,
            .before_parent = before_parent,
            .after_parent = new_parent,
            .before_index = before_index,
            .after_index = insert_at,
            .nodes = nodes_slice,
        } }) catch |err| {
            _ = document.removeNode(root_id);
            insertMovedNodes(document, nodes_slice, before_index, root_id, before_parent) catch {};
            return err;
        };
        return true;
    }

    /// Paste a clipboard subtree snapshot into a document. Root IDs and parent targets are
    /// supplied by the editor; descendants get deterministic fresh IDs and remapped parents.
    pub fn pasteClipboard(
        self: *SceneHistory,
        document: *SceneDocument,
        clipboard: *const Clipboard,
        new_root_ids: []const Id,
        root_parents: []const ?Id,
        append_copy_suffix: bool,
        label: []const u8,
    ) HistoryError!void {
        if (clipboard.nodes.items.len == 0) return error.InvalidNode;
        const root_indices = try clipboard.rootIndices(self.allocator);
        defer self.allocator.free(root_indices);
        if (new_root_ids.len != root_indices.len or root_parents.len != root_indices.len) return error.InvalidNode;
        for (new_root_ids, 0..) |new_id, index| {
            if (new_id.isZero() or document.findNodeConst(new_id) != null) return error.DuplicateNodeId;
            for (new_root_ids[0..index]) |earlier| {
                if (earlier.eql(new_id)) return error.DuplicateNodeId;
            }
        }
        const node_count = clipboard.nodes.items.len;
        const new_ids = try self.allocator.alloc(Id, node_count);
        defer self.allocator.free(new_ids);
        const root_ordinals = try self.allocator.alloc(usize, node_count);
        defer self.allocator.free(root_ordinals);
        for (0..node_count) |node_index| {
            var current = node_index;
            while (true) {
                const parent = clipboard.nodes.items[current].node.parent orelse break;
                current = clipboard.indexOf(parent) orelse break;
            }
            var ordinal: usize = 0;
            var found = false;
            for (root_indices, 0..) |root_index, candidate_ordinal| {
                if (root_index == current) {
                    ordinal = candidate_ordinal;
                    found = true;
                    break;
                }
            }
            if (!found) return error.InvalidNode;
            root_ordinals[node_index] = ordinal;
        }
        for (0..node_count) |node_index| {
            if (root_ordinals[node_index] >= root_indices.len) return error.InvalidNode;
            if (root_indices[root_ordinals[node_index]] == node_index) {
                new_ids[node_index] = new_root_ids[root_ordinals[node_index]];
                continue;
            }
            const old_hex = clipboard.nodes.items[node_index].node.id.toHex();
            const seed_root = new_root_ids[root_ordinals[node_index]];
            var suffix: usize = 1;
            while (true) : (suffix += 1) {
                var seed_buffer: [96]u8 = undefined;
                const seed = if (suffix == 1)
                    old_hex[0..]
                else
                    std.fmt.bufPrint(&seed_buffer, "{s}/{d}", .{ &old_hex, suffix }) catch unreachable;
                const candidate = Id.derive(seed_root, seed);
                var collision = document.findNodeConst(candidate) != null;
                for (new_ids[0..node_index]) |existing| {
                    if (existing.eql(candidate)) {
                        collision = true;
                        break;
                    }
                }
                if (!collision) {
                    new_ids[node_index] = candidate;
                    break;
                }
            }
        }

        var added: ArrayList(AddedNode) = .empty;
        defer added.deinit(self.allocator);
        var inserted_roots: ArrayList(Id) = .empty;
        defer inserted_roots.deinit(self.allocator);
        errdefer {
            var root_index = inserted_roots.items.len;
            while (root_index > 0) {
                root_index -= 1;
                _ = document.removeNode(inserted_roots.items[root_index]);
            }
            for (added.items) |*entry| entry.node.deinit(self.allocator);
        }
        for (root_indices, 0..) |root_index, root_ordinal| {
            const target_parent = root_parents[root_ordinal];
            if (target_parent) |parent_id| {
                if (document.findNodeConst(parent_id) == null) return error.ParentNotFound;
            }
            const insertion_index = insertionIndexForParent(document, target_parent);
            var block_offset: usize = 0;
            for (clipboard.nodes.items, 0..) |source_entry, node_index| {
                if (root_ordinals[node_index] != root_ordinal) continue;
                var copy = source_entry.node;
                copy.id = new_ids[node_index];
                if (node_index == root_index) {
                    copy.parent = target_parent;
                } else if (source_entry.node.parent) |old_parent| {
                    const parent_index = clipboard.indexOf(old_parent) orelse return error.InvalidNode;
                    copy.parent = new_ids[parent_index];
                } else {
                    copy.parent = target_parent;
                }
                var temporary_name: ?[]u8 = null;
                defer if (temporary_name) |name| self.allocator.free(name);
                if (append_copy_suffix and node_index == root_index) {
                    temporary_name = try std.fmt.allocPrint(self.allocator, "{s} Copy", .{source_entry.node.name});
                    copy.name = temporary_name.?;
                }
                const target_index = insertion_index + block_offset;
                block_offset += 1;
                const inserted_index = try insertClipboardNode(document, target_index, copy);
                const inserted = document.findNodeConst(new_ids[node_index]).?;
                var owned = try OwnedNode.init(self.allocator, inserted.*);
                errdefer owned.deinit(self.allocator);
                try added.append(self.allocator, .{ .index = inserted_index, .node = owned });
            }
            try inserted_roots.append(self.allocator, new_ids[root_index]);
        }
        const added_slice = try added.toOwnedSlice(self.allocator);
        added = .empty;
        errdefer {
            for (added_slice) |*entry| entry.node.deinit(self.allocator);
            self.allocator.free(added_slice);
        }
        self.append(label, .{ .duplicate_node = .{ .added = added_slice } }) catch |err| return err;
    }

    /// Duplicate a node and its subtree under the same parent, assigning deterministic fresh
    /// IDs derived from `new_root_id`. Behaviors, overrides, behavior data, script attachment,
    /// components, and tilemap asset are copied verbatim as one semantic undo step.
    pub fn duplicateNode(
        self: *SceneHistory,
        document: *SceneDocument,
        root_id: Id,
        new_root_id: Id,
    ) HistoryError!Id {
        const root = document.findNodeConst(root_id) orelse return error.NodeNotFound;
        if (new_root_id.isZero()) return error.InvalidNode;
        if (document.findNodeConst(new_root_id) != null) return error.DuplicateNodeId;
        const root_name = try self.allocator.dupe(u8, root.name);
        defer self.allocator.free(root_name);

        var sources: ArrayList(SceneNode) = .empty;
        defer sources.deinit(self.allocator);
        var mappings: ArrayList(struct { old: Id, new: Id }) = .empty;
        defer mappings.deinit(self.allocator);
        var insert_index: usize = 0;
        for (document.nodes.items, 0..) |node, index| {
            if (!document.isInSubtree(node.id, root_id)) continue;
            try sources.append(self.allocator, node);
            insert_index = index + 1;
        }
        var child_counter: usize = 0;
        for (sources.items) |source| {
            var mapped_id: Id = undefined;
            if (source.id.eql(root_id)) {
                mapped_id = new_root_id;
            } else {
                const old_hex = source.id.toHex();
                var suffix: usize = 1;
                while (true) : (suffix += 1) {
                    var seed_buffer: [96]u8 = undefined;
                    const seed = if (suffix == 1)
                        old_hex[0..]
                    else
                        std.fmt.bufPrint(&seed_buffer, "{s}/{d}", .{ &old_hex, suffix }) catch unreachable;
                    mapped_id = Id.derive(new_root_id, seed);
                    var collision = document.findNodeConst(mapped_id) != null;
                    if (!collision) {
                        for (mappings.items) |mapping| {
                            if (mapping.new.eql(mapped_id)) {
                                collision = true;
                                break;
                            }
                        }
                    }
                    if (!collision) break;
                }
            }
            try mappings.append(self.allocator, .{ .old = source.id, .new = mapped_id });
            child_counter += 1;
        }

        var added: ArrayList(AddedNode) = .empty;
        errdefer {
            _ = document.removeNode(new_root_id);
            for (added.items) |*entry| entry.node.deinit(self.allocator);
            added.deinit(self.allocator);
        }
        for (sources.items, 0..) |source, source_index| {
            const mapped = mappings.items[source_index];
            var parent: ?Id = source.parent;
            if (!source.id.eql(root_id)) {
                if (parent) |old_parent| {
                    for (mappings.items) |candidate| {
                        if (candidate.old.eql(old_parent)) {
                            parent = candidate.new;
                            break;
                        }
                    }
                }
            }
            var temporary_name: ?[]u8 = null;
            defer if (temporary_name) |name| self.allocator.free(name);
            var copy = source;
            copy.id = mapped.new;
            copy.parent = parent;
            if (source.id.eql(root_id)) {
                temporary_name = try std.fmt.allocPrint(self.allocator, "{s} Copy", .{source.name});
                copy.name = temporary_name.?;
            }
            const target_index = insert_index + added.items.len;
            try document.insertNode(target_index, copy);
            const inserted = document.findNodeConst(mapped.new).?;
            var owned = try OwnedNode.init(self.allocator, inserted.*);
            errdefer owned.deinit(self.allocator);
            try added.append(self.allocator, .{ .index = target_index, .node = owned });
        }
        const prefix = "Duplicate ";
        const label = try self.allocator.alloc(u8, prefix.len + root_name.len);
        @memcpy(label[0..prefix.len], prefix);
        @memcpy(label[prefix.len..], root_name);
        defer self.allocator.free(label);
        const added_slice = try added.toOwnedSlice(self.allocator);
        errdefer {
            for (added_slice) |*entry| entry.node.deinit(self.allocator);
            self.allocator.free(added_slice);
        }
        self.append(label, .{ .duplicate_node = .{ .added = added_slice } }) catch |err| {
            _ = document.removeNode(new_root_id);
            return err;
        };
        return new_root_id;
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

    /// Record a before/after structural level asset edit (wall drawing, primitive edits,
    /// openings, or point drags). No-op when the encoded bytes are identical.
    pub fn recordLevelAssetEdit(
        self: *SceneHistory,
        name: []const u8,
        label: []const u8,
        before: []const u8,
        after: []const u8,
    ) HistoryError!bool {
        if (std.mem.eql(u8, before, after)) return false;
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        const owned_before = try self.allocator.dupe(u8, before);
        errdefer self.allocator.free(owned_before);
        const owned_after = try self.allocator.dupe(u8, after);
        errdefer self.allocator.free(owned_after);
        try self.append(label, .{ .level_asset = .{
            .name = owned_name,
            .before = owned_before,
            .after = owned_after,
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
            .set_locked => |entry| try document.setNodeLocked(entry.id, entry.before),
            .set_parent => |entry| try document.setNodeParent(entry.id, entry.before),
            .set_transform => |entry| try document.setNodeTransform(entry.id, entry.before),
            .transform_changes => |*changes| {
                var index = changes.*.len;
                while (index > 0) {
                    index -= 1;
                    try document.setNodeTransform(changes.*[index].id, changes.*[index].before);
                }
            },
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
            .set_behavior => |entry| {
                if (entry.before) |*value| {
                    try document.putNodeBehavior(entry.id, value.view(), entry.before_index);
                } else {
                    _ = try document.removeNodeBehavior(entry.id, entry.behavior_name);
                }
            },
            .set_behavior_param => |entry| {
                if (entry.before) |value| {
                    _ = try document.setNodeBehaviorParam(entry.id, entry.behavior_name, entry.param_name, value.view());
                } else {
                    _ = try document.clearNodeBehaviorParam(entry.id, entry.behavior_name, entry.param_name);
                }
            },
            .field_changes => |*changes| {
                var index = changes.*.len;
                while (index > 0) {
                    index -= 1;
                    try applyFieldChange(document, &changes.*[index], false);
                }
            },
            .set_reference => |entry| try document.setReference(if (entry.before) |value| value.view() else null),
            .set_model => |entry| try self.restoreModel(document, entry.before),
            .set_prefab => |entry| try self.restorePrefab(document, entry.before),
            .replace_document => |entry| try self.restoreDocument(document, entry.before),
            .data_asset => |entry| {
                const restore = context.dataRestore orelse return error.DataAssetContextMissing;
                restore(context.userdata, entry.kind, entry.name, entry.before);
            },
            .level_asset => |entry| {
                const restore = context.levelRestore orelse return error.LevelAssetContextMissing;
                restore(context.userdata, entry.name, entry.before);
            },
            .add_node => |entry| {
                const index = document.nodeIndex(entry.node.node.id) orelse return error.NodeNotFound;
                _ = document.removeNodeAt(index);
            },
            .add_model_node => |entry| {
                const index = document.nodeIndex(entry.node.node.id) orelse return error.NodeNotFound;
                _ = document.removeNodeAt(index);
                try self.restoreModel(document, entry.before_model);
            },
            .duplicate_node => |entry| {
                var index = entry.added.len;
                while (index > 0) {
                    index -= 1;
                    const added_entry = entry.added[index];
                    if (added_entry.index >= document.nodes.items.len) return error.NodeNotFound;
                    _ = document.removeNodeAt(added_entry.index);
                }
            },
            .remove_node => |entry| {
                for (entry.removed) |*removed_entry| {
                    try document.insertNode(removed_entry.index, removed_entry.node.node);
                }
            },
            .remove_nodes => |entry| {
                for (entry.removed) |*removed_entry| {
                    try document.insertNode(removed_entry.index, removed_entry.node.node);
                }
            },
            .move_node => |entry| {
                _ = document.removeNode(entry.root_id);
                for (entry.nodes, 0..) |*owned, node_index| {
                    var copy = owned.node;
                    if (copy.id.eql(entry.root_id)) copy.parent = entry.before_parent;
                    try document.insertNode(entry.before_index + node_index, copy);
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
            .set_locked => |entry| try document.setNodeLocked(entry.id, entry.after),
            .set_parent => |entry| try document.setNodeParent(entry.id, entry.after),
            .set_transform => |entry| try document.setNodeTransform(entry.id, entry.after),
            .transform_changes => |*changes| {
                for (changes.*) |change| try document.setNodeTransform(change.id, change.after);
            },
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
            .set_behavior => |entry| {
                if (entry.after) |*value| {
                    try document.putNodeBehavior(entry.id, value.view(), entry.after_index);
                } else {
                    _ = try document.removeNodeBehavior(entry.id, entry.behavior_name);
                }
            },
            .set_behavior_param => |entry| {
                if (entry.after) |value| {
                    _ = try document.setNodeBehaviorParam(entry.id, entry.behavior_name, entry.param_name, value.view());
                } else {
                    _ = try document.clearNodeBehaviorParam(entry.id, entry.behavior_name, entry.param_name);
                }
            },
            .field_changes => |*changes| {
                for (changes.*) |*change| try applyFieldChange(document, change, true);
            },
            .set_reference => |entry| try document.setReference(if (entry.after) |value| value.view() else null),
            .set_model => |entry| try self.restoreModel(document, entry.after),
            .set_prefab => |entry| try self.restorePrefab(document, entry.after),
            .replace_document => |entry| try self.restoreDocument(document, entry.after),
            .data_asset => |entry| {
                const restore = context.dataRestore orelse return error.DataAssetContextMissing;
                restore(context.userdata, entry.kind, entry.name, entry.after);
            },
            .level_asset => |entry| {
                const restore = context.levelRestore orelse return error.LevelAssetContextMissing;
                restore(context.userdata, entry.name, entry.after);
            },
            .add_node => |entry| try document.insertNode(entry.index, entry.node.node),
            .add_model_node => |entry| {
                try self.restoreModel(document, entry.after_model);
                try document.insertNode(entry.index, entry.node.node);
            },
            .duplicate_node => |entry| {
                for (entry.added) |entry_added| try document.insertNode(entry_added.index, entry_added.node.node);
            },
            .remove_node => |entry| _ = document.removeNode(entry.root),
            .remove_nodes => |entry| {
                for (entry.roots) |root_id| _ = document.removeNode(root_id);
            },
            .move_node => |entry| {
                _ = document.removeNode(entry.root_id);
                for (entry.nodes, 0..) |*owned, node_index| {
                    var copy = owned.node;
                    if (copy.id.eql(entry.root_id)) copy.parent = entry.after_parent;
                    try document.insertNode(entry.after_index + node_index, copy);
                }
            },
            .tilemap_patch => |*entry| try self.applyTilemapEdit(entry, context, document, true),
        }
        self.cursor += 1;
    }
};

fn insertionIndexForParent(document: *const SceneDocument, parent: ?Id) usize {
    const parent_id = parent orelse return document.nodes.items.len;
    var last: ?usize = null;
    for (document.nodes.items, 0..) |node, index| {
        if (document.isInSubtree(node.id, parent_id)) last = index;
    }
    if (last) |index| return index + 1;
    return (document.nodeIndex(parent_id) orelse document.nodes.items.len) + 1;
}

fn insertClipboardNode(document: *SceneDocument, insert_index: usize, node: SceneNode) HistoryError!usize {
    const clamped = @min(insert_index, document.nodes.items.len);
    try document.insertNode(clamped, node);
    return clamped;
}

fn insertMovedNodes(
    document: *SceneDocument,
    nodes: []const OwnedNode,
    insert_index: usize,
    root_id: Id,
    root_parent: ?Id,
) HistoryError!void {
    for (nodes, 0..) |owned, offset| {
        var copy = owned.node;
        if (copy.id.eql(root_id)) copy.parent = root_parent;
        try document.insertNode(@min(insert_index + offset, document.nodes.items.len), copy);
    }
}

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

test "scene history clipboard paste remaps subtree IDs and parents across documents" {
    var source = scene_document.SceneDocument.init(testing.allocator);
    defer source.deinit();
    const source_root = Id.fromWords(20, 1);
    const group_a = Id.fromWords(20, 2);
    const child_b = Id.fromWords(20, 3);
    try source.addNode(.{ .id = source_root, .name = "Root", .kind = .group });
    try source.addNode(.{ .id = group_a, .parent = source_root, .name = "Door", .kind = .group });
    try source.addNode(.{ .id = child_b, .parent = group_a, .name = "Hinge", .kind = .mesh });

    var clipboard = Clipboard.init(testing.allocator);
    defer clipboard.deinit();
    try testing.expectEqual(@as(usize, 2), try clipboard.capture(&source, &.{group_a}));
    try testing.expectEqual(@as(usize, 1), clipboard.rootCount());

    var target = scene_document.SceneDocument.init(testing.allocator);
    defer target.deinit();
    const target_root = Id.fromWords(30, 1);
    try target.addNode(.{ .id = target_root, .name = "Target", .kind = .group });
    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();
    const pasted_root = Id.fromWords(30, 100);
    try history.pasteClipboard(&target, &clipboard, &.{pasted_root}, &.{target_root}, false, "Paste nodes");
    const pasted_group = target.findNodeConst(pasted_root).?;
    try testing.expectEqualStrings("Door", pasted_group.name);
    try testing.expect(pasted_group.parent.?.eql(target_root));
    var pasted_child: ?*const SceneNode = null;
    for (target.nodes.items) |*node| {
        if (node.parent != null and node.parent.?.eql(pasted_root)) {
            pasted_child = node;
            break;
        }
    }
    const child = pasted_child orelse return error.NodeNotFound;
    try testing.expectEqualStrings("Hinge", child.name);
    try testing.expect(!child.id.eql(child_b));
    try testing.expect(!child.parent.?.eql(group_a));

    try history.undo(&target);
    try testing.expect(target.findNodeConst(pasted_root) == null and target.nodes.items.len == 1);
    try history.redo(&target);
    try testing.expect(target.findNodeConst(pasted_root) != null and target.nodes.items.len == 3);
}

test "scene history moves subtrees, rejects cycles, and normalizes multi-root removal" {
    var doc = scene_document.SceneDocument.init(testing.allocator);
    defer doc.deinit();
    const root = Id.fromWords(40, 1);
    const a = Id.fromWords(40, 2);
    const b = Id.fromWords(40, 3);
    const c = Id.fromWords(40, 4);
    try doc.addNode(.{ .id = root, .name = "Root", .kind = .group });
    try doc.addNode(.{ .id = a, .parent = root, .name = "A", .kind = .group });
    try doc.addNode(.{ .id = b, .parent = a, .name = "B", .kind = .mesh });
    try doc.addNode(.{ .id = c, .parent = root, .name = "C", .kind = .mesh });
    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();

    try testing.expectError(error.HierarchyCycle, history.moveNode(&doc, a, b, null));
    try testing.expect(try history.moveNode(&doc, a, c, null));
    try testing.expect(doc.findNodeConst(a).?.parent.?.eql(c));
    try testing.expect(doc.findNodeConst(b).?.parent.?.eql(a));
    try history.undo(&doc);
    try testing.expect(doc.findNodeConst(a).?.parent.?.eql(root));
    try testing.expect(doc.nodeIndex(a).? < doc.nodeIndex(b).?);
    try history.redo(&doc);
    try testing.expect(doc.findNodeConst(a).?.parent.?.eql(c));

    const removed = try history.removeNodes(&doc, &.{ a, b, c }, "Remove nodes");
    try testing.expectEqual(@as(usize, 3), removed);
    try testing.expect(doc.findNodeConst(a) == null and doc.findNodeConst(b) == null and doc.findNodeConst(c) == null);
    try history.undo(&doc);
    try testing.expect(doc.findNodeConst(a) != null and doc.findNodeConst(b) != null and doc.findNodeConst(c) != null);
}

test "scene history applies batched transforms as one undoable edit" {
    var doc = scene_document.SceneDocument.init(testing.allocator);
    defer doc.deinit();
    const first = Id.fromWords(8, 1);
    const second = Id.fromWords(8, 2);
    try doc.addNode(.{ .id = first, .name = "A", .kind = .mesh, .transform = .{ .position = .{ 1, 0, 0 } } });
    try doc.addNode(.{ .id = second, .name = "B", .kind = .mesh, .transform = .{ .position = .{ 2, 0, 0 } } });
    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();
    const requests = [_]TransformChangeRequest{
        .{ .id = first, .transform = .{ .position = .{ 5, 1, 0 } } },
        .{ .id = second, .transform = .{ .position = .{ 6, 1, 0 } } },
    };
    try testing.expect(try history.setTransformsBatch(&doc, "Move nodes", &requests));
    try testing.expectApproxEqAbs(@as(f32, 5), doc.findNodeConst(first).?.transform.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 6), doc.findNodeConst(second).?.transform.position[0], 0.001);
    try history.undo(&doc);
    try testing.expectApproxEqAbs(@as(f32, 1), doc.findNodeConst(first).?.transform.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 2), doc.findNodeConst(second).?.transform.position[0], 0.001);
    try testing.expect(!history.canUndo());
    try history.redo(&doc);
    try testing.expectApproxEqAbs(@as(f32, 5), doc.findNodeConst(first).?.transform.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 6), doc.findNodeConst(second).?.transform.position[0], 0.001);
    try testing.expect(!try history.setTransformsBatch(&doc, "No-op", &requests));
}

test "scene history applies batched component and behavior changes as one undoable edit" {
    var doc = scene_document.SceneDocument.init(testing.allocator);
    defer doc.deinit();
    const node_id = Id.fromWords(7, 1);
    var fields = [_]model.FieldValue{
        .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
    };
    var components = [_]model.GeneratedComponent{
        .{ .name = "render.MeshInstance3D", .fields = &fields },
    };
    try doc.addNode(.{
        .id = node_id,
        .name = "Coin",
        .kind = .mesh,
        .components = &components,
    });
    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();
    try testing.expect(try history.addNodeBehavior(&doc, node_id, "Pickup"));

    const changes = [_]FieldChangeRequest{
        .{ .id = node_id, .component_name = "render.MeshInstance3D", .field_name = "layer_mask", .value = .{ .u64 = 7 } },
        .{ .id = node_id, .behavior_name = "Pickup", .param_name = "amount", .value = .{ .f64 = 4 } },
    };
    try testing.expect(try history.setFieldsBatch(&doc, "Apply play changes to scene", &changes));
    const node = doc.findNodeConst(node_id).?;
    try testing.expectEqual(@as(u64, 7), findField(&doc, node, "render.MeshInstance3D", "layer_mask").?.u64);
    try testing.expectEqual(@as(f64, 4), findStoredBehaviorParam(&doc, node_id, "Pickup", "amount").?.f64);
    try history.undo(&doc);
    const undone_node = doc.findNodeConst(node_id).?;
    try testing.expectEqual(@as(u64, 2), findField(&doc, undone_node, "render.MeshInstance3D", "layer_mask").?.u64);
    try testing.expect(findStoredBehaviorParam(&doc, node_id, "Pickup", "amount") == null);
    try history.redo(&doc);
    const redone_node = doc.findNodeConst(node_id).?;
    try testing.expectEqual(@as(u64, 7), findField(&doc, redone_node, "render.MeshInstance3D", "layer_mask").?.u64);
    try testing.expectEqual(@as(f64, 4), findStoredBehaviorParam(&doc, node_id, "Pickup", "amount").?.f64);

    const clear_override = [_]FieldChangeRequest{
        .{ .id = node_id, .behavior_name = "Pickup", .param_name = "amount", .value = null },
    };
    try testing.expect(try history.setFieldsBatch(&doc, "Clear play override", &clear_override));
    try testing.expect(findStoredBehaviorParam(&doc, node_id, "Pickup", "amount") == null);
    try history.undo(&doc);
    try testing.expectEqual(@as(f64, 4), findStoredBehaviorParam(&doc, node_id, "Pickup", "amount").?.f64);
}

test "scene history supports behavior edits and node duplication" {
    var doc = scene_document.SceneDocument.init(testing.allocator);
    defer doc.deinit();
    doc.name = "main";
    const root = Id.fromWords(9, 1);
    const child = Id.fromWords(9, 2);
    try doc.addNode(.{ .id = root, .name = "Root", .kind = .group });
    try doc.addNode(.{ .id = child, .parent = root, .name = "Coin", .kind = .mesh });

    var history = SceneHistory.init(testing.allocator);
    defer history.deinit();

    try testing.expect(try history.addNodeBehavior(&doc, child, "Pickup"));
    try testing.expect(doc.findBehaviorConst(child, "Pickup") != null);

    try testing.expect(try history.setNodeBehaviorParam(&doc, child, "Pickup", "amount", .{ .f64 = 3 }));
    const attached = doc.findBehaviorConst(child, "Pickup").?;
    try testing.expectEqual(@as(usize, 1), attached.params.len);
    try testing.expectEqualStrings("amount", attached.params[0].name);
    try testing.expectEqual(@as(f64, 3), attached.params[0].value.f64);

    try testing.expect(try history.clearNodeBehaviorParam(&doc, child, "Pickup", "amount"));
    try testing.expectEqual(@as(usize, 0), doc.findBehaviorConst(child, "Pickup").?.params.len);

    try history.undo(&doc); // clear
    try testing.expectEqual(@as(f64, 3), doc.findBehaviorConst(child, "Pickup").?.params[0].value.f64);
    try history.undo(&doc); // set
    try testing.expectEqual(@as(usize, 0), doc.findBehaviorConst(child, "Pickup").?.params.len);

    const dup_id = Id.fromWords(9, 99);
    const created = try history.duplicateNode(&doc, child, dup_id);
    try testing.expect(created.eql(dup_id));
    try testing.expectEqual(@as(usize, 3), doc.nodes.items.len);
    const copy = doc.findNodeConst(dup_id).?;
    try testing.expectEqualStrings("Coin Copy", copy.name);
    try testing.expect(doc.findBehaviorConst(dup_id, "Pickup") != null);

    try history.undo(&doc); // duplicate
    try testing.expect(doc.findNodeConst(dup_id) == null);
    try history.redo(&doc); // duplicate
    try testing.expect(doc.findNodeConst(dup_id) != null);

    try testing.expect(try history.removeNodeBehavior(&doc, child, "Pickup"));
    try testing.expect(doc.findBehaviorConst(child, "Pickup") == null);
    try history.undo(&doc); // remove
    try testing.expect(doc.findBehaviorConst(child, "Pickup") != null);
}
