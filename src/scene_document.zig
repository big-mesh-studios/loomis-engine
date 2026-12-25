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
const prefab = @import("prefab.zig");
const versioning = @import("versioning.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Value = component.Value;

pub const magic = "LMSCENE1";
pub const format_version: u32 = versioning.scene_document.current;
pub const previous_format_version: u32 = 5;
pub const v3_format_version: u32 = 3;
pub const v2_format_version: u32 = 2;
pub const legacy_format_version: u32 = versioning.scene_document.min_supported;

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
    prefab_instance = 13,
    level = 14,
};

/// One stored behavior parameter, either an explicit parameter override or behavior-owned
/// authored data. Absent parameter overrides use the declaration default and are not stored.
pub const BehaviorParam = struct {
    name: []const u8,
    value: component.Value,
};

pub const BehaviorAttachment = struct {
    /// Behavior name declared by `loomis.behavior`/`loomis.register_component`.
    name: []const u8,
    /// Explicit parameter overrides only; omitted values take the declaration default.
    params: []const BehaviorParam = &.{},
    /// Behavior-owned authored data serialized with the scene document.
    data: []const BehaviorParam = &.{},
};

pub const SceneNode = struct {
    id: Id,
    parent: ?Id = null,
    name: []const u8 = "",
    kind: NodeKind = .group,
    visible: bool = true,
    /// Editor-only edit lock. Does not affect runtime visibility or rendering.
    locked: bool = false,
    /// Authoring transform. 3D runtime orientation is converted to a quaternion at the
    /// editor/runtime boundary; authored Euler degrees are stored here.
    transform: model.Transform = .{},
    script: ?[]const u8 = null,
    /// Set for `.model_instance` nodes to reference an instance in the embedded model
    /// document.
    model_instance: ?Id = null,
    /// For `.tilemap` nodes: the project tilemap asset name.
    tilemap_asset: ?[]const u8 = null,
    /// For `.prefab_instance` nodes: the project prefab asset name.
    prefab_asset: ?[]const u8 = null,
    /// For `.level` nodes: the project structural level asset (`.llevel`) name.
    level_asset: ?[]const u8 = null,
    /// Script-declared behavior attachments in authored order.
    behaviors: []const BehaviorAttachment = &.{},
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
    InvalidBehavior,
    DuplicateBehavior,
    BehaviorNotFound,
    InvalidReference,
};

pub const SceneDocument = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8 = "",
    nodes: std.ArrayListUnmanaged(SceneNode) = .empty,
    /// Parametric model instances live beside plain scene nodes and embed through `model_io`.
    models: model.Document,
    /// Prefab instance overrides/additions for `.prefab_instance` nodes.
    prefabs: prefab.Document,
    reference: ?ReferenceImage = null,

    pub fn init(backing_allocator: Allocator) SceneDocument {
        return .{
            .arena = std.heap.ArenaAllocator.init(backing_allocator),
            .models = model.Document.init(backing_allocator),
            .prefabs = prefab.Document.init(backing_allocator),
        };
    }

    pub fn deinit(self: *SceneDocument) void {
        self.prefabs.deinit();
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
        if (node.prefab_asset) |prefab_asset| {
            if (prefab_asset.len == 0) return error.InvalidNode;
            copy.prefab_asset = try allocator.dupe(u8, prefab_asset);
        }
        if (node.level_asset) |level_asset| {
            if (level_asset.len == 0) return error.InvalidNode;
            copy.level_asset = try allocator.dupe(u8, level_asset);
        }
        if (node.kind == .prefab_instance and (node.prefab_asset == null or node.prefab_asset.?.len == 0)) {
            return error.InvalidNode;
        }
        if (node.script) |script_name| {
            if (script_name.len == 0) return error.InvalidNode;
            copy.script = try allocator.dupe(u8, script_name);
        }
        copy.components = try copyComponents(allocator, node.components);
        copy.behaviors = try copyBehaviors(allocator, node.behaviors);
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
        // Mark the whole subtree before removing anything: removing an ancestor first would
        // otherwise make descendant parent links unresolvable.
        const allocator = self.arena.child_allocator;
        const remove_flags = allocator.alloc(bool, self.nodes.items.len) catch return 0;
        defer allocator.free(remove_flags);
        for (self.nodes.items, 0..) |node, index| {
            remove_flags[index] = self.isInSubtree(node.id, id);
        }
        var removed: usize = 0;
        var index = self.nodes.items.len;
        while (index > 0) {
            index -= 1;
            if (remove_flags[index]) {
                _ = self.nodes.orderedRemove(index);
                removed += 1;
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

    pub fn setNodeLocked(self: *SceneDocument, id: Id, locked: bool) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        node.locked = locked;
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

    pub fn setNodeLevelAsset(self: *SceneDocument, id: Id, level_asset: ?[]const u8) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        if (node.kind != .level) return error.InvalidNode;
        if (level_asset) |name| {
            if (name.len == 0) return error.InvalidNode;
            node.level_asset = try self.arena.allocator().dupe(u8, name);
        } else {
            node.level_asset = null;
        }
    }

    pub fn setNodePrefabAsset(self: *SceneDocument, id: Id, prefab_asset: ?[]const u8) Error!void {
        const node = self.findNode(id) orelse return error.NodeNotFound;
        if (prefab_asset) |name| {
            if (name.len == 0) return error.InvalidNode;
            node.prefab_asset = try self.arena.allocator().dupe(u8, name);
        } else {
            if (node.kind == .prefab_instance) return error.InvalidNode;
            node.prefab_asset = null;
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

    pub fn findBehavior(self: *SceneDocument, id: Id, behavior_name: []const u8) ?*BehaviorAttachment {
        const node = self.findNode(id) orelse return null;
        for (node.behaviors) |*behavior| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) return @constCast(behavior);
        }
        return null;
    }

    pub fn findBehaviorConst(self: *const SceneDocument, id: Id, behavior_name: []const u8) ?*const BehaviorAttachment {
        const node = self.findNodeConst(id) orelse return null;
        for (node.behaviors) |*behavior| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) return behavior;
        }
        return null;
    }

    /// Attach a behavior by name with no explicit overrides. Duplicate attachments are rejected.
    pub fn addNodeBehavior(self: *SceneDocument, id: Id, behavior_name: []const u8) Error!bool {
        if (behavior_name.len == 0) return error.InvalidBehavior;
        const node = self.findNode(id) orelse return error.NodeNotFound;
        for (node.behaviors) |existing| {
            if (std.mem.eql(u8, existing.name, behavior_name)) return false;
        }
        const allocator = self.arena.allocator();
        const next = try allocator.alloc(BehaviorAttachment, node.behaviors.len + 1);
        @memcpy(next[0..node.behaviors.len], node.behaviors);
        next[node.behaviors.len] = .{
            .name = try allocator.dupe(u8, behavior_name),
        };
        node.behaviors = next;
        return true;
    }

    pub fn removeNodeBehavior(self: *SceneDocument, id: Id, behavior_name: []const u8) Error!bool {
        if (behavior_name.len == 0) return error.InvalidBehavior;
        const node = self.findNode(id) orelse return error.NodeNotFound;
        var found: ?usize = null;
        for (node.behaviors, 0..) |behavior, index| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) {
                found = index;
                break;
            }
        }
        const index = found orelse return false;
        if (node.behaviors.len == 1) {
            node.behaviors = &.{};
            return true;
        }
        const allocator = self.arena.allocator();
        const next = try allocator.alloc(BehaviorAttachment, node.behaviors.len - 1);
        var write: usize = 0;
        for (node.behaviors, 0..) |behavior, i| {
            if (i == index) continue;
            next[write] = behavior;
            write += 1;
        }
        node.behaviors = next;
        return true;
    }

    /// Replace or insert a behavior attachment at an authored index (or append when `index`
    /// is null). The document copies the attachment, so callers retain ownership of inputs.
    pub fn putNodeBehavior(
        self: *SceneDocument,
        id: Id,
        behavior: BehaviorAttachment,
        index: ?usize,
    ) Error!void {
        if (behavior.name.len == 0) return error.InvalidBehavior;
        for (behavior.params, 0..) |param, i| {
            if (param.name.len == 0) return error.InvalidBehavior;
            for (behavior.params[0..i]) |earlier| {
                if (std.mem.eql(u8, earlier.name, param.name)) return error.InvalidBehavior;
            }
        }
        for (behavior.data, 0..) |entry, i| {
            if (entry.name.len == 0) return error.InvalidBehavior;
            for (behavior.data[0..i]) |earlier| {
                if (std.mem.eql(u8, earlier.name, entry.name)) return error.InvalidBehavior;
            }
        }
        const node = self.findNode(id) orelse return error.NodeNotFound;
        const allocator = self.arena.allocator();
        var existing_index: ?usize = null;
        for (node.behaviors, 0..) |existing, i| {
            if (std.mem.eql(u8, existing.name, behavior.name)) {
                existing_index = i;
                break;
            }
        }
        const copied = try copyBehaviors(allocator, &.{behavior});
        const remaining_len = node.behaviors.len - @intFromBool(existing_index != null);
        const next = try allocator.alloc(BehaviorAttachment, remaining_len + 1);
        const target = if (index) |requested| @min(requested, next.len - 1) else if (existing_index) |existing| existing else next.len - 1;
        var write: usize = 0;
        for (node.behaviors, 0..) |existing, i| {
            if (existing_index != null and i == existing_index.?) continue;
            if (write == target) {
                next[write] = copied[0];
                write += 1;
            }
            next[write] = existing;
            write += 1;
        }
        if (write < next.len) {
            next[write] = copied[0];
            write += 1;
        }
        node.behaviors = next;
    }

    /// Set an explicit parameter override on an attached behavior. Returns false when the
    /// value is identical to the stored override.
    pub fn setNodeBehaviorParam(
        self: *SceneDocument,
        id: Id,
        behavior_name: []const u8,
        param_name: []const u8,
        value: Value,
    ) Error!bool {
        if (behavior_name.len == 0) return error.InvalidBehavior;
        if (param_name.len == 0) return error.InvalidBehavior;
        const node = self.findNode(id) orelse return error.NodeNotFound;
        var behavior_index: ?usize = null;
        for (node.behaviors, 0..) |behavior, index| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) {
                behavior_index = index;
                break;
            }
        }
        const index = behavior_index orelse return error.BehaviorNotFound;
        const existing = node.behaviors[index];
        const allocator = self.arena.allocator();
        var param_index: ?usize = null;
        for (existing.params, 0..) |param, i| {
            if (std.mem.eql(u8, param.name, param_name)) {
                if (valueEql(param.value, value)) return false;
                param_index = i;
                break;
            }
        }
        const next_params = try allocator.alloc(BehaviorParam, existing.params.len + @intFromBool(param_index == null));
        for (existing.params, 0..) |param, i| {
            next_params[i] = .{
                .name = param.name,
                .value = if (param_index != null and i == param_index.?) try copyValue(allocator, value) else try copyValue(allocator, param.value),
            };
        }
        if (param_index == null) {
            next_params[existing.params.len] = .{
                .name = try allocator.dupe(u8, param_name),
                .value = try copyValue(allocator, value),
            };
        }
        const next_behaviors = try allocator.alloc(BehaviorAttachment, node.behaviors.len);
        @memcpy(next_behaviors, node.behaviors);
        next_behaviors[index] = .{
            .name = existing.name,
            .params = next_params,
            .data = existing.data,
        };
        node.behaviors = next_behaviors;
        return true;
    }

    pub fn clearNodeBehaviorParam(
        self: *SceneDocument,
        id: Id,
        behavior_name: []const u8,
        param_name: []const u8,
    ) Error!bool {
        if (behavior_name.len == 0 or param_name.len == 0) return error.InvalidBehavior;
        const node = self.findNode(id) orelse return error.NodeNotFound;
        var behavior_index: ?usize = null;
        for (node.behaviors, 0..) |behavior, index| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) {
                behavior_index = index;
                break;
            }
        }
        const index = behavior_index orelse return error.BehaviorNotFound;
        const existing = node.behaviors[index];
        var param_index: ?usize = null;
        for (existing.params, 0..) |param, i| {
            if (std.mem.eql(u8, param.name, param_name)) {
                param_index = i;
                break;
            }
        }
        const found = param_index orelse return false;
        const allocator = self.arena.allocator();
        const next_params = try allocator.alloc(BehaviorParam, existing.params.len - 1);
        var write: usize = 0;
        for (existing.params, 0..) |param, i| {
            if (i == found) continue;
            next_params[write] = .{
                .name = param.name,
                .value = try copyValue(allocator, param.value),
            };
            write += 1;
        }
        const next_behaviors = try allocator.alloc(BehaviorAttachment, node.behaviors.len);
        @memcpy(next_behaviors, node.behaviors);
        next_behaviors[index] = .{
            .name = existing.name,
            .params = next_params,
            .data = existing.data,
        };
        node.behaviors = next_behaviors;
        return true;
    }

    /// Store behavior-owned authored data. Unlike params this is not a declaration default;
    /// history and runtime retain it verbatim.
    pub fn setNodeBehaviorData(
        self: *SceneDocument,
        id: Id,
        behavior_name: []const u8,
        data_name: []const u8,
        value: Value,
    ) Error!bool {
        if (behavior_name.len == 0 or data_name.len == 0) return error.InvalidBehavior;
        const node = self.findNode(id) orelse return error.NodeNotFound;
        var behavior_index: ?usize = null;
        for (node.behaviors, 0..) |behavior, index| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) {
                behavior_index = index;
                break;
            }
        }
        const index = behavior_index orelse return error.BehaviorNotFound;
        const existing = node.behaviors[index];
        const allocator = self.arena.allocator();
        var data_index: ?usize = null;
        for (existing.data, 0..) |entry, i| {
            if (std.mem.eql(u8, entry.name, data_name)) {
                if (valueEql(entry.value, value)) return false;
                data_index = i;
                break;
            }
        }
        const next_data = try allocator.alloc(BehaviorParam, existing.data.len + @intFromBool(data_index == null));
        for (existing.data, 0..) |entry, i| {
            next_data[i] = .{
                .name = entry.name,
                .value = if (data_index != null and i == data_index.?) try copyValue(allocator, value) else try copyValue(allocator, entry.value),
            };
        }
        if (data_index == null) {
            next_data[existing.data.len] = .{
                .name = try allocator.dupe(u8, data_name),
                .value = try copyValue(allocator, value),
            };
        }
        const next_behaviors = try allocator.alloc(BehaviorAttachment, node.behaviors.len);
        @memcpy(next_behaviors, node.behaviors);
        next_behaviors[index] = .{
            .name = existing.name,
            .params = existing.params,
            .data = next_data,
        };
        node.behaviors = next_behaviors;
        return true;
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
            for (node.components, 0..) |comp, comp_index| {
                if (comp.name.len == 0) return error.InvalidComponent;
                for (node.components[0..comp_index]) |earlier| {
                    if (std.mem.eql(u8, earlier.name, comp.name)) return error.InvalidComponent;
                }
                for (comp.fields) |field| {
                    if (field.name.len == 0) return error.InvalidComponent;
                }
            }
            for (node.behaviors, 0..) |behavior, behavior_index| {
                if (behavior.name.len == 0) return error.InvalidBehavior;
                for (node.behaviors[0..behavior_index]) |earlier| {
                    if (std.mem.eql(u8, earlier.name, behavior.name)) return error.DuplicateBehavior;
                }
                for (behavior.params, 0..) |param, param_index| {
                    if (param.name.len == 0) return error.InvalidBehavior;
                    for (behavior.params[0..param_index]) |earlier| {
                        if (std.mem.eql(u8, earlier.name, param.name)) return error.InvalidBehavior;
                    }
                }
                for (behavior.data, 0..) |entry, data_index| {
                    if (entry.name.len == 0) return error.InvalidBehavior;
                    for (behavior.data[0..data_index]) |earlier| {
                        if (std.mem.eql(u8, earlier.name, entry.name)) return error.InvalidBehavior;
                    }
                }
            }
            if (node.kind == .model_instance and node.model_instance == null) return error.InvalidNode;
            if (node.kind == .tilemap and node.tilemap_asset == null) return error.InvalidNode;
            if (node.kind == .level and (node.level_asset == null or node.level_asset.?.len == 0)) return error.InvalidNode;
            if (node.kind == .prefab_instance and (node.prefab_asset == null or node.prefab_asset.?.len == 0)) return error.InvalidNode;
            if (node.tilemap_asset) |asset| {
                if (asset.len == 0) return error.InvalidNode;
            }
            if (node.prefab_asset) |asset| {
                if (asset.len == 0) return error.InvalidNode;
            }
            if (node.level_asset) |asset| {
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

fn copyValue(allocator: Allocator, value: Value) !Value {
    return switch (value) {
        .f32, .f64, .i64, .u64, .boolean => value,
        .bytes => |bytes| .{ .bytes = try allocator.dupe(u8, bytes) },
    };
}

/// Deep-copy a scene node's owned slices into `allocator`. Used by prefab snapshots and added
/// child storage; the caller owns the destination arena.
pub fn copyNode(allocator: Allocator, source: SceneNode) !SceneNode {
    var copy = source;
    copy.name = try allocator.dupe(u8, source.name);
    if (source.script) |script_name| copy.script = try allocator.dupe(u8, script_name);
    if (source.tilemap_asset) |tilemap_asset| copy.tilemap_asset = try allocator.dupe(u8, tilemap_asset);
    if (source.prefab_asset) |prefab_asset| copy.prefab_asset = try allocator.dupe(u8, prefab_asset);
    if (source.level_asset) |level_asset| copy.level_asset = try allocator.dupe(u8, level_asset);
    copy.components = try copyComponents(allocator, source.components);
    copy.behaviors = try copyBehaviors(allocator, source.behaviors);
    return copy;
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

fn copyBehaviorParams(allocator: Allocator, source: []const BehaviorParam) ![]BehaviorParam {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(BehaviorParam, source.len);
    for (source, 0..) |entry, index| {
        if (entry.name.len == 0) return error.InvalidBehavior;
        result[index] = .{
            .name = try allocator.dupe(u8, entry.name),
            .value = try copyValue(allocator, entry.value),
        };
    }
    return result;
}

fn copyBehaviors(allocator: Allocator, source: []const BehaviorAttachment) ![]BehaviorAttachment {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(BehaviorAttachment, source.len);
    for (source, 0..) |entry, index| {
        if (entry.name.len == 0) return error.InvalidBehavior;
        result[index] = .{
            .name = try allocator.dupe(u8, entry.name),
            .params = try copyBehaviorParams(allocator, entry.params),
            .data = try copyBehaviorParams(allocator, entry.data),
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

    fn writeBehaviorParams(self: *Writer, params: []const BehaviorParam) !void {
        try self.writeU32(@intCast(params.len));
        for (params) |param| {
            try self.writeString(param.name);
            try self.writeValue(param.value);
        }
    }

    fn writeBehaviors(self: *Writer, behaviors: []const BehaviorAttachment) !void {
        try self.writeU32(@intCast(behaviors.len));
        for (behaviors) |behavior| {
            try self.writeString(behavior.name);
            try self.writeBehaviorParams(behavior.params);
            try self.writeBehaviorParams(behavior.data);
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

    fn readBehaviorParams(self: *Reader, allocator: Allocator) ![]BehaviorParam {
        const count = try self.readU32();
        if (count > self.bytes.len) return error.CorruptSceneDocument;
        const params = try allocator.alloc(BehaviorParam, count);
        for (params) |*param| {
            param.* = .{
                .name = try self.readString(),
                .value = try self.readValue(),
            };
        }
        return params;
    }

    fn readBehaviors(self: *Reader, allocator: Allocator) ![]BehaviorAttachment {
        const count = try self.readU32();
        if (count > self.bytes.len) return error.CorruptSceneDocument;
        const behaviors = try allocator.alloc(BehaviorAttachment, count);
        for (behaviors) |*behavior| {
            behavior.* = .{
                .name = try self.readString(),
                .params = try self.readBehaviorParams(allocator),
                .data = try self.readBehaviorParams(allocator),
            };
        }
        return behaviors;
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
        try writer.writeBool(node.locked);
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
        if (node.prefab_asset) |prefab_asset| {
            try writer.writeU8(1);
            try writer.writeString(prefab_asset);
        } else {
            try writer.writeU8(0);
        }
        if (node.level_asset) |level_asset| {
            try writer.writeU8(1);
            try writer.writeString(level_asset);
        } else {
            try writer.writeU8(0);
        }
        try writer.writeComponents(node.components);
        try writer.writeBehaviors(node.behaviors);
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

    const prefab_bytes = try prefab.encodeDocument(allocator, &document.prefabs);
    defer allocator.free(prefab_bytes);
    try writer.writeU32(@intCast(prefab_bytes.len));
    try writer.raw(prefab_bytes);

    return writer.finish();
}

pub fn decode(allocator: Allocator, bytes: []const u8, definitions: []const model.Definition) !SceneDocument {
    var reader: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try reader.take(magic.len), magic)) return error.BadSceneDocumentMagic;
    const encoded_version = try reader.readU32();
    if (!versioning.isSupported(.scene_document, encoded_version)) return error.UnsupportedSceneDocumentVersion;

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
            const locked = if (encoded_version >= 4) try reader.readBool() else false;
            const transform = try reader.readTransform();
            const has_script = try reader.readU8();
            if (has_script > 1) return error.CorruptSceneDocument;
            const script_name: ?[]const u8 = if (has_script == 1) try reader.readString() else null;
            const has_model_instance = try reader.readU8();
            if (has_model_instance > 1) return error.CorruptSceneDocument;
            const model_instance: ?Id = if (has_model_instance == 1) try reader.readId() else null;
            var tilemap_asset: ?[]const u8 = null;
            if (encoded_version >= 2) {
                const has_tilemap_asset = try reader.readU8();
                if (has_tilemap_asset > 1) return error.CorruptSceneDocument;
                if (has_tilemap_asset == 1) {
                    tilemap_asset = try reader.readString();
                }
            }
            var prefab_asset: ?[]const u8 = null;
            if (encoded_version >= 5) {
                const has_prefab_asset = try reader.readU8();
                if (has_prefab_asset > 1) return error.CorruptSceneDocument;
                if (has_prefab_asset == 1) {
                    prefab_asset = try reader.readString();
                }
            }
            var level_asset: ?[]const u8 = null;
            if (encoded_version >= 6) {
                const has_level_asset = try reader.readU8();
                if (has_level_asset > 1) return error.CorruptSceneDocument;
                if (has_level_asset == 1) {
                    level_asset = try reader.readString();
                }
            }
            _ = scratch.reset(.retain_capacity);
            const components = try reader.readComponents(temp);
            // Components and behaviors share the per-node scratch arena; resetting between
            // them would invalidate the component slices before insertNode copies them.
            const behaviors = if (encoded_version >= 3) try reader.readBehaviors(temp) else &[_]BehaviorAttachment{};
            try document.insertNode(document.nodes.items.len, .{
                .id = id,
                .parent = parent,
                .name = node_name,
                .kind = kind,
                .visible = visible,
                .locked = locked,
                .transform = transform,
                .script = script_name,
                .model_instance = model_instance,
                .tilemap_asset = tilemap_asset,
                .prefab_asset = prefab_asset,
                .level_asset = level_asset,
                .behaviors = behaviors,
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
        var decoded_models = try model_io.decode(allocator, model_bytes, definitions);
        errdefer decoded_models.deinit();
        document.models.deinit();
        document.models = decoded_models;
        if (encoded_version >= 5) {
            const prefab_length = try reader.readU32();
            const prefab_bytes = try reader.take(prefab_length);
            var decoded_prefabs = try prefab.decodeDocument(allocator, prefab_bytes);
            errdefer decoded_prefabs.deinit();
            document.prefabs.deinit();
            document.prefabs = decoded_prefabs;
        }
        if (reader.cursor != reader.bytes.len) return error.CorruptSceneDocument;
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

    // A v1 document has no locked byte, tilemap field, or behaviors.
    var v1_writer: Writer = .{ .allocator = testing.allocator };
    defer v1_writer.deinit();
    try v1_writer.raw(magic);
    try v1_writer.writeU32(legacy_format_version);
    try v1_writer.writeString("legacy-v1");
    try v1_writer.writeU32(1);
    const v1_id = Id.fromWords(9, 2);
    try v1_writer.writeId(v1_id);
    try v1_writer.writeU8(0);
    try v1_writer.writeString("Root");
    try v1_writer.writeU8(@backingInt(NodeKind.group));
    try v1_writer.writeBool(true);
    try v1_writer.writeTransform(.{});
    try v1_writer.writeU8(0);
    try v1_writer.writeU8(0);
    try v1_writer.writeU32(0);
    try v1_writer.writeU8(0);
    const v1_model_bytes = try model_io.encode(testing.allocator, &(model.Document.init(testing.allocator)), &.{});
    defer testing.allocator.free(v1_model_bytes);
    try v1_writer.writeU32(@intCast(v1_model_bytes.len));
    try v1_writer.raw(v1_model_bytes);
    const v1_bytes = try v1_writer.bytes.toOwnedSlice(testing.allocator);
    defer testing.allocator.free(v1_bytes);
    var legacy_document = try decode(testing.allocator, v1_bytes, &.{});
    defer legacy_document.deinit();
    try testing.expectEqualStrings("legacy-v1", legacy_document.name);
    try testing.expect(!legacy_document.findNodeConst(v1_id).?.locked);
}

test "scene document v4 round-trips behavior attachments, edit lock, and preserves unresolved values" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    const id = Id.fromWords(60, 1);
    try document.addNode(.{ .id = id, .name = "Coin", .kind = .mesh });
    try document.setNodeLocked(id, true);
    try testing.expect(try document.addNodeBehavior(id, "Pickup"));
    try testing.expect(!try document.addNodeBehavior(id, "Pickup"));
    try testing.expect(try document.setNodeBehaviorParam(id, "Pickup", "amount", .{ .f64 = 3 }));
    try testing.expect(!try document.setNodeBehaviorParam(id, "Pickup", "amount", .{ .f64 = 3 }));
    try testing.expect(try document.setNodeBehaviorParam(id, "Pickup", "stale_removed", .{ .bytes = "keep" }));
    try testing.expect(try document.setNodeBehaviorData(id, "Pickup", "tag", .{ .bytes = "gold" }));
    // Unresolved behavior attachments are still valid authored data.
    try testing.expect(try document.addNodeBehavior(id, "MissingBehavior"));
    try testing.expect(try document.setNodeBehaviorParam(id, "MissingBehavior", "x", .{ .f64 = 9 }));

    const encoded = try encode(testing.allocator, &document, &.{});
    defer testing.allocator.free(encoded);
    try testing.expectEqual(format_version, std.mem.readInt(u32, encoded[magic.len .. magic.len + 4][0..4], .little));

    var restored = try decode(testing.allocator, encoded, &.{});
    defer restored.deinit();
    try testing.expect(restored.findNodeConst(id).?.locked);
    try testing.expectEqual(@as(usize, 2), restored.findNodeConst(id).?.behaviors.len);
    const pickup = restored.findBehaviorConst(id, "Pickup").?;
    try testing.expectEqual(@as(usize, 2), pickup.params.len);
    try testing.expectEqual(@as(f64, 3), pickup.params[0].value.f64);
    try testing.expectEqualStrings("stale_removed", pickup.params[1].name);
    try testing.expectEqualStrings("gold", pickup.data[0].value.bytes);
    const missing = restored.findBehaviorConst(id, "MissingBehavior").?;
    try testing.expectEqual(@as(f64, 9), missing.params[0].value.f64);

    // Clear override then remove attachment.
    try testing.expect(try restored.clearNodeBehaviorParam(id, "Pickup", "amount"));
    try testing.expect(!try restored.clearNodeBehaviorParam(id, "Pickup", "amount"));
    try testing.expect(try restored.removeNodeBehavior(id, "Pickup"));
    try testing.expect(!try restored.removeNodeBehavior(id, "Pickup"));
}

test "scene document decodes v2 documents without per-node behavior data" {
    var writer: Writer = .{ .allocator = testing.allocator };
    defer writer.deinit();
    try writer.raw(magic);
    try writer.writeU32(v2_format_version);
    try writer.writeString("legacy-v2");
    try writer.writeU32(1);
    const id = Id.fromWords(61, 1);
    try writer.writeId(id);
    try writer.writeU8(0);
    try writer.writeString("Root");
    try writer.writeU8(@backingInt(NodeKind.group));
    try writer.writeBool(true);
    try writer.writeTransform(.{});
    try writer.writeU8(0); // no script
    try writer.writeU8(0); // no model instance
    try writer.writeU8(0); // no tilemap asset
    try writer.writeU32(0); // no components
    try writer.writeU8(0); // no reference
    var model_writer: Writer = .{ .allocator = testing.allocator };
    defer model_writer.deinit();
    const model_bytes = try model_io.encode(testing.allocator, &(model.Document.init(testing.allocator)), &.{});
    defer testing.allocator.free(model_bytes);
    try writer.writeU32(@intCast(model_bytes.len));
    try writer.raw(model_bytes);
    const bytes = try writer.bytes.toOwnedSlice(testing.allocator);
    defer testing.allocator.free(bytes);
    var decoded = try decode(testing.allocator, bytes, &.{});
    defer decoded.deinit();
    try testing.expectEqualStrings("legacy-v2", decoded.name);
    try testing.expect(decoded.findNodeConst(id).?.behaviors.len == 0);
}

fn hasNodeComponent(node: *const SceneNode, name: []const u8) bool {
    for (node.components) |comp| {
        if (std.mem.eql(u8, comp.name, name)) return true;
    }
    return false;
}

fn findAuthoredField(node: *const SceneNode, component_name: []const u8, field_name: []const u8) ?Value {
    for (node.components) |comp| {
        if (!std.mem.eql(u8, comp.name, component_name)) continue;
        for (comp.fields) |field| {
            if (std.mem.eql(u8, field.name, field_name)) return field.value;
        }
    }
    return null;
}

test "ui demo scene file decodes with UI components and parent link" {
    const path = "apps/editor/project/scenes/ui_demo.scene";
    const max_file_bytes: usize = 32 * 1024 * 1024;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(max_file_bytes));
    defer testing.allocator.free(bytes);
    var document = try decode(testing.allocator, bytes, &.{});
    defer document.deinit();
    try testing.expectEqual(@as(usize, 21), document.nodes.items.len);

    var root_id: ?Id = null;
    var found_root = false;
    var found_panel = false;
    var found_label = false;
    var found_icon = false;
    var root_node: ?SceneNode = null;
    var panel_node: ?SceneNode = null;
    var label_node: ?SceneNode = null;
    var icon_node: ?SceneNode = null;
    for (document.nodes.items) |node| {
        if (std.mem.eql(u8, node.name, "UI Root")) {
            found_root = true;
            root_id = node.id;
            root_node = node;
            try testing.expect(node.parent == null);
            try testing.expect(hasNodeComponent(&node, "ui.Root"));
            try testing.expect(hasNodeComponent(&node, "ui.Layout"));
        }
        if (std.mem.eql(u8, node.name, "HUD Panel")) {
            found_panel = true;
            panel_node = node;
            try testing.expect(node.parent != null);
            if (node.parent) |parent_id| {
                try testing.expect(root_id != null);
                try testing.expect(root_id.?.eql(parent_id));
            }
            try testing.expect(hasNodeComponent(&node, "ui.Layout"));
            try testing.expect(hasNodeComponent(&node, "ui.Style"));
            try testing.expect(hasNodeComponent(&node, "ui.Bounds"));
        }
    }
    try testing.expect(found_root);
    try testing.expect(found_panel);
    const panel = panel_node.?;
    for (document.nodes.items) |node| {
        if (std.mem.eql(u8, node.name, "HUD Label")) {
            found_label = true;
            label_node = node;
            try testing.expect(node.parent.?.eql(panel.id));
            try testing.expect(hasNodeComponent(&node, "ui.Layout"));
            try testing.expect(hasNodeComponent(&node, "ui.Text"));
        }
        if (std.mem.eql(u8, node.name, "HUD Icon")) {
            found_icon = true;
            icon_node = node;
            try testing.expect(node.parent.?.eql(panel.id));
            try testing.expect(hasNodeComponent(&node, "ui.Layout"));
            try testing.expect(hasNodeComponent(&node, "ui.Image"));
        }
    }
    try testing.expect(found_label);
    try testing.expect(found_icon);
    const root = root_node.?;
    const root_enabled = findAuthoredField(&root, "ui.Root", "enabled");
    try testing.expect(root_enabled != null);
    try testing.expect(root_enabled.?.boolean);
    const panel_background = findAuthoredField(&panel, "ui.Style", "background");
    try testing.expect(panel_background != null);
    // Background RGBA is stored as four f32 values (16 bytes).
    const expected_background = std.mem.sliceAsBytes(&[_]f32{ 0.10, 0.14, 0.22, 0.94 });
    try testing.expectEqual(@as(usize, @sizeOf(f32) * 4), panel_background.?.bytes.len);
    try testing.expect(std.mem.eql(u8, expected_background, panel_background.?.bytes));
    try testing.expect(findAuthoredField(&panel, "ui.Style", "border_width").?.f32 > 0);
    try testing.expect(findAuthoredField(&panel, "ui.Style", "corner_radius").?.f32 > 0);
    const label_text = findAuthoredField(&label_node.?, "ui.Text", "text").?;
    try testing.expectEqualStrings("HUD Kit Demo", std.mem.sliceTo(label_text.bytes, 0));
    const icon_texture = findAuthoredField(&icon_node.?, "ui.Image", "texture").?;
    try testing.expect(icon_texture.u64 != 0);

    const widget_checks = [_]struct { name: []const u8, component: []const u8 }{
        .{ .name = "HUD Button", .component = "ui.Button" },
        .{ .name = "HUD Toggle", .component = "ui.Toggle" },
        .{ .name = "HUD Range", .component = "ui.Range" },
        .{ .name = "HUD Input", .component = "ui.TextInput" },
        .{ .name = "HUD Scroll", .component = "ui.Scroll" },
        .{ .name = "HUD Splitter", .component = "ui.Splitter" },
    };
    for (widget_checks) |check| {
        var found = false;
        for (document.nodes.items) |node| {
            if (!std.mem.eql(u8, node.name, check.name)) continue;
            found = true;
            try testing.expect(hasNodeComponent(&node, check.component));
            try testing.expect(node.parent != null);
        }
        try testing.expect(found);
    }
}

test "scene document v5 round-trips prefab instance data and v4 still decodes" {
    var document = SceneDocument.init(testing.allocator);
    defer document.deinit();
    try document.setName("prefabs");
    const root = Id.fromWords(0xC001, 1);
    const instance_id = Id.fromWords(0xC001, 2);
    const local_child = Id.fromWords(0xC001, 3);
    const added_local = Id.fromWords(0xC001, 4);
    try document.addNode(.{ .id = root, .name = "Root", .kind = .group });
    try document.addNode(.{
        .id = instance_id,
        .parent = root,
        .name = "Door",
        .kind = .prefab_instance,
        .prefab_asset = "door",
        .transform = .{ .position = .{ 5, 0, 0 } },
    });
    try document.prefabs.setAssetName(instance_id, "door");
    try document.prefabs.setTransformOverride(instance_id, local_child, .{ .position = .{ 0.25, 1, 0 } });
    try document.prefabs.setComponentFieldOverride(instance_id, local_child, "render.MeshInstance3D", "layer_mask", .{ .u64 = 3 });
    try document.prefabs.setBehaviorParamOverride(instance_id, local_child, "Pickup", "amount", .{ .f64 = 4 });
    var added_fields = [_]model.FieldValue{
        .{ .name = "mesh", .value = .{ .u64 = 1 } },
    };
    var added_components = [_]model.GeneratedComponent{
        .{ .name = "render.MeshInstance3D", .fields = &added_fields },
    };
    try document.prefabs.addChild(instance_id, "door", .{
        .id = added_local,
        .parent = local_child,
        .name = "Added",
        .kind = .mesh,
        .components = &added_components,
    });

    const encoded = try encode(testing.allocator, &document, &.{});
    defer testing.allocator.free(encoded);
    try testing.expectEqual(format_version, std.mem.readInt(u32, encoded[magic.len .. magic.len + 4][0..4], .little));
    var restored = try decode(testing.allocator, encoded, &.{});
    defer restored.deinit();
    const restored_instance = restored.findNodeConst(instance_id).?;
    try testing.expectEqualStrings("door", restored_instance.prefab_asset.?);
    try testing.expect(restored.prefabs.findOverrideConst(instance_id, local_child) != null);
    try testing.expect(restored.prefabs.findAddedNodeConst(instance_id, added_local) != null);
    const encoded_again = try encode(testing.allocator, &restored, &.{});
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);

    // A v4 document lacks the per-node prefab asset field and trailing prefab document.
    var writer: Writer = .{ .allocator = testing.allocator };
    defer writer.deinit();
    try writer.raw(magic);
    try writer.writeU32(4);
    try writer.writeString("legacy-v4");
    try writer.writeU32(1);
    const v4_id = Id.fromWords(0xC001, 20);
    try writer.writeId(v4_id);
    try writer.writeU8(0);
    try writer.writeString("Root");
    try writer.writeU8(@backingInt(NodeKind.group));
    try writer.writeBool(true);
    try writer.writeBool(false);
    try writer.writeTransform(.{});
    try writer.writeU8(0);
    try writer.writeU8(0);
    try writer.writeU8(0);
    try writer.writeU32(0);
    try writer.writeU32(0);
    try writer.writeU8(0);
    const v4_model_bytes = try model_io.encode(testing.allocator, &(model.Document.init(testing.allocator)), &.{});
    defer testing.allocator.free(v4_model_bytes);
    try writer.writeU32(@intCast(v4_model_bytes.len));
    try writer.raw(v4_model_bytes);
    const v4_bytes = try writer.bytes.toOwnedSlice(testing.allocator);
    defer testing.allocator.free(v4_bytes);
    var legacy = try decode(testing.allocator, v4_bytes, &.{});
    defer legacy.deinit();
    try testing.expectEqualStrings("legacy-v4", legacy.name);
    try testing.expect(legacy.findNodeConst(v4_id).?.prefab_asset == null);
    try testing.expectEqual(@as(usize, 0), legacy.prefabs.instances.items.len);
}
