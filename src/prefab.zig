//! Prefabs, instance overrides, and deterministic expansion.
//!
//! A prefab asset (`.lprefab`) wraps a `SceneDocument` source tree. Scene instances are
//! authored as `prefab_instance` nodes whose embedded `prefab.Document` stores sparse node
//! overrides and added children keyed by stable prefab-local node IDs. Resolution expands the
//! source tree (including nested prefab instances), applies overrides, composes placement and
//! local transforms, and emits ordinary nodes into an effective `SceneDocument` for the runtime
//! bridge and editor view. Override bookkeeping never leaves this module as runtime components.
//!
//! See `docs/adr/0007-prefabs-and-overrides.md` for the format, identity, nesting, override
//! application order, and compatibility contract.

const std = @import("std");
const Id = @import("core/id.zig").Id;
const ecs_component = @import("ecs/component.zig");
const model = @import("model.zig");
const math = @import("render/math.zig");
const scene_document = @import("scene_document.zig");
const versioning = @import("versioning.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const SceneDocument = scene_document.SceneDocument;
const SceneNode = scene_document.SceneNode;
const Value = ecs_component.Value;
const Transform = model.Transform;

pub const asset_magic = "LMPREFAB1";
pub const asset_format_version: u32 = versioning.prefab_asset.current;
pub const document_magic = "LMPFDOC2";
pub const document_format_version: u32 = versioning.prefab_document.current;
pub const max_nesting_depth: usize = 16;

pub const AssetStatus = enum { ok, missing, invalid };
pub const DiagnosticSeverity = enum { error_issue, warning };

pub const PreviewMetadata = struct {
    description: []const u8 = "",
    color: [4]f32 = .{ 0.42, 0.66, 0.94, 1.0 },
};

/// One project prefab asset. `name`/`path` are owned by the caller allocator; `document`,
/// diagnostics, and preview metadata strings live in the source's own arena/allocations.
pub const Source = struct {
    name: []u8 = &.{},
    path: []u8 = &.{},
    document: SceneDocument,
    status: AssetStatus = .ok,
    diagnostic: []u8 = &.{},
    dirty: bool = false,
    description: []u8 = &.{},
    preview_color: [4]f32 = .{ 0.42, 0.66, 0.94, 1.0 },

    pub fn init(backing: Allocator, name: []const u8, path: []const u8) !Source {
        const name_copy = try backing.dupe(u8, name);
        errdefer backing.free(name_copy);
        const path_copy = try backing.dupe(u8, path);
        errdefer backing.free(path_copy);
        return .{
            .name = name_copy,
            .path = path_copy,
            .document = SceneDocument.init(backing),
        };
    }

    pub fn deinit(self: *Source, allocator: Allocator) void {
        if (self.name.len != 0) allocator.free(self.name);
        if (self.path.len != 0) allocator.free(self.path);
        if (self.diagnostic.len != 0) allocator.free(self.diagnostic);
        if (self.description.len != 0) allocator.free(self.description);
        self.document.deinit();
        self.* = undefined;
    }

    pub fn setDiagnostic(self: *Source, allocator: Allocator, message: []const u8) void {
        if (self.diagnostic.len != 0) allocator.free(self.diagnostic);
        self.diagnostic = allocator.dupe(u8, message) catch &.{};
    }

    pub fn setDescription(self: *Source, allocator: Allocator, text: []const u8) void {
        if (self.description.len != 0) allocator.free(self.description);
        self.description = allocator.dupe(u8, text) catch &.{};
    }

    pub fn preview(self: *const Source) PreviewMetadata {
        return .{ .description = self.description, .color = self.preview_color };
    }
};

pub const DecodedSource = struct {
    name: []u8,
    description: []u8,
    preview_color: [4]f32,
    document: SceneDocument,

    pub fn deinit(self: *DecodedSource, allocator: Allocator) void {
        allocator.free(self.name);
        allocator.free(self.description);
        self.document.deinit();
        self.* = undefined;
    }
};

pub const FieldOverride = struct {
    name: []const u8,
    value: Value,
};

pub const ComponentOverride = struct {
    name: []const u8,
    removed: bool = false,
    fields: []const FieldOverride = &.{},
};

pub const BehaviorParamOverride = struct {
    name: []const u8,
    value: Value,
};

pub const BehaviorOverride = struct {
    name: []const u8,
    removed: bool = false,
    params: []const BehaviorParamOverride = &.{},
};

pub const NodeOverride = struct {
    local_id: Id,
    transform: ?Transform = null,
    visible: ?bool = null,
    removed: bool = false,
    components: []const ComponentOverride = &.{},
    behaviors: []const BehaviorOverride = &.{},

    pub fn isEmpty(self: NodeOverride) bool {
        return self.transform == null and self.visible == null and !self.removed and
            self.components.len == 0 and self.behaviors.len == 0;
    }
};

pub const AddedNode = struct {
    /// `node.id` is the prefab-local added ID; `node.parent` is a prefab-local parent ID or
    /// null for the prefab instance root.
    node: SceneNode,
};

pub const Instance = struct {
    id: Id,
    asset_name: []const u8,
    overrides: []NodeOverride = &.{},
    additions: []AddedNode = &.{},
};

/// Authored per-scene prefab instance data embedded in scene format v5. All memory lives in
/// the document arena; edits replace slices and leave old arena memory to be reclaimed at
/// document teardown, which keeps pointers stable and makes deterministic snapshots simple.
pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    instances: ArrayList(Instance) = .empty,

    pub fn init(backing: Allocator) Document {
        return .{ .arena = std.heap.ArenaAllocator.init(backing) };
    }

    pub fn deinit(self: *Document) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn findInstanceConst(self: *const Document, id: Id) ?*const Instance {
        for (self.instances.items) |*instance| {
            if (instance.id.eql(id)) return instance;
        }
        return null;
    }

    pub fn findInstanceMut(self: *Document, id: Id) ?*Instance {
        for (self.instances.items) |*instance| {
            if (instance.id.eql(id)) return instance;
        }
        return null;
    }

    pub fn findInstance(self: *Document, id: Id) ?*Instance {
        return self.findInstanceMut(id);
    }

    pub fn ensureInstance(self: *Document, id: Id, asset_name: []const u8) !*Instance {
        if (self.findInstanceMut(id)) |instance| {
            if (asset_name.len != 0 and !std.mem.eql(u8, instance.asset_name, asset_name)) {
                instance.asset_name = try self.arena.allocator().dupe(u8, asset_name);
            }
            return instance;
        }
        const allocator = self.arena.allocator();
        try self.instances.append(allocator, .{
            .id = id,
            .asset_name = try allocator.dupe(u8, asset_name),
        });
        return &self.instances.items[self.instances.items.len - 1];
    }

    pub fn removeInstanceIfEmpty(self: *Document, instance_id: Id) void {
        for (self.instances.items, 0..) |instance, index| {
            if (!instance.id.eql(instance_id)) continue;
            if (instance.overrides.len == 0 and instance.additions.len == 0) {
                _ = self.instances.orderedRemove(index);
            }
            return;
        }
    }

    pub fn findOverrideConst(self: *const Document, instance_id: Id, local_id: Id) ?*const NodeOverride {
        const instance = self.findInstanceConst(instance_id) orelse return null;
        for (instance.overrides) |*override| {
            if (override.local_id.eql(local_id)) return override;
        }
        return null;
    }

    pub fn findOverrideMut(self: *Document, instance_id: Id, local_id: Id) ?*NodeOverride {
        const instance = self.findInstanceMut(instance_id) orelse return null;
        for (instance.overrides) |*override| {
            if (override.local_id.eql(local_id)) return override;
        }
        return null;
    }

    pub fn clearNodeOverride(self: *Document, instance_id: Id, local_id: Id) bool {
        const instance = self.findInstanceMut(instance_id) orelse return false;
        const allocator = self.arena.allocator();
        var index: ?usize = null;
        for (instance.overrides, 0..) |override, i| {
            if (override.local_id.eql(local_id)) {
                index = i;
                break;
            }
        }
        const found = index orelse return false;
        const next = allocator.alloc(NodeOverride, instance.overrides.len - 1) catch return false;
        var write: usize = 0;
        for (instance.overrides, 0..) |override, i| {
            if (i == found) continue;
            next[write] = override;
            write += 1;
        }
        instance.overrides = next;
        self.removeInstanceIfEmpty(instance_id);
        return true;
    }

    pub fn clearInstanceData(self: *Document, instance_id: Id) bool {
        const instance = self.findInstanceMut(instance_id) orelse return false;
        if (instance.overrides.len == 0 and instance.additions.len == 0) return false;
        instance.overrides = &.{};
        instance.additions = &.{};
        self.removeInstanceIfEmpty(instance_id);
        return true;
    }

    pub fn setAssetName(self: *Document, instance_id: Id, asset_name: []const u8) !void {
        const instance = try self.ensureInstance(instance_id, asset_name);
        if (!std.mem.eql(u8, instance.asset_name, asset_name)) {
            instance.asset_name = try self.arena.allocator().dupe(u8, asset_name);
        }
    }

    fn writeOverrideEntry(self: *Document, instance_id: Id, updated: NodeOverride) !void {
        const allocator = self.arena.allocator();
        if (updated.isEmpty()) {
            _ = self.clearNodeOverride(instance_id, updated.local_id);
            return;
        }
        _ = try self.ensureInstance(instance_id, "");
        const copied = try copyNodeOverride(allocator, updated);
        const mutable = self.findInstanceMut(instance_id).?;
        for (mutable.overrides, 0..) |*existing, index| {
            if (existing.local_id.eql(updated.local_id)) {
                mutable.overrides[index] = copied;
                return;
            }
        }
        const next = try allocator.alloc(NodeOverride, mutable.overrides.len + 1);
        @memcpy(next[0..mutable.overrides.len], mutable.overrides);
        next[mutable.overrides.len] = copied;
        mutable.overrides = next;
    }

    fn currentOverride(self: *Document, instance_id: Id, local_id: Id) NodeOverride {
        if (self.findOverrideConst(instance_id, local_id)) |existing| return existing.*;
        return .{ .local_id = local_id };
    }

    pub fn setNodeOverride(self: *Document, instance_id: Id, override: NodeOverride) !void {
        try self.writeOverrideEntry(instance_id, override);
    }

    pub fn setTransformOverride(self: *Document, instance_id: Id, local_id: Id, transform: ?Transform) !void {
        var updated = self.currentOverride(instance_id, local_id);
        updated.transform = transform;
        try self.writeOverrideEntry(instance_id, updated);
    }

    pub fn setVisibleOverride(self: *Document, instance_id: Id, local_id: Id, visible: ?bool) !void {
        var updated = self.currentOverride(instance_id, local_id);
        updated.visible = visible;
        try self.writeOverrideEntry(instance_id, updated);
    }

    pub fn setRemovedOverride(self: *Document, instance_id: Id, local_id: Id, removed: bool) !void {
        var updated = self.currentOverride(instance_id, local_id);
        updated.removed = removed;
        try self.writeOverrideEntry(instance_id, updated);
    }

    fn findComponentOverride(overrides: []const ComponentOverride, name: []const u8) ?usize {
        for (overrides, 0..) |component_override, index| {
            if (std.mem.eql(u8, component_override.name, name)) return index;
        }
        return null;
    }

    fn findFieldOverride(fields: []const FieldOverride, name: []const u8) ?usize {
        for (fields, 0..) |field, index| {
            if (std.mem.eql(u8, field.name, name)) return index;
        }
        return null;
    }

    pub fn setComponentFieldOverride(
        self: *Document,
        instance_id: Id,
        local_id: Id,
        component_name: []const u8,
        field_name: []const u8,
        value: Value,
    ) !void {
        const allocator = self.arena.allocator();
        var updated = self.currentOverride(instance_id, local_id);
        const component_index = findComponentOverride(updated.components, component_name);
        var components: []ComponentOverride = undefined;
        var index: usize = undefined;
        if (component_index) |found| {
            components = try allocator.alloc(ComponentOverride, updated.components.len);
            @memcpy(components, updated.components);
            index = found;
        } else {
            components = try allocator.alloc(ComponentOverride, updated.components.len + 1);
            @memcpy(components[0..updated.components.len], updated.components);
            index = updated.components.len;
            components[index] = .{ .name = try allocator.dupe(u8, component_name) };
        }
        const existing = components[index];
        const field_index = findFieldOverride(existing.fields, field_name);
        var fields: []FieldOverride = undefined;
        if (field_index) |found| {
            fields = try allocator.alloc(FieldOverride, existing.fields.len);
            @memcpy(fields, existing.fields);
            fields[found] = .{
                .name = existing.fields[found].name,
                .value = try copyValue(allocator, value),
            };
        } else {
            fields = try allocator.alloc(FieldOverride, existing.fields.len + 1);
            @memcpy(fields[0..existing.fields.len], existing.fields);
            fields[existing.fields.len] = .{
                .name = try allocator.dupe(u8, field_name),
                .value = try copyValue(allocator, value),
            };
        }
        components[index] = .{
            .name = existing.name,
            .removed = false,
            .fields = fields,
        };
        updated.components = components;
        try self.writeOverrideEntry(instance_id, updated);
    }

    pub fn clearComponentFieldOverride(
        self: *Document,
        instance_id: Id,
        local_id: Id,
        component_name: []const u8,
        field_name: ?[]const u8,
    ) !bool {
        const allocator = self.arena.allocator();
        var updated = self.currentOverride(instance_id, local_id);
        const component_index = findComponentOverride(updated.components, component_name) orelse return false;
        const existing = updated.components[component_index];
        var removed_any = false;
        if (field_name == null) {
            const next = try allocator.alloc(ComponentOverride, updated.components.len - 1);
            var write: usize = 0;
            for (updated.components, 0..) |entry, index| {
                if (index == component_index) continue;
                next[write] = entry;
                write += 1;
            }
            updated.components = next;
            removed_any = true;
        } else if (findFieldOverride(existing.fields, field_name.?)) |field_index| {
            if (existing.fields.len == 1 and !existing.removed) {
                const next = try allocator.alloc(ComponentOverride, updated.components.len - 1);
                var write: usize = 0;
                for (updated.components, 0..) |entry, index| {
                    if (index == component_index) continue;
                    next[write] = entry;
                    write += 1;
                }
                updated.components = next;
            } else {
                const next_fields = try allocator.alloc(FieldOverride, existing.fields.len - 1);
                var write: usize = 0;
                for (existing.fields, 0..) |entry, index| {
                    if (index == field_index) continue;
                    next_fields[write] = entry;
                    write += 1;
                }
                var next_components = try allocator.alloc(ComponentOverride, updated.components.len);
                @memcpy(next_components, updated.components);
                next_components[component_index] = .{
                    .name = existing.name,
                    .removed = existing.removed,
                    .fields = next_fields,
                };
                updated.components = next_components;
            }
            removed_any = true;
        }
        if (removed_any) try self.writeOverrideEntry(instance_id, updated);
        return removed_any;
    }

    pub fn setComponentRemovedOverride(
        self: *Document,
        instance_id: Id,
        local_id: Id,
        component_name: []const u8,
        removed: bool,
    ) !void {
        const allocator = self.arena.allocator();
        var updated = self.currentOverride(instance_id, local_id);
        const component_index = findComponentOverride(updated.components, component_name);
        if (component_index) |index| {
            var next = try allocator.alloc(ComponentOverride, updated.components.len);
            @memcpy(next, updated.components);
            next[index].removed = removed;
            if (!removed and next[index].fields.len == 0) {
                var trimmed = try allocator.alloc(ComponentOverride, updated.components.len - 1);
                var write: usize = 0;
                for (next, 0..) |entry, i| {
                    if (i == index) continue;
                    trimmed[write] = entry;
                    write += 1;
                }
                updated.components = trimmed;
            } else {
                updated.components = next;
            }
        } else if (removed) {
            var next = try allocator.alloc(ComponentOverride, updated.components.len + 1);
            @memcpy(next[0..updated.components.len], updated.components);
            next[updated.components.len] = .{
                .name = try allocator.dupe(u8, component_name),
                .removed = true,
            };
            updated.components = next;
        }
        try self.writeOverrideEntry(instance_id, updated);
    }

    fn findBehaviorOverride(overrides: []const BehaviorOverride, name: []const u8) ?usize {
        for (overrides, 0..) |entry, index| {
            if (std.mem.eql(u8, entry.name, name)) return index;
        }
        return null;
    }

    fn findBehaviorParamOverride(params: []const BehaviorParamOverride, name: []const u8) ?usize {
        for (params, 0..) |entry, index| {
            if (std.mem.eql(u8, entry.name, name)) return index;
        }
        return null;
    }

    pub fn setBehaviorParamOverride(
        self: *Document,
        instance_id: Id,
        local_id: Id,
        behavior_name: []const u8,
        param_name: []const u8,
        value: Value,
    ) !void {
        const allocator = self.arena.allocator();
        var updated = self.currentOverride(instance_id, local_id);
        const existing_behavior_index = findBehaviorOverride(updated.behaviors, behavior_name);
        var behaviors: []BehaviorOverride = undefined;
        var behavior_index: usize = undefined;
        if (existing_behavior_index) |found| {
            behaviors = try allocator.alloc(BehaviorOverride, updated.behaviors.len);
            @memcpy(behaviors, updated.behaviors);
            behavior_index = found;
        } else {
            behaviors = try allocator.alloc(BehaviorOverride, updated.behaviors.len + 1);
            @memcpy(behaviors[0..updated.behaviors.len], updated.behaviors);
            behavior_index = updated.behaviors.len;
            behaviors[behavior_index] = .{ .name = try allocator.dupe(u8, behavior_name) };
        }
        const existing = behaviors[behavior_index];
        const param_index = findBehaviorParamOverride(existing.params, param_name);
        var params: []BehaviorParamOverride = undefined;
        if (param_index) |found| {
            params = try allocator.alloc(BehaviorParamOverride, existing.params.len);
            @memcpy(params, existing.params);
            params[found] = .{
                .name = existing.params[found].name,
                .value = try copyValue(allocator, value),
            };
        } else {
            params = try allocator.alloc(BehaviorParamOverride, existing.params.len + 1);
            @memcpy(params[0..existing.params.len], existing.params);
            params[existing.params.len] = .{
                .name = try allocator.dupe(u8, param_name),
                .value = try copyValue(allocator, value),
            };
        }
        behaviors[behavior_index] = .{
            .name = existing.name,
            .removed = false,
            .params = params,
        };
        updated.behaviors = behaviors;
        try self.writeOverrideEntry(instance_id, updated);
    }

    pub fn clearBehaviorParamOverride(
        self: *Document,
        instance_id: Id,
        local_id: Id,
        behavior_name: []const u8,
        param_name: []const u8,
    ) !bool {
        const allocator = self.arena.allocator();
        var updated = self.currentOverride(instance_id, local_id);
        const behavior_index = findBehaviorOverride(updated.behaviors, behavior_name) orelse return false;
        const existing = updated.behaviors[behavior_index];
        const param_index = findBehaviorParamOverride(existing.params, param_name) orelse return false;
        const removed_any = true;
        if (existing.params.len == 1 and !existing.removed) {
            const next = try allocator.alloc(BehaviorOverride, updated.behaviors.len - 1);
            var write: usize = 0;
            for (updated.behaviors, 0..) |entry, index| {
                if (index == behavior_index) continue;
                next[write] = entry;
                write += 1;
            }
            updated.behaviors = next;
        } else {
            const next_params = try allocator.alloc(BehaviorParamOverride, existing.params.len - 1);
            var write: usize = 0;
            for (existing.params, 0..) |entry, index| {
                if (index == param_index) continue;
                next_params[write] = entry;
                write += 1;
            }
            var next_behaviors = try allocator.alloc(BehaviorOverride, updated.behaviors.len);
            @memcpy(next_behaviors, updated.behaviors);
            next_behaviors[behavior_index] = .{
                .name = existing.name,
                .removed = existing.removed,
                .params = next_params,
            };
            updated.behaviors = next_behaviors;
        }
        if (removed_any) try self.writeOverrideEntry(instance_id, updated);
        return removed_any;
    }

    pub fn setBehaviorRemovedOverride(
        self: *Document,
        instance_id: Id,
        local_id: Id,
        behavior_name: []const u8,
        removed: bool,
    ) !void {
        const allocator = self.arena.allocator();
        var updated = self.currentOverride(instance_id, local_id);
        const behavior_index = findBehaviorOverride(updated.behaviors, behavior_name);
        if (behavior_index) |index| {
            var next = try allocator.alloc(BehaviorOverride, updated.behaviors.len);
            @memcpy(next, updated.behaviors);
            next[index].removed = removed;
            if (!removed and next[index].params.len == 0) {
                var trimmed = try allocator.alloc(BehaviorOverride, updated.behaviors.len - 1);
                var write: usize = 0;
                for (next, 0..) |entry, i| {
                    if (i == index) continue;
                    trimmed[write] = entry;
                    write += 1;
                }
                updated.behaviors = trimmed;
            } else {
                updated.behaviors = next;
            }
        } else if (removed) {
            var next = try allocator.alloc(BehaviorOverride, updated.behaviors.len + 1);
            @memcpy(next[0..updated.behaviors.len], updated.behaviors);
            next[updated.behaviors.len] = .{
                .name = try allocator.dupe(u8, behavior_name),
                .removed = true,
            };
            updated.behaviors = next;
        }
        try self.writeOverrideEntry(instance_id, updated);
    }

    /// Deep-copy an authored instance entry (overrides and added children) from another
    /// document under the same stable instance ID, skipping if already present.
    pub fn cloneInstanceFrom(self: *Document, source: *const Document, source_id: Id) !void {
        if (self.findInstanceConst(source_id) != null) return;
        const original = source.findInstanceConst(source_id) orelse return error.InstanceNotFound;
        _ = try self.ensureInstance(source_id, original.asset_name);
        for (original.overrides) |override| {
            try self.setNodeOverride(source_id, override);
        }
        for (original.additions) |added| {
            try self.addChild(source_id, original.asset_name, added.node);
        }
    }

    pub fn findAddedNodeConst(self: *const Document, instance_id: Id, local_id: Id) ?*const SceneNode {
        const instance = self.findInstanceConst(instance_id) orelse return null;
        for (instance.additions) |*added| {
            if (added.node.id.eql(local_id)) return &added.node;
        }
        return null;
    }

    pub fn findAddedNode(self: *Document, instance_id: Id, local_id: Id) ?*SceneNode {
        const instance = self.findInstanceMut(instance_id) orelse return null;
        for (instance.additions) |*added| {
            if (added.node.id.eql(local_id)) return &added.node;
        }
        return null;
    }

    pub fn addChild(self: *Document, instance_id: Id, asset_name: []const u8, node: SceneNode) !void {
        const allocator = self.arena.allocator();
        _ = try self.ensureInstance(instance_id, asset_name);
        if (self.findAddedNodeConst(instance_id, node.id) != null) return error.DuplicateNodeId;
        const copied = try scene_document.copyNode(allocator, node);
        if (copied.parent) |parent_id| {
            if (parent_id.eql(node.id)) return error.HierarchyCycle;
        }
        const mutable = self.findInstanceMut(instance_id).?;
        const next = try allocator.alloc(AddedNode, mutable.additions.len + 1);
        @memcpy(next[0..mutable.additions.len], mutable.additions);
        next[mutable.additions.len] = .{ .node = copied };
        mutable.additions = next;
    }

    pub fn removeAddedNode(self: *Document, instance_id: Id, local_id: Id) !bool {
        const allocator = self.arena.allocator();
        const instance = self.findInstanceMut(instance_id) orelse return false;
        var remove = try allocator.alloc(bool, instance.additions.len);
        for (instance.additions, 0..) |added, index| {
            remove[index] = added.node.id.eql(local_id);
        }
        var removed_any = false;
        var changed = true;
        while (changed) {
            changed = false;
            for (instance.additions, 0..) |added, index| {
                if (remove[index]) continue;
                if (added.node.parent) |parent_local| {
                    for (instance.additions, 0..) |candidate, candidate_index| {
                        if (remove[candidate_index] and candidate.node.id.eql(parent_local)) {
                            remove[index] = true;
                            changed = true;
                            break;
                        }
                    }
                }
            }
        }
        var kept: usize = 0;
        for (remove) |flag| {
            if (flag) {
                removed_any = true;
            } else {
                kept += 1;
            }
        }
        if (!removed_any) return false;
        const next = try allocator.alloc(AddedNode, kept);
        var write: usize = 0;
        for (instance.additions, 0..) |added, index| {
            if (remove[index]) continue;
            next[write] = added;
            write += 1;
        }
        instance.additions = next;
        self.removeInstanceIfEmpty(instance_id);
        return true;
    }

    pub fn setAddedNodeName(self: *Document, instance_id: Id, local_id: Id, name: []const u8) !bool {
        const node = self.findAddedNode(instance_id, local_id) orelse return false;
        node.name = try self.arena.allocator().dupe(u8, name);
        return true;
    }

    pub fn setAddedNodeTransform(self: *Document, instance_id: Id, local_id: Id, transform: Transform) !bool {
        const node = self.findAddedNode(instance_id, local_id) orelse return false;
        node.transform = transform;
        return true;
    }

    pub fn setAddedNodeVisible(self: *Document, instance_id: Id, local_id: Id, visible: bool) !bool {
        const node = self.findAddedNode(instance_id, local_id) orelse return false;
        node.visible = visible;
        return true;
    }

    pub fn setAddedNodeField(self: *Document, instance_id: Id, local_id: Id, component_name: []const u8, field_name: []const u8, value: Value) !bool {
        const node = self.findAddedNode(instance_id, local_id) orelse return false;
        // Route through a temporary one-node SceneDocument? Simpler mutation in place with
        // arena-owned copies.
        const allocator = self.arena.allocator();
        var component_index: ?usize = null;
        for (node.components, 0..) |comp, index| {
            if (std.mem.eql(u8, comp.name, component_name)) {
                component_index = index;
                break;
            }
        }
        if (component_index == null) {
            const next_components = try allocator.alloc(model.GeneratedComponent, node.components.len + 1);
            @memcpy(next_components[0..node.components.len], node.components);
            const fields = try allocator.alloc(model.FieldValue, 1);
            fields[0] = .{ .name = try allocator.dupe(u8, field_name), .value = try copyValue(allocator, value) };
            next_components[node.components.len] = .{ .name = try allocator.dupe(u8, component_name), .fields = fields };
            node.components = next_components;
            return true;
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
        const next_fields = try allocator.alloc(model.FieldValue, existing.fields.len + @intFromBool(field_index == null));
        for (existing.fields, 0..) |field, i| {
            next_fields[i] = field;
            if (field_index != null and i == field_index.?) {
                next_fields[i] = .{ .name = field.name, .value = try copyValue(allocator, value) };
            }
        }
        if (field_index == null) {
            next_fields[existing.fields.len] = .{ .name = try allocator.dupe(u8, field_name), .value = try copyValue(allocator, value) };
        }
        const next_components = try allocator.alloc(model.GeneratedComponent, node.components.len);
        @memcpy(next_components, node.components);
        next_components[index] = .{ .name = existing.name, .fields = next_fields };
        node.components = next_components;
        return true;
    }

    pub fn clearAddedNodeField(self: *Document, instance_id: Id, local_id: Id, component_name: []const u8, field_name: []const u8) !bool {
        const node = self.findAddedNode(instance_id, local_id) orelse return false;
        const allocator = self.arena.allocator();
        var component_index: ?usize = null;
        for (node.components, 0..) |comp, index| {
            if (std.mem.eql(u8, comp.name, component_name)) {
                component_index = index;
                break;
            }
        }
        const existing_index = component_index orelse return false;
        const existing = node.components[existing_index];
        var field_index: ?usize = null;
        for (existing.fields, 0..) |field, i| {
            if (std.mem.eql(u8, field.name, field_name)) {
                field_index = i;
                break;
            }
        }
        const found_field = field_index orelse return false;
        if (existing.fields.len == 1) {
            const next = try allocator.alloc(model.GeneratedComponent, node.components.len - 1);
            var write: usize = 0;
            for (node.components, 0..) |comp, i| {
                if (i == existing_index) continue;
                next[write] = comp;
                write += 1;
            }
            node.components = next;
            return true;
        }
        const next_fields = try allocator.alloc(model.FieldValue, existing.fields.len - 1);
        var write: usize = 0;
        for (existing.fields, 0..) |field, i| {
            if (i == found_field) continue;
            next_fields[write] = field;
            write += 1;
        }
        const next_components = try allocator.alloc(model.GeneratedComponent, node.components.len);
        @memcpy(next_components, node.components);
        next_components[existing_index] = .{ .name = existing.name, .fields = next_fields };
        node.components = next_components;
        return true;
    }

    pub fn addAddedNodeBehavior(self: *Document, instance_id: Id, local_id: Id, behavior_name: []const u8) !bool {
        const node = self.findAddedNode(instance_id, local_id) orelse return false;
        if (behavior_name.len == 0) return false;
        for (node.behaviors) |existing| {
            if (std.mem.eql(u8, existing.name, behavior_name)) return false;
        }
        const allocator = self.arena.allocator();
        const next = try allocator.alloc(scene_document.BehaviorAttachment, node.behaviors.len + 1);
        @memcpy(next[0..node.behaviors.len], node.behaviors);
        next[node.behaviors.len] = .{ .name = try allocator.dupe(u8, behavior_name) };
        node.behaviors = next;
        return true;
    }

    pub fn removeAddedNodeBehavior(self: *Document, instance_id: Id, local_id: Id, behavior_name: []const u8) !bool {
        const node = self.findAddedNode(instance_id, local_id) orelse return false;
        const allocator = self.arena.allocator();
        var index: ?usize = null;
        for (node.behaviors, 0..) |behavior, i| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) {
                index = i;
                break;
            }
        }
        const found = index orelse return false;
        if (node.behaviors.len == 1) {
            node.behaviors = &.{};
            return true;
        }
        const next = try allocator.alloc(scene_document.BehaviorAttachment, node.behaviors.len - 1);
        var write: usize = 0;
        for (node.behaviors, 0..) |behavior, i| {
            if (i == found) continue;
            next[write] = behavior;
            write += 1;
        }
        node.behaviors = next;
        return true;
    }

    pub fn setAddedNodeBehaviorParam(self: *Document, instance_id: Id, local_id: Id, behavior_name: []const u8, param_name: []const u8, value: ?Value) !bool {
        const node = self.findAddedNode(instance_id, local_id) orelse return false;
        const allocator = self.arena.allocator();
        var behavior_index: ?usize = null;
        for (node.behaviors, 0..) |behavior, i| {
            if (std.mem.eql(u8, behavior.name, behavior_name)) {
                behavior_index = i;
                break;
            }
        }
        const found_behavior = behavior_index orelse return false;
        const existing = node.behaviors[found_behavior];
        var param_index: ?usize = null;
        for (existing.params, 0..) |param, i| {
            if (std.mem.eql(u8, param.name, param_name)) {
                param_index = i;
                break;
            }
        }
        if (value == null) {
            const pi = param_index orelse return false;
            const next_params = try allocator.alloc(scene_document.BehaviorParam, existing.params.len - 1);
            var write: usize = 0;
            for (existing.params, 0..) |param, i| {
                if (i == pi) continue;
                next_params[write] = param;
                write += 1;
            }
            const next_behaviors = try allocator.alloc(scene_document.BehaviorAttachment, node.behaviors.len);
            @memcpy(next_behaviors, node.behaviors);
            next_behaviors[found_behavior] = .{ .name = existing.name, .params = next_params, .data = existing.data };
            node.behaviors = next_behaviors;
            return true;
        }
        const next_params = try allocator.alloc(scene_document.BehaviorParam, existing.params.len + @intFromBool(param_index == null));
        for (existing.params, 0..) |param, i| {
            next_params[i] = param;
            if (param_index != null and i == param_index.?) {
                next_params[i] = .{ .name = param.name, .value = try copyValue(allocator, value.?) };
            }
        }
        if (param_index == null) {
            next_params[existing.params.len] = .{ .name = try allocator.dupe(u8, param_name), .value = try copyValue(allocator, value.?) };
        }
        const next_behaviors = try allocator.alloc(scene_document.BehaviorAttachment, node.behaviors.len);
        @memcpy(next_behaviors, node.behaviors);
        next_behaviors[found_behavior] = .{ .name = existing.name, .params = next_params, .data = existing.data };
        node.behaviors = next_behaviors;
        return true;
    }
};

fn copyValue(allocator: Allocator, value: Value) !Value {
    return switch (value) {
        .f32, .f64, .i64, .u64, .boolean => value,
        .bytes => |bytes| .{ .bytes = try allocator.dupe(u8, bytes) },
    };
}

fn copyFieldOverrides(allocator: Allocator, source: []const FieldOverride) ![]FieldOverride {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(FieldOverride, source.len);
    for (source, 0..) |field, index| {
        result[index] = .{
            .name = try allocator.dupe(u8, field.name),
            .value = try copyValue(allocator, field.value),
        };
    }
    return result;
}

fn copyComponentOverrides(allocator: Allocator, source: []const ComponentOverride) ![]ComponentOverride {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(ComponentOverride, source.len);
    for (source, 0..) |entry, index| {
        result[index] = .{
            .name = try allocator.dupe(u8, entry.name),
            .removed = entry.removed,
            .fields = try copyFieldOverrides(allocator, entry.fields),
        };
    }
    return result;
}

fn copyBehaviorParamOverrides(allocator: Allocator, source: []const BehaviorParamOverride) ![]BehaviorParamOverride {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(BehaviorParamOverride, source.len);
    for (source, 0..) |entry, index| {
        result[index] = .{
            .name = try allocator.dupe(u8, entry.name),
            .value = try copyValue(allocator, entry.value),
        };
    }
    return result;
}

fn copyBehaviorOverrides(allocator: Allocator, source: []const BehaviorOverride) ![]BehaviorOverride {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(BehaviorOverride, source.len);
    for (source, 0..) |entry, index| {
        result[index] = .{
            .name = try allocator.dupe(u8, entry.name),
            .removed = entry.removed,
            .params = try copyBehaviorParamOverrides(allocator, entry.params),
        };
    }
    return result;
}

fn copyNodeOverride(allocator: Allocator, source: NodeOverride) !NodeOverride {
    return .{
        .local_id = source.local_id,
        .transform = source.transform,
        .visible = source.visible,
        .removed = source.removed,
        .components = try copyComponentOverrides(allocator, source.components),
        .behaviors = try copyBehaviorOverrides(allocator, source.behaviors),
    };
}

// ---------------------------------------------------------------------------
// Transform composition
// ---------------------------------------------------------------------------

pub fn composeTransform(a: Transform, b: Transform) Transform {
    const qa = math.Quat.fromEulerDegrees(a.rotation_degrees);
    const qb = math.Quat.fromEulerDegrees(b.rotation_degrees);
    const scaled = [3]f32{
        b.position[0] * a.scale[0],
        b.position[1] * a.scale[1],
        b.position[2] * a.scale[2],
    };
    const rotated = qa.rotate(scaled);
    const rotation = qa.multiply(qb).normalized();
    return .{
        .position = .{
            a.position[0] + rotated[0],
            a.position[1] + rotated[1],
            a.position[2] + rotated[2],
        },
        .rotation_degrees = quatToEulerDegrees(rotation),
        .scale = .{
            a.scale[0] * b.scale[0],
            a.scale[1] * b.scale[1],
            a.scale[2] * b.scale[2],
        },
    };
}

pub fn inverseTransform(a: Transform) Transform {
    const qa = math.Quat.fromEulerDegrees(a.rotation_degrees);
    const qi = (math.Quat{ .x = -qa.x, .y = -qa.y, .z = -qa.z, .w = qa.w }).normalized();
    const negative = [3]f32{ -a.position[0], -a.position[1], -a.position[2] };
    const rotated = qi.rotate(negative);
    return .{
        .position = .{
            safeDivide(rotated[0], a.scale[0]),
            safeDivide(rotated[1], a.scale[1]),
            safeDivide(rotated[2], a.scale[2]),
        },
        .rotation_degrees = quatToEulerDegrees(qi),
        .scale = .{
            safeDivide(1.0, a.scale[0]),
            safeDivide(1.0, a.scale[1]),
            safeDivide(1.0, a.scale[2]),
        },
    };
}

fn safeDivide(value: f32, divisor: f32) f32 {
    if (@abs(divisor) < 0.000001) return if (divisor < 0) -value / 0.000001 else value / 0.000001;
    return value / divisor;
}

/// Convert a quaternion produced by `Quat.fromEulerDegrees` (Y * X * Z order) back to authored
/// Euler degrees. Kept local so the runtime math module stays minimal.
pub fn quatToEulerDegrees(q_in: math.Quat) [3]f32 {
    const q = q_in.normalized();
    const x = q.x;
    const y = q.y;
    const z = q.z;
    const w = q.w;
    const r00 = 1 - 2 * (y * y + z * z);
    const r01 = 2 * (x * y - z * w);
    const r02 = 2 * (x * z + y * w);
    const r10 = 2 * (x * y + z * w);
    const r11 = 1 - 2 * (x * x + z * z);
    const r12 = 2 * (y * z - x * w);
    const r20 = 2 * (x * z - y * w);
    const r21 = 2 * (y * z + x * w);
    const r22 = 1 - 2 * (x * x + y * y);
    const pitch = std.math.asin(std.math.clamp(-r12, -1.0, 1.0));
    var roll: f32 = 0;
    var yaw: f32 = 0;
    if (@abs(r12) < 0.999999) {
        roll = std.math.atan2(r10, r11);
        yaw = std.math.atan2(r02, r22);
    } else {
        // Gimbal lock: fold roll into yaw.
        roll = 0;
        yaw = std.math.atan2(-r20, r00);
    }
    _ = r01;
    _ = r21;
    const factor = 180.0 / std.math.pi;
    return .{ pitch * factor, yaw * factor, roll * factor };
}

// ---------------------------------------------------------------------------
// Source lookup and graph helpers
// ---------------------------------------------------------------------------

pub fn findSource(sources: []const Source, name: []const u8) ?*const Source {
    for (sources) |*source| {
        if (std.mem.eql(u8, source.name, name)) return source;
    }
    return null;
}

pub fn findSourceMut(sources: []Source, name: []const u8) ?*Source {
    for (sources) |*source| {
        if (std.mem.eql(u8, source.name, name)) return source;
    }
    return null;
}

pub fn findSourceIndex(sources: []const Source, name: []const u8) ?usize {
    for (sources, 0..) |source, index| {
        if (std.mem.eql(u8, source.name, name)) return index;
    }
    return null;
}

pub fn sourceRootNode(document: *const SceneDocument) ?*const SceneNode {
    for (document.nodes.items) |*node| {
        if (node.parent == null) return node;
    }
    return null;
}

pub fn hasPrefabInstances(document: *const SceneDocument) bool {
    for (document.nodes.items) |node| {
        if (node.kind == .prefab_instance) return true;
    }
    return false;
}

fn assetGraphReaches(sources: []const Source, from_name: []const u8, target_name: []const u8, depth: usize) bool {
    if (depth > max_nesting_depth) return false;
    if (std.mem.eql(u8, from_name, target_name)) return true;
    const source = findSource(sources, from_name) orelse return false;
    if (source.status != .ok) return false;
    for (source.document.nodes.items) |node| {
        if (node.kind != .prefab_instance) continue;
        const nested = node.prefab_asset orelse continue;
        if (assetGraphReaches(sources, nested, target_name, depth + 1)) return true;
    }
    return false;
}

/// True when instantiating `asset_name` inside a prefab source named `container_name` would
/// create a cycle. Scenes (container_name == null) never form a prefab cycle.
pub fn wouldCreateCycle(sources: []const Source, asset_name: []const u8, container_name: ?[]const u8) bool {
    const container = container_name orelse return false;
    if (std.mem.eql(u8, asset_name, container)) return true;
    return assetGraphReaches(sources, asset_name, container, 0);
}

// ---------------------------------------------------------------------------
// Expansion
// ---------------------------------------------------------------------------

pub const ExpandedNode = struct {
    instance_root_id: ?Id = null,
    local_id: ?Id = null,
    added: bool = false,
    is_root: bool = false,
    source_name: []const u8 = "",
    unresolved: bool = false,
    diagnostic: []const u8 = "",
};

pub const Diagnostic = struct {
    owner_root_id: ?Id = null,
    prefab_name: []const u8 = "",
    local_id: ?Id = null,
    severity: DiagnosticSeverity = .error_issue,
    message: []const u8 = "",
};

pub const Expanded = struct {
    arena: std.heap.ArenaAllocator,
    document: SceneDocument,
    meta: []ExpandedNode = &.{},
    diagnostics: []Diagnostic = &.{},

    pub fn deinit(self: *Expanded) void {
        self.document.deinit();
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn metaForIndex(self: *const Expanded, index: usize) ?ExpandedNode {
        if (index >= self.meta.len) return null;
        return self.meta[index];
    }

    pub fn metaForRuntime(self: *const Expanded, runtime_id: Id) ?ExpandedNode {
        for (self.document.nodes.items, 0..) |node, index| {
            if (!node.id.eql(runtime_id)) continue;
            return self.metaForIndex(index);
        }
        return null;
    }
};

const EmitState = struct {
    meta_arena: Allocator,
    temp: Allocator,
    expanded: *SceneDocument,
    meta: *ArrayList(ExpandedNode),
    diagnostics: *ArrayList(Diagnostic),
    sources: []const Source,
    active: ArrayList([]const u8) = .empty,

    fn pushDiagnostic(
        self: *EmitState,
        owner_root_id: ?Id,
        prefab_name: []const u8,
        local_id: ?Id,
        severity: DiagnosticSeverity,
        comptime fmt: []const u8,
        args: anytype,
    ) void {
        const message = std.fmt.allocPrint(self.meta_arena, fmt, args) catch return;
        const prefab_copy = self.meta_arena.dupe(u8, prefab_name) catch "";
        self.diagnostics.append(self.meta_arena, .{
            .owner_root_id = owner_root_id,
            .prefab_name = prefab_copy,
            .local_id = local_id,
            .severity = severity,
            .message = message,
        }) catch {};
    }
};

fn runtimeIdForLocal(expanded: *SceneDocument, root_runtime_id: Id, local_id: Id, root_local_id: Id) Id {
    if (local_id.eql(root_local_id)) return root_runtime_id;
    const hex = local_id.toHex();
    var candidate = Id.derive(root_runtime_id, &hex);
    if (expanded.findNodeConst(candidate) == null) return candidate;
    var buffer: [48]u8 = undefined;
    const label = std.fmt.bufPrint(&buffer, "prefab:{s}", .{&hex}) catch &hex;
    candidate = Id.derive(root_runtime_id, label);
    return candidate;
}

fn resolveComponents(
    temp: Allocator,
    source_components: []const model.GeneratedComponent,
    override_components: []const ComponentOverride,
) ![]model.GeneratedComponent {
    var list: ArrayList(model.GeneratedComponent) = .empty;
    for (source_components) |component| {
        var removed = false;
        var matched_override: ?*const ComponentOverride = null;
        for (override_components) |*entry| {
            if (!std.mem.eql(u8, entry.name, component.name)) continue;
            removed = entry.removed;
            matched_override = entry;
            break;
        }
        if (removed) continue;
        var fields: ArrayList(model.FieldValue) = .empty;
        for (component.fields) |field| {
            var value = try copyTempValue(temp, field.value);
            if (matched_override) |override| {
                for (override.fields) |field_override| {
                    if (std.mem.eql(u8, field_override.name, field.name)) {
                        value = try copyTempValue(temp, field_override.value);
                        break;
                    }
                }
            }
            try fields.append(temp, .{
                .name = try temp.dupe(u8, field.name),
                .value = value,
            });
        }
        if (matched_override) |override| {
            for (override.fields) |field_override| {
                var exists = false;
                for (fields.items) |field| {
                    if (std.mem.eql(u8, field.name, field_override.name)) {
                        exists = true;
                        break;
                    }
                }
                if (exists) continue;
                try fields.append(temp, .{
                    .name = try temp.dupe(u8, field_override.name),
                    .value = try copyTempValue(temp, field_override.value),
                });
            }
        }
        try list.append(temp, .{
            .name = try temp.dupe(u8, component.name),
            .fields = try fields.toOwnedSlice(temp),
        });
    }
    if (override_components.len != 0) {
        for (override_components) |override| {
            if (override.removed) continue;
            var exists = false;
            for (list.items) |component| {
                if (std.mem.eql(u8, component.name, override.name)) {
                    exists = true;
                    break;
                }
            }
            if (exists) continue;
            var fields: ArrayList(model.FieldValue) = .empty;
            for (override.fields) |field_override| {
                try fields.append(temp, .{
                    .name = try temp.dupe(u8, field_override.name),
                    .value = try copyTempValue(temp, field_override.value),
                });
            }
            try list.append(temp, .{
                .name = try temp.dupe(u8, override.name),
                .fields = try fields.toOwnedSlice(temp),
            });
        }
    }
    return list.toOwnedSlice(temp);
}

fn resolveBehaviors(
    temp: Allocator,
    source_behaviors: []const scene_document.BehaviorAttachment,
    override_behaviors: []const BehaviorOverride,
) ![]scene_document.BehaviorAttachment {
    var list: ArrayList(scene_document.BehaviorAttachment) = .empty;
    for (source_behaviors) |behavior| {
        var removed = false;
        var matched_override: ?*const BehaviorOverride = null;
        for (override_behaviors) |*override| {
            if (!std.mem.eql(u8, override.name, behavior.name)) continue;
            removed = override.removed;
            matched_override = override;
            break;
        }
        if (removed) continue;
        var params: ArrayList(scene_document.BehaviorParam) = .empty;
        for (behavior.params) |param| {
            var value = try copyTempValue(temp, param.value);
            if (matched_override) |override| {
                for (override.params) |param_override| {
                    if (std.mem.eql(u8, param_override.name, param.name)) {
                        value = try copyTempValue(temp, param_override.value);
                        break;
                    }
                }
            }
            try params.append(temp, .{ .name = try temp.dupe(u8, param.name), .value = value });
        }
        if (matched_override) |override| {
            for (override.params) |param_override| {
                var exists = false;
                for (params.items) |param| {
                    if (std.mem.eql(u8, param.name, param_override.name)) {
                        exists = true;
                        break;
                    }
                }
                if (exists) continue;
                try params.append(temp, .{
                    .name = try temp.dupe(u8, param_override.name),
                    .value = try copyTempValue(temp, param_override.value),
                });
            }
        }
        var data: ArrayList(scene_document.BehaviorParam) = .empty;
        for (behavior.data) |entry| {
            try data.append(temp, .{
                .name = try temp.dupe(u8, entry.name),
                .value = try copyTempValue(temp, entry.value),
            });
        }
        try list.append(temp, .{
            .name = try temp.dupe(u8, behavior.name),
            .params = try params.toOwnedSlice(temp),
            .data = try data.toOwnedSlice(temp),
        });
    }
    if (override_behaviors.len != 0) {
        for (override_behaviors) |override| {
            if (override.removed) continue;
            var exists = false;
            for (list.items) |behavior| {
                if (std.mem.eql(u8, behavior.name, override.name)) {
                    exists = true;
                    break;
                }
            }
            if (exists) continue;
            var params: ArrayList(scene_document.BehaviorParam) = .empty;
            for (override.params) |param_override| {
                try params.append(temp, .{
                    .name = try temp.dupe(u8, param_override.name),
                    .value = try copyTempValue(temp, param_override.value),
                });
            }
            try list.append(temp, .{
                .name = try temp.dupe(u8, override.name),
                .params = try params.toOwnedSlice(temp),
            });
        }
    }
    return list.toOwnedSlice(temp);
}

fn copyTempValue(temp: Allocator, value: Value) !Value {
    return switch (value) {
        .bytes => |bytes| .{ .bytes = try temp.dupe(u8, bytes) },
        else => value,
    };
}

fn appendExpandedNode(
    st: *EmitState,
    node: SceneNode,
    meta: ExpandedNode,
) !void {
    try st.expanded.insertNode(st.expanded.nodes.items.len, node);
    try st.meta.append(st.meta_arena, meta);
}

fn emitPlaceholder(
    st: *EmitState,
    owner_root_id: Id,
    runtime_id: Id,
    parent_runtime_id: ?Id,
    instance_node: SceneNode,
    placement: Transform,
    prefab_name: []const u8,
    local_id: ?Id,
    message: []const u8,
) !void {
    const node = SceneNode{
        .id = runtime_id,
        .parent = parent_runtime_id,
        .name = instance_node.name,
        .kind = .group,
        .visible = instance_node.visible,
        .locked = instance_node.locked,
        .transform = placement,
    };
    try appendExpandedNode(st, node, .{
        .instance_root_id = owner_root_id,
        .local_id = local_id,
        .is_root = runtime_id.eql(owner_root_id),
        .source_name = try st.meta_arena.dupe(u8, prefab_name),
        .unresolved = true,
        .diagnostic = message,
    });
}

fn cloneSourceModelInstance(
    st: *EmitState,
    source_document: *const SceneDocument,
    source_instance_id: Id,
    runtime_id: Id,
) !Id {
    const hex = source_instance_id.toHex();
    const new_id = Id.derive(runtime_id, &hex);
    try st.expanded.models.cloneInstanceFrom(&source_document.models, source_instance_id, new_id);
    return new_id;
}

fn copyNodeForPrefab(
    st: *EmitState,
    source_node: SceneNode,
    runtime_id: Id,
    parent_runtime_id: ?Id,
    world_transform: Transform,
    source_document: *const SceneDocument,
    override: ?*const NodeOverride,
    remap_models: bool,
) !SceneNode {
    var node = source_node;
    node.id = runtime_id;
    node.parent = parent_runtime_id;
    node.transform = world_transform;
    if (override) |entry| {
        if (entry.visible) |visible| node.visible = visible;
    }
    node.components = try resolveComponents(st.temp, source_node.components, if (override) |entry| entry.components else &.{});
    node.behaviors = try resolveBehaviors(st.temp, source_node.behaviors, if (override) |entry| entry.behaviors else &.{});
    if (remap_models and node.kind == .model_instance) {
        if (node.model_instance) |model_instance_id| {
            node.model_instance = try cloneSourceModelInstance(st, source_document, model_instance_id, runtime_id);
        }
    }
    return node;
}

const OverrideLookup = struct {
    instance: ?*const Instance,

    fn find(self: OverrideLookup, local_id: Id) ?*const NodeOverride {
        const instance = self.instance orelse return null;
        for (instance.overrides) |*override| {
            if (override.local_id.eql(local_id)) return override;
        }
        return null;
    }
};

fn emitPrefabTree(
    st: *EmitState,
    owner_root_id: Id,
    asset_name: []const u8,
    source: *const Source,
    instance_node: SceneNode,
    runtime_root_id: Id,
    parent_runtime_id: ?Id,
    placement: Transform,
    instance_doc: ?*const Document,
    doc_instance_id: Id,
    depth: usize,
) anyerror!void {
    const root_local = sourceRootNode(&source.document) orelse {
        st.pushDiagnostic(owner_root_id, asset_name, null, .error_issue, "prefab '{s}' source has no root node", .{asset_name});
        const message = std.fmt.allocPrint(st.meta_arena, "prefab '{s}' has no root node", .{asset_name}) catch "prefab source invalid";
        try emitPlaceholder(st, owner_root_id, runtime_root_id, parent_runtime_id, instance_node, placement, asset_name, null, message);
        return;
    };
    const instance_data: ?*const Instance = if (instance_doc) |doc| doc.findInstanceConst(doc_instance_id) else null;
    const lookup = OverrideLookup{ .instance = instance_data };
    const root_override = lookup.find(root_local.id);
    const root_local_transform = if (root_override) |entry| entry.transform orelse root_local.transform else root_local.transform;
    const effective_placement = composeTransform(placement, root_local_transform);
    const root_removed = if (root_override) |entry| entry.removed else false;
    if (root_removed) {
        st.pushDiagnostic(owner_root_id, asset_name, root_local.id, .warning, "prefab instance '{s}' root is removed by an override", .{instance_node.name});
        return;
    }

    // Root takes the scene instance node's name/parent/locked, and source root's resolved
    // component/behavior data.
    var root_node = try copyNodeForPrefab(
        st,
        root_local.*,
        runtime_root_id,
        parent_runtime_id,
        effective_placement,
        &source.document,
        root_override,
        true,
    );
    root_node.name = try st.meta_arena.dupe(u8, instance_node.name);
    root_node.visible = instance_node.visible and root_node.visible;
    root_node.locked = instance_node.locked;
    root_node.parent = parent_runtime_id;
    root_node.prefab_asset = null;
    if (root_node.kind == .prefab_instance) {
        root_node.kind = .group;
    }
    try appendExpandedNode(st, root_node, .{
        .instance_root_id = owner_root_id,
        .local_id = root_local.id,
        .is_root = true,
        .source_name = try st.meta_arena.dupe(u8, asset_name),
    });

    var matched = std.AutoHashMapUnmanaged([16]u8, void){};
    defer matched.deinit(st.temp);
    try matched.put(st.temp, root_local.id.bytes, {});
    var runtime_ids = std.AutoHashMapUnmanaged([16]u8, Id){};
    defer runtime_ids.deinit(st.temp);
    try runtime_ids.put(st.temp, root_local.id.bytes, runtime_root_id);
    var removed_ids = std.AutoHashMapUnmanaged([16]u8, void){};
    defer removed_ids.deinit(st.temp);

    try emitSourceChildren(
        st,
        owner_root_id,
        asset_name,
        source,
        instance_doc,
        doc_instance_id,
        lookup,
        effective_placement,
        root_local.id,
        runtime_root_id,
        root_local.id,
        runtime_root_id,
        depth,
        &matched,
        &runtime_ids,
        &removed_ids,
    );

    if (instance_data) |data| {
        for (data.overrides) |override| {
            if (!matched.contains(override.local_id.bytes)) {
                const hex = override.local_id.toHex();
                st.pushDiagnostic(owner_root_id, asset_name, override.local_id, .warning, "override for missing prefab node {s} is preserved", .{&hex});
            }
        }
        try emitAddedChildren(
            st,
            owner_root_id,
            asset_name,
            data,
            &source.document,
            effective_placement,
            root_local.id,
            runtime_root_id,
            runtime_root_id,
            &runtime_ids,
            &removed_ids,
            &matched,
        );
    }
}

fn markRemovedSubtree(
    st: *EmitState,
    source: *const Source,
    root_local_id: Id,
    matched: *std.AutoHashMapUnmanaged([16]u8, void),
    removed_ids: *std.AutoHashMapUnmanaged([16]u8, void),
) !void {
    try matched.put(st.temp, root_local_id.bytes, {});
    try removed_ids.put(st.temp, root_local_id.bytes, {});
    for (source.document.nodes.items) |node| {
        const parent = node.parent orelse continue;
        if (parent.eql(root_local_id)) {
            try markRemovedSubtree(st, source, node.id, matched, removed_ids);
        }
    }
}

fn emitSourceChildren(
    st: *EmitState,
    owner_root_id: Id,
    asset_name: []const u8,
    source: *const Source,
    instance_doc: ?*const Document,
    doc_instance_id: Id,
    lookup: OverrideLookup,
    effective_placement: Transform,
    root_local_id: Id,
    root_runtime_id: Id,
    parent_local_id: Id,
    parent_runtime_id: Id,
    depth: usize,
    matched: *std.AutoHashMapUnmanaged([16]u8, void),
    runtime_ids: *std.AutoHashMapUnmanaged([16]u8, Id),
    removed_ids: *std.AutoHashMapUnmanaged([16]u8, void),
) anyerror!void {
    for (source.document.nodes.items) |source_node| {
        if (source_node.id.eql(root_local_id)) continue;
        const node_parent_local = source_node.parent orelse root_local_id;
        if (!node_parent_local.eql(parent_local_id)) continue;
        try matched.put(st.temp, source_node.id.bytes, {});
        const override = lookup.find(source_node.id);
        if (override) |entry| {
            if (entry.removed) {
                try markRemovedSubtree(st, source, source_node.id, matched, removed_ids);
                continue;
            }
        } else if (removed_ids.contains(source_node.id.bytes)) {
            continue;
        }
        const local_transform = if (override) |entry| entry.transform orelse source_node.transform else source_node.transform;
        const world = composeTransform(effective_placement, local_transform);
        const runtime_id = runtimeIdForLocal(st.expanded, root_runtime_id, source_node.id, root_local_id);
        try runtime_ids.put(st.temp, source_node.id.bytes, runtime_id);

        if (source_node.kind == .prefab_instance) {
            const nested_asset = source_node.prefab_asset orelse "";
            const nested_placement = world;
            var nested_node = source_node;
            nested_node.name = try st.meta_arena.dupe(u8, source_node.name);
            if (override) |entry| {
                if (entry.visible) |visible| nested_node.visible = visible;
            }
            try emitPrefabInstanceInner(
                st,
                owner_root_id,
                nested_asset,
                nested_node,
                runtime_id,
                parent_runtime_id,
                nested_placement,
                &source.document.prefabs,
                source_node.id,
                depth + 1,
            );
            try emitSourceChildren(
                st,
                owner_root_id,
                asset_name,
                source,
                instance_doc,
                doc_instance_id,
                lookup,
                effective_placement,
                root_local_id,
                root_runtime_id,
                source_node.id,
                runtime_id,
                depth,
                matched,
                runtime_ids,
                removed_ids,
            );
            continue;
        }

        var node = try copyNodeForPrefab(st, source_node, runtime_id, parent_runtime_id, world, &source.document, override, true);
        node.name = try st.meta_arena.dupe(u8, source_node.name);
        try appendExpandedNode(st, node, .{
            .instance_root_id = owner_root_id,
            .local_id = source_node.id,
            .source_name = try st.meta_arena.dupe(u8, asset_name),
        });
        try emitSourceChildren(
            st,
            owner_root_id,
            asset_name,
            source,
            instance_doc,
            doc_instance_id,
            lookup,
            effective_placement,
            root_local_id,
            root_runtime_id,
            source_node.id,
            runtime_id,
            depth,
            matched,
            runtime_ids,
            removed_ids,
        );
    }
}

fn emitAddedChildren(
    st: *EmitState,
    owner_root_id: Id,
    asset_name: []const u8,
    instance: *const Instance,
    source_document: *const SceneDocument,
    effective_placement: Transform,
    root_local_id: Id,
    root_runtime_id: Id,
    parent_runtime_id: Id,
    runtime_ids: *std.AutoHashMapUnmanaged([16]u8, Id),
    removed_ids: *std.AutoHashMapUnmanaged([16]u8, void),
    matched: *std.AutoHashMapUnmanaged([16]u8, void),
) !void {
    // Emit added nodes parent-first; iterate until fixed point for authoring order tolerance.
    var emitted = std.AutoHashMapUnmanaged([16]u8, void){};
    defer emitted.deinit(st.temp);
    var progress = true;
    while (progress) {
        progress = false;
        for (instance.additions) |added| {
            if (emitted.contains(added.node.id.bytes)) continue;
            const parent_local = added.node.parent orelse root_local_id;
            const parent_runtime = runtime_ids.get(parent_local.bytes) orelse continue;
            if (removed_ids.contains(parent_local.bytes)) {
                try emitted.put(st.temp, added.node.id.bytes, {});
                progress = true;
                continue;
            }
            const hex = added.node.id.toHex();
            const derive_label = st.meta_arena.dupe(u8, &hex) catch continue;
            var runtime_id = Id.derive(root_runtime_id, derive_label);
            if (st.expanded.findNodeConst(runtime_id) != null) {
                var buffer: [64]u8 = undefined;
                const label = std.fmt.bufPrint(&buffer, "added:{s}", .{&hex}) catch derive_label;
                runtime_id = Id.derive(root_runtime_id, label);
            }
            try runtime_ids.put(st.temp, added.node.id.bytes, runtime_id);
            try emitted.put(st.temp, added.node.id.bytes, {});
            const world = composeTransform(effective_placement, added.node.transform);
            var node = try copyNodeForPrefab(st, added.node, runtime_id, parent_runtime, world, source_document, null, false);
            node.name = try st.meta_arena.dupe(u8, added.node.name);
            try appendExpandedNode(st, node, .{
                .instance_root_id = owner_root_id,
                .local_id = added.node.id,
                .added = true,
                .source_name = try st.meta_arena.dupe(u8, asset_name),
            });
            try matched.put(st.temp, added.node.id.bytes, {});
            progress = true;
        }
    }
    for (instance.additions) |added| {
        if (emitted.contains(added.node.id.bytes)) continue;
        const hex = added.node.id.toHex();
        st.pushDiagnostic(owner_root_id, asset_name, added.node.id, .warning, "added child {s} has a missing parent and is skipped", .{&hex});
    }
    _ = parent_runtime_id;
}

fn emitPrefabInstanceInner(
    st: *EmitState,
    owner_root_id: Id,
    asset_name: []const u8,
    instance_node: SceneNode,
    runtime_root_id: Id,
    parent_runtime_id: ?Id,
    placement: Transform,
    instance_doc: *const Document,
    doc_instance_id: Id,
    depth: usize,
) anyerror!void {
    if (depth > max_nesting_depth) {
        const message = std.fmt.allocPrint(st.meta_arena, "prefab nesting exceeds depth limit at '{s}'", .{asset_name}) catch "prefab nesting too deep";
        st.pushDiagnostic(owner_root_id, asset_name, null, .error_issue, "{s}", .{message});
        try emitPlaceholder(st, owner_root_id, runtime_root_id, parent_runtime_id, instance_node, placement, asset_name, null, message);
        return;
    }
    for (st.active.items) |active_name| {
        if (std.mem.eql(u8, active_name, asset_name)) {
            var chain_buffer: ArrayList(u8) = .empty;
            defer chain_buffer.deinit(st.temp);
            for (st.active.items) |name| {
                if (chain_buffer.items.len != 0) chain_buffer.appendSlice(st.temp, " -> ") catch {};
                chain_buffer.appendSlice(st.temp, name) catch {};
            }
            chain_buffer.appendSlice(st.temp, " -> ") catch {};
            chain_buffer.appendSlice(st.temp, asset_name) catch {};
            const message = std.fmt.allocPrint(st.meta_arena, "prefab cycle detected: {s}", .{chain_buffer.items}) catch "prefab cycle detected";
            st.pushDiagnostic(owner_root_id, asset_name, null, .error_issue, "{s}", .{message});
            try emitPlaceholder(st, owner_root_id, runtime_root_id, parent_runtime_id, instance_node, placement, asset_name, null, message);
            return;
        }
    }
    const source = findSource(st.sources, asset_name) orelse {
        const message = std.fmt.allocPrint(st.meta_arena, "prefab asset '{s}' is missing", .{asset_name}) catch "prefab asset missing";
        st.pushDiagnostic(owner_root_id, asset_name, null, .error_issue, "{s}", .{message});
        try emitPlaceholder(st, owner_root_id, runtime_root_id, parent_runtime_id, instance_node, placement, asset_name, null, message);
        return;
    };
    if (source.status != .ok) {
        const reason: []const u8 = if (source.status == .missing) "missing" else "malformed";
        const diagnostic: []const u8 = if (source.diagnostic.len > 0) source.diagnostic else reason;
        const message = std.fmt.allocPrint(st.meta_arena, "prefab asset '{s}' is {s}: {s}", .{ asset_name, reason, diagnostic }) catch "prefab asset unavailable";
        st.pushDiagnostic(owner_root_id, asset_name, null, .error_issue, "{s}", .{message});
        try emitPlaceholder(st, owner_root_id, runtime_root_id, parent_runtime_id, instance_node, placement, asset_name, null, message);
        return;
    }
    try st.active.append(st.temp, source.name);
    defer _ = st.active.pop();
    try emitPrefabTree(
        st,
        owner_root_id,
        asset_name,
        source,
        instance_node,
        runtime_root_id,
        parent_runtime_id,
        placement,
        instance_doc,
        doc_instance_id,
        depth,
    );
}

/// Expand a scene document into ordinary nodes, applying prefab overrides and nesting.
/// Diagnostics are retained in the returned value for validation and editor callouts.
pub fn expand(
    backing: Allocator,
    document: *const SceneDocument,
    sources: []const Source,
    definitions: []const model.Definition,
) !Expanded {
    _ = definitions;
    var meta_arena = std.heap.ArenaAllocator.init(backing);
    errdefer meta_arena.deinit();
    const meta_allocator = meta_arena.allocator();
    var expanded_document = SceneDocument.init(backing);
    errdefer expanded_document.deinit();
    expanded_document.name = expanded_document.arena.allocator().dupe(u8, document.name) catch "";
    if (document.reference) |reference| {
        var copy = reference;
        copy.asset_path = expanded_document.arena.allocator().dupe(u8, reference.asset_path) catch "";
        expanded_document.reference = copy;
    }
    var meta: ArrayList(ExpandedNode) = .empty;
    var diagnostics: ArrayList(Diagnostic) = .empty;
    var temp_arena = std.heap.ArenaAllocator.init(backing);
    defer temp_arena.deinit();
    var state = EmitState{
        .meta_arena = meta_allocator,
        .temp = temp_arena.allocator(),
        .expanded = &expanded_document,
        .meta = &meta,
        .diagnostics = &diagnostics,
        .sources = sources,
    };
    // Scene-level model instances referenced by ordinary nodes are cloned under their original
    // IDs into the expanded document's embedded model document.
    for (document.nodes.items) |node| {
        if (node.kind == .model_instance) {
            if (node.model_instance) |instance_id| {
                if (expanded_document.models.findInstanceConst(instance_id) == null) {
                    if (document.models.findInstanceConst(instance_id) != null) {
                        try expanded_document.models.cloneInstanceFrom(&document.models, instance_id, instance_id);
                    }
                }
            }
        }
    }
    for (document.nodes.items) |node| {
        if (node.kind != .prefab_instance) {
            var copy = try copyNodeForPrefab(&state, node, node.id, node.parent, node.transform, document, null, false);
            copy.name = try meta_allocator.dupe(u8, node.name);
            if (node.script) |script_name| copy.script = try meta_allocator.dupe(u8, script_name);
            if (node.tilemap_asset) |asset| copy.tilemap_asset = try meta_allocator.dupe(u8, asset);
            copy.locked = node.locked;
            copy.visible = node.visible;
            try appendExpandedNode(&state, copy, .{});
            continue;
        }
        const asset_name = node.prefab_asset orelse "";
        if (asset_name.len == 0) {
            const message = "prefab instance has no prefab asset reference";
            state.pushDiagnostic(node.id, "", null, .error_issue, "{s}", .{message});
            try emitPlaceholder(&state, node.id, node.id, node.parent, node, node.transform, "", null, message);
            continue;
        }
        try emitPrefabInstanceInner(
            &state,
            node.id,
            asset_name,
            node,
            node.id,
            node.parent,
            node.transform,
            &document.prefabs,
            node.id,
            0,
        );
    }

    const meta_slice = try meta_allocator.dupe(ExpandedNode, meta.items);
    const diagnostics_slice = try meta_allocator.dupe(Diagnostic, diagnostics.items);
    // meta was built in meta_arena; dupe keeps ownership simple in case of growth.
    if (meta.items.len != 0) {
        // Items themselves reference strings in meta_arena; fine.
    }
    return .{
        .arena = meta_arena,
        .document = expanded_document,
        .meta = meta_slice,
        .diagnostics = diagnostics_slice,
    };
}

/// Convenience wrapper for callers that only need the effective runtime document. The returned
/// document owns copied nodes and cloned embedded model instances.
pub fn expandDocument(
    backing: Allocator,
    document: *const SceneDocument,
    sources: []const Source,
    definitions: []const model.Definition,
) !SceneDocument {
    var expanded = try expand(backing, document, sources, definitions);
    // Move the document out and discard metadata arena.
    const result = expanded.document;
    expanded.document = SceneDocument.init(backing);
    expanded.deinit();
    return result;
}

// ---------------------------------------------------------------------------
// Override summaries and source application
// ---------------------------------------------------------------------------

pub const OverrideSummary = struct {
    local_id: Id,
    local_name: []const u8,
    label: []const u8,
    orphan: bool = false,
    kind: enum {
        transform,
        visible,
        removed,
        component_field,
        component_removed,
        behavior_param,
        behavior_removed,
        added_child,
    },
    component_name: []const u8 = "",
    field_name: []const u8 = "",
    behavior_name: []const u8 = "",
    param_name: []const u8 = "",
};

fn formatValueText(arena: Allocator, value: Value) []const u8 {
    return switch (value) {
        .f32 => |number| std.fmt.allocPrint(arena, "{d}", .{number}) catch "",
        .f64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}) catch "",
        .i64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}) catch "",
        .u64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}) catch "",
        .boolean => |flag| if (flag) "true" else "false",
        .bytes => |bytes| bytes,
    };
}

fn sourceNodeExists(document: *const SceneDocument, local_id: Id) ?*const SceneNode {
    return document.findNodeConst(local_id);
}

pub fn collectOverrideSummaries(
    arena: Allocator,
    document: *const SceneDocument,
    sources: []const Source,
    instance_node_id: Id,
    asset_name: []const u8,
) ![]OverrideSummary {
    const instance_data = document.prefabs.findInstanceConst(instance_node_id);
    var list: ArrayList(OverrideSummary) = .empty;
    const source = findSource(sources, asset_name);
    const source_document: ?*const SceneDocument = if (source) |entry| if (entry.status == .ok) &entry.document else null else null;
    if (instance_data) |data| {
        for (data.overrides) |override| {
            const source_node = if (source_document) |doc| sourceNodeExists(doc, override.local_id) else null;
            const local_name: []const u8 = if (source_node) |node| node.name else "(missing node)";
            if (override.transform) |transform| {
                try list.append(arena, .{
                    .local_id = override.local_id,
                    .local_name = local_name,
                    .label = try std.fmt.allocPrint(arena, "Transform ({d:.2}, {d:.2}, {d:.2})", .{
                        transform.position[0], transform.position[1], transform.position[2],
                    }),
                    .orphan = source_node == null,
                    .kind = .transform,
                });
            }
            if (override.visible) |visible| {
                try list.append(arena, .{
                    .local_id = override.local_id,
                    .local_name = local_name,
                    .label = try std.fmt.allocPrint(arena, "Visible = {s}", .{if (visible) "true" else "false"}),
                    .orphan = source_node == null,
                    .kind = .visible,
                });
            }
            if (override.removed) {
                try list.append(arena, .{
                    .local_id = override.local_id,
                    .local_name = local_name,
                    .label = "Removed from instance",
                    .orphan = source_node == null,
                    .kind = .removed,
                });
            }
            for (override.components) |component| {
                const component_exists = if (source_node) |node| blk: {
                    for (node.components) |existing| {
                        if (std.mem.eql(u8, existing.name, component.name)) break :blk true;
                    }
                    break :blk false;
                } else false;
                if (component.removed) {
                    const label = try std.fmt.allocPrint(arena, "Remove component {s}", .{component.name});
                    try list.append(arena, .{
                        .local_id = override.local_id,
                        .local_name = local_name,
                        .label = label,
                        .orphan = source_node == null or !component_exists,
                        .kind = .component_removed,
                        .component_name = try arena.dupe(u8, component.name),
                    });
                }
                for (component.fields) |field| {
                    const field_exists = if (source_node) |node| blk: {
                        for (node.components) |existing| {
                            if (!std.mem.eql(u8, existing.name, component.name)) continue;
                            for (existing.fields) |existing_field| {
                                if (std.mem.eql(u8, existing_field.name, field.name)) break :blk true;
                            }
                        }
                        break :blk false;
                    } else false;
                    const value_text = formatValueText(arena, field.value);
                    try list.append(arena, .{
                        .local_id = override.local_id,
                        .local_name = local_name,
                        .label = try std.fmt.allocPrint(arena, "{s}.{s} = {s}", .{ component.name, field.name, value_text }),
                        .orphan = source_node == null or !field_exists,
                        .kind = .component_field,
                        .component_name = try arena.dupe(u8, component.name),
                        .field_name = try arena.dupe(u8, field.name),
                    });
                }
            }
            for (override.behaviors) |behavior| {
                const behavior_exists = if (source_node) |node| blk: {
                    for (node.behaviors) |existing| {
                        if (std.mem.eql(u8, existing.name, behavior.name)) break :blk true;
                    }
                    break :blk false;
                } else false;
                if (behavior.removed) {
                    const label = try std.fmt.allocPrint(arena, "Remove behavior {s}", .{behavior.name});
                    try list.append(arena, .{
                        .local_id = override.local_id,
                        .local_name = local_name,
                        .label = label,
                        .orphan = source_node == null or !behavior_exists,
                        .kind = .behavior_removed,
                        .behavior_name = try arena.dupe(u8, behavior.name),
                    });
                }
                for (behavior.params) |param| {
                    const value_text = formatValueText(arena, param.value);
                    try list.append(arena, .{
                        .local_id = override.local_id,
                        .local_name = local_name,
                        .label = try std.fmt.allocPrint(arena, "{s}.{s} = {s}", .{ behavior.name, param.name, value_text }),
                        .orphan = source_node == null or !behavior_exists,
                        .kind = .behavior_param,
                        .behavior_name = try arena.dupe(u8, behavior.name),
                        .param_name = try arena.dupe(u8, param.name),
                    });
                }
            }
        }
        for (data.additions) |added| {
            try list.append(arena, .{
                .local_id = added.node.id,
                .local_name = added.node.name,
                .label = try std.fmt.allocPrint(arena, "Added child {s}", .{added.node.name}),
                .kind = .added_child,
            });
        }
    }
    return list.toOwnedSlice(arena);
}

/// Write one node override (or all overrides for the instance when `local_filter` is null)
/// into the prefab source and remove the applied override entries from the instance document.
/// Returns the number of overrides applied. Orphan overrides are left in place.
pub fn applyOverridesToSource(
    source_document: *SceneDocument,
    instance_doc: *Document,
    instance_id: Id,
    local_filter: ?Id,
) !usize {
    const data = instance_doc.findInstanceConst(instance_id) orelse return 0;
    // Copy override keys first because clearing mutates the document.
    var applied_ids: ArrayList(Id) = .empty;
    defer applied_ids.deinit(std.heap.page_allocator);
    var applied_count: usize = 0;
    for (data.overrides) |override| {
        if (local_filter) |filter| {
            if (!override.local_id.eql(filter)) continue;
        }
        const node = source_document.findNode(override.local_id) orelse continue;
        _ = node;
        if (override.removed) {
            _ = source_document.removeNode(override.local_id);
            try applied_ids.append(std.heap.page_allocator, override.local_id);
            applied_count += 1;
            continue;
        }
        if (override.transform) |transform| {
            try source_document.setNodeTransform(override.local_id, transform);
        }
        if (override.visible) |visible| {
            try source_document.setNodeVisible(override.local_id, visible);
        }
        for (override.components) |component| {
            if (component.removed) {
                _ = try source_document.removeNodeComponent(override.local_id, component.name);
                continue;
            }
            for (component.fields) |field| {
                try source_document.setNodeField(override.local_id, component.name, field.name, field.value);
            }
        }
        var keep_override = false;
        for (override.behaviors) |behavior| {
            if (behavior.removed) {
                _ = try source_document.removeNodeBehavior(override.local_id, behavior.name);
                continue;
            }
            if (source_document.findBehaviorConst(override.local_id, behavior.name) == null) {
                keep_override = true;
                continue;
            }
            for (behavior.params) |param| {
                _ = source_document.setNodeBehaviorParam(override.local_id, behavior.name, param.name, param.value) catch {
                    keep_override = true;
                };
            }
        }
        if (keep_override) {
            applied_count += 1;
            continue;
        }
        try applied_ids.append(std.heap.page_allocator, override.local_id);
        applied_count += 1;
    }
    for (applied_ids.items) |local_id| {
        _ = instance_doc.clearNodeOverride(instance_id, local_id);
    }
    instance_doc.removeInstanceIfEmpty(instance_id);
    return applied_count;
}

/// Copy a resolved expanded subtree into ordinary scene nodes for Unpack Prefab. The root keeps
/// its scene-instance ID; descendants keep derived runtime IDs. Embedded model instances used
/// by prefab source nodes are cloned into the destination document.
pub fn unpackResolvedSubtree(
    destination: *SceneDocument,
    expanded: *const Expanded,
    instance_root_id: Id,
) !usize {
    var subtree: ArrayList(SceneNode) = .empty;
    defer subtree.deinit(std.heap.page_allocator);
    for (expanded.document.nodes.items) |node| {
        if (!expanded.document.isInSubtree(node.id, instance_root_id)) continue;
        try subtree.append(std.heap.page_allocator, node);
    }
    if (subtree.items.len == 0) return 0;
    // Clone model instances needed by this subtree before node copies are inserted.
    for (subtree.items) |node| {
        if (node.kind == .model_instance) {
            if (node.model_instance) |model_instance_id| {
                if (destination.models.findInstanceConst(model_instance_id) == null) {
                    if (expanded.document.models.findInstanceConst(model_instance_id) != null) {
                        try destination.models.cloneInstanceFrom(&expanded.document.models, model_instance_id, model_instance_id);
                    }
                }
            }
        }
    }
    var root_subtree_index: ?usize = null;
    for (subtree.items, 0..) |node, index| {
        if (node.id.eql(instance_root_id)) {
            root_subtree_index = index;
            break;
        }
    }
    const root_subtree = root_subtree_index orelse return error.InvalidNode;
    const root_index = destination.nodeIndex(instance_root_id);
    if (root_index) |index| {
        const old_node = destination.nodes.items[index];
        var replacement = try scene_document.copyNode(destination.arena.allocator(), subtree.items[root_subtree]);
        replacement.id = instance_root_id;
        replacement.parent = old_node.parent;
        destination.nodes.items[index] = replacement;
        for (subtree.items, 0..) |node, subtree_index| {
            if (subtree_index == root_subtree) continue;
            try destination.insertNode(destination.nodes.items.len, node);
        }
    } else {
        for (subtree.items, 0..) |node, subtree_index| {
            if (subtree_index == root_subtree) continue;
            try destination.insertNode(destination.nodes.items.len, node);
        }
        try destination.insertNode(0, subtree.items[root_subtree]);
    }
    return subtree.items.len;
}

/// Build a prefab source document from a resolved expanded subtree. The root transform becomes
/// identity and all descendants are expressed relative to the instance placement so the new
/// prefab can be placed at the same transform after breaking the link.
pub fn buildSourceFromResolved(
    expanded: *const Expanded,
    instance_root_id: Id,
    placement: Transform,
    prefab_name: []const u8,
) !SceneDocument {
    var source = SceneDocument.init(expanded.document.arena.child_allocator);
    errdefer source.deinit();
    try source.setName(prefab_name);
    const inverse_placement = inverseTransform(placement);
    var runtime_to_local = std.AutoHashMapUnmanaged([16]u8, Id){};
    defer runtime_to_local.deinit(std.heap.page_allocator);
    var root_local_id: ?Id = null;
    for (expanded.document.nodes.items) |node| {
        if (!expanded.document.isInSubtree(node.id, instance_root_id)) continue;
        if (node.id.eql(instance_root_id)) {
            const meta = expanded.metaForRuntime(node.id);
            root_local_id = if (meta) |entry| entry.local_id orelse node.id else node.id;
            try runtime_to_local.put(std.heap.page_allocator, node.id.bytes, root_local_id.?);
            break;
        }
    }
    const root_local = root_local_id orelse instance_root_id;
    for (expanded.document.nodes.items) |node| {
        if (!expanded.document.isInSubtree(node.id, instance_root_id)) continue;
        const meta = expanded.metaForRuntime(node.id);
        const local_id = if (node.id.eql(instance_root_id)) root_local else if (meta) |entry| entry.local_id orelse node.id else node.id;
        try runtime_to_local.put(std.heap.page_allocator, node.id.bytes, local_id);
        var local = node;
        local.id = local_id;
        if (node.id.eql(instance_root_id)) {
            local.transform = .{};
            local.parent = null;
        } else {
            local.transform = composeTransform(inverse_placement, node.transform);
            const parent_runtime = node.parent orelse instance_root_id;
            local.parent = runtime_to_local.get(parent_runtime.bytes) orelse root_local;
        }
        local.prefab_asset = null;
        if (local.kind == .prefab_instance) local.kind = .group;
        try source.insertNode(source.nodes.items.len, local);
        if (local.kind == .model_instance) {
            if (node.model_instance) |model_id| {
                if (source.models.findInstanceConst(model_id) == null and expanded.document.models.findInstanceConst(model_id) != null) {
                    try source.models.cloneInstanceFrom(&expanded.document.models, model_id, model_id);
                }
            }
        }
    }
    return source;
}

// ---------------------------------------------------------------------------
// Asset wrapper encoding/decoding
// ---------------------------------------------------------------------------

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
    fn writeBool(self: *Writer, value: bool) !void {
        try self.writeU8(if (value) 1 else 0);
    }
    fn writeString(self: *Writer, text: []const u8) !void {
        try self.writeU32(@intCast(text.len));
        try self.raw(text);
    }
    fn writeId(self: *Writer, id: Id) !void {
        try self.raw(&id.bytes);
    }
    fn writeF32(self: *Writer, value: f32) !void {
        try self.writeU32(@bitCast(value));
    }
    fn writeTransform(self: *Writer, transform: Transform) !void {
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
                var buffer: [8]u8 = undefined;
                std.mem.writeInt(u64, &buffer, @bitCast(number), .little);
                try self.raw(&buffer);
            },
            .i64 => |number| {
                try self.writeU8(2);
                var buffer: [8]u8 = undefined;
                std.mem.writeInt(u64, &buffer, @bitCast(number), .little);
                try self.raw(&buffer);
            },
            .u64 => |number| {
                try self.writeU8(3);
                var buffer: [8]u8 = undefined;
                std.mem.writeInt(u64, &buffer, number, .little);
                try self.raw(&buffer);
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
        for (components) |component| {
            try self.writeString(component.name);
            try self.writeU32(@intCast(component.fields.len));
            for (component.fields) |field| {
                try self.writeString(field.name);
                try self.writeValue(field.value);
            }
        }
    }
    fn writeBehaviorParams(self: *Writer, params: []const scene_document.BehaviorParam) !void {
        try self.writeU32(@intCast(params.len));
        for (params) |param| {
            try self.writeString(param.name);
            try self.writeValue(param.value);
        }
    }
    fn writeBehaviors(self: *Writer, behaviors: []const scene_document.BehaviorAttachment) !void {
        try self.writeU32(@intCast(behaviors.len));
        for (behaviors) |behavior| {
            try self.writeString(behavior.name);
            try self.writeBehaviorParams(behavior.params);
            try self.writeBehaviorParams(behavior.data);
        }
    }
    fn writeNode(self: *Writer, node: SceneNode) !void {
        try self.writeId(node.id);
        if (node.parent) |parent| {
            try self.writeU8(1);
            try self.writeId(parent);
        } else {
            try self.writeU8(0);
        }
        try self.writeString(node.name);
        try self.writeU8(@backingInt(node.kind));
        try self.writeBool(node.visible);
        try self.writeBool(node.locked);
        try self.writeTransform(node.transform);
        if (node.script) |script| {
            try self.writeU8(1);
            try self.writeString(script);
        } else {
            try self.writeU8(0);
        }
        if (node.model_instance) |instance_id| {
            try self.writeU8(1);
            try self.writeId(instance_id);
        } else {
            try self.writeU8(0);
        }
        if (node.tilemap_asset) |asset| {
            try self.writeU8(1);
            try self.writeString(asset);
        } else {
            try self.writeU8(0);
        }
        if (node.prefab_asset) |asset| {
            try self.writeU8(1);
            try self.writeString(asset);
        } else {
            try self.writeU8(0);
        }
        try self.writeComponents(node.components);
        try self.writeBehaviors(node.behaviors);
    }
    fn finish(self: *Writer) ![]u8 {
        return self.bytes.toOwnedSlice(self.allocator);
    }
};

const Reader = struct {
    bytes: []const u8,
    cursor: usize = 0,

    fn take(self: *Reader, length: usize) ![]const u8 {
        if (length > self.bytes.len - self.cursor) return error.CorruptPrefabData;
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
    fn readBool(self: *Reader) !bool {
        const value = try self.readU8();
        if (value > 1) return error.CorruptPrefabData;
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
    fn readTransform(self: *Reader) !Transform {
        var transform: Transform = .{};
        for (&transform.position) |*value| value.* = try self.readF32();
        for (&transform.rotation_degrees) |*value| value.* = try self.readF32();
        for (&transform.scale) |*value| value.* = try self.readF32();
        return transform;
    }
    fn readValue(self: *Reader) !Value {
        return switch (try self.readU8()) {
            0 => .{ .f32 = try self.readF32() },
            1 => .{ .f64 = @bitCast(try self.readU64()) },
            2 => .{ .i64 = @bitCast(try self.readU64()) },
            3 => .{ .u64 = try self.readU64() },
            4 => .{ .boolean = try self.readBool() },
            5 => .{ .bytes = try self.readString() },
            else => error.CorruptPrefabData,
        };
    }
    fn readBehaviorParams(self: *Reader, allocator: Allocator) ![]scene_document.BehaviorParam {
        const count = try self.readU32();
        if (count > self.bytes.len) return error.CorruptPrefabData;
        const params = try allocator.alloc(scene_document.BehaviorParam, count);
        for (params) |*param| {
            param.* = .{ .name = try self.readString(), .value = try self.readValue() };
        }
        return params;
    }
    fn readBehaviors(self: *Reader, allocator: Allocator) ![]scene_document.BehaviorAttachment {
        const count = try self.readU32();
        if (count > self.bytes.len) return error.CorruptPrefabData;
        const behaviors = try allocator.alloc(scene_document.BehaviorAttachment, count);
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
        if (count > self.bytes.len) return error.CorruptPrefabData;
        const components = try allocator.alloc(model.GeneratedComponent, count);
        for (components) |*component| {
            component.name = try self.readString();
            const field_count = try self.readU32();
            if (field_count > self.bytes.len) return error.CorruptPrefabData;
            const fields = try allocator.alloc(model.FieldValue, field_count);
            for (fields) |*field| {
                field.* = .{ .name = try self.readString(), .value = try self.readValue() };
            }
            component.fields = fields;
        }
        return components;
    }
    fn readNode(self: *Reader, allocator: Allocator) !SceneNode {
        const id = try self.readId();
        const has_parent = try self.readU8();
        if (has_parent > 1) return error.CorruptPrefabData;
        const parent: ?Id = if (has_parent == 1) try self.readId() else null;
        const name = try self.readString();
        const kind = std.enums.fromInt(scene_document.NodeKind, try self.readU8()) orelse return error.CorruptPrefabData;
        const visible = try self.readBool();
        const locked = try self.readBool();
        const transform = try self.readTransform();
        const has_script = try self.readU8();
        if (has_script > 1) return error.CorruptPrefabData;
        const script: ?[]const u8 = if (has_script == 1) try self.readString() else null;
        const has_model = try self.readU8();
        if (has_model > 1) return error.CorruptPrefabData;
        const model_instance: ?Id = if (has_model == 1) try self.readId() else null;
        const has_tilemap = try self.readU8();
        if (has_tilemap > 1) return error.CorruptPrefabData;
        const tilemap_asset: ?[]const u8 = if (has_tilemap == 1) try self.readString() else null;
        const has_prefab = try self.readU8();
        if (has_prefab > 1) return error.CorruptPrefabData;
        const prefab_asset: ?[]const u8 = if (has_prefab == 1) try self.readString() else null;
        const components = try self.readComponents(allocator);
        const behaviors = try self.readBehaviors(allocator);
        return .{
            .id = id,
            .parent = parent,
            .name = name,
            .kind = kind,
            .visible = visible,
            .locked = locked,
            .transform = transform,
            .script = script,
            .model_instance = model_instance,
            .tilemap_asset = tilemap_asset,
            .prefab_asset = prefab_asset,
            .components = components,
            .behaviors = behaviors,
        };
    }
};

fn idLessThan(_: void, a: Id, b: Id) bool {
    return std.mem.order(u8, &a.bytes, &b.bytes) == .lt;
}

fn instancePtrLessThan(_: void, a: *const Instance, b: *const Instance) bool {
    return idLessThan({}, a.id, b.id);
}

fn overridePtrLessThan(_: void, a: *const NodeOverride, b: *const NodeOverride) bool {
    return idLessThan({}, a.local_id, b.local_id);
}

fn componentOverrideLessThan(_: void, a: ComponentOverride, b: ComponentOverride) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

fn fieldOverrideLessThan(_: void, a: FieldOverride, b: FieldOverride) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

fn behaviorOverrideLessThan(_: void, a: BehaviorOverride, b: BehaviorOverride) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

fn behaviorParamOverrideLessThan(_: void, a: BehaviorParamOverride, b: BehaviorParamOverride) bool {
    return std.mem.order(u8, a.name, b.name) == .lt;
}

fn addedPtrLessThan(_: void, a: *const AddedNode, b: *const AddedNode) bool {
    return idLessThan({}, a.node.id, b.node.id);
}

fn writeSortedComponents(writer: *Writer, allocator: Allocator, components: []const ComponentOverride) !void {
    const sorted = try allocator.dupe(ComponentOverride, components);
    defer allocator.free(sorted);
    std.mem.sort(ComponentOverride, sorted, {}, componentOverrideLessThan);
    try writer.writeU32(@intCast(sorted.len));
    for (sorted) |component| {
        try writer.writeString(component.name);
        try writer.writeBool(component.removed);
        const fields = try allocator.dupe(FieldOverride, component.fields);
        defer allocator.free(fields);
        std.mem.sort(FieldOverride, fields, {}, fieldOverrideLessThan);
        try writer.writeU32(@intCast(fields.len));
        for (fields) |field| {
            try writer.writeString(field.name);
            try writer.writeValue(field.value);
        }
    }
}

fn writeSortedBehaviors(writer: *Writer, allocator: Allocator, behaviors: []const BehaviorOverride) !void {
    const sorted = try allocator.dupe(BehaviorOverride, behaviors);
    defer allocator.free(sorted);
    std.mem.sort(BehaviorOverride, sorted, {}, behaviorOverrideLessThan);
    try writer.writeU32(@intCast(sorted.len));
    for (sorted) |behavior| {
        try writer.writeString(behavior.name);
        try writer.writeBool(behavior.removed);
        const params = try allocator.dupe(BehaviorParamOverride, behavior.params);
        defer allocator.free(params);
        std.mem.sort(BehaviorParamOverride, params, {}, behaviorParamOverrideLessThan);
        try writer.writeU32(@intCast(params.len));
        for (params) |param| {
            try writer.writeString(param.name);
            try writer.writeValue(param.value);
        }
    }
}

/// Deterministic binary encoding of authored prefab instance data (embedded in scene format v5).
pub fn encodeDocument(allocator: Allocator, document: *const Document) ![]u8 {
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();
    try writer.raw(document_magic);
    try writer.writeU32(document_format_version);
    const instances = try allocator.alloc(*const Instance, document.instances.items.len);
    defer allocator.free(instances);
    for (document.instances.items, 0..) |*instance, index| instances[index] = instance;
    std.mem.sort(*const Instance, instances, {}, instancePtrLessThan);
    try writer.writeU32(@intCast(instances.len));
    for (instances) |instance| {
        try writer.writeId(instance.id);
        try writer.writeString(instance.asset_name);
        const overrides = try allocator.alloc(*const NodeOverride, instance.overrides.len);
        defer allocator.free(overrides);
        for (instance.overrides, 0..) |*override, index| overrides[index] = override;
        std.mem.sort(*const NodeOverride, overrides, {}, overridePtrLessThan);
        try writer.writeU32(@intCast(overrides.len));
        for (overrides) |override| {
            try writer.writeId(override.local_id);
            if (override.transform) |transform| {
                try writer.writeU8(1);
                try writer.writeTransform(transform);
            } else {
                try writer.writeU8(0);
            }
            if (override.visible) |visible| {
                try writer.writeU8(1);
                try writer.writeBool(visible);
            } else {
                try writer.writeU8(0);
            }
            try writer.writeBool(override.removed);
            try writeSortedComponents(&writer, allocator, override.components);
            try writeSortedBehaviors(&writer, allocator, override.behaviors);
        }
        const additions = try allocator.alloc(*const AddedNode, instance.additions.len);
        defer allocator.free(additions);
        for (instance.additions, 0..) |*added, index| additions[index] = added;
        std.mem.sort(*const AddedNode, additions, {}, addedPtrLessThan);
        try writer.writeU32(@intCast(additions.len));
        for (additions) |added| try writer.writeNode(added.node);
    }
    return writer.finish();
}

pub fn decodeDocument(allocator: Allocator, bytes: []const u8) !Document {
    var reader: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try reader.take(document_magic.len), document_magic)) return error.BadPrefabDocumentMagic;
    const document_version = try reader.readU32();
    if (!versioning.isSupported(.prefab_document, document_version)) return error.UnsupportedPrefabDocumentVersion;
    var document = Document.init(allocator);
    errdefer document.deinit();
    const doc_allocator = document.arena.allocator();
    var scratch = std.heap.ArenaAllocator.init(allocator);
    defer scratch.deinit();
    const temp = scratch.allocator();
    const instance_count = try reader.readU32();
    if (instance_count > bytes.len) return error.CorruptPrefabData;
    for (0..instance_count) |_| {
        const id = try reader.readId();
        const asset_name = try reader.readString();
        if (document.findInstanceConst(id) != null) return error.DuplicateInstanceId;
        const override_count = try reader.readU32();
        if (override_count > bytes.len) return error.CorruptPrefabData;
        for (0..override_count) |_| {
            const local_id = try reader.readId();
            const has_transform = try reader.readU8();
            if (has_transform > 1) return error.CorruptPrefabData;
            const transform: ?Transform = if (has_transform == 1) try reader.readTransform() else null;
            const has_visible = try reader.readU8();
            if (has_visible > 1) return error.CorruptPrefabData;
            const visible: ?bool = if (has_visible == 1) try reader.readBool() else null;
            const removed = try reader.readBool();
            const component_count = try reader.readU32();
            if (component_count > bytes.len) return error.CorruptPrefabData;
            const components = try doc_allocator.alloc(ComponentOverride, component_count);
            for (components) |*component| {
                const comp_name = try reader.readString();
                const comp_removed = try reader.readBool();
                const field_count = try reader.readU32();
                if (field_count > bytes.len) return error.CorruptPrefabData;
                const fields = try doc_allocator.alloc(FieldOverride, field_count);
                for (fields) |*field| {
                    field.* = .{
                        .name = try doc_allocator.dupe(u8, try reader.readString()),
                        .value = try copyValue(doc_allocator, try reader.readValue()),
                    };
                }
                component.* = .{
                    .name = try doc_allocator.dupe(u8, comp_name),
                    .removed = comp_removed,
                    .fields = fields,
                };
            }
            const behavior_count = try reader.readU32();
            if (behavior_count > bytes.len) return error.CorruptPrefabData;
            const behaviors = try doc_allocator.alloc(BehaviorOverride, behavior_count);
            for (behaviors) |*behavior| {
                const behavior_name = try reader.readString();
                const behavior_removed = try reader.readBool();
                const param_count = try reader.readU32();
                if (param_count > bytes.len) return error.CorruptPrefabData;
                const params = try doc_allocator.alloc(BehaviorParamOverride, param_count);
                for (params) |*param| {
                    param.* = .{
                        .name = try doc_allocator.dupe(u8, try reader.readString()),
                        .value = try copyValue(doc_allocator, try reader.readValue()),
                    };
                }
                behavior.* = .{
                    .name = try doc_allocator.dupe(u8, behavior_name),
                    .removed = behavior_removed,
                    .params = params,
                };
            }
            try document.writeOverrideEntry(id, .{
                .local_id = local_id,
                .transform = transform,
                .visible = visible,
                .removed = removed,
                .components = components,
                .behaviors = behaviors,
            });
        }
        try document.setAssetName(id, asset_name);
        const addition_count = try reader.readU32();
        if (addition_count > bytes.len) return error.CorruptPrefabData;
        for (0..addition_count) |_| {
            _ = scratch.reset(.retain_capacity);
            const temp_node = try reader.readNode(temp);
            const copied = try scene_document.copyNode(doc_allocator, temp_node);
            const instance = document.findInstanceMut(id).?;
            const next = try doc_allocator.alloc(AddedNode, instance.additions.len + 1);
            @memcpy(next[0..instance.additions.len], instance.additions);
            next[instance.additions.len] = .{ .node = copied };
            instance.additions = next;
        }
    }
    if (reader.cursor != reader.bytes.len) return error.CorruptPrefabData;
    return document;
}

/// Deterministic `.lprefab` wrapper encoding (source document + preview metadata).
pub fn encodeSource(allocator: Allocator, source: *const Source, definitions: []const model.Definition) ![]u8 {
    const document_bytes = try scene_document.encode(allocator, &source.document, definitions);
    defer allocator.free(document_bytes);
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();
    try writer.raw(asset_magic);
    try writer.writeU32(asset_format_version);
    try writer.writeString(source.name);
    try writer.writeString(source.description);
    for (source.preview_color) |component_value| try writer.writeF32(component_value);
    try writer.writeU32(@intCast(document_bytes.len));
    try writer.raw(document_bytes);
    return writer.finish();
}

pub fn decodeSource(allocator: Allocator, bytes: []const u8, definitions: []const model.Definition) !DecodedSource {
    var reader: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try reader.take(asset_magic.len), asset_magic)) return error.BadPrefabAssetMagic;
    const asset_version = try reader.readU32();
    if (!versioning.isSupported(.prefab_asset, asset_version)) return error.UnsupportedPrefabAssetVersion;
    const name = try allocator.dupe(u8, try reader.readString());
    errdefer allocator.free(name);
    const description = try allocator.dupe(u8, try reader.readString());
    errdefer allocator.free(description);
    var preview_color: [4]f32 = undefined;
    for (&preview_color) |*component_value| component_value.* = try reader.readF32();
    const document_length = try reader.readU32();
    const document_bytes = try reader.take(document_length);
    if (reader.cursor != reader.bytes.len) return error.CorruptPrefabData;
    var document = try scene_document.decode(allocator, document_bytes, definitions);
    errdefer document.deinit();
    return .{
        .name = name,
        .description = description,
        .preview_color = preview_color,
        .document = document,
    };
}

/// Construct a `Source` from manifest metadata and file bytes. Missing or malformed files
/// yield an unavailable placeholder source (status + diagnostic) instead of failing the whole
/// project open, so validation and the palette can report the problem.
pub fn makeSource(
    allocator: Allocator,
    name: []const u8,
    path: []const u8,
    bytes: []const u8,
    definitions: []const model.Definition,
) !Source {
    var source = try Source.init(allocator, name, path);
    errdefer source.deinit(allocator);
    if (bytes.len == 0) {
        source.status = .missing;
        source.setDiagnostic(allocator, "prefab file missing or empty");
        return source;
    }
    var decoded = decodeSource(allocator, bytes, definitions) catch |err| {
        source.status = .invalid;
        const message = std.fmt.allocPrint(allocator, "prefab file malformed: {s}", .{@errorName(err)}) catch "prefab file malformed";
        defer allocator.free(message);
        source.setDiagnostic(allocator, message);
        return source;
    };
    defer decoded.deinit(allocator);
    if (!std.mem.eql(u8, decoded.name, name)) {
        source.status = .invalid;
        const message = std.fmt.allocPrint(allocator, "prefab name '{s}' does not match manifest name '{s}'", .{ decoded.name, name }) catch "prefab name mismatch";
        defer allocator.free(message);
        source.setDiagnostic(allocator, message);
        return source;
    }
    source.document.deinit();
    source.document = decoded.document;
    decoded.document = SceneDocument.init(allocator);
    source.description = allocator.dupe(u8, decoded.description) catch &.{};
    source.preview_color = decoded.preview_color;
    source.status = .ok;
    return source;
}

const testing = std.testing;

fn makeTestNode(id: Id, parent: ?Id, name: []const u8, kind: scene_document.NodeKind) SceneNode {
    return .{ .id = id, .parent = parent, .name = name, .kind = kind };
}

test "prefab transform composition and inverse round-trip" {
    const placement = Transform{ .position = .{ 10, 2, -3 }, .rotation_degrees = .{ 0, 90, 0 }, .scale = .{ 2, 2, 2 } };
    const local = Transform{ .position = .{ 1, 0, 0 }, .rotation_degrees = .{ 0, 0, 0 }, .scale = .{ 0.5, 0.5, 0.5 } };
    const world = composeTransform(placement, local);
    try testing.expectApproxEqAbs(@as(f32, 10), world.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 2), world.position[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, -5), world.position[2], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1), world.scale[0], 0.001);
    var source = try Source.init(testing.allocator, "door", "prefabs/door.lprefab");
    defer source.deinit(testing.allocator);
    try source.document.setName("door");
    const root_id = Id.fromWords(700, 1);
    const child_id = Id.fromWords(700, 2);
    try source.document.addNode(.{ .id = root_id, .name = "Door", .kind = .group });
    try source.document.addNode(.{ .id = child_id, .parent = root_id, .name = "Hinge", .kind = .mesh });
    var doc = SceneDocument.init(testing.allocator);
    defer doc.deinit();
    try doc.addNode(.{
        .id = Id.fromWords(700, 10),
        .name = "Door Instance",
        .kind = .prefab_instance,
        .prefab_asset = "door",
        .transform = placement,
    });
    const sources = [_]Source{source};
    var expanded = try expand(testing.allocator, &doc, &sources, &.{});
    defer expanded.deinit();
    try testing.expectEqual(@as(usize, 2), expanded.document.nodes.items.len);
    const root_node = expanded.document.findNodeConst(Id.fromWords(700, 10)).?;
    // Root source local transform is identity and is composed with placement.
    try testing.expectApproxEqAbs(@as(f32, 10), root_node.transform.position[0], 0.001);
    const child = expanded.document.findNodeConst(Id.derive(Id.fromWords(700, 10), &child_id.toHex())).?;
    try testing.expectApproxEqAbs(@as(f32, 2), child.transform.scale[0], 0.001);
}

test "prefab document round-trips overrides additions and deterministically encodes" {
    var doc = Document.init(testing.allocator);
    defer doc.deinit();
    const root = Id.fromWords(701, 1);
    const child = Id.fromWords(701, 2);
    try doc.setTransformOverride(root, child, .{ .position = .{ 1, 2, 3 } });
    try doc.setComponentFieldOverride(root, child, "render.MeshInstance3D", "layer_mask", .{ .u64 = 7 });
    try doc.setBehaviorParamOverride(root, child, "Door", "energy", .{ .f64 = 4.0 });
    try doc.setRemovedOverride(root, Id.fromWords(701, 3), true);
    var added_fields = [_]model.FieldValue{
        .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
    };
    var added_components = [_]model.GeneratedComponent{
        .{ .name = "render.MeshInstance3D", .fields = &added_fields },
    };
    var added_node = makeTestNode(Id.fromWords(701, 50), root, "Added", .mesh);
    added_node.components = &added_components;
    try doc.addChild(root, "door", added_node);

    const encoded = try encodeDocument(testing.allocator, &doc);
    defer testing.allocator.free(encoded);
    var decoded = try decodeDocument(testing.allocator, encoded);
    defer decoded.deinit();
    const encoded_again = try encodeDocument(testing.allocator, &decoded);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);
    const override = decoded.findOverrideConst(root, child).?;
    try testing.expect(override.transform.?.position[1] == 2);
    try testing.expectEqual(@as(u64, 7), override.components[0].fields[0].value.u64);
    try testing.expectEqual(@as(f64, 4), override.behaviors[0].params[0].value.f64);
    try testing.expect(decoded.findOverrideConst(root, Id.fromWords(701, 3)).?.removed);
    try testing.expect(decoded.findAddedNodeConst(root, Id.fromWords(701, 50)) != null);
}

test "prefab cycle and missing source produce unresolved placeholders with diagnostics" {
    var a = try Source.init(testing.allocator, "a", "prefabs/a.lprefab");
    defer a.deinit(testing.allocator);
    try a.document.setName("a");
    try a.document.addNode(.{ .id = Id.fromWords(702, 1), .name = "A", .kind = .group });
    try a.document.addNode(.{
        .id = Id.fromWords(702, 2),
        .parent = Id.fromWords(702, 1),
        .name = "B Instance",
        .kind = .prefab_instance,
        .prefab_asset = "b",
    });
    var b = try Source.init(testing.allocator, "b", "prefabs/b.lprefab");
    defer b.deinit(testing.allocator);
    try b.document.setName("b");
    try b.document.addNode(.{ .id = Id.fromWords(703, 1), .name = "B", .kind = .group });
    try b.document.addNode(.{
        .id = Id.fromWords(703, 2),
        .parent = Id.fromWords(703, 1),
        .name = "A Instance",
        .kind = .prefab_instance,
        .prefab_asset = "a",
    });
    const sources = [_]Source{ a, b };
    var scene = SceneDocument.init(testing.allocator);
    defer scene.deinit();
    try scene.addNode(.{
        .id = Id.fromWords(704, 1),
        .name = "A Root",
        .kind = .prefab_instance,
        .prefab_asset = "a",
    });
    try scene.addNode(.{
        .id = Id.fromWords(704, 2),
        .name = "Missing",
        .kind = .prefab_instance,
        .prefab_asset = "nope",
    });
    var expanded = try expand(testing.allocator, &scene, &sources, &.{});
    defer expanded.deinit();
    try testing.expect(expanded.diagnostics.len >= 2);
    var saw_cycle = false;
    var saw_missing = false;
    for (expanded.diagnostics) |diagnostic| {
        if (std.mem.indexOf(u8, diagnostic.message, "cycle") != null) saw_cycle = true;
        if (std.mem.indexOf(u8, diagnostic.message, "missing") != null) saw_missing = true;
    }
    try testing.expect(saw_cycle and saw_missing);
    try testing.expect(expanded.document.findNodeConst(Id.fromWords(704, 2)) != null);
}

test "prefab source wrapper round-trips and reports missing/malformed states" {
    var source = try Source.init(testing.allocator, "door", "prefabs/door.lprefab");
    defer source.deinit(testing.allocator);
    try source.document.setName("door");
    source.setDescription(testing.allocator, "A simple door");
    try source.document.addNode(.{ .id = Id.fromWords(705, 1), .name = "Door", .kind = .group });
    const bytes = try encodeSource(testing.allocator, &source, &.{});
    defer testing.allocator.free(bytes);
    var decoded = try decodeSource(testing.allocator, bytes, &.{});
    defer decoded.deinit(testing.allocator);
    try testing.expectEqualStrings("door", decoded.name);
    try testing.expectEqualStrings("A simple door", decoded.description);
    var loaded = try makeSource(testing.allocator, "door", "prefabs/door.lprefab", bytes, &.{});
    defer loaded.deinit(testing.allocator);
    try testing.expectEqual(AssetStatus.ok, loaded.status);
    var missing = try makeSource(testing.allocator, "door", "prefabs/door.lprefab", "", &.{});
    defer missing.deinit(testing.allocator);
    try testing.expectEqual(AssetStatus.missing, missing.status);
    var invalid = try makeSource(testing.allocator, "door", "prefabs/door.lprefab", "bad", &.{});
    defer invalid.deinit(testing.allocator);
    try testing.expectEqual(AssetStatus.invalid, invalid.status);
}

test "nested prefabs expand with composed transforms and nested overrides" {
    var bolt = try Source.init(testing.allocator, "bolt", "prefabs/bolt.lprefab");
    defer bolt.deinit(testing.allocator);
    try bolt.document.setName("bolt");
    const bolt_root = Id.fromWords(0x710, 1);
    const bolt_child = Id.fromWords(0x710, 2);
    try bolt.document.addNode(.{ .id = bolt_root, .name = "Bolt", .kind = .group });
    try bolt.document.addNode(.{
        .id = bolt_child,
        .parent = bolt_root,
        .name = "Bolt Head",
        .kind = .mesh,
        .transform = .{ .position = .{ 0, 1, 0 } },
    });

    var door = try Source.init(testing.allocator, "door", "prefabs/door.lprefab");
    defer door.deinit(testing.allocator);
    try door.document.setName("door");
    const door_root = Id.fromWords(0x711, 1);
    const nested_instance = Id.fromWords(0x711, 2);
    try door.document.addNode(.{ .id = door_root, .name = "Door", .kind = .group });
    try door.document.addNode(.{
        .id = nested_instance,
        .parent = door_root,
        .name = "Bolt Instance",
        .kind = .prefab_instance,
        .prefab_asset = "bolt",
        .transform = .{ .position = .{ 2, 0, 0 } },
    });
    try door.document.prefabs.setAssetName(nested_instance, "bolt");
    try door.document.prefabs.setTransformOverride(nested_instance, bolt_child, .{ .position = .{ 0, 2, 0 } });

    var scene = SceneDocument.init(testing.allocator);
    defer scene.deinit();
    const scene_instance = Id.fromWords(0x712, 1);
    try scene.addNode(.{
        .id = scene_instance,
        .name = "Door Instance",
        .kind = .prefab_instance,
        .prefab_asset = "door",
        .transform = .{ .position = .{ 10, 0, 0 } },
    });
    const sources = [_]Source{ door, bolt };
    var expanded = try expand(testing.allocator, &scene, &sources, &.{});
    defer expanded.deinit();
    try testing.expectEqual(@as(usize, 0), expanded.diagnostics.len);
    const nested_runtime = Id.derive(scene_instance, &nested_instance.toHex());
    const nested_root = expanded.document.findNodeConst(nested_runtime).?;
    try testing.expectEqualStrings("Bolt Instance", nested_root.name);
    try testing.expectApproxEqAbs(@as(f32, 12), nested_root.transform.position[0], 0.001);
    const bolt_child_runtime = Id.derive(nested_runtime, &bolt_child.toHex());
    const nested_child = expanded.document.findNodeConst(bolt_child_runtime).?;
    try testing.expectApproxEqAbs(@as(f32, 12), nested_child.transform.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 2), nested_child.transform.position[1], 0.001);
}
