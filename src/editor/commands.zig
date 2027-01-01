//! Versioned query/command boundary for non-UI clients of the editor.
//!
//! The browser UI and external controllers both mutate `EditorState`, but this module is the
//! small, explicit surface intended for automation. It deliberately does not expose pointers,
//! list indices, raw history edits, or arbitrary file access. Commands validate their complete
//! input before calling the same state methods the UI uses, so they inherit undo semantics.

const std = @import("std");
const Id = @import("../core/id.zig").Id;
const model = @import("../model.zig");
const scene_document = @import("../scene_document.zig");
const state_mod = @import("state.zig");
const history_mod = @import("history.zig");
const component_schema = @import("component_schema.zig");
const ecs_component = @import("../ecs/component.zig");
const behavior_schema = @import("../behavior_schema.zig");

const Allocator = std.mem.Allocator;
const EditorState = state_mod.EditorState;
const SceneNode = scene_document.SceneNode;

pub const api_version: u32 = 1;

pub const HostScene = struct {
    path: []const u8,
    active: bool,
    dirty: bool,
};

pub const HostPrefabEditState = struct {
    editing: ?[]const u8 = null,
    dirty: bool = false,
};

pub const HostPrefabChild = struct {
    local_id: Id,
    parent_local_id: ?Id,
    added: bool,
    name: []const u8,
    kind: []const u8,
};

pub const HostPixelState = struct {
    open: bool = false,
    asset_name: []const u8 = "",
    source_path: []const u8 = "",
    width: u32 = 0,
    height: u32 = 0,
    dirty: bool = false,
    can_undo: bool = false,
    can_redo: bool = false,
};

pub const HostTilemapLayer = struct {
    name: []const u8,
    kind: []const u8,
    visible: bool,
    locked: bool,
};

pub const HostTilemapState = struct {
    active_tilemap: ?[]const u8 = null,
    active_tileset: ?[]const u8 = null,
    active_layer: u32 = 0,
    palette_tile: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    tile_size: f32 = 0,
    layers: []HostTilemapLayer = &.{},
    tile_count: u32 = 0,
    /// One byte per one-based atlas tile id (borrowed from the active tileset asset).
    tile_flags: []const u8 = &.{},
};

pub const HostAsset = struct {
    kind: []const u8,
    name: []const u8,
    path: []const u8,
    status: []const u8,
    detail: []const u8,
};

/// One project script returned by the host. Strings are allocated from the request arena.
pub const HostScript = struct {
    name: []const u8,
    path: []const u8,
    selected: bool = false,
    valid: bool = true,
    diagnostic: []const u8 = "",
    /// Full source is only populated by `read_script`.
    source: []const u8 = "",
    /// Declared behavior name, when the script declares one.
    behavior: ?[]const u8 = null,
};

pub const HostBehaviorParam = struct {
    name: []const u8,
    label: []const u8 = "",
    kind: []const u8,
    default: []const u8 = "",
    options: []const []const u8 = &.{},
    schema: []const u8 = "",
    min: ?f64 = null,
    max: ?f64 = null,
    step: ?f64 = null,
};

pub const HostBehavior = struct {
    name: []const u8,
    label: []const u8 = "",
    script: []const u8 = "",
    params: []const HostBehaviorParam = &.{},
};

pub const HostCodeDiagnostic = struct {
    /// 1-based source line and byte column.
    line: usize = 1,
    column: usize = 1,
    end_line: usize = 1,
    end_column: usize = 1,
    message: []const u8 = "",
};

/// Snapshot of the Luau code editor owned by the host runtime.
pub const HostCodeEditorState = struct {
    open: bool = false,
    selected_script: []const u8 = "",
    script_name: []const u8 = "",
    script_path: []const u8 = "",
    dirty: bool = false,
    buffer_revision: u64 = 0,
    buffer_length: usize = 0,
    /// 1-based caret line and byte column; `caret_offset` is a 0-based byte offset.
    caret_line: usize = 1,
    caret_column: usize = 1,
    caret_offset: usize = 0,
    status: []const u8 = "",
    script_valid: bool = true,
    script_diagnostic: []const u8 = "",
    analysis_available: bool = true,
    analysis_checked: bool = false,
    analysis_pending: bool = false,
    diagnostics: []const HostCodeDiagnostic = &.{},
    source: []const u8 = "",
};

pub const Host = struct {
    userdata: ?*anyopaque = null,
    /// Persist the current project using the host's normal save path. Returns false when the
    /// host reported a failure. This covers editor-owned work (assets/manifest/prefabs) that is
    /// not represented by `EditorState.dirty` alone.
    save_project: ?*const fn (?*anyopaque) bool = null,
    /// Enter or leave Play mode using the editor's normal fork/validation path. Returns whether
    /// the editor reached the requested state.
    set_playing: ?*const fn (?*anyopaque, bool) bool = null,
    /// Reset the editor viewport camera to its authored/default view.
    reset_camera: ?*const fn (?*anyopaque) void = null,
    /// Project structure is owned by the host session rather than EditorState.
    list_scenes: ?*const fn (?*anyopaque, Allocator) anyerror![]HostScene = null,
    open_scene: ?*const fn (?*anyopaque, []const u8) bool = null,
    create_scene: ?*const fn (?*anyopaque) bool = null,
    /// Script listing/reading. Both allocate result strings from the request arena.
    list_scripts: ?*const fn (?*anyopaque, Allocator) anyerror![]HostScript = null,
    read_script: ?*const fn (?*anyopaque, Allocator, ?[]const u8) anyerror!?HostScript = null,
    create_script: ?*const fn (?*anyopaque, []const u8, ?[]const u8) bool = null,
    select_script: ?*const fn (?*anyopaque, []const u8) bool = null,
    reload_script: ?*const fn (?*anyopaque, []const u8) bool = null,
    /// Script-declared behavior schemas.
    list_behaviors: ?*const fn (?*anyopaque, Allocator) anyerror![]HostBehavior = null,
    /// Built-in Luau code editor host state and operations.
    code_editor_state: ?*const fn (?*anyopaque, Allocator) anyerror!HostCodeEditorState = null,
    code_editor_open: ?*const fn (?*anyopaque, []const u8) bool = null,
    code_editor_close: ?*const fn (?*anyopaque, bool) bool = null,
    code_editor_save: ?*const fn (?*anyopaque) bool = null,
    code_editor_revert: ?*const fn (?*anyopaque) bool = null,
    code_editor_set_source: ?*const fn (?*anyopaque, []const u8) bool = null,
    code_editor_replace_range: ?*const fn (?*anyopaque, usize, usize, []const u8) bool = null,
    /// Asset catalog and prefab authoring.
    list_assets: ?*const fn (?*anyopaque, Allocator) anyerror![]HostAsset = null,
    place_prefab: ?*const fn (?*anyopaque, []const u8, ?Id, [3]f32) ?Id = null,
    promote_prefab: ?*const fn (?*anyopaque, Id, []const u8) bool = null,
    prefab_edit_state: ?*const fn (?*anyopaque) HostPrefabEditState = null,
    open_prefab_source: ?*const fn (?*anyopaque, []const u8) bool = null,
    finish_prefab_edit: ?*const fn (?*anyopaque) bool = null,
    save_prefab_edit: ?*const fn (?*anyopaque) bool = null,
    inspect_prefab: ?*const fn (?*anyopaque, Allocator, Id) anyerror!?[]HostPrefabChild = null,
    set_prefab_child_transform: ?*const fn (?*anyopaque, Id, Id, bool, model.Transform) bool = null,
    reset_prefab_child_transform: ?*const fn (?*anyopaque, Id, Id, bool) bool = null,
    set_prefab_child_visible: ?*const fn (?*anyopaque, Id, Id, bool, bool) bool = null,
    remove_prefab_child: ?*const fn (?*anyopaque, Id, Id, bool) bool = null,
    set_prefab_child_field: ?*const fn (?*anyopaque, Id, Id, bool, []const u8, []const u8, ecs_component.Value) bool = null,
    clear_prefab_child_field: ?*const fn (?*anyopaque, Id, Id, bool, []const u8, []const u8) bool = null,
    import_model: ?*const fn (?*anyopaque, []const u8, []const u8, bool) bool = null,
    delete_model: ?*const fn (?*anyopaque, []const u8) bool = null,
    tilemap_state: ?*const fn (?*anyopaque, Allocator) anyerror!HostTilemapState = null,
    tilemap_create_node: ?*const fn (?*anyopaque) ?Id = null,
    tilemap_add_layer: ?*const fn (?*anyopaque) bool = null,
    tilemap_set_active_layer: ?*const fn (?*anyopaque, u32) bool = null,
    tilemap_set_tile: ?*const fn (?*anyopaque, i32, i32, u32) bool = null,
    tilemap_set_palette_tile: ?*const fn (?*anyopaque, u32) bool = null,
    tilemap_set_tile_flags: ?*const fn (?*anyopaque, ?[]const u8, u32, u8) bool = null,
    pixel_state: ?*const fn (?*anyopaque) HostPixelState = null,
    pixel_open: ?*const fn (?*anyopaque, []const u8) bool = null,
    pixel_set: ?*const fn (?*anyopaque, i32, i32, [4]u8, bool) bool = null,
    pixel_get: ?*const fn (?*anyopaque, i32, i32) ?[4]u8 = null,
    pixel_history: ?*const fn (?*anyopaque, bool) bool = null,
    pixel_save: ?*const fn (?*anyopaque) bool = null,
    pixel_close: ?*const fn (?*anyopaque, bool) bool = null,
};

pub const Options = struct {
    playing: bool = false,
    tilemap_context: history_mod.TilemapContext = .{},
    host: ?Host = null,
};

pub const Result = struct {
    bytes: []u8,
    /// A command was accepted (queries and failed commands return false).
    command_applied: bool = false,
    /// Authored document bytes may have changed.
    document_changed: bool = false,
    /// Presentation state (such as selection) changed without touching the document.
    presentation_changed: bool = false,
};

const List = std.ArrayList(u8);

/// Handle one JSON request. The returned bytes are owned by `allocator`.
pub fn handle(
    allocator: Allocator,
    state: *EditorState,
    request_bytes: []const u8,
    options: Options,
) !Result {
    var out: List = .empty;
    errdefer out.deinit(allocator);
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const parsed = std.json.parseFromSlice(std.json.Value, arena, request_bytes, .{}) catch {
        _ = try writeError(&out, allocator, state.revision, "invalid_json", "Request body is not valid JSON");
        return .{ .bytes = try out.toOwnedSlice(allocator) };
    };
    const root = switch (parsed.value) {
        .object => |object| object,
        else => {
            _ = try writeError(&out, allocator, state.revision, "invalid_request", "Request must be a JSON object");
            return .{ .bytes = try out.toOwnedSlice(allocator) };
        },
    };

    const kind = stringField(root, "kind") orelse {
        _ = try writeError(&out, allocator, state.revision, "invalid_request", "Missing string field 'kind'");
        return .{ .bytes = try out.toOwnedSlice(allocator) };
    };
    const name = stringField(root, "name") orelse {
        _ = try writeError(&out, allocator, state.revision, "invalid_request", "Missing string field 'name'");
        return .{ .bytes = try out.toOwnedSlice(allocator) };
    };
    const arguments = if (root.get("arguments")) |value| switch (value) {
        .object => |object| object,
        .null => emptyArguments(arena),
        else => {
            _ = try writeError(&out, allocator, state.revision, "invalid_request", "'arguments' must be an object");
            return .{ .bytes = try out.toOwnedSlice(allocator) };
        },
    } else emptyArguments(arena);

    if (std.mem.eql(u8, kind, "query")) {
        const handled = try handleQuery(&out, allocator, arena, state, name, arguments, options);
        if (!handled) {
            _ = try writeError(&out, allocator, state.revision, "unknown_query", "Unknown query");
        }
        return .{ .bytes = try out.toOwnedSlice(allocator) };
    }
    if (!std.mem.eql(u8, kind, "command")) {
        _ = try writeError(&out, allocator, state.revision, "invalid_request", "'kind' must be 'query' or 'command'");
        return .{ .bytes = try out.toOwnedSlice(allocator) };
    }

    var applied = false;
    var document_changed = false;
    var presentation_changed = false;
    const handled = try handleCommand(
        &out,
        allocator,
        arena,
        state,
        name,
        arguments,
        options,
        &applied,
        &document_changed,
        &presentation_changed,
    );
    if (!handled) {
        _ = try writeError(&out, allocator, state.revision, "unknown_command", "Unknown command");
    }
    return .{
        .bytes = try out.toOwnedSlice(allocator),
        .command_applied = applied,
        .document_changed = document_changed,
        .presentation_changed = presentation_changed,
    };
}

fn emptyArguments(allocator: Allocator) std.json.ObjectMap {
    return switch (std.json.parseFromSliceLeaky(std.json.Value, allocator, "{}", .{}) catch unreachable) {
        .object => |object| object,
        else => unreachable,
    };
}

fn handleQuery(
    out: *List,
    allocator: Allocator,
    arena: Allocator,
    state: *const EditorState,
    name: []const u8,
    args: std.json.ObjectMap,
    options: Options,
) !bool {
    if (std.mem.eql(u8, name, "editor.get_state")) {
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{");
        try appendString(out, allocator, "scene_name");
        try out.append(allocator, ':');
        try appendJsonString(out, allocator, state.document.name);
        try appendBoolField(out, allocator, "dirty", state.dirty);
        try appendBoolField(out, allocator, "playing", options.playing);
        try out.appendSlice(allocator, ",\"agent_relay\":");
        try appendJsonString(out, allocator, @tagName(state.agent_relay));
        try appendBoolField(out, allocator, "can_undo", state.canUndo());
        try appendBoolField(out, allocator, "can_redo", state.canRedo());
        try out.appendSlice(allocator, ",\"undo_label\":");
        try appendOptionalString(out, allocator, state.undoLabel());
        try out.appendSlice(allocator, ",\"redo_label\":");
        try appendOptionalString(out, allocator, state.redoLabel());
        try out.appendSlice(allocator, ",\"selection\":[");
        for (state.selection_ids.items, 0..) |id, index| {
            if (index != 0) try out.append(allocator, ',');
            try appendId(out, allocator, id);
        }
        try out.appendSlice(allocator, "],\"node_count\":");
        try appendFmt(out, allocator, "{d}", .{state.document.nodes.items.len});
        try out.appendSlice(allocator, "}}");
        return true;
    }
    if (std.mem.eql(u8, name, "scene.get_tree")) {
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"nodes\":[");
        for (state.document.nodes.items, 0..) |node, index| {
            if (index != 0) try out.append(allocator, ',');
            try appendNode(out, allocator, state, &node, false);
        }
        try out.appendSlice(allocator, "]}}");
        return true;
    }
    if (std.mem.eql(u8, name, "tilemap.get_state")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        const get_state = host.tilemap_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        const tilemap = get_state(host.userdata, allocator) catch |err| {
            try writeHostError(out, allocator, state, "tilemap_failed", "Could not read tilemap state", err);
            return true;
        };
        defer if (tilemap.layers.len != 0) allocator.free(tilemap.layers);
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"active_tilemap\":");
        if (tilemap.active_tilemap) |map_name| try appendJsonString(out, allocator, map_name) else try out.appendSlice(allocator, "null");
        try out.appendSlice(allocator, ",\"active_tileset\":");
        if (tilemap.active_tileset) |set_name| try appendJsonString(out, allocator, set_name) else try out.appendSlice(allocator, "null");
        try appendFmt(out, allocator, ",\"active_layer\":{d},\"palette_tile\":{d},\"width\":{d},\"height\":{d},\"tile_size\":{d},\"layers\":[", .{ tilemap.active_layer, tilemap.palette_tile, tilemap.width, tilemap.height, tilemap.tile_size });
        for (tilemap.layers, 0..) |layer, index| {
            if (index != 0) try out.append(allocator, ',');
            try out.appendSlice(allocator, "{\"name\":");
            try appendJsonString(out, allocator, layer.name);
            try out.appendSlice(allocator, ",\"kind\":");
            try appendJsonString(out, allocator, layer.kind);
            try appendBoolField(out, allocator, "visible", layer.visible);
            try appendBoolField(out, allocator, "locked", layer.locked);
            try out.append(allocator, '}');
        }
        try appendFmt(out, allocator, "],\"tile_count\":{d},\"tile_flags\":[", .{tilemap.tile_count});
        for (tilemap.tile_flags, 0..) |flags, index| {
            if (index != 0) try out.append(allocator, ',');
            try appendFmt(out, allocator, "{d}", .{flags});
        }
        try out.appendSlice(allocator, "]}}");
        return true;
    }
    if (std.mem.eql(u8, name, "pixel_editor.get_state") or std.mem.eql(u8, name, "pixel_editor.get_pixel")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        const get_state = host.pixel_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        const pixel_state = get_state(host.userdata);
        if (std.mem.eql(u8, name, "pixel_editor.get_pixel")) {
            if (!pixel_state.open) {
                _ = try writeError(out, allocator, state.revision, "pixel_editor_closed", "No pixel document is open");
                return true;
            }
            const x = try integerArgument(out, allocator, state, args, "x") orelse return true;
            const y = try integerArgument(out, allocator, state, args, "y") orelse return true;
            if (x > std.math.maxInt(i32) or y > std.math.maxInt(i32)) {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Pixel coordinates are out of range");
                return true;
            }
            const get_pixel = host.pixel_get orelse {
                _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
                return true;
            };
            const color = get_pixel(host.userdata, @intCast(x), @intCast(y)) orelse {
                _ = try writeError(out, allocator, state.revision, "not_found", "Pixel coordinates are outside the open image");
                return true;
            };
            try writeOkPrefix(out, allocator, state.revision);
            try out.appendSlice(allocator, "\"data\":{\"x\":");
            try appendFmt(out, allocator, "{d},\"y\":{d},\"color\":[{d},{d},{d},{d}]}}}}", .{ x, y, color[0], color[1], color[2], color[3] });
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"open\":");
        try out.appendSlice(allocator, if (pixel_state.open) "true" else "false");
        try out.appendSlice(allocator, ",\"asset_name\":");
        try appendJsonString(out, allocator, pixel_state.asset_name);
        try out.appendSlice(allocator, ",\"source_path\":");
        try appendJsonString(out, allocator, pixel_state.source_path);
        try appendFmt(out, allocator, ",\"width\":{d},\"height\":{d}", .{ pixel_state.width, pixel_state.height });
        try appendBoolField(out, allocator, "dirty", pixel_state.dirty);
        try appendBoolField(out, allocator, "can_undo", pixel_state.can_undo);
        try appendBoolField(out, allocator, "can_redo", pixel_state.can_redo);
        try out.appendSlice(allocator, "}}");
        return true;
    }
    if (std.mem.eql(u8, name, "asset.list")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the asset catalog");
            return true;
        };
        const list_assets = host.list_assets orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the asset catalog");
            return true;
        };
        const kind_filter = stringField(args, "kind");
        const assets = list_assets(host.userdata, allocator) catch |err| {
            try writeHostError(out, allocator, state, "asset_failed", "Could not list project assets", err);
            return true;
        };
        defer allocator.free(assets);
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"assets\":[");
        var emitted: usize = 0;
        for (assets) |asset| {
            if (kind_filter) |filter| {
                if (!std.mem.eql(u8, asset.kind, filter)) continue;
            }
            if (emitted != 0) try out.append(allocator, ',');
            emitted += 1;
            try out.appendSlice(allocator, "{\"kind\":");
            try appendJsonString(out, allocator, asset.kind);
            try out.appendSlice(allocator, ",\"name\":");
            try appendJsonString(out, allocator, asset.name);
            try out.appendSlice(allocator, ",\"path\":");
            try appendJsonString(out, allocator, asset.path);
            try out.appendSlice(allocator, ",\"status\":");
            try appendJsonString(out, allocator, asset.status);
            try out.appendSlice(allocator, ",\"detail\":");
            try appendJsonString(out, allocator, asset.detail);
            try out.append(allocator, '}');
        }
        try out.appendSlice(allocator, "]}}");
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.get_edit_state")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab sessions");
            return true;
        };
        const get_state = host.prefab_edit_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab sessions");
            return true;
        };
        const prefab_state = get_state(host.userdata);
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"editing\":");
        if (prefab_state.editing) |prefab_name| {
            try appendJsonString(out, allocator, prefab_name);
        } else {
            try out.appendSlice(allocator, "null");
        }
        try appendBoolField(out, allocator, "dirty", prefab_state.dirty);
        try out.appendSlice(allocator, "}}");
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.inspect_instance")) {
        const id_text = stringField(args, "id") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'id'");
            return true;
        };
        const instance_id = parseId(id_text) orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'id' must be a 32-character hexadecimal node id");
            return true;
        };
        const node = state.document.findNodeConst(instance_id) orelse {
            _ = try writeError(out, allocator, state.revision, "not_found", "No node has that id");
            return true;
        };
        if (node.kind != .prefab_instance) {
            _ = try writeError(out, allocator, state.revision, "not_prefab_instance", "Node is not a prefab instance");
            return true;
        }
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
            return true;
        };
        const inspect_prefab = host.inspect_prefab orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
            return true;
        };
        const children = (inspect_prefab(host.userdata, allocator, instance_id) catch |err| {
            try writeHostError(out, allocator, state, "prefab_inspect_failed", "Could not inspect prefab instance", err);
            return true;
        }) orelse {
            _ = try writeError(out, allocator, state.revision, "not_prefab_instance", "Node is not a prefab instance");
            return true;
        };
        defer allocator.free(children);
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"instance_id\":");
        try appendId(out, allocator, instance_id);
        try out.appendSlice(allocator, ",\"children\":[");
        for (children, 0..) |child, index| {
            if (index != 0) try out.append(allocator, ',');
            try out.appendSlice(allocator, "{\"local_id\":");
            try appendId(out, allocator, child.local_id);
            try out.appendSlice(allocator, ",\"parent_local_id\":");
            if (child.parent_local_id) |parent| {
                try appendId(out, allocator, parent);
            } else {
                try out.appendSlice(allocator, "null");
            }
            try appendBoolField(out, allocator, "added", child.added);
            try out.appendSlice(allocator, ",\"name\":");
            try appendJsonString(out, allocator, child.name);
            try out.appendSlice(allocator, ",\"kind\":");
            try appendJsonString(out, allocator, child.kind);
            try out.append(allocator, '}');
        }
        try out.appendSlice(allocator, "]}}");
        return true;
    }
    if (std.mem.eql(u8, name, "project.list_scenes")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scenes");
            return true;
        };
        const list_scenes = host.list_scenes orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scenes");
            return true;
        };
        const scenes = list_scenes(host.userdata, allocator) catch |err| {
            try writeHostError(out, allocator, state, "project_failed", "Could not list project scenes", err);
            return true;
        };
        defer allocator.free(scenes);
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"scenes\":[");
        for (scenes, 0..) |scene, index| {
            if (index != 0) try out.append(allocator, ',');
            try out.appendSlice(allocator, "{\"path\":");
            try appendJsonString(out, allocator, scene.path);
            try appendBoolField(out, allocator, "active", scene.active);
            try appendBoolField(out, allocator, "dirty", scene.dirty);
            try out.append(allocator, '}');
        }
        try out.appendSlice(allocator, "]}}");
        return true;
    }
    if (std.mem.eql(u8, name, "schema.list_components")) {
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"components\":[");
        for (component_schema.components, 0..) |spec, spec_index| {
            if (spec_index != 0) try out.append(allocator, ',');
            try out.appendSlice(allocator, "{\"name\":");
            try appendJsonString(out, allocator, spec.name);
            try out.appendSlice(allocator, ",\"label\":");
            try appendJsonString(out, allocator, spec.label);
            try out.appendSlice(allocator, ",\"category\":");
            try appendJsonString(out, allocator, spec.category);
            try out.appendSlice(allocator, ",\"fields\":[");
            for (spec.fields, 0..) |field, field_index| {
                if (field_index != 0) try out.append(allocator, ',');
                try out.appendSlice(allocator, "{\"name\":");
                try appendJsonString(out, allocator, field.name);
                try out.appendSlice(allocator, ",\"label\":");
                try appendJsonString(out, allocator, field.label);
                try out.appendSlice(allocator, ",\"kind\":");
                try appendJsonString(out, allocator, @tagName(field.kind));
                const default_value = component_schema.defaultValue(&field);
                const default_text = try component_schema.formatValue(allocator, &field, default_value);
                defer allocator.free(default_text);
                try out.appendSlice(allocator, ",\"default\":");
                try appendJsonString(out, allocator, default_text);
                if (field.min) |minimum| try appendFmt(out, allocator, ",\"min\":{d}", .{minimum});
                if (field.max) |maximum| try appendFmt(out, allocator, ",\"max\":{d}", .{maximum});
                if (field.step) |step| try appendFmt(out, allocator, ",\"step\":{d}", .{step});
                if (field.enum_names.len > 0) {
                    try out.appendSlice(allocator, ",\"choices\":[");
                    for (field.enum_names, 0..) |choice, choice_index| {
                        if (choice_index != 0) try out.append(allocator, ',');
                        try appendJsonString(out, allocator, choice);
                    }
                    try out.append(allocator, ']');
                }
                try out.append(allocator, '}');
            }
            try out.appendSlice(allocator, "]}");
        }
        try out.appendSlice(allocator, "]}}");
        return true;
    }
    if (std.mem.eql(u8, name, "scene.get_node")) {
        const id_text = stringField(args, "id") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'id'");
            return true;
        };
        const id = parseId(id_text) orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'id' must be a 32-character hexadecimal node id");
            return true;
        };
        const node = state.document.findNodeConst(id) orelse {
            _ = try writeError(out, allocator, state.revision, "not_found", "No node has that id");
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":");
        try appendNode(out, allocator, state, node, true);
        try out.append(allocator, '}');
        return true;
    }
    if (std.mem.eql(u8, name, "script.list")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const list_scripts = host.list_scripts orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const scripts = list_scripts(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "script_failed", "Could not list scripts", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"scripts\":[");
        for (scripts, 0..) |script, index| {
            if (index != 0) try out.append(allocator, ',');
            try appendHostScript(out, allocator, &script, false);
        }
        try out.appendSlice(allocator, "]}}");
        return true;
    }
    if (std.mem.eql(u8, name, "script.get")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const read_script = host.read_script orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        var resolved_name: ?[]const u8 = null;
        if (args.get("name")) |value| switch (value) {
            .string => |text| resolved_name = text,
            .null => {},
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'name' must be a string or null");
                return true;
            },
        };
        const script = (read_script(host.userdata, arena, resolved_name) catch |err| {
            try writeHostError(out, allocator, state, "script_failed", "Could not read script", err);
            return true;
        }) orelse {
            _ = try writeError(out, allocator, state.revision, "not_found", if (resolved_name == null) "No script is selected" else "No script has that name");
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":");
        try appendHostScript(out, allocator, &script, true);
        try out.append(allocator, '}');
        return true;
    }
    if (std.mem.eql(u8, name, "schema.list_behaviors")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose behavior schemas");
            return true;
        };
        const list_behaviors = host.list_behaviors orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose behavior schemas");
            return true;
        };
        const behaviors = list_behaviors(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "behavior_failed", "Could not list behavior schemas", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"behaviors\":[");
        for (behaviors, 0..) |behavior, index| {
            if (index != 0) try out.append(allocator, ',');
            try appendHostBehavior(out, allocator, &behavior);
        }
        try out.appendSlice(allocator, "]}}");
        return true;
    }
    if (std.mem.eql(u8, name, "code_editor.get_state")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const code_editor_state = host.code_editor_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const editor_state = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":");
        try appendCodeEditorState(out, allocator, &editor_state);
        try out.append(allocator, '}');
        return true;
    }
    return false;
}

fn handleCommand(
    out: *List,
    allocator: Allocator,
    arena: Allocator,
    state: *EditorState,
    name: []const u8,
    args: std.json.ObjectMap,
    options: Options,
    applied: *bool,
    document_changed: *bool,
    presentation_changed: *bool,
) !bool {
    if (std.mem.eql(u8, name, "scene.node.create")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const raw_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        const trimmed = std.mem.trim(u8, raw_name, " \t\r\n");
        if (trimmed.len == 0 or trimmed.len > 200) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Node name must contain 1-200 characters");
            return true;
        }
        var parent: ?Id = null;
        if (args.get("parent_id")) |parent_value| switch (parent_value) {
            .null => {},
            .string => |text| {
                const parent_id = parseId(text) orelse {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'parent_id' must be a 32-character hexadecimal node id or null");
                    return true;
                };
                const parent_node = state.document.findNodeConst(parent_id) orelse {
                    _ = try writeError(out, allocator, state.revision, "not_found", "Parent node does not exist");
                    return true;
                };
                if (inPrefabTree(state, parent_node)) {
                    _ = try writeError(out, allocator, state.revision, "unsupported_node", "Agent edits inside prefab instance trees are not supported yet");
                    return true;
                }
                parent = parent_id;
            },
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'parent_id' must be a string or null");
                return true;
            },
        };
        var transform = model.Transform{};
        if (!try parseTransform(out, allocator, state.revision, args, &transform, true)) return true;
        const id = allocateNodeId(state);
        try state.addNode(state.document.nodes.items.len, .{
            .id = id,
            .parent = parent,
            .name = trimmed,
            .kind = .group,
            .transform = transform,
        });
        const node = state.document.findNodeConst(id).?;
        try writeMutationOk(out, allocator, state, true, "node", node);
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.create_cube")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        var parent = defaultParentId(state);
        if (args.get("parent_id")) |parent_value| switch (parent_value) {
            .null => parent = null,
            .string => |text| {
                const parent_id = parseId(text) orelse {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'parent_id' must be a 32-character hexadecimal node id or null");
                    return true;
                };
                const parent_node = state.document.findNodeConst(parent_id) orelse {
                    _ = try writeError(out, allocator, state.revision, "not_found", "Parent node does not exist");
                    return true;
                };
                if (parent_node.locked) {
                    _ = try writeError(out, allocator, state.revision, "node_locked", "Parent node is locked");
                    return true;
                }
                if (inPrefabTree(state, parent_node)) {
                    _ = try writeError(out, allocator, state.revision, "unsupported_node", "Agent edits inside prefab instance trees are not supported yet");
                    return true;
                }
                parent = parent_id;
            },
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'parent_id' must be a string or null");
                return true;
            },
        };
        var transform = model.Transform{ .position = .{ 0, 0.5, 0 }, .scale = .{ 0.5, 0.5, 0.5 } };
        if (!try parseTransform(out, allocator, state.revision, args, &transform, true)) return true;
        const cube_name = stringField(args, "name") orelse "Cube";
        if (cube_name.len == 0 or cube_name.len > 200) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Node name must contain 1-200 characters");
            return true;
        }
        const id = allocateNodeId(state);
        const tint = [4]f32{ 0.9, 0.72, 0.32, 1.0 };
        var fields = [_]model.FieldValue{
            .{ .name = "mesh", .value = .{ .u64 = 1 } },
            .{ .name = "tint", .value = .{ .bytes = std.mem.sliceAsBytes(&tint) } },
            .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.MeshInstance3D", .fields = &fields },
        };
        try state.addNode(state.document.nodes.items.len, .{
            .id = id,
            .parent = parent,
            .name = cube_name,
            .kind = .mesh,
            .transform = transform,
            .components = &components,
        });
        try writeMutationOk(out, allocator, state, true, "node", state.document.findNodeConst(id).?);
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.duplicate")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try editableNode(out, allocator, state, args) orelse return true;
        if (node.kind == .prefab_instance) {
            _ = try writeError(out, allocator, state.revision, "unsupported_node", "Duplicating a prefab instance needs prefab-aware handling that is not exposed yet");
            return true;
        }
        const new_id = allocateNodeId(state);
        const created = state.duplicateNode(node.id, new_id) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        if (created == null) {
            _ = try writeError(out, allocator, state.revision, "not_found", "The source node no longer exists");
            return true;
        }
        try writeMutationOk(out, allocator, state, true, "node", state.document.findNodeConst(created.?).?);
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.set_visible")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try editableNode(out, allocator, state, args) orelse return true;
        const visible = boolArgument(args, "visible") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing boolean argument 'visible'");
            return true;
        };
        const changed = state.setNodeVisible(node.id, visible) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.set_locked")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const locked = boolArgument(args, "locked") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing boolean argument 'locked'");
            return true;
        };
        const changed = state.setNodeLocked(node.id, locked) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.set_parent")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try editableNode(out, allocator, state, args) orelse return true;
        var new_parent: ?Id = null;
        if (args.get("parent_id")) |parent_value| switch (parent_value) {
            .null => {},
            .string => |text| {
                const parent_id = parseId(text) orelse {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'parent_id' must be a 32-character hexadecimal node id or null");
                    return true;
                };
                const parent_node = state.document.findNodeConst(parent_id) orelse {
                    _ = try writeError(out, allocator, state.revision, "not_found", "Parent node does not exist");
                    return true;
                };
                if (parent_node.locked) {
                    _ = try writeError(out, allocator, state.revision, "node_locked", "Parent node is locked");
                    return true;
                }
                if (inPrefabTree(state, parent_node)) {
                    _ = try writeError(out, allocator, state.revision, "unsupported_node", "Agent edits inside prefab instance trees are not supported yet");
                    return true;
                }
                new_parent = parent_id;
            },
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'parent_id' must be a string or null");
                return true;
            },
        };
        const changed = state.setNodeParent(node.id, new_parent) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.delete")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try editableNode(out, allocator, state, args) orelse return true;
        var ids: std.ArrayListUnmanaged(Id) = .empty;
        defer ids.deinit(allocator);
        try ids.append(allocator, node.id);
        var cursor: usize = 0;
        while (cursor < ids.items.len) : (cursor += 1) {
            for (state.document.nodes.items) |candidate| {
                const parent = candidate.parent orelse continue;
                if (!parent.eql(ids.items[cursor])) continue;
                try ids.append(allocator, candidate.id);
            }
        }
        for (ids.items) |id| {
            const entry = state.document.findNodeConst(id).?;
            if (entry.locked) {
                _ = try writeError(out, allocator, state.revision, "node_locked", "The node or one of its descendants is locked");
                return true;
            }
            if (entry.kind != .prefab_instance and inPrefabTree(state, entry)) {
                _ = try writeError(out, allocator, state.revision, "unsupported_node", "Agent edits inside prefab instance trees are not supported yet");
                return true;
            }
        }
        var remaining_roots: usize = 0;
        for (state.document.nodes.items) |candidate| {
            if (candidate.parent != null) continue;
            var removed = false;
            for (ids.items) |id| {
                if (candidate.id.eql(id)) removed = true;
            }
            if (!removed) remaining_roots += 1;
        }
        if (remaining_roots == 0) {
            _ = try writeError(out, allocator, state.revision, "invalid_operation", "Deleting these nodes would leave the scene without a root node");
            return true;
        }
        const removed_count = state.removeNodes(ids.items, "Agent delete node") catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try appendFmt(out, allocator, "\"data\":{{\"changed\":true,\"deleted_count\":{d}}}}}", .{removed_count});
        applied.* = true;
        document_changed.* = removed_count > 0;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.set_child_field") or std.mem.eql(u8, name, "prefab.clear_child_field")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const target = try prefabChildArguments(out, allocator, state, args) orelse return true;
        const component_name = stringField(args, "component") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'component'");
            return true;
        };
        const field_name = stringField(args, "field") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'field'");
            return true;
        };
        const spec = findComponentSpec(component_name) orelse {
            _ = try writeError(out, allocator, state.revision, "unknown_component", "No such component in the component catalog");
            return true;
        };
        const field = findComponentField(spec, field_name) orelse {
            _ = try writeError(out, allocator, state.revision, "unknown_field", "No such field on that component");
            return true;
        };
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
            return true;
        };
        const clearing = std.mem.eql(u8, name, "prefab.clear_child_field");
        var changed = false;
        if (clearing) {
            const clear_child = host.clear_prefab_child_field orelse {
                _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
                return true;
            };
            changed = clear_child(host.userdata, target.instance_id, target.local_id, target.added, component_name, field_name);
        } else {
            const value = args.get("value") orelse {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing argument 'value'");
                return true;
            };
            const text = (try jsonValueToText(allocator, value)) orelse {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Field value must be a string, number, boolean, or array of numbers");
                return true;
            };
            defer allocator.free(text);
            var parsed = component_schema.parseValue(allocator, field, text) catch |err| {
                try writeHostError(out, allocator, state, "invalid_value", "Value is not valid for this field", err);
                return true;
            };
            defer parsed.deinit(allocator);
            const set_child = host.set_prefab_child_field orelse {
                _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
                return true;
            };
            changed = set_child(host.userdata, target.instance_id, target.local_id, target.added, component_name, field_name, parsed.value);
        }
        if (!changed) {
            _ = try writeError(out, allocator, state.revision, "prefab_override_failed", "The editor could not change that prefab field; check the target ids, component presence, lock state, and editor message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.set_child_transform") or std.mem.eql(u8, name, "prefab.reset_child_transform")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const target = try prefabChildArguments(out, allocator, state, args) orelse return true;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
            return true;
        };
        const reset = std.mem.eql(u8, name, "prefab.reset_child_transform");
        var changed = false;
        if (reset) {
            const reset_child = host.reset_prefab_child_transform orelse {
                _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
                return true;
            };
            changed = reset_child(host.userdata, target.instance_id, target.local_id, target.added);
        } else {
            const transform_value = args.get("transform") orelse {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing object argument 'transform'");
                return true;
            };
            const transform_object = switch (transform_value) {
                .object => |object| object,
                else => {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'transform' must be an object");
                    return true;
                },
            };
            if (transform_object.get("position") == null or transform_object.get("rotation_degrees") == null or transform_object.get("scale") == null) {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Prefab child transform replacement requires position, rotation_degrees, and scale");
                return true;
            }
            var transform = model.Transform{};
            if (!try parseTransform(out, allocator, state.revision, args, &transform, false)) return true;
            const set_child = host.set_prefab_child_transform orelse {
                _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
                return true;
            };
            changed = set_child(host.userdata, target.instance_id, target.local_id, target.added, transform);
        }
        if (!changed) {
            _ = try writeError(out, allocator, state.revision, "prefab_override_failed", "The editor could not change that prefab child; check the instance/child ids, lock state, and editor message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.set_child_visible")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const target = try prefabChildArguments(out, allocator, state, args) orelse return true;
        const visible = boolArgument(args, "visible") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing boolean argument 'visible'");
            return true;
        };
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
            return true;
        };
        const set_child = host.set_prefab_child_visible orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
            return true;
        };
        if (!set_child(host.userdata, target.instance_id, target.local_id, target.added, visible)) {
            _ = try writeError(out, allocator, state.revision, "prefab_override_failed", "The editor could not change prefab child visibility; check the ids and editor message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.remove_child")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const target = try prefabChildArguments(out, allocator, state, args) orelse return true;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
            return true;
        };
        const remove_child = host.remove_prefab_child orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab instances");
            return true;
        };
        if (!remove_child(host.userdata, target.instance_id, target.local_id, target.added)) {
            _ = try writeError(out, allocator, state.revision, "prefab_override_failed", "The editor could not remove that prefab child; check the ids and editor message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "pixel_editor.open")) {
        if (state.playing) return writeError(out, allocator, state.revision, "unavailable", "Stop Play before opening the pixel editor");
        const asset_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        const open = host.pixel_open orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        if (!open(host.userdata, asset_name)) {
            _ = try writeError(out, allocator, state.revision, "pixel_open_failed", "Could not open that image in the pixel editor; save or close the current pixel document first and verify the asset name");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"asset_name\":");
        try appendJsonString(out, allocator, asset_name);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "pixel_editor.set_pixel")) {
        const x = try integerArgument(out, allocator, state, args, "x") orelse return true;
        const y = try integerArgument(out, allocator, state, args, "y") orelse return true;
        if (x > std.math.maxInt(i32) or y > std.math.maxInt(i32)) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Pixel coordinates are out of range");
            return true;
        }
        const color_value = args.get("color") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing color argument 'color' as [r,g,b,a]");
            return true;
        };
        const color_array = switch (color_value) {
            .array => |array| array,
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'color' must be [r,g,b,a] with values 0-255");
                return true;
            },
        };
        if (color_array.items.len != 4) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'color' must be [r,g,b,a] with values 0-255");
            return true;
        }
        var color: [4]u8 = undefined;
        for (color_array.items, 0..) |item, index| {
            switch (item) {
                .integer => |number| {
                    if (number < 0 or number > 255) {
                        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'color' values must be 0-255");
                        return true;
                    }
                    color[index] = @intCast(number);
                },
                else => {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'color' values must be integers 0-255");
                    return true;
                },
            }
        }
        const fill = boolArgument(args, "fill") orelse false;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        const set_pixel = host.pixel_set orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        if (!set_pixel(host.userdata, @intCast(x), @intCast(y), color, fill)) {
            _ = try writeError(out, allocator, state.revision, "pixel_edit_failed", "Could not edit that pixel; check that the pixel editor is open and coordinates are in bounds");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "pixel_editor.undo") or std.mem.eql(u8, name, "pixel_editor.redo")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        const history = host.pixel_history orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        const redo = std.mem.eql(u8, name, "pixel_editor.redo");
        if (!history(host.userdata, redo)) {
            _ = try writeError(out, allocator, state.revision, "nothing_to_undo", if (redo) "There is no pixel redo step" else "There is no pixel undo step");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "pixel_editor.save")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        const save = host.pixel_save orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        if (!save(host.userdata)) {
            _ = try writeError(out, allocator, state.revision, "pixel_save_failed", "The pixel document could not be saved; check the editor status message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"saved\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "pixel_editor.close")) {
        const discard = boolArgument(args, "discard") orelse false;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        const close = host.pixel_close orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the pixel editor");
            return true;
        };
        if (!close(host.userdata, discard)) {
            _ = try writeError(out, allocator, state.revision, "pixel_close_failed", "The pixel document has unsaved changes; save it or pass discard=true");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "tilemap.create_node")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        const create = host.tilemap_create_node orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        const id = create(host.userdata) orelse {
            _ = try writeError(out, allocator, state.revision, "tilemap_failed", "The editor could not create a tilemap node");
            return true;
        };
        try writeMutationOk(out, allocator, state, true, "node", state.document.findNodeConst(id).?);
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "tilemap.add_layer")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        const add_layer = host.tilemap_add_layer orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        if (!add_layer(host.userdata)) {
            _ = try writeError(out, allocator, state.revision, "tilemap_failed", "The editor could not add a layer; make sure a tilemap is active");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "tilemap.set_active_layer")) {
        const layer = switch (args.get("layer") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing integer argument 'layer'");
            return true;
        }) {
            .integer => |number| if (number >= 0 and number <= std.math.maxInt(u32)) @as(u32, @intCast(number)) else {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'layer' must be a non-negative integer");
                return true;
            },
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'layer' must be a non-negative integer");
                return true;
            },
        };
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        const set_layer = host.tilemap_set_active_layer orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        if (!set_layer(host.userdata, layer)) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "No such layer in the active tilemap");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "tilemap.set_tile")) {
        const x = try integerArgument(out, allocator, state, args, "x") orelse return true;
        const y = try integerArgument(out, allocator, state, args, "y") orelse return true;
        const tile_value = try integerArgument(out, allocator, state, args, "value") orelse return true;
        if (x > std.math.maxInt(i32) or y > std.math.maxInt(i32) or tile_value > std.math.maxInt(u32)) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Tile coordinates or value are out of range");
            return true;
        }
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        const set_tile = host.tilemap_set_tile orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        if (!set_tile(host.userdata, @intCast(x), @intCast(y), @intCast(tile_value))) {
            _ = try writeError(out, allocator, state.revision, "tilemap_failed", "Could not set the tile; check the active map/layer, bounds, lock state, and value");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "tilemap.set_palette_tile")) {
        const tile_value = try integerArgument(out, allocator, state, args, "value") orelse return true;
        if (tile_value > std.math.maxInt(u32)) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'value' is out of range");
            return true;
        }
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        const set_palette = host.tilemap_set_palette_tile orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tilemap authoring");
            return true;
        };
        _ = set_palette(host.userdata, @intCast(tile_value));
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "tilemap.set_tile_flags")) {
        const tile_value = try integerArgument(out, allocator, state, args, "tile") orelse return true;
        const flags_value = try integerArgument(out, allocator, state, args, "flags") orelse return true;
        if (tile_value <= 0 or tile_value > std.math.maxInt(u32) or flags_value < 0 or flags_value > 7) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'tile' must be a one-based tile id and 'flags' must be 0..7 (1 solid, 2 water, 4 hazard)");
            return true;
        }
        const tileset_name = stringField(args, "tileset");
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tileset authoring");
            return true;
        };
        const set_flags = host.tilemap_set_tile_flags orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose tileset authoring");
            return true;
        };
        if (!set_flags(host.userdata, tileset_name, @intCast(tile_value), @intCast(flags_value))) {
            _ = try writeError(out, allocator, state.revision, "tilemap_failed", "Could not set tile collision flags; check the tileset and tile id");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "asset.import_model")) {
        if (!try requireRevision(out, allocator, state, args)) return true;
        const model_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        const source = stringField(args, "source") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'source'");
            return true;
        };
        const replace = boolArgument(args, "replace") orelse false;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support model asset import");
            return true;
        };
        const import_model = host.import_model orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support model asset import");
            return true;
        };
        if (!import_model(host.userdata, model_name, source, replace)) {
            _ = try writeError(out, allocator, state.revision, "asset_import_failed", "The editor could not import that model definition; check the name, source, replace flag, and editor message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"imported\":true,\"kind\":\"model\",\"name\":");
        try appendJsonString(out, allocator, model_name);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "asset.delete_model")) {
        if (!try requireRevision(out, allocator, state, args)) return true;
        const model_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support model asset deletion");
            return true;
        };
        const delete_model = host.delete_model orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support model asset deletion");
            return true;
        };
        if (!delete_model(host.userdata, model_name)) {
            _ = try writeError(out, allocator, state.revision, "asset_delete_failed", "The editor could not delete that model; it may be missing, built in, or still used by a scene or prefab");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"deleted\":true,\"kind\":\"model\",\"name\":");
        try appendJsonString(out, allocator, model_name);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.open_source")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Stop Play before editing a prefab source");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const prefab_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab sessions");
            return true;
        };
        const open_source = host.open_prefab_source orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab sessions");
            return true;
        };
        if (!open_source(host.userdata, prefab_name)) {
            _ = try writeError(out, allocator, state.revision, "prefab_open_failed", "The editor could not open that prefab source; check that it exists, is healthy, and no other prefab is being edited");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"editing\":");
        try appendJsonString(out, allocator, prefab_name);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.finish_edit")) {
        if (!try requireRevision(out, allocator, state, args)) return true;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab sessions");
            return true;
        };
        const finish = host.finish_prefab_edit orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab sessions");
            return true;
        };
        if (!finish(host.userdata)) {
            _ = try writeError(out, allocator, state.revision, "prefab_finish_failed", "The editor could not finish the prefab edit; check the editor status message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"scene_name\":");
        try appendJsonString(out, allocator, state.document.name);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.save_edit")) {
        if (!try requireRevision(out, allocator, state, args)) return true;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab sessions");
            return true;
        };
        const save = host.save_prefab_edit orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose prefab sessions");
            return true;
        };
        if (!save(host.userdata)) {
            _ = try writeError(out, allocator, state.revision, "save_failed", "The editor could not save the prefab source; check the editor status message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"saved\":true,\"dirty\":");
        try out.appendSlice(allocator, if (state.dirty) "true" else "false");
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.place")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const asset_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        var parent: ?Id = null;
        if (args.get("parent_id")) |parent_value| switch (parent_value) {
            .null => {},
            .string => |text| {
                const parent_id = parseId(text) orelse {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'parent_id' must be a 32-character hexadecimal node id or null");
                    return true;
                };
                const parent_node = state.document.findNodeConst(parent_id) orelse {
                    _ = try writeError(out, allocator, state.revision, "not_found", "Parent node does not exist");
                    return true;
                };
                if (parent_node.locked) {
                    _ = try writeError(out, allocator, state.revision, "node_locked", "Parent node is locked");
                    return true;
                }
                if (inPrefabTree(state, parent_node)) {
                    _ = try writeError(out, allocator, state.revision, "unsupported_node", "Placing inside prefab instance trees is not supported yet");
                    return true;
                }
                parent = parent_id;
            },
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'parent_id' must be a string or null");
                return true;
            },
        };
        var position = [3]f32{ 0, 0, 0 };
        if (args.get("position")) |value| {
            if (!try parseVec3(out, allocator, state.revision, "position", value, &position)) return true;
        }
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support placing prefabs");
            return true;
        };
        const place_prefab = host.place_prefab orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support placing prefabs");
            return true;
        };
        const new_id = place_prefab(host.userdata, asset_name, parent, position) orelse {
            _ = try writeError(out, allocator, state.revision, "prefab_place_failed", "The editor could not place that prefab; check the asset status and editor message");
            return true;
        };
        try writeMutationOk(out, allocator, state, true, "node", state.document.findNodeConst(new_id).?);
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "prefab.promote")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try editableNode(out, allocator, state, args) orelse return true;
        if (node.kind == .prefab_instance) {
            _ = try writeError(out, allocator, state.revision, "unsupported_node", "Select an ordinary node subtree to promote; prefab instances can be placed instead");
            return true;
        }
        const prefab_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        if (prefab_name.len == 0 or prefab_name.len > 63) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Prefab name must contain 1-63 lowercase letters, digits, underscores, or hyphens");
            return true;
        }
        for (prefab_name) |char| {
            if (!(std.ascii.isLower(char) or std.ascii.isDigit(char) or char == '_' or char == '-')) {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Prefab name must contain 1-63 lowercase letters, digits, underscores, or hyphens");
                return true;
            }
        }
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support prefab authoring");
            return true;
        };
        const promote_prefab = host.promote_prefab orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support prefab authoring");
            return true;
        };
        if (!promote_prefab(host.userdata, node.id, prefab_name)) {
            _ = try writeError(out, allocator, state.revision, "prefab_promote_failed", "The editor could not promote that subtree; check the node and editor message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"prefab\":");
        try appendJsonString(out, allocator, prefab_name);
        if (state.selection) |selected| {
            try out.appendSlice(allocator, ",\"node\":");
            try appendNode(out, allocator, state, state.document.findNodeConst(selected).?, false);
        }
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "editor.set_playing")) {
        const play = boolArgument(args, "playing") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing boolean argument 'playing'");
            return true;
        };
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support changing Play mode from an agent request");
            return true;
        };
        const set_playing = host.set_playing orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support changing Play mode from an agent request");
            return true;
        };
        if (!set_playing(host.userdata, play)) {
            _ = try writeError(out, allocator, state.revision, "play_failed", if (play) "The editor could not start Play mode; check the editor status message" else "The editor could not stop Play mode");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"playing\":");
        try out.appendSlice(allocator, if (state.playing) "true" else "false");
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "editor.reset_camera")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support camera control from an agent request");
            return true;
        };
        const reset_camera = host.reset_camera orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support camera control from an agent request");
            return true;
        };
        reset_camera(host.userdata);
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "editor.set_panel")) {
        const panel_name = stringField(args, "panel") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'panel'");
            return true;
        };
        const panel = std.meta.stringToEnum(state_mod.Panel, panel_name) orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Unknown panel; use scene, tools, inspector, reference, file, scripts, assets, or data");
            return true;
        };
        state.active_panel = panel;
        state.drawer_open = false;
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"panel\":");
        try appendJsonString(out, allocator, @tagName(panel));
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "editor.set_tool")) {
        const tool_name = stringField(args, "tool") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'tool'");
            return true;
        };
        const tool = std.meta.stringToEnum(state_mod.Tool, tool_name) orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Unknown tool; use select, walls, prop, image, brush, eraser, rectangle, flood_fill, or eyedropper");
            return true;
        };
        state.tool = tool;
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"tool\":");
        try appendJsonString(out, allocator, @tagName(tool));
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "editor.set_gizmo")) {
        const gizmo_name = stringField(args, "mode") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'mode'");
            return true;
        };
        const mode = std.meta.stringToEnum(state_mod.GizmoMode, gizmo_name) orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Unknown gizmo mode; use none, move, rotate, or scale");
            return true;
        };
        state.gizmo = mode;
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"mode\":");
        try appendJsonString(out, allocator, @tagName(mode));
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "project.open_scene")) {
        if (!try requireRevision(out, allocator, state, args)) return true;
        const path = stringField(args, "path") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'path'");
            return true;
        };
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scenes");
            return true;
        };
        const open_scene = host.open_scene orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scenes");
            return true;
        };
        if (!open_scene(host.userdata, path)) {
            _ = try writeError(out, allocator, state.revision, "scene_open_failed", "The editor could not open that scene; check the path and editor status message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"scene_name\":");
        try appendJsonString(out, allocator, state.document.name);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "project.create_scene")) {
        if (!try requireRevision(out, allocator, state, args)) return true;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scenes");
            return true;
        };
        const create_scene = host.create_scene orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scenes");
            return true;
        };
        if (!create_scene(host.userdata)) {
            _ = try writeError(out, allocator, state.revision, "scene_create_failed", "The editor could not create a scene; check the editor status message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"scene_name\":");
        try appendJsonString(out, allocator, state.document.name);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "project.save")) {
        if (!try requireRevision(out, allocator, state, args)) return true;
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support saving from an agent request");
            return true;
        };
        const save = host.save_project orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not support saving from an agent request");
            return true;
        };
        if (!save(host.userdata)) {
            _ = try writeError(out, allocator, state.revision, "save_failed", "The editor could not save the project; check the editor status message");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"saved\":true,\"dirty\":");
        try out.appendSlice(allocator, if (state.dirty) "true" else "false");
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.rename")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try editableNode(out, allocator, state, args) orelse return true;
        const raw_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        const trimmed = std.mem.trim(u8, raw_name, " \t\r\n");
        if (trimmed.len == 0 or trimmed.len > 200) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Node name must contain 1-200 characters");
            return true;
        }
        const changed = state.setNodeName(node.id, trimmed) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.add_component")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const component_name = stringField(args, "component") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'component'");
            return true;
        };
        const spec = findComponentSpec(component_name) orelse {
            _ = try writeError(out, allocator, state.revision, "unknown_component", "No such component in the component catalog");
            return true;
        };
        var component_value = component_schema.makeDefaultComponent(allocator, spec) catch |err| {
            try writeHostError(out, allocator, state, "component_failed", "Could not create component defaults", err);
            return true;
        };
        defer component_schema.freeGeneratedComponent(allocator, &component_value);
        const changed = state.addNodeComponent(node.id, component_value) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.remove_component")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const component_name = stringField(args, "component") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'component'");
            return true;
        };
        if (findComponentSpec(component_name) == null) {
            _ = try writeError(out, allocator, state.revision, "unknown_component", "No such component in the component catalog");
            return true;
        }
        const changed = state.removeNodeComponent(node.id, component_name) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.set_field")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const component_name = stringField(args, "component") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'component'");
            return true;
        };
        const field_name = stringField(args, "field") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'field'");
            return true;
        };
        const spec = findComponentSpec(component_name) orelse {
            _ = try writeError(out, allocator, state.revision, "unknown_component", "No such component in the component catalog");
            return true;
        };
        const field = findComponentField(spec, field_name) orelse {
            _ = try writeError(out, allocator, state.revision, "unknown_field", "No such field on that component");
            return true;
        };
        if (state.document.findNodeComponentConst(node.id, component_name) == null) {
            _ = try writeError(out, allocator, state.revision, "component_missing", "Add the component before setting one of its fields");
            return true;
        }
        const value = args.get("value") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing argument 'value'");
            return true;
        };
        const text = (try jsonValueToText(allocator, value)) orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Field value must be a string, number, boolean, or array of numbers");
            return true;
        };
        defer allocator.free(text);
        var parsed = component_schema.parseValue(allocator, field, text) catch |err| {
            try writeHostError(out, allocator, state, "invalid_value", "Value is not valid for this field", err);
            return true;
        };
        defer parsed.deinit(allocator);
        const changed = state.setNodeField(node.id, component_name, field_name, parsed.value) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.clear_field")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const component_name = stringField(args, "component") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'component'");
            return true;
        };
        const field_name = stringField(args, "field") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'field'");
            return true;
        };
        const spec = findComponentSpec(component_name) orelse {
            _ = try writeError(out, allocator, state.revision, "unknown_component", "No such component in the component catalog");
            return true;
        };
        if (findComponentField(spec, field_name) == null) {
            _ = try writeError(out, allocator, state.revision, "unknown_field", "No such field on that component");
            return true;
        }
        const changed = state.clearNodeField(node.id, component_name, field_name) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.set_transform")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try editableNode(out, allocator, state, args) orelse return true;
        var transform = node.transform;
        if (!try parseTransform(out, allocator, state.revision, args, &transform, false)) return true;
        const changed = state.setNodeTransform(node.id, transform) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.select")) {
        const ids_value = args.get("ids") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing array argument 'ids'");
            return true;
        };
        const ids_array = switch (ids_value) {
            .array => |array| array,
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'ids' must be an array of node ids");
                return true;
            },
        };
        if (ids_array.items.len > 1024) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "At most 1024 nodes can be selected");
            return true;
        }
        var ids: std.ArrayListUnmanaged(Id) = .empty;
        defer ids.deinit(allocator);
        for (ids_array.items) |item| {
            const text = switch (item) {
                .string => |string| string,
                else => {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'ids' entries must be strings");
                    return true;
                },
            };
            const id = parseId(text) orelse {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'ids' entries must be 32-character hexadecimal node ids");
                return true;
            };
            if (state.document.findNodeConst(id) == null) {
                _ = try writeError(out, allocator, state.revision, "not_found", "One of the selected nodes does not exist");
                return true;
            }
            try ids.append(allocator, id);
        }
        state.setSelection(ids.items);
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"selection\":[");
        for (ids.items, 0..) |id, index| {
            if (index != 0) try out.append(allocator, ',');
            try appendId(out, allocator, id);
        }
        try out.appendSlice(allocator, "]}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.set_script")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const script_value = args.get("script") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing argument 'script' (string or null)");
            return true;
        };
        const script_name: ?[]const u8 = switch (script_value) {
            .null => null,
            .string => |text| text,
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'script' must be a string or null");
                return true;
            },
        };
        if (script_name) |name_text| {
            const host = options.host orelse {
                _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
                return true;
            };
            const read_script = host.read_script orelse {
                _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
                return true;
            };
            if ((read_script(host.userdata, arena, name_text) catch null) == null) {
                _ = try writeError(out, allocator, state.revision, "not_found", "No script has that name");
                return true;
            }
        }
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const changed = state.setNodeScript(node.id, script_name) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.add_behavior")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const behavior_name = stringField(args, "behavior") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'behavior'");
            return true;
        };
        if (try lookupBehavior(out, allocator, arena, state, options, behavior_name) == null) return true;
        const changed = state.addNodeBehavior(node.id, behavior_name) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.remove_behavior")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const behavior_name = stringField(args, "behavior") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'behavior'");
            return true;
        };
        const changed = state.removeNodeBehavior(node.id, behavior_name) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.set_behavior_param")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const behavior_name = stringField(args, "behavior") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'behavior'");
            return true;
        };
        const param_name = stringField(args, "param") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'param'");
            return true;
        };
        const host_behavior = try lookupBehavior(out, allocator, arena, state, options, behavior_name) orelse return true;
        const host_param = findHostBehaviorParam(host_behavior, param_name) orelse {
            _ = try writeError(out, allocator, state.revision, "unknown_param", "No such parameter on that behavior");
            return true;
        };
        if (!nodeHasBehavior(node, behavior_name)) {
            _ = try writeError(out, allocator, state.revision, "behavior_missing", "Add the behavior before setting one of its parameters");
            return true;
        }
        const value_json = args.get("value") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing argument 'value'");
            return true;
        };
        const text = (try jsonValueToText(allocator, value_json)) orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Parameter value must be a string, number, boolean, or array of numbers");
            return true;
        };
        defer allocator.free(text);
        const param_decl = try hostParamToDecl(out, allocator, state, host_param) orelse return true;
        var parsed = behavior_schema.parseValue(allocator, &param_decl, text) catch |err| {
            try writeHostError(out, allocator, state, "invalid_value", "Value is not valid for this behavior parameter", err);
            return true;
        };
        defer parsed.deinit(allocator);
        const changed = state.setNodeBehaviorParam(node.id, behavior_name, param_name, parsed.value) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "scene.node.clear_behavior_param")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "Scene edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const node = try targetNode(out, allocator, state, args) orelse return true;
        const behavior_name = stringField(args, "behavior") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'behavior'");
            return true;
        };
        const param_name = stringField(args, "param") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'param'");
            return true;
        };
        const host_behavior = try lookupBehavior(out, allocator, arena, state, options, behavior_name) orelse return true;
        if (findHostBehaviorParam(host_behavior, param_name) == null) {
            _ = try writeError(out, allocator, state.revision, "unknown_param", "No such parameter on that behavior");
            return true;
        }
        const changed = state.clearNodeBehaviorParam(node.id, behavior_name, param_name) catch |err| {
            try writeHistoryError(out, allocator, state, err);
            return true;
        };
        try writeMutationOk(out, allocator, state, changed, "node", state.document.findNodeConst(node.id).?);
        applied.* = true;
        document_changed.* = changed;
        return true;
    }
    if (std.mem.eql(u8, name, "script.create")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const create_script = host.create_script orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const raw_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        const script_name = std.mem.trim(u8, raw_name, " \t\r\n");
        if (script_name.len == 0 or script_name.len > 96) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Script name must contain 1-96 characters");
            return true;
        }
        for (script_name) |char| {
            if (!(std.ascii.isAlphanumeric(char) or char == '_' or char == '-')) {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Script name may use only letters, numbers, '_' and '-'");
                return true;
            }
        }
        var source: ?[]const u8 = null;
        if (args.get("source")) |value| switch (value) {
            .null => {},
            .string => |text| {
                if (!std.unicode.utf8ValidateSlice(text)) {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'source' must be valid UTF-8");
                    return true;
                }
                if (text.len > 4 * 1024 * 1024) {
                    _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'source' is too large");
                    return true;
                }
                source = text;
            },
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'source' must be a string or null");
                return true;
            },
        };
        if (!create_script(host.userdata, script_name, source)) {
            _ = try writeError(out, allocator, state.revision, "script_create_failed", "The editor could not create that script; the name may already exist or the project may not be writable");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"script\":");
        var appended = false;
        if (host.read_script) |read_script| {
            if (read_script(host.userdata, arena, script_name) catch null) |created| {
                try appendHostScript(out, allocator, &created, true);
                appended = true;
            }
        }
        if (!appended) {
            try out.appendSlice(allocator, "{\"name\":");
            try appendJsonString(out, allocator, script_name);
            try out.append(allocator, '}');
        }
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "script.select")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const select_script = host.select_script orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const script_name = stringField(args, "name") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'name'");
            return true;
        };
        if (host.code_editor_state) |code_editor_state| {
            const editor_state = code_editor_state(host.userdata, arena) catch |err| {
                try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
                return true;
            };
            if (editor_state.open and editor_state.dirty and !std.mem.eql(u8, editor_state.script_name, script_name)) {
                _ = try writeError(out, allocator, state.revision, "code_editor_dirty", "The code editor has unsaved changes; save or revert before selecting another script");
                return true;
            }
        }
        if (!select_script(host.userdata, script_name)) {
            _ = try writeError(out, allocator, state.revision, "not_found", "No script has that name or it cannot be selected");
            return true;
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"selected\":");
        try appendJsonString(out, allocator, script_name);
        try out.append(allocator, '}');
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "script.reload")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const read_script = host.read_script orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        const reload_script = host.reload_script orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        var requested_name: ?[]const u8 = null;
        if (args.get("name")) |value| switch (value) {
            .string => |text| requested_name = text,
            .null => {},
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'name' must be a string or null");
                return true;
            },
        };
        const before = (read_script(host.userdata, arena, requested_name) catch |err| {
            try writeHostError(out, allocator, state, "script_failed", "Could not read script", err);
            return true;
        }) orelse {
            _ = try writeError(out, allocator, state.revision, "not_found", if (requested_name == null) "No script is selected" else "No script has that name");
            return true;
        };
        const reloaded = reload_script(host.userdata, before.name);
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"reloaded\":");
        try out.appendSlice(allocator, if (reloaded) "true" else "false");
        try out.appendSlice(allocator, ",\"script\":");
        if (read_script(host.userdata, arena, before.name) catch null) |after| {
            try appendHostScript(out, allocator, &after, true);
        } else {
            try appendHostScript(out, allocator, &before, true);
        }
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "code_editor.open")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const code_editor_state = host.code_editor_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const open_editor = host.code_editor_open orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const read_script = host.read_script orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose project scripts");
            return true;
        };
        var requested_name: ?[]const u8 = null;
        if (args.get("name")) |value| switch (value) {
            .string => |text| requested_name = text,
            .null => {},
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'name' must be a string or null");
                return true;
            },
        };
        const before = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        const script = (read_script(host.userdata, arena, requested_name) catch |err| {
            try writeHostError(out, allocator, state, "script_failed", "Could not read script", err);
            return true;
        }) orelse {
            _ = try writeError(out, allocator, state.revision, "not_found", if (requested_name == null) "No script is selected" else "No script has that name");
            return true;
        };
        if (before.open and before.dirty and !std.mem.eql(u8, before.script_name, script.name)) {
            _ = try writeError(out, allocator, state.revision, "code_editor_dirty", "The code editor has unsaved changes; save or revert before opening another script");
            return true;
        }
        if (!open_editor(host.userdata, script.name)) {
            _ = try writeError(out, allocator, state.revision, "code_editor_open_failed", "The editor could not open that script in the code editor");
            return true;
        }
        const after = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"editor\":");
        try appendCodeEditorState(out, allocator, &after);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "code_editor.close")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const code_editor_state = host.code_editor_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const close_editor = host.code_editor_close orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const before = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        if (!before.open) {
            _ = try writeError(out, allocator, state.revision, "not_open", "No code editor is open");
            return true;
        }
        if (!try requireBufferRevision(out, allocator, state, args, before.buffer_revision)) return true;
        var discard = false;
        if (args.get("discard")) |value| switch (value) {
            .bool => |flag| discard = flag,
            .null => {},
            else => {
                _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'discard' must be a boolean");
                return true;
            },
        };
        if (before.dirty and !discard) {
            _ = try writeError(out, allocator, state.revision, "code_editor_dirty", "The code editor has unsaved changes; save or revert first, or pass discard=true");
            return true;
        }
        if (!close_editor(host.userdata, discard)) {
            _ = try writeError(out, allocator, state.revision, "code_editor_close_failed", "The editor could not close the code editor");
            return true;
        }
        const after = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true,\"editor\":");
        try appendCodeEditorState(out, allocator, &after);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        presentation_changed.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "code_editor.save")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const code_editor_state = host.code_editor_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const save_editor = host.code_editor_save orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const before = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        if (!before.open) {
            _ = try writeError(out, allocator, state.revision, "not_open", "No code editor is open");
            return true;
        }
        if (!try requireBufferRevision(out, allocator, state, args, before.buffer_revision)) return true;
        if (!save_editor(host.userdata)) {
            _ = try writeError(out, allocator, state.revision, "save_failed", "The editor could not save the script; check the editor status message");
            return true;
        }
        const after = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"saved\":true,\"changed\":");
        try out.appendSlice(allocator, if (before.dirty) "true" else "false");
        try out.appendSlice(allocator, ",\"editor\":");
        try appendCodeEditorState(out, allocator, &after);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "code_editor.revert")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const code_editor_state = host.code_editor_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const revert_editor = host.code_editor_revert orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const before = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        if (!before.open) {
            _ = try writeError(out, allocator, state.revision, "not_open", "No code editor is open");
            return true;
        }
        if (!try requireBufferRevision(out, allocator, state, args, before.buffer_revision)) return true;
        if (!revert_editor(host.userdata)) {
            _ = try writeError(out, allocator, state.revision, "code_editor_revert_failed", "The editor could not revert the code editor buffer");
            return true;
        }
        const after = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":");
        try out.appendSlice(allocator, if (before.dirty) "true" else "false");
        try out.appendSlice(allocator, ",\"editor\":");
        try appendCodeEditorState(out, allocator, &after);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "code_editor.set_source")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const code_editor_state = host.code_editor_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const set_source = host.code_editor_set_source orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const source = stringField(args, "source") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'source'");
            return true;
        };
        if (!std.unicode.utf8ValidateSlice(source) or source.len > 4 * 1024 * 1024) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'source' must be valid UTF-8 no larger than 4 MiB");
            return true;
        }
        const before = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        if (!before.open) {
            _ = try writeError(out, allocator, state.revision, "not_open", "No code editor is open");
            return true;
        }
        if (!try requireBufferRevision(out, allocator, state, args, before.buffer_revision)) return true;
        const changed = !std.mem.eql(u8, before.source, source);
        if (!set_source(host.userdata, source)) {
            _ = try writeError(out, allocator, state.revision, "code_editor_edit_failed", "The editor could not replace the code editor buffer");
            return true;
        }
        const after = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":");
        try out.appendSlice(allocator, if (changed) "true" else "false");
        try out.appendSlice(allocator, ",\"editor\":");
        try appendCodeEditorState(out, allocator, &after);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "code_editor.replace_range")) {
        const host = options.host orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const code_editor_state = host.code_editor_state orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const replace_range = host.code_editor_replace_range orelse {
            _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose the Luau code editor");
            return true;
        };
        const start = try integerArgument(out, allocator, state, args, "start") orelse return true;
        const end = try integerArgument(out, allocator, state, args, "end") orelse return true;
        if (start > end) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'start' must not be greater than 'end'");
            return true;
        }
        const text = stringField(args, "text") orelse {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'text'");
            return true;
        };
        if (!std.unicode.utf8ValidateSlice(text) or text.len > 4 * 1024 * 1024) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'text' must be valid UTF-8 no larger than 4 MiB");
            return true;
        }
        const before = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        if (!before.open) {
            _ = try writeError(out, allocator, state.revision, "not_open", "No code editor is open");
            return true;
        }
        if (!try requireBufferRevision(out, allocator, state, args, before.buffer_revision)) return true;
        if (end > before.source.len or start > before.source.len) {
            _ = try writeError(out, allocator, state.revision, "out_of_range", "Edit range is outside the current code editor buffer");
            return true;
        }
        if (!isUtf8Boundary(before.source, start) or !isUtf8Boundary(before.source, end)) {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Edit range must fall on UTF-8 character boundaries");
            return true;
        }
        const changed = !(start == end and text.len == 0);
        if (!replace_range(host.userdata, start, end, text)) {
            _ = try writeError(out, allocator, state.revision, "code_editor_edit_failed", "The editor could not edit the code editor buffer");
            return true;
        }
        const after = code_editor_state(host.userdata, arena) catch |err| {
            try writeHostError(out, allocator, state, "code_editor_failed", "Could not read code editor state", err);
            return true;
        };
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":");
        try out.appendSlice(allocator, if (changed) "true" else "false");
        try out.appendSlice(allocator, ",\"editor\":");
        try appendCodeEditorState(out, allocator, &after);
        try out.appendSlice(allocator, "}}");
        applied.* = true;
        return true;
    }
    if (std.mem.eql(u8, name, "history.undo") or std.mem.eql(u8, name, "history.redo")) {
        if (options.playing) return writeError(out, allocator, state.revision, "unavailable", "History edits are disabled while Play is running");
        if (!try requireRevision(out, allocator, state, args)) return true;
        const undo = std.mem.eql(u8, name, "history.undo");
        if (undo and !state.canUndo()) {
            _ = try writeError(out, allocator, state.revision, "nothing_to_undo", "There is no undo entry");
            return true;
        }
        if (!undo and !state.canRedo()) {
            _ = try writeError(out, allocator, state.revision, "nothing_to_redo", "There is no redo entry");
            return true;
        }
        if (undo) {
            state.undoWithContext(options.tilemap_context) catch |err| {
                try writeHistoryError(out, allocator, state, err);
                return true;
            };
        } else {
            state.redoWithContext(options.tilemap_context) catch |err| {
                try writeHistoryError(out, allocator, state, err);
                return true;
            };
        }
        try writeOkPrefix(out, allocator, state.revision);
        try out.appendSlice(allocator, "\"data\":{\"changed\":true}}");
        applied.* = true;
        document_changed.* = true;
        return true;
    }
    return false;
}

fn jsonValueToText(allocator: Allocator, value: std.json.Value) !?[]u8 {
    return switch (value) {
        .string => |text| try allocator.dupe(u8, text),
        .integer => |number| try std.fmt.allocPrint(allocator, "{d}", .{number}),
        .float => |number| try std.fmt.allocPrint(allocator, "{d}", .{number}),
        .bool => |boolean| try allocator.dupe(u8, if (boolean) "true" else "false"),
        .array => |array| blk: {
            var text: List = .empty;
            errdefer text.deinit(allocator);
            for (array.items, 0..) |item, index| {
                if (index != 0) try text.append(allocator, ',');
                switch (item) {
                    .integer => |number| try appendFmt(&text, allocator, "{d}", .{number}),
                    .float => |number| try appendFmt(&text, allocator, "{d}", .{number}),
                    else => {
                        text.deinit(allocator);
                        return null;
                    },
                }
            }
            break :blk try text.toOwnedSlice(allocator);
        },
        else => null,
    };
}

fn writeHostError(out: *List, allocator: Allocator, state: *const EditorState, code: []const u8, prefix: []const u8, err: anyerror) !void {
    var message_buffer: [192]u8 = undefined;
    const message = std.fmt.bufPrint(&message_buffer, "{s}: {s}", .{ prefix, @errorName(err) }) catch prefix;
    _ = try writeError(out, allocator, state.revision, code, message);
}

const PrefabChildRef = struct {
    instance_id: Id,
    local_id: Id,
    added: bool,
};

fn prefabChildArguments(out: *List, allocator: Allocator, state: *const EditorState, args: std.json.ObjectMap) !?PrefabChildRef {
    const instance_text = stringField(args, "instance_id") orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'instance_id'");
        return null;
    };
    const local_text = stringField(args, "local_id") orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'local_id'");
        return null;
    };
    const instance_id = parseId(instance_text) orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'instance_id' must be a 32-character hexadecimal node id");
        return null;
    };
    const local_id = parseId(local_text) orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'local_id' must be a 32-character hexadecimal node id");
        return null;
    };
    const node = state.document.findNodeConst(instance_id) orelse {
        _ = try writeError(out, allocator, state.revision, "not_found", "No prefab instance node has that id");
        return null;
    };
    if (node.kind != .prefab_instance) {
        _ = try writeError(out, allocator, state.revision, "not_prefab_instance", "Node is not a prefab instance");
        return null;
    }
    return .{ .instance_id = instance_id, .local_id = local_id, .added = boolArgument(args, "added") orelse false };
}

fn findComponentSpec(name: []const u8) ?*const component_schema.ComponentSpec {
    for (&component_schema.components) |*spec| {
        if (std.mem.eql(u8, spec.name, name)) return spec;
    }
    return null;
}

fn findComponentField(spec: *const component_schema.ComponentSpec, name: []const u8) ?*const component_schema.FieldSpec {
    for (spec.fields) |*field| {
        if (std.mem.eql(u8, field.name, name)) return field;
    }
    return null;
}

fn targetNode(
    out: *List,
    allocator: Allocator,
    state: *const EditorState,
    args: std.json.ObjectMap,
) !?*const SceneNode {
    const id_text = stringField(args, "id") orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'id'");
        return null;
    };
    const id = parseId(id_text) orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'id' must be a 32-character hexadecimal node id");
        return null;
    };
    const node = state.document.findNodeConst(id) orelse {
        _ = try writeError(out, allocator, state.revision, "not_found", "No node has that id");
        return null;
    };
    if (inPrefabTree(state, node)) {
        _ = try writeError(out, allocator, state.revision, "unsupported_node", "Agent edits inside prefab instance trees are not supported yet");
        return null;
    }
    return node;
}

fn editableNode(
    out: *List,
    allocator: Allocator,
    state: *const EditorState,
    args: std.json.ObjectMap,
) !?*const SceneNode {
    const id_text = stringField(args, "id") orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing string argument 'id'");
        return null;
    };
    const id = parseId(id_text) orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'id' must be a 32-character hexadecimal node id");
        return null;
    };
    const node = state.document.findNodeConst(id) orelse {
        _ = try writeError(out, allocator, state.revision, "not_found", "No node has that id");
        return null;
    };
    if (node.locked) {
        _ = try writeError(out, allocator, state.revision, "node_locked", "Node is locked");
        return null;
    }
    if (node.kind != .prefab_instance and inPrefabTree(state, node)) {
        _ = try writeError(out, allocator, state.revision, "unsupported_node", "Agent edits inside prefab instance trees are not supported yet");
        return null;
    }
    return node;
}

fn parseTransform(
    out: *List,
    allocator: Allocator,
    revision: u64,
    args: std.json.ObjectMap,
    transform: *model.Transform,
    base_from_default: bool,
) !bool {
    const value = args.get("transform") orelse if (base_from_default) return true else {
        _ = try writeError(out, allocator, revision, "invalid_arguments", "Missing object argument 'transform'");
        return false;
    };
    const object = switch (value) {
        .object => |object| object,
        else => {
            _ = try writeError(out, allocator, revision, "invalid_arguments", "'transform' must be an object");
            return false;
        },
    };
    var saw_field = base_from_default;
    if (object.get("position")) |field| {
        if (!try parseVec3(out, allocator, revision, "position", field, &transform.position)) return false;
        saw_field = true;
    }
    if (object.get("rotation_degrees")) |field| {
        if (!try parseVec3(out, allocator, revision, "rotation_degrees", field, &transform.rotation_degrees)) return false;
        saw_field = true;
    }
    if (object.get("scale")) |field| {
        if (!try parseVec3(out, allocator, revision, "scale", field, &transform.scale)) return false;
        saw_field = true;
    }
    if (!saw_field) {
        _ = try writeError(out, allocator, revision, "invalid_arguments", "'transform' must contain position, rotation_degrees, or scale");
        return false;
    }
    return true;
}

fn parseVec3(
    out: *List,
    allocator: Allocator,
    revision: u64,
    field_name: []const u8,
    value: std.json.Value,
    target: *[3]f32,
) !bool {
    const array = switch (value) {
        .array => |array| array,
        else => {
            _ = try writeError(out, allocator, revision, "invalid_arguments", "Transform vectors must be arrays of three numbers");
            return false;
        },
    };
    if (array.items.len != 3) {
        _ = try writeError(out, allocator, revision, "invalid_arguments", "Transform vectors must be arrays of three numbers");
        return false;
    }
    for (array.items, 0..) |item, index| {
        const number: f64 = switch (item) {
            .integer => |integer| @floatFromInt(integer),
            .float => |float| float,
            else => {
                _ = try writeError(out, allocator, revision, "invalid_arguments", "Transform vectors must contain only numbers");
                return false;
            },
        };
        if (!std.math.isFinite(number) or @abs(number) > 1.0e9) {
            _ = try writeError(out, allocator, revision, "invalid_arguments", "Transform values must be finite and within a reasonable range");
            return false;
        }
        target[index] = @floatCast(number);
    }
    if (std.mem.eql(u8, field_name, "scale")) {
        for (target.*) |component| {
            if (@abs(component) < 0.0001) {
                _ = try writeError(out, allocator, revision, "invalid_arguments", "Scale components cannot be zero");
                return false;
            }
        }
    }
    return true;
}

fn requireRevision(out: *List, allocator: Allocator, state: *const EditorState, args: std.json.ObjectMap) !bool {
    const expected = switch (args.get("expected_revision") orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing integer argument 'expected_revision'");
        return false;
    }) {
        .integer => |integer| if (integer >= 0) @as(u64, @intCast(integer)) else {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'expected_revision' must be a non-negative integer");
            return false;
        },
        else => {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'expected_revision' must be a non-negative integer");
            return false;
        },
    };
    if (expected != state.revision) {
        var message_buffer: [160]u8 = undefined;
        const message = std.fmt.bufPrint(&message_buffer, "Document changed: expected revision {d}, current revision is {d}. Re-read before retrying.", .{ expected, state.revision }) catch "Document changed. Re-read before retrying.";
        _ = try writeError(out, allocator, state.revision, "conflict", message);
        return false;
    }
    return true;
}

fn defaultParentId(state: *const EditorState) ?Id {
    for (state.document.nodes.items) |node| {
        if (node.parent == null) return node.id;
    }
    return null;
}

fn writeHistoryError(out: *List, allocator: Allocator, state: *const EditorState, err: anyerror) !void {
    var message_buffer: [128]u8 = undefined;
    const message = std.fmt.bufPrint(&message_buffer, "Editor history rejected the change: {s}", .{@errorName(err)}) catch "Editor history rejected the change";
    _ = try writeError(out, allocator, state.revision, "history_error", message);
}

fn allocateNodeId(state: *const EditorState) Id {
    var nonce: u64 = 0;
    while (true) : (nonce += 1) {
        var buffer: [80]u8 = undefined;
        const label = std.fmt.bufPrint(&buffer, "agent/{d}/{d}", .{ state.revision, nonce }) catch "agent/node";
        const id = Id.derive(Id.fromWords(0xED170102, 0x4147454e54), label);
        if (state.document.findNodeConst(id) == null) return id;
    }
}

fn inPrefabTree(state: *const EditorState, node: *const SceneNode) bool {
    var current: ?*const SceneNode = node;
    while (current) |entry| {
        if (entry.kind == .prefab_instance) return true;
        if (state.document.prefabs.findInstanceConst(entry.id) != null) return true;
        current = if (entry.parent) |parent| state.document.findNodeConst(parent) else null;
    }
    return false;
}

fn parseId(text: []const u8) ?Id {
    return Id.parse(text) catch null;
}

fn boolArgument(object: std.json.ObjectMap, name: []const u8) ?bool {
    const value = object.get(name) orelse return null;
    return switch (value) {
        .bool => |boolean| boolean,
        else => null,
    };
}

fn stringField(object: std.json.ObjectMap, name: []const u8) ?[]const u8 {
    const value = object.get(name) orelse return null;
    return switch (value) {
        .string => |string| string,
        else => null,
    };
}

fn writeOkPrefix(out: *List, allocator: Allocator, revision: u64) !void {
    try appendFmt(out, allocator, "{{\"api_version\":{d},\"ok\":true,\"revision\":{d},", .{ api_version, revision });
}

fn writeMutationOk(
    out: *List,
    allocator: Allocator,
    state: *const EditorState,
    changed: bool,
    key: []const u8,
    node: *const SceneNode,
) !void {
    try writeOkPrefix(out, allocator, state.revision);
    try out.appendSlice(allocator, "\"data\":{\"changed\":");
    try out.appendSlice(allocator, if (changed) "true" else "false");
    try out.append(allocator, ',');
    try appendString(out, allocator, key);
    try out.append(allocator, ':');
    try appendNode(out, allocator, state, node, false);
    try out.appendSlice(allocator, "}}");
}

fn writeError(
    out: *List,
    allocator: Allocator,
    revision: u64,
    code: []const u8,
    message: []const u8,
) !bool {
    try appendFmt(out, allocator, "{{\"api_version\":{d},\"ok\":false,\"revision\":{d},\"error\":{{\"code\":", .{ api_version, revision });
    try appendJsonString(out, allocator, code);
    try out.appendSlice(allocator, ",\"message\":");
    try appendJsonString(out, allocator, message);
    try out.appendSlice(allocator, "}}");
    return true;
}

fn appendNode(out: *List, allocator: Allocator, state: *const EditorState, node: *const SceneNode, include_details: bool) !void {
    try out.appendSlice(allocator, "{\"id\":");
    try appendId(out, allocator, node.id);
    try out.appendSlice(allocator, ",\"parent_id\":");
    if (node.parent) |parent| {
        try appendId(out, allocator, parent);
    } else {
        try out.appendSlice(allocator, "null");
    }
    try out.appendSlice(allocator, ",\"name\":");
    try appendJsonString(out, allocator, node.name);
    try out.appendSlice(allocator, ",\"kind\":");
    try appendJsonString(out, allocator, @tagName(node.kind));
    try appendBoolField(out, allocator, "visible", node.visible);
    try appendBoolField(out, allocator, "locked", node.locked);
    try appendBoolField(out, allocator, "selected", state.isNodeSelected(node.id));
    try out.appendSlice(allocator, ",\"transform\":{\"position\":[");
    try appendVec3(out, allocator, node.transform.position);
    try out.appendSlice(allocator, "],\"rotation_degrees\":[");
    try appendVec3(out, allocator, node.transform.rotation_degrees);
    try out.appendSlice(allocator, "],\"scale\":[");
    try appendVec3(out, allocator, node.transform.scale);
    try out.appendSlice(allocator, "]}");
    if (include_details) {
        try out.appendSlice(allocator, ",\"components\":[");
        for (node.components, 0..) |component_value, component_index| {
            if (component_index != 0) try out.append(allocator, ',');
            try out.appendSlice(allocator, "{\"name\":");
            try appendJsonString(out, allocator, component_value.name);
            try out.appendSlice(allocator, ",\"fields\":{");
            const spec = findComponentSpec(component_value.name);
            if (spec) |component_spec| {
                for (component_spec.fields, 0..) |field, field_index| {
                    if (field_index != 0) try out.append(allocator, ',');
                    try appendJsonString(out, allocator, field.name);
                    try out.append(allocator, ':');
                    var found_value: ?@TypeOf(component_schema.defaultValue(&field)) = null;
                    for (component_value.fields) |stored| {
                        if (std.mem.eql(u8, stored.name, field.name)) {
                            found_value = stored.value;
                            break;
                        }
                    }
                    const value = found_value orelse component_schema.defaultValue(&field);
                    const rendered = try component_schema.formatValue(allocator, &field, value);
                    defer allocator.free(rendered);
                    try appendJsonString(out, allocator, rendered);
                }
            }
            try out.appendSlice(allocator, "}}");
        }
        try out.appendSlice(allocator, "],\"behaviors\":[");
        for (node.behaviors, 0..) |behavior, behavior_index| {
            if (behavior_index != 0) try out.append(allocator, ',');
            try appendJsonString(out, allocator, behavior.name);
        }
        try out.append(allocator, ']');
    }
    try out.append(allocator, '}');
}

fn appendId(out: *List, allocator: Allocator, id: Id) !void {
    try appendJsonString(out, allocator, &id.toHex());
}

fn appendVec3(out: *List, allocator: Allocator, values: [3]f32) !void {
    try appendFmt(out, allocator, "{d},{d},{d}", .{ values[0], values[1], values[2] });
}

fn appendOptionalString(out: *List, allocator: Allocator, value: ?[]const u8) !void {
    if (value) |text| {
        try appendJsonString(out, allocator, text);
    } else {
        try out.appendSlice(allocator, "null");
    }
}

fn integerArgument(
    out: *List,
    allocator: Allocator,
    state: *const EditorState,
    args: std.json.ObjectMap,
    name: []const u8,
) !?usize {
    const value = args.get(name) orelse {
        var message_buffer: [96]u8 = undefined;
        const message = std.fmt.bufPrint(&message_buffer, "Missing integer argument '{s}'", .{name}) catch "Missing integer argument";
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", message);
        return null;
    };
    return switch (value) {
        .integer => |integer| if (integer >= 0) @as(usize, @intCast(integer)) else {
            var message_buffer: [128]u8 = undefined;
            const message = std.fmt.bufPrint(&message_buffer, "'{s}' must be a non-negative integer", .{name}) catch "Argument must be a non-negative integer";
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", message);
            return null;
        },
        else => {
            var message_buffer: [128]u8 = undefined;
            const message = std.fmt.bufPrint(&message_buffer, "'{s}' must be a non-negative integer", .{name}) catch "Argument must be a non-negative integer";
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", message);
            return null;
        },
    };
}

fn requireBufferRevision(
    out: *List,
    allocator: Allocator,
    state: *const EditorState,
    args: std.json.ObjectMap,
    current: u64,
) !bool {
    const expected = switch (args.get("expected_buffer_revision") orelse {
        _ = try writeError(out, allocator, state.revision, "invalid_arguments", "Missing integer argument 'expected_buffer_revision'");
        return false;
    }) {
        .integer => |integer| if (integer >= 0) @as(u64, @intCast(integer)) else {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'expected_buffer_revision' must be a non-negative integer");
            return false;
        },
        else => {
            _ = try writeError(out, allocator, state.revision, "invalid_arguments", "'expected_buffer_revision' must be a non-negative integer");
            return false;
        },
    };
    if (expected != current) {
        var message_buffer: [192]u8 = undefined;
        const message = std.fmt.bufPrint(&message_buffer, "Code editor buffer changed: expected buffer revision {d}, current buffer revision is {d}. Re-read before retrying.", .{ expected, current }) catch "Code editor buffer changed. Re-read before retrying.";
        _ = try writeError(out, allocator, state.revision, "conflict", message);
        return false;
    }
    return true;
}

fn isUtf8Boundary(text: []const u8, offset: usize) bool {
    if (offset > text.len) return false;
    if (offset == text.len) return true;
    return (text[offset] & 0xC0) != 0x80;
}

fn nodeHasBehavior(node: *const SceneNode, behavior_name: []const u8) bool {
    for (node.behaviors) |behavior| {
        if (std.mem.eql(u8, behavior.name, behavior_name)) return true;
    }
    return false;
}

fn findHostBehaviorParam(behavior: *const HostBehavior, param_name: []const u8) ?*const HostBehaviorParam {
    for (behavior.params) |*param| {
        if (std.mem.eql(u8, param.name, param_name)) return param;
    }
    return null;
}

fn lookupBehavior(
    out: *List,
    allocator: Allocator,
    arena: Allocator,
    state: *const EditorState,
    options: Options,
    behavior_name: []const u8,
) !?*const HostBehavior {
    const host = options.host orelse {
        _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose behavior schemas");
        return null;
    };
    const list_behaviors = host.list_behaviors orelse {
        _ = try writeError(out, allocator, state.revision, "unavailable", "This host does not expose behavior schemas");
        return null;
    };
    const behaviors = list_behaviors(host.userdata, arena) catch |err| {
        try writeHostError(out, allocator, state, "behavior_failed", "Could not list behavior schemas", err);
        return null;
    };
    for (behaviors) |*behavior| {
        if (std.mem.eql(u8, behavior.name, behavior_name)) return behavior;
    }
    _ = try writeError(out, allocator, state.revision, "unknown_behavior", "No script declares that behavior");
    return null;
}

fn hostParamToDecl(
    out: *List,
    allocator: Allocator,
    state: *const EditorState,
    param: *const HostBehaviorParam,
) !?behavior_schema.ParamDecl {
    const kind = std.meta.stringToEnum(behavior_schema.ParamKind, param.kind) orelse {
        _ = try writeError(out, allocator, state.revision, "unknown_param", "Behavior parameter has an unknown type");
        return null;
    };
    return .{
        .name = param.name,
        .label = param.label,
        .kind = kind,
        .options = param.options,
        .default = .{ .f64 = 0 },
        .schema = param.schema,
        .min = param.min,
        .max = param.max,
        .step = param.step,
    };
}

fn appendHostScript(out: *List, allocator: Allocator, script: *const HostScript, include_source: bool) !void {
    try out.appendSlice(allocator, "{\"name\":");
    try appendJsonString(out, allocator, script.name);
    try out.appendSlice(allocator, ",\"path\":");
    try appendJsonString(out, allocator, script.path);
    try appendBoolField(out, allocator, "selected", script.selected);
    try appendBoolField(out, allocator, "valid", script.valid);
    try out.appendSlice(allocator, ",\"diagnostic\":");
    try appendJsonString(out, allocator, script.diagnostic);
    try out.appendSlice(allocator, ",\"behavior\":");
    try appendOptionalString(out, allocator, script.behavior);
    if (include_source) {
        try out.appendSlice(allocator, ",\"source\":");
        try appendJsonString(out, allocator, script.source);
    }
    try out.append(allocator, '}');
}

fn appendHostBehavior(out: *List, allocator: Allocator, behavior: *const HostBehavior) !void {
    try out.appendSlice(allocator, "{\"name\":");
    try appendJsonString(out, allocator, behavior.name);
    try out.appendSlice(allocator, ",\"label\":");
    try appendJsonString(out, allocator, behavior.label);
    try out.appendSlice(allocator, ",\"script\":");
    try appendJsonString(out, allocator, behavior.script);
    try out.appendSlice(allocator, ",\"params\":[");
    for (behavior.params, 0..) |param, index| {
        if (index != 0) try out.append(allocator, ',');
        try out.appendSlice(allocator, "{\"name\":");
        try appendJsonString(out, allocator, param.name);
        try out.appendSlice(allocator, ",\"label\":");
        try appendJsonString(out, allocator, param.label);
        try out.appendSlice(allocator, ",\"kind\":");
        try appendJsonString(out, allocator, param.kind);
        try out.appendSlice(allocator, ",\"default\":");
        try appendJsonString(out, allocator, param.default);
        if (param.min) |minimum| try appendFmt(out, allocator, ",\"min\":{d}", .{minimum});
        if (param.max) |maximum| try appendFmt(out, allocator, ",\"max\":{d}", .{maximum});
        if (param.step) |step| try appendFmt(out, allocator, ",\"step\":{d}", .{step});
        if (param.options.len > 0) {
            try out.appendSlice(allocator, ",\"choices\":[");
            for (param.options, 0..) |choice, choice_index| {
                if (choice_index != 0) try out.append(allocator, ',');
                try appendJsonString(out, allocator, choice);
            }
            try out.append(allocator, ']');
        }
        if (param.schema.len > 0) {
            try out.appendSlice(allocator, ",\"schema\":");
            try appendJsonString(out, allocator, param.schema);
        }
        try out.append(allocator, '}');
    }
    try out.appendSlice(allocator, "]}");
}

fn appendCodeEditorState(out: *List, allocator: Allocator, editor_state: *const HostCodeEditorState) !void {
    try out.appendSlice(allocator, "{\"open\":");
    try out.appendSlice(allocator, if (editor_state.open) "true" else "false");
    try out.appendSlice(allocator, ",\"selected_script\":");
    try appendJsonString(out, allocator, editor_state.selected_script);
    try out.appendSlice(allocator, ",\"script_name\":");
    try appendJsonString(out, allocator, editor_state.script_name);
    try out.appendSlice(allocator, ",\"script_path\":");
    try appendJsonString(out, allocator, editor_state.script_path);
    try appendBoolField(out, allocator, "dirty", editor_state.dirty);
    try appendFmt(out, allocator, ",\"buffer_revision\":{d}", .{editor_state.buffer_revision});
    try appendFmt(out, allocator, ",\"buffer_length\":{d}", .{editor_state.buffer_length});
    try appendFmt(out, allocator, ",\"caret_line\":{d}", .{editor_state.caret_line});
    try appendFmt(out, allocator, ",\"caret_column\":{d}", .{editor_state.caret_column});
    try appendFmt(out, allocator, ",\"caret_offset\":{d}", .{editor_state.caret_offset});
    try out.appendSlice(allocator, ",\"status\":");
    try appendJsonString(out, allocator, editor_state.status);
    try appendBoolField(out, allocator, "script_valid", editor_state.script_valid);
    try out.appendSlice(allocator, ",\"script_diagnostic\":");
    try appendJsonString(out, allocator, editor_state.script_diagnostic);
    try appendBoolField(out, allocator, "analysis_available", editor_state.analysis_available);
    try appendBoolField(out, allocator, "analysis_checked", editor_state.analysis_checked);
    try appendBoolField(out, allocator, "analysis_pending", editor_state.analysis_pending);
    try out.appendSlice(allocator, ",\"diagnostics\":[");
    for (editor_state.diagnostics, 0..) |diagnostic, index| {
        if (index != 0) try out.append(allocator, ',');
        try appendFmt(out, allocator, "{{\"line\":{d},\"column\":{d},\"end_line\":{d},\"end_column\":{d},\"message\":", .{
            diagnostic.line,
            diagnostic.column,
            diagnostic.end_line,
            diagnostic.end_column,
        });
        try appendJsonString(out, allocator, diagnostic.message);
        try out.append(allocator, '}');
    }
    try out.appendSlice(allocator, "],\"source\":");
    try appendJsonString(out, allocator, editor_state.source);
    try out.append(allocator, '}');
}

fn appendBoolField(out: *List, allocator: Allocator, name: []const u8, value: bool) !void {
    try out.append(allocator, ',');
    try appendString(out, allocator, name);
    try out.append(allocator, ':');
    try out.appendSlice(allocator, if (value) "true" else "false");
}

fn appendString(out: *List, allocator: Allocator, value: []const u8) !void {
    try appendJsonString(out, allocator, value);
}

fn appendJsonString(out: *List, allocator: Allocator, value: []const u8) !void {
    try out.append(allocator, '"');
    for (value) |byte| switch (byte) {
        '"' => try out.appendSlice(allocator, "\\\""),
        '\\' => try out.appendSlice(allocator, "\\\\"),
        '\n' => try out.appendSlice(allocator, "\\n"),
        '\r' => try out.appendSlice(allocator, "\\r"),
        '\t' => try out.appendSlice(allocator, "\\t"),
        0...8, 11, 12, 14...31 => try appendFmt(out, allocator, "\\u00{x:0>2}", .{byte}),
        else => try out.append(allocator, byte),
    };
    try out.append(allocator, '"');
}

fn appendFmt(out: *List, allocator: Allocator, comptime format: []const u8, args: anytype) !void {
    const rendered = try std.fmt.allocPrint(allocator, format, args);
    defer allocator.free(rendered);
    try out.appendSlice(allocator, rendered);
}

test "commands expose state, edit with revision guards, and undo" {
    const allocator = std.testing.allocator;
    var state = EditorState.init(allocator);
    defer state.deinit();
    try state.addNode(0, .{
        .id = Id.fromWords(1, 1),
        .name = "Root",
        .kind = .group,
    });
    const initial_revision = state.revision;

    const tree = try handle(allocator, &state, "{\"kind\":\"query\",\"name\":\"scene.get_tree\"}", .{});
    defer allocator.free(tree.bytes);
    try std.testing.expect(!tree.command_applied);
    var parsed_tree = try std.json.parseFromSlice(std.json.Value, allocator, tree.bytes, .{});
    defer parsed_tree.deinit();
    try std.testing.expect(std.mem.indexOf(u8, tree.bytes, "\"name\":\"Root\"") != null);

    const node_id = Id.fromWords(1, 1).toHex();
    const stale = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.rename\",\"arguments\":{{\"id\":\"{s}\",\"name\":\"Renamed\",\"expected_revision\":{d}}}}}", .{ node_id, initial_revision + 1 });
    defer allocator.free(stale);
    const conflict = try handle(allocator, &state, stale, .{});
    defer allocator.free(conflict.bytes);
    try std.testing.expect(std.mem.indexOf(u8, conflict.bytes, "\"code\":\"conflict\"") != null);
    try std.testing.expectEqual(initial_revision, state.revision);

    const rename = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.rename\",\"arguments\":{{\"id\":\"{s}\",\"name\":\"Renamed\",\"expected_revision\":{d}}}}}", .{ node_id, initial_revision });
    defer allocator.free(rename);
    const renamed = try handle(allocator, &state, rename, .{});
    defer allocator.free(renamed.bytes);
    try std.testing.expect(renamed.command_applied);
    var parsed_rename = try std.json.parseFromSlice(std.json.Value, allocator, renamed.bytes, .{});
    defer parsed_rename.deinit();
    try std.testing.expectEqualStrings("Renamed", state.document.findNodeConst(Id.fromWords(1, 1)).?.name);
    try std.testing.expectEqual(initial_revision + 1, state.revision);

    const undo = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"history.undo\",\"arguments\":{{\"expected_revision\":{d}}}}}", .{state.revision});
    defer allocator.free(undo);
    const undone = try handle(allocator, &state, undo, .{});
    defer allocator.free(undone.bytes);
    try std.testing.expect(undone.command_applied);
    try std.testing.expectEqualStrings("Root", state.document.findNodeConst(Id.fromWords(1, 1)).?.name);
}

test "commands create groups and reject locked nodes" {
    const allocator = std.testing.allocator;
    var state = EditorState.init(allocator);
    defer state.deinit();
    const create = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.create\",\"arguments\":{{\"name\":\"Agent Group\",\"expected_revision\":{d}}}}}", .{state.revision});
    defer allocator.free(create);
    const created = try handle(allocator, &state, create, .{});
    defer allocator.free(created.bytes);
    try std.testing.expect(created.command_applied);
    try std.testing.expectEqual(@as(usize, 1), state.document.nodes.items.len);
    const node = &state.document.nodes.items[0];
    try std.testing.expectEqualStrings("Agent Group", node.name);
    const id = node.id;
    _ = try state.setNodeLocked(id, true);
    const rename = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.rename\",\"arguments\":{{\"id\":\"{s}\",\"name\":\"Nope\",\"expected_revision\":{d}}}}}", .{ id.toHex(), state.revision });
    defer allocator.free(rename);
    const refused = try handle(allocator, &state, rename, .{});
    defer allocator.free(refused.bytes);
    try std.testing.expect(std.mem.indexOf(u8, refused.bytes, "\"code\":\"node_locked\"") != null);
}

fn testSaveProject(userdata: ?*anyopaque) bool {
    const called: *bool = @ptrCast(@alignCast(userdata orelse return false));
    called.* = true;
    return true;
}

test "commands hide, lock, reparent, and delete subtrees" {
    const allocator = std.testing.allocator;
    var state = EditorState.init(allocator);
    defer state.deinit();
    const root = Id.fromWords(2, 1);
    const parent = Id.fromWords(2, 2);
    const child = Id.fromWords(2, 3);
    try state.addNode(0, .{ .id = root, .name = "Root", .kind = .group });
    try state.addNode(1, .{ .id = parent, .parent = root, .name = "Parent", .kind = .group });
    try state.addNode(2, .{ .id = child, .parent = parent, .name = "Child", .kind = .group });

    const hide = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.set_visible\",\"arguments\":{{\"id\":\"{s}\",\"visible\":false,\"expected_revision\":{d}}}}}", .{ parent.toHex(), state.revision });
    defer allocator.free(hide);
    const hidden = try handle(allocator, &state, hide, .{});
    defer allocator.free(hidden.bytes);
    var parsed_hide = try std.json.parseFromSlice(std.json.Value, allocator, hidden.bytes, .{});
    defer parsed_hide.deinit();
    try std.testing.expect(!state.document.findNodeConst(parent).?.visible);

    const lock = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.set_locked\",\"arguments\":{{\"id\":\"{s}\",\"locked\":true,\"expected_revision\":{d}}}}}", .{ parent.toHex(), state.revision });
    defer allocator.free(lock);
    const locked = try handle(allocator, &state, lock, .{});
    defer allocator.free(locked.bytes);
    try std.testing.expect(state.document.findNodeConst(parent).?.locked);

    const delete_locked = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.delete\",\"arguments\":{{\"id\":\"{s}\",\"expected_revision\":{d}}}}}", .{ parent.toHex(), state.revision });
    defer allocator.free(delete_locked);
    const refused = try handle(allocator, &state, delete_locked, .{});
    defer allocator.free(refused.bytes);
    try std.testing.expect(std.mem.indexOf(u8, refused.bytes, "\"code\":\"node_locked\"") != null);
    try std.testing.expectEqual(@as(usize, 3), state.document.nodes.items.len);

    const unlock = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.set_locked\",\"arguments\":{{\"id\":\"{s}\",\"locked\":false,\"expected_revision\":{d}}}}}", .{ parent.toHex(), state.revision });
    defer allocator.free(unlock);
    const unlocked = try handle(allocator, &state, unlock, .{});
    defer allocator.free(unlocked.bytes);
    const delete_unlocked = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.delete\",\"arguments\":{{\"id\":\"{s}\",\"expected_revision\":{d}}}}}", .{ parent.toHex(), state.revision });
    defer allocator.free(delete_unlocked);
    const deleted = try handle(allocator, &state, delete_unlocked, .{});
    defer allocator.free(deleted.bytes);
    var parsed_delete = try std.json.parseFromSlice(std.json.Value, allocator, deleted.bytes, .{});
    defer parsed_delete.deinit();
    try std.testing.expectEqual(@as(usize, 1), state.document.nodes.items.len);
    try std.testing.expect(state.document.findNodeConst(root) != null);
    try std.testing.expect(state.document.findNodeConst(child) == null);
}

test "commands save through the host and reject deleting the last root" {
    const allocator = std.testing.allocator;
    var state = EditorState.init(allocator);
    defer state.deinit();
    const root = Id.fromWords(3, 1);
    try state.addNode(0, .{ .id = root, .name = "Root", .kind = .group });
    var called = false;
    const save = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"project.save\",\"arguments\":{{\"expected_revision\":{d}}}}}", .{state.revision});
    defer allocator.free(save);
    const saved = try handle(allocator, &state, save, .{ .host = .{ .userdata = &called, .save_project = testSaveProject } });
    defer allocator.free(saved.bytes);
    var parsed_save = try std.json.parseFromSlice(std.json.Value, allocator, saved.bytes, .{});
    defer parsed_save.deinit();
    try std.testing.expect(called);

    const delete_root = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.delete\",\"arguments\":{{\"id\":\"{s}\",\"expected_revision\":{d}}}}}", .{ root.toHex(), state.revision });
    defer allocator.free(delete_root);
    const refused = try handle(allocator, &state, delete_root, .{});
    defer allocator.free(refused.bytes);
    var parsed_refused = try std.json.parseFromSlice(std.json.Value, allocator, refused.bytes, .{});
    defer parsed_refused.deinit();
    try std.testing.expect(std.mem.indexOf(u8, refused.bytes, "\"code\":\"invalid_operation\"") != null);
}

test "commands create cubes, edit component fields, and duplicate nodes" {
    const allocator = std.testing.allocator;
    var state = EditorState.init(allocator);
    defer state.deinit();
    const root = Id.fromWords(4, 1);
    try state.addNode(0, .{ .id = root, .name = "Root", .kind = .group });

    const create = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.create_cube\",\"arguments\":{{\"name\":\"Box\",\"expected_revision\":{d}}}}}", .{state.revision});
    defer allocator.free(create);
    const created = try handle(allocator, &state, create, .{});
    defer allocator.free(created.bytes);
    var parsed_create = try std.json.parseFromSlice(std.json.Value, allocator, created.bytes, .{});
    defer parsed_create.deinit();
    const cube = state.document.nodes.items[1];
    try std.testing.expectEqual(scene_document.NodeKind.mesh, cube.kind);
    try std.testing.expectEqual(@as(usize, 1), cube.components.len);

    const add_component = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.add_component\",\"arguments\":{{\"id\":\"{s}\",\"component\":\"render.LocalTransform3D\",\"expected_revision\":{d}}}}}", .{ cube.id.toHex(), state.revision });
    defer allocator.free(add_component);
    const added = try handle(allocator, &state, add_component, .{});
    defer allocator.free(added.bytes);
    try std.testing.expect(state.document.findNodeComponentConst(cube.id, "render.LocalTransform3D") != null);

    const set_field = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.set_field\",\"arguments\":{{\"id\":\"{s}\",\"component\":\"render.LocalTransform3D\",\"field\":\"position\",\"value\":[1,2,3],\"expected_revision\":{d}}}}}", .{ cube.id.toHex(), state.revision });
    defer allocator.free(set_field);
    const field_set = try handle(allocator, &state, set_field, .{});
    defer allocator.free(field_set.bytes);
    var parsed_set = try std.json.parseFromSlice(std.json.Value, allocator, field_set.bytes, .{});
    defer parsed_set.deinit();
    const component_value = state.document.findNodeComponentConst(cube.id, "render.LocalTransform3D").?;
    try std.testing.expectEqual(@as(usize, 3), component_value.fields.len);

    const duplicate = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.duplicate\",\"arguments\":{{\"id\":\"{s}\",\"expected_revision\":{d}}}}}", .{ cube.id.toHex(), state.revision });
    defer allocator.free(duplicate);
    const duplicated = try handle(allocator, &state, duplicate, .{});
    defer allocator.free(duplicated.bytes);
    var parsed_duplicate = try std.json.parseFromSlice(std.json.Value, allocator, duplicated.bytes, .{});
    defer parsed_duplicate.deinit();
    try std.testing.expectEqual(@as(usize, 3), state.document.nodes.items.len);
    var found_copy = false;
    for (state.document.nodes.items) |node| {
        if (std.mem.eql(u8, node.name, "Box Copy")) found_copy = true;
    }
    try std.testing.expect(found_copy);
}

test "commands allow deleting a prefab instance root but not its children" {
    const allocator = std.testing.allocator;
    var state = EditorState.init(allocator);
    defer state.deinit();
    const root = Id.fromWords(5, 1);
    const instance = Id.fromWords(5, 2);
    try state.addNode(0, .{ .id = root, .name = "Root", .kind = .group });
    try state.addNode(1, .{ .id = instance, .parent = root, .name = "Instance", .kind = .prefab_instance, .prefab_asset = "missing_prefab" });
    const delete = try std.fmt.allocPrint(allocator, "{{\"kind\":\"command\",\"name\":\"scene.node.delete\",\"arguments\":{{\"id\":\"{s}\",\"expected_revision\":{d}}}}}", .{ instance.toHex(), state.revision });
    defer allocator.free(delete);
    const deleted = try handle(allocator, &state, delete, .{});
    defer allocator.free(deleted.bytes);
    var parsed = try std.json.parseFromSlice(std.json.Value, allocator, deleted.bytes, .{});
    defer parsed.deinit();
    try std.testing.expect(state.document.findNodeConst(instance) == null);
    try std.testing.expect(state.document.findNodeConst(root) != null);
}
