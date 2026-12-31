//! Zig-owned retained editor state.
//!
//! This module is UI-toolkit agnostic. The ECS UI editor shell reads and mutates this
//! state through commands; widgets never own the document, selection, history, panel layout,
//! gizmo mode, or dirty flag.

const std = @import("std");
const Id = @import("../core/id.zig").Id;
const component = @import("../ecs/component.zig");
const model = @import("../model.zig");
const model_io = @import("../model_io.zig");
const scene_document = @import("../scene_document.zig");
const history_mod = @import("history.zig");
const tile_assets = @import("../tile_assets.zig");

const Allocator = std.mem.Allocator;
const SceneDocument = scene_document.SceneDocument;
const SceneNode = scene_document.SceneNode;
const ReferenceImage = scene_document.ReferenceImage;
const Value = component.Value;
const SceneHistory = history_mod.SceneHistory;
pub const HistoryError = history_mod.HistoryError;

pub const Panel = enum {
    scene,
    tools,
    inspector,
    reference,
    file,
    scripts,
    assets,
    data,
};

pub const GizmoMode = enum {
    none,
    move,
    rotate,
    scale,
};

pub const Tool = enum {
    select,
    walls,
    prop,
    image,
    brush,
    eraser,
    rectangle,
    flood_fill,
    eyedropper,
};

/// Connection state of the optional outbound MCP relay, rendered by the editor's own status bar.
/// This is presentation-only and never participates in document history or saving.
pub const AgentRelayStatus = enum(c_int) {
    hidden = 0,
    connecting = 1,
    connected = 2,
    reconnecting = 3,
    rejected = 4,
    unavailable = 5,
};

pub const LayoutMode = enum {
    desktop,
    mobile,
};

/// Narrow/coarse-pointer breakpoint used by the viewport-first mobile layout.
pub const mobile_width_threshold: i32 = 850;

pub const EditorState = struct {
    allocator: Allocator,
    document: SceneDocument,
    history: SceneHistory,
    selection: ?Id = null,
    /// Ordered selection set (primary first). Maintained together with `selection`.
    selection_ids: std.ArrayListUnmanaged(Id) = .empty,
    active_panel: Panel = .inspector,
    mobile_panel: Panel = .scene,
    drawer_open: bool = false,
    layout: LayoutMode = .desktop,
    coarse_pointer: bool = false,
    gizmo: GizmoMode = .move,
    tool: Tool = .select,
    multi_select: bool = false,
    pivot_center: bool = false,
    playing: bool = false,
    /// Game fullscreen mode: the editor chrome is hidden and only the
    /// game (the play-mode viewport) is shown.
    fullscreen: bool = false,
    /// Unsaved authored-document changes. UI-only state (panel, gizmo, drawer) never sets it.
    dirty: bool = false,
    /// Optional agent relay connection indicator (owned by the web host integration).
    agent_relay: AgentRelayStatus = .hidden,
    /// Monotonic revision of authored-document state. Every document mutation, including
    /// undo/redo and loading another document, advances it; presentation-only changes do not.
    /// External controllers use it to detect that their view of the document is stale.
    revision: u64 = 0,
    viewport_width: i32 = 0,
    viewport_height: i32 = 0,

    pub fn init(allocator: Allocator) EditorState {
        return .{
            .allocator = allocator,
            .document = SceneDocument.init(allocator),
            .history = SceneHistory.init(allocator),
        };
    }

    pub fn deinit(self: *EditorState) void {
        self.history.deinit();
        self.document.deinit();
        if (self.selection_ids.capacity > 0) {
            self.allocator.free(self.selection_ids.allocatedSlice());
        }
        self.* = undefined;
    }

    /// Replace the open document (for example after load/decode) and reset transient editor
    /// state. History is cleared because entries refer to the previous document's edits.
    pub fn loadDocument(self: *EditorState, document: SceneDocument) void {
        self.history.deinit();
        self.history = SceneHistory.init(self.allocator);
        self.document.deinit();
        self.document = document;
        self.clearSelection();
        self.playing = false;
        self.fullscreen = false;
        self.dirty = false;
        self.drawer_open = false;
        self.active_panel = .inspector;
        self.mobile_panel = .scene;
        self.gizmo = .move;
        self.tool = .select;
        self.multi_select = false;
        self.pivot_center = false;
        self.revision +%= 1;
    }

    pub fn isDirty(self: *const EditorState) bool {
        return self.dirty;
    }

    /// Mark the authored document dirty and invalidate revisions observed by other actors.
    pub fn markDirty(self: *EditorState) void {
        self.dirty = true;
        self.revision +%= 1;
    }

    pub fn markSaved(self: *EditorState) void {
        self.dirty = false;
    }

    pub fn encode(self: *const EditorState, definitions: []const model.Definition) ![]u8 {
        return scene_document.encode(self.allocator, &self.document, definitions);
    }

    pub fn loadBytes(self: *EditorState, bytes: []const u8, definitions: []const model.Definition) !void {
        var decoded = try scene_document.decode(self.allocator, bytes, definitions);
        errdefer decoded.deinit();
        self.loadDocument(decoded);
        self.history.setDefinitions(definitions);
    }

    // ---- UI/layout state (retained, viewport-first mobile drawer) ----

    pub fn setViewportSize(self: *EditorState, width: i32, height: i32) void {
        self.viewport_width = @max(width, 1);
        self.viewport_height = @max(height, 1);
        self.updateLayoutMode();
    }

    pub fn setCoarsePointer(self: *EditorState, coarse: bool) void {
        self.coarse_pointer = coarse;
        self.updateLayoutMode();
    }

    fn updateLayoutMode(self: *EditorState) void {
        const mobile = self.viewport_width < mobile_width_threshold or self.coarse_pointer;
        const next: LayoutMode = if (mobile) .mobile else .desktop;
        if (next != self.layout) {
            self.layout = next;
            if (next == .desktop) self.drawer_open = false;
        }
    }

    pub fn setPanel(self: *EditorState, panel: Panel) void {
        self.active_panel = panel;
        if (self.layout == .mobile) self.mobile_panel = panel;
    }

    pub fn setMobilePanel(self: *EditorState, panel: Panel) void {
        self.mobile_panel = panel;
        if (panel != .scene) self.active_panel = panel;
    }

    pub fn setDrawerOpen(self: *EditorState, open: bool) bool {
        if (self.layout != .mobile) {
            self.drawer_open = false;
            return false;
        }
        self.drawer_open = open;
        return self.drawer_open;
    }

    pub fn toggleDrawer(self: *EditorState) bool {
        return self.setDrawerOpen(!self.drawer_open);
    }

    pub fn setGizmo(self: *EditorState, mode: GizmoMode) void {
        self.gizmo = mode;
    }

    pub fn setTool(self: *EditorState, tool: Tool) void {
        self.tool = tool;
    }

    pub fn setMultiSelect(self: *EditorState, enabled: bool) void {
        self.multi_select = enabled;
    }

    pub fn setPivotCenter(self: *EditorState, enabled: bool) void {
        self.pivot_center = enabled;
    }

    pub fn setPlaying(self: *EditorState, playing: bool) void {
        self.playing = playing;
        if (playing and self.layout == .mobile) self.drawer_open = false;
    }

    // ---- Selection ----
    //
    // The selection is a set with a primary node (the first selected id). `selection`
    // mirrors the primary so existing single-selection consumers keep working.

    pub fn selectNode(self: *EditorState, id: Id) bool {
        if (self.document.findNodeConst(id) == null) return false;
        self.selection_ids.clearRetainingCapacity();
        self.selection_ids.append(self.allocator, id) catch {
            self.selection = null;
            return false;
        };
        self.selection = id;
        return true;
    }

    pub fn clearSelection(self: *EditorState) void {
        self.selection = null;
        self.selection_ids.clearRetainingCapacity();
    }

    /// True when `id` is part of the selection set.
    pub fn isNodeSelected(self: *const EditorState, id: Id) bool {
        return self.hasSelectionId(id);
    }

    fn hasSelectionId(self: *const EditorState, id: Id) bool {
        for (self.selection_ids.items) |selected_id| {
            if (selected_id.eql(id)) return true;
        }
        return false;
    }

    /// Selected ids in selection order (primary first).
    pub fn selectedIds(self: *const EditorState) []const Id {
        return self.selection_ids.items;
    }

    /// Number of nodes in the selection set.
    pub fn selectedCount(self: *const EditorState) usize {
        return self.selection_ids.items.len;
    }

    /// Add `id` to the selection set without replacing the primary.
    pub fn addToSelection(self: *EditorState, id: Id) void {
        if (self.document.findNodeConst(id) == null) return;
        if (self.hasSelectionId(id)) return;
        if (self.selection_ids.items.len == 0) {
            _ = self.selectNode(id);
            return;
        }
        self.selection_ids.append(self.allocator, id) catch {};
    }

    /// Toggle `id` in the selection set.
    pub fn toggleNode(self: *EditorState, id: Id) void {
        if (self.document.findNodeConst(id) == null) return;
        if (!self.hasSelectionId(id)) {
            self.addToSelection(id);
            return;
        }
        for (self.selection_ids.items, 0..) |selected_id, index| {
            if (selected_id.eql(id)) {
                _ = self.selection_ids.orderedRemove(index);
                break;
            }
        }
        self.selection = if (self.selection_ids.items.len > 0) self.selection_ids.items[0] else null;
    }

    /// Replace the selection with exactly `ids` (duplicates and unknown ids are dropped).
    pub fn setSelection(self: *EditorState, ids: []const Id) void {
        self.selection_ids.clearRetainingCapacity();
        for (ids) |id| {
            if (self.document.findNodeConst(id) == null) continue;
            var duplicate = false;
            for (self.selection_ids.items) |existing| {
                if (existing.eql(id)) {
                    duplicate = true;
                    break;
                }
            }
            if (duplicate) continue;
            self.selection_ids.append(self.allocator, id) catch break;
        }
        self.selection = if (self.selection_ids.items.len > 0) self.selection_ids.items[0] else null;
    }

    pub fn selectedNode(self: *const EditorState) ?*const SceneNode {
        const id = self.selection orelse return null;
        return self.document.findNodeConst(id);
    }

    pub fn selectedNodeMut(self: *EditorState) ?*SceneNode {
        const id = self.selection orelse return null;
        return self.document.findNode(id);
    }

    fn reconcileSelection(self: *EditorState) void {
        var index: usize = 0;
        while (index < self.selection_ids.items.len) {
            if (self.document.findNodeConst(self.selection_ids.items[index]) == null) {
                _ = self.selection_ids.orderedRemove(index);
            } else {
                index += 1;
            }
        }
        self.selection = if (self.selection_ids.items.len > 0) self.selection_ids.items[0] else null;
    }

    // ---- Document edits (all command-producing, undoable, and dirty-marking) ----

    pub fn setNodeName(self: *EditorState, id: Id, name: []const u8) HistoryError!bool {
        const changed = try self.history.setNodeName(&self.document, id, name);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setNodeVisible(self: *EditorState, id: Id, visible: bool) HistoryError!bool {
        const changed = try self.history.setNodeVisible(&self.document, id, visible);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setNodeLocked(self: *EditorState, id: Id, locked: bool) HistoryError!bool {
        const changed = try self.history.setNodeLocked(&self.document, id, locked);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setNodeParent(self: *EditorState, id: Id, parent: ?Id) HistoryError!bool {
        const changed = try self.history.setNodeParent(&self.document, id, parent);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setNodeTransform(self: *EditorState, id: Id, transform: model.Transform) HistoryError!bool {
        const changed = try self.history.setNodeTransform(&self.document, id, transform);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setNodeScript(self: *EditorState, id: Id, script_name: ?[]const u8) HistoryError!bool {
        const changed = try self.history.setNodeScript(&self.document, id, script_name);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setNodeField(self: *EditorState, id: Id, component_name: []const u8, field_name: []const u8, value: Value) HistoryError!bool {
        const changed = try self.history.setNodeField(&self.document, id, component_name, field_name, value);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn clearNodeField(self: *EditorState, id: Id, component_name: []const u8, field_name: []const u8) HistoryError!bool {
        const changed = try self.history.clearNodeField(&self.document, id, component_name, field_name);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn addNodeComponent(self: *EditorState, id: Id, component_value: model.GeneratedComponent) HistoryError!bool {
        const changed = try self.history.addNodeComponent(&self.document, id, component_value);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn removeNodeComponent(self: *EditorState, id: Id, component_name: []const u8) HistoryError!bool {
        const changed = try self.history.removeNodeComponent(&self.document, id, component_name);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn addNodeBehavior(self: *EditorState, id: Id, behavior_name: []const u8) HistoryError!bool {
        const changed = try self.history.addNodeBehavior(&self.document, id, behavior_name);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn removeNodeBehavior(self: *EditorState, id: Id, behavior_name: []const u8) HistoryError!bool {
        const changed = try self.history.removeNodeBehavior(&self.document, id, behavior_name);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setNodeBehaviorParam(self: *EditorState, id: Id, behavior_name: []const u8, param_name: []const u8, value: Value) HistoryError!bool {
        const changed = try self.history.setNodeBehaviorParam(&self.document, id, behavior_name, param_name, value);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn clearNodeBehaviorParam(self: *EditorState, id: Id, behavior_name: []const u8, param_name: []const u8) HistoryError!bool {
        const changed = try self.history.clearNodeBehaviorParam(&self.document, id, behavior_name, param_name);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn duplicateNode(self: *EditorState, id: Id, new_root_id: Id) HistoryError!?Id {
        const new_id = self.history.duplicateNode(&self.document, id, new_root_id) catch |err| switch (err) {
            error.NodeNotFound => return null,
            else => return err,
        };
        _ = self.selectNode(new_id);
        self.markDirty();
        return new_id;
    }

    pub fn removeNodes(self: *EditorState, ids: []const Id, label: []const u8) HistoryError!usize {
        const count = try self.history.removeNodes(&self.document, ids, label);
        if (count > 0) {
            self.markDirty();
            self.reconcileSelection();
        }
        return count;
    }

    pub fn pasteClipboard(
        self: *EditorState,
        clipboard: *const history_mod.Clipboard,
        new_root_ids: []const Id,
        root_parents: []const ?Id,
        copy_suffix: bool,
        label: []const u8,
    ) HistoryError!void {
        try self.history.pasteClipboard(&self.document, clipboard, new_root_ids, root_parents, copy_suffix, label);
        self.markDirty();
        self.setSelection(new_root_ids);
    }

    pub fn moveNode(self: *EditorState, root_id: Id, new_parent: ?Id, before_id: ?Id) HistoryError!bool {
        const changed = try self.history.moveNode(&self.document, root_id, new_parent, before_id);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setReference(self: *EditorState, reference: ?ReferenceImage) HistoryError!bool {
        const changed = try self.history.setReference(&self.document, reference);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setReferenceVisible(self: *EditorState, visible: bool) HistoryError!bool {
        const image = self.document.reference orelse return false;
        var next = image;
        next.visible = visible;
        return self.setReference(next);
    }

    pub fn setReferenceOpacity(self: *EditorState, opacity: f32) HistoryError!bool {
        const image = self.document.reference orelse return false;
        var next = image;
        next.opacity = std.math.clamp(opacity, 0.0, 1.0);
        return self.setReference(next);
    }

    pub fn addNode(self: *EditorState, index: usize, node: SceneNode) HistoryError!void {
        try self.history.addNode(&self.document, index, node);
        _ = self.selectNode(node.id);
        self.markDirty();
    }

    pub fn addModelNode(
        self: *EditorState,
        definitions: []const model.Definition,
        index: usize,
        node: SceneNode,
        instance_id: Id,
        definition: *const model.Definition,
        label: []const u8,
    ) HistoryError!void {
        try self.history.addModelNode(&self.document, definitions, index, node, instance_id, definition, label);
        _ = self.selectNode(node.id);
        self.markDirty();
    }

    pub fn removeNode(self: *EditorState, id: Id) HistoryError!usize {
        const removed_count = try self.history.removeNode(&self.document, id);
        if (removed_count > 0) {
            self.markDirty();
            self.reconcileSelection();
        }
        return removed_count;
    }

    // ---- Selection-based convenience commands for inspector-facing code ----

    pub fn renameSelected(self: *EditorState, name: []const u8) HistoryError!bool {
        const id = self.selection orelse return false;
        return self.setNodeName(id, name);
    }

    pub fn setSelectedTransform(self: *EditorState, transform: model.Transform) HistoryError!bool {
        const id = self.selection orelse return false;
        return self.setNodeTransform(id, transform);
    }

    pub fn setSelectedVisible(self: *EditorState, visible: bool) HistoryError!bool {
        const id = self.selection orelse return false;
        return self.setNodeVisible(id, visible);
    }

    pub fn setSelectedField(self: *EditorState, component_name: []const u8, field_name: []const u8, value: Value) HistoryError!bool {
        const id = self.selection orelse return false;
        return self.setNodeField(id, component_name, field_name, value);
    }

    /// Apply a set of play-inspection corrections as one undoable authored-document edit.
    pub fn applyFieldChanges(self: *EditorState, label: []const u8, changes: []const history_mod.FieldChangeRequest) HistoryError!bool {
        const changed = try self.history.setFieldsBatch(&self.document, label, changes);
        if (changed) self.markDirty();
        return changed;
    }

    /// Apply a set of node transforms as one undoable authored-document edit.
    pub fn applyTransformChanges(self: *EditorState, label: []const u8, changes: []const history_mod.TransformChangeRequest) HistoryError!bool {
        const changed = try self.history.setTransformsBatch(&self.document, label, changes);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setModelParams(
        self: *EditorState,
        instance_id: Id,
        definition: *const model.Definition,
        assignments: []const model.ParamAssignment,
        definitions: []const model.Definition,
    ) !bool {
        const before = try model_io.encode(self.allocator, &self.document.models, definitions);
        defer self.allocator.free(before);
        for (assignments) |assignment| {
            try self.document.models.setParam(instance_id, definition, assignment.name, assignment.value);
        }
        const after = try model_io.encode(self.allocator, &self.document.models, definitions);
        defer self.allocator.free(after);
        const changed = try self.history.recordModelEdit(&self.document, definitions, "Edit model parameters", before, after);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setModelFieldOverride(
        self: *EditorState,
        instance_id: Id,
        path: []const u8,
        component_name: []const u8,
        field_name: []const u8,
        value: Value,
        definitions: []const model.Definition,
    ) !bool {
        const before = try model_io.encode(self.allocator, &self.document.models, definitions);
        defer self.allocator.free(before);
        try self.document.models.setFieldOverride(instance_id, path, component_name, field_name, value);
        const after = try model_io.encode(self.allocator, &self.document.models, definitions);
        defer self.allocator.free(after);
        const changed = try self.history.recordModelEdit(&self.document, definitions, "Create model override", before, after);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn setModelOverride(
        self: *EditorState,
        instance_id: Id,
        path: []const u8,
        override: model.NodeOverride,
        definitions: []const model.Definition,
    ) !bool {
        const before = try model_io.encode(self.allocator, &self.document.models, definitions);
        defer self.allocator.free(before);
        try self.document.models.setOverride(instance_id, path, override);
        const after = try model_io.encode(self.allocator, &self.document.models, definitions);
        defer self.allocator.free(after);
        const changed = try self.history.recordModelEdit(&self.document, definitions, "Edit model override", before, after);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn clearModelOverride(
        self: *EditorState,
        instance_id: Id,
        path: []const u8,
        definitions: []const model.Definition,
    ) !bool {
        const before = try model_io.encode(self.allocator, &self.document.models, definitions);
        defer self.allocator.free(before);
        const removed = try self.document.models.clearOverride(instance_id, path);
        if (!removed) return false;
        const after = try model_io.encode(self.allocator, &self.document.models, definitions);
        defer self.allocator.free(after);
        const changed = try self.history.recordModelEdit(&self.document, definitions, "Clear model override", before, after);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn recordPrefabEdit(self: *EditorState, label: []const u8, before: []const u8, after: []const u8) HistoryError!bool {
        const changed = try self.history.recordPrefabEdit(&self.document, label, before, after);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn recordDocumentEdit(
        self: *EditorState,
        definitions: []const model.Definition,
        label: []const u8,
        before: []const u8,
        after: []const u8,
    ) HistoryError!bool {
        const changed = try self.history.recordDocumentEdit(&self.document, definitions, label, before, after);
        if (changed) {
            self.markDirty();
            self.reconcileSelection();
        }
        return changed;
    }

    pub fn recordDataAssetEdit(
        self: *EditorState,
        kind: u8,
        name: []const u8,
        label: []const u8,
        before: []const u8,
        after: []const u8,
    ) HistoryError!bool {
        return self.history.recordDataAssetEdit(kind, name, label, before, after);
    }

    /// Record one sparse tilemap patch (brush/rectangle/fill) in the shared undo history.
    pub fn recordTilemapPatch(
        self: *EditorState,
        asset: []const u8,
        layer_index: usize,
        kind: tile_assets.LayerKind,
        entries: []const tile_assets.PatchEntry,
        label: []const u8,
    ) HistoryError!bool {
        const changed = try self.history.recordTilemapPatch(asset, layer_index, kind, entries, label);
        if (changed) self.markDirty();
        return changed;
    }

    /// Record a structural level asset edit in the shared undo history.
    pub fn recordLevelAssetEdit(self: *EditorState, name: []const u8, label: []const u8, before: []const u8, after: []const u8) HistoryError!bool {
        const changed = try self.history.recordLevelAssetEdit(name, label, before, after);
        if (changed) self.markDirty();
        return changed;
    }

    pub fn undo(self: *EditorState) HistoryError!void {
        try self.undoWithContext(.{});
    }

    pub fn undoWithContext(self: *EditorState, context: history_mod.TilemapContext) HistoryError!void {
        try self.history.undoContext(&self.document, context);
        self.reconcileSelection();
        self.markDirty();
    }

    pub fn redo(self: *EditorState) HistoryError!void {
        try self.redoWithContext(.{});
    }

    pub fn redoWithContext(self: *EditorState, context: history_mod.TilemapContext) HistoryError!void {
        try self.history.redoContext(&self.document, context);
        self.reconcileSelection();
        self.markDirty();
    }

    pub fn canUndo(self: *const EditorState) bool {
        return self.history.canUndo();
    }

    pub fn canRedo(self: *const EditorState) bool {
        return self.history.canRedo();
    }

    pub fn undoLabel(self: *const EditorState) ?[]const u8 {
        return self.history.undoLabel();
    }

    pub fn redoLabel(self: *const EditorState) ?[]const u8 {
        return self.history.redoLabel();
    }
};

const testing = std.testing;

const state_specs = [_]model.ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 3.0 } },
};
fn stateModelGenerator(allocator: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    _ = params;
    const children = try allocator.dupe(model.GeneratedNode, &.{.{ .key = "body", .material = "wood" }});
    return .{ .key = "", .children = children };
}
const state_definition = model.Definition{ .name = "state-box", .specs = &state_specs, .generate = stateModelGenerator };
const state_definitions = [_]model.Definition{state_definition};

test "editor state manages document edits, selection, dirty tracking, and undo/redo" {
    var state = EditorState.init(testing.allocator);
    defer state.deinit();

    const root = Id.fromWords(100, 1);
    const counter = Id.fromWords(100, 2);
    try state.addNode(0, .{ .id = root, .name = "Level", .kind = .group });
    try state.addNode(1, .{ .id = counter, .parent = root, .name = "Counter", .kind = .mesh });
    try testing.expect(state.selection.?.eql(counter));
    try testing.expect(state.isDirty());
    state.markSaved();
    try testing.expect(!state.isDirty());

    try testing.expect(state.selectNode(counter));
    try testing.expect(!state.selectNode(Id.fromWords(99, 9)));
    try testing.expectEqualStrings("Counter", state.selectedNode().?.name);

    try testing.expect(try state.renameSelected("Reception Counter"));
    try testing.expectEqualStrings("Reception Counter", state.selectedNode().?.name);
    try testing.expect(state.isDirty());

    const transform = model.Transform{ .position = .{ 1, 2, 3 }, .rotation_degrees = .{ 0, 90, 0 }, .scale = .{ 2, 2, 2 } };
    try testing.expect(try state.setSelectedTransform(transform));
    try testing.expect(try state.setSelectedField("test.Health", "current", .{ .u64 = 7 }));
    try testing.expect(try state.setNodeScript(counter, "counter_script"));
    try testing.expect(try state.setNodeVisible(counter, false));

    try state.undo();
    try testing.expect(state.selectedNode().?.visible);
    try state.undo();
    try testing.expect(state.selectedNode().?.script == null);
    try state.undo();
    try testing.expectEqual(@as(usize, 0), state.selectedNode().?.components.len);
    try state.undo();
    try testing.expect(state.selectedNode().?.transform.eql(.{}));
    try state.redo();
    try testing.expect(state.selectedNode().?.transform.eql(transform));
    try testing.expect(state.isDirty());

    // Removing a selected subtree clears selection; undoing restores both nodes.
    _ = state.selectNode(counter);
    try testing.expectEqual(@as(usize, 1), try state.removeNode(counter));
    try testing.expect(state.selection == null);
    try state.undo();
    try testing.expect(state.selectedNode() == null);
    try testing.expect(state.document.findNodeConst(counter) != null);
    _ = state.selectNode(counter);
    try testing.expectEqualStrings("Reception Counter", state.selectedNode().?.name);

    // Save/load replaces the document and resets history/dirty/selection.
    const saved = try state.encode(&state_definitions);
    defer testing.allocator.free(saved);
    state.markSaved();
    try state.loadBytes(saved, &state_definitions);
    try testing.expect(!state.isDirty());
    try testing.expect(state.selection == null);
    try testing.expect(!state.canUndo());
    try testing.expectEqual(@as(usize, 2), state.document.nodes.items.len);
    try testing.expectEqualStrings("Reception Counter", state.document.findNodeConst(counter).?.name);
}

test "editor state mobile layout is viewport-first with a toggled drawer" {
    var state = EditorState.init(testing.allocator);
    defer state.deinit();
    state.setViewportSize(1100, 700);
    try testing.expectEqual(LayoutMode.desktop, state.layout);
    try testing.expect(state.selectNode(Id.fromWords(1, 1)) == false);
    state.setPanel(.reference);
    try testing.expectEqual(Panel.reference, state.active_panel);
    try testing.expect(!state.toggleDrawer());

    state.setViewportSize(390, 780);
    try testing.expectEqual(LayoutMode.mobile, state.layout);
    try testing.expect(!state.drawer_open);
    try testing.expect(state.toggleDrawer());
    try testing.expect(state.drawer_open);
    try testing.expect(!state.isDirty());
    state.setMobilePanel(.inspector);
    try testing.expectEqual(Panel.inspector, state.active_panel);
    state.setGizmo(.rotate);
    state.setTool(.walls);
    try testing.expectEqual(GizmoMode.rotate, state.gizmo);
    try testing.expectEqual(Tool.walls, state.tool);
    state.setPlaying(true);
    try testing.expect(state.playing);
    try testing.expect(!state.drawer_open);

    // A coarse pointer switches to mobile even when the window is wide.
    state.setViewportSize(1100, 700);
    try testing.expectEqual(LayoutMode.desktop, state.layout);
    state.setCoarsePointer(true);
    try testing.expectEqual(LayoutMode.mobile, state.layout);
    state.setCoarsePointer(false);
    try testing.expectEqual(LayoutMode.desktop, state.layout);
}

test "editor state reference image edits are undoable and editor-only" {
    var state = EditorState.init(testing.allocator);
    defer state.deinit();
    try testing.expect(try state.setReference(.{
        .asset_path = "assets/plan.png",
        .position = .{ 1, 0, 2 },
        .width = 30,
        .opacity = 0.5,
        .visible = true,
    }));
    try testing.expect(state.document.reference != null);
    try testing.expect(try state.setReferenceOpacity(0.75));
    try testing.expectEqual(@as(f32, 0.75), state.document.reference.?.opacity);
    try testing.expect(try state.setReferenceVisible(false));
    try testing.expect(!state.document.reference.?.visible);
    try state.undo();
    try testing.expect(state.document.reference.?.visible);
    try state.undo();
    try testing.expectEqual(@as(f32, 0.5), state.document.reference.?.opacity);
    try testing.expect(try state.setReference(null));
    try testing.expect(state.document.reference == null);
    try state.undo();
    try testing.expectEqualStrings("assets/plan.png", state.document.reference.?.asset_path);
}

test "editor state multi-selection keeps a primary and an ordered selection set" {
    var state = EditorState.init(testing.allocator);
    defer state.deinit();

    const a = Id.fromWords(200, 1);
    const b = Id.fromWords(200, 2);
    const c = Id.fromWords(200, 3);
    try state.addNode(0, .{ .id = a, .name = "A", .kind = .group });
    try state.addNode(1, .{ .id = b, .name = "B", .kind = .group });
    try state.addNode(2, .{ .id = c, .name = "C", .kind = .group });

    // selectNode replaces the selection with the single node.
    try testing.expect(state.selectNode(a));
    try testing.expectEqual(@as(usize, 1), state.selectedCount());
    try testing.expectEqualStrings("A", state.selectedNode().?.name);
    try testing.expect(!state.isNodeSelected(b));

    // addToSelection appends without replacing the primary.
    state.addToSelection(b);
    try testing.expectEqual(@as(usize, 2), state.selectedCount());
    try testing.expect(state.isNodeSelected(a));
    try testing.expect(state.isNodeSelected(b));
    try testing.expect(state.selection.?.eql(a));
    try testing.expectEqual(@as(usize, 2), state.selectedIds().len);

    // toggleNode removes the toggled id.
    state.toggleNode(b);
    try testing.expectEqual(@as(usize, 1), state.selectedCount());
    try testing.expect(!state.isNodeSelected(b));

    // toggleNode adds an unselected id.
    state.toggleNode(b);
    try testing.expectEqual(@as(usize, 2), state.selectedCount());

    // toggling the primary falls back to the next selected id.
    state.toggleNode(a);
    try testing.expectEqual(@as(usize, 1), state.selectedCount());
    try testing.expect(!state.isNodeSelected(a));
    try testing.expect(state.selection.?.eql(b));

    // setSelection replaces the set, drops duplicates and unknown ids.
    state.setSelection(&.{ c, a, c, Id.fromWords(999, 9) });
    try testing.expectEqual(@as(usize, 2), state.selectedCount());
    try testing.expect(state.isNodeSelected(c));
    try testing.expect(state.isNodeSelected(a));
    try testing.expect(!state.isNodeSelected(b));
    try testing.expect(state.selection.?.eql(c));

    // Removing a selected node prunes it from the set.
    _ = try state.removeNode(c);
    try testing.expect(!state.isNodeSelected(c));
    try testing.expectEqual(@as(usize, 1), state.selectedCount());
    try testing.expect(state.isNodeSelected(a));
}
