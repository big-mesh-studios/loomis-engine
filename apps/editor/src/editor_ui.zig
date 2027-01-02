//! Zig editor shell built from the shared plain-data UI components.
//!
//! `Shell` owns a transient, non-snapshotted ECS UI world. `sync` patches stable keyed nodes
//! from a lightweight `View` snapshot of `EditorState`/session view data, `updateLayout` runs
//! the shared layout engine, and input is handled by the shared input controller. Widget
//! actions are queued as `Action` values for the editor runtime command path; this module
//! never mutates `EditorState` or authored documents directly.

const std = @import("std");
const loomis = @import("loomis");

const ui = loomis.ui;
const layout = ui.layout;
const components = ui.components;
const ecs = loomis.ecs;
const types = loomis.render.types;
const editor = loomis.editor;
const validation = editor.project_validation;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Entity = ecs.Entity;
const World = ecs.World;
const Panel = editor.state.Panel;
const Tool = editor.state.Tool;
const GizmoMode = editor.state.GizmoMode;

pub const SideDock = enum { right, left };
pub const SplitPanel = enum { scene, side };

pub const SceneNodeRow = struct {
    index: u32,
    name: []const u8,
    kind: []const u8,
    depth: u8,
    selected: bool,
    visible: bool = true,
    locked: bool = false,
    prefab_child: bool = false,
    prefab_target: u32 = 0,
};

pub const DefinitionRow = struct {
    name: []const u8,
    summary: []const u8,
};

pub const ScriptRow = struct {
    index: u32,
    name: []const u8,
    path: []const u8,
    ok: bool,
    selected: bool,
};

pub const SceneFileRow = struct {
    index: u32,
    path: []const u8,
    active: bool,
    dirty: bool,
};

pub const ComponentFieldRow = struct {
    schema_index: u32,
    field_index: u32,
    label: []const u8,
    value: []const u8,
    can_reset: bool = false,
    mixed: bool = false,
    overridden: bool = false,
    asset_kind: ?validation.AssetKind = null,
    data_ref: bool = false,
    data_schema: []const u8 = "",
};

pub const AssetRow = struct {
    index: u32,
    kind: validation.AssetKind,
    name: []const u8,
    path: []const u8,
    detail: []const u8,
    status: validation.AssetStatus,
    preview_id: u32 = 0,
    selected: bool = false,
};

pub const ValidationRow = struct {
    index: u32,
    severity: validation.Severity,
    message: []const u8,
    scene_path: []const u8,
    node_name: []const u8,
    field_hint: []const u8,
};

pub const ComponentRow = struct {
    schema_index: u32,
    label: []const u8,
    name: []const u8,
    removable: bool,
    fields: []const ComponentFieldRow,
    reason: []const u8 = "",
};

pub const AvailableComponentRow = struct {
    schema_index: u32,
    label: []const u8,
    category: []const u8,
};

pub const TileLayerRow = struct {
    index: u32,
    name: []const u8,
    kind: []const u8,
    visible: bool,
    locked: bool,
    active: bool,
};

pub const LevelElementRow = struct {
    index: u32,
    label: []const u8,
    selected: bool = false,
};

pub const LevelAuthoringView = struct {
    active: bool = false,
    asset_name: []const u8 = "",
    details: []const u8 = "",
    selected_kind: []const u8 = "none",
    selected_label: []const u8 = "",
    has_selection: bool = false,
    draft_points: u32 = 0,
    wall_line_count: u32 = 0,
    wall_openings: u32 = 0,
    elements: []const LevelElementRow = &.{},
    fields: []const LegacyFieldRow = &.{},
};

pub const TileAuthoringView = struct {
    details: []const u8 = "",
    tileset_name: []const u8 = "",
    tile_width: u32 = 16,
    tile_height: u32 = 16,
    margin: u32 = 0,
    spacing: u32 = 0,
    tile_count: u32 = 0,
    active_layer: u32 = 0,
    layer_count: u32 = 0,
    palette_tile: u32 = 1,
    palette_flags: u8 = 0,
    active_auto_set: []const u8 = "",
    auto_set_names: []const []const u8 = &.{},
    auto_slots: [16]u32 = @splat(0),
    layers: []const TileLayerRow = &.{},
    tile_preview_ids: []const u32 = &.{},
    mask_preview_ids: [16]u32 = @splat(0),
    mask_tile_preview_ids: [16]u32 = @splat(0),
    auto_set_preview_ids: []const u32 = &.{},
};

pub const ModelParamRow = struct {
    index: u32,
    name: []const u8,
    input_id: []const u8,
    value: []const u8,
};

pub const ModelView = struct {
    has_model: bool = false,
    name: []const u8 = "",
    info: []const u8 = "",
    overrides: []const u8 = "",
    params: []const ModelParamRow = &.{},
};

pub const LegacyFieldRow = struct {
    id: []const u8,
    label: []const u8,
    value: []const u8,
    field: u8,
};

pub const LegacyComponentView = struct {
    visible: bool = false,
    fields: []const LegacyFieldRow = &.{},
};

pub const PlayEditRow = struct {
    index: u32,
    label: []const u8,
    value: []const u8,
    selected: bool,
};

pub const PlayLogRow = struct {
    index: u32,
    script: []const u8,
    message: []const u8,
    is_error: bool,
};

pub const DataRecordRow = struct {
    index: u32,
    id: []const u8,
    summary: []const u8,
    selected: bool = false,
};

pub const DataFieldRow = struct {
    index: u32,
    name: []const u8,
    label: []const u8,
    kind: []const u8,
    value: []const u8,
    removed: bool = false,
    invalid: bool = false,
};

pub const AnimationFrameRow = struct {
    index: u32,
    cell: []const u8,
    hold: []const u8,
};

pub const InputActionRow = struct {
    index: u32,
    name: []const u8,
    keys: []const u8,
};

pub const DataTableView = struct {
    table_names: []const []const u8 = &.{},
    active_table: []const u8 = "",
    table_path: []const u8 = "",
    table_status: []const u8 = "",
    table_diagnostic: []const u8 = "",
    schema_name: []const u8 = "",
    schema_label: []const u8 = "",
    schema_status: []const u8 = "",
    schema_diagnostic: []const u8 = "",
    query: []const u8 = "",
    records: []const DataRecordRow = &.{},
    selected_record_id: []const u8 = "",
    fields: []const DataFieldRow = &.{},
    new_record_id: []const u8 = "new_record",
    animation_names: []const []const u8 = &.{},
    active_animation: []const u8 = "",
    animation_path: []const u8 = "",
    animation_status: []const u8 = "",
    animation_diagnostic: []const u8 = "",
    animation_kind: []const u8 = "",
    animation_duration: []const u8 = "",
    animation_sheet: []const u8 = "",
    animation_use_cells: bool = false,
    animation_sheet_size: []const u8 = "",
    animation_cell_origin: []const u8 = "",
    animation_cell_size: []const u8 = "",
    animation_cell_gap: []const u8 = "",
    animation_layout_diagnostic: []const u8 = "",
    animation_fps: []const u8 = "",
    animation_timeline: []const u8 = "",
    animation_loop: bool = true,
    animation_target: []const u8 = "",
    animation_texture: []const u8 = "",
    animation_frames: []const AnimationFrameRow = &.{},
    animation_new_name: []const u8 = "new_anim",
    input_actions: []const InputActionRow = &.{},
    input_new_name: []const u8 = "new_action",
    input_new_keys: []const u8 = "a",
};

pub const DataPickerRow = struct {
    index: u32,
    record_id: []const u8,
    table_name: []const u8,
    summary: []const u8,
};

pub const ScenarioRow = struct {
    index: u32,
    name: []const u8,
    scene: []const u8,
    status: []const u8,
    selected: bool = false,
};

pub const PrefabOverrideRow = struct {
    index: u32,
    label: []const u8,
    orphan: bool = false,
    can_revert: bool = true,
};

pub const PrefabView = struct {
    editing_source: []const u8 = "",
    active: bool = false,
    asset_name: []const u8 = "",
    source_path: []const u8 = "",
    source_status: []const u8 = "",
    diagnostic: []const u8 = "",
    is_instance: bool = false,
    is_child: bool = false,
    is_added_child: bool = false,
    child_name: []const u8 = "",
    child_removed: bool = false,
    override_count: u32 = 0,
    overrides: []const PrefabOverrideRow = &.{},
    promote_name: []const u8 = "",
    transform_overridden: bool = false,
    visible_overridden: bool = false,
};

pub const InspectorView = struct {
    has_selection: bool = false,
    locked: bool = false,
    is_play: bool = false,
    multi_selection: bool = false,
    selected_count: u32 = 0,
    mixed_transform: [7]bool = @splat(false),
    runtime_only: bool = false,
    runtime_detail: []const u8 = "",
    hierarchy: []const u8 = "",
    script_name: []const u8 = "",
    script_path: []const u8 = "",
    script_diagnostic: []const u8 = "",
    play_edits: []const PlayEditRow = &.{},
    logs: []const PlayLogRow = &.{},
    name: []const u8 = "",
    script: []const u8 = "",
    visible: bool = true,
    position: [3]f32 = .{ 0, 0, 0 },
    yaw: f32 = 0,
    scale: [3]f32 = .{ 1, 1, 1 },
    components: []const ComponentRow = &.{},
    available_components: []const AvailableComponentRow = &.{},
    model: ModelView = .{},
    prefab: PrefabView = .{},
    terrain: LegacyComponentView = .{},
    sdf: LegacyComponentView = .{},
    voxel: LegacyComponentView = .{},
    tilemap: LegacyComponentView = .{},
};

pub const CodeSpanKind = enum(u8) {
    plain,
    keyword,
    builtin,
    comment,
    string,
    number,
    operator,
};

pub const CodeSpan = struct {
    text: []const u8,
    kind: CodeSpanKind = .plain,
};

pub const CodeLineMark = struct {
    start_x: f32,
    width: f32,
};

pub const CodeLineView = struct {
    spans: []const CodeSpan = &.{},
    marks: []const CodeLineMark = &.{},
};

pub const CodeCompletionItemView = struct {
    label: []const u8 = "",
    kind: []const u8 = "",
    detail: []const u8 = "",
};

pub const CodeEditorView = struct {
    completion_open: bool = false,
    completion_items: []const CodeCompletionItemView = &.{},
    completion_selected: usize = 0,
    completion_window_start: usize = 0,
    completion_x: f32 = 0,
    completion_y: f32 = 0,
    open: bool = false,
    script_name: []const u8 = "",
    script_path: []const u8 = "",
    dirty: bool = false,
    lines: []const CodeLineView = &.{},
    first_line: usize = 0,
    /// Fractional part of the first visible line already scrolled off the top.
    scroll_fraction: f32 = 0,
    total_lines: usize = 0,
    caret_line: usize = 0,
    caret_x: f32 = 0,
    line_height: f32 = 20,
    gutter_width: f32 = 46,
    area_height: f32 = 420,
    error_line: usize = 0,
    diagnostic_lines: []const []const u8 = &.{},
    has_error: bool = false,
    status: []const u8 = "",
    visible_lines: usize = 20,
};

pub const PixelEditorView = struct {
    open: bool = false,
    asset_name: []const u8 = "",
    source_name: []const u8 = "",
    width: u32 = 0,
    height: u32 = 0,
    tool: u8 = 0,
    color: [4]u8 = .{ 0, 0, 0, 255 },
    dirty: bool = false,
    can_undo: bool = false,
    can_redo: bool = false,
    zoom_percent: u32 = 100,
    tile_grid: bool = false,
    grid_visible: bool = false,
    status: []const u8 = "",
    confirm_close: bool = false,
    palette: [editor.pixel_document.default_palette.len][4]u8 = editor.pixel_document.default_palette,
    palette_index: i32 = 0,
    color_picker_open: bool = false,
    color_draft: [4]u8 = .{ 0, 0, 0, 255 },
};

fn agentRelayLabel(status: editor.state.AgentRelayStatus) ?[]const u8 {
    return switch (status) {
        .hidden => null,
        .connecting => "MCP relay: connecting",
        .connected => "MCP relay: connected",
        .reconnecting => "MCP relay: reconnecting",
        .rejected => "MCP relay: token rejected",
        .unavailable => "MCP relay: unavailable",
    };
}

fn agentRelayColor(status: editor.state.AgentRelayStatus, palette: *const ui.theme.Theme) types.Color {
    return switch (status) {
        .connected => .{ .r = 0.35, .g = 0.82, .b = 0.70, .a = 1.0 },
        .connecting, .reconnecting => .{ .r = 0.94, .g = 0.72, .b = 0.38, .a = 1.0 },
        .rejected, .unavailable => .{ .r = 0.92, .g = 0.48, .b = 0.48, .a = 1.0 },
        .hidden => palette.muted_text,
    };
}

pub const ProjectMenuExampleRow = struct {
    index: u32,
    id: []const u8,
    name: []const u8,
    detail: []const u8,
    selected: bool = false,
};

pub const ProjectMenuView = struct {
    open: bool = false,
    busy: bool = false,
    continue_available: bool = false,
    continue_name: []const u8 = "",
    status: []const u8 = "",
    examples_open: bool = false,
    selected_example: u32 = 0,
    examples: []const ProjectMenuExampleRow = &.{},
};

pub const View = struct {
    project_name: []const u8 = "",
    scene_path: []const u8 = "",
    status: []const u8 = "",
    profiler: []const u8 = "",
    agent_relay: editor.state.AgentRelayStatus = .hidden,
    selection_name: []const u8 = "",
    playing: bool = false,
    /// Game fullscreen mode: the editor chrome is hidden and only the
    /// game (the play-mode viewport) is shown.
    fullscreen: bool = false,
    paused: bool = false,
    play_speed: f32 = 1,
    pause_on_script_error: bool = false,
    multi_select: bool = false,
    pivot_center: bool = false,
    /// Global multiplier applied to every editor chrome text pixel size.
    font_scale: f32 = 1,
    clipboard_count: u32 = 0,
    tree_filter: []const u8 = "",
    snap_enabled: bool = true,
    grid_visible: bool = true,
    snap_move: f32 = 0.5,
    snap_rotate: f32 = 15,
    snap_scale: f32 = 0.1,
    command_palette_open: bool = false,
    command_palette_query: []const u8 = "",
    shortcuts_open: bool = false,
    recovery_available: bool = false,
    recovery_differs: bool = false,
    recovery_scene: []const u8 = "",
    asset_query: []const u8 = "",
    asset_kind_filter: u8 = 0,
    asset_rows: []const AssetRow = &.{},
    selected_asset: i32 = -1,
    selected_asset_name: []const u8 = "",
    selected_asset_kind: []const u8 = "",
    selected_asset_path: []const u8 = "",
    selected_asset_detail: []const u8 = "",
    selected_asset_status: validation.AssetStatus = .ok,
    selected_asset_editable: bool = false,
    selected_asset_edit_note: []const u8 = "",
    asset_picker_open: bool = false,
    asset_picker_kind: validation.AssetKind = .mesh,
    asset_picker_query: []const u8 = "",
    picker_asset_rows: []const AssetRow = &.{},
    prefab_editing: []const u8 = "",
    data_view: DataTableView = .{},
    data_picker_open: bool = false,
    data_picker_schema: []const u8 = "",
    data_picker_query: []const u8 = "",
    data_picker_rows: []const DataPickerRow = &.{},
    scenario_rows: []const ScenarioRow = &.{},
    scenario_selected: u32 = 0,
    scenario_report: []const u8 = "",
    scenario_ran: bool = false,
    scenario_passed: u32 = 0,
    scenario_failed: u32 = 0,
    validation_rows: []const ValidationRow = &.{},
    validation_ran: bool = false,
    validation_errors: u32 = 0,
    validation_warnings: u32 = 0,
    dirty: bool = false,
    can_undo: bool = false,
    can_redo: bool = false,
    active_panel: Panel = .inspector,
    mobile_panel: Panel = .scene,
    drawer_open: bool = false,
    mobile: bool = false,
    /// Physical-frame insets converted to logical pixels: left, top, right, bottom.
    safe_area: [4]f32 = .{ 0, 0, 0, 0 },
    side_dock: SideDock = .right,
    left_panel_width: f32 = 240,
    right_panel_width: f32 = 340,
    tool: Tool = .select,
    gizmo: GizmoMode = .move,
    node_count: usize = 0,
    script_count: usize = 0,
    nodes: []const SceneNodeRow = &.{},
    definitions: []const DefinitionRow = &.{},
    scripts: []const ScriptRow = &.{},
    scene_files: []const SceneFileRow = &.{},
    selected_script_name: []const u8 = "",
    selected_script_path: []const u8 = "",
    selected_script_diagnostic: []const u8 = "",
    selected_script_source: []const u8 = "",
    typing_status: []const u8 = "",
    inspector: InspectorView = .{},
    reference_path: []const u8 = "",
    reference_visible: bool = false,
    reference_opacity: f32 = 0.5,
    tile_authoring: TileAuthoringView = .{},
    level_authoring: LevelAuthoringView = .{},
    pixel_editor: PixelEditorView = .{},
    code_editor: CodeEditorView = .{},
    project_menu: ProjectMenuView = .{},
};

pub const NodeRowHit = struct {
    row_key_index: u32,
    node_index: u32,
    y_fraction: f32,
    rect: layout.Rect,
};

pub const AssetRowHit = struct {
    row_key_index: u32,
    asset_index: u32,
    rect: layout.Rect,
};

pub const FixedText = struct {
    bytes: [components.text_capacity]u8 = @splat(0),
    len: u16 = 0,

    pub fn slice(self: *const FixedText) []const u8 {
        return self.bytes[0..self.len];
    }
};

pub const PaletteCommand = enum(u32) {
    undo = 1,
    redo,
    save,
    save_all,
    add_cube,
    duplicate_node,
    remove_node,
    copy_nodes,
    cut_nodes,
    paste_nodes,
    toggle_snap,
    toggle_grid,
    toggle_multi_select,
    toggle_pivot_center,
    reset_camera,
    toggle_play,
    play_here,
    save_recovery,
    restore_recovery,
    discard_recovery,
    toggle_shortcuts,
};

pub const PaletteEntry = struct {
    command: PaletteCommand,
    label: []const u8,
    shortcut: []const u8,
};

pub const palette_entries = [_]PaletteEntry{
    .{ .command = .undo, .label = "Undo", .shortcut = "Ctrl/Cmd+Z" },
    .{ .command = .redo, .label = "Redo", .shortcut = "Ctrl/Cmd+Shift+Z" },
    .{ .command = .save, .label = "Save Scene", .shortcut = "Ctrl/Cmd+S" },
    .{ .command = .save_all, .label = "Save All", .shortcut = "Ctrl/Cmd+Shift+S" },
    .{ .command = .add_cube, .label = "Add Cube", .shortcut = "" },
    .{ .command = .duplicate_node, .label = "Duplicate Selection", .shortcut = "Ctrl/Cmd+D" },
    .{ .command = .remove_node, .label = "Delete Selection", .shortcut = "Delete" },
    .{ .command = .copy_nodes, .label = "Copy Nodes", .shortcut = "Ctrl/Cmd+C" },
    .{ .command = .cut_nodes, .label = "Cut Nodes", .shortcut = "Ctrl/Cmd+X" },
    .{ .command = .paste_nodes, .label = "Paste Nodes", .shortcut = "Ctrl/Cmd+V" },
    .{ .command = .toggle_snap, .label = "Toggle Snapping", .shortcut = "Alt+drag bypass" },
    .{ .command = .toggle_grid, .label = "Toggle Grid", .shortcut = "" },
    .{ .command = .toggle_multi_select, .label = "Toggle Multi-select", .shortcut = "" },
    .{ .command = .toggle_pivot_center, .label = "Toggle Center Pivot", .shortcut = "" },
    .{ .command = .reset_camera, .label = "Reset View", .shortcut = "" },
    .{ .command = .toggle_play, .label = "Play / Stop", .shortcut = "" },
    .{ .command = .play_here, .label = "Play Here", .shortcut = "" },
    .{ .command = .save_recovery, .label = "Save Recovery Copy Now", .shortcut = "" },
    .{ .command = .restore_recovery, .label = "Restore Autosave", .shortcut = "" },
    .{ .command = .discard_recovery, .label = "Discard Autosave", .shortcut = "" },
    .{ .command = .toggle_shortcuts, .label = "Shortcut Reference", .shortcut = "" },
};

pub const ShortcutRow = struct {
    keys: []const u8,
    action: []const u8,
};

pub const shortcut_rows = [_]ShortcutRow{
    .{ .keys = "Ctrl/Cmd+P", .action = "Open command palette" },
    .{ .keys = "Ctrl/Cmd+Z", .action = "Undo" },
    .{ .keys = "Ctrl/Cmd+Shift+Z / Ctrl+Y", .action = "Redo" },
    .{ .keys = "Ctrl/Cmd+S", .action = "Save active scene" },
    .{ .keys = "Ctrl/Cmd+Shift+S", .action = "Save all scenes and assets" },
    .{ .keys = "Ctrl/Cmd+D", .action = "Duplicate selected nodes" },
    .{ .keys = "Ctrl/Cmd+C / X / V", .action = "Copy, cut, and paste node subtrees" },
    .{ .keys = "Delete", .action = "Delete selected nodes" },
    .{ .keys = "Alt + drag", .action = "Temporarily bypass snapping" },
    .{ .keys = "Esc", .action = "Close palette or shortcut reference" },
};

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var index: usize = 0;
    while (index + needle.len <= haystack.len) : (index += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[index .. index + needle.len], needle)) return true;
    }
    return false;
}

pub fn paletteEntryMatches(entry: PaletteEntry, query: []const u8) bool {
    return containsIgnoreCase(entry.label, query) or containsIgnoreCase(entry.shortcut, query);
}

pub fn paletteResultCount(query: []const u8) usize {
    var count: usize = 0;
    for (palette_entries) |entry| {
        if (paletteEntryMatches(entry, query)) count += 1;
    }
    return count;
}

pub fn firstPaletteMatch(query: []const u8) ?PaletteEntry {
    for (palette_entries) |entry| {
        if (paletteEntryMatches(entry, query)) return entry;
    }
    return null;
}

pub const Action = union(enum) {
    undo,
    redo,
    save,
    save_all,
    toggle_play,
    play_here,
    toggle_fullscreen,
    toggle_pause,
    step_play,
    cycle_speed,
    restart_play,
    toggle_pause_on_error,
    apply_play_edits,
    discard_play_edits,
    toggle_play_edit: u32,
    open_play_script,
    select_panel: Panel,
    select_mobile_panel: Panel,
    toggle_drawer,
    dock_side,
    reset_panels,
    resize_panel: struct { panel: SplitPanel, delta: f32 },
    select_node: u32,
    select_script: u32,
    select_scene: u32,
    add_component: u32,
    remove_component: u32,
    reset_component_field: struct { schema_index: u32, field_index: u32 },
    set_component_field: struct {
        schema_index: u32,
        field_index: u32,
        text: [components.text_capacity]u8,
        text_len: u16,
    },
    set_transform_field: struct {
        field: u8,
        text: [components.text_capacity]u8,
        text_len: u16,
    },
    apply_transform,
    reset_transform,
    toggle_visible,
    rename_node: FixedText,
    set_script: FixedText,
    set_tool: Tool,
    set_gizmo: GizmoMode,
    set_font_scale: f32,
    toggle_multi_select,
    toggle_pivot_center,
    toggle_snap,
    toggle_grid,
    set_snap_increment: struct { kind: u8, text: FixedText },
    toggle_command_palette,
    close_command_palette,
    set_palette_query: FixedText,
    run_palette_command: PaletteCommand,
    toggle_shortcuts,
    close_shortcuts,
    save_recovery,
    restore_recovery,
    discard_recovery,
    select_asset: u32,
    project_menu_continue,
    project_menu_new,
    project_menu_folder,
    project_menu_zip,
    project_menu_toggle_examples,
    project_menu_select_example: u32,
    project_menu_load_example: u32,
    open_pixel_editor,
    pixel_editor_close,
    pixel_editor_save,
    pixel_editor_save_close,
    pixel_editor_discard_close,
    pixel_editor_cancel_close,
    pixel_editor_undo,
    pixel_editor_redo,
    pixel_editor_set_tool: u8,
    pixel_editor_set_color: u8,
    pixel_editor_zoom: i8,
    pixel_editor_toggle_grid,
    pixel_editor_set_alpha: u8,
    pixel_editor_open_color_picker,
    pixel_editor_color_cancel,
    pixel_editor_color_apply,
    pixel_editor_color_channel: struct { channel: u8, value: u8 },
    pixel_editor_color_channel_text: struct { channel: u8, text: FixedText },
    refresh_assets,
    set_asset_query: FixedText,
    clear_asset_query,
    set_asset_filter: u8,
    place_selected_asset,
    validate_project,
    resolve_validation_issue: u32,
    open_asset_picker: struct { schema_index: u32, field_index: u32, kind: validation.AssetKind },
    close_asset_picker,
    set_asset_picker_query: FixedText,
    pick_asset_from_picker: u32,
    clear_asset_field,
    create_asset_from_picker,
    select_prefab_row: u32,
    revert_prefab_override: u32,
    set_prefab_name: FixedText,
    promote_to_prefab,
    prefab_edit_source,
    prefab_finish_edit,
    prefab_revert_all,
    prefab_apply_all,
    prefab_unpack,
    prefab_break_link,
    prefab_add_child,
    prefab_revert_node,
    prefab_apply_node,
    prefab_remove_node,
    select_data_table: u32,
    set_data_search: FixedText,
    clear_data_search,
    select_data_record: u32,
    set_data_field: struct { field_index: u32, text: FixedText },
    set_data_new_record_id: FixedText,
    add_data_record,
    delete_data_record,
    open_data_picker: struct { schema_index: u32, field_index: u32, schema_name: FixedText },
    close_data_picker,
    set_data_picker_query: FixedText,
    pick_data_record: u32,
    clear_data_picker_field,
    select_animation: u32,
    set_animation_sheet: FixedText,
    toggle_animation_cell_layout,
    set_animation_cell_origin: FixedText,
    set_animation_cell_size: FixedText,
    set_animation_cell_gap: FixedText,
    set_animation_fps: FixedText,
    set_animation_target: FixedText,
    set_animation_texture: FixedText,
    toggle_animation_loop,
    set_animation_new_name: FixedText,
    add_animation_clip,
    delete_animation_clip,
    add_animation_frame,
    delete_animation_frame: u32,
    set_animation_frame_cell: struct { index: u32, text: FixedText },
    set_animation_frame_hold: struct { index: u32, text: FixedText },
    set_input_action_keys: struct { index: u32, text: FixedText },
    set_input_new_name: FixedText,
    set_input_new_keys: FixedText,
    add_input_action,
    delete_input_action: u32,
    select_scenario: u32,
    run_scenario: u32,
    run_all_scenarios,
    align_selection: struct { axis: u8, mode: u8 },
    distribute_selection: u8,
    copy_nodes,
    cut_nodes,
    paste_nodes,
    toggle_lock,
    move_node_up,
    move_node_down,
    outdent_node,
    set_tree_filter: FixedText,
    clear_tree_filter,
    reset_camera,
    add_camera,
    add_camera_2d,
    fit_camera,
    use_camera,
    new_scene,
    new_scene_2d,
    create_script,
    add_node,
    duplicate_node,
    remove_node,
    add_terrain,
    add_sdf,
    add_voxel,
    add_tilemap,
    reload_script,
    open_script_ide,
    generate_typings,
    copy_script_path,
    open_script_editor,
    close_script_editor,
    save_script_editor,
    revert_script_editor,
    code_editor_goto_error,
    connect_folder,
    import_project,
    download_project,
    set_model_param: struct { index: u32, text: FixedText },
    apply_model_params,
    override_model_tint,
    toggle_model_removed,
    clear_model_overrides,
    set_terrain_field: struct { field: u8, text: FixedText },
    set_sdf_field: struct { field: u8, text: FixedText },
    set_voxel_field: struct { field: u8, text: FixedText },
    set_tilemap_field: struct { field: u8, text: FixedText },
    add_tileset,
    add_plain_layer,
    add_dual_layer,
    select_layer: u32,
    move_layer: struct { index: u32, direction: i8 },
    toggle_layer_flag: struct { index: u32, flag: u8 },
    remove_layer: u32,
    select_palette_tile: u32,
    toggle_tile_flag: u8,
    set_auto_tile_set: FixedText,
    add_auto_tile_set: FixedText,
    set_tileset_field: struct { field: u8, text: FixedText },
    set_auto_tile_slot: struct { mask: u8, text: FixedText },
    set_reference_visible: bool,
    set_reference_opacity: FixedText,
    choose_reference,
    clear_reference,
    level_begin_wall,
    level_finish_wall,
    level_cancel_wall,
    set_level_field: struct { field: u8, text: FixedText },
    level_add_box,
    level_add_prism,
    level_delete_element,
    level_add_opening,
    level_remove_opening,
    level_select_element: u32,
};

const TextAction = union(enum) {
    component_field: struct { schema_index: u32, field_index: u32 },
    transform_field: u8,
    node_name,
    node_script,
    model_param: u32,
    terrain_field: u8,
    sdf_field: u8,
    voxel_field: u8,
    tilemap_field: u8,
    level_field: u8,
    tileset_field: u8,
    auto_tile_slot: u8,
    reference_opacity,
    new_auto_set_name,
    new_script_name,
    tree_filter,
    snap_increment: u8,
    palette_query,
    asset_query,
    asset_picker_query,
    prefab_name,
    data_field: u32,
    animation_sheet,
    animation_cell_origin,
    animation_cell_size,
    animation_cell_gap,
    animation_fps,
    animation_target,
    animation_texture,
    animation_new_name,
    animation_frame_cell: u32,
    animation_frame_hold: u32,
    input_action_keys: u32,
    input_new_name,
    input_new_keys,
    data_new_record_id,
    data_search,
    data_picker_query,
    pixel_color_channel: u8,
};

fn makeFixedText(text: []const u8) FixedText {
    var result = FixedText{};
    const length = @min(text.len, result.bytes.len - 1);
    @memcpy(result.bytes[0..length], text[0..length]);
    result.len = @intCast(length);
    return result;
}

fn makeFixedTextFromCopy(bytes: [components.text_capacity]u8, length: usize) FixedText {
    var result = FixedText{};
    const count = @min(length, result.bytes.len - 1);
    @memcpy(result.bytes[0..count], bytes[0..count]);
    result.len = @intCast(count);
    return result;
}

const desktop_tab_panels = [_]Panel{ .tools, .assets, .inspector, .reference, .file, .scripts, .data };
const mobile_tab_panels = [_]Panel{ .scene, .tools, .assets, .inspector, .reference, .file, .scripts, .data };

const topbar_height: f32 = 44;
const status_height: f32 = 24;
const mobile_tabs_height: f32 = 40;
const splitter_width: f32 = 6;
const tab_height: f32 = 30;

pub const Shell = struct {
    allocator: Allocator,
    world: World,
    input: ui.input.InputState,
    keys: std.StringHashMapUnmanaged(Entity) = .empty,
    seen: std.AutoHashMapUnmanaged(u64, void) = .empty,
    button_actions: std.AutoHashMapUnmanaged(u64, Action) = .empty,
    splitter_panels: std.AutoHashMapUnmanaged(u64, SplitPanel) = .empty,
    text_actions: std.AutoHashMapUnmanaged(u64, TextAction) = .empty,
    actions: ArrayList(Action) = .empty,
    needs_resync: bool = false,
    last_view: View = .{},
    last_viewport: layout.Size = .{ .width = 1100, .height = 700 },
    new_script_name: FixedText = makeFixedText("new_script"),
    last_side_panel: ?Panel = null,
    /// Current editor chrome font scale (mirrors `View.font_scale`).
    font_scale: f32 = 1,

    pub fn init(allocator: Allocator) !Shell {
        var world = World.init(allocator);
        errdefer world.deinit();
        try registerComponents(&world);
        return .{
            .allocator = allocator,
            .world = world,
            .input = ui.input.InputState.init(allocator),
        };
    }

    pub fn deinit(self: *Shell) void {
        var iterator = self.keys.iterator();
        while (iterator.next()) |entry| self.allocator.free(entry.key_ptr.*);
        self.keys.deinit(self.allocator);
        self.seen.deinit(self.allocator);
        self.button_actions.deinit(self.allocator);
        self.splitter_panels.deinit(self.allocator);
        self.text_actions.deinit(self.allocator);
        self.actions.deinit(self.allocator);
        self.input.deinit();
        self.world.deinit();
        self.* = undefined;
    }

    fn ensureEntity(self: *Shell, key: []const u8) !Entity {
        if (self.keys.get(key)) |existing| {
            if (self.world.isAlive(existing)) {
                try self.seen.put(self.allocator, existing.toBits(), {});
                return existing;
            }
            if (self.keys.fetchRemove(key)) |removed| self.allocator.free(removed.key);
        }
        const entity = try self.world.spawn();
        const owned_key = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(owned_key);
        try self.keys.put(self.allocator, owned_key, entity);
        try self.seen.put(self.allocator, entity.toBits(), {});
        return entity;
    }

    fn setParentIfNeeded(world: *World, entity: Entity, parent: ?Entity) void {
        if (parent) |p| {
            if (world.parentOf(entity)) |existing| {
                if (existing.eql(p)) return;
            }
            world.setParent(entity, p) catch {};
        } else if (world.parentOf(entity) != null) {
            world.clearParent(entity) catch {};
        }
    }

    fn reorderChildren(world: *World, parent: Entity, desired: []const Entity) void {
        const current = world.childrenOf(parent);
        var same = current.len == desired.len;
        if (same) {
            for (current, desired) |a, b| {
                if (!a.eql(b)) {
                    same = false;
                    break;
                }
            }
        }
        if (same) return;
        // `current` aliases the world's child slice, so clear one child at a time instead of
        // iterating a slice that swap-removal mutates beneath us.
        while (world.childrenOf(parent).len > 0) {
            world.clearParent(world.childrenOf(parent)[0]) catch break;
        }
        for (desired) |child| world.setParent(child, parent) catch {};
    }

    fn container(self: *Shell, key: []const u8, parent: ?Entity, node_layout: layout.Layout, style: ?components.Style) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        try self.world.set(entity, node_layout);
        if (style) |value| {
            try self.world.set(entity, value);
        } else {
            _ = self.world.remove(entity, components.Style) catch false;
        }
        return entity;
    }

    fn text(
        self: *Shell,
        key: []const u8,
        parent: Entity,
        value: []const u8,
        pixel_size: f32,
        color: types.Color,
        node_layout: layout.Layout,
        node_style: ?components.Style,
    ) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        try self.world.set(entity, node_layout);
        if (node_style) |style| {
            try self.world.set(entity, style);
        } else {
            _ = self.world.remove(entity, components.Style) catch false;
        }
        var label = components.Text{
            .pixel_size = pixel_size * self.font_scale,
            .color = color,
            .wrap = false,
            .overflow = .ellipsis,
        };
        label.set(value);
        try self.world.set(entity, label);
        return entity;
    }

    fn button(
        self: *Shell,
        key: []const u8,
        parent: Entity,
        label_text: []const u8,
        action: Action,
        selected: bool,
        disabled: bool,
        kind: components.ButtonKind,
        visible: bool,
    ) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        const horizontal_padding: f32 = if (kind == .tab) 4 else 6;
        try self.world.set(entity, components.Layout{
            .height = .{ .px = 28 },
            .padding = .{
                .left = .{ .px = horizontal_padding },
                .right = .{ .px = horizontal_padding },
                .top = .{ .px = 0 },
                .bottom = .{ .px = 0 },
            },
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
            .visible = visible,
        });
        _ = self.world.remove(entity, components.Style) catch false;
        try self.world.set(entity, components.Button{
            .kind = kind,
            .disabled = disabled,
            .selected = selected,
            .toggle = kind == .tab,
        });
        try self.button_actions.put(self.allocator, entity.toBits(), action);

        var label_key: [96]u8 = undefined;
        const label_key_slice = std.fmt.bufPrint(&label_key, "{s}-label", .{key}) catch return entity;
        _ = try self.text(
            label_key_slice,
            entity,
            label_text,
            12.5,
            ui.theme.default.text,
            .{ .width = .auto, .height = .auto },
            null,
        );
        return entity;
    }

    /// Full screen toggle for the view area. It is only visible while the
    /// game is running (play is active) so it can also exit game mode.
    /// It stays available in game mode because it is not part of the
    /// hidden editor chrome.
    fn fullScreenButton(self: *Shell, parent: Entity, view: View) !Entity {
        const entity = try self.ensureEntity("btn-fullscreen");
        setParentIfNeeded(&self.world, entity, parent);
        try self.world.set(entity, components.Layout{
            .position = .absolute,
            .top = .{ .px = 12 },
            .right = .{ .px = 12 },
            .width = .auto,
            .height = .{ .px = 28 },
            .padding = .{
                .left = .{ .px = 6 },
                .right = .{ .px = 6 },
                .top = .{ .px = 0 },
                .bottom = .{ .px = 0 },
            },
            .flex_direction = .row,
            .align_items = .center,
            .justify_content = .center,
            .gap = 0,
            .visible = view.playing,
        });
        _ = self.world.remove(entity, components.Style) catch false;
        try self.world.set(entity, components.Button{
            .kind = .button,
            .disabled = false,
            .selected = view.fullscreen,
            .toggle = false,
        });
        try self.button_actions.put(self.allocator, entity.toBits(), .toggle_fullscreen);
        const style = components.Style{
            .background = types.Color{ .r = 0, .g = 0, .b = 0, .a = 0.5 },
            .border = types.Color{ .r = 1, .g = 1, .b = 1, .a = 0.45 },
            .border_width = 1,
            .corner_radius = 14,
        };
        try self.world.set(entity, style);
        var label_key: [96]u8 = undefined;
        const label_key_slice = std.fmt.bufPrint(&label_key, "{s}-label", .{"btn-fullscreen"}) catch return entity;
        const label = if (view.fullscreen) "Exit Full Screen" else "Full Screen";
        _ = try self.text(
            label_key_slice,
            entity,
            label,
            12.5,
            ui.theme.default.text,
            .{ .width = .auto, .height = .auto },
            null,
        );
        return entity;
    }

    fn splitter(self: *Shell, key: []const u8, parent: Entity, panel: SplitPanel, visible: bool) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        try self.world.set(entity, components.Layout{
            .width = .{ .px = splitter_width },
            .height = .{ .percent = 100 },
            .flex_shrink = 0,
            .visible = visible,
        });
        _ = self.world.remove(entity, components.Style) catch false;
        try self.world.set(entity, components.Splitter{ .axis = .horizontal });
        try self.splitter_panels.put(self.allocator, entity.toBits(), panel);
        return entity;
    }

    const VirtualList = struct {
        content: Entity,
        first: usize,
        last: usize,
        row_height: f32,
    };

    fn beginVirtualList(
        self: *Shell,
        key: []const u8,
        parent: Entity,
        row_count: usize,
        row_height: f32,
        node_layout: layout.Layout,
        node_style: ?components.Style,
        fallback_height: f32,
    ) !VirtualList {
        const list = try self.container(key, parent, node_layout, node_style);
        try self.world.set(list, components.Scroll{ .horizontal = false, .vertical = true });
        const previous_height = if (self.world.get(list, components.Bounds)) |bounds|
            if (bounds.laid_out and bounds.visible and bounds.rect.height > 0) bounds.rect.height else fallback_height
        else
            fallback_height;
        var content_key_buffer: [96]u8 = undefined;
        const content_key = std.fmt.bufPrint(&content_key_buffer, "{s}-content", .{key}) catch key;
        const total_height = @max(@as(f32, @floatFromInt(row_count)) * row_height, 1);
        const content = try self.container(content_key, list, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = total_height },
        }, null);
        const max_offset = @max(total_height - @max(previous_height, 1), 0);
        const offset = @min(self.input.scrollOffset(list)[1], max_offset);
        var first: usize = if (row_height > 0 and offset > 0) @intFromFloat(@floor(offset / row_height)) else 0;
        if (first > row_count) first = row_count;
        if (row_count > 0 and first >= row_count) first = row_count - 1;
        const visible_count: usize = if (row_height > 0) @as(usize, @intFromFloat(@ceil(@max(previous_height, 1) / row_height))) + 1 else row_count;
        const last = @min(row_count, first + visible_count);
        return .{ .content = content, .first = first, .last = last, .row_height = row_height };
    }

    fn listRow(
        self: *Shell,
        key: []const u8,
        content: Entity,
        index: usize,
        row_height: f32,
        label_text: []const u8,
        action: ?Action,
        selected: bool,
        depth: u8,
        show_handle: bool,
        color: types.Color,
    ) !void {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, content);
        try self.world.set(entity, components.Layout{
            .position = .absolute,
            .left = .{ .px = 0 },
            .top = .{ .px = @as(f32, @floatFromInt(index)) * row_height },
            .width = .{ .percent = 100 },
            .height = .{ .px = @max(row_height - 2, 1) },
            .padding = .{
                .left = .{ .px = 6 + @as(f32, @floatFromInt(depth)) * 12 },
                .right = .{ .px = 4 },
            },
            .align_items = .center,
            .justify_content = .flex_start,
            .flex_shrink = 0,
        });
        _ = self.world.remove(entity, components.Style) catch false;
        const enabled = action != null;
        try self.world.set(entity, components.Button{
            .kind = .button,
            .disabled = !enabled,
            .selected = selected,
            .toggle = false,
        });
        if (action) |value| {
            try self.button_actions.put(self.allocator, entity.toBits(), value);
        }
        var label_key_buffer: [96]u8 = undefined;
        const label_key = std.fmt.bufPrint(&label_key_buffer, "{s}-label", .{key}) catch return;
        const label_entity = try self.ensureEntity(label_key);
        setParentIfNeeded(&self.world, label_entity, entity);
        if (show_handle) {
            try self.world.set(label_entity, components.Layout{
                .width = .auto,
                .height = .auto,
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
                .min_width = .{ .px = 0 },
            });
        } else {
            try self.world.set(label_entity, components.Layout{
                .width = .{ .percent = 100 },
                .height = .auto,
            });
        }
        _ = self.world.remove(label_entity, components.Style) catch false;
        var label = components.Text{
            .pixel_size = 12 * self.font_scale,
            .color = color,
            .wrap = false,
            .overflow = .ellipsis,
        };
        label.set(label_text);
        try self.world.set(label_entity, label);
        if (show_handle) {
            var handle_key_buffer: [96]u8 = undefined;
            const handle_key = std.fmt.bufPrint(&handle_key_buffer, "{s}-handle", .{key}) catch return;
            const handle_entity = try self.ensureEntity(handle_key);
            setParentIfNeeded(&self.world, handle_entity, entity);
            try self.world.set(handle_entity, components.Layout{
                .width = .{ .px = 16 },
                .height = .auto,
            });
            _ = self.world.remove(handle_entity, components.Style) catch false;
            var handle_text = components.Text{
                .pixel_size = 12 * self.font_scale,
                .color = ui.theme.default.muted_text,
                .wrap = false,
                .overflow = .clip,
            };
            handle_text.set("::");
            try self.world.set(handle_entity, handle_text);
        }
    }

    fn textInputField(
        self: *Shell,
        key: []const u8,
        parent: Entity,
        value: []const u8,
        text_action: TextAction,
        node_layout: layout.Layout,
    ) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        var field_layout = node_layout;
        field_layout.padding = .{
            .left = .{ .px = 4 },
            .right = .{ .px = 4 },
            .top = .{ .px = 2 },
            .bottom = .{ .px = 2 },
        };
        try self.world.set(entity, field_layout);
        _ = self.world.remove(entity, components.Style) catch false;
        var input = components.TextInput{};
        input.setValue(value);
        try self.world.set(entity, input);
        try self.text_actions.put(self.allocator, entity.toBits(), text_action);
        return entity;
    }

    fn fieldRow(
        self: *Shell,
        key: []const u8,
        parent: Entity,
        label_text: []const u8,
        value: []const u8,
        text_action: TextAction,
        label_width: f32,
    ) !void {
        const palette = &ui.theme.default;
        var row_key_buffer: [96]u8 = undefined;
        const row_key = std.fmt.bufPrint(&row_key_buffer, "{s}-row", .{key}) catch key;
        const row = try self.container(row_key, parent, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 26 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        var label_key_buffer: [96]u8 = undefined;
        const label_key = std.fmt.bufPrint(&label_key_buffer, "{s}-label", .{key}) catch key;
        _ = try self.text(label_key, row, label_text, 11, palette.muted_text, .{
            .width = .{ .px = label_width },
            .height = .{ .px = 18 },
        }, null);
        _ = try self.textInputField(key, row, value, text_action, .{
            .width = .auto,
            .height = .{ .px = 22 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 50 },
        });
    }

    fn codeSpanColor(kind: CodeSpanKind, palette: *const ui.theme.Theme) types.Color {
        return switch (kind) {
            .plain => palette.text,
            .keyword => types.Color{ .r = 0.80, .g = 0.62, .b = 1.0, .a = 1 },
            .builtin => types.Color{ .r = 0.48, .g = 0.82, .b = 1.0, .a = 1 },
            .comment => types.Color{ .r = 0.56, .g = 0.64, .b = 0.74, .a = 1 },
            .string => types.Color{ .r = 0.96, .g = 0.79, .b = 0.48, .a = 1 },
            .number => types.Color{ .r = 0.96, .g = 0.62, .b = 0.48, .a = 1 },
            .operator => types.Color{ .r = 0.84, .g = 0.90, .b = 0.98, .a = 1 },
        };
    }

    /// Built-in exclusive full-screen Luau code editor. The runtime owns the text buffer,
    /// caret, and Luau diagnostics; this builder renders visible token spans, line numbers,
    /// error highlight, and Save/Revert/Close controls using the shared ECS UI components.
    /// The normal editor shell and scene viewport are not built or rendered while this screen
    /// is open, which keeps scrolling cheap.
    fn buildCodeEditorScreen(self: *Shell, root: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const code = view.code_editor;
        const backdrop = try self.container("code-editor-backdrop", root, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_height = .{ .px = 80 },
            .flex_direction = .column,
            .align_items = .center,
            .padding = .{
                .left = .{ .px = 8 },
                .right = .{ .px = 8 },
                .top = .{ .px = 8 },
                .bottom = .{ .px = 8 },
            },
            .overflow = .hidden,
        }, .{
            .background = types.Color{ .r = 0.02, .g = 0.03, .b = 0.05, .a = 1 },
            .border_width = 0,
            .corner_radius = 0,
        });
        const panel = try self.container("code-editor-panel", backdrop, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_height = .{ .px = 80 },
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = 10 },
                .right = .{ .px = 10 },
                .top = .{ .px = 8 },
                .bottom = .{ .px = 8 },
            },
            .gap = 5,
            .overflow = .hidden,
        }, stylePanel(palette));
        const header = try self.container("code-editor-header", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 28 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 5,
            .flex_shrink = 0,
        }, null);
        var title_buffer: [192]u8 = undefined;
        const title = std.fmt.bufPrint(&title_buffer, "CODE  {s}{s}", .{
            if (code.script_name.len > 0) code.script_name else "(no script)",
            if (code.dirty) " *" else "",
        }) catch "CODE";
        _ = try self.text("code-editor-title", header, title, 13, palette.text, .{
            .width = .auto,
            .height = .{ .px = 20 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.button("btn-code-save", header, "Save", .save_script_editor, false, false, .button, true);
        _ = try self.button("btn-code-revert", header, "Revert", .revert_script_editor, false, !code.dirty, .button, true);
        _ = try self.button("btn-code-close", header, "Close", .close_script_editor, false, false, .button, true);
        var meta_buffer: [320]u8 = undefined;
        const meta = std.fmt.bufPrint(&meta_buffer, "{s}   {s}", .{ code.script_path, code.status }) catch code.script_path;
        _ = try self.text("code-editor-meta", panel, meta, 11, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);

        const area = try self.container("code-editor-area", panel, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_height = .{ .px = 80 },
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = 0 },
                .right = .{ .px = 0 },
                .top = .{ .px = 4 },
                .bottom = .{ .px = 4 },
            },
            .overflow = .hidden,
            .flex_shrink = 1,
        }, .{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        });
        for (code.lines, 0..) |line_view, row_index| {
            const absolute_line = code.first_line + row_index;
            var row_key_buffer: [40]u8 = undefined;
            const row_key = std.fmt.bufPrint(&row_key_buffer, "code-line-{d}", .{row_index}) catch continue;
            const is_error = code.error_line > 0 and absolute_line + 1 == code.error_line;
            const row_style: ?components.Style = if (is_error) .{
                .background = types.Color{ .r = 0.78, .g = 0.16, .b = 0.16, .a = 0.25 },
                .border_width = 0,
                .corner_radius = 0,
            } else null;
            const row_top = 4.0 + (@as(f32, @floatFromInt(row_index)) - code.scroll_fraction) * code.line_height;
            const row = try self.container(row_key, area, .{
                .position = .absolute,
                .left = .{ .px = 0 },
                .top = .{ .px = row_top },
                .width = .{ .percent = 100 },
                .height = .{ .px = code.line_height },
                .flex_direction = .row,
                .align_items = .center,
                .overflow = .hidden,
                .flex_shrink = 0,
            }, row_style);
            const past_eof = absolute_line >= code.total_lines;
            var number_key_buffer: [56]u8 = undefined;
            const number_key = std.fmt.bufPrint(&number_key_buffer, "{s}-num", .{row_key}) catch continue;
            var number_buffer: [24]u8 = undefined;
            const number_text = if (past_eof) "~" else std.fmt.bufPrint(&number_buffer, "{d}", .{absolute_line + 1}) catch "";
            const number_entity = try self.text(
                number_key,
                row,
                number_text,
                11.5,
                if (is_error) types.Color{ .r = 1.0, .g = 0.55, .b = 0.55, .a = 1 } else if (past_eof) types.Color{ .r = 0.42, .g = 0.50, .b = 0.60, .a = 0.8 } else palette.muted_text,
                .{
                    .width = .{ .px = code.gutter_width },
                    .height = .auto,
                    .padding = .{ .right = .{ .px = 8 } },
                    .flex_shrink = 0,
                },
                null,
            );
            if (self.world.getMut(number_entity, components.Text) catch null) |label| label.alignment = .right;
            var code_key_buffer: [56]u8 = undefined;
            const code_key = std.fmt.bufPrint(&code_key_buffer, "{s}-code", .{row_key}) catch continue;
            const code_row = try self.container(code_key, row, .{
                .height = .{ .px = code.line_height },
                .flex_direction = .row,
                .align_items = .center,
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
                .overflow = .hidden,
                .flex_shrink = 1,
            }, null);
            for (line_view.spans, 0..) |span, span_index| {
                if (span.text.len == 0) continue;
                var span_key_buffer: [72]u8 = undefined;
                const span_key = std.fmt.bufPrint(&span_key_buffer, "{s}-s{d}", .{ code_key, span_index }) catch continue;
                const span_entity = try self.text(span_key, code_row, span.text, 13, codeSpanColor(span.kind, palette), .{
                    .width = .auto,
                    .height = .auto,
                    .flex_shrink = 0,
                }, null);
                if (self.world.getMut(span_entity, components.Text) catch null) |label| {
                    label.wrap = false;
                    label.overflow = .clip;
                }
            }
            for (line_view.marks, 0..) |mark, mark_index| {
                const segment_count: usize = @intFromFloat(@ceil(@max(mark.width, 4.0) / 4.0));
                const capped = @min(segment_count, 80);
                for (0..capped) |segment_index| {
                    var mark_key_buffer: [80]u8 = undefined;
                    const mark_key = std.fmt.bufPrint(&mark_key_buffer, "{s}-m{d}-{d}", .{ code_key, mark_index, segment_index }) catch continue;
                    const segment_x = mark.start_x + @as(f32, @floatFromInt(segment_index)) * 4.0;
                    const wave: f32 = if (segment_index % 2 == 1) 1.0 else 0.0;
                    _ = try self.container(mark_key, code_row, .{
                        .position = .absolute,
                        .left = .{ .px = segment_x },
                        .top = .{ .px = code.line_height - 4.0 + wave },
                        .width = .{ .px = @min(4.0, @max(mark.start_x + mark.width - segment_x, 1.0)) },
                        .height = .{ .px = 2.0 },
                    }, .{
                        .background = types.Color{ .r = 0.96, .g = 0.25, .b = 0.25, .a = 1 },
                        .border_width = 0,
                        .corner_radius = 1,
                    });
                }
            }
        }
        if (code.caret_line >= code.first_line and code.caret_line < code.first_line + code.lines.len) {
            const relative_row: f32 = @as(f32, @floatFromInt(code.caret_line - code.first_line)) - code.scroll_fraction;
            _ = try self.container("code-editor-caret", area, .{
                .position = .absolute,
                .left = .{ .px = code.gutter_width + code.caret_x },
                .top = .{ .px = 4 + relative_row * code.line_height + 2 },
                .width = .{ .px = 2 },
                .height = .{ .px = @max(code.line_height - 4, 4) },
            }, .{
                .background = palette.caret,
                .border_width = 0,
                .corner_radius = 1,
            });
        }
        if (code.completion_open and code.completion_items.len > 0) {
            const popup = try self.container("code-completion-popup", area, .{
                .position = .absolute,
                .left = .{ .px = code.completion_x },
                .top = .{ .px = code.completion_y },
                .width = .{ .px = 320 },
                .flex_direction = .column,
                .gap = 1,
                .padding = .{
                    .left = .{ .px = 4 },
                    .right = .{ .px = 4 },
                    .top = .{ .px = 4 },
                    .bottom = .{ .px = 4 },
                },
                .overflow = .hidden,
            }, .{
                .background = types.Color{ .r = 0.075, .g = 0.095, .b = 0.135, .a = 0.98 },
                .border = palette.input_border,
                .border_width = 1,
                .corner_radius = palette.radius_small,
            });
            for (code.completion_items, 0..) |item, row_index| {
                var row_key_buffer: [40]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "code-completion-{d}", .{row_index}) catch continue;
                const absolute_index = code.completion_window_start + row_index;
                const selected = absolute_index == code.completion_selected;
                const row = try self.container(row_key, popup, .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 18 },
                    .flex_direction = .row,
                    .align_items = .center,
                    .gap = 6,
                    .padding = .{
                        .left = .{ .px = 4 },
                        .right = .{ .px = 4 },
                    },
                    .overflow = .hidden,
                    .flex_shrink = 0,
                }, if (selected) .{
                    .background = types.Color{ .r = 0.18, .g = 0.26, .b = 0.40, .a = 0.95 },
                    .border_width = 0,
                    .corner_radius = 2,
                } else null);
                var child_key_buffer: [80]u8 = undefined;
                _ = try self.text(
                    std.fmt.bufPrint(&child_key_buffer, "{s}-label", .{row_key}) catch continue,
                    row,
                    item.label,
                    11.5,
                    if (selected) types.Color{ .r = 0.96, .g = 0.98, .b = 1.0, .a = 1 } else palette.text,
                    .{ .width = .auto, .height = .auto, .flex_shrink = 0 },
                    null,
                );
                if (item.detail.len > 0) {
                    const detail_entity = try self.text(
                        std.fmt.bufPrint(&child_key_buffer, "{s}-detail", .{row_key}) catch continue,
                        row,
                        item.detail,
                        10.5,
                        palette.muted_text,
                        .{ .width = .auto, .height = .auto, .flex_grow = 1, .flex_basis = .{ .px = 0 }, .flex_shrink = 1 },
                        null,
                    );
                    if (self.world.getMut(detail_entity, components.Text) catch null) |label| {
                        label.wrap = false;
                        label.overflow = .ellipsis;
                    }
                }
            }
        }

        const diagnostic_border = if (code.has_error)
            types.Color{ .r = 0.85, .g = 0.35, .b = 0.35, .a = 0.78 }
        else
            types.Color{ .r = 0.35, .g = 0.68, .b = 0.48, .a = 0.6 };
        const diagnostic_background = if (code.has_error)
            types.Color{ .r = 0.22, .g = 0.08, .b = 0.08, .a = 0.55 }
        else
            types.Color{ .r = 0.05, .g = 0.10, .b = 0.08, .a = 0.5 };
        const diagnostics = try self.container("code-editor-diagnostics", panel, .{
            .width = .{ .percent = 100 },
            .min_height = .{ .px = 38 },
            .height = .auto,
            .flex_direction = .column,
            .gap = 2,
            .padding = .{
                .left = .{ .px = 8 },
                .right = .{ .px = 8 },
                .top = .{ .px = 6 },
                .bottom = .{ .px = 6 },
            },
            .flex_shrink = 0,
        }, .{
            .background = diagnostic_background,
            .border = diagnostic_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        });
        if (code.has_error) {
            const diagnostic_header = try self.container("code-editor-diagnostics-header", diagnostics, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .gap = 6,
                .flex_shrink = 0,
            }, null);
            _ = try self.text("code-editor-diagnostics-title", diagnostic_header, "LUAU COMPILER ERROR", 11.5, types.Color{ .r = 1.0, .g = 0.62, .b = 0.62, .a = 1 }, .{
                .width = .auto,
                .height = .auto,
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
            }, null);
            if (code.error_line > 0) {
                var jump_buffer: [48]u8 = undefined;
                const jump = std.fmt.bufPrint(&jump_buffer, "Go to Line {d}", .{code.error_line}) catch "Go to Error";
                _ = try self.button("btn-code-goto-error", diagnostic_header, jump, .code_editor_goto_error, false, false, .button, true);
            }
            for (code.diagnostic_lines, 0..) |line, line_index| {
                var diagnostic_key_buffer: [48]u8 = undefined;
                const diagnostic_key = std.fmt.bufPrint(&diagnostic_key_buffer, "code-diagnostic-{d}", .{line_index}) catch continue;
                const diagnostic_entity = try self.text(diagnostic_key, diagnostics, line, 11.5, types.Color{ .r = 1.0, .g = 0.78, .b = 0.78, .a = 1 }, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
                if (self.world.getMut(diagnostic_entity, components.Text) catch null) |label| {
                    label.wrap = true;
                    label.overflow = .clip;
                }
            }
        } else {
            _ = try self.text("code-diagnostic-ok", diagnostics, "LUAU SYNTAX: OK", 11.5, types.Color{ .r = 0.62, .g = 0.92, .b = 0.70, .a = 1 }, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        reorderChildren(&self.world, root, &.{backdrop});
    }

    /// Exclusive full-screen project picker shown before the editor opens. The runtime
    /// owns menu state and dispatches host requests; this builder renders the fixed menu
    /// entries plus the bundled example project list.
    fn buildProjectMenuScreen(self: *Shell, root: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const menu = view.project_menu;
        const backdrop = try self.container("project-menu", root, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_height = .{ .px = 80 },
            .flex_direction = .column,
            .align_items = .center,
            .justify_content = .center,
            .padding = .{
                .left = .{ .px = 16 },
                .right = .{ .px = 16 },
                .top = .{ .px = 16 },
                .bottom = .{ .px = 16 },
            },
            .overflow = .hidden,
        }, .{
            .background = types.Color{ .r = 0.02, .g = 0.03, .b = 0.05, .a = 1 },
            .border_width = 0,
            .corner_radius = 0,
        });
        const panel = try self.container("project-menu-panel", backdrop, .{
            .width = .{ .percent = 100 },
            .max_width = .{ .px = 560 },
            .height = .auto,
            .flex_direction = .column,
            .align_items = .center,
            .padding = .{
                .left = .{ .px = 18 },
                .right = .{ .px = 18 },
                .top = .{ .px = 18 },
                .bottom = .{ .px = 18 },
            },
            .gap = 8,
        }, stylePanel(palette));
        _ = try self.text("project-menu-title", panel, "LOOMIS EDITOR", 22, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        _ = try self.text("project-menu-subtitle", panel, "Choose a project to begin", 12.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);

        var continue_buffer: [160]u8 = undefined;
        const continue_label = if (menu.continue_available and menu.continue_name.len > 0)
            std.fmt.bufPrint(&continue_buffer, "Continue Project: {s}", .{menu.continue_name}) catch "Continue Project"
        else
            "Continue Project";
        const continue_button = try self.button(
            "btn-project-continue",
            panel,
            continue_label,
            .project_menu_continue,
            false,
            menu.busy or !menu.continue_available,
            .button,
            true,
        );
        _ = try self.button("btn-project-new", panel, "New Project", .project_menu_new, false, menu.busy, .button, true);
        _ = try self.button("btn-project-folder", panel, "Load Project from Folder", .project_menu_folder, false, menu.busy, .button, true);
        _ = try self.button("btn-project-zip", panel, "Load Project from Zip", .project_menu_zip, false, menu.busy, .button, true);
        _ = try self.button(
            "btn-project-examples",
            panel,
            if (menu.examples_open) "Example Projects (hide)" else "Load Example Project",
            .project_menu_toggle_examples,
            menu.examples_open,
            menu.busy,
            .button,
            true,
        );
        if (menu.busy) {
            _ = try self.text("project-menu-busy", panel, "Working...", 12, types.Color{ .r = 0.94, .g = 0.72, .b = 0.38, .a = 1 }, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        if (menu.examples_open) {
            const list = try self.container("project-example-list", panel, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .column,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            for (menu.examples, 0..) |example, row_index| {
                var row_key_buffer: [48]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "project-example-row-{d}", .{example.index}) catch continue;
                var label_buffer: [192]u8 = undefined;
                const label = std.fmt.bufPrint(&label_buffer, "{s}  -  {s}", .{ example.name, example.detail }) catch example.name;
                const row = try self.button(
                    row_key,
                    list,
                    label,
                    .{ .project_menu_select_example = example.index },
                    example.selected or row_index == menu.selected_example,
                    menu.busy,
                    .button,
                    true,
                );
                if (self.world.getMut(row, components.Layout) catch null) |row_layout| {
                    row_layout.width = .{ .percent = 100 };
                    row_layout.height = .{ .px = 28 };
                }
            }
            const load = try self.button(
                "btn-project-load-example",
                panel,
                "Load Selected Example",
                .{ .project_menu_load_example = menu.selected_example },
                false,
                menu.busy or menu.examples.len == 0,
                .button,
                true,
            );
            if (self.world.getMut(load, components.Layout) catch null) |load_layout| {
                load_layout.width = .{ .percent = 100 };
                load_layout.height = .{ .px = 32 };
            }
        }
        if (self.world.getMut(continue_button, components.Layout) catch null) |node_layout| {
            node_layout.width = .{ .percent = 100 };
            node_layout.height = .{ .px = 32 };
        }
        for ([_][]const u8{ "btn-project-new", "btn-project-folder", "btn-project-zip", "btn-project-examples" }) |key| {
            if (self.keys.get(key)) |entity| {
                if (self.world.getMut(entity, components.Layout) catch null) |node_layout| {
                    node_layout.width = .{ .percent = 100 };
                    node_layout.height = .{ .px = 32 };
                }
            }
        }
        const status_text = if (menu.status.len > 0) menu.status else "Select a project option to continue.";
        const status_entity = try self.text("project-menu-status", panel, status_text, 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .margin = .{ .top = .{ .px = 4 } },
        }, null);
        if (self.world.getMut(status_entity, components.Text) catch null) |label| {
            label.wrap = true;
            label.overflow = .clip;
        }
        reorderChildren(&self.world, root, &.{backdrop});
    }

    fn stylePanel(palette: *const ui.theme.Theme) components.Style {
        return .{
            .background = palette.surface,
            .border = palette.border,
            .border_width = 1,
            .corner_radius = 0,
        };
    }

    fn panelTitle(panel: Panel) []const u8 {
        return switch (panel) {
            .scene => "SCENE",
            .tools => "TOOLS",
            .inspector => "INSPECTOR",
            .reference => "REFERENCE",
            .file => "FILE",
            .scripts => "SCRIPTS",
            .assets => "ASSETS",
            .data => "DATA / TEST",
        };
    }

    fn panelTabLabel(panel: Panel) []const u8 {
        return switch (panel) {
            .scene => "Scene",
            .tools => "Tools",
            .inspector => "Inspect",
            .reference => "Ref",
            .file => "File",
            .scripts => "Script",
            .assets => "Assets",
            .data => "Data",
        };
    }

    fn buildTopbar(self: *Shell, root: Entity, view: View) !void {
        const palette = &ui.theme.default;
        var bar_style = stylePanel(palette);
        bar_style.border_width = 1;
        const bar = try self.container("topbar", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = topbar_height },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{
                .left = .{ .px = 10 },
                .right = .{ .px = 10 },
                .top = .{ .px = 4 },
                .bottom = .{ .px = 4 },
            },
            .gap = 6,
            .flex_shrink = 0,
            .visible = !view.fullscreen,
        }, bar_style);

        _ = try self.button("btn-menu", bar, if (view.drawer_open) "Close" else "Menu", .toggle_drawer, view.drawer_open, false, .button, view.mobile);

        var title_buffer: [224]u8 = undefined;
        const title = if (view.scene_path.len > 0)
            std.fmt.bufPrint(&title_buffer, "{s} - {s}{s}", .{ view.project_name, view.scene_path, if (view.dirty) " *" else "" }) catch view.project_name
        else
            view.project_name;
        _ = try self.text("topbar-title", bar, if (title.len > 0) title else "Loomis Editor", 14, palette.text, .{
            .width = .auto,
            .height = .{ .px = 20 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 60 },
        }, null);

        _ = try self.button("btn-command-palette", bar, "Cmd", .toggle_command_palette, view.command_palette_open, false, .button, true);
        if (view.recovery_available) {
            _ = try self.button("btn-recovery-quick", bar, "Recover", .restore_recovery, view.recovery_differs, false, .button, true);
        }
        _ = try self.button("btn-dock-side", bar, if (view.side_dock == .right) "Dock Left" else "Dock Right", .dock_side, view.side_dock == .left, false, .button, !view.mobile);
        _ = try self.button("btn-undo", bar, "Undo", .undo, false, !view.can_undo, .button, !view.mobile);
        _ = try self.button("btn-redo", bar, "Redo", .redo, false, !view.can_redo, .button, !view.mobile);
        _ = try self.button("btn-play", bar, if (view.playing) "Stop" else "Play", .toggle_play, view.playing, false, .button, true);
        _ = try self.button("btn-play-pause", bar, if (view.paused) "Resume" else "Pause", .toggle_pause, view.paused, !view.playing, .button, true);
        _ = try self.button("btn-play-step", bar, "Step", .step_play, false, !view.playing, .button, !view.mobile);
        _ = try self.button("btn-play-slow", bar, "Slow", .cycle_speed, view.play_speed != 1.0, !view.playing, .button, !view.mobile);
        _ = try self.button("btn-play-restart", bar, "Restart", .restart_play, false, !view.playing, .button, !view.mobile);
    }

    fn buildSidePanel(self: *Shell, body: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const mobile = view.mobile;
        const effective_panel: Panel = if (mobile)
            view.mobile_panel
        else if (view.active_panel == .scene)
            .inspector
        else
            view.active_panel;
        var panel_visible: bool = if (mobile) view.drawer_open else true;
        if (view.fullscreen) panel_visible = false;
        const panel_layout: layout.Layout = if (mobile)
            .{
                .position = .absolute,
                .left = .{ .px = 0 },
                .top = .{ .px = 0 },
                .width = .{ .percent = 100 },
                .height = .{ .percent = 100 },
                .flex_direction = .column,
                .padding = .{
                    .left = .{ .px = 8 },
                    .right = .{ .px = 8 },
                    .top = .{ .px = 8 },
                    .bottom = .{ .px = 8 },
                },
                .gap = 6,
                .visible = panel_visible,
            }
        else
            .{
                .width = .{ .px = view.right_panel_width },
                .height = .{ .percent = 100 },
                .flex_direction = .column,
                .padding = .{
                    .left = .{ .px = 8 },
                    .right = .{ .px = 8 },
                    .top = .{ .px = 8 },
                    .bottom = .{ .px = 8 },
                },
                .gap = 6,
                .flex_shrink = 0,
                .visible = panel_visible,
            };
        const panel = try self.container("side-panel", body, panel_layout, stylePanel(palette));

        const header = try self.container("side-header", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 24 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 6,
            .visible = !mobile,
        }, null);
        _ = try self.text("side-heading", header, panelTitle(effective_panel), 14, palette.text, .{
            .width = .auto,
            .flex_grow = 1,
        }, null);
        _ = try self.button("btn-drawer-close", header, "Close", .toggle_drawer, false, false, .button, false);

        const tabs = try self.container("panel-tabs", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = tab_height },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 3,
            .overflow = .hidden,
            .visible = !mobile,
        }, null);
        for (desktop_tab_panels) |tab_panel| {
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "tab-{s}", .{@tagName(tab_panel)}) catch continue;
            _ = try self.button(key, tabs, panelTabLabel(tab_panel), .{ .select_panel = tab_panel }, view.active_panel == tab_panel, false, .tab, !mobile);
        }

        const scroll = try self.container("side-panel-scroll", panel, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .column,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_height = .{ .px = 40 },
            .overflow = .hidden,
        }, null);
        try self.world.set(scroll, components.Scroll{ .horizontal = false, .vertical = true });
        const content = try self.container("side-panel-content", scroll, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .column,
            .flex_shrink = 0,
            .gap = 6,
        }, null);
        switch (effective_panel) {
            .scene => try self.buildSceneContent(content, view),
            .tools => try self.buildToolsPane(content, view),
            .inspector => try self.buildInspectorPane(content, view),
            .reference => try self.buildReferencePane(content, view),
            .file => try self.buildFilePane(content, view),
            .scripts => try self.buildScriptsPane(content, view),
            .assets => try self.buildAssetsPane(content, view),
            .data => try self.buildDataPane(content, view),
        }
    }

    fn buildToolsPane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const tile = view.tile_authoring;
        var info_buffer: [192]u8 = undefined;
        const info = std.fmt.bufPrint(&info_buffer, "Tool: {s}   Gizmo: {s}", .{
            @tagName(view.tool),
            @tagName(view.gizmo),
        }) catch "";
        _ = try self.text("pane-tools-info", parent, info, 12, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);

        _ = try self.text("tools-tool-heading", parent, "TOOL", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const tool_defs = [_]struct { id: []const u8, label: []const u8, tool: Tool }{
            .{ .id = "tool-select", .label = "Select", .tool = .select },
            .{ .id = "tool-walls", .label = "Walls", .tool = .walls },
            .{ .id = "tool-prop", .label = "Prop", .tool = .prop },
            .{ .id = "tool-image", .label = "Image", .tool = .image },
            .{ .id = "tool-brush", .label = "Brush", .tool = .brush },
            .{ .id = "tool-eraser", .label = "Eraser", .tool = .eraser },
            .{ .id = "tool-rectangle", .label = "Rectangle", .tool = .rectangle },
            .{ .id = "tool-fill", .label = "Fill", .tool = .flood_fill },
            .{ .id = "tool-eyedropper", .label = "Eyedropper", .tool = .eyedropper },
        };
        const tools_row_a = try self.container("tools-tool-row-a", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        for (tool_defs[0..5]) |tool_def| {
            _ = try self.button(tool_def.id, tools_row_a, tool_def.label, .{ .set_tool = tool_def.tool }, view.tool == tool_def.tool, false, .button, true);
        }
        const tools_row_b = try self.container("tools-tool-row-b", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        for (tool_defs[5..]) |tool_def| {
            _ = try self.button(tool_def.id, tools_row_b, tool_def.label, .{ .set_tool = tool_def.tool }, view.tool == tool_def.tool, false, .button, true);
        }

        _ = try self.text("tools-gizmo-heading", parent, "GIZMO", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const gizmo_row = try self.container("tools-gizmo-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("gizmo-move-btn", gizmo_row, "Move", .{ .set_gizmo = .move }, view.gizmo == .move, false, .button, true);
        _ = try self.button("gizmo-rotate-btn", gizmo_row, "Rotate", .{ .set_gizmo = .rotate }, view.gizmo == .rotate, false, .button, true);
        _ = try self.button("gizmo-scale-btn", gizmo_row, "Scale", .{ .set_gizmo = .scale }, view.gizmo == .scale, false, .button, true);
        _ = try self.button("gizmo-off-btn", gizmo_row, "None", .{ .set_gizmo = .none }, view.gizmo == .none, false, .button, true);
        _ = try self.button("btn-pivot-center", gizmo_row, if (view.pivot_center) "Pivot Ctr" else "Pivot Pri", .toggle_pivot_center, view.pivot_center, false, .button, true);

        _ = try self.text("tools-font-heading", parent, "FONT", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        var font_buffer: [32]u8 = undefined;
        const font_info = std.fmt.bufPrint(&font_buffer, "Scale: {d}", .{view.font_scale}) catch "Scale: 1";
        _ = try self.text("tools-font-scale", parent, font_info, 11.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const font_row = try self.container("tools-font-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        const min_font_scale: f32 = 0.5;
        const max_font_scale: f32 = 2.0;
        const step: f32 = 0.1;
        const font_down = if (view.font_scale > min_font_scale) @max(min_font_scale, view.font_scale - step) else min_font_scale;
        _ = try self.button("font-scale-down", font_row, "Font -", .{ .set_font_scale = font_down }, false, false, .button, true);
        const font_up = if (view.font_scale < max_font_scale) @min(max_font_scale, view.font_scale + step) else max_font_scale;
        _ = try self.button("font-scale-up", font_row, "Font +", .{ .set_font_scale = font_up }, false, false, .button, true);
        _ = try self.button("font-scale-reset", font_row, "Reset", .{ .set_font_scale = 1.0 }, false, false, .button, true);
        _ = try self.button("font-scale-half", font_row, "0.5x", .{ .set_font_scale = min_font_scale }, false, false, .button, true);
        _ = try self.button("font-scale-double", font_row, "2x", .{ .set_font_scale = max_font_scale }, false, false, .button, true);

        _ = try self.text("tools-camera-heading", parent, "CAMERA", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const camera_row = try self.container("tools-camera-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-reset-view", camera_row, "Reset View", .reset_camera, false, false, .button, true);
        _ = try self.button("btn-add-camera", camera_row, "+ Camera", .add_camera, false, false, .button, true);
        _ = try self.button("btn-add-camera-2d", camera_row, "+ Camera 2D", .add_camera_2d, false, false, .button, true);
        const camera_row_b = try self.container("tools-camera-row-b", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-fit-camera", camera_row_b, "Fit", .fit_camera, false, false, .button, true);
        _ = try self.button("btn-use-camera", camera_row_b, "Use Selected", .use_camera, false, false, .button, true);
        _ = try self.button("btn-reset-layout", camera_row_b, "Reset Panels", .reset_panels, false, false, .button, true);

        _ = try self.text("tools-profiler-heading", parent, "PROFILER", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        _ = try self.text("profiler-stats", parent, if (view.profiler.len > 0) view.profiler else "Profiler idle", 11, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);

        try self.buildLevelAuthoringSection(parent, view);

        _ = try self.text("tile-heading", parent, "TILE AUTHORING", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        _ = try self.text("tile-details", parent, if (tile.details.len > 0) tile.details else "No tilemap asset", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const tile_actions = try self.container("tile-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("tile-add-tileset", tile_actions, "Create Tileset", .add_tileset, false, false, .button, true);
        _ = try self.button("tile-add-plain", tile_actions, "+ Plain Layer", .add_plain_layer, false, false, .button, true);
        _ = try self.button("tile-add-auto", tile_actions, "+ Dual Grid", .add_dual_layer, false, false, .button, true);

        if (tile.tileset_name.len == 0) {
            _ = try self.text("tile-no-tileset", parent, "No tileset selected. Create one from a project texture or select a 2D workspace.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            try self.buildSnapAndDiscovery(parent, view);
            return;
        }
        var tileset_buffer: [160]u8 = undefined;
        const tileset_info = std.fmt.bufPrint(&tileset_buffer, "Tileset: {s} ({d} tiles)", .{ tile.tileset_name, tile.tile_count }) catch tile.tileset_name;
        _ = try self.text("tile-tileset-info", parent, tileset_info, 11.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        // Collision metadata for the currently selected palette tile (engine tile_flags).
        _ = try self.text("tile-flags-label", parent, "Selected tile collision flags", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const flag_row = try self.container("tile-flags-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        {
            const flag_defs = [_]struct { key: []const u8, label: []const u8, mask: u8 }{
                .{ .key = "tile-flag-solid", .label = "Solid", .mask = 1 },
                .{ .key = "tile-flag-water", .label = "Water", .mask = 2 },
                .{ .key = "tile-flag-hazard", .label = "Hazard", .mask = 4 },
                .{ .key = "tile-flag-one-way", .label = "One-Way", .mask = 8 },
            };
            for (flag_defs) |flag_def| {
                _ = try self.button(flag_def.key, flag_row, flag_def.label, .{ .toggle_tile_flag = flag_def.mask }, (tile.palette_flags & flag_def.mask) != 0, false, .button, true);
            }
        }
        var value_buffer: [32]u8 = undefined;
        const slice_fields = [_]struct { label: []const u8, value: u32 }{
            .{ .label = "Tile W", .value = tile.tile_width },
            .{ .label = "Tile H", .value = tile.tile_height },
            .{ .label = "Margin", .value = tile.margin },
            .{ .label = "Spacing", .value = tile.spacing },
        };
        for (slice_fields, 0..) |field, field_index| {
            const value_text = std.fmt.bufPrint(&value_buffer, "{d}", .{field.value}) catch "0";
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "tile-slice-{d}", .{field_index}) catch continue;
            try self.fieldRow(key, parent, field.label, value_text, .{ .tileset_field = @intCast(field_index) }, 82);
        }

        if (tile.tile_preview_ids.len > 0) {
            _ = try self.text("tile-palette-heading", parent, "ATLAS PALETTE", 12, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            const columns: usize = 6;
            const palette_count = @min(tile.tile_preview_ids.len, 64);
            var row_index: usize = 0;
            while (row_index * columns < palette_count) : (row_index += 1) {
                var row_key_buffer: [48]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "palette-row-{d}", .{row_index}) catch continue;
                const row = try self.container(row_key, parent, .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 36 },
                    .flex_direction = .row,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                var column: usize = 0;
                while (column < columns) : (column += 1) {
                    const palette_index = row_index * columns + column;
                    if (palette_index >= palette_count) break;
                    const tile_id: u32 = @intCast(palette_index + 1);
                    var key_buffer: [48]u8 = undefined;
                    const key = std.fmt.bufPrint(&key_buffer, "palette-tile-{d}", .{tile_id}) catch continue;
                    const entity = try self.ensureEntity(key);
                    setParentIfNeeded(&self.world, entity, row);
                    try self.world.set(entity, components.Layout{
                        .width = .{ .px = 34 },
                        .height = .{ .px = 34 },
                        .padding = .{
                            .left = .{ .px = 3 },
                            .right = .{ .px = 3 },
                            .top = .{ .px = 3 },
                            .bottom = .{ .px = 3 },
                        },
                        .flex_shrink = 0,
                    });
                    try self.world.set(entity, components.Button{
                        .kind = .button,
                        .disabled = false,
                        .selected = tile.palette_tile == tile_id,
                        .toggle = true,
                    });
                    try self.world.set(entity, components.Image{
                        .texture = tile.tile_preview_ids[palette_index],
                        .fit = .contain,
                    });
                    try self.button_actions.put(self.allocator, entity.toBits(), .{ .select_palette_tile = tile_id });
                }
            }
        }

        _ = try self.text("tile-auto-heading", parent, "AUTO-TILE SETS", 12, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (tile.auto_set_names.len == 0) {
            _ = try self.text("tile-no-auto-sets", parent, "No auto-tile sets yet (add a Dual Grid layer)", 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        } else {
            for (tile.auto_set_names, 0..) |name, set_index| {
                var key_buffer: [48]u8 = undefined;
                const key = std.fmt.bufPrint(&key_buffer, "auto-set-btn-{d}", .{set_index}) catch continue;
                const entity = try self.ensureEntity(key);
                setParentIfNeeded(&self.world, entity, parent);
                try self.world.set(entity, components.Layout{
                    .height = .{ .px = 28 },
                    .padding = .{
                        .left = .{ .px = 4 },
                        .right = .{ .px = 6 },
                    },
                    .flex_direction = .row,
                    .align_items = .center,
                    .justify_content = .flex_start,
                    .gap = 4,
                    .flex_shrink = 0,
                });
                _ = self.world.remove(entity, components.Style) catch false;
                try self.world.set(entity, components.Button{
                    .kind = .button,
                    .disabled = false,
                    .selected = std.mem.eql(u8, tile.active_auto_set, name),
                    .toggle = true,
                });
                try self.button_actions.put(self.allocator, entity.toBits(), .{ .set_auto_tile_set = makeFixedText(name) });

                var preview_key_buffer: [48]u8 = undefined;
                const preview_key = std.fmt.bufPrint(&preview_key_buffer, "auto-set-preview-{d}", .{set_index}) catch continue;
                const preview_entity = try self.ensureEntity(preview_key);
                setParentIfNeeded(&self.world, preview_entity, entity);
                try self.world.set(preview_entity, components.Layout{
                    .width = .{ .px = 20 },
                    .height = .{ .px = 20 },
                    .flex_shrink = 0,
                });
                try self.world.set(preview_entity, components.Image{
                    .texture = if (set_index < tile.auto_set_preview_ids.len) tile.auto_set_preview_ids[set_index] else 0,
                    .fit = .contain,
                });

                var label_key_buffer: [48]u8 = undefined;
                const label_key = std.fmt.bufPrint(&label_key_buffer, "{s}-label", .{key}) catch continue;
                _ = try self.text(label_key, entity, name, 12.5, palette.text, .{
                    .width = .auto,
                    .height = .auto,
                }, null);
            }
        }
        try self.fieldRow("tile-new-auto-set", parent, "New auto set", "Auto", .new_auto_set_name, 90);

        if (tile.active_auto_set.len > 0) {
            _ = try self.text("tile-mask-heading", parent, "CORNER MASKS (1=TL, 2=TR, 4=BL, 8=BR)", 11.5, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            var mask: usize = 0;
            while (mask < 16) : (mask += 2) {
                var row_key_buffer: [48]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "mask-row-{d}", .{mask / 2}) catch continue;
                const row = try self.container(row_key, parent, .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 34 },
                    .flex_direction = .row,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                var slot: usize = 0;
                while (slot < 2) : (slot += 1) {
                    const mask_index = mask + slot;
                    var slot_key_buffer: [48]u8 = undefined;
                    const slot_key = std.fmt.bufPrint(&slot_key_buffer, "mask-slot-{d}", .{mask_index}) catch continue;
                    const slot_container = try self.container(slot_key, row, .{
                        .width = .{ .percent = 50 },
                        .height = .{ .px = 30 },
                        .flex_direction = .row,
                        .align_items = .center,
                        .gap = 3,
                        .flex_shrink = 0,
                    }, null);
                    var image_key_buffer: [48]u8 = undefined;
                    const image_key = std.fmt.bufPrint(&image_key_buffer, "mask-image-{d}", .{mask_index}) catch continue;
                    const image_entity = try self.ensureEntity(image_key);
                    setParentIfNeeded(&self.world, image_entity, slot_container);
                    try self.world.set(image_entity, components.Layout{
                        .width = .{ .px = 18 },
                        .height = .{ .px = 18 },
                    });
                    try self.world.set(image_entity, components.Image{
                        .texture = tile.mask_preview_ids[mask_index],
                        .fit = .contain,
                    });
                    var tile_image_key_buffer: [48]u8 = undefined;
                    const tile_image_key = std.fmt.bufPrint(&tile_image_key_buffer, "mask-tile-{d}", .{mask_index}) catch continue;
                    const tile_image_entity = try self.ensureEntity(tile_image_key);
                    setParentIfNeeded(&self.world, tile_image_entity, slot_container);
                    try self.world.set(tile_image_entity, components.Layout{
                        .width = .{ .px = 18 },
                        .height = .{ .px = 18 },
                        .flex_shrink = 0,
                    });
                    try self.world.set(tile_image_entity, components.Image{
                        .texture = tile.mask_tile_preview_ids[mask_index],
                        .fit = .contain,
                    });
                    var mask_label_buffer: [16]u8 = undefined;
                    const mask_label = std.fmt.bufPrint(&mask_label_buffer, "m{d}", .{mask_index}) catch "m";
                    var label_key_buffer: [48]u8 = undefined;
                    const label_key = std.fmt.bufPrint(&label_key_buffer, "mask-label-{d}", .{mask_index}) catch continue;
                    _ = try self.text(label_key, slot_container, mask_label, 10.5, palette.muted_text, .{
                        .width = .{ .px = 20 },
                        .height = .{ .px = 16 },
                    }, null);
                    var value_buffer2: [16]u8 = undefined;
                    const slot_value = std.fmt.bufPrint(&value_buffer2, "{d}", .{tile.auto_slots[mask_index]}) catch "0";
                    var input_key_buffer: [48]u8 = undefined;
                    const input_key = std.fmt.bufPrint(&input_key_buffer, "tile-slot-{d}", .{mask_index}) catch continue;
                    _ = try self.textInputField(input_key, slot_container, slot_value, .{ .auto_tile_slot = @intCast(mask_index) }, .{
                        .width = .auto,
                        .height = .{ .px = 22 },
                        .flex_grow = 1,
                        .flex_basis = .{ .px = 0 },
                        .min_width = .{ .px = 28 },
                    });
                }
            }
        }

        if (tile.layers.len > 0) {
            _ = try self.text("tile-layers-heading", parent, "TILEMAP LAYERS", 12, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            for (tile.layers) |layer| {
                var key_buffer: [48]u8 = undefined;
                const key = std.fmt.bufPrint(&key_buffer, "tile-layer-{d}", .{layer.index}) catch continue;
                var label_buffer: [128]u8 = undefined;
                const label = std.fmt.bufPrint(&label_buffer, "{d}: {s} [{s}]{s}{s}", .{
                    layer.index,
                    layer.name,
                    layer.kind,
                    if (layer.visible) "" else " hidden",
                    if (layer.locked) " locked" else "",
                }) catch layer.name;
                _ = try self.button(key, parent, label, .{ .select_layer = layer.index }, layer.active, false, .button, true);
            }
            const controls = try self.container("tile-layer-controls", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            const active = tile.active_layer;
            _ = try self.button("tile-layer-prev", controls, "Prev", .{ .select_layer = if (active > 0) active - 1 else 0 }, false, active == 0, .button, true);
            _ = try self.button("tile-layer-next", controls, "Next", .{ .select_layer = @min(active + 1, if (tile.layer_count > 0) tile.layer_count - 1 else 0) }, false, active + 1 >= tile.layer_count, .button, true);
            const controls_b = try self.container("tile-layer-controls-b", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("tile-layer-up", controls_b, "Up", .{ .move_layer = .{ .index = active, .direction = -1 } }, false, false, .button, true);
            _ = try self.button("tile-layer-down", controls_b, "Down", .{ .move_layer = .{ .index = active, .direction = 1 } }, false, false, .button, true);
            _ = try self.button("tile-layer-remove", controls_b, "Remove", .{ .remove_layer = active }, false, false, .button, true);
            const controls_c = try self.container("tile-layer-controls-c", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("tile-layer-visible", controls_c, "Visible", .{ .toggle_layer_flag = .{ .index = active, .flag = 1 } }, false, false, .button, true);
            _ = try self.button("tile-layer-lock", controls_c, "Lock", .{ .toggle_layer_flag = .{ .index = active, .flag = 2 } }, false, false, .button, true);
            _ = try self.button("tile-layer-solo", controls_c, "Solo", .{ .toggle_layer_flag = .{ .index = active, .flag = 3 } }, false, false, .button, true);
        }
        try self.buildSnapAndDiscovery(parent, view);
    }

    fn buildLevelAuthoringSection(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const level = view.level_authoring;
        _ = try self.text("level-authoring-heading", parent, "LEVEL AUTHORING", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (!level.active) {
            _ = try self.text("level-no-asset", parent, "No structural level asset loaded. Add a .llevel asset to the manifest or level = entry.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            return;
        }
        _ = try self.text("level-details", parent, level.details, 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (level.draft_points > 0) {
            var draft_buffer: [128]u8 = undefined;
            const draft_text = std.fmt.bufPrint(&draft_buffer, "Wall draft: {d} point(s) - click plane to add, Enter/Finish to commit, Esc to cancel", .{level.draft_points}) catch "Wall draft active";
            _ = try self.text("level-draft-info", parent, draft_text, 11, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        const actions_row = try self.container("level-actions-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("level-begin-wall", actions_row, "Walls", .level_begin_wall, view.tool == .walls, false, .button, true);
        _ = try self.button("level-finish-wall", actions_row, "Finish", .level_finish_wall, false, level.draft_points < 2, .button, true);
        _ = try self.button("level-cancel-wall", actions_row, "Cancel", .level_cancel_wall, false, level.draft_points == 0, .button, true);
        const actions_row_b = try self.container("level-actions-row-b", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("level-add-box", actions_row_b, "+ Box", .level_add_box, false, false, .button, true);
        _ = try self.button("level-add-prism", actions_row_b, "+ Prism", .level_add_prism, false, false, .button, true);
        _ = try self.button("level-delete-element", actions_row_b, "Delete", .level_delete_element, false, !level.has_selection, .button, true);
        if (std.mem.eql(u8, level.selected_kind, "wall")) {
            const openings_row = try self.container("level-openings-row", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("level-add-opening", openings_row, "+ Opening", .level_add_opening, false, false, .button, true);
            _ = try self.button("level-remove-opening", openings_row, "- Opening", .level_remove_opening, false, level.wall_openings == 0, .button, true);
        }
        if (level.has_selection) {
            var selected_buffer: [192]u8 = undefined;
            const selected_text = std.fmt.bufPrint(&selected_buffer, "Selected {s} #{d}: {s}", .{ level.selected_kind, 0, level.selected_label }) catch level.selected_label;
            _ = try self.text("level-selected-info", parent, selected_text, 11, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            for (level.fields) |field| {
                try self.fieldRow(field.id, parent, field.label, field.value, .{ .level_field = field.field }, 104);
            }
        }
        if (level.elements.len > 0) {
            _ = try self.text("level-elements-heading", parent, "LEVEL ELEMENTS", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            for (level.elements) |element| {
                var key_buffer: [48]u8 = undefined;
                const key = std.fmt.bufPrint(&key_buffer, "level-element-{d}", .{element.index}) catch continue;
                _ = try self.button(key, parent, element.label, .{ .level_select_element = element.index }, element.selected, false, .button, true);
            }
        }
    }

    fn buildSnapAndDiscovery(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        _ = try self.text("tools-snap-heading", parent, "SNAP & GRID", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const snap_row = try self.container("tools-snap-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-snap-toggle", snap_row, if (view.snap_enabled) "Snap On" else "Snap Off", .toggle_snap, view.snap_enabled, false, .button, true);
        _ = try self.button("btn-grid-toggle", snap_row, if (view.grid_visible) "Grid On" else "Grid Off", .toggle_grid, view.grid_visible, false, .button, true);
        var snap_value_buffer: [32]u8 = undefined;
        const snap_move_value = std.fmt.bufPrint(&snap_value_buffer, "{d:.3}", .{view.snap_move}) catch "0.5";
        try self.fieldRow("snap-move", parent, "Move step", snap_move_value, .{ .snap_increment = 0 }, 82);
        const snap_rotate_value = std.fmt.bufPrint(&snap_value_buffer, "{d:.3}", .{view.snap_rotate}) catch "15";
        try self.fieldRow("snap-rotate", parent, "Rotate step", snap_rotate_value, .{ .snap_increment = 1 }, 82);
        const snap_scale_value = std.fmt.bufPrint(&snap_value_buffer, "{d:.3}", .{view.snap_scale}) catch "0.1";
        try self.fieldRow("snap-scale", parent, "Scale step", snap_scale_value, .{ .snap_increment = 2 }, 82);

        _ = try self.text("tools-discovery-heading", parent, "DISCOVERY", 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const discovery_row = try self.container("tools-discovery-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-command-open", discovery_row, "Command Palette", .toggle_command_palette, view.command_palette_open, false, .button, true);
        _ = try self.button("btn-shortcuts-open", discovery_row, "Shortcuts", .toggle_shortcuts, view.shortcuts_open, false, .button, true);
    }

    const LegacyPaneKind = enum { terrain, sdf, voxel, tilemap };

    fn buildLegacyPane(
        self: *Shell,
        parent: Entity,
        heading_key: []const u8,
        heading: []const u8,
        component: LegacyComponentView,
        kind: LegacyPaneKind,
    ) !void {
        if (!component.visible) return;
        const palette = &ui.theme.default;
        _ = try self.text(heading_key, parent, heading, 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        for (component.fields) |field| {
            const action: TextAction = switch (kind) {
                .terrain => .{ .terrain_field = field.field },
                .sdf => .{ .sdf_field = field.field },
                .voxel => .{ .voxel_field = field.field },
                .tilemap => .{ .tilemap_field = field.field },
            };
            try self.fieldRow(field.id, parent, field.label, field.value, action, 104);
        }
    }

    fn buildPlayInspectorPane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const inspector = view.inspector;
        _ = try self.text("play-inspector-heading", parent, "PLAY INSPECTOR", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        _ = try self.button(
            "play-pause-on-error",
            parent,
            if (view.pause_on_script_error) "Pause on script error: On" else "Pause on script error: Off",
            .toggle_pause_on_error,
            view.pause_on_script_error,
            false,
            .button,
            true,
        );
        if (!inspector.has_selection) {
            _ = try self.text("play-inspector-empty", parent, "Click a runtime entity in the viewport or select an authored node to inspect live play state.", 12, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            return;
        }

        var name_buffer: [192]u8 = undefined;
        const name_text = if (inspector.runtime_only)
            std.fmt.bufPrint(&name_buffer, "{s} (runtime-only)", .{inspector.name}) catch inspector.name
        else
            inspector.name;
        _ = try self.text("play-inspector-name", parent, name_text, 14, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (inspector.runtime_detail.len > 0) {
            _ = try self.text("play-inspector-detail", parent, inspector.runtime_detail, 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        if (inspector.hierarchy.len > 0) {
            _ = try self.text("play-inspector-hierarchy", parent, inspector.hierarchy, 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        if (inspector.script_name.len > 0) {
            var script_buffer: [256]u8 = undefined;
            const script_line = std.fmt.bufPrint(&script_buffer, "Script: {s} ({s})", .{ inspector.script_name, inspector.script_path }) catch inspector.script_name;
            _ = try self.text("play-inspector-script", parent, script_line, 11.5, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            _ = try self.button("btn-play-script-code", parent, "Code", .open_script_editor, false, false, .button, true);
            _ = try self.button("btn-play-script-ide", parent, "Open in IDE", .open_play_script, false, false, .button, true);
        }
        if (inspector.script_diagnostic.len > 0) {
            var diagnostic_buffer: [384]u8 = undefined;
            const diagnostic = std.fmt.bufPrint(&diagnostic_buffer, "Diagnostic: {s}", .{inspector.script_diagnostic}) catch inspector.script_diagnostic;
            _ = try self.text("play-inspector-diagnostic", parent, diagnostic, 11, types.Color{ .r = 0.96, .g = 0.48, .b = 0.48, .a = 1 }, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }

        _ = try self.text("play-components-heading", parent, "LIVE COMPONENTS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (inspector.components.len == 0) {
            _ = try self.text("play-components-empty", parent, "This runtime entity has no reflected components.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        const card_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        for (inspector.components) |component| {
            var card_key_buffer: [64]u8 = undefined;
            const card_key = std.fmt.bufPrint(&card_key_buffer, "component-card-{d}", .{component.schema_index}) catch continue;
            const card = try self.container(card_key, parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .column,
                .padding = .{
                    .left = .{ .px = 6 },
                    .right = .{ .px = 6 },
                    .top = .{ .px = 4 },
                    .bottom = .{ .px = 4 },
                },
                .gap = 4,
                .flex_shrink = 0,
            }, card_style);
            var title_buffer: [160]u8 = undefined;
            const title = std.fmt.bufPrint(&title_buffer, "{s}  ({s})", .{ component.label, component.name }) catch component.label;
            var title_key_buffer: [72]u8 = undefined;
            const title_key = std.fmt.bufPrint(&title_key_buffer, "component-title-{d}", .{component.schema_index}) catch continue;
            _ = try self.text(title_key, card, title, 11.5, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            if (component.reason.len > 0) {
                var reason_key_buffer: [72]u8 = undefined;
                const reason_key = std.fmt.bufPrint(&reason_key_buffer, "component-reason-{d}", .{component.schema_index}) catch continue;
                _ = try self.text(reason_key, card, component.reason, 10.5, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
            for (component.fields) |field| {
                var field_key_buffer: [72]u8 = undefined;
                const field_key = std.fmt.bufPrint(&field_key_buffer, "cf-{d}-{d}", .{ component.schema_index, field.field_index }) catch continue;
                var row_key_buffer: [80]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "{s}-row", .{field_key}) catch continue;
                const row = try self.container(row_key, card, .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 28 },
                    .flex_direction = .row,
                    .align_items = .center,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                var label_key_buffer: [80]u8 = undefined;
                const label_key = std.fmt.bufPrint(&label_key_buffer, "{s}-label", .{field_key}) catch continue;
                var field_label_buffer: [180]u8 = undefined;
                const field_label = if (field.overridden)
                    std.fmt.bufPrint(&field_label_buffer, "{s} *", .{field.label}) catch field.label
                else
                    field.label;
                _ = try self.text(label_key, row, field_label, 11, palette.muted_text, .{
                    .width = .{ .px = 98 },
                    .height = .{ .px = 18 },
                    .flex_shrink = 0,
                }, null);
                _ = try self.textInputField(field_key, row, field.value, .{
                    .component_field = .{ .schema_index = component.schema_index, .field_index = field.field_index },
                }, .{
                    .width = .auto,
                    .height = .{ .px = 22 },
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .min_width = .{ .px = 40 },
                });
                var reset_key_buffer: [80]u8 = undefined;
                const reset_key = std.fmt.bufPrint(&reset_key_buffer, "cf-reset-{d}-{d}", .{ component.schema_index, field.field_index }) catch continue;
                _ = try self.button(reset_key, row, "Def", .{
                    .reset_component_field = .{ .schema_index = component.schema_index, .field_index = field.field_index },
                }, false, false, .button, true);
            }
        }

        _ = try self.text("play-apply-heading", parent, "APPLY TO SCENE", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (inspector.play_edits.len == 0) {
            _ = try self.text("play-no-edits", parent, "No live edits to apply.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        } else {
            for (inspector.play_edits) |edit| {
                var edit_key_buffer: [64]u8 = undefined;
                const edit_key = std.fmt.bufPrint(&edit_key_buffer, "play-edit-{d}", .{edit.index}) catch continue;
                var edit_label_buffer: [320]u8 = undefined;
                const edit_label = std.fmt.bufPrint(&edit_label_buffer, "[{s}] {s} = {s}", .{
                    if (edit.selected) "x" else " ",
                    edit.label,
                    edit.value,
                }) catch edit.label;
                _ = try self.button(edit_key, parent, edit_label, .{ .toggle_play_edit = edit.index }, edit.selected, false, .button, true);
            }
        }
        const apply_actions = try self.container("play-edit-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-apply-play-edits", apply_actions, "Apply to Scene", .apply_play_edits, false, inspector.play_edits.len == 0, .button, true);
        _ = try self.button("btn-discard-play-edits", apply_actions, "Discard", .discard_play_edits, false, inspector.play_edits.len == 0, .button, true);

        _ = try self.text("play-logs-heading", parent, "NODE SCRIPT LOGS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (inspector.logs.len == 0) {
            _ = try self.text("play-logs-empty", parent, "No script logs for this entity.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        } else {
            for (inspector.logs) |log_row| {
                var log_key_buffer: [64]u8 = undefined;
                const log_key = std.fmt.bufPrint(&log_key_buffer, "play-log-{d}", .{log_row.index}) catch continue;
                var log_label_buffer: [384]u8 = undefined;
                const log_label = std.fmt.bufPrint(&log_label_buffer, "{s}{s}: {s}", .{
                    if (log_row.is_error) "[error] " else "[log] ",
                    log_row.script,
                    log_row.message,
                }) catch log_row.message;
                _ = try self.button(log_key, parent, log_label, .open_play_script, log_row.is_error, false, .button, true);
            }
        }
    }

    fn buildMultiInspectorPane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const inspector = view.inspector;
        var heading_buffer: [96]u8 = undefined;
        const heading = std.fmt.bufPrint(&heading_buffer, "MULTI-SELECTION ({d})", .{inspector.selected_count}) catch "MULTI-SELECTION";
        _ = try self.text("multi-inspector-heading", parent, heading, 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (inspector.name.len > 0) {
            _ = try self.text("multi-inspector-summary", parent, inspector.name, 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }

        _ = try self.text("inspector-transform-heading", parent, "TRANSFORM", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        var value_buffer: [32]u8 = undefined;
        const transform_fields = [_]struct { id: []const u8, label: []const u8, value: f32, mixed: bool }{
            .{ .id = "inp-x", .label = "Pos X", .value = inspector.position[0], .mixed = inspector.mixed_transform[0] },
            .{ .id = "inp-y", .label = "Pos Y", .value = inspector.position[1], .mixed = inspector.mixed_transform[1] },
            .{ .id = "inp-z", .label = "Pos Z", .value = inspector.position[2], .mixed = inspector.mixed_transform[2] },
            .{ .id = "inp-yaw", .label = "Yaw", .value = inspector.yaw, .mixed = inspector.mixed_transform[3] },
            .{ .id = "inp-sx", .label = "Scale X", .value = inspector.scale[0], .mixed = inspector.mixed_transform[4] },
            .{ .id = "inp-sy", .label = "Scale Y", .value = inspector.scale[1], .mixed = inspector.mixed_transform[5] },
            .{ .id = "inp-sz", .label = "Scale Z", .value = inspector.scale[2], .mixed = inspector.mixed_transform[6] },
        };
        for (transform_fields, 0..) |field, field_index| {
            var label_buffer: [48]u8 = undefined;
            const label = if (field.mixed)
                std.fmt.bufPrint(&label_buffer, "{s} *", .{field.label}) catch field.label
            else
                field.label;
            const text_value = if (field.mixed)
                "Mixed"
            else
                std.fmt.bufPrint(&value_buffer, "{d:.3}", .{field.value}) catch "0";
            try self.fieldRow(field.id, parent, label, text_value, .{ .transform_field = @intCast(field_index) }, 78);
        }
        const transform_actions = try self.container("transform-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-apply", transform_actions, "Apply", .apply_transform, false, false, .button, true);
        _ = try self.button("btn-reset", transform_actions, "Reset Transform", .reset_transform, false, false, .button, true);
        _ = try self.button("btn-pivot-center", transform_actions, if (view.pivot_center) "Pivot Ctr" else "Pivot Pri", .toggle_pivot_center, view.pivot_center, false, .button, true);

        _ = try self.text("multi-align-heading", parent, "ALIGN & DISTRIBUTE", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const axis_defs = [_]struct { key: []const u8, label: []const u8, axis: u8 }{
            .{ .key = "x", .label = "X", .axis = 0 },
            .{ .key = "y", .label = "Y", .axis = 1 },
            .{ .key = "z", .label = "Z", .axis = 2 },
        };
        for (axis_defs) |axis_def| {
            var row_key_buffer: [48]u8 = undefined;
            const row_key = std.fmt.bufPrint(&row_key_buffer, "align-{s}-row", .{axis_def.key}) catch continue;
            const row = try self.container(row_key, parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .gap = 3,
                .flex_shrink = 0,
            }, null);
            var label_key_buffer: [48]u8 = undefined;
            const label_key = std.fmt.bufPrint(&label_key_buffer, "align-{s}-label", .{axis_def.key}) catch continue;
            _ = try self.text(label_key, row, axis_def.label, 11, palette.muted_text, .{
                .width = .{ .px = 16 },
                .height = .{ .px = 18 },
            }, null);
            var min_key_buffer: [48]u8 = undefined;
            const min_key = std.fmt.bufPrint(&min_key_buffer, "align-{s}-min", .{axis_def.key}) catch continue;
            _ = try self.button(min_key, row, "Min", .{ .align_selection = .{ .axis = axis_def.axis, .mode = 0 } }, false, inspector.selected_count < 2, .button, true);
            var center_key_buffer: [48]u8 = undefined;
            const center_key = std.fmt.bufPrint(&center_key_buffer, "align-{s}-center", .{axis_def.key}) catch continue;
            _ = try self.button(center_key, row, "Ctr", .{ .align_selection = .{ .axis = axis_def.axis, .mode = 1 } }, false, inspector.selected_count < 2, .button, true);
            var max_key_buffer: [48]u8 = undefined;
            const max_key = std.fmt.bufPrint(&max_key_buffer, "align-{s}-max", .{axis_def.key}) catch continue;
            _ = try self.button(max_key, row, "Max", .{ .align_selection = .{ .axis = axis_def.axis, .mode = 2 } }, false, inspector.selected_count < 2, .button, true);
            var dist_key_buffer: [48]u8 = undefined;
            const dist_key = std.fmt.bufPrint(&dist_key_buffer, "dist-{s}", .{axis_def.key}) catch continue;
            _ = try self.button(dist_key, row, "Dist", .{ .distribute_selection = axis_def.axis }, false, inspector.selected_count < 3, .button, true);
        }

        _ = try self.text("inspector-components-heading", parent, "SHARED COMPONENTS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (inspector.components.len == 0) {
            _ = try self.text("multi-components-empty", parent, "The selected nodes have no shared reflected components.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        const card_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        for (inspector.components) |component| {
            var card_key_buffer: [64]u8 = undefined;
            const card_key = std.fmt.bufPrint(&card_key_buffer, "component-card-{d}", .{component.schema_index}) catch continue;
            const card = try self.container(card_key, parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .column,
                .padding = .{
                    .left = .{ .px = 6 },
                    .right = .{ .px = 6 },
                    .top = .{ .px = 4 },
                    .bottom = .{ .px = 4 },
                },
                .gap = 4,
                .flex_shrink = 0,
            }, card_style);
            var title_buffer: [160]u8 = undefined;
            const title = std.fmt.bufPrint(&title_buffer, "{s}  ({s})", .{ component.label, component.name }) catch component.label;
            var title_key_buffer: [72]u8 = undefined;
            const title_key = std.fmt.bufPrint(&title_key_buffer, "component-title-{d}", .{component.schema_index}) catch continue;
            _ = try self.text(title_key, card, title, 11.5, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            if (component.reason.len > 0) {
                var reason_key_buffer: [72]u8 = undefined;
                const reason_key = std.fmt.bufPrint(&reason_key_buffer, "component-reason-{d}", .{component.schema_index}) catch continue;
                _ = try self.text(reason_key, card, component.reason, 10.5, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
            for (component.fields) |field| {
                var field_key_buffer: [72]u8 = undefined;
                const field_key = std.fmt.bufPrint(&field_key_buffer, "cf-{d}-{d}", .{ component.schema_index, field.field_index }) catch continue;
                var row_key_buffer: [80]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "{s}-row", .{field_key}) catch continue;
                const row = try self.container(row_key, card, .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 28 },
                    .flex_direction = .row,
                    .align_items = .center,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                var label_buffer: [96]u8 = undefined;
                const field_label = if (field.mixed)
                    std.fmt.bufPrint(&label_buffer, "{s} *", .{field.label}) catch field.label
                else
                    field.label;
                var label_key_buffer: [80]u8 = undefined;
                const label_key = std.fmt.bufPrint(&label_key_buffer, "{s}-label", .{field_key}) catch continue;
                _ = try self.text(label_key, row, field_label, 11, palette.muted_text, .{
                    .width = .{ .px = 98 },
                    .height = .{ .px = 18 },
                    .flex_shrink = 0,
                }, null);
                _ = try self.textInputField(field_key, row, field.value, .{
                    .component_field = .{ .schema_index = component.schema_index, .field_index = field.field_index },
                }, .{
                    .width = .auto,
                    .height = .{ .px = 22 },
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .min_width = .{ .px = 40 },
                });
                var reset_key_buffer: [80]u8 = undefined;
                const reset_key = std.fmt.bufPrint(&reset_key_buffer, "cf-reset-{d}-{d}", .{ component.schema_index, field.field_index }) catch continue;
                _ = try self.button(reset_key, row, "Def", .{
                    .reset_component_field = .{ .schema_index = component.schema_index, .field_index = field.field_index },
                }, false, false, .button, true);
            }
        }
    }

    fn buildInspectorPane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const inspector = view.inspector;
        if (inspector.is_play) {
            try self.buildPlayInspectorPane(parent, view);
            return;
        }
        if (inspector.multi_selection) {
            try self.buildMultiInspectorPane(parent, view);
            return;
        }
        if (!inspector.has_selection) {
            _ = try self.text("inspector-empty", parent, "Select a node in the scene tree or viewport to inspect it.", 12, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            return;
        }

        if (inspector.prefab.editing_source.len > 0) {
            var editing_buffer: [180]u8 = undefined;
            const editing_text = std.fmt.bufPrint(&editing_buffer, "EDITING PREFAB SOURCE: {s}", .{inspector.prefab.editing_source}) catch "EDITING PREFAB SOURCE";
            const editing_row = try self.container("prefab-editing-row", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.text("prefab-editing-label", editing_row, editing_text, 11.5, palette.accent, .{
                .width = .auto,
                .height = .auto,
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
            }, null);
            _ = try self.button("btn-prefab-finish", editing_row, "Finish", .prefab_finish_edit, false, false, .button, true);
        }
        const prefab = inspector.prefab;
        if (prefab.active and prefab.is_instance) {
            _ = try self.text("inspector-prefab-heading", parent, "PREFAB INSTANCE", 12.5, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            var prefab_info_buffer: [300]u8 = undefined;
            const prefab_info = std.fmt.bufPrint(&prefab_info_buffer, "Prefab: {s}\nPath: {s}\nStatus: {s}", .{
                prefab.asset_name,
                prefab.source_path,
                prefab.source_status,
            }) catch prefab.asset_name;
            _ = try self.text("prefab-instance-info", parent, prefab_info, 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            if (prefab.diagnostic.len > 0) {
                _ = try self.text("prefab-instance-diagnostic", parent, prefab.diagnostic, 11, types.Color{ .r = 0.98, .g = 0.48, .b = 0.48, .a = 1 }, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
            const prefab_actions = try self.container("prefab-instance-actions", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("btn-prefab-revert", prefab_actions, "Revert", .prefab_revert_all, false, false, .button, true);
            _ = try self.button("btn-prefab-apply", prefab_actions, "Apply to Prefab", .prefab_apply_all, false, false, .button, true);
            _ = try self.button("btn-prefab-unpack", prefab_actions, "Unpack", .prefab_unpack, false, false, .button, true);
            const prefab_actions_b = try self.container("prefab-instance-actions-b", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("btn-prefab-break-link", prefab_actions_b, "Break Link", .prefab_break_link, false, false, .button, true);
            _ = try self.button("btn-prefab-edit-source", prefab_actions_b, "Edit Source", .prefab_edit_source, false, false, .button, true);
            _ = try self.button("btn-prefab-add-child", prefab_actions_b, "Add Child", .prefab_add_child, false, false, .button, true);
            var count_buffer: [100]u8 = undefined;
            const count_text = std.fmt.bufPrint(&count_buffer, "Overrides: {d} (tap a row to revert it)", .{prefab.override_count}) catch "Overrides";
            _ = try self.text("prefab-overrides-heading", parent, count_text, 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            for (prefab.overrides) |override_row| {
                var row_key_buffer: [48]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "prefab-override-row-{d}", .{override_row.index}) catch continue;
                var row_label_buffer: [240]u8 = undefined;
                const row_label = if (override_row.orphan)
                    std.fmt.bufPrint(&row_label_buffer, "{s} [orphan]", .{override_row.label}) catch override_row.label
                else
                    override_row.label;
                _ = try self.button(row_key, parent, row_label, .{ .revert_prefab_override = override_row.index }, false, !override_row.can_revert, .button, true);
            }
        } else if (prefab.active and prefab.is_child) {
            _ = try self.text("inspector-prefab-child-heading", parent, "PREFAB CHILD", 12.5, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            var child_buffer: [300]u8 = undefined;
            const child_info = std.fmt.bufPrint(&child_buffer, "Prefab: {s} / {s}{s}\nStatus: {s}", .{
                prefab.asset_name,
                prefab.child_name,
                if (prefab.is_added_child) " (added)" else "",
                prefab.source_status,
            }) catch prefab.child_name;
            _ = try self.text("prefab-child-info", parent, child_info, 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            const child_actions = try self.container("prefab-child-actions", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("btn-prefab-revert-node", child_actions, "Revert Node", .prefab_revert_node, false, false, .button, true);
            _ = try self.button("btn-prefab-apply-node", child_actions, "Apply Node", .prefab_apply_node, false, prefab.is_added_child, .button, true);
            _ = try self.button("btn-prefab-remove-node", child_actions, if (prefab.is_added_child) "Delete Child" else "Remove", .prefab_remove_node, false, false, .button, true);
            if (prefab.override_count > 0) {
                var count_buffer: [100]u8 = undefined;
                const count_text = std.fmt.bufPrint(&count_buffer, "Node overrides: {d}", .{prefab.override_count}) catch "Node overrides";
                _ = try self.text("prefab-child-overrides-heading", parent, count_text, 11.5, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
                for (prefab.overrides) |override_row| {
                    var row_key_buffer: [48]u8 = undefined;
                    const row_key = std.fmt.bufPrint(&row_key_buffer, "prefab-node-override-row-{d}", .{override_row.index}) catch continue;
                    var row_label_buffer: [240]u8 = undefined;
                    const row_label = if (override_row.orphan)
                        std.fmt.bufPrint(&row_label_buffer, "{s} [orphan]", .{override_row.label}) catch override_row.label
                    else
                        override_row.label;
                    _ = try self.button(row_key, parent, row_label, .{ .revert_prefab_override = override_row.index }, false, !override_row.can_revert, .button, true);
                }
            }
        } else if (prefab.active) {
            _ = try self.text("inspector-promote-heading", parent, "PROMOTE TO PREFAB", 12.5, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            try self.fieldRow("inp-prefab-name", parent, "Prefab", prefab.promote_name, .prefab_name, 60);
            _ = try self.button("btn-promote-prefab", parent, "Promote to Prefab", .promote_to_prefab, false, false, .button, true);
        }
        _ = try self.text("inspector-node-heading", parent, "NODE", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        try self.fieldRow("inp-name", parent, "Name", inspector.name, .node_name, 78);
        try self.fieldRow("inp-script", parent, "Script", inspector.script, .node_script, 78);
        const visible_row = try self.container("inp-visible-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 26 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 6,
            .flex_shrink = 0,
        }, null);
        _ = try self.text("inp-visible-label", visible_row, if (inspector.prefab.visible_overridden) "Visible *" else "Visible", 11, palette.muted_text, .{
            .width = .{ .px = 78 },
            .height = .{ .px = 18 },
        }, null);
        const visible_toggle = try self.ensureEntity("inp-visible");
        setParentIfNeeded(&self.world, visible_toggle, visible_row);
        try self.world.set(visible_toggle, components.Layout{
            .width = .{ .px = 22 },
            .height = .{ .px = 20 },
            .flex_shrink = 0,
        });
        try self.world.set(visible_toggle, components.Toggle{ .checked = inspector.visible });
        try self.button_actions.put(self.allocator, visible_toggle.toBits(), .toggle_visible);

        _ = try self.text("inspector-transform-heading", parent, "TRANSFORM", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        var value_buffer: [32]u8 = undefined;
        const transform_fields = [_]struct { id: []const u8, label: []const u8, value: f32 }{
            .{ .id = "inp-x", .label = "Pos X", .value = inspector.position[0] },
            .{ .id = "inp-y", .label = "Pos Y", .value = inspector.position[1] },
            .{ .id = "inp-z", .label = "Pos Z", .value = inspector.position[2] },
            .{ .id = "inp-yaw", .label = "Yaw", .value = inspector.yaw },
            .{ .id = "inp-sx", .label = "Scale X", .value = inspector.scale[0] },
            .{ .id = "inp-sy", .label = "Scale Y", .value = inspector.scale[1] },
            .{ .id = "inp-sz", .label = "Scale Z", .value = inspector.scale[2] },
        };
        for (transform_fields, 0..) |field, field_index| {
            const text_value = std.fmt.bufPrint(&value_buffer, "{d:.3}", .{field.value}) catch "0";
            var transform_label_buffer: [40]u8 = undefined;
            const transform_label = if (inspector.prefab.transform_overridden)
                std.fmt.bufPrint(&transform_label_buffer, "{s} *", .{field.label}) catch field.label
            else
                field.label;
            try self.fieldRow(field.id, parent, transform_label, text_value, .{ .transform_field = @intCast(field_index) }, 78);
        }
        const transform_actions = try self.container("transform-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-apply", transform_actions, "Apply", .apply_transform, false, false, .button, true);
        _ = try self.button("btn-reset", transform_actions, "Reset Transform", .reset_transform, false, false, .button, true);

        _ = try self.text("inspector-components-heading", parent, "COMPONENTS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const card_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        for (inspector.components) |component| {
            var card_key_buffer: [64]u8 = undefined;
            const card_key = std.fmt.bufPrint(&card_key_buffer, "component-card-{d}", .{component.schema_index}) catch continue;
            const card = try self.container(card_key, parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .column,
                .padding = .{
                    .left = .{ .px = 6 },
                    .right = .{ .px = 6 },
                    .top = .{ .px = 4 },
                    .bottom = .{ .px = 4 },
                },
                .gap = 4,
                .flex_shrink = 0,
            }, card_style);
            var header_key_buffer: [72]u8 = undefined;
            const header_key = std.fmt.bufPrint(&header_key_buffer, "component-header-{d}", .{component.schema_index}) catch continue;
            const header = try self.container(header_key, card, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 26 },
                .flex_direction = .row,
                .align_items = .center,
                .justify_content = .space_between,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            var title_buffer: [160]u8 = undefined;
            const title = std.fmt.bufPrint(&title_buffer, "{s}  ({s})", .{ component.label, component.name }) catch component.label;
            var title_key_buffer: [72]u8 = undefined;
            const title_key = std.fmt.bufPrint(&title_key_buffer, "component-title-{d}", .{component.schema_index}) catch continue;
            _ = try self.text(title_key, header, title, 11.5, palette.text, .{
                .width = .auto,
                .height = .{ .px = 18 },
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
            }, null);
            if (component.removable) {
                var remove_key_buffer: [72]u8 = undefined;
                const remove_key = std.fmt.bufPrint(&remove_key_buffer, "component-remove-{d}", .{component.schema_index}) catch continue;
                _ = try self.button(remove_key, header, "Remove", .{ .remove_component = component.schema_index }, false, false, .button, true);
            }
            if (component.reason.len > 0) {
                var reason_key_buffer: [72]u8 = undefined;
                const reason_key = std.fmt.bufPrint(&reason_key_buffer, "component-reason-{d}", .{component.schema_index}) catch continue;
                _ = try self.text(reason_key, card, component.reason, 10.5, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
            for (component.fields) |field| {
                var field_key_buffer: [72]u8 = undefined;
                const field_key = std.fmt.bufPrint(&field_key_buffer, "cf-{d}-{d}", .{ component.schema_index, field.field_index }) catch continue;
                var row_key_buffer: [80]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "{s}-row", .{field_key}) catch continue;
                const row = try self.container(row_key, card, .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 28 },
                    .flex_direction = .row,
                    .align_items = .center,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                var label_key_buffer: [80]u8 = undefined;
                const label_key = std.fmt.bufPrint(&label_key_buffer, "{s}-label", .{field_key}) catch continue;
                var field_label_buffer: [180]u8 = undefined;
                const field_label = if (field.overridden)
                    std.fmt.bufPrint(&field_label_buffer, "{s} *", .{field.label}) catch field.label
                else
                    field.label;
                _ = try self.text(label_key, row, field_label, 11, palette.muted_text, .{
                    .width = .{ .px = 98 },
                    .height = .{ .px = 18 },
                    .flex_shrink = 0,
                }, null);
                _ = try self.textInputField(field_key, row, field.value, .{
                    .component_field = .{ .schema_index = component.schema_index, .field_index = field.field_index },
                }, .{
                    .width = .auto,
                    .height = .{ .px = 22 },
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .min_width = .{ .px = 40 },
                });
                if (field.asset_kind) |asset_kind| {
                    var pick_key_buffer: [80]u8 = undefined;
                    const pick_key = std.fmt.bufPrint(&pick_key_buffer, "cf-pick-{d}-{d}", .{ component.schema_index, field.field_index }) catch continue;
                    _ = try self.button(pick_key, row, "Pick", .{
                        .open_asset_picker = .{
                            .schema_index = component.schema_index,
                            .field_index = field.field_index,
                            .kind = asset_kind,
                        },
                    }, false, false, .button, true);
                }
                if (field.data_ref) {
                    var pick_key_buffer: [80]u8 = undefined;
                    const pick_key = std.fmt.bufPrint(&pick_key_buffer, "cf-data-pick-{d}-{d}", .{ component.schema_index, field.field_index }) catch continue;
                    _ = try self.button(pick_key, row, "Pick", .{
                        .open_data_picker = .{
                            .schema_index = component.schema_index,
                            .field_index = field.field_index,
                            .schema_name = makeFixedText(field.data_schema),
                        },
                    }, false, false, .button, true);
                }
                var reset_key_buffer: [80]u8 = undefined;
                const reset_key = std.fmt.bufPrint(&reset_key_buffer, "cf-reset-{d}-{d}", .{ component.schema_index, field.field_index }) catch continue;
                _ = try self.button(reset_key, row, "Def", .{
                    .reset_component_field = .{ .schema_index = component.schema_index, .field_index = field.field_index },
                }, false, !field.can_reset, .button, true);
            }
        }

        if (inspector.model.has_model) {
            _ = try self.text("inspector-model-heading", parent, "MODEL INSTANCE", 12.5, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            var model_name_buffer: [256]u8 = undefined;
            const model_name = std.fmt.bufPrint(&model_name_buffer, "Definition: {s}", .{inspector.model.name}) catch inspector.model.name;
            _ = try self.text("model-name", parent, model_name, 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            for (inspector.model.params) |param| {
                try self.fieldRow(param.input_id, parent, param.name, param.value, .{ .model_param = param.index }, 100);
            }
            const model_actions = try self.container("model-actions", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("btn-model-apply", model_actions, "Apply", .apply_model_params, false, false, .button, true);
            _ = try self.button("btn-model-override-tint", model_actions, "Override Tint", .override_model_tint, false, false, .button, true);
            _ = try self.button("btn-model-hide", model_actions, "Hide / Show", .toggle_model_removed, false, false, .button, true);
            _ = try self.button("btn-model-clear-overrides", model_actions, "Clear", .clear_model_overrides, false, false, .button, true);
            if (inspector.model.info.len > 0) {
                _ = try self.text("model-info", parent, inspector.model.info, 11, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
            if (inspector.model.overrides.len > 0) {
                _ = try self.text("model-overrides", parent, inspector.model.overrides, 11, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
        }

        try self.buildLegacyPane(parent, "inspector-terrain-heading", "TERRAIN COMPONENT", inspector.terrain, .terrain);
        try self.buildLegacyPane(parent, "inspector-sdf-heading", "SDF COMPONENT", inspector.sdf, .sdf);
        try self.buildLegacyPane(parent, "inspector-voxel-heading", "VOXEL COMPONENT", inspector.voxel, .voxel);
        try self.buildLegacyPane(parent, "inspector-tilemap-heading", "TILEMAP COMPONENT", inspector.tilemap, .tilemap);

        _ = try self.text("inspector-add-heading", parent, "ADD COMPONENT", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        for (inspector.available_components) |available| {
            var key_buffer: [64]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "component-choice-{d}", .{available.schema_index}) catch continue;
            var label_buffer: [128]u8 = undefined;
            const label = std.fmt.bufPrint(&label_buffer, "+ {s} [{s}]", .{ available.label, available.category }) catch available.label;
            _ = try self.button(key, parent, label, .{ .add_component = available.schema_index }, false, false, .button, true);
        }
    }

    fn buildReferencePane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        var info_buffer: [192]u8 = undefined;
        const info = std.fmt.bufPrint(&info_buffer, "Reference: {s}\nVisible: {s}", .{
            if (view.reference_path.len > 0) view.reference_path else "(none)",
            if (view.reference_visible) "yes" else "no",
        }) catch "";
        _ = try self.text("pane-reference-info", parent, info, 12, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const actions = try self.container("reference-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-reference-choose", actions, "Choose", .choose_reference, false, false, .button, true);
        _ = try self.button("btn-reference-toggle", actions, if (view.reference_visible) "Hide" else "Show", .{ .set_reference_visible = !view.reference_visible }, false, view.reference_path.len == 0, .button, true);
        _ = try self.button("btn-reference-clear", actions, "Clear", .clear_reference, false, view.reference_path.len == 0, .button, true);
        var opacity_buffer: [32]u8 = undefined;
        const opacity = std.fmt.bufPrint(&opacity_buffer, "{d:.2}", .{view.reference_opacity}) catch "0.5";
        try self.fieldRow("reference-opacity", parent, "Opacity", opacity, .reference_opacity, 70);
    }

    fn buildFilePane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        _ = try self.text("pane-file-heading", parent, "PROJECT SCENES", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const list_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        const list = try self.beginVirtualList(
            "scene-file-list",
            parent,
            view.scene_files.len,
            24,
            .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 128 },
                .overflow = .hidden,
                .flex_shrink = 0,
            },
            list_style,
            128,
        );
        var index = list.first;
        while (index < list.last) : (index += 1) {
            const row = view.scene_files[index];
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "scene-row-{d}", .{index}) catch continue;
            var label_buffer: [192]u8 = undefined;
            const label = std.fmt.bufPrint(&label_buffer, "{s}{s}", .{ row.path, if (row.dirty) " *" else "" }) catch row.path;
            try self.listRow(key, list.content, index, list.row_height, label, .{ .select_scene = row.index }, row.active, 0, false, if (row.active) palette.text else palette.muted_text);
        }
        const scene_actions = try self.container("file-scene-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-new-scene", scene_actions, "+ Scene", .new_scene, false, false, .button, true);
        _ = try self.button("btn-tool-new-scene-2d", scene_actions, "+ 2D Scene", .new_scene_2d, false, false, .button, true);
        _ = try self.button("btn-save-all", scene_actions, "Save All", .save_all, false, false, .button, true);

        const actions = try self.container("file-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-save", actions, "Save", .save, view.dirty, false, .button, true);
        _ = try self.button("btn-play-here", actions, if (view.playing) "Stop Play" else "Play Here", .play_here, false, view.playing, .button, true);

        const folder_actions = try self.container("folder-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-connect-folder", folder_actions, "Open Folder", .connect_folder, false, false, .button, true);
        _ = try self.button("btn-import-project", folder_actions, "Import Files", .import_project, false, false, .button, true);
        _ = try self.button("btn-download-project", folder_actions, "Download ZIP", .download_project, false, false, .button, true);

        _ = try self.text("recovery-heading", parent, "RECOVERY", 12, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        var recovery_buffer: [224]u8 = undefined;
        const recovery_text = if (view.recovery_available)
            std.fmt.bufPrint(&recovery_buffer, "Recovery copy ready for {s} ({s} than saved file)", .{
                if (view.recovery_scene.len > 0) view.recovery_scene else "(current scene)",
                if (view.recovery_differs) "differs" else "matches",
            }) catch "Recovery copy ready"
        else
            "No recovery copy for this scene. Autosave keeps one separate from Save.";
        _ = try self.text("recovery-info", parent, recovery_text, 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const recovery_actions = try self.container("recovery-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-recovery-save", recovery_actions, "Save Copy", .save_recovery, false, false, .button, true);
        _ = try self.button("btn-recovery-restore", recovery_actions, "Restore", .restore_recovery, false, !view.recovery_available, .button, true);
        _ = try self.button("btn-recovery-discard", recovery_actions, "Discard", .discard_recovery, false, !view.recovery_available, .button, true);

        var info_buffer: [192]u8 = undefined;
        const info = std.fmt.bufPrint(&info_buffer, "Project: {s}\nScene: {s}", .{
            view.project_name,
            view.scene_path,
        }) catch "";
        _ = try self.text("pane-file-info", parent, info, 12, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
    }

    fn assetKindAbbrev(kind: validation.AssetKind) []const u8 {
        return switch (kind) {
            .mesh => "MSH",
            .model => "MDL",
            .texture => "TEX",
            .sound => "SND",
            .tileset => "TS",
            .tilemap => "TM",
            .level => "LVL",
            .script => "SCR",
            .prefab => "PFB",
        };
    }

    fn assetRow(self: *Shell, key: []const u8, content: Entity, display_index: usize, row: AssetRow, action: Action) !void {
        const palette = &ui.theme.default;
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, content);
        try self.world.set(entity, components.Layout{
            .position = .absolute,
            .left = .{ .px = 0 },
            .top = .{ .px = @as(f32, @floatFromInt(display_index)) * 44 },
            .width = .{ .percent = 100 },
            .height = .{ .px = 42 },
            .padding = .{
                .left = .{ .px = 6 },
                .right = .{ .px = 4 },
            },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 6,
            .flex_shrink = 0,
        });
        try self.world.set(entity, components.Button{
            .kind = .button,
            .disabled = false,
            .selected = row.selected,
            .toggle = false,
        });
        try self.button_actions.put(self.allocator, entity.toBits(), action);

        var thumb_key_buffer: [80]u8 = undefined;
        if (row.preview_id != 0) {
            const thumb_key = std.fmt.bufPrint(&thumb_key_buffer, "{s}-thumb", .{key}) catch return;
            const thumb = try self.ensureEntity(thumb_key);
            setParentIfNeeded(&self.world, thumb, entity);
            try self.world.set(thumb, components.Layout{
                .width = .{ .px = 32 },
                .height = .{ .px = 32 },
                .flex_shrink = 0,
            });
            try self.world.set(thumb, components.Image{
                .texture = row.preview_id,
                .fit = .contain,
            });
        } else {
            const badge_key = std.fmt.bufPrint(&thumb_key_buffer, "{s}-badge", .{key}) catch return;
            const badge = try self.container(badge_key, entity, .{
                .width = .{ .px = 32 },
                .height = .{ .px = 32 },
                .flex_shrink = 0,
                .align_items = .center,
                .justify_content = .center,
            }, .{
                .background = palette.control,
                .border = palette.control_border,
                .border_width = 1,
                .corner_radius = palette.radius_small,
            });
            var badge_text_buffer: [40]u8 = undefined;
            const badge_text_key = std.fmt.bufPrint(&badge_text_buffer, "{s}-badge-text", .{key}) catch return;
            _ = try self.text(badge_text_key, badge, assetKindAbbrev(row.kind), 9, palette.accent, .{
                .width = .auto,
                .height = .auto,
            }, null);
        }

        var meta_buffer: [80]u8 = undefined;
        const meta_key = std.fmt.bufPrint(&meta_buffer, "{s}-meta", .{key}) catch return;
        const meta = try self.container(meta_key, entity, .{
            .width = .auto,
            .height = .auto,
            .flex_direction = .column,
            .justify_content = .center,
            .gap = 0,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        var name_buffer: [240]u8 = undefined;
        const status_suffix: []const u8 = switch (row.status) {
            .ok => "",
            .missing => " [MISSING]",
            .invalid => " [ERROR]",
        };
        const name_label = std.fmt.bufPrint(&name_buffer, "{s}{s}", .{ row.name, status_suffix }) catch row.name;
        const name_color = switch (row.status) {
            .ok => palette.text,
            .missing, .invalid => types.Color{ .r = 0.98, .g = 0.48, .b = 0.48, .a = 1 },
        };
        var name_key_buffer: [80]u8 = undefined;
        const name_key = std.fmt.bufPrint(&name_key_buffer, "{s}-name", .{key}) catch return;
        _ = try self.text(name_key, meta, name_label, 11.5, name_color, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 16 },
        }, null);
        var sub_buffer: [300]u8 = undefined;
        const sub_label = if (row.detail.len > 0)
            std.fmt.bufPrint(&sub_buffer, "{s} - {s}", .{ row.path, row.detail }) catch row.path
        else
            row.path;
        var sub_key_buffer: [80]u8 = undefined;
        const sub_key = std.fmt.bufPrint(&sub_key_buffer, "{s}-sub", .{key}) catch return;
        _ = try self.text(sub_key, meta, sub_label, 10, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 14 },
        }, null);
    }

    fn buildAssetsPane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        if (view.prefab_editing.len > 0) {
            var edit_buffer: [160]u8 = undefined;
            const edit_text = std.fmt.bufPrint(&edit_buffer, "EDITING PREFAB: {s}", .{view.prefab_editing}) catch "EDITING PREFAB";
            const edit_row = try self.container("prefab-edit-banner-row", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.text("prefab-edit-banner", edit_row, edit_text, 11.5, palette.accent, .{
                .width = .auto,
                .height = .auto,
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
            }, null);
            _ = try self.button("btn-prefab-finish-assets", edit_row, "Finish", .prefab_finish_edit, false, false, .button, true);
        }
        const heading_row = try self.container("assets-heading-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.text("assets-heading", heading_row, "ASSET PALETTE", 12.5, palette.text, .{
            .width = .auto,
            .height = .auto,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.button("btn-assets-refresh", heading_row, "Refresh", .refresh_assets, false, false, .button, true);
        const search_row = try self.container("asset-search-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.textInputField("asset-search", search_row, view.asset_query, .asset_query, .{
            .width = .auto,
            .height = .{ .px = 22 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 50 },
        });
        _ = try self.button("btn-asset-clear-search", search_row, "Clear", .clear_asset_query, false, view.asset_query.len == 0, .button, true);
        const filter_defs = [_]struct { id: []const u8, label: []const u8, value: u8 }{
            .{ .id = "asset-filter-all", .label = "All", .value = 0 },
            .{ .id = "asset-filter-mesh", .label = "Mesh", .value = 1 },
            .{ .id = "asset-filter-model", .label = "Model", .value = 2 },
            .{ .id = "asset-filter-texture", .label = "Tex", .value = 3 },
            .{ .id = "asset-filter-sound", .label = "Sound", .value = 4 },
            .{ .id = "asset-filter-tileset", .label = "Tiles", .value = 5 },
            .{ .id = "asset-filter-tilemap", .label = "Map", .value = 6 },
            .{ .id = "asset-filter-level", .label = "Level", .value = 7 },
            .{ .id = "asset-filter-script", .label = "Script", .value = 8 },
            .{ .id = "asset-filter-prefab", .label = "Prefab", .value = 9 },
        };
        var filter_index: usize = 0;
        while (filter_index < 3) : (filter_index += 1) {
            var row_key_buffer: [40]u8 = undefined;
            const row_key = std.fmt.bufPrint(&row_key_buffer, "asset-filter-row-{d}", .{filter_index}) catch continue;
            const filter_row = try self.container(row_key, parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            const start = filter_index * 4;
            const end = @min(start + 4, filter_defs.len);
            if (start >= end) continue;
            for (filter_defs[start..end]) |filter_def| {
                _ = try self.button(filter_def.id, filter_row, filter_def.label, .{ .set_asset_filter = filter_def.value }, view.asset_kind_filter == filter_def.value, false, .button, true);
            }
        }
        const list_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        const asset_list_height: f32 = @as(f32, @floatFromInt(view.asset_rows.len)) * 44;
        const list = try self.container("asset-list", parent, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = @max(asset_list_height, 1) },
            .flex_direction = .column,
            .overflow = .hidden,
            .flex_shrink = 0,
        }, list_style);
        _ = self.world.remove(list, components.Scroll) catch false;
        for (view.asset_rows, 0..) |row, index| {
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "asset-row-{d}", .{index}) catch continue;
            try self.assetRow(key, list, index, row, .{ .select_asset = row.index });
        }
        if (view.asset_rows.len == 0) {
            _ = try self.text("asset-list-empty", parent, "No assets match this search/filter.", 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }

        _ = try self.text("asset-selected-heading", parent, "SELECTED ASSET", 12, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        var selected_buffer: [420]u8 = undefined;
        const selected_text = if (view.selected_asset >= 0) blk: {
            const status_label: []const u8 = switch (view.selected_asset_status) {
                .ok => "ok",
                .missing => "missing",
                .invalid => "invalid",
            };
            break :blk std.fmt.bufPrint(&selected_buffer, "{s} '{s}' [{s}]\n{s}\n{s}", .{
                view.selected_asset_kind,
                view.selected_asset_name,
                status_label,
                view.selected_asset_path,
                if (view.selected_asset_detail.len > 0) view.selected_asset_detail else "No additional import metadata.",
            }) catch view.selected_asset_name;
        } else "Select an asset to inspect its path, preview, import metadata, and placement actions.";
        _ = try self.text("asset-selected-info", parent, selected_text, 11, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const asset_actions = try self.container("asset-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        const selected_is_script = std.mem.eql(u8, view.selected_asset_kind, "script");
        const selected_is_prefab = std.mem.eql(u8, view.selected_asset_kind, "prefab");
        const selected_is_image = std.mem.eql(u8, view.selected_asset_kind, "texture") or std.mem.eql(u8, view.selected_asset_kind, "tileset");
        const selected_is_placeable = std.mem.eql(u8, view.selected_asset_kind, "mesh") or
            std.mem.eql(u8, view.selected_asset_kind, "model") or
            std.mem.eql(u8, view.selected_asset_kind, "tilemap") or selected_is_script or selected_is_prefab;
        _ = try self.button("btn-asset-place", asset_actions, if (selected_is_script) "Attach Behavior" else "Place", .place_selected_asset, false, view.selected_asset < 0 or view.selected_asset_status != .ok or !selected_is_placeable, .button, true);
        if (selected_is_image) {
            _ = try self.button("btn-asset-edit-image", asset_actions, "Edit", .open_pixel_editor, false, !view.selected_asset_editable, .button, true);
        }
        if (selected_is_prefab) {
            _ = try self.button("btn-asset-edit-source", asset_actions, "Edit Source", .prefab_edit_source, false, view.selected_asset_status != .ok, .button, true);
        }
        _ = try self.button("btn-asset-validate", asset_actions, "Validate Project", .validate_project, false, false, .button, true);
        if (selected_is_image and !view.selected_asset_editable and view.selected_asset_edit_note.len > 0) {
            _ = try self.text("asset-edit-note", parent, view.selected_asset_edit_note, 10.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_shrink = 0,
            }, null);
        }

        _ = try self.text("validation-heading", parent, "PROJECT VALIDATION", 12, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        var summary_buffer: [160]u8 = undefined;
        const summary = if (view.validation_ran)
            std.fmt.bufPrint(&summary_buffer, "{d} error(s), {d} warning(s)", .{ view.validation_errors, view.validation_warnings }) catch "Validation complete"
        else
            "Not run yet. Validate checks assets, scripts, behaviors, references, and hierarchy.";
        _ = try self.text("validation-summary", parent, summary, 11, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (view.validation_rows.len > 0) {
            const issue_list_height: f32 = @as(f32, @floatFromInt(view.validation_rows.len)) * 34;
            const issue_list = try self.container("validation-list", parent, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = issue_list_height },
                .flex_direction = .column,
                .overflow = .hidden,
                .flex_shrink = 0,
            }, list_style);
            _ = self.world.remove(issue_list, components.Scroll) catch false;
            for (view.validation_rows, 0..) |row, index| {
                var key_buffer: [48]u8 = undefined;
                const key = std.fmt.bufPrint(&key_buffer, "validation-row-{d}", .{index}) catch continue;
                var location_buffer: [320]u8 = undefined;
                const location = if (row.node_name.len > 0)
                    std.fmt.bufPrint(&location_buffer, "{s} / {s}: {s}", .{ row.scene_path, row.node_name, row.message }) catch row.message
                else if (row.scene_path.len > 0)
                    std.fmt.bufPrint(&location_buffer, "{s}: {s}", .{ row.scene_path, row.message }) catch row.message
                else
                    row.message;
                var label_buffer: [360]u8 = undefined;
                const label = if (row.severity == .error_issue)
                    std.fmt.bufPrint(&label_buffer, "[ERROR] {s}", .{location}) catch location
                else
                    std.fmt.bufPrint(&label_buffer, "[WARN] {s}", .{location}) catch location;
                const color = if (row.severity == .error_issue)
                    types.Color{ .r = 0.98, .g = 0.48, .b = 0.48, .a = 1 }
                else
                    types.Color{ .r = 0.95, .g = 0.78, .b = 0.38, .a = 1 };
                try self.listRow(key, issue_list, index, 34, label, .{ .resolve_validation_issue = row.index }, false, 0, false, color);
            }
        } else if (view.validation_ran) {
            _ = try self.text("validation-clean", parent, "No validation issues found.", 11, types.Color{ .r = 0.5, .g = 0.9, .b = 0.62, .a = 1 }, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
    }

    fn buildAssetPickerOverlay(self: *Shell, root: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const backdrop = try self.container("asset-picker-backdrop", root, .{
            .position = .absolute,
            .left = .{ .px = 0 },
            .top = .{ .px = 0 },
            .width = .{ .percent = 100 },
            .height = .{ .percent = 100 },
            .flex_direction = .column,
            .align_items = .center,
            .padding = .{ .top = .{ .px = 54 } },
        }, .{
            .background = ui.theme.withAlpha(types.Color{ .r = 0.02, .g = 0.03, .b = 0.05, .a = 1 }, 0.62),
            .border_width = 0,
            .corner_radius = 0,
        });
        const panel = try self.container("asset-picker-panel", backdrop, .{
            .width = .{ .px = 540 },
            .max_width = .{ .percent = 92 },
            .height = .auto,
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = 10 },
                .right = .{ .px = 10 },
                .top = .{ .px = 10 },
                .bottom = .{ .px = 10 },
            },
            .gap = 6,
        }, stylePanel(palette));
        const header = try self.container("asset-picker-header", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 26 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 6,
            .flex_shrink = 0,
        }, null);
        var title_buffer: [80]u8 = undefined;
        const title = std.fmt.bufPrint(&title_buffer, "PICK {s}", .{view.asset_picker_kind.pluralLabel()}) catch "PICK ASSET";
        _ = try self.text("asset-picker-heading", header, title, 12.5, palette.text, .{
            .width = .auto,
            .height = .{ .px = 18 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.button("btn-asset-picker-close", header, "Close", .close_asset_picker, false, false, .button, true);
        const query_row = try self.container("asset-picker-query-row", panel, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.textInputField("asset-picker-query", query_row, view.asset_picker_query, .asset_picker_query, .{
            .width = .auto,
            .height = .{ .px = 24 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 80 },
        });
        _ = try self.button("btn-asset-picker-clear-query", query_row, "Clear", .{ .set_asset_picker_query = makeFixedText("") }, false, view.asset_picker_query.len == 0, .button, true);
        if (view.asset_picker_kind == .script) {
            _ = try self.button("btn-asset-picker-new", query_row, "New Script", .create_asset_from_picker, false, false, .button, true);
        }
        _ = try self.button("btn-asset-picker-clear-field", query_row, "Clear Field", .clear_asset_field, false, false, .button, true);
        const list_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        const list = try self.beginVirtualList(
            "asset-picker-list",
            panel,
            view.picker_asset_rows.len,
            44,
            .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 280 },
                .overflow = .hidden,
                .flex_shrink = 0,
            },
            list_style,
            280,
        );
        var index = list.first;
        while (index < list.last) : (index += 1) {
            const row = view.picker_asset_rows[index];
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "picker-asset-{d}", .{index}) catch continue;
            try self.assetRow(key, list.content, index, row, .{ .pick_asset_from_picker = row.index });
        }
        if (view.picker_asset_rows.len == 0) {
            _ = try self.text("asset-picker-empty", panel, "No matching assets for this field.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 28 },
            }, null);
        }
    }

    fn buildDataPane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const data = view.data_view;
        _ = try self.text("data-heading", parent, "DATA ASSETS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (data.table_names.len == 0) {
            _ = try self.text("data-empty", parent, "No data tables. Add dataschema = name = path and data = name = path entries to loomis.project.", 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        } else {
            var table_index: usize = 0;
            var table_row_index: usize = 0;
            while (table_index < data.table_names.len) : (table_index += 2) {
                var row_key_buffer: [48]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "data-tables-row-{d}", .{table_row_index}) catch continue;
                table_row_index += 1;
                const table_row = try self.container(row_key, parent, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                    .flex_direction = .row,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                const end = @min(table_index + 2, data.table_names.len);
                var button_index = table_index;
                while (button_index < end) : (button_index += 1) {
                    var key_buffer: [48]u8 = undefined;
                    const key = std.fmt.bufPrint(&key_buffer, "data-table-{d}", .{button_index}) catch continue;
                    const table_name = data.table_names[button_index];
                    const selected = std.mem.eql(u8, table_name, data.active_table);
                    _ = try self.button(key, table_row, table_name, .{ .select_data_table = @intCast(button_index) }, selected, false, .button, true);
                }
            }
            var info_buffer: [520]u8 = undefined;
            const info = std.fmt.bufPrint(&info_buffer, "Table: {s} ({s}) [{s}]{s}{s}\nSchema: {s} [{s}]{s}", .{
                data.active_table,
                data.table_path,
                data.table_status,
                if (data.table_diagnostic.len > 0) " - " else "",
                data.table_diagnostic,
                if (data.schema_name.len > 0) data.schema_name else "(missing)",
                data.schema_status,
                if (data.schema_diagnostic.len > 0) data.schema_diagnostic else "",
            }) catch data.active_table;
            _ = try self.text("data-table-info", parent, info, 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);

            const search_row = try self.container("data-search-row", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.textInputField("data-record-search", search_row, data.query, .data_search, .{
                .width = .auto,
                .height = .{ .px = 22 },
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
                .min_width = .{ .px = 50 },
            });
            _ = try self.button("btn-data-clear-search", search_row, "Clear", .clear_data_search, false, data.query.len == 0, .button, true);

            const list_style = components.Style{
                .background = palette.input_background,
                .border = palette.input_border,
                .border_width = 1,
                .corner_radius = palette.radius_small,
            };
            const record_list = try self.beginVirtualList(
                "data-record-list",
                parent,
                data.records.len,
                26,
                .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 146 },
                    .overflow = .hidden,
                    .flex_shrink = 0,
                },
                list_style,
                146,
            );
            var record_index = record_list.first;
            while (record_index < record_list.last) : (record_index += 1) {
                const row = data.records[record_index];
                var key_buffer: [48]u8 = undefined;
                const key = std.fmt.bufPrint(&key_buffer, "data-record-row-{d}", .{record_index}) catch continue;
                var label_buffer: [260]u8 = undefined;
                const label = if (row.summary.len > 0)
                    std.fmt.bufPrint(&label_buffer, "{s} | {s}", .{ row.id, row.summary }) catch row.id
                else
                    row.id;
                const color = if (row.selected) palette.text else palette.muted_text;
                try self.listRow(key, record_list.content, record_index, record_list.row_height, label, .{ .select_data_record = row.index }, row.selected, 0, false, color);
            }
            if (data.records.len == 0) {
                _ = try self.text("data-records-empty", parent, "No records match this search.", 11, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
            if (data.selected_record_id.len > 0) {
                var record_heading_buffer: [180]u8 = undefined;
                const record_heading = std.fmt.bufPrint(&record_heading_buffer, "RECORD: {s}", .{data.selected_record_id}) catch "RECORD";
                _ = try self.text("data-record-heading", parent, record_heading, 12, palette.text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
                if (data.fields.len == 0) {
                    _ = try self.text("data-record-no-fields", parent, "This record has no fields and the schema has none.", 11, palette.muted_text, .{
                        .width = .{ .percent = 100 },
                        .height = .auto,
                    }, null);
                }
                for (data.fields) |field| {
                    var label_buffer: [180]u8 = undefined;
                    const label = if (field.removed)
                        std.fmt.bufPrint(&label_buffer, "{s} (removed)", .{field.label}) catch field.label
                    else if (field.invalid)
                        std.fmt.bufPrint(&label_buffer, "{s} (invalid)", .{field.label}) catch field.label
                    else
                        field.label;
                    var key_buffer: [48]u8 = undefined;
                    const key = std.fmt.bufPrint(&key_buffer, "data-field-{d}", .{field.index}) catch continue;
                    try self.fieldRow(key, parent, label, field.value, .{ .data_field = field.index }, 112);
                }
                const record_actions = try self.container("data-record-actions", parent, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                    .flex_direction = .row,
                    .align_items = .center,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                _ = try self.textInputField("data-new-record", record_actions, data.new_record_id, .data_new_record_id, .{
                    .width = .auto,
                    .height = .{ .px = 22 },
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .min_width = .{ .px = 50 },
                });
                _ = try self.button("btn-data-add-record", record_actions, "Add", .add_data_record, false, false, .button, true);
                _ = try self.button("btn-data-delete-record", record_actions, "Delete", .delete_data_record, false, false, .button, true);
            } else {
                _ = try self.text("data-select-record-hint", parent, "Select a record to edit its fields.", 11, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
                const record_actions = try self.container("data-record-actions-empty", parent, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                    .flex_direction = .row,
                    .align_items = .center,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                _ = try self.textInputField("data-new-record", record_actions, data.new_record_id, .data_new_record_id, .{
                    .width = .auto,
                    .height = .{ .px = 22 },
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .min_width = .{ .px = 50 },
                });
                _ = try self.button("btn-data-add-record", record_actions, "Add", .add_data_record, false, false, .button, true);
                _ = try self.button("btn-data-delete-record", record_actions, "Delete", .delete_data_record, false, true, .button, true);
            }
        }

        _ = try self.text("animations-heading", parent, "2D ANIMATION CLIPS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        {
            var anim_index: usize = 0;
            while (anim_index < data.animation_names.len) : (anim_index += 2) {
                var row_key_buffer: [48]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "animation-row-{d}", .{anim_index / 2}) catch continue;
                const anim_row = try self.container(row_key, parent, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                    .flex_direction = .row,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                const end = @min(anim_index + 2, data.animation_names.len);
                var button_index = anim_index;
                while (button_index < end) : (button_index += 1) {
                    var key_buffer: [48]u8 = undefined;
                    const key = std.fmt.bufPrint(&key_buffer, "animation-{d}", .{button_index}) catch continue;
                    const anim_name = data.animation_names[button_index];
                    const selected = std.mem.eql(u8, anim_name, data.active_animation);
                    _ = try self.button(key, anim_row, anim_name, .{ .select_animation = @intCast(button_index) }, selected, false, .button, true);
                }
            }
            const anim_actions = try self.container("animation-actions", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.textInputField("animation-new-name", anim_actions, data.animation_new_name, .animation_new_name, .{
                .width = .auto,
                .height = .{ .px = 22 },
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
                .min_width = .{ .px = 50 },
            });
            _ = try self.button("btn-animation-add", anim_actions, "New", .add_animation_clip, false, false, .button, true);
            _ = try self.button("btn-animation-delete", anim_actions, "Delete", .delete_animation_clip, false, data.active_animation.len == 0, .button, true);
            if (data.active_animation.len > 0) {
                var info_buffer: [360]u8 = undefined;
                const info = std.fmt.bufPrint(&info_buffer, "Clip: {s} [{s}] {s} {s}s{s}{s}", .{
                    data.active_animation,
                    data.animation_status,
                    data.animation_kind,
                    data.animation_duration,
                    if (data.animation_diagnostic.len > 0) " - " else "",
                    data.animation_diagnostic,
                }) catch data.active_animation;
                _ = try self.text("animation-info", parent, info, 11, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
                if (std.mem.eql(u8, data.animation_kind, "sprite")) {
                    try self.fieldRow("animation-sheet", parent, "Sheet (cols, rows)", data.animation_sheet, .animation_sheet, 112);
                    _ = try self.button("btn-animation-cells", parent, if (data.animation_use_cells) "Explicit cells: On" else "Explicit cells: Off", .toggle_animation_cell_layout, data.animation_use_cells, false, .button, true);
                    if (data.animation_use_cells) {
                        var size_buffer: [64]u8 = undefined;
                        const size_text = std.fmt.bufPrint(&size_buffer, "Texture: {s}", .{data.animation_sheet_size}) catch data.animation_sheet_size;
                        _ = try self.text("animation-sheet-size", parent, size_text, 11, palette.muted_text, .{
                            .width = .{ .percent = 100 },
                            .height = .auto,
                        }, null);
                        try self.fieldRow("animation-cell-origin", parent, "Cell origin (x, y)", data.animation_cell_origin, .animation_cell_origin, 112);
                        try self.fieldRow("animation-cell-size", parent, "Cell size (w, h)", data.animation_cell_size, .animation_cell_size, 112);
                        try self.fieldRow("animation-cell-gap", parent, "Cell gap", data.animation_cell_gap, .animation_cell_gap, 112);
                        if (data.animation_layout_diagnostic.len > 0) {
                            _ = try self.text("animation-layout-diagnostic", parent, data.animation_layout_diagnostic, 11, palette.muted_text, .{
                                .width = .{ .percent = 100 },
                                .height = .auto,
                            }, null);
                        }
                    }
                    try self.fieldRow("animation-fps", parent, "FPS", data.animation_fps, .animation_fps, 112);
                    try self.fieldRow("animation-target", parent, "Target", data.animation_target, .animation_target, 112);
                    try self.fieldRow("animation-texture", parent, "Preview texture", data.animation_texture, .animation_texture, 112);
                    const loop_row = try self.container("animation-loop-row", parent, .{
                        .width = .{ .percent = 100 },
                        .height = .auto,
                        .flex_direction = .row,
                        .align_items = .center,
                        .gap = 4,
                        .flex_shrink = 0,
                    }, null);
                    _ = try self.button("btn-animation-loop", loop_row, if (data.animation_loop) "Loop: On" else "Loop: Once", .toggle_animation_loop, data.animation_loop, false, .button, true);
                    _ = try self.button("btn-animation-add-frame", loop_row, "+ Frame", .add_animation_frame, false, false, .button, true);
                    if (data.animation_timeline.len > 0) {
                        _ = try self.text("animation-timeline", parent, data.animation_timeline, 11, palette.muted_text, .{
                            .width = .{ .percent = 100 },
                            .height = .auto,
                        }, null);
                    }
                    for (data.animation_frames) |frame| {
                        var frame_key_buffer: [64]u8 = undefined;
                        const frame_key = std.fmt.bufPrint(&frame_key_buffer, "animation-frame-{d}", .{frame.index}) catch continue;
                        const frame_row = try self.container(frame_key, parent, .{
                            .width = .{ .percent = 100 },
                            .height = .{ .px = 26 },
                            .flex_direction = .row,
                            .align_items = .center,
                            .gap = 4,
                            .flex_shrink = 0,
                        }, null);
                        var frame_label_buffer: [32]u8 = undefined;
                        const frame_label = std.fmt.bufPrint(&frame_label_buffer, "F{d} cell", .{frame.index + 1}) catch "cell";
                        _ = try self.text(std.fmt.bufPrint(&frame_key_buffer, "animation-frame-{d}-label", .{frame.index}) catch "animation-frame-label", frame_row, frame_label, 11, palette.muted_text, .{
                            .width = .{ .px = 62 },
                            .height = .{ .px = 18 },
                        }, null);
                        _ = try self.textInputField(std.fmt.bufPrint(&frame_key_buffer, "animation-frame-{d}-cell", .{frame.index}) catch "animation-frame-cell", frame_row, frame.cell, .{ .animation_frame_cell = frame.index }, .{
                            .width = .auto,
                            .height = .{ .px = 22 },
                            .flex_grow = 1,
                            .flex_basis = .{ .px = 0 },
                            .min_width = .{ .px = 30 },
                        });
                        var hold_key_buffer: [64]u8 = undefined;
                        const hold_key = std.fmt.bufPrint(&hold_key_buffer, "animation-frame-{d}-hold", .{frame.index}) catch continue;
                        _ = try self.textInputField(hold_key, frame_row, frame.hold, .{ .animation_frame_hold = frame.index }, .{
                            .width = .{ .px = 64 },
                            .height = .{ .px = 22 },
                        });
                        _ = try self.button(std.fmt.bufPrint(&frame_key_buffer, "animation-frame-{d}-delete", .{frame.index}) catch "animation-frame-delete", frame_row, "X", .{ .delete_animation_frame = frame.index }, false, false, .button, true);
                    }
                }
            }
        }

        _ = try self.text("input-actions-heading", parent, "INPUT ACTIONS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        {
            if (data.input_actions.len == 0) {
                _ = try self.text("input-actions-empty", parent, "No input actions. Add input_action = name = key1, key2 entries.", 11, palette.muted_text, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
            for (data.input_actions) |action| {
                var row_key_buffer: [64]u8 = undefined;
                const row_key = std.fmt.bufPrint(&row_key_buffer, "input-action-row-{d}", .{action.index}) catch continue;
                const action_row = try self.container(row_key, parent, .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 26 },
                    .flex_direction = .row,
                    .align_items = .center,
                    .gap = 4,
                    .flex_shrink = 0,
                }, null);
                _ = try self.text(std.fmt.bufPrint(&row_key_buffer, "input-action-name-{d}", .{action.index}) catch "input-action-name", action_row, action.name, 11, palette.text, .{
                    .width = .{ .px = 86 },
                    .height = .{ .px = 18 },
                }, null);
                var keys_key_buffer: [64]u8 = undefined;
                const keys_key = std.fmt.bufPrint(&keys_key_buffer, "input-action-keys-{d}", .{action.index}) catch continue;
                _ = try self.textInputField(keys_key, action_row, action.keys, .{ .input_action_keys = action.index }, .{
                    .width = .auto,
                    .height = .{ .px = 22 },
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .min_width = .{ .px = 50 },
                });
                _ = try self.button(std.fmt.bufPrint(&keys_key_buffer, "btn-input-action-delete-{d}", .{action.index}) catch "btn-input-action-delete", action_row, "X", .{ .delete_input_action = action.index }, false, false, .button, true);
            }
            const input_add_row = try self.container("input-action-add-row", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.textInputField("input-new-name", input_add_row, data.input_new_name, .input_new_name, .{
                .width = .auto,
                .height = .{ .px = 22 },
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
                .min_width = .{ .px = 40 },
            });
            _ = try self.textInputField("input-new-keys", input_add_row, data.input_new_keys, .input_new_keys, .{
                .width = .auto,
                .height = .{ .px = 22 },
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
                .min_width = .{ .px = 40 },
            });
            _ = try self.button("btn-input-action-add", input_add_row, "Add", .add_input_action, false, false, .button, true);
        }

        _ = try self.text("scenarios-heading", parent, "PROJECT SCENARIOS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        if (view.scenario_rows.len == 0) {
            _ = try self.text("scenarios-empty", parent, "No project scenarios. Add scenario = name = path entries to loomis.project.", 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        } else {
            for (view.scenario_rows) |row| {
                var key_buffer: [48]u8 = undefined;
                const key = std.fmt.bufPrint(&key_buffer, "scenario-row-{d}", .{row.index}) catch continue;
                var label_buffer: [220]u8 = undefined;
                const label = std.fmt.bufPrint(&label_buffer, "{s} - {s} [{s}]", .{ row.name, row.scene, row.status }) catch row.name;
                _ = try self.button(key, parent, label, .{ .select_scenario = row.index }, row.selected, false, .button, true);
            }
            const scenario_actions = try self.container("scenario-actions", parent, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("btn-run-scenarios", scenario_actions, "Run All", .run_all_scenarios, false, false, .button, true);
            _ = try self.button("btn-run-scenario", scenario_actions, "Run Selected", .{ .run_scenario = view.scenario_selected }, false, false, .button, true);
            if (view.scenario_ran) {
                var status_buffer: [96]u8 = undefined;
                const status_text = std.fmt.bufPrint(&status_buffer, "Project scenarios: {d} passed, {d} failed", .{ view.scenario_passed, view.scenario_failed }) catch "Project scenarios";
                const color = if (view.scenario_failed > 0) types.Color{ .r = 0.98, .g = 0.48, .b = 0.48, .a = 1 } else types.Color{ .r = 0.5, .g = 0.9, .b = 0.62, .a = 1 };
                _ = try self.text("scenario-status", parent, status_text, 11.5, color, .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                }, null);
            }
        }
        if (view.scenario_report.len > 0) {
            _ = try self.text("scenario-report", parent, view.scenario_report, 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
    }

    fn buildDataPickerOverlay(self: *Shell, root: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const backdrop = try self.container("data-picker-backdrop", root, .{
            .position = .absolute,
            .left = .{ .px = 0 },
            .top = .{ .px = 0 },
            .width = .{ .percent = 100 },
            .height = .{ .percent = 100 },
            .flex_direction = .column,
            .align_items = .center,
            .padding = .{ .top = .{ .px = 54 } },
        }, .{
            .background = ui.theme.withAlpha(types.Color{ .r = 0.02, .g = 0.03, .b = 0.05, .a = 1 }, 0.62),
            .border_width = 0,
            .corner_radius = 0,
        });
        const panel = try self.container("data-picker-panel", backdrop, .{
            .width = .{ .px = 540 },
            .max_width = .{ .percent = 92 },
            .height = .auto,
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = 10 },
                .right = .{ .px = 10 },
                .top = .{ .px = 10 },
                .bottom = .{ .px = 10 },
            },
            .gap = 6,
        }, stylePanel(palette));
        const header = try self.container("data-picker-header", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 26 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 6,
            .flex_shrink = 0,
        }, null);
        var title_buffer: [120]u8 = undefined;
        const title = std.fmt.bufPrint(&title_buffer, "PICK DATA RECORD ({s})", .{view.data_picker_schema}) catch "PICK DATA RECORD";
        _ = try self.text("data-picker-heading", header, title, 12.5, palette.text, .{
            .width = .auto,
            .height = .{ .px = 18 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.button("btn-data-picker-close", header, "Close", .close_data_picker, false, false, .button, true);
        const query_row = try self.container("data-picker-query-row", panel, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.textInputField("data-picker-query", query_row, view.data_picker_query, .data_picker_query, .{
            .width = .auto,
            .height = .{ .px = 24 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 80 },
        });
        _ = try self.button("btn-data-picker-clear-query", query_row, "Clear", .{ .set_data_picker_query = makeFixedText("") }, false, view.data_picker_query.len == 0, .button, true);
        _ = try self.button("btn-data-picker-clear-field", query_row, "Clear Field", .clear_data_picker_field, false, false, .button, true);
        const list_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        const list = try self.beginVirtualList(
            "data-picker-list",
            panel,
            view.data_picker_rows.len,
            44,
            .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 260 },
                .overflow = .hidden,
                .flex_shrink = 0,
            },
            list_style,
            260,
        );
        var index = list.first;
        while (index < list.last) : (index += 1) {
            const row = view.data_picker_rows[index];
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "data-picker-row-{d}", .{index}) catch continue;
            var label_buffer: [260]u8 = undefined;
            const label = std.fmt.bufPrint(&label_buffer, "{s} [{s}] {s}", .{ row.record_id, row.table_name, row.summary }) catch row.record_id;
            try self.listRow(key, list.content, index, list.row_height, label, .{ .pick_data_record = row.index }, false, 0, false, palette.muted_text);
        }
        if (view.data_picker_rows.len == 0) {
            _ = try self.text("data-picker-empty", panel, "No records match this schema/search.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 28 },
            }, null);
        }
    }

    fn buildScriptsPane(self: *Shell, parent: Entity, view: View) !void {
        const palette = &ui.theme.default;
        _ = try self.text("pane-scripts-create-heading", parent, "CREATE SCRIPT", 12, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const create_row = try self.container("script-create-row", parent, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 28 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.textInputField("inp-new-script-name", create_row, self.new_script_name.slice(), .new_script_name, .{
            .width = .auto,
            .height = .{ .px = 22 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        });
        _ = try self.button("btn-new-script", create_row, "New", .create_script, false, false, .button, true);

        _ = try self.text("pane-scripts-heading", parent, "PROJECT SCRIPTS", 12.5, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const list_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        const list = try self.beginVirtualList(
            "script-list",
            parent,
            view.scripts.len,
            24,
            .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 150 },
                .overflow = .hidden,
                .flex_shrink = 0,
            },
            list_style,
            150,
        );
        var index = list.first;
        while (index < list.last) : (index += 1) {
            const row = view.scripts[index];
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "script-row-{d}", .{index}) catch continue;
            var label_buffer: [192]u8 = undefined;
            const label = std.fmt.bufPrint(&label_buffer, "{s}{s}", .{ row.name, if (row.ok) "" else " [error]" }) catch row.name;
            const color = if (!row.ok) types.Color{ .r = 0.98, .g = 0.48, .b = 0.48, .a = 1 } else if (row.selected) palette.text else palette.muted_text;
            try self.listRow(key, list.content, index, list.row_height, label, .{ .select_script = row.index }, row.selected, 0, false, color);
        }
        const actions = try self.container("script-actions", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-script-code", actions, "Code", .open_script_editor, false, false, .button, true);
        _ = try self.button("btn-script-reload", actions, "Reload", .reload_script, false, false, .button, true);
        _ = try self.button("btn-generate-typings", actions, "Typings", .generate_typings, false, false, .button, true);
        const actions_secondary = try self.container("script-actions-secondary", parent, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-script-ide", actions_secondary, "Open in IDE", .open_script_ide, false, false, .button, true);
        _ = try self.button("btn-script-copy-path", actions_secondary, "Copy Path", .copy_script_path, false, false, .button, true);
        var info_buffer: [300]u8 = undefined;
        const info = std.fmt.bufPrint(&info_buffer, "Script: {s}  ({s})\nPath: {s}\nDiagnostic: {s}\nTyping: {s}\nSource: {s}", .{
            if (view.selected_script_name.len > 0) view.selected_script_name else "(none)",
            if (view.selected_script_diagnostic.len > 0) "error" else "ok",
            view.selected_script_path,
            if (view.selected_script_diagnostic.len > 0) view.selected_script_diagnostic else "OK",
            view.typing_status,
            view.selected_script_source,
        }) catch "";
        if (view.scripts.len == 0) {
            _ = try self.text("scripts-empty", parent, "No project scripts loaded.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        _ = try self.text("pane-scripts-info", parent, info, 11.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
    }

    fn buildScenePanel(self: *Shell, body: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const panel = try self.container("scene-panel", body, .{
            .width = .{ .px = view.left_panel_width },
            .height = .{ .percent = 100 },
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = 8 },
                .right = .{ .px = 8 },
                .top = .{ .px = 8 },
                .bottom = .{ .px = 8 },
            },
            .gap = 4,
            .flex_shrink = 0,
            .visible = !view.mobile and !view.fullscreen,
        }, stylePanel(palette));
        try self.buildSceneContent(panel, view);
    }

    fn buildSceneContent(self: *Shell, panel: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const heading_row = try self.container("scene-heading-row", panel, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.text("scene-heading", heading_row, "SCENE GRAPH", 13, palette.text, .{
            .width = .auto,
            .height = .auto,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.button("btn-multi-select", heading_row, "Multi", .toggle_multi_select, view.multi_select, false, .button, true);
        const filter_row = try self.container("scene-filter-row", panel, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.textInputField("scene-filter", filter_row, view.tree_filter, .tree_filter, .{
            .width = .auto,
            .height = .{ .px = 22 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 50 },
        });
        _ = try self.button("btn-clear-scene-filter", filter_row, "Clear", .clear_tree_filter, false, view.tree_filter.len == 0, .button, true);
        const list_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        const scene_list = try self.beginVirtualList(
            "scene-list",
            panel,
            view.nodes.len,
            22,
            if (view.mobile)
                .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 240 },
                    .overflow = .hidden,
                    .flex_shrink = 0,
                }
            else
                .{
                    .width = .{ .percent = 100 },
                    .height = .auto,
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .min_height = .{ .px = 80 },
                    .overflow = .hidden,
                },
            list_style,
            @max(self.last_viewport.height - 260, 120),
        );
        var index = scene_list.first;
        while (index < scene_list.last) : (index += 1) {
            const row = view.nodes[index];
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "node-row-{d}", .{index}) catch continue;
            var label_buffer: [160]u8 = undefined;
            const label = std.fmt.bufPrint(&label_buffer, "{s}{s}{s}", .{
                row.name,
                if (row.visible) "" else " [hidden]",
                if (row.locked) " [locked]" else "",
            }) catch row.name;
            const color = if (row.selected) palette.text else palette.muted_text;
            const row_action: Action = if (row.prefab_child) .{ .select_prefab_row = row.prefab_target } else .{ .select_node = row.index };
            try self.listRow(key, scene_list.content, index, scene_list.row_height, label, row_action, row.selected, row.depth, true, color);
        }
        if (view.nodes.len == 0) {
            _ = try self.text("scene-filter-empty", panel, if (view.tree_filter.len > 0) "No nodes match the filter." else "No nodes in this scene.", 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }

        _ = try self.text("definitions-heading", panel, "DEFINITIONS", 13, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        const definition_list = try self.beginVirtualList(
            "definition-list",
            panel,
            view.definitions.len,
            22,
            .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 110 },
                .overflow = .hidden,
                .flex_shrink = 0,
            },
            list_style,
            110,
        );
        index = definition_list.first;
        while (index < definition_list.last) : (index += 1) {
            const row = view.definitions[index];
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "definition-row-{d}", .{index}) catch continue;
            var label_buffer: [192]u8 = undefined;
            const label = if (row.summary.len > 0)
                std.fmt.bufPrint(&label_buffer, "{s} - {s}", .{ row.name, row.summary }) catch row.name
            else
                row.name;
            try self.listRow(key, definition_list.content, index, definition_list.row_height, label, null, false, 0, false, palette.muted_text);
        }

        const actions = try self.container("scene-actions", panel, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .column,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        const actions_row_a = try self.container("scene-actions-a", actions, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 28 },
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-new-scene-2d", actions_row_a, "New 2D", .new_scene_2d, false, false, .button, true);
        _ = try self.button("btn-add-cube", actions_row_a, "+ Cube", .add_node, false, false, .button, true);
        _ = try self.button("btn-add-terrain", actions_row_a, "+ Terrain", .add_terrain, false, false, .button, true);
        const actions_row_b = try self.container("scene-actions-b", actions, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 28 },
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-add-sdf", actions_row_b, "+ SDF", .add_sdf, false, false, .button, true);
        _ = try self.button("btn-add-voxel", actions_row_b, "+ Voxel", .add_voxel, false, false, .button, true);
        _ = try self.button("btn-add-tilemap", actions_row_b, "+ Tile", .add_tilemap, false, false, .button, true);
        const actions_row_c = try self.container("scene-actions-c", actions, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 28 },
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-duplicate-node", actions_row_c, "Duplicate", .duplicate_node, false, !view.inspector.has_selection, .button, true);
        _ = try self.button("btn-delete-node", actions_row_c, "Delete", .remove_node, false, !view.inspector.has_selection, .button, true);
        const actions_row_d = try self.container("scene-actions-d", actions, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 28 },
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-node-copy", actions_row_d, "Copy", .copy_nodes, false, !view.inspector.has_selection, .button, true);
        _ = try self.button("btn-node-cut", actions_row_d, "Cut", .cut_nodes, false, !view.inspector.has_selection, .button, true);
        _ = try self.button("btn-node-paste", actions_row_d, "Paste", .paste_nodes, false, view.clipboard_count == 0, .button, true);
        const actions_row_e = try self.container("scene-actions-e", actions, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 28 },
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-node-up", actions_row_e, "Up", .move_node_up, false, !view.inspector.has_selection, .button, true);
        _ = try self.button("btn-node-down", actions_row_e, "Down", .move_node_down, false, !view.inspector.has_selection, .button, true);
        _ = try self.button("btn-node-outdent", actions_row_e, "Out", .outdent_node, false, !view.inspector.has_selection, .button, true);
        const actions_row_f = try self.container("scene-actions-f", actions, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 28 },
            .flex_direction = .row,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.button("btn-node-visible", actions_row_f, if (view.inspector.visible) "Hide" else "Show", .toggle_visible, false, !view.inspector.has_selection, .button, true);
        _ = try self.button("btn-node-lock", actions_row_f, if (view.inspector.locked) "Unlock" else "Lock", .toggle_lock, view.inspector.locked, false, .button, true);
        if (view.nodes.len == 0) {
            _ = try self.text("scene-empty", panel, "No scene nodes. Use +Cube or +Terrain to start.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
        if (view.definitions.len == 0) {
            _ = try self.text("definitions-empty", panel, "No parametric definitions registered.", 11, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
        }
    }

    fn buildPaletteOverlay(self: *Shell, root: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const backdrop = try self.container("palette-backdrop", root, .{
            .position = .absolute,
            .left = .{ .px = 0 },
            .top = .{ .px = 0 },
            .width = .{ .percent = 100 },
            .height = .{ .percent = 100 },
            .flex_direction = .column,
            .align_items = .center,
            .padding = .{ .top = .{ .px = 54 } },
        }, .{
            .background = ui.theme.withAlpha(types.Color{ .r = 0.02, .g = 0.03, .b = 0.05, .a = 1 }, 0.62),
            .border_width = 0,
            .corner_radius = 0,
        });
        const panel = try self.container("palette-panel", backdrop, .{
            .width = .{ .px = 520 },
            .max_width = .{ .percent = 92 },
            .height = .auto,
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = 10 },
                .right = .{ .px = 10 },
                .top = .{ .px = 10 },
                .bottom = .{ .px = 10 },
            },
            .gap = 6,
        }, stylePanel(palette));
        const header = try self.container("palette-header", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 26 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 6,
            .flex_shrink = 0,
        }, null);
        _ = try self.text("palette-heading", header, "COMMAND PALETTE", 12.5, palette.text, .{
            .width = .auto,
            .height = .{ .px = 18 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.button("btn-palette-shortcuts", header, "Shortcuts", .toggle_shortcuts, view.shortcuts_open, false, .button, true);
        _ = try self.button("btn-palette-close", header, "Close", .close_command_palette, false, false, .button, true);
        const query_row = try self.container("palette-query-row", panel, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        _ = try self.textInputField("palette-query", query_row, view.command_palette_query, .palette_query, .{
            .width = .auto,
            .height = .{ .px = 24 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 80 },
        });
        _ = try self.button("btn-palette-clear", query_row, "Clear", .{ .set_palette_query = makeFixedText("") }, false, view.command_palette_query.len == 0, .button, true);

        var filtered: [palette_entries.len]PaletteEntry = undefined;
        var filtered_count: usize = 0;
        for (palette_entries) |entry| {
            if (!paletteEntryMatches(entry, view.command_palette_query)) continue;
            filtered[filtered_count] = entry;
            filtered_count += 1;
        }
        if (filtered_count == 0) {
            _ = try self.text("palette-empty", panel, "No matching commands.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 28 },
            }, null);
            return;
        }
        const list_style = components.Style{
            .background = palette.input_background,
            .border = palette.input_border,
            .border_width = 1,
            .corner_radius = palette.radius_small,
        };
        const list = try self.beginVirtualList(
            "palette-list",
            panel,
            filtered_count,
            24,
            .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 264 },
                .overflow = .hidden,
                .flex_shrink = 0,
            },
            list_style,
            264,
        );
        var index = list.first;
        while (index < list.last) : (index += 1) {
            const entry = filtered[index];
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "palette-command-{d}", .{index}) catch continue;
            var label_buffer: [192]u8 = undefined;
            const label = if (entry.shortcut.len > 0)
                std.fmt.bufPrint(&label_buffer, "{s}    [{s}]", .{ entry.label, entry.shortcut }) catch entry.label
            else
                entry.label;
            try self.listRow(key, list.content, index, list.row_height, label, .{ .run_palette_command = entry.command }, false, 0, false, palette.text);
        }
    }

    fn buildShortcutsOverlay(self: *Shell, root: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const backdrop = try self.container("shortcuts-backdrop", root, .{
            .position = .absolute,
            .left = .{ .px = 0 },
            .top = .{ .px = 0 },
            .width = .{ .percent = 100 },
            .height = .{ .percent = 100 },
            .flex_direction = .column,
            .align_items = .center,
            .padding = .{ .top = .{ .px = 80 } },
        }, .{
            .background = ui.theme.withAlpha(types.Color{ .r = 0.02, .g = 0.03, .b = 0.05, .a = 1 }, 0.62),
            .border_width = 0,
            .corner_radius = 0,
        });
        const panel = try self.container("shortcuts-panel", backdrop, .{
            .width = .{ .px = 520 },
            .max_width = .{ .percent = 92 },
            .height = .auto,
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = 12 },
                .right = .{ .px = 12 },
                .top = .{ .px = 10 },
                .bottom = .{ .px = 12 },
            },
            .gap = 6,
        }, stylePanel(palette));
        const header = try self.container("shortcuts-header", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 26 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 6,
            .flex_shrink = 0,
        }, null);
        _ = try self.text("shortcuts-heading", header, "SHORTCUT REFERENCE", 12.5, palette.text, .{
            .width = .auto,
            .height = .{ .px = 18 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.button("btn-palette-open", header, "Commands", .toggle_command_palette, view.command_palette_open, false, .button, true);
        _ = try self.button("btn-shortcuts-close", header, "Close", .close_shortcuts, false, false, .button, true);
        for (shortcut_rows, 0..) |row, row_index| {
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "shortcut-row-{d}", .{row_index}) catch continue;
            const row_entity = try self.container(key, panel, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 22 },
                .flex_direction = .row,
                .align_items = .center,
                .gap = 8,
                .flex_shrink = 0,
            }, null);
            var keys_key_buffer: [64]u8 = undefined;
            const keys_key = std.fmt.bufPrint(&keys_key_buffer, "{s}-keys", .{key}) catch continue;
            _ = try self.text(keys_key, row_entity, row.keys, 11.5, palette.accent, .{
                .width = .{ .px = 198 },
                .height = .{ .px = 18 },
                .flex_shrink = 0,
            }, null);
            var action_key_buffer: [64]u8 = undefined;
            const action_key = std.fmt.bufPrint(&action_key_buffer, "{s}-action", .{key}) catch continue;
            _ = try self.text(action_key, row_entity, row.action, 11.5, palette.text, .{
                .width = .auto,
                .height = .{ .px = 18 },
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
            }, null);
        }
        _ = try self.text("shortcuts-note", panel, "Shortcuts are ignored while a text field is focused. On touch, use the Tools and File panels.", 11, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
    }

    fn pixelColor(color: [4]u8) types.Color {
        return .{
            .r = @as(f32, @floatFromInt(color[0])) / 255.0,
            .g = @as(f32, @floatFromInt(color[1])) / 255.0,
            .b = @as(f32, @floatFromInt(color[2])) / 255.0,
            .a = @as(f32, @floatFromInt(color[3])) / 255.0,
        };
    }

    fn buildPixelEditor(self: *Shell, root: Entity, view: View) !void {
        const pixel = view.pixel_editor;
        const palette = &ui.theme.default;
        const panel_style = stylePanel(palette);

        const topbar = try self.container("pixel-topbar", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 42 },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{ .left = .{ .px = 8 }, .right = .{ .px = 8 }, .top = .{ .px = 5 }, .bottom = .{ .px = 5 } },
            .gap = 5,
            .flex_shrink = 0,
        }, panel_style);
        _ = try self.button("btn-pixel-close", topbar, "Close", .pixel_editor_close, false, false, .button, true);
        var title_buffer: [192]u8 = undefined;
        const title = if (pixel.source_name.len > 0)
            std.fmt.bufPrint(&title_buffer, "{s} [{d}x{d}] - {s}{s}", .{
                pixel.asset_name,
                pixel.width,
                pixel.height,
                pixel.source_name,
                if (pixel.dirty) " *" else "",
            }) catch pixel.asset_name
        else
            std.fmt.bufPrint(&title_buffer, "{s}{s}", .{ pixel.asset_name, if (pixel.dirty) " *" else "" }) catch pixel.asset_name;
        _ = try self.text("pixel-title", topbar, title, 13.5, palette.text, .{
            .width = .auto,
            .height = .{ .px = 22 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 20 },
        }, null);
        _ = try self.button("btn-pixel-undo", topbar, "Undo", .pixel_editor_undo, false, !pixel.can_undo, .button, true);
        _ = try self.button("btn-pixel-redo", topbar, "Redo", .pixel_editor_redo, false, !pixel.can_redo, .button, true);
        _ = try self.button("btn-pixel-save", topbar, "Save", .pixel_editor_save, false, !pixel.dirty, .button, true);

        // The canvas region is intentionally transparent: the runtime draws the
        // checkerboard, image, and pixel/tile grids directly beneath this UI layer.
        const workspace = try self.container("pixel-workspace", root, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_height = .{ .px = 80 },
            .padding = .{
                .left = .{ .px = 6 },
                .right = .{ .px = 6 },
                .top = .{ .px = 6 },
                .bottom = .{ .px = 6 },
            },
            .overflow = .hidden,
        }, null);
        _ = try self.container("pixel-canvas-region", workspace, .{
            .width = .{ .percent = 100 },
            .height = .{ .percent = 100 },
        }, null);

        const info = try self.container("pixel-info", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 30 },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{ .left = .{ .px = 8 }, .right = .{ .px = 8 } },
            .gap = 5,
            .flex_shrink = 0,
        }, null);
        const current_swatch = try self.container("pixel-current-color", info, .{
            .width = .{ .px = 22 },
            .height = .{ .px = 22 },
            .flex_shrink = 0,
        }, .{
            .background = pixelColor(pixel.color),
            .border = types.Color{ .r = 1, .g = 1, .b = 1, .a = 0.8 },
            .border_width = 1,
            .corner_radius = 3,
        });
        _ = current_swatch;
        var info_buffer: [160]u8 = undefined;
        const info_text = if (pixel.status.len > 0)
            pixel.status
        else
            std.fmt.bufPrint(&info_buffer, "{d}x{d} | {s} | {d}%", .{ pixel.width, pixel.height, if (pixel.tile_grid and pixel.grid_visible) "tile grid" else "pixels", pixel.zoom_percent }) catch "";
        _ = try self.text("pixel-status", info, info_text, 11, palette.muted_text, .{
            .width = .auto,
            .height = .{ .px = 18 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.button("btn-pixel-zoom-out", info, "-", .{ .pixel_editor_zoom = -1 }, false, false, .button, true);
        var zoom_buffer: [32]u8 = undefined;
        const zoom_text = std.fmt.bufPrint(&zoom_buffer, "{d}%", .{pixel.zoom_percent}) catch "100%";
        _ = try self.text("pixel-zoom-label", info, zoom_text, 11, palette.text, .{
            .width = .{ .px = 42 },
            .height = .{ .px = 18 },
        }, null);
        _ = try self.button("btn-pixel-zoom-in", info, "+", .{ .pixel_editor_zoom = 1 }, false, false, .button, true);
        _ = try self.button("btn-pixel-zoom-fit", info, "Fit", .{ .pixel_editor_zoom = 0 }, false, false, .button, true);

        const tools = try self.container("pixel-tools", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 36 },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{ .left = .{ .px = 8 }, .right = .{ .px = 8 }, .top = .{ .px = 3 }, .bottom = .{ .px = 3 } },
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        const tool_defs = [_]struct { key: []const u8, label: []const u8 }{
            .{ .key = "btn-pixel-tool-pencil", .label = "Pencil" },
            .{ .key = "btn-pixel-tool-eraser", .label = "Eraser" },
            .{ .key = "btn-pixel-tool-fill", .label = "Fill" },
            .{ .key = "btn-pixel-tool-pick", .label = "Pick" },
            .{ .key = "btn-pixel-tool-pan", .label = "Pan" },
        };
        for (tool_defs, 0..) |tool, tool_index| {
            _ = try self.button(tool.key, tools, tool.label, .{ .pixel_editor_set_tool = @intCast(tool_index) }, pixel.tool == @as(u8, @intCast(tool_index)), false, .button, true);
        }
        _ = try self.button("btn-pixel-edit-color", tools, "Edit Colour", .pixel_editor_open_color_picker, pixel.color_picker_open, false, .button, true);

        var row_index: usize = 0;
        while (row_index < 2) : (row_index += 1) {
            var row_key_buffer: [32]u8 = undefined;
            const row_key = std.fmt.bufPrint(&row_key_buffer, "pixel-palette-row-{d}", .{row_index}) catch continue;
            const row = try self.container(row_key, root, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 30 },
                .flex_direction = .row,
                .align_items = .center,
                .padding = .{ .left = .{ .px = 8 }, .right = .{ .px = 8 }, .top = .{ .px = 2 }, .bottom = .{ .px = 2 } },
                .gap = 4,
                .flex_shrink = 0,
            }, null);
            for (0..8) |column| {
                const color_index = row_index * 8 + column;
                var key_buffer: [40]u8 = undefined;
                const key = std.fmt.bufPrint(&key_buffer, "pixel-color-{d}", .{color_index}) catch continue;
                const palette_color = pixel.palette[color_index];
                const palette_selected = pixel.palette_index >= 0 and @as(usize, @intCast(pixel.palette_index)) == color_index;
                const swatch = try self.container(key, row, .{
                    .height = .{ .px = 25 },
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .flex_shrink = 1,
                }, .{
                    .background = pixelColor(palette_color),
                    .border = if (palette_selected)
                        types.Color{ .r = 1, .g = 1, .b = 1, .a = 1 }
                    else
                        types.Color{ .r = 0, .g = 0, .b = 0, .a = 0.65 },
                    .border_width = if (palette_selected) 2 else 1,
                    .corner_radius = 3,
                });
                try self.world.set(swatch, components.Button{
                    .kind = .button,
                    .disabled = false,
                    .selected = palette_selected,
                    .toggle = false,
                });
                try self.button_actions.put(self.allocator, swatch.toBits(), .{ .pixel_editor_set_color = @intCast(color_index) });
            }
        }

        const alpha_row = try self.container("pixel-alpha-row", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 30 },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{ .left = .{ .px = 8 }, .right = .{ .px = 8 }, .top = .{ .px = 2 }, .bottom = .{ .px = 2 } },
            .gap = 4,
            .flex_shrink = 0,
        }, null);
        var alpha_buffer: [32]u8 = undefined;
        const alpha_percent = @as(u32, @intFromFloat(@round(@as(f32, @floatFromInt(pixel.color[3])) / 2.55)));
        const alpha_label = std.fmt.bufPrint(&alpha_buffer, "Alpha {d}%", .{alpha_percent}) catch "Alpha";
        _ = try self.text("pixel-alpha-label", alpha_row, alpha_label, 11, palette.muted_text, .{
            .width = .{ .px = 72 },
            .height = .{ .px = 18 },
            .flex_shrink = 0,
        }, null);
        const alpha_defs = [_]struct { label: []const u8, value: u8 }{
            .{ .label = "0%", .value = 0 },
            .{ .label = "25%", .value = 64 },
            .{ .label = "50%", .value = 128 },
            .{ .label = "75%", .value = 191 },
            .{ .label = "100%", .value = 255 },
        };
        for (alpha_defs) |alpha_def| {
            var alpha_key_buffer: [48]u8 = undefined;
            const alpha_key = std.fmt.bufPrint(&alpha_key_buffer, "btn-pixel-alpha-{d}", .{alpha_def.value}) catch continue;
            _ = try self.button(alpha_key, alpha_row, alpha_def.label, .{ .pixel_editor_set_alpha = alpha_def.value }, pixel.color[3] == alpha_def.value, false, .button, true);
        }

        var grid_row_entity: ?Entity = null;
        if (pixel.tile_grid) {
            const grid_row = try self.container("pixel-grid-row", root, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 28 },
                .flex_direction = .row,
                .align_items = .center,
                .padding = .{ .left = .{ .px = 8 }, .right = .{ .px = 8 } },
                .flex_shrink = 0,
            }, null);
            grid_row_entity = grid_row;
            _ = try self.button("btn-pixel-toggle-grid", grid_row, if (pixel.grid_visible) "Hide Tile Grid" else "Show Tile Grid", .pixel_editor_toggle_grid, pixel.grid_visible, false, .button, true);
        }

        var color_picker_entity: ?Entity = null;
        if (pixel.color_picker_open) {
            const backdrop = try self.container("pixel-color-picker-backdrop", root, .{
                .position = .absolute,
                .left = .{ .px = 0 },
                .top = .{ .px = 0 },
                .width = .{ .percent = 100 },
                .height = .{ .percent = 100 },
                .flex_direction = .column,
                .align_items = .center,
                .justify_content = .center,
                .padding = .{ .left = .{ .px = 16 }, .right = .{ .px = 16 }, .top = .{ .px = 16 }, .bottom = .{ .px = 16 } },
            }, .{ .background = types.Color{ .r = 0, .g = 0, .b = 0, .a = 0.62 } });
            const panel = try self.container("pixel-color-picker-panel", backdrop, .{
                .width = .{ .percent = 100 },
                .max_width = .{ .px = 340 },
                .height = .auto,
                .flex_direction = .column,
                .padding = .{ .left = .{ .px = 14 }, .right = .{ .px = 14 }, .top = .{ .px = 14 }, .bottom = .{ .px = 14 } },
                .gap = 8,
                .flex_shrink = 1,
            }, panel_style);
            var picker_title_buffer: [96]u8 = undefined;
            const picker_title = if (pixel.palette_index >= 0)
                std.fmt.bufPrint(&picker_title_buffer, "Edit Palette Colour {d}", .{pixel.palette_index + 1}) catch "Edit Palette Colour"
            else
                "Edit Current Colour";
            _ = try self.text("pixel-color-picker-title", panel, picker_title, 14, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            const preview_row = try self.container("pixel-color-picker-preview-row", panel, .{
                .width = .{ .percent = 100 },
                .height = .{ .px = 42 },
                .flex_direction = .row,
                .align_items = .center,
                .gap = 10,
                .flex_shrink = 0,
            }, null);
            _ = try self.container("pixel-color-picker-preview", preview_row, .{
                .width = .{ .px = 38 },
                .height = .{ .px = 38 },
                .flex_shrink = 0,
            }, .{
                .background = pixelColor(pixel.color_draft),
                .border = types.Color{ .r = 1, .g = 1, .b = 1, .a = 0.8 },
                .border_width = 1,
                .corner_radius = 4,
            });
            var draft_buffer: [128]u8 = undefined;
            const draft_text = std.fmt.bufPrint(&draft_buffer, "RGBA {d}, {d}, {d}, {d}\n#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{
                pixel.color_draft[0],
                pixel.color_draft[1],
                pixel.color_draft[2],
                pixel.color_draft[3],
                pixel.color_draft[0],
                pixel.color_draft[1],
                pixel.color_draft[2],
                pixel.color_draft[3],
            }) catch "RGBA";
            _ = try self.text("pixel-color-picker-values", preview_row, draft_text, 11, palette.muted_text, .{
                .width = .auto,
                .height = .auto,
                .flex_grow = 1,
                .flex_basis = .{ .px = 0 },
            }, null);
            const channel_labels = [_][]const u8{ "R", "G", "B", "A" };
            for (channel_labels, 0..) |channel_label, channel_index| {
                var channel_row_buffer: [48]u8 = undefined;
                const channel_row_key = std.fmt.bufPrint(&channel_row_buffer, "pixel-color-channel-row-{d}", .{channel_index}) catch continue;
                const channel_row = try self.container(channel_row_key, panel, .{
                    .width = .{ .percent = 100 },
                    .height = .{ .px = 26 },
                    .flex_direction = .row,
                    .align_items = .center,
                    .gap = 8,
                    .flex_shrink = 0,
                }, null);
                var channel_label_key_buffer: [48]u8 = undefined;
                const channel_label_key = std.fmt.bufPrint(&channel_label_key_buffer, "pixel-color-channel-label-{d}", .{channel_index}) catch continue;
                _ = try self.text(channel_label_key, channel_row, channel_label, 11.5, palette.muted_text, .{
                    .width = .{ .px = 18 },
                    .height = .{ .px = 18 },
                    .flex_shrink = 0,
                }, null);
                var slider_key_buffer: [48]u8 = undefined;
                const slider_key = std.fmt.bufPrint(&slider_key_buffer, "pixel-color-slider-{d}", .{channel_index}) catch continue;
                const slider = try self.container(slider_key, channel_row, .{
                    .width = .auto,
                    .height = .{ .px = 22 },
                    .flex_grow = 1,
                    .flex_basis = .{ .px = 0 },
                    .min_width = .{ .px = 40 },
                }, null);
                try self.world.set(slider, components.Range{
                    .value = @floatFromInt(pixel.color_draft[channel_index]),
                    .min = 0,
                    .max = 255,
                    .step = 1,
                });
                try self.button_actions.put(self.allocator, slider.toBits(), .{ .pixel_editor_color_channel = .{
                    .channel = @intCast(channel_index),
                    .value = 0,
                } });
                var channel_value_key_buffer: [48]u8 = undefined;
                const channel_value_key = std.fmt.bufPrint(&channel_value_key_buffer, "pixel-color-value-{d}", .{channel_index}) catch continue;
                var channel_value_buffer: [8]u8 = undefined;
                const channel_value = std.fmt.bufPrint(&channel_value_buffer, "{d}", .{pixel.color_draft[channel_index]}) catch "";
                const value_entity = try self.textInputField(channel_value_key, channel_row, channel_value, .{ .pixel_color_channel = @intCast(channel_index) }, .{
                    .width = .{ .px = 44 },
                    .height = .{ .px = 22 },
                    .flex_shrink = 0,
                });
                if (self.world.getMut(value_entity, components.TextInput) catch null) |input| input.kind = .numeric;
            }
            const picker_actions = try self.container("pixel-color-picker-actions", panel, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .justify_content = .flex_end,
                .gap = 6,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("btn-pixel-color-apply", picker_actions, "Apply", .pixel_editor_color_apply, false, false, .button, true);
            _ = try self.button("btn-pixel-color-cancel", picker_actions, "Cancel", .pixel_editor_color_cancel, false, false, .button, true);
            color_picker_entity = backdrop;
        }

        if (pixel.confirm_close) {
            const backdrop = try self.container("pixel-confirm-backdrop", root, .{
                .position = .absolute,
                .left = .{ .px = 0 },
                .top = .{ .px = 0 },
                .width = .{ .percent = 100 },
                .height = .{ .percent = 100 },
                .flex_direction = .column,
                .align_items = .center,
                .justify_content = .center,
                .padding = .{ .left = .{ .px = 16 }, .right = .{ .px = 16 }, .top = .{ .px = 16 }, .bottom = .{ .px = 16 } },
                .gap = 10,
            }, .{ .background = types.Color{ .r = 0, .g = 0, .b = 0, .a = 0.62 } });
            const panel = try self.container("pixel-confirm-panel", backdrop, .{
                .width = .{ .percent = 100 },
                .max_width = .{ .px = 340 },
                .height = .auto,
                .flex_direction = .column,
                .padding = .{ .left = .{ .px = 14 }, .right = .{ .px = 14 }, .top = .{ .px = 14 }, .bottom = .{ .px = 14 } },
                .gap = 10,
                .flex_shrink = 1,
            }, panel_style);
            _ = try self.text("pixel-confirm-title", panel, "Unsaved pixel changes", 14, palette.text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            _ = try self.text("pixel-confirm-message", panel, "Save the image before returning to the editor, discard these pixels, or keep editing.", 11.5, palette.muted_text, .{
                .width = .{ .percent = 100 },
                .height = .auto,
            }, null);
            const actions = try self.container("pixel-confirm-actions", panel, .{
                .width = .{ .percent = 100 },
                .height = .auto,
                .flex_direction = .row,
                .align_items = .center,
                .justify_content = .flex_end,
                .gap = 6,
                .flex_shrink = 0,
            }, null);
            _ = try self.button("btn-pixel-confirm-save", actions, "Save & Close", .pixel_editor_save_close, false, false, .button, true);
            _ = try self.button("btn-pixel-confirm-discard", actions, "Discard", .pixel_editor_discard_close, false, false, .button, true);
            _ = try self.button("btn-pixel-confirm-cancel", actions, "Cancel", .pixel_editor_cancel_close, false, false, .button, true);
        }

        var root_children: [10]Entity = undefined;
        var child_count: usize = 0;
        root_children[child_count] = topbar;
        child_count += 1;
        root_children[child_count] = workspace;
        child_count += 1;
        root_children[child_count] = info;
        child_count += 1;
        root_children[child_count] = tools;
        child_count += 1;
        root_children[child_count] = self.keys.get("pixel-palette-row-0").?;
        child_count += 1;
        root_children[child_count] = self.keys.get("pixel-palette-row-1").?;
        child_count += 1;
        root_children[child_count] = alpha_row;
        child_count += 1;
        if (grid_row_entity) |grid_row| {
            root_children[child_count] = grid_row;
            child_count += 1;
        }
        if (color_picker_entity) |picker| {
            root_children[child_count] = picker;
            child_count += 1;
        }
        if (pixel.confirm_close) {
            root_children[child_count] = self.keys.get("pixel-confirm-backdrop").?;
            child_count += 1;
        }
        reorderChildren(&self.world, root, root_children[0..child_count]);
    }

    pub fn sync(self: *Shell, view: View) !void {
        self.last_view = view;
        self.font_scale = view.font_scale;
        const effective_panel: Panel = if (view.mobile)
            view.mobile_panel
        else if (view.active_panel == .scene)
            .inspector
        else
            view.active_panel;
        if (self.last_side_panel) |previous_panel| {
            if (previous_panel != effective_panel) {
                if (self.keys.get("side-panel-scroll")) |scroll| {
                    self.input.stopScrollMomentum();
                    self.input.scroll_offsets.put(self.allocator, scroll.toBits(), .{ 0, 0 }) catch {};
                }
            }
        }
        self.last_side_panel = effective_panel;
        self.seen.clearRetainingCapacity();
        self.button_actions.clearRetainingCapacity();
        self.splitter_panels.clearRetainingCapacity();
        self.text_actions.clearRetainingCapacity();
        const palette = &ui.theme.default;

        const root = try self.container("root", null, .{
            .width = .{ .percent = 100 },
            .height = .{ .percent = 100 },
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = view.safe_area[0] },
                .top = .{ .px = view.safe_area[1] },
                .right = .{ .px = view.safe_area[2] },
                .bottom = .{ .px = view.safe_area[3] },
            },
            .overflow = .hidden,
        }, null);
        try self.world.set(root, components.Root{ .enabled = true });

        // The project menu and pixel/code editors are exclusive screens: skip building
        // every normal-shell control and panel while one is open, then prune old nodes.
        if (view.project_menu.open) {
            try self.buildProjectMenuScreen(root, view);
            self.pruneStaleEntities();
            return;
        }
        if (view.pixel_editor.open) {
            try self.buildPixelEditor(root, view);
            self.pruneStaleEntities();
            return;
        }
        if (view.code_editor.open) {
            try self.buildCodeEditorScreen(root, view);
            self.pruneStaleEntities();
            return;
        }

        try self.buildTopbar(root, view);

        const body = try self.container("body", root, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_height = .{ .px = 80 },
            .overflow = .hidden,
        }, null);

        if (!view.mobile) try self.buildScenePanel(body, view);
        const scene_split = try self.splitter("split-scene", body, .scene, !view.mobile and !view.fullscreen);

        const viewport = try self.container("viewport", body, .{
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .height = .{ .percent = 100 },
            .min_width = .{ .px = 120 },
        }, null);
        _ = try self.fullScreenButton(viewport, view);

        const side_split = try self.splitter("split-side", body, .side, !view.mobile and !view.fullscreen);
        try self.buildSidePanel(body, view);

        const side_panel = self.keys.get("side-panel").?;
        if (view.mobile) {
            reorderChildren(&self.world, body, &.{ viewport, scene_split, side_split, side_panel });
        } else {
            const scene_panel = self.keys.get("scene-panel").?;
            const body_order: []const Entity = if (view.side_dock == .left)
                &.{ side_panel, side_split, scene_panel, scene_split, viewport }
            else
                &.{ scene_panel, scene_split, viewport, side_split, side_panel };
            reorderChildren(&self.world, body, body_order);
        }

        const mobile_tabs = try self.container("mobile-tabs", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = mobile_tabs_height },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{
                .left = .{ .px = 6 },
                .right = .{ .px = 6 },
                .top = .{ .px = 4 },
                .bottom = .{ .px = 4 },
            },
            .gap = 4,
            .flex_shrink = 0,
            .visible = view.mobile and !view.fullscreen,
        }, stylePanel(palette));
        for (mobile_tab_panels) |tab_panel| {
            const key: []const u8 = switch (tab_panel) {
                .scene => "m-tab-scene",
                .tools => "m-tab-tools",
                .inspector => "m-tab-inspect",
                .reference => "m-tab-reference",
                .file => "m-tab-file",
                .scripts => "m-tab-scripts",
                .assets => "m-tab-assets",
                .data => "m-tab-data",
            };
            _ = try self.button(key, mobile_tabs, panelTabLabel(tab_panel), .{ .select_mobile_panel = tab_panel }, view.mobile_panel == tab_panel, false, .tab, view.mobile);
        }

        const statusbar = try self.container("statusbar", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = status_height },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{
                .left = .{ .px = 8 },
                .right = .{ .px = 8 },
                .top = .{ .px = 2 },
                .bottom = .{ .px = 2 },
            },
            .gap = 8,
            .flex_shrink = 0,
            .visible = !view.fullscreen,
        }, stylePanel(palette));
        _ = try self.text("status-text", statusbar, view.status, 12, palette.text, .{
            .width = .auto,
            .height = .{ .px = 18 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.text("profiler-text", statusbar, view.profiler, 11, palette.muted_text, .{
            .width = .{ .percent = 48 },
            .height = .{ .px = 18 },
        }, null);
        if (agentRelayLabel(view.agent_relay)) |relay_label| {
            _ = try self.text("agent-relay-status", statusbar, relay_label, 11, agentRelayColor(view.agent_relay, palette), .{
                .width = .auto,
                .height = .{ .px = 18 },
                .flex_shrink = 0,
            }, null);
        }

        if (view.command_palette_open) try self.buildPaletteOverlay(root, view);
        if (view.shortcuts_open) try self.buildShortcutsOverlay(root, view);
        if (view.asset_picker_open) try self.buildAssetPickerOverlay(root, view);
        if (view.data_picker_open) try self.buildDataPickerOverlay(root, view);
        var root_children: [10]Entity = undefined;
        root_children[0] = self.keys.get("topbar").?;
        root_children[1] = body;
        root_children[2] = mobile_tabs;
        root_children[3] = statusbar;
        var root_child_count: usize = 4;
        if (view.command_palette_open) {
            if (self.keys.get("palette-backdrop")) |overlay| {
                root_children[root_child_count] = overlay;
                root_child_count += 1;
            }
        }
        if (view.shortcuts_open) {
            if (self.keys.get("shortcuts-backdrop")) |overlay| {
                root_children[root_child_count] = overlay;
                root_child_count += 1;
            }
        }
        if (view.asset_picker_open) {
            if (self.keys.get("asset-picker-backdrop")) |overlay| {
                root_children[root_child_count] = overlay;
                root_child_count += 1;
            }
        }
        if (view.data_picker_open) {
            if (self.keys.get("data-picker-backdrop")) |overlay| {
                root_children[root_child_count] = overlay;
                root_child_count += 1;
            }
        }
        reorderChildren(&self.world, root, root_children[0..root_child_count]);
        self.pruneStaleEntities();
    }

    /// Drop keyed nodes that were not part of the latest build. They are removed after
    /// building so parent references stay valid, and an exclusive-screen build removes
    /// the whole previous shell in one pass.
    fn pruneStaleEntities(self: *Shell) void {
        var stale_keys: ArrayList([]const u8) = .empty;
        defer stale_keys.deinit(self.allocator);
        var stale_entities: ArrayList(Entity) = .empty;
        defer stale_entities.deinit(self.allocator);
        var iterator = self.keys.iterator();
        while (iterator.next()) |entry| {
            if (!self.seen.contains(entry.value_ptr.toBits())) {
                stale_keys.append(self.allocator, entry.key_ptr.*) catch {};
                stale_entities.append(self.allocator, entry.value_ptr.*) catch {};
            }
        }
        for (stale_entities.items, stale_keys.items) |stale_entity, stale_key| {
            _ = self.keys.remove(stale_key);
            self.allocator.free(stale_key);
            if (self.world.isAlive(stale_entity)) self.world.despawn(stale_entity) catch {};
        }
    }

    pub fn updateLayout(
        self: *Shell,
        viewport: layout.Size,
        fonts: ?*ui.text.FontProvider,
        textures: ?*const ui.texture.TextureProvider,
    ) void {
        self.last_viewport = viewport;
        _ = ui.world.updateWithProviders(self.allocator, &self.world, viewport, .{
            .fonts = fonts,
            .textures = textures,
            .scroll = self.input.scrollResolver(),
        }) catch {};
    }

    /// Advance scroll fling momentum for the shell and fold any emitted scroll events into
    /// the pending action/resync state. Returns true when offsets changed.
    pub fn update(self: *Shell, dt: f32) bool {
        const changed = self.input.update(&self.world, dt);
        self.collectActionEvents();
        return changed;
    }

    pub fn scrollAnimating(self: *const Shell) bool {
        return self.input.scrollAnimating();
    }

    pub fn setPointerEventTime(self: *Shell, seconds: f64) void {
        self.input.setEventTime(seconds);
    }

    pub fn debugRect(self: *const Shell, key: []const u8) ?layout.Rect {
        const entity = self.keys.get(key) orelse return null;
        const bounds = self.world.get(entity, components.Bounds) orelse return null;
        if (!bounds.laid_out or !bounds.visible) return null;
        return bounds.rect;
    }

    pub fn viewportRect(self: *const Shell) layout.Rect {
        return self.debugRect("viewport") orelse .{};
    }

    pub fn collectActionEvents(self: *Shell) void {
        for (self.input.events.items) |event| {
            switch (event.action) {
                .click => {
                    if (self.button_actions.get(event.entity.toBits())) |action| {
                        self.actions.append(self.allocator, action) catch {};
                    }
                },
                .change => {
                    if (self.button_actions.get(event.entity.toBits())) |action| {
                        switch (action) {
                            .toggle_visible => self.actions.append(self.allocator, .toggle_visible) catch {},
                            .pixel_editor_color_channel => |channel| {
                                const clamped = std.math.clamp(event.value, 0.0, 255.0);
                                const value: u8 = @intFromFloat(@round(clamped));
                                self.actions.append(self.allocator, .{ .pixel_editor_color_channel = .{
                                    .channel = channel.channel,
                                    .value = value,
                                } }) catch {};
                            },
                            else => {},
                        }
                    }
                },
                .drag => {
                    if (self.splitter_panels.get(event.entity.toBits())) |panel| {
                        self.actions.append(self.allocator, .{ .resize_panel = .{ .panel = panel, .delta = event.value } }) catch {};
                    }
                },
                .commit => {
                    const action_info = self.text_actions.get(event.entity.toBits()) orelse continue;
                    var copy: [components.text_capacity]u8 = @splat(0);
                    const committed_text = event.textSlice();
                    const length = @min(committed_text.len, copy.len - 1);
                    @memcpy(copy[0..length], committed_text[0..length]);
                    switch (action_info) {
                        .component_field => |field| {
                            self.actions.append(self.allocator, .{ .set_component_field = .{
                                .schema_index = field.schema_index,
                                .field_index = field.field_index,
                                .text = copy,
                                .text_len = @intCast(length),
                            } }) catch {};
                        },
                        .transform_field => |field| {
                            self.actions.append(self.allocator, .{ .set_transform_field = .{
                                .field = field,
                                .text = copy,
                                .text_len = @intCast(length),
                            } }) catch {};
                        },
                        .node_name => {
                            self.actions.append(self.allocator, .{ .rename_node = .{ .bytes = copy, .len = @intCast(length) } }) catch {};
                        },
                        .node_script => {
                            self.actions.append(self.allocator, .{ .set_script = .{ .bytes = copy, .len = @intCast(length) } }) catch {};
                        },
                        .model_param => |index| {
                            self.actions.append(self.allocator, .{ .set_model_param = .{
                                .index = index,
                                .text = .{ .bytes = copy, .len = @intCast(length) },
                            } }) catch {};
                        },
                        .terrain_field => |field| {
                            self.actions.append(self.allocator, .{ .set_terrain_field = .{
                                .field = field,
                                .text = .{ .bytes = copy, .len = @intCast(length) },
                            } }) catch {};
                        },
                        .sdf_field => |field| {
                            self.actions.append(self.allocator, .{ .set_sdf_field = .{
                                .field = field,
                                .text = .{ .bytes = copy, .len = @intCast(length) },
                            } }) catch {};
                        },
                        .voxel_field => |field| {
                            self.actions.append(self.allocator, .{ .set_voxel_field = .{
                                .field = field,
                                .text = .{ .bytes = copy, .len = @intCast(length) },
                            } }) catch {};
                        },
                        .tilemap_field => |field| {
                            self.actions.append(self.allocator, .{ .set_tilemap_field = .{
                                .field = field,
                                .text = .{ .bytes = copy, .len = @intCast(length) },
                            } }) catch {};
                        },
                        .level_field => |field| {
                            self.actions.append(self.allocator, .{ .set_level_field = .{
                                .field = field,
                                .text = .{ .bytes = copy, .len = @intCast(length) },
                            } }) catch {};
                        },
                        .new_script_name => {
                            self.new_script_name = .{ .bytes = copy, .len = @intCast(length) };
                        },
                        .tileset_field => |field| {
                            self.actions.append(self.allocator, .{ .set_tileset_field = .{
                                .field = field,
                                .text = .{ .bytes = copy, .len = @intCast(length) },
                            } }) catch {};
                        },
                        .auto_tile_slot => |mask| {
                            self.actions.append(self.allocator, .{ .set_auto_tile_slot = .{
                                .mask = mask,
                                .text = .{ .bytes = copy, .len = @intCast(length) },
                            } }) catch {};
                        },
                        .reference_opacity => {
                            self.actions.append(self.allocator, .{ .set_reference_opacity = .{ .bytes = copy, .len = @intCast(length) } }) catch {};
                        },
                        .new_auto_set_name => {
                            self.actions.append(self.allocator, .{ .add_auto_tile_set = .{ .bytes = copy, .len = @intCast(length) } }) catch {};
                        },
                        .tree_filter => {
                            self.actions.append(self.allocator, .{ .set_tree_filter = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .snap_increment => |kind| {
                            self.actions.append(self.allocator, .{ .set_snap_increment = .{
                                .kind = kind,
                                .text = makeFixedTextFromCopy(copy, length),
                            } }) catch {};
                        },
                        .palette_query => {
                            self.actions.append(self.allocator, .{ .set_palette_query = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .asset_query => {
                            self.actions.append(self.allocator, .{ .set_asset_query = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .asset_picker_query => {
                            self.actions.append(self.allocator, .{ .set_asset_picker_query = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .prefab_name => {
                            self.actions.append(self.allocator, .{ .set_prefab_name = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .data_field => |field_index| {
                            self.actions.append(self.allocator, .{ .set_data_field = .{ .field_index = field_index, .text = makeFixedTextFromCopy(copy, length) } }) catch {};
                        },
                        .animation_sheet => {
                            self.actions.append(self.allocator, .{ .set_animation_sheet = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .animation_cell_origin => {
                            self.actions.append(self.allocator, .{ .set_animation_cell_origin = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .animation_cell_size => {
                            self.actions.append(self.allocator, .{ .set_animation_cell_size = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .animation_cell_gap => {
                            self.actions.append(self.allocator, .{ .set_animation_cell_gap = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .animation_fps => {
                            self.actions.append(self.allocator, .{ .set_animation_fps = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .animation_target => {
                            self.actions.append(self.allocator, .{ .set_animation_target = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .animation_texture => {
                            self.actions.append(self.allocator, .{ .set_animation_texture = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .animation_new_name => {
                            self.actions.append(self.allocator, .{ .set_animation_new_name = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .animation_frame_cell => |index| {
                            self.actions.append(self.allocator, .{ .set_animation_frame_cell = .{ .index = index, .text = makeFixedTextFromCopy(copy, length) } }) catch {};
                        },
                        .animation_frame_hold => |index| {
                            self.actions.append(self.allocator, .{ .set_animation_frame_hold = .{ .index = index, .text = makeFixedTextFromCopy(copy, length) } }) catch {};
                        },
                        .input_action_keys => |index| {
                            self.actions.append(self.allocator, .{ .set_input_action_keys = .{ .index = index, .text = makeFixedTextFromCopy(copy, length) } }) catch {};
                        },
                        .input_new_name => {
                            self.actions.append(self.allocator, .{ .set_input_new_name = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .input_new_keys => {
                            self.actions.append(self.allocator, .{ .set_input_new_keys = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .data_new_record_id => {
                            self.actions.append(self.allocator, .{ .set_data_new_record_id = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .data_search => {
                            self.actions.append(self.allocator, .{ .set_data_search = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .data_picker_query => {
                            self.actions.append(self.allocator, .{ .set_data_picker_query = makeFixedTextFromCopy(copy, length) }) catch {};
                        },
                        .pixel_color_channel => |channel| {
                            self.actions.append(self.allocator, .{ .pixel_editor_color_channel_text = .{
                                .channel = channel,
                                .text = makeFixedTextFromCopy(copy, length),
                            } }) catch {};
                        },
                    }
                },
                .scroll => self.needs_resync = true,
                else => {},
            }
        }
        self.input.clearEvents();
    }

    pub fn takeNeedsResync(self: *Shell) bool {
        const resync = self.needs_resync;
        self.needs_resync = false;
        return resync;
    }

    pub fn pointerMove(self: *Shell, x: f32, y: f32) bool {
        return self.pointerMoveId(x, y, ui.input.default_pointer_id);
    }

    pub fn pointerMoveId(self: *Shell, x: f32, y: f32, pointer_id: c_int) bool {
        const consumed = self.input.pointerMoveId(&self.world, x, y, pointer_id);
        self.collectActionEvents();
        return consumed;
    }

    pub fn pointerDown(self: *Shell, x: f32, y: f32, pointer_button: c_int) bool {
        return self.pointerDownId(x, y, pointer_button, ui.input.default_pointer_id);
    }

    pub fn pointerDownId(self: *Shell, x: f32, y: f32, pointer_button: c_int, pointer_id: c_int) bool {
        const consumed = self.input.pointerDownId(&self.world, x, y, pointer_button, pointer_id);
        self.collectActionEvents();
        return consumed;
    }

    pub fn pointerDownTouchId(self: *Shell, x: f32, y: f32, pointer_button: c_int, pointer_id: c_int) bool {
        const consumed = self.input.pointerDownTouchId(&self.world, x, y, pointer_button, pointer_id);
        self.collectActionEvents();
        return consumed;
    }

    pub fn pointerUp(self: *Shell, x: f32, y: f32, pointer_button: c_int) bool {
        return self.pointerUpId(x, y, pointer_button, ui.input.default_pointer_id);
    }

    pub fn pointerUpId(self: *Shell, x: f32, y: f32, pointer_button: c_int, pointer_id: c_int) bool {
        const consumed = self.input.pointerUpId(&self.world, x, y, pointer_button, pointer_id);
        self.collectActionEvents();
        return consumed;
    }

    pub fn pointerLeave(self: *Shell) void {
        self.input.pointerLeave(&self.world);
        self.collectActionEvents();
    }

    pub fn cancelPointer(self: *Shell) void {
        self.input.cancelPointer();
    }

    pub fn cancelPointerId(self: *Shell, pointer_id: c_int) void {
        self.input.cancelPointerId(pointer_id);
    }

    pub fn focusKey(self: *Shell, key: []const u8) bool {
        const entity = self.keys.get(key) orelse return false;
        self.input.setFocus(&self.world, entity);
        self.input.clearEvents();
        return true;
    }

    pub fn cancelTextInput(self: *Shell) void {
        self.input.cancelEdit();
        self.input.clearEvents();
    }

    pub fn assetRowHit(self: *const Shell, x: f32, y: f32) ?AssetRowHit {
        var iterator = self.keys.iterator();
        while (iterator.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!std.mem.startsWith(u8, key, "asset-row-")) continue;
            const parsed = std.fmt.parseInt(u32, key["asset-row-".len..], 10) catch continue;
            const entity = entry.value_ptr.*;
            const bounds = self.world.get(entity, components.Bounds) orelse continue;
            if (!bounds.laid_out or !bounds.visible) continue;
            const rect = bounds.rect;
            if (x < rect.x or x >= rect.x + rect.width or y < rect.y or y >= rect.y + rect.height) continue;
            const clip = bounds.clip;
            if (x < clip.x or x >= clip.x + clip.width or y < clip.y or y >= clip.y + clip.height) continue;
            const action = self.button_actions.get(entity.toBits()) orelse continue;
            const asset_index = switch (action) {
                .select_asset => |catalog_index| catalog_index,
                else => continue,
            };
            return .{
                .row_key_index = parsed,
                .asset_index = asset_index,
                .rect = rect,
            };
        }
        return null;
    }

    pub fn nodeRowHit(self: *const Shell, x: f32, y: f32) ?NodeRowHit {
        var iterator = self.keys.iterator();
        while (iterator.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!std.mem.startsWith(u8, key, "node-row-")) continue;
            if (std.mem.endsWith(u8, key, "-label") or std.mem.endsWith(u8, key, "-handle")) continue;
            const parsed = std.fmt.parseInt(u32, key["node-row-".len..], 10) catch continue;
            const entity = entry.value_ptr.*;
            const bounds = self.world.get(entity, components.Bounds) orelse continue;
            if (!bounds.laid_out or !bounds.visible) continue;
            const rect = bounds.rect;
            if (x < rect.x or x >= rect.x + rect.width or y < rect.y or y >= rect.y + rect.height) continue;
            const clip = bounds.clip;
            if (x < clip.x or x >= clip.x + clip.width or y < clip.y or y >= clip.y + clip.height) continue;
            const action = self.button_actions.get(entity.toBits()) orelse continue;
            const node_index = switch (action) {
                .select_node => |index| index,
                else => continue,
            };
            return .{
                .row_key_index = parsed,
                .node_index = node_index,
                .y_fraction = if (rect.height > 0) (y - rect.y) / rect.height else 0.5,
                .rect = rect,
            };
        }
        return null;
    }

    pub fn nodeRowHandleHit(self: *const Shell, x: f32, y: f32) ?NodeRowHit {
        var iterator = self.keys.iterator();
        while (iterator.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!std.mem.startsWith(u8, key, "node-row-")) continue;
            if (!std.mem.endsWith(u8, key, "-handle")) continue;
            const middle = key["node-row-".len .. key.len - "-handle".len];
            const parsed = std.fmt.parseInt(u32, middle, 10) catch continue;
            const entity = entry.value_ptr.*;
            const bounds = self.world.get(entity, components.Bounds) orelse continue;
            if (!bounds.laid_out or !bounds.visible) continue;
            const rect = bounds.rect;
            if (x < rect.x or x >= rect.x + rect.width or y < rect.y or y >= rect.y + rect.height) continue;
            const clip = bounds.clip;
            if (x < clip.x or x >= clip.x + clip.width or y < clip.y or y >= clip.y + clip.height) continue;
            const row_entity = self.world.parentOf(entity) orelse continue;
            const action = self.button_actions.get(row_entity.toBits()) orelse continue;
            const node_index = switch (action) {
                .select_node => |index| index,
                else => continue,
            };
            const row_bounds = self.world.get(row_entity, components.Bounds) orelse continue;
            const row_rect = row_bounds.rect;
            return .{
                .row_key_index = parsed,
                .node_index = node_index,
                .y_fraction = if (row_rect.height > 0) (y - row_rect.y) / row_rect.height else 0.5,
                .rect = row_rect,
            };
        }
        return null;
    }

    pub fn wheel(self: *Shell, x: f32, y: f32, dx: f32, dy: f32) bool {
        const consumed = self.input.wheel(&self.world, x, y, dx, dy);
        self.collectActionEvents();
        return consumed;
    }

    pub fn keyDown(self: *Shell, key: c_int, modifiers: c_int) bool {
        const consumed = self.input.keyDown(&self.world, key, modifiers);
        self.collectActionEvents();
        return consumed;
    }

    pub fn keyUp(self: *Shell, key: c_int, modifiers: c_int) bool {
        return self.input.keyUp(&self.world, key, modifiers);
    }

    pub fn textInputUtf8(self: *Shell, value: []const u8) bool {
        const consumed = self.input.textInputUtf8(&self.world, value);
        self.collectActionEvents();
        return consumed;
    }

    pub fn textInputCodepoint(self: *Shell, codepoint: u21) bool {
        const consumed = self.input.textInputCodepoint(&self.world, codepoint);
        self.collectActionEvents();
        return consumed;
    }

    pub fn imeBegin(self: *Shell) void {
        self.input.imeBegin();
    }

    pub fn imeUpdate(self: *Shell, value: []const u8) void {
        self.input.imeUpdate(value);
    }

    pub fn imeCommit(self: *Shell, value: []const u8) void {
        self.input.imeCommit(&self.world, value);
        self.collectActionEvents();
    }

    pub fn imeCancel(self: *Shell) void {
        self.input.imeCancel();
    }

    pub fn debugChildCount(self: *const Shell, key: []const u8) i32 {
        const entity = self.keys.get(key) orelse return 0;
        return @intCast(self.world.childrenOf(entity).len);
    }

    pub fn scrollKeyIntoView(self: *Shell, key: []const u8) bool {
        if (self.scrollEntityIntoView(key)) return true;
        // Virtualized rows outside the current window have no entity yet; shift the list's
        // transient scroll offset so the next sync instantiates the row around the target.
        const lists = [_]struct { prefix: []const u8, list_key: []const u8, row_height: f32 }{
            .{ .prefix = "node-row-", .list_key = "scene-list", .row_height = 22 },
            .{ .prefix = "definition-row-", .list_key = "definition-list", .row_height = 22 },
            .{ .prefix = "scene-row-", .list_key = "scene-file-list", .row_height = 24 },
            .{ .prefix = "script-row-", .list_key = "script-list", .row_height = 24 },
            .{ .prefix = "asset-row-", .list_key = "asset-list", .row_height = 44 },
            .{ .prefix = "picker-asset-", .list_key = "asset-picker-list", .row_height = 44 },
            .{ .prefix = "validation-row-", .list_key = "validation-list", .row_height = 34 },
            .{ .prefix = "data-record-row-", .list_key = "data-record-list", .row_height = 26 },
            .{ .prefix = "data-picker-row-", .list_key = "data-picker-list", .row_height = 44 },
        };
        for (lists) |entry| {
            if (!std.mem.startsWith(u8, key, entry.prefix)) continue;
            const suffix = key[entry.prefix.len..];
            if (std.mem.endsWith(u8, suffix, "-label") or std.mem.endsWith(u8, suffix, "-handle")) return false;
            const index = std.fmt.parseInt(usize, suffix, 10) catch return false;
            const list_entity = self.keys.get(entry.list_key) orelse return false;
            const height = if (self.world.get(list_entity, components.Bounds)) |bounds|
                if (bounds.laid_out and bounds.rect.height > 0) bounds.rect.height else 120
            else
                120;
            const target = @max(@as(f32, @floatFromInt(index)) * entry.row_height - @max(height - entry.row_height, 0) * 0.5, 0);
            self.input.stopScrollMomentum();
            self.input.scroll_offsets.put(self.allocator, list_entity.toBits(), .{ 0, target }) catch return false;
            self.needs_resync = true;
            return true;
        }
        return false;
    }

    fn scrollEntityIntoView(self: *Shell, key: []const u8) bool {
        const entity = self.keys.get(key) orelse return false;
        const target_bounds = self.world.get(entity, components.Bounds) orelse return false;
        if (!target_bounds.laid_out or !target_bounds.visible) return false;
        var changed = false;
        var current = entity;
        var guard: usize = 0;
        while (guard < 64) : (guard += 1) {
            const parent = self.world.parentOf(current) orelse break;
            if (!self.world.has(parent, components.Layout)) break;
            if (self.world.has(parent, components.Scroll)) {
                if (self.world.get(parent, components.Bounds)) |view_bounds| {
                    const viewport = view_bounds.content_rect;
                    const offset = self.input.scrollOffset(parent);
                    var next = offset;
                    const margin: f32 = 4;
                    if (target_bounds.rect.y < viewport.y + margin) {
                        next[1] = @max(offset[1] + target_bounds.rect.y - viewport.y - margin, 0);
                    } else if (target_bounds.rect.bottom() > viewport.bottom() - margin) {
                        next[1] = @max(offset[1] + target_bounds.rect.bottom() - viewport.bottom() + margin, 0);
                    }
                    if (next[1] != offset[1]) {
                        self.input.scroll_offsets.put(self.allocator, parent.toBits(), next) catch break;
                        changed = true;
                    }
                }
            }
            current = parent;
        }
        if (changed) self.needs_resync = true;
        return changed;
    }

    pub fn clearActions(self: *Shell) void {
        self.actions.clearRetainingCapacity();
    }
};

fn registerComponents(world: *World) !void {
    _ = try world.registerComponent(components.Root, "ui.Root");
    _ = try world.registerComponent(components.Layout, "ui.Layout");
    _ = try world.registerComponent(components.Style, "ui.Style");
    _ = try world.registerComponent(components.Text, "ui.Text");
    _ = try world.registerComponent(components.Image, "ui.Image");
    _ = try world.registerComponent(components.Button, "ui.Button");
    _ = try world.registerComponent(components.Toggle, "ui.Toggle");
    _ = try world.registerComponent(components.Range, "ui.Range");
    _ = try world.registerComponent(components.TextInput, "ui.TextInput");
    _ = try world.registerComponent(components.Scroll, "ui.Scroll");
    _ = try world.registerComponent(components.Splitter, "ui.Splitter");
    _ = try world.registerComponent(components.Joystick, "ui.Joystick");
    _ = try world.registerRuntimeComponent(components.Bounds, "ui.Bounds");
}

const testing = std.testing;

fn expectLayout(shell: *Shell, size: layout.Size) void {
    shell.updateLayout(size, null, null);
}

test "editor shell 6a builds desktop chrome, actions, and stable keyed nodes" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Editor ready",
        .profiler = "frame 1.0ms",
        .can_undo = true,
        .active_panel = .inspector,
        .node_count = 8,
        .script_count = 2,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });

    const root = shell.debugRect("root").?;
    try testing.expectApproxEqAbs(@as(f32, 1100), root.width, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 700), root.height, 0.01);
    const topbar = shell.debugRect("topbar").?;
    try testing.expectApproxEqAbs(@as(f32, 44), topbar.height, 0.01);
    const statusbar = shell.debugRect("statusbar").?;
    try testing.expectApproxEqAbs(@as(f32, 24), statusbar.height, 0.01);
    const viewport = shell.viewportRect();
    try testing.expect(viewport.width > 300 and viewport.height > 500);
    const scene_panel = shell.debugRect("scene-panel").?;
    try testing.expectApproxEqAbs(@as(f32, 240), scene_panel.width, 0.01);
    const side_panel = shell.debugRect("side-panel").?;
    try testing.expectApproxEqAbs(@as(f32, 340), side_panel.width, 0.01);
    try testing.expect(shell.debugRect("mobile-tabs") == null);
    try testing.expect(shell.debugRect("btn-play-step") != null);

    // Stable keyed node survives a sync and a model change.
    const play_before = shell.keys.get("btn-play").?;
    view.playing = true;
    view.paused = true;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.keys.get("btn-play").?.eql(play_before));

    // Clicking the Play/Stop button queues the matching runtime action.
    shell.clearActions();
    const play_rect = shell.debugRect("btn-play").?;
    const px = play_rect.x + play_rect.width * 0.5;
    const py = play_rect.y + play_rect.height * 0.5;
    try testing.expect(shell.pointerDown(px, py, 0));
    try testing.expect(shell.pointerUp(px, py, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .toggle_play => {},
        else => return error.ExpectedPlayAction,
    }

    // Tab click selects a panel.
    shell.clearActions();
    const scripts_rect = shell.debugRect("tab-scripts").?;
    const tx = scripts_rect.x + scripts_rect.width * 0.5;
    const ty = scripts_rect.y + scripts_rect.height * 0.5;
    try testing.expect(shell.pointerDown(tx, ty, 0));
    try testing.expect(shell.pointerUp(tx, ty, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .select_panel => |selected| try testing.expectEqual(Panel.scripts, selected),
        else => return error.ExpectedPanelAction,
    }

    // Splitter drag emits resize deltas.
    shell.clearActions();
    const splitter_rect = shell.debugRect("split-scene").?;
    const sx = splitter_rect.x + splitter_rect.width * 0.5;
    const sy = splitter_rect.y + splitter_rect.height * 0.5;
    try testing.expect(shell.pointerDown(sx, sy, 0));
    try testing.expect(shell.pointerMove(sx + 12, sy));
    try testing.expect(shell.pointerUp(sx + 12, sy, 0));
    var saw_delta = false;
    for (shell.actions.items) |action| {
        switch (action) {
            .resize_panel => |resize| {
                if (resize.panel == .scene and @abs(resize.delta - 12) < 0.01) saw_delta = true;
            },
            else => {},
        }
    }
    try testing.expect(saw_delta);
}

test "editor shell 6b virtualizes scene list and edits inspector component fields" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var nodes: [100]SceneNodeRow = undefined;
    for (&nodes, 0..) |*row, index| {
        row.* = .{
            .index = @intCast(index),
            .name = "Node",
            .kind = "group",
            .depth = @intCast(index % 3),
            .selected = index == 0,
        };
    }
    const definitions = [_]DefinitionRow{.{ .name = "editor-box", .summary = "width, height, depth" }};
    const scripts = [_]ScriptRow{.{ .index = 0, .name = "jelly", .path = "scripts/jelly.luau", .ok = true, .selected = true }};
    const scenes = [_]SceneFileRow{.{ .index = 0, .path = "scenes/main.scene", .active = true, .dirty = false }};
    const fields = [_]ComponentFieldRow{.{ .schema_index = 0, .field_index = 0, .label = "Enabled", .value = "true" }};
    const component_rows = [_]ComponentRow{.{ .schema_index = 0, .label = "UI Root", .name = "ui.Root", .removable = true, .fields = &fields }};
    const available = [_]AvailableComponentRow{.{ .schema_index = 1, .label = "UI Toggle", .category = "UI" }};
    const view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Ready",
        .profiler = "frame 0ms",
        .active_panel = .inspector,
        .node_count = nodes.len,
        .script_count = 1,
        .nodes = &nodes,
        .definitions = &definitions,
        .scripts = &scripts,
        .scene_files = &scenes,
        .inspector = .{
            .has_selection = true,
            .name = "UI Root",
            .script = "",
            .visible = true,
            .components = &component_rows,
            .available_components = &available,
        },
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    // Only the visible window of the 100-row scene tree is instantiated.
    try testing.expect(shell.debugRect("node-row-0") != null);
    try testing.expect(shell.debugRect("node-row-99") == null);
    var instantiated_rows: usize = 0;
    var key_iterator = shell.keys.iterator();
    while (key_iterator.next()) |entry| {
        if (std.mem.startsWith(u8, entry.key_ptr.*, "node-row-") and
            !std.mem.endsWith(u8, entry.key_ptr.*, "-label") and
            !std.mem.endsWith(u8, entry.key_ptr.*, "-handle")) instantiated_rows += 1;
    }
    try testing.expect(instantiated_rows < 40);

    const node_rect = shell.debugRect("node-row-0").?;
    const handle_rect = shell.debugRect("node-row-0-handle").?;
    try testing.expect(shell.nodeRowHandleHit(handle_rect.x + handle_rect.width * 0.5, handle_rect.y + handle_rect.height * 0.5) != null);
    try testing.expect(shell.nodeRowHandleHit(node_rect.x + 5, node_rect.y + 5) == null);
    shell.clearActions();
    try testing.expect(shell.pointerDown(node_rect.x + 5, node_rect.y + 5, 0));
    try testing.expect(shell.pointerUp(node_rect.x + 5, node_rect.y + 5, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .select_node => |index| try testing.expectEqual(@as(u32, 0), index),
        else => return error.ExpectedSelectNode,
    }

    // Transform is above Components/Add Component in the inspector.
    const transform_row = shell.debugRect("inp-x").?;
    const components_heading = shell.debugRect("inspector-components-heading").?;
    try testing.expect(transform_row.y < components_heading.y);
    const add_heading = shell.debugRect("inspector-add-heading").?;
    try testing.expect(components_heading.y < add_heading.y);
    try testing.expect(shell.debugRect("component-choice-1") != null);

    // Editing a generated component field commits through the shell action boundary.
    const field_rect = shell.debugRect("cf-0-0").?;
    shell.clearActions();
    try testing.expect(shell.pointerDown(field_rect.x + field_rect.width * 0.5, field_rect.y + field_rect.height * 0.5, 0));
    try testing.expect(shell.pointerUp(field_rect.x + field_rect.width * 0.5, field_rect.y + field_rect.height * 0.5, 0));
    _ = shell.keyDown(ui.input.key_letter_base + 0, ui.input.modifier_ctrl);
    _ = shell.keyDown(ui.input.key_letter_base + 1, ui.input.modifier_ctrl);
    try testing.expect(shell.input.textInputUtf8(&shell.world, "true"));
    try testing.expect(shell.keyDown(ui.input.key_enter, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .set_component_field => |field| {
            try testing.expectEqual(@as(u32, 0), field.schema_index);
            try testing.expectEqual(@as(u32, 0), field.field_index);
            try testing.expectEqualStrings("true", field.text[0..field.text_len]);
        },
        else => return error.ExpectedComponentFieldAction,
    }

    // Scrolling the virtual scene list triggers a resync window shift.
    shell.clearActions();
    const list_rect = shell.debugRect("scene-list").?;
    try testing.expect(shell.wheel(list_rect.x + 10, list_rect.y + 10, 0, 500));
    try testing.expect(shell.takeNeedsResync());
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("node-row-0") == null);
    try testing.expect(shell.debugRect("node-row-22") != null);
}

test "editor shell 6c tile authoring previews, layer controls, and reference actions" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    const preview_ids = [_]u32{ 101, 102, 103, 104, 105 };
    const auto_set_preview_ids = [_]u32{ 301, 302 };
    const auto_sets = [_][]const u8{ "Ground", "Rock" };
    const layers = [_]TileLayerRow{
        .{ .index = 0, .name = "Grass", .kind = "plain", .visible = true, .locked = false, .active = true },
        .{ .index = 1, .name = "Sand", .kind = "auto_tile", .visible = true, .locked = false, .active = false },
    };
    var view = View{
        .project_name = "Demo",
        .scene_path = "scenes/world.scene",
        .status = "Ready",
        .active_panel = .tools,
        .tile_authoring = .{
            .details = "island_map - Grass",
            .tileset_name = "island",
            .tile_width = 16,
            .tile_height = 16,
            .tile_count = 5,
            .active_layer = 0,
            .layer_count = 2,
            .palette_tile = 1,
            .active_auto_set = "Ground",
            .auto_set_names = &auto_sets,
            .auto_slots = .{ 1, 2, 3, 4, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
            .layers = &layers,
            .tile_preview_ids = &preview_ids,
            .mask_preview_ids = .{ 201, 202, 203, 204, 205, 206, 207, 208, 209, 210, 211, 212, 213, 214, 215, 216 },
            .mask_tile_preview_ids = .{ 301, 302, 303, 304, 305, 306, 307, 308, 309, 310, 311, 312, 313, 314, 315, 316 },
            .auto_set_preview_ids = &auto_set_preview_ids,
        },
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("palette-tile-1") != null);
    try testing.expect(shell.debugRect("mask-image-0") != null);
    try testing.expect(shell.debugRect("mask-tile-0") != null);
    try testing.expect(shell.debugRect("auto-set-preview-0") != null);
    try testing.expect(shell.debugRect("tile-layer-1") != null);
    try testing.expect(shell.debugRect("tile-slice-0") != null);
    try testing.expectEqual(@as(u32, 301), shell.world.get(shell.keys.get("mask-tile-0").?, components.Image).?.texture);
    try testing.expectEqual(@as(u32, 302), shell.world.get(shell.keys.get("mask-tile-1").?, components.Image).?.texture);
    try testing.expectEqual(@as(u32, 301), shell.world.get(shell.keys.get("auto-set-preview-0").?, components.Image).?.texture);
    try testing.expectEqual(@as(u32, 302), shell.world.get(shell.keys.get("auto-set-preview-1").?, components.Image).?.texture);

    shell.clearActions();
    _ = shell.scrollKeyIntoView("palette-tile-2");
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    const palette_rect = shell.debugRect("palette-tile-2").?;
    try testing.expect(shell.pointerDown(palette_rect.x + palette_rect.width * 0.5, palette_rect.y + palette_rect.height * 0.5, 0));
    try testing.expect(shell.pointerUp(palette_rect.x + palette_rect.width * 0.5, palette_rect.y + palette_rect.height * 0.5, 0));
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .select_palette_tile => |tile_id| try testing.expectEqual(@as(u32, 2), tile_id),
        else => return error.ExpectedPaletteAction,
    }

    shell.clearActions();
    _ = shell.scrollKeyIntoView("tile-add-plain");
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    const plain_rect = shell.debugRect("tile-add-plain").?;
    try testing.expect(shell.pointerDown(plain_rect.x + plain_rect.width * 0.5, plain_rect.y + plain_rect.height * 0.5, 0));
    try testing.expect(shell.pointerUp(plain_rect.x + plain_rect.width * 0.5, plain_rect.y + plain_rect.height * 0.5, 0));
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .add_plain_layer => {},
        else => return error.ExpectedAddLayerAction,
    }

    view.active_panel = .reference;
    view.reference_path = "assets/reference.ppm";
    view.reference_visible = true;
    view.reference_opacity = 0.5;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("btn-reference-choose") != null);
    shell.clearActions();
    const hide_rect = shell.debugRect("btn-reference-toggle").?;
    try testing.expect(shell.pointerDown(hide_rect.x + hide_rect.width * 0.5, hide_rect.y + hide_rect.height * 0.5, 0));
    try testing.expect(shell.pointerUp(hide_rect.x + hide_rect.width * 0.5, hide_rect.y + hide_rect.height * 0.5, 0));
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .set_reference_visible => |visible| try testing.expect(!visible),
        else => return error.ExpectedReferenceAction,
    }
}

test "editor shell assets pane scrolls without overlapping action panels" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var rows: [18]AssetRow = undefined;
    for (&rows, 0..) |*row, index| {
        row.* = .{
            .index = @intCast(index),
            .kind = .mesh,
            .name = "asset",
            .path = "assets/a.obj",
            .detail = "",
            .status = .ok,
            .selected = index == 0,
        };
    }
    var issues: [10]ValidationRow = undefined;
    for (&issues, 0..) |*row, index| {
        row.* = .{
            .index = @intCast(index),
            .severity = .warning,
            .message = "issue",
            .scene_path = "scenes/main.scene",
            .node_name = "",
            .field_hint = "",
        };
    }
    const view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Ready",
        .active_panel = .assets,
        .asset_rows = &rows,
        .selected_asset = 0,
        .selected_asset_name = "asset",
        .selected_asset_kind = "mesh",
        .selected_asset_path = "assets/a.obj",
        .validation_ran = true,
        .validation_errors = 1,
        .validation_warnings = 9,
        .validation_rows = &issues,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });

    const scroll_rect = shell.debugRect("side-panel-scroll").?;
    const content_rect = shell.debugRect("side-panel-content").?;
    const list_rect = shell.debugRect("asset-list").?;
    const selected_rect = shell.debugRect("asset-selected-info").?;
    const actions_rect = shell.debugRect("asset-actions").?;
    const validation_rect = shell.debugRect("validation-list").?;
    // Content grows past the viewport instead of collapsing headings and overlapping panels.
    try testing.expect(content_rect.height > scroll_rect.height);
    try testing.expect(selected_rect.height > 0);
    try testing.expect(list_rect.y + list_rect.height <= actions_rect.y);
    try testing.expect(actions_rect.y + actions_rect.height <= validation_rect.y);

    const scroll_entity = shell.keys.get("side-panel-scroll").?;
    const extents = shell.input.scrollExtents(&shell.world, scroll_entity);
    try testing.expectApproxEqAbs(content_rect.height - scroll_rect.height, extents[1], 0.01);

    // The asset list and action panels share the panel scroll, so the last asset
    // and the actions below it scroll into view together.
    const panel_bottom = scroll_rect.y + scroll_rect.height;
    try testing.expect(shell.scrollKeyIntoView("asset-row-17"));
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    const last_asset = shell.debugRect("asset-row-17").?;
    const scrolled_actions = shell.debugRect("asset-actions").?;
    try testing.expect(last_asset.y >= scroll_rect.y);
    try testing.expect(last_asset.y + last_asset.height <= panel_bottom);
    try testing.expect(scrolled_actions.y < actions_rect.y);

    // Validation rows are in the same scroll flow and also become visible.
    _ = shell.scrollKeyIntoView("validation-row-0");
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    const scrolled_issue = shell.debugRect("validation-row-0").?;
    try testing.expect(scrolled_issue.y >= scroll_rect.y);
    try testing.expect(scrolled_issue.y + scrolled_issue.height <= panel_bottom);
}

test "editor shell 7 exposes ported node, model, and legacy component controls" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    const model_params = [_]ModelParamRow{
        .{ .index = 0, .name = "width", .input_id = "inp-mw", .value = "1.000" },
        .{ .index = 1, .name = "extra", .input_id = "inp-mp-1", .value = "2.000" },
    };
    const terrain_fields = [_]LegacyFieldRow{
        .{ .id = "inp-terrain-amplitude", .label = "Amplitude", .value = "7", .field = 0 },
    };
    const view = View{
        .project_name = "Demo",
        .scene_path = "scenes/world.scene",
        .status = "Ready",
        .active_panel = .inspector,
        .inspector = .{
            .has_selection = true,
            .name = "Terrain 1",
            .visible = true,
            .model = .{ .has_model = true, .name = "crate", .params = &model_params },
            .terrain = .{ .visible = true, .fields = &terrain_fields },
        },
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("inp-name") != null);
    try testing.expect(shell.debugRect("inp-x") != null);
    try testing.expect(shell.debugRect("inp-mw") != null);
    try testing.expect(shell.debugRect("inp-mp-1") != null);
    try testing.expect(shell.debugRect("inp-terrain-amplitude") != null);
    try testing.expect(shell.debugRect("btn-model-override-tint") != null);

    shell.clearActions();
    const toggle_rect = shell.debugRect("inp-visible").?;
    const tx = toggle_rect.x + toggle_rect.width * 0.5;
    const ty = toggle_rect.y + toggle_rect.height * 0.5;
    try testing.expect(shell.pointerDown(tx, ty, 0));
    try testing.expect(shell.pointerUp(tx, ty, 0));
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .toggle_visible => {},
        else => return error.ExpectedToggleVisibleAction,
    }

    shell.clearActions();
    const tint_rect = shell.debugRect("btn-model-override-tint").?;
    const mx = tint_rect.x + tint_rect.width * 0.5;
    const my = tint_rect.y + tint_rect.height * 0.5;
    try testing.expect(shell.pointerDown(mx, my, 0));
    try testing.expect(shell.pointerUp(mx, my, 0));
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .override_model_tint => {},
        else => return error.ExpectedModelTintAction,
    }
}

test "editor shell 7 resets panel scroll on tab change and selects scenes" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    const scenes = [_]SceneFileRow{
        .{ .index = 0, .path = "scenes/main.scene", .active = true, .dirty = false },
        .{ .index = 1, .path = "scenes/level2.scene", .active = false, .dirty = false },
    };
    var view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Ready",
        .active_panel = .inspector,
        .inspector = .{ .has_selection = true, .name = "Node", .visible = true },
        .scene_files = &scenes,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    const scroll_key = shell.keys.get("side-panel-scroll").?;
    shell.input.scroll_offsets.put(testing.allocator, scroll_key.toBits(), .{ 0, 320 }) catch return error.OutOfMemory;
    view.active_panel = .file;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expectEqual(@as(f32, 0), shell.input.scrollOffset(scroll_key)[1]);
    const row_rect = shell.debugRect("scene-row-1").?;
    try testing.expect(row_rect.y >= 0);
    shell.clearActions();
    try testing.expect(shell.pointerDown(row_rect.x + row_rect.width * 0.5, row_rect.y + row_rect.height * 0.5, 0));
    try testing.expect(shell.pointerUp(row_rect.x + row_rect.width * 0.5, row_rect.y + row_rect.height * 0.5, 0));
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .select_scene => |index| try testing.expectEqual(@as(u32, 1), index),
        else => return error.ExpectedSelectSceneAction,
    }
}

test "editor shell 6a mobile layout uses viewport-first tabs and drawer" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var view = View{
        .project_name = "Mobile Demo",
        .scene_path = "scenes/main.scene",
        .status = "Ready",
        .mobile = true,
        .mobile_panel = .scene,
        .active_panel = .scene,
        .drawer_open = false,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 420, .height = 760 });
    try testing.expect(shell.debugRect("scene-panel") == null);
    try testing.expect(shell.debugRect("side-panel") == null);
    try testing.expect(shell.debugRect("mobile-tabs") != null);
    try testing.expect(shell.debugRect("btn-dock-side") == null);
    const viewport = shell.viewportRect();
    try testing.expect(viewport.width > 400);
    try testing.expect(viewport.height > 550);

    view.drawer_open = true;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 420, .height = 760 });
    const drawer = shell.debugRect("side-panel").?;
    try testing.expect(drawer.width > 300);
    try testing.expect(drawer.height > 500);
    try testing.expect(drawer.x < 1);

    // Mobile tab action uses the mobile panel command.
    shell.clearActions();
    const tools_rect = shell.debugRect("m-tab-tools").?;
    const tx = tools_rect.x + tools_rect.width * 0.5;
    const ty = tools_rect.y + tools_rect.height * 0.5;
    try testing.expect(shell.pointerDown(tx, ty, 0));
    try testing.expect(shell.pointerUp(tx, ty, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .select_mobile_panel => |selected| try testing.expectEqual(Panel.tools, selected),
        else => return error.ExpectedMobilePanelAction,
    }
}

test "editor shell mobile safe-area padding keeps bottom controls above system navigation" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    const view = View{
        .project_name = "Edge to edge",
        .scene_path = "scenes/main.scene",
        .status = "Ready",
        .mobile = true,
        .mobile_panel = .scene,
        .active_panel = .scene,
        .safe_area = .{ 4, 20, 0, 48 },
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 420, .height = 760 });
    const topbar = shell.debugRect("topbar").?;
    try testing.expect(topbar.y >= 19.5);
    const tabs = shell.debugRect("mobile-tabs").?;
    const statusbar = shell.debugRect("statusbar").?;
    try testing.expect(statusbar.y + statusbar.height <= 760.0 - 48.0 + 0.1);
    try testing.expect(tabs.y + tabs.height <= statusbar.y + 0.1);
    const viewport = shell.viewportRect();
    try testing.expect(viewport.x >= 3.5);
    try testing.expect(viewport.y >= 63.0);
}

test "editor shell code editor keeps diagnostics above safe-area keyboard inset" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    const spans = [_]CodeSpan{.{ .text = "local x = 1", .kind = .plain }};
    const lines = [_]CodeLineView{.{ .spans = spans[0..] }};
    const diag_lines = [_][]const u8{"test.luau:1: Expected ')'"};
    const view = View{
        .project_name = "Mobile Code",
        .scene_path = "scenes/main.scene",
        .status = "Ready",
        .mobile = true,
        .mobile_panel = .scene,
        .active_panel = .scene,
        .safe_area = .{ 0, 20, 0, 300 },
        .code_editor = .{
            .open = true,
            .script_name = "test.luau",
            .script_path = "scripts/test.luau",
            .lines = lines[0..],
            .total_lines = 1,
            .area_height = 168,
            .visible_lines = 8,
            .has_error = true,
            .error_line = 1,
            .diagnostic_lines = diag_lines[0..],
        },
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 420, .height = 760 });
    const header = shell.debugRect("code-editor-header").?;
    try testing.expect(header.y >= 30.0);
    const diagnostics = shell.debugRect("code-editor-diagnostics").?;
    try testing.expect(diagnostics.y + diagnostics.height <= 760.0 - 300.0 + 0.1);
}

test "editor shell font scale control rescales chrome text and emits scale actions" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    const view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Editor ready",
        .profiler = "frame 1.0ms",
        .active_panel = .tools,
        .node_count = 0,
        .script_count = 0,
        .font_scale = 1.5,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });

    // The Tools pane exposes the FONT scale controls.
    try testing.expect(shell.debugRect("tools-font-heading") != null);
    try testing.expect(shell.debugRect("tools-font-scale") != null);
    try testing.expect(shell.debugRect("font-scale-up") != null);
    try testing.expect(shell.debugRect("font-scale-down") != null);
    try testing.expect(shell.debugRect("font-scale-reset") != null);
    try testing.expect(shell.debugRect("font-scale-half") != null);
    try testing.expect(shell.debugRect("font-scale-double") != null);

    // Chrome text pixel sizes are scaled by the view font scale.
    const info_entity = shell.keys.get("pane-tools-info").?;
    const info_text = shell.world.get(info_entity, components.Text).?;
    try testing.expectApproxEqAbs(info_text.pixel_size, 18, 0.01);

    // Clicking Font + emits a set_font_scale action with the next step.
    shell.clearActions();
    const up_rect = shell.debugRect("font-scale-up").?;
    const px = up_rect.x + up_rect.width * 0.5;
    const py = up_rect.y + up_rect.height * 0.5;
    try testing.expect(shell.pointerDown(px, py, 0));
    try testing.expect(shell.pointerUp(px, py, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .set_font_scale => |scale| try testing.expectApproxEqAbs(scale, 1.6, 0.01),
        else => return error.ExpectedFontScaleAction,
    }

    // Reset emits scale 1.
    shell.clearActions();
    const reset_rect = shell.debugRect("font-scale-reset").?;
    const rpx = reset_rect.x + reset_rect.width * 0.5;
    const rpy = reset_rect.y + reset_rect.height * 0.5;
    try testing.expect(shell.pointerDown(rpx, rpy, 0));
    try testing.expect(shell.pointerUp(rpx, rpy, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .set_font_scale => |scale| try testing.expectApproxEqAbs(scale, 1.0, 0.01),
        else => return error.ExpectedFontScaleAction,
    }
}

test "editor shell full screen toggle is gated on play and hides chrome in game mode" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Editor ready",
        .profiler = "frame 1.0ms",
        .active_panel = .inspector,
        .node_count = 0,
        .script_count = 0,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });

    // The full screen toggle is hidden while the game is not running.
    try testing.expect(shell.debugRect("btn-fullscreen") == null);

    // While playing, the toggle appears over the view area.
    view.playing = true;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    const toggle_rect = shell.debugRect("btn-fullscreen").?;
    const viewport_rect = shell.viewportRect();
    try testing.expect(toggle_rect.x >= viewport_rect.x - 0.01);
    try testing.expect(toggle_rect.x + toggle_rect.width <= viewport_rect.x + viewport_rect.width + 0.01);

    // Clicking the toggle queues the full screen action.
    shell.clearActions();
    const px = toggle_rect.x + toggle_rect.width * 0.5;
    const py = toggle_rect.y + toggle_rect.height * 0.5;
    try testing.expect(shell.pointerDown(px, py, 0));
    try testing.expect(shell.pointerUp(px, py, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .toggle_fullscreen => {},
        else => return error.ExpectedToggleFullScreenAction,
    }

    // Game mode hides the editor chrome but keeps the toggle (play is active).
    view.fullscreen = true;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("topbar") == null);
    try testing.expect(shell.debugRect("statusbar") == null);
    try testing.expect(shell.debugRect("side-panel") == null);
    try testing.expect(shell.debugRect("scene-panel") == null);
    // The viewport still exists and the toggle remains visible.
    const game_viewport = shell.viewportRect();
    try testing.expect(game_viewport.width > 800);
    try testing.expect(game_viewport.height > 600);
    try testing.expect(shell.debugRect("btn-fullscreen") != null);
}

test "editor shell pixel editor builds an exclusive screen and restores the normal shell" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Editor ready",
        .profiler = "frame 1.0ms",
        .active_panel = .assets,
        .node_count = 0,
        .script_count = 0,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("topbar") != null);
    try testing.expect(shell.debugRect("viewport") != null);

    view.pixel_editor = .{
        .open = true,
        .asset_name = "tiles_png",
        .source_name = "assets/tiles.png",
        .width = 768,
        .height = 256,
        .dirty = true,
        .can_undo = true,
        .zoom_percent = 200,
        .tile_grid = true,
        .grid_visible = true,
        .status = "Changes affect every asset using assets/tiles.png",
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });

    // Normal shell nodes are removed rather than hidden; only the pixel editor is built.
    try testing.expect(shell.debugRect("topbar") == null);
    try testing.expect(shell.debugRect("scene-panel") == null);
    try testing.expect(shell.debugRect("viewport") == null);
    try testing.expect(shell.debugRect("pixel-topbar") != null);
    const canvas = shell.debugRect("pixel-canvas-region") orelse return error.MissingPixelCanvas;
    try testing.expect(canvas.width > 900 and canvas.height > 400);
    try testing.expect(shell.debugRect("pixel-color-15") != null);
    try testing.expect(shell.debugRect("pixel-alpha-row") != null);
    try testing.expect(shell.debugRect("btn-pixel-toggle-grid") != null);

    // Palette swatch and alpha buttons emit dedicated pixel actions.
    shell.clearActions();
    const swatch = shell.debugRect("pixel-color-15").?;
    try testing.expect(shell.pointerDown(swatch.x + swatch.width * 0.5, swatch.y + swatch.height * 0.5, 0));
    try testing.expect(shell.pointerUp(swatch.x + swatch.width * 0.5, swatch.y + swatch.height * 0.5, 0));
    try testing.expect(shell.actions.items.len > 0);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .pixel_editor_set_color => |index| try testing.expectEqual(@as(u8, 15), index),
        else => return error.ExpectedPixelColorAction,
    }
    shell.clearActions();
    const alpha = shell.debugRect("btn-pixel-alpha-128").?;
    try testing.expect(shell.pointerDown(alpha.x + alpha.width * 0.5, alpha.y + alpha.height * 0.5, 0));
    try testing.expect(shell.pointerUp(alpha.x + alpha.width * 0.5, alpha.y + alpha.height * 0.5, 0));
    try testing.expect(shell.actions.items.len > 0);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .pixel_editor_set_alpha => |value| try testing.expectEqual(@as(u8, 128), value),
        else => return error.ExpectedPixelAlphaAction,
    }

    // Hiding the tile grid keeps its toggle reachable and changes the label.
    view.pixel_editor.grid_visible = false;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("btn-pixel-toggle-grid") != null);
    shell.clearActions();
    const grid_toggle = shell.debugRect("btn-pixel-toggle-grid").?;
    try testing.expect(shell.pointerDown(grid_toggle.x + grid_toggle.width * 0.5, grid_toggle.y + grid_toggle.height * 0.5, 0));
    try testing.expect(shell.pointerUp(grid_toggle.x + grid_toggle.width * 0.5, grid_toggle.y + grid_toggle.height * 0.5, 0));
    try testing.expect(shell.actions.items.len > 0);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .pixel_editor_toggle_grid => {},
        else => return error.ExpectedPixelGridAction,
    }

    // The RGBA colour picker popup exposes sliders and apply/cancel actions.
    view.pixel_editor.grid_visible = true;
    view.pixel_editor.color_picker_open = true;
    view.pixel_editor.color_draft = .{ 12, 34, 56, 78 };
    view.pixel_editor.palette_index = 4;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("pixel-color-picker-backdrop") != null);
    try testing.expect(shell.debugRect("btn-pixel-color-apply") != null);
    try testing.expect(shell.debugRect("btn-pixel-color-cancel") != null);
    try testing.expect(shell.debugRect("pixel-color-slider-0") != null);
    try testing.expect(shell.debugRect("pixel-color-slider-3") != null);
    try testing.expect(shell.debugRect("pixel-color-value-3") != null);
    shell.clearActions();
    const color_slider = shell.debugRect("pixel-color-slider-0").?;
    const slider_x = color_slider.x + color_slider.width - 1;
    const slider_y = color_slider.y + color_slider.height * 0.5;
    try testing.expect(shell.pointerDown(slider_x, slider_y, 0));
    try testing.expect(shell.pointerUp(slider_x, slider_y, 0));
    try testing.expect(shell.actions.items.len > 0);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .pixel_editor_color_channel => |channel| {
            try testing.expectEqual(@as(u8, 0), channel.channel);
            try testing.expect(channel.value >= 250);
        },
        else => return error.ExpectedPixelColorChannelAction,
    }
    shell.clearActions();
    try testing.expect(shell.focusKey("pixel-color-value-1"));
    _ = shell.keyDown(ui.input.key_letter_base + 0, ui.input.modifier_ctrl);
    try testing.expect(shell.input.textInputUtf8(&shell.world, "77"));
    _ = shell.keyDown(ui.input.key_enter, 0);
    try testing.expect(shell.actions.items.len > 0);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .pixel_editor_color_channel_text => |change| {
            try testing.expectEqual(@as(u8, 1), change.channel);
            try testing.expectEqualStrings("77", change.text.slice());
        },
        else => return error.ExpectedPixelColorTextAction,
    }
    shell.clearActions();
    const apply_color = shell.debugRect("btn-pixel-color-apply").?;
    try testing.expect(shell.pointerDown(apply_color.x + apply_color.width * 0.5, apply_color.y + apply_color.height * 0.5, 0));
    try testing.expect(shell.pointerUp(apply_color.x + apply_color.width * 0.5, apply_color.y + apply_color.height * 0.5, 0));
    try testing.expect(shell.actions.items.len > 0);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .pixel_editor_color_apply => {},
        else => return error.ExpectedPixelColorApplyAction,
    }

    // The unsaved-close overlay is part of the same exclusive tree.
    view.pixel_editor.color_picker_open = false;
    view.pixel_editor.confirm_close = true;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("pixel-confirm-backdrop") != null);
    try testing.expect(shell.debugRect("btn-pixel-confirm-save") != null);

    // Closing rebuilds the normal editor shell with the Assets panel intact.
    view.pixel_editor = .{};
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("pixel-topbar") == null);
    try testing.expect(shell.debugRect("pixel-canvas-region") == null);
    try testing.expect(shell.debugRect("topbar") != null);
    try testing.expect(shell.debugRect("viewport") != null);
    try testing.expect(shell.debugRect("side-panel") != null);
}

test "editor shell code editor builds an exclusive full-screen screen and restores the normal shell" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    const spans = [_]CodeSpan{.{ .text = "local x = 1", .kind = .plain }};
    const lines = [_]CodeLineView{.{ .spans = spans[0..] }};
    var view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Ready",
        .active_panel = .scripts,
        .code_editor = .{
            .open = true,
            .script_name = "main",
            .script_path = "scripts/main.luau",
            .lines = lines[0..],
            .total_lines = 1,
            .area_height = 200,
            .visible_lines = 10,
        },
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });

    // Normal shell nodes are not built behind the exclusive code screen.
    try testing.expect(shell.debugRect("topbar") == null);
    try testing.expect(shell.debugRect("scene-panel") == null);
    try testing.expect(shell.debugRect("viewport") == null);
    try testing.expect(shell.debugRect("statusbar") == null);
    try testing.expect(shell.debugRect("code-editor-backdrop") != null);
    const area = shell.debugRect("code-editor-area") orelse return error.MissingCodeArea;
    try testing.expect(area.width > 1000);
    try testing.expect(area.height > 400);
    try testing.expect(shell.debugRect("code-editor-diagnostics") != null);

    // Closing returns to the normal editor shell.
    view.code_editor = .{};
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("code-editor-area") == null);
    try testing.expect(shell.debugRect("topbar") != null);
    try testing.expect(shell.debugRect("scene-panel") != null);
    try testing.expect(shell.debugRect("viewport") != null);
}

fn clickProjectMenuButton(shell: *Shell, key: []const u8) !void {
    const rect = shell.debugRect(key) orelse return error.MissingProjectMenuButton;
    const px = rect.x + rect.width * 0.5;
    const py = rect.y + rect.height * 0.5;
    try testing.expect(shell.pointerDown(px, py, 0));
    try testing.expect(shell.pointerUp(px, py, 0));
}

test "editor shell project menu builds an exclusive screen with actions and restores the normal shell" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var view = View{
        .project_name = "Demo",
        .status = "Ready",
        .profiler = "frame 0ms",
        .project_menu = .{
            .open = true,
            .continue_available = false,
            .status = "Choose a project to continue.",
            .examples = &[_]ProjectMenuExampleRow{
                .{ .index = 0, .id = "animal-hospital", .name = "Animal Hospital", .detail = "Hospital demo" },
            },
        },
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });

    // The project menu is the exclusive screen while open.
    try testing.expect(shell.debugRect("root") != null);
    try testing.expect(shell.debugRect("topbar") == null);
    try testing.expect(shell.debugRect("viewport") == null);
    try testing.expect(shell.debugRect("project-menu") != null);
    try testing.expect(shell.debugRect("project-menu-panel") != null);
    try testing.expect(shell.debugRect("project-menu-status") != null);
    for ([_][]const u8{ "btn-project-continue", "btn-project-new", "btn-project-folder", "btn-project-zip", "btn-project-examples" }) |key| {
        try testing.expect(shell.debugRect(key) != null);
    }

    // Continue is disabled until a saved project is known.
    const continue_entity = shell.keys.get("btn-project-continue").?;
    const continue_button = shell.world.get(continue_entity, components.Button).?;
    try testing.expect(continue_button.disabled);

    // Continuing with a saved project enables the Continue button.
    view.project_menu.continue_available = true;
    view.project_menu.continue_name = "Saved Project";
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    const continue_button_enabled = shell.world.get(continue_entity, components.Button).?;
    try testing.expect(!continue_button_enabled.disabled);

    // Menu button clicks emit the matching actions.
    shell.clearActions();
    try clickProjectMenuButton(&shell, "btn-project-new");
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .project_menu_new => {},
        else => return error.ExpectedNewProjectAction,
    }
    shell.clearActions();
    try clickProjectMenuButton(&shell, "btn-project-folder");
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .project_menu_folder => {},
        else => return error.ExpectedFolderAction,
    }
    shell.clearActions();
    try clickProjectMenuButton(&shell, "btn-project-zip");
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .project_menu_zip => {},
        else => return error.ExpectedZipAction,
    }
    shell.clearActions();
    try clickProjectMenuButton(&shell, "btn-project-continue");
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .project_menu_continue => {},
        else => return error.ExpectedContinueAction,
    }

    // The examples list can be toggled on the menu.
    view.project_menu.examples_open = true;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("project-example-list") != null);
    try testing.expect(shell.debugRect("project-example-row-0") != null);
    try testing.expect(shell.debugRect("btn-project-load-example") != null);
    shell.clearActions();
    try clickProjectMenuButton(&shell, "project-example-row-0");
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .project_menu_select_example => |index| try testing.expectEqual(@as(u32, 0), index),
        else => return error.ExpectedSelectExampleAction,
    }
    shell.clearActions();
    try clickProjectMenuButton(&shell, "btn-project-load-example");
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .project_menu_load_example => |index| try testing.expectEqual(@as(u32, 0), index),
        else => return error.ExpectedLoadExampleAction,
    }

    // Closing the examples list removes its nodes.
    view.project_menu.examples_open = false;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("project-example-list") == null);
    try testing.expect(shell.debugRect("project-example-row-0") == null);
    try testing.expect(shell.debugRect("btn-project-load-example") == null);

    // Closing the menu restores the normal shell.
    view.project_menu.open = false;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.debugRect("project-menu") == null);
    try testing.expect(shell.debugRect("btn-project-new") == null);
    try testing.expect(shell.debugRect("topbar") != null);
    try testing.expect(shell.debugRect("viewport") != null);
}
