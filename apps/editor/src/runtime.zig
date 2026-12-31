//! Shared Loomis editor runtime: owns ProjectSession, EditorState, preview/play worlds,
//! the real RHI viewport, and the shared ECS UI editor shell.

const std = @import("std");
const builtin = @import("builtin");
const editor_ui_mod = @import("editor_ui.zig");
const loomis = @import("loomis");
const project = loomis.project;
const model = loomis.model;
const model_definition = loomis.model_definition;
const model_io = loomis.model_io;
const scene_document = loomis.scene_document;
const prefab_mod = loomis.prefab;
const collision_mod = loomis.collision;
const animation_mod = loomis.animation;
const data_assets_mod = loomis.data_assets;
const scenario_mod = project.scenario;
const tile_assets = loomis.tile_assets;
const level_geometry = loomis.level_geometry;
const first_person = loomis.first_person;
const scene_runtime = loomis.scene_runtime;
const editor = loomis.editor;
const pixel_document = editor.pixel_document;
const gizmo = editor.gizmo;
const viewport_2d = editor.viewport_2d;
const component_schema = editor.component_schema;
const behavior_schema = loomis.behavior_schema;
const script_runtime_mod = editor.script_runtime;
const validation_mod = editor.project_validation;
const ecs = loomis.ecs;
const scene_mod = loomis.scene;
const render = loomis.render;
const comp = render.components;
const rhi = render.rhi;
const scene_renderer = render.scene_renderer;
const mesh_data = render.mesh;
const types = render.types;
const math = render.math;
const ppm = loomis.assets.ppm;
const gltf_asset = loomis.assets.gltf;
const png_asset = loomis.assets.png;
const obj_asset = loomis.assets.obj;
const stl_asset = loomis.assets.stl;
const three_mf_asset = loomis.assets.three_mf;

const Allocator = std.mem.Allocator;
const Id = loomis.Id;

const editor_box_specs = [_]model.ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 1.0 } },
    .{ .name = "height", .kind = .float, .default = .{ .float = 1.0 } },
    .{ .name = "depth", .kind = .float, .default = .{ .float = 1.0 } },
};

fn editorBoxGenerator(allocator: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    const width: f32 = @floatCast(@max(params.float("width"), 0.01));
    const height: f32 = @floatCast(@max(params.float("height"), 0.01));
    const depth: f32 = @floatCast(@max(params.float("depth"), 0.01));
    const tint = try allocator.alloc(f32, 4);
    tint[0] = 0.72;
    tint[1] = 0.52;
    tint[2] = 0.88;
    tint[3] = 1.0;
    const fields = try allocator.alloc(model.FieldValue, 3);
    fields[0] = .{ .name = "mesh", .value = .{ .u64 = 1 } };
    fields[1] = .{ .name = "tint", .value = .{ .bytes = std.mem.sliceAsBytes(tint) } };
    fields[2] = .{ .name = "layer_mask", .value = .{ .u64 = 2 } };
    const components = try allocator.alloc(model.GeneratedComponent, 1);
    components[0] = .{ .name = "render.MeshInstance3D", .fields = fields };
    return .{
        .key = "",
        .local = .{ .scale = .{ width, height, depth } },
        .components = components,
    };
}

const editor_box_definition = model.Definition{
    .name = "editor-box",
    .specs = &editor_box_specs,
    .generate = editorBoxGenerator,
};
const builtin_definitions = [_]model.Definition{editor_box_definition};

/// Built-in dual-grid corner sample map (handle 1 in RenderAssets' tilemap table).
const builtin_tilemap_tiles = [_]u32{
    0, 0, 0, 0, 0, 0, 0, 0,
    0, 1, 1, 1, 1, 0, 0, 0,
    0, 1, 2, 2, 1, 1, 1, 0,
    0, 1, 2, 3, 2, 2, 1, 0,
    0, 1, 2, 2, 2, 1, 1, 0,
    0, 0, 1, 1, 1, 1, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0,
};
const script_binder = scene_runtime.ScriptBinder{
    .userdata = null,
    .attach = stubAttach,
    .detach = stubDetach,
};

fn stubAttach(_: ?*anyopaque, _: *ecs.World, _: ecs.Entity, _: []const u8) anyerror!void {}
fn stubDetach(_: ?*anyopaque, _: *ecs.World, _: ecs.Entity) anyerror!void {}

extern fn loomis_host_clipboard_set(text: [*]const u8, length: usize) void;
extern fn loomis_host_clipboard_get(out: [*]u8, capacity: usize) usize;
extern fn loomis_host_write_file(path: [*]const u8, path_len: usize, data: [*]const u8, data_len: usize) c_int;
extern fn loomis_host_pick_folder() c_int;
extern fn loomis_host_pick_files() c_int;
extern fn loomis_host_download_project() c_int;
extern fn loomis_host_persistence_mode() c_int;
extern fn loomis_host_request_fullscreen_landscape() void;
extern fn loomis_analysis_create(definitions: [*]const u8, length: i32) i32;
extern fn loomis_analysis_destroy(session: i32) void;
extern fn loomis_analysis_reset(session: i32) i32;
extern fn loomis_analysis_set_source(session: i32, name: [*]const u8, name_length: i32, source: [*]const u8, source_length: i32) i32;
extern fn loomis_analysis_remove_source(session: i32, name: [*]const u8, name_length: i32) i32;
extern fn loomis_analysis_set_specifier(session: i32, specifier: [*]const u8, specifier_length: i32, module: [*]const u8, module_length: i32) i32;
extern fn loomis_analysis_check(session: i32, module: [*]const u8, module_length: i32) ?[*:0]u8;
extern fn loomis_analysis_complete(session: i32, module: [*]const u8, module_length: i32, line: i32, column: i32) ?[*:0]u8;
extern fn loomis_analysis_free(pointer: ?*anyopaque) void;
extern fn loomis_host_storage_write(key: [*]const u8, key_len: usize, data: [*]const u8, data_len: usize) c_int;
extern fn loomis_host_storage_read(key: [*]const u8, key_len: usize, out: [*]u8, capacity: usize) c_int;
extern fn loomis_host_storage_clear(key: [*]const u8, key_len: usize) c_int;
extern fn loomis_host_audio_play(asset: [*]const u8, asset_len: usize, channel: [*]const u8, channel_len: usize, volume: f32, loop: c_int, fade: f32) c_int;
extern fn loomis_host_audio_stop(channel: [*]const u8, channel_len: usize, fade: f32) c_int;
extern fn loomis_host_audio_volume(channel: [*]const u8, channel_len: usize, volume: f32, fade: f32) c_int;

const CommandKind = enum(c_int) {
    none = 0,
    select_node = 1,
    rename_node = 2,
    set_transform = 3,
    set_script = 4,
    set_visible = 5,
    set_tool = 6,
    set_gizmo = 7,
    set_panel = 8,
    set_mobile_panel = 9,
    toggle_drawer = 10,
    toggle_play = 11,
    save = 12,
    undo = 13,
    redo = 14,
    add_node = 15,
    remove_node = 16,
    set_reference_visible = 17,
    set_reference_opacity = 18,
    choose_reference = 19,
    clear_reference = 20,
    reset_transform = 21,
    reset_camera = 22,
    select_scene = 23,
    new_scene = 24,
    save_all = 25,
    select_script = 26,
    reload_script = 27,
    open_script_ide = 28,
    generate_typings = 29,
    set_model_params = 30,
    override_model_tint = 31,
    remove_model_generated = 32,
    clear_model_overrides = 33,
    add_camera = 34,
    use_camera = 35,
    connect_folder = 36,
    dock_side = 37,
    reset_panel_layout = 38,
    import_project = 39,
    download_project = 40,
    copy_script_path = 41,
    set_model_param = 42,
    add_terrain = 43,
    set_terrain_field = 44,
    add_sdf = 45,
    set_sdf_field = 46,
    add_voxel = 47,
    set_voxel_field = 48,
    add_tilemap = 49,
    set_tilemap_field = 50,
    add_camera_2d = 51,
    set_camera2d_field = 52,
    fit_camera = 53,
    add_tileset = 54,
    add_tilemap_layer = 55,
    set_tilemap_asset_field = 56,
    set_active_layer = 57,
    set_layer_flag = 58,
    move_layer = 59,
    remove_layer = 60,
    select_palette_tile = 61,
    set_tileset_field = 62,
    add_auto_tile_set = 63,
    set_auto_tile_slot = 64,
    set_active_tileset = 65,
    set_active_tilemap = 66,
    new_scene_2d = 67,
    new_script = 68,
    set_auto_tile_set = 69,
    add_component = 70,
    remove_component = 71,
    set_component_field = 72,
    reset_component_field = 73,
    duplicate_node = 74,
    play_here = 75,
    play_pause = 76,
    play_step = 77,
    play_slow = 78,
    play_restart = 79,
    toggle_pause_on_error = 80,
    play_apply_edits = 81,
    play_discard_edits = 82,
    play_toggle_edit = 83,
    play_open_script = 84,
    toggle_multi_select = 85,
    toggle_pivot_center = 86,
    align_selection = 87,
    distribute_selection = 88,
    copy_nodes = 89,
    cut_nodes = 90,
    paste_nodes = 91,
    toggle_lock = 92,
    move_node_up = 93,
    move_node_down = 94,
    outdent_node = 95,
    set_tree_filter = 96,
    clear_tree_filter = 97,
    toggle_snap = 98,
    toggle_grid = 99,
    set_snap_increment = 100,
    toggle_command_palette = 101,
    set_palette_query = 102,
    run_palette_command = 103,
    toggle_shortcuts = 104,
    save_recovery = 105,
    restore_recovery = 106,
    discard_recovery = 107,
    set_level_field = 108,
    level_begin_wall = 109,
    level_finish_wall = 110,
    level_cancel_wall = 111,
    level_add_box = 112,
    level_add_prism = 113,
    level_delete_element = 114,
    level_add_opening = 115,
    level_remove_opening = 116,
    level_select_element = 117,
    _,
};

pub const SceneFile = struct {
    path: []const u8,
    bytes: []const u8,
};

pub const ScriptFile = struct {
    name: []const u8,
    path: []const u8,
    source: []const u8,
};

pub const TextureFile = struct {
    name: []const u8,
    path: []const u8,
    bytes: []const u8,
};

pub const ModelFile = struct {
    name: []const u8,
    path: []const u8,
    bytes: []const u8,
};

pub const MeshFile = struct {
    name: []const u8,
    path: []const u8,
    bytes: []const u8,
    scale: f32 = 1.0,
    fit: ?f32 = null,
};

pub const TileFile = struct {
    name: []const u8,
    path: []const u8,
    bytes: []const u8,
};

pub const LevelFile = struct {
    name: []const u8,
    path: []const u8,
    bytes: []const u8,
};

pub const PrefabFile = struct {
    name: []const u8,
    path: []const u8,
    bytes: []const u8,
};

pub const DataFileKind = enum(u8) { schema = 0, table = 1, scenario = 2, animation = 3 };

pub const DataFile = struct {
    kind: DataFileKind,
    name: []const u8,
    path: []const u8,
    bytes: []const u8,
};

/// Transient project data loaded from a project folder on disk. The arena owns every byte and
/// path string; callers must deinit after handing slices to `Runtime.init` or `openProject`.
pub const ProjectFiles = struct {
    arena: std.heap.ArenaAllocator,
    manifest_bytes: []const u8,
    scenes: []SceneFile,
    scripts: []ScriptFile,
    textures: []TextureFile,
    models: []ModelFile,
    meshes: []MeshFile,
    tiles: []TileFile,
    levels: []LevelFile,
    prefabs: []PrefabFile,
    data_files: []DataFile,

    pub fn deinit(self: *ProjectFiles) void {
        self.arena.deinit();
    }
};

pub fn readProjectFiles(backing: Allocator, io: std.Io, project_dir: []const u8) !ProjectFiles {
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const allocator = arena.allocator();

    const manifest_path = try std.fs.path.join(allocator, &.{ project_dir, "loomis.project" });
    const manifest_bytes = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path, allocator, .limited(4 * 1024 * 1024));
    const parsed = try project.Project.parse(allocator, manifest_bytes);
    if (parsed.scenes.items.len == 0) return error.NoScenesInProject;

    const scenes = try allocator.alloc(SceneFile, parsed.scenes.items.len);
    for (parsed.scenes.items, 0..) |scene_path, index| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, scene_path });
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(32 * 1024 * 1024));
        scenes[index] = .{ .path = scene_path, .bytes = bytes };
    }

    const scripts = try allocator.alloc(ScriptFile, parsed.scripts.items.len);
    for (parsed.scripts.items, 0..) |script, index| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, script.path });
        const source = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(4 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        scripts[index] = .{ .name = script.name, .path = script.path, .source = source };
    }

    const textures = try allocator.alloc(TextureFile, parsed.textures.items.len);
    for (parsed.textures.items, 0..) |texture, index| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, texture.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(16 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        textures[index] = .{ .name = texture.name, .path = texture.path, .bytes = bytes };
    }

    const models = try allocator.alloc(ModelFile, parsed.models.items.len);
    for (parsed.models.items, 0..) |model_file, index| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, model_file.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(4 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        models[index] = .{ .name = model_file.name, .path = model_file.path, .bytes = bytes };
    }

    const tiles = try allocator.alloc(TileFile, parsed.tilesets.items.len + parsed.tilemaps.items.len);
    var tile_index: usize = 0;
    for (parsed.tilesets.items) |tile| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, tile.path });
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(16 * 1024 * 1024));
        tiles[tile_index] = .{ .name = tile.name, .path = tile.path, .bytes = bytes };
        tile_index += 1;
    }
    for (parsed.tilemaps.items) |tile| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, tile.path });
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(16 * 1024 * 1024));
        tiles[tile_index] = .{ .name = tile.name, .path = tile.path, .bytes = bytes };
        tile_index += 1;
    }

    const levels = try allocator.alloc(LevelFile, parsed.levels.items.len);
    for (parsed.levels.items, 0..) |level, index| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, level.path });
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(16 * 1024 * 1024));
        levels[index] = .{ .name = level.name, .path = level.path, .bytes = bytes };
    }

    const meshes = try allocator.alloc(MeshFile, parsed.meshes.items.len);
    for (parsed.meshes.items, 0..) |mesh_file, index| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, mesh_file.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(32 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        meshes[index] = .{
            .name = mesh_file.name,
            .path = mesh_file.path,
            .bytes = bytes,
            .scale = mesh_file.import.scale,
            .fit = mesh_file.import.fit,
        };
    }

    const prefabs = try allocator.alloc(PrefabFile, parsed.prefabs.items.len);
    for (parsed.prefabs.items, 0..) |prefab_file, index| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, prefab_file.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(32 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        prefabs[index] = .{
            .name = prefab_file.name,
            .path = prefab_file.path,
            .bytes = bytes,
        };
    }

    const data_count = parsed.data_schemas.items.len + parsed.data_tables.items.len + parsed.scenarios.items.len + parsed.animations.items.len;
    const data_files = try allocator.alloc(DataFile, data_count);
    var data_index: usize = 0;
    for (parsed.data_schemas.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(16 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        data_files[data_index] = .{ .kind = .schema, .name = asset.name, .path = asset.path, .bytes = bytes };
        data_index += 1;
    }
    for (parsed.data_tables.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(16 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        data_files[data_index] = .{ .kind = .table, .name = asset.name, .path = asset.path, .bytes = bytes };
        data_index += 1;
    }
    for (parsed.scenarios.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(16 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        data_files[data_index] = .{ .kind = .scenario, .name = asset.name, .path = asset.path, .bytes = bytes };
        data_index += 1;
    }
    for (parsed.animations.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(16 * 1024 * 1024)) catch try allocator.dupe(u8, "");
        data_files[data_index] = .{ .kind = .animation, .name = asset.name, .path = asset.path, .bytes = bytes };
        data_index += 1;
    }

    return .{
        .arena = arena,
        .manifest_bytes = manifest_bytes,
        .scenes = scenes,
        .scripts = scripts,
        .textures = textures,
        .models = models,
        .meshes = meshes,
        .tiles = tiles,
        .levels = levels,
        .prefabs = prefabs,
        .data_files = data_files,
    };
}

const EditorTexture = struct {
    name: []u8,
    path: []u8,
    handle: types.TextureHandle,
    width: u32,
    height: u32,
    rgba: []u8 = &.{},
};

const EditorTileset = struct {
    name: []u8,
    asset: tile_assets.Tileset,

    fn deinit(self: *EditorTileset, allocator: Allocator) void {
        allocator.free(self.name);
        self.asset.deinit();
    }
};

const EditorTilemap = struct {
    name: []u8,
    asset: tile_assets.Tilemap,
    render_handle: u32 = 0,

    fn deinit(self: *EditorTilemap, allocator: Allocator) void {
        allocator.free(self.name);
        self.asset.deinit();
    }
};

const EditorLevel = struct {
    name: []u8,
    asset: level_geometry.Level,
    render_handle: u32 = 0,
    colliders: []level_geometry.ColliderBox = &.{},

    fn deinit(self: *EditorLevel, allocator: Allocator) void {
        allocator.free(self.name);
        self.asset.deinit();
        if (self.colliders.len != 0) allocator.free(self.colliders);
        self.* = undefined;
    }
};

const EditorMesh = struct {
    name: []u8,
    base_name: []u8,
    path: []u8,
    handle: u32,
    scale: f32,
    fit: ?f32,
};

const GizmoDragNode = struct {
    id: Id,
    start_transform: model.Transform,
};

const GizmoDrag = struct {
    mode: editor.state.GizmoMode,
    axis: gizmo.Axis,
    node_id: Id,
    start_local: gizmo.ScreenPoint,
    start_transform: model.Transform,
    pivot: [3]f32,
    nodes: []GizmoDragNode = &.{},
    arm: ?gizmo.ArmOnScreen = null,
    ring: ?gizmo.RingOnScreen = null,
    arm_length_world: f32,
};

const BoxSelectDrag = struct {
    start_x: f32,
    start_y: f32,
    current_x: f32,
    current_y: f32,
    additive: bool,
};

const TreeDropMode = enum { before, inside, after };

const TreeDrag = struct {
    node_id: Id,
    start_x: f32,
    start_y: f32,
    active: bool = false,
    target_node_index: ?u32 = null,
    drop_mode: TreeDropMode = .inside,
    target_row_index: ?u32 = null,
    target_rect: [4]f32 = .{ 0, 0, 0, 0 },
};

const CameraDrag = struct {
    button: c_int,
    start_x: f32,
    start_y: f32,
    start_eye: [3]f32,
    start_target: [3]f32,
};

const SideDock = enum(c_int) {
    right = 0,
    left = 1,
};

const PanelSplitter = enum {
    scene,
    side,
};

const PanelDrag = struct {
    splitter: PanelSplitter,
    start_x: f32,
    start_left: f32,
    start_right: f32,
};

fn decodeImage(allocator: Allocator, bytes: []const u8) !ppm.Image {
    if (bytes.len >= png_asset.signature.len and std.mem.eql(u8, bytes[0..png_asset.signature.len], &png_asset.signature)) {
        const image = try png_asset.parse(allocator, bytes);
        return .{ .width = image.width, .height = image.height, .rgba = image.rgba };
    }
    if (std.mem.startsWith(u8, bytes, "P5")) return ppm.parsePgm(allocator, bytes);
    return ppm.parse(allocator, bytes);
}

const ParsedMeshPart = struct {
    name: []const u8,
    data: mesh_data.MeshData,
};

fn parseMeshParts(
    allocator: Allocator,
    base_name: []const u8,
    path: []const u8,
    bytes: []const u8,
    scale: f32,
    fit: ?f32,
    parts: *std.ArrayList(ParsedMeshPart),
) !void {
    if (std.mem.endsWith(u8, path, ".3mf") or std.mem.endsWith(u8, path, ".3MF")) {
        const model_3mf = try three_mf_asset.parse(allocator, bytes);
        if (model_3mf.parts.len == 1) {
            try parts.append(allocator, .{ .name = base_name, .data = model_3mf.parts[0].data() });
        } else {
            for (model_3mf.parts) |part| {
                const part_name = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_name, part.name });
                try parts.append(allocator, .{ .name = part_name, .data = part.data() });
            }
        }
    } else if (std.mem.endsWith(u8, path, ".stl") or std.mem.endsWith(u8, path, ".STL")) {
        const mesh = try stl_asset.parse(allocator, bytes);
        try parts.append(allocator, .{ .name = base_name, .data = mesh.data() });
    } else if (std.mem.endsWith(u8, path, ".gltf") or std.mem.endsWith(u8, path, ".GLTF") or
        std.mem.endsWith(u8, path, ".glb") or std.mem.endsWith(u8, path, ".GLB"))
    {
        const model_gltf = try gltf_asset.parse(allocator, bytes);
        if (model_gltf.parts.len == 1) {
            try parts.append(allocator, .{ .name = base_name, .data = model_gltf.parts[0].data() });
        } else {
            for (model_gltf.parts) |part| {
                const part_name = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_name, part.name });
                try parts.append(allocator, .{ .name = part_name, .data = part.data() });
            }
        }
    } else {
        const mesh = try obj_asset.parse(allocator, bytes);
        try parts.append(allocator, .{ .name = base_name, .data = mesh.data() });
    }
    var factor: f32 = scale;
    if (fit) |target| {
        var bounds = mesh_data.Bounds{};
        for (parts.items) |part| bounds.includeMesh(part.data.vertices);
        const extent = bounds.maxExtent();
        if (!(extent > 0)) return error.DegenerateMeshExtent;
        factor = target / extent;
    }
    if (factor != 1.0) {
        for (parts.items) |part| mesh_data.applyUniformScale(@constCast(part.data.vertices), factor);
    }
}

fn vsub(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn vadd(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

fn vscale(a: [3]f32, amount: f32) [3]f32 {
    return .{ a[0] * amount, a[1] * amount, a[2] * amount };
}

fn vdiv(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] / b[0], a[1] / b[1], a[2] / b[2] };
}

fn vdot(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn vcross(a: [3]f32, b: [3]f32) [3]f32 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

fn vlength(a: [3]f32) f32 {
    return @sqrt(vdot(a, a));
}

fn vnormalize(a: [3]f32) [3]f32 {
    const length = vlength(a);
    if (length == 0) return .{ 0, 0, 0 };
    return vscale(a, 1.0 / length);
}

fn overlayVertex(x: f32, y: f32, color: types.Color) types.Vertex {
    return .{
        .position = .{ x, y, 0 },
        .normal = .{ 0, 0, 1 },
        .uv = .{ 0, 0 },
        .color = color,
    };
}

fn appendOverlayTri(list: *std.ArrayList(types.Vertex), allocator: Allocator, a: gizmo.ScreenPoint, b: gizmo.ScreenPoint, c: gizmo.ScreenPoint, color: types.Color) void {
    list.ensureUnusedCapacity(allocator, 3) catch return;
    list.appendAssumeCapacity(overlayVertex(a.x, a.y, color));
    list.appendAssumeCapacity(overlayVertex(b.x, b.y, color));
    list.appendAssumeCapacity(overlayVertex(c.x, c.y, color));
}

fn appendOverlayQuad(list: *std.ArrayList(types.Vertex), allocator: Allocator, a: gizmo.ScreenPoint, b: gizmo.ScreenPoint, c: gizmo.ScreenPoint, d: gizmo.ScreenPoint, color: types.Color) void {
    appendOverlayTri(list, allocator, a, b, c, color);
    appendOverlayTri(list, allocator, a, c, d, color);
}

fn appendOverlayLine(list: *std.ArrayList(types.Vertex), allocator: Allocator, a: gizmo.ScreenPoint, b: gizmo.ScreenPoint, thickness: f32, color: types.Color) void {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    const length = @sqrt(dx * dx + dy * dy);
    if (length < 0.001) return;
    const nx = -dy / length * thickness * 0.5;
    const ny = dx / length * thickness * 0.5;
    appendOverlayQuad(
        list,
        allocator,
        .{ .x = a.x + nx, .y = a.y + ny },
        .{ .x = b.x + nx, .y = b.y + ny },
        .{ .x = b.x - nx, .y = b.y - ny },
        .{ .x = a.x - nx, .y = a.y - ny },
        color,
    );
}

fn appendOverlayDisc(list: *std.ArrayList(types.Vertex), allocator: Allocator, center: gizmo.ScreenPoint, radius: f32, color: types.Color, segments: usize) void {
    var previous = gizmo.ScreenPoint{ .x = center.x + radius, .y = center.y };
    for (1..segments + 1) |step| {
        const angle = @as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(segments)) * std.math.tau;
        const next = gizmo.ScreenPoint{ .x = center.x + @cos(angle) * radius, .y = center.y + @sin(angle) * radius };
        appendOverlayTri(list, allocator, center, previous, next, color);
        previous = next;
    }
}

fn appendOverlaySquare(list: *std.ArrayList(types.Vertex), allocator: Allocator, center: gizmo.ScreenPoint, half: f32, color: types.Color) void {
    appendOverlayQuad(
        list,
        allocator,
        .{ .x = center.x - half, .y = center.y - half },
        .{ .x = center.x + half, .y = center.y - half },
        .{ .x = center.x + half, .y = center.y + half },
        .{ .x = center.x - half, .y = center.y + half },
        color,
    );
}

fn overlayAxisColor(axis: gizmo.Axis, held: bool) types.Color {
    const base = gizmo.axis_colors[axis.index()];
    const boost: f32 = if (held) 1.35 else 1.0;
    return .{
        .r = @min(base[0] * boost, 1.0),
        .g = @min(base[1] * boost, 1.0),
        .b = @min(base[2] * boost, 1.0),
        .a = 1.0,
    };
}

fn snapScalar(value: f32, step: f32) f32 {
    if (!(step > 0.0) or !std.math.isFinite(step) or !std.math.isFinite(value)) return value;
    const snapped = @round(value / step) * step;
    return if (snapped == 0.0) 0.0 else snapped;
}

fn fieldNumber(fields: []const model.FieldValue, name: []const u8) ?f64 {
    for (fields) |field| {
        if (!std.mem.eql(u8, field.name, name)) continue;
        return switch (field.value) {
            .f32 => |value| @floatCast(value),
            .f64 => |value| value,
            .i64 => |value| @floatFromInt(value),
            .u64 => |value| @floatFromInt(value),
            .boolean => |value| if (value) 1.0 else 0.0,
            .bytes => null,
        };
    }
    return null;
}

fn runtimeClipboardWrite(context: ?*anyopaque, text: []const u8) void {
    const self: *Runtime = @ptrCast(@alignCast(context orelse return));
    self.writeClipboard(text);
}

fn runtimeClipboardRead(context: ?*anyopaque, out: []u8) usize {
    const self: *Runtime = @ptrCast(@alignCast(context orelse return 0));
    return self.readClipboard(out);
}

fn runtimeProjectFileWritten(context: ?*anyopaque, relative_path: []const u8) void {
    const self: *Runtime = @ptrCast(@alignCast(context orelse return));
    self.notifyFileWritten(relative_path);
}

fn hostPersistenceMode() c_int {
    if (comptime builtin.target.os.tag != .freestanding) return 0;
    return loomis_host_persistence_mode();
}

fn tokenizeCommand(allocator: Allocator, command: []const u8) !std.ArrayList([]const u8) {
    var args: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (args.items) |item| allocator.free(item);
        args.deinit(allocator);
    }
    var current: std.ArrayList(u8) = .empty;
    defer current.deinit(allocator);
    var quote: u8 = 0;
    var has_token = false;
    for (command) |character| {
        if (quote != 0) {
            if (character == quote) {
                quote = 0;
            } else {
                try current.append(allocator, character);
            }
        } else if (character == '\'' or character == '"') {
            quote = character;
            has_token = true;
        } else if (character == ' ' or character == '\t' or character == '\r' or character == '\n') {
            if (has_token or current.items.len > 0) {
                try args.append(allocator, try allocator.dupe(u8, current.items));
                current.clearRetainingCapacity();
                has_token = false;
            }
        } else {
            try current.append(allocator, character);
            has_token = true;
        }
    }
    if (quote != 0) return error.UnterminatedQuote;
    if (has_token or current.items.len > 0) {
        try args.append(allocator, try allocator.dupe(u8, current.items));
    }
    return args;
}

fn replacePathPlaceholder(allocator: Allocator, token: []const u8, full_path: []const u8) ![]u8 {
    const needle = "{path}";
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    var index: usize = 0;
    while (std.mem.indexOfPos(u8, token, index, needle)) |position| {
        try output.appendSlice(allocator, token[index..position]);
        try output.appendSlice(allocator, full_path);
        index = position + needle.len;
    }
    try output.appendSlice(allocator, token[index..]);
    return output.toOwnedSlice(allocator);
}

const TileStroke = struct {
    tilemap_name: []u8,
    layer_index: usize,
    tool: editor.state.Tool,
    start_x: i32,
    start_y: i32,
    last_x: i32,
    last_y: i32,
    before_values: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    points: std.AutoHashMapUnmanaged(u32, void) = .empty,

    fn deinit(self: *TileStroke, allocator: Allocator) void {
        allocator.free(self.tilemap_name);
        self.before_values.deinit(allocator);
        self.points.deinit(allocator);
    }
};

const BehaviorUiEntry = struct {
    name: []u8,
    declaration_index: ?usize = null,
    attached: bool = false,
};

const PlayEditKind = enum { component_field, behavior_param };

const RecoveryEntry = struct {
    scene_path: []u8,
    bytes: []u8,
    differs_from_saved: bool,
};

const autosave_interval_seconds: f32 = 2.0;

const AssetCatalogEntry = struct {
    kind: validation_mod.AssetKind,
    name: []u8,
    path: []u8,
    status: validation_mod.AssetStatus,
    detail: []u8,

    fn deinit(self: *AssetCatalogEntry, allocator: Allocator) void {
        allocator.free(self.name);
        allocator.free(self.path);
        allocator.free(self.detail);
        self.* = undefined;
    }
};

const AssetDropTarget = enum { none, viewport, tree };

const AssetDrag = struct {
    asset_index: usize,
    start_x: f32,
    start_y: f32,
    active: bool = false,
    target: AssetDropTarget = .none,
    target_node_id: ?Id = null,
    target_rect: ?[4]f32 = null,
};

const AssetPickerState = struct {
    kind: validation_mod.AssetKind,
    schema_index: u32,
    field_index: u32,
    query: [128]u8 = @splat(0),
    query_len: usize = 0,
    focus_pending: bool = true,
};

const PixelGrid = struct {
    tile_width: u32,
    tile_height: u32,
    margin: u32,
    spacing: u32,
};

const PixelEditTarget = struct {
    texture: *const EditorTexture,
    grid: ?PixelGrid = null,
};

const PixelEditResolution = union(enum) {
    target: PixelEditTarget,
    reason: []const u8,
};

const PixelEditorSession = struct {
    allocator: Allocator,
    document: pixel_document.Document,
    asset_name: []u8,
    source_path: []u8,
    /// Exact source bytes seen on open. Null when the host cannot read the source
    /// back (the browser's virtual project tree), in which case external-change
    /// detection is skipped but the in-memory document still tracks dirty state.
    baseline: ?[]u8 = null,
    texture: types.TextureHandle = .{},
    texture_dirty: bool = false,
    grid: ?PixelGrid = null,
    show_grid: bool = true,
    tool: pixel_document.Tool = .pencil,
    color: pixel_document.Rgba = .{ 0, 0, 0, 255 },
    palette: [pixel_document.default_palette.len]pixel_document.Rgba = pixel_document.default_palette,
    palette_index: ?usize = 0,
    color_picker_open: bool = false,
    color_picker_draft: pixel_document.Rgba = .{ 0, 0, 0, 255 },
    color_picker_target: ?usize = null,
    zoom: f32 = 1,
    pan_x: f32 = 0,
    pan_y: f32 = 0,
    needs_fit: bool = true,
    stroke_pointer: ?c_int = null,
    last_pixel_x: i32 = 0,
    last_pixel_y: i32 = 0,
    pan_pointer: ?c_int = null,
    pan_last_x: f32 = 0,
    pan_last_y: f32 = 0,
    confirm_close: bool = false,
    status_buffer: [192]u8 = @splat(0),
    status_len: usize = 0,

    fn setStatus(self: *PixelEditorSession, message: []const u8) void {
        const len = @min(message.len, self.status_buffer.len);
        @memcpy(self.status_buffer[0..len], message[0..len]);
        self.status_len = len;
    }

    fn setStatusFmt(self: *PixelEditorSession, comptime format: []const u8, args: anytype) void {
        const text = std.fmt.bufPrint(&self.status_buffer, format, args) catch return;
        self.status_len = text.len;
    }

    fn status(self: *const PixelEditorSession) []const u8 {
        return self.status_buffer[0..self.status_len];
    }

    fn deinit(self: *PixelEditorSession, renderer_ready: bool, renderer: *rhi.Renderer) void {
        if (renderer_ready and self.texture.id != 0) renderer.destroyTexture(self.texture);
        self.document.deinit();
        self.allocator.free(self.asset_name);
        self.allocator.free(self.source_path);
        if (self.baseline) |bytes| self.allocator.free(bytes);
        self.* = undefined;
    }
};

const PrefabSelection = struct {
    instance_root_id: Id,
    local_id: Id,
    added: bool = false,
};

const PrefabEdit = struct {
    name: []u8,
};

const PrefabTreeTarget = struct {
    instance_root_id: Id,
    local_id: Id,
    added: bool = false,
};

const PrefabOverrideTarget = struct {
    instance_root_id: Id,
    local_id: Id,
    added: bool = false,
    kind: enum { transform, visible, removed, component_field, component_removed, behavior_param, behavior_removed, added_child },
    component_name: []u8 = &.{},
    field_name: []u8 = &.{},
    behavior_name: []u8 = &.{},
    param_name: []u8 = &.{},

    fn deinit(self: *PrefabOverrideTarget, allocator: Allocator) void {
        if (self.component_name.len != 0) allocator.free(self.component_name);
        if (self.field_name.len != 0) allocator.free(self.field_name);
        if (self.behavior_name.len != 0) allocator.free(self.behavior_name);
        if (self.param_name.len != 0) allocator.free(self.param_name);
        self.* = undefined;
    }
};

const DataPickerState = struct {
    schema_index: u32,
    field_index: u32,
    schema_name: []u8,
    query: [128]u8 = @splat(0),
    query_len: usize = 0,
    focus_pending: bool = true,

    fn deinit(self: *DataPickerState, allocator: Allocator) void {
        allocator.free(self.schema_name);
        self.* = undefined;
    }
};

const DataPickerTarget = struct {
    record_id: []u8,

    fn deinit(self: *DataPickerTarget, allocator: Allocator) void {
        allocator.free(self.record_id);
        self.* = undefined;
    }
};

const code_editor_line_height: f32 = 20.0;
const code_editor_max_diagnostics = 16;
const code_editor_max_completions = 48;
const code_editor_visible_completions = 8;
const code_editor_analysis_debounce: f32 = 0.12;
const code_editor_completion_debounce: f32 = 0.14;

fn analysisCopyText(dest: []u8, text: []const u8) usize {
    const length = @min(text.len, dest.len);
    if (length > 0) @memcpy(dest[0..length], text[0..length]);
    return length;
}

fn analysisJsonUsize(value: std.json.Value) ?usize {
    return switch (value) {
        .integer => |integer| if (integer >= 0) @intCast(integer) else null,
        .float => |float| if (float >= 0 and @floor(float) == float) @intFromFloat(float) else null,
        else => null,
    };
}

fn analysisJsonString(value: std.json.Value) ?[]const u8 {
    return switch (value) {
        .string => |string| string,
        else => null,
    };
}

fn analysisJsonBool(value: std.json.Value) bool {
    return switch (value) {
        .bool => |boolean| boolean,
        else => false,
    };
}

const CodeDiagnostic = struct {
    line: usize = 0,
    column: usize = 0,
    end_line: usize = 0,
    end_column: usize = 0,
    message: [256]u8 = @splat(0),
    message_len: usize = 0,

    fn messageSlice(self: *const CodeDiagnostic) []const u8 {
        return self.message[0..self.message_len];
    }
};

const CodeCompletionItem = struct {
    label: [64]u8 = @splat(0),
    label_len: usize = 0,
    kind: [16]u8 = @splat(0),
    kind_len: usize = 0,
    detail: [192]u8 = @splat(0),
    detail_len: usize = 0,
    insert_text: [64]u8 = @splat(0),
    insert_text_len: usize = 0,
    deprecated: bool = false,
    parentheses: u8 = 0,
    replace_dot_with_colon: bool = false,

    fn labelSlice(self: *const CodeCompletionItem) []const u8 {
        return self.label[0..self.label_len];
    }

    fn kindSlice(self: *const CodeCompletionItem) []const u8 {
        return self.kind[0..self.kind_len];
    }

    fn detailSlice(self: *const CodeCompletionItem) []const u8 {
        return self.detail[0..self.detail_len];
    }

    fn insertSlice(self: *const CodeCompletionItem) []const u8 {
        if (self.insert_text_len > 0) return self.insert_text[0..self.insert_text_len];
        return self.labelSlice();
    }
};

const CodeEditorState = struct {
    open: bool = false,
    script_index: usize = 0,
    script_name: [96]u8 = @splat(0),
    script_name_len: usize = 0,
    script_path: [256]u8 = @splat(0),
    script_path_len: usize = 0,
    buffer: editor.code_editor.CodeBuffer,
    saved_snapshot: []u8 = &.{},
    status: [160]u8 = @splat(0),
    status_len: usize = 0,
    visible_lines: usize = 20,
    follow_caret: bool = true,
    pointer_down: bool = false,
    pointer_dragging: bool = false,
    pointer_touch: bool = false,
    pointer_id: c_int = 0,
    pointer_start_x: f32 = 0,
    pointer_start_y: f32 = 0,
    pointer_last_y: f32 = 0,
    scroll_start_line: f32 = 0,
    velocity: loomis.ui.input.ScrollVelocityTracker = .{},
    scroll_fling: loomis.ui.input.AxisFling = .{},
    clock: f64 = 0,
    event_time: ?f64 = null,
    analysis_available: bool = true,
    analysis_has_revision: bool = false,
    analysis_checked: bool = false,
    analysis_last_revision: u64 = 0,
    analysis_dirty: bool = false,
    analysis_timer: f32 = 0,
    diagnostics: [code_editor_max_diagnostics]CodeDiagnostic = @splat(.{}),
    diagnostic_count: usize = 0,
    completion_items: [code_editor_max_completions]CodeCompletionItem = @splat(.{}),
    completion_count: usize = 0,
    completion_selected: usize = 0,
    completion_window_start: usize = 0,
    completion_visible: bool = false,
    completion_pending: bool = false,
    completion_timer: f32 = 0,
    completion_base_col: usize = 0,

    fn deinit(self: *CodeEditorState, allocator: Allocator) void {
        self.buffer.deinit();
        if (self.saved_snapshot.len != 0) allocator.free(self.saved_snapshot);
        self.* = undefined;
    }

    fn setEventTime(self: *CodeEditorState, seconds: f64) void {
        if (!std.math.isFinite(seconds) or seconds < 0) return;
        self.event_time = seconds;
    }

    fn currentEventTime(self: *const CodeEditorState) f64 {
        return self.event_time orelse self.clock;
    }

    fn stopScroll(self: *CodeEditorState) void {
        self.scroll_fling = .{};
        self.velocity.clear();
    }

    fn ensureCaretVisible(self: *CodeEditorState, visible_lines: usize) void {
        self.visible_lines = visible_lines;
        self.follow_caret = true;
        self.stopScroll();
        self.buffer.ensureCaretVisible(visible_lines);
    }

    fn name(self: *const CodeEditorState) []const u8 {
        return self.script_name[0..self.script_name_len];
    }

    fn path(self: *const CodeEditorState) []const u8 {
        return self.script_path[0..self.script_path_len];
    }

    fn statusText(self: *const CodeEditorState) []const u8 {
        return self.status[0..self.status_len];
    }

    fn setStatus(self: *CodeEditorState, text: []const u8) void {
        const length = @min(text.len, self.status.len);
        @memcpy(self.status[0..length], text[0..length]);
        self.status_len = length;
    }

    fn isDirty(self: *const CodeEditorState) bool {
        return !std.mem.eql(u8, self.buffer.slice(), self.saved_snapshot);
    }
};

const PlayEdit = struct {
    authored_id: Id,
    kind: PlayEditKind,
    component_name: []const u8 = &.{},
    field_name: []const u8 = &.{},
    behavior_name: []const u8 = &.{},
    param_name: []const u8 = &.{},
    value: ecs.Value,
    selected: bool = true,

    fn deinit(self: *PlayEdit, allocator: Allocator) void {
        if (self.component_name.len != 0) allocator.free(self.component_name);
        if (self.field_name.len != 0) allocator.free(self.field_name);
        if (self.behavior_name.len != 0) allocator.free(self.behavior_name);
        if (self.param_name.len != 0) allocator.free(self.param_name);
        if (self.value == .bytes) allocator.free(self.value.bytes);
        self.* = undefined;
    }
};

const LevelSelectionKind = enum {
    none,
    wall,
    box,
    prism,
};

const LevelPointDrag = struct {
    before: []u8,
    wall_index: usize,
    line_index: usize,
    point_index: usize,
    base_y: f32,
};

pub const Runtime = struct {
    allocator: Allocator,
    io: ?std.Io = null,
    process_io: ?std.Io = null,
    project: project.session.ProjectSession,
    state: editor.state.EditorState,
    preview: project.session.PlaySession,
    play: project.session.PlaySession,
    scripts: script_runtime_mod.ScriptRuntime,
    save_storage: std.StringHashMapUnmanaged([]u8) = .empty,
    sound_handles: std.StringHashMapUnmanaged(u32) = .empty,
    sound_channels: std.StringHashMapUnmanaged(u32) = .empty,
    audio_mixer: loomis.audio.Mixer = .{},
    sounds_loaded: bool = false,
    behavior_entries: std.ArrayList(BehaviorUiEntry) = .empty,
    definitions: []model.Definition = &.{},
    model_definitions: std.ArrayList(model_definition.ParsedDefinition) = .empty,
    textures: std.ArrayList(EditorTexture) = .empty,
    meshes: std.ArrayList(EditorMesh) = .empty,
    cooked_pack: ?loomis.assets.AssetPack = null,
    tilesets: std.ArrayList(EditorTileset) = .empty,
    tilemaps: std.ArrayList(EditorTilemap) = .empty,
    levels: std.ArrayList(EditorLevel) = .empty,
    level_asset_name: ?[]u8 = null,
    level_sel_kind: LevelSelectionKind = .none,
    level_sel_index: usize = 0,
    level_active_line: usize = 0,
    level_point_drag: ?LevelPointDrag = null,
    wall_draft_points: std.ArrayList(level_geometry.Point2) = .empty,
    wall_draft_base_y: f32 = 0,
    preview_level_colliders: std.ArrayList(ecs.Entity) = .empty,
    play_level_colliders: std.ArrayList(ecs.Entity) = .empty,
    editor_camera_2d: viewport_2d.EditorCamera2D = .{},
    camera_matches_2d: bool = false,
    camera_2d_manual: bool = false,
    last_editor_camera_2d_entity: ?ecs.Entity = null,
    camera_2d_pan: ?struct { button: c_int, last_x: f32, last_y: f32 } = null,
    stroke: ?TileStroke = null,
    hover_tile: ?viewport_2d.TileHit = null,
    active_tileset_name: ?[]u8 = null,
    active_tilemap_name: ?[]u8 = null,
    active_layer_index: usize = 0,
    palette_tile: u32 = 1,
    palette_auto_set: ?[]u8 = null,
    solo_layer: bool = false,
    ui_atlas_key: ?[]u8 = null,
    ui_atlas_version: u64 = 0,
    renderer: rhi.Renderer = .{},
    /// Global multiplier applied to every editor chrome text pixel size; also drives the
    /// re-bake of the UI font at the resulting sizes.
    font_scale: f32 = 1,
    font_scale_dirty: bool = false,
    /// Raw TTF bytes retained so the UI font can be re-baked after a font scale change.
    ui_font_bytes: []const u8 = &.{},
    ui_fonts: loomis.ui.text.FontProvider = undefined,
    ui_textures: loomis.ui.texture.TextureProvider = undefined,
    ui_previews: ?loomis.ui.texture.PreviewCache = null,
    ui_input: loomis.ui.input.InputState = undefined,
    spatial_ui: loomis.ui.spatial.Manager = undefined,
    editor_shell: ?editor_ui_mod.Shell = null,
    clipboard: [1024]u8 = @splat(0),
    clipboard_len: usize = 0,
    clipboard_context: ?*anyopaque = null,
    clipboard_write_hook: ?*const fn (?*anyopaque, []const u8) void = null,
    clipboard_read_hook: ?*const fn (?*anyopaque, []u8) usize = null,
    file_write_context: ?*anyopaque = null,
    file_write_hook: ?*const fn (?*anyopaque, []const u8) void = null,
    /// Monotonic counter bumped whenever an input interaction should ask the platform to
    /// show the soft keyboard even if text-input focus was already active (for example after
    /// the Android back button hid the IME while the code editor stayed open).
    text_input_show_request: u64 = 0,
    assets: scene_renderer.RenderAssets,
    scene_renderer: scene_renderer.SceneRenderer = undefined,
    gpu: bool = true,
    preview_camera: ?ecs.Entity = null,
    play_camera: ?ecs.Entity = null,
    play_here_camera_id: ?Id = null,
    play_player: first_person.Controller = .{},
    play_selection: ?ecs.Entity = null,
    play_edits: std.ArrayList(PlayEdit) = .empty,
    node_clipboard: ?editor.history.Clipboard = null,
    tree_filter: [128]u8 = @splat(0),
    tree_filter_len: usize = 0,
    ui_node_row_count: usize = 0,
    tree_drag: ?TreeDrag = null,
    snap_enabled: bool = true,
    grid_visible: bool = true,
    snap_move: f32 = 0.5,
    snap_rotate: f32 = 15.0,
    snap_scale: f32 = 0.1,
    command_palette_open: bool = false,
    palette_query: [128]u8 = @splat(0),
    palette_query_len: usize = 0,
    focus_palette_query_pending: bool = false,
    shortcuts_open: bool = false,
    recoveries: std.ArrayListUnmanaged(RecoveryEntry) = .empty,
    autosave_elapsed: f32 = 0,
    asset_catalog: std.ArrayListUnmanaged(AssetCatalogEntry) = .empty,
    asset_catalog_dirty: bool = true,
    asset_query: [128]u8 = @splat(0),
    asset_query_len: usize = 0,
    asset_kind_filter: u8 = 0,
    selected_asset: ?usize = null,
    asset_drag: ?AssetDrag = null,
    asset_picker: ?AssetPickerState = null,
    pixel_editor: ?PixelEditorSession = null,
    validation_report: ?validation_mod.Report = null,
    validation_ran: bool = false,
    prefab_selection: ?PrefabSelection = null,
    prefab_edit: ?PrefabEdit = null,
    prefab_tree_targets: std.ArrayListUnmanaged(PrefabTreeTarget) = .empty,
    prefab_override_targets: std.ArrayListUnmanaged(PrefabOverrideTarget) = .empty,
    prefab_promote_name: [64]u8 = @splat(0),
    prefab_promote_name_len: usize = 0,
    data_active_table: ?[]u8 = null,
    data_selected_record_id: ?[]u8 = null,
    data_record_query: [128]u8 = @splat(0),
    data_record_query_len: usize = 0,
    data_new_record_id: [64]u8 = @splat(0),
    data_new_record_id_len: usize = 0,
    data_debug_scratch: [1024]u8 = @splat(0),
    data_picker: ?DataPickerState = null,
    data_picker_targets: std.ArrayListUnmanaged(DataPickerTarget) = .empty,
    scenario_selected: usize = 0,
    scenario_report: []u8 = &.{},
    scenario_ran: bool = false,
    scenario_passed: usize = 0,
    scenario_failed: usize = 0,
    pause_on_script_error: bool = false,
    folder_pick_requested: bool = false,
    width: i32 = 1100,
    height: i32 = 700,
    dp_ratio: f32 = 1.0,
    safe_area_insets: [4]i32 = .{ 0, 0, 0, 0 },
    fullscreen_hook_context: ?*anyopaque = null,
    fullscreen_hook: ?*const fn (?*anyopaque, bool) void = null,
    profile_text: [768]u8 = undefined,
    profile_len: usize = 0,
    profile_frame_ms: f32 = 0,
    profile_avg_ms: f32 = 0,
    profile_peak_ms: f32 = 0,
    profile_frames: u64 = 0,
    profile_update_elapsed: f32 = 0,
    initialized: bool = false,
    /// Standalone player hosts run the project through the shared runtime without any
    /// editor chrome or editor input routing. The root scene is always the manifest's first
    /// scene and occupies the full window.
    player_mode: bool = false,
    redraw_requested: bool = true,
    ui_model_dirty: bool = true,
    preview_dirty: bool = false,
    next_node_id: u64 = 1,
    status_buffer: [256]u8 = @splat(0),
    status_len: usize = 0,
    debug_text_buffer: [512]u8 = @splat(0),
    overlay_vertices: std.ArrayList(types.Vertex) = .empty,
    viewport_rect: [4]i32 = .{ 0, 0, 0, 0 },
    last_pointer: [2]f32 = .{ 0, 0 },
    gizmo_drag: ?GizmoDrag = null,
    camera_drag: ?CameraDrag = null,
    box_select: ?BoxSelectDrag = null,
    pointer_modifiers: c_int = 0,
    touch_camera_orbit_active: bool = false,
    active_gizmo_axis: ?gizmo.Axis = null,
    camera_eye: [3]f32 = .{ 6, 4.2, 8 },
    camera_target: [3]f32 = .{ 0, 0.8, 0 },
    camera_up: [3]f32 = .{ 0, 1, 0 },
    camera_fov: f32 = 48,
    camera_near: f32 = 0.05,
    camera_far: f32 = 200,
    camera_manual_override: bool = false,
    camera_matches_3d: bool = true,
    active_camera_node_id: ?Id = null,
    last_preview_camera: ?ecs.Entity = null,
    authored_camera_valid: bool = false,
    authored_camera_eye: [3]f32 = .{ 6, 4.2, 8 },
    authored_camera_target: [3]f32 = .{ 0, 0.8, 0 },
    authored_camera_up: [3]f32 = .{ 0, 1, 0 },
    authored_camera_fov: f32 = 48,
    authored_camera_near: f32 = 0.05,
    authored_camera_far: f32 = 200,
    selected_script: usize = 0,
    code_editor: ?CodeEditorState = null,
    analysis_session: i32 = 0,
    scene_counter: u64 = 2,
    typing_status: [160]u8 = @splat(0),
    typing_status_len: usize = 0,
    left_panel_width: f32 = 240.0,
    right_panel_width: f32 = 340.0,
    side_dock: SideDock = .right,
    panel_drag: ?PanelDrag = null,
    external_editor: ?[]u8 = null,

    fn clampDpRatio(ratio: f32) f32 {
        if (!(ratio > 0.0) or !std.math.isFinite(ratio)) return 1.0;
        return std.math.clamp(ratio, 0.5, 4.0);
    }

    fn logicalViewportSize(self: *const Runtime) [2]i32 {
        const scale = @max(self.dp_ratio, 0.5);
        return .{
            @max(1, @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(self.width)) / scale)))),
            @max(1, @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(self.height)) / scale)))),
        };
    }

    fn updateStateViewport(self: *Runtime) void {
        const size = self.logicalViewportSize();
        self.state.setViewportSize(size[0], size[1]);
    }

    fn loadProjectData(
        self: *Runtime,
        project_dir: ?[]const u8,
        manifest_bytes: []const u8,
        scenes: []const SceneFile,
        script_files: []const ScriptFile,
        texture_files: []const TextureFile,
        model_files: []const ModelFile,
        mesh_files: []const MeshFile,
        tile_files: []const TileFile,
        level_files: []const LevelFile,
        prefab_files: []const PrefabFile,
        data_files: []const DataFile,
        pack_data: []const u8,
    ) !void {
        const allocator = self.allocator;
        if (self.ui_previews == null) {
            self.ui_previews = loomis.ui.texture.PreviewCache.init(allocator, &self.ui_textures) catch null;
        }
        const manifest = try project.Project.parse(allocator, manifest_bytes);
        for (model_files) |model_file| {
            if (model_file.name.len == 0) continue;
            var parsed = model_definition.parse(allocator, model_file.bytes) catch |err| {
                if (comptime builtin.target.os.tag != .freestanding) {
                    std.debug.print("loomis-editor: model definition {s} failed: {s}\n", .{ model_file.path, @errorName(err) });
                }
                continue;
            };
            if (!std.mem.eql(u8, parsed.name, model_file.name)) {
                parsed.deinit();
                continue;
            }
            var duplicate = false;
            for (self.model_definitions.items) |existing| {
                if (std.mem.eql(u8, existing.name, parsed.name)) {
                    duplicate = true;
                    break;
                }
            }
            if (duplicate or std.mem.eql(u8, parsed.name, "editor-box")) {
                parsed.deinit();
                continue;
            }
            try self.model_definitions.append(allocator, parsed);
        }
        const definition_count = builtin_definitions.len + self.model_definitions.items.len;
        self.definitions = try allocator.alloc(model.Definition, definition_count);
        for (builtin_definitions, 0..) |definition, index| self.definitions[index] = definition;
        for (self.model_definitions.items, 0..) |*parsed, index| {
            self.definitions[builtin_definitions.len + index] = parsed.definition();
        }

        var session = project.session.ProjectSession.init(allocator, manifest, self.definitions);
        errdefer session.deinit();
        session.setWriteObserver(.{ .context = self, .callback = runtimeProjectFileWritten });
        if (project_dir) |dir| try session.setProjectDirectory(dir);
        if (scenes.len == 0) return error.NoScenesInProject;
        for (scenes) |scene_file| {
            if (scene_file.path.len == 0) return error.InvalidScenePath;
            _ = try session.loadSceneBytes(scene_file.path, scene_file.bytes);
        }
        session.setActive(0) catch {};
        self.project = session;
        if (self.cooked_pack) |*old_pack| {
            old_pack.deinit();
            self.cooked_pack = null;
        }
        if (pack_data.len > 0) {
            self.cooked_pack = try loomis.assets.AssetPack.decode(allocator, pack_data);
        }
        self.scanRecoveryFiles();
        try self.loadPrefabFiles(prefab_files);
        try self.loadDataFiles(data_files);
        self.scripts.setDataStore(&self.project.data);
        self.scripts.setCollisionMeshProvider(self, scriptMeshBounds);
        self.scripts.setCollisionMeshRayProvider(self, scriptMeshRay);

        for (tile_files) |tile_file| {
            if (tile_file.name.len == 0) continue;
            _ = try self.project.addTileAsset(tile_file.name, tile_file.path, tile_file.bytes);
        }
        for (level_files) |level_file| {
            if (level_file.name.len == 0) continue;
            if (self.project.findLevelAsset(level_file.name) == null) {
                _ = try self.project.addLevelAsset(level_file.name, level_file.path, level_file.bytes);
            }
        }
        for (self.project.tilesets.items) |entry| {
            var tileset = try tile_assets.decodeTileset(self.allocator, entry.bytes);
            errdefer tileset.deinit();
            try self.tilesets.append(self.allocator, .{
                .name = try self.allocator.dupe(u8, entry.name),
                .asset = tileset,
            });
        }
        for (self.project.tilemaps.items) |entry| {
            var tilemap = try tile_assets.decodeTilemap(self.allocator, entry.bytes);
            errdefer tilemap.deinit();
            try self.tilemaps.append(self.allocator, .{
                .name = try self.allocator.dupe(u8, entry.name),
                .asset = tilemap,
            });
        }

        self.state = editor.state.EditorState.init(allocator);
        const initial_bytes = try self.project.encodeScene(0);
        defer allocator.free(initial_bytes);
        try self.state.loadBytes(initial_bytes, self.definitions);
        self.updateStateViewport();
        self.selectInitialCamera();

        self.assets.clearMeshes();
        self.assets.clearTilemaps();
        _ = try self.assets.addTilemap(.{ .width = 8, .height = 8, .tiles = builtin_tilemap_tiles[0..] });
        for (self.tilemaps.items) |*tilemap| {
            tilemap.render_handle = try self.assets.addTilemap(.{ .width = tilemap.asset.width, .height = tilemap.asset.height });
        }
        self.syncAuthoredTilemaps();
        if (self.gpu) {
            _ = try self.assets.addMesh(&self.renderer, mesh_data.cube());
            _ = try self.assets.addMesh(&self.renderer, mesh_data.plane());
        } else {
            // Headless smoke: register logical mesh names without GL resources.
            try self.assets.meshes.append(self.allocator, .{ .gpu = std.mem.zeroes(rhi.GpuMesh), .bounds_radius = 0.5 });
            try self.assets.meshes.append(self.allocator, .{ .gpu = std.mem.zeroes(rhi.GpuMesh), .bounds_radius = 0.5 });
        }
        try self.scripts.addMeshName("cube", 1);
        try self.scripts.addMeshName("plane", 2);
        for (texture_files) |texture_file| {
            if (self.cooked_pack) |*pack| {
                if (pack.findTexture(texture_file.name)) |packed_texture| {
                    const rgba = try allocator.dupe(u8, packed_texture.rgba);
                    errdefer allocator.free(rgba);
                    const handle: rhi.TextureHandle = if (self.gpu)
                        self.renderer.createTextureRgba(packed_texture.width, packed_texture.height, rgba) catch |err| {
                            allocator.free(rgba);
                            return err;
                        }
                    else
                        std.mem.zeroes(rhi.TextureHandle);
                    const name_copy = try allocator.dupe(u8, texture_file.name);
                    const path_copy = try allocator.dupe(u8, texture_file.path);
                    try self.textures.append(allocator, .{
                        .name = name_copy,
                        .path = path_copy,
                        .handle = handle,
                        .width = packed_texture.width,
                        .height = packed_texture.height,
                        .rgba = rgba,
                    });
                    self.ui_textures.registerOrUpdate(loomis.ui.texture.idFromName(texture_file.name), packed_texture.width, packed_texture.height, handle) catch {};
                    self.ui_textures.registerOrUpdate(loomis.ui.texture.idFromName(texture_file.path), packed_texture.width, packed_texture.height, handle) catch {};
                    continue;
                }
            }
            var image = decodeImage(allocator, texture_file.bytes) catch continue;
            const handle: rhi.TextureHandle = if (self.gpu)
                self.renderer.createTextureRgba(image.width, image.height, image.rgba) catch |err| {
                    image.deinit(allocator);
                    return err;
                }
            else
                std.mem.zeroes(rhi.TextureHandle);
            const name_copy = try allocator.dupe(u8, texture_file.name);
            const path_copy = try allocator.dupe(u8, texture_file.path);
            try self.textures.append(allocator, .{
                .name = name_copy,
                .path = path_copy,
                .handle = handle,
                .width = image.width,
                .height = image.height,
                .rgba = image.rgba,
            });
            self.ui_textures.registerOrUpdate(
                loomis.ui.texture.idFromName(texture_file.name),
                image.width,
                image.height,
                handle,
            ) catch {};
            self.ui_textures.registerOrUpdate(
                loomis.ui.texture.idFromName(texture_file.path),
                image.width,
                image.height,
                handle,
            ) catch {};
        }
        try self.loadMeshFiles(mesh_files);
        try self.loadLevelFiles(level_files);
        for (script_files) |script_file| {
            if (script_file.name.len == 0) continue;
            var source = script_file.source;
            if (self.cooked_pack) |*pack| {
                if (pack.findScript(script_file.name)) |script| source = script.source;
            }
            self.scripts.addDefinition(script_file.name, script_file.path, source) catch |err| switch (err) {
                error.DuplicateScriptName => {},
                else => return err,
            };
        }
        self.scripts.validateAllDefinitions();

        try self.preview.start(&self.state.document, self.definitions, self.project.prefabs.items, script_binder);
        self.applyAuthoredTilemapsToSession(&self.preview);
        self.applyAuthoredLevelsToSession(&self.preview);
        self.ensureTileSelections();
        self.asset_catalog_dirty = true;
        _ = self.validateProjectInternal(false);
    }

    fn loadPrefabFiles(self: *Runtime, prefab_files: []const PrefabFile) !void {
        const allocator = self.allocator;
        for (prefab_files) |prefab_file| {
            if (prefab_file.name.len == 0) continue;
            if (self.project.findPrefabConst(prefab_file.name) != null) continue;
            var source = try prefab_mod.makeSource(allocator, prefab_file.name, prefab_file.path, prefab_file.bytes, self.definitions);
            errdefer source.deinit(allocator);
            _ = try self.project.addPrefabSource(source);
        }
        // Manifests may declare prefab entries whose bytes were not supplied by an embedder.
        for (self.project.manifest.prefabs.items) |asset| {
            if (self.project.findPrefabConst(asset.name) != null) continue;
            var source = try prefab_mod.makeSource(allocator, asset.name, asset.path, "", self.definitions);
            errdefer source.deinit(allocator);
            _ = try self.project.addPrefabSource(source);
        }
    }

    fn loadDataFiles(self: *Runtime, data_files: []const DataFile) !void {
        for (data_files) |file| {
            if (file.name.len == 0) continue;
            switch (file.kind) {
                .schema => {
                    if (self.project.data.findSchemaIndex(file.name) == null) {
                        _ = try self.project.addDataSchemaSource(file.name, file.path, file.bytes);
                    }
                },
                .table => {
                    if (self.project.data.findTableIndex(file.name) == null) {
                        _ = try self.project.addDataTableSource(file.name, file.path, file.bytes);
                    }
                },
                .scenario => {
                    if (self.project.findScenarioIndex(file.name) == null) {
                        _ = try self.project.addScenarioSource(file.name, file.path, file.bytes);
                    }
                },
                .animation => {
                    if (self.project.findAnimationIndex(file.name) == null) {
                        _ = try self.project.addAnimationSource(file.name, file.path, file.bytes);
                    }
                },
            }
        }
        for (self.project.manifest.data_schemas.items) |asset| {
            if (self.project.data.findSchemaIndex(asset.name) == null) {
                _ = try self.project.addDataSchemaSource(asset.name, asset.path, "");
            }
        }
        for (self.project.manifest.data_tables.items) |asset| {
            if (self.project.data.findTableIndex(asset.name) == null) {
                _ = try self.project.addDataTableSource(asset.name, asset.path, "");
            }
        }
        for (self.project.manifest.scenarios.items) |asset| {
            if (self.project.findScenarioIndex(asset.name) == null) {
                _ = try self.project.addScenarioSource(asset.name, asset.path, "");
            }
        }
        for (self.project.manifest.animations.items) |asset| {
            if (self.project.findAnimationIndex(asset.name) == null) {
                _ = try self.project.addAnimationSource(asset.name, asset.path, "");
            }
        }
    }

    fn replaceOptionalName(self: *Runtime, slot: *?[]u8, value: []const u8) void {
        const duped = self.allocator.dupe(u8, value) catch return;
        if (slot.*) |old| self.allocator.free(old);
        slot.* = duped;
    }

    fn ensureTileSelections(self: *Runtime) void {
        if (self.active_tileset_name == null and self.tilesets.items.len > 0) {
            self.replaceOptionalName(&self.active_tileset_name, self.tilesets.items[0].name);
        }
        if (self.active_tilemap_name == null and self.tilemaps.items.len > 0) {
            self.replaceOptionalName(&self.active_tilemap_name, self.tilemaps.items[0].name);
        }
    }

    fn clearBehaviorEntries(self: *Runtime) void {
        for (self.behavior_entries.items) |entry| self.allocator.free(entry.name);
        self.behavior_entries.clearRetainingCapacity();
    }

    fn clearProjectData(self: *Runtime) void {
        self.closePixelEditor();
        self.stopUiScrollMomentum();
        self.codeEditorAnalysisDestroy();
        self.clearBehaviorEntries();
        self.clearPlayEdits();
        if (self.node_clipboard) |*clipboard| clipboard.clear();
        self.tree_drag = null;
        self.tree_filter_len = 0;
        self.ui_node_row_count = 0;
        @memset(&self.tree_filter, 0);
        self.clearRecoveries();
        self.autosave_elapsed = 0;
        self.command_palette_open = false;
        self.palette_query_len = 0;
        @memset(&self.palette_query, 0);
        self.focus_palette_query_pending = false;
        self.shortcuts_open = false;
        self.clearAssetCatalog();
        self.asset_catalog_dirty = true;
        self.asset_query_len = 0;
        @memset(&self.asset_query, 0);
        self.asset_kind_filter = 0;
        self.selected_asset = null;
        self.asset_drag = null;
        self.asset_picker = null;
        if (self.validation_report) |*report| report.deinit();
        self.validation_report = null;
        self.validation_ran = false;
        self.clearPrefabUiState();
        self.clearDataUiState();
        self.play_selection = null;
        self.scripts.stop();
        self.scripts.deinit();
        self.scripts = script_runtime_mod.ScriptRuntime.init(self.allocator);
        self.scripts.setRoomHost(.{ .userdata = self, .enter_room = cbEditorEnterRoom });
        self.scripts.setStorageHost(.{
            .userdata = self,
            .write = cbEditorStorageWrite,
            .read = cbEditorStorageRead,
            .clear = cbEditorStorageClear,
        });
        self.scripts.setSoundHost(.{
            .userdata = self,
            .play = cbEditorAudioPlay,
            .stop = cbEditorAudioStop,
            .volume = cbEditorAudioVolume,
        });
        self.clearSaveStorage();
        self.clearSounds();
        self.play.stop();
        self.preview.stop();
        self.state.deinit();
        self.project.deinit();
        for (self.meshes.items) |mesh| {
            self.allocator.free(mesh.name);
            self.allocator.free(mesh.base_name);
            self.allocator.free(mesh.path);
        }
        self.meshes.clearRetainingCapacity();
        for (self.textures.items) |texture| {
            self.allocator.free(texture.name);
            self.allocator.free(texture.path);
            if (texture.rgba.len != 0) self.allocator.free(texture.rgba);
        }
        self.textures.clearRetainingCapacity();
        if (self.code_editor) |*code_editor| code_editor.deinit(self.allocator);
        self.code_editor = null;
        if (self.ui_previews) |*previews| previews.deinit();
        self.ui_previews = null;
        self.ui_input.reset();
        self.ui_textures.clearRetainingCapacity();
        for (self.tilesets.items) |*tileset| tileset.deinit(self.allocator);
        self.tilesets.clearRetainingCapacity();
        for (self.tilemaps.items) |*tilemap| tilemap.deinit(self.allocator);
        self.tilemaps.clearRetainingCapacity();
        for (self.levels.items) |*level| level.deinit(self.allocator);
        self.levels.clearRetainingCapacity();
        if (self.level_asset_name) |name| {
            self.allocator.free(name);
            self.level_asset_name = null;
        }
        if (self.level_point_drag) |drag| {
            self.allocator.free(drag.before);
            self.level_point_drag = null;
        }
        self.level_sel_kind = .none;
        self.level_sel_index = 0;
        self.level_active_line = 0;
        self.wall_draft_points.clearRetainingCapacity();
        self.wall_draft_base_y = 0;
        self.preview_level_colliders.clearRetainingCapacity();
        self.play_level_colliders.clearRetainingCapacity();
        for (self.model_definitions.items) |*parsed| parsed.deinit();
        self.model_definitions.clearRetainingCapacity();
        if (self.definitions.len != 0) self.allocator.free(self.definitions);
        self.definitions = &.{};
        self.assets.clearMeshes();
        self.assets.clearTilemaps();
        if (self.cooked_pack) |*pack| {
            pack.deinit();
            self.cooked_pack = null;
        }
        self.overlay_vertices.clearRetainingCapacity();
        if (self.stroke) |*stroke| {
            stroke.deinit(self.allocator);
            self.stroke = null;
        }
        for ([_]*?[]u8{ &self.active_tileset_name, &self.active_tilemap_name, &self.palette_auto_set, &self.ui_atlas_key }) |slot| {
            if (slot.*) |value| {
                self.allocator.free(value);
                slot.* = null;
            }
        }
        self.active_layer_index = 0;
        self.palette_tile = 1;
        self.solo_layer = false;
        self.preview_camera = null;
        self.play_camera = null;
        self.active_camera_node_id = null;
        self.last_preview_camera = null;
        self.last_editor_camera_2d_entity = null;
        self.editor_camera_2d = .{};
        self.camera_matches_2d = false;
        self.camera_2d_manual = false;
        self.camera_2d_pan = null;
        self.hover_tile = null;
        self.camera_manual_override = false;
        self.authored_camera_valid = false;
        self.camera_matches_3d = true;
        if (self.gizmo_drag) |drag| {
            if (drag.nodes.len != 0) self.allocator.free(drag.nodes);
        }
        self.gizmo_drag = null;
        self.camera_drag = null;
        self.box_select = null;
        self.pointer_modifiers = 0;
        self.panel_drag = null;
        self.active_gizmo_axis = null;
        self.selected_script = 0;
        self.scene_counter = 2;
        self.typing_status_len = 0;
        self.preview_dirty = false;
    }

    fn clearRecoveries(self: *Runtime) void {
        for (self.recoveries.items) |entry| {
            self.allocator.free(entry.scene_path);
            self.allocator.free(entry.bytes);
        }
        self.recoveries.clearRetainingCapacity();
    }

    fn findRecovery(self: *Runtime, scene_path: []const u8) ?*RecoveryEntry {
        for (self.recoveries.items) |*entry| {
            if (std.mem.eql(u8, entry.scene_path, scene_path)) return entry;
        }
        return null;
    }

    fn findRecoveryConst(self: *const Runtime, scene_path: []const u8) ?*const RecoveryEntry {
        for (self.recoveries.items) |*entry| {
            if (std.mem.eql(u8, entry.scene_path, scene_path)) return entry;
        }
        return null;
    }

    fn activeRecovery(self: *const Runtime) ?*const RecoveryEntry {
        if (self.project.active_scene >= self.project.scenes.items.len) return null;
        const entry = &self.project.scenes.items[self.project.active_scene];
        return self.findRecoveryConst(entry.path);
    }

    fn encodedSceneEquals(self: *Runtime, index: usize, bytes: []const u8) bool {
        const saved = self.project.encodeScene(index) catch return false;
        defer self.allocator.free(saved);
        return std.mem.eql(u8, saved, bytes);
    }

    fn recoveryRelativePath(self: *Runtime, scene_path: []const u8) ?[]u8 {
        return std.fmt.allocPrint(self.allocator, ".loomis/recovery/{s}", .{scene_path}) catch null;
    }

    fn scanRecoveryFiles(self: *Runtime) void {
        if (builtin.target.os.tag == .freestanding) return;
        const io = self.io orelse return;
        const project_dir = self.project.project_dir orelse return;
        for (self.project.scenes.items, 0..) |entry, index| {
            const relative = self.recoveryRelativePath(entry.path) orelse continue;
            defer self.allocator.free(relative);
            const full_path = std.fs.path.join(self.allocator, &.{ project_dir, relative }) catch continue;
            defer self.allocator.free(full_path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, self.allocator, .limited(32 * 1024 * 1024)) catch continue;
            if (bytes.len == 0) {
                self.allocator.free(bytes);
                continue;
            }
            const differs = !self.encodedSceneEquals(index, bytes);
            self.storeRecovery(entry.path, bytes, differs);
        }
    }

    fn storeRecovery(self: *Runtime, scene_path: []const u8, bytes: []const u8, differs: bool) void {
        if (bytes.len == 0) return;
        if (self.findRecovery(scene_path)) |existing| {
            const copy = self.allocator.dupe(u8, bytes) catch return;
            self.allocator.free(existing.bytes);
            existing.bytes = copy;
            existing.differs_from_saved = differs;
            return;
        }
        const path_copy = self.allocator.dupe(u8, scene_path) catch return;
        const bytes_copy = self.allocator.dupe(u8, bytes) catch {
            self.allocator.free(path_copy);
            return;
        };
        self.recoveries.append(self.allocator, .{
            .scene_path = path_copy,
            .bytes = bytes_copy,
            .differs_from_saved = differs,
        }) catch {
            self.allocator.free(path_copy);
            self.allocator.free(bytes_copy);
        };
    }

    pub fn addRecoveryPreload(self: *Runtime, scene_path: []const u8, bytes: []const u8) void {
        if (scene_path.len == 0 or bytes.len == 0) return;
        const differs = if (self.project.findSceneIndex(scene_path)) |index| !self.encodedSceneEquals(index, bytes) else true;
        self.storeRecovery(scene_path, bytes, differs);
    }

    fn writeRecoveryFile(self: *Runtime, scene_path: []const u8, bytes: []const u8) bool {
        const relative = self.recoveryRelativePath(scene_path) orelse return false;
        defer self.allocator.free(relative);
        if (builtin.target.os.tag == .freestanding) {
            const pointer: [*]const u8 = if (bytes.len != 0) bytes.ptr else "".ptr;
            return loomis_host_write_file(relative.ptr, relative.len, pointer, bytes.len) != 0;
        } else {
            const io = self.io orelse return false;
            const project_dir = self.project.project_dir orelse return false;
            const full_path = std.fs.path.join(self.allocator, &.{ project_dir, relative }) catch return false;
            defer self.allocator.free(full_path);
            if (std.fs.path.dirname(full_path)) |parent| {
                if (parent.len > 0) std.Io.Dir.cwd().createDirPath(io, parent) catch return false;
            }
            std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full_path, .data = bytes }) catch return false;
            return true;
        }
    }

    fn removeRecovery(self: *Runtime, scene_path: []const u8) bool {
        for (self.recoveries.items, 0..) |entry, index| {
            if (!std.mem.eql(u8, entry.scene_path, scene_path)) continue;
            const removed = self.recoveries.orderedRemove(index);
            self.allocator.free(removed.scene_path);
            self.allocator.free(removed.bytes);
            return true;
        }
        return false;
    }

    fn clearActiveRecoveryAfterSave(self: *Runtime) void {
        const entry = self.project.activeEntry() orelse return;
        const scene_path = self.allocator.dupe(u8, entry.path) catch return;
        defer self.allocator.free(scene_path);
        if (self.removeRecovery(scene_path)) {
            _ = self.writeRecoveryFile(scene_path, "");
        }
    }

    fn clearAllRecoveriesAfterSave(self: *Runtime) void {
        for (self.project.scenes.items) |entry| {
            if (self.removeRecovery(entry.path)) {
                _ = self.writeRecoveryFile(entry.path, "");
            }
        }
    }

    fn writeRecoveryCopy(self: *Runtime, announce: bool) bool {
        if (self.state.playing) {
            if (announce) self.setStatus("Stop play before saving a recovery copy");
            return false;
        }
        if (self.prefab_edit != null) {
            if (announce) self.setStatus("Finish prefab source editing before saving a recovery copy");
            return false;
        }
        const entry = self.project.activeEntry() orelse return false;
        const scene_path = self.allocator.dupe(u8, entry.path) catch return false;
        defer self.allocator.free(scene_path);
        const bytes = self.state.encode(self.definitions) catch |err| {
            if (announce) self.setStatusFmt("Recovery copy failed: {s}", .{@errorName(err)});
            return false;
        };
        defer self.allocator.free(bytes);
        const differs = self.state.isDirty() or !self.encodedSceneEquals(self.project.active_scene, bytes);
        self.storeRecovery(scene_path, bytes, differs);
        const wrote = self.writeRecoveryFile(scene_path, bytes);
        if (announce) {
            if (wrote) {
                self.setStatusFmt("Saved recovery copy for {s}", .{scene_path});
            } else {
                self.setStatusFmt("Kept recovery copy in memory for {s}", .{scene_path});
            }
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
        return true;
    }

    fn saveRecoveryNow(self: *Runtime) void {
        _ = self.writeRecoveryCopy(true);
    }

    fn restoreRecovery(self: *Runtime) void {
        if (self.project.active_scene >= self.project.scenes.items.len) return;
        self.stopUiScrollMomentum();
        const scene_path = self.allocator.dupe(u8, self.project.scenes.items[self.project.active_scene].path) catch return;
        defer self.allocator.free(scene_path);
        const recovery = self.findRecovery(scene_path) orelse {
            self.setStatus("No recovery copy for this scene");
            return;
        };
        const bytes = self.allocator.dupe(u8, recovery.bytes) catch return;
        defer self.allocator.free(bytes);
        const differs = !self.encodedSceneEquals(self.project.active_scene, bytes);
        if (self.state.playing) self.stopPlay();
        const previous_panel = self.state.active_panel;
        const previous_mobile_panel = self.state.mobile_panel;
        const previous_drawer = self.state.drawer_open;
        const previous_tool = self.state.tool;
        const previous_gizmo_mode = self.state.gizmo;
        self.state.loadBytes(bytes, self.definitions) catch |err| {
            self.setStatusFmt("Recovery restore failed: {s}", .{@errorName(err)});
            return;
        };
        self.prefab_selection = null;
        self.state.active_panel = previous_panel;
        self.state.mobile_panel = previous_mobile_panel;
        self.state.tool = previous_tool;
        self.state.gizmo = previous_gizmo_mode;
        self.state.dirty = differs;
        self.updateStateViewport();
        _ = self.state.setDrawerOpen(previous_drawer);
        self.updateStateViewport();
        self.camera_manual_override = false;
        self.authored_camera_valid = false;
        self.last_preview_camera = null;
        self.selectInitialCamera();
        if (self.findRecovery(scene_path)) |entry| entry.differs_from_saved = differs;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        if (differs) {
            self.setStatusFmt("Restored recovery for {s}; it differs from the saved file", .{scene_path});
        } else {
            self.setStatusFmt("Restored recovery for {s}; it matches the saved file", .{scene_path});
        }
    }

    fn discardRecovery(self: *Runtime) void {
        const active_entry = self.project.activeEntry() orelse return;
        const scene_path = self.allocator.dupe(u8, active_entry.path) catch return;
        defer self.allocator.free(scene_path);
        if (!self.removeRecovery(scene_path)) {
            self.setStatus("No recovery copy to discard");
            return;
        }
        _ = self.writeRecoveryFile(scene_path, "");
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Discarded recovery copy for {s}", .{scene_path});
    }

    fn clearPrefabTreeTargets(self: *Runtime) void {
        self.prefab_tree_targets.clearRetainingCapacity();
    }

    fn clearPrefabOverrideTargets(self: *Runtime) void {
        for (self.prefab_override_targets.items) |*target| target.deinit(self.allocator);
        self.prefab_override_targets.clearRetainingCapacity();
    }

    fn clearPrefabUiState(self: *Runtime) void {
        self.prefab_selection = null;
        if (self.prefab_edit) |edit| self.allocator.free(edit.name);
        self.prefab_edit = null;
        self.clearPrefabTreeTargets();
        self.clearPrefabOverrideTargets();
        self.prefab_promote_name_len = 0;
        @memset(&self.prefab_promote_name, 0);
    }

    fn clearDataPickerTargets(self: *Runtime) void {
        for (self.data_picker_targets.items) |*target| target.deinit(self.allocator);
        self.data_picker_targets.clearRetainingCapacity();
    }

    fn setOptionalOwnedName(self: *Runtime, slot: *?[]u8, value: ?[]const u8) void {
        if (slot.*) |existing| self.allocator.free(existing);
        slot.* = null;
        if (value) |text| {
            slot.* = self.allocator.dupe(u8, text) catch null;
        }
    }

    fn clearDataUiState(self: *Runtime) void {
        self.setOptionalOwnedName(&self.data_active_table, null);
        self.setOptionalOwnedName(&self.data_selected_record_id, null);
        self.data_record_query_len = 0;
        @memset(&self.data_record_query, 0);
        self.data_new_record_id_len = 0;
        @memset(&self.data_new_record_id, 0);
        if (self.data_picker) |*picker| picker.deinit(self.allocator);
        self.data_picker = null;
        self.clearDataPickerTargets();
        self.scenario_selected = 0;
        if (self.scenario_report.len != 0) self.allocator.free(self.scenario_report);
        self.scenario_report = &.{};
        self.scenario_ran = false;
        self.scenario_passed = 0;
        self.scenario_failed = 0;
    }

    fn hasPrefabInstances(self: *const Runtime) bool {
        for (self.state.document.nodes.items) |node| {
            if (node.kind == .prefab_instance) return true;
        }
        return false;
    }

    fn expandDocumentForUi(self: *Runtime, backing: Allocator) !prefab_mod.Expanded {
        return prefab_mod.expand(backing, &self.state.document, self.project.prefabs.items, self.definitions);
    }

    fn prefabEditingName(self: *const Runtime) []const u8 {
        if (self.prefab_edit) |edit| return edit.name;
        return "";
    }

    fn clearAssetCatalog(self: *Runtime) void {
        for (self.asset_catalog.items) |*entry| entry.deinit(self.allocator);
        self.asset_catalog.clearRetainingCapacity();
    }

    fn addCatalogEntry(
        self: *Runtime,
        kind: validation_mod.AssetKind,
        name: []const u8,
        path: []const u8,
        status: validation_mod.AssetStatus,
        detail: []const u8,
    ) void {
        const name_copy = self.allocator.dupe(u8, name) catch return;
        const path_copy = self.allocator.dupe(u8, path) catch {
            self.allocator.free(name_copy);
            return;
        };
        const detail_copy = self.allocator.dupe(u8, detail) catch {
            self.allocator.free(name_copy);
            self.allocator.free(path_copy);
            return;
        };
        self.asset_catalog.append(self.allocator, .{
            .kind = kind,
            .name = name_copy,
            .path = path_copy,
            .status = status,
            .detail = detail_copy,
        }) catch {
            self.allocator.free(name_copy);
            self.allocator.free(path_copy);
            self.allocator.free(detail_copy);
        };
    }

    fn projectFileExists(self: *Runtime, relative_path: []const u8) bool {
        if (builtin.target.os.tag == .freestanding) return true;
        const io = self.io orelse return true;
        const directory = self.project.project_dir orelse return true;
        const full_path = std.fs.path.join(self.allocator, &.{ directory, relative_path }) catch return true;
        defer self.allocator.free(full_path);
        std.Io.Dir.cwd().access(io, full_path, .{}) catch return false;
        return true;
    }

    fn rebuildAssetCatalog(self: *Runtime) void {
        self.clearAssetCatalog();
        self.asset_catalog_dirty = false;

        self.addCatalogEntry(.mesh, "cube", "(built-in)", .ok, "Built-in cube primitive");
        self.addCatalogEntry(.mesh, "plane", "(built-in)", .ok, "Built-in plane primitive");
        for (self.project.manifest.meshes.items) |asset| {
            var part_count: usize = 0;
            for (self.meshes.items) |mesh| {
                if (std.mem.eql(u8, mesh.base_name, asset.name)) part_count += 1;
            }
            var detail_buffer: [160]u8 = undefined;
            var detail: []const u8 = "missing or malformed mesh file";
            var status = validation_mod.AssetStatus.invalid;
            if (part_count > 0) {
                status = .ok;
                if (asset.import.fit) |fit| {
                    detail = std.fmt.bufPrint(&detail_buffer, "{d} part(s), import fit {d:.3}", .{ part_count, fit }) catch "imported mesh";
                } else {
                    detail = std.fmt.bufPrint(&detail_buffer, "{d} part(s), import scale {d:.3}", .{ part_count, asset.import.scale }) catch "imported mesh";
                }
            }
            self.addCatalogEntry(.mesh, asset.name, asset.path, status, detail);
        }

        self.addCatalogEntry(.model, "editor-box", "(built-in)", .ok, "Built-in parametric box");
        for (self.project.manifest.models.items) |asset| {
            var detail_buffer: [160]u8 = undefined;
            var detail: []const u8 = "missing or malformed model definition";
            var status = validation_mod.AssetStatus.invalid;
            for (self.model_definitions.items) |parsed| {
                if (!std.mem.eql(u8, parsed.name, asset.name)) continue;
                status = .ok;
                detail = std.fmt.bufPrint(&detail_buffer, "{d} parameter(s), {d} node template(s)", .{ parsed.specs.len, parsed.nodes.len }) catch "model definition";
                break;
            }
            self.addCatalogEntry(.model, asset.name, asset.path, status, detail);
        }

        for (self.project.manifest.textures.items) |asset| {
            var detail_buffer: [160]u8 = undefined;
            var detail: []const u8 = "missing or malformed image";
            var status = validation_mod.AssetStatus.invalid;
            for (self.textures.items) |texture| {
                if (!std.mem.eql(u8, texture.name, asset.name) and !std.mem.eql(u8, texture.path, asset.path)) continue;
                if (texture.width == 0 or texture.height == 0) break;
                status = .ok;
                detail = std.fmt.bufPrint(&detail_buffer, "{d}x{d} texture", .{ texture.width, texture.height }) catch "texture";
                break;
            }
            self.addCatalogEntry(.texture, asset.name, asset.path, status, detail);
        }

        for (self.project.manifest.sounds.items) |asset| {
            const status: validation_mod.AssetStatus = if (self.projectFileExists(asset.path)) .ok else .missing;
            self.addCatalogEntry(.sound, asset.name, asset.path, status, if (status == .ok) "Manifest sound asset" else "sound file not found");
        }

        for (self.project.manifest.tilesets.items) |asset| {
            var detail_buffer: [200]u8 = undefined;
            var detail: []const u8 = "missing or invalid tileset asset";
            var status = validation_mod.AssetStatus.invalid;
            if (self.findTileset(asset.name)) |tileset| {
                tileset.asset.validate() catch |err| {
                    detail = std.fmt.bufPrint(&detail_buffer, "tileset validation failed: {s}", .{@errorName(err)}) catch "invalid tileset";
                    self.addCatalogEntry(.tileset, asset.name, asset.path, status, detail);
                    continue;
                };
                if (self.findEditorTexture(tileset.asset.atlas_texture) == null) {
                    detail = std.fmt.bufPrint(&detail_buffer, "missing atlas texture '{s}'", .{tileset.asset.atlas_texture}) catch "missing atlas texture";
                } else {
                    status = .ok;
                    detail = std.fmt.bufPrint(&detail_buffer, "{d} tile(s), {d}x{d} cells, atlas {s}", .{
                        tileset.asset.tileCount(),
                        tileset.asset.tile_width,
                        tileset.asset.tile_height,
                        tileset.asset.atlas_texture,
                    }) catch "tileset";
                }
            }
            self.addCatalogEntry(.tileset, asset.name, asset.path, status, detail);
        }

        for (self.project.manifest.tilemaps.items) |asset| {
            var detail_buffer: [200]u8 = undefined;
            var detail: []const u8 = "missing or invalid tilemap asset";
            var status = validation_mod.AssetStatus.invalid;
            if (self.findTilemap(asset.name)) |tilemap| {
                var invalid_reason: ?[]const u8 = null;
                tilemap.asset.validate() catch |err| {
                    detail = std.fmt.bufPrint(&detail_buffer, "tilemap validation failed: {s}", .{@errorName(err)}) catch "invalid tilemap";
                    invalid_reason = detail;
                };
                if (invalid_reason == null) {
                    if (self.findTileset(tilemap.asset.tileset)) |tileset| {
                        tilemap.asset.validateAgainstTileset(&tileset.asset) catch |err| {
                            detail = std.fmt.bufPrint(&detail_buffer, "tilemap/tileset mismatch: {s}", .{@errorName(err)}) catch "invalid tilemap";
                            invalid_reason = detail;
                        };
                        if (invalid_reason == null and self.findEditorTexture(tileset.asset.atlas_texture) == null) {
                            detail = std.fmt.bufPrint(&detail_buffer, "missing atlas texture '{s}'", .{tileset.asset.atlas_texture}) catch "missing atlas texture";
                            invalid_reason = detail;
                        }
                    } else {
                        detail = std.fmt.bufPrint(&detail_buffer, "missing tileset '{s}'", .{tilemap.asset.tileset}) catch "missing tileset";
                        invalid_reason = detail;
                    }
                }
                if (invalid_reason == null) {
                    status = .ok;
                    detail = std.fmt.bufPrint(&detail_buffer, "{d}x{d} cells, tile size {d:.2}, tileset {s}", .{
                        tilemap.asset.width,
                        tilemap.asset.height,
                        tilemap.asset.tile_size,
                        tilemap.asset.tileset,
                    }) catch "tilemap";
                }
            }
            self.addCatalogEntry(.tilemap, asset.name, asset.path, status, detail);
        }

        for (self.project.manifest.levels.items) |asset| {
            var detail_buffer: [200]u8 = undefined;
            var detail: []const u8 = "missing or invalid level asset";
            var status = validation_mod.AssetStatus.invalid;
            if (self.findEditorLevel(asset.name)) |level| {
                if (!level.asset.isEmpty()) {
                    status = .ok;
                    detail = std.fmt.bufPrint(&detail_buffer, "{d} wall run(s), {d} box(es), {d} prism(s)", .{
                        level.asset.walls.items.len,
                        level.asset.boxes.items.len,
                        level.asset.prisms.items.len,
                    }) catch "level geometry";
                }
            }
            self.addCatalogEntry(.level, asset.name, asset.path, status, detail);
        }

        for (self.project.manifest.scripts.items) |asset| {
            var detail_buffer: [240]u8 = undefined;
            var detail: []const u8 = "script file missing or not loaded";
            var status = validation_mod.AssetStatus.missing;
            if (self.scripts.definitionIndex(asset.name)) |index| {
                if (self.scripts.definitionAt(index)) |definition| {
                    if (!definition.valid or definition.diagnostic.len != 0) {
                        status = .invalid;
                        detail = if (definition.diagnostic.len > 0) definition.diagnostic else "script validation failed";
                    } else if (definition.source.len == 0) {
                        status = .missing;
                        detail = "script file missing or empty";
                    } else {
                        status = .ok;
                        detail = std.fmt.bufPrint(&detail_buffer, "{d} bytes, {s}", .{ definition.source.len, asset.path }) catch "Luau script";
                    }
                }
            }
            self.addCatalogEntry(.script, asset.name, asset.path, status, detail);
        }

        for (self.project.prefabs.items) |*source| {
            const status: validation_mod.AssetStatus = switch (source.status) {
                .ok => .ok,
                .missing => .missing,
                .invalid => .invalid,
            };
            var detail_buffer: [240]u8 = undefined;
            const detail: []const u8 = if (source.status == .ok) blk: {
                const root = prefab_mod.sourceRootNode(&source.document);
                const node_count = source.document.nodes.items.len;
                if (root) |node| {
                    break :blk std.fmt.bufPrint(&detail_buffer, "Prefab source: {d} node(s), root '{s}'", .{ node_count, node.name }) catch "Prefab source";
                }
                break :blk std.fmt.bufPrint(&detail_buffer, "Prefab source: {d} node(s)", .{node_count}) catch "Prefab source";
            } else if (source.diagnostic.len > 0) source.diagnostic else if (source.status == .missing) "prefab file missing" else "prefab file malformed";
            self.addCatalogEntry(.prefab, source.name, source.path, status, detail);
        }
    }

    fn ensureAssetCatalog(self: *Runtime) void {
        if (self.asset_catalog_dirty) self.rebuildAssetCatalog();
    }

    fn assetQuerySlice(self: *Runtime) []const u8 {
        if (self.editor_shell) |*shell| {
            if (shell.keys.get("asset-search")) |entity| {
                if (shell.input.edit) |*edit| {
                    if (edit.entity.eql(entity)) return edit.bufferSlice();
                }
            }
        }
        return self.asset_query[0..self.asset_query_len];
    }

    fn pickerQuerySlice(self: *Runtime) []const u8 {
        if (self.asset_picker) |*picker| {
            if (self.editor_shell) |*shell| {
                if (shell.keys.get("asset-picker-query")) |entity| {
                    if (shell.input.edit) |*edit| {
                        if (edit.entity.eql(entity)) return edit.bufferSlice();
                    }
                }
            }
            return picker.query[0..picker.query_len];
        }
        return "";
    }

    fn setAssetQuery(self: *Runtime, text: []const u8) void {
        const length = @min(text.len, self.asset_query.len - 1);
        @memset(&self.asset_query, 0);
        @memcpy(self.asset_query[0..length], text[0..length]);
        self.asset_query_len = length;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn setAssetPickerQuery(self: *Runtime, text: []const u8) void {
        const picker = if (self.asset_picker) |*value| value else return;
        const length = @min(text.len, picker.query.len - 1);
        @memset(&picker.query, 0);
        @memcpy(picker.query[0..length], text[0..length]);
        picker.query_len = length;
        if (self.editor_shell) |*shell| {
            if (shell.keys.get("asset-picker-query")) |entity| {
                if (shell.input.edit) |*edit| {
                    if (edit.entity.eql(entity)) {
                        const edit_length = @min(text.len, edit.buffer.len - 1);
                        @memset(&edit.buffer, 0);
                        @memcpy(edit.buffer[0..edit_length], text[0..edit_length]);
                        edit.len = edit_length;
                        edit.caret = edit_length;
                        edit.anchor = null;
                        edit.dirty = false;
                    }
                }
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn validateProjectInternal(self: *Runtime, announce: bool) usize {
        self.ensureAssetCatalog();
        const scene_count = self.project.sceneCount();
        if (scene_count == 0) return 0;
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const allocator = arena_state.allocator();
        const scenes = allocator.alloc(*const scene_document.SceneDocument, scene_count) catch return 0;
        const scene_paths = allocator.alloc([]const u8, scene_count) catch return 0;
        const active = @min(self.project.active_scene, scene_count - 1);
        for (0..scene_count) |index| {
            const entry = &self.project.scenes.items[index];
            scene_paths[index] = entry.path;
            scenes[index] = if (index == active) &self.state.document else &entry.document;
        }
        const assets = allocator.alloc(validation_mod.AssetInfo, self.asset_catalog.items.len) catch return 0;
        for (self.asset_catalog.items, 0..) |entry, index| {
            assets[index] = .{
                .kind = entry.kind,
                .name = entry.name,
                .path = entry.path,
                .status = entry.status,
                .detail = entry.detail,
            };
        }
        var handles: std.ArrayList(validation_mod.MeshHandleInfo) = .empty;
        handles.append(allocator, .{ .handle = 1, .asset_name = "cube", .part_name = "cube" }) catch {};
        handles.append(allocator, .{ .handle = 2, .asset_name = "plane", .part_name = "plane" }) catch {};
        for (self.meshes.items) |mesh| {
            handles.append(allocator, .{
                .handle = mesh.handle,
                .asset_name = mesh.base_name,
                .part_name = mesh.name,
            }) catch {};
        }
        const report = validation_mod.validate(self.allocator, .{
            .scene_paths = scene_paths,
            .scenes = scenes,
            .definitions = self.definitions,
            .scripts = self.scripts.definitions.items,
            .assets = assets,
            .mesh_handles = handles.items,
            .prefabs = self.project.prefabs.items,
            .data = &self.project.data,
            .scenarios = self.project.scenarios.items,
            .animations = self.project.animations.items,
        }) catch |err| {
            if (announce) self.setStatusFmt("Validation failed: {s}", .{@errorName(err)});
            return 0;
        };
        if (self.validation_report) |*old| old.deinit();
        self.validation_report = report;
        self.validation_ran = true;
        const errors = self.validation_report.?.errorCount();
        const warnings = self.validation_report.?.warningCount();
        if (announce) {
            if (errors == 0 and warnings == 0) {
                self.setStatus("Validation: no issues found");
            } else {
                self.setStatusFmt("Validation: {d} error(s), {d} warning(s)", .{ errors, warnings });
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return errors + warnings;
    }

    fn resolveValidationIssue(self: *Runtime, issue_index: i32) void {
        const report = if (self.validation_report) |*value| value else return;
        if (issue_index < 0 or @as(usize, @intCast(issue_index)) >= report.issues.len) return;
        const issue = report.issues[@intCast(issue_index)];
        if (issue.scene_index) |scene_index| {
            if (scene_index < self.project.sceneCount()) {
                if (scene_index != self.project.active_scene) {
                    self.switchScene(@intCast(scene_index));
                    if (self.project.active_scene != scene_index) return;
                }
                if (issue.node_id) |node_id| {
                    if (self.state.document.findNodeConst(node_id) != null) {
                        _ = self.state.selectNode(node_id);
                        self.state.active_panel = .inspector;
                        self.ui_model_dirty = true;
                        self.redraw_requested = true;
                        const node_name = if (issue.node_name.len > 0) issue.node_name else "node";
                        self.setStatusFmt("Located {s} in {s}", .{ node_name, if (issue.scene_path.len > 0) issue.scene_path else "scene" });
                        return;
                    }
                }
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatusFmt("Opened {s} for validation issue", .{if (issue.scene_path.len > 0) issue.scene_path else "scene"});
                return;
            }
        }
        if (issue.asset_kind) |kind| {
            for (self.asset_catalog.items, 0..) |entry, index| {
                if (entry.kind == kind and std.mem.eql(u8, entry.name, issue.asset_name)) {
                    self.selected_asset = index;
                    self.state.active_panel = .assets;
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    self.setStatusFmt("Selected asset {s} ({s})", .{ entry.name, entry.kind.label() });
                    return;
                }
            }
        }
        self.setStatus("Validation issue could not be located");
    }

    fn validateProjectAction(self: *Runtime) void {
        _ = self.validateProjectInternal(true);
    }

    fn preflightPlayValidation(self: *Runtime) usize {
        return self.validateProjectInternal(false);
    }

    fn openAssetPicker(self: *Runtime, schema_index: u32, field_index: u32, kind: validation_mod.AssetKind) void {
        self.closeOverlayInput();
        self.asset_picker = .{
            .kind = kind,
            .schema_index = schema_index,
            .field_index = field_index,
        };
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Choose a {s} asset", .{kind.label()});
    }

    fn closeAssetPicker(self: *Runtime) void {
        self.closeOverlayInput();
        self.asset_picker = null;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn componentFieldAssetKind(component_name: []const u8, field_name: []const u8) ?validation_mod.AssetKind {
        if (std.mem.eql(u8, component_name, "render.MeshInstance3D") and std.mem.eql(u8, field_name, "mesh")) return .mesh;
        if (std.mem.eql(u8, component_name, "render.Sprite") and std.mem.eql(u8, field_name, "texture_asset")) return .texture;
        if (std.mem.eql(u8, component_name, "ui.Image") and std.mem.eql(u8, field_name, "texture")) return .texture;
        if (std.mem.eql(u8, component_name, "ui.Text") and std.mem.eql(u8, field_name, "font")) return .texture;
        return null;
    }

    fn behaviorParamAssetKind(kind: behavior_schema.ParamKind) ?validation_mod.AssetKind {
        return switch (kind) {
            .sound => .sound,
            .texture => .texture,
            .mesh => .mesh,
            .model => .model,
            .script => .script,
            else => null,
        };
    }

    fn meshHandleForAsset(self: *Runtime, asset_name: []const u8) ?u32 {
        if (std.mem.eql(u8, asset_name, "cube")) return 1;
        if (std.mem.eql(u8, asset_name, "plane")) return 2;
        for (self.meshes.items) |mesh| {
            if (std.mem.eql(u8, mesh.base_name, asset_name)) return mesh.handle;
        }
        return null;
    }

    fn pickAssetFromPicker(self: *Runtime, catalog_index: i32) void {
        const picker = if (self.asset_picker) |*value| value.* else return;
        if (catalog_index < 0) return;
        self.ensureAssetCatalog();
        const requested: usize = @intCast(catalog_index);
        if (requested >= self.asset_catalog.items.len) return;
        const entry = &self.asset_catalog.items[requested];
        if (entry.kind != picker.kind) {
            self.setStatusFmt("Expected a {s} asset", .{picker.kind.label()});
            return;
        }
        if (entry.status != .ok) {
            self.setStatusFmt("Asset {s} is unavailable ({s})", .{ entry.name, if (entry.status == .missing) "missing" else "invalid" });
            return;
        }
        var value_buffer: [64]u8 = undefined;
        const schema_index: i32 = @intCast(picker.schema_index);
        const field_index: i32 = @intCast(picker.field_index);
        if (schema_index >= 0 and @as(usize, @intCast(schema_index)) < component_schema.components.len) {
            const spec = &component_schema.components[@intCast(schema_index)];
            if (field_index < 0 or @as(usize, @intCast(field_index)) >= spec.fields.len) return;
            const field = &spec.fields[@intCast(field_index)];
            if (!std.mem.eql(u8, spec.name, "render.MeshInstance3D") or !std.mem.eql(u8, field.name, "mesh")) {
                if (entry.kind != .texture) {
                    self.setStatusFmt("No picker assignment is available for {s}.{s}", .{ spec.name, field.name });
                    return;
                }
            }
            if (std.mem.eql(u8, spec.name, "render.MeshInstance3D") and std.mem.eql(u8, field.name, "mesh")) {
                const handle = self.meshHandleForAsset(entry.name) orelse {
                    self.setStatusFmt("Mesh asset {s} has no loaded render handle", .{entry.name});
                    return;
                };
                const text = std.fmt.bufPrint(&value_buffer, "{d}", .{handle}) catch return;
                self.setSelectedComponentField(schema_index, field_index, text);
            } else if (std.mem.eql(u8, spec.name, "render.Sprite") and std.mem.eql(u8, field.name, "texture_asset")) {
                const texture_id = loomis.ui.texture.idFromName(entry.name);
                const text = std.fmt.bufPrint(&value_buffer, "{d}", .{texture_id}) catch return;
                self.setSelectedComponentField(schema_index, field_index, text);
            } else if (std.mem.eql(u8, spec.name, "ui.Image") and std.mem.eql(u8, field.name, "texture")) {
                const texture_id = loomis.ui.texture.idFromName(entry.name);
                const text = std.fmt.bufPrint(&value_buffer, "{d}", .{texture_id}) catch return;
                self.setSelectedComponentField(schema_index, field_index, text);
            } else if (std.mem.eql(u8, spec.name, "ui.Text") and std.mem.eql(u8, field.name, "font")) {
                const texture_id = loomis.ui.texture.idFromName(entry.name);
                const text = std.fmt.bufPrint(&value_buffer, "{d}", .{texture_id}) catch return;
                self.setSelectedComponentField(schema_index, field_index, text);
            } else {
                self.setStatusFmt("No picker assignment is available for {s}.{s}", .{ spec.name, field.name });
                return;
            }
        } else {
            self.setSelectedComponentField(schema_index, field_index, entry.name);
        }
        self.closeAssetPicker();
        self.setStatusFmt("Assigned {s} asset {s}", .{ entry.kind.label(), entry.name });
    }

    fn findAssetCatalogIndex(self: *Runtime, kind: validation_mod.AssetKind, name: []const u8) ?usize {
        self.ensureAssetCatalog();
        for (self.asset_catalog.items, 0..) |entry, index| {
            if (entry.kind == kind and std.mem.eql(u8, entry.name, name)) return index;
        }
        return null;
    }

    fn createAssetFromPicker(self: *Runtime) void {
        const picker = if (self.asset_picker) |value| value else return;
        if (picker.kind != .script) {
            self.setStatus("Create-new is available for script fields");
            return;
        }
        var serial: usize = 1;
        var name_buffer: [64]u8 = undefined;
        while (serial < 1000) : (serial += 1) {
            const candidate = std.fmt.bufPrint(&name_buffer, "new_script_{d}", .{serial}) catch return;
            if (self.scripts.definitionIndex(candidate) != null) continue;
            self.createScript(candidate);
            if (self.scripts.definitionIndex(candidate) == null) return;
            self.asset_catalog_dirty = true;
            self.ensureAssetCatalog();
            if (self.findAssetCatalogIndex(.script, candidate)) |catalog_index| {
                self.pickAssetFromPicker(@intCast(catalog_index));
            }
            return;
        }
        self.setStatus("Could not allocate a new script name");
    }

    fn clearAssetField(self: *Runtime) void {
        const picker = if (self.asset_picker) |value| value else return;
        var value_buffer: [8]u8 = undefined;
        const schema_index: i32 = @intCast(picker.schema_index);
        const field_index: i32 = @intCast(picker.field_index);
        if (schema_index >= 0 and @as(usize, @intCast(schema_index)) < component_schema.components.len) {
            const text = std.fmt.bufPrint(&value_buffer, "0", .{}) catch "0";
            self.setSelectedComponentField(schema_index, field_index, text);
        } else {
            self.setSelectedComponentField(schema_index, field_index, "");
        }
        self.closeAssetPicker();
        self.setStatus("Cleared asset reference");
    }

    fn dataQuerySlice(self: *Runtime) []const u8 {
        if (self.editor_shell) |*shell| {
            if (shell.keys.get("data-record-search")) |entity| {
                if (shell.input.edit) |*edit| {
                    if (edit.entity.eql(entity)) return edit.bufferSlice();
                }
            }
        }
        return self.data_record_query[0..self.data_record_query_len];
    }

    fn dataPickerQuerySlice(self: *Runtime) []const u8 {
        if (self.data_picker) |*picker| {
            if (self.editor_shell) |*shell| {
                if (shell.keys.get("data-picker-query")) |entity| {
                    if (shell.input.edit) |*edit| {
                        if (edit.entity.eql(entity)) return edit.bufferSlice();
                    }
                }
            }
            return picker.query[0..picker.query_len];
        }
        return "";
    }

    fn activeDataTableName(self: *const Runtime) []const u8 {
        if (self.data_active_table) |name| {
            if (self.project.data.findTableConst(name) != null) return name;
        }
        if (self.project.data.tables.items.len == 0) return "";
        return self.project.data.tables.items[0].name;
    }

    fn selectedDataTableIndex(self: *const Runtime) u32 {
        const name = self.activeDataTableName();
        const index = self.project.data.findTableIndex(name) orelse return 0;
        return @intCast(@min(index, @as(usize, std.math.maxInt(u32))));
    }

    fn selectDataTable(self: *Runtime, index: u32) void {
        if (index >= self.project.data.tables.items.len) return;
        const table = &self.project.data.tables.items[index];
        self.setOptionalOwnedName(&self.data_active_table, table.name);
        self.setOptionalOwnedName(&self.data_selected_record_id, null);
        self.data_record_query_len = 0;
        @memset(&self.data_record_query, 0);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Selected data table {s}", .{table.name});
    }

    fn setDataSearch(self: *Runtime, text: []const u8) void {
        const length = @min(text.len, self.data_record_query.len - 1);
        @memset(&self.data_record_query, 0);
        @memcpy(self.data_record_query[0..length], text[0..length]);
        self.data_record_query_len = length;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn selectDataRecord(self: *Runtime, table_index: u32, record_index: u32) void {
        if (table_index >= self.project.data.tables.items.len) return;
        const table = &self.project.data.tables.items[table_index];
        if (record_index >= table.records.len) return;
        const record = &table.records[record_index];
        self.setOptionalOwnedName(&self.data_selected_record_id, record.id);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Selected data record {s}", .{record.id});
    }

    fn commitDataAssetMutation(self: *Runtime, kind: u8, name: []const u8, before: []const u8, after: []const u8, label: []const u8) void {
        if (std.mem.eql(u8, before, after)) return;
        const changed = self.state.recordDataAssetEdit(kind, name, label, before, after) catch |err| {
            self.setStatusFmt("data undo record failed: {s}", .{@errorName(err)});
            return;
        };
        if (!changed) return;
        if (kind == 0) {
            self.project.data.markDirty(0, name, true);
        } else if (kind == 1) {
            self.project.data.markDirty(1, name, true);
        } else if (kind == 2) {
            if (self.project.findScenario(name)) |scenario| scenario.dirty = true;
        }
        self.asset_catalog_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        _ = self.validateProjectInternal(false);
    }

    fn dataFieldNameForIndex(self: *Runtime, field_index: u32) ?[]const u8 {
        const table_name = self.activeDataTableName();
        if (table_name.len == 0) return null;
        const table = self.project.data.findTable(table_name) orelse return null;
        if (table.status != .ok) return null;
        const record_id = self.data_selected_record_id orelse return null;
        const record_index = table.findRecordIndex(record_id) orelse return null;
        const schema_asset = self.project.data.findSchemaConst(table.schema_name);
        if (schema_asset) |asset| {
            if (asset.status == .ok) {
                if (asset.schema) |*schema| {
                    if (field_index < schema.fields.len) return schema.fields[field_index].name;
                    var unknown_index: usize = field_index - schema.fields.len;
                    for (table.records[record_index].fields) |field| {
                        if (schema.findField(field.name) != null) continue;
                        if (unknown_index == 0) return field.name;
                        unknown_index -= 1;
                    }
                    return null;
                }
            }
        }
        return null;
    }

    fn setDataField(self: *Runtime, field_index: u32, raw_text: []const u8) void {
        const table_name = self.activeDataTableName();
        if (table_name.len == 0) return;
        const table = self.project.data.findTable(table_name) orelse return;
        if (table.status != .ok) {
            self.setStatus("Cannot edit a malformed data table; fix its syntax first");
            return;
        }
        const record_id = self.data_selected_record_id orelse return;
        const record_index = table.findRecordIndex(record_id) orelse return;
        const field_name = self.dataFieldNameForIndex(field_index) orelse return;
        const before = table.encode() catch return;
        defer self.allocator.free(before);
        const changed = table.setRecordFieldText(record_index, field_name, raw_text) catch |err| {
            self.setStatusFmt("Set data field failed: {s}", .{@errorName(err)});
            return;
        };
        if (!changed) return;
        const after = table.encode() catch return;
        defer self.allocator.free(after);
        self.commitDataAssetMutation(1, table.name, before, after, "Edit data record field");
        self.setStatusFmt("Updated {s}.{s} = {s}", .{ record_id, field_name, raw_text });
    }

    fn setDataNewRecordId(self: *Runtime, text: []const u8) void {
        const length = @min(text.len, self.data_new_record_id.len - 1);
        @memset(&self.data_new_record_id, 0);
        @memcpy(self.data_new_record_id[0..length], text[0..length]);
        self.data_new_record_id_len = length;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn addDataRecord(self: *Runtime) void {
        const table_name = self.activeDataTableName();
        if (table_name.len == 0) return;
        const table = self.project.data.findTable(table_name) orelse return;
        if (table.status != .ok) {
            self.setStatus("Cannot add a record to a malformed data table");
            return;
        }
        var id_buffer: [64]u8 = undefined;
        const base_id = if (self.data_new_record_id_len > 0) self.data_new_record_id[0..self.data_new_record_id_len] else "new_record";
        var record_id: []const u8 = base_id;
        if (table.findRecordIndex(record_id) != null) {
            var serial: usize = 2;
            while (serial < 1000) : (serial += 1) {
                record_id = std.fmt.bufPrint(&id_buffer, "{s}_{d}", .{ base_id, serial }) catch return;
                if (table.findRecordIndex(record_id) == null) break;
            }
        }
        const schema_asset = self.project.data.findSchemaConst(table.schema_name);
        const schema: ?*const data_assets_mod.Schema = if (schema_asset) |asset|
            if (asset.status == .ok) if (asset.schema) |*decl| decl else null else null
        else
            null;
        const before = table.encode() catch return;
        defer self.allocator.free(before);
        const added = table.addRecord(record_id, schema) catch |err| {
            self.setStatusFmt("Add data record failed: {s}", .{@errorName(err)});
            return;
        };
        if (!added) {
            self.setStatusFmt("Data record id '{s}' is empty or already exists", .{record_id});
            return;
        }
        const after = table.encode() catch return;
        defer self.allocator.free(after);
        self.setOptionalOwnedName(&self.data_selected_record_id, record_id);
        self.commitDataAssetMutation(1, table.name, before, after, "Add data record");
        self.setStatusFmt("Added data record {s}", .{record_id});
    }

    fn deleteDataRecord(self: *Runtime) void {
        const table_name = self.activeDataTableName();
        if (table_name.len == 0) return;
        const table = self.project.data.findTable(table_name) orelse return;
        if (table.status != .ok) {
            self.setStatus("Cannot delete from a malformed data table");
            return;
        }
        const record_id = self.data_selected_record_id orelse {
            self.setStatus("Select a data record to delete");
            return;
        };
        const record_index = table.findRecordIndex(record_id) orelse return;
        const record_id_copy = self.allocator.dupe(u8, record_id) catch return;
        defer self.allocator.free(record_id_copy);
        const before = table.encode() catch return;
        defer self.allocator.free(before);
        _ = table.removeRecord(record_index) catch return;
        const after = table.encode() catch return;
        defer self.allocator.free(after);
        self.setOptionalOwnedName(&self.data_selected_record_id, null);
        self.commitDataAssetMutation(1, table.name, before, after, "Delete data record");
        self.setStatusFmt("Deleted data record {s}", .{record_id_copy});
    }

    fn openDataPicker(self: *Runtime, schema_index: u32, field_index: u32, schema_name: []const u8) void {
        self.closeOverlayInput();
        if (self.data_picker) |*old_picker| old_picker.deinit(self.allocator);
        const name_copy = self.allocator.dupe(u8, schema_name) catch return;
        self.data_picker = .{
            .schema_index = schema_index,
            .field_index = field_index,
            .schema_name = name_copy,
            .focus_pending = true,
        };
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        if (schema_name.len == 0) {
            self.setStatus("Set the data schema before picking a record");
        } else {
            self.setStatusFmt("Choose a record from schema {s}", .{schema_name});
        }
    }

    fn closeDataPicker(self: *Runtime) void {
        self.closeOverlayInput();
        if (self.data_picker) |*picker| picker.deinit(self.allocator);
        self.data_picker = null;
        self.clearDataPickerTargets();
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn setDataPickerQuery(self: *Runtime, text: []const u8) void {
        const picker = if (self.data_picker) |*value| value else return;
        const length = @min(text.len, picker.query.len - 1);
        @memset(&picker.query, 0);
        @memcpy(picker.query[0..length], text[0..length]);
        picker.query_len = length;
        if (self.editor_shell) |*shell| {
            if (shell.keys.get("data-picker-query")) |entity| {
                if (shell.input.edit) |*edit| {
                    if (edit.entity.eql(entity)) {
                        const edit_length = @min(text.len, edit.buffer.len - 1);
                        @memset(&edit.buffer, 0);
                        @memcpy(edit.buffer[0..edit_length], text[0..edit_length]);
                        edit.len = edit_length;
                        edit.caret = edit_length;
                        edit.anchor = null;
                        edit.dirty = false;
                    }
                }
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn pickDataRecord(self: *Runtime, target_index: u32) void {
        const picker = if (self.data_picker) |value| value else return;
        if (target_index >= self.data_picker_targets.items.len) return;
        const target = &self.data_picker_targets.items[target_index];
        const record_id = self.allocator.dupe(u8, target.record_id) catch return;
        defer self.allocator.free(record_id);
        self.setSelectedComponentField(@intCast(picker.schema_index), @intCast(picker.field_index), record_id);
        self.closeDataPicker();
        self.setStatusFmt("Assigned data record {s}", .{record_id});
    }

    fn clearDataPickerField(self: *Runtime) void {
        const picker = if (self.data_picker) |value| value else return;
        self.setSelectedComponentField(@intCast(picker.schema_index), @intCast(picker.field_index), "");
        self.closeDataPicker();
        self.setStatus("Cleared data reference");
    }

    fn dataSchemaForNodeComponent(self: *Runtime, node_id: Id, component_name: []const u8, field_name: []const u8) []const u8 {
        if (!std.mem.eql(u8, component_name, "data.RecordRef") or !std.mem.eql(u8, field_name, "record")) return "";
        const component = self.state.document.findNodeComponentConst(node_id, "data.RecordRef") orelse return "";
        for (component.fields) |field| {
            if (std.mem.eql(u8, field.name, "schema") and field.value == .bytes) {
                return std.mem.sliceTo(field.value.bytes, 0);
            }
        }
        return "";
    }

    fn dataSchemaForNodeInDocument(self: *Runtime, document: *const scene_document.SceneDocument, node_id: Id, component_name: []const u8, field_name: []const u8) []const u8 {
        _ = self;
        if (!std.mem.eql(u8, component_name, "data.RecordRef") or !std.mem.eql(u8, field_name, "record")) return "";
        const component = document.findNodeComponentConst(node_id, "data.RecordRef") orelse return "";
        for (component.fields) |field| {
            if (std.mem.eql(u8, field.name, "schema") and field.value == .bytes) {
                return std.mem.sliceTo(field.value.bytes, 0);
            }
        }
        return "";
    }

    fn buildDataView(self: *Runtime, arena: Allocator) !editor_ui_mod.DataTableView {
        var view = editor_ui_mod.DataTableView{};
        const store = &self.project.data;
        const names = try arena.alloc([]const u8, store.tables.items.len);
        for (store.tables.items, 0..) |table, index| names[index] = table.name;
        view.table_names = names;
        const active_name = self.activeDataTableName();
        view.active_table = active_name;
        if (active_name.len == 0) return view;
        const table = store.findTableConst(active_name) orelse return view;
        view.table_path = table.path;
        view.table_status = @tagName(table.status);
        view.table_diagnostic = table.diagnostic;
        view.schema_name = table.schema_name;
        const schema_asset = store.findSchemaConst(table.schema_name);
        if (schema_asset) |asset| {
            view.schema_status = @tagName(asset.status);
            view.schema_diagnostic = asset.diagnostic;
            if (asset.status == .ok) {
                if (asset.schema) |*schema| {
                    view.schema_label = if (schema.label.len != 0) schema.label else schema.name;
                }
            }
        } else {
            view.schema_status = "missing";
        }
        const schema: ?*const data_assets_mod.Schema = if (schema_asset) |asset|
            if (asset.status == .ok) if (asset.schema) |*decl| decl else null else null
        else
            null;

        const query = self.dataQuerySlice();
        view.query = query;
        var matching: std.ArrayList(editor_ui_mod.DataRecordRow) = .empty;
        for (table.records, 0..) |record, record_index| {
            const summary = data_assets_mod.recordSummary(arena, schema, &record) catch "";
            const matches = query.len == 0 or containsIgnoreCase(record.id, query) or containsIgnoreCase(summary, query);
            if (!matches) continue;
            try matching.append(arena, .{
                .index = @intCast(record_index),
                .id = record.id,
                .summary = summary,
                .selected = if (self.data_selected_record_id) |selected| std.mem.eql(u8, selected, record.id) else false,
            });
        }
        view.records = matching.items;

        if (self.data_selected_record_id) |selected_id| {
            if (table.findRecordIndex(selected_id)) |selected_index| {
                const record = &table.records[selected_index];
                view.selected_record_id = record.id;
                var fields: std.ArrayList(editor_ui_mod.DataFieldRow) = .empty;
                if (schema) |decl| {
                    for (decl.fields, 0..) |*decl_field, field_index| {
                        const raw = record.findField(decl_field.name);
                        var text: []const u8 = undefined;
                        var invalid = false;
                        if (raw) |record_field| {
                            text = record_field.text;
                            _ = data_assets_mod.parseValue(arena, decl_field.kind, decl_field.options, record_field.text) catch {
                                invalid = true;
                            };
                        } else {
                            text = data_assets_mod.formatValue(arena, decl_field.default_value) catch "";
                            if (!decl_field.default_valid) invalid = true;
                        }
                        try fields.append(arena, .{
                            .index = @intCast(field_index),
                            .name = decl_field.name,
                            .label = decl_field.displayLabel(),
                            .kind = decl_field.kind.label(),
                            .value = text,
                            .invalid = invalid,
                        });
                    }
                    for (record.fields) |field| {
                        if (decl.findField(field.name) != null) continue;
                        try fields.append(arena, .{
                            .index = @intCast(fields.items.len),
                            .name = field.name,
                            .label = try std.fmt.allocPrint(arena, "{s} (unknown)", .{field.name}),
                            .kind = "unknown",
                            .value = field.text,
                        });
                    }
                } else {
                    for (record.fields, 0..) |field, field_index| {
                        try fields.append(arena, .{
                            .index = @intCast(field_index),
                            .name = field.name,
                            .label = field.name,
                            .kind = "unknown",
                            .value = field.text,
                        });
                    }
                }
                view.fields = fields.items;
            }
        }
        view.new_record_id = if (self.data_new_record_id_len > 0) self.data_new_record_id[0..self.data_new_record_id_len] else "new_record";
        return view;
    }

    const DataShellState = struct {
        view: editor_ui_mod.DataTableView = .{},
        picker_open: bool = false,
        picker_schema: []const u8 = "",
        picker_query: []const u8 = "",
        picker_rows: []const editor_ui_mod.DataPickerRow = &.{},
        scenario_rows: []const editor_ui_mod.ScenarioRow = &.{},
    };

    fn buildDataShellState(self: *Runtime, arena: Allocator) !DataShellState {
        var state = DataShellState{};
        state.view = try self.buildDataView(arena);
        self.clearDataPickerTargets();
        if (self.data_picker) |*picker| {
            state.picker_open = true;
            state.picker_schema = picker.schema_name;
            state.picker_query = self.dataPickerQuerySlice();
            var rows: std.ArrayList(editor_ui_mod.DataPickerRow) = .empty;
            const store = &self.project.data;
            for (store.tables.items) |table| {
                if (table.status != .ok) continue;
                if (!std.mem.eql(u8, table.schema_name, picker.schema_name)) continue;
                const schema_asset = store.findSchemaConst(table.schema_name);
                const schema: ?*const data_assets_mod.Schema = if (schema_asset) |asset|
                    if (asset.status == .ok) if (asset.schema) |*decl| decl else null else null
                else
                    null;
                for (table.records) |record| {
                    const summary = data_assets_mod.recordSummary(arena, schema, &record) catch "";
                    const matches = state.picker_query.len == 0 or containsIgnoreCase(record.id, state.picker_query) or containsIgnoreCase(summary, state.picker_query);
                    if (!matches) continue;
                    const target_index: u32 = @intCast(self.data_picker_targets.items.len);
                    try self.data_picker_targets.append(self.allocator, .{
                        .record_id = try self.allocator.dupe(u8, record.id),
                    });
                    try rows.append(arena, .{
                        .index = target_index,
                        .record_id = record.id,
                        .table_name = table.name,
                        .summary = summary,
                    });
                }
            }
            state.picker_rows = rows.items;
        }
        const scenario_rows = try arena.alloc(editor_ui_mod.ScenarioRow, self.project.scenarios.items.len);
        for (self.project.scenarios.items, 0..) |*scenario, index| {
            scenario_rows[index] = .{
                .index = @intCast(index),
                .name = scenario.name,
                .scene = if (scenario.scenario) |parsed| parsed.scene else "",
                .status = @tagName(scenario.status),
                .selected = index == self.scenario_selected,
            };
        }
        state.scenario_rows = scenario_rows;
        return state;
    }

    fn selectScenario(self: *Runtime, index: u32) void {
        if (index >= self.project.scenarios.items.len) return;
        self.scenario_selected = @intCast(index);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        const scenario = &self.project.scenarios.items[@intCast(index)];
        self.setStatusFmt("Selected project scenario {s}", .{scenario.name});
    }

    fn scenarioEntityByName(world: *const ecs.World, name: []const u8) ?ecs.Entity {
        var query = world.query(.{scene_runtime.SceneName}, .{}) catch return null;
        while (query.next()) |item| {
            if (std.mem.eql(u8, item.values[0].asSlice(), name)) return item.entity;
        }
        return null;
    }

    fn formatScenarioComponentValue(arena: Allocator, value: ecs.Value) []const u8 {
        return switch (value) {
            .f32 => |number| std.fmt.allocPrint(arena, "{d}", .{number}) catch "",
            .f64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}) catch "",
            .i64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}) catch "",
            .u64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}) catch "",
            .boolean => |flag| if (flag) "true" else "false",
            .bytes => |bytes| std.fmt.allocPrint(arena, "{any}", .{bytes}) catch "",
        };
    }

    fn executeScenarioStep(
        self: *Runtime,
        step: scenario_mod.Step,
        arena: Allocator,
    ) !?[]const u8 {
        const world = self.play.world() orelse return "runtime world is not available";
        switch (step) {
            .advance => |count| {
                const errors_before = self.scripts.errorCount();
                var step_index: u32 = 0;
                while (step_index < count) : (step_index += 1) {
                    self.play.stepOnce();
                    self.play.resumeRun();
                    self.updateFirstPersonPlayer(project.session.PlaySession.fixed_step);
                    _ = animation_mod.stepWorld(world, self.project.animations.items, project.session.PlaySession.fixed_step) catch {};
                    self.scripts.frame(project.session.PlaySession.fixed_step);
                }
                if (self.scripts.errorCount() > errors_before) {
                    const message = if (self.scripts.lastErrorEntry()) |entry| entry.message else "script error";
                    return try std.fmt.allocPrint(arena, "script error after {d} step(s): {s}", .{ count, message });
                }
                return null;
            },
            .set_behavior_param => |action| {
                const entity = scenarioEntityByName(world, action.node) orelse
                    return try std.fmt.allocPrint(arena, "entity '{s}' was not found for set_param", .{action.node});
                const declaration = self.scripts.behaviorDeclaration(action.behavior) orelse
                    return try std.fmt.allocPrint(arena, "behavior '{s}' is not declared", .{action.behavior});
                const param = declaration.findParam(action.param) orelse
                    return try std.fmt.allocPrint(arena, "behavior '{s}' has no parameter '{s}'", .{ action.behavior, action.param });
                var parsed = behavior_schema.parseValue(self.allocator, param, action.value) catch |err|
                    return try std.fmt.allocPrint(arena, "invalid value '{s}' for {s}.{s}: {s}", .{ action.value, action.behavior, action.param, @errorName(err) });
                defer parsed.deinit(self.allocator);
                if (!self.scripts.setBehaviorParamOverride(entity, action.behavior, param.name, parsed.value))
                    return try std.fmt.allocPrint(arena, "behavior '{s}' is not bound on entity '{s}'", .{ action.behavior, action.node });
                return null;
            },
            .set_component_field => |action| {
                const entity = scenarioEntityByName(world, action.node) orelse
                    return try std.fmt.allocPrint(arena, "entity '{s}' was not found for set_field", .{action.node});
                const final_spec = findSchemaSpecByName(action.component) orelse
                    return try std.fmt.allocPrint(arena, "unknown component '{s}'", .{action.component});
                var field_spec: ?*const component_schema.FieldSpec = null;
                for (final_spec.fields) |*candidate| {
                    if (std.mem.eql(u8, candidate.name, action.field)) {
                        field_spec = candidate;
                        break;
                    }
                }
                const field = field_spec orelse
                    return try std.fmt.allocPrint(arena, "component '{s}' has no field '{s}'", .{ action.component, action.field });
                const comp_id = world.componentIdByName(action.component) orelse
                    return try std.fmt.allocPrint(arena, "component '{s}' is not registered", .{action.component});
                if (!world.hasId(entity, comp_id))
                    return try std.fmt.allocPrint(arena, "entity '{s}' has no component '{s}'", .{ action.node, action.component });
                var parsed = component_schema.parseValue(self.allocator, field, action.value) catch |err|
                    return try std.fmt.allocPrint(arena, "invalid value '{s}' for {s}.{s}: {s}", .{ action.value, action.component, action.field, @errorName(err) });
                defer parsed.deinit(self.allocator);
                world.setField(entity, comp_id, field.name, parsed.value) catch |err|
                    return try std.fmt.allocPrint(arena, "set_field {s}.{s} failed: {s}", .{ action.component, action.field, @errorName(err) });
                return null;
            },
            .key => |action| {
                if (action.key.len == 0) return "empty key action";
                const code: u32 = if (action.key.len == 1) std.ascii.toUpper(action.key[0]) else blk: {
                    if (std.ascii.eqlIgnoreCase(action.key, "space")) break :blk ' ';
                    if (std.ascii.eqlIgnoreCase(action.key, "enter")) break :blk '\n';
                    break :blk std.ascii.toUpper(action.key[0]);
                };
                self.scripts.keyEvent(code, action.down);
                return null;
            },
            .press => |node_name| {
                const entity = scenarioEntityByName(world, node_name) orelse
                    return try std.fmt.allocPrint(arena, "entity '{s}' was not found for press", .{node_name});
                if (!self.scripts.emitEvent("ui.press", 1, @floatFromInt(entity.toBits()), false, ""))
                    return try std.fmt.allocPrint(arena, "could not emit ui.press for '{s}'", .{node_name});
                return null;
            },
            .release => |node_name| {
                const entity = scenarioEntityByName(world, node_name) orelse
                    return try std.fmt.allocPrint(arena, "entity '{s}' was not found for release", .{node_name});
                if (!self.scripts.emitEvent("ui.release", 1, @floatFromInt(entity.toBits()), false, ""))
                    return try std.fmt.allocPrint(arena, "could not emit ui.release for '{s}'", .{node_name});
                return null;
            },
            .event => |action| {
                const kind_text = action.kind;
                var kind_code: c_int = 0;
                var number: f64 = 0;
                var boolean = false;
                var text: []const u8 = "";
                if (std.ascii.eqlIgnoreCase(kind_text, "number") or std.mem.eql(u8, kind_text, "1")) {
                    kind_code = 1;
                    number = std.fmt.parseFloat(f64, action.value) catch return try std.fmt.allocPrint(arena, "invalid number event value '{s}'", .{action.value});
                } else if (std.ascii.eqlIgnoreCase(kind_text, "boolean") or std.mem.eql(u8, kind_text, "2")) {
                    kind_code = 2;
                    boolean = std.ascii.eqlIgnoreCase(action.value, "true") or std.mem.eql(u8, action.value, "1") or std.ascii.eqlIgnoreCase(action.value, "yes");
                } else if (std.ascii.eqlIgnoreCase(kind_text, "string") or std.ascii.eqlIgnoreCase(kind_text, "text") or std.mem.eql(u8, kind_text, "3")) {
                    kind_code = 3;
                    text = action.value;
                }
                if (!self.scripts.emitEvent(action.name, kind_code, number, boolean, text))
                    return try std.fmt.allocPrint(arena, "could not emit event '{s}'", .{action.name});
                return null;
            },
            .assert_entity => |name| {
                if (scenarioEntityByName(world, name) == null)
                    return try std.fmt.allocPrint(arena, "expected entity '{s}' to exist", .{name});
                return null;
            },
            .assert_no_entity => |name| {
                if (scenarioEntityByName(world, name) != null)
                    return try std.fmt.allocPrint(arena, "expected entity '{s}' to be absent", .{name});
                return null;
            },
            .assert_entity_count => |expected| {
                const actual = world.entityCount();
                if (actual != expected)
                    return try std.fmt.allocPrint(arena, "expected {d} entities, found {d}", .{ expected, actual });
                return null;
            },
            .assert_component => |assertion| {
                const entity = scenarioEntityByName(world, assertion.node) orelse
                    return try std.fmt.allocPrint(arena, "entity '{s}' was not found for assert_component", .{assertion.node});
                const comp_id = world.componentIdByName(assertion.component) orelse
                    return try std.fmt.allocPrint(arena, "component '{s}' is not registered", .{assertion.component});
                const actual = (world.getField(entity, comp_id, assertion.field) catch |err|
                    return try std.fmt.allocPrint(arena, "get_field {s}.{s} failed: {s}", .{ assertion.component, assertion.field, @errorName(err) })) orelse
                    return try std.fmt.allocPrint(arena, "entity '{s}' has no component '{s}'", .{ assertion.node, assertion.component });
                if (findSchemaSpecByName(assertion.component)) |schema_spec| {
                    for (schema_spec.fields) |*field_spec| {
                        if (!std.mem.eql(u8, field_spec.name, assertion.field)) continue;
                        var expected_value = component_schema.parseValue(self.allocator, field_spec, assertion.value) catch |err|
                            return try std.fmt.allocPrint(arena, "invalid assert expected value '{s}' for {s}.{s}: {s}", .{ assertion.value, assertion.component, assertion.field, @errorName(err) });
                        defer expected_value.deinit(self.allocator);
                        if (!component_schema.valueEql(actual, expected_value.value)) {
                            const actual_text = component_schema.formatValue(arena, field_spec, actual) catch formatScenarioComponentValue(arena, actual);
                            return try std.fmt.allocPrint(arena, "expected {s}.{s} = {s}, found {s}", .{ assertion.component, assertion.field, assertion.value, actual_text });
                        }
                        return null;
                    }
                }
                const actual_text = formatScenarioComponentValue(arena, actual);
                if (!std.mem.eql(u8, actual_text, assertion.value))
                    return try std.fmt.allocPrint(arena, "expected {s}.{s} = {s}, found {s}", .{ assertion.component, assertion.field, assertion.value, actual_text });
                return null;
            },
            .assert_position => |assertion| {
                const entity = scenarioEntityByName(world, assertion.node) orelse
                    return try std.fmt.allocPrint(arena, "entity '{s}' was not found for assert_position", .{assertion.node});
                var position: [3]f64 = .{ 0, 0, 0 };
                if (world.get(entity, comp.Transform2D)) |transform| {
                    position[0] = transform.position[0];
                    position[1] = transform.position[1];
                } else if (world.get(entity, comp.Transform3D)) |transform| {
                    position[0] = transform.position[0];
                    position[1] = transform.position[1];
                    position[2] = transform.position[2];
                } else {
                    return try std.fmt.allocPrint(arena, "entity '{s}' has no transform", .{assertion.node});
                }
                const actual = position[assertion.axis];
                if (@abs(actual - assertion.value) > 0.01) {
                    const axis_names = [_][]const u8{ "x", "y", "z" };
                    const axis_name = axis_names[assertion.axis];
                    return try std.fmt.allocPrint(arena, "expected {s} position {s} = {d}, found {d}", .{ assertion.node, axis_name, assertion.value, actual });
                }
                return null;
            },
            .assert_behavior_param => |assertion| {
                const entity = scenarioEntityByName(world, assertion.node) orelse
                    return try std.fmt.allocPrint(arena, "entity '{s}' was not found for assert_param", .{assertion.node});
                const declaration = self.scripts.behaviorDeclaration(assertion.behavior) orelse
                    return try std.fmt.allocPrint(arena, "behavior '{s}' is not declared", .{assertion.behavior});
                const param = declaration.findParam(assertion.param) orelse
                    return try std.fmt.allocPrint(arena, "behavior '{s}' has no parameter '{s}'", .{ assertion.behavior, assertion.param });
                var found_binding = false;
                var actual_value: ecs.Value = behavior_schema.resolveValue(param, null);
                var ordinal: usize = 0;
                while (self.scripts.behaviorBindingAt(entity, ordinal)) |binding| : (ordinal += 1) {
                    if (!std.mem.eql(u8, binding.name, assertion.behavior)) continue;
                    found_binding = true;
                    for (binding.params) |stored| {
                        if (std.mem.eql(u8, stored.name, assertion.param)) {
                            actual_value = stored.value;
                            break;
                        }
                    }
                    break;
                }
                if (!found_binding)
                    return try std.fmt.allocPrint(arena, "behavior '{s}' is not bound on entity '{s}'", .{ assertion.behavior, assertion.node });
                var expected = behavior_schema.parseValue(self.allocator, param, assertion.value) catch |err|
                    return try std.fmt.allocPrint(arena, "invalid assert expected value '{s}' for {s}.{s}: {s}", .{ assertion.value, assertion.behavior, assertion.param, @errorName(err) });
                defer expected.deinit(self.allocator);
                const normalized_actual = behavior_schema.resolveValue(param, actual_value);
                if (!behavior_schema.valueEql(normalized_actual, expected.value)) {
                    const actual_text = behavior_schema.formatValue(arena, param, normalized_actual) catch "?";
                    return try std.fmt.allocPrint(arena, "expected {s}.{s} = {s}, found {s}", .{ assertion.behavior, assertion.param, assertion.value, actual_text });
                }
                return null;
            },
            .assert_log => |expected| {
                var found = false;
                for (0..self.scripts.logCount()) |index| {
                    const entry = self.scripts.logAt(index) orelse continue;
                    if (std.mem.indexOf(u8, entry.message, expected) != null) {
                        found = true;
                        break;
                    }
                }
                if (!found)
                    return try std.fmt.allocPrint(arena, "expected a log containing '{s}'", .{expected});
                return null;
            },
            .assert_log_count => |expected| {
                const actual = self.scripts.logCount();
                if (actual != expected)
                    return try std.fmt.allocPrint(arena, "expected {d} log(s), found {d}", .{ expected, actual });
                return null;
            },
            .assert_event => |name| {
                var found = false;
                for (0..self.scripts.eventLogCount()) |index| {
                    const entry = self.scripts.eventLogAt(index) orelse continue;
                    if (std.mem.eql(u8, entry.name, name)) {
                        found = true;
                        break;
                    }
                }
                if (!found)
                    return try std.fmt.allocPrint(arena, "expected event '{s}'", .{name});
                return null;
            },
            .assert_event_count => |expected| {
                const actual = self.scripts.eventLogCount();
                if (actual != expected)
                    return try std.fmt.allocPrint(arena, "expected {d} event(s), found {d}", .{ expected, actual });
                return null;
            },
        }
    }

    const ScenarioOutcome = struct {
        passed: bool,
        message: []const u8,
        owned: bool = true,
    };

    fn runScenarioAsset(self: *Runtime, scenario: *const scenario_mod.ScenarioAsset) !ScenarioOutcome {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        if (scenario.status != .ok or scenario.scenario == null) {
            const reason = if (scenario.diagnostic.len > 0) scenario.diagnostic else "scenario is missing or invalid";
            return .{ .passed = false, .message = try std.fmt.allocPrint(self.allocator, "{s}", .{reason}) };
        }
        const parsed = scenario.scenario.?;
        const scene_entry = self.project.findSceneConst(parsed.scene) orelse
            return .{ .passed = false, .message = try std.fmt.allocPrint(self.allocator, "scene '{s}' is not in the project", .{parsed.scene}) };
        if (self.state.playing) self.stopPlay();
        self.scripts.beginPlay();
        self.scripts.setRecordEvents(true);
        self.scripts.setDataStore(&self.project.data);
        defer {
            self.play.stop();
            self.scripts.stop();
            self.scripts.setRecordEvents(false);
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
        self.play.stop();
        self.play.start(&scene_entry.document, self.definitions, self.project.prefabs.items, self.scripts.binder()) catch |err|
            return .{ .passed = false, .message = try std.fmt.allocPrint(self.allocator, "play start failed: {s}", .{@errorName(err)}) };
        if (self.play.world()) |world| {
            self.scripts.bindWorld(world) catch |err|
                return .{ .passed = false, .message = try std.fmt.allocPrint(self.allocator, "script setup failed: {s}", .{@errorName(err)}) };
        }
        self.applyAuthoredTilemapsToSession(&self.play);
        self.applyAuthoredLevelsToSession(&self.play);
        self.setupFirstPersonPlayer();
        var step_number: usize = 0;
        for (parsed.steps) |step| {
            step_number += 1;
            const failure = try self.executeScenarioStep(step, arena);
            if (failure) |message| {
                return .{ .passed = false, .message = try std.fmt.allocPrint(self.allocator, "step {d}: {s}", .{ step_number, message }) };
            }
        }
        return .{ .passed = true, .message = try self.allocator.dupe(u8, "") };
    }

    fn scenarioReportAppend(self: *Runtime, output: *std.ArrayList(u8), outcome: ScenarioOutcome, name: []const u8) void {
        defer if (outcome.owned) self.allocator.free(outcome.message);
        if (outcome.passed) {
            output.print(self.allocator, "[PASS] {s}\n", .{name}) catch {};
        } else {
            output.print(self.allocator, "[FAIL] {s}: {s}\n", .{ name, outcome.message }) catch {};
        }
    }

    fn setScenarioReport(self: *Runtime, output: *std.ArrayList(u8), passed: usize, failed: usize) void {
        if (self.scenario_report.len != 0) self.allocator.free(self.scenario_report);
        if (output.toOwnedSlice(self.allocator)) |slice| {
            self.scenario_report = slice;
        } else |_| {
            output.deinit(self.allocator);
            self.scenario_report = &.{};
        }
        self.scenario_ran = true;
        self.scenario_passed = passed;
        self.scenario_failed = failed;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        if (failed == 0) {
            self.setStatusFmt("Project scenarios: {d} passed, 0 failed", .{passed});
        } else {
            self.setStatusFmt("Project scenarios: {d} passed, {d} failed", .{ passed, failed });
        }
    }

    fn runScenario(self: *Runtime, index: u32) void {
        if (index >= self.project.scenarios.items.len) return;
        const asset = &self.project.scenarios.items[@intCast(index)];
        self.scenario_selected = @intCast(index);
        var output: std.ArrayList(u8) = .empty;
        const outcome = self.runScenarioAsset(asset) catch |err| ScenarioOutcome{
            .passed = false,
            .message = @errorName(err),
            .owned = false,
        };
        const passed: usize = if (outcome.passed) 1 else 0;
        const failed: usize = if (outcome.passed) 0 else 1;
        self.scenarioReportAppend(&output, outcome, asset.name);
        self.setScenarioReport(&output, passed, failed);
    }

    fn runAllScenarios(self: *Runtime) void {
        var output: std.ArrayList(u8) = .empty;
        var passed: usize = 0;
        var failed: usize = 0;
        for (self.project.scenarios.items) |*asset| {
            const outcome = self.runScenarioAsset(asset) catch |err| ScenarioOutcome{
                .passed = false,
                .message = @errorName(err),
                .owned = false,
            };
            if (outcome.passed) passed += 1 else failed += 1;
            self.scenarioReportAppend(&output, outcome, asset.name);
        }
        if (self.project.scenarios.items.len == 0) {
            output.appendSlice(self.allocator, "No project scenarios defined.\n") catch {};
            self.setStatus("No project scenarios defined");
        }
        self.setScenarioReport(&output, passed, failed);
    }

    pub fn init(
        self: *Runtime,
        width: i32,
        height: i32,
        dp_ratio: f32,
        io: ?std.Io,
        project_dir: ?[]const u8,
        manifest_bytes: []const u8,
        scenes: []const SceneFile,
        script_files: []const ScriptFile,
        texture_files: []const TextureFile,
        model_files: []const ModelFile,
        mesh_files: []const MeshFile,
        tile_files: []const TileFile,
        level_files: []const LevelFile,
        prefab_files: []const PrefabFile,
        data_files: []const DataFile,
        pack_data: []const u8,
        font_data: []const u8,
    ) !void {
        try self.initImpl(width, height, dp_ratio, io, project_dir, manifest_bytes, scenes, script_files, texture_files, model_files, mesh_files, tile_files, level_files, prefab_files, data_files, pack_data, font_data, true);
    }

    pub fn initHeadless(
        self: *Runtime,
        width: i32,
        height: i32,
        dp_ratio: f32,
        io: ?std.Io,
        project_dir: ?[]const u8,
        manifest_bytes: []const u8,
        scenes: []const SceneFile,
        script_files: []const ScriptFile,
        texture_files: []const TextureFile,
        model_files: []const ModelFile,
        mesh_files: []const MeshFile,
        tile_files: []const TileFile,
        level_files: []const LevelFile,
        prefab_files: []const PrefabFile,
        data_files: []const DataFile,
        pack_data: []const u8,
        font_data: []const u8,
    ) !void {
        try self.initImpl(width, height, dp_ratio, io, project_dir, manifest_bytes, scenes, script_files, texture_files, model_files, mesh_files, tile_files, level_files, prefab_files, data_files, pack_data, font_data, false);
    }

    fn initImpl(
        self: *Runtime,
        width: i32,
        height: i32,
        dp_ratio: f32,
        io: ?std.Io,
        project_dir: ?[]const u8,
        manifest_bytes: []const u8,
        scenes: []const SceneFile,
        script_files: []const ScriptFile,
        texture_files: []const TextureFile,
        model_files: []const ModelFile,
        mesh_files: []const MeshFile,
        tile_files: []const TileFile,
        level_files: []const LevelFile,
        prefab_files: []const PrefabFile,
        data_files: []const DataFile,
        pack_data: []const u8,
        font_data: []const u8,
        gpu: bool,
    ) !void {
        const allocator = std.heap.page_allocator;
        self.* = .{
            .allocator = allocator,
            .io = io,
            .project = undefined,
            .state = undefined,
            .preview = project.session.PlaySession.init(allocator),
            .play = project.session.PlaySession.init(allocator),
            .scripts = script_runtime_mod.ScriptRuntime.init(allocator),
            .definitions = &.{},
            .model_definitions = .empty,
            .textures = .empty,
            .meshes = .empty,
            .assets = scene_renderer.RenderAssets.init(allocator),
            .width = @max(width, 1),
            .height = @max(height, 1),
            .dp_ratio = clampDpRatio(dp_ratio),
            .gpu = gpu,
        };
        self.scripts.setRoomHost(.{ .userdata = self, .enter_room = cbEditorEnterRoom });
        self.scripts.setStorageHost(.{
            .userdata = self,
            .write = cbEditorStorageWrite,
            .read = cbEditorStorageRead,
            .clear = cbEditorStorageClear,
        });
        self.scripts.setSoundHost(.{
            .userdata = self,
            .play = cbEditorAudioPlay,
            .stop = cbEditorAudioStop,
            .volume = cbEditorAudioVolume,
        });
        self.node_clipboard = editor.history.Clipboard.init(allocator);
        self.recoveries = .empty;
        self.asset_catalog = .empty;
        self.asset_catalog_dirty = true;
        self.validation_report = null;
        self.ui_fonts = try loomis.ui.text.FontProvider.init(allocator, font_data);
        self.ui_font_bytes = font_data;
        self.ui_textures = loomis.ui.texture.TextureProvider.init(allocator);
        self.ui_previews = loomis.ui.texture.PreviewCache.init(allocator, &self.ui_textures) catch null;
        self.ui_input = loomis.ui.input.InputState.init(allocator);
        self.spatial_ui = loomis.ui.spatial.Manager.init(allocator);
        self.ui_input.fonts = &self.ui_fonts;
        self.ui_input.clipboard_context = self;
        self.ui_input.clipboard_write = runtimeClipboardWrite;
        self.ui_input.clipboard_read = runtimeClipboardRead;
        self.editor_shell = try editor_ui_mod.Shell.init(allocator);
        if (self.editor_shell) |*shell| {
            shell.input.fonts = &self.ui_fonts;
            shell.input.clipboard_context = self;
            shell.input.clipboard_write = runtimeClipboardWrite;
            shell.input.clipboard_read = runtimeClipboardRead;
        }

        if (gpu) {
            try self.renderer.init();
            self.scene_renderer = scene_renderer.SceneRenderer.init(allocator, &self.renderer, &self.assets);
        }
        try self.loadProjectData(
            project_dir,
            manifest_bytes,
            scenes,
            script_files,
            texture_files,
            model_files,
            mesh_files,
            tile_files,
            level_files,
            prefab_files,
            data_files,
            pack_data,
        );

        self.initialized = true;
        self.setStatus("Editor ready");
        self.syncUi();
        self.redraw_requested = true;
    }

    pub fn openProject(
        self: *Runtime,
        project_dir: ?[]const u8,
        manifest_bytes: []const u8,
        scenes: []const SceneFile,
        script_files: []const ScriptFile,
        texture_files: []const TextureFile,
        model_files: []const ModelFile,
        mesh_files: []const MeshFile,
        tile_files: []const TileFile,
        level_files: []const LevelFile,
        prefab_files: []const PrefabFile,
        data_files: []const DataFile,
        pack_data: []const u8,
    ) !void {
        if (!self.initialized) return error.EditorNotInitialized;
        self.clearProjectData();
        try self.loadProjectData(
            project_dir,
            manifest_bytes,
            scenes,
            script_files,
            texture_files,
            model_files,
            mesh_files,
            tile_files,
            level_files,
            prefab_files,
            data_files,
            pack_data,
        );
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus("Opened project from folder");
        self.syncUi();
    }

    /// Open a project folder from disk on a native host. Refuses to discard unsaved edits and
    /// reads and validates the new folder before clearing the current project.
    pub fn openProjectDirectory(self: *Runtime, project_dir: []const u8) bool {
        return self.openProjectDirectoryInternal(project_dir, &.{});
    }

    /// Open a project folder while supplying optional cooked pack bytes. Pack records take
    /// precedence over source files for textures, meshes, and scripts; scenes/models/data remain
    /// authored sources.
    pub fn openProjectDirectoryWithPack(self: *Runtime, project_dir: []const u8, pack_data: []const u8) bool {
        return self.openProjectDirectoryInternal(project_dir, pack_data);
    }

    fn openProjectDirectoryInternal(self: *Runtime, project_dir: []const u8, pack_data: []const u8) bool {
        if (!self.initialized) return false;
        var unsaved = self.state.isDirty() or self.project.dirtyPrefabCount() > 0 or self.project.dirtyDataCount() > 0 or self.project.dirtyLevelAssetCount() > 0 or self.prefab_edit != null;
        for (self.project.scenes.items) |entry| {
            if (entry.dirty) {
                unsaved = true;
                break;
            }
        }
        if (unsaved) {
            self.setStatus("Save changes before opening another project");
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return false;
        }
        if (self.state.playing) self.stopPlay();
        const io = self.io orelse self.process_io orelse {
            self.setStatus("Opening a project folder needs disk I/O");
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return false;
        };
        var files = readProjectFiles(self.allocator, io, project_dir) catch |err| {
            self.setStatusFmt("Open project failed: {s}", .{@errorName(err)});
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return false;
        };
        defer files.deinit();
        const dir_copy = self.allocator.dupe(u8, project_dir) catch {
            self.setStatus("Open project failed: OutOfMemory");
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return false;
        };
        defer self.allocator.free(dir_copy);
        self.openProject(
            dir_copy,
            files.manifest_bytes,
            files.scenes,
            files.scripts,
            files.textures,
            files.models,
            files.meshes,
            files.tiles,
            files.levels,
            files.prefabs,
            files.data_files,
            pack_data,
        ) catch |err| {
            self.setStatusFmt("Open project failed: {s}", .{@errorName(err)});
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return false;
        };
        self.setStatus("Opened project from folder");
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return true;
    }

    /// Native host hook: consume a request from the File panel to show the folder dialog.
    pub fn takeFolderPickRequest(self: *Runtime) bool {
        const requested = self.folder_pick_requested;
        self.folder_pick_requested = false;
        return requested;
    }

    pub fn deinit(self: *Runtime) void {
        if (self.initialized) {
            self.closePixelEditor();
            self.clearProjectData();
            self.recoveries.deinit(self.allocator);
            self.asset_catalog.deinit(self.allocator);
            self.prefab_tree_targets.deinit(self.allocator);
            self.prefab_override_targets.deinit(self.allocator);
            self.data_picker_targets.deinit(self.allocator);
            if (self.validation_report) |*report| report.deinit();
            self.validation_report = null;
            if (self.node_clipboard) |*clipboard| clipboard.deinit();
            self.node_clipboard = null;
            self.scripts.deinit();
            self.behavior_entries.deinit(self.allocator);
            self.play_edits.deinit(self.allocator);
            self.play.deinit();
            self.preview.deinit();
            self.overlay_vertices.deinit(self.allocator);
            if (self.renderer.initialized) self.spatial_ui.deinit(&self.renderer);
            if (self.gpu) self.scene_renderer.deinit();
            self.assets.deinit();
            if (self.ui_previews) |*previews| previews.deinit();
            self.ui_previews = null;
            if (self.editor_shell) |*shell| shell.deinit();
            self.editor_shell = null;
            self.ui_input.deinit();
            self.ui_textures.deinit();
            self.ui_fonts.deinit();
            self.initialized = false;
        }
        if (self.external_editor) |command| {
            self.allocator.free(command);
            self.external_editor = null;
        }
    }

    pub fn setProcessIo(self: *Runtime, io: std.Io) void {
        self.process_io = io;
    }

    /// Set the disk I/O used by Save. Headless hosts leave this null to keep saves
    /// in memory unless they explicitly opt into writing a temporary project folder.
    pub fn setDiskIo(self: *Runtime, io: ?std.Io) void {
        self.io = io;
    }

    pub fn setExternalEditor(self: *Runtime, command: ?[]const u8) void {
        if (self.external_editor) |old| {
            self.allocator.free(old);
            self.external_editor = null;
        }
        if (command) |raw| {
            const trimmed = std.mem.trim(u8, raw, " \t\r\n");
            if (trimmed.len > 0) self.external_editor = self.allocator.dupe(u8, trimmed) catch null;
        }
    }

    pub fn resize(self: *Runtime, width: i32, height: i32) void {
        self.width = @max(width, 1);
        self.height = @max(height, 1);
        if (!self.initialized) return;
        if (self.pixel_editor) |*session| session.needs_fit = true;
        const old_layout = self.state.layout;
        self.updateStateViewport();
        if (self.state.layout != old_layout) self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    pub fn setDpRatio(self: *Runtime, ratio: f32) void {
        const clamped = clampDpRatio(ratio);
        self.dp_ratio = clamped;
        if (!self.initialized) return;
        if (self.pixel_editor) |*session| session.needs_fit = true;
        const old_layout = self.state.layout;
        self.updateStateViewport();
        if (self.state.layout != old_layout) self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    pub fn setSafeAreaInsets(self: *Runtime, left: i32, top: i32, right: i32, bottom: i32) void {
        const max_horizontal = @max(self.width - 1, 0);
        const max_vertical = @max(self.height - 1, 0);
        const clamped_left = std.math.clamp(left, 0, max_horizontal);
        const clamped_right = std.math.clamp(right, 0, @max(max_horizontal - clamped_left, 0));
        const clamped_top = std.math.clamp(top, 0, max_vertical);
        const clamped_bottom = std.math.clamp(bottom, 0, @max(max_vertical - clamped_top, 0));
        const next: [4]i32 = .{ clamped_left, clamped_top, clamped_right, clamped_bottom };
        if (std.mem.eql(i32, &self.safe_area_insets, &next)) return;
        self.safe_area_insets = next;
        if (!self.initialized) return;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    pub fn debugSafeAreaInsets(self: *const Runtime) [4]i32 {
        return self.safe_area_insets;
    }

    /// Platform hook for fullscreen orientation changes (used by the Android host to enter
    /// landscape while fullscreen and restore free rotation afterwards).
    pub fn setFullscreenHook(self: *Runtime, context: ?*anyopaque, callback: ?*const fn (?*anyopaque, bool) void) void {
        self.fullscreen_hook_context = context;
        self.fullscreen_hook = callback;
    }

    pub fn setCoarsePointer(self: *Runtime, coarse: bool) void {
        if (!self.initialized) return;
        self.state.setCoarsePointer(coarse);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn markInput(self: *Runtime) void {
        self.redraw_requested = true;
    }

    fn syncPanelLayoutToUi(self: *Runtime) void {
        if (!self.initialized) return;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn zigShellActive(self: *const Runtime) bool {
        return self.editor_shell != null and !self.player_mode;
    }

    fn codeEditorIsOpen(self: *const Runtime) bool {
        if (self.code_editor) |state| return state.open;
        return false;
    }

    fn pixelEditorColorTextInputActive(self: *const Runtime) bool {
        const session = if (self.pixel_editor) |active| active else return false;
        if (!session.color_picker_open) return false;
        if (self.editor_shell) |*shell| return shell.input.edit != null;
        return false;
    }

    fn logicalSafeArea(self: *const Runtime) [4]f32 {
        const safe_scale = @max(self.dp_ratio, 0.001);
        return .{
            @max(@as(f32, @floatFromInt(self.safe_area_insets[0])) / safe_scale, 0),
            @max(@as(f32, @floatFromInt(self.safe_area_insets[1])) / safe_scale, 0),
            @max(@as(f32, @floatFromInt(self.safe_area_insets[2])) / safe_scale, 0),
            @max(@as(f32, @floatFromInt(self.safe_area_insets[3])) / safe_scale, 0),
        };
    }

    fn pixelEditorPaletteIndexFor(session: *const PixelEditorSession, color: pixel_document.Rgba) ?usize {
        for (session.palette, 0..) |entry, index| {
            if (std.mem.eql(u8, &entry, &color)) return index;
        }
        return null;
    }

    fn buildPixelEditorView(session: *const PixelEditorSession) editor_ui_mod.PixelEditorView {
        const zoom_percent_f = @round(session.zoom * 100.0);
        const zoom_percent: u32 = if (std.math.isFinite(zoom_percent_f) and zoom_percent_f > 0 and zoom_percent_f < 1.0e9)
            @intFromFloat(zoom_percent_f)
        else
            100;
        return .{
            .open = true,
            .asset_name = session.asset_name,
            .source_name = session.source_path,
            .width = session.document.width,
            .height = session.document.height,
            .tool = @backingInt(session.tool),
            .color = session.color,
            .dirty = session.document.isDirty(),
            .can_undo = session.document.canUndo(),
            .can_redo = session.document.canRedo(),
            .zoom_percent = zoom_percent,
            .tile_grid = session.grid != null,
            .grid_visible = session.show_grid,
            .status = session.status(),
            .confirm_close = session.confirm_close,
            .palette = session.palette,
            .palette_index = if (session.palette_index) |index| @intCast(index) else -1,
            .color_picker_open = session.color_picker_open,
            .color_draft = session.color_picker_draft,
        };
    }

    fn writeClipboard(self: *Runtime, text: []const u8) void {
        const length = @min(text.len, self.clipboard.len);
        @memset(&self.clipboard, 0);
        @memcpy(self.clipboard[0..length], text[0..length]);
        self.clipboard_len = length;
        if (self.clipboard_write_hook) |hook| {
            hook(self.clipboard_context, text);
            return;
        }
        if (comptime builtin.target.os.tag == .freestanding) {
            var empty: [1]u8 = .{0};
            const pointer: [*]const u8 = if (length > 0) self.clipboard[0..length].ptr else &empty;
            loomis_host_clipboard_set(pointer, length);
        }
    }

    fn readClipboard(self: *Runtime, out: []u8) usize {
        if (out.len == 0) return 0;
        if (self.clipboard_read_hook) |hook| {
            const read = hook(self.clipboard_context, out);
            if (read > 0) return @min(read, out.len);
        } else if (comptime builtin.target.os.tag == .freestanding) {
            const read = loomis_host_clipboard_get(out.ptr, out.len);
            if (read > 0) return @min(read, out.len);
        }
        const length = @min(self.clipboard_len, out.len);
        if (length > 0) @memcpy(out[0..length], self.clipboard[0..length]);
        return length;
    }

    pub fn setClipboardHooks(
        self: *Runtime,
        context: ?*anyopaque,
        write_hook: ?*const fn (?*anyopaque, []const u8) void,
        read_hook: ?*const fn (?*anyopaque, []u8) usize,
    ) void {
        self.clipboard_context = context;
        self.clipboard_write_hook = write_hook;
        self.clipboard_read_hook = read_hook;
    }

    /// Platform hook invoked after the runtime writes a project-relative file to disk on a
    /// native host. Android mirrors saves back to the folder selected through the SAF picker.
    pub fn setFileWriteHook(
        self: *Runtime,
        context: ?*anyopaque,
        write_hook: ?*const fn (?*anyopaque, []const u8) void,
    ) void {
        self.file_write_context = context;
        self.file_write_hook = write_hook;
    }

    fn notifyFileWritten(self: *Runtime, relative_path: []const u8) void {
        if (self.file_write_hook) |hook| hook(self.file_write_context, relative_path);
    }

    const LegacyFieldDef = struct {
        id: []const u8,
        field_name: []const u8,
        label: []const u8,
    };

    const terrain_legacy_fields = [_]LegacyFieldDef{
        .{ .id = "inp-terrain-amplitude", .field_name = "amplitude", .label = "Amplitude" },
        .{ .id = "inp-terrain-frequency", .field_name = "frequency", .label = "Frequency" },
        .{ .id = "inp-terrain-base", .field_name = "base_height", .label = "Base H" },
        .{ .id = "inp-terrain-seed", .field_name = "seed", .label = "Seed" },
        .{ .id = "inp-terrain-radius", .field_name = "view_radius", .label = "Radius" },
        .{ .id = "inp-terrain-chunk", .field_name = "chunk_size", .label = "Chunk" },
        .{ .id = "inp-terrain-edit-x", .field_name = "edit_x", .label = "Edit X" },
        .{ .id = "inp-terrain-edit-z", .field_name = "edit_z", .label = "Edit Z" },
        .{ .id = "inp-terrain-edit-delta", .field_name = "edit_delta", .label = "Edit Delta" },
    };

    const sdf_legacy_fields = [_]LegacyFieldDef{
        .{ .id = "inp-sdf-base-shape", .field_name = "base_shape", .label = "Base Shape" },
        .{ .id = "inp-sdf-base-size", .field_name = "base_size", .label = "Base Size" },
        .{ .id = "inp-sdf-base-x", .field_name = "base_x", .label = "Base X" },
        .{ .id = "inp-sdf-base-y", .field_name = "base_y", .label = "Base Y" },
        .{ .id = "inp-sdf-base-z", .field_name = "base_z", .label = "Base Z" },
        .{ .id = "inp-sdf-operand-shape", .field_name = "operand_shape", .label = "Op Shape" },
        .{ .id = "inp-sdf-operand-op", .field_name = "operand_op", .label = "Op" },
        .{ .id = "inp-sdf-operand-size", .field_name = "operand_size", .label = "Op Size" },
        .{ .id = "inp-sdf-operand-x", .field_name = "operand_x", .label = "Op X" },
        .{ .id = "inp-sdf-operand-y", .field_name = "operand_y", .label = "Op Y" },
        .{ .id = "inp-sdf-operand-z", .field_name = "operand_z", .label = "Op Z" },
        .{ .id = "inp-sdf-cell-size", .field_name = "cell_size", .label = "Cell Size" },
        .{ .id = "inp-sdf-radius", .field_name = "view_radius", .label = "View Radius" },
        .{ .id = "inp-sdf-chunk-cells", .field_name = "chunk_cells", .label = "Chunk Cells" },
        .{ .id = "inp-sdf-sharp", .field_name = "sharp_edges", .label = "Sharp Edges" },
        .{ .id = "inp-sdf-base-secondary", .field_name = "base_secondary", .label = "Base Secondary" },
        .{ .id = "inp-sdf-operand-secondary", .field_name = "operand_secondary", .label = "Op Secondary" },
        .{ .id = "inp-sdf-edit-active", .field_name = "edit_active", .label = "Edit Active" },
        .{ .id = "inp-sdf-edit-op", .field_name = "edit_op", .label = "Edit Op" },
        .{ .id = "inp-sdf-edit-shape", .field_name = "edit_shape", .label = "Edit Shape" },
        .{ .id = "inp-sdf-edit-size", .field_name = "edit_size", .label = "Edit Size" },
        .{ .id = "inp-sdf-edit-secondary", .field_name = "edit_secondary", .label = "Edit Secondary" },
        .{ .id = "inp-sdf-edit-x", .field_name = "edit_x", .label = "Edit X" },
        .{ .id = "inp-sdf-edit-y", .field_name = "edit_y", .label = "Edit Y" },
        .{ .id = "inp-sdf-edit-z", .field_name = "edit_z", .label = "Edit Z" },
    };

    const voxel_legacy_fields = [_]LegacyFieldDef{
        .{ .id = "inp-voxel-shape", .field_name = "shape", .label = "Shape" },
        .{ .id = "inp-voxel-size", .field_name = "size", .label = "Size" },
        .{ .id = "inp-voxel-x", .field_name = "center_x", .label = "Center X" },
        .{ .id = "inp-voxel-y", .field_name = "center_y", .label = "Center Y" },
        .{ .id = "inp-voxel-z", .field_name = "center_z", .label = "Center Z" },
        .{ .id = "inp-voxel-voxel-size", .field_name = "voxel_size", .label = "Voxel Size" },
        .{ .id = "inp-voxel-chunk-voxels", .field_name = "chunk_voxels", .label = "Chunk Voxels" },
        .{ .id = "inp-voxel-radius", .field_name = "view_radius", .label = "View Radius" },
        .{ .id = "inp-voxel-greedy", .field_name = "greedy", .label = "Greedy" },
        .{ .id = "inp-voxel-edit-active", .field_name = "edit_active", .label = "Edit Active" },
        .{ .id = "inp-voxel-edit-x", .field_name = "edit_x", .label = "Edit X" },
        .{ .id = "inp-voxel-edit-y", .field_name = "edit_y", .label = "Edit Y" },
        .{ .id = "inp-voxel-edit-z", .field_name = "edit_z", .label = "Edit Z" },
        .{ .id = "inp-voxel-edit-solid", .field_name = "edit_solid", .label = "Edit Solid" },
        .{ .id = "inp-voxel-edit-material", .field_name = "edit_material", .label = "Edit Material" },
    };

    const tilemap_legacy_fields = [_]LegacyFieldDef{
        .{ .id = "inp-tilemap-dual-grid", .field_name = "dual_grid", .label = "Dual Grid" },
        .{ .id = "inp-tilemap-tile-size", .field_name = "tile_size", .label = "Tile Size" },
        .{ .id = "inp-tilemap-atlas-cols", .field_name = "atlas_columns", .label = "Atlas Cols" },
        .{ .id = "inp-tilemap-atlas-rows", .field_name = "atlas_rows", .label = "Atlas Rows" },
    };

    fn findSchemaField(component_name: []const u8, field_name: []const u8) ?*const component_schema.FieldSpec {
        for (&component_schema.components) |*spec| {
            if (!std.mem.eql(u8, spec.name, component_name)) continue;
            for (spec.fields) |*field| {
                if (std.mem.eql(u8, field.name, field_name)) return field;
            }
            return null;
        }
        return null;
    }

    fn buildLegacyView(
        self: *Runtime,
        arena: Allocator,
        node: *const scene_document.SceneNode,
        component_name: []const u8,
        defs: []const LegacyFieldDef,
    ) !editor_ui_mod.LegacyComponentView {
        const provided = component_schema.providedByKind(node.kind, component_name);
        const authored = self.state.document.findNodeComponentConst(node.id, component_name);
        if (!provided and authored == null) return .{};
        const rows = try arena.alloc(editor_ui_mod.LegacyFieldRow, defs.len);
        for (defs, 0..) |def, index| {
            const field_spec = findSchemaField(component_name, def.field_name);
            var value: ecs.Value = if (field_spec) |fs| component_schema.defaultValue(fs) else .{ .u64 = 0 };
            if (authored) |component| {
                for (component.fields) |field| {
                    if (std.mem.eql(u8, field.name, def.field_name)) {
                        value = field.value;
                        break;
                    }
                }
            }
            const formatted = if (field_spec) |fs|
                component_schema.formatValue(arena, fs, value) catch ""
            else
                formatBehaviorValue(arena, value) catch "";
            rows[index] = .{
                .id = def.id,
                .label = def.label,
                .value = formatted,
                .field = @intCast(index),
            };
        }
        return .{ .visible = true, .fields = rows };
    }

    fn formatBehaviorValue(arena: Allocator, value: ecs.Value) ![]const u8 {
        return switch (value) {
            .f32 => |number| std.fmt.allocPrint(arena, "{d}", .{number}),
            .f64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}),
            .i64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}),
            .u64 => |number| std.fmt.allocPrint(arena, "{d}", .{number}),
            .boolean => |flag| arena.dupe(u8, if (flag) "true" else "false"),
            .bytes => |bytes| arena.dupe(u8, bytes),
        };
    }

    fn buildModelView(self: *Runtime, arena: Allocator, node: *const scene_document.SceneNode) !editor_ui_mod.ModelView {
        if (node.kind != .model_instance) return .{};
        const instance_id = node.model_instance orelse return .{};
        const context = self.selectedModelContext() orelse return .{};
        var instance_values: ?[]const model.ParamValue = null;
        for (self.state.document.models.instances.items) |instance| {
            if (instance.id.eql(instance_id)) {
                instance_values = instance.values;
                break;
            }
        }
        var info_buffer: [256]u8 = undefined;
        var info: []const u8 = "Model document instance";
        if (model.expand(arena, &self.state.document.models, self.definitions)) |resolved| {
            if (resolved.find(instance_id, "")) |root| {
                info = std.fmt.bufPrint(&info_buffer, "Resolved scale {d:.2} x {d:.2} x {d:.2} - {d} node(s) - {d} component(s)", .{
                    root.local.scale[0],
                    root.local.scale[1],
                    root.local.scale[2],
                    resolved.activeCount(),
                    root.components.len,
                }) catch info;
            }
        } else |_| {}
        var override_buffer: [192]u8 = undefined;
        var override_text: []const u8 = "Overrides: none (generated values)";
        if (self.state.document.models.getOverride(instance_id, "")) |existing| {
            override_text = std.fmt.bufPrint(&override_buffer, "Overrides active: {s}removed={s} fields={d}", .{
                if (existing.local != null or existing.material != null or existing.visible != null) "transform/material/visibility, " else "",
                if (existing.removed) "yes" else "no",
                existing.fields.len,
            }) catch override_text;
        }
        const params = try arena.alloc(editor_ui_mod.ModelParamRow, context.definition.specs.len);
        for (context.definition.specs, 0..) |spec, spec_index| {
            const value = if (instance_values) |values|
                if (spec_index < values.len) values[spec_index] else spec.default
            else
                spec.default;
            var value_buffer: [64]u8 = undefined;
            const value_text = switch (value) {
                .float => |number| std.fmt.bufPrint(&value_buffer, "{d:.3}", .{number}) catch "0",
                .int => |number| std.fmt.bufPrint(&value_buffer, "{d}", .{number}) catch "0",
                .boolean => |flag| if (flag) "true" else "false",
            };
            const input_id = if (std.mem.eql(u8, spec.name, "width"))
                "inp-mw"
            else if (std.mem.eql(u8, spec.name, "height"))
                "inp-mh"
            else if (std.mem.eql(u8, spec.name, "depth"))
                "inp-md"
            else
                try std.fmt.allocPrint(arena, "inp-mp-{d}", .{spec_index});
            params[spec_index] = .{
                .index = @intCast(spec_index),
                .name = spec.name,
                .input_id = input_id,
                .value = try arena.dupe(u8, value_text),
            };
        }
        return .{
            .has_model = true,
            .name = context.definition.name,
            .info = try arena.dupe(u8, info),
            .overrides = try arena.dupe(u8, override_text),
            .params = params,
        };
    }

    fn formatPlayEditValue(arena: Allocator, edit: *const PlayEdit) []const u8 {
        if (edit.kind == .component_field) {
            for (&component_schema.components) |*spec| {
                if (!std.mem.eql(u8, spec.name, edit.component_name)) continue;
                for (spec.fields) |*field_spec| {
                    if (!std.mem.eql(u8, field_spec.name, edit.field_name)) continue;
                    return component_schema.formatValue(arena, field_spec, edit.value) catch "";
                }
            }
        }
        return formatBehaviorValue(arena, edit.value) catch "";
    }

    fn buildPlayInspectorView(self: *Runtime, arena: Allocator, inspector_view: *editor_ui_mod.InspectorView) !void {
        inspector_view.is_play = true;
        const world = self.play.world() orelse return;
        const entity = self.playSelectionAlive() orelse return;
        inspector_view.has_selection = true;
        inspector_view.name = self.playEntityLabel(world, entity);
        const authored_id = self.playEntityAuthoredId(world, entity);
        if (authored_id) |id| {
            if (self.state.document.findNodeConst(id)) |authored_node| {
                inspector_view.visible = authored_node.visible;
                inspector_view.locked = authored_node.locked;
            }
        }
        inspector_view.runtime_only = authored_id == null;
        inspector_view.runtime_detail = try std.fmt.allocPrint(arena, "Runtime entity {d}{s}", .{
            entity.toBits(),
            if (inspector_view.runtime_only) " - generated or spawned during play" else " - linked to authored node",
        });

        var hierarchy_parts: std.ArrayList([]const u8) = .empty;
        var current: ?ecs.Entity = entity;
        var guard: usize = 0;
        while (current) |ancestor| : (guard += 1) {
            if (guard >= 64) break;
            try hierarchy_parts.append(arena, self.playEntityLabel(world, ancestor));
            current = world.parentOf(ancestor);
        }
        var hierarchy_text: std.ArrayList(u8) = .empty;
        var hierarchy_index = hierarchy_parts.items.len;
        while (hierarchy_index > 0) {
            hierarchy_index -= 1;
            if (hierarchy_text.items.len != 0) try hierarchy_text.appendSlice(arena, " > ");
            try hierarchy_text.appendSlice(arena, hierarchy_parts.items[hierarchy_index]);
        }
        inspector_view.hierarchy = hierarchy_text.items;

        if (self.scripts.scriptForEntity(entity)) |script_index| {
            if (self.scripts.definitionAt(script_index)) |definition| {
                inspector_view.script_name = definition.name;
                inspector_view.script_path = definition.path;
                inspector_view.script_diagnostic = definition.diagnostic;
            }
        }

        var component_list: std.ArrayList(editor_ui_mod.ComponentRow) = .empty;
        for (&component_schema.components, 0..) |*spec, schema_index| {
            const comp_id = world.componentIdByName(spec.name) orelse continue;
            if (!world.hasId(entity, comp_id)) continue;
            const field_rows = try arena.alloc(editor_ui_mod.ComponentFieldRow, spec.fields.len);
            for (spec.fields, 0..) |*field_spec, field_index| {
                const value = (world.getField(entity, comp_id, field_spec.name) catch null) orelse component_schema.defaultValue(field_spec);
                const formatted = component_schema.formatValue(arena, field_spec, value) catch "";
                field_rows[field_index] = .{
                    .schema_index = @intCast(schema_index),
                    .field_index = @intCast(field_index),
                    .label = field_spec.label,
                    .value = formatted,
                    .can_reset = true,
                };
            }
            try component_list.append(arena, .{
                .schema_index = @intCast(schema_index),
                .label = spec.label,
                .name = spec.name,
                .removable = false,
                .fields = field_rows,
            });
        }

        var behavior_ordinal: usize = 0;
        while (self.scripts.behaviorBindingAt(entity, behavior_ordinal)) |binding| : (behavior_ordinal += 1) {
            const schema_index: u32 = @intCast(component_schema.components.len + behavior_ordinal);
            const declaration = self.scripts.behaviorDeclaration(binding.name);
            const label: []const u8 = if (declaration) |decl| blk: {
                const display = decl.displayLabel();
                break :blk if (display.len != 0) display else if (decl.name.len != 0) decl.name else binding.name;
            } else binding.name;
            var reason: []const u8 = "";
            if (self.scripts.behaviorOwnerIndex(binding.name)) |owner| {
                if (self.scripts.definitionAt(owner)) |definition| {
                    if (definition.diagnostic.len != 0) reason = try std.fmt.allocPrint(arena, "Script diagnostic: {s}", .{definition.diagnostic});
                }
            }
            var behavior_fields: std.ArrayList(editor_ui_mod.ComponentFieldRow) = .empty;
            if (declaration) |decl| {
                for (decl.params, 0..) |*param, param_index| {
                    var value: ecs.Value = behavior_schema.resolveValue(param, null);
                    for (binding.params) |stored| {
                        if (std.mem.eql(u8, stored.name, param.name)) {
                            value = stored.value;
                            break;
                        }
                    }
                    const value_text = formatBehaviorValue(arena, value) catch "";
                    try behavior_fields.append(arena, .{
                        .schema_index = schema_index,
                        .field_index = @intCast(param_index),
                        .label = param.displayLabel(),
                        .value = value_text,
                        .can_reset = true,
                    });
                }
                var orphan_index: u32 = @intCast(decl.params.len);
                for (binding.params) |stored| {
                    if (decl.findParam(stored.name) != null) continue;
                    const value_text = formatBehaviorValue(arena, stored.value) catch "";
                    try behavior_fields.append(arena, .{
                        .schema_index = schema_index,
                        .field_index = orphan_index,
                        .label = try std.fmt.allocPrint(arena, "{s} (removed)", .{stored.name}),
                        .value = value_text,
                        .can_reset = true,
                    });
                    orphan_index += 1;
                }
            } else {
                var field_index: u32 = 0;
                for (binding.params) |stored| {
                    const value_text = formatBehaviorValue(arena, stored.value) catch "";
                    try behavior_fields.append(arena, .{
                        .schema_index = schema_index,
                        .field_index = field_index,
                        .label = stored.name,
                        .value = value_text,
                        .can_reset = true,
                    });
                    field_index += 1;
                }
            }
            try component_list.append(arena, .{
                .schema_index = schema_index,
                .label = label,
                .name = binding.name,
                .removable = false,
                .fields = behavior_fields.items,
                .reason = reason,
            });
        }
        inspector_view.components = component_list.items;

        if (self.play_edits.items.len != 0) {
            const edit_rows = try arena.alloc(editor_ui_mod.PlayEditRow, self.play_edits.items.len);
            for (self.play_edits.items, 0..) |*edit, edit_index| {
                const node_name: []const u8 = if (self.state.document.findNodeConst(edit.authored_id)) |node| node.name else "Unknown node";
                const field_label = switch (edit.kind) {
                    .component_field => try std.fmt.allocPrint(arena, "{s}.{s}", .{ edit.component_name, edit.field_name }),
                    .behavior_param => try std.fmt.allocPrint(arena, "{s}.{s}", .{ edit.behavior_name, edit.param_name }),
                };
                edit_rows[edit_index] = .{
                    .index = @intCast(edit_index),
                    .label = try std.fmt.allocPrint(arena, "{s} :: {s}", .{ node_name, field_label }),
                    .value = formatPlayEditValue(arena, edit),
                    .selected = edit.selected,
                };
            }
            inspector_view.play_edits = edit_rows;
        }

        var log_rows: std.ArrayList(editor_ui_mod.PlayLogRow) = .empty;
        for (0..self.scripts.logCount()) |log_index| {
            const entry = self.scripts.logAt(log_index) orelse continue;
            if (entry.entity_bits != entity.toBits()) continue;
            try log_rows.append(arena, .{
                .index = @intCast(log_index),
                .script = entry.script_name,
                .message = entry.message,
                .is_error = entry.kind == .error_event,
            });
        }
        inspector_view.logs = log_rows.items;
    }

    fn buildMultiInspectorView(self: *Runtime, arena: Allocator, inspector_view: *editor_ui_mod.InspectorView) !void {
        const primary = self.state.selectedNode() orelse return;
        inspector_view.has_selection = true;
        inspector_view.multi_selection = true;
        inspector_view.selected_count = @intCast(self.state.selectedCount());
        inspector_view.visible = primary.visible;
        inspector_view.locked = primary.locked;
        inspector_view.name = try std.fmt.allocPrint(arena, "Primary: {s} ({d} nodes selected)", .{ primary.name, self.state.selectedCount() });
        inspector_view.position = primary.transform.position;
        inspector_view.yaw = primary.transform.rotation_degrees[1];
        inspector_view.scale = primary.transform.scale;
        var mixed_transform = [7]bool{ false, false, false, false, false, false, false };
        for (self.state.selectedIds()) |id| {
            if (id.eql(primary.id)) continue;
            const node = self.state.document.findNodeConst(id) orelse continue;
            if (node.kind == .reference_image) continue;
            const transform = node.transform;
            for (0..3) |axis| {
                if (@abs(transform.position[axis] - primary.transform.position[axis]) > 0.0001) mixed_transform[axis] = true;
                if (@abs(transform.scale[axis] - primary.transform.scale[axis]) > 0.0001) mixed_transform[4 + axis] = true;
            }
            if (@abs(transform.rotation_degrees[1] - primary.transform.rotation_degrees[1]) > 0.0001) mixed_transform[3] = true;
        }
        inspector_view.mixed_transform = mixed_transform;

        const selected_ids = self.state.selectedIds();
        var component_list: std.ArrayList(editor_ui_mod.ComponentRow) = .empty;
        for (&component_schema.components, 0..) |*spec, schema_index| {
            var eligible_nodes: std.ArrayList(*const scene_document.SceneNode) = .empty;
            defer eligible_nodes.deinit(arena);
            for (selected_ids) |id| {
                const node = self.state.document.findNodeConst(id) orelse continue;
                if (component_schema.providedByKind(node.kind, spec.name) or
                    self.state.document.findNodeComponentConst(id, spec.name) != null)
                {
                    try eligible_nodes.append(arena, node);
                }
            }
            if (eligible_nodes.items.len == 0) continue;
            const field_rows = try arena.alloc(editor_ui_mod.ComponentFieldRow, spec.fields.len);
            for (spec.fields, 0..) |*field_spec, field_index| {
                var first_value: ?ecs.Value = null;
                var all_equal = true;
                for (eligible_nodes.items) |node| {
                    const value = self.authoredComponentValue(node.id, spec, field_spec);
                    if (first_value) |existing| {
                        if (!component_schema.valueEql(existing, value)) all_equal = false;
                    } else {
                        first_value = value;
                    }
                }
                const value = first_value orelse component_schema.defaultValue(field_spec);
                const formatted = if (all_equal)
                    component_schema.formatValue(arena, field_spec, value) catch ""
                else
                    "Mixed";
                field_rows[field_index] = .{
                    .schema_index = @intCast(schema_index),
                    .field_index = @intCast(field_index),
                    .label = field_spec.label,
                    .value = formatted,
                    .can_reset = true,
                    .mixed = !all_equal,
                    .asset_kind = componentFieldAssetKind(spec.name, field_spec.name),
                    .data_ref = field_spec.kind == .data_ref,
                    .data_schema = if (field_spec.kind == .data_ref) self.dataSchemaForNodeComponent(eligible_nodes.items[0].id, spec.name, field_spec.name) else "",
                };
            }
            var reason: []const u8 = "";
            if (eligible_nodes.items.len < selected_ids.len) {
                reason = try std.fmt.allocPrint(arena, "Present on {d} of {d} selected nodes", .{ eligible_nodes.items.len, selected_ids.len });
            }
            try component_list.append(arena, .{
                .schema_index = @intCast(schema_index),
                .label = spec.label,
                .name = spec.name,
                .removable = false,
                .fields = field_rows,
                .reason = reason,
            });
        }

        self.rebuildBehaviorEntriesMulti();
        for (self.behavior_entries.items, 0..) |*entry, entry_index| {
            if (!entry.attached) continue;
            const schema_index: u32 = @intCast(component_schema.components.len + entry_index);
            const declaration = self.declarationForBehaviorEntry(entry);
            const label: []const u8 = if (declaration) |decl| blk: {
                const display = decl.displayLabel();
                break :blk if (display.len != 0) display else if (decl.name.len != 0) decl.name else entry.name;
            } else entry.name;
            var eligible_nodes: std.ArrayList(*const scene_document.SceneNode) = .empty;
            defer eligible_nodes.deinit(arena);
            for (selected_ids) |id| {
                const node = self.state.document.findNodeConst(id) orelse continue;
                if (self.state.document.findBehaviorConst(id, entry.name) != null) try eligible_nodes.append(arena, node);
            }
            if (eligible_nodes.items.len == 0) continue;
            var behavior_fields: std.ArrayList(editor_ui_mod.ComponentFieldRow) = .empty;
            if (declaration) |decl| {
                for (decl.params, 0..) |*param, param_index| {
                    var first_value: ?ecs.Value = null;
                    var all_equal = true;
                    for (eligible_nodes.items) |node| {
                        const attachment = self.state.document.findBehaviorConst(node.id, entry.name) orelse continue;
                        var value = behavior_schema.resolveValue(param, null);
                        if (storedBehaviorValue(attachment, param.name)) |stored| {
                            if (behavior_schema.validateOverride(param, stored)) value = stored;
                        }
                        if (first_value) |existing| {
                            if (!behavior_schema.valueEql(existing, value)) all_equal = false;
                        } else {
                            first_value = value;
                        }
                    }
                    const value = first_value orelse behavior_schema.resolveValue(param, null);
                    const value_text = if (all_equal)
                        formatBehaviorValue(arena, value) catch ""
                    else
                        "Mixed";
                    try behavior_fields.append(arena, .{
                        .schema_index = schema_index,
                        .field_index = @intCast(param_index),
                        .label = param.displayLabel(),
                        .value = value_text,
                        .can_reset = true,
                        .mixed = !all_equal,
                        .asset_kind = behaviorParamAssetKind(param.kind),
                        .data_ref = param.kind == .data,
                        .data_schema = if (param.kind == .data) param.schema else "",
                    });
                }
            } else {
                var field_index: u32 = 0;
                for (eligible_nodes.items) |node| {
                    const attachment = self.state.document.findBehaviorConst(node.id, entry.name) orelse continue;
                    for (attachment.params) |stored| {
                        const value_text = formatBehaviorValue(arena, stored.value) catch "";
                        try behavior_fields.append(arena, .{
                            .schema_index = schema_index,
                            .field_index = field_index,
                            .label = try std.fmt.allocPrint(arena, "{s} (unresolved)", .{stored.name}),
                            .value = value_text,
                            .can_reset = true,
                        });
                        field_index += 1;
                    }
                    break;
                }
            }
            var reason: []const u8 = "";
            if (eligible_nodes.items.len < selected_ids.len) {
                reason = try std.fmt.allocPrint(arena, "Present on {d} of {d} selected nodes", .{ eligible_nodes.items.len, selected_ids.len });
            }
            try component_list.append(arena, .{
                .schema_index = schema_index,
                .label = label,
                .name = entry.name,
                .removable = false,
                .fields = behavior_fields.items,
                .reason = reason,
            });
        }
        inspector_view.components = component_list.items;
    }

    const PrefabContextInfo = struct {
        instance_root_id: Id,
        local_id: Id,
        added: bool,
        is_root: bool,
        asset_name: []const u8,
        source: ?*const prefab_mod.Source,
        resolved_node: *const scene_document.SceneNode,
    };

    fn prefabHasOverride(self: *Runtime, instance_root_id: Id, local_id: Id, added: bool) bool {
        if (added) return true;
        const override = self.state.document.prefabs.findOverrideConst(instance_root_id, local_id) orelse return false;
        return !override.isEmpty();
    }

    fn prefabOverrideFor(self: *Runtime, ctx: PrefabContextInfo) ?*const prefab_mod.NodeOverride {
        if (ctx.added) return null;
        return self.state.document.prefabs.findOverrideConst(ctx.instance_root_id, ctx.local_id);
    }

    fn prefabComponentFieldOverridden(self: *Runtime, ctx: PrefabContextInfo, component_name: []const u8, field_name: []const u8) bool {
        const override = self.prefabOverrideFor(ctx) orelse return false;
        for (override.components) |component_override| {
            if (!std.mem.eql(u8, component_override.name, component_name)) continue;
            if (component_override.removed) return true;
            for (component_override.fields) |field| {
                if (std.mem.eql(u8, field.name, field_name)) return true;
            }
        }
        return false;
    }

    fn prefabBehaviorParamOverridden(self: *Runtime, ctx: PrefabContextInfo, behavior_name: []const u8, param_name: []const u8) bool {
        const override = self.prefabOverrideFor(ctx) orelse return false;
        for (override.behaviors) |behavior_override| {
            if (!std.mem.eql(u8, behavior_override.name, behavior_name)) continue;
            if (behavior_override.removed) return true;
            for (behavior_override.params) |param| {
                if (std.mem.eql(u8, param.name, param_name)) return true;
            }
        }
        return false;
    }

    fn activePrefabContext(self: *Runtime, expanded_opt: ?*prefab_mod.Expanded) ?PrefabContextInfo {
        if (self.prefab_selection) |selection| {
            const selected_id = self.state.selection orelse return null;
            if (!selected_id.eql(selection.instance_root_id)) return null;
            const instance_node = self.state.document.findNodeConst(selection.instance_root_id) orelse return null;
            if (instance_node.kind != .prefab_instance) return null;
            const asset_name = instance_node.prefab_asset orelse return null;
            const expanded = expanded_opt orelse return null;
            for (expanded.document.nodes.items, 0..) |*node, index| {
                const meta = expanded.metaForIndex(index) orelse continue;
                const owner = meta.instance_root_id orelse continue;
                if (!owner.eql(selection.instance_root_id)) continue;
                if (meta.is_root and node.id.eql(selection.instance_root_id)) continue;
                if (meta.added != selection.added) continue;
                const local_id = meta.local_id orelse continue;
                if (!local_id.eql(selection.local_id)) continue;
                return .{
                    .instance_root_id = selection.instance_root_id,
                    .local_id = selection.local_id,
                    .added = selection.added,
                    .is_root = false,
                    .asset_name = asset_name,
                    .source = prefab_mod.findSource(self.project.prefabs.items, asset_name),
                    .resolved_node = node,
                };
            }
            return null;
        }
        const doc_node = self.state.selectedNode() orelse return null;
        if (doc_node.kind != .prefab_instance) return null;
        const asset_name = doc_node.prefab_asset orelse return null;
        const expanded = expanded_opt orelse return null;
        const source = prefab_mod.findSource(self.project.prefabs.items, asset_name);
        for (expanded.document.nodes.items, 0..) |*node, index| {
            const meta = expanded.metaForIndex(index) orelse continue;
            const owner = meta.instance_root_id orelse continue;
            if (!owner.eql(doc_node.id)) continue;
            if (!meta.is_root or !node.id.eql(doc_node.id)) continue;
            const root_local = if (source) |entry|
                if (prefab_mod.sourceRootNode(&entry.document)) |root| root.id else doc_node.id
            else
                doc_node.id;
            return .{
                .instance_root_id = doc_node.id,
                .local_id = meta.local_id orelse root_local,
                .added = false,
                .is_root = true,
                .asset_name = asset_name,
                .source = source,
                .resolved_node = node,
            };
        }
        return null;
    }

    fn prefabEffectivePlacement(self: *Runtime, instance_node: *const scene_document.SceneNode) model.Transform {
        const asset_name = instance_node.prefab_asset orelse return instance_node.transform;
        const source = self.project.findPrefabConst(asset_name) orelse return instance_node.transform;
        if (source.status != .ok) return instance_node.transform;
        const root = prefab_mod.sourceRootNode(&source.document) orelse return instance_node.transform;
        const root_override = self.state.document.prefabs.findOverrideConst(instance_node.id, root.id);
        const root_local = if (root_override) |override| override.transform orelse root.transform else root.transform;
        return prefab_mod.composeTransform(instance_node.transform, root_local);
    }

    fn clearPrefabSelection(self: *Runtime) void {
        self.prefab_selection = null;
    }

    fn buildCodeEditorView(self: *Runtime, arena: Allocator) !editor_ui_mod.CodeEditorView {
        var code_editor_view: editor_ui_mod.CodeEditorView = .{};
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                code_editor.visible_lines = self.codeEditorVisibleLineCount();
                if (code_editor.follow_caret) {
                    code_editor.buffer.ensureCaretVisible(code_editor.visible_lines);
                } else {
                    code_editor.buffer.clampScroll(code_editor.visible_lines);
                }
                const total_lines = code_editor.buffer.lineCount();
                const first_line = code_editor.buffer.firstVisibleLine();
                const scroll_fraction = code_editor.buffer.scrollFraction();
                const visible = code_editor.visible_lines;
                const row_count = visible + @as(usize, if (scroll_fraction > 0) 1 else 0);
                const line_rows = try arena.alloc(editor_ui_mod.CodeLineView, row_count);
                var token_scratch: std.ArrayList(editor.code_editor.Token) = .empty;
                for (0..row_count) |row| {
                    const line_index = first_line + row;
                    if (line_index >= total_lines) {
                        const spans = try arena.alloc(editor_ui_mod.CodeSpan, 1);
                        spans[0] = .{ .text = "~  (end of file)", .kind = .comment };
                        line_rows[row] = .{ .spans = spans };
                        continue;
                    }
                    const line_text = code_editor.buffer.lineSlice(line_index);
                    token_scratch.clearRetainingCapacity();
                    editor.code_editor.tokenizeLine(arena, line_text, &token_scratch) catch {};
                    const spans = try arena.alloc(editor_ui_mod.CodeSpan, token_scratch.items.len);
                    for (token_scratch.items, 0..) |token, token_index| {
                        const end = @min(token.end, line_text.len);
                        const start = @min(token.start, end);
                        spans[token_index] = .{
                            .text = line_text[start..end],
                            .kind = switch (token.kind) {
                                .plain => .plain,
                                .keyword => .keyword,
                                .builtin => .builtin,
                                .comment => .comment,
                                .string => .string,
                                .number => .number,
                                .operator => .operator,
                            },
                        };
                    }
                    var mark_count: usize = 0;
                    for (code_editor.diagnostics[0..code_editor.diagnostic_count]) |diagnostic| {
                        if (diagnostic.line == line_index) mark_count += 1;
                    }
                    const marks = try arena.alloc(editor_ui_mod.CodeLineMark, mark_count);
                    var mark_index: usize = 0;
                    for (code_editor.diagnostics[0..code_editor.diagnostic_count]) |diagnostic| {
                        if (diagnostic.line != line_index) continue;
                        const start_col = @min(diagnostic.column, line_text.len);
                        const end_limit = if (diagnostic.end_line == line_index) @min(diagnostic.end_column, line_text.len) else line_text.len;
                        const end_col = @max(end_limit, @min(start_col + 1, line_text.len));
                        const start_x = self.ui_fonts.rangeWidth(0, 13.0 * self.font_scale, line_text[0..start_col]);
                        const end_x = self.ui_fonts.rangeWidth(0, 13.0 * self.font_scale, line_text[0..end_col]);
                        marks[mark_index] = .{ .start_x = start_x, .width = @max(end_x - start_x, 8.0) };
                        mark_index += 1;
                    }
                    line_rows[row] = .{ .spans = spans, .marks = marks };
                }

                const caret = code_editor.buffer.caretPosition();
                const caret_line = caret.line;
                const line_text = code_editor.buffer.lineSlice(caret_line);
                const caret_col = @min(caret.column, line_text.len);
                // Align to UTF-8 boundary for measurement.
                var safe_col = caret_col;
                while (safe_col > 0 and safe_col < line_text.len and (line_text[safe_col] & 0xC0) == 0x80) safe_col -= 1;
                // Code editor span text is created with pixel size 13 and is scaled by the
                // global font scale, so measure the caret offset at the scaled size.
                const caret_x = self.ui_fonts.rangeWidth(0, 13.0 * self.font_scale, line_text[0..safe_col]);

                var diag_lines: []const []const u8 = &.{};
                var has_error = false;
                var error_line: usize = 0;
                if (code_editor.analysis_checked) {
                    if (code_editor.diagnostic_count > 0) {
                        has_error = true;
                        error_line = code_editor.diagnostics[0].line + 1;
                        const display_count = @min(code_editor.diagnostic_count, 4);
                        const list = try arena.alloc([]const u8, display_count);
                        for (0..display_count) |diag_index| {
                            const diagnostic = &code_editor.diagnostics[diag_index];
                            list[diag_index] = std.fmt.allocPrint(arena, "Line {d}: {s}", .{ diagnostic.line + 1, diagnostic.messageSlice() }) catch "";
                        }
                        diag_lines = list;
                    }
                } else if (self.scripts.definitionAt(code_editor.script_index)) |definition| {
                    if (definition.diagnostic.len > 0) {
                        has_error = true;
                        if (editor.code_editor.diagnosticLine(definition.diagnostic)) |line| error_line = line;
                        var diag_list: std.ArrayList([]const u8) = .empty;
                        var it = std.mem.splitScalar(u8, definition.diagnostic, '\n');
                        while (it.next()) |line| {
                            const trimmed = std.mem.trimEnd(u8, line, " \t\r");
                            if (trimmed.len == 0) continue;
                            diag_list.append(arena, trimmed) catch break;
                            if (diag_list.items.len >= 4) break;
                        }
                        if (diag_list.items.len == 0) diag_list.append(arena, definition.diagnostic) catch {};
                        diag_lines = diag_list.items;
                    }
                }

                const area_height = @as(f32, @floatFromInt(code_editor.visible_lines)) * code_editor_line_height + 8.0;
                var completion_items_view: []const editor_ui_mod.CodeCompletionItemView = &.{};
                var completion_window_start: usize = 0;
                var completion_x: f32 = 0;
                var completion_y: f32 = 0;
                if (code_editor.completion_visible and code_editor.completion_count > 0) {
                    completion_window_start = @min(code_editor.completion_window_start, code_editor.completion_count - 1);
                    const visible_completion_count = @min(code_editor.completion_count - completion_window_start, code_editor_visible_completions);
                    const completion_views = try arena.alloc(editor_ui_mod.CodeCompletionItemView, visible_completion_count);
                    for (0..visible_completion_count) |index| {
                        const item = &code_editor.completion_items[completion_window_start + index];
                        completion_views[index] = .{
                            .label = item.labelSlice(),
                            .kind = item.kindSlice(),
                            .detail = item.detailSlice(),
                        };
                    }
                    completion_items_view = completion_views;
                    const popup_height = @as(f32, @floatFromInt(visible_completion_count)) * 19.0 + 8.0;
                    const caret_relative = if (caret_line >= first_line)
                        @as(f32, @floatFromInt(caret_line - first_line)) - scroll_fraction
                    else
                        0.0;
                    var popup_y = 4.0 + caret_relative * code_editor_line_height + 22.0;
                    if (popup_y + popup_height > area_height - 2.0) {
                        popup_y = 4.0 + caret_relative * code_editor_line_height - popup_height - 2.0;
                    }
                    completion_y = std.math.clamp(popup_y, 4.0, @max(area_height - popup_height - 4.0, 4.0));
                    const logical_width: f32 = @floatFromInt(self.logicalViewportSize()[0]);
                    const safe_scale_local = @max(self.dp_ratio, 0.001);
                    const horizontal_insets = (@as(f32, @floatFromInt(self.safe_area_insets[0])) + @as(f32, @floatFromInt(self.safe_area_insets[2]))) / safe_scale_local;
                    const estimated_area_width = @max(logical_width - horizontal_insets - 48.0, 120.0);
                    completion_x = std.math.clamp(
                        46.0 + caret_x + 4.0,
                        4.0,
                        @max(estimated_area_width - 324.0, 4.0),
                    );
                }

                code_editor_view = .{
                    .open = true,
                    .script_name = code_editor.name(),
                    .script_path = code_editor.path(),
                    .dirty = code_editor.isDirty(),
                    .lines = line_rows,
                    .first_line = first_line,
                    .scroll_fraction = scroll_fraction,
                    .total_lines = total_lines,
                    .caret_line = caret_line,
                    .caret_x = caret_x,
                    .line_height = 20,
                    .gutter_width = 46,
                    .area_height = area_height,
                    .error_line = error_line,
                    .diagnostic_lines = diag_lines,
                    .has_error = has_error,
                    .status = code_editor.statusText(),
                    .visible_lines = code_editor.visible_lines,
                    .completion_open = code_editor.completion_visible and completion_items_view.len > 0,
                    .completion_items = completion_items_view,
                    .completion_selected = code_editor.completion_selected,
                    .completion_window_start = completion_window_start,
                    .completion_x = completion_x,
                    .completion_y = completion_y,
                };
            }
        }
        return code_editor_view;
    }

    fn buildEditorShellView(self: *Runtime, arena: Allocator) !editor_ui_mod.View {
        // Exclusive editor screens only need their own view data. Skipping the normal
        // scene/asset/inspector build keeps pixel strokes and code scrolling cheap.
        if (self.pixel_editor != null or self.codeEditorIsOpen()) {
            var view = editor_ui_mod.View{
                .project_name = self.project.manifest.name,
                .status = self.statusSlice(),
                .font_scale = self.font_scale,
                .mobile = self.state.layout == .mobile,
                .active_panel = self.state.active_panel,
                .mobile_panel = self.state.mobile_panel,
                .safe_area = self.logicalSafeArea(),
            };
            if (self.pixel_editor) |*session| {
                view.pixel_editor = buildPixelEditorView(session);
            } else {
                view.code_editor = try self.buildCodeEditorView(arena);
            }
            return view;
        }
        const scene_path = if (self.project.activeEntry()) |entry| entry.path else "";
        const selected_name = if (self.state.selectedNode()) |node| node.name else "";

        const filter_text = self.tree_filter[0..self.tree_filter_len];
        var prefab_expanded: ?prefab_mod.Expanded = null;
        defer if (prefab_expanded) |*expanded| expanded.deinit();
        if (self.hasPrefabInstances()) {
            prefab_expanded = try prefab_mod.expand(arena, &self.state.document, self.project.prefabs.items, self.definitions);
        }
        const tree_doc: *const scene_document.SceneDocument = if (prefab_expanded) |*expanded| &expanded.document else &self.state.document;
        self.clearPrefabTreeTargets();
        self.clearPrefabOverrideTargets();
        if (self.prefab_selection != null and self.activePrefabContext(if (prefab_expanded) |*expanded| expanded else null) == null) {
            self.prefab_selection = null;
        }
        const tree_nodes = tree_doc.nodes.items;
        const included = try arena.alloc(bool, tree_nodes.len);
        if (filter_text.len == 0) {
            @memset(included, true);
        } else {
            @memset(included, false);
            for (tree_nodes, 0..) |node, index| {
                if (!containsIgnoreCase(node.name, filter_text)) continue;
                var current_index: ?usize = index;
                while (current_index) |ancestor_index| {
                    if (included[ancestor_index]) break;
                    included[ancestor_index] = true;
                    const ancestor = tree_nodes[ancestor_index];
                    const parent_id = ancestor.parent orelse break;
                    current_index = tree_doc.nodeIndex(parent_id);
                }
            }
        }
        var node_rows_build: std.ArrayListUnmanaged(editor_ui_mod.SceneNodeRow) = .empty;
        for (tree_nodes, 0..) |node, index| {
            if (!included[index]) continue;
            const meta: ?prefab_mod.ExpandedNode = if (prefab_expanded) |*expanded| expanded.metaForIndex(index) else null;
            var is_prefab_child = false;
            var prefab_target: u32 = 0;
            if (meta) |entry| {
                if (entry.instance_root_id) |owner| {
                    const is_top_root = entry.is_root and node.id.eql(owner);
                    if (!is_top_root) {
                        is_prefab_child = true;
                        prefab_target = @intCast(self.prefab_tree_targets.items.len);
                        try self.prefab_tree_targets.append(self.allocator, .{
                            .instance_root_id = owner,
                            .local_id = entry.local_id orelse Id.zero,
                            .added = entry.added,
                        });
                    }
                }
            }
            const doc_index: ?usize = if (is_prefab_child) null else self.state.document.nodeIndex(node.id);
            if (!is_prefab_child and doc_index == null) continue;
            var display_name: []const u8 = node.name;
            var selected = false;
            if (is_prefab_child) {
                const entry = meta.?;
                const owner = entry.instance_root_id.?;
                if (self.prefab_selection) |selection| {
                    selected = selection.instance_root_id.eql(owner) and selection.added == entry.added and
                        selection.local_id.eql(entry.local_id orelse Id.zero);
                }
                if (self.prefabHasOverride(owner, entry.local_id orelse Id.zero, entry.added)) {
                    display_name = try std.fmt.allocPrint(arena, "{s} *", .{node.name});
                }
            } else {
                selected = self.state.isNodeSelected(node.id);
                if (meta) |entry| {
                    if (entry.is_root) {
                        display_name = try std.fmt.allocPrint(arena, "{s} [prefab]", .{node.name});
                        if (self.prefab_selection) |selection| {
                            if (selection.instance_root_id.eql(node.id)) selected = false;
                        }
                    }
                }
            }
            try node_rows_build.append(arena, .{
                .index = @intCast(doc_index orelse 0),
                .name = display_name,
                .kind = @tagName(node.kind),
                .depth = @intCast(depthOf(tree_doc, node)),
                .selected = selected,
                .visible = node.visible,
                .locked = node.locked,
                .prefab_child = is_prefab_child,
                .prefab_target = prefab_target,
            });
        }
        const node_rows = try node_rows_build.toOwnedSlice(arena);
        self.ui_node_row_count = node_rows.len;

        const definition_rows = try arena.alloc(editor_ui_mod.DefinitionRow, self.definitions.len);
        for (self.definitions, 0..) |definition, index| {
            var summary_buffer: [192]u8 = undefined;
            var summary_len: usize = 0;
            for (definition.specs, 0..) |spec, spec_index| {
                if (spec_index > 0 and summary_len + 2 <= summary_buffer.len) {
                    summary_buffer[summary_len] = ',';
                    summary_buffer[summary_len + 1] = ' ';
                    summary_len += 2;
                }
                const copy_len = @min(spec.name.len, summary_buffer.len - summary_len);
                @memcpy(summary_buffer[summary_len .. summary_len + copy_len], spec.name[0..copy_len]);
                summary_len += copy_len;
            }
            definition_rows[index] = .{
                .name = definition.name,
                .summary = try arena.dupe(u8, summary_buffer[0..summary_len]),
            };
        }

        const script_rows = try arena.alloc(editor_ui_mod.ScriptRow, self.scripts.definitions.items.len);
        for (self.scripts.definitions.items, 0..) |definition, index| {
            const ok = definition.valid and definition.diagnostic.len == 0;
            script_rows[index] = .{
                .index = @intCast(index),
                .name = definition.name,
                .path = definition.path,
                .ok = ok,
                .selected = index == self.selected_script,
            };
        }

        const scene_rows = try arena.alloc(editor_ui_mod.SceneFileRow, self.project.scenes.items.len);
        for (self.project.scenes.items, 0..) |entry, index| {
            const active = index == self.project.active_scene;
            scene_rows[index] = .{
                .index = @intCast(index),
                .path = entry.path,
                .active = active,
                .dirty = entry.dirty or (active and self.state.isDirty()),
            };
        }

        var inspector_view = editor_ui_mod.InspectorView{};
        inspector_view.prefab.editing_source = self.prefabEditingName();
        inspector_view.prefab.promote_name = if (self.prefab_promote_name_len > 0) self.prefab_promote_name[0..self.prefab_promote_name_len] else "prefab";
        if (self.state.playing) {
            try self.buildPlayInspectorView(arena, &inspector_view);
        } else if (self.state.selectedCount() > 1) {
            try self.buildMultiInspectorView(arena, &inspector_view);
        } else if (self.state.selectedNode()) |doc_node| {
            const prefab_ctx = self.activePrefabContext(if (prefab_expanded) |*expanded| expanded else null);
            const inspect_doc: *const scene_document.SceneDocument = if (prefab_ctx != null) &prefab_expanded.?.document else &self.state.document;
            const inspect_node: *const scene_document.SceneNode = if (prefab_ctx) |ctx| ctx.resolved_node else doc_node;
            inspector_view.has_selection = true;
            inspector_view.name = if (prefab_ctx) |ctx| if (ctx.is_root) doc_node.name else inspect_node.name else doc_node.name;
            inspector_view.script = if (prefab_ctx) |ctx| if (ctx.is_root) "" else if (inspect_node.script) |script| script else "" else if (doc_node.script) |script| script else "";
            inspector_view.visible = if (prefab_ctx) |ctx| if (ctx.is_root) doc_node.visible else inspect_node.visible else doc_node.visible;
            inspector_view.locked = if (prefab_ctx) |ctx| if (ctx.is_root) doc_node.locked else inspect_node.locked else doc_node.locked;
            const display_transform = if (prefab_ctx) |ctx| if (ctx.is_root) doc_node.transform else inspect_node.transform else doc_node.transform;
            inspector_view.position = display_transform.position;
            inspector_view.yaw = display_transform.rotation_degrees[1];
            inspector_view.scale = display_transform.scale;
            if (prefab_ctx == null) {
                inspector_view.model = try self.buildModelView(arena, doc_node);
                inspector_view.terrain = try self.buildLegacyView(arena, doc_node, "render.Terrain3D", &terrain_legacy_fields);
                inspector_view.sdf = try self.buildLegacyView(arena, doc_node, "render.Sdf3D", &sdf_legacy_fields);
                inspector_view.voxel = try self.buildLegacyView(arena, doc_node, "render.Voxel3D", &voxel_legacy_fields);
                inspector_view.tilemap = try self.buildLegacyView(arena, doc_node, "render.TilemapRenderer", &tilemap_legacy_fields);
            }
            var component_list: std.ArrayList(editor_ui_mod.ComponentRow) = .empty;
            var available_list: std.ArrayList(editor_ui_mod.AvailableComponentRow) = .empty;
            for (&component_schema.components, 0..) |*spec, schema_index| {
                const provided = component_schema.providedByKind(inspect_node.kind, spec.name);
                const authored = inspect_doc.findNodeComponentConst(inspect_node.id, spec.name);
                if (!provided and authored == null) {
                    if (prefab_ctx == null) {
                        try available_list.append(arena, .{
                            .schema_index = @intCast(schema_index),
                            .label = spec.label,
                            .category = spec.category,
                        });
                    }
                    continue;
                }
                const field_rows = try arena.alloc(editor_ui_mod.ComponentFieldRow, spec.fields.len);
                for (spec.fields, 0..) |*field_spec, field_index| {
                    var value: ecs.Value = component_schema.defaultValue(field_spec);
                    var authored_value: ?ecs.Value = null;
                    if (authored) |authored_comp| {
                        for (authored_comp.fields) |field| {
                            if (std.mem.eql(u8, field.name, field_spec.name)) {
                                authored_value = field.value;
                                value = field.value;
                                break;
                            }
                        }
                    }
                    const formatted = component_schema.formatValue(arena, field_spec, value) catch "";
                    const is_default = component_schema.valueEql(value, component_schema.defaultValue(field_spec));
                    var overridden = false;
                    var can_reset = authored_value != null and (!provided or !is_default);
                    if (prefab_ctx) |ctx| {
                        if (ctx.added) {
                            can_reset = authored_value != null;
                        } else {
                            overridden = self.prefabComponentFieldOverridden(ctx, spec.name, field_spec.name);
                            can_reset = overridden;
                        }
                    }
                    field_rows[field_index] = .{
                        .schema_index = @intCast(schema_index),
                        .field_index = @intCast(field_index),
                        .label = field_spec.label,
                        .value = formatted,
                        .can_reset = can_reset,
                        .overridden = overridden,
                        .asset_kind = componentFieldAssetKind(spec.name, field_spec.name),
                        .data_ref = field_spec.kind == .data_ref,
                        .data_schema = if (field_spec.kind == .data_ref) self.dataSchemaForNodeInDocument(inspect_doc, inspect_node.id, spec.name, field_spec.name) else "",
                    };
                }
                try component_list.append(arena, .{
                    .schema_index = @intCast(schema_index),
                    .label = spec.label,
                    .name = spec.name,
                    .removable = prefab_ctx == null,
                    .fields = field_rows,
                });
            }
            self.rebuildBehaviorEntries(inspect_node);
            for (self.behavior_entries.items, 0..) |*entry, entry_index| {
                const schema_index: u32 = @intCast(component_schema.components.len + entry_index);
                const declaration = self.declarationForBehaviorEntry(entry);
                const decl_label: []const u8 = if (declaration) |decl| decl.displayLabel() else entry.name;
                const label: []const u8 = if (decl_label.len != 0) decl_label else if (entry.name.len != 0) entry.name else "Behavior";
                if (!entry.attached) {
                    if (prefab_ctx == null) {
                        try available_list.append(arena, .{
                            .schema_index = schema_index,
                            .label = label,
                            .category = "Behavior",
                        });
                    }
                    continue;
                }
                var reason: ?[]const u8 = null;
                if (declaration == null) {
                    var diagnostic: []const u8 = "";
                    for (self.scripts.definitions.items) |definition| {
                        if (definition.diagnostic.len != 0) {
                            diagnostic = definition.diagnostic;
                            break;
                        }
                    }
                    if (diagnostic.len != 0) {
                        reason = try std.fmt.allocPrint(arena, "Unresolved behavior '{s}': {s}", .{ entry.name, diagnostic });
                    } else {
                        reason = try std.fmt.allocPrint(arena, "Unresolved behavior '{s}': no loaded script declares it; stored values are kept.", .{entry.name});
                    }
                } else if (entry.declaration_index) |definition_index| {
                    if (self.scripts.definitionAt(definition_index)) |definition| {
                        if (definition.diagnostic.len != 0) {
                            reason = try std.fmt.allocPrint(arena, "Script diagnostic: {s}", .{definition.diagnostic});
                        }
                    }
                }
                var behavior_fields: std.ArrayList(editor_ui_mod.ComponentFieldRow) = .empty;
                const attachment = inspect_doc.findBehaviorConst(inspect_node.id, entry.name);
                if (attachment) |attach| {
                    if (declaration) |decl| {
                        for (decl.params, 0..) |*param, param_index| {
                            const stored = storedBehaviorValue(attach, param.name);
                            var is_override = false;
                            var value: ecs.Value = undefined;
                            var suffix: []const u8 = "";
                            if (stored) |stored_value| {
                                is_override = true;
                                value = stored_value;
                                if (!behavior_schema.validateOverride(param, stored_value)) {
                                    suffix = behaviorInvalidOverrideSuffix(param, stored_value);
                                }
                            } else {
                                value = behavior_schema.resolveValue(param, null);
                            }
                            const value_text = formatBehaviorValue(arena, value) catch continue;
                            var full_label: []const u8 = param.displayLabel();
                            if (suffix.len != 0) {
                                full_label = try std.fmt.allocPrint(arena, "{s}{s}", .{ param.displayLabel(), suffix });
                            }
                            var overridden = false;
                            var can_reset = is_override;
                            if (prefab_ctx) |ctx| {
                                if (ctx.added) {
                                    can_reset = is_override;
                                } else {
                                    overridden = self.prefabBehaviorParamOverridden(ctx, entry.name, param.name);
                                    can_reset = overridden;
                                }
                            }
                            try behavior_fields.append(arena, .{
                                .schema_index = schema_index,
                                .field_index = @intCast(param_index),
                                .label = full_label,
                                .value = value_text,
                                .can_reset = can_reset,
                                .overridden = overridden,
                                .asset_kind = behaviorParamAssetKind(param.kind),
                                .data_ref = param.kind == .data,
                                .data_schema = if (param.kind == .data) param.schema else "",
                            });
                        }
                        var orphan_index: u32 = @intCast(decl.params.len);
                        for (attach.params) |stored| {
                            if (decl.findParam(stored.name) != null) continue;
                            const value_text = formatBehaviorValue(arena, stored.value) catch continue;
                            try behavior_fields.append(arena, .{
                                .schema_index = schema_index,
                                .field_index = orphan_index,
                                .label = try std.fmt.allocPrint(arena, "{s} (removed)", .{stored.name}),
                                .value = value_text,
                                .can_reset = prefab_ctx == null or prefab_ctx.?.added,
                            });
                            orphan_index += 1;
                        }
                        for (attach.data) |entry_data| {
                            const value_text = formatBehaviorValue(arena, entry_data.value) catch continue;
                            try behavior_fields.append(arena, .{
                                .schema_index = schema_index,
                                .field_index = orphan_index,
                                .label = try std.fmt.allocPrint(arena, "{s} (data)", .{entry_data.name}),
                                .value = value_text,
                                .can_reset = false,
                            });
                            orphan_index += 1;
                        }
                    } else {
                        var field_index: u32 = 0;
                        for (attach.params) |stored| {
                            const value_text = formatBehaviorValue(arena, stored.value) catch continue;
                            try behavior_fields.append(arena, .{
                                .schema_index = schema_index,
                                .field_index = field_index,
                                .label = try std.fmt.allocPrint(arena, "{s} (unresolved)", .{stored.name}),
                                .value = value_text,
                                .can_reset = prefab_ctx == null or prefab_ctx.?.added,
                            });
                            field_index += 1;
                        }
                        for (attach.data) |entry_data| {
                            const value_text = formatBehaviorValue(arena, entry_data.value) catch continue;
                            try behavior_fields.append(arena, .{
                                .schema_index = schema_index,
                                .field_index = field_index,
                                .label = try std.fmt.allocPrint(arena, "{s} (data)", .{entry_data.name}),
                                .value = value_text,
                                .can_reset = false,
                            });
                            field_index += 1;
                        }
                    }
                }
                try component_list.append(arena, .{
                    .schema_index = schema_index,
                    .label = label,
                    .name = entry.name,
                    .removable = prefab_ctx == null,
                    .fields = behavior_fields.items,
                    .reason = reason orelse "",
                });
            }
            inspector_view.components = component_list.items;
            inspector_view.available_components = available_list.items;

            if (prefab_ctx) |ctx| {
                inspector_view.prefab.active = true;
                inspector_view.prefab.asset_name = ctx.asset_name;
                if (ctx.source) |source| {
                    inspector_view.prefab.source_path = source.path;
                    inspector_view.prefab.source_status = switch (source.status) {
                        .ok => "ok",
                        .missing => "missing",
                        .invalid => "invalid",
                    };
                    inspector_view.prefab.diagnostic = source.diagnostic;
                } else {
                    inspector_view.prefab.source_path = "(not in manifest)";
                    inspector_view.prefab.source_status = "missing";
                }
                inspector_view.prefab.is_instance = ctx.is_root;
                inspector_view.prefab.is_child = !ctx.is_root;
                inspector_view.prefab.is_added_child = ctx.added;
                inspector_view.prefab.child_name = inspect_node.name;
                if (self.prefabOverrideFor(ctx)) |override| {
                    inspector_view.prefab.transform_overridden = override.transform != null;
                    inspector_view.prefab.visible_overridden = override.visible != null;
                }
                const summaries = prefab_mod.collectOverrideSummaries(
                    arena,
                    &self.state.document,
                    self.project.prefabs.items,
                    ctx.instance_root_id,
                    ctx.asset_name,
                ) catch &.{};
                var override_rows: std.ArrayList(editor_ui_mod.PrefabOverrideRow) = .empty;
                for (summaries) |summary| {
                    if (!ctx.is_root and summary.kind == .added_child) continue;
                    if (!ctx.is_root and !summary.local_id.eql(ctx.local_id)) continue;
                    var target = PrefabOverrideTarget{
                        .instance_root_id = ctx.instance_root_id,
                        .local_id = summary.local_id,
                        .added = summary.kind == .added_child,
                        .kind = switch (summary.kind) {
                            .transform => .transform,
                            .visible => .visible,
                            .removed => .removed,
                            .component_field => .component_field,
                            .component_removed => .component_removed,
                            .behavior_param => .behavior_param,
                            .behavior_removed => .behavior_removed,
                            .added_child => .added_child,
                        },
                    };
                    if (summary.component_name.len != 0) target.component_name = self.allocator.dupe(u8, summary.component_name) catch &.{};
                    if (summary.field_name.len != 0) target.field_name = self.allocator.dupe(u8, summary.field_name) catch &.{};
                    if (summary.behavior_name.len != 0) target.behavior_name = self.allocator.dupe(u8, summary.behavior_name) catch &.{};
                    if (summary.param_name.len != 0) target.param_name = self.allocator.dupe(u8, summary.param_name) catch &.{};
                    const target_index: u32 = @intCast(self.prefab_override_targets.items.len);
                    self.prefab_override_targets.append(self.allocator, target) catch continue;
                    try override_rows.append(arena, .{
                        .index = target_index,
                        .label = try std.fmt.allocPrint(arena, "{s}: {s}", .{ summary.local_name, summary.label }),
                        .orphan = summary.orphan,
                        .can_revert = true,
                    });
                }
                inspector_view.prefab.overrides = override_rows.items;
                inspector_view.prefab.override_count = @intCast(override_rows.items.len);
            } else {
                inspector_view.prefab.active = true;
            }
        }

        const selected_script = self.scripts.definitionAt(self.selected_script);
        const selected_diagnostic: []const u8 = if (selected_script) |definition| definition.diagnostic else "";
        const selected_source: []const u8 = if (selected_script) |definition|
            definition.source[0..@min(definition.source.len, 120)]
        else
            "";
        const selected_script_name: []const u8 = if (selected_script) |definition| definition.name else "";
        const selected_script_path: []const u8 = if (selected_script) |definition| definition.path else "";
        const reference = self.state.document.reference;

        var tile_view = editor_ui_mod.TileAuthoringView{
            .active_layer = @intCast(@min(self.active_layer_index, @as(usize, std.math.maxInt(u32)))),
            .palette_tile = self.palette_tile,
        };
        if (self.active_tilemap_name) |map_name| {
            if (self.findTilemap(map_name)) |map| {
                tile_view.layer_count = @intCast(@min(map.asset.layers.items.len, @as(usize, std.math.maxInt(u32))));
                var details_buffer: [192]u8 = undefined;
                const details = if (map.asset.layers.items.len > 0 and self.active_layer_index < map.asset.layers.items.len)
                    std.fmt.bufPrint(&details_buffer, "{s} - {s}", .{ map_name, map.asset.layers.items[self.active_layer_index].name }) catch map_name
                else
                    map_name;
                tile_view.details = try arena.dupe(u8, details);
                const layer_rows = try arena.alloc(editor_ui_mod.TileLayerRow, map.asset.layers.items.len);
                for (map.asset.layers.items, 0..) |layer, layer_index| {
                    layer_rows[layer_index] = .{
                        .index = @intCast(layer_index),
                        .name = layer.name,
                        .kind = @tagName(layer.kind),
                        .visible = layer.visible,
                        .locked = layer.locked,
                        .active = layer_index == self.active_layer_index,
                    };
                }
                tile_view.layers = layer_rows;
            }
        }
        if (self.active_tileset_name) |tileset_name| {
            if (self.findTileset(tileset_name)) |tileset| {
                tile_view.tileset_name = tileset.name;
                tile_view.tile_width = tileset.asset.tile_width;
                tile_view.tile_height = tileset.asset.tile_height;
                tile_view.margin = tileset.asset.margin;
                tile_view.spacing = tileset.asset.spacing;
                tile_view.tile_count = tileset.asset.tileCount();
                if (self.activeAutoSetIndex(tileset)) |set_index| {
                    const set = &tileset.asset.auto_sets.items[set_index];
                    tile_view.active_auto_set = set.name;
                    tile_view.auto_slots = set.tiles;
                }
                const set_names = try arena.alloc([]const u8, tileset.asset.auto_sets.items.len);
                for (tileset.asset.auto_sets.items, 0..) |set, set_index| set_names[set_index] = set.name;
                tile_view.auto_set_names = set_names;
                const set_preview_ids = try arena.alloc(u32, tileset.asset.auto_sets.items.len);
                @memset(set_preview_ids, 0);
                tile_view.auto_set_preview_ids = set_preview_ids;
                const preview_count = @min(tileset.asset.tileCount(), 64);
                const preview_ids = try arena.alloc(u32, preview_count);
                if (self.ui_previews) |*previews| {
                    for (0..preview_count) |preview_index| {
                        preview_ids[preview_index] = previews.tileTextureId(@intCast(preview_index + 1)) orelse 0;
                    }
                    for (0..16) |mask_index| {
                        tile_view.mask_preview_ids[mask_index] = previews.maskTextureId(@intCast(mask_index));
                        const tile_id = tile_view.auto_slots[mask_index];
                        tile_view.mask_tile_preview_ids[mask_index] = if (tile_id != 0) previews.tileTextureId(tile_id) orelse 0 else 0;
                    }
                    for (tileset.asset.auto_sets.items, 0..) |set, set_index| {
                        var tile_id = set.tiles[15];
                        if (tile_id == 0) {
                            for (set.tiles) |slot| {
                                if (slot != 0) {
                                    tile_id = slot;
                                    break;
                                }
                            }
                        }
                        set_preview_ids[set_index] = if (tile_id != 0) previews.tileTextureId(tile_id) orelse 0 else 0;
                    }
                } else {
                    @memset(preview_ids, 0);
                }
                tile_view.tile_preview_ids = preview_ids;
            }
        }

        const data_state = try self.buildDataShellState(arena);
        self.ensureAssetCatalog();
        const asset_filter_query = self.assetQuerySlice();
        var visible_asset_count: usize = 0;
        for (self.asset_catalog.items) |*entry| {
            if (self.asset_kind_filter != 0 and @backingInt(entry.kind) != self.asset_kind_filter - 1) continue;
            if (!assetMatchesQuery(entry, asset_filter_query)) continue;
            visible_asset_count += 1;
        }
        const asset_rows = try arena.alloc(editor_ui_mod.AssetRow, visible_asset_count);
        var asset_write: usize = 0;
        for (self.asset_catalog.items, 0..) |*entry, catalog_index| {
            if (self.asset_kind_filter != 0 and @backingInt(entry.kind) != self.asset_kind_filter - 1) continue;
            if (!assetMatchesQuery(entry, asset_filter_query)) continue;
            asset_rows[asset_write] = .{
                .index = @intCast(catalog_index),
                .kind = entry.kind,
                .name = entry.name,
                .path = entry.path,
                .detail = entry.detail,
                .status = entry.status,
                .preview_id = self.assetPreviewId(entry),
                .selected = if (self.selected_asset) |selected| selected == catalog_index else false,
            };
            asset_write += 1;
        }
        var picker_rows: []const editor_ui_mod.AssetRow = &.{};
        var picker_query: []const u8 = "";
        var picker_kind: validation_mod.AssetKind = .mesh;
        if (self.asset_picker) |*picker| {
            picker_kind = picker.kind;
            picker_query = self.pickerQuerySlice();
            var picker_count: usize = 0;
            for (self.asset_catalog.items) |*entry| {
                if (entry.kind != picker.kind) continue;
                if (!assetMatchesQuery(entry, picker_query)) continue;
                picker_count += 1;
            }
            const allocated = try arena.alloc(editor_ui_mod.AssetRow, picker_count);
            var picker_write: usize = 0;
            for (self.asset_catalog.items, 0..) |*entry, catalog_index| {
                if (entry.kind != picker.kind) continue;
                if (!assetMatchesQuery(entry, picker_query)) continue;
                allocated[picker_write] = .{
                    .index = @intCast(catalog_index),
                    .kind = entry.kind,
                    .name = entry.name,
                    .path = entry.path,
                    .detail = entry.detail,
                    .status = entry.status,
                    .preview_id = self.assetPreviewId(entry),
                    .selected = false,
                };
                picker_write += 1;
            }
            picker_rows = allocated;
        }
        var selected_asset_index: i32 = -1;
        var selected_asset_name: []const u8 = "";
        var selected_asset_kind: []const u8 = "";
        var selected_asset_path: []const u8 = "";
        var selected_asset_detail: []const u8 = "";
        var selected_asset_status: validation_mod.AssetStatus = .ok;
        var selected_asset_editable = false;
        var selected_asset_edit_note: []const u8 = "";
        if (self.selected_asset) |index| {
            if (index < self.asset_catalog.items.len) {
                const entry = &self.asset_catalog.items[index];
                selected_asset_index = @intCast(index);
                selected_asset_name = entry.name;
                selected_asset_kind = entry.kind.label();
                selected_asset_path = entry.path;
                selected_asset_detail = entry.detail;
                selected_asset_status = entry.status;
                switch (self.pixelEditResolve(entry)) {
                    .target => selected_asset_editable = true,
                    .reason => |reason| selected_asset_edit_note = reason,
                }
            }
        }
        var validation_rows: []const editor_ui_mod.ValidationRow = &.{};
        var validation_errors: u32 = 0;
        var validation_warnings: u32 = 0;
        if (self.validation_report) |*report| {
            validation_errors = @intCast(report.errorCount());
            validation_warnings = @intCast(report.warningCount());
            const rows = try arena.alloc(editor_ui_mod.ValidationRow, report.issues.len);
            for (report.issues, 0..) |issue, issue_index| {
                rows[issue_index] = .{
                    .index = @intCast(issue_index),
                    .severity = issue.severity,
                    .message = issue.message,
                    .scene_path = issue.scene_path,
                    .node_name = issue.node_name,
                    .field_hint = issue.field_hint,
                };
            }
            validation_rows = rows;
        }

        const active_recovery = self.activeRecovery();
        const safe_area = self.logicalSafeArea();
        return .{
            .project_name = self.project.manifest.name,
            .scene_path = scene_path,
            .status = self.statusSlice(),
            .profiler = self.profile_text[0..self.profile_len],
            .agent_relay = self.state.agent_relay,
            .selection_name = selected_name,
            .playing = self.state.playing,
            .fullscreen = self.state.fullscreen,
            .paused = self.state.playing and self.play.isPaused(),
            .play_speed = self.play.timeScale(),
            .pause_on_script_error = self.pause_on_script_error,
            .dirty = self.state.isDirty() or self.project.dirtyPrefabCount() > 0 or self.project.dirtyDataCount() > 0 or self.project.dirtyLevelAssetCount() > 0 or self.project.manifest_dirty,
            .can_undo = self.state.canUndo(),
            .can_redo = self.state.canRedo(),
            .active_panel = self.state.active_panel,
            .mobile_panel = self.state.mobile_panel,
            .drawer_open = self.state.drawer_open,
            .mobile = self.state.layout == .mobile,
            .safe_area = safe_area,
            .side_dock = if (self.side_dock == .left) .left else .right,
            .left_panel_width = self.left_panel_width,
            .right_panel_width = self.right_panel_width,
            .tool = self.state.tool,
            .gizmo = self.state.gizmo,
            .multi_select = self.state.multi_select,
            .pivot_center = self.state.pivot_center,
            .font_scale = self.font_scale,
            .clipboard_count = if (self.node_clipboard) |*clipboard| @intCast(clipboard.rootCount()) else 0,
            .tree_filter = self.tree_filter[0..self.tree_filter_len],
            .snap_enabled = self.snap_enabled,
            .grid_visible = self.grid_visible,
            .snap_move = self.snap_move,
            .snap_rotate = self.snap_rotate,
            .snap_scale = self.snap_scale,
            .command_palette_open = self.command_palette_open,
            .command_palette_query = self.paletteQuerySlice(),
            .shortcuts_open = self.shortcuts_open,
            .recovery_available = active_recovery != null,
            .recovery_differs = if (active_recovery) |entry| entry.differs_from_saved else false,
            .recovery_scene = if (active_recovery) |entry| entry.scene_path else "",
            .asset_query = asset_filter_query,
            .asset_kind_filter = self.asset_kind_filter,
            .asset_rows = asset_rows,
            .selected_asset = selected_asset_index,
            .selected_asset_name = selected_asset_name,
            .selected_asset_kind = selected_asset_kind,
            .selected_asset_path = selected_asset_path,
            .selected_asset_detail = selected_asset_detail,
            .selected_asset_status = selected_asset_status,
            .selected_asset_editable = selected_asset_editable,
            .selected_asset_edit_note = selected_asset_edit_note,
            .asset_picker_open = self.asset_picker != null,
            .asset_picker_kind = picker_kind,
            .asset_picker_query = picker_query,
            .picker_asset_rows = picker_rows,
            .prefab_editing = self.prefabEditingName(),
            .data_view = data_state.view,
            .data_picker_open = data_state.picker_open,
            .data_picker_schema = data_state.picker_schema,
            .data_picker_query = data_state.picker_query,
            .data_picker_rows = data_state.picker_rows,
            .scenario_rows = data_state.scenario_rows,
            .scenario_selected = @intCast(@min(self.scenario_selected, @as(usize, std.math.maxInt(u32)))),
            .scenario_report = self.scenario_report,
            .scenario_ran = self.scenario_ran,
            .scenario_passed = @intCast(@min(self.scenario_passed, @as(usize, std.math.maxInt(u32)))),
            .scenario_failed = @intCast(@min(self.scenario_failed, @as(usize, std.math.maxInt(u32)))),
            .validation_rows = validation_rows,
            .validation_ran = self.validation_ran,
            .validation_errors = validation_errors,
            .validation_warnings = validation_warnings,
            .node_count = self.state.document.nodes.items.len,
            .script_count = self.scripts.definitions.items.len,
            .nodes = node_rows,
            .definitions = definition_rows,
            .scripts = script_rows,
            .scene_files = scene_rows,
            .selected_script_name = selected_script_name,
            .selected_script_path = selected_script_path,
            .selected_script_diagnostic = selected_diagnostic,
            .selected_script_source = selected_source,
            .typing_status = self.typing_status[0..self.typing_status_len],
            .inspector = inspector_view,
            .reference_path = if (reference) |ref| ref.asset_path else "",
            .reference_visible = if (reference) |ref| ref.visible else false,
            .reference_opacity = if (reference) |ref| ref.opacity else 0.5,
            .tile_authoring = tile_view,
            .level_authoring = try self.buildLevelAuthoringView(arena),
        };
    }

    fn syncEditorShell(self: *Runtime) void {
        if (self.editor_shell) |*shell| {
            const exclusive_screen = self.pixel_editor != null or self.codeEditorIsOpen();
            if (!exclusive_screen) {
                self.syncTilemapUi();
                self.ensureAssetCatalog();
            }
            var arena_state = std.heap.ArenaAllocator.init(self.allocator);
            defer arena_state.deinit();
            const view = self.buildEditorShellView(arena_state.allocator()) catch return;
            shell.sync(view) catch return;
            if (self.font_scale_dirty) {
                // The shell chrome text sizes changed with the new font scale; re-bake the
                // UI font at the resulting sizes (all sizes currently in use).
                self.font_scale_dirty = false;
                self.rebakeUiFont();
            }
            self.updateEditorShellLayout();
            if (self.focus_palette_query_pending and self.command_palette_open) {
                self.focus_palette_query_pending = false;
                _ = shell.focusKey("palette-query");
            }
            if (self.asset_picker) |*picker| {
                if (picker.focus_pending) {
                    picker.focus_pending = false;
                    _ = shell.focusKey("asset-picker-query");
                }
            }
            if (self.data_picker) |*picker| {
                if (picker.focus_pending) {
                    picker.focus_pending = false;
                    _ = shell.focusKey("data-picker-query");
                }
            }
        }
    }

    /// Re-bake the UI font at the pixel sizes currently used by editor chrome text.
    /// There may be multiple font sizes on screen at once, so every distinct size in
    /// use is collected and baked; the runtime UI font provider is then rebuilt from
    /// the re-baked font asset.
    fn rebakeUiFont(self: *Runtime) void {
        if (self.editor_shell) |*shell| {
            var sizes: std.ArrayList(u16) = .empty;
            var query = shell.world.query(.{loomis.ui.components.Text}, .{}) catch {
                return;
            };
            while (query.next()) |item| {
                const text: *const loomis.ui.components.Text = item.values[0];
                const pixel_size = text.pixel_size;
                if (pixel_size > 0) {
                    const clamped: f32 = @max(1.0, @min(256.0, @round(pixel_size)));
                    const size: u16 = @intFromFloat(clamped);
                    sizes.append(self.allocator, size) catch return;
                }
            }
            if (sizes.items.len == 0) return;
            if (self.ui_font_bytes.len == 0) {
                self.setStatus("Font re-bake skipped: no font bytes");
                return;
            }
            var pack = loomis.assets.pack.AssetPack.init(self.allocator);
            defer pack.deinit();
            const options = loomis.assets.font_cook.FontCookOptions{ .pixel_sizes = sizes.items };
            loomis.assets.font_cook.cookFont(&pack, "ui", self.ui_font_bytes, options) catch {
                self.setStatus("Font re-bake failed");
                return;
            };
            const asset = pack.findFont("ui") orelse {
                self.setStatus("Font re-bake missing font data");
                return;
            };
            const new_provider = loomis.ui.text.FontProvider.initCooked(self.allocator, asset) catch {
                self.setStatus("Font re-bake produced invalid font data");
                return;
            };
            // Swap the live provider for the re-baked (cooked) one. Font pointers that
            // captured `&self.ui_fonts` still point at the runtime field.
            if (self.ui_fonts.loaded()) self.ui_fonts.deinit();
            self.ui_fonts = new_provider;
            // Keep the status message from the font scale action; re-baking is an internal
            // step that runs right after it and should not clobber the user-facing status.
        }
    }

    fn updateEditorShellLayout(self: *Runtime) void {
        if (self.editor_shell) |*shell| {
            const logical = self.logicalViewportSize();
            shell.updateLayout(.{
                .width = @floatFromInt(logical[0]),
                .height = @floatFromInt(logical[1]),
            }, &self.ui_fonts, &self.ui_textures);
        }
    }

    fn applyShellCommandWithFlag(self: *Runtime, kind: CommandKind, index: i32, flag: i32, text: []const u8) void {
        const values: [8]f64 = @splat(0);
        self.applyCommand(kind, index, flag, values, text);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn applyShellCommand(self: *Runtime, kind: CommandKind, index: i32) void {
        self.applyShellCommandWithFlag(kind, index, 0, "");
    }

    fn applyShellResize(self: *Runtime, panel: editor_ui_mod.SplitPanel, delta: f32) void {
        const logical = self.logicalViewportSize();
        const logical_width: f32 = @floatFromInt(logical[0]);
        const min_scene: f32 = 160.0;
        const min_side: f32 = 220.0;
        const min_viewport: f32 = 120.0;
        switch (panel) {
            .scene => {
                const max_scene = @max(min_scene, logical_width - self.right_panel_width - min_viewport);
                self.left_panel_width = std.math.clamp(self.left_panel_width + delta, min_scene, max_scene);
            },
            .side => {
                const signed_delta = if (self.side_dock == .right) -delta else delta;
                const max_side = @max(min_side, logical_width - self.left_panel_width - min_viewport);
                self.right_panel_width = std.math.clamp(self.right_panel_width + signed_delta, min_side, max_side);
            },
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn snapValue(self: *const Runtime, value: f32, step: f32) f32 {
        if (!self.snap_enabled) return value;
        return snapScalar(value, step);
    }

    fn snappingActive(self: *const Runtime) bool {
        if (!self.snap_enabled) return false;
        return (self.pointer_modifiers & loomis.ui.input.modifier_alt) == 0;
    }

    fn setSnapIncrement(self: *Runtime, kind: u8, raw: []const u8) void {
        const parsed = std.fmt.parseFloat(f64, std.mem.trim(u8, raw, " \t\r\n")) catch {
            self.setStatusFmt("Invalid snap increment: {s}", .{raw});
            return;
        };
        if (!std.math.isFinite(parsed) or parsed <= 0.0) {
            self.setStatusFmt("Invalid snap increment: {s}", .{raw});
            return;
        }
        const value: f32 = @floatCast(std.math.clamp(parsed, 0.0001, 1000000.0));
        switch (kind) {
            0 => {
                self.snap_move = value;
                self.setStatusFmt("Move snap step: {d:.3}", .{value});
            },
            1 => {
                self.snap_rotate = value;
                self.setStatusFmt("Rotate snap step: {d:.3}", .{value});
            },
            2 => {
                self.snap_scale = value;
                self.setStatusFmt("Scale snap step: {d:.3}", .{value});
            },
            else => return,
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn setFontScale(self: *Runtime, raw: f32) void {
        const min_font_scale: f32 = 0.5;
        const max_font_scale: f32 = 2.0;
        if (!std.math.isFinite(raw)) {
            self.setStatus("Invalid font scale");
            return;
        }
        const value: f32 = @max(min_font_scale, @min(max_font_scale, raw));
        if (value == self.font_scale) {
            self.setStatusFmt("Font scale: {d}", .{value});
            return;
        }
        self.font_scale = value;
        self.setStatusFmt("Font scale: {d}", .{value});
        self.font_scale_dirty = true;
        self.redraw_requested = true;
    }

    fn paletteQuerySlice(self: *Runtime) []const u8 {
        if (self.command_palette_open) {
            if (self.editor_shell) |*shell| {
                if (shell.keys.get("palette-query")) |entity| {
                    if (shell.input.edit) |*edit| {
                        if (edit.entity.eql(entity)) return edit.bufferSlice();
                    }
                }
            }
        }
        return self.palette_query[0..self.palette_query_len];
    }

    fn storePaletteQuery(self: *Runtime, text: []const u8) void {
        const length = @min(text.len, self.palette_query.len - 1);
        @memset(&self.palette_query, 0);
        @memcpy(self.palette_query[0..length], text[0..length]);
        self.palette_query_len = length;
    }

    fn setPaletteQuery(self: *Runtime, text: []const u8) void {
        self.storePaletteQuery(text);
        if (self.editor_shell) |*shell| {
            if (shell.keys.get("palette-query")) |entity| {
                if (shell.input.edit) |*edit| {
                    if (edit.entity.eql(entity)) {
                        const length = @min(text.len, edit.buffer.len - 1);
                        @memset(&edit.buffer, 0);
                        @memcpy(edit.buffer[0..length], text[0..length]);
                        edit.len = length;
                        edit.caret = length;
                        edit.anchor = null;
                        edit.dirty = false;
                    }
                }
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn closeOverlayInput(self: *Runtime) void {
        if (self.editor_shell) |*shell| shell.cancelTextInput();
    }

    fn openCommandPalette(self: *Runtime) void {
        self.command_palette_open = true;
        self.shortcuts_open = false;
        self.palette_query_len = 0;
        @memset(&self.palette_query, 0);
        self.focus_palette_query_pending = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus("Command palette opened");
    }

    fn closeCommandPalette(self: *Runtime) void {
        self.closeOverlayInput();
        self.command_palette_open = false;
        self.focus_palette_query_pending = false;
        self.palette_query_len = 0;
        @memset(&self.palette_query, 0);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn toggleCommandPalette(self: *Runtime) void {
        if (self.command_palette_open) {
            self.closeCommandPalette();
            self.setStatus("Command palette closed");
        } else {
            self.openCommandPalette();
        }
    }

    fn openShortcuts(self: *Runtime) void {
        self.closeOverlayInput();
        self.command_palette_open = false;
        self.focus_palette_query_pending = false;
        self.shortcuts_open = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus("Shortcut reference opened");
    }

    fn closeShortcuts(self: *Runtime) void {
        self.closeOverlayInput();
        self.shortcuts_open = false;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn toggleShortcuts(self: *Runtime) void {
        if (self.shortcuts_open) {
            self.closeShortcuts();
            self.setStatus("Shortcut reference closed");
        } else {
            self.openShortcuts();
        }
    }

    fn runPaletteCommand(self: *Runtime, command: editor_ui_mod.PaletteCommand) void {
        self.closeCommandPalette();
        switch (command) {
            .undo => self.applyShellCommand(.undo, 0),
            .redo => self.applyShellCommand(.redo, 0),
            .save => self.applyShellCommand(.save, 0),
            .save_all => self.applyShellCommand(.save_all, 0),
            .add_cube => self.applyShellCommand(.add_node, 0),
            .duplicate_node => self.applyShellCommand(.duplicate_node, 0),
            .remove_node => self.applyShellCommand(.remove_node, 0),
            .copy_nodes => self.applyShellCommand(.copy_nodes, 0),
            .cut_nodes => self.applyShellCommand(.cut_nodes, 0),
            .paste_nodes => self.applyShellCommand(.paste_nodes, 0),
            .toggle_snap => self.applyShellCommand(.toggle_snap, 0),
            .toggle_grid => self.applyShellCommand(.toggle_grid, 0),
            .toggle_multi_select => self.applyShellCommand(.toggle_multi_select, 0),
            .toggle_pivot_center => self.applyShellCommand(.toggle_pivot_center, 0),
            .reset_camera => self.applyShellCommand(.reset_camera, 0),
            .toggle_play => self.applyShellCommand(.toggle_play, 0),
            .play_here => self.applyShellCommand(.play_here, 0),
            .save_recovery => self.saveRecoveryNow(),
            .restore_recovery => self.restoreRecovery(),
            .discard_recovery => self.discardRecovery(),
            .toggle_shortcuts => self.openShortcuts(),
        }
    }

    fn shellTextNeedsLiveFilter(self: *Runtime) bool {
        if (self.command_palette_open) return true;
        if (self.asset_picker != null) return true;
        if (self.editor_shell) |*shell| {
            if (shell.input.edit) |*edit| {
                if (shell.keys.get("asset-search")) |entity| {
                    if (edit.entity.eql(entity)) return true;
                }
            }
        }
        return false;
    }

    fn handleGlobalShortcut(self: *Runtime, key: c_int, modifiers: c_int) bool {
        if (self.activeTextInput() != null) return false;
        const primary = (modifiers & (loomis.ui.input.modifier_ctrl | loomis.ui.input.modifier_gui)) != 0;
        const shift = (modifiers & loomis.ui.input.modifier_shift) != 0;
        if (key == loomis.ui.input.key_delete) {
            if (self.state.playing) return false;
            self.applyShellCommand(.remove_node, 0);
            return true;
        }
        if (!primary or key < loomis.ui.input.key_letter_base or key >= loomis.ui.input.key_letter_base + 26) return false;
        const letter: u8 = @intCast('A' + (key - loomis.ui.input.key_letter_base));
        switch (letter) {
            'P', 'K' => {
                if (shift) return false;
                if (self.command_palette_open) {
                    self.closeCommandPalette();
                    self.setStatus("Command palette closed");
                } else {
                    self.openCommandPalette();
                }
                return true;
            },
            'Z' => {
                if (self.state.playing) return false;
                self.applyShellCommand(if (shift) .redo else .undo, 0);
                return true;
            },
            'Y' => {
                if (self.state.playing) return false;
                self.applyShellCommand(.redo, 0);
                return true;
            },
            'S' => {
                self.applyShellCommand(if (shift) .save_all else .save, 0);
                return true;
            },
            'D' => {
                if (self.state.playing) return false;
                self.applyShellCommand(.duplicate_node, 0);
                return true;
            },
            'C' => {
                if (self.state.playing) return false;
                self.applyShellCommand(.copy_nodes, 0);
                return true;
            },
            'X' => {
                if (self.state.playing) return false;
                self.applyShellCommand(.cut_nodes, 0);
                return true;
            },
            'V' => {
                if (self.state.playing) return false;
                self.applyShellCommand(.paste_nodes, 0);
                return true;
            },
            else => {},
        }
        return false;
    }

    const PrefabTarget = struct {
        instance_root_id: Id,
        local_id: Id,
        added: bool,
        is_root: bool,
        asset_name: []const u8,
    };

    fn currentPrefabTarget(self: *Runtime) ?PrefabTarget {
        if (self.state.playing) return null;
        if (self.prefab_selection) |selection| {
            const selected_id = self.state.selection orelse return null;
            if (!selected_id.eql(selection.instance_root_id)) return null;
            const instance_node = self.state.document.findNodeConst(selection.instance_root_id) orelse return null;
            if (instance_node.kind != .prefab_instance) return null;
            const asset_name = instance_node.prefab_asset orelse return null;
            return .{
                .instance_root_id = selection.instance_root_id,
                .local_id = selection.local_id,
                .added = selection.added,
                .is_root = false,
                .asset_name = asset_name,
            };
        }
        const doc_node = self.state.selectedNode() orelse return null;
        if (doc_node.kind != .prefab_instance) return null;
        const asset_name = doc_node.prefab_asset orelse return null;
        const source = self.project.findPrefabConst(asset_name);
        const root_local = if (source) |entry|
            if (entry.status == .ok) blk: {
                if (prefab_mod.sourceRootNode(&entry.document)) |root| break :blk root.id;
                break :blk doc_node.id;
            } else doc_node.id
        else
            doc_node.id;
        return .{
            .instance_root_id = doc_node.id,
            .local_id = root_local,
            .added = false,
            .is_root = true,
            .asset_name = asset_name,
        };
    }

    fn currentPrefabChildTarget(self: *Runtime) ?PrefabTarget {
        const target = self.currentPrefabTarget() orelse return null;
        if (target.is_root) return null;
        return target;
    }

    fn prefabBegin(self: *Runtime) ?[]u8 {
        return prefab_mod.encodeDocument(self.allocator, &self.state.document.prefabs) catch |err| {
            self.setStatusFmt("prefab encode failed: {s}", .{@errorName(err)});
            return null;
        };
    }

    fn prefabCommit(self: *Runtime, before: []u8, label: []const u8) bool {
        defer self.allocator.free(before);
        const after = prefab_mod.encodeDocument(self.allocator, &self.state.document.prefabs) catch |err| {
            self.setStatusFmt("prefab encode failed: {s}", .{@errorName(err)});
            return false;
        };
        defer self.allocator.free(after);
        if (std.mem.eql(u8, before, after)) return false;
        const changed = self.state.recordPrefabEdit(label, before, after) catch |err| {
            self.setStatusFmt("prefab edit failed: {s}", .{@errorName(err)});
            return false;
        };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
        return changed;
    }

    fn ensurePrefabInstanceData(self: *Runtime, target: PrefabTarget) bool {
        self.state.document.prefabs.setAssetName(target.instance_root_id, target.asset_name) catch |err| {
            self.setStatusFmt("prefab instance data failed: {s}", .{@errorName(err)});
            return false;
        };
        return true;
    }

    fn resolvedPrefabChildTransform(self: *Runtime, target: PrefabTarget) ?model.Transform {
        const instance_node = self.state.document.findNodeConst(target.instance_root_id) orelse return null;
        var local = model.Transform{};
        if (target.added) {
            const added = self.state.document.prefabs.findAddedNodeConst(target.instance_root_id, target.local_id) orelse return null;
            local = added.transform;
        } else {
            const source = self.project.findPrefabConst(target.asset_name) orelse return null;
            if (source.status != .ok) return null;
            const source_node = source.document.findNodeConst(target.local_id) orelse return null;
            local = source_node.transform;
            if (self.state.document.prefabs.findOverrideConst(target.instance_root_id, target.local_id)) |override| {
                if (override.transform) |override_transform| local = override_transform;
            }
        }
        const effective = self.prefabEffectivePlacement(instance_node);
        return prefab_mod.composeTransform(effective, local);
    }

    fn setPrefabChildTransform(self: *Runtime, target: PrefabTarget, world: model.Transform) bool {
        const instance_node = self.state.document.findNodeConst(target.instance_root_id) orelse return false;
        if (instance_node.locked) {
            self.setStatus("Prefab instance is locked");
            return false;
        }
        const effective = self.prefabEffectivePlacement(instance_node);
        const local = prefab_mod.composeTransform(prefab_mod.inverseTransform(effective), world);
        const before = self.prefabBegin() orelse return false;
        if (target.added) {
            _ = self.state.document.prefabs.setAddedNodeTransform(target.instance_root_id, target.local_id, local) catch {
                self.allocator.free(before);
                return false;
            };
        } else {
            if (!self.ensurePrefabInstanceData(target)) {
                self.allocator.free(before);
                return false;
            }
            self.state.document.prefabs.setTransformOverride(target.instance_root_id, target.local_id, local) catch |err| {
                self.allocator.free(before);
                self.setStatusFmt("prefab transform override failed: {s}", .{@errorName(err)});
                return false;
            };
        }
        const changed = self.prefabCommit(before, "Edit prefab transform");
        if (changed) self.setStatus("Updated prefab child transform");
        return changed;
    }

    fn resetPrefabChildTransform(self: *Runtime, target: PrefabTarget) bool {
        const before = self.prefabBegin() orelse return false;
        if (target.added) {
            _ = self.state.document.prefabs.setAddedNodeTransform(target.instance_root_id, target.local_id, .{}) catch {
                self.allocator.free(before);
                return false;
            };
        } else {
            self.state.document.prefabs.setTransformOverride(target.instance_root_id, target.local_id, null) catch {
                self.allocator.free(before);
                return false;
            };
        }
        if (self.prefabCommit(before, "Reset prefab transform")) {
            self.setStatus("Reset prefab child transform");
            return true;
        }
        return false;
    }

    fn setPrefabChildVisible(self: *Runtime, target: PrefabTarget, visible: bool) bool {
        const before = self.prefabBegin() orelse return false;
        if (target.added) {
            _ = self.state.document.prefabs.setAddedNodeVisible(target.instance_root_id, target.local_id, visible) catch {
                self.allocator.free(before);
                return false;
            };
        } else {
            if (!self.ensurePrefabInstanceData(target)) {
                self.allocator.free(before);
                return false;
            }
            self.state.document.prefabs.setVisibleOverride(target.instance_root_id, target.local_id, visible) catch {
                self.allocator.free(before);
                return false;
            };
        }
        if (self.prefabCommit(before, "Toggle prefab visibility")) {
            self.setStatus(if (visible) "Prefab child visible" else "Prefab child hidden");
            return true;
        }
        return false;
    }

    fn setPrefabComponentField(self: *Runtime, target: PrefabTarget, spec: *const component_schema.ComponentSpec, field: *const component_schema.FieldSpec, value: ecs.Value) bool {
        const before = self.prefabBegin() orelse return false;
        if (target.added) {
            _ = self.state.document.prefabs.setAddedNodeField(target.instance_root_id, target.local_id, spec.name, field.name, value) catch {
                self.allocator.free(before);
                return false;
            };
        } else {
            if (!self.ensurePrefabInstanceData(target)) {
                self.allocator.free(before);
                return false;
            }
            self.state.document.prefabs.setComponentFieldOverride(target.instance_root_id, target.local_id, spec.name, field.name, value) catch |err| {
                self.allocator.free(before);
                self.setStatusFmt("prefab field override failed: {s}", .{@errorName(err)});
                return false;
            };
        }
        const changed = self.prefabCommit(before, "Edit prefab field");
        if (changed) self.setStatusFmt("Updated prefab {s}.{s}", .{ spec.label, field.label });
        return changed;
    }

    fn clearPrefabComponentField(self: *Runtime, target: PrefabTarget, spec: *const component_schema.ComponentSpec, field: *const component_schema.FieldSpec) bool {
        const before = self.prefabBegin() orelse return false;
        if (target.added) {
            _ = self.state.document.prefabs.clearAddedNodeField(target.instance_root_id, target.local_id, spec.name, field.name) catch {
                self.allocator.free(before);
                return false;
            };
        } else {
            _ = self.state.document.prefabs.clearComponentFieldOverride(target.instance_root_id, target.local_id, spec.name, field.name) catch {
                self.allocator.free(before);
                return false;
            };
        }
        if (self.prefabCommit(before, "Revert prefab field")) {
            self.setStatusFmt("Reset prefab {s}.{s}", .{ spec.label, field.label });
            return true;
        }
        return false;
    }

    fn setPrefabBehaviorParam(self: *Runtime, target: PrefabTarget, behavior_name: []const u8, param_name: []const u8, value: ?ecs.Value) bool {
        const before = self.prefabBegin() orelse return false;
        if (target.added) {
            _ = self.state.document.prefabs.setAddedNodeBehaviorParam(target.instance_root_id, target.local_id, behavior_name, param_name, value) catch {
                self.allocator.free(before);
                return false;
            };
        } else {
            if (value == null) {
                _ = self.state.document.prefabs.clearBehaviorParamOverride(target.instance_root_id, target.local_id, behavior_name, param_name) catch {
                    self.allocator.free(before);
                    return false;
                };
            } else {
                if (!self.ensurePrefabInstanceData(target)) {
                    self.allocator.free(before);
                    return false;
                }
                self.state.document.prefabs.setBehaviorParamOverride(target.instance_root_id, target.local_id, behavior_name, param_name, value.?) catch |err| {
                    self.allocator.free(before);
                    self.setStatusFmt("prefab behavior override failed: {s}", .{@errorName(err)});
                    return false;
                };
            }
        }
        const label = if (value == null) "Revert prefab behavior parameter" else "Edit prefab behavior parameter";
        const changed = self.prefabCommit(before, label);
        if (changed) {
            if (value == null) {
                self.setStatusFmt("Reset prefab {s}.{s}", .{ behavior_name, param_name });
            } else {
                self.setStatusFmt("Updated prefab {s}.{s}", .{ behavior_name, param_name });
            }
        }
        return changed;
    }

    fn selectPrefabRow(self: *Runtime, index: u32) void {
        if (index >= self.prefab_tree_targets.items.len) return;
        const target = self.prefab_tree_targets.items[index];
        const root = self.state.document.findNodeConst(target.instance_root_id) orelse return;
        if (root.kind != .prefab_instance) return;
        if (!self.state.selectNode(target.instance_root_id)) return;
        self.prefab_selection = .{
            .instance_root_id = target.instance_root_id,
            .local_id = target.local_id,
            .added = target.added,
        };
        self.play_selection = null;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus("Selected prefab child");
    }

    fn setPrefabPromoteName(self: *Runtime, text: []const u8) void {
        const length = @min(text.len, self.prefab_promote_name.len - 1);
        @memset(&self.prefab_promote_name, 0);
        @memcpy(self.prefab_promote_name[0..length], text[0..length]);
        self.prefab_promote_name_len = length;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn sanitizePrefabName(self: *Runtime) ?[]u8 {
        var raw: []const u8 = if (self.prefab_promote_name_len > 0)
            self.prefab_promote_name[0..self.prefab_promote_name_len]
        else if (self.state.selectedNode()) |node|
            node.name
        else
            "prefab";
        raw = std.mem.trim(u8, raw, " \t\r\n");
        var buffer: [64]u8 = undefined;
        var length: usize = 0;
        for (raw) |char| {
            if (length >= buffer.len) break;
            if (std.ascii.isAlphanumeric(char) or char == '_' or char == '-') {
                buffer[length] = std.ascii.toLower(char);
            } else {
                buffer[length] = '_';
            }
            length += 1;
        }
        if (length == 0) {
            @memcpy(buffer[0..6], "prefab");
            length = 6;
        }
        const name = buffer[0..length];
        if (self.project.findPrefabConst(name) != null) {
            self.setStatusFmt("Prefab already exists: {s}", .{name});
            return null;
        }
        return self.allocator.dupe(u8, name) catch null;
    }

    fn restoreCurrentDocument(self: *Runtime, bytes: []const u8) void {
        self.state.loadBytes(bytes, self.definitions) catch {};
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn promoteSelectedToPrefab(self: *Runtime) void {
        if (self.prefab_selection != null) {
            self.setStatus("Select the prefab instance node rather than a prefab child");
            return;
        }
        const selected_id = self.state.selection orelse {
            self.setStatus("Select a node to promote to a prefab");
            return;
        };
        const selected = self.state.document.findNodeConst(selected_id) orelse return;
        if (selected.kind == .prefab_instance) {
            self.setStatus("Select an ordinary node subtree to promote; prefab instances can be placed from Assets");
            return;
        }
        if (selected.locked) {
            self.setStatus("Node is locked");
            return;
        }
        const name = self.sanitizePrefabName() orelse return;
        defer self.allocator.free(name);
        const path = std.fmt.allocPrint(self.allocator, "prefabs/{s}.lprefab", .{name}) catch return;
        defer self.allocator.free(path);
        const before = self.state.encode(self.definitions) catch |err| {
            self.setStatusFmt("prefab promote encode failed: {s}", .{@errorName(err)});
            return;
        };
        var source = prefab_mod.Source.init(self.allocator, name, path) catch {
            self.allocator.free(before);
            self.setStatus("prefab promote failed: OutOfMemory");
            return;
        };
        var source_added = false;
        defer if (!source_added) source.deinit(self.allocator);
        source.document.setName(name) catch {
            self.allocator.free(before);
            self.setStatus("prefab promote failed: OutOfMemory");
            return;
        };
        const placement = selected.transform;
        const inverse_placement = prefab_mod.inverseTransform(placement);
        var root_copied = false;
        const nodes = self.state.document.nodes.items;
        for (nodes) |node| {
            if (!self.state.document.isInSubtree(node.id, selected_id)) continue;
            if (!node.id.eql(selected_id)) continue;
            var local = node;
            local.parent = null;
            local.transform = .{};
            local.prefab_asset = null;
            local.locked = false;
            source.document.insertNode(source.document.nodes.items.len, local) catch {
                self.allocator.free(before);
                self.setStatus("prefab promote failed");
                return;
            };
            if (node.kind == .model_instance) {
                if (node.model_instance) |instance_id| {
                    if (source.document.models.findInstanceConst(instance_id) == null and self.state.document.models.findInstanceConst(instance_id) != null) {
                        source.document.models.cloneInstanceFrom(&self.state.document.models, instance_id, instance_id) catch {};
                    }
                }
            }
            if (node.kind == .prefab_instance) {
                source.document.prefabs.cloneInstanceFrom(&self.state.document.prefabs, node.id) catch {};
            }
            root_copied = true;
            break;
        }
        if (!root_copied) {
            self.allocator.free(before);
            self.setStatus("prefab promote failed: root node missing");
            return;
        }
        for (nodes) |node| {
            if (node.id.eql(selected_id)) continue;
            if (!self.state.document.isInSubtree(node.id, selected_id)) continue;
            var local = node;
            local.transform = prefab_mod.composeTransform(inverse_placement, node.transform);
            local.prefab_asset = if (node.kind == .prefab_instance) node.prefab_asset else null;
            source.document.insertNode(source.document.nodes.items.len, local) catch {
                self.allocator.free(before);
                self.setStatus("prefab promote failed");
                return;
            };
            if (node.kind == .model_instance) {
                if (node.model_instance) |instance_id| {
                    if (source.document.models.findInstanceConst(instance_id) == null and self.state.document.models.findInstanceConst(instance_id) != null) {
                        source.document.models.cloneInstanceFrom(&self.state.document.models, instance_id, instance_id) catch {};
                    }
                }
            }
            if (node.kind == .prefab_instance) {
                source.document.prefabs.cloneInstanceFrom(&self.state.document.prefabs, node.id) catch {};
            }
        }
        source.dirty = true;
        _ = self.project.addPrefabSource(source) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("prefab promote failed: {s}", .{@errorName(err)});
            return;
        };
        source_added = true;
        self.asset_catalog_dirty = true;
        const root_index = self.state.document.nodeIndex(selected_id) orelse 0;
        const root_parent = selected.parent;
        const root_name = selected.name;
        const root_locked = selected.locked;
        _ = self.state.document.removeNode(selected_id);
        const instance_node = scene_document.SceneNode{
            .id = selected_id,
            .parent = root_parent,
            .name = root_name,
            .kind = .prefab_instance,
            .visible = true,
            .locked = root_locked,
            .transform = placement,
            .prefab_asset = name,
        };
        self.state.document.insertNode(@min(root_index, self.state.document.nodes.items.len), instance_node) catch {
            self.allocator.free(before);
            self.restoreCurrentDocument(before);
            self.setStatus("prefab promote failed: insert instance");
            return;
        };
        const after = self.state.encode(self.definitions) catch {
            self.restoreCurrentDocument(before);
            self.allocator.free(before);
            self.setStatus("prefab promote failed: encode result");
            return;
        };
        _ = self.state.recordDocumentEdit(self.definitions, "Promote to prefab", before, after) catch {
            self.restoreCurrentDocument(before);
        };
        self.allocator.free(after);
        self.allocator.free(before);
        self.prefab_selection = null;
        self.prefab_promote_name_len = 0;
        @memset(&self.prefab_promote_name, 0);
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        _ = self.validateProjectInternal(false);
        self.setStatusFmt("Promoted subtree to prefab {s}", .{name});
    }

    fn prefabNameForEdit(self: *Runtime) ?[]const u8 {
        if (self.state.active_panel == .assets) {
            if (self.selected_asset) |index| {
                if (index < self.asset_catalog.items.len) {
                    const entry = &self.asset_catalog.items[index];
                    if (entry.kind == .prefab) return entry.name;
                }
            }
        }
        if (self.currentPrefabTarget()) |target| return target.asset_name;
        if (self.state.selectedNode()) |node| {
            if (node.prefab_asset) |asset| return asset;
        }
        if (self.selected_asset) |index| {
            if (index < self.asset_catalog.items.len) {
                const entry = &self.asset_catalog.items[index];
                if (entry.kind == .prefab) return entry.name;
            }
        }
        return null;
    }

    fn editPrefabSource(self: *Runtime) void {
        if (self.prefab_edit) |edit| {
            self.setStatusFmt("Already editing prefab source {s}", .{edit.name});
            return;
        }
        if (self.state.playing) {
            self.setStatus("Stop play before editing prefab source");
            return;
        }
        const raw_name = self.prefabNameForEdit() orelse {
            self.setStatus("Select a prefab instance or prefab asset to edit its source");
            return;
        };
        const name = self.allocator.dupe(u8, raw_name) catch return;
        defer self.allocator.free(name);
        const source = self.project.findPrefabConst(name) orelse {
            self.setStatusFmt("Prefab source {s} is missing", .{name});
            return;
        };
        if (source.status != .ok) {
            self.setStatusFmt("Prefab source {s} is {s}", .{ name, if (source.status == .missing) "missing" else "malformed" });
            return;
        }
        self.flushStateToSession() catch |err| {
            self.setStatusFmt("prefab edit flush failed: {s}", .{@errorName(err)});
            return;
        };
        const bytes = scene_document.encode(self.allocator, &source.document, self.definitions) catch |err| {
            self.setStatusFmt("prefab source encode failed: {s}", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(bytes);
        const previous_panel = self.state.active_panel;
        const previous_mobile_panel = self.state.mobile_panel;
        const previous_tool = self.state.tool;
        const previous_gizmo = self.state.gizmo;
        self.state.loadBytes(bytes, self.definitions) catch |err| {
            self.setStatusFmt("prefab source load failed: {s}", .{@errorName(err)});
            return;
        };
        self.state.active_panel = previous_panel;
        self.state.mobile_panel = previous_mobile_panel;
        self.state.tool = previous_tool;
        self.state.gizmo = previous_gizmo;
        self.prefab_edit = .{ .name = self.allocator.dupe(u8, name) catch return };
        self.prefab_selection = null;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Editing prefab source: {s}", .{name});
    }

    fn finishPrefabEdit(self: *Runtime) void {
        const edit = self.prefab_edit orelse return;
        const name = self.allocator.dupe(u8, edit.name) catch return;
        defer self.allocator.free(name);
        if (self.state.isDirty() and !self.commitPrefabEditState()) return;
        self.allocator.free(edit.name);
        self.prefab_edit = null;
        self.prefab_selection = null;
        const active = self.project.active_scene;
        const bytes = self.project.encodeScene(active) catch |err| {
            self.setStatusFmt("scene reload failed: {s}", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(bytes);
        const previous_panel = self.state.active_panel;
        const previous_mobile_panel = self.state.mobile_panel;
        const previous_tool = self.state.tool;
        const previous_gizmo = self.state.gizmo;
        self.state.loadBytes(bytes, self.definitions) catch |err| {
            self.setStatusFmt("scene reload failed: {s}", .{@errorName(err)});
            return;
        };
        self.state.active_panel = previous_panel;
        self.state.mobile_panel = previous_mobile_panel;
        self.state.tool = previous_tool;
        self.state.gizmo = previous_gizmo;
        self.camera_manual_override = false;
        self.authored_camera_valid = false;
        self.last_preview_camera = null;
        self.selectInitialCamera();
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.asset_catalog_dirty = true;
        self.redraw_requested = true;
        _ = self.validateProjectInternal(false);
        self.setStatusFmt("Finished prefab {s}; instances updated", .{name});
    }

    fn revertPrefabInstance(self: *Runtime) void {
        const doc_node = self.state.selectedNode() orelse return;
        if (doc_node.kind != .prefab_instance) return;
        if (self.prefab_selection != null) {
            self.revertPrefabChild();
            return;
        }
        const before = self.prefabBegin() orelse return;
        const changed = self.state.document.prefabs.clearInstanceData(doc_node.id);
        if (!changed) {
            self.allocator.free(before);
            self.setStatus("Prefab instance has no overrides to revert");
            return;
        }
        if (self.prefabCommit(before, "Revert prefab overrides")) {
            self.setStatusFmt("Reverted prefab instance {s}", .{doc_node.name});
        }
    }

    fn applyPrefabInstance(self: *Runtime) void {
        const target = self.currentPrefabTarget() orelse return;
        if (!target.is_root) {
            self.applyPrefabChild();
            return;
        }
        const source = self.project.findPrefab(target.asset_name) orelse {
            self.setStatusFmt("Prefab source {s} is missing", .{target.asset_name});
            return;
        };
        if (source.status != .ok) {
            self.setStatusFmt("Prefab source {s} is {s}", .{ target.asset_name, if (source.status == .missing) "missing" else "malformed" });
            return;
        }
        const before = self.prefabBegin() orelse return;
        const applied = prefab_mod.applyOverridesToSource(&source.document, &self.state.document.prefabs, target.instance_root_id, null) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("Apply to prefab failed: {s}", .{@errorName(err)});
            return;
        };
        if (applied == 0) {
            self.allocator.free(before);
            self.setStatus("No applicable overrides to apply to prefab");
            return;
        }
        source.dirty = true;
        self.asset_catalog_dirty = true;
        if (self.prefabCommit(before, "Apply overrides to prefab")) {
            _ = self.validateProjectInternal(false);
            self.setStatusFmt("Applied {d} override(s) to prefab {s}", .{ applied, target.asset_name });
        }
    }

    fn revertPrefabChild(self: *Runtime) void {
        const target = self.currentPrefabChildTarget() orelse return;
        if (target.added) {
            self.setStatus("Added children are local; use Delete Child to remove them");
            return;
        }
        const before = self.prefabBegin() orelse return;
        const cleared = self.state.document.prefabs.clearNodeOverride(target.instance_root_id, target.local_id);
        if (!cleared) {
            self.allocator.free(before);
            self.setStatus("Prefab child has no overrides to revert");
            return;
        }
        if (self.prefabCommit(before, "Revert prefab child overrides")) {
            self.setStatus("Reverted prefab child overrides");
        }
    }

    fn applyPrefabChild(self: *Runtime) void {
        const target = self.currentPrefabChildTarget() orelse return;
        if (target.added) {
            self.setStatus("Apply Node is unavailable for added children; edit the prefab source to add them");
            return;
        }
        const source = self.project.findPrefab(target.asset_name) orelse {
            self.setStatusFmt("Prefab source {s} is missing", .{target.asset_name});
            return;
        };
        if (source.status != .ok) {
            self.setStatusFmt("Prefab source {s} is {s}", .{ target.asset_name, if (source.status == .missing) "missing" else "malformed" });
            return;
        }
        const before = self.prefabBegin() orelse return;
        const applied = prefab_mod.applyOverridesToSource(&source.document, &self.state.document.prefabs, target.instance_root_id, target.local_id) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("Apply node to prefab failed: {s}", .{@errorName(err)});
            return;
        };
        if (applied == 0) {
            self.allocator.free(before);
            self.setStatus("No applicable node override (or the override is orphaned)");
            return;
        }
        source.dirty = true;
        self.asset_catalog_dirty = true;
        if (self.prefabCommit(before, "Apply node overrides to prefab")) {
            _ = self.validateProjectInternal(false);
            self.setStatusFmt("Applied node override to prefab {s}", .{target.asset_name});
        }
    }

    fn removePrefabChild(self: *Runtime) void {
        const target = self.currentPrefabChildTarget() orelse return;
        const before = self.prefabBegin() orelse return;
        if (target.added) {
            const removed = self.state.document.prefabs.removeAddedNode(target.instance_root_id, target.local_id) catch {
                self.allocator.free(before);
                return;
            };
            if (!removed) {
                self.allocator.free(before);
                return;
            }
            if (self.prefabCommit(before, "Delete added prefab child")) {
                self.prefab_selection = null;
                if (self.state.selection) |root_id| _ = self.state.selectNode(root_id);
                self.setStatus("Deleted added prefab child");
            }
            return;
        }
        if (!self.ensurePrefabInstanceData(target)) {
            self.allocator.free(before);
            return;
        }
        self.state.document.prefabs.setRemovedOverride(target.instance_root_id, target.local_id, true) catch {
            self.allocator.free(before);
            return;
        };
        if (self.prefabCommit(before, "Remove prefab child from instance")) {
            self.prefab_selection = null;
            if (self.state.selection) |root_id| _ = self.state.selectNode(root_id);
            self.setStatus("Removed node from prefab instance; revert the override to restore");
        }
    }

    fn addPrefabChild(self: *Runtime) void {
        const target = self.currentPrefabTarget() orelse return;
        if (!target.is_root and target.added) {
            self.setStatus("Select the prefab instance root to add a child");
            return;
        }
        var local_id: Id = Id.zero;
        var attempts: usize = 0;
        while (attempts < 1024) : (attempts += 1) {
            local_id = Id.fromWords(0xED17ADD0, self.next_node_id);
            self.next_node_id += 1;
            if (self.state.document.prefabs.findAddedNodeConst(target.instance_root_id, local_id) != null) continue;
            if (self.project.findPrefabConst(target.asset_name)) |source| {
                if (source.status == .ok and source.document.findNodeConst(local_id) != null) continue;
            }
            break;
        }
        const tint = [4]f32{ 0.95, 0.58, 0.35, 1.0 };
        var fields = [_]model.FieldValue{
            .{ .name = "mesh", .value = .{ .u64 = 1 } },
            .{ .name = "tint", .value = .{ .bytes = std.mem.sliceAsBytes(&tint) } },
            .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.MeshInstance3D", .fields = &fields },
        };
        const parent_local: ?Id = if (target.is_root) null else target.local_id;
        const node = scene_document.SceneNode{
            .id = local_id,
            .parent = parent_local,
            .name = "Child",
            .kind = .mesh,
            .transform = .{ .position = .{ 1, 0, 0 } },
            .components = &components,
        };
        const before = self.prefabBegin() orelse return;
        self.state.document.prefabs.addChild(target.instance_root_id, target.asset_name, node) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("Add prefab child failed: {s}", .{@errorName(err)});
            return;
        };
        if (self.prefabCommit(before, "Add prefab child")) {
            const root_id = target.instance_root_id;
            _ = self.state.selectNode(root_id);
            self.prefab_selection = .{ .instance_root_id = root_id, .local_id = local_id, .added = true };
            self.setStatus("Added child to prefab instance");
        }
    }

    fn revertPrefabOverride(self: *Runtime, index: u32) void {
        if (index >= self.prefab_override_targets.items.len) return;
        const target = self.prefab_override_targets.items[index];
        const before = self.prefabBegin() orelse return;
        switch (target.kind) {
            .transform => {
                self.state.document.prefabs.setTransformOverride(target.instance_root_id, target.local_id, null) catch {};
            },
            .visible => {
                self.state.document.prefabs.setVisibleOverride(target.instance_root_id, target.local_id, null) catch {};
            },
            .removed => {
                self.state.document.prefabs.setRemovedOverride(target.instance_root_id, target.local_id, false) catch {};
            },
            .component_field => {
                _ = self.state.document.prefabs.clearComponentFieldOverride(target.instance_root_id, target.local_id, target.component_name, target.field_name) catch false;
            },
            .component_removed => {
                self.state.document.prefabs.setComponentRemovedOverride(target.instance_root_id, target.local_id, target.component_name, false) catch {};
            },
            .behavior_param => {
                _ = self.state.document.prefabs.clearBehaviorParamOverride(target.instance_root_id, target.local_id, target.behavior_name, target.param_name) catch false;
            },
            .behavior_removed => {
                self.state.document.prefabs.setBehaviorRemovedOverride(target.instance_root_id, target.local_id, target.behavior_name, false) catch {};
            },
            .added_child => {
                _ = self.state.document.prefabs.removeAddedNode(target.instance_root_id, target.local_id) catch false;
            },
        }
        if (self.prefabCommit(before, "Revert prefab override")) {
            if (target.kind == .added_child and self.prefab_selection != null and self.prefab_selection.?.local_id.eql(target.local_id)) {
                self.prefab_selection = null;
            }
            self.setStatus("Reverted prefab override");
        }
    }

    fn unpackPrefabInstance(self: *Runtime) void {
        const doc_node = self.state.selectedNode() orelse return;
        if (doc_node.kind != .prefab_instance) {
            self.setStatus("Select a prefab instance node to unpack");
            return;
        }
        if (self.prefab_selection != null) return;
        const root_id = doc_node.id;
        const before = self.state.encode(self.definitions) catch |err| {
            self.setStatusFmt("Unpack encode failed: {s}", .{@errorName(err)});
            return;
        };
        var expanded = prefab_mod.expand(self.allocator, &self.state.document, self.project.prefabs.items, self.definitions) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("Unpack failed: {s}", .{@errorName(err)});
            return;
        };
        defer expanded.deinit();
        const baked = prefab_mod.unpackResolvedSubtree(&self.state.document, &expanded, root_id) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("Unpack failed: {s}", .{@errorName(err)});
            return;
        };
        if (baked == 0) {
            self.allocator.free(before);
            self.setStatus("Prefab instance could not be resolved");
            return;
        }
        _ = self.state.document.prefabs.clearInstanceData(root_id);
        const after = self.state.encode(self.definitions) catch {
            self.restoreCurrentDocument(before);
            self.allocator.free(before);
            self.setStatus("Unpack failed: encode result");
            return;
        };
        _ = self.state.recordDocumentEdit(self.definitions, "Unpack prefab", before, after) catch {
            self.restoreCurrentDocument(before);
        };
        self.allocator.free(before);
        self.allocator.free(after);
        self.prefab_selection = null;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        _ = self.validateProjectInternal(false);
        self.setStatus("Unpacked prefab into ordinary nodes");
    }

    fn breakPrefabLink(self: *Runtime) void {
        const doc_node = self.state.selectedNode() orelse return;
        if (doc_node.kind != .prefab_instance) {
            self.setStatus("Select a prefab instance node to break its link");
            return;
        }
        if (self.prefab_selection != null) return;
        const root_id = doc_node.id;
        const old_asset = doc_node.prefab_asset orelse return;
        const effective = self.prefabEffectivePlacement(doc_node);
        const before = self.state.encode(self.definitions) catch |err| {
            self.setStatusFmt("Break link encode failed: {s}", .{@errorName(err)});
            return;
        };
        var expanded = prefab_mod.expand(self.allocator, &self.state.document, self.project.prefabs.items, self.definitions) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("Break link failed: {s}", .{@errorName(err)});
            return;
        };
        defer expanded.deinit();
        var serial: usize = 1;
        var name_buffer: [96]u8 = undefined;
        var new_name: []const u8 = "";
        while (serial < 1000) : (serial += 1) {
            const candidate = if (serial == 1)
                std.fmt.bufPrint(&name_buffer, "{s}_variant", .{old_asset}) catch continue
            else
                std.fmt.bufPrint(&name_buffer, "{s}_variant_{d}", .{ old_asset, serial }) catch continue;
            if (self.project.findPrefabConst(candidate) != null) continue;
            new_name = self.allocator.dupe(u8, candidate) catch return;
            break;
        }
        if (new_name.len == 0) {
            self.allocator.free(before);
            self.setStatus("Could not allocate a prefab variant name");
            return;
        }
        defer self.allocator.free(new_name);
        const path = std.fmt.allocPrint(self.allocator, "prefabs/{s}.lprefab", .{new_name}) catch {
            self.allocator.free(before);
            return;
        };
        defer self.allocator.free(path);
        var source = prefab_mod.Source.init(self.allocator, new_name, path) catch {
            self.allocator.free(before);
            return;
        };
        var source_added = false;
        defer if (!source_added) source.deinit(self.allocator);
        const new_doc = prefab_mod.buildSourceFromResolved(&expanded, root_id, effective, new_name) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("Break link failed: {s}", .{@errorName(err)});
            return;
        };
        source.document.deinit();
        source.document = new_doc;
        source.dirty = true;
        _ = self.project.addPrefabSource(source) catch |err| {
            self.allocator.free(before);
            self.setStatusFmt("Break link failed: {s}", .{@errorName(err)});
            return;
        };
        source_added = true;
        self.asset_catalog_dirty = true;
        _ = self.state.document.prefabs.clearInstanceData(root_id);
        self.state.document.setNodePrefabAsset(root_id, new_name) catch {
            self.restoreCurrentDocument(before);
            self.allocator.free(before);
            self.setStatus("Break link failed: retarget");
            return;
        };
        self.state.document.setNodeTransform(root_id, effective) catch {};
        const after = self.state.encode(self.definitions) catch {
            self.restoreCurrentDocument(before);
            self.allocator.free(before);
            self.setStatus("Break link failed: encode result");
            return;
        };
        _ = self.state.recordDocumentEdit(self.definitions, "Break prefab link", before, after) catch {
            self.restoreCurrentDocument(before);
        };
        self.allocator.free(before);
        self.allocator.free(after);
        self.prefab_selection = null;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        _ = self.validateProjectInternal(false);
        self.setStatusFmt("Broke prefab link: created {s}", .{new_name});
    }

    fn resolvedPrefabChildVisible(self: *Runtime, target: PrefabTarget) ?bool {
        if (target.added) {
            const added = self.state.document.prefabs.findAddedNodeConst(target.instance_root_id, target.local_id) orelse return null;
            return added.visible;
        }
        const source = self.project.findPrefabConst(target.asset_name) orelse return null;
        if (source.status != .ok) return null;
        const node = source.document.findNodeConst(target.local_id) orelse return null;
        var visible = node.visible;
        if (self.state.document.prefabs.findOverrideConst(target.instance_root_id, target.local_id)) |override| {
            if (override.visible) |override_visible| visible = override_visible;
        }
        return visible;
    }

    fn setPrefabBehaviorField(self: *Runtime, target: PrefabTarget, schema_index: usize, field_index: i32, raw_text: []const u8) void {
        const entry = self.behaviorEntryAt(schema_index) orelse return;
        if (!entry.attached) return;
        const declaration = self.declarationForBehaviorEntry(entry) orelse {
            self.setStatusFmt("Behavior {s} is unresolved; stored values are preserved", .{entry.name});
            return;
        };
        if (field_index < 0) return;
        const param_index: usize = @intCast(field_index);
        if (param_index >= declaration.params.len) {
            self.setStatusFmt("Stored {s} value is preserved; use Def to clear it", .{entry.name});
            return;
        }
        const param = &declaration.params[param_index];
        var parsed = behavior_schema.parseValue(self.allocator, param, raw_text) catch |err| {
            self.setStatusFmt("Invalid {s}.{s}: {s}", .{ entry.name, param.name, @errorName(err) });
            return;
        };
        defer parsed.deinit(self.allocator);
        const default_value = behavior_schema.resolveValue(param, null);
        if (behavior_schema.valueEql(parsed.value, default_value)) {
            _ = self.setPrefabBehaviorParam(target, entry.name, param.name, null);
            return;
        }
        _ = self.setPrefabBehaviorParam(target, entry.name, param.name, parsed.value);
    }

    fn resetPrefabBehaviorField(self: *Runtime, target: PrefabTarget, schema_index: usize, field_index: i32) void {
        const entry = self.behaviorEntryAt(schema_index) orelse return;
        if (!entry.attached or field_index < 0) return;
        const field: usize = @intCast(field_index);
        const declaration = self.declarationForBehaviorEntry(entry) orelse return;
        if (field >= declaration.params.len) {
            self.setStatusFmt("Behavior data on {s} is preserved", .{entry.name});
            return;
        }
        _ = self.setPrefabBehaviorParam(target, entry.name, declaration.params[field].name, null);
    }

    fn applyShellTextTransform(self: *Runtime, field: u8, text: []const u8) void {
        const node = self.selectedNode() orelse return;
        if (node.locked) {
            self.setStatus("Node is locked");
            return;
        }
        const parsed = std.fmt.parseFloat(f64, std.mem.trim(u8, text, " \t\r\n")) catch {
            self.setStatusFmt("Invalid transform value: {s}", .{text});
            return;
        };
        if (!std.math.isFinite(parsed)) {
            self.setStatusFmt("Invalid transform value: {s}", .{text});
            return;
        }
        const prefab_child = self.currentPrefabChildTarget();
        var next = if (prefab_child) |target|
            self.resolvedPrefabChildTransform(target) orelse return
        else
            node.transform;
        switch (field) {
            0 => next.position[0] = self.snapValue(@floatCast(parsed), self.snap_move),
            1 => next.position[1] = self.snapValue(@floatCast(parsed), self.snap_move),
            2 => next.position[2] = self.snapValue(@floatCast(parsed), self.snap_move),
            3 => next.rotation_degrees[1] = self.snapValue(@floatCast(parsed), self.snap_rotate),
            4 => next.scale[0] = @max(self.snapValue(@floatCast(parsed), self.snap_scale), 0.001),
            5 => next.scale[1] = @max(self.snapValue(@floatCast(parsed), self.snap_scale), 0.001),
            6 => next.scale[2] = @max(self.snapValue(@floatCast(parsed), self.snap_scale), 0.001),
            else => return,
        }
        if (prefab_child) |target| {
            _ = self.setPrefabChildTransform(target, next);
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return;
        }
        var values: [8]f64 = @splat(0);
        values[0] = next.position[0];
        values[1] = next.position[1];
        values[2] = next.position[2];
        values[3] = next.rotation_degrees[1];
        values[4] = next.scale[0];
        values[5] = next.scale[1];
        values[6] = next.scale[2];
        self.applyCommand(.set_transform, 0, 0, values, "");
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn applyShellAction(self: *Runtime, action: editor_ui_mod.Action) void {
        switch (action) {
            .undo => self.applyShellCommand(.undo, 0),
            .redo => self.applyShellCommand(.redo, 0),
            .save => self.applyShellCommand(.save, 0),
            .save_all => self.applyShellCommand(.save_all, 0),
            .toggle_play => self.applyShellCommand(.toggle_play, 0),
            .play_here => self.applyShellCommand(.play_here, 0),
            .toggle_fullscreen => self.toggleFullscreen(),
            .toggle_pause => self.applyShellCommand(.play_pause, 0),
            .step_play => self.applyShellCommand(.play_step, 0),
            .cycle_speed => self.applyShellCommand(.play_slow, 0),
            .restart_play => self.applyShellCommand(.play_restart, 0),
            .toggle_pause_on_error => self.applyShellCommand(.toggle_pause_on_error, 0),
            .apply_play_edits => self.applyShellCommand(.play_apply_edits, 0),
            .discard_play_edits => self.applyShellCommand(.play_discard_edits, 0),
            .toggle_play_edit => |edit_index| self.applyShellCommand(.play_toggle_edit, @intCast(@min(edit_index, @as(u32, std.math.maxInt(i32))))),
            .open_play_script => self.applyShellCommand(.play_open_script, 0),
            .select_panel => |panel| self.applyShellCommand(.set_panel, @backingInt(panel)),
            .select_mobile_panel => |panel| self.applyShellCommand(.set_mobile_panel, @backingInt(panel)),
            .toggle_drawer => self.applyShellCommand(.toggle_drawer, 0),
            .dock_side => self.applyShellCommand(.dock_side, 0),
            .reset_panels => self.applyShellCommand(.reset_panel_layout, 0),
            .resize_panel => |resize_action| self.applyShellResize(resize_action.panel, resize_action.delta),
            .select_node => |node_index| self.applyShellCommand(.select_node, @intCast(@min(node_index, @as(u32, std.math.maxInt(i32))))),
            .select_script => |script_index| self.applyShellCommand(.select_script, @intCast(@min(script_index, @as(u32, std.math.maxInt(i32))))),
            .select_scene => |scene_index| self.applyShellCommand(.select_scene, @intCast(@min(scene_index, @as(u32, std.math.maxInt(i32))))),
            .add_component => |schema_index| self.applyShellCommand(.add_component, @intCast(@min(schema_index, @as(u32, std.math.maxInt(i32))))),
            .remove_component => |schema_index| self.applyShellCommand(.remove_component, @intCast(@min(schema_index, @as(u32, std.math.maxInt(i32))))),
            .reset_component_field => |field| {
                const values: [8]f64 = @splat(0);
                self.applyCommand(.reset_component_field, @intCast(field.schema_index), @intCast(field.field_index), values, "");
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            },
            .set_component_field => |field| {
                const values: [8]f64 = @splat(0);
                self.applyCommand(.set_component_field, @intCast(field.schema_index), @intCast(field.field_index), values, field.text[0..field.text_len]);
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            },
            .set_transform_field => |field| self.applyShellTextTransform(field.field, field.text[0..field.text_len]),
            .apply_transform => {
                if (self.editor_shell) |*shell| {
                    const inspector = shell.last_view.inspector;
                    if (!inspector.has_selection) return;
                    var values: [8]f64 = @splat(0);
                    values[0] = self.snapValue(inspector.position[0], self.snap_move);
                    values[1] = self.snapValue(inspector.position[1], self.snap_move);
                    values[2] = self.snapValue(inspector.position[2], self.snap_move);
                    values[3] = self.snapValue(inspector.yaw, self.snap_rotate);
                    values[4] = @max(self.snapValue(inspector.scale[0], self.snap_scale), 0.001);
                    values[5] = @max(self.snapValue(inspector.scale[1], self.snap_scale), 0.001);
                    values[6] = @max(self.snapValue(inspector.scale[2], self.snap_scale), 0.001);
                    self.applyCommand(.set_transform, 0, 0, values, "");
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                }
            },
            .reset_transform => self.applyShellCommand(.reset_transform, 0),
            .toggle_visible => {
                const node = self.selectedNode() orelse return;
                var visible = node.visible;
                if (self.currentPrefabChildTarget()) |target| {
                    visible = self.resolvedPrefabChildVisible(target) orelse visible;
                }
                self.applyShellCommandWithFlag(.set_visible, 0, @intFromBool(!visible), "");
            },
            .rename_node => |value| self.applyShellCommandWithFlag(.rename_node, 0, 0, value.slice()),
            .set_script => |value| self.applyShellCommandWithFlag(.set_script, 0, 0, value.slice()),
            .set_tool => |tool| self.applyShellCommand(.set_tool, @backingInt(tool)),
            .set_gizmo => |gizmo_mode| self.applyShellCommand(.set_gizmo, @backingInt(gizmo_mode)),
            .set_font_scale => |scale| self.setFontScale(scale),
            .toggle_multi_select => self.applyShellCommand(.toggle_multi_select, 0),
            .toggle_pivot_center => self.applyShellCommand(.toggle_pivot_center, 0),
            .toggle_snap => self.applyShellCommand(.toggle_snap, 0),
            .toggle_grid => self.applyShellCommand(.toggle_grid, 0),
            .set_snap_increment => |value| self.applyShellCommandWithFlag(.set_snap_increment, value.kind, 0, value.text.slice()),
            .toggle_command_palette => self.applyShellCommand(.toggle_command_palette, 0),
            .close_command_palette => {
                self.closeCommandPalette();
                self.setStatus("Command palette closed");
            },
            .set_palette_query => |value| self.setPaletteQuery(value.slice()),
            .run_palette_command => |command| self.runPaletteCommand(command),
            .toggle_shortcuts => self.applyShellCommand(.toggle_shortcuts, 0),
            .close_shortcuts => {
                self.closeShortcuts();
                self.setStatus("Shortcut reference closed");
            },
            .save_recovery => self.saveRecoveryNow(),
            .restore_recovery => self.restoreRecovery(),
            .discard_recovery => self.discardRecovery(),
            .select_asset => |asset_index| self.selectAsset(@intCast(@min(asset_index, @as(u32, std.math.maxInt(i32))))),
            .open_pixel_editor => {
                if (self.selected_asset) |selected| self.openPixelEditor(selected);
            },
            .pixel_editor_close,
            .pixel_editor_save,
            .pixel_editor_save_close,
            .pixel_editor_discard_close,
            .pixel_editor_cancel_close,
            .pixel_editor_undo,
            .pixel_editor_redo,
            .pixel_editor_set_tool,
            .pixel_editor_set_color,
            .pixel_editor_zoom,
            .pixel_editor_toggle_grid,
            .pixel_editor_set_alpha,
            .pixel_editor_open_color_picker,
            .pixel_editor_color_cancel,
            .pixel_editor_color_apply,
            .pixel_editor_color_channel,
            .pixel_editor_color_channel_text,
            => self.pixelEditorAction(action),
            .refresh_assets => {
                self.asset_catalog_dirty = true;
                self.ensureAssetCatalog();
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatusFmt("Refreshed asset palette ({d} assets)", .{self.asset_catalog.items.len});
            },
            .set_asset_query => |value| self.setAssetQuery(value.slice()),
            .clear_asset_query => self.setAssetQuery(""),
            .set_asset_filter => |filter| {
                self.asset_kind_filter = @min(filter, 9);
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatus(if (self.asset_kind_filter == 0) "Asset filter: all" else "Asset filter updated");
            },
            .place_selected_asset => self.placeSelectedAsset(),
            .validate_project => self.validateProjectAction(),
            .resolve_validation_issue => |issue_index| self.resolveValidationIssue(@intCast(@min(issue_index, @as(u32, std.math.maxInt(i32))))),
            .open_asset_picker => |picker| self.openAssetPicker(picker.schema_index, picker.field_index, picker.kind),
            .close_asset_picker => {
                self.closeAssetPicker();
                self.setStatus("Asset picker closed");
            },
            .set_asset_picker_query => |value| self.setAssetPickerQuery(value.slice()),
            .pick_asset_from_picker => |asset_index| self.pickAssetFromPicker(@intCast(@min(asset_index, @as(u32, std.math.maxInt(i32))))),
            .clear_asset_field => self.clearAssetField(),
            .create_asset_from_picker => self.createAssetFromPicker(),
            .select_prefab_row => |target_index| self.selectPrefabRow(target_index),
            .revert_prefab_override => |target_index| self.revertPrefabOverride(target_index),
            .set_prefab_name => |value| self.setPrefabPromoteName(value.slice()),
            .promote_to_prefab => self.promoteSelectedToPrefab(),
            .prefab_edit_source => self.editPrefabSource(),
            .prefab_finish_edit => self.finishPrefabEdit(),
            .prefab_revert_all => self.revertPrefabInstance(),
            .prefab_apply_all => self.applyPrefabInstance(),
            .prefab_unpack => self.unpackPrefabInstance(),
            .prefab_break_link => self.breakPrefabLink(),
            .prefab_add_child => self.addPrefabChild(),
            .prefab_revert_node => self.revertPrefabChild(),
            .prefab_apply_node => self.applyPrefabChild(),
            .prefab_remove_node => self.removePrefabChild(),
            .select_data_table => |table_index| self.selectDataTable(table_index),
            .set_data_search => |value| self.setDataSearch(value.slice()),
            .clear_data_search => self.setDataSearch(""),
            .select_data_record => |selection| self.selectDataRecord(self.selectedDataTableIndex(), selection),
            .set_data_field => |field| self.setDataField(field.field_index, field.text.slice()),
            .set_data_new_record_id => |value| self.setDataNewRecordId(value.slice()),
            .add_data_record => self.addDataRecord(),
            .delete_data_record => self.deleteDataRecord(),
            .open_data_picker => |picker| self.openDataPicker(picker.schema_index, picker.field_index, picker.schema_name.slice()),
            .close_data_picker => {
                self.closeDataPicker();
                self.setStatus("Data picker closed");
            },
            .set_data_picker_query => |value| self.setDataPickerQuery(value.slice()),
            .pick_data_record => |target_index| self.pickDataRecord(target_index),
            .clear_data_picker_field => self.clearDataPickerField(),
            .select_scenario => |scenario_index| self.selectScenario(scenario_index),
            .run_scenario => |scenario_index| self.runScenario(scenario_index),
            .run_all_scenarios => self.runAllScenarios(),
            .align_selection => |align_action| self.applyShellCommandWithFlag(.align_selection, align_action.axis, align_action.mode, ""),
            .distribute_selection => |axis| self.applyShellCommand(.distribute_selection, axis),
            .copy_nodes => self.applyShellCommand(.copy_nodes, 0),
            .cut_nodes => self.applyShellCommand(.cut_nodes, 0),
            .paste_nodes => self.applyShellCommand(.paste_nodes, 0),
            .toggle_lock => self.applyShellCommand(.toggle_lock, 0),
            .move_node_up => self.applyShellCommand(.move_node_up, 0),
            .move_node_down => self.applyShellCommand(.move_node_down, 0),
            .outdent_node => self.applyShellCommand(.outdent_node, 0),
            .set_tree_filter => |value| self.applyShellCommandWithFlag(.set_tree_filter, 0, 0, value.slice()),
            .clear_tree_filter => self.applyShellCommand(.clear_tree_filter, 0),
            .reset_camera => self.applyShellCommand(.reset_camera, 0),
            .add_camera => self.applyShellCommand(.add_camera, 0),
            .add_camera_2d => self.applyShellCommand(.add_camera_2d, 0),
            .fit_camera => self.applyShellCommand(.fit_camera, 0),
            .use_camera => self.applyShellCommand(.use_camera, 0),
            .new_scene => self.applyShellCommand(.new_scene, 0),
            .new_scene_2d => self.applyShellCommand(.new_scene_2d, 0),
            .create_script => {
                if (self.editor_shell) |*shell| {
                    self.applyShellCommandWithFlag(.new_script, 0, 0, shell.new_script_name.slice());
                }
            },
            .add_node => self.applyShellCommand(.add_node, 0),
            .duplicate_node => self.applyShellCommand(.duplicate_node, 0),
            .remove_node => self.applyShellCommand(.remove_node, 0),
            .add_terrain => self.applyShellCommand(.add_terrain, 0),
            .add_sdf => self.applyShellCommand(.add_sdf, 0),
            .add_voxel => self.applyShellCommand(.add_voxel, 0),
            .add_tilemap => self.applyShellCommand(.add_tilemap, 0),
            .reload_script => self.applyShellCommand(.reload_script, 0),
            .open_script_ide => self.applyShellCommand(.open_script_ide, 0),
            .generate_typings => self.applyShellCommand(.generate_typings, 0),
            .copy_script_path => self.applyShellCommand(.copy_script_path, 0),
            .open_script_editor => self.openSelectedScriptInCodeEditor(),
            .close_script_editor => self.closeCodeEditor(false),
            .save_script_editor => _ = self.saveCodeEditor(),
            .revert_script_editor => _ = self.revertCodeEditor(),
            .code_editor_goto_error => self.codeEditorGotoError(),
            .connect_folder => self.applyShellCommand(.connect_folder, 0),
            .import_project => self.applyShellCommand(.import_project, 0),
            .download_project => self.applyShellCommand(.download_project, 0),
            .set_model_param => |param| self.applyShellCommandWithFlag(.set_model_param, @intCast(@min(param.index, @as(u32, std.math.maxInt(i32)))), 0, param.text.slice()),
            .apply_model_params => {
                if (self.editor_shell) |*shell| {
                    const params = shell.last_view.inspector.model.params;
                    if (!shell.last_view.inspector.model.has_model) return;
                    const values: [8]f64 = @splat(0);
                    for (params) |param| {
                        self.applyCommand(.set_model_param, @intCast(param.index), 0, values, param.value);
                    }
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                }
            },
            .override_model_tint => self.applyShellCommand(.override_model_tint, 0),
            .toggle_model_removed => self.applyShellCommand(.remove_model_generated, 0),
            .clear_model_overrides => self.applyShellCommand(.clear_model_overrides, 0),
            .set_terrain_field => |value| self.applyShellCommandWithFlag(.set_terrain_field, value.field, 0, value.text.slice()),
            .set_sdf_field => |value| self.applyShellCommandWithFlag(.set_sdf_field, value.field, 0, value.text.slice()),
            .set_voxel_field => |value| self.applyShellCommandWithFlag(.set_voxel_field, value.field, 0, value.text.slice()),
            .set_tilemap_field => |value| self.applyShellCommandWithFlag(.set_tilemap_field, value.field, 0, value.text.slice()),
            .add_tileset => self.applyShellCommand(.add_tileset, 0),
            .add_plain_layer => self.applyShellCommandWithFlag(.add_tilemap_layer, 0, 0, ""),
            .add_dual_layer => self.applyShellCommandWithFlag(.add_tilemap_layer, 0, 1, ""),
            .select_layer => |layer_index| self.applyShellCommand(.set_active_layer, @intCast(@min(layer_index, @as(u32, std.math.maxInt(i32))))),
            .move_layer => |move| self.applyShellCommandWithFlag(.move_layer, @intCast(@min(move.index, @as(u32, std.math.maxInt(i32)))), move.direction, ""),
            .toggle_layer_flag => |toggle| self.applyShellCommandWithFlag(.set_layer_flag, @intCast(@min(toggle.index, @as(u32, std.math.maxInt(i32)))), toggle.flag, ""),
            .remove_layer => |layer_index| self.applyShellCommand(.remove_layer, @intCast(@min(layer_index, @as(u32, std.math.maxInt(i32))))),
            .select_palette_tile => |tile_id| self.applyShellCommand(.select_palette_tile, @intCast(@min(tile_id, @as(u32, std.math.maxInt(i32))))),
            .set_auto_tile_set => |value| self.applyShellCommandWithFlag(.set_auto_tile_set, 0, 0, value.slice()),
            .add_auto_tile_set => |value| self.applyShellCommandWithFlag(.add_auto_tile_set, 0, 0, value.slice()),
            .set_tileset_field => |value| self.applyShellCommandWithFlag(.set_tileset_field, value.field, 0, value.text.slice()),
            .set_auto_tile_slot => |value| self.applyShellCommandWithFlag(.set_auto_tile_slot, value.mask, 0, value.text.slice()),
            .set_reference_visible => |visible| self.applyShellCommandWithFlag(.set_reference_visible, 0, @intFromBool(visible), ""),
            .set_reference_opacity => |value| {
                const parsed = std.fmt.parseFloat(f64, std.mem.trim(u8, value.slice(), " \t\r\n")) catch 0.5;
                if (!std.math.isFinite(parsed)) return;
                var values: [8]f64 = @splat(0);
                values[0] = std.math.clamp(parsed, 0.0, 1.0);
                self.applyCommand(.set_reference_opacity, 0, 0, values, "");
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            },
            .choose_reference => self.applyShellCommand(.choose_reference, 0),
            .clear_reference => self.applyShellCommand(.clear_reference, 0),
            .set_level_field => |value| self.applyShellCommandWithFlag(.set_level_field, value.field, 0, value.text.slice()),
            .level_begin_wall => self.applyShellCommand(.level_begin_wall, 0),
            .level_finish_wall => self.applyShellCommand(.level_finish_wall, 0),
            .level_cancel_wall => self.applyShellCommand(.level_cancel_wall, 0),
            .level_add_box => self.applyShellCommand(.level_add_box, 0),
            .level_add_prism => self.applyShellCommand(.level_add_prism, 0),
            .level_delete_element => self.applyShellCommand(.level_delete_element, 0),
            .level_add_opening => self.applyShellCommand(.level_add_opening, 0),
            .level_remove_opening => self.applyShellCommand(.level_remove_opening, 0),
            .level_select_element => |row_index| self.applyShellCommand(.level_select_element, @intCast(@min(row_index, @as(u32, std.math.maxInt(i32))))),
        }
    }

    fn processShellActions(self: *Runtime) void {
        if (self.player_mode) return;
        if (self.editor_shell) |*shell| {
            if (shell.takeNeedsResync()) self.ui_model_dirty = true;
            if (shell.actions.items.len == 0) return;
            for (shell.actions.items) |action| self.applyShellAction(action);
            shell.clearActions();
        }
    }

    fn appendPixelEditorQuad(
        self: *Runtime,
        x0: f32,
        y0: f32,
        x1: f32,
        y1: f32,
        tex_u0: f32,
        tex_v0: f32,
        tex_u1: f32,
        tex_v1: f32,
        color: types.Color,
    ) void {
        const vertices = [_]types.Vertex{
            .{ .position = .{ x0, y0, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ tex_u0, tex_v0 }, .color = color },
            .{ .position = .{ x1, y0, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ tex_u1, tex_v0 }, .color = color },
            .{ .position = .{ x1, y1, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ tex_u1, tex_v1 }, .color = color },
            .{ .position = .{ x0, y0, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ tex_u0, tex_v0 }, .color = color },
            .{ .position = .{ x1, y1, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ tex_u1, tex_v1 }, .color = color },
            .{ .position = .{ x0, y1, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ tex_u0, tex_v1 }, .color = color },
        };
        self.overlay_vertices.appendSlice(self.allocator, &vertices) catch {};
    }

    fn appendPixelEditorLine(self: *Runtime, x0: f32, y0: f32, x1: f32, y1: f32, thickness: f32, color: types.Color) void {
        if (x0 == x1) {
            const half = thickness * 0.5;
            self.appendPixelEditorQuad(x0 - half, y0, x0 + half, y1, 0, 0, 0, 0, color);
        } else if (y0 == y1) {
            const half = @max(thickness * 0.5, 0.5);
            self.appendPixelEditorQuad(x0, y0 - half, x1, y0 + half, 0, 0, 0, 0, color);
        }
    }

    fn drawPixelEditorCanvas(self: *Runtime) void {
        if (!self.gpu) return;
        const session = if (self.pixel_editor) |*active| active else return;
        self.pixelEditorEnsureFit();
        const rect = self.pixelCanvasRect() orelse return;
        const dp = @max(self.dp_ratio, 0.001);
        const canvas_x = rect.x * dp;
        const canvas_y = rect.y * dp;
        const canvas_w = rect.width * dp;
        const canvas_h = rect.height * dp;
        const scissor_x: i32 = @intFromFloat(@floor(canvas_x));
        const scissor_y: i32 = @intFromFloat(@floor(canvas_y));
        const scissor_w: i32 = @intFromFloat(@ceil(canvas_w));
        const scissor_h: i32 = @intFromFloat(@ceil(canvas_h));
        if (scissor_w <= 0 or scissor_h <= 0) return;
        if (session.texture_dirty and session.texture.id != 0) {
            self.renderer.updateTextureRgba(session.texture, session.document.width, session.document.height, session.document.pixels) catch {};
            session.texture_dirty = false;
        }

        const projection = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        const white = types.Color{ .r = 1, .g = 1, .b = 1, .a = 1 };
        self.renderer.beginOverlay(self.width, self.height);
        self.renderer.setScissor(scissor_x, scissor_y, scissor_w, scissor_h);

        // Checkerboard sized so a large desktop canvas still uses a bounded vertex count.
        const checker_cell = @max(12.0 * dp, @max(canvas_w, canvas_h) / 48.0);
        const light = types.Color{ .r = 0.22, .g = 0.23, .b = 0.27, .a = 1 };
        const dark = types.Color{ .r = 0.15, .g = 0.16, .b = 0.19, .a = 1 };
        self.overlay_vertices.clearRetainingCapacity();
        var checker_y: usize = 0;
        while (@as(f32, @floatFromInt(checker_y)) * checker_cell < canvas_h) : (checker_y += 1) {
            const y0 = canvas_y + @as(f32, @floatFromInt(checker_y)) * checker_cell;
            const y1 = @min(y0 + checker_cell, canvas_y + canvas_h);
            var checker_x: usize = 0;
            while (@as(f32, @floatFromInt(checker_x)) * checker_cell < canvas_w) : (checker_x += 1) {
                const x0 = canvas_x + @as(f32, @floatFromInt(checker_x)) * checker_cell;
                const x1 = @min(x0 + checker_cell, canvas_x + canvas_w);
                self.appendPixelEditorQuad(x0, y0, x1, y1, 0, 0, 0, 0, if ((checker_x + checker_y) % 2 == 0) light else dark);
            }
        }
        if (self.overlay_vertices.items.len > 0) {
            self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), projection, false);
        }

        // Image quad. Scissor clipping keeps only the canvas region visible.
        const image_w = @as(f32, @floatFromInt(session.document.width)) * session.zoom * dp;
        const image_h = @as(f32, @floatFromInt(session.document.height)) * session.zoom * dp;
        const image_x = canvas_x + canvas_w * 0.5 + session.pan_x * dp - image_w * 0.5;
        const image_y = canvas_y + canvas_h * 0.5 + session.pan_y * dp - image_h * 0.5;
        if (session.texture.id != 0) {
            self.overlay_vertices.clearRetainingCapacity();
            self.appendPixelEditorQuad(image_x, image_y, image_x + image_w, image_y + image_h, 0, 0, 1, 1, white);
            self.renderer.drawBatch(self.overlay_vertices.items, session.texture, projection, false);
        }

        // Grid overlays, still clipped to the canvas.
        self.overlay_vertices.clearRetainingCapacity();
        const image_pixel = session.zoom * dp;
        const pixel_grid_color = types.Color{ .r = 1, .g = 1, .b = 1, .a = 0.10 };
        if (image_pixel >= 12.0) {
            const first_x = @max(0, @as(i32, @intFromFloat(@floor((canvas_x - image_x) / image_pixel))));
            const last_x = @min(@as(i32, @intCast(session.document.width)), @as(i32, @intFromFloat(@ceil((canvas_x + canvas_w - image_x) / image_pixel))));
            var index = first_x;
            while (index <= last_x) : (index += 1) {
                const sx = image_x + @as(f32, @floatFromInt(index)) * image_pixel;
                self.appendPixelEditorLine(sx, @max(canvas_y, image_y), sx, @min(canvas_y + canvas_h, image_y + image_h), 1.0, pixel_grid_color);
            }
            const first_y = @max(0, @as(i32, @intFromFloat(@floor((canvas_y - image_y) / image_pixel))));
            const last_y = @min(@as(i32, @intCast(session.document.height)), @as(i32, @intFromFloat(@ceil((canvas_y + canvas_h - image_y) / image_pixel))));
            index = first_y;
            while (index <= last_y) : (index += 1) {
                const sy = image_y + @as(f32, @floatFromInt(index)) * image_pixel;
                self.appendPixelEditorLine(@max(canvas_x, image_x), sy, @min(canvas_x + canvas_w, image_x + image_w), sy, 1.0, pixel_grid_color);
            }
        }
        if (session.show_grid) {
            if (session.grid) |grid| {
                const tile_grid_color = types.Color{ .r = 0.55, .g = 0.82, .b = 1.0, .a = 0.55 };
                const stride_x = grid.tile_width + grid.spacing;
                const stride_y = grid.tile_height + grid.spacing;
                if (stride_x > 0) {
                    var cell_x: u32 = grid.margin;
                    var column: usize = 0;
                    while (cell_x <= session.document.width and column < 512) : (column += 1) {
                        const x_a = image_x + @as(f32, @floatFromInt(cell_x)) * image_pixel;
                        self.appendPixelEditorLine(x_a, @max(canvas_y, image_y), x_a, @min(canvas_y + canvas_h, image_y + image_h), @max(1.0, dp), tile_grid_color);
                        if (cell_x + grid.tile_width <= session.document.width) {
                            const x_b = image_x + @as(f32, @floatFromInt(cell_x + grid.tile_width)) * image_pixel;
                            self.appendPixelEditorLine(x_b, @max(canvas_y, image_y), x_b, @min(canvas_y + canvas_h, image_y + image_h), @max(1.0, dp), tile_grid_color);
                        }
                        cell_x += stride_x;
                    }
                }
                if (stride_y > 0) {
                    var cell_y: u32 = grid.margin;
                    var row: usize = 0;
                    while (cell_y <= session.document.height and row < 512) : (row += 1) {
                        const y_a = image_y + @as(f32, @floatFromInt(cell_y)) * image_pixel;
                        self.appendPixelEditorLine(@max(canvas_x, image_x), y_a, @min(canvas_x + canvas_w, image_x + image_w), y_a, @max(1.0, dp), tile_grid_color);
                        if (cell_y + grid.tile_height <= session.document.height) {
                            const y_b = image_y + @as(f32, @floatFromInt(cell_y + grid.tile_height)) * image_pixel;
                            self.appendPixelEditorLine(@max(canvas_x, image_x), y_b, @min(canvas_x + canvas_w, image_x + image_w), y_b, @max(1.0, dp), tile_grid_color);
                        }
                        cell_y += stride_y;
                    }
                }
            }
        }
        const border_color = types.Color{ .r = 0.55, .g = 0.6, .b = 0.7, .a = 0.7 };
        self.appendPixelEditorLine(canvas_x, canvas_y, canvas_x + canvas_w, canvas_y, @max(1.0, dp), border_color);
        self.appendPixelEditorLine(canvas_x, canvas_y + canvas_h, canvas_x + canvas_w, canvas_y + canvas_h, @max(1.0, dp), border_color);
        self.appendPixelEditorLine(canvas_x, canvas_y, canvas_x, canvas_y + canvas_h, @max(1.0, dp), border_color);
        self.appendPixelEditorLine(canvas_x + canvas_w, canvas_y, canvas_x + canvas_w, canvas_y + canvas_h, @max(1.0, dp), border_color);
        if (self.overlay_vertices.items.len > 0) {
            self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), projection, false);
        }
        self.renderer.clearScissor();
    }

    fn drawEditorShell(self: *Runtime) void {
        if (!self.gpu or !self.zigShellActive()) return;
        if (self.editor_shell) |*shell| {
            self.updateEditorShellLayout();
            const viewport = loomis.ui.renderer.Viewport{
                .x = 0,
                .y = 0,
                .width = self.width,
                .height = self.height,
                .frame_width = self.width,
                .frame_height = self.height,
                .dp_ratio = self.dp_ratio,
            };
            loomis.ui.renderer.draw(
                self.allocator,
                &self.renderer,
                &shell.world,
                viewport,
                &self.ui_fonts,
                &self.ui_textures,
                &shell.input,
            ) catch return;
        }
    }

    fn resetPanelLayout(self: *Runtime) void {
        self.left_panel_width = 240.0;
        self.right_panel_width = 340.0;
        self.side_dock = .right;
        self.syncPanelLayoutToUi();
        self.setStatus("Panel layout reset");
    }

    fn splitterUnderPointer(self: *const Runtime, x: f32, y: f32) ?PanelSplitter {
        if (self.state.layout == .mobile) return null;
        const pad = 6.0 * self.dp_ratio;
        inline for ([_]struct { id: []const u8, kind: PanelSplitter }{
            .{ .id = "split-scene", .kind = .scene },
            .{ .id = "split-side", .kind = .side },
        }) |candidate| {
            if (self.debugUiRect(candidate.id)) |rect| {
                const left: f32 = @floatFromInt(rect[0]);
                const top: f32 = @floatFromInt(rect[1]);
                const right: f32 = @floatFromInt(rect[0] + rect[2]);
                const bottom: f32 = @floatFromInt(rect[1] + rect[3]);
                if (x >= left - pad and x <= right + pad and y >= top and y <= bottom) return candidate.kind;
            }
        }
        return null;
    }

    fn updatePanelDrag(self: *Runtime, x: f32) void {
        const drag = self.panel_drag orelse return;
        const logical_x = (x - drag.start_x) / @max(self.dp_ratio, 0.001);
        const logical = self.logicalViewportSize();
        const min_scene: f32 = 160.0;
        const min_side: f32 = 220.0;
        const min_viewport: f32 = 120.0;
        switch (drag.splitter) {
            .scene => {
                const max_scene = @max(min_scene, @as(f32, @floatFromInt(logical[0])) - drag.start_right - min_viewport);
                self.left_panel_width = std.math.clamp(drag.start_left + logical_x, min_scene, max_scene);
            },
            .side => {
                const max_side = @max(min_side, @as(f32, @floatFromInt(logical[0])) - drag.start_left - min_viewport);
                const delta: f32 = if (self.side_dock == .right) -logical_x else logical_x;
                self.right_panel_width = std.math.clamp(drag.start_right + delta, min_side, max_side);
            },
        }
        self.syncPanelLayoutToUi();
        self.redraw_requested = true;
    }

    fn updateViewportRect(self: *Runtime) void {
        if (self.player_mode) {
            self.viewport_rect = .{ 0, 0, @max(self.width, 1), @max(self.height, 1) };
            return;
        }
        var rx: i32 = 0;
        var ry: i32 = 0;
        var rw: i32 = self.width;
        var rh: i32 = self.height;
        self.updateEditorShellLayout();
        if (self.editor_shell) |*shell| {
            const rect = shell.viewportRect();
            if (rect.width > 0 and rect.height > 0) {
                const scale = @max(self.dp_ratio, 0.001);
                rx = @intFromFloat(@round(rect.x * scale));
                ry = @intFromFloat(@round(rect.y * scale));
                rw = @intFromFloat(@round(rect.width * scale));
                rh = @intFromFloat(@round(rect.height * scale));
            }
        }
        rx = std.math.clamp(rx, 0, @max(self.width - 1, 0));
        ry = std.math.clamp(ry, 0, @max(self.height - 1, 0));
        rw = std.math.clamp(rw, 1, @max(self.width - rx, 1));
        rh = std.math.clamp(rh, 1, @max(self.height - ry, 1));
        self.viewport_rect = .{ rx, ry, rw, rh };
    }

    fn pointInViewport(self: *const Runtime, x: f32, y: f32) ?gizmo.ScreenPoint {
        const rx: f32 = @floatFromInt(self.viewport_rect[0]);
        const ry: f32 = @floatFromInt(self.viewport_rect[1]);
        const rw: f32 = @floatFromInt(self.viewport_rect[2]);
        const rh: f32 = @floatFromInt(self.viewport_rect[3]);
        if (x < rx or y < ry or x >= rx + rw or y >= ry + rh) return null;
        return .{ .x = x - rx, .y = y - ry };
    }

    fn viewportInteractive(self: *const Runtime) bool {
        return !(self.state.layout == .mobile and self.state.drawer_open);
    }

    fn currentCamera3D(self: *const Runtime) ?comp.Camera3D {
        if (!self.camera_matches_3d) return null;
        return .{
            .eye = self.camera_eye,
            .target = self.camera_target,
            .up = self.camera_up,
            .fov_degrees = self.camera_fov,
            .near = self.camera_near,
            .far = self.camera_far,
            .layer_mask = 2,
            .background = .{ .r = 0.045, .g = 0.07, .b = 0.11, .a = 1 },
        };
    }

    fn selectionPivot(self: *const Runtime) ?[3]f32 {
        const primary = self.state.selectedNode() orelse return null;
        if (primary.kind == .reference_image) return null;
        if (self.state.selectedCount() <= 1 or !self.state.pivot_center) return primary.transform.position;
        var sum = [3]f32{ 0, 0, 0 };
        var count: f32 = 0;
        for (self.state.selectedIds()) |id| {
            const node = self.state.document.findNodeConst(id) orelse continue;
            if (node.kind == .reference_image) continue;
            sum[0] += node.transform.position[0];
            sum[1] += node.transform.position[1];
            sum[2] += node.transform.position[2];
            count += 1;
        }
        if (count <= 0) return primary.transform.position;
        return .{ sum[0] / count, sum[1] / count, sum[2] / count };
    }

    fn currentGizmoFrame(self: *const Runtime) ?gizmo.Frame {
        if (self.state.playing or self.prefab_selection != null) return null;
        const node = self.state.selectedNode() orelse return null;
        if (node.kind == .reference_image or node.locked) return null;
        const rect = self.viewport_rect;
        if (rect[2] <= 1 or rect[3] <= 1) return null;
        const camera = self.currentCamera3D() orelse return null;
        const width: f32 = @floatFromInt(rect[2]);
        const height: f32 = @floatFromInt(rect[3]);
        const view_projection = scene_renderer.camera3DViewProjection(camera, width / height);
        const pivot = self.selectionPivot() orelse node.transform.position;
        return gizmo.computeFrame(pivot, camera.eye, view_projection, .{ .width = width, .height = height });
    }

    fn pickEntityAt(self: *Runtime, world: *ecs.World, camera: comp.Camera3D, local: gizmo.ScreenPoint) ?ecs.Entity {
        const rect = self.viewport_rect;
        if (rect[2] <= 1 or rect[3] <= 1) return null;
        const width: f32 = @floatFromInt(rect[2]);
        const height: f32 = @floatFromInt(rect[3]);
        const ray = gizmo.buildRay(camera.eye, camera.target, camera.up, camera.fov_degrees, width / height, local, .{ .width = width, .height = height });
        var best_distance: f32 = std.math.inf(f32);
        var best_entity: ?ecs.Entity = null;
        var query = world.query(.{ comp.Transform3D, comp.MeshInstance3D }, .{}) catch return null;
        while (query.next()) |item| {
            const transform = item.values[0];
            const instance = item.values[1];
            if (world.get(item.entity, scene_runtime.Visibility)) |visibility| {
                if (!visibility.visible) continue;
            }
            const render_mesh = self.assets.getMesh(instance.mesh) orelse continue;
            var scale_vec = [3]f32{ 1, 1, 1 };
            if (world.get(item.entity, comp.Scale3D)) |scale| scale_vec = scale.scale;
            if (@abs(scale_vec[0]) < 1e-5 or @abs(scale_vec[1]) < 1e-5 or @abs(scale_vec[2]) < 1e-5) continue;
            const rotation = transform.rotation;
            const conjugate = math.Quat{ .x = -rotation.x, .y = -rotation.y, .z = -rotation.z, .w = rotation.w };
            const relative_origin = vsub(ray.origin, transform.position);
            const local_ray = gizmo.Ray{
                .origin = conjugate.rotate(vdiv(relative_origin, scale_vec)),
                .direction = conjugate.rotate(vdiv(ray.direction, scale_vec)),
            };
            if (gizmo.rayAabbIntersection(local_ray, render_mesh.bounds_min, render_mesh.bounds_max)) |distance| {
                if (distance < best_distance) {
                    best_distance = distance;
                    best_entity = item.entity;
                }
            }
        }
        return best_entity;
    }

    fn pickNodeAt(self: *Runtime, local: gizmo.ScreenPoint) ?Id {
        const world = self.preview.world() orelse return null;
        const camera = self.currentCamera3D() orelse return null;
        const entity = self.pickEntityAt(world, camera, local) orelse return null;
        const identity = world.get(entity, scene_mod.NodeIdentity) orelse return null;
        if (self.state.document.findNodeConst(identity.id)) |node| {
            if (node.locked) return null;
        }
        return identity.id;
    }

    fn pickPlayEntityAt(self: *Runtime, local: gizmo.ScreenPoint) ?ecs.Entity {
        const world = self.play.world() orelse return null;
        const camera_entity = self.playCameraEntity() orelse return null;
        const camera = world.get(camera_entity, comp.Camera3D) orelse return null;
        return self.pickEntityAt(world, camera.*, local);
    }

    fn projectNodeToScreen(self: *const Runtime, node: *const scene_document.SceneNode) ?[2]f32 {
        const viewport = self.viewport2D();
        if (self.camera_matches_2d) {
            const screen = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ node.transform.position[0], node.transform.position[1] });
            return .{ screen[0], screen[1] };
        }
        const camera = self.currentCamera3D() orelse return null;
        const view_projection = scene_renderer.camera3DViewProjection(camera, viewport.width / @max(viewport.height, 1.0));
        const projected = gizmo.projectToScreen(node.transform.position, view_projection, .{
            .width = viewport.width,
            .height = viewport.height,
        }) orelse return null;
        return .{ viewport.x + projected.x, viewport.y + projected.y };
    }

    fn pickNode2DAt(self: *const Runtime, screen_x: f32, screen_y: f32) ?Id {
        var best_id: ?Id = null;
        var best_distance = @as(f32, 16.0 * @max(self.dp_ratio, 0.5)) * @as(f32, 16.0 * @max(self.dp_ratio, 0.5));
        for (self.state.document.nodes.items) |node| {
            if (node.kind == .reference_image or node.locked) continue;
            const screen = self.projectNodeToScreen(&node) orelse continue;
            const dx = screen[0] - screen_x;
            const dy = screen[1] - screen_y;
            const distance = dx * dx + dy * dy;
            if (distance <= best_distance) {
                best_distance = distance;
                best_id = node.id;
            }
        }
        return best_id;
    }

    fn finishBoxSelection(self: *Runtime, drag: BoxSelectDrag, end_x: f32, end_y: f32) void {
        const min_x = @min(drag.start_x, end_x);
        const max_x = @max(drag.start_x, end_x);
        const min_y = @min(drag.start_y, end_y);
        const max_y = @max(drag.start_y, end_y);
        if (max_x - min_x < 3.0 and max_y - min_y < 3.0) {
            if (!drag.additive) {
                self.state.clearSelection();
                self.setStatus("Selection cleared");
            }
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return;
        }
        const margin: f32 = 6.0 * @max(self.dp_ratio, 0.5);
        var selected: std.ArrayList(Id) = .empty;
        defer selected.deinit(self.allocator);
        if (drag.additive) {
            for (self.state.selectedIds()) |existing| selected.append(self.allocator, existing) catch {};
        }
        for (self.state.document.nodes.items) |node| {
            if (node.kind == .reference_image or node.locked) continue;
            const screen = self.projectNodeToScreen(&node) orelse continue;
            if (screen[0] < min_x - margin or screen[0] > max_x + margin or
                screen[1] < min_y - margin or screen[1] > max_y + margin) continue;
            var already = false;
            for (selected.items) |existing| {
                if (existing.eql(node.id)) {
                    already = true;
                    break;
                }
            }
            if (!already) selected.append(self.allocator, node.id) catch {};
        }
        self.state.setSelection(selected.items);
        self.setSelectionStatus();
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn updateTreeDrag(self: *Runtime, x: f32, y: f32) void {
        const drag = &(self.tree_drag orelse return);
        drag.target_node_index = null;
        drag.target_row_index = null;
        const shell = if (self.editor_shell) |*value| value else return;
        const point = self.shellPointerCoords(x, y);
        const hit = shell.nodeRowHit(point[0], point[1]) orelse return;
        if (hit.node_index >= self.state.document.nodes.items.len) return;
        const target = self.state.document.nodes.items[hit.node_index];
        if (target.locked or target.id.eql(drag.node_id) or self.state.document.isInSubtree(target.id, drag.node_id)) return;
        drag.target_node_index = hit.node_index;
        drag.target_row_index = hit.row_key_index;
        drag.drop_mode = if (hit.y_fraction < 0.25)
            .before
        else if (hit.y_fraction > 0.75)
            .after
        else
            .inside;
        const scale = @max(self.dp_ratio, 0.001);
        drag.target_rect = .{
            hit.rect.x * scale,
            hit.rect.y * scale,
            hit.rect.width * scale,
            hit.rect.height * scale,
        };
    }

    fn finishTreeDrag(self: *Runtime, drag: TreeDrag, x: f32, y: f32) void {
        _ = x;
        _ = y;
        const target_index = drag.target_node_index orelse {
            self.setStatus("Move cancelled");
            return;
        };
        if (target_index >= self.state.document.nodes.items.len) return;
        const target = self.state.document.nodes.items[target_index];
        if (target.locked or target.id.eql(drag.node_id) or self.state.document.isInSubtree(target.id, drag.node_id)) {
            self.setStatus("Invalid drop target");
            return;
        }
        var new_parent: ?Id = null;
        var before_id: ?Id = null;
        var mode_label: []const u8 = "inside";
        switch (drag.drop_mode) {
            .before => {
                new_parent = target.parent;
                before_id = target.id;
                mode_label = "before";
            },
            .after => {
                new_parent = target.parent;
                before_id = self.nextSiblingId(target.id);
                mode_label = "after";
            },
            .inside => {
                new_parent = target.id;
                before_id = null;
                mode_label = "inside";
            },
        }
        const changed = self.state.moveNode(drag.node_id, new_parent, before_id) catch |err| {
            self.setStatusFmt("Move failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            const moved_name = if (self.state.document.findNodeConst(drag.node_id)) |node| node.name else "node";
            _ = self.state.selectNode(drag.node_id);
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Moved {s} {s} {s}", .{ moved_name, mode_label, target.name });
        }
    }

    fn drawTreeDropOverlay(self: *Runtime) void {
        if (self.state.playing) return;
        const drag = self.tree_drag orelse return;
        if (!drag.active or drag.target_node_index == null) return;
        const rect = drag.target_rect;
        if (rect[2] <= 1 or rect[3] <= 1) return;
        self.overlay_vertices.clearRetainingCapacity();
        const accent = types.Color{ .r = 0.35, .g = 0.88, .b = 1.0, .a = 0.95 };
        const fill = types.Color{ .r = 0.25, .g = 0.82, .b = 1.0, .a = 0.16 };
        const thickness = @max(2.0, self.dp_ratio * 2.0);
        switch (drag.drop_mode) {
            .before => appendOverlayLine(
                &self.overlay_vertices,
                self.allocator,
                .{ .x = rect[0], .y = rect[1] },
                .{ .x = rect[0] + rect[2], .y = rect[1] },
                thickness,
                accent,
            ),
            .after => appendOverlayLine(
                &self.overlay_vertices,
                self.allocator,
                .{ .x = rect[0], .y = rect[1] + rect[3] },
                .{ .x = rect[0] + rect[2], .y = rect[1] + rect[3] },
                thickness,
                accent,
            ),
            .inside => appendOverlayQuad(
                &self.overlay_vertices,
                self.allocator,
                .{ .x = rect[0], .y = rect[1] },
                .{ .x = rect[0] + rect[2], .y = rect[1] },
                .{ .x = rect[0] + rect[2], .y = rect[1] + rect[3] },
                .{ .x = rect[0], .y = rect[1] + rect[3] },
                fill,
            ),
        }
        if (self.overlay_vertices.items.len == 0) return;
        self.renderer.beginOverlay(self.width, self.height);
        const screen = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), screen, false);
    }

    fn updateAssetDrag(self: *Runtime, x: f32, y: f32) void {
        const drag = &(self.asset_drag orelse return);
        drag.target = .none;
        drag.target_node_id = null;
        drag.target_rect = null;
        if (self.pointInViewport(x, y) != null) {
            drag.target = .viewport;
            const rect = self.viewport_rect;
            drag.target_rect = .{ @floatFromInt(rect[0]), @floatFromInt(rect[1]), @floatFromInt(rect[2]), @floatFromInt(rect[3]) };
            return;
        }
        const shell = if (self.editor_shell) |*value| value else return;
        const point = self.shellPointerCoords(x, y);
        const hit = shell.nodeRowHit(point[0], point[1]) orelse return;
        if (hit.node_index >= self.state.document.nodes.items.len) return;
        const node = self.state.document.nodes.items[hit.node_index];
        drag.target = .tree;
        drag.target_node_id = node.id;
        const scale = @max(self.dp_ratio, 0.001);
        drag.target_rect = .{
            hit.rect.x * scale,
            hit.rect.y * scale,
            hit.rect.width * scale,
            hit.rect.height * scale,
        };
    }

    fn finishAssetDrag(self: *Runtime, drag: AssetDrag, x: f32, y: f32) void {
        if (drag.target == .none) {
            self.setStatus("Asset drop cancelled");
            return;
        }
        var parent: ?Id = null;
        var position = self.defaultPlacementPosition();
        var target_node: ?Id = null;
        if (drag.target == .viewport) {
            position = self.viewportDropPosition(x, y) orelse position;
        } else if (drag.target == .tree) {
            const node_id = drag.target_node_id orelse {
                self.setStatus("Asset drop target is unavailable");
                return;
            };
            const node = self.state.document.findNodeConst(node_id) orelse {
                self.setStatus("Asset drop target no longer exists");
                return;
            };
            target_node = node.id;
            if (self.asset_catalog.items.len > drag.asset_index and self.asset_catalog.items[drag.asset_index].kind == .script) {
                parent = node.parent;
            } else {
                parent = node.id;
            }
            position = node.transform.position;
        }
        self.placeAsset(drag.asset_index, parent, position, target_node);
    }

    fn drawAssetDropOverlay(self: *Runtime) void {
        if (self.state.playing) return;
        const drag = self.asset_drag orelse return;
        if (!drag.active or drag.target == .none) return;
        const rect = drag.target_rect orelse return;
        if (rect[2] <= 1 or rect[3] <= 1) return;
        self.overlay_vertices.clearRetainingCapacity();
        const fill = types.Color{ .r = 0.35, .g = 0.88, .b = 1.0, .a = 0.14 };
        const border = types.Color{ .r = 0.35, .g = 0.88, .b = 1.0, .a = 0.95 };
        const thickness = @max(2.0, self.dp_ratio * 2.0);
        appendOverlayQuad(
            &self.overlay_vertices,
            self.allocator,
            .{ .x = rect[0], .y = rect[1] },
            .{ .x = rect[0] + rect[2], .y = rect[1] },
            .{ .x = rect[0] + rect[2], .y = rect[1] + rect[3] },
            .{ .x = rect[0], .y = rect[1] + rect[3] },
            fill,
        );
        appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = rect[0], .y = rect[1] }, .{ .x = rect[0] + rect[2], .y = rect[1] }, thickness, border);
        appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = rect[0] + rect[2], .y = rect[1] }, .{ .x = rect[0] + rect[2], .y = rect[1] + rect[3] }, thickness, border);
        appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = rect[0] + rect[2], .y = rect[1] + rect[3] }, .{ .x = rect[0], .y = rect[1] + rect[3] }, thickness, border);
        appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = rect[0], .y = rect[1] + rect[3] }, .{ .x = rect[0], .y = rect[1] }, thickness, border);
        if (self.overlay_vertices.items.len == 0) return;
        self.renderer.beginOverlay(self.width, self.height);
        const screen = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), screen, false);
    }

    fn rotatePointAroundAxis(position: [3]f32, pivot: [3]f32, axis_index: usize, radians: f32) [3]f32 {
        var p = [3]f32{ position[0] - pivot[0], position[1] - pivot[1], position[2] - pivot[2] };
        const c = @cos(radians);
        const s = @sin(radians);
        switch (axis_index) {
            0 => {
                const y = p[1] * c - p[2] * s;
                const z = p[1] * s + p[2] * c;
                p[1] = y;
                p[2] = z;
            },
            1 => {
                const x = p[0] * c + p[2] * s;
                const z = -p[0] * s + p[2] * c;
                p[0] = x;
                p[2] = z;
            },
            2 => {
                const x = p[0] * c - p[1] * s;
                const y = p[0] * s + p[1] * c;
                p[0] = x;
                p[1] = y;
            },
            else => {},
        }
        return .{ pivot[0] + p[0], pivot[1] + p[1], pivot[2] + p[2] };
    }

    fn beginGizmoDrag(
        self: *Runtime,
        axis: gizmo.Axis,
        local: gizmo.ScreenPoint,
        node: *const scene_document.SceneNode,
        arm: ?gizmo.ArmOnScreen,
        ring: ?gizmo.RingOnScreen,
        arm_length_world: f32,
    ) void {
        if (self.prefab_selection != null) return;
        var eligible_count: usize = 0;
        for (self.state.selectedIds()) |id| {
            const candidate = self.state.document.findNodeConst(id) orelse continue;
            if (candidate.kind != .reference_image and !candidate.locked) eligible_count += 1;
        }
        if (eligible_count == 0) return;
        const drag_nodes = self.allocator.alloc(GizmoDragNode, eligible_count) catch return;
        var write: usize = 0;
        for (self.state.selectedIds()) |id| {
            const candidate = self.state.document.findNodeConst(id) orelse continue;
            if (candidate.kind == .reference_image or candidate.locked) continue;
            drag_nodes[write] = .{ .id = id, .start_transform = candidate.transform };
            write += 1;
        }
        if (write != eligible_count) {
            self.allocator.free(drag_nodes);
            return;
        }
        const pivot = self.selectionPivot() orelse node.transform.position;
        self.gizmo_drag = .{
            .mode = self.state.gizmo,
            .axis = axis,
            .node_id = node.id,
            .start_local = local,
            .start_transform = node.transform,
            .pivot = pivot,
            .nodes = drag_nodes,
            .arm = arm,
            .ring = ring,
            .arm_length_world = arm_length_world,
        };
        self.active_gizmo_axis = axis;
        self.redraw_requested = true;
    }

    fn applyGizmoDrag(self: *Runtime, x: f32, y: f32) void {
        const drag = &(self.gizmo_drag orelse return);
        const local = self.pointInViewport(x, y) orelse return;
        const delta = gizmo.ScreenPoint{ .x = local.x - drag.start_local.x, .y = local.y - drag.start_local.y };
        const axis_index = drag.axis.index();
        switch (drag.mode) {
            .move => {
                const arm = drag.arm orelse return;
                const raw_amount = gizmo.distanceDragged(delta, arm, drag.arm_length_world);
                var amount = raw_amount;
                if (self.snappingActive()) {
                    const start_position = drag.start_transform.position[axis_index];
                    amount = self.snapValue(start_position + raw_amount, self.snap_move) - start_position;
                }
                for (drag.nodes) |drag_node| {
                    const node = self.state.document.findNode(drag_node.id) orelse continue;
                    var next = drag_node.start_transform;
                    next.position[axis_index] += amount;
                    node.transform = next;
                }
            },
            .rotate => {
                const ring = drag.ring orelse return;
                const raw_radians = gizmo.radiansDragged(drag.start_local, local, &ring);
                var degrees = raw_radians * 180.0 / @as(f32, std.math.pi);
                if (self.snappingActive()) {
                    const start_angle = drag.start_transform.rotation_degrees[axis_index];
                    degrees = self.snapValue(start_angle + degrees, self.snap_rotate) - start_angle;
                }
                const radians = degrees * @as(f32, std.math.pi) / 180.0;
                for (drag.nodes) |drag_node| {
                    const node = self.state.document.findNode(drag_node.id) orelse continue;
                    var next = drag_node.start_transform;
                    next.position = rotatePointAroundAxis(drag_node.start_transform.position, drag.pivot, axis_index, radians);
                    next.rotation_degrees[axis_index] += degrees;
                    node.transform = next;
                }
            },
            .scale => {
                const arm = drag.arm orelse return;
                const raw_factor = gizmo.scaleFactorFromDrag(delta, arm);
                var factor = raw_factor;
                if (self.snappingActive()) {
                    const start_scale = @max(drag.start_transform.scale[axis_index], 0.001);
                    const snapped_scale = @max(self.snapValue(start_scale * raw_factor, self.snap_scale), 0.001);
                    factor = snapped_scale / start_scale;
                }
                for (drag.nodes) |drag_node| {
                    const node = self.state.document.findNode(drag_node.id) orelse continue;
                    var next = drag_node.start_transform;
                    next.scale[axis_index] = @max(0.01, drag_node.start_transform.scale[axis_index] * factor);
                    next.position[axis_index] = drag.pivot[axis_index] + (drag_node.start_transform.position[axis_index] - drag.pivot[axis_index]) * factor;
                    node.transform = next;
                }
            },
            .none => return,
        }
        self.preview_dirty = true;
        self.ui_model_dirty = true;
    }

    fn finishGizmoDrag(self: *Runtime) void {
        const drag = self.gizmo_drag orelse return;
        self.gizmo_drag = null;
        self.active_gizmo_axis = null;
        defer if (drag.nodes.len != 0) self.allocator.free(drag.nodes);
        var requests: std.ArrayList(editor.history.TransformChangeRequest) = .empty;
        defer requests.deinit(self.allocator);
        var moved_count: usize = 0;
        for (drag.nodes) |drag_node| {
            const node = self.state.document.findNode(drag_node.id) orelse continue;
            const final = node.transform;
            if (final.eql(drag_node.start_transform)) continue;
            requests.append(self.allocator, .{ .id = drag_node.id, .transform = final }) catch {
                for (drag.nodes) |restore_node| {
                    if (self.state.document.findNode(restore_node.id)) |document_node| document_node.transform = restore_node.start_transform;
                }
                return;
            };
            node.transform = drag_node.start_transform;
            moved_count += 1;
        }
        if (requests.items.len == 0) return;
        const label = if (moved_count == 1) switch (drag.mode) {
            .move => "Move node",
            .rotate => "Rotate node",
            .scale => "Scale node",
            .none => "Transform node",
        } else switch (drag.mode) {
            .move => "Move nodes",
            .rotate => "Rotate nodes",
            .scale => "Scale nodes",
            .none => "Transform nodes",
        };
        if (self.state.applyTransformChanges(label, requests.items)) |changed| {
            if (changed) {
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                if (moved_count == 1) {
                    if (self.state.document.findNodeConst(drag.node_id)) |node| self.setStatusFmt("Moved {s}", .{node.name});
                } else {
                    self.setStatusFmt("Transformed {d} nodes", .{moved_count});
                }
            }
        } else |err| {
            for (requests.items) |request| {
                if (self.state.document.findNode(request.id)) |node| node.transform = request.transform;
            }
            self.setStatusFmt("transform commit failed: {s}", .{@errorName(err)});
        }
    }

    fn applyCameraDrag(self: *Runtime, x: f32, y: f32) void {
        const drag = self.camera_drag orelse return;
        const dx = (x - drag.start_x) / @max(self.dp_ratio, 0.001);
        const dy = (y - drag.start_y) / @max(self.dp_ratio, 0.001);
        const offset = vsub(drag.start_eye, drag.start_target);
        const distance = vlength(offset);
        if (distance < 0.001) return;
        self.camera_manual_override = true;
        if (drag.button == 1) {
            var yaw = std.math.atan2(offset[0], offset[2]);
            var pitch = std.math.asin(std.math.clamp(offset[1] / distance, -0.999, 0.999));
            yaw -= dx * 0.008;
            pitch = std.math.clamp(pitch + dy * 0.008, -1.45, 1.45);
            const horizontal = @cos(pitch) * distance;
            self.camera_target = drag.start_target;
            self.camera_eye = .{
                drag.start_target[0] + @sin(yaw) * horizontal,
                drag.start_target[1] + @sin(pitch) * distance,
                drag.start_target[2] + @cos(yaw) * horizontal,
            };
        } else {
            const forward = vnormalize(vsub(drag.start_target, drag.start_eye));
            const right = vnormalize(vcross(forward, self.camera_up));
            const up_true = vcross(right, forward);
            const amount = distance * 0.0018;
            const movement = vadd(vscale(right, -dx * amount), vscale(up_true, dy * amount));
            self.camera_target = vadd(drag.start_target, movement);
            self.camera_eye = vadd(drag.start_eye, movement);
        }
        self.redraw_requested = true;
    }

    fn zoomCamera(self: *Runtime, dy: f32) void {
        self.zoomCameraByScale(@exp(std.math.clamp(dy * 0.0035, -2.0, 2.0)));
    }

    fn zoomCameraByScale(self: *Runtime, scale: f32) void {
        const offset = vsub(self.camera_eye, self.camera_target);
        const distance = vlength(offset);
        if (distance < 0.001) return;
        const next_distance = std.math.clamp(distance * scale, 0.1, 1000.0);
        self.camera_eye = vadd(self.camera_target, vscale(offset, next_distance / distance));
        self.camera_manual_override = true;
        self.redraw_requested = true;
    }

    fn panCameraByPixels(self: *Runtime, dx: f32, dy: f32) void {
        const offset = vsub(self.camera_eye, self.camera_target);
        const distance = vlength(offset);
        if (distance < 0.001) return;
        const forward = vnormalize(vsub(self.camera_target, self.camera_eye));
        const right = vnormalize(vcross(forward, self.camera_up));
        const up_true = vcross(right, forward);
        const scale = distance * 0.0018 / @max(self.dp_ratio, 0.001);
        const movement = vadd(vscale(right, -dx * scale), vscale(up_true, dy * scale));
        self.camera_target = vadd(self.camera_target, movement);
        self.camera_eye = vadd(self.camera_eye, movement);
        self.camera_manual_override = true;
        self.redraw_requested = true;
    }

    fn handleTilePointerDown(self: *Runtime, local: gizmo.ScreenPoint, x: f64, y: f64) bool {
        if (self.state.tool != .brush and self.state.tool != .eraser and self.state.tool != .rectangle and self.state.tool != .flood_fill and self.state.tool != .eyedropper) return false;
        const name = self.active_tilemap_name orelse return false;
        const tilemap = self.findTilemapMut(name) orelse return false;
        if (self.active_layer_index >= tilemap.asset.layers.items.len) return false;
        const layer = &tilemap.asset.layers.items[self.active_layer_index];
        if (!layer.visible or layer.locked) return false;
        const width: i32 = @intCast(tilemap.asset.width);
        const height: i32 = @intCast(tilemap.asset.height);
        const world = viewport_2d.screenToWorld(self.editor_camera_2d, self.viewport2D(), .{ @floatCast(x), @floatCast(y) });
        const hit = if (layer.kind == .auto_tile) viewport_2d.nearestSample(world, .{ 0, 0 }, tilemap.asset.tile_size) else viewport_2d.worldToTile(world, .{ 0, 0 }, tilemap.asset.tile_size);
        if (hit.x < 0 or hit.y < 0 or hit.x >= width or hit.y >= height) return true;
        if (self.state.tool == .eyedropper) {
            const cell: usize = @intCast(@as(u64, @intCast(hit.y)) * tilemap.asset.width + @as(u64, @intCast(hit.x)));
            const value = tilemap.asset.sourceValue(self.active_layer_index, cell) catch return true;
            if (layer.kind == .plain and value != 0) self.palette_tile = value;
            self.setStatusFmt("Picked tile {d}", .{self.palette_tile});
            return true;
        }
        if (self.state.tool == .flood_fill) {
            self.fillTileRegion(name, self.active_layer_index, hit.x, hit.y);
            return true;
        }
        self.stroke = .{
            .tilemap_name = self.allocator.dupe(u8, name) catch return false,
            .layer_index = self.active_layer_index,
            .tool = self.state.tool,
            .start_x = hit.x,
            .start_y = hit.y,
            .last_x = hit.x,
            .last_y = hit.y,
        };
        self.applyStrokePoint(hit.x, hit.y);
        self.syncAuthoredTilemaps();
        _ = local;
        return true;
    }

    fn finishTileStroke(self: *Runtime) void {
        var stroke = self.stroke orelse return;
        self.stroke = null;
        defer stroke.deinit(self.allocator);
        const tilemap = self.findTilemapMut(stroke.tilemap_name) orelse return;
        if (stroke.tool == .rectangle) {
            const min_x = @min(stroke.start_x, stroke.last_x);
            const max_x = @max(stroke.start_x, stroke.last_x);
            const min_y = @min(stroke.start_y, stroke.last_y);
            const max_y = @max(stroke.start_y, stroke.last_y);
            var y = min_y;
            while (y <= max_y) : (y += 1) {
                var x = min_x;
                while (x <= max_x) : (x += 1) self.applyStrokePoint(x, y);
            }
        }
        var entries: std.ArrayList(tile_assets.PatchEntry) = .empty;
        defer entries.deinit(self.allocator);
        var iterator = stroke.before_values.iterator();
        while (iterator.next()) |entry| {
            const index = entry.key_ptr.*;
            const after = tilemap.asset.sourceValue(stroke.layer_index, @intCast(index)) catch continue;
            if (after == entry.value_ptr.*) continue;
            entries.append(self.allocator, .{
                .index = index,
                .before = entry.value_ptr.*,
                .after = after,
            }) catch return;
        }
        if (entries.items.len == 0) return;
        const kind = tilemap.asset.layers.items[stroke.layer_index].kind;
        _ = self.state.recordTilemapPatch(stroke.tilemap_name, stroke.layer_index, kind, entries.items, "Tile brush stroke") catch {
            tile_assets.applyPatch(&tilemap.asset, stroke.layer_index, entries.items, false) catch {};
            self.syncAuthoredTilemaps();
            self.setStatus("Could not record tile stroke");
            return;
        };
        self.project.markTileAssetDirty(stroke.tilemap_name);
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn fillTileRegion(self: *Runtime, name: []const u8, layer_index: usize, start_x: i32, start_y: i32) void {
        const tilemap = self.findTilemapMut(name) orelse return;
        const layer = &tilemap.asset.layers.items[layer_index];
        if (layer.kind != .plain) {
            self.setStatus("Flood fill currently needs a plain layer");
            return;
        }
        const start: usize = @intCast(@as(u64, @intCast(start_y)) * tilemap.asset.width + @as(u64, @intCast(start_x)));
        const target = layer.plain_tiles[start];
        if (target == self.palette_tile) return;
        const count = tilemap.asset.cellCount();
        const seen = self.allocator.alloc(bool, count) catch return;
        defer self.allocator.free(seen);
        @memset(seen, false);
        var queue: std.ArrayList(u32) = .empty;
        defer queue.deinit(self.allocator);
        var updates: std.ArrayList(tile_assets.CellUpdate) = .empty;
        defer updates.deinit(self.allocator);
        queue.append(self.allocator, @intCast(start)) catch return;
        seen[start] = true;
        while (queue.items.len > 0) {
            const index = queue.pop().?;
            if (layer.plain_tiles[index] != target) continue;
            updates.append(self.allocator, .{ .index = index, .value = self.palette_tile }) catch return;
            const px: i32 = @intCast(index % tilemap.asset.width);
            const py: i32 = @intCast(index / tilemap.asset.width);
            for ([4][2]i32{ .{ px - 1, py }, .{ px + 1, py }, .{ px, py - 1 }, .{ px, py + 1 } }) |point| {
                if (point[0] < 0 or point[1] < 0 or point[0] >= @as(i32, @intCast(tilemap.asset.width)) or point[1] >= @as(i32, @intCast(tilemap.asset.height))) continue;
                const next: usize = @intCast(@as(u64, @intCast(point[1])) * tilemap.asset.width + @as(u64, @intCast(point[0])));
                if (seen[next]) continue;
                seen[next] = true;
                queue.append(self.allocator, @intCast(next)) catch return;
            }
        }
        const patch = tile_assets.applyLayerPatch(self.allocator, &tilemap.asset, layer_index, updates.items) catch return;
        if (patch) |entries| {
            defer self.allocator.free(entries);
            _ = self.state.recordTilemapPatch(name, layer_index, .plain, entries, "Tile fill") catch {
                tile_assets.applyPatch(&tilemap.asset, layer_index, entries, false) catch {};
                self.setStatus("Could not record fill in undo history");
                return;
            };
            self.project.markTileAssetDirty(name);
            self.syncAuthoredTilemaps();
            self.preview_dirty = true;
            self.redraw_requested = true;
        }
    }

    fn applyStrokePoint(self: *Runtime, x: i32, y: i32) void {
        const stroke = if (self.stroke) |*active| active else return;
        const tilemap = self.findTilemapMut(stroke.tilemap_name) orelse return;
        const layer = &tilemap.asset.layers.items[stroke.layer_index];
        const width: i32 = @intCast(tilemap.asset.width);
        const height: i32 = @intCast(tilemap.asset.height);
        if (x < 0 or y < 0 or x >= width or y >= height) return;
        const index: u32 = @intCast(@as(u64, @intCast(y)) * tilemap.asset.width + @as(u64, @intCast(x)));
        const before = tilemap.asset.sourceValue(stroke.layer_index, @intCast(index)) catch return;
        const before_entry = stroke.before_values.getOrPut(self.allocator, index) catch return;
        if (!before_entry.found_existing) before_entry.value_ptr.* = before;
        const value: u32 = if (stroke.tool == .eraser) 0 else if (layer.kind == .auto_tile) 1 else self.palette_tile;
        _ = tilemap.asset.setSourceValue(stroke.layer_index, @intCast(index), value) catch return;
        self.project.markTileAssetDirty(stroke.tilemap_name);
        self.preview_dirty = true;
        self.redraw_requested = true;
    }

    fn continueTileStroke(self: *Runtime, x: f32, y: f32) void {
        const stroke = if (self.stroke) |*active| active else return;
        const tilemap = self.findTilemap(stroke.tilemap_name) orelse return;
        const world = viewport_2d.screenToWorld(self.editor_camera_2d, self.viewport2D(), .{ x, y });
        const kind = tilemap.asset.layers.items[stroke.layer_index].kind;
        const hit = if (kind == .auto_tile) viewport_2d.nearestSample(world, .{ 0, 0 }, tilemap.asset.tile_size) else viewport_2d.worldToTile(world, .{ 0, 0 }, tilemap.asset.tile_size);
        if (stroke.tool == .rectangle) {
            stroke.last_x = hit.x;
            stroke.last_y = hit.y;
            self.redraw_requested = true;
            return;
        }
        var cx = stroke.last_x;
        var cy = stroke.last_y;
        const dx: i32 = @intCast(@abs(hit.x - cx));
        const sx: i32 = if (cx < hit.x) 1 else -1;
        const dy: i32 = -@as(i32, @intCast(@abs(hit.y - cy)));
        const sy: i32 = if (cy < hit.y) 1 else -1;
        var err = dx + dy;
        while (true) {
            self.applyStrokePoint(cx, cy);
            if (cx == hit.x and cy == hit.y) break;
            const twice = 2 * err;
            if (twice >= dy) {
                err += dy;
                cx += sx;
            }
            if (twice <= dx) {
                err += dx;
                cy += sy;
            }
        }
        self.syncAuthoredTilemaps();
        if (self.stroke) |*active| {
            active.last_x = hit.x;
            active.last_y = hit.y;
        }
    }

    pub fn pointerMove(self: *Runtime, x: f32, y: f32) void {
        self.pointerMoveId(x, y, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerMoveId(self: *Runtime, x: f32, y: f32, pointer_id: c_int) void {
        if (!self.initialized) return;
        self.last_pointer = .{ x, y };
        self.markInput();
        if (self.player_mode) {
            if (self.activeUiWorld()) |world| {
                const point = self.uiPointerCoords(x, y);
                _ = self.ui_input.pointerMoveId(world, point[0], point[1], pointer_id);
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                _ = self.codeEditorHandlePointerMove(x, y, pointer_id);
                return;
            }
        }
        if (self.pixel_editor != null) {
            self.pixelEditorPointerMove(x, y, pointer_id);
            return;
        }
        if (self.tree_drag) |*drag| {
            const threshold = @max(6.0 * self.dp_ratio, 4.0);
            if (!drag.active and (@abs(x - drag.start_x) > threshold or @abs(y - drag.start_y) > threshold)) {
                drag.active = true;
                if (self.editor_shell) |*shell| shell.cancelPointer();
            }
            if (drag.active) {
                self.updateTreeDrag(x, y);
                self.redraw_requested = true;
                return;
            }
        }
        if (self.asset_drag) |*drag| {
            const threshold = @max(6.0 * self.dp_ratio, 4.0);
            if (!drag.active and (@abs(x - drag.start_x) > threshold or @abs(y - drag.start_y) > threshold)) {
                drag.active = true;
                if (self.editor_shell) |*shell| shell.cancelPointer();
            }
            if (drag.active) {
                self.updateAssetDrag(x, y);
                self.redraw_requested = true;
                return;
            }
        }
        if (self.editor_shell) |*shell| {
            const point = self.shellPointerCoords(x, y);
            const consumed = shell.pointerMoveId(point[0], point[1], pointer_id);
            self.processShellActions();
            if (consumed) {
                self.redraw_requested = true;
                return;
            }
            if (self.command_palette_open or self.shortcuts_open or self.asset_picker != null) {
                self.redraw_requested = true;
                return;
            }
        }
        if (self.activeUiWorld()) |world| {
            const point = self.uiPointerCoords(x, y);
            _ = self.ui_input.pointerMoveId(world, point[0], point[1], pointer_id);
            if (self.ui_input.capture != null) {
                self.redraw_requested = true;
                return;
            }
        }
        self.hover_tile = null;
        if (self.camera_matches_2d and self.pointInViewport(x, y) != null) {
            if (self.active_tilemap_name) |tilemap_name| {
                if (self.findTilemap(tilemap_name)) |tilemap| {
                    if (self.active_layer_index < tilemap.asset.layers.items.len) {
                        const layer = tilemap.asset.layers.items[self.active_layer_index];
                        const world = viewport_2d.screenToWorld(self.editor_camera_2d, self.viewport2D(), .{ x, y });
                        const hit = if (layer.kind == .auto_tile)
                            viewport_2d.nearestSample(world, .{ 0, 0 }, tilemap.asset.tile_size)
                        else
                            viewport_2d.worldToTile(world, .{ 0, 0 }, tilemap.asset.tile_size);
                        if (hit.x >= 0 and hit.y >= 0 and hit.x < @as(i32, @intCast(tilemap.asset.width)) and hit.y < @as(i32, @intCast(tilemap.asset.height))) {
                            self.hover_tile = hit;
                        }
                    }
                }
            }
        }
        if (self.viewportInteractive()) {
            if (self.level_point_drag != null) {
                if (self.pointInViewport(x, y)) |local| self.updateLevelPointDrag(local);
                self.redraw_requested = true;
                return;
            }
            if (self.stroke != null and self.pointInViewport(x, y) != null) {
                self.continueTileStroke(x, y);
            } else if (self.camera_2d_pan) |*pan| {
                const viewport = self.viewport2D();
                viewport_2d.panByPixels(&self.editor_camera_2d, viewport, x - pan.last_x, y - pan.last_y);
                pan.last_x = x;
                pan.last_y = y;
                self.camera_2d_manual = true;
                self.redraw_requested = true;
            } else if (self.gizmo_drag != null) {
                self.applyGizmoDrag(x, y);
            } else if (self.camera_drag != null) {
                self.applyCameraDrag(x, y);
            }
        }
        if (self.box_select) |*box| {
            box.current_x = x;
            box.current_y = y;
            self.redraw_requested = true;
        }
    }

    pub fn pointerDown(self: *Runtime, x: f32, y: f32, button: c_int) void {
        self.pointerDownWithModifiers(x, y, button, 0);
    }

    pub fn pointerDownWithModifiers(self: *Runtime, x: f32, y: f32, button: c_int, modifiers: c_int) void {
        self.pointerDownWithModifiersId(x, y, button, modifiers, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerDownWithModifiersId(self: *Runtime, x: f32, y: f32, button: c_int, modifiers: c_int, pointer_id: c_int) void {
        self.pointerDownInternal(x, y, button, modifiers, false, pointer_id);
    }

    pub fn pointerDownWithModifiersTouchId(self: *Runtime, x: f32, y: f32, button: c_int, modifiers: c_int, pointer_id: c_int) void {
        self.pointerDownInternal(x, y, button, modifiers, true, pointer_id);
    }

    /// Touch presses in Play drive look drags instead of a synthetic Use click; HUD widgets
    /// still take the press through the shared UI input above the viewport.
    pub fn pointerDownTouch(self: *Runtime, x: f32, y: f32) void {
        self.pointerDownTouchId(x, y, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerDownTouchId(self: *Runtime, x: f32, y: f32, pointer_id: c_int) void {
        self.pointerDownInternal(x, y, 0, 0, true, pointer_id);
    }

    fn pointerDownInternal(self: *Runtime, x: f32, y: f32, button: c_int, modifiers: c_int, touch: bool, pointer_id: c_int) void {
        if (!self.initialized) return;
        self.pointer_modifiers = modifiers;
        self.last_pointer = .{ x, y };
        self.markInput();
        if (self.player_mode) {
            if (self.activeUiWorld()) |world| {
                const point = self.uiPointerCoords(x, y);
                const consumed = if (touch)
                    self.ui_input.pointerDownTouchId(world, point[0], point[1], button, pointer_id)
                else
                    self.ui_input.pointerDownId(world, point[0], point[1], button, pointer_id);
                if (self.ui_input.edit != null) self.requestTextInputShow();
                if (consumed) self.redraw_requested = true;
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                _ = self.codeEditorHandlePointerDown(x, y, button, pointer_id, touch);
                return;
            }
        }
        if (self.pixel_editor != null) {
            self.pixelEditorPointerDown(x, y, button, touch, pointer_id);
            return;
        }
        if (!self.state.playing and button == 0 and !self.command_palette_open and !self.shortcuts_open and self.asset_picker == null) {
            if (self.editor_shell) |*shell| {
                const point = self.shellPointerCoords(x, y);
                // Touch drags on an asset row body must reach the shell so they can scroll
                // the panel, matching the scene graph where only the handle starts a drag.
                if (!touch) {
                    if (shell.assetRowHit(point[0], point[1])) |hit| {
                        self.ensureAssetCatalog();
                        if (hit.asset_index < self.asset_catalog.items.len) {
                            self.asset_drag = .{
                                .asset_index = hit.asset_index,
                                .start_x = x,
                                .start_y = y,
                            };
                        }
                    }
                }
                if (shell.nodeRowHandleHit(point[0], point[1])) |hit| {
                    if (hit.node_index < self.state.document.nodes.items.len) {
                        const node = self.state.document.nodes.items[hit.node_index];
                        if (!node.locked) {
                            self.tree_drag = .{
                                .node_id = node.id,
                                .start_x = x,
                                .start_y = y,
                            };
                        }
                    }
                }
            }
        }
        if (self.editor_shell) |*shell| {
            const point = self.shellPointerCoords(x, y);
            const consumed = if (touch)
                shell.pointerDownTouchId(point[0], point[1], button, pointer_id)
            else
                shell.pointerDownId(point[0], point[1], button, pointer_id);
            self.processShellActions();
            if (self.editor_shell != null and self.editor_shell.?.input.edit != null) self.requestTextInputShow();
            if (consumed) {
                self.redraw_requested = true;
                return;
            }
            if (self.command_palette_open or self.shortcuts_open or self.asset_picker != null) {
                self.redraw_requested = true;
                return;
            }
        }
        if (self.activeUiWorld()) |world| {
            const point = self.uiPointerCoords(x, y);
            const consumed = if (touch)
                self.ui_input.pointerDownTouchId(world, point[0], point[1], button, pointer_id)
            else
                self.ui_input.pointerDownId(world, point[0], point[1], button, pointer_id);
            if (self.ui_input.edit != null) self.requestTextInputShow();
            if (consumed) {
                self.redraw_requested = true;
                return;
            }
        }
        if (self.state.playing and self.viewportInteractive() and button == 0) {
            if (!touch) {
                if (self.pointInViewport(x, y)) |local| {
                    if (self.play.isRunning()) self.scripts.pulseUse();
                    if (self.pickPlayEntityAt(local)) |entity| {
                        self.selectPlayEntity(entity);
                    } else if (self.play_selection != null) {
                        self.clearPlaySelection();
                        self.state.clearSelection();
                        self.ui_model_dirty = true;
                        self.setStatus("Play selection cleared");
                    }
                }
            }
            return;
        }
        if (!self.state.playing and self.viewportInteractive()) {
            if (self.pointInViewport(x, y)) |local| {
                if (self.camera_matches_2d) {
                    if (button == 1 or button == 2) {
                        self.camera_2d_pan = .{ .button = button, .last_x = x, .last_y = y };
                        self.redraw_requested = true;
                        return;
                    }
                    if (button == 0) {
                        if (self.handleTilePointerDown(local, x, y)) {
                            return;
                        }
                        if (self.state.tool == .select) {
                            if (self.pickNode2DAt(x, y)) |picked| {
                                self.applyNodeSelection(picked, false);
                                self.ui_model_dirty = true;
                                return;
                            }
                            const mode = self.currentSelectionMode();
                            self.box_select = .{
                                .start_x = x,
                                .start_y = y,
                                .current_x = x,
                                .current_y = y,
                                .additive = mode.additive or mode.toggle,
                            };
                            self.redraw_requested = true;
                        }
                    }
                    return;
                }
                if (button == 0) {
                    if (self.state.tool == .walls) {
                        if (self.handleWallToolClick(local)) return;
                    }
                    if (self.state.tool == .select and self.beginLevelPointDrag(local)) return;
                    if (self.state.gizmo != .none) {
                        if (self.currentGizmoFrame()) |gizmo_frame| {
                            const axis: ?gizmo.Axis = switch (self.state.gizmo) {
                                .move, .scale => gizmo.armUnderPointerScaled(local, &gizmo_frame, self.dp_ratio),
                                .rotate => gizmo.ringUnderPointerScaled(local, &gizmo_frame, self.dp_ratio),
                                .none => null,
                            };
                            if (axis) |hit_axis| {
                                const index = hit_axis.index();
                                const arm = gizmo_frame.arms[index];
                                const ring = gizmo_frame.rings[index];
                                const can_drag = switch (self.state.gizmo) {
                                    .move, .scale => arm != null,
                                    .rotate => ring != null,
                                    .none => false,
                                };
                                if (can_drag) {
                                    if (self.selectedNode()) |node| {
                                        self.beginGizmoDrag(hit_axis, local, node, arm, ring, gizmo_frame.arm_length_world);
                                        return;
                                    }
                                }
                            }
                        }
                    }
                    if (self.state.tool == .select and self.selectedNodeIsLevel() and self.pickLevelElementAt(local)) return;
                    if (self.pickNodeAt(local)) |picked| {
                        self.applyNodeSelection(picked, false);
                        if (self.state.document.findNodeConst(picked)) |picked_node| {
                            if (picked_node.kind == .level) {
                                if (picked_node.level_asset) |asset_name| self.replaceOptionalName(&self.level_asset_name, asset_name);
                            }
                        }
                        self.ui_model_dirty = true;
                    } else {
                        const mode = self.currentSelectionMode();
                        self.box_select = .{
                            .start_x = x,
                            .start_y = y,
                            .current_x = x,
                            .current_y = y,
                            .additive = mode.additive or mode.toggle,
                        };
                        self.redraw_requested = true;
                    }
                } else if (button == 1 or button == 2) {
                    self.camera_drag = .{
                        .button = button,
                        .start_x = x,
                        .start_y = y,
                        .start_eye = self.camera_eye,
                        .start_target = self.camera_target,
                    };
                }
            }
        }
    }

    pub fn cancelPointerId(self: *Runtime, pointer_id: c_int) void {
        if (!self.initialized) return;
        self.markInput();
        if (!self.player_mode and self.pixel_editor != null) {
            self.pixelEditorCancelPointer(pointer_id);
            self.ui_input.cancelPointerId(pointer_id);
            return;
        }
        if (!self.player_mode) {
            if (self.editor_shell) |*shell| shell.cancelPointerId(pointer_id);
            if (self.code_editor) |*state| {
                if (state.open) {
                    if (state.pointer_down and state.pointer_id == pointer_id) {
                        state.pointer_down = false;
                        state.pointer_dragging = false;
                        state.pointer_touch = false;
                    }
                    state.stopScroll();
                }
            }
        }
        self.ui_input.cancelPointerId(pointer_id);
    }

    pub fn pointerUp(self: *Runtime, x: f32, y: f32, button: c_int) void {
        self.pointerUpId(x, y, button, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerUpId(self: *Runtime, x: f32, y: f32, button: c_int, pointer_id: c_int) void {
        if (!self.initialized) return;
        defer self.pointer_modifiers = 0;
        self.last_pointer = .{ x, y };
        self.markInput();
        if (self.player_mode) {
            if (self.activeUiWorld()) |world| {
                const point = self.uiPointerCoords(x, y);
                if (self.ui_input.pointerUpId(world, point[0], point[1], button, pointer_id)) {
                    self.redraw_requested = true;
                }
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                _ = self.codeEditorHandlePointerUp(x, y, button, pointer_id);
                return;
            }
        }
        if (self.pixel_editor != null) {
            self.pixelEditorPointerUp(x, y, button, pointer_id);
            return;
        }
        if (self.tree_drag) |drag| {
            self.tree_drag = null;
            if (drag.active) {
                self.finishTreeDrag(drag, x, y);
                self.ui_model_dirty = true;
                return;
            }
        }
        if (self.asset_drag) |drag| {
            self.asset_drag = null;
            if (drag.active) {
                self.finishAssetDrag(drag, x, y);
                self.ui_model_dirty = true;
                return;
            }
        }
        if (self.editor_shell) |*shell| {
            const point = self.shellPointerCoords(x, y);
            const consumed = shell.pointerUpId(point[0], point[1], button, pointer_id);
            self.processShellActions();
            if (consumed) {
                self.redraw_requested = true;
                return;
            }
            if (self.command_palette_open or self.shortcuts_open or self.asset_picker != null) {
                self.redraw_requested = true;
                return;
            }
        }
        if (self.activeUiWorld()) |world| {
            const point = self.uiPointerCoords(x, y);
            if (self.ui_input.pointerUpId(world, point[0], point[1], button, pointer_id)) {
                self.redraw_requested = true;
                return;
            }
        }
        if (button == 0 and self.level_point_drag != null) {
            self.finishLevelPointDrag();
            return;
        }
        if (button == 0 and self.box_select != null) {
            const drag = self.box_select.?;
            self.box_select = null;
            self.finishBoxSelection(drag, x, y);
            self.ui_model_dirty = true;
            return;
        }
        if (button == 0 and self.panel_drag != null) {
            self.panel_drag = null;
            self.setStatusFmt("Panel widths: {d} / {d}", .{ @as(i32, @intFromFloat(@round(self.left_panel_width))), @as(i32, @intFromFloat(@round(self.right_panel_width))) });
            self.redraw_requested = true;
            return;
        }
        if (button == 0 and self.gizmo_drag != null) {
            self.finishGizmoDrag();
        }
        if (self.camera_2d_pan) |pan| {
            if (pan.button == button) self.camera_2d_pan = null;
        }
        if (self.camera_matches_2d and button == 0) {
            if (self.stroke != null and self.pointInViewport(x, y) != null) self.continueTileStroke(x, y);
            self.finishTileStroke();
        }
        if (self.camera_drag) |drag| {
            if (drag.button == button) self.camera_drag = null;
        }
    }

    pub fn pointerLeave(self: *Runtime) void {
        if (!self.initialized) return;
        self.markInput();
        if (!self.player_mode and self.pixel_editor != null) {
            if (self.editor_shell) |*shell| shell.pointerLeave();
            return;
        }
        if (!self.player_mode) {
            if (self.editor_shell) |*shell| shell.pointerLeave();
        }
        if (self.activeUiWorld()) |world| self.ui_input.pointerLeave(world);
    }

    pub fn beginUiTouchScroll(self: *Runtime, x: f32, y: f32) bool {
        _ = self;
        _ = x;
        _ = y;
        // Touch drags scroll shell/HUD scroll containers through the shared pointer state
        // machine; no separate toolkit touch-scroll context is needed.
        return false;
    }

    pub fn updateUiTouchScroll(self: *Runtime, delta_y: f32) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.activeUiWorld()) |world| {
                const point = self.uiPointerCoords(self.last_pointer[0], self.last_pointer[1]);
                const scale = @max(self.dp_ratio, 0.001);
                if (self.ui_input.wheel(world, point[0], point[1], 0, delta_y / scale)) {
                    self.redraw_requested = true;
                }
            }
            return;
        }
        if (self.pixel_editor != null) return;
        if (self.editor_shell) |*shell| {
            const point = self.shellPointerCoords(self.last_pointer[0], self.last_pointer[1]);
            const scale = @max(self.dp_ratio, 0.001);
            if (shell.wheel(point[0], point[1], 0, delta_y / scale)) {
                self.processShellActions();
                self.redraw_requested = true;
                return;
            }
        }
        if (self.activeUiWorld()) |world| {
            const point = self.uiPointerCoords(self.last_pointer[0], self.last_pointer[1]);
            const scale = @max(self.dp_ratio, 0.001);
            if (self.ui_input.wheel(world, point[0], point[1], 0, delta_y / scale)) {
                self.redraw_requested = true;
                return;
            }
        }
    }

    pub fn endUiTouchScroll(self: *Runtime) void {
        _ = self;
    }

    pub fn wheel(self: *Runtime, dx: f32, dy: f32) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.activeUiWorld()) |world| {
                const point = self.uiPointerCoords(self.last_pointer[0], self.last_pointer[1]);
                const scale = @max(self.dp_ratio, 0.001);
                if (self.ui_input.wheel(world, point[0], point[1], dx / scale, dy / scale)) {
                    self.redraw_requested = true;
                }
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                code_editor.stopScroll();
                code_editor.completion_visible = false;
                code_editor.completion_pending = false;
                if (dy != 0 and std.math.isFinite(dy)) {
                    // Wheel delta is in pixels; keep the historical three-lines-per-40px
                    // sensitivity while allowing continuous fractional line scrolling.
                    const delta_lines = dy / 40.0 * 3.0;
                    code_editor.visible_lines = self.codeEditorVisibleLineCount();
                    code_editor.buffer.scrollBy(delta_lines, code_editor.visible_lines);
                    code_editor.follow_caret = false;
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                }
                return;
            }
        }
        if (self.pixel_editor != null) {
            self.pixelEditorWheel(dy);
            return;
        }
        if (self.editor_shell) |*shell| {
            const point = self.shellPointerCoords(self.last_pointer[0], self.last_pointer[1]);
            const scale = @max(self.dp_ratio, 0.001);
            if (shell.wheel(point[0], point[1], dx / scale, dy / scale)) {
                self.processShellActions();
                self.redraw_requested = true;
                return;
            }
            if (self.command_palette_open or self.shortcuts_open or self.asset_picker != null) {
                self.redraw_requested = true;
                return;
            }
        }
        if (self.activeUiWorld()) |world| {
            const point = self.uiPointerCoords(self.last_pointer[0], self.last_pointer[1]);
            const scale = @max(self.dp_ratio, 0.001);
            if (self.ui_input.wheel(world, point[0], point[1], dx / scale, dy / scale)) {
                self.redraw_requested = true;
                return;
            }
        }
        if (!self.state.playing and self.viewportInteractive() and self.pointInViewport(self.last_pointer[0], self.last_pointer[1]) != null) {
            if (self.camera_matches_2d) {
                const factor = @exp(-std.math.clamp(dy * 0.0035, -2.0, 2.0));
                viewport_2d.zoomAtScreenPoint(&self.editor_camera_2d, self.viewport2D(), .{ self.last_pointer[0], self.last_pointer[1] }, factor);
                self.camera_2d_manual = true;
                self.redraw_requested = true;
                return;
            }
            if (self.currentCamera3D() != null) {
                self.zoomCamera(dy);
                return;
            }
        }
    }

    pub fn canStartTouchGesture(self: *Runtime, x: f32, y: f32) bool {
        if (self.code_editor) |state| {
            if (state.open) return false;
        }
        if (self.pixel_editor) |session| {
            if (!self.initialized or self.state.playing or session.confirm_close or session.color_picker_open) return false;
            const rect = self.pixelCanvasRect() orelse return false;
            const point = self.shellPointerCoords(x, y);
            return point[0] >= rect.x and point[0] <= rect.x + rect.width and point[1] >= rect.y and point[1] <= rect.y + rect.height;
        }
        return self.initialized and !self.state.playing and
            !(self.state.layout == .mobile and self.state.drawer_open) and self.viewportInteractive() and
            self.pointInViewport(x, y) != null and
            (self.camera_matches_2d or self.currentCamera3D() != null);
    }

    pub fn beginTouchOrbit(self: *Runtime, x: f32, y: f32) bool {
        if (self.code_editor) |state| {
            if (state.open) return false;
        }
        if (self.pixel_editor != null) return false;
        if (!self.initialized or self.state.playing or self.camera_matches_2d or
            (self.state.layout == .mobile and self.state.drawer_open) or
            !self.viewportInteractive() or self.pointInViewport(x, y) == null or self.currentCamera3D() == null) return false;
        if (self.state.gizmo != .none) {
            if (self.currentGizmoFrame()) |gizmo_frame| {
                const axis: ?gizmo.Axis = switch (self.state.gizmo) {
                    .move, .scale => gizmo.armUnderPointerScaled(self.pointInViewport(x, y).?, &gizmo_frame, self.dp_ratio),
                    .rotate => gizmo.ringUnderPointerScaled(self.pointInViewport(x, y).?, &gizmo_frame, self.dp_ratio),
                    .none => null,
                };
                if (axis != null) return false;
            }
        }
        self.camera_drag = .{
            .button = 1,
            .start_x = x,
            .start_y = y,
            .start_eye = self.camera_eye,
            .start_target = self.camera_target,
        };
        self.touch_camera_orbit_active = true;
        return true;
    }

    pub fn updateTouchOrbit(self: *Runtime, x: f32, y: f32) void {
        if (!self.initialized or !self.touch_camera_orbit_active or self.pixel_editor != null) return;
        self.last_pointer = .{ x, y };
        self.applyCameraDrag(x, y);
    }

    pub fn endTouchOrbit(self: *Runtime) void {
        if (!self.touch_camera_orbit_active) return;
        self.camera_drag = null;
        self.touch_camera_orbit_active = false;
    }

    /// Single finger pans the 2D editor camera while Select is active. Tile authoring tools
    /// keep their one finger drag for painting, erasing, or shape selection.
    pub fn canStartTouchPan(self: *Runtime, x: f32, y: f32) bool {
        if (self.pixel_editor != null) return false;
        return self.canStartTouchGesture(x, y) and self.camera_matches_2d and self.state.tool == .select;
    }

    pub fn beginTouchPan(self: *Runtime, x: f32, y: f32) bool {
        if (!self.canStartTouchPan(x, y)) return false;
        self.camera_2d_pan = .{ .button = -1, .last_x = x, .last_y = y };
        return true;
    }

    pub fn updateTouchPan(self: *Runtime, x: f32, y: f32) void {
        if (!self.initialized or self.state.playing or self.pixel_editor != null) return;
        const pan = self.camera_2d_pan orelse return;
        if (pan.button != -1 or !self.camera_matches_2d or !self.viewportInteractive()) return;
        viewport_2d.panByPixels(&self.editor_camera_2d, self.viewport2D(), x - pan.last_x, y - pan.last_y);
        self.camera_2d_pan.?.last_x = x;
        self.camera_2d_pan.?.last_y = y;
        self.camera_2d_manual = true;
        self.last_pointer = .{ x, y };
        self.markInput();
    }

    pub fn endTouchPan(self: *Runtime) void {
        if (self.camera_2d_pan) |pan| {
            if (pan.button == -1) self.camera_2d_pan = null;
        }
    }

    pub fn touchPinch(self: *Runtime, prev_mid_x: f32, prev_mid_y: f32, next_mid_x: f32, next_mid_y: f32, prev_distance: f32, next_distance: f32) void {
        if (self.code_editor) |state| {
            if (state.open) return;
        }
        if (self.pixel_editor != null) {
            if (self.initialized) self.pixelEditorPinch(prev_mid_x, prev_mid_y, next_mid_x, next_mid_y, prev_distance, next_distance);
            return;
        }
        if (!self.initialized or self.state.playing or !self.viewportInteractive()) return;
        if (self.camera_matches_2d) {
            viewport_2d.pinch(
                &self.editor_camera_2d,
                self.viewport2D(),
                .{ prev_mid_x, prev_mid_y },
                .{ next_mid_x, next_mid_y },
                prev_distance,
                next_distance,
            );
            self.camera_2d_manual = true;
            self.last_pointer = .{ next_mid_x, next_mid_y };
            self.markInput();
            return;
        }
        if (self.currentCamera3D() == null) return;
        self.panCameraByPixels(next_mid_x - prev_mid_x, next_mid_y - prev_mid_y);
        if (prev_distance > 0.001 and next_distance > 0.001)
            self.zoomCameraByScale(prev_distance / next_distance);
        self.last_pointer = .{ next_mid_x, next_mid_y };
    }

    fn scriptKey(code: c_int, down: bool, runtime: *Runtime) void {
        // Gameplay input is enabled only while the play runs; while paused or
        // stopped, script keyboard input is disabled. Mirrors spacescape: WASD/arrows
        // move and strafe, E/F use, Space jumps, and mouse/touch drag looks.
        if (!runtime.state.playing or !runtime.play.isRunning()) return;
        if (code >= 32 and code < 58) {
            const letter: u8 = @intCast('A' + (code - 32));
            // Q (item), E (interact), P (pause), F/J (attack), and K (alternate item) all
            // reach scripts directly; WASD/arrows drive movement. Existing 3D samples that
            // use E for use/attack still map it through the legacy use axis in their scripts.
            runtime.scripts.keyEvent(letter, down);
        } else if (code == 3) {
            runtime.scripts.keyEvent('F', down);
        } else if (code == loomis.ui.input.key_left) {
            runtime.scripts.keyEvent('A', down);
        } else if (code == loomis.ui.input.key_right) {
            runtime.scripts.keyEvent('D', down);
        } else if (code == loomis.ui.input.key_up) {
            runtime.scripts.keyEvent('W', down);
        } else if (code == loomis.ui.input.key_down) {
            runtime.scripts.keyEvent('S', down);
        }
    }

    fn setupFirstPersonPlayer(self: *Runtime) void {
        const scene_rt = self.play.sceneRuntime() orelse {
            self.play_player = .{};
            return;
        };
        self.play_player = first_person.Controller.bind(&self.state.document, scene_rt);
    }

    fn updateFirstPersonPlayer(self: *Runtime, dt: f32) void {
        if (!self.play.isPlaying() or self.play.isPaused() or dt <= 0) return;
        const world = self.play.world() orelse return;
        self.play_player.update(
            world,
            @floatCast(self.scripts.inputAxis(1)),
            @floatCast(self.scripts.inputAxis(0)),
            self.scripts.takeJump(),
            self.playCameraEntity(),
            dt,
        );
    }
    pub fn keyDown(self: *Runtime, key: c_int, modifiers: c_int) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.ui_input.focus != null or self.ui_input.edit != null) {
                if (self.activeUiWorld()) |world| {
                    if (self.ui_input.keyDown(world, key, modifiers)) {
                        self.redraw_requested = true;
                        return;
                    }
                }
            }
            scriptKey(key, true, self);
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                const primary = (modifiers & (loomis.ui.input.modifier_ctrl | loomis.ui.input.modifier_gui)) != 0;
                if (code_editor.completion_visible) {
                    if (key == loomis.ui.input.key_up) {
                        self.codeEditorMoveCompletion(code_editor, -1);
                        return;
                    }
                    if (key == loomis.ui.input.key_down) {
                        self.codeEditorMoveCompletion(code_editor, 1);
                        return;
                    }
                    if (key == loomis.ui.input.key_enter or key == loomis.ui.input.key_tab) {
                        self.codeEditorAcceptCompletion(code_editor);
                        return;
                    }
                    if (key == loomis.ui.input.key_escape) {
                        code_editor.completion_visible = false;
                        self.ui_model_dirty = true;
                        self.redraw_requested = true;
                        return;
                    }
                    code_editor.completion_visible = false;
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                }
                if (primary and key == loomis.ui.input.key_letter_base + 18) { // Ctrl/Cmd+S
                    _ = self.saveCodeEditor();
                    return;
                }
                if (key == loomis.ui.input.key_escape) {
                    self.closeCodeEditor(false);
                    return;
                }
                if (key == loomis.ui.input.key_tab) {
                    code_editor.buffer.insertText("  ") catch {};
                    code_editor.visible_lines = self.codeEditorVisibleLineCount();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    code_editor.follow_caret = true;
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_enter) {
                    code_editor.buffer.insertText("\n") catch {};
                    code_editor.visible_lines = self.codeEditorVisibleLineCount();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_backspace) {
                    _ = code_editor.buffer.backspace();
                    code_editor.visible_lines = self.codeEditorVisibleLineCount();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_delete) {
                    _ = code_editor.buffer.delete();
                    code_editor.visible_lines = self.codeEditorVisibleLineCount();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_left) {
                    code_editor.buffer.moveLeft();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_right) {
                    code_editor.buffer.moveRight();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_up) {
                    code_editor.buffer.moveUp();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_down) {
                    code_editor.buffer.moveDown();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_home) {
                    if (primary) {
                        code_editor.buffer.setCaret(0);
                    } else {
                        code_editor.buffer.moveHome();
                    }
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                if (key == loomis.ui.input.key_end) {
                    if (primary) {
                        code_editor.buffer.setCaret(code_editor.buffer.slice().len);
                    } else {
                        code_editor.buffer.moveEnd();
                    }
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
                // PageUp/PageDown keys are not mapped in the shared UI key set yet.
                // Swallow other keys while the modal editor is open so they don't trigger editor shortcuts.
                return;
            }
        }
        if (self.pixel_editor != null) {
            self.pixelEditorKeyDown(key, modifiers);
            return;
        }
        if (self.command_palette_open or self.shortcuts_open) {
            if (key == loomis.ui.input.key_escape) {
                if (self.command_palette_open) {
                    self.closeCommandPalette();
                    self.setStatus("Command palette closed");
                } else {
                    self.closeShortcuts();
                    self.setStatus("Shortcut reference closed");
                }
                self.redraw_requested = true;
                return;
            }
            if (self.command_palette_open and key == loomis.ui.input.key_enter) {
                if (editor_ui_mod.firstPaletteMatch(self.paletteQuerySlice())) |entry| {
                    self.runPaletteCommand(entry.command);
                } else {
                    self.setStatus("No matching commands");
                }
                self.redraw_requested = true;
                return;
            }
            if (self.shortcuts_open) {
                const primary = (modifiers & (loomis.ui.input.modifier_ctrl | loomis.ui.input.modifier_gui)) != 0;
                if (primary and (key == loomis.ui.input.key_letter_base + 15 or key == loomis.ui.input.key_letter_base + 10)) {
                    self.closeShortcuts();
                    self.openCommandPalette();
                }
                self.redraw_requested = true;
                return;
            }
        }
        if (self.asset_picker != null) {
            if (key == loomis.ui.input.key_escape) {
                self.closeAssetPicker();
                self.setStatus("Asset picker closed");
                return;
            }
            if (self.activeTextInput() == null) {
                self.redraw_requested = true;
                return;
            }
        }
        if (!self.state.playing and self.state.tool == .walls and self.activeTextInput() == null) {
            if (key == loomis.ui.input.key_escape) {
                self.cancelWallDraft();
                return;
            }
            if (key == loomis.ui.input.key_enter) {
                self.finishWallDraft();
                return;
            }
            if ((key == loomis.ui.input.key_backspace or key == loomis.ui.input.key_delete) and self.wall_draft_points.items.len > 0) {
                _ = self.wall_draft_points.pop();
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatusFmt("Wall draft points: {d}", .{self.wall_draft_points.items.len});
                return;
            }
        }
        if (self.handleGlobalShortcut(key, modifiers)) {
            self.redraw_requested = true;
            return;
        }
        if (self.editor_shell) |*shell| {
            if (shell.keyDown(key, modifiers)) {
                self.processShellActions();
                if (self.shellTextNeedsLiveFilter()) self.ui_model_dirty = true;
                self.redraw_requested = true;
                return;
            }
        }
        if (self.ui_input.focus != null or self.ui_input.edit != null) {
            if (self.activeUiWorld()) |world| {
                if (self.ui_input.keyDown(world, key, modifiers)) {
                    self.redraw_requested = true;
                    return;
                }
            }
        }
        scriptKey(key, true, self);
    }

    pub fn keyUp(self: *Runtime, key: c_int, modifiers: c_int) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.ui_input.focus != null or self.ui_input.edit != null) {
                if (self.activeUiWorld()) |world| {
                    if (self.ui_input.keyUp(world, key, modifiers)) {
                        self.redraw_requested = true;
                        return;
                    }
                }
            }
            scriptKey(key, false, self);
            return;
        }
        if (self.pixel_editor != null) return;
        if (self.editor_shell) |*shell| {
            if (shell.keyUp(key, modifiers)) {
                self.processShellActions();
                self.redraw_requested = true;
                return;
            }
        }
        if (self.ui_input.focus != null or self.ui_input.edit != null) {
            if (self.activeUiWorld()) |world| {
                if (self.ui_input.keyUp(world, key, modifiers)) {
                    self.redraw_requested = true;
                    return;
                }
            }
        }
        scriptKey(key, false, self);
    }

    pub fn textInputCodepoint(self: *Runtime, codepoint: u32) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.ui_input.edit != null) {
                if (self.activeUiWorld()) |world| {
                    if (self.ui_input.textInputCodepoint(world, @intCast(codepoint & 0x1FFFFF))) {
                        self.redraw_requested = true;
                    }
                }
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                // Control chars are handled by keyDown; ignore DEL/control.
                if (codepoint >= 0x20 and codepoint != 0x7f) {
                    code_editor.buffer.insertCodepoint(@intCast(codepoint & 0x10FFFF)) catch {};
                    code_editor.visible_lines = self.codeEditorVisibleLineCount();
                    code_editor.ensureCaretVisible(code_editor.visible_lines);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                }
                return;
            }
        }
        if (self.pixel_editor != null and !self.pixelEditorColorTextInputActive()) return;
        if (self.state.playing and self.play.isRunning() and self.activeTextInput() == null and codepoint == ' ') {
            self.scripts.requestJump();
            return;
        }
        if (self.editor_shell) |*shell| {
            if (shell.input.edit != null) {
                if (shell.textInputCodepoint(@intCast(codepoint & 0x1FFFFF))) {
                    self.processShellActions();
                    if (self.shellTextNeedsLiveFilter()) self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
            }
        }
        if (self.ui_input.edit != null) {
            if (self.activeUiWorld()) |world| {
                if (self.ui_input.textInputCodepoint(world, @intCast(codepoint & 0x1FFFFF))) {
                    self.redraw_requested = true;
                    return;
                }
            }
        }
    }

    pub fn imeBegin(self: *Runtime) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.ui_input.edit != null) {
                self.ui_input.imeBegin();
                self.redraw_requested = true;
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                self.redraw_requested = true;
                return;
            }
        }
        if (self.pixel_editor != null and !self.pixelEditorColorTextInputActive()) return;
        if (self.editor_shell) |*shell| {
            if (shell.input.edit != null) {
                shell.imeBegin();
                self.redraw_requested = true;
                return;
            }
        }
        if (self.ui_input.edit != null) {
            self.ui_input.imeBegin();
            self.redraw_requested = true;
        }
    }

    pub fn imeUpdateUtf8(self: *Runtime, text: []const u8) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.ui_input.edit != null) {
                self.ui_input.imeUpdate(text);
                self.redraw_requested = true;
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                // Preedit not rendered in custom overlay; ignore updates.
                self.redraw_requested = true;
                return;
            }
        }
        if (self.pixel_editor != null and !self.pixelEditorColorTextInputActive()) return;
        if (self.editor_shell) |*shell| {
            if (shell.input.edit != null) {
                shell.imeUpdate(text);
                if (self.shellTextNeedsLiveFilter()) self.ui_model_dirty = true;
                self.redraw_requested = true;
                return;
            }
        }
        if (self.ui_input.edit != null) {
            self.ui_input.imeUpdate(text);
            self.redraw_requested = true;
        }
    }

    pub fn imeCommitUtf8(self: *Runtime, text: []const u8) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.ui_input.edit != null) {
                if (self.activeUiWorld()) |world| {
                    self.ui_input.imeCommit(world, text);
                    self.redraw_requested = true;
                }
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                code_editor.buffer.insertText(text) catch {};
                code_editor.visible_lines = self.codeEditorVisibleLineCount();
                code_editor.ensureCaretVisible(code_editor.visible_lines);
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                return;
            }
        }
        if (self.pixel_editor != null and !self.pixelEditorColorTextInputActive()) return;
        if (self.editor_shell) |*shell| {
            if (shell.input.edit != null) {
                shell.imeCommit(text);
                self.processShellActions();
                if (self.shellTextNeedsLiveFilter()) self.ui_model_dirty = true;
                self.redraw_requested = true;
                return;
            }
        }
        if (self.ui_input.edit != null) {
            if (self.activeUiWorld()) |world| {
                self.ui_input.imeCommit(world, text);
                self.redraw_requested = true;
            }
        }
    }

    pub fn imeCancel(self: *Runtime) void {
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.ui_input.edit != null) {
                self.ui_input.imeCancel();
                self.redraw_requested = true;
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                self.redraw_requested = true;
                return;
            }
        }
        if (self.pixel_editor != null and !self.pixelEditorColorTextInputActive()) return;
        if (self.editor_shell) |*shell| {
            if (shell.input.edit != null) {
                shell.imeCancel();
                self.redraw_requested = true;
                return;
            }
        }
        if (self.ui_input.edit != null) {
            self.ui_input.imeCancel();
            self.redraw_requested = true;
        }
    }

    pub fn textEditingUtf8(self: *Runtime, text: []const u8, cursor_start: i32, cursor_length: i32) void {
        _ = cursor_start;
        _ = cursor_length;
        if (!self.initialized) return;
        self.markInput();
        if (self.player_mode) {
            if (self.ui_input.edit != null) {
                if (text.len > 0) self.ui_input.imeUpdate(text) else self.ui_input.imeCancel();
                self.redraw_requested = true;
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                self.redraw_requested = true;
                return;
            }
        }
        if (self.pixel_editor != null and !self.pixelEditorColorTextInputActive()) return;
        if (self.editor_shell) |*shell| {
            if (shell.input.edit != null) {
                if (text.len > 0) shell.imeUpdate(text) else shell.imeCancel();
                self.redraw_requested = true;
                return;
            }
        }
        if (self.ui_input.edit != null) {
            if (text.len > 0) self.ui_input.imeUpdate(text) else self.ui_input.imeCancel();
            self.redraw_requested = true;
        }
    }

    pub fn textInputUtf8(self: *Runtime, text: []const u8) void {
        if (!self.initialized) return;
        if (self.player_mode) {
            if (self.ui_input.edit != null) {
                if (self.activeUiWorld()) |world| {
                    self.ui_input.imeCommit(world, text);
                    self.markInput();
                    self.redraw_requested = true;
                }
            }
            return;
        }
        if (self.code_editor) |*code_editor| {
            if (code_editor.open) {
                code_editor.buffer.insertText(text) catch {};
                code_editor.visible_lines = self.codeEditorVisibleLineCount();
                code_editor.ensureCaretVisible(code_editor.visible_lines);
                self.markInput();
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                return;
            }
        }
        if (self.pixel_editor != null and !self.pixelEditorColorTextInputActive()) return;
        if (self.editor_shell) |*shell| {
            if (shell.input.edit != null) {
                if (shell.textInputUtf8(text)) {
                    self.processShellActions();
                    if (self.shellTextNeedsLiveFilter()) self.ui_model_dirty = true;
                    self.markInput();
                    self.redraw_requested = true;
                    return;
                }
            }
        }
        if (self.ui_input.edit != null) {
            if (self.activeUiWorld()) |world| {
                if (self.ui_input.textInputUtf8(world, text)) {
                    self.markInput();
                    self.redraw_requested = true;
                    return;
                }
            }
        }
        var index: usize = 0;
        while (index < text.len) {
            const first = text[index];
            var length: usize = 1;
            var codepoint: u32 = first;
            if (first >= 0xF0) {
                length = 4;
                codepoint = first & 0x07;
            } else if (first >= 0xE0) {
                length = 3;
                codepoint = first & 0x0F;
            } else if (first >= 0xC0) {
                length = 2;
                codepoint = first & 0x1F;
            }
            if (index + length > text.len) break;
            var offset: usize = 1;
            var valid = true;
            while (offset < length) : (offset += 1) {
                const continuation = text[index + offset];
                if ((continuation & 0xC0) != 0x80) {
                    valid = false;
                    break;
                }
                codepoint = (codepoint << 6) | (continuation & 0x3F);
            }
            if (valid) self.textInputCodepoint(codepoint);
            index += length;
        }
    }

    fn setStatus(self: *Runtime, message: []const u8) void {
        const length = @min(message.len, self.status_buffer.len);
        @memcpy(self.status_buffer[0..length], message[0..length]);
        self.status_len = length;
        self.ui_model_dirty = true;
    }

    fn setStatusFmt(self: *Runtime, comptime fmt: []const u8, args: anytype) void {
        const message = std.fmt.bufPrint(&self.status_buffer, fmt, args) catch |err| switch (err) {
            error.NoSpaceLeft => self.status_buffer[0..],
        };
        self.status_len = message.len;
        self.ui_model_dirty = true;
    }

    fn statusSlice(self: *const Runtime) []const u8 {
        return self.status_buffer[0..self.status_len];
    }

    pub fn pointerLook(self: *Runtime, dx: f32, dy: f32) void {
        if (!self.initialized or self.player_mode or !self.state.playing or !self.play.isRunning()) return;
        self.play_player.look(dx, dy);
        self.markInput();
        self.redraw_requested = true;
    }

    pub fn pointerLockActive(self: *const Runtime) bool {
        return self.initialized and !self.player_mode and self.state.playing and self.play.isRunning() and !self.play.isPaused() and self.play_player.entity != null;
    }

    pub fn pointerLockAllowed(self: *Runtime, x: f32, y: f32) bool {
        if (!self.pointerLockActive() or self.pointInViewport(x, y) == null) return false;
        if (self.activeUiWorld()) |world| {
            const point = self.uiPointerCoords(x, y);
            if (self.ui_input.isOverWidget(world, point[0], point[1])) return false;
        }
        return true;
    }

    pub fn uiInputCaptured(self: *const Runtime) bool {
        return self.ui_input.capture != null;
    }

    pub fn uiInputCapturedByPointer(self: *const Runtime, pointer_id: c_int) bool {
        return self.ui_input.pointerCaptured(pointer_id);
    }

    pub fn needsRedraw(self: *const Runtime) bool {
        if (!self.initialized) return false;
        const geometry_busy = self.gpu and (self.scene_renderer.terrainBusy() or self.scene_renderer.sdfBusy() or self.scene_renderer.voxelBusy());
        // Continuous redraw follows the run only while the play is running; a paused
        // play still redraws when UI/input work requests it. Scroll fling momentum
        // requests frames only while at least one axis is still moving.
        return self.redraw_requested or
            (self.state.playing and self.play.isRunning()) or
            self.ui_model_dirty or self.preview_dirty or geometry_busy or
            self.uiScrollAnimating() or self.codeEditorAnalysisBusy();
    }

    pub fn uiScrollAnimating(self: *const Runtime) bool {
        if (self.ui_input.scrollAnimating()) return true;
        if (!self.player_mode) {
            if (self.editor_shell) |shell| {
                if (shell.scrollAnimating()) return true;
            }
            if (self.code_editor) |*state| {
                if (state.open and state.scroll_fling.isActive()) return true;
            }
        }
        return false;
    }

    fn stopUiScrollMomentum(self: *Runtime) void {
        self.ui_input.stopScrollMomentum();
        if (self.editor_shell) |*shell| shell.input.stopScrollMomentum();
        if (self.code_editor) |*state| state.stopScroll();
    }

    pub fn setPointerEventTime(self: *Runtime, seconds: f64) void {
        self.ui_input.setEventTime(seconds);
        if (self.editor_shell) |*shell| shell.setPointerEventTime(seconds);
        if (self.code_editor) |*state| {
            if (state.open) state.setEventTime(seconds);
        }
    }

    /// True while the play is started and running (not paused).
    pub fn playRunning(self: *const Runtime) bool {
        return self.state.playing and self.play.isPlaying() and !self.play.isPaused();
    }

    /// Standalone player entry: open the manifest's first scene (the game shell) in play mode
    /// with no editor chrome, input interception, or viewport insets. Returns false when the
    /// project cannot enter play (for example an invalid tilemap).
    pub fn startPlayerMode(self: *Runtime) bool {
        if (!self.initialized) return false;
        if (self.state.playing) self.stopPlay();
        self.stopUiScrollMomentum();
        self.player_mode = true;
        if (self.project.active_scene != 0) self.switchScene(0);
        if (self.project.active_scene != 0) {
            self.player_mode = false;
            return false;
        }
        self.play_here_camera_id = null;
        if (!self.startPlayFork()) {
            self.player_mode = false;
            return false;
        }
        self.state.fullscreen = true;
        self.ui_model_dirty = false;
        self.updateViewportRect();
        self.redraw_requested = true;
        return true;
    }

    pub fn isPlayerMode(self: *const Runtime) bool {
        return self.player_mode;
    }

    /// Release held gameplay input when the host loses focus so keys/touches that end outside
    /// the window do not remain stuck down.
    pub fn clearPlayInput(self: *Runtime) void {
        if (!self.initialized) return;
        self.scripts.clearInput();
        self.ui_input.clearEvents();
        self.stopUiScrollMomentum();
        self.redraw_requested = true;
    }

    pub fn frame(self: *Runtime, dt: f32) bool {
        if (!self.initialized) return false;
        const frame_start_ns: i96 = if (self.process_io orelse self.io) |io| std.Io.Clock.awake.now(io).nanoseconds else 0;
        const raw_dt: f32 = if (dt > 0.0 and std.math.isFinite(dt)) dt else 0.0;
        const clamped_dt = std.math.clamp(dt, 0.0, 0.05);
        self.audio_mixer.update(clamped_dt);
        if (!self.player_mode) {
            if (self.editor_shell) |*shell| {
                _ = shell.update(clamped_dt);
            }
            self.codeEditorUpdate(clamped_dt);
        }
        self.processUiCommands();
        if (self.activeUiWorld()) |ui_world| {
            _ = self.ui_input.update(ui_world, clamped_dt);
        }
        if (self.state.isDirty() and !self.state.playing and self.prefab_edit == null and (builtin.target.os.tag == .freestanding or self.io != null)) {
            self.autosave_elapsed += raw_dt;
            if (self.activeRecovery() == null or self.autosave_elapsed >= autosave_interval_seconds) {
                self.autosave_elapsed = 0;
                _ = self.writeRecoveryCopy(false);
            }
        } else {
            self.autosave_elapsed = 0;
        }
        // Simulation and script timers advance only while the play runs; pausing
        // stops both together.
        if (self.state.playing and self.play.isPlaying() and !self.play.isPaused()) {
            const sim_dt = clamped_dt * self.play.timeScale();
            if (self.play.world()) |play_world| self.dispatchUiEvents(play_world);
            self.play.advance(sim_dt);
            self.updateFirstPersonPlayer(sim_dt);
            self.stepAnimations(sim_dt);
            _ = self.runPlayScripts(sim_dt);
        }
        self.reconcilePlaySelection();
        if (self.preview_dirty) {
            _ = self.preview.sync(&self.state.document) catch |err| {
                self.setStatusFmt("preview sync failed: {s}", .{@errorName(err)});
            };
            self.preview_dirty = false;
            self.applyAuthoredTilemapsToSession(&self.preview);
            self.applyAuthoredLevelsToSession(&self.preview);
            self.refreshAuthoredCamera();
        }
        if (self.ui_model_dirty) {
            self.syncUi();
            self.ui_model_dirty = false;
        }
        if (self.pixel_editor != null) self.pixelEditorEnsureFit();
        if (self.gpu) self.renderViewport() else self.syncHeadlessViewport();
        self.updateProfiler(frame_start_ns, clamped_dt);
        self.redraw_requested = false;
        return self.playRunning();
    }

    fn updateProfiler(self: *Runtime, frame_start_ns: i96, dt: f32) void {
        self.profile_update_elapsed += dt;
        var frame_ms: f32 = 0;
        if (self.process_io orelse self.io) |io| {
            const elapsed = std.Io.Clock.awake.now(io).nanoseconds - frame_start_ns;
            frame_ms = @floatCast(@as(f64, @floatFromInt(elapsed)) / 1_000_000.0);
        } else if (dt > 0) {
            frame_ms = dt * 1000.0;
        }
        self.profile_frames += 1;
        self.profile_frame_ms = frame_ms;
        if (self.profile_frames == 1) {
            self.profile_avg_ms = frame_ms;
            self.profile_peak_ms = frame_ms;
        } else {
            self.profile_avg_ms = self.profile_avg_ms * 0.9 + frame_ms * 0.1;
            self.profile_peak_ms = @max(self.profile_peak_ms, frame_ms);
        }
        if (self.profile_update_elapsed < 0.2) return;
        self.profile_update_elapsed = @mod(self.profile_update_elapsed, 0.2);
        if (!self.gpu) {
            const text = std.fmt.bufPrint(&self.profile_text, "frame {d:.1}ms avg {d:.1} peak {d:.1} | headless", .{
                self.profile_frame_ms,
                self.profile_avg_ms,
                self.profile_peak_ms,
            }) catch self.profile_text[0..];
            self.profile_len = text.len;
            return;
        }
        const stats = self.scene_renderer.stats;
        const backend = self.renderer.backend;
        const text = std.fmt.bufPrint(&self.profile_text, "frame {d:.1}ms avg {d:.1} peak {d:.1} | draws {d} meshes {d}/{d} tiles {d} | terrain {d}/{d} tris {d} builds {d} | sdf {d}/{d} tris {d} builds {d} | voxel {d}/{d} tris {d} builds {d} | GL {s} ({s}) tex {d} lights {d} uniforms v{d}/f{d}", .{
            self.profile_frame_ms,
            self.profile_avg_ms,
            self.profile_peak_ms,
            stats.draw_calls,
            stats.meshes_drawn,
            stats.meshes_culled,
            stats.tiles_drawn,
            stats.terrain_chunks_drawn,
            stats.terrain_chunks_resident,
            stats.terrain_triangles,
            @min(self.scene_renderer.terrain.stats.mesh_builds, std.math.maxInt(u64)),
            stats.sdf_chunks_drawn,
            stats.sdf_chunks_resident,
            stats.sdf_triangles,
            @min(self.scene_renderer.sdf.stats.mesh_builds, std.math.maxInt(u64)),
            stats.voxel_chunks_drawn,
            stats.voxel_chunks_resident,
            stats.voxel_triangles,
            @min(self.scene_renderer.voxel.stats.mesh_builds, std.math.maxInt(u64)),
            backend.rendererText(),
            backend.versionText(),
            backend.max_texture_size,
            backend.max_lights,
            backend.max_vertex_uniform_vectors,
            backend.max_fragment_uniform_vectors,
        }) catch self.profile_text[0..];
        self.profile_len = text.len;
    }

    fn processUiCommands(self: *Runtime) void {
        self.processShellActions();
    }

    fn selectedNode(self: *Runtime) ?*scene_document.SceneNode {
        return self.state.selectedNodeMut();
    }

    const SelectionMode = struct { additive: bool, toggle: bool };

    fn currentSelectionMode(self: *const Runtime) SelectionMode {
        if (self.state.multi_select) return .{ .additive = true, .toggle = true };
        return .{
            .additive = (self.pointer_modifiers & loomis.ui.input.modifier_shift) != 0,
            .toggle = (self.pointer_modifiers & (loomis.ui.input.modifier_ctrl | loomis.ui.input.modifier_gui)) != 0,
        };
    }

    fn setSelectionStatus(self: *Runtime) void {
        const count = self.state.selectedCount();
        if (count > 1) {
            self.setStatusFmt("Selected {d} nodes", .{count});
        } else if (self.state.selectedNode()) |node| {
            self.setStatusFmt("Selected {s}", .{node.name});
        } else {
            self.setStatus("Selection cleared");
        }
    }

    fn applyNodeSelection(self: *Runtime, id: Id, force_toggle: bool) void {
        self.prefab_selection = null;
        const mode = self.currentSelectionMode();
        if (force_toggle or mode.toggle) {
            self.state.toggleNode(id);
        } else if (mode.additive) {
            self.state.addToSelection(id);
        } else if (!self.state.selectNode(id)) {
            return;
        }
        self.setSelectionStatus();
    }

    fn selectedTransformNodes(self: *Runtime) []const Id {
        return self.state.selectedIds();
    }

    fn alignSelection(self: *Runtime, axis_index: i32, mode: i32) void {
        if (axis_index < 0 or axis_index >= 3) return;
        const axis: usize = @intCast(axis_index);
        var selected_count: usize = 0;
        var min_value: f32 = std.math.inf(f32);
        var max_value: f32 = -std.math.inf(f32);
        var sum: f32 = 0;
        for (self.state.selectedIds()) |id| {
            const node = self.state.document.findNodeConst(id) orelse continue;
            if (node.kind == .reference_image or node.locked) continue;
            const value = node.transform.position[axis];
            if (value < min_value) min_value = value;
            if (value > max_value) max_value = value;
            sum += value;
            selected_count += 1;
        }
        if (selected_count < 2) {
            self.setStatus("Select at least two nodes to align");
            return;
        }
        const raw_target = switch (mode) {
            0 => min_value,
            2 => max_value,
            else => (min_value + max_value) * 0.5,
        };
        const target = self.snapValue(raw_target, self.snap_move);
        var requests: std.ArrayList(editor.history.TransformChangeRequest) = .empty;
        defer requests.deinit(self.allocator);
        for (self.state.selectedIds()) |id| {
            const node = self.state.document.findNodeConst(id) orelse continue;
            if (node.kind == .reference_image or node.locked) continue;
            var next = node.transform;
            next.position[axis] = target;
            requests.append(self.allocator, .{ .id = id, .transform = next }) catch return;
        }
        const axis_name = switch (axis) {
            0 => "X",
            1 => "Y",
            else => "Z",
        };
        const mode_name = switch (mode) {
            0 => "min",
            2 => "max",
            else => "center",
        };
        const label = std.fmt.allocPrint(self.allocator, "Align {s} {s}", .{ axis_name, mode_name }) catch "Align";
        defer self.allocator.free(label);
        if (self.state.applyTransformChanges(label, requests.items)) |changed| {
            if (changed) {
                self.preview_dirty = true;
                self.setStatusFmt("Aligned {d} nodes on {s}", .{ selected_count, axis_name });
            }
        } else |err| {
            self.setStatusFmt("align failed: {s}", .{@errorName(err)});
        }
    }

    fn distributeSelection(self: *Runtime, axis_index: i32) void {
        if (axis_index < 0 or axis_index >= 3) return;
        const axis: usize = @intCast(axis_index);
        const Item = struct { id: Id, transform: model.Transform };
        var items: std.ArrayList(Item) = .empty;
        defer items.deinit(self.allocator);
        for (self.state.selectedIds()) |id| {
            const node = self.state.document.findNodeConst(id) orelse continue;
            if (node.kind == .reference_image or node.locked) continue;
            items.append(self.allocator, .{ .id = id, .transform = node.transform }) catch return;
        }
        if (items.items.len < 3) {
            self.setStatus("Select at least three nodes to distribute");
            return;
        }
        var sort_index: usize = 1;
        while (sort_index < items.items.len) : (sort_index += 1) {
            const current = items.items[sort_index];
            var insert_index = sort_index;
            while (insert_index > 0 and items.items[insert_index - 1].transform.position[axis] > current.transform.position[axis]) : (insert_index -= 1) {
                items.items[insert_index] = items.items[insert_index - 1];
            }
            items.items[insert_index] = current;
        }
        const first = items.items[0].transform.position[axis];
        const last = items.items[items.items.len - 1].transform.position[axis];
        const step = (last - first) / @as(f32, @floatFromInt(items.items.len - 1));
        var requests: std.ArrayList(editor.history.TransformChangeRequest) = .empty;
        defer requests.deinit(self.allocator);
        for (items.items, 0..) |item, index| {
            var next = item.transform;
            next.position[axis] = first + step * @as(f32, @floatFromInt(index));
            requests.append(self.allocator, .{ .id = item.id, .transform = next }) catch return;
        }
        const axis_name = switch (axis) {
            0 => "X",
            1 => "Y",
            else => "Z",
        };
        const label = std.fmt.allocPrint(self.allocator, "Distribute {s}", .{axis_name}) catch "Distribute";
        defer self.allocator.free(label);
        if (self.state.applyTransformChanges(label, requests.items)) |changed| {
            if (changed) {
                self.preview_dirty = true;
                self.setStatusFmt("Distributed {d} nodes on {s}", .{ items.items.len, axis_name });
            }
        } else |err| {
            self.setStatusFmt("distribute failed: {s}", .{@errorName(err)});
        }
    }

    fn applyCommand(self: *Runtime, kind: CommandKind, index: i32, flag: i32, values: [8]f64, text: []const u8) void {
        switch (kind) {
            .select_node => {
                if (index >= 0 and index < @as(i32, @intCast(self.state.document.nodes.items.len))) {
                    self.prefab_selection = null;
                    const node = self.state.document.nodes.items[@intCast(index)];
                    if (self.state.playing) {
                        _ = self.state.selectNode(node.id);
                        self.play_selection = null;
                        if (self.play.sceneRuntime()) |scene_rt| self.play_selection = scene_rt.entityFor(node.id);
                        self.setStatusFmt("Selected {s}", .{node.name});
                    } else if (flag != 0) {
                        self.state.toggleNode(node.id);
                        self.setSelectionStatus();
                    } else {
                        self.applyNodeSelection(node.id, false);
                    }
                    if (node.kind == .level) {
                        if (node.level_asset) |asset_name| self.replaceOptionalName(&self.level_asset_name, asset_name);
                    }
                }
            },
            .rename_node => {
                if (self.state.selection == null) return;
                if (self.selectedNode()) |node| {
                    if (node.locked) {
                        self.setStatus("Node is locked");
                        return;
                    }
                }
                if (self.currentPrefabChildTarget()) |target| {
                    if (!target.added) {
                        self.setStatus("Prefab child names follow the prefab source; edit the prefab source to rename it");
                        return;
                    }
                    const before = self.prefabBegin() orelse return;
                    _ = self.state.document.prefabs.setAddedNodeName(target.instance_root_id, target.local_id, text) catch {
                        self.allocator.free(before);
                        return;
                    };
                    if (self.prefabCommit(before, "Rename added prefab child")) {
                        self.setStatusFmt("Renamed added prefab child to {s}", .{text});
                    }
                    return;
                }
                if (self.state.renameSelected(text) catch |err| {
                    self.setStatusFmt("rename failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatusFmt("Renamed node to {s}", .{text});
                }
            },
            .set_transform => {
                const node = self.selectedNode() orelse return;
                if (node.locked) {
                    self.setStatus("Node is locked");
                    return;
                }
                if (self.currentPrefabChildTarget()) |target| {
                    var child_next = self.resolvedPrefabChildTransform(target) orelse return;
                    child_next.position = .{ @floatCast(values[0]), @floatCast(values[1]), @floatCast(values[2]) };
                    child_next.rotation_degrees[1] = @floatCast(values[3]);
                    child_next.scale = .{ @floatCast(std.math.clamp(values[4], 0.001, 1.0e6)), @floatCast(std.math.clamp(values[5], 0.001, 1.0e6)), @floatCast(std.math.clamp(values[6], 0.001, 1.0e6)) };
                    _ = self.setPrefabChildTransform(target, child_next);
                    return;
                }
                var next = node.transform;
                next.position = .{ @floatCast(values[0]), @floatCast(values[1]), @floatCast(values[2]) };
                next.rotation_degrees[1] = @floatCast(values[3]);
                next.scale = .{ @floatCast(std.math.clamp(values[4], 0.001, 1.0e6)), @floatCast(std.math.clamp(values[5], 0.001, 1.0e6)), @floatCast(std.math.clamp(values[6], 0.001, 1.0e6)) };
                if (self.state.selectedCount() > 1) {
                    const primary_old = node.transform;
                    var requests: std.ArrayList(editor.history.TransformChangeRequest) = .empty;
                    defer requests.deinit(self.allocator);
                    const ratio_x = next.scale[0] / @max(primary_old.scale[0], 0.001);
                    const ratio_y = next.scale[1] / @max(primary_old.scale[1], 0.001);
                    const ratio_z = next.scale[2] / @max(primary_old.scale[2], 0.001);
                    const delta_yaw = next.rotation_degrees[1] - primary_old.rotation_degrees[1];
                    for (self.state.selectedIds()) |id| {
                        const selected = self.state.document.findNodeConst(id) orelse continue;
                        if (selected.kind == .reference_image or selected.locked) continue;
                        var selected_next = selected.transform;
                        selected_next.position[0] += next.position[0] - primary_old.position[0];
                        selected_next.position[1] += next.position[1] - primary_old.position[1];
                        selected_next.position[2] += next.position[2] - primary_old.position[2];
                        selected_next.rotation_degrees[1] += delta_yaw;
                        selected_next.scale[0] = @max(0.001, selected_next.scale[0] * ratio_x);
                        selected_next.scale[1] = @max(0.001, selected_next.scale[1] * ratio_y);
                        selected_next.scale[2] = @max(0.001, selected_next.scale[2] * ratio_z);
                        requests.append(self.allocator, .{ .id = id, .transform = selected_next }) catch return;
                    }
                    if (self.state.applyTransformChanges("Transform nodes", requests.items)) |changed| {
                        if (changed) {
                            self.preview_dirty = true;
                            self.setStatusFmt("Applied transform to {d} nodes", .{requests.items.len});
                        }
                    } else |err| {
                        self.setStatusFmt("transform failed: {s}", .{@errorName(err)});
                    }
                } else if (self.state.setSelectedTransform(next) catch |err| {
                    self.setStatusFmt("transform failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatusFmt("Applied transform to {s}", .{node.name});
                }
            },
            .set_script => {
                const id = self.state.selection orelse return;
                if (self.selectedNode()) |node| {
                    if (node.locked) {
                        self.setStatus("Node is locked");
                        return;
                    }
                }
                if (self.currentPrefabTarget() != null) {
                    self.setStatus("Prefab scripts follow the prefab source; edit the prefab source");
                    return;
                }
                const script_name: ?[]const u8 = if (text.len == 0) null else text;
                if (self.state.setNodeScript(id, script_name) catch |err| {
                    self.setStatusFmt("script edit failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatus(if (text.len == 0) "Cleared script attachment" else "Updated script attachment");
                }
            },
            .set_visible => {
                if (self.currentPrefabChildTarget()) |target| {
                    _ = self.setPrefabChildVisible(target, flag != 0);
                    return;
                }
                if (self.state.setSelectedVisible(flag != 0) catch |err| {
                    self.setStatusFmt("visibility failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatus(if (flag != 0) "Node visible" else "Node hidden");
                }
            },
            .set_tool => {
                const tool_count: usize = 9;
                const tool_index: usize = @intCast(@max(0, @min(index, tool_count - 1)));
                self.state.setTool(@fromBackingInt(@intCast(tool_index)));
                self.setStatusFmt("Tool: {s}", .{@tagName(self.state.tool)});
            },
            .set_gizmo => {
                const gizmo_index: usize = @intCast(@max(0, @min(index, 3)));
                self.state.setGizmo(@fromBackingInt(@intCast(gizmo_index)));
                self.setStatusFmt("Gizmo: {s}", .{@tagName(self.state.gizmo)});
            },
            .toggle_multi_select => {
                self.state.setMultiSelect(!self.state.multi_select);
                self.setStatus(if (self.state.multi_select) "Multi-select mode enabled" else "Multi-select mode disabled");
            },
            .toggle_pivot_center => {
                self.state.setPivotCenter(!self.state.pivot_center);
                self.setStatus(if (self.state.pivot_center) "Transform pivot: selection center" else "Transform pivot: primary node");
            },
            .toggle_snap => {
                self.snap_enabled = !self.snap_enabled;
                self.setStatus(if (self.snap_enabled) "Snapping enabled" else "Snapping disabled");
            },
            .toggle_grid => {
                self.grid_visible = !self.grid_visible;
                self.setStatus(if (self.grid_visible) "Grid shown" else "Grid hidden");
            },
            .set_snap_increment => self.setSnapIncrement(@intCast(@max(index, 0)), text),
            .toggle_command_palette => self.toggleCommandPalette(),
            .set_palette_query => self.setPaletteQuery(text),
            .toggle_shortcuts => self.toggleShortcuts(),
            .save_recovery => self.saveRecoveryNow(),
            .restore_recovery => self.restoreRecovery(),
            .discard_recovery => self.discardRecovery(),
            .align_selection => self.alignSelection(index, flag),
            .distribute_selection => self.distributeSelection(index),
            .copy_nodes => self.copySelectedNodes(),
            .cut_nodes => self.cutSelectedNodes(),
            .paste_nodes => self.pasteNodesFromClipboard(),
            .toggle_lock => self.toggleSelectedLock(),
            .move_node_up => self.reorderSelectedSibling(-1),
            .move_node_down => self.reorderSelectedSibling(1),
            .outdent_node => self.outdentSelectedNode(),
            .set_tree_filter => self.setTreeFilter(text),
            .clear_tree_filter => self.clearTreeFilter(),
            .set_panel => {
                const panel_index: usize = @intCast(@max(0, @min(index, 7)));
                self.state.setPanel(@fromBackingInt(@intCast(panel_index)));
                self.setStatusFmt("Panel: {s}", .{@tagName(self.state.active_panel)});
            },
            .set_mobile_panel => {
                const panel_index: usize = @intCast(@max(0, @min(index, 7)));
                self.state.setMobilePanel(@fromBackingInt(@intCast(panel_index)));
                self.setStatusFmt("Panel: {s}", .{@tagName(self.state.mobile_panel)});
            },
            .toggle_drawer => {
                _ = self.state.toggleDrawer();
                self.setStatus(if (self.state.drawer_open) "Panel drawer opened" else "Panel drawer closed");
            },
            .toggle_play => self.togglePlay(),
            .save => self.saveProject(),
            .undo => {
                if (self.state.canUndo()) {
                    self.state.undoWithContext(self.historyTilemapContext()) catch |err| {
                        self.setStatusFmt("undo failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.prefab_selection = null;
                    self.preview_dirty = true;
                    self.setStatus("Undo");
                }
            },
            .redo => {
                if (self.state.canRedo()) {
                    self.state.redoWithContext(self.historyTilemapContext()) catch |err| {
                        self.setStatusFmt("redo failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.prefab_selection = null;
                    self.preview_dirty = true;
                    self.setStatus("Redo");
                }
            },
            .add_node => self.addCube(),
            .remove_node => self.removeSelected(),
            .reset_transform => {
                const node = self.selectedNode() orelse return;
                if (node.locked) {
                    self.setStatus("Node is locked");
                    return;
                }
                if (self.currentPrefabChildTarget()) |target| {
                    _ = self.resetPrefabChildTransform(target);
                    return;
                }
                if (self.state.selectedCount() > 1) {
                    var requests: std.ArrayList(editor.history.TransformChangeRequest) = .empty;
                    defer requests.deinit(self.allocator);
                    for (self.state.selectedIds()) |id| {
                        const selected = self.state.document.findNodeConst(id) orelse continue;
                        if (selected.kind == .reference_image or selected.locked) continue;
                        requests.append(self.allocator, .{ .id = id, .transform = .{} }) catch return;
                    }
                    if (self.state.applyTransformChanges("Reset node transforms", requests.items)) |changed| {
                        if (changed) {
                            self.preview_dirty = true;
                            self.setStatusFmt("Reset transforms for {d} nodes", .{requests.items.len});
                        }
                    } else |err| {
                        self.setStatusFmt("reset failed: {s}", .{@errorName(err)});
                    }
                } else if (self.state.setSelectedTransform(.{}) catch |err| {
                    self.setStatusFmt("reset failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatusFmt("Reset transform: {s}", .{node.name});
                }
            },
            .set_reference_visible => {
                _ = self.state.setReferenceVisible(flag != 0) catch |err| {
                    self.setStatusFmt("reference failed: {s}", .{@errorName(err)});
                    return;
                };
                self.setStatus(if (flag != 0) "Reference image shown" else "Reference image hidden");
            },
            .set_reference_opacity => {
                _ = self.state.setReferenceOpacity(@floatCast(values[0])) catch |err| {
                    self.setStatusFmt("reference failed: {s}", .{@errorName(err)});
                    return;
                };
                self.setStatusFmt("Reference opacity {d:.2}", .{values[0]});
            },
            .choose_reference => {
                const opacity = if (self.state.document.reference) |ref| ref.opacity else 0.5;
                const asset_path: []const u8 = if (self.textures.items.len > 0) self.textures.items[0].path else "assets/reference.ppm";
                _ = self.state.setReference(.{
                    .asset_path = asset_path,
                    .opacity = opacity,
                    .visible = true,
                }) catch |err| {
                    self.setStatusFmt("reference failed: {s}", .{@errorName(err)});
                    return;
                };
                self.setStatusFmt("Reference image chosen: {s}", .{asset_path});
            },
            .clear_reference => {
                _ = self.state.setReference(null) catch |err| {
                    self.setStatusFmt("reference failed: {s}", .{@errorName(err)});
                    return;
                };
                self.setStatus("Reference image cleared");
            },
            .reset_camera => {
                if (self.camera_matches_2d) {
                    self.resetEditorCamera2DFromAuthored();
                } else {
                    self.camera_manual_override = false;
                }
                self.redraw_requested = true;
                self.setStatus("Reset camera view");
            },
            .select_scene => self.switchScene(index),
            .new_scene => self.createScene(),
            .save_all => self.saveAllProject(),
            .select_script => self.selectScript(index),
            .reload_script => self.reloadSelectedScript(),
            .open_script_ide => self.openSelectedScriptInIde(),
            .generate_typings => self.generateTypings(),
            .set_model_params => self.setSelectedModelParams(values),
            .set_model_param => self.setSelectedModelParam(index, text),
            .add_component => self.addSelectedComponent(index),
            .remove_component => self.removeSelectedComponent(index),
            .set_component_field => self.setSelectedComponentField(index, flag, text),
            .reset_component_field => self.resetSelectedComponentField(index, flag),
            .duplicate_node => self.duplicateSelected(),
            .play_here => self.playHere(),
            .play_pause => self.togglePlayPause(),
            .play_step => self.stepPlay(),
            .play_slow => self.cycleTimeScale(),
            .play_restart => self.restartPlay(),
            .toggle_pause_on_error => self.togglePauseOnScriptError(),
            .play_apply_edits => self.applyPlayEditsToScene(),
            .play_discard_edits => self.discardPlayEdits(),
            .play_toggle_edit => self.togglePlayEdit(index),
            .play_open_script => self.openPlayScriptInIde(),
            .add_terrain => self.addTerrainNode(),
            .set_terrain_field => self.setSelectedTerrainField(index, text),
            .add_sdf => self.addSdfNode(),
            .set_sdf_field => self.setSelectedSdfField(index, text),
            .add_voxel => self.addVoxelNode(),
            .set_voxel_field => self.setSelectedVoxelField(index, text),
            .add_tilemap => self.addTilemapNode(),
            .set_tilemap_field => self.setSelectedTilemapField(index, text),
            .set_level_field => self.setSelectedLevelField(index, text),
            .level_begin_wall => self.beginWallTool(),
            .level_finish_wall => self.finishWallDraft(),
            .level_cancel_wall => self.cancelWallDraft(),
            .level_add_box => self.addLevelBox(),
            .level_add_prism => self.addLevelPrism(),
            .level_delete_element => self.deleteSelectedLevelElement(),
            .level_add_opening => self.addWallOpening(),
            .level_remove_opening => self.removeWallOpening(),
            .level_select_element => self.selectLevelElementRow(index),
            .add_camera_2d => self.addCamera2DNode(),
            .set_camera2d_field => self.setSelectedCamera2DField(index, text),
            .fit_camera => {
                if (self.camera_matches_2d) {
                    if (self.fitEditorCamera2DToTilemap()) {
                        self.setStatus("Fit 2D camera to tilemap");
                    } else {
                        self.setStatus("No tilemap to fit");
                    }
                } else {
                    self.setStatus("Fit camera is available in 2D workspace");
                }
            },
            .add_tileset => self.createTilesetFromTexture(),
            .add_tilemap_layer => self.addAuthoringLayer(flag != 0),
            .set_active_layer => {
                self.active_layer_index = if (index < 0) 0 else @intCast(index);
                self.redraw_requested = true;
            },
            .set_layer_flag => self.setAuthoringLayerFlag(index, flag),
            .move_layer => self.moveAuthoringLayer(index, flag),
            .remove_layer => self.removeAuthoringLayer(index),
            .select_palette_tile => {
                if (index >= 0) self.palette_tile = @intCast(index);
                self.setStatusFmt("Palette tile {d}", .{self.palette_tile});
            },
            .add_auto_tile_set => self.addAuthoringAutoSet(text),
            .set_auto_tile_slot => self.setAuthoringAutoSlot(index, text),
            .set_tileset_field => self.setAuthoringTilesetField(index, text),
            .set_active_tileset => {
                if (index >= 0 and @as(usize, @intCast(index)) < self.tilesets.items.len) {
                    self.replaceOptionalName(&self.active_tileset_name, self.tilesets.items[@intCast(index)].name);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                }
            },
            .set_active_tilemap => {
                if (index >= 0 and @as(usize, @intCast(index)) < self.tilemaps.items.len) {
                    self.replaceOptionalName(&self.active_tilemap_name, self.tilemaps.items[@intCast(index)].name);
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                }
            },
            .set_auto_tile_set => self.setAuthoringAutoSet(text),
            .new_scene_2d => self.createScene2D(),
            .new_script => self.createScript(text),
            .override_model_tint => self.overrideSelectedModelTint(),
            .remove_model_generated => self.toggleSelectedModelRemoved(),
            .clear_model_overrides => self.clearSelectedModelOverrides(),
            .add_camera => self.addCameraNode(),
            .use_camera => self.useSelectedCamera(),
            .connect_folder => self.connectFolder(),
            .import_project => self.importProjectFiles(),
            .download_project => self.downloadProject(),
            .copy_script_path => self.copySelectedScriptPath(),
            .dock_side => {
                self.side_dock = if (self.side_dock == .right) .left else .right;
                self.syncPanelLayoutToUi();
                self.setStatusFmt("Side panel docked {s}", .{if (self.side_dock == .left) "left" else "right"});
            },
            .reset_panel_layout => self.resetPanelLayout(),
            else => {},
        }
    }

    fn clearPlayEdits(self: *Runtime) void {
        for (self.play_edits.items) |*edit| edit.deinit(self.allocator);
        self.play_edits.clearRetainingCapacity();
    }

    fn removePlayEditAt(self: *Runtime, index: usize) void {
        if (index >= self.play_edits.items.len) return;
        var removed = self.play_edits.orderedRemove(index);
        removed.deinit(self.allocator);
    }

    fn findPlayEditIndex(
        self: *const Runtime,
        authored_id: Id,
        kind: PlayEditKind,
        component_name: []const u8,
        field_name: []const u8,
        behavior_name: []const u8,
        param_name: []const u8,
    ) ?usize {
        for (self.play_edits.items, 0..) |edit, index| {
            if (edit.kind != kind or !edit.authored_id.eql(authored_id)) continue;
            switch (kind) {
                .component_field => {
                    if (std.mem.eql(u8, edit.component_name, component_name) and std.mem.eql(u8, edit.field_name, field_name)) return index;
                },
                .behavior_param => {
                    if (std.mem.eql(u8, edit.behavior_name, behavior_name) and std.mem.eql(u8, edit.param_name, param_name)) return index;
                },
            }
        }
        return null;
    }

    fn dupePlayValue(self: *Runtime, value: ecs.Value) ?ecs.Value {
        return switch (value) {
            .bytes => |bytes| .{ .bytes = self.allocator.dupe(u8, bytes) catch return null },
            else => value,
        };
    }

    fn recordPlayEdit(
        self: *Runtime,
        authored_id: Id,
        kind: PlayEditKind,
        component_name: []const u8,
        field_name: []const u8,
        behavior_name: []const u8,
        param_name: []const u8,
        value: ecs.Value,
    ) void {
        if (self.findPlayEditIndex(authored_id, kind, component_name, field_name, behavior_name, param_name)) |index| {
            const edit = &self.play_edits.items[index];
            const owned = self.dupePlayValue(value) orelse return;
            if (edit.value == .bytes) self.allocator.free(edit.value.bytes);
            edit.value = owned;
            edit.selected = true;
            return;
        }
        const c_name: []const u8 = if (component_name.len != 0) self.allocator.dupe(u8, component_name) catch return else &.{};
        const f_name: []const u8 = if (field_name.len != 0) self.allocator.dupe(u8, field_name) catch return else &.{};
        const b_name: []const u8 = if (behavior_name.len != 0) self.allocator.dupe(u8, behavior_name) catch return else &.{};
        const p_name: []const u8 = if (param_name.len != 0) self.allocator.dupe(u8, param_name) catch return else &.{};
        const owned = self.dupePlayValue(value) orelse return;
        self.play_edits.append(self.allocator, .{
            .authored_id = authored_id,
            .kind = kind,
            .component_name = c_name,
            .field_name = f_name,
            .behavior_name = b_name,
            .param_name = p_name,
            .value = owned,
            .selected = true,
        }) catch {
            if (c_name.len != 0) self.allocator.free(c_name);
            if (f_name.len != 0) self.allocator.free(f_name);
            if (b_name.len != 0) self.allocator.free(b_name);
            if (p_name.len != 0) self.allocator.free(p_name);
            if (owned == .bytes) self.allocator.free(owned.bytes);
            return;
        };
    }

    fn removePlayEdit(
        self: *Runtime,
        authored_id: Id,
        kind: PlayEditKind,
        component_name: []const u8,
        field_name: []const u8,
        behavior_name: []const u8,
        param_name: []const u8,
    ) void {
        if (self.findPlayEditIndex(authored_id, kind, component_name, field_name, behavior_name, param_name)) |index| {
            self.removePlayEditAt(index);
        }
    }

    fn playEntityLabel(self: *const Runtime, world: *const ecs.World, entity: ecs.Entity) []const u8 {
        if (world.get(entity, scene_runtime.SceneName)) |name| {
            const slice = name.asSlice();
            if (slice.len != 0) return slice;
        }
        if (world.get(entity, scene_mod.NodeIdentity)) |identity| {
            if (self.state.document.findNodeConst(identity.id)) |node| return node.name;
        }
        return "Runtime Entity";
    }

    fn playEntityAuthoredId(self: *const Runtime, world: *const ecs.World, entity: ecs.Entity) ?Id {
        const identity = world.get(entity, scene_mod.NodeIdentity) orelse return null;
        if (self.state.document.findNodeConst(identity.id) == null) return null;
        return identity.id;
    }

    fn playSelectionAlive(self: *Runtime) ?ecs.Entity {
        const entity = self.play_selection orelse return null;
        const world = self.play.world() orelse return null;
        if (!world.isAlive(entity)) {
            self.play_selection = null;
            return null;
        }
        return entity;
    }

    fn selectPlayEntity(self: *Runtime, entity: ecs.Entity) void {
        const world = self.play.world() orelse return;
        if (!world.isAlive(entity)) {
            self.play_selection = null;
            return;
        }
        self.play_selection = entity;
        if (self.playEntityAuthoredId(world, entity)) |id| {
            _ = self.state.selectNode(id);
        } else {
            self.state.clearSelection();
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        if (self.playEntityAuthoredId(world, entity) == null) {
            self.setStatusFmt("Selected runtime-only entity {s}", .{self.playEntityLabel(world, entity)});
        } else {
            self.setStatusFmt("Selected runtime entity {s}", .{self.playEntityLabel(world, entity)});
        }
    }

    fn clearPlaySelection(self: *Runtime) void {
        self.play_selection = null;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn reconcilePlaySelection(self: *Runtime) void {
        if (!self.state.playing) {
            self.play_selection = null;
            return;
        }
        if (self.play_selection) |entity| {
            const world = self.play.world() orelse {
                self.play_selection = null;
                return;
            };
            if (!world.isAlive(entity)) self.play_selection = null;
        }
    }

    fn notifyFullscreenHost(self: *const Runtime, fullscreen: bool) void {
        if (self.fullscreen_hook) |hook| hook(self.fullscreen_hook_context, fullscreen);
    }

    /// Toggle game fullscreen mode: hide the editor chrome and show only
    /// the game (the play-mode viewport). On the web target the browser
    /// goes fullscreen in landscape, matching the standalone game hosts;
    /// on Android the activity requests landscape while in fullscreen mode
    /// and restores free rotation when leaving it.
    fn toggleFullscreen(self: *Runtime) void {
        self.state.fullscreen = !self.state.fullscreen;
        if (comptime builtin.target.os.tag == .freestanding) {
            loomis_host_request_fullscreen_landscape();
        }
        self.notifyFullscreenHost(self.state.fullscreen);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus(if (self.state.fullscreen) "Game mode: editor UI hidden" else "Editor UI restored");
    }

    fn clearSaveStorage(self: *Runtime) void {
        var iterator = self.save_storage.iterator();
        while (iterator.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.save_storage.clearRetainingCapacity();
    }

    fn clearSounds(self: *Runtime) void {
        var handles = self.sound_handles.keyIterator();
        while (handles.next()) |key| self.allocator.free(key.*);
        self.sound_handles.clearRetainingCapacity();
        var channels = self.sound_channels.keyIterator();
        while (channels.next()) |key| self.allocator.free(key.*);
        self.sound_channels.clearRetainingCapacity();
        self.audio_mixer.clear();
        self.sounds_loaded = false;
    }

    fn ensureSoundLoaded(self: *Runtime, asset: []const u8) ?u32 {
        if (self.sound_handles.get(asset)) |handle| return handle;
        // Browsers decode manifest sounds through WebAudio, so native decoding (and the C
        // Vorbis decoder it links) is compiled out of wasm targets entirely.
        if (comptime builtin.target.cpu.arch == .wasm32) {
            return null;
        } else {
            self.sounds_loaded = true;
            const io = self.io orelse self.process_io orelse return null;
            const directory = self.project.project_dir orelse return null;
            var asset_path: ?[]const u8 = null;
            for (self.project.manifest.sounds.items) |entry| {
                if (std.mem.eql(u8, entry.name, asset)) {
                    asset_path = entry.path;
                    break;
                }
            }
            const path = asset_path orelse return null;
            const is_wav = std.mem.endsWith(u8, path, ".wav") or std.mem.endsWith(u8, path, ".WAV");
            const is_ogg = std.mem.endsWith(u8, path, ".ogg") or std.mem.endsWith(u8, path, ".OGG");
            if (!is_wav and !is_ogg) return null;
            const full_path = std.fs.path.join(self.allocator, &.{ directory, path }) catch return null;
            defer self.allocator.free(full_path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, self.allocator, .limited(64 * 1024 * 1024)) catch return null;
            defer self.allocator.free(bytes);
            var parsed = if (is_ogg)
                loomis.assets.ogg.parse(self.allocator, bytes) catch return null
            else
                loomis.assets.wav.parse(self.allocator, bytes) catch return null;
            defer parsed.deinit(self.allocator);
            const handle = loomis.audio.upload(parsed.pcm, parsed.sample_rate, parsed.channels);
            if (handle == 0) return null;
            const name_copy = self.allocator.dupe(u8, asset) catch return handle;
            self.sound_handles.put(self.allocator, name_copy, handle) catch {
                self.allocator.free(name_copy);
            };
            return handle;
        }
    }

    fn soundPlay(self: *Runtime, asset: []const u8, channel: []const u8, volume: f32, loop: bool, fade: f32) bool {
        if (comptime builtin.target.cpu.arch == .wasm32) {
            return loomis_host_audio_play(asset.ptr, asset.len, channel.ptr, channel.len, volume, @intFromBool(loop), fade) != 0;
        }
        const handle = self.ensureSoundLoaded(asset) orelse return false;
        if (self.sound_channels.fetchRemove(channel)) |existing| {
            self.audio_mixer.stop(existing.value, fade);
            self.allocator.free(existing.key);
        }
        const mixer_channel = self.audio_mixer.play(handle, volume, loop);
        if (mixer_channel == 0) return false;
        if (fade > 0.0) {
            self.audio_mixer.setVolume(mixer_channel, 0.0, 0.0);
            self.audio_mixer.setVolume(mixer_channel, volume, fade);
        }
        const key_copy = self.allocator.dupe(u8, channel) catch return true;
        self.sound_channels.put(self.allocator, key_copy, mixer_channel) catch self.allocator.free(key_copy);
        return true;
    }

    fn soundStop(self: *Runtime, channel: []const u8, fade: f32) bool {
        if (comptime builtin.target.cpu.arch == .wasm32) {
            return loomis_host_audio_stop(channel.ptr, channel.len, fade) != 0;
        }
        if (self.sound_channels.fetchRemove(channel)) |existing| {
            self.audio_mixer.stop(existing.value, fade);
            self.allocator.free(existing.key);
            return true;
        }
        return false;
    }

    fn soundVolume(self: *Runtime, channel: []const u8, volume: f32, fade: f32) bool {
        if (comptime builtin.target.cpu.arch == .wasm32) {
            return loomis_host_audio_volume(channel.ptr, channel.len, volume, fade) != 0;
        }
        const mixer_channel = self.sound_channels.get(channel) orelse return false;
        self.audio_mixer.setVolume(mixer_channel, volume, fade);
        return true;
    }

    fn cacheStorageValue(self: *Runtime, key: []const u8, data: []const u8) bool {
        const value_copy = self.allocator.dupe(u8, data) catch return false;
        if (self.save_storage.getPtr(key)) |existing| {
            self.allocator.free(existing.*);
            existing.* = value_copy;
            return true;
        }
        const key_copy = self.allocator.dupe(u8, key) catch {
            self.allocator.free(value_copy);
            return false;
        };
        self.save_storage.put(self.allocator, key_copy, value_copy) catch {
            self.allocator.free(key_copy);
            self.allocator.free(value_copy);
            return false;
        };
        return true;
    }

    fn saveFilePath(self: *Runtime, key: []const u8) ?[]u8 {
        const directory = self.project.project_dir orelse return null;
        var name_buffer: [128]u8 = undefined;
        var name_len: usize = 0;
        for (key) |char| {
            if (name_len + 8 >= name_buffer.len) return null;
            name_buffer[name_len] = if (std.ascii.isAlphanumeric(char) or char == '.' or char == '_' or char == '-') char else '_';
            name_len += 1;
        }
        @memcpy(name_buffer[name_len .. name_len + 4], ".sav");
        const base_name = name_buffer[0 .. name_len + 4];
        return std.fs.path.join(self.allocator, &.{ directory, ".loomis", "saves", base_name }) catch null;
    }

    fn storageWrite(self: *Runtime, key: []const u8, data: []const u8) bool {
        if (key.len == 0 or data.len == 0) return false;
        _ = self.cacheStorageValue(key, data);
        if (comptime builtin.target.cpu.arch == .wasm32) {
            return loomis_host_storage_write(key.ptr, key.len, data.ptr, data.len) != 0;
        }
        const io = self.io orelse self.process_io orelse return true;
        const path = self.saveFilePath(key) orelse return true;
        defer self.allocator.free(path);
        if (std.fs.path.dirname(path)) |parent| std.Io.Dir.cwd().createDirPath(io, parent) catch return false;
        const temp_path = std.fmt.allocPrint(self.allocator, "{s}.tmp", .{path}) catch return false;
        defer self.allocator.free(temp_path);
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = temp_path, .data = data }) catch return false;
        std.Io.Dir.cwd().rename(temp_path, std.Io.Dir.cwd(), path, io) catch {
            std.Io.Dir.cwd().deleteFile(io, temp_path) catch {};
            return false;
        };
        return true;
    }

    fn storageRead(self: *Runtime, key: []const u8, out: []u8) i64 {
        if (self.save_storage.get(key)) |value| {
            if (out.len == 0) return @intCast(value.len);
            if (out.len < value.len) return -1;
            @memcpy(out[0..value.len], value);
            return @intCast(value.len);
        }
        if (comptime builtin.target.cpu.arch == .wasm32) {
            var key_buffer: [128]u8 = undefined;
            if (key.len > key_buffer.len) return -1;
            const key_len = key.len;
            @memcpy(key_buffer[0..key_len], key);
            if (out.len == 0) {
                return loomis_host_storage_read(key_buffer[0..key_len].ptr, key_len, key_buffer[0..key_len].ptr, 0);
            }
            const read = loomis_host_storage_read(key_buffer[0..key_len].ptr, key_len, out.ptr, out.len);
            if (read <= 0) return if (read == 0) 0 else -1;
            _ = self.cacheStorageValue(key, out[0..@intCast(read)]);
            return read;
        }
        const io = self.io orelse self.process_io orelse return -1;
        const path = self.saveFilePath(key) orelse return -1;
        defer self.allocator.free(path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, self.allocator, .limited(1024 * 1024)) catch return -1;
        defer self.allocator.free(bytes);
        _ = self.cacheStorageValue(key, bytes);
        if (out.len == 0) return @intCast(bytes.len);
        if (out.len < bytes.len) return -1;
        @memcpy(out[0..bytes.len], bytes);
        return @intCast(bytes.len);
    }

    fn storageClear(self: *Runtime, key: []const u8) bool {
        if (self.save_storage.fetchRemove(key)) |removed| {
            self.allocator.free(removed.key);
            self.allocator.free(removed.value);
        }
        if (comptime builtin.target.cpu.arch == .wasm32) {
            _ = loomis_host_storage_clear(key.ptr, key.len);
            return true;
        }
        const io = self.io orelse self.process_io orelse return true;
        const path = self.saveFilePath(key) orelse return true;
        defer self.allocator.free(path);
        std.Io.Dir.cwd().deleteFile(io, path) catch {};
        return true;
    }

    fn findProjectSceneForRoom(self: *Runtime, room: []const u8) ?*project.session.SceneEntry {
        if (self.project.findScene(room)) |entry| return entry;
        for (self.project.scenes.items) |*entry| {
            if (std.mem.eql(u8, entry.document.name, room)) return entry;
            const stem = std.fs.path.stem(entry.path);
            if (std.mem.eql(u8, stem, room)) return entry;
        }
        return null;
    }

    /// Queue a script-requested room transfer (`loomis.enter_room`). Resolves a project scene
    /// by path, document name, or file stem and loads it as the room overlay in the live play
    /// world. Persistent root-scene entities and script VMs stay alive.
    pub fn scriptEnterRoom(self: *Runtime, room: []const u8, entry: []const u8) bool {
        return self.scripts.enterRoom(room, entry);
    }

    pub fn scriptStorageWrite(self: *Runtime, key: []const u8, data: []const u8) bool {
        return self.storageWrite(key, data);
    }

    pub fn scriptStorageRead(self: *Runtime, key: []const u8, out: []u8) i64 {
        return self.storageRead(key, out);
    }

    pub fn scriptStorageClear(self: *Runtime, key: []const u8) bool {
        return self.storageClear(key);
    }

    pub fn scriptAudioPlay(self: *Runtime, asset: []const u8, channel: []const u8, volume: f32, loop: bool, fade: f32) bool {
        return self.scripts.audioPlay(asset, channel, volume, loop, fade);
    }

    pub fn scriptAudioStop(self: *Runtime, channel: []const u8, fade: f32) bool {
        return self.scripts.audioStop(channel, fade);
    }

    pub fn scriptAudioVolume(self: *Runtime, channel: []const u8, volume: f32, fade: f32) bool {
        return self.scripts.audioVolume(channel, volume, fade);
    }

    fn enterRoomFromScript(self: *Runtime, room: []const u8, entry: []const u8) bool {
        if (!self.play.isPlaying()) return false;
        const scene_entry = self.findProjectSceneForRoom(room) orelse {
            self.setStatusFmt("enter_room failed: unknown room '{s}'", .{room});
            return false;
        };
        if (self.play.rootDocument() == &scene_entry.document) {
            self.setStatusFmt("enter_room failed: '{s}' is the active root scene", .{room});
            return false;
        }
        _ = self.play.enterRoom(&scene_entry.document) catch |err| {
            self.setStatusFmt("enter_room failed: {s}", .{@errorName(err)});
            return false;
        };
        if (self.play.world()) |world| {
            if (self.play.sceneRuntime()) |scene_rt| {
                self.applyAuthoredTilemapsToDocument(world, scene_rt, &scene_entry.document);
            }
        }
        self.setStatusFmt("Entered room {s} ({s})", .{ scene_entry.document.name, entry });
        return true;
    }

    fn stopPlay(self: *Runtime) void {
        self.scripts.stop();
        self.play.stop();
        self.play_selection = null;
        self.clearPlayEdits();
        self.ui_input.clearEvents();
        self.stopUiScrollMomentum();
        const was_fullscreen = self.state.fullscreen;
        self.state.setPlaying(false);
        self.state.fullscreen = false;
        if (was_fullscreen) self.notifyFullscreenHost(false);
        self.preview_dirty = true;
        self.play_here_camera_id = null;
        self.play_player = .{};
    }

    /// Start the play fork (shared by Play and Play Here).
    fn startPlayFork(self: *Runtime) bool {
        self.stopUiScrollMomentum();
        if (self.prefab_edit) |edit| {
            self.setStatusFmt("Finish editing prefab {s} before Play", .{edit.name});
            return false;
        }
        if (!self.validatePlayTilemaps()) return false;
        self.scripts.beginPlay();
        self.play.stop();
        self.play.start(&self.state.document, self.definitions, self.project.prefabs.items, self.scripts.binder()) catch |err| {
            self.scripts.stop();
            self.setStatusFmt("play start failed: {s}", .{@errorName(err)});
            return false;
        };
        if (self.play.world()) |world| {
            self.scripts.bindWorld(world) catch |err| {
                self.scripts.stop();
                self.play.stop();
                self.setStatusFmt("play script setup failed: {s}", .{@errorName(err)});
                return false;
            };
            _ = animation_mod.stepWorld(world, self.project.animations.items, 0) catch {};
        }
        self.applyAuthoredTilemapsToSession(&self.play);
        self.applyAuthoredLevelsToSession(&self.play);
        self.setupFirstPersonPlayer();
        self.ui_input.clearEvents();
        self.play_camera = null;
        self.clearPlayEdits();
        self.play_selection = null;
        if (self.state.selection) |selected_id| {
            if (self.play.sceneRuntime()) |scene_rt| self.play_selection = scene_rt.entityFor(selected_id);
        }
        self.state.setPlaying(true);
        self.ui_model_dirty = true;
        return true;
    }

    fn togglePlay(self: *Runtime) void {
        if (self.state.playing) {
            self.stopPlay();
            self.setStatus("Stopped play mode");
            return;
        }
        self.play_here_camera_id = null;
        const preflight_issues = self.preflightPlayValidation();
        if (!self.startPlayFork()) return;
        if (preflight_issues > 0) {
            self.setStatusFmt("Play mode: fresh forked runtime world ({d} validation issue(s) in Assets)", .{preflight_issues});
        } else {
            self.setStatus("Play mode: fresh forked runtime world");
        }
    }

    /// Play Here: run the whole scene with the selected camera as the play camera.
    /// The authored active camera choice and selection are not modified.
    fn playHere(self: *Runtime) void {
        // Restarting replaces any existing fork.
        if (self.state.playing) self.stopPlay();
        const preflight_issues = self.preflightPlayValidation();
        if (!self.validatePlayTilemaps()) return;
        // Choose the play camera: the selected node when it is a camera node,
        // otherwise the authored active camera.
        self.play_here_camera_id = null;
        if (self.state.selectedNode()) |node| {
            if (node.kind == .camera3d or node.kind == .camera2d) {
                self.play_here_camera_id = node.id;
            }
        }
        if (!self.startPlayFork()) return;
        if (self.play_selection == null) {
            if (self.playCameraEntity()) |camera_entity| {
                if (self.play.world()) |world| {
                    if (world.isAlive(camera_entity)) {
                        self.play_selection = camera_entity;
                        if (self.playEntityAuthoredId(world, camera_entity)) |id| _ = self.state.selectNode(id);
                    }
                }
            }
        }
        if (self.play_here_camera_id != null) {
            const name = self.state.document.findNodeConst(self.play_here_camera_id.?).?.name;
            if (preflight_issues > 0) {
                self.setStatusFmt("Play Here: camera {s} as play camera ({d} validation issue(s) in Assets)", .{ name, preflight_issues });
            } else {
                self.setStatusFmt("Play Here: camera {s} as play camera", .{name});
            }
        } else {
            if (preflight_issues > 0) {
                self.setStatusFmt("Play Here: active camera as play camera ({d} validation issue(s) in Assets)", .{preflight_issues});
            } else {
                self.setStatus("Play Here: active camera as play camera");
            }
        }
    }

    fn togglePlayPause(self: *Runtime) void {
        if (!self.state.playing) return;
        if (self.play.isPaused()) {
            self.play.resumeRun();
            self.scripts.clearInput();
            self.setStatus("Resumed play");
        } else {
            if (self.play.isPlaying()) self.play.pause();
            self.scripts.clearInput();
            self.setStatus("Paused play; simulation and script timers stopped");
        }
        self.ui_model_dirty = true;
    }

    fn stepPlay(self: *Runtime) void {
        if (!self.state.playing or !self.play.isPlaying()) return;
        self.play.stepOnce();
        const sim_dt = project.session.PlaySession.fixed_step * self.play.timeScale();
        self.stepAnimations(sim_dt);
        const paused_for_error = self.runPlayScripts(sim_dt);
        self.scripts.clearInput();
        self.reconcilePlaySelection();
        if (!paused_for_error) self.setStatus("Stepped: one simulation step applied; paused");
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn stepAnimations(self: *Runtime, dt: f32) void {
        const world = self.play.world() orelse return;
        _ = animation_mod.stepWorld(world, self.project.animations.items, dt) catch {};
    }

    fn runPlayScripts(self: *Runtime, dt: f32) bool {
        const errors_before = self.scripts.errorCount();
        self.scripts.frame(dt);
        if (self.pause_on_script_error and self.scripts.errorCount() > errors_before) {
            self.pauseForScriptError();
            return true;
        }
        return false;
    }

    fn pauseForScriptError(self: *Runtime) void {
        if (!self.state.playing) return;
        self.play.pause();
        const entry = self.scripts.lastErrorEntry();
        var node_label: []const u8 = "runtime";
        var script_label: []const u8 = "";
        var message: []const u8 = "script error";
        if (entry) |error_entry| {
            script_label = error_entry.script_name;
            message = error_entry.message;
            if (error_entry.entity_bits != 0) {
                if (self.play.world()) |world| {
                    const entity = ecs.Entity.fromBits(error_entry.entity_bits);
                    if (world.isAlive(entity)) {
                        node_label = self.playEntityLabel(world, entity);
                        self.selectPlayEntity(entity);
                    }
                }
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Paused on script error in {s} ({s}): {s}", .{ node_label, script_label, message });
    }

    fn togglePauseOnScriptError(self: *Runtime) void {
        self.pause_on_script_error = !self.pause_on_script_error;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus(if (self.pause_on_script_error) "Pause on script error enabled" else "Pause on script error disabled");
    }

    fn cycleTimeScale(self: *Runtime) void {
        if (!self.state.playing or !self.play.isPlaying()) return;
        self.play.cycleTimeScale();
        self.setStatusFmt("Time scale {d:.2}x", .{self.play.timeScale()});
        self.ui_model_dirty = true;
    }

    fn restartPlay(self: *Runtime) void {
        if (!self.state.playing) return;
        // Restart rebuilds a fresh fork and resets timing; the play-here camera
        // override is preserved.
        const play_here_camera_id = self.play_here_camera_id;
        self.stopPlay();
        self.play_here_camera_id = play_here_camera_id;
        if (!self.startPlayFork()) return;
        self.setStatus("Restarted play mode: fresh forked runtime world");
    }

    fn validatePlayTilemaps(self: *Runtime) bool {
        for (self.state.document.nodes.items) |node| {
            if (node.kind != .tilemap) continue;
            const asset_name = node.tilemap_asset orelse {
                self.setStatusFmt("Play Here blocked: tilemap node {s} has no asset", .{node.name});
                return false;
            };
            const map = self.findTilemap(asset_name) orelse {
                self.setStatusFmt("Play Here blocked: missing tilemap asset {s}", .{asset_name});
                return false;
            };
            map.asset.validate() catch |err| {
                self.setStatusFmt("Play Here blocked: invalid tilemap {s} ({s})", .{ asset_name, @errorName(err) });
                return false;
            };
            const tileset = self.findTileset(map.asset.tileset) orelse {
                self.setStatusFmt("Play Here blocked: missing tileset {s}", .{map.asset.tileset});
                return false;
            };
            tileset.asset.validate() catch |err| {
                self.setStatusFmt("Play Here blocked: invalid tileset {s} ({s})", .{ map.asset.tileset, @errorName(err) });
                return false;
            };
            if (self.findEditorTexture(tileset.asset.atlas_texture) == null) {
                self.setStatusFmt("Play Here blocked: missing atlas texture {s}", .{tileset.asset.atlas_texture});
                return false;
            }
            for (map.asset.layers.items) |layer| {
                if (layer.kind == .auto_tile and tileset.asset.findAutoTileSetConst(layer.auto_set) == null) {
                    self.setStatusFmt("Play Here blocked: missing auto-tile set {s}", .{layer.auto_set});
                    return false;
                }
            }
        }
        return true;
    }

    fn commitPrefabEditState(self: *Runtime) bool {
        const edit = self.prefab_edit orelse return false;
        const source = self.project.findPrefab(edit.name) orelse {
            self.setStatusFmt("Prefab source {s} is no longer loaded", .{edit.name});
            return false;
        };
        const bytes = self.state.encode(self.definitions) catch |err| {
            self.setStatusFmt("Prefab encode failed: {s}", .{@errorName(err)});
            return false;
        };
        defer self.allocator.free(bytes);
        var decoded = scene_document.decode(self.allocator, bytes, self.definitions) catch |err| {
            self.setStatusFmt("Prefab decode failed: {s}", .{@errorName(err)});
            return false;
        };
        errdefer decoded.deinit();
        source.document.deinit();
        source.document = decoded;
        source.status = .ok;
        source.setDiagnostic(self.allocator, "");
        source.dirty = true;
        self.asset_catalog_dirty = true;
        return true;
    }

    fn savePrefabEdit(self: *Runtime) void {
        if (!self.commitPrefabEditState()) return;
        const edit = self.prefab_edit orelse return;
        const name_copy = self.allocator.dupe(u8, edit.name) catch return;
        defer self.allocator.free(name_copy);
        const source = self.project.findPrefab(name_copy) orelse return;
        if (builtin.target.os.tag != .freestanding) {
            if (self.io) |io| {
                if (self.project.project_dir != null) {
                    self.project.savePrefab(io, name_copy) catch |err| {
                        self.setStatusFmt("save prefab failed: {s}", .{@errorName(err)});
                        return;
                    };
                    if (self.project.manifest_dirty) {
                        self.project.saveManifest(io) catch |err| {
                            self.setStatusFmt("save manifest failed: {s}", .{@errorName(err)});
                            return;
                        };
                    }
                    self.state.markSaved();
                    self.setStatusFmt("Saved prefab {s} to project folder", .{name_copy});
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
            }
        } else {
            const bytes = prefab_mod.encodeSource(self.allocator, source, self.definitions) catch |err| {
                self.setStatusFmt("prefab encode failed: {s}", .{@errorName(err)});
                return;
            };
            defer self.allocator.free(bytes);
            const mode = loomis_host_write_file(source.path.ptr, source.path.len, bytes.ptr, bytes.len);
            if (mode != 0) {
                if (self.project.manifest_dirty) {
                    if (self.project.encodeManifest()) |manifest_bytes| {
                        defer self.allocator.free(manifest_bytes);
                        if (loomis_host_write_file("loomis.project".ptr, "loomis.project".len, manifest_bytes.ptr, manifest_bytes.len) != 0) {
                            self.project.markManifestClean();
                        }
                    } else |_| {}
                }
                source.dirty = false;
                self.state.markSaved();
                if (mode == 2) {
                    self.setStatusFmt("Saving prefab {s} to browser storage", .{name_copy});
                } else {
                    self.setStatusFmt("Saving prefab {s} to project folder", .{name_copy});
                }
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                return;
            }
        }
        source.dirty = false;
        self.state.markSaved();
        self.setStatusFmt("Saved prefab {s} in memory", .{name_copy});
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn writeDirtyPrefabsToHost(self: *Runtime, queued_mode: *c_int) void {
        for (self.project.prefabs.items) |*source| {
            if (!source.dirty or source.status != .ok) continue;
            const bytes = prefab_mod.encodeSource(self.allocator, source, self.definitions) catch continue;
            defer self.allocator.free(bytes);
            const mode = loomis_host_write_file(source.path.ptr, source.path.len, bytes.ptr, bytes.len);
            if (mode != 0) {
                queued_mode.* = mode;
                source.dirty = false;
            }
        }
    }

    fn writeDirtyLevelAssetsToHost(self: *Runtime, queued_mode: *c_int) void {
        for (self.project.levels.items) |*entry| {
            if (!entry.dirty) continue;
            const mode = loomis_host_write_file(entry.path.ptr, entry.path.len, entry.bytes.ptr, entry.bytes.len);
            if (mode != 0) {
                queued_mode.* = mode;
                entry.dirty = false;
            }
        }
    }

    fn flushLevelAssetsToSession(self: *Runtime) !void {
        for (self.levels.items) |*level| {
            const bytes = try level_geometry.encode(self.allocator, &level.asset);
            defer self.allocator.free(bytes);
            if (self.project.findLevelAsset(level.name)) |entry| {
                if (!entry.dirty and std.mem.eql(u8, entry.bytes, bytes)) continue;
                try self.project.replaceLevelAssetBytes(level.name, entry.path, bytes);
            }
        }
    }

    fn writeDirtyDataAssetsToHost(self: *Runtime, queued_mode: *c_int) void {
        for (self.project.data.schemas.items) |*schema| {
            if (!schema.dirty or schema.status != .ok) continue;
            const bytes = schema.encode() catch continue;
            defer self.allocator.free(bytes);
            const mode = loomis_host_write_file(schema.path.ptr, schema.path.len, bytes.ptr, bytes.len);
            if (mode != 0) {
                queued_mode.* = mode;
                schema.dirty = false;
            }
        }
        for (self.project.data.tables.items) |*table| {
            if (!table.dirty or table.status != .ok) continue;
            const bytes = table.encode() catch continue;
            defer self.allocator.free(bytes);
            const mode = loomis_host_write_file(table.path.ptr, table.path.len, bytes.ptr, bytes.len);
            if (mode != 0) {
                queued_mode.* = mode;
                table.dirty = false;
            }
        }
        for (self.project.scenarios.items) |*scenario| {
            if (!scenario.dirty) continue;
            const bytes = scenario.encode() catch continue;
            defer self.allocator.free(bytes);
            const mode = loomis_host_write_file(scenario.path.ptr, scenario.path.len, bytes.ptr, bytes.len);
            if (mode != 0) {
                queued_mode.* = mode;
                scenario.dirty = false;
            }
        }
    }

    fn flushStateToSession(self: *Runtime) !void {
        if (self.prefab_edit != null) return;
        if (!self.state.isDirty()) return;
        const active = self.project.active_scene;
        const bytes = try self.state.encode(self.definitions);
        defer self.allocator.free(bytes);
        try self.project.replaceSceneBytes(active, bytes);
    }

    fn syncTileAssetToProject(
        self: *Runtime,
        kind: project.TileAssetKind,
        name: []const u8,
        bytes: []const u8,
    ) !void {
        self.asset_catalog_dirty = true;
        if (self.project.findTileAsset(name)) |existing| {
            if (!existing.dirty and std.mem.eql(u8, existing.bytes, bytes)) return;
            try self.project.replaceTileAssetBytes(name, bytes);
            return;
        }
        const extension = switch (kind) {
            .tileset => "tileset",
            .tilemap => "tilemap",
        };
        const path = try std.fmt.allocPrint(self.allocator, "tiles/{s}.{s}", .{ name, extension });
        defer self.allocator.free(path);
        switch (kind) {
            .tileset => try self.project.addTilesetAsset(name, path, bytes),
            .tilemap => try self.project.addTilemapAsset(name, path, bytes),
        }
    }

    /// Encode runtime tile assets into the project session so folder/OPFS/File System Access
    /// and ZIP saves all see the same authoritative bytes. Only changed assets are replaced.
    fn flushTileAssetsToSession(self: *Runtime) !void {
        for (self.tilesets.items) |*tileset| {
            const bytes = try tile_assets.encodeTileset(self.allocator, &tileset.asset);
            defer self.allocator.free(bytes);
            try self.syncTileAssetToProject(.tileset, tileset.name, bytes);
        }
        for (self.tilemaps.items) |*tilemap| {
            const bytes = try tile_assets.encodeTilemap(self.allocator, &tilemap.asset);
            defer self.allocator.free(bytes);
            try self.syncTileAssetToProject(.tilemap, tilemap.name, bytes);
        }
    }

    fn connectFolder(self: *Runtime) void {
        if (comptime builtin.target.os.tag == .freestanding) {
            if (loomis_host_pick_folder() != 0) {
                self.setStatus("Choose a project folder...");
            } else {
                self.setStatus("Folder picker unavailable (use Import Files or Download ZIP)");
            }
        } else {
            self.folder_pick_requested = true;
            self.setStatus("Choose a project folder...");
        }
        self.ui_model_dirty = true;
    }

    fn importProjectFiles(self: *Runtime) void {
        if (comptime builtin.target.os.tag == .freestanding) {
            if (loomis_host_pick_files() != 0) {
                self.setStatus("Choose project files to import...");
            } else {
                self.setStatus("Project file picker unavailable");
            }
        } else {
            self.setStatus("Import Files is available in the browser editor");
        }
        self.ui_model_dirty = true;
    }

    fn downloadProject(self: *Runtime) void {
        if (comptime builtin.target.os.tag != .freestanding) {
            self.setStatus("Download ZIP is available in the browser editor");
            return;
        }
        self.saveAllProject();
        const count = loomis_host_download_project();
        if (count > 0) {
            self.setStatusFmt("Prepared project ZIP download ({d} files)", .{count});
        } else {
            self.setStatus("No project files available to download");
        }
    }

    pub fn setHostStatus(self: *Runtime, message: []const u8) void {
        self.setStatus(message);
        self.redraw_requested = true;
    }

    pub fn notifyWriteResult(self: *Runtime, path: []const u8, ok: bool) void {
        if (std.mem.startsWith(u8, path, ".loomis/recovery/")) return;
        const current_status = self.statusSlice();
        if (std.mem.startsWith(u8, current_status, "Prepared project ZIP download")) {
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return;
        }
        const mode = hostPersistenceMode();
        if (ok) {
            // Background writes should only replace a status that is still reporting the save;
            // a newer user action (IDE launch, copy, download, etc.) keeps its status.
            const still_saving = std.mem.startsWith(u8, current_status, "Saving ") or std.mem.startsWith(u8, current_status, "Generated typings");
            if (still_saving) {
                if (mode == 2) {
                    if (std.mem.startsWith(u8, path, ".loomis/generated/")) {
                        self.setStatusFmt("Generated typings saved to browser storage: {s}", .{path});
                    } else {
                        self.setStatusFmt("Saved {s} to browser storage", .{path});
                    }
                } else {
                    self.setStatusFmt("Saved {s} to project folder", .{path});
                }
            }
        } else if (mode == 2) {
            self.setStatusFmt("Browser storage save failed: {s}", .{path});
        } else {
            self.setStatusFmt("Folder save failed: {s}", .{path});
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn saveProject(self: *Runtime) void {
        if (self.prefab_edit != null) {
            self.savePrefabEdit();
            return;
        }
        const active = self.project.active_scene;
        self.flushStateToSession() catch |err| {
            self.setStatusFmt("save encode failed: {s}", .{@errorName(err)});
            return;
        };
        self.flushTileAssetsToSession() catch |err| {
            self.setStatusFmt("tile asset encode failed: {s}", .{@errorName(err)});
            return;
        };
        self.flushLevelAssetsToSession() catch |err| {
            self.setStatusFmt("level asset encode failed: {s}", .{@errorName(err)});
            return;
        };
        if (builtin.target.os.tag != .freestanding) {
            if (self.io) |io| {
                if (self.project.project_dir != null) {
                    self.project.saveScene(io, active) catch |err| {
                        self.setStatusFmt("save disk failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.project.saveTileAssets(io) catch |err| {
                        self.setStatusFmt("save tile assets failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.project.saveLevelAssets(io) catch |err| {
                        self.setStatusFmt("save level assets failed: {s}", .{@errorName(err)});
                        return;
                    };
                    if (self.project.dirtyPrefabCount() > 0) {
                        self.project.savePrefabs(io) catch |err| {
                            self.setStatusFmt("save prefab assets failed: {s}", .{@errorName(err)});
                            return;
                        };
                    }
                    if (self.project.dirtyDataCount() > 0) {
                        self.project.saveDataAssets(io) catch |err| {
                            self.setStatusFmt("save data assets failed: {s}", .{@errorName(err)});
                            return;
                        };
                    }
                    if (self.project.manifest_dirty) {
                        self.project.saveManifest(io) catch |err| {
                            self.setStatusFmt("save manifest failed: {s}", .{@errorName(err)});
                            return;
                        };
                    }
                    self.state.markSaved();
                    self.clearActiveRecoveryAfterSave();
                    self.setStatus("Saved scene and tile assets to project folder");
                    return;
                }
            }
        } else {
            const entry = self.project.activeEntry() orelse return;
            const bytes = self.project.encodeScene(active) catch |err| {
                self.setStatusFmt("save encode failed: {s}", .{@errorName(err)});
                return;
            };
            defer self.allocator.free(bytes);
            var queued_mode = loomis_host_write_file(entry.path.ptr, entry.path.len, bytes.ptr, bytes.len);
            if (queued_mode != 0) self.writeDirtyTileAssetsToHost(&queued_mode);
            self.writeDirtyLevelAssetsToHost(&queued_mode);
            self.writeDirtyPrefabsToHost(&queued_mode);
            self.writeDirtyDataAssetsToHost(&queued_mode);
            if (queued_mode != 0) {
                if (self.project.manifest_dirty) {
                    if (self.project.encodeManifest()) |manifest_bytes| {
                        defer self.allocator.free(manifest_bytes);
                        if (loomis_host_write_file("loomis.project".ptr, "loomis.project".len, manifest_bytes.ptr, manifest_bytes.len) != 0) {
                            self.project.markManifestClean();
                        }
                    } else |_| {}
                }
                self.project.markSceneClean(active) catch {};
                self.state.markSaved();
                self.clearActiveRecoveryAfterSave();
                if (queued_mode == 2) {
                    self.setStatusFmt("Saving {s} and tile assets to browser storage", .{entry.path});
                } else {
                    self.setStatusFmt("Saving {s} and tile assets to project folder", .{entry.path});
                }
                return;
            }
        }
        self.project.markSceneClean(active) catch {};
        self.state.markSaved();
        self.clearActiveRecoveryAfterSave();
        self.setStatus("Saved scene in memory");
    }

    fn writeDirtyTileAssetsToHost(self: *Runtime, queued_mode: *c_int) void {
        for (self.tilesets.items) |*entry| {
            const project_entry = self.project.findTileAssetEntry(entry.name) orelse continue;
            if (!project_entry.dirty) continue;
            const mode = loomis_host_write_file(project_entry.path.ptr, project_entry.path.len, project_entry.bytes.ptr, project_entry.bytes.len);
            if (mode != 0) {
                queued_mode.* = mode;
                project_entry.dirty = false;
            }
        }
        for (self.tilemaps.items) |*entry| {
            const project_entry = self.project.findTileAssetEntry(entry.name) orelse continue;
            if (!project_entry.dirty) continue;
            const mode = loomis_host_write_file(project_entry.path.ptr, project_entry.path.len, project_entry.bytes.ptr, project_entry.bytes.len);
            if (mode != 0) {
                queued_mode.* = mode;
                project_entry.dirty = false;
            }
        }
    }

    fn saveAllProject(self: *Runtime) void {
        if (self.prefab_edit != null) {
            if (!self.commitPrefabEditState()) return;
        }
        self.flushStateToSession() catch |err| {
            self.setStatusFmt("save encode failed: {s}", .{@errorName(err)});
            return;
        };
        self.flushTileAssetsToSession() catch |err| {
            self.setStatusFmt("tile asset encode failed: {s}", .{@errorName(err)});
            return;
        };
        self.flushLevelAssetsToSession() catch |err| {
            self.setStatusFmt("level asset encode failed: {s}", .{@errorName(err)});
            return;
        };
        if (builtin.target.os.tag != .freestanding) {
            if (self.io) |io| {
                if (self.project.project_dir != null) {
                    self.project.saveAll(io) catch |err| {
                        self.setStatusFmt("save project failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.state.markSaved();
                    self.clearAllRecoveriesAfterSave();
                    self.setStatus("Saved project scenes, tile assets, and manifest");
                    return;
                }
            }
        } else {
            var queued_mode: c_int = 0;
            for (0..self.project.sceneCount()) |index| {
                const entry = self.project.sceneEntry(index) orelse continue;
                const bytes = self.project.encodeScene(index) catch |err| {
                    self.setStatusFmt("save encode failed: {s}", .{@errorName(err)});
                    return;
                };
                defer self.allocator.free(bytes);
                const mode = loomis_host_write_file(entry.path.ptr, entry.path.len, bytes.ptr, bytes.len);
                if (mode != 0) queued_mode = mode;
            }
            if (queued_mode != 0) self.writeDirtyTileAssetsToHost(&queued_mode);
            self.writeDirtyLevelAssetsToHost(&queued_mode);
            self.writeDirtyPrefabsToHost(&queued_mode);
            self.writeDirtyDataAssetsToHost(&queued_mode);
            if (queued_mode != 0) {
                if (self.project.encodeManifest()) |manifest_bytes| {
                    defer self.allocator.free(manifest_bytes);
                    _ = loomis_host_write_file("loomis.project".ptr, "loomis.project".len, manifest_bytes.ptr, manifest_bytes.len);
                } else |_| {}
                for (0..self.project.sceneCount()) |index| self.project.markSceneClean(index) catch {};
                self.project.markManifestClean();
                self.state.markSaved();
                self.clearAllRecoveriesAfterSave();
                if (queued_mode == 2) {
                    self.setStatus("Saving project scenes, tile assets, and manifest to browser storage");
                } else {
                    self.setStatus("Saving project scenes, tile assets, and manifest to folder");
                }
                return;
            }
        }
        for (0..self.project.sceneCount()) |index| self.project.markSceneClean(index) catch {};
        self.project.markManifestClean();
        self.state.markSaved();
        self.clearAllRecoveriesAfterSave();
        self.setStatus("Saved project in memory");
    }

    fn switchScene(self: *Runtime, index: i32) void {
        self.stopUiScrollMomentum();
        if (self.prefab_edit) |edit| {
            self.setStatusFmt("Finish editing prefab {s} before switching scenes", .{edit.name});
            return;
        }
        const count: i32 = @intCast(self.project.sceneCount());
        if (index < 0 or index >= count) return;
        const target: usize = @intCast(index);
        if (target == self.project.active_scene) return;
        if (self.state.playing) self.stopPlay();
        self.flushStateToSession() catch |err| {
            self.setStatusFmt("scene flush failed: {s}", .{@errorName(err)});
            return;
        };
        self.project.setActive(target) catch |err| {
            self.setStatusFmt("scene switch failed: {s}", .{@errorName(err)});
            return;
        };
        const bytes = self.project.encodeScene(target) catch |err| {
            self.setStatusFmt("scene load failed: {s}", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(bytes);
        const previous_panel = self.state.active_panel;
        const previous_mobile_panel = self.state.mobile_panel;
        const previous_drawer = self.state.drawer_open;
        const previous_tool = self.state.tool;
        const previous_gizmo_mode = self.state.gizmo;
        self.state.loadBytes(bytes, self.definitions) catch |err| {
            self.setStatusFmt("scene decode failed: {s}", .{@errorName(err)});
            return;
        };
        self.prefab_selection = null;
        self.state.active_panel = previous_panel;
        self.state.mobile_panel = previous_mobile_panel;
        self.state.tool = previous_tool;
        self.state.gizmo = previous_gizmo_mode;
        self.updateStateViewport();
        _ = self.state.setDrawerOpen(previous_drawer);
        self.updateStateViewport();
        self.camera_manual_override = false;
        self.authored_camera_valid = false;
        self.last_preview_camera = null;
        self.selectInitialCamera();
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        const path = if (self.project.activeEntry()) |entry| entry.path else "";
        self.setStatusFmt("Opened scene {s}", .{path});
    }

    fn createScene(self: *Runtime) void {
        self.stopUiScrollMomentum();
        if (self.prefab_edit) |edit| {
            self.setStatusFmt("Finish editing prefab {s} before creating a scene", .{edit.name});
            return;
        }
        if (self.state.playing) self.stopPlay();
        self.flushStateToSession() catch |err| {
            self.setStatusFmt("scene flush failed: {s}", .{@errorName(err)});
            return;
        };
        var number = self.scene_counter;
        var path: []u8 = &.{};
        while (number < self.scene_counter + 1024) : (number += 1) {
            const candidate = std.fmt.allocPrint(self.allocator, "scenes/scene_{d}.scene", .{number}) catch return;
            if (self.project.findSceneIndex(candidate) == null) {
                path = candidate;
                break;
            }
            self.allocator.free(candidate);
        }
        if (path.len == 0) {
            self.setStatus("Could not allocate a new scene path");
            return;
        }
        defer self.allocator.free(path);
        self.scene_counter = number + 1;

        var doc = scene_document.SceneDocument.init(self.allocator);
        doc.setName(std.fs.path.stem(path)) catch {
            doc.deinit();
            return;
        };
        doc.addNode(.{
            .id = Id.fromWords(0xED17C001, number),
            .name = "Scene",
            .kind = .group,
        }) catch |err| {
            doc.deinit();
            self.setStatusFmt("new scene failed: {s}", .{@errorName(err)});
            return;
        };
        const new_index = self.project.addScene(path, doc) catch |err| {
            doc.deinit();
            self.setStatusFmt("new scene failed: {s}", .{@errorName(err)});
            return;
        };
        self.project.setActive(new_index) catch {};
        self.project.markSceneDirty(new_index) catch {};
        const bytes = self.project.encodeScene(new_index) catch |err| {
            self.setStatusFmt("new scene encode failed: {s}", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(bytes);
        const previous_panel = self.state.active_panel;
        const previous_mobile_panel = self.state.mobile_panel;
        const previous_drawer = self.state.drawer_open;
        const previous_tool = self.state.tool;
        const previous_gizmo_mode = self.state.gizmo;
        self.state.loadBytes(bytes, self.definitions) catch |err| {
            self.setStatusFmt("new scene load failed: {s}", .{@errorName(err)});
            return;
        };
        self.state.active_panel = previous_panel;
        self.state.mobile_panel = previous_mobile_panel;
        self.state.tool = previous_tool;
        self.state.gizmo = previous_gizmo_mode;
        self.updateStateViewport();
        _ = self.state.setDrawerOpen(previous_drawer);
        self.camera_manual_override = false;
        self.authored_camera_valid = false;
        self.last_preview_camera = null;
        self.selectInitialCamera();
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Created scene {s}", .{path});
    }

    fn selectedModelContext(self: *Runtime) ?struct { instance_id: Id, definition: *const model.Definition } {
        const node = self.selectedNode() orelse return null;
        if (node.kind != .model_instance) return null;
        const instance_id = node.model_instance orelse return null;
        for (self.state.document.models.instances.items) |instance| {
            if (!instance.id.eql(instance_id)) continue;
            const definition = model.findDefinition(self.definitions, instance.definition_name) orelse return null;
            return .{ .instance_id = instance_id, .definition = definition };
        }
        return null;
    }

    fn setSelectedModelParams(self: *Runtime, values: [8]f64) void {
        const context = self.selectedModelContext() orelse {
            self.setStatus("No model instance selected");
            return;
        };
        const width = @max(values[0], 0.05);
        const height = @max(values[1], 0.05);
        const depth = @max(values[2], 0.05);
        if (!std.math.isFinite(width) or !std.math.isFinite(height) or !std.math.isFinite(depth)) return;
        var assignments: [3]model.ParamAssignment = undefined;
        var assignment_count: usize = 0;
        const names = [_][]const u8{ "width", "height", "depth" };
        const numbers = [_]f64{ width, height, depth };
        for (context.definition.specs) |spec| {
            for (names, numbers) |name, value| {
                if (spec.name.len == 0 or !std.mem.eql(u8, spec.name, name)) continue;
                if (assignment_count >= assignments.len) break;
                assignments[assignment_count] = .{ .name = spec.name, .value = .{ .float = value } };
                assignment_count += 1;
            }
        }
        if (assignment_count == 0) return;
        if (self.state.setModelParams(context.instance_id, context.definition, assignments[0..assignment_count], self.definitions) catch |err| {
            self.setStatusFmt("model param edit failed: {s}", .{@errorName(err)});
            return;
        }) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Updated {s} parameters", .{context.definition.name});
        }
    }

    fn setSelectedModelParam(self: *Runtime, index: i32, raw_text: []const u8) void {
        const context = self.selectedModelContext() orelse {
            self.setStatus("No model instance selected");
            return;
        };
        if (index < 0 or @as(usize, @intCast(index)) >= context.definition.specs.len) return;
        const spec = context.definition.specs[@intCast(index)];
        const text = std.mem.trim(u8, raw_text, " \t\r\n");
        if (text.len == 0) {
            self.setStatusFmt("Parameter {s} cannot be empty", .{spec.name});
            return;
        }
        const value: model.ParamValue = switch (spec.kind) {
            .float => blk: {
                const parsed = std.fmt.parseFloat(f64, text) catch {
                    self.setStatusFmt("Invalid float for {s}: {s}", .{ spec.name, text });
                    return;
                };
                if (!std.math.isFinite(parsed)) {
                    self.setStatusFmt("Invalid float for {s}: {s}", .{ spec.name, text });
                    return;
                }
                break :blk .{ .float = parsed };
            },
            .int => .{ .int = std.fmt.parseInt(i64, text, 10) catch {
                self.setStatusFmt("Invalid int for {s}: {s}", .{ spec.name, text });
                return;
            } },
            .boolean => blk: {
                if (std.mem.eql(u8, text, "true") or std.mem.eql(u8, text, "1") or std.mem.eql(u8, text, "on")) break :blk .{ .boolean = true };
                if (std.mem.eql(u8, text, "false") or std.mem.eql(u8, text, "0") or std.mem.eql(u8, text, "off")) break :blk .{ .boolean = false };
                self.setStatusFmt("Invalid bool for {s}: {s}", .{ spec.name, text });
                return;
            },
        };
        const assignments = [_]model.ParamAssignment{.{ .name = spec.name, .value = value }};
        if (self.state.setModelParams(context.instance_id, context.definition, &assignments, self.definitions) catch |err| {
            self.setStatusFmt("model param edit failed: {s}", .{@errorName(err)});
            return;
        }) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Updated {s}.{s}", .{ context.definition.name, spec.name });
        }
    }

    fn addSelectedComponent(self: *Runtime, schema_index: i32) void {
        if (self.currentPrefabTarget() != null) {
            self.setStatus("Prefab overrides edit existing fields; edit the prefab source to add components or behaviors");
            return;
        }
        const node = self.selectedNode() orelse {
            self.setStatus("Select a node before adding a component");
            return;
        };
        if (node.locked) {
            self.setStatus("Node is locked");
            return;
        }
        if (schema_index < 0) return;
        const requested: usize = @intCast(schema_index);
        if (requested >= component_schema.components.len) {
            const behavior = self.behaviorEntryAt(requested) orelse return;
            if (behavior.attached) {
                self.setStatusFmt("{s} is already on {s}", .{ behavior.name, node.name });
                return;
            }
            const changed = self.state.addNodeBehavior(node.id, behavior.name) catch |err| {
                self.setStatusFmt("Add behavior failed: {s}", .{@errorName(err)});
                return;
            };
            if (changed) {
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.setStatusFmt("Added behavior {s} to {s}", .{ behavior.name, node.name });
            }
            return;
        }
        const spec = &component_schema.components[requested];
        if (self.state.document.findNodeComponentConst(node.id, spec.name) != null) {
            self.setStatusFmt("{s} is already on {s}", .{ spec.label, node.name });
            return;
        }
        var component_value = component_schema.makeDefaultComponent(self.allocator, spec) catch |err| {
            self.setStatusFmt("component creation failed: {s}", .{@errorName(err)});
            return;
        };
        defer component_schema.freeGeneratedComponent(self.allocator, &component_value);
        const changed = self.state.addNodeComponent(node.id, component_value) catch |err| {
            self.setStatusFmt("Add component failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Added {s} to {s}", .{ spec.label, node.name });
        }
    }

    fn removeSelectedComponent(self: *Runtime, schema_index: i32) void {
        if (self.currentPrefabTarget() != null) {
            self.setStatus("Prefab overrides edit existing fields; edit the prefab source to add or remove components or behaviors");
            return;
        }
        const node = self.selectedNode() orelse return;
        if (node.locked) {
            self.setStatus("Node is locked");
            return;
        }
        if (schema_index < 0) return;
        const requested: usize = @intCast(schema_index);
        if (requested >= component_schema.components.len) {
            const behavior = self.behaviorEntryAt(requested) orelse return;
            if (!behavior.attached) return;
            const changed = self.state.removeNodeBehavior(node.id, behavior.name) catch |err| {
                self.setStatusFmt("Remove behavior failed: {s}", .{@errorName(err)});
                return;
            };
            if (changed) {
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.setStatusFmt("Removed behavior {s} from {s}", .{ behavior.name, node.name });
            }
            return;
        }
        const spec = &component_schema.components[requested];
        const changed = self.state.removeNodeComponent(node.id, spec.name) catch |err| {
            self.setStatusFmt("Remove component failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Removed {s} from {s}", .{ spec.label, node.name });
        }
    }

    fn findSchemaSpecByName(name: []const u8) ?*const component_schema.ComponentSpec {
        for (&component_schema.components) |*spec| {
            if (std.mem.eql(u8, spec.name, name)) return spec;
        }
        return null;
    }

    fn authoredComponentValue(self: *const Runtime, authored_id: Id, spec: *const component_schema.ComponentSpec, field_spec: *const component_schema.FieldSpec) ecs.Value {
        if (self.state.document.findNodeConst(authored_id) == null) return component_schema.defaultValue(field_spec);
        if (self.state.document.findNodeComponentConst(authored_id, spec.name)) |component| {
            for (component.fields) |field| {
                if (std.mem.eql(u8, field.name, field_spec.name)) return field.value;
            }
        }
        return component_schema.defaultValue(field_spec);
    }

    fn playComponentCompatible(self: *Runtime, authored_id: Id, spec: *const component_schema.ComponentSpec) bool {
        const node = self.state.document.findNodeConst(authored_id) orelse return false;
        if (component_schema.providedByKind(node.kind, spec.name)) return true;
        return self.state.document.findNodeComponentConst(authored_id, spec.name) != null;
    }

    fn authoredBehaviorParamValue(
        self: *Runtime,
        authored_id: Id,
        behavior_name: []const u8,
        declaration: *const behavior_schema.Declaration,
        param_index: usize,
    ) ?ecs.Value {
        const node = self.state.document.findNodeConst(authored_id) orelse return null;
        _ = node;
        const attachment = self.state.document.findBehaviorConst(authored_id, behavior_name) orelse return null;
        const param = if (param_index < declaration.params.len) &declaration.params[param_index] else null;
        if (param) |decl_param| {
            if (storedBehaviorValue(attachment, decl_param.name)) |stored| {
                if (behavior_schema.validateOverride(decl_param, stored)) return stored;
                return behavior_schema.resolveValue(decl_param, null);
            }
            return behavior_schema.resolveValue(decl_param, null);
        }
        return null;
    }

    fn setSelectedPlayField(self: *Runtime, schema_index: i32, field_index: i32, raw_text: []const u8) void {
        const world = self.play.world() orelse return;
        const entity = self.playSelectionAlive() orelse {
            self.setStatus("Select a runtime entity before editing play fields");
            return;
        };
        if (schema_index < 0) return;
        const requested: usize = @intCast(schema_index);
        if (requested >= component_schema.components.len) {
            self.setSelectedPlayBehaviorField(world, entity, requested, field_index, raw_text);
            return;
        }
        const spec = &component_schema.components[requested];
        if (field_index < 0 or @as(usize, @intCast(field_index)) >= spec.fields.len) return;
        const field = &spec.fields[@intCast(field_index)];
        const comp_id = world.componentIdByName(spec.name) orelse {
            self.setStatusFmt("Runtime entity has no {s} component", .{spec.name});
            return;
        };
        if (!world.hasId(entity, comp_id)) {
            self.setStatusFmt("Runtime entity has no {s} component", .{spec.name});
            return;
        }
        var parsed = component_schema.parseValue(self.allocator, field, raw_text) catch |err| {
            self.setStatusFmt("Invalid play {s}.{s}: {s}", .{ spec.label, field.label, @errorName(err) });
            return;
        };
        defer parsed.deinit(self.allocator);
        world.setField(entity, comp_id, field.name, parsed.value) catch |err| {
            self.setStatusFmt("Play field update failed: {s}", .{@errorName(err)});
            return;
        };
        if (self.playEntityAuthoredId(world, entity)) |authored_id| {
            if (self.playComponentCompatible(authored_id, spec)) {
                const authored_value = self.authoredComponentValue(authored_id, spec, field);
                if (component_schema.valueEql(parsed.value, authored_value)) {
                    self.removePlayEdit(authored_id, .component_field, spec.name, field.name, "", "");
                } else {
                    self.recordPlayEdit(authored_id, .component_field, spec.name, field.name, "", "", parsed.value);
                }
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Play updated {s}.{s}", .{ spec.label, field.label });
    }

    fn setSelectedPlayBehaviorField(
        self: *Runtime,
        world: *ecs.World,
        entity: ecs.Entity,
        schema_index: usize,
        field_index: i32,
        raw_text: []const u8,
    ) void {
        if (field_index < 0) return;
        const behavior_ordinal = schema_index - component_schema.components.len;
        const binding = self.scripts.behaviorBindingAt(entity, behavior_ordinal) orelse return;
        const behavior_name = self.allocator.dupe(u8, binding.name) catch return;
        defer self.allocator.free(behavior_name);
        const declaration = self.scripts.behaviorDeclaration(behavior_name) orelse {
            self.setStatusFmt("Behavior {s} is unresolved", .{behavior_name});
            return;
        };
        const param_index: usize = @intCast(field_index);
        if (param_index >= declaration.params.len) {
            self.setStatusFmt("Stored {s} value is not live-editable", .{behavior_name});
            return;
        }
        const param = &declaration.params[param_index];
        var parsed = behavior_schema.parseValue(self.allocator, param, raw_text) catch |err| {
            self.setStatusFmt("Invalid play {s}.{s}: {s}", .{ behavior_name, param.name, @errorName(err) });
            return;
        };
        defer parsed.deinit(self.allocator);
        if (!self.scripts.setBehaviorParamOverride(entity, behavior_name, param.name, parsed.value)) {
            self.setStatusFmt("Behavior {s} is not bound on this runtime entity", .{behavior_name});
            return;
        }
        if (self.playEntityAuthoredId(world, entity)) |authored_id| {
            if (self.authoredBehaviorParamValue(authored_id, behavior_name, declaration, param_index)) |authored_value| {
                if (behavior_schema.valueEql(parsed.value, authored_value)) {
                    self.removePlayEdit(authored_id, .behavior_param, "", "", behavior_name, param.name);
                } else {
                    self.recordPlayEdit(authored_id, .behavior_param, "", "", behavior_name, param.name, parsed.value);
                }
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Play updated {s}.{s}", .{ behavior_name, param.name });
    }

    fn resetSelectedPlayField(self: *Runtime, schema_index: i32, field_index: i32) void {
        const world = self.play.world() orelse return;
        const entity = self.playSelectionAlive() orelse return;
        if (schema_index < 0) return;
        const requested: usize = @intCast(schema_index);
        if (requested >= component_schema.components.len) {
            const behavior_ordinal = requested - component_schema.components.len;
            const binding = self.scripts.behaviorBindingAt(entity, behavior_ordinal) orelse return;
            const behavior_name = self.allocator.dupe(u8, binding.name) catch return;
            defer self.allocator.free(behavior_name);
            const declaration = self.scripts.behaviorDeclaration(behavior_name) orelse return;
            if (field_index < 0 or @as(usize, @intCast(field_index)) >= declaration.params.len) return;
            const param_index: usize = @intCast(field_index);
            const param = &declaration.params[param_index];
            const value: ecs.Value = if (self.playEntityAuthoredId(world, entity)) |authored_id|
                self.authoredBehaviorParamValue(authored_id, behavior_name, declaration, param_index) orelse behavior_schema.resolveValue(param, null)
            else
                behavior_schema.resolveValue(param, null);
            if (!self.scripts.setBehaviorParamOverride(entity, behavior_name, param.name, value)) return;
            if (self.playEntityAuthoredId(world, entity)) |authored_id| {
                self.removePlayEdit(authored_id, .behavior_param, "", "", behavior_name, param.name);
            }
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            self.setStatusFmt("Reset live {s}.{s}", .{ behavior_name, param.name });
            return;
        }
        const spec = &component_schema.components[requested];
        if (field_index < 0 or @as(usize, @intCast(field_index)) >= spec.fields.len) return;
        const field = &spec.fields[@intCast(field_index)];
        const comp_id = world.componentIdByName(spec.name) orelse return;
        if (!world.hasId(entity, comp_id)) return;
        const value: ecs.Value = if (self.playEntityAuthoredId(world, entity)) |authored_id|
            if (self.playComponentCompatible(authored_id, spec))
                self.authoredComponentValue(authored_id, spec, field)
            else
                component_schema.defaultValue(field)
        else
            component_schema.defaultValue(field);
        world.setField(entity, comp_id, field.name, value) catch return;
        if (self.playEntityAuthoredId(world, entity)) |authored_id| {
            self.removePlayEdit(authored_id, .component_field, spec.name, field.name, "", "");
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Reset live {s}.{s}", .{ spec.label, field.label });
    }

    fn discardPlayEdits(self: *Runtime) void {
        if (self.play_edits.items.len == 0) return;
        const count = self.play_edits.items.len;
        self.clearPlayEdits();
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Discarded {d} play change(s)", .{count});
    }

    fn togglePlayEdit(self: *Runtime, index: i32) void {
        if (index < 0 or @as(usize, @intCast(index)) >= self.play_edits.items.len) return;
        const edit = &self.play_edits.items[@intCast(index)];
        edit.selected = !edit.selected;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus(if (edit.selected) "Marked play change for Apply to Scene" else "Unmarked play change for Apply to Scene");
    }

    fn applyPlayEditsToScene(self: *Runtime) void {
        if (self.play_edits.items.len == 0) {
            self.setStatus("No live play edits to apply");
            return;
        }
        var requests: std.ArrayList(editor.history.FieldChangeRequest) = .empty;
        defer requests.deinit(self.allocator);
        var applied_indices: std.ArrayList(usize) = .empty;
        defer applied_indices.deinit(self.allocator);
        for (self.play_edits.items, 0..) |*edit, edit_index| {
            if (!edit.selected) continue;
            if (self.state.document.findNodeConst(edit.authored_id) == null) continue;
            switch (edit.kind) {
                .component_field => {
                    const spec = findSchemaSpecByName(edit.component_name) orelse continue;
                    if (!self.playComponentCompatible(edit.authored_id, spec)) continue;
                    requests.append(self.allocator, .{
                        .id = edit.authored_id,
                        .component_name = edit.component_name,
                        .field_name = edit.field_name,
                        .value = edit.value,
                    }) catch return;
                    applied_indices.append(self.allocator, edit_index) catch return;
                },
                .behavior_param => {
                    const declaration = self.scripts.behaviorDeclaration(edit.behavior_name) orelse continue;
                    const param = declaration.findParam(edit.param_name) orelse continue;
                    if (self.state.document.findBehaviorConst(edit.authored_id, edit.behavior_name) == null) continue;
                    const default_value = behavior_schema.resolveValue(param, null);
                    requests.append(self.allocator, .{
                        .id = edit.authored_id,
                        .behavior_name = edit.behavior_name,
                        .param_name = edit.param_name,
                        .value = if (behavior_schema.valueEql(edit.value, default_value)) null else edit.value,
                    }) catch return;
                    applied_indices.append(self.allocator, edit_index) catch return;
                },
            }
        }
        if (requests.items.len == 0) {
            self.setStatus("No compatible authored fields selected to apply");
            return;
        }
        const changed = self.state.applyFieldChanges("Apply play changes to scene", requests.items) catch |err| {
            self.setStatusFmt("Apply to scene failed: {s}", .{@errorName(err)});
            return;
        };
        if (!changed) {
            self.setStatus("Play changes already match the authored scene");
            return;
        }
        var remove_index = applied_indices.items.len;
        while (remove_index > 0) {
            remove_index -= 1;
            self.removePlayEditAt(applied_indices.items[remove_index]);
        }
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Applied {d} play change(s) to scene", .{requests.items.len});
    }

    fn openPlayScriptInIde(self: *Runtime) void {
        const entity = self.playSelectionAlive() orelse {
            self.setStatus("Select a runtime entity with a script first");
            return;
        };
        const script_index = self.scripts.scriptForEntity(entity) orelse {
            self.setStatus("Selected runtime entity has no attached script");
            return;
        };
        self.selected_script = script_index;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.openSelectedScriptInIde();
    }

    fn setMultiComponentField(self: *Runtime, schema_index: i32, field_index: i32, raw_text: []const u8) void {
        if (schema_index < 0) return;
        const requested: usize = @intCast(schema_index);
        var requests: std.ArrayList(editor.history.FieldChangeRequest) = .empty;
        defer requests.deinit(self.allocator);
        var label_buffer: [128]u8 = undefined;
        if (requested >= component_schema.components.len) {
            const entry = self.behaviorEntryAt(requested) orelse return;
            if (!entry.attached) return;
            const declaration = self.declarationForBehaviorEntry(entry) orelse {
                self.setStatusFmt("Behavior {s} is unresolved", .{entry.name});
                return;
            };
            if (field_index < 0 or @as(usize, @intCast(field_index)) >= declaration.params.len) return;
            const param = &declaration.params[@intCast(field_index)];
            var parsed = behavior_schema.parseValue(self.allocator, param, raw_text) catch |err| {
                self.setStatusFmt("Invalid {s}.{s}: {s}", .{ entry.name, param.name, @errorName(err) });
                return;
            };
            defer parsed.deinit(self.allocator);
            const default_value = behavior_schema.resolveValue(param, null);
            const request_value: ?ecs.Value = if (behavior_schema.valueEql(parsed.value, default_value)) null else parsed.value;
            for (self.state.selectedIds()) |id| {
                const node = self.state.document.findNodeConst(id) orelse continue;
                if (node.locked) continue;
                if (self.state.document.findBehaviorConst(id, entry.name) == null) continue;
                requests.append(self.allocator, .{
                    .id = id,
                    .behavior_name = entry.name,
                    .param_name = param.name,
                    .value = request_value,
                }) catch return;
            }
            if (requests.items.len == 0) return;
            const label = std.fmt.bufPrint(&label_buffer, "Edit {s}.{s}", .{ entry.name, param.name }) catch "Edit behavior";
            if (self.state.applyFieldChanges(label, requests.items)) |changed| {
                if (changed) {
                    self.preview_dirty = true;
                    self.ui_model_dirty = true;
                    self.setStatusFmt("Updated {s}.{s} on {d} nodes", .{ entry.name, param.name, requests.items.len });
                }
            } else |err| {
                self.setStatusFmt("Set behavior parameter failed: {s}", .{@errorName(err)});
            }
            return;
        }
        const spec = &component_schema.components[requested];
        if (field_index < 0 or @as(usize, @intCast(field_index)) >= spec.fields.len) return;
        const field = &spec.fields[@intCast(field_index)];
        var parsed = component_schema.parseValue(self.allocator, field, raw_text) catch |err| {
            self.setStatusFmt("Invalid {s}.{s}: {s}", .{ spec.label, field.label, @errorName(err) });
            return;
        };
        defer parsed.deinit(self.allocator);
        for (self.state.selectedIds()) |id| {
            const node = self.state.document.findNodeConst(id) orelse continue;
            if (node.locked) continue;
            if (!component_schema.providedByKind(node.kind, spec.name) and
                self.state.document.findNodeComponentConst(id, spec.name) == null) continue;
            requests.append(self.allocator, .{
                .id = id,
                .component_name = spec.name,
                .field_name = field.name,
                .value = parsed.value,
            }) catch return;
        }
        if (requests.items.len == 0) return;
        const label = std.fmt.bufPrint(&label_buffer, "Edit {s}.{s}", .{ spec.name, field.name }) catch "Edit field";
        if (self.state.applyFieldChanges(label, requests.items)) |changed| {
            if (changed) {
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.setStatusFmt("Updated {s}.{s} on {d} nodes", .{ spec.label, field.label, requests.items.len });
            }
        } else |err| {
            self.setStatusFmt("Set component field failed: {s}", .{@errorName(err)});
        }
    }

    fn resetMultiComponentField(self: *Runtime, schema_index: i32, field_index: i32) void {
        if (schema_index < 0) return;
        const requested: usize = @intCast(schema_index);
        var requests: std.ArrayList(editor.history.FieldChangeRequest) = .empty;
        defer requests.deinit(self.allocator);
        var label_buffer: [128]u8 = undefined;
        if (requested >= component_schema.components.len) {
            const entry = self.behaviorEntryAt(requested) orelse return;
            if (!entry.attached) return;
            const declaration = self.declarationForBehaviorEntry(entry) orelse return;
            if (field_index < 0 or @as(usize, @intCast(field_index)) >= declaration.params.len) return;
            const param = &declaration.params[@intCast(field_index)];
            for (self.state.selectedIds()) |id| {
                const node = self.state.document.findNodeConst(id) orelse continue;
                if (node.locked) continue;
                if (self.state.document.findBehaviorConst(id, entry.name) == null) continue;
                requests.append(self.allocator, .{
                    .id = id,
                    .behavior_name = entry.name,
                    .param_name = param.name,
                    .value = null,
                }) catch return;
            }
            if (requests.items.len == 0) return;
            const label = std.fmt.bufPrint(&label_buffer, "Reset {s}.{s}", .{ entry.name, param.name }) catch "Reset behavior";
            if (self.state.applyFieldChanges(label, requests.items)) |changed| {
                if (changed) {
                    self.preview_dirty = true;
                    self.ui_model_dirty = true;
                    self.setStatusFmt("Reset {s}.{s} on {d} nodes", .{ entry.name, param.name, requests.items.len });
                }
            } else |err| {
                self.setStatusFmt("Reset behavior parameter failed: {s}", .{@errorName(err)});
            }
            return;
        }
        const spec = &component_schema.components[requested];
        if (field_index < 0 or @as(usize, @intCast(field_index)) >= spec.fields.len) return;
        const field = &spec.fields[@intCast(field_index)];
        for (self.state.selectedIds()) |id| {
            const node = self.state.document.findNodeConst(id) orelse continue;
            if (node.locked) continue;
            const provided = component_schema.providedByKind(node.kind, spec.name);
            if (!provided and self.state.document.findNodeComponentConst(id, spec.name) == null) continue;
            requests.append(self.allocator, .{
                .id = id,
                .component_name = spec.name,
                .field_name = field.name,
                .value = if (provided) null else component_schema.defaultValue(field),
            }) catch return;
        }
        if (requests.items.len == 0) return;
        const label = std.fmt.bufPrint(&label_buffer, "Reset {s}.{s}", .{ spec.name, field.name }) catch "Reset field";
        if (self.state.applyFieldChanges(label, requests.items)) |changed| {
            if (changed) {
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.setStatusFmt("Reset {s}.{s} on {d} nodes", .{ spec.label, field.label, requests.items.len });
            }
        } else |err| {
            self.setStatusFmt("Reset component field failed: {s}", .{@errorName(err)});
        }
    }

    fn setSelectedComponentField(self: *Runtime, schema_index: i32, field_index: i32, raw_text: []const u8) void {
        if (self.state.playing) {
            self.setSelectedPlayField(schema_index, field_index, raw_text);
            return;
        }
        if (self.state.selectedCount() > 1) {
            self.setMultiComponentField(schema_index, field_index, raw_text);
            return;
        }
        const node = self.selectedNode() orelse return;
        if (node.locked) {
            self.setStatus("Node is locked");
            return;
        }
        if (schema_index < 0) return;
        const requested: usize = @intCast(schema_index);
        const prefab_target = self.currentPrefabTarget();
        if (requested >= component_schema.components.len) {
            if (prefab_target) |target| {
                self.setPrefabBehaviorField(target, requested, field_index, raw_text);
            } else {
                self.setSelectedBehaviorField(node, requested, field_index, raw_text);
            }
            return;
        }
        const spec = &component_schema.components[requested];
        if (field_index < 0 or @as(usize, @intCast(field_index)) >= spec.fields.len) return;
        const field = &spec.fields[@intCast(field_index)];
        var parsed = component_schema.parseValue(self.allocator, field, raw_text) catch |err| {
            self.setStatusFmt("Invalid {s}.{s}: {s}", .{ spec.label, field.label, @errorName(err) });
            return;
        };
        defer parsed.deinit(self.allocator);
        if (prefab_target) |target| {
            _ = self.setPrefabComponentField(target, spec, field, parsed.value);
            return;
        }
        const changed = self.state.setNodeField(node.id, spec.name, field.name, parsed.value) catch |err| {
            self.setStatusFmt("Set component field failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Updated {s}.{s}", .{ spec.label, field.label });
        }
    }

    fn resetSelectedComponentField(self: *Runtime, schema_index: i32, field_index: i32) void {
        if (self.state.playing) {
            self.resetSelectedPlayField(schema_index, field_index);
            return;
        }
        if (self.state.selectedCount() > 1) {
            self.resetMultiComponentField(schema_index, field_index);
            return;
        }
        const node = self.selectedNode() orelse return;
        if (node.locked) {
            self.setStatus("Node is locked");
            return;
        }
        if (schema_index < 0) return;
        const requested: usize = @intCast(schema_index);
        const prefab_target = self.currentPrefabTarget();
        if (requested >= component_schema.components.len) {
            if (prefab_target) |target| {
                self.resetPrefabBehaviorField(target, requested, field_index);
            } else {
                self.resetSelectedBehaviorField(node, requested, field_index);
            }
            return;
        }
        const spec = &component_schema.components[requested];
        if (field_index < 0 or @as(usize, @intCast(field_index)) >= spec.fields.len) return;
        const field = &spec.fields[@intCast(field_index)];
        if (prefab_target) |target| {
            _ = self.clearPrefabComponentField(target, spec, field);
            return;
        }
        const changed = if (component_schema.providedByKind(node.kind, spec.name))
            self.state.clearNodeField(node.id, spec.name, field.name) catch |err| {
                self.setStatusFmt("Reset component field failed: {s}", .{@errorName(err)});
                return;
            }
        else
            self.state.setNodeField(node.id, spec.name, field.name, component_schema.defaultValue(field)) catch |err| {
                self.setStatusFmt("Reset component field failed: {s}", .{@errorName(err)});
                return;
            };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Reset {s}.{s}", .{ spec.label, field.label });
        }
    }

    fn overrideSelectedModelTint(self: *Runtime) void {
        const context = self.selectedModelContext() orelse {
            self.setStatus("No model instance selected");
            return;
        };
        const tint = [4]f32{ 0.96, 0.76, 0.28, 1.0 };
        if (self.state.setModelFieldOverride(
            context.instance_id,
            "",
            "render.MeshInstance3D",
            "tint",
            .{ .bytes = std.mem.sliceAsBytes(&tint) },
            self.definitions,
        ) catch |err| {
            self.setStatusFmt("model override failed: {s}", .{@errorName(err)});
            return;
        }) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatus("Created model tint override");
        }
    }

    fn toggleSelectedModelRemoved(self: *Runtime) void {
        const context = self.selectedModelContext() orelse {
            self.setStatus("No model instance selected");
            return;
        };
        var updated = self.state.document.models.getOverride(context.instance_id, "") orelse model.NodeOverride{};
        updated.removed = !updated.removed;
        if (self.state.setModelOverride(context.instance_id, "", updated, self.definitions) catch |err| {
            self.setStatusFmt("model override failed: {s}", .{@errorName(err)});
            return;
        }) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatus(if (updated.removed) "Model instance override: hidden" else "Model instance override: restored");
        }
    }

    fn clearSelectedModelOverrides(self: *Runtime) void {
        const context = self.selectedModelContext() orelse {
            self.setStatus("No model instance selected");
            return;
        };
        if (self.state.clearModelOverride(context.instance_id, "", self.definitions) catch |err| {
            self.setStatusFmt("model override clear failed: {s}", .{@errorName(err)});
            return;
        }) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatus("Cleared model overrides");
        }
    }

    fn cameraNodeCount(self: *const Runtime) usize {
        var count: usize = 0;
        for (self.state.document.nodes.items) |node| {
            if (node.kind == .camera3d or node.kind == .camera2d) count += 1;
        }
        return count;
    }

    /// Resolve the explicit active authored camera. When the stored active id is missing or
    /// stale, only a sole remaining camera is adopted; multiple cameras never fall back to the
    /// first node implicitly.
    fn resolveActiveCameraNode(self: *Runtime) ?*scene_document.SceneNode {
        if (self.active_camera_node_id) |id| {
            if (self.state.document.findNode(id)) |node| {
                if (node.kind == .camera3d or node.kind == .camera2d) return node;
            }
            self.active_camera_node_id = null;
        }
        var only: ?*scene_document.SceneNode = null;
        var count: usize = 0;
        for (self.state.document.nodes.items) |*node| {
            if (node.kind != .camera3d and node.kind != .camera2d) continue;
            count += 1;
            only = node;
        }
        if (count == 1) {
            self.active_camera_node_id = only.?.id;
            return only;
        }
        return null;
    }

    fn selectInitialCamera(self: *Runtime) void {
        self.active_camera_node_id = null;
        _ = self.resolveActiveCameraNode();
    }

    fn addTerrainNode(self: *Runtime) void {
        var id = Id.fromWords(0xED170003, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(0xED170003, self.next_node_id);
        }
        self.next_node_id += 1;
        const defaults = comp.Terrain3D{};
        var fields = [_]model.FieldValue{
            .{ .name = "seed", .value = .{ .u64 = defaults.seed } },
            .{ .name = "amplitude", .value = .{ .f32 = defaults.amplitude } },
            .{ .name = "frequency", .value = .{ .f32 = defaults.frequency } },
            .{ .name = "base_height", .value = .{ .f32 = defaults.base_height } },
            .{ .name = "chunk_size", .value = .{ .f32 = defaults.chunk_size } },
            .{ .name = "view_radius", .value = .{ .u64 = defaults.view_radius } },
            .{ .name = "lod_full", .value = .{ .u64 = defaults.lod_full } },
            .{ .name = "lod_coarse", .value = .{ .u64 = defaults.lod_coarse } },
            .{ .name = "segments", .value = .{ .u64 = defaults.segments } },
            .{ .name = "upload_budget", .value = .{ .u64 = defaults.upload_budget } },
            .{ .name = "edit_x", .value = .{ .i64 = defaults.edit_x } },
            .{ .name = "edit_z", .value = .{ .i64 = defaults.edit_z } },
            .{ .name = "edit_delta", .value = .{ .f32 = defaults.edit_delta } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.Terrain3D", .fields = &fields },
        };
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        const name = std.fmt.allocPrint(self.allocator, "Terrain {d}", .{self.next_node_id}) catch return;
        defer self.allocator.free(name);
        const node = scene_document.SceneNode{
            .id = id,
            .parent = parent_id,
            .name = name,
            .kind = .terrain,
            .components = &components,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("add terrain failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Added terrain {s}", .{name});
    }

    fn setSelectedTerrainField(self: *Runtime, field: i32, raw_text: []const u8) void {
        const node_id = self.state.selection orelse {
            self.setStatus("Select a terrain node first");
            return;
        };
        const text = std.mem.trim(u8, raw_text, " \t\r\n");
        if (text.len == 0) {
            self.setStatus("Terrain field cannot be empty");
            return;
        }
        const field_name: []const u8 = switch (field) {
            0 => "amplitude",
            1 => "frequency",
            2 => "base_height",
            3 => "seed",
            4 => "view_radius",
            5 => "chunk_size",
            6 => "edit_x",
            7 => "edit_z",
            8 => "edit_delta",
            else => return,
        };
        const value: ecs.Value = switch (field) {
            0, 1, 2, 5, 8 => blk: {
                const parsed = std.fmt.parseFloat(f64, text) catch {
                    self.setStatusFmt("Invalid number for terrain.{s}: {s}", .{ field_name, text });
                    return;
                };
                if (!std.math.isFinite(parsed)) {
                    self.setStatusFmt("Invalid number for terrain.{s}: {s}", .{ field_name, text });
                    return;
                }
                const clamped: f32 = switch (field) {
                    0 => @floatCast(std.math.clamp(parsed, 0.0, 128.0)),
                    1 => @floatCast(std.math.clamp(parsed, 0.0001, 2.0)),
                    2 => @floatCast(std.math.clamp(parsed, -256.0, 256.0)),
                    5 => @floatCast(std.math.clamp(parsed, 4.0, 256.0)),
                    8 => @floatCast(std.math.clamp(parsed, -64.0, 64.0)),
                    else => 0,
                };
                break :blk .{ .f32 = clamped };
            },
            3 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for terrain.seed: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = parsed };
            },
            4 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for terrain.view_radius: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = std.math.clamp(parsed, 0, 16) };
            },
            6, 7 => blk: {
                const parsed = std.fmt.parseInt(i64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for terrain.{s}: {s}", .{ field_name, text });
                    return;
                };
                break :blk .{ .i64 = std.math.clamp(parsed, -100000, 100000) };
            },
            else => return,
        };
        _ = self.state.setNodeField(node_id, "render.Terrain3D", field_name, value) catch |err| {
            self.setStatusFmt("terrain field failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Updated terrain.{s}", .{field_name});
    }

    fn addSdfNode(self: *Runtime) void {
        var id = Id.fromWords(0xED170005, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(0xED170005, self.next_node_id);
        }
        self.next_node_id += 1;
        const defaults = comp.Sdf3D{};
        var fields = [_]model.FieldValue{
            .{ .name = "base_shape", .value = .{ .u64 = defaults.base_shape } },
            .{ .name = "base_size", .value = .{ .f32 = defaults.base_size } },
            .{ .name = "base_secondary", .value = .{ .f32 = defaults.base_secondary } },
            .{ .name = "base_x", .value = .{ .f32 = defaults.base_x } },
            .{ .name = "base_y", .value = .{ .f32 = defaults.base_y } },
            .{ .name = "base_z", .value = .{ .f32 = defaults.base_z } },
            .{ .name = "operand_shape", .value = .{ .u64 = defaults.operand_shape } },
            .{ .name = "operand_op", .value = .{ .u64 = defaults.operand_op } },
            .{ .name = "operand_size", .value = .{ .f32 = defaults.operand_size } },
            .{ .name = "operand_secondary", .value = .{ .f32 = defaults.operand_secondary } },
            .{ .name = "operand_x", .value = .{ .f32 = defaults.operand_x } },
            .{ .name = "operand_y", .value = .{ .f32 = defaults.operand_y } },
            .{ .name = "operand_z", .value = .{ .f32 = defaults.operand_z } },
            .{ .name = "cell_size", .value = .{ .f32 = defaults.cell_size } },
            .{ .name = "chunk_cells", .value = .{ .u64 = defaults.chunk_cells } },
            .{ .name = "view_radius", .value = .{ .u64 = defaults.view_radius } },
            .{ .name = "lod_full", .value = .{ .u64 = defaults.lod_full } },
            .{ .name = "lod_coarse", .value = .{ .u64 = defaults.lod_coarse } },
            .{ .name = "sharp_edges", .value = .{ .u64 = defaults.sharp_edges } },
            .{ .name = "upload_budget", .value = .{ .u64 = defaults.upload_budget } },
            .{ .name = "edit_active", .value = .{ .u64 = defaults.edit_active } },
            .{ .name = "edit_op", .value = .{ .u64 = defaults.edit_op } },
            .{ .name = "edit_shape", .value = .{ .u64 = defaults.edit_shape } },
            .{ .name = "edit_size", .value = .{ .f32 = defaults.edit_size } },
            .{ .name = "edit_secondary", .value = .{ .f32 = defaults.edit_secondary } },
            .{ .name = "edit_x", .value = .{ .f32 = defaults.edit_x } },
            .{ .name = "edit_y", .value = .{ .f32 = defaults.edit_y } },
            .{ .name = "edit_z", .value = .{ .f32 = defaults.edit_z } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.Sdf3D", .fields = &fields },
        };
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        const name = std.fmt.allocPrint(self.allocator, "SDF {d}", .{self.next_node_id}) catch return;
        defer self.allocator.free(name);
        const node = scene_document.SceneNode{
            .id = id,
            .parent = parent_id,
            .name = name,
            .kind = .sdf,
            .components = &components,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("add sdf failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Added sdf {s}", .{name});
    }

    fn setSelectedSdfField(self: *Runtime, field: i32, raw_text: []const u8) void {
        const node_id = self.state.selection orelse {
            self.setStatus("Select an SDF node first");
            return;
        };
        const text = std.mem.trim(u8, raw_text, " \t\r\n");
        if (text.len == 0) {
            self.setStatus("SDF field cannot be empty");
            return;
        }
        const field_name: []const u8 = switch (field) {
            0 => "base_shape",
            1 => "base_size",
            2 => "base_x",
            3 => "base_y",
            4 => "base_z",
            5 => "operand_shape",
            6 => "operand_op",
            7 => "operand_size",
            8 => "operand_x",
            9 => "operand_y",
            10 => "operand_z",
            11 => "cell_size",
            12 => "view_radius",
            13 => "chunk_cells",
            14 => "sharp_edges",
            15 => "base_secondary",
            16 => "operand_secondary",
            17 => "edit_active",
            18 => "edit_op",
            19 => "edit_shape",
            20 => "edit_size",
            21 => "edit_secondary",
            22 => "edit_x",
            23 => "edit_y",
            24 => "edit_z",
            else => return,
        };
        const value: ecs.Value = switch (field) {
            1, 2, 3, 4, 7, 8, 9, 10, 11, 15, 16, 20, 21, 22, 23, 24 => blk: {
                const parsed = std.fmt.parseFloat(f64, text) catch {
                    self.setStatusFmt("Invalid number for sdf.{s}: {s}", .{ field_name, text });
                    return;
                };
                if (!std.math.isFinite(parsed)) {
                    self.setStatusFmt("Invalid number for sdf.{s}: {s}", .{ field_name, text });
                    return;
                }
                const clamped: f32 = switch (field) {
                    1, 7 => @floatCast(std.math.clamp(parsed, 0.1, 64.0)),
                    2, 3, 4, 8, 9, 10 => @floatCast(std.math.clamp(parsed, -512.0, 512.0)),
                    15, 16, 20, 21 => @floatCast(std.math.clamp(parsed, 0.05, 64.0)),
                    22, 23, 24 => @floatCast(std.math.clamp(parsed, -512.0, 512.0)),
                    11 => @floatCast(std.math.clamp(parsed, 0.05, 4.0)),
                    else => 0,
                };
                break :blk .{ .f32 = clamped };
            },
            0 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.base_shape: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = std.math.clamp(parsed, 0, 4) };
            },
            5 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.operand_shape: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = std.math.clamp(parsed, 0, 4) };
            },
            6 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.operand_op: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = std.math.clamp(parsed, 0, 2) };
            },
            12 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.view_radius: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = std.math.clamp(parsed, 0, 8) };
            },
            13 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.chunk_cells: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = std.math.clamp(parsed, 4, 32) };
            },
            14 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.sharp_edges: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = if (parsed == 0) 0 else 1 };
            },
            17 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.edit_active: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = if (parsed == 0) 0 else 1 };
            },
            18 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.edit_op: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = std.math.clamp(parsed, 0, 2) };
            },
            19 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for sdf.edit_shape: {s}", .{text});
                    return;
                };
                break :blk .{ .u64 = std.math.clamp(parsed, 0, 4) };
            },
            else => return,
        };
        _ = self.state.setNodeField(node_id, "render.Sdf3D", field_name, value) catch |err| {
            self.setStatusFmt("sdf field failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Updated sdf.{s}", .{field_name});
    }

    fn addVoxelNode(self: *Runtime) void {
        var id = Id.fromWords(0xED170007, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(0xED170007, self.next_node_id);
        }
        self.next_node_id += 1;
        const defaults = comp.Voxel3D{};
        var fields = [_]model.FieldValue{
            .{ .name = "shape", .value = .{ .u64 = defaults.shape } },
            .{ .name = "size", .value = .{ .f32 = defaults.size } },
            .{ .name = "center_x", .value = .{ .f32 = defaults.center_x } },
            .{ .name = "center_y", .value = .{ .f32 = defaults.center_y } },
            .{ .name = "center_z", .value = .{ .f32 = defaults.center_z } },
            .{ .name = "voxel_size", .value = .{ .f32 = defaults.voxel_size } },
            .{ .name = "chunk_voxels", .value = .{ .u64 = defaults.chunk_voxels } },
            .{ .name = "view_radius", .value = .{ .u64 = defaults.view_radius } },
            .{ .name = "lod_full", .value = .{ .u64 = defaults.lod_full } },
            .{ .name = "lod_coarse", .value = .{ .u64 = defaults.lod_coarse } },
            .{ .name = "greedy", .value = .{ .u64 = defaults.greedy } },
            .{ .name = "upload_budget", .value = .{ .u64 = defaults.upload_budget } },
            .{ .name = "edit_active", .value = .{ .u64 = defaults.edit_active } },
            .{ .name = "edit_x", .value = .{ .i64 = defaults.edit_x } },
            .{ .name = "edit_y", .value = .{ .i64 = defaults.edit_y } },
            .{ .name = "edit_z", .value = .{ .i64 = defaults.edit_z } },
            .{ .name = "edit_solid", .value = .{ .u64 = defaults.edit_solid } },
            .{ .name = "edit_material", .value = .{ .u64 = defaults.edit_material } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.Voxel3D", .fields = &fields },
        };
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        const name = std.fmt.allocPrint(self.allocator, "Voxel {d}", .{self.next_node_id}) catch return;
        defer self.allocator.free(name);
        const node = scene_document.SceneNode{
            .id = id,
            .parent = parent_id,
            .name = name,
            .kind = .voxel,
            .components = &components,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("add voxel failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Added voxel {s}", .{name});
    }

    fn setSelectedVoxelField(self: *Runtime, field: i32, raw_text: []const u8) void {
        const node_id = self.state.selection orelse {
            self.setStatus("Select a voxel node first");
            return;
        };
        const text = std.mem.trim(u8, raw_text, " \t\r\n");
        if (text.len == 0) {
            self.setStatus("Voxel field cannot be empty");
            return;
        }
        const field_name: []const u8 = switch (field) {
            0 => "shape",
            1 => "size",
            2 => "center_x",
            3 => "center_y",
            4 => "center_z",
            5 => "voxel_size",
            6 => "chunk_voxels",
            7 => "view_radius",
            8 => "greedy",
            9 => "edit_active",
            10 => "edit_x",
            11 => "edit_y",
            12 => "edit_z",
            13 => "edit_solid",
            14 => "edit_material",
            else => return,
        };
        const value: ecs.Value = switch (field) {
            1, 2, 3, 4, 5 => blk: {
                const parsed = std.fmt.parseFloat(f64, text) catch {
                    self.setStatusFmt("Invalid number for voxel.{s}: {s}", .{ field_name, text });
                    return;
                };
                if (!std.math.isFinite(parsed)) {
                    self.setStatusFmt("Invalid number for voxel.{s}: {s}", .{ field_name, text });
                    return;
                }
                const clamped: f32 = switch (field) {
                    1 => @floatCast(std.math.clamp(parsed, 0.1, 64.0)),
                    2, 3, 4 => @floatCast(std.math.clamp(parsed, -512.0, 512.0)),
                    5 => @floatCast(std.math.clamp(parsed, 0.05, 4.0)),
                    else => 0,
                };
                break :blk .{ .f32 = clamped };
            },
            0, 6, 7, 8, 9, 13, 14 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for voxel.{s}: {s}", .{ field_name, text });
                    return;
                };
                const clamped: u64 = switch (field) {
                    0 => std.math.clamp(parsed, 0, 1),
                    6 => std.math.clamp(parsed, 4, 32),
                    7 => std.math.clamp(parsed, 0, 8),
                    8 => if (parsed == 0) 0 else 1,
                    9 => if (parsed == 0) 0 else 1,
                    13 => if (parsed == 0) 0 else 1,
                    14 => std.math.clamp(parsed, 0, 65535),
                    else => parsed,
                };
                break :blk .{ .u64 = clamped };
            },
            10, 11, 12 => blk: {
                const parsed = std.fmt.parseInt(i64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for voxel.{s}: {s}", .{ field_name, text });
                    return;
                };
                break :blk .{ .i64 = std.math.clamp(parsed, -4096, 4096) };
            },
            else => return,
        };
        _ = self.state.setNodeField(node_id, "render.Voxel3D", field_name, value) catch |err| {
            self.setStatusFmt("voxel field failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Updated voxel.{s}", .{field_name});
    }

    fn historyTilemapContext(self: *Runtime) editor.history.TilemapContext {
        return .{
            .userdata = self,
            .resolve = historyResolveTilemap,
            .markDirty = historyMarkTilemapDirty,
            .dataRestore = historyRestoreDataAsset,
            .levelRestore = historyRestoreLevelAsset,
        };
    }

    fn historyRestoreDataAsset(userdata: ?*anyopaque, kind: u8, name: []const u8, bytes: []const u8) void {
        const runtime: *Runtime = @ptrCast(@alignCast(userdata.?));
        _ = runtime.project.data.replaceAssetBytes(kind, name, bytes, true) catch return;
        if (kind == 2) {
            if (runtime.project.findScenario(name)) |scenario| {
                scenario.replaceBytes(bytes, true) catch {};
            }
        }
        runtime.asset_catalog_dirty = true;
        runtime.preview_dirty = false;
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
        _ = runtime.validateProjectInternal(false);
    }

    fn historyResolveTilemap(userdata: ?*anyopaque, asset: []const u8) ?*tile_assets.Tilemap {
        const runtime: *Runtime = @ptrCast(@alignCast(userdata.?));
        const tilemap = runtime.findTilemapMut(asset) orelse return null;
        return &tilemap.asset;
    }

    fn historyMarkTilemapDirty(userdata: ?*anyopaque, asset: []const u8) void {
        const runtime: *Runtime = @ptrCast(@alignCast(userdata.?));
        runtime.project.markTileAssetDirty(asset);
        runtime.syncAuthoredTilemaps();
        runtime.preview_dirty = true;
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
    }

    fn findTileset(self: *const Runtime, name: []const u8) ?*const EditorTileset {
        for (self.tilesets.items) |*tileset| {
            if (std.mem.eql(u8, tileset.name, name)) return tileset;
        }
        return null;
    }

    fn findTilemap(self: *const Runtime, name: []const u8) ?*const EditorTilemap {
        for (self.tilemaps.items) |*tilemap| {
            if (std.mem.eql(u8, tilemap.name, name)) return tilemap;
        }
        return null;
    }

    fn findTilemapMut(self: *Runtime, name: []const u8) ?*EditorTilemap {
        for (self.tilemaps.items) |*tilemap| {
            if (std.mem.eql(u8, tilemap.name, name)) return tilemap;
        }
        return null;
    }

    fn findEditorTexture(self: *const Runtime, name: []const u8) ?*const EditorTexture {
        for (self.textures.items) |*texture| {
            if (std.mem.eql(u8, texture.name, name) or std.mem.eql(u8, texture.path, name)) return texture;
        }
        const stem = std.fs.path.stem(name);
        for (self.textures.items) |*texture| {
            if (std.mem.eql(u8, texture.name, stem)) return texture;
        }
        return null;
    }

    /// Rebuild render-side layer/mapping snapshots for every authored tilemap asset. Source
    /// tile/sample slices are borrowed from the tilemap assets, so painting only needs a
    /// render flush, not a reallocation.
    fn syncAuthoredTilemaps(self: *Runtime) void {
        const allocator = self.allocator;
        for (self.tilemaps.items) |*tilemap| {
            if (tilemap.render_handle == 0) continue;
            const tileset: ?*const EditorTileset = self.findTileset(tilemap.asset.tileset);
            var layers = std.ArrayList(scene_renderer.AuthoredLayer).empty;
            defer layers.deinit(allocator);
            layers.ensureTotalCapacity(allocator, tilemap.asset.layers.items.len) catch continue;
            for (tilemap.asset.layers.items, 0..) |layer, layer_index| {
                var authored_layer = scene_renderer.AuthoredLayer{
                    .kind = layer.kind,
                    .visible = layer.visible and (!self.solo_layer or !std.mem.eql(u8, tilemap.name, self.active_tilemap_name orelse "") or layer_index == self.active_layer_index),
                };
                switch (layer.kind) {
                    .plain => authored_layer.plain_tiles = layer.plain_tiles,
                    .auto_tile => {
                        authored_layer.samples = layer.samples;
                        if (tileset) |ts| {
                            if (ts.asset.findAutoTileSetConst(layer.auto_set)) |set| {
                                authored_layer.auto_tiles = set.tiles;
                            }
                        } else if (tilemap.asset.layers.items.len > 0) {
                            // Unresolved tileset: keep zero mapping so nothing draws instead of
                            // falling back to raw atlas indices.
                        }
                    },
                }
                layers.appendAssumeCapacity(authored_layer);
            }
            self.assets.setAuthoredTilemap(tilemap.render_handle, layers.items) catch |err| {
                self.setStatusFmt("tilemap render sync failed: {s}", .{@errorName(err)});
            };
        }
    }

    fn authoredTilemapLayerMask(node: *const scene_document.SceneNode) u32 {
        for (node.components) |component| {
            if (!std.mem.eql(u8, component.name, "render.TilemapRenderer")) continue;
            if (fieldNumber(component.fields, "layer_mask")) |value| {
                if (value >= 0 and value <= @as(f64, @floatFromInt(std.math.maxInt(u32)))) {
                    return @intFromFloat(value);
                }
            }
        }
        return 1;
    }

    fn loadLevelFiles(self: *Runtime, level_files: []const LevelFile) !void {
        for (self.project.levels.items) |entry| {
            // Prefer the supplied file bytes when a host provided them; the session may
            // already hold the same bytes from manifest loading.
            var bytes = entry.bytes;
            for (level_files) |file| {
                if (std.mem.eql(u8, file.name, entry.name)) {
                    bytes = file.bytes;
                    break;
                }
            }
            var asset = level_geometry.decode(self.allocator, bytes) catch |err| {
                if (comptime builtin.target.os.tag != .freestanding) {
                    std.debug.print("loomis-editor: level asset {s} failed: {s}\n", .{ entry.path, @errorName(err) });
                }
                continue;
            };
            var build = level_geometry.buildMesh(self.allocator, &asset) catch |err| {
                asset.deinit();
                if (comptime builtin.target.os.tag != .freestanding) {
                    std.debug.print("loomis-editor: level mesh {s} failed: {s}\n", .{ entry.path, @errorName(err) });
                }
                continue;
            };
            defer build.deinit();
            errdefer asset.deinit();

            const handle: u32 = if (self.gpu)
                try self.assets.addMesh(&self.renderer, build.meshData())
            else blk: {
                var radius: f32 = 0;
                for (build.vertices) |vertex| {
                    const p = vertex.position;
                    radius = @max(radius, @sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]));
                }
                try self.assets.meshes.append(self.allocator, .{
                    .gpu = std.mem.zeroes(rhi.GpuMesh),
                    .bounds_radius = radius,
                    .bounds_min = build.bounds_min,
                    .bounds_max = build.bounds_max,
                });
                break :blk @as(u32, @intCast(self.assets.meshes.items.len));
            };
            const colliders: []level_geometry.ColliderBox = if (build.colliders.len != 0)
                try self.allocator.dupe(level_geometry.ColliderBox, build.colliders)
            else
                &.{};
            errdefer if (colliders.len != 0) self.allocator.free(colliders);
            const name_copy = try self.allocator.dupe(u8, entry.name);
            errdefer self.allocator.free(name_copy);
            try self.levels.append(self.allocator, .{
                .name = name_copy,
                .asset = asset,
                .render_handle = handle,
                .colliders = colliders,
            });
        }
        if (self.level_asset_name == null and self.levels.items.len > 0) {
            self.replaceOptionalName(&self.level_asset_name, self.levels.items[0].name);
        }
    }

    fn findEditorLevel(self: *Runtime, name: []const u8) ?*EditorLevel {
        for (self.levels.items) |*level| {
            if (std.mem.eql(u8, level.name, name)) return level;
        }
        return null;
    }

    fn updateLevelRender(self: *Runtime, editor_level: *EditorLevel) bool {
        var build = level_geometry.buildMesh(self.allocator, &editor_level.asset) catch |err| {
            self.setStatusFmt("level mesh rebuild failed: {s}", .{@errorName(err)});
            return false;
        };
        defer build.deinit();
        if (self.gpu) {
            self.assets.replaceMesh(&self.renderer, editor_level.render_handle, build.meshData()) catch |err| {
                self.setStatusFmt("level mesh upload failed: {s}", .{@errorName(err)});
                return false;
            };
        } else if (editor_level.render_handle != 0 and editor_level.render_handle <= self.assets.meshes.items.len) {
            const mesh = &self.assets.meshes.items[editor_level.render_handle - 1];
            var radius: f32 = 0;
            for (build.vertices) |vertex| {
                const p = vertex.position;
                radius = @max(radius, @sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]));
            }
            mesh.bounds_radius = radius;
            mesh.bounds_min = build.bounds_min;
            mesh.bounds_max = build.bounds_max;
        }
        const next_colliders: []level_geometry.ColliderBox = if (build.colliders.len != 0)
            self.allocator.dupe(level_geometry.ColliderBox, build.colliders) catch return false
        else
            &.{};
        if (editor_level.colliders.len != 0) self.allocator.free(editor_level.colliders);
        editor_level.colliders = next_colliders;
        return true;
    }

    fn applyEditorLevelsToSessions(self: *Runtime) void {
        self.applyAuthoredLevelsToSession(&self.preview);
        if (self.play.world() != null) self.applyAuthoredLevelsToSession(&self.play);
        self.asset_catalog_dirty = true;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn levelProjectPath(self: *Runtime, name: []const u8) []const u8 {
        if (self.project.findLevelAssetConst(name)) |entry| return entry.path;
        return "";
    }

    /// Rebuild one level's mesh/collider cache after an editor structural edit and keep its
    /// project session bytes in sync. Returns false when the asset is unknown or invalid.
    pub fn rebuildLevel(self: *Runtime, name: []const u8) bool {
        const editor_level = self.findEditorLevel(name) orelse return false;
        const bytes = level_geometry.encode(self.allocator, &editor_level.asset) catch |err| {
            self.setStatusFmt("level encode failed: {s}", .{@errorName(err)});
            return false;
        };
        defer self.allocator.free(bytes);
        if (!self.updateLevelRender(editor_level)) return false;
        if (self.levelProjectPath(name).len != 0) {
            self.project.replaceLevelAssetBytes(name, self.levelProjectPath(name), bytes) catch {};
        } else {
            const path = std.fmt.allocPrint(self.allocator, "levels/{s}.llevel", .{name}) catch "levels/level.llevel";
            defer if (!std.mem.eql(u8, path, "levels/level.llevel")) self.allocator.free(path);
            self.project.addLevelAsset(name, path, bytes) catch {};
        }
        self.applyEditorLevelsToSessions();
        return true;
    }

    /// Replace a runtime level asset from encoded `.llevel` bytes (used by undo/redo and
    /// external reload). Keeps render mesh, colliders, project session bytes, and live worlds
    /// in sync. Returns false without touching existing state when bytes are invalid.
    fn replaceEditorLevelBytes(self: *Runtime, name: []const u8, bytes: []const u8) bool {
        const editor_level = self.findEditorLevel(name) orelse return false;
        var new_asset = level_geometry.decode(self.allocator, bytes) catch |err| {
            self.setStatusFmt("level decode failed: {s}", .{@errorName(err)});
            return false;
        };
        var build = level_geometry.buildMesh(self.allocator, &new_asset) catch |err| {
            new_asset.deinit();
            self.setStatusFmt("level mesh rebuild failed: {s}", .{@errorName(err)});
            return false;
        };
        defer build.deinit();
        if (self.gpu) {
            self.assets.replaceMesh(&self.renderer, editor_level.render_handle, build.meshData()) catch |err| {
                new_asset.deinit();
                self.setStatusFmt("level mesh upload failed: {s}", .{@errorName(err)});
                return false;
            };
        } else if (editor_level.render_handle != 0 and editor_level.render_handle <= self.assets.meshes.items.len) {
            const mesh = &self.assets.meshes.items[editor_level.render_handle - 1];
            var radius: f32 = 0;
            for (build.vertices) |vertex| {
                const p = vertex.position;
                radius = @max(radius, @sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]));
            }
            mesh.bounds_radius = radius;
            mesh.bounds_min = build.bounds_min;
            mesh.bounds_max = build.bounds_max;
        }
        const next_colliders: []level_geometry.ColliderBox = if (build.colliders.len != 0)
            self.allocator.dupe(level_geometry.ColliderBox, build.colliders) catch {
                new_asset.deinit();
                return false;
            }
        else
            &.{};
        editor_level.asset.deinit();
        editor_level.asset = new_asset;
        if (editor_level.colliders.len != 0) self.allocator.free(editor_level.colliders);
        editor_level.colliders = next_colliders;
        if (self.levelProjectPath(name).len != 0) {
            self.project.replaceLevelAssetBytes(name, self.levelProjectPath(name), bytes) catch {};
        }
        self.clampLevelSelection();
        self.applyEditorLevelsToSessions();
        return true;
    }

    fn commitLevelEdit(self: *Runtime, name: []const u8, label: []const u8, before: []u8) void {
        defer self.allocator.free(before);
        const editor_level = self.findEditorLevel(name) orelse return;
        const after = level_geometry.encode(self.allocator, &editor_level.asset) catch |err| {
            self.setStatusFmt("level encode failed: {s}", .{@errorName(err)});
            _ = self.replaceEditorLevelBytes(name, before);
            return;
        };
        defer self.allocator.free(after);
        if (std.mem.eql(u8, before, after)) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return;
        }
        if (!self.updateLevelRender(editor_level)) return;
        if (self.levelProjectPath(name).len != 0) {
            self.project.replaceLevelAssetBytes(name, self.levelProjectPath(name), after) catch {};
        }
        _ = self.state.recordLevelAssetEdit(name, label, before, after) catch {};
        self.applyEditorLevelsToSessions();
    }

    fn historyRestoreLevelAsset(userdata: ?*anyopaque, name: []const u8, bytes: []const u8) void {
        const runtime: *Runtime = @ptrCast(@alignCast(userdata.?));
        _ = runtime.replaceEditorLevelBytes(name, bytes);
    }

    fn clampLevelSelection(self: *Runtime) void {
        const info = self.activeLevelInfo() orelse {
            self.level_sel_kind = .none;
            self.level_sel_index = 0;
            return;
        };
        const level = info.level;
        switch (self.level_sel_kind) {
            .none => {},
            .wall => if (self.level_sel_index >= level.asset.walls.items.len) {
                self.level_sel_kind = .none;
                self.level_sel_index = 0;
            },
            .box => if (self.level_sel_index >= level.asset.boxes.items.len) {
                self.level_sel_kind = .none;
                self.level_sel_index = 0;
            },
            .prism => if (self.level_sel_index >= level.asset.prisms.items.len) {
                self.level_sel_kind = .none;
                self.level_sel_index = 0;
            },
        }
        if (self.level_sel_kind == .wall) {
            const wall = &level.asset.walls.items[self.level_sel_index];
            if (self.level_active_line >= wall.lines.len) self.level_active_line = 0;
        }
    }

    const LevelInfo = struct { name: []const u8, level: *EditorLevel };

    fn activeLevelInfo(self: *Runtime) ?LevelInfo {
        if (self.state.selectedNode()) |node| {
            if (node.kind == .level) {
                if (node.level_asset) |asset_name| {
                    if (self.findEditorLevel(asset_name)) |level| return .{ .name = level.name, .level = level };
                }
            }
        }
        if (self.level_asset_name) |asset_name| {
            if (self.findEditorLevel(asset_name)) |level| return .{ .name = level.name, .level = level };
        }
        if (self.levels.items.len > 0) {
            const level = &self.levels.items[0];
            return .{ .name = level.name, .level = level };
        }
        return null;
    }

    fn parseFiniteF32Text(text: []const u8) ?f32 {
        const trimmed = std.mem.trim(u8, text, " \t\r\n");
        if (trimmed.len == 0) return null;
        const value = std.fmt.parseFloat(f32, trimmed) catch return null;
        return if (std.math.isFinite(value)) value else null;
    }

    fn parseRgbText(text: []const u8) ?level_geometry.Color {
        var tokens = std.mem.tokenizeAny(u8, text, ", \t\r\n");
        const r_text = tokens.next() orelse return null;
        const g_text = tokens.next() orelse return null;
        const b_text = tokens.next() orelse return null;
        const r = std.fmt.parseInt(i64, r_text, 10) catch return null;
        const g = std.fmt.parseInt(i64, g_text, 10) catch return null;
        const b = std.fmt.parseInt(i64, b_text, 10) catch return null;
        return .{
            .r = @intCast(std.math.clamp(r, 0, 255)),
            .g = @intCast(std.math.clamp(g, 0, 255)),
            .b = @intCast(std.math.clamp(b, 0, 255)),
            .a = 255,
        };
    }

    fn parseWallSideText(text: []const u8) ?level_geometry.WallSide {
        const trimmed = std.mem.trim(u8, text, " \t\r\n");
        if (std.ascii.eqlIgnoreCase(trimmed, "centre") or std.ascii.eqlIgnoreCase(trimmed, "center") or std.mem.eql(u8, trimmed, "0")) return .centre;
        if (std.ascii.eqlIgnoreCase(trimmed, "left") or std.mem.eql(u8, trimmed, "1")) return .left;
        if (std.ascii.eqlIgnoreCase(trimmed, "right") or std.mem.eql(u8, trimmed, "2")) return .right;
        return null;
    }

    fn replaceLevelString(allocator: Allocator, slot: *[]u8, text: []const u8) !void {
        const next = try allocator.dupe(u8, text);
        if (slot.*.len != 0) allocator.free(slot.*);
        slot.* = next;
    }

    fn selectedNodeIsLevel(self: *const Runtime) bool {
        const node = self.state.selectedNode() orelse return false;
        return node.kind == .level;
    }

    fn ensureLevelNodeSelected(self: *Runtime) bool {
        const info = self.activeLevelInfo() orelse return false;
        self.replaceOptionalName(&self.level_asset_name, info.name);
        for (self.state.document.nodes.items) |node| {
            if (node.kind != .level) continue;
            const asset_name = node.level_asset orelse continue;
            if (!std.mem.eql(u8, asset_name, info.name)) continue;
            if (self.state.selection == null or !self.state.selection.?.eql(node.id)) {
                _ = self.state.selectNode(node.id);
            }
            return true;
        }
        const node_id = self.allocateNodeId(0xED170010);
        const serial = self.next_node_id;
        const node_name = std.fmt.allocPrint(self.allocator, "Level {s} {d}", .{ info.name, serial }) catch return false;
        defer self.allocator.free(node_name);
        const node = scene_document.SceneNode{
            .id = node_id,
            .parent = self.defaultParentId(),
            .name = node_name,
            .kind = .level,
            .level_asset = info.name,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch return false;
        _ = self.state.selectNode(node_id);
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return true;
    }

    fn beginWallTool(self: *Runtime) void {
        if (!self.ensureLevelNodeSelected()) {
            self.setStatus("Add a level asset before drawing walls");
            return;
        }
        self.state.setTool(.walls);
        self.wall_draft_points.clearRetainingCapacity();
        self.wall_draft_base_y = if (self.activeLevelInfo()) |info| blk: {
            if (self.level_sel_kind == .wall and self.level_sel_index < info.level.asset.walls.items.len) {
                break :blk info.level.asset.walls.items[self.level_sel_index].base_y;
            }
            break :blk 0;
        } else 0;
        self.setStatus("Walls tool: click the ground plane to add points, Enter/Finish to commit, Esc to cancel");
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn cancelWallDraft(self: *Runtime) void {
        self.wall_draft_points.clearRetainingCapacity();
        self.setStatus("Wall draft cancelled");
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn finishWallDraft(self: *Runtime) void {
        const info = self.activeLevelInfo() orelse return;
        if (self.wall_draft_points.items.len < 2) {
            self.setStatus("A wall needs at least two points");
            return;
        }
        const before = level_geometry.encode(self.allocator, &info.level.asset) catch |err| {
            self.setStatusFmt("level encode failed: {s}", .{@errorName(err)});
            return;
        };
        const points = self.allocator.dupe(level_geometry.Point2, self.wall_draft_points.items) catch {
            self.allocator.free(before);
            return;
        };
        var line_slice = [_]level_geometry.WallLine{.{ .points = points }};
        var name_buffer: [48]u8 = undefined;
        const wall_name = std.fmt.bufPrint(&name_buffer, "Wall {d}", .{info.level.asset.walls.items.len + 1}) catch "Wall";
        const wall_index = info.level.asset.addWall(.{
            .name = @constCast(wall_name),
            .base_y = self.wall_draft_base_y,
            .height = 3.0,
            .thickness = 0.2,
            .lines = &line_slice,
            .color = level_geometry.Color.fromRgb(206, 210, 197),
            .material = @constCast("plaster"),
        }) catch |err| {
            self.allocator.free(points);
            self.allocator.free(before);
            self.setStatusFmt("add wall failed: {s}", .{@errorName(err)});
            return;
        };
        self.allocator.free(points);
        self.level_sel_kind = .wall;
        self.level_sel_index = wall_index;
        self.level_active_line = 0;
        self.wall_draft_points.clearRetainingCapacity();
        self.commitLevelEdit(info.name, "Draw wall", before);
        self.setStatusFmt("Added {s} ({d} point(s))", .{ info.level.asset.walls.items[wall_index].name, info.level.asset.walls.items[wall_index].lines[0].points.len });
    }

    fn addLevelBox(self: *Runtime) void {
        const info = self.activeLevelInfo() orelse {
            self.setStatus("No structural level asset loaded");
            return;
        };
        const before = level_geometry.encode(self.allocator, &info.level.asset) catch return;
        var name_buffer: [48]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buffer, "Box {d}", .{info.level.asset.boxes.items.len + 1}) catch "Box";
        const target = self.camera_target;
        const index = info.level.asset.addBox(.{
            .name = @constCast(name),
            .position = .{
                if (self.snap_enabled) self.snapValue(target[0], self.snap_move) else target[0],
                if (self.snap_enabled) @max(self.snapValue(target[1], self.snap_move), 0.25) else @max(target[1], 0.25),
                if (self.snap_enabled) self.snapValue(target[2], self.snap_move) else target[2],
            },
            .half_extents = .{ 0.5, 0.5, 0.5 },
            .yaw = 0,
            .color = level_geometry.Color.fromRgb(206, 210, 197),
            .material = @constCast("plaster"),
        }) catch {
            self.allocator.free(before);
            return;
        };
        self.level_sel_kind = .box;
        self.level_sel_index = index;
        self.replaceOptionalName(&self.level_asset_name, info.name);
        self.commitLevelEdit(info.name, "Add level box", before);
        self.setStatus("Added structural box");
    }

    fn addLevelPrism(self: *Runtime) void {
        const info = self.activeLevelInfo() orelse {
            self.setStatus("No structural level asset loaded");
            return;
        };
        const before = level_geometry.encode(self.allocator, &info.level.asset) catch return;
        var name_buffer: [48]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buffer, "Prism {d}", .{info.level.asset.prisms.items.len + 1}) catch "Prism";
        const target = self.camera_target;
        const cx = if (self.snap_enabled) self.snapValue(target[0], self.snap_move) else target[0];
        const cz = if (self.snap_enabled) self.snapValue(target[2], self.snap_move) else target[2];
        const points = [_]level_geometry.Point2{
            .{ .x = -2, .z = -2 },
            .{ .x = 2, .z = -2 },
            .{ .x = 2, .z = 2 },
            .{ .x = -2, .z = 2 },
        };
        const index = info.level.asset.addPrism(.{
            .name = @constCast(name),
            .center = .{ cx, 3.0, cz },
            .height = 0.3,
            .yaw = 0,
            .points = @constCast(&points),
            .color = level_geometry.Color.fromRgb(216, 215, 205),
            .material = @constCast("plaster"),
        }) catch {
            self.allocator.free(before);
            return;
        };
        self.level_sel_kind = .prism;
        self.level_sel_index = index;
        self.replaceOptionalName(&self.level_asset_name, info.name);
        self.commitLevelEdit(info.name, "Add level prism", before);
        self.setStatus("Added structural prism");
    }

    fn deleteSelectedLevelElement(self: *Runtime) void {
        const info = self.activeLevelInfo() orelse return;
        if (self.level_sel_kind == .none) {
            self.setStatus("Select a level element to delete");
            return;
        }
        const before = level_geometry.encode(self.allocator, &info.level.asset) catch return;
        const removed = switch (self.level_sel_kind) {
            .wall => info.level.asset.removeWall(self.level_sel_index),
            .box => info.level.asset.removeBox(self.level_sel_index),
            .prism => info.level.asset.removePrism(self.level_sel_index),
            .none => false,
        };
        if (!removed) {
            self.allocator.free(before);
            return;
        }
        self.level_sel_kind = .none;
        self.level_sel_index = 0;
        self.commitLevelEdit(info.name, "Delete level element", before);
        self.setStatus("Deleted level element");
    }

    fn addWallOpening(self: *Runtime) void {
        const info = self.activeLevelInfo() orelse return;
        if (self.level_sel_kind != .wall or self.level_sel_index >= info.level.asset.walls.items.len) {
            self.setStatus("Select a wall to add an opening");
            return;
        }
        const before = level_geometry.encode(self.allocator, &info.level.asset) catch return;
        const wall = &info.level.asset.walls.items[self.level_sel_index];
        if (self.level_active_line >= wall.lines.len) self.level_active_line = 0;
        const line = &wall.lines[self.level_active_line];
        if (line.points.len < 2) {
            self.allocator.free(before);
            return;
        }
        // Pick the longest segment on the active line.
        var best_segment: usize = 0;
        var best_length: f32 = 0;
        for (0..line.points.len - 1) |segment_index| {
            const a = line.points[segment_index];
            const b = line.points[segment_index + 1];
            const length = @sqrt((b.x - a.x) * (b.x - a.x) + (b.z - a.z) * (b.z - a.z));
            if (length > best_length) {
                best_length = length;
                best_segment = segment_index;
            }
        }
        if (best_length <= 0.01) {
            self.allocator.free(before);
            return;
        }
        const width = @min(@max(best_length * 0.35, 0.6), 2.4);
        const start = @max(0, best_length * 0.5 - width * 0.5);
        const end = @min(best_length, start + width);
        const top = @min(wall.height, 2.1);
        const next = self.allocator.alloc(level_geometry.Opening, wall.openings.len + 1) catch {
            self.allocator.free(before);
            return;
        };
        @memcpy(next[0..wall.openings.len], wall.openings);
        next[wall.openings.len] = .{
            .line_index = @intCast(self.level_active_line),
            .segment_index = @intCast(best_segment),
            .start = start,
            .end = end,
            .bottom = 0,
            .top = top,
        };
        if (wall.openings.len != 0) self.allocator.free(wall.openings);
        wall.openings = next;
        self.commitLevelEdit(info.name, "Add wall opening", before);
        self.setStatus("Added wall opening");
    }

    fn removeWallOpening(self: *Runtime) void {
        const info = self.activeLevelInfo() orelse return;
        if (self.level_sel_kind != .wall or self.level_sel_index >= info.level.asset.walls.items.len) return;
        const before = level_geometry.encode(self.allocator, &info.level.asset) catch return;
        const wall = &info.level.asset.walls.items[self.level_sel_index];
        if (wall.openings.len == 0) {
            self.allocator.free(before);
            return;
        }
        if (wall.openings.len == 1) {
            self.allocator.free(wall.openings);
            wall.openings = &.{};
        } else {
            const next = self.allocator.alloc(level_geometry.Opening, wall.openings.len - 1) catch {
                self.allocator.free(before);
                return;
            };
            @memcpy(next, wall.openings[0 .. wall.openings.len - 1]);
            self.allocator.free(wall.openings);
            wall.openings = next;
        }
        self.commitLevelEdit(info.name, "Remove wall opening", before);
        self.setStatus("Removed wall opening");
    }

    fn selectLevelElementRow(self: *Runtime, row_index: i32) void {
        if (row_index < 0) return;
        const info = self.activeLevelInfo() orelse return;
        const row: usize = @intCast(row_index);
        const wall_count = info.level.asset.walls.items.len;
        const box_count = info.level.asset.boxes.items.len;
        if (row < wall_count) {
            self.level_sel_kind = .wall;
            self.level_sel_index = row;
            self.level_active_line = 0;
        } else if (row < wall_count + box_count) {
            self.level_sel_kind = .box;
            self.level_sel_index = row - wall_count;
        } else if (row < wall_count + box_count + info.level.asset.prisms.items.len) {
            self.level_sel_kind = .prism;
            self.level_sel_index = row - wall_count - box_count;
        } else {
            return;
        }
        self.replaceOptionalName(&self.level_asset_name, info.name);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Selected level element {s} #{d}", .{ @tagName(self.level_sel_kind), self.level_sel_index });
    }

    fn setSelectedLevelField(self: *Runtime, field_index: i32, text: []const u8) void {
        if (field_index < 0) return;
        const info = self.activeLevelInfo() orelse return;
        const before = level_geometry.encode(self.allocator, &info.level.asset) catch return;
        var mutated = false;
        switch (self.level_sel_kind) {
            .none => {
                self.allocator.free(before);
                return;
            },
            .wall => {
                if (self.level_sel_index >= info.level.asset.walls.items.len) {
                    self.allocator.free(before);
                    return;
                }
                const wall = &info.level.asset.walls.items[self.level_sel_index];
                switch (field_index) {
                    0 => if (parseFiniteF32Text(text)) |value| {
                        if (value > 0.001 and value <= 1000) {
                            wall.height = value;
                            mutated = true;
                        }
                    },
                    1 => if (parseFiniteF32Text(text)) |value| {
                        if (value > 0.001 and value <= 100) {
                            wall.thickness = value;
                            mutated = true;
                        }
                    },
                    2 => if (parseFiniteF32Text(text)) |value| {
                        wall.base_y = value;
                        mutated = true;
                    },
                    3 => {
                        replaceLevelString(self.allocator, &wall.material, std.mem.trim(u8, text, " \t\r\n")) catch {};
                        mutated = true;
                    },
                    4 => if (parseRgbText(text)) |color| {
                        wall.color = color;
                        mutated = true;
                    },
                    5 => if (parseFiniteF32Text(text)) |value| {
                        if (value >= 0) {
                            const line_index: usize = @intFromFloat(@floor(value));
                            if (line_index < wall.lines.len) {
                                self.level_active_line = line_index;
                                self.ui_model_dirty = true;
                                self.redraw_requested = true;
                            }
                        }
                        self.allocator.free(before);
                        return;
                    },
                    6 => if (parseWallSideText(text)) |side| {
                        if (wall.sides.len != wall.lines.len) {
                            const next = self.allocator.alloc(level_geometry.WallSide, wall.lines.len) catch {
                                self.allocator.free(before);
                                return;
                            };
                            for (next, 0..) |*slot, index| {
                                slot.* = if (index < wall.sides.len) wall.sides[index] else .centre;
                            }
                            if (wall.sides.len != 0) self.allocator.free(wall.sides);
                            wall.sides = next;
                        }
                        const line_index = @min(self.level_active_line, wall.sides.len - 1);
                        wall.sides[line_index] = side;
                        mutated = true;
                    },
                    else => {},
                }
            },
            .box => {
                if (self.level_sel_index >= info.level.asset.boxes.items.len) {
                    self.allocator.free(before);
                    return;
                }
                const box = &info.level.asset.boxes.items[self.level_sel_index];
                switch (field_index) {
                    0...2 => if (parseFiniteF32Text(text)) |value| {
                        box.position[@intCast(field_index)] = value;
                        mutated = true;
                    },
                    3...5 => if (parseFiniteF32Text(text)) |value| {
                        if (value > 0.001) {
                            box.half_extents[@intCast(field_index - 3)] = value;
                            mutated = true;
                        }
                    },
                    6 => if (parseFiniteF32Text(text)) |value| {
                        box.yaw = value * std.math.pi / 180.0;
                        mutated = true;
                    },
                    7 => {
                        replaceLevelString(self.allocator, &box.material, std.mem.trim(u8, text, " \t\r\n")) catch {};
                        mutated = true;
                    },
                    8 => if (parseRgbText(text)) |color| {
                        box.color = color;
                        mutated = true;
                    },
                    else => {},
                }
            },
            .prism => {
                if (self.level_sel_index >= info.level.asset.prisms.items.len) {
                    self.allocator.free(before);
                    return;
                }
                const prism = &info.level.asset.prisms.items[self.level_sel_index];
                switch (field_index) {
                    0...2 => if (parseFiniteF32Text(text)) |value| {
                        prism.center[@intCast(field_index)] = value;
                        mutated = true;
                    },
                    3 => if (parseFiniteF32Text(text)) |value| {
                        if (value > 0.001) {
                            prism.height = value;
                            mutated = true;
                        }
                    },
                    4 => if (parseFiniteF32Text(text)) |value| {
                        prism.yaw = value * std.math.pi / 180.0;
                        mutated = true;
                    },
                    5 => {
                        replaceLevelString(self.allocator, &prism.material, std.mem.trim(u8, text, " \t\r\n")) catch {};
                        mutated = true;
                    },
                    6 => if (parseRgbText(text)) |color| {
                        prism.color = color;
                        mutated = true;
                    },
                    else => {},
                }
            },
        }
        if (!mutated) {
            self.allocator.free(before);
            self.setStatus("Invalid level field value");
            return;
        }
        self.commitLevelEdit(info.name, "Edit level element", before);
        self.setStatusFmt("Updated level field {d}", .{field_index});
    }

    fn cameraRay(self: *Runtime, local: gizmo.ScreenPoint) ?gizmo.Ray {
        const rect = self.viewport_rect;
        if (rect[2] <= 1 or rect[3] <= 1) return null;
        const camera = self.currentCamera3D() orelse return null;
        const width: f32 = @floatFromInt(rect[2]);
        const height: f32 = @floatFromInt(rect[3]);
        return gizmo.buildRay(camera.eye, camera.target, camera.up, camera.fov_degrees, width / height, local, .{ .width = width, .height = height });
    }

    fn rayGroundPoint(self: *Runtime, local: gizmo.ScreenPoint, plane_y: f32) ?[2]f32 {
        const ray = self.cameraRay(local) orelse return null;
        if (@abs(ray.direction[1]) <= 0.00001) return null;
        const t = (plane_y - ray.origin[1]) / ray.direction[1];
        if (t <= 0.0001) return null;
        return .{
            ray.origin[0] + ray.direction[0] * t,
            ray.origin[2] + ray.direction[2] * t,
        };
    }

    fn levelElementAabb(level: *const level_geometry.Level, kind: LevelSelectionKind, index: usize) ?collision_mod.Aabb {
        var min = [3]f32{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) };
        var max = [3]f32{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
        switch (kind) {
            .wall => {
                if (index >= level.walls.items.len) return null;
                const wall = &level.walls.items[index];
                const pad = wall.thickness * 0.5;
                for (wall.lines) |line| {
                    for (line.points) |point| {
                        min[0] = @min(min[0], point.x - pad);
                        min[2] = @min(min[2], point.z - pad);
                        max[0] = @max(max[0], point.x + pad);
                        max[2] = @max(max[2], point.z + pad);
                    }
                }
                min[1] = wall.base_y;
                max[1] = wall.base_y + wall.height;
            },
            .box => {
                if (index >= level.boxes.items.len) return null;
                const box = &level.boxes.items[index];
                const c = @cos(box.yaw);
                const s = @sin(box.yaw);
                const ex = [3]f32{ c, 0, -s };
                const ez = [3]f32{ s, 0, c };
                for ([_]f32{ -1, 1 }) |sx| {
                    for ([_]f32{ -1, 1 }) |sy| {
                        for ([_]f32{ -1, 1 }) |sz| {
                            const p = [3]f32{
                                box.position[0] + ex[0] * box.half_extents[0] * sx + ez[0] * box.half_extents[2] * sz,
                                box.position[1] + box.half_extents[1] * sy,
                                box.position[2] + ex[2] * box.half_extents[0] * sx + ez[2] * box.half_extents[2] * sz,
                            };
                            for (0..3) |axis| {
                                min[axis] = @min(min[axis], p[axis]);
                                max[axis] = @max(max[axis], p[axis]);
                            }
                        }
                    }
                }
            },
            .prism => {
                if (index >= level.prisms.items.len) return null;
                const prism = &level.prisms.items[index];
                const c = @cos(prism.yaw);
                const s = @sin(prism.yaw);
                for (prism.points) |point| {
                    const wx = prism.center[0] + point.x * c + point.z * s;
                    const wz = prism.center[2] - point.x * s + point.z * c;
                    min[0] = @min(min[0], wx);
                    min[2] = @min(min[2], wz);
                    max[0] = @max(max[0], wx);
                    max[2] = @max(max[2], wz);
                }
                min[1] = prism.center[1] - prism.height * 0.5;
                max[1] = prism.center[1] + prism.height * 0.5;
            },
            .none => return null,
        }
        if (!(max[0] > min[0]) or !(max[1] > min[1]) or !(max[2] > min[2])) return null;
        return .{ .min = min, .max = max };
    }

    fn pickLevelElementAt(self: *Runtime, local: gizmo.ScreenPoint) bool {
        const info = self.activeLevelInfo() orelse return false;
        const ray = self.cameraRay(local) orelse return false;
        var best_kind: LevelSelectionKind = .none;
        var best_index: usize = 0;
        var best_distance: f32 = std.math.inf(f32);
        const kinds = [_]LevelSelectionKind{ .wall, .box, .prism };
        for (kinds) |kind| {
            const count = switch (kind) {
                .wall => info.level.asset.walls.items.len,
                .box => info.level.asset.boxes.items.len,
                .prism => info.level.asset.prisms.items.len,
                .none => 0,
            };
            for (0..count) |element_index| {
                const aabb = levelElementAabb(&info.level.asset, kind, element_index) orelse continue;
                const hit = collision_mod.rayAabb(ray.origin, ray.direction, aabb, 1000.0) orelse continue;
                if (hit.distance < best_distance) {
                    best_distance = hit.distance;
                    best_kind = kind;
                    best_index = element_index;
                }
            }
        }
        if (best_kind == .none) return false;
        self.level_sel_kind = best_kind;
        self.level_sel_index = best_index;
        if (best_kind == .wall) self.level_active_line = 0;
        self.replaceOptionalName(&self.level_asset_name, info.name);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Selected level element {s} #{d}", .{ @tagName(best_kind), best_index });
        return true;
    }

    fn wallPointScreen(self: *Runtime, world_x: f32, world_y: f32, world_z: f32) ?gizmo.ScreenPoint {
        const rect = self.viewport_rect;
        if (rect[2] <= 1 or rect[3] <= 1) return null;
        const camera = self.currentCamera3D() orelse return null;
        const width: f32 = @floatFromInt(rect[2]);
        const height: f32 = @floatFromInt(rect[3]);
        const view_projection = scene_renderer.camera3DViewProjection(camera, width / height);
        const screen = gizmo.projectToScreen(.{ world_x, world_y, world_z }, view_projection, .{ .width = width, .height = height }) orelse return null;
        return .{ .x = screen.x + @as(f32, @floatFromInt(rect[0])), .y = screen.y + @as(f32, @floatFromInt(rect[1])) };
    }

    fn beginLevelPointDrag(self: *Runtime, local: gizmo.ScreenPoint) bool {
        if (self.state.tool != .select) return false;
        const info = self.activeLevelInfo() orelse return false;
        if (self.level_sel_kind != .wall or self.level_sel_index >= info.level.asset.walls.items.len) return false;
        const wall = &info.level.asset.walls.items[self.level_sel_index];
        const pointer_world = gizmo.ScreenPoint{ .x = local.x + @as(f32, @floatFromInt(self.viewport_rect[0])), .y = local.y + @as(f32, @floatFromInt(self.viewport_rect[1])) };
        const radius = @max(9.0 * self.dp_ratio, 9.0);
        var best_line: usize = 0;
        var best_point: usize = 0;
        var best_distance: f32 = radius * radius;
        for (wall.lines, 0..) |line, line_index| {
            for (line.points, 0..) |point, point_index| {
                const screen = self.wallPointScreen(point.x, wall.base_y, point.z) orelse continue;
                const dx = screen.x - pointer_world.x;
                const dy = screen.y - pointer_world.y;
                const distance = dx * dx + dy * dy;
                if (distance <= best_distance) {
                    best_distance = distance;
                    best_line = line_index;
                    best_point = point_index;
                }
            }
        }
        if (best_distance >= radius * radius) return false;
        const before = level_geometry.encode(self.allocator, &info.level.asset) catch return false;
        self.level_point_drag = .{
            .before = before,
            .wall_index = self.level_sel_index,
            .line_index = best_line,
            .point_index = best_point,
            .base_y = wall.base_y,
        };
        self.level_active_line = best_line;
        self.setStatus("Dragging wall point");
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return true;
    }

    fn updateLevelPointDrag(self: *Runtime, local: gizmo.ScreenPoint) void {
        const drag = self.level_point_drag orelse return;
        const info = self.activeLevelInfo() orelse return;
        if (drag.wall_index >= info.level.asset.walls.items.len) return;
        const wall = &info.level.asset.walls.items[drag.wall_index];
        if (drag.line_index >= wall.lines.len) return;
        const line = &wall.lines[drag.line_index];
        if (drag.point_index >= line.points.len) return;
        const point = self.rayGroundPoint(local, drag.base_y) orelse return;
        line.points[drag.point_index].x = if (self.snap_enabled) self.snapValue(point[0], self.snap_move) else point[0];
        line.points[drag.point_index].z = if (self.snap_enabled) self.snapValue(point[1], self.snap_move) else point[1];
        _ = self.updateLevelRender(info.level);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn finishLevelPointDrag(self: *Runtime) void {
        const drag = self.level_point_drag orelse return;
        self.level_point_drag = null;
        const info = self.activeLevelInfo() orelse {
            self.allocator.free(drag.before);
            return;
        };
        self.commitLevelEdit(info.name, "Move wall point", drag.before);
        self.setStatus("Moved wall point");
    }

    fn handleWallToolClick(self: *Runtime, local: gizmo.ScreenPoint) bool {
        _ = self.ensureLevelNodeSelected();
        const ground = self.rayGroundPoint(local, self.wall_draft_base_y) orelse {
            self.setStatus("Click on the wall base plane to add points");
            return true;
        };
        const snapped_x = if (self.snap_enabled) self.snapValue(ground[0], self.snap_move) else ground[0];
        const snapped_z = if (self.snap_enabled) self.snapValue(ground[1], self.snap_move) else ground[1];
        if (self.wall_draft_points.items.len >= 3) {
            const first = self.wall_draft_points.items[0];
            const dx = snapped_x - first.x;
            const dz = snapped_z - first.z;
            if (dx * dx + dz * dz <= 0.35 * 0.35) {
                self.wall_draft_points.append(self.allocator, first) catch return true;
                self.finishWallDraft();
                return true;
            }
        }
        self.wall_draft_points.append(self.allocator, .{ .x = snapped_x, .z = snapped_z }) catch return true;
        self.setStatusFmt("Wall point {d}: ({d:.2}, {d:.2})", .{ self.wall_draft_points.items.len, snapped_x, snapped_z });
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return true;
    }

    fn buildLevelAuthoringView(self: *Runtime, arena: Allocator) !editor_ui_mod.LevelAuthoringView {
        var view = editor_ui_mod.LevelAuthoringView{};
        const info = self.activeLevelInfo() orelse return view;
        self.clampLevelSelection();
        const level = &info.level.asset;
        view.active = true;
        view.asset_name = info.name;
        view.details = try std.fmt.allocPrint(arena, "{s}: {d} wall(s), {d} box(es), {d} prism(s)", .{
            info.name,
            level.walls.items.len,
            level.boxes.items.len,
            level.prisms.items.len,
        });
        view.draft_points = @intCast(@min(self.wall_draft_points.items.len, @as(usize, std.math.maxInt(u32))));

        const total_elements = level.walls.items.len + level.boxes.items.len + level.prisms.items.len;
        const elements = try arena.alloc(editor_ui_mod.LevelElementRow, total_elements);
        var write_index: usize = 0;
        for (level.walls.items, 0..) |*wall, index| {
            elements[write_index] = .{
                .index = @intCast(write_index),
                .label = try std.fmt.allocPrint(arena, "W: {s} ({d} line(s), {d} opening(s))", .{
                    if (wall.name.len > 0) wall.name else "wall",
                    wall.lines.len,
                    wall.openings.len,
                }),
                .selected = self.level_sel_kind == .wall and self.level_sel_index == index,
            };
            write_index += 1;
        }
        for (level.boxes.items, 0..) |*box, index| {
            elements[write_index] = .{
                .index = @intCast(write_index),
                .label = try std.fmt.allocPrint(arena, "B: {s} ({d:.1} x {d:.1} x {d:.1})", .{
                    if (box.name.len > 0) box.name else "box",
                    box.half_extents[0] * 2,
                    box.half_extents[1] * 2,
                    box.half_extents[2] * 2,
                }),
                .selected = self.level_sel_kind == .box and self.level_sel_index == index,
            };
            write_index += 1;
        }
        for (level.prisms.items, 0..) |*prism, index| {
            elements[write_index] = .{
                .index = @intCast(write_index),
                .label = try std.fmt.allocPrint(arena, "P: {s} ({d} pts, h {d:.2})", .{
                    if (prism.name.len > 0) prism.name else "prism",
                    prism.points.len,
                    prism.height,
                }),
                .selected = self.level_sel_kind == .prism and self.level_sel_index == index,
            };
            write_index += 1;
        }
        view.elements = elements;
        view.selected_kind = @tagName(self.level_sel_kind);
        if (self.level_sel_kind == .none) return view;

        var fields: std.ArrayListUnmanaged(editor_ui_mod.LegacyFieldRow) = .empty;
        const colorOf = struct {
            fn text(alloc: Allocator, color: level_geometry.Color) ![]u8 {
                return std.fmt.allocPrint(alloc, "{d}, {d}, {d}", .{ color.r, color.g, color.b });
            }
        }.text;

        switch (self.level_sel_kind) {
            .wall => {
                if (self.level_sel_index >= level.walls.items.len) return view;
                const wall = &level.walls.items[self.level_sel_index];
                view.has_selection = true;
                view.selected_label = if (wall.name.len > 0) wall.name else "wall";
                view.wall_line_count = @intCast(wall.lines.len);
                view.wall_openings = @intCast(wall.openings.len);
                if (self.level_active_line >= wall.lines.len) self.level_active_line = 0;
                const active_line: u32 = @intCast(self.level_active_line);
                const side = if (wall.sides.len > self.level_active_line) wall.sides[self.level_active_line] else level_geometry.WallSide.centre;
                const entries = [_]struct { label: []const u8, text: []const u8 }{
                    .{ .label = "Height", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{wall.height}) },
                    .{ .label = "Thickness", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{wall.thickness}) },
                    .{ .label = "Base Y", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{wall.base_y}) },
                    .{ .label = "Material", .text = wall.material },
                    .{ .label = "Color RGB", .text = try colorOf(arena, wall.color) },
                    .{ .label = "Line index", .text = try std.fmt.allocPrint(arena, "{d}", .{active_line}) },
                    .{ .label = "Line side", .text = @tagName(side) },
                };
                for (entries, 0..) |entry, field_index| {
                    try fields.append(arena, .{
                        .id = try std.fmt.allocPrint(arena, "level-field-{d}", .{field_index}),
                        .label = entry.label,
                        .value = entry.text,
                        .field = @intCast(field_index),
                    });
                }
            },
            .box => {
                if (self.level_sel_index >= level.boxes.items.len) return view;
                const box = &level.boxes.items[self.level_sel_index];
                view.has_selection = true;
                view.selected_label = if (box.name.len > 0) box.name else "box";
                const entries = [_]struct { label: []const u8, text: []const u8 }{
                    .{ .label = "Pos X", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{box.position[0]}) },
                    .{ .label = "Pos Y", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{box.position[1]}) },
                    .{ .label = "Pos Z", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{box.position[2]}) },
                    .{ .label = "Half X", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{box.half_extents[0]}) },
                    .{ .label = "Half Y", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{box.half_extents[1]}) },
                    .{ .label = "Half Z", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{box.half_extents[2]}) },
                    .{ .label = "Yaw deg", .text = try std.fmt.allocPrint(arena, "{d:.2}", .{box.yaw * 180.0 / std.math.pi}) },
                    .{ .label = "Material", .text = box.material },
                    .{ .label = "Color RGB", .text = try colorOf(arena, box.color) },
                };
                for (entries, 0..) |entry, field_index| {
                    try fields.append(arena, .{
                        .id = try std.fmt.allocPrint(arena, "level-field-{d}", .{field_index}),
                        .label = entry.label,
                        .value = entry.text,
                        .field = @intCast(field_index),
                    });
                }
            },
            .prism => {
                if (self.level_sel_index >= level.prisms.items.len) return view;
                const prism = &level.prisms.items[self.level_sel_index];
                view.has_selection = true;
                view.selected_label = if (prism.name.len > 0) prism.name else "prism";
                const entries = [_]struct { label: []const u8, text: []const u8 }{
                    .{ .label = "Center X", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{prism.center[0]}) },
                    .{ .label = "Center Y", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{prism.center[1]}) },
                    .{ .label = "Center Z", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{prism.center[2]}) },
                    .{ .label = "Height", .text = try std.fmt.allocPrint(arena, "{d:.3}", .{prism.height}) },
                    .{ .label = "Yaw deg", .text = try std.fmt.allocPrint(arena, "{d:.2}", .{prism.yaw * 180.0 / std.math.pi}) },
                    .{ .label = "Material", .text = prism.material },
                    .{ .label = "Color RGB", .text = try colorOf(arena, prism.color) },
                };
                for (entries, 0..) |entry, field_index| {
                    try fields.append(arena, .{
                        .id = try std.fmt.allocPrint(arena, "level-field-{d}", .{field_index}),
                        .label = entry.label,
                        .value = entry.text,
                        .field = @intCast(field_index),
                    });
                }
            },
            .none => {},
        }
        view.fields = fields.items;
        return view;
    }

    fn drawLevelAuthoringOverlay(self: *Runtime, rx: i32, ry: i32, rw: i32, rh: i32) void {
        if (self.state.playing or rw <= 0 or rh <= 0 or self.camera_matches_2d) return;
        const info = self.activeLevelInfo() orelse return;
        const offset_x: f32 = @floatFromInt(rx);
        const offset_y: f32 = @floatFromInt(ry);
        const ui_scale = @max(self.dp_ratio, 0.001);
        self.overlay_vertices.clearRetainingCapacity();
        var drew = false;
        const line_color = types.Color{ .r = 0.35, .g = 0.92, .b = 0.75, .a = 0.95 };
        const draft_color = types.Color{ .r = 1.0, .g = 0.82, .b = 0.32, .a = 0.98 };

        P: {
            if (self.state.tool != .select) break :P;
            if (self.level_sel_kind != .wall or self.level_sel_index >= info.level.asset.walls.items.len) break :P;
            const wall = &info.level.asset.walls.items[self.level_sel_index];
            if (self.state.gizmo == .none) break :P;
            for (wall.lines, 0..) |line, line_index| {
                for (line.points) |point| {
                    const screen = self.wallPointScreen(point.x, wall.base_y, point.z) orelse continue;
                    const color = if (line_index == self.level_active_line) draft_color else line_color;
                    appendOverlayDisc(&self.overlay_vertices, self.allocator, .{ .x = screen.x, .y = screen.y }, 4.0 * ui_scale, color, 10);
                    drew = true;
                }
            }
        }

        if (self.wall_draft_points.items.len > 0) {
            var previous: ?gizmo.ScreenPoint = null;
            for (self.wall_draft_points.items) |point| {
                const screen = self.wallPointScreen(point.x, self.wall_draft_base_y, point.z) orelse continue;
                if (previous) |prev| {
                    appendOverlayLine(&self.overlay_vertices, self.allocator, prev, screen, @max(2.0 * ui_scale, 1.5), draft_color);
                }
                appendOverlayDisc(&self.overlay_vertices, self.allocator, screen, 5.0 * ui_scale, draft_color, 12);
                previous = screen;
                drew = true;
            }
        }
        if (!drew or self.overlay_vertices.items.len == 0) return;
        _ = offset_x;
        _ = offset_y;
        self.renderer.beginOverlay(self.width, self.height);
        const screen_mat = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), screen_mat, false);
    }

    fn applyAuthoredLevelsToSession(self: *Runtime, session: *project.session.PlaySession) void {
        const scene_rt = session.sceneRuntime() orelse return;
        const world = session.world() orelse return;
        const collider_list = if (session == &self.play) &self.play_level_colliders else &self.preview_level_colliders;
        const document = session.rootDocument() orelse &self.state.document;
        self.applyAuthoredLevelsToDocument(world, scene_rt, collider_list, document);
    }

    fn applyAuthoredLevelsToDocument(
        self: *Runtime,
        world: *ecs.World,
        scene_rt: *scene_runtime.SceneRuntime,
        collider_list: *std.ArrayList(ecs.Entity),
        document: *const scene_document.SceneDocument,
    ) void {
        for (collider_list.items) |entity| {
            if (world.isAlive(entity)) world.despawn(entity) catch {};
        }
        collider_list.clearRetainingCapacity();

        for (document.nodes.items) |node| {
            if (node.kind != .level) continue;
            const entity = scene_rt.entityFor(node.id) orelse continue;
            const mesh_comp = (world.getMut(entity, comp.MeshInstance3D) catch null) orelse continue;
            const asset_name = node.level_asset orelse {
                mesh_comp.mesh = 0;
                mesh_comp.layer_mask = 0;
                continue;
            };
            const level = self.findEditorLevel(asset_name) orelse {
                mesh_comp.mesh = 0;
                mesh_comp.layer_mask = 0;
                continue;
            };
            if (!node.visible or level.render_handle == 0) {
                mesh_comp.mesh = 0;
                mesh_comp.layer_mask = 0;
                continue;
            }
            mesh_comp.mesh = level.render_handle;
            mesh_comp.layer_mask = 2;
            mesh_comp.tint = types.Color{ .r = 1, .g = 1, .b = 1, .a = 1 };
            // Respect authored MeshInstance3D overrides without letting the ECS default dim
            // level vertex colours.
            for (node.components) |component| {
                if (!std.mem.eql(u8, component.name, "render.MeshInstance3D")) continue;
                if (fieldNumber(component.fields, "layer_mask")) |value| {
                    if (value >= 0 and value <= @as(f64, @floatFromInt(std.math.maxInt(u32)))) {
                        mesh_comp.layer_mask = @intFromFloat(value);
                    }
                }
                for (component.fields) |field| {
                    if (!std.mem.eql(u8, field.name, "tint")) continue;
                    if (field.value == .bytes and field.value.bytes.len == @sizeOf([4]f32)) {
                        const tint = @as(*align(1) const [4]f32, @ptrCast(field.value.bytes.ptr)).*;
                        mesh_comp.tint = .{ .r = tint[0], .g = tint[1], .b = tint[2], .a = tint[3] };
                    }
                }
            }

            const node_rotation = math.Quat.fromEulerDegrees(node.transform.rotation_degrees);
            const node_scale = node.transform.scale;
            for (level.colliders) |collider| {
                if (collider.half_extents[0] <= 0 or collider.half_extents[1] <= 0 or collider.half_extents[2] <= 0) continue;
                const scaled_center = [3]f32{
                    collider.center[0] * node_scale[0],
                    collider.center[1] * node_scale[1],
                    collider.center[2] * node_scale[2],
                };
                const rotated_center = node_rotation.rotate(scaled_center);
                const world_center = [3]f32{
                    node.transform.position[0] + rotated_center[0],
                    node.transform.position[1] + rotated_center[1],
                    node.transform.position[2] + rotated_center[2],
                };
                const collider_yaw = math.Quat.fromAxisAngle(.{ 0, 1, 0 }, collider.yaw);
                const entity_rotation = node_rotation.multiply(collider_yaw).normalized();
                const collider_entity = world.spawn() catch continue;
                world.set(collider_entity, comp.Transform3D{
                    .position = world_center,
                    .rotation = entity_rotation,
                }) catch {
                    world.despawn(collider_entity) catch {};
                    continue;
                };
                world.set(collider_entity, collision_mod.BoxCollider3D{
                    .half_extents = .{
                        @abs(collider.half_extents[0] * node_scale[0]),
                        @abs(collider.half_extents[1] * node_scale[1]),
                        @abs(collider.half_extents[2] * node_scale[2]),
                    },
                    .layer_mask = 1,
                    .enabled = 1,
                }) catch {
                    world.despawn(collider_entity) catch {};
                    continue;
                };
                collider_list.append(self.allocator, collider_entity) catch {
                    world.despawn(collider_entity) catch {};
                };
            }
        }
    }

    /// Resolve every sprite's stable `texture_asset` ID through the shared UI texture registry
    /// into the transient GPU handle used by the scene renderer. Authored sprites and
    /// script-spawned sprites both go through this path, so game scripts never see GL handles.
    fn resolveSpriteTextures(self: *const Runtime, world: *ecs.World) void {
        var sprites = world.query(.{comp.Sprite}, .{}) catch return;
        while (sprites.next()) |item| {
            const sprite = (world.getMut(item.entity, comp.Sprite) catch null) orelse continue;
            if (sprite.texture_asset != 0) {
                sprite.texture = self.ui_textures.handle(sprite.texture_asset);
            }
        }
    }

    /// Point scene `Tilemap` entities at their authored tilemap render entries, atlas texture,
    /// slicing columns/rows, and tile size. Nodes with missing/malformed assets are skipped
    /// safely by zeroing their render layer mask so preview/play cannot crash.
    fn applyAuthoredTilemapsToSession(self: *Runtime, session: *project.session.PlaySession) void {
        const scene_rt = session.sceneRuntime() orelse return;
        const world = session.world() orelse return;
        const document = session.rootDocument() orelse &self.state.document;
        self.applyAuthoredTilemapsToDocument(world, scene_rt, document);
    }

    fn applyAuthoredTilemapsToDocument(
        self: *Runtime,
        world: *ecs.World,
        scene_rt: *scene_runtime.SceneRuntime,
        document: *const scene_document.SceneDocument,
    ) void {
        for (document.nodes.items) |node| {
            if (node.kind != .tilemap) continue;
            const asset_name = node.tilemap_asset orelse continue;
            const entity = scene_rt.entityFor(node.id) orelse continue;
            const renderer_comp = (world.getMut(entity, comp.TilemapRenderer) catch null) orelse continue;
            const authored_mask = authoredTilemapLayerMask(&node);
            const tilemap = self.findTilemap(asset_name);
            const tileset: ?*const EditorTileset = if (tilemap) |map| self.findTileset(map.asset.tileset) else null;
            const texture: ?*const EditorTexture = if (tileset) |ts| self.findEditorTexture(ts.asset.atlas_texture) else null;
            if (tilemap == null or tileset == null or texture == null or !node.visible or tilemap.?.render_handle == 0) {
                renderer_comp.layer_mask = 0;
                continue;
            }
            const map = tilemap.?;
            const ts = tileset.?;
            renderer_comp.tilemap = map.render_handle;
            renderer_comp.texture = texture.?.handle;
            renderer_comp.atlas_columns = @max(ts.asset.columns(), 1);
            renderer_comp.atlas_rows = @max(ts.asset.rows(), 1);
            renderer_comp.tile_size = map.asset.tile_size;
            renderer_comp.dual_grid = 0;
            renderer_comp.layer_mask = authored_mask;
        }
    }

    fn addTilemapNode(self: *Runtime) void {
        if (self.active_tilemap_name == null) {
            if (self.active_tileset_name) |tileset_name| self.ensureAuthoringTilemap(tileset_name);
        }
        var id = Id.fromWords(0xED170009, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(0xED170009, self.next_node_id);
        }
        self.next_node_id += 1;
        var tilemap_handle: u64 = 1;
        var atlas_columns: u64 = 4;
        var atlas_rows: u64 = 4;
        var tile_size: f32 = 1.0;
        var dual_grid: u64 = 1;
        if (self.active_tilemap_name) |map_name| {
            if (self.findTilemap(map_name)) |map| {
                if (map.render_handle != 0) tilemap_handle = map.render_handle;
                tile_size = map.asset.tile_size;
                dual_grid = 0;
                if (self.findTileset(map.asset.tileset)) |ts| {
                    atlas_columns = @max(ts.asset.columns(), 1);
                    atlas_rows = @max(ts.asset.rows(), 1);
                }
            }
        }
        var fields = [_]model.FieldValue{
            .{ .name = "tilemap", .value = .{ .u64 = tilemap_handle } },
            .{ .name = "layer_mask", .value = .{ .u64 = 1 } },
            .{ .name = "atlas_columns", .value = .{ .u64 = atlas_columns } },
            .{ .name = "atlas_rows", .value = .{ .u64 = atlas_rows } },
            .{ .name = "tile_size", .value = .{ .f32 = tile_size } },
            .{ .name = "dual_grid", .value = .{ .u64 = dual_grid } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.TilemapRenderer", .fields = &fields },
        };
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        const name = std.fmt.allocPrint(self.allocator, "Tilemap {d}", .{self.next_node_id}) catch return;
        defer self.allocator.free(name);
        const node = scene_document.SceneNode{
            .id = id,
            .parent = parent_id,
            .name = name,
            .kind = .tilemap,
            .components = &components,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("add tilemap failed: {s}", .{@errorName(err)});
            return;
        };
        const asset_name = self.active_tilemap_name orelse "default";
        _ = self.state.document.setNodeTilemapAsset(id, asset_name) catch |err| {
            self.setStatusFmt("tilemap asset link failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Added tilemap {s}", .{name});
    }

    fn createScene2D(self: *Runtime) void {
        self.createScene();
        if (self.active_tilemap_name == null) {
            if (self.active_tileset_name == null and self.textures.items.len > 0) {
                self.createTilesetFromTexture();
            }
            if (self.active_tileset_name) |tileset_name| self.ensureAuthoringTilemap(tileset_name);
        }
        // New 2D makes the active map the one used by the new scene. Keep the Tools
        // palette on that map's tileset too, even if another tileset was selected earlier.
        if (self.active_tilemap_name) |map_name| {
            if (self.findTilemap(map_name)) |map| {
                self.replaceOptionalName(&self.active_tileset_name, map.asset.tileset);
            }
        }
        var initial_center = [2]f32{ 0.0, 0.0 };
        var initial_half_height: f32 = 6.0;
        if (self.active_tilemap_name) |map_name| {
            if (self.findTilemap(map_name)) |map| {
                const tile_size = map.asset.tile_size;
                const world_w = @as(f32, @floatFromInt(map.asset.width)) * tile_size;
                const world_h = @as(f32, @floatFromInt(map.asset.height)) * tile_size;
                initial_center = .{ world_w * 0.5, world_h * 0.5 };
                self.updateViewportRect();
                const vp = self.viewport2D();
                const aspect = viewport_2d.viewportAspect(vp);
                const padding: f32 = 24.0;
                const usable_w = @max(vp.width - padding * 2.0, 1.0);
                const usable_h = @max(vp.height - padding * 2.0, 1.0);
                const half_from_height = (world_h * 0.5) * (vp.height / usable_h);
                const half_from_width = (world_w * 0.5) * (vp.height / usable_w) / aspect;
                initial_half_height = std.math.clamp(
                    @max(half_from_height, half_from_width),
                    viewport_2d.EditorCamera2D.min_half_height,
                    viewport_2d.EditorCamera2D.max_half_height,
                );
            }
        }
        self.addCamera2DNodeForView(initial_center, initial_half_height);
        self.addTilemapNode();
        self.camera_matches_2d = true;
        self.camera_2d_manual = false;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus("Created 2D scene with Camera2D and tilemap node");
    }

    fn createTilesetFromTexture(self: *Runtime) void {
        self.asset_catalog_dirty = true;
        const texture = if (self.textures.items.len == 0) null else &self.textures.items[0];
        const atlas = texture orelse {
            self.setStatus("Import an atlas image before creating a tileset");
            return;
        };
        const tile_w = @min(atlas.width, 16);
        const tile_h = @min(atlas.height, 16);
        var asset = tile_assets.Tileset.init(self.allocator, atlas.path, atlas.width, atlas.height, tile_w, tile_h, 0, 0) catch |err| {
            self.setStatusFmt("Tileset creation failed: {s}", .{@errorName(err)});
            return;
        };
        errdefer asset.deinit();
        const name = std.fs.path.stem(atlas.path);
        if (self.findTileset(name) != null) {
            self.setStatusFmt("Tileset already exists: {s}", .{name});
            return;
        }
        const bytes = tile_assets.encodeTileset(self.allocator, &asset) catch return;
        defer self.allocator.free(bytes);
        self.syncTileAssetToProject(.tileset, name, bytes) catch return;
        self.tilesets.append(self.allocator, .{ .name = self.allocator.dupe(u8, name) catch return, .asset = asset }) catch return;
        self.replaceOptionalName(&self.active_tileset_name, name);
        self.ensureAuthoringTilemap(name);
        self.ui_model_dirty = true;
        self.setStatusFmt("Created tileset {s}", .{name});
    }

    fn ensureAuthoringTilemap(self: *Runtime, tileset_name: []const u8) void {
        self.asset_catalog_dirty = true;
        if (self.tilemaps.items.len > 0) return;
        var asset = tile_assets.Tilemap.init(self.allocator, tileset_name, 32, 24, 1) catch return;
        errdefer asset.deinit();
        _ = asset.addPlainLayer("Ground") catch return;
        const name = "main";
        const bytes = tile_assets.encodeTilemap(self.allocator, &asset) catch return;
        defer self.allocator.free(bytes);
        self.syncTileAssetToProject(.tilemap, name, bytes) catch return;
        const handle = self.assets.addTilemap(.{ .width = asset.width, .height = asset.height }) catch 0;
        self.tilemaps.append(self.allocator, .{ .name = self.allocator.dupe(u8, name) catch return, .asset = asset, .render_handle = handle }) catch return;
        self.replaceOptionalName(&self.active_tilemap_name, name);
        self.active_layer_index = 0;
        self.syncAuthoredTilemaps();
    }

    fn addAuthoringLayer(self: *Runtime, auto_tile: bool) void {
        const name = self.active_tilemap_name orelse return;
        const map = self.findTilemapMut(name) orelse return;
        const layer_name = std.fmt.allocPrint(self.allocator, "Layer {d}", .{map.asset.layers.items.len + 1}) catch return;
        defer self.allocator.free(layer_name);
        const index = if (auto_tile) blk: {
            const ts = self.findTilesetMut(map.asset.tileset) orelse {
                self.setStatus("Tilemap tileset is missing");
                return;
            };
            if (ts.asset.auto_sets.items.len == 0) self.addAutoSetToTileset(ts, "Auto");
            if (ts.asset.auto_sets.items.len == 0) return;
            break :blk map.asset.addAutoTileLayer(layer_name, ts.asset.auto_sets.items[0].name) catch return;
        } else map.asset.addPlainLayer(layer_name) catch return;
        self.active_layer_index = index;
        self.finishAuthoringAssetEdit(name, if (auto_tile) "Added dual-grid layer" else "Added plain layer");
    }

    fn findTilesetMut(self: *Runtime, name: []const u8) ?*EditorTileset {
        for (self.tilesets.items) |*tileset| if (std.mem.eql(u8, tileset.name, name)) return tileset;
        return null;
    }

    fn addAutoSetToTileset(self: *Runtime, tileset: *EditorTileset, name: []const u8) void {
        var slots: [16]u32 = undefined;
        for (&slots, 0..) |*slot, i| slot.* = if (i < @as(usize, @intCast(tileset.asset.tileCount()))) @intCast(i + 1) else 0;
        _ = tileset.asset.addAutoTileSet(name, slots) catch return;
        const bytes = tile_assets.encodeTileset(self.allocator, &tileset.asset) catch return;
        defer self.allocator.free(bytes);
        self.syncTileAssetToProject(.tileset, tileset.name, bytes) catch return;
    }

    fn activeAutoSetIndex(self: *const Runtime, tileset: *const EditorTileset) ?usize {
        if (self.active_tilemap_name) |map_name| {
            if (self.findTilemap(map_name)) |map| {
                if (self.active_layer_index < map.asset.layers.items.len) {
                    const layer = map.asset.layers.items[self.active_layer_index];
                    if (layer.kind == .auto_tile) {
                        if (tileset.asset.findAutoTileSet(layer.auto_set)) |idx| return idx;
                    }
                }
            }
        }
        if (self.palette_auto_set) |set_name| {
            if (tileset.asset.findAutoTileSet(set_name)) |idx| return idx;
        }
        return if (tileset.asset.auto_sets.items.len > 0) 0 else null;
    }

    fn setAuthoringAutoSet(self: *Runtime, name: []const u8) void {
        if (name.len == 0) return;
        const tileset_name = self.active_tileset_name orelse return;
        const tileset = self.findTileset(tileset_name) orelse return;
        if (tileset.asset.findAutoTileSet(name) == null) return;
        self.replaceOptionalName(&self.palette_auto_set, name);
        if (self.active_tilemap_name) |map_name| {
            if (self.findTilemapMut(map_name)) |map| {
                if (self.active_layer_index < map.asset.layers.items.len) {
                    const layer = &map.asset.layers.items[self.active_layer_index];
                    if (layer.kind == .auto_tile and !std.mem.eql(u8, layer.auto_set, name)) {
                        const owned = self.allocator.dupe(u8, name) catch return;
                        self.allocator.free(layer.auto_set);
                        layer.auto_set = owned;
                        const bytes = tile_assets.encodeTilemap(self.allocator, &map.asset) catch return;
                        defer self.allocator.free(bytes);
                        self.syncTileAssetToProject(.tilemap, map.name, bytes) catch return;
                        self.finishAuthoringAssetEdit(map.name, "Switched auto-tile material");
                        return;
                    }
                }
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Selected auto-tile set {s}", .{name});
    }

    fn addAuthoringAutoSet(self: *Runtime, name: []const u8) void {
        const tileset_name = self.active_tileset_name orelse return;
        const tileset = self.findTilesetMut(tileset_name) orelse return;
        const set_name = if (name.len == 0) "Auto" else name;
        self.addAutoSetToTileset(tileset, set_name);
        self.replaceOptionalName(&self.palette_auto_set, set_name);
        self.project.markTileAssetDirty(tileset.name);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Added auto-tile set {s}", .{set_name});
    }

    fn setAuthoringAutoSlot(self: *Runtime, mask: i32, raw: []const u8) void {
        if (mask < 0 or mask >= 16) return;
        const tile_id = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return;
        const tileset_name = self.active_tileset_name orelse return;
        const tileset = self.findTilesetMut(tileset_name) orelse return;
        const set_index = self.activeAutoSetIndex(tileset) orelse return;
        tileset.asset.setAutoTile(set_index, @intCast(mask), tile_id) catch {
            self.setStatusFmt("Tile ID {d} out of range for tileset", .{tile_id});
            return;
        };
        const bytes = tile_assets.encodeTileset(self.allocator, &tileset.asset) catch return;
        defer self.allocator.free(bytes);
        self.syncTileAssetToProject(.tileset, tileset.name, bytes) catch return;
        self.project.markTileAssetDirty(tileset.name);
        self.syncAuthoredTilemaps();
        self.applyAuthoredTilemapsToSession(&self.preview);
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Mapped mask {d} -> tile {d}", .{ mask, tile_id });
    }

    fn setAuthoringTilesetField(self: *Runtime, field: i32, raw: []const u8) void {
        const tileset_name = self.active_tileset_name orelse return;
        const tileset = self.findTilesetMut(tileset_name) orelse return;
        const parsed = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return;
        const old = .{ tileset.asset.tile_width, tileset.asset.tile_height, tileset.asset.margin, tileset.asset.spacing };
        switch (field) {
            0 => tileset.asset.tile_width = parsed,
            1 => tileset.asset.tile_height = parsed,
            2 => tileset.asset.margin = parsed,
            3 => tileset.asset.spacing = parsed,
            else => return,
        }
        tileset.asset.validate() catch {
            tileset.asset.tile_width = old[0];
            tileset.asset.tile_height = old[1];
            tileset.asset.margin = old[2];
            tileset.asset.spacing = old[3];
            self.setStatus("Invalid atlas slicing values");
            return;
        };
        const bytes = tile_assets.encodeTileset(self.allocator, &tileset.asset) catch return;
        defer self.allocator.free(bytes);
        self.syncTileAssetToProject(.tileset, tileset.name, bytes) catch return;
        self.project.markTileAssetDirty(tileset.name);
        self.ui_atlas_version +%= 1;
        self.syncAuthoredTilemaps();
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus("Updated atlas slicing");
    }

    fn finishAuthoringAssetEdit(self: *Runtime, name: []const u8, status: []const u8) void {
        self.project.markTileAssetDirty(name);
        self.syncAuthoredTilemaps();
        self.applyAuthoredTilemapsToSession(&self.preview);
        self.applyAuthoredTilemapsToSession(&self.play);
        self.applyAuthoredLevelsToSession(&self.preview);
        self.applyAuthoredLevelsToSession(&self.play);
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus(status);
    }

    fn setAuthoringLayerFlag(self: *Runtime, index: i32, flag: i32) void {
        const name = self.active_tilemap_name orelse return;
        const map = self.findTilemapMut(name) orelse return;
        if (index < 0 or @as(usize, @intCast(index)) >= map.asset.layers.items.len) return;
        const layer = &map.asset.layers.items[@intCast(index)];
        if (flag == 1) layer.visible = !layer.visible else if (flag == 2) layer.locked = !layer.locked else if (flag == 3) {
            self.solo_layer = !self.solo_layer;
            self.syncAuthoredTilemaps();
        }
        self.finishAuthoringAssetEdit(name, "Updated tilemap layer");
    }

    fn moveAuthoringLayer(self: *Runtime, index: i32, direction: i32) void {
        const name = self.active_tilemap_name orelse return;
        const map = self.findTilemapMut(name) orelse return;
        if (index < 0) return;
        const from: usize = @intCast(index);
        if (from >= map.asset.layers.items.len) return;
        const delta: i32 = if (direction < 0) 1 else -1;
        const to_i = @as(i32, @intCast(from)) + delta;
        if (to_i < 0 or @as(usize, @intCast(to_i)) >= map.asset.layers.items.len) return;
        map.asset.moveLayer(from, @intCast(to_i)) catch return;
        self.active_layer_index = @intCast(to_i);
        self.finishAuthoringAssetEdit(name, "Reordered tilemap layer");
    }

    fn removeAuthoringLayer(self: *Runtime, index: i32) void {
        const name = self.active_tilemap_name orelse return;
        const map = self.findTilemapMut(name) orelse return;
        if (index < 0 or @as(usize, @intCast(index)) >= map.asset.layers.items.len) return;
        map.asset.removeLayer(@intCast(index)) catch return;
        self.active_layer_index = if (map.asset.layers.items.len == 0) 0 else @min(self.active_layer_index, map.asset.layers.items.len - 1);
        self.finishAuthoringAssetEdit(name, "Removed tilemap layer");
    }

    fn setSelectedTilemapField(self: *Runtime, field: i32, raw_text: []const u8) void {
        const node_id = self.state.selection orelse {
            self.setStatus("Select a tilemap node first");
            return;
        };
        const text = std.mem.trim(u8, raw_text, " \t\r\n");
        if (text.len == 0) {
            self.setStatus("Tilemap field cannot be empty");
            return;
        }
        const field_name: []const u8 = switch (field) {
            0 => "dual_grid",
            1 => "tile_size",
            2 => "atlas_columns",
            3 => "atlas_rows",
            else => return,
        };
        const value: ecs.Value = switch (field) {
            1 => blk: {
                const parsed = std.fmt.parseFloat(f64, text) catch {
                    self.setStatusFmt("Invalid number for tilemap.tile_size: {s}", .{text});
                    return;
                };
                if (!std.math.isFinite(parsed)) {
                    self.setStatusFmt("Invalid number for tilemap.tile_size: {s}", .{text});
                    return;
                }
                break :blk .{ .f32 = @floatCast(std.math.clamp(parsed, 0.05, 16.0)) };
            },
            0, 2, 3 => blk: {
                const parsed = std.fmt.parseInt(u64, text, 10) catch {
                    self.setStatusFmt("Invalid integer for tilemap.{s}: {s}", .{ field_name, text });
                    return;
                };
                const clamped: u64 = switch (field) {
                    0 => if (parsed == 0) 0 else 1,
                    2, 3 => std.math.clamp(parsed, 1, 16),
                    else => parsed,
                };
                break :blk .{ .u64 = clamped };
            },
            else => return,
        };
        _ = self.state.setNodeField(node_id, "render.TilemapRenderer", field_name, value) catch |err| {
            self.setStatusFmt("tilemap field failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Updated tilemap.{s}", .{field_name});
    }

    fn syncTilemapUi(self: *Runtime) void {
        if (self.active_tileset_name) |tileset_name| {
            if (self.findTileset(tileset_name)) |tileset| {
                if (self.findReferenceTexture(tileset.asset.atlas_texture)) |texture| {
                    const key = std.fmt.allocPrint(
                        self.allocator,
                        "{s}:{d}:{d}x{d}:{d}x{d}:{d}:{d}",
                        .{
                            tileset.name,
                            self.ui_atlas_version,
                            texture.width,
                            texture.height,
                            tileset.asset.tile_width,
                            tileset.asset.tile_height,
                            tileset.asset.margin,
                            tileset.asset.spacing,
                        },
                    ) catch null;
                    if (key) |k| {
                        defer self.allocator.free(k);
                        const changed = if (self.ui_atlas_key) |prev| !std.mem.eql(u8, prev, k) else true;
                        if (changed and texture.rgba.len == @as(usize, texture.width) * @as(usize, texture.height) * 4) {
                            if (self.ui_previews) |*previews| {
                                previews.setAtlas(
                                    loomis.ui.texture.idFromName(tileset.name),
                                    self.ui_atlas_version,
                                    texture.rgba,
                                    texture.width,
                                    texture.height,
                                    tileset.asset.tile_width,
                                    tileset.asset.tile_height,
                                    tileset.asset.margin,
                                    tileset.asset.spacing,
                                    tileset.asset.tileCount(),
                                ) catch {};
                            }
                            self.replaceOptionalName(&self.ui_atlas_key, k);
                        }
                    }
                }
            }
        } else {
            if (self.ui_previews) |*previews| previews.clearAtlas();
        }
    }

    fn addCameraNode(self: *Runtime) void {
        var id = Id.fromWords(0xED170002, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(0xED170002, self.next_node_id);
        }
        self.next_node_id += 1;
        const eye = [_]f32{ 8.0, 5.0, 10.0 };
        const target = [_]f32{ 0.0, 0.5, 0.0 };
        const up = [_]f32{ 0.0, 1.0, 0.0 };
        const background = [_]f32{ 0.045, 0.07, 0.11, 1.0 };
        var fields = [_]model.FieldValue{
            .{ .name = "eye", .value = .{ .bytes = std.mem.sliceAsBytes(&eye) } },
            .{ .name = "target", .value = .{ .bytes = std.mem.sliceAsBytes(&target) } },
            .{ .name = "up", .value = .{ .bytes = std.mem.sliceAsBytes(&up) } },
            .{ .name = "fov_degrees", .value = .{ .f32 = 50.0 } },
            .{ .name = "near", .value = .{ .f32 = 0.05 } },
            .{ .name = "far", .value = .{ .f32 = 200.0 } },
            .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
            .{ .name = "background", .value = .{ .bytes = std.mem.sliceAsBytes(&background) } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.Camera3D", .fields = &fields },
        };
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        const name = std.fmt.allocPrint(self.allocator, "Camera {d}", .{self.next_node_id}) catch return;
        defer self.allocator.free(name);
        const node = scene_document.SceneNode{
            .id = id,
            .parent = parent_id,
            .name = name,
            .kind = .camera3d,
            .components = &components,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("add camera failed: {s}", .{@errorName(err)});
            return;
        };
        self.active_camera_node_id = id;
        self.camera_manual_override = false;
        self.authored_camera_valid = false;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.setStatusFmt("Added camera {s}", .{name});
    }

    fn useSelectedCamera(self: *Runtime) void {
        const node = self.selectedNode() orelse {
            self.setStatus("Select a camera node first");
            return;
        };
        if (node.kind != .camera3d and node.kind != .camera2d) {
            self.setStatus("Selected node is not a camera");
            return;
        }
        self.active_camera_node_id = node.id;
        self.camera_manual_override = false;
        self.authored_camera_valid = false;
        self.ui_model_dirty = true;
        self.setStatusFmt("Active camera: {s}", .{node.name});
    }

    fn selectScript(self: *Runtime, index: i32) void {
        const count: i32 = @intCast(self.scripts.definitionCount());
        if (index < 0 or index >= count) return;
        if (self.code_editor) |*code_editor| {
            if (code_editor.open and code_editor.isDirty() and @as(usize, @intCast(index)) != code_editor.script_index) {
                self.setStatus("Code editor has unsaved changes (Save or Revert first)");
                return;
            }
            if (code_editor.open and @as(usize, @intCast(index)) != code_editor.script_index) {
                // Close stale editor when switching scripts.
                code_editor.deinit(self.allocator);
                self.code_editor = null;
            }
        }
        self.selected_script = @intCast(index);
        self.ui_model_dirty = true;
        if (self.scripts.definitionAt(self.selected_script)) |definition| {
            self.setStatusFmt("Script: {s}", .{definition.name});
        }
    }

    fn createScript(self: *Runtime, raw_name: []const u8) void {
        _ = self.createScriptWithSource(raw_name, null);
    }

    fn createScriptWithSource(self: *Runtime, raw_name: []const u8, source_override: ?[]const u8) bool {
        self.asset_catalog_dirty = true;
        const requested = std.mem.trim(u8, raw_name, " \t\r\n");
        const name = if (requested.len == 0) "new_script" else requested;
        for (name) |char| {
            if (!(std.ascii.isAlphanumeric(char) or char == '_' or char == '-')) {
                self.setStatus("Script name may use letters, numbers, _ and -");
                return false;
            }
        }
        if (self.scripts.definitionIndex(name) != null) {
            self.setStatusFmt("Script already exists: {s}", .{name});
            return false;
        }
        const path = std.fmt.allocPrint(self.allocator, "scripts/{s}.luau", .{name}) catch return false;
        defer self.allocator.free(path);
        const source = source_override orelse "-- Loomis Luau script\n\n";
        self.scripts.addDefinition(name, path, source) catch |err| {
            self.setStatusFmt("Script creation failed: {s}", .{@errorName(err)});
            return false;
        };
        self.scripts.validateAllDefinitions();
        const manifest_allocator = self.project.manifest.arena.allocator();
        const owned_name = manifest_allocator.dupe(u8, name) catch return false;
        const owned_path = manifest_allocator.dupe(u8, path) catch return false;
        self.project.manifest.scripts.append(manifest_allocator, .{ .name = owned_name, .path = owned_path }) catch return false;
        self.project.manifest_dirty = true;
        var created_file = false;
        if (comptime builtin.target.os.tag == .freestanding) {
            created_file = loomis_host_write_file(path.ptr, path.len, source.ptr, source.len) != 0;
        } else if (self.io) |io| {
            if (self.project.project_dir) |project_dir| {
                const full_path = std.fs.path.join(self.allocator, &.{ project_dir, path }) catch return true;
                defer self.allocator.free(full_path);
                if (std.fs.path.dirname(full_path)) |directory| {
                    std.Io.Dir.cwd().createDirPath(io, directory) catch |err| {
                        self.setStatusFmt("Script directory creation failed: {s}", .{@errorName(err)});
                        return true;
                    };
                }
                std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full_path, .data = source }) catch |err| {
                    self.setStatusFmt("Script file write failed: {s}", .{@errorName(err)});
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return true;
                };
                self.notifyFileWritten(path);
                created_file = true;
            }
        }
        self.selected_script = self.scripts.definitionCount() - 1;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        if (!created_file) {
            self.setStatusFmt("Created {s}; save the project to persist it", .{path});
        } else {
            self.setStatusFmt("Created script {s}", .{name});
        }
        return true;
    }

    pub fn reloadScriptSource(self: *Runtime, name: []const u8, source: []const u8) bool {
        self.asset_catalog_dirty = true;
        const ok = self.scripts.reloadScript(name, source);
        self.codeEditorAnalysisUpdateScript(name, source);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        if (ok) {
            self.setStatusFmt("Reloaded script {s}", .{name});
        } else {
            const index = self.scripts.definitionIndex(name);
            const diagnostic = if (index) |definition_index| blk: {
                const definition = self.scripts.definitionAt(definition_index) orelse break :blk "reload failed";
                break :blk if (definition.diagnostic.len != 0) definition.diagnostic else "reload failed";
            } else "unknown script";
            self.setStatusFmt("Script {s} failed: {s}", .{ name, diagnostic });
        }
        return ok;
    }

    fn reloadSelectedScript(self: *Runtime) void {
        const definition = self.scripts.definitionAt(self.selected_script) orelse {
            self.setStatus("No script selected");
            return;
        };
        const name = self.allocator.dupe(u8, definition.name) catch return;
        defer self.allocator.free(name);
        _ = self.reloadScriptByName(name);
    }

    fn reloadScriptByName(self: *Runtime, script_name: []const u8) bool {
        const definition_index = self.scripts.definitionIndex(script_name) orelse return false;
        const definition = self.scripts.definitionAt(definition_index) orelse return false;
        const name = self.allocator.dupe(u8, definition.name) catch return false;
        defer self.allocator.free(name);
        const path = self.allocator.dupe(u8, definition.path) catch return false;
        defer self.allocator.free(path);
        if (builtin.target.os.tag != .freestanding) {
            if (self.io) |io| {
                if (self.project.project_dir) |project_dir| {
                    const full_path = std.fs.path.join(self.allocator, &.{ project_dir, path }) catch return false;
                    defer self.allocator.free(full_path);
                    const source = std.Io.Dir.cwd().readFileAlloc(io, full_path, self.allocator, .limited(4 * 1024 * 1024)) catch |err| {
                        self.setStatusFmt("reload read failed: {s}", .{@errorName(err)});
                        return false;
                    };
                    defer self.allocator.free(source);
                    return self.reloadScriptSource(name, source);
                }
            }
        }
        const source = self.scripts.scriptSource(name) orelse "";
        return self.reloadScriptSource(name, source);
    }

    fn copyScriptPath(self: *Runtime, path: []const u8) bool {
        if (!self.initialized or path.len == 0) return false;
        self.writeClipboard(path);
        return true;
    }

    fn copySelectedScriptPath(self: *Runtime) void {
        const definition = self.scripts.definitionAt(self.selected_script) orelse {
            self.setStatus("No script selected");
            return;
        };
        if (self.copyScriptPath(definition.path)) {
            self.setStatusFmt("Copied script path: {s}", .{definition.path});
        } else {
            self.setStatusFmt("Script path: {s}", .{definition.path});
        }
    }

    fn codeEditorDiagnosticDisplayLineCount(self: *const Runtime, state: *const CodeEditorState) usize {
        if (state.analysis_checked) return @min(state.diagnostic_count, 4);
        const definition = self.scripts.definitionAt(state.script_index) orelse return 0;
        if (definition.diagnostic.len == 0) return 0;
        var count: usize = 0;
        var it = std.mem.splitScalar(u8, definition.diagnostic, '\n');
        while (it.next()) |line| {
            if (std.mem.trimEnd(u8, line, " \t\r").len == 0) continue;
            count += 1;
            if (count >= 4) break;
        }
        return @max(count, 1);
    }

    fn codeEditorVisibleLineCount(self: *const Runtime) usize {
        // The exclusive code screen contains only the surrounding safe area, panel chrome,
        // header/meta, diagnostics, and any virtual-keyboard inset reported through the safe
        // area. Reserve that fixed chrome and shrink the code viewport instead of letting the
        // keyboard cover the diagnostics/status line.
        const scale = @max(self.dp_ratio, 0.001);
        const logical_h: f32 = @floatFromInt(self.logicalViewportSize()[1]);
        const safe_top = @as(f32, @floatFromInt(self.safe_area_insets[1])) / scale;
        const safe_bottom = @as(f32, @floatFromInt(self.safe_area_insets[3])) / scale;
        const available_h = @max(logical_h - safe_top - safe_bottom, 0.0);
        var reserved: f32 = 140.0;
        if (self.code_editor) |*state| {
            if (state.open) {
                const diagnostic_lines = self.codeEditorDiagnosticDisplayLineCount(state);
                if (diagnostic_lines > 0) {
                    reserved += 20.0 + @as(f32, @floatFromInt(diagnostic_lines - 1)) * 16.0;
                }
            }
        }
        const area_h = @max(available_h - reserved, 0.0);
        const lines: usize = @intFromFloat(@floor(area_h / code_editor_line_height));
        return @max(lines, 1);
    }

    fn codeEditorSetBuffer(self: *Runtime, state: *CodeEditorState, source: []const u8) void {
        state.buffer.setText(source) catch {
            state.setStatus("Failed to load script into editor");
            return;
        };
        if (state.saved_snapshot.len != 0) self.allocator.free(state.saved_snapshot);
        state.saved_snapshot = self.allocator.dupe(u8, state.buffer.slice()) catch &.{};
        state.ensureCaretVisible(self.codeEditorVisibleLineCount());
    }

    fn openSelectedScriptInCodeEditor(self: *Runtime) void {
        const definition = self.scripts.definitionAt(self.selected_script) orelse {
            self.setStatus("No script selected");
            return;
        };
        if (self.code_editor) |*existing| {
            if (existing.open and existing.script_index == self.selected_script and std.mem.eql(u8, existing.name(), definition.name)) {
                // Already open on this script; just refresh status.
                existing.setStatus("Script editor already open");
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                return;
            }
            if (existing.isDirty()) {
                self.setStatus("Code editor has unsaved changes (Save or Revert first)");
                return;
            }
            existing.deinit(self.allocator);
            self.code_editor = null;
        }

        var state = CodeEditorState{
            .open = true,
            .script_index = self.selected_script,
            .buffer = editor.code_editor.CodeBuffer.init(self.allocator),
        };
        const name_len = @min(definition.name.len, state.script_name.len);
        @memcpy(state.script_name[0..name_len], definition.name[0..name_len]);
        state.script_name_len = name_len;
        const path_len = @min(definition.path.len, state.script_path.len);
        @memcpy(state.script_path[0..path_len], definition.path[0..path_len]);
        state.script_path_len = path_len;

        // Prefer the live in-memory source (includes unsaved reloads); on native also try disk.
        var loaded_from_disk = false;
        if (builtin.target.os.tag != .freestanding) {
            if (self.io) |io| {
                if (self.project.project_dir) |project_dir| {
                    const full_path = std.fs.path.join(self.allocator, &.{ project_dir, definition.path }) catch null;
                    if (full_path) |full| {
                        defer self.allocator.free(full);
                        if (std.Io.Dir.cwd().readFileAlloc(io, full, self.allocator, .limited(4 * 1024 * 1024)) catch null) |source| {
                            defer self.allocator.free(source);
                            self.codeEditorSetBuffer(&state, source);
                            loaded_from_disk = true;
                        }
                    }
                }
            }
        }
        if (!loaded_from_disk) {
            const source = self.scripts.scriptSource(definition.name) orelse definition.source;
            self.codeEditorSetBuffer(&state, source);
        }
        state.setStatus(if (loaded_from_disk) "Loaded from disk" else "Loaded script");
        self.code_editor = state;
        self.requestTextInputShow();
        self.closeCommandPalette();
        self.closeShortcuts();
        self.closeAssetPicker();
        self.closeDataPicker();
        self.tree_drag = null;
        self.asset_drag = null;
        self.panel_drag = null;
        self.gizmo_drag = null;
        self.camera_drag = null;
        self.camera_2d_pan = null;
        self.box_select = null;
        self.level_point_drag = null;
        self.stroke = null;
        self.touch_camera_orbit_active = false;
        self.clearExclusiveShellInput();
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Editing script {s}", .{definition.name});
    }

    fn closeCodeEditor(self: *Runtime, force: bool) void {
        if (self.code_editor) |*state| {
            if (!force and state.isDirty()) {
                state.setStatus("Unsaved changes: Save or Revert before closing");
                self.setStatus("Code editor has unsaved changes");
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                return;
            }
            state.deinit(self.allocator);
            self.code_editor = null;
            self.clearExclusiveShellInput();
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            self.setStatus("Code editor closed");
        }
    }

    fn revertCodeEditor(self: *Runtime) bool {
        var state = if (self.code_editor) |*value| value else {
            self.setStatus("No code editor open");
            return false;
        };
        const snapshot = self.allocator.dupe(u8, state.saved_snapshot) catch return false;
        defer self.allocator.free(snapshot);
        state.buffer.setText(snapshot) catch return false;
        state.completion_visible = false;
        state.completion_pending = false;
        state.ensureCaretVisible(self.codeEditorVisibleLineCount());
        state.setStatus("Reverted changes");
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus("Reverted script edits");
        return true;
    }

    fn syncCodeEditorAfterReload(self: *Runtime, script_name: []const u8) void {
        const state = if (self.code_editor) |*value| value else return;
        if (!state.open) return;
        if (!std.mem.eql(u8, state.name(), script_name)) return;
        // If the editor was saved (clean), keep buffer in sync with the latest definition source.
        if (state.isDirty()) return;
        if (self.scripts.scriptSource(script_name)) |source| {
            if (!std.mem.eql(u8, source, state.buffer.slice())) {
                state.buffer.setText(source) catch return;
                if (state.saved_snapshot.len != 0) self.allocator.free(state.saved_snapshot);
                state.saved_snapshot = self.allocator.dupe(u8, state.buffer.slice()) catch &.{};
            }
        }
    }

    fn saveCodeEditor(self: *Runtime) bool {
        var state = if (self.code_editor) |*value| value else {
            self.setStatus("No code editor open");
            return false;
        };
        const definition = self.scripts.definitionAt(state.script_index) orelse {
            state.setStatus("Script no longer exists");
            self.setStatus("Script no longer exists");
            return false;
        };
        if (!std.mem.eql(u8, definition.name, state.name())) {
            // Script list changed; try to re-resolve by name.
            if (self.scripts.definitionIndex(state.name())) |index| {
                state.script_index = index;
            } else {
                state.setStatus("Script no longer exists");
                self.setStatus("Script no longer exists");
                return false;
            }
        }
        const name = self.allocator.dupe(u8, state.name()) catch return false;
        defer self.allocator.free(name);
        const source = self.allocator.dupe(u8, state.buffer.slice()) catch return false;
        defer self.allocator.free(source);
        const path = self.allocator.dupe(u8, state.path()) catch return false;
        defer self.allocator.free(path);

        var wrote_file = false;
        if (comptime builtin.target.os.tag == .freestanding) {
            wrote_file = loomis_host_write_file(path.ptr, path.len, source.ptr, source.len) != 0;
        } else if (self.io) |io| {
            if (self.project.project_dir) |project_dir| {
                const full_path = std.fs.path.join(self.allocator, &.{ project_dir, path }) catch return false;
                defer self.allocator.free(full_path);
                if (std.fs.path.dirname(full_path)) |directory| {
                    std.Io.Dir.cwd().createDirPath(io, directory) catch {};
                }
                std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full_path, .data = source }) catch |err| {
                    state.setStatus("File write failed");
                    self.setStatusFmt("Script save failed: {s}", .{@errorName(err)});
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return false;
                };
                self.notifyFileWritten(path);
                wrote_file = true;
            }
        }

        const ok = self.reloadScriptSource(name, source);
        // reloadScriptSource sets status; refine it for the editor.
        if (state.saved_snapshot.len != 0) self.allocator.free(state.saved_snapshot);
        state.saved_snapshot = self.allocator.dupe(u8, state.buffer.slice()) catch &.{};
        if (ok) {
            state.setStatus(if (wrote_file) "Saved and reloaded" else "Reloaded (file not written)");
            if (wrote_file) {
                // Persist manifest changes? script source is file-based; no manifest change needed.
            }
        } else {
            const def = self.scripts.definitionAt(state.script_index);
            const diag = if (def) |d| (if (d.diagnostic.len > 0) d.diagnostic else "compile error") else "compile error";
            state.setStatus(if (wrote_file) "Saved file, but Luau compile failed" else "Luau compile failed");
            self.setStatusFmt("Script {s}: {s}", .{ name, diag });
        }
        self.syncCodeEditorAfterReload(name);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return true;
    }

    fn codeEditorGotoError(self: *Runtime) void {
        const state = if (self.code_editor) |*value| value else return;
        const def = self.scripts.definitionAt(state.script_index) orelse return;
        const line = editor.code_editor.diagnosticLine(def.diagnostic) orelse return;
        if (line == 0) return;
        state.buffer.setCaretLineColumn(line - 1, 0);
        state.ensureCaretVisible(self.codeEditorVisibleLineCount());
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn codeEditorPointToLineCol(self: *Runtime, state: *CodeEditorState, x: f32, y: f32) ?struct { line: usize, column: usize } {
        // Shell layout rects and font measurements are in logical pixels; pointer
        // coordinates are physical pixels. Convert the tap into logical space before
        // comparing it with measured text widths.
        const shell = if (self.editor_shell) |*value| value else return null;
        const rect = shell.debugRect("code-editor-area") orelse return null;
        const scale = @max(self.dp_ratio, 0.001);
        const logical_x = x / scale;
        const logical_y = y / scale;
        if (logical_x < rect.x or logical_x > rect.x + rect.width or logical_y < rect.y or logical_y > rect.y + rect.height) return null;
        const line_h = 20.0;
        const gutter_w = 46.0;
        const top_pad = 4.0;
        const local_y = logical_y - rect.y - top_pad;
        const local_x = logical_x - rect.x - gutter_w;
        const raw_line_f = @max(state.buffer.scroll_line, 0) + @max(local_y, 0) / line_h;
        const raw_line: usize = if (raw_line_f > 0) @intFromFloat(@floor(raw_line_f)) else 0;
        const total = state.buffer.lineCount();
        if (raw_line >= total) {
            return .{ .line = if (total == 0) 0 else total - 1, .column = state.buffer.lineSlice(if (total == 0) 0 else total - 1).len };
        }
        const line_index = raw_line;
        const line_text = state.buffer.lineSlice(line_index);
        const target_x = @max(local_x, 0);
        // Find byte column whose rendered width is closest to target_x.
        var best_col: usize = 0;
        var best_dist: f32 = std.math.inf(f32);
        var index: usize = 0;
        while (index <= line_text.len) {
            // advance to a UTF-8 boundary
            var boundary = index;
            while (boundary < line_text.len and (line_text[boundary] & 0xC0) == 0x80) boundary += 1;
            // Code editor span text is created with pixel size 13 and is scaled by the
            // global font scale, so measure widths at the scaled size.
            const width = self.ui_fonts.rangeWidth(0, 13.0 * self.font_scale, line_text[0..boundary]);
            const dist = @abs(width - target_x);
            if (dist < best_dist) {
                best_dist = dist;
                best_col = boundary;
            }
            if (boundary >= line_text.len) break;
            // next boundary
            var next = boundary + 1;
            while (next < line_text.len and (line_text[next] & 0xC0) == 0x80) next += 1;
            index = next;
        }
        return .{ .line = line_index, .column = best_col };
    }

    fn codeEditorAnalysisDestroy(self: *Runtime) void {
        if (self.analysis_session == 0) return;
        loomis_analysis_destroy(self.analysis_session);
        self.analysis_session = 0;
    }

    fn codeEditorAnalysisSetSpecifiers(self: *Runtime, name: []const u8) void {
        if (self.analysis_session == 0 or name.len == 0) return;
        const session = self.analysis_session;
        _ = loomis_analysis_set_specifier(session, name.ptr, @intCast(name.len), name.ptr, @intCast(name.len));
        var buffer: [192]u8 = undefined;
        const forms = [_][]const u8{
            "./",
            "",
        };
        for (forms) |prefix| {
            const dotted = std.fmt.bufPrint(&buffer, "{s}{s}", .{ prefix, name }) catch continue;
            _ = loomis_analysis_set_specifier(session, dotted.ptr, @intCast(dotted.len), name.ptr, @intCast(name.len));
        }
        var buffer_luau: [192]u8 = undefined;
        for (forms) |prefix| {
            const dotted = std.fmt.bufPrint(&buffer_luau, "{s}{s}.luau", .{ prefix, name }) catch continue;
            _ = loomis_analysis_set_specifier(session, dotted.ptr, @intCast(dotted.len), name.ptr, @intCast(name.len));
        }
    }

    fn codeEditorAnalysisEnsureSession(self: *Runtime, state: *CodeEditorState) bool {
        if (self.analysis_session != 0) return true;
        if (!state.analysis_available) return false;
        const definitions = loomis.scripting.typings.analysis_definitions;
        self.analysis_session = loomis_analysis_create(definitions.ptr, @intCast(definitions.len));
        if (self.analysis_session == 0) {
            state.analysis_available = false;
            return false;
        }
        const count = self.scripts.definitionCount();
        for (0..count) |index| {
            const definition = self.scripts.definitionAt(index) orelse continue;
            if (definition.name.len == 0) continue;
            _ = loomis_analysis_set_source(
                self.analysis_session,
                definition.name.ptr,
                @intCast(definition.name.len),
                definition.source.ptr,
                @intCast(definition.source.len),
            );
            self.codeEditorAnalysisSetSpecifiers(definition.name);
        }
        return true;
    }

    fn codeEditorAnalysisUpdateScript(self: *Runtime, name: []const u8, source: []const u8) void {
        if (self.analysis_session == 0 or name.len == 0) return;
        _ = loomis_analysis_set_source(
            self.analysis_session,
            name.ptr,
            @intCast(name.len),
            source.ptr,
            @intCast(source.len),
        );
    }

    fn codeEditorAnalysisSetActiveSource(self: *Runtime, state: *CodeEditorState) bool {
        if (!self.codeEditorAnalysisEnsureSession(state)) return false;
        const name = state.name();
        if (name.len == 0) return false;
        const source = state.buffer.slice();
        _ = loomis_analysis_set_source(
            self.analysis_session,
            name.ptr,
            @intCast(name.len),
            source.ptr,
            @intCast(source.len),
        );
        return true;
    }

    fn codeEditorRunCheck(self: *Runtime, state: *CodeEditorState) void {
        state.analysis_dirty = false;
        if (!self.codeEditorAnalysisSetActiveSource(state)) return;
        const name = state.name();
        const pointer = loomis_analysis_check(self.analysis_session, name.ptr, @intCast(name.len));
        if (pointer) |result_ptr| {
            defer loomis_analysis_free(result_ptr);
            self.codeEditorParseDiagnostics(state, std.mem.span(result_ptr));
        }
        state.analysis_checked = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn codeEditorParseDiagnostics(self: *Runtime, state: *CodeEditorState, json: []const u8) void {
        _ = self;
        var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena_state.deinit();
        const root = std.json.parseFromSliceLeaky(std.json.Value, arena_state.allocator(), json, .{ .allocate = .alloc_always }) catch return;
        if (root != .object) return;
        if (root.object.get("error") != null) return;
        const diagnostics_value = root.object.get("diagnostics") orelse return;
        if (diagnostics_value != .array) return;
        state.diagnostic_count = 0;
        for (diagnostics_value.array.items) |item| {
            if (state.diagnostic_count >= code_editor_max_diagnostics) break;
            if (item != .object) continue;
            const object = item.object;
            var diagnostic = CodeDiagnostic{};
            diagnostic.line = analysisJsonUsize(object.get("line") orelse continue) orelse continue;
            diagnostic.column = analysisJsonUsize(object.get("column") orelse continue) orelse 0;
            diagnostic.end_line = analysisJsonUsize(object.get("endLine") orelse continue) orelse diagnostic.line;
            diagnostic.end_column = analysisJsonUsize(object.get("endColumn") orelse continue) orelse diagnostic.column;
            const message = analysisJsonString(object.get("message") orelse continue) orelse "";
            diagnostic.message_len = analysisCopyText(&diagnostic.message, message);
            state.diagnostics[state.diagnostic_count] = diagnostic;
            state.diagnostic_count += 1;
        }
    }

    /// Return the byte column where a member completion replacement starts when the caret is
    /// directly after `variable.` or `variable.prefix`. Completion is intentionally only
    /// triggered in member-access context so normal typing never opens a popup.
    fn codeEditorCompletionBase(self: *const Runtime, state: *const CodeEditorState) ?usize {
        _ = self;
        const caret = state.buffer.caretPosition();
        const line_text = state.buffer.lineSlice(caret.line);
        const column = @min(caret.column, line_text.len);
        var base = column;
        while (base > 0) {
            const byte = line_text[base - 1];
            if (!(byte == '_' or std.ascii.isAlphanumeric(byte))) break;
            base -= 1;
        }
        if (base == 0 or line_text[base - 1] != '.') return null;
        const dot_index = base - 1;
        var quote: u8 = 0;
        var escaped = false;
        var scan: usize = 0;
        while (scan < dot_index) : (scan += 1) {
            const byte = line_text[scan];
            if (quote != 0) {
                if (escaped) {
                    escaped = false;
                } else if (byte == '\\') {
                    escaped = true;
                } else if (byte == quote) {
                    quote = 0;
                }
                continue;
            }
            if (byte == '"' or byte == '\'') {
                quote = byte;
            } else if (byte == '-' and scan + 1 < dot_index and line_text[scan + 1] == '-') {
                return null;
            }
        }
        if (quote != 0) return null;
        var anchor = dot_index;
        while (anchor > 0 and (line_text[anchor - 1] == ' ' or line_text[anchor - 1] == '\t')) anchor -= 1;
        if (anchor == 0) return null;
        const previous = line_text[anchor - 1];
        if (previous == ')' or previous == ']' or previous == '}') return base;
        if (!(previous == '_' or std.ascii.isAlphanumeric(previous))) return null;
        var token_start = anchor;
        while (token_start > 0) {
            const byte = line_text[token_start - 1];
            if (!(byte == '_' or std.ascii.isAlphanumeric(byte))) break;
            token_start -= 1;
        }
        const token = line_text[token_start..anchor];
        if (token.len == 0) return null;
        if (std.ascii.isDigit(token[0])) {
            var all_digits = true;
            for (token) |byte| {
                if (!std.ascii.isDigit(byte)) {
                    all_digits = false;
                    break;
                }
            }
            if (all_digits) return null;
        }
        return base;
    }

    fn codeEditorShouldTriggerCompletion(self: *const Runtime, state: *const CodeEditorState) bool {
        return self.codeEditorCompletionBase(state) != null;
    }

    fn codeEditorRunCompletion(self: *Runtime, state: *CodeEditorState) void {
        state.completion_pending = false;
        if (!self.codeEditorShouldTriggerCompletion(state)) {
            state.completion_visible = false;
            return;
        }
        if (!self.codeEditorAnalysisSetActiveSource(state)) return;
        const caret = state.buffer.caretPosition();
        const line_text = state.buffer.lineSlice(caret.line);
        const column = @min(caret.column, line_text.len);
        const name = state.name();
        const pointer = loomis_analysis_complete(
            self.analysis_session,
            name.ptr,
            @intCast(name.len),
            @intCast(caret.line),
            @intCast(column),
        );
        const base = self.codeEditorCompletionBase(state) orelse column;
        state.completion_base_col = base;
        state.completion_count = 0;
        state.completion_selected = 0;
        state.completion_window_start = 0;
        state.completion_visible = false;
        if (pointer) |result_ptr| {
            defer loomis_analysis_free(result_ptr);
            self.codeEditorParseCompletions(state, std.mem.span(result_ptr), line_text[base..column]);
        }
        if (state.completion_count > 0) {
            state.completion_visible = true;
            state.follow_caret = true;
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn codeEditorParseCompletions(self: *Runtime, state: *CodeEditorState, json: []const u8, prefix: []const u8) void {
        _ = self;
        var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena_state.deinit();
        const root = std.json.parseFromSliceLeaky(std.json.Value, arena_state.allocator(), json, .{ .allocate = .alloc_always }) catch return;
        if (root != .object) return;
        if (root.object.get("error") != null) return;
        const items_value = root.object.get("items") orelse return;
        if (items_value != .array) return;
        for (items_value.array.items) |value| {
            if (state.completion_count >= code_editor_max_completions) break;
            if (value != .object) continue;
            const object = value.object;
            var item = CodeCompletionItem{};
            const label = analysisJsonString(object.get("label") orelse continue) orelse continue;
            if (label.len == 0) continue;
            if (prefix.len > 0 and !std.mem.startsWith(u8, label, prefix)) continue;
            item.label_len = analysisCopyText(&item.label, label);
            if (object.get("kind")) |kind_value| {
                if (analysisJsonString(kind_value)) |kind| item.kind_len = analysisCopyText(&item.kind, kind);
            }
            if (object.get("detail")) |detail_value| {
                if (analysisJsonString(detail_value)) |detail| item.detail_len = analysisCopyText(&item.detail, detail);
            }
            if (object.get("insertText")) |insert_value| {
                if (analysisJsonString(insert_value)) |insert| item.insert_text_len = analysisCopyText(&item.insert_text, insert);
            }
            if (object.get("deprecated")) |deprecated_value| item.deprecated = analysisJsonBool(deprecated_value);
            if (object.get("replaceDotWithColon")) |replace_value| item.replace_dot_with_colon = analysisJsonBool(replace_value);
            if (object.get("parentheses")) |parens_value| {
                if (analysisJsonString(parens_value)) |parens| {
                    if (std.mem.eql(u8, parens, "cursorAfter")) item.parentheses = 1 else if (std.mem.eql(u8, parens, "cursorInside")) item.parentheses = 2;
                }
            }
            state.completion_items[state.completion_count] = item;
            state.completion_count += 1;
        }
    }

    fn codeEditorAnalysisBusy(self: *const Runtime) bool {
        if (self.code_editor) |*state| {
            if (state.open and state.analysis_available and (state.analysis_dirty or state.completion_pending)) return true;
        }
        return false;
    }

    fn codeEditorUpdate(self: *Runtime, dt: f32) void {
        if (!std.math.isFinite(dt) or dt < 0) return;
        const state = if (self.code_editor) |*value| value else return;
        if (!state.open) return;
        if (dt > 0) state.clock += dt;

        if (!state.analysis_has_revision or state.buffer.revision != state.analysis_last_revision) {
            state.analysis_has_revision = true;
            state.analysis_last_revision = state.buffer.revision;
            state.diagnostic_count = 0;
            state.analysis_checked = false;
            const completion_context = self.codeEditorCompletionBase(state) != null;
            if (!completion_context) {
                state.completion_visible = false;
                state.completion_pending = false;
            }
            if (state.analysis_available) {
                state.analysis_dirty = true;
                state.analysis_timer = code_editor_analysis_debounce;
                if (completion_context) {
                    state.completion_pending = true;
                    state.completion_timer = code_editor_completion_debounce;
                }
            }
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
        if (dt > 0) {
            if (state.analysis_dirty) {
                state.analysis_timer -= dt;
                if (state.analysis_timer <= 0) self.codeEditorRunCheck(state);
            }
            if (state.completion_pending) {
                state.completion_timer -= dt;
                if (state.completion_timer <= 0) self.codeEditorRunCompletion(state);
            }
        }

        if (!state.scroll_fling.isActive()) return;
        state.visible_lines = self.codeEditorVisibleLineCount();
        const max_scroll: f32 = @floatFromInt(state.buffer.maxScroll(state.visible_lines));
        var position_px = state.buffer.scroll_line * code_editor_line_height;
        const extent_px = max_scroll * code_editor_line_height;
        state.scroll_fling.step(dt, &position_px, extent_px);
        const next_line = std.math.clamp(position_px / code_editor_line_height, 0, max_scroll);
        if (next_line != state.buffer.scroll_line) {
            state.buffer.scroll_line = next_line;
            state.follow_caret = false;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
        if (!state.scroll_fling.isActive()) state.scroll_fling = .{};
    }

    fn codeEditorMoveCompletion(self: *Runtime, state: *CodeEditorState, delta: isize) void {
        if (state.completion_count == 0) return;
        var next: isize = @as(isize, @intCast(state.completion_selected)) + delta;
        const count: isize = @intCast(state.completion_count);
        if (next < 0) next = count - 1;
        if (next >= count) next = 0;
        state.completion_selected = @intCast(next);
        if (state.completion_selected < state.completion_window_start) {
            state.completion_window_start = state.completion_selected;
        } else if (state.completion_selected >= state.completion_window_start + code_editor_visible_completions) {
            state.completion_window_start = state.completion_selected - code_editor_visible_completions + 1;
        }
        state.completion_visible = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn codeEditorAcceptCompletion(self: *Runtime, state: *CodeEditorState) void {
        if (!state.completion_visible or state.completion_count == 0) return;
        if (state.completion_selected >= state.completion_count) state.completion_selected = state.completion_count - 1;
        const item = &state.completion_items[state.completion_selected];
        const caret = state.buffer.caretPosition();
        const line_text = state.buffer.lineSlice(caret.line);
        const caret_column = @min(caret.column, line_text.len);
        var start_column = @min(state.completion_base_col, caret_column);
        var prefix: []const u8 = "";
        if (item.replace_dot_with_colon and start_column > 0 and line_text[start_column - 1] == '.') {
            start_column -= 1;
            prefix = ":";
        }
        var insert_buffer: [192]u8 = undefined;
        var insert_len: usize = 0;
        if (prefix.len + item.insertSlice().len + 2 <= insert_buffer.len) {
            @memcpy(insert_buffer[insert_len..][0..prefix.len], prefix);
            insert_len += prefix.len;
            const text = item.insertSlice();
            @memcpy(insert_buffer[insert_len..][0..text.len], text);
            insert_len += text.len;
            if (item.parentheses != 0) {
                insert_buffer[insert_len] = '(';
                insert_buffer[insert_len + 1] = ')';
                insert_len += 2;
            }
            const line_start = state.buffer.lineStart(caret.line);
            state.buffer.replaceRange(
                line_start + start_column,
                line_start + caret_column,
                insert_buffer[0..insert_len],
            ) catch return;
            if (item.parentheses == 2) state.buffer.caret -|= 1;
            state.ensureCaretVisible(state.visible_lines);
        }
        state.completion_visible = false;
        state.completion_pending = false;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn codeEditorLaunchFling(self: *Runtime, state: *CodeEditorState, x: f32, y: f32) void {
        const scale = @max(self.dp_ratio, 0.001);
        const velocity = state.velocity.estimateScrollVelocity(state.currentEventTime(), x / scale, y / scale);
        state.visible_lines = self.codeEditorVisibleLineCount();
        const max_scroll: f32 = @floatFromInt(state.buffer.maxScroll(state.visible_lines));
        var vy = velocity[1];
        if (vy > 0 and state.buffer.scroll_line >= max_scroll - 0.001) vy = 0;
        if (vy < 0 and state.buffer.scroll_line <= 0.001) vy = 0;
        state.scroll_fling = loomis.ui.input.AxisFling.launch(vy);
        if (state.scroll_fling.isActive()) {
            state.follow_caret = false;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
    }

    fn codeEditorHandlePointerDown(self: *Runtime, x: f32, y: f32, button: c_int, pointer_id: c_int, touch: bool) bool {
        const state = if (self.code_editor) |*value| value else return false;
        if (!state.open) return false;
        state.stopScroll();
        if (state.completion_visible) {
            if (self.editor_shell) |*shell| {
                const point = self.shellPointerCoords(x, y);
                const visible_count = @min(state.completion_count -| state.completion_window_start, code_editor_visible_completions);
                for (0..visible_count) |row_index| {
                    var key_buffer: [48]u8 = undefined;
                    const key = std.fmt.bufPrint(&key_buffer, "code-completion-{d}", .{row_index}) catch continue;
                    const rect = shell.debugRect(key) orelse continue;
                    if (point[0] >= rect.x and point[0] <= rect.x + rect.width and
                        point[1] >= rect.y and point[1] <= rect.y + rect.height)
                    {
                        state.completion_selected = state.completion_window_start + row_index;
                        self.codeEditorAcceptCompletion(state);
                        return true;
                    }
                }
            }
            state.completion_visible = false;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
        // Let shell handle buttons (Save/Revert/Close/Go to line).
        if (self.editor_shell) |*shell| {
            const point = self.shellPointerCoords(x, y);
            const consumed = if (touch)
                shell.pointerDownTouchId(point[0], point[1], button, pointer_id)
            else
                shell.pointerDownId(point[0], point[1], button, pointer_id);
            self.processShellActions();
            if (consumed) {
                // A UI control was clicked.
                state.pointer_down = false;
                state.pointer_dragging = false;
                state.pointer_touch = false;
                self.redraw_requested = true;
                return true;
            }
        }
        // If tap is inside code area, start potential tap/drag.
        if (self.debugUiRect("code-editor-area")) |rect| {
            const rx: f32 = @floatFromInt(rect[0]);
            const ry: f32 = @floatFromInt(rect[1]);
            const rw: f32 = @floatFromInt(rect[2]);
            const rh: f32 = @floatFromInt(rect[3]);
            if (x >= rx and x <= rx + rw and y >= ry and y <= ry + rh) {
                const scale = @max(self.dp_ratio, 0.001);
                state.visible_lines = self.codeEditorVisibleLineCount();
                state.pointer_down = true;
                state.pointer_dragging = false;
                state.pointer_touch = touch;
                state.pointer_id = pointer_id;
                state.pointer_start_x = x;
                state.pointer_start_y = y;
                state.pointer_last_y = y;
                state.scroll_start_line = state.buffer.scroll_line;
                state.velocity.clear();
                state.velocity.record(state.currentEventTime(), x / scale, y / scale);
                self.redraw_requested = true;
                return true;
            }
        }
        // Click outside code area but inside overlay: consume to keep modal.
        state.pointer_down = false;
        state.pointer_dragging = false;
        state.pointer_touch = false;
        self.redraw_requested = true;
        return true;
    }

    fn codeEditorHandlePointerMove(self: *Runtime, x: f32, y: f32, pointer_id: c_int) bool {
        const state = if (self.code_editor) |*value| value else return false;
        if (!state.open) return false;
        const local_drag = state.pointer_down and pointer_id == state.pointer_id;
        if (!local_drag) {
            if (self.editor_shell) |*shell| {
                const point = self.shellPointerCoords(x, y);
                _ = shell.pointerMoveId(point[0], point[1], pointer_id);
                self.processShellActions();
            }
            return true;
        }
        const scale = @max(self.dp_ratio, 0.001);
        state.velocity.record(state.currentEventTime(), x / scale, y / scale);
        const dy = y - state.pointer_start_y;
        const threshold = @max(6.0 * self.dp_ratio, 4.0);
        if (!state.pointer_dragging and @abs(dy) > threshold) {
            state.pointer_dragging = true;
        }
        if (state.pointer_dragging) {
            const line_h = code_editor_line_height * scale;
            const delta_lines = -dy / line_h;
            const before = state.buffer.scroll_line;
            state.buffer.setScrollLine(state.scroll_start_line + delta_lines, state.visible_lines);
            state.follow_caret = false;
            state.pointer_last_y = y;
            if (state.buffer.scroll_line != before) {
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            }
        }
        return true;
    }

    fn codeEditorHandlePointerUp(self: *Runtime, x: f32, y: f32, button: c_int, pointer_id: c_int) bool {
        const state = if (self.code_editor) |*value| value else return false;
        if (!state.open) return false;
        if (self.editor_shell) |*shell| {
            const point = self.shellPointerCoords(x, y);
            _ = shell.pointerUpId(point[0], point[1], button, pointer_id);
            self.processShellActions();
        }
        if (state.pointer_down and pointer_id == state.pointer_id) {
            const scale = @max(self.dp_ratio, 0.001);
            state.velocity.record(state.currentEventTime(), x / scale, y / scale);
            if (!state.pointer_dragging) {
                // Tap: place caret and re-request the soft keyboard (it may have been hidden
                // by the platform back button while this editor stayed open).
                self.requestTextInputShow();
                if (self.codeEditorPointToLineCol(state, x, y)) |pos| {
                    state.buffer.setCaretLineColumn(pos.line, pos.column);
                    state.ensureCaretVisible(state.visible_lines);
                    self.ui_model_dirty = true;
                }
            } else if (state.pointer_touch) {
                self.codeEditorLaunchFling(state, x, y);
            }
            state.pointer_down = false;
            state.pointer_dragging = false;
            state.pointer_touch = false;
            state.velocity.clear();
        }
        self.redraw_requested = true;
        return true;
    }

    fn launchExternalEditor(self: *Runtime, io: std.Io, full_path: []const u8, relative_path: []const u8) void {
        const template = self.external_editor orelse "xdg-open";
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const allocator = arena.allocator();
        var args = tokenizeCommand(allocator, template) catch |err| {
            self.setStatusFmt("external editor config invalid: {s}", .{@errorName(err)});
            return;
        };
        if (args.items.len == 0) {
            self.setStatus("external editor command is empty");
            return;
        }
        var substituted = false;
        for (args.items, 0..) |argument, index| {
            if (std.mem.indexOf(u8, argument, "{path}") != null) {
                args.items[index] = replacePathPlaceholder(allocator, argument, full_path) catch |err| {
                    self.setStatusFmt("external editor argument failed: {s}", .{@errorName(err)});
                    return;
                };
                substituted = true;
            }
        }
        if (!substituted) args.append(allocator, full_path) catch |err| {
            self.setStatusFmt("external editor argument failed: {s}", .{@errorName(err)});
            return;
        };
        const command_name = args.items[0];
        var child = std.process.spawn(io, .{
            .argv = args.items,
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch |err| {
            self.setStatusFmt("external editor '{s}' launch failed: {s}", .{ command_name, @errorName(err) });
            return;
        };
        const term = child.wait(io) catch |err| {
            self.setStatusFmt("external editor '{s}' wait failed: {s}", .{ command_name, @errorName(err) });
            return;
        };
        if (!term.success()) {
            switch (term) {
                .exited => |code| self.setStatusFmt("external editor '{s}' exited with code {d}", .{ command_name, code }),
                .signal => |signal| self.setStatusFmt("external editor '{s}' terminated by signal {d}", .{ command_name, @as(u32, @backingInt(signal)) }),
                else => self.setStatusFmt("external editor '{s}' did not exit normally", .{command_name}),
            }
            return;
        }
        self.setStatusFmt("Opened {s} with {s}", .{ relative_path, command_name });
    }

    fn openSelectedScriptInIde(self: *Runtime) void {
        const definition = self.scripts.definitionAt(self.selected_script) orelse {
            self.setStatus("No script selected");
            return;
        };
        if (builtin.target.os.tag != .freestanding) {
            if (self.process_io orelse self.io) |io| {
                if (self.project.project_dir) |project_dir| {
                    const full_path = std.fs.path.join(self.allocator, &.{ project_dir, definition.path }) catch return;
                    defer self.allocator.free(full_path);
                    self.launchExternalEditor(io, full_path, definition.path);
                    return;
                }
            }
            if (self.copyScriptPath(definition.path)) {
                self.setStatusFmt("Copied script path (no project folder): {s}", .{definition.path});
            } else {
                self.setStatusFmt("No project folder for script: {s}", .{definition.path});
            }
            return;
        }
        if (self.copyScriptPath(definition.path)) {
            self.setStatusFmt("Copied script path for external IDE: {s}", .{definition.path});
        } else {
            self.setStatusFmt("Script path: {s}", .{definition.path});
        }
    }

    fn generateTypings(self: *Runtime) void {
        var declarations: std.ArrayList(*const behavior_schema.Declaration) = .empty;
        defer declarations.deinit(self.allocator);
        for (self.scripts.definitions.items) |*definition| {
            if (!definition.valid) continue;
            const owned = definition.declaration orelse continue;
            declarations.append(self.allocator, &owned.decl) catch {
                self.setStatus("typings generate failed: out of memory");
                return;
            };
        }
        const bytes = loomis.scripting.typings.generateFor(self.allocator, declarations.items) catch |err| {
            self.setStatusFmt("typings generate failed: {s}", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(bytes);
        if (builtin.target.os.tag != .freestanding) {
            if (self.io) |io| {
                if (self.project.project_dir) |project_dir| {
                    const directory = std.fs.path.join(self.allocator, &.{ project_dir, ".loomis", "generated" }) catch return;
                    defer self.allocator.free(directory);
                    std.Io.Dir.cwd().createDirPath(io, directory) catch |err| {
                        self.setStatusFmt("typings directory failed: {s}", .{@errorName(err)});
                        return;
                    };
                    const output = std.fs.path.join(self.allocator, &.{ directory, "loomis.d.luau" }) catch return;
                    defer self.allocator.free(output);
                    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = bytes }) catch |err| {
                        self.setStatusFmt("typings write failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.notifyFileWritten(".loomis/generated/loomis.d.luau");
                    self.setTypingStatusFmt("Generated {d} bytes -> .loomis/generated/loomis.d.luau", .{bytes.len});
                    self.setStatusFmt("Generated typings ({d} bytes)", .{bytes.len});
                    return;
                }
            }
        }
        if (comptime builtin.target.os.tag == .freestanding) {
            const typings_path = ".loomis/generated/loomis.d.luau";
            const mode = loomis_host_write_file(typings_path.ptr, typings_path.len, bytes.ptr, bytes.len);
            if (mode != 0) {
                self.setTypingStatusFmt("Generated {d} bytes -> {s}", .{ bytes.len, typings_path });
                if (mode == 2) {
                    self.setStatusFmt("Generated typings ({d} bytes) — saving to browser storage", .{bytes.len});
                } else {
                    self.setStatusFmt("Generated typings ({d} bytes) — saving to project folder", .{bytes.len});
                }
                return;
            }
        }
        self.setTypingStatusFmt("Generated {d} bytes (browser preview)", .{bytes.len});
        self.setStatusFmt("Generated typings ({d} bytes)", .{bytes.len});
    }

    fn setTypingStatusFmt(self: *Runtime, comptime fmt: []const u8, args: anytype) void {
        const message = std.fmt.bufPrint(&self.typing_status, fmt, args) catch self.typing_status[0..];
        self.typing_status_len = message.len;
        self.ui_model_dirty = true;
    }

    fn addCube(self: *Runtime) void {
        var id = Id.fromWords(0xED170001, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(0xED170001, self.next_node_id);
        }
        self.next_node_id += 1;

        const tint = [4]f32{ 0.9, 0.72, 0.32, 1.0 };
        const tint_bytes = std.mem.sliceAsBytes(&tint);
        var fields = [_]model.FieldValue{
            .{ .name = "mesh", .value = .{ .u64 = 1 } },
            .{ .name = "tint", .value = .{ .bytes = tint_bytes } },
            .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.MeshInstance3D", .fields = &fields },
        };
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        const name = std.fmt.allocPrint(self.allocator, "Cube {d}", .{self.next_node_id}) catch return;
        defer self.allocator.free(name);
        const node = scene_document.SceneNode{
            .id = id,
            .parent = parent_id,
            .name = name,
            .kind = .mesh,
            .transform = .{ .position = .{ 0, 0.5, 0 }, .scale = .{ 0.5, 0.5, 0.5 } },
            .components = &components,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("add node failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.setStatusFmt("Added {s}", .{name});
    }

    fn defaultParentId(self: *const Runtime) ?Id {
        for (self.state.document.nodes.items) |node| {
            if (node.parent == null) return node.id;
        }
        return null;
    }

    fn defaultPlacementPosition(self: *const Runtime) [3]f32 {
        if (self.camera_matches_2d) {
            return .{ self.editor_camera_2d.center[0], self.editor_camera_2d.center[1], 0.0 };
        }
        return .{ self.camera_target[0], 0.0, self.camera_target[2] };
    }

    fn viewportDropPosition(self: *Runtime, x: f32, y: f32) ?[3]f32 {
        if (self.camera_matches_2d) {
            const world = viewport_2d.screenToWorld(self.editor_camera_2d, self.viewport2D(), .{ x, y });
            return .{ world[0], world[1], 0.0 };
        }
        const camera = self.currentCamera3D() orelse return null;
        const local = self.pointInViewport(x, y) orelse return null;
        const rect = self.viewport_rect;
        if (rect[2] <= 1 or rect[3] <= 1) return null;
        const width: f32 = @floatFromInt(rect[2]);
        const height: f32 = @floatFromInt(rect[3]);
        const ray = gizmo.buildRay(camera.eye, camera.target, camera.up, camera.fov_degrees, width / height, local, .{ .width = width, .height = height });
        if (@abs(ray.direction[1]) > 0.0001) {
            const t = -ray.origin[1] / ray.direction[1];
            if (t >= 0 and t < 10000) {
                return .{
                    ray.origin[0] + ray.direction[0] * t,
                    0.0,
                    ray.origin[2] + ray.direction[2] * t,
                };
            }
        }
        return .{ self.camera_target[0], 0.0, self.camera_target[2] };
    }

    fn allocateModelInstanceId(self: *Runtime, prefix: u32) Id {
        var id = Id.fromWords(prefix, self.next_node_id);
        while (true) {
            var collision = false;
            for (self.state.document.models.instances.items) |instance| {
                if (instance.id.eql(id)) {
                    collision = true;
                    break;
                }
            }
            if (!collision) break;
            self.next_node_id += 1;
            id = Id.fromWords(prefix, self.next_node_id);
        }
        self.next_node_id += 1;
        return id;
    }

    fn assetPreviewId(self: *Runtime, entry: *const AssetCatalogEntry) u32 {
        switch (entry.kind) {
            .texture => {
                if (self.findEditorTexture(entry.name)) |texture| return loomis.ui.texture.idFromName(texture.name);
                if (self.findEditorTexture(entry.path)) |texture| return loomis.ui.texture.idFromName(texture.name);
                return 0;
            },
            .tileset => {
                const tileset = self.findTileset(entry.name) orelse return 0;
                if (self.findEditorTexture(tileset.asset.atlas_texture)) |texture| {
                    return loomis.ui.texture.idFromName(texture.name);
                }
                if (self.ui_previews) |*previews| {
                    if (previews.tileTextureId(1)) |id| return id;
                }
                return 0;
            },
            .tilemap => {
                const tilemap = self.findTilemap(entry.name) orelse return 0;
                const tileset = self.findTileset(tilemap.asset.tileset) orelse return 0;
                if (self.findEditorTexture(tileset.asset.atlas_texture)) |texture| {
                    return loomis.ui.texture.idFromName(texture.name);
                }
                if (self.ui_previews) |*previews| {
                    if (previews.tileTextureId(1)) |id| return id;
                }
                return 0;
            },
            else => return 0,
        }
    }

    fn assetMatchesQuery(entry: *const AssetCatalogEntry, query: []const u8) bool {
        return containsIgnoreCase(entry.name, query) or
            containsIgnoreCase(entry.path, query) or
            containsIgnoreCase(entry.kind.label(), query) or
            containsIgnoreCase(entry.detail, query);
    }

    fn hasPngExtension(path: []const u8) bool {
        if (path.len < 4) return false;
        return std.ascii.eqlIgnoreCase(path[path.len - 4 ..], ".png");
    }

    /// Resolve an asset row to the writable PNG source the pixel editor can open.
    /// A reason is returned only for image-bearing assets so the Assets panel can
    /// explain why Edit is disabled without cluttering unrelated rows.
    fn pixelEditResolve(self: *Runtime, entry: *const AssetCatalogEntry) PixelEditResolution {
        if (entry.kind != .texture and entry.kind != .tileset) return .{ .reason = "" };
        if (entry.status != .ok) return .{ .reason = "The image source is missing or invalid." };

        var texture: ?*const EditorTexture = null;
        var grid: ?PixelGrid = null;
        if (entry.kind == .texture) {
            texture = self.findEditorTexture(entry.name) orelse self.findEditorTexture(entry.path);
        } else {
            const tileset = self.findTileset(entry.name) orelse return .{ .reason = "The tileset is not loaded." };
            texture = self.findEditorTexture(tileset.asset.atlas_texture);
            grid = .{
                .tile_width = tileset.asset.tile_width,
                .tile_height = tileset.asset.tile_height,
                .margin = tileset.asset.margin,
                .spacing = tileset.asset.spacing,
            };
        }
        const resolved = texture orelse return .{ .reason = "No loaded texture matches this image." };
        if (!hasPngExtension(resolved.path)) return .{ .reason = "Only project PNG images can be edited." };

        var manifest_source = false;
        for (self.project.manifest.textures.items) |asset| {
            if (std.mem.eql(u8, asset.path, resolved.path) and std.mem.eql(u8, asset.name, resolved.name)) {
                manifest_source = true;
                break;
            }
        }
        if (!manifest_source) return .{ .reason = "This image has no writable project source." };
        if (comptime builtin.target.os.tag != .freestanding) {
            const io = self.io orelse return .{ .reason = "Saving an image needs a project folder on disk." };
            const directory = self.project.project_dir orelse return .{ .reason = "Saving an image needs a project folder on disk." };
            const full_path = std.fs.path.join(self.allocator, &.{ directory, resolved.path }) catch return .{ .reason = "The image source path is invalid." };
            defer self.allocator.free(full_path);
            std.Io.Dir.cwd().access(io, full_path, .{}) catch return .{ .reason = "The image source file is missing." };
        }
        pixel_document.validateDimensions(resolved.width, resolved.height) catch {
            return .{ .reason = "The image is too large for the pixel editor." };
        };
        return .{ .target = .{ .texture = resolved, .grid = grid } };
    }

    fn readPixelSource(self: *Runtime, path: []const u8) ?[]u8 {
        if (comptime builtin.target.os.tag == .freestanding) return null;
        const io = self.io orelse return null;
        const directory = self.project.project_dir orelse return null;
        const full_path = std.fs.path.join(self.allocator, &.{ directory, path }) catch return null;
        defer self.allocator.free(full_path);
        return std.Io.Dir.cwd().readFileAlloc(io, full_path, self.allocator, .limited(128 * 1024 * 1024)) catch null;
    }

    fn writePixelSource(self: *Runtime, path: []const u8, bytes: []const u8) bool {
        if (comptime builtin.target.os.tag == .freestanding) {
            return loomis_host_write_file(path.ptr, path.len, bytes.ptr, bytes.len) != 0;
        }
        const io = self.io orelse return false;
        const directory = self.project.project_dir orelse return false;
        const full_path = std.fs.path.join(self.allocator, &.{ directory, path }) catch return false;
        defer self.allocator.free(full_path);
        if (std.fs.path.dirname(full_path)) |parent| {
            std.Io.Dir.cwd().createDirPath(io, parent) catch {};
        }
        const temp_path = std.fmt.allocPrint(self.allocator, "{s}.tmp", .{full_path}) catch return false;
        defer self.allocator.free(temp_path);
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = temp_path, .data = bytes }) catch {
            std.Io.Dir.cwd().deleteFile(io, temp_path) catch {};
            return false;
        };
        std.Io.Dir.cwd().rename(temp_path, std.Io.Dir.cwd(), full_path, io) catch {
            std.Io.Dir.cwd().deleteFile(io, temp_path) catch {};
            return false;
        };
        self.notifyFileWritten(path);
        return true;
    }

    fn clearExclusiveShellInput(self: *Runtime) void {
        if (self.editor_shell) |*shell| {
            shell.input.cancelPointer();
            shell.input.focus = null;
            shell.input.edit = null;
            shell.input.clearEvents();
        }
        self.ui_input.cancelPointer();
        self.ui_input.clearEvents();
    }

    fn closePixelEditor(self: *Runtime) void {
        if (self.pixel_editor) |*session| {
            session.deinit(self.renderer.initialized, &self.renderer);
            self.pixel_editor = null;
            self.clearExclusiveShellInput();
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
    }

    fn openPixelEditor(self: *Runtime, index: usize) void {
        self.ensureAssetCatalog();
        if (index >= self.asset_catalog.items.len) return;
        const target = switch (self.pixelEditResolve(&self.asset_catalog.items[index])) {
            .target => |resolved| resolved,
            .reason => |reason| {
                if (reason.len > 0) self.setStatus(reason);
                return;
            },
        };
        if (self.pixel_editor != null) self.closePixelEditor();
        if (self.state.playing) self.stopPlay();
        if (self.code_editor) |*code_editor| {
            if (code_editor.open and !code_editor.isDirty()) self.closeCodeEditor(false);
        }
        self.tree_drag = null;
        self.asset_drag = null;
        self.panel_drag = null;
        self.gizmo_drag = null;
        self.camera_drag = null;
        self.camera_2d_pan = null;
        self.box_select = null;
        self.level_point_drag = null;
        self.stroke = null;
        self.touch_camera_orbit_active = false;
        self.command_palette_open = false;
        self.shortcuts_open = false;
        self.asset_picker = null;
        self.data_picker = null;

        var decoded: ?ppm.Image = null;
        var baseline: ?[]u8 = null;
        var width: u32 = target.texture.width;
        var height: u32 = target.texture.height;
        var rgba: []const u8 = target.texture.rgba;
        if (comptime builtin.target.os.tag == .freestanding) {
            if (rgba.len == 0) {
                self.setStatus("The image has no pixel data to edit.");
                return;
            }
        } else {
            const bytes = self.readPixelSource(target.texture.path) orelse {
                self.setStatus("Could not read the image source file.");
                return;
            };
            const image = decodeImage(self.allocator, bytes) catch {
                self.allocator.free(bytes);
                self.setStatus("The image source could not be decoded for editing.");
                return;
            };
            baseline = bytes;
            width = image.width;
            height = image.height;
            rgba = image.rgba;
            decoded = image;
        }
        defer if (decoded) |*image| image.deinit(self.allocator);

        var document = pixel_document.Document.init(self.allocator, width, height, rgba) catch {
            if (baseline) |bytes| self.allocator.free(bytes);
            self.setStatus("The image is too large or could not be prepared for editing.");
            return;
        };
        var texture = types.TextureHandle{};
        if (self.gpu) {
            texture = self.renderer.createTextureRgba(width, height, document.pixels) catch {
                document.deinit();
                if (baseline) |bytes| self.allocator.free(bytes);
                self.setStatus("The image texture could not be created for editing.");
                return;
            };
        }
        const asset_name = self.allocator.dupe(u8, self.asset_catalog.items[index].name) catch {
            if (texture.id != 0) self.renderer.destroyTexture(texture);
            document.deinit();
            if (baseline) |bytes| self.allocator.free(bytes);
            return;
        };
        const source_path = self.allocator.dupe(u8, target.texture.path) catch {
            self.allocator.free(asset_name);
            if (texture.id != 0) self.renderer.destroyTexture(texture);
            document.deinit();
            if (baseline) |bytes| self.allocator.free(bytes);
            return;
        };
        self.pixel_editor = .{
            .allocator = self.allocator,
            .document = document,
            .asset_name = asset_name,
            .source_path = source_path,
            .baseline = baseline,
            .texture = texture,
            .grid = target.grid,
            .color = pixel_document.default_palette[0],
        };
        if (self.pixel_editor) |*session| {
            session.setStatusFmt("Edits affect every asset using {s}; Save writes RGBA8 PNG", .{source_path});
        }
        self.clearExclusiveShellInput();
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn pixelEditorSave(self: *Runtime) bool {
        const session = if (self.pixel_editor) |*active| active else return false;
        if (!session.document.isDirty()) return true;
        const encoded = png_asset.encodeRgba(self.allocator, session.document.width, session.document.height, session.document.pixels) catch {
            session.setStatus("Save failed: the PNG could not be encoded.");
            return false;
        };
        defer self.allocator.free(encoded);

        // Decode the bytes before they are allowed to replace an authored source.
        var check = decodeImage(self.allocator, encoded) catch {
            session.setStatus("Save blocked: the encoded PNG failed verification.");
            return false;
        };
        defer check.deinit(self.allocator);
        if (check.width != session.document.width or check.height != session.document.height or
            !std.mem.eql(u8, check.rgba, session.document.pixels))
        {
            session.setStatus("Save blocked: the encoded image did not match the canvas.");
            return false;
        }

        if (session.baseline != null) {
            const current = self.readPixelSource(session.source_path) orelse {
                session.setStatus("Save blocked: the source file is missing or unreadable.");
                return false;
            };
            defer self.allocator.free(current);
            if (!std.mem.eql(u8, current, session.baseline.?)) {
                session.setStatus("Save blocked: the source changed outside this editor. Discard or reload to continue.");
                return false;
            }
        }
        if (!self.writePixelSource(session.source_path, encoded)) {
            session.setStatus("Save failed: the source file could not be written.");
            return false;
        }
        if (session.baseline) |old| {
            self.allocator.free(old);
            session.baseline = self.allocator.dupe(u8, encoded) catch null;
        }
        session.document.markSaved();
        session.texture_dirty = true;
        const reloaded = self.reloadTextureSource(session.source_path, encoded);
        if (reloaded) {
            session.setStatusFmt("Saved {s}", .{session.source_path});
        } else {
            session.setStatus("Saved the image, but the editor preview could not be refreshed.");
        }
        self.asset_catalog_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return true;
    }

    fn pixelEditorRequestClose(self: *Runtime) void {
        const session = if (self.pixel_editor) |*active| active else return;
        if (session.document.isDirty()) {
            session.confirm_close = true;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        } else {
            self.closePixelEditor();
        }
    }

    fn pixelEditorAction(self: *Runtime, action: editor_ui_mod.Action) void {
        const session = if (self.pixel_editor) |*active| active else return;
        switch (action) {
            .pixel_editor_close => {
                self.pixelEditorRequestClose();
                return;
            },
            .pixel_editor_save => {
                _ = self.pixelEditorSave();
            },
            .pixel_editor_save_close => {
                if (self.pixelEditorSave()) self.closePixelEditor();
                if (self.pixel_editor) |*active| {
                    active.confirm_close = false;
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                }
            },
            .pixel_editor_discard_close => {
                self.closePixelEditor();
                return;
            },
            .pixel_editor_cancel_close => {
                session.confirm_close = false;
            },
            .pixel_editor_undo => {
                if (session.stroke_pointer == null) {
                    if (session.document.undo()) session.texture_dirty = true;
                }
            },
            .pixel_editor_redo => {
                if (session.stroke_pointer == null) {
                    if (session.document.redo()) session.texture_dirty = true;
                }
            },
            .pixel_editor_set_tool => |tool_index| {
                session.tool = switch (@min(tool_index, 4)) {
                    0 => .pencil,
                    1 => .eraser,
                    2 => .fill,
                    3 => .eyedropper,
                    else => .pan,
                };
                session.stroke_pointer = null;
                session.pan_pointer = null;
                if (session.document.change_open) session.document.commitOpenChange();
            },
            .pixel_editor_set_color => |color_index| {
                if (color_index < session.palette.len) {
                    session.palette_index = color_index;
                    session.color = session.palette[color_index];
                }
            },
            .pixel_editor_set_alpha => |alpha| {
                session.color[3] = alpha;
                if (session.palette_index) |index| {
                    if (index < session.palette.len) session.palette[index][3] = alpha;
                }
            },
            .pixel_editor_open_color_picker => {
                if (session.confirm_close) return;
                self.clearExclusiveShellInput();
                session.color_picker_open = true;
                session.color_picker_draft = session.color;
                session.color_picker_target = session.palette_index;
                session.setStatus("Editing colour");
            },
            .pixel_editor_color_channel => |change| {
                if (!session.color_picker_open or change.channel >= 4) return;
                session.color_picker_draft[change.channel] = change.value;
            },
            .pixel_editor_color_channel_text => |change| {
                if (!session.color_picker_open or change.channel >= 4) return;
                const raw = std.mem.trim(u8, change.text.slice(), " \t\r\n");
                const parsed = std.fmt.parseInt(u16, raw, 10) catch {
                    session.setStatus("RGBA values must be 0-255");
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                };
                session.color_picker_draft[change.channel] = @intCast(@min(parsed, 255));
            },
            .pixel_editor_color_cancel => {
                session.color_picker_open = false;
                session.color_picker_target = null;
                self.clearExclusiveShellInput();
                session.setStatus("Colour unchanged");
            },
            .pixel_editor_color_apply => {
                if (!session.color_picker_open) return;
                session.color = session.color_picker_draft;
                if (session.color_picker_target) |index| {
                    if (index < session.palette.len) {
                        session.palette[index] = session.color_picker_draft;
                        session.palette_index = index;
                    }
                } else {
                    session.palette_index = pixelEditorPaletteIndexFor(session, session.color_picker_draft);
                }
                session.color_picker_open = false;
                session.color_picker_target = null;
                self.clearExclusiveShellInput();
                session.setStatus("Colour updated");
            },
            .pixel_editor_zoom => |direction| self.pixelEditorZoom(direction),
            .pixel_editor_toggle_grid => {
                session.show_grid = !session.show_grid;
                session.setStatusFmt("Tile grid {s}", .{if (session.show_grid) "shown" else "hidden"});
            },
            else => return,
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn pixelCanvasRect(self: *const Runtime) ?loomis.ui.layout.Rect {
        const shell = if (self.editor_shell) |*active| active else return null;
        const rect = shell.debugRect("pixel-canvas-region") orelse return null;
        if (rect.width <= 1 or rect.height <= 1) return null;
        return rect;
    }

    fn pixelFitZoom(rect: loomis.ui.layout.Rect, width: u32, height: u32) f32 {
        const available_w = @max(rect.width - 12.0, 1.0);
        const available_h = @max(rect.height - 12.0, 1.0);
        const fit = @min(available_w / @as(f32, @floatFromInt(@max(width, 1))), available_h / @as(f32, @floatFromInt(@max(height, 1))));
        return std.math.clamp(fit, 0.05, 64.0);
    }

    fn pixelEditorMinZoom(rect: loomis.ui.layout.Rect, width: u32, height: u32) f32 {
        return @max(0.05, pixelFitZoom(rect, width, height) * 0.5);
    }

    fn pixelEditorZoomAt(
        session: *PixelEditorSession,
        rect: loomis.ui.layout.Rect,
        old_lx: f32,
        old_ly: f32,
        new_lx: f32,
        new_ly: f32,
        target_zoom: f32,
    ) void {
        if (!(session.zoom > 0.0001) or !(target_zoom > 0.0001)) return;
        const center_x = rect.x + rect.width * 0.5;
        const center_y = rect.y + rect.height * 0.5;
        const old_rel_x = old_lx - center_x;
        const old_rel_y = old_ly - center_y;
        // Image-pixel coordinate under the old screen point, relative to image center.
        const world_rel_x = (old_rel_x - session.pan_x) / session.zoom;
        const world_rel_y = (old_rel_y - session.pan_y) / session.zoom;
        session.zoom = target_zoom;
        session.pan_x = (new_lx - center_x) - world_rel_x * target_zoom;
        session.pan_y = (new_ly - center_y) - world_rel_y * target_zoom;
        session.needs_fit = false;
    }

    fn pixelEditorBeginPan(session: *PixelEditorSession, lx: f32, ly: f32, pointer_id: c_int) void {
        session.pan_pointer = pointer_id;
        session.pan_last_x = lx;
        session.pan_last_y = ly;
    }

    fn pixelEditorEnsureFit(self: *Runtime) void {
        const session = if (self.pixel_editor) |*active| active else return;
        if (!session.needs_fit) return;
        const rect = self.pixelCanvasRect() orelse return;
        session.zoom = pixelFitZoom(rect, session.document.width, session.document.height);
        session.pan_x = 0;
        session.pan_y = 0;
        session.needs_fit = false;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn pixelEditorZoom(self: *Runtime, direction: i8) void {
        const session = if (self.pixel_editor) |*active| active else return;
        const rect = self.pixelCanvasRect() orelse return;
        if (direction == 0) {
            session.pan_x = 0;
            session.pan_y = 0;
            session.zoom = pixelFitZoom(rect, session.document.width, session.document.height);
            session.needs_fit = false;
        } else {
            const min_zoom = pixelEditorMinZoom(rect, session.document.width, session.document.height);
            const factor: f32 = if (direction > 0) 1.25 else 0.8;
            session.zoom = std.math.clamp(session.zoom * factor, min_zoom, 64.0);
        }
        session.setStatusFmt("Zoom {d}%", .{@as(u32, @intFromFloat(@round(session.zoom * 100.0)))});
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    /// Map a logical shell-space point to an image pixel. When `clamp` is set, a
    /// dragging pencil stays on the nearest edge pixel after leaving the image.
    fn pixelEditorPixelAt(session: *const PixelEditorSession, rect: loomis.ui.layout.Rect, lx: f32, ly: f32, clamp: bool) ?[2]i32 {
        const center_x = rect.x + rect.width * 0.5 + session.pan_x;
        const center_y = rect.y + rect.height * 0.5 + session.pan_y;
        const fx = (lx - center_x) / session.zoom + @as(f32, @floatFromInt(session.document.width)) * 0.5;
        const fy = (ly - center_y) / session.zoom + @as(f32, @floatFromInt(session.document.height)) * 0.5;
        if (!clamp) {
            if (fx < 0 or fy < 0 or fx >= @as(f32, @floatFromInt(session.document.width)) or fy >= @as(f32, @floatFromInt(session.document.height))) return null;
        }
        const max_x: f32 = @floatFromInt(session.document.width - 1);
        const max_y: f32 = @floatFromInt(session.document.height - 1);
        const clamped_x = std.math.clamp(@floor(fx), 0, max_x);
        const clamped_y = std.math.clamp(@floor(fy), 0, max_y);
        return .{ @intFromFloat(clamped_x), @intFromFloat(clamped_y) };
    }

    fn pixelEditorApplyPixel(session: *PixelEditorSession, x: i32, y: i32, color: pixel_document.Rgba) void {
        if (session.document.setPixel(x, y, color) catch false) session.texture_dirty = true;
    }

    fn pixelEditorBeginStroke(self: *Runtime, rect: loomis.ui.layout.Rect, lx: f32, ly: f32, pointer_id: c_int) bool {
        const session = if (self.pixel_editor) |*active| active else return false;
        if (session.tool == .pan) {
            pixelEditorBeginPan(session, lx, ly, pointer_id);
            return true;
        }
        const pixel = pixelEditorPixelAt(session, rect, lx, ly, false) orelse return false;
        switch (session.tool) {
            .eyedropper => {
                if (session.document.getPixel(pixel[0], pixel[1])) |color| {
                    session.color = color;
                    session.palette_index = pixelEditorPaletteIndexFor(session, color);
                }
                session.setStatus("Picked colour");
                return true;
            },
            .fill => {
                const fill_color = session.color;
                if (session.document.fill(pixel[0], pixel[1], fill_color) catch false) session.texture_dirty = true;
                return true;
            },
            .pan => unreachable,
            .pencil, .eraser => {
                session.document.beginChange();
                session.stroke_pointer = pointer_id;
                session.last_pixel_x = pixel[0];
                session.last_pixel_y = pixel[1];
                pixelEditorApplyPixel(session, pixel[0], pixel[1], if (session.tool == .eraser) pixel_document.transparent else session.color);
                return true;
            },
        }
    }

    fn pixelEditorPointerMove(self: *Runtime, x: f32, y: f32, pointer_id: c_int) void {
        const session = if (self.pixel_editor) |*active| active else return;
        const point = self.shellPointerCoords(x, y);
        if (session.confirm_close or session.color_picker_open) {
            if (self.editor_shell) |*shell| {
                const consumed = shell.pointerMoveId(point[0], point[1], pointer_id);
                self.processShellActions();
                if (consumed) self.redraw_requested = true;
            }
            return;
        }
        if (session.stroke_pointer) |stroke_pointer| {
            if (stroke_pointer == pointer_id) {
                if (self.pixelCanvasRect()) |rect| {
                    if (pixelEditorPixelAt(session, rect, point[0], point[1], true)) |pixel| {
                        const color: pixel_document.Rgba = if (session.tool == .eraser) pixel_document.transparent else session.color;
                        if (session.document.drawLine(session.last_pixel_x, session.last_pixel_y, pixel[0], pixel[1], color) catch false) session.texture_dirty = true;
                        session.last_pixel_x = pixel[0];
                        session.last_pixel_y = pixel[1];
                        self.redraw_requested = true;
                    }
                }
            }
            return;
        }
        if (session.pan_pointer) |pan_pointer| {
            if (pan_pointer == pointer_id) {
                session.pan_x += point[0] - session.pan_last_x;
                session.pan_y += point[1] - session.pan_last_y;
                session.pan_last_x = point[0];
                session.pan_last_y = point[1];
                self.redraw_requested = true;
            }
            return;
        }
        if (self.editor_shell) |*shell| {
            const consumed = shell.pointerMoveId(point[0], point[1], pointer_id);
            self.processShellActions();
            if (consumed) self.redraw_requested = true;
        }
    }

    fn pixelEditorPointerDown(self: *Runtime, x: f32, y: f32, button: c_int, touch: bool, pointer_id: c_int) void {
        const session = if (self.pixel_editor) |*active| active else return;
        const point = self.shellPointerCoords(x, y);
        self.pixelEditorEnsureFit();
        if (session.confirm_close or session.color_picker_open) {
            if (self.editor_shell) |*shell| {
                const consumed = if (touch)
                    shell.pointerDownTouchId(point[0], point[1], button, pointer_id)
                else
                    shell.pointerDownId(point[0], point[1], button, pointer_id);
                self.processShellActions();
                if (consumed) self.redraw_requested = true;
            }
            return;
        }
        if (session.stroke_pointer == null and session.pan_pointer == null) {
            if (self.pixelCanvasRect()) |rect| {
                const inside = point[0] >= rect.x and point[0] <= rect.x + rect.width and point[1] >= rect.y and point[1] <= rect.y + rect.height;
                if (inside) {
                    const alt_pan = (self.pointer_modifiers & loomis.ui.input.modifier_alt) != 0;
                    const explicit_pan = button == 1 or button == 2 or (button == 0 and !touch and alt_pan);
                    if (explicit_pan) {
                        pixelEditorBeginPan(session, point[0], point[1], pointer_id);
                        self.ui_model_dirty = true;
                        self.redraw_requested = true;
                        return;
                    }
                    if (button == 0 and self.pixelEditorBeginStroke(rect, point[0], point[1], pointer_id)) {
                        self.ui_model_dirty = true;
                        self.redraw_requested = true;
                        return;
                    }
                }
            }
        }
        if (self.editor_shell) |*shell| {
            const consumed = if (touch)
                shell.pointerDownTouchId(point[0], point[1], button, pointer_id)
            else
                shell.pointerDownId(point[0], point[1], button, pointer_id);
            self.processShellActions();
            if (consumed) self.redraw_requested = true;
        }
    }

    fn pixelEditorPointerUp(self: *Runtime, x: f32, y: f32, button: c_int, pointer_id: c_int) void {
        const session = if (self.pixel_editor) |*active| active else return;
        if (session.stroke_pointer) |stroke_pointer| {
            if (stroke_pointer == pointer_id) {
                session.document.endChange();
                session.stroke_pointer = null;
                session.setStatus("Stroke recorded");
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            }
            return;
        }
        if (session.pan_pointer) |pan_pointer| {
            if (pan_pointer == pointer_id) {
                session.pan_pointer = null;
                self.redraw_requested = true;
            }
            return;
        }
        const point = self.shellPointerCoords(x, y);
        if (self.editor_shell) |*shell| {
            const consumed = shell.pointerUpId(point[0], point[1], button, pointer_id);
            self.processShellActions();
            if (consumed) self.redraw_requested = true;
        }
    }

    fn pixelEditorCancelPointer(self: *Runtime, pointer_id: c_int) void {
        const session = if (self.pixel_editor) |*active| active else return;
        if (session.stroke_pointer != null and session.stroke_pointer.? == pointer_id) {
            session.document.endChange();
            session.stroke_pointer = null;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
        if (session.pan_pointer != null and session.pan_pointer.? == pointer_id) {
            session.pan_pointer = null;
            self.redraw_requested = true;
        }
        if (self.editor_shell) |*shell| shell.cancelPointerId(pointer_id);
    }

    fn pixelEditorWheel(self: *Runtime, dy: f32) void {
        const session = if (self.pixel_editor) |*active| active else return;
        if (session.confirm_close or session.color_picker_open or !std.math.isFinite(dy) or dy == 0 or session.stroke_pointer != null) return;
        const rect = self.pixelCanvasRect() orelse return;
        const pointer = self.shellPointerCoords(self.last_pointer[0], self.last_pointer[1]);
        const inside = pointer[0] >= rect.x and pointer[0] <= rect.x + rect.width and pointer[1] >= rect.y and pointer[1] <= rect.y + rect.height;
        const anchor_x = if (inside) pointer[0] else rect.x + rect.width * 0.5;
        const anchor_y = if (inside) pointer[1] else rect.y + rect.height * 0.5;
        const factor = @exp(-std.math.clamp(dy * 0.00095, -1.5, 1.5));
        const target_zoom = std.math.clamp(
            session.zoom * factor,
            pixelEditorMinZoom(rect, session.document.width, session.document.height),
            64.0,
        );
        pixelEditorZoomAt(session, rect, anchor_x, anchor_y, anchor_x, anchor_y, target_zoom);
        session.setStatusFmt("Zoom {d}%", .{@as(u32, @intFromFloat(@round(session.zoom * 100.0)))});
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn pixelEditorPinch(
        self: *Runtime,
        prev_mid_x: f32,
        prev_mid_y: f32,
        next_mid_x: f32,
        next_mid_y: f32,
        prev_distance: f32,
        next_distance: f32,
    ) void {
        const session = if (self.pixel_editor) |*active| active else return;
        if (session.confirm_close or session.color_picker_open) return;
        if (!std.math.isFinite(prev_mid_x) or !std.math.isFinite(prev_mid_y) or
            !std.math.isFinite(next_mid_x) or !std.math.isFinite(next_mid_y) or
            !std.math.isFinite(prev_distance) or !std.math.isFinite(next_distance)) return;
        const rect = self.pixelCanvasRect() orelse return;
        if (session.stroke_pointer != null) {
            session.document.endChange();
            session.stroke_pointer = null;
        }
        session.pan_pointer = null;
        const scale = @max(self.dp_ratio, 0.001);
        const prev_lx = prev_mid_x / scale;
        const prev_ly = prev_mid_y / scale;
        const next_lx = next_mid_x / scale;
        const next_ly = next_mid_y / scale;
        const ratio: f32 = if (prev_distance > 0.001 and next_distance > 0.001)
            next_distance / prev_distance
        else
            1.0;
        const target_zoom = std.math.clamp(
            session.zoom * ratio,
            pixelEditorMinZoom(rect, session.document.width, session.document.height),
            64.0,
        );
        pixelEditorZoomAt(session, rect, prev_lx, prev_ly, next_lx, next_ly, target_zoom);
        session.setStatusFmt("Zoom {d}%", .{@as(u32, @intFromFloat(@round(session.zoom * 100.0)))});
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn pixelEditorKeyDown(self: *Runtime, key: c_int, modifiers: c_int) void {
        const session = if (self.pixel_editor) |*active| active else return;
        const primary = (modifiers & (loomis.ui.input.modifier_ctrl | loomis.ui.input.modifier_gui)) != 0;
        const shift = (modifiers & loomis.ui.input.modifier_shift) != 0;
        if (session.color_picker_open) {
            if (key == loomis.ui.input.key_escape) {
                self.pixelEditorAction(.pixel_editor_color_cancel);
                return;
            }
            if (self.editor_shell) |*shell| {
                if (shell.input.edit != null and shell.keyDown(key, modifiers)) {
                    self.processShellActions();
                    self.ui_model_dirty = true;
                    self.redraw_requested = true;
                    return;
                }
            }
            if (key == loomis.ui.input.key_enter) {
                self.pixelEditorAction(.pixel_editor_color_apply);
            }
            return;
        }
        if (session.confirm_close) {
            if (key == loomis.ui.input.key_escape) {
                session.confirm_close = false;
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            }
            return;
        }
        if (key == loomis.ui.input.key_escape) {
            self.pixelEditorRequestClose();
            return;
        }
        if (primary and key == loomis.ui.input.key_letter_base + 26) { // Ctrl/Cmd+Z
            if (session.stroke_pointer == null) {
                if (shift) {
                    if (session.document.redo()) session.texture_dirty = true;
                } else if (session.document.undo()) {
                    session.texture_dirty = true;
                }
            }
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return;
        }
        if (primary and key == loomis.ui.input.key_letter_base + 24) { // Ctrl/Cmd+Y
            if (session.stroke_pointer == null) {
                if (session.document.redo()) session.texture_dirty = true;
            }
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return;
        }
        if (primary and key == loomis.ui.input.key_letter_base + 18) { // Ctrl/Cmd+S
            _ = self.pixelEditorSave();
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            return;
        }
        if (!primary and !shift) {
            const tool: ?pixel_document.Tool = switch (key) {
                loomis.ui.input.key_letter_base + 15 => .pencil, // P
                loomis.ui.input.key_letter_base + 4 => .eraser, // E
                loomis.ui.input.key_letter_base + 5 => .fill, // F
                loomis.ui.input.key_letter_base + 8 => .eyedropper, // I
                loomis.ui.input.key_letter_base + 7 => .pan, // H (hand)
                else => null,
            };
            if (tool) |selected_tool| {
                session.tool = selected_tool;
                if (session.stroke_pointer != null) {
                    session.document.endChange();
                    session.stroke_pointer = null;
                }
                session.pan_pointer = null;
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            }
        }
    }

    fn selectAsset(self: *Runtime, index: i32) void {
        if (index < 0) return;
        self.ensureAssetCatalog();
        const requested: usize = @intCast(index);
        if (requested >= self.asset_catalog.items.len) return;
        self.selected_asset = requested;
        const entry = &self.asset_catalog.items[requested];
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Asset {s} ({s}): {s}{s}", .{
            entry.name,
            entry.kind.label(),
            entry.path,
            if (entry.status == .ok) "" else if (entry.status == .missing) " [missing]" else " [invalid]",
        });
    }

    fn placePrefabAsset(self: *Runtime, asset_name: []const u8, parent: ?Id, position: [3]f32) void {
        const source = self.project.findPrefabConst(asset_name) orelse {
            self.setStatusFmt("Prefab asset {s} is missing", .{asset_name});
            return;
        };
        if (source.status != .ok) {
            self.setStatusFmt("Prefab asset {s} is {s}", .{ asset_name, if (source.status == .missing) "missing" else "malformed" });
            return;
        }
        if (self.prefab_edit) |edit| {
            if (prefab_mod.wouldCreateCycle(self.project.prefabs.items, asset_name, edit.name)) {
                self.setStatusFmt("Placing prefab {s} inside {s} would create a cycle", .{ asset_name, edit.name });
                return;
            }
        }
        const node_id = self.allocateNodeId(0xED17000E);
        const serial = self.next_node_id;
        const node_name = std.fmt.allocPrint(self.allocator, "{s} {d}", .{ asset_name, serial }) catch return;
        defer self.allocator.free(node_name);
        const node = scene_document.SceneNode{
            .id = node_id,
            .parent = parent orelse self.defaultParentId(),
            .name = node_name,
            .kind = .prefab_instance,
            .prefab_asset = asset_name,
            .transform = .{ .position = position },
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("Place prefab failed: {s}", .{@errorName(err)});
            return;
        };
        self.prefab_selection = null;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Placed prefab {s}", .{asset_name});
    }

    fn placeAsset(self: *Runtime, catalog_index: usize, parent: ?Id, position: [3]f32, target_node: ?Id) void {
        self.ensureAssetCatalog();
        if (catalog_index >= self.asset_catalog.items.len) return;
        const entry = &self.asset_catalog.items[catalog_index];
        if (entry.status != .ok) {
            self.setStatusFmt("Cannot place unavailable {s} asset {s}", .{ entry.kind.label(), entry.name });
            return;
        }
        switch (entry.kind) {
            .script => {
                const node_id = target_node orelse blk: {
                    const selected = self.selectedNode() orelse {
                        self.setStatus("Select a node before attaching a script asset");
                        return;
                    };
                    break :blk selected.id;
                };
                const node = self.state.document.findNode(node_id) orelse return;
                if (node.locked) {
                    self.setStatus("Node is locked");
                    return;
                }
                const definition_index = self.scripts.definitionIndex(entry.name) orelse {
                    self.setStatusFmt("Script asset {s} is not loaded", .{entry.name});
                    return;
                };
                const definition = self.scripts.definitionAt(definition_index) orelse return;
                if (!definition.valid or definition.diagnostic.len != 0) {
                    self.setStatusFmt("Script {s} is invalid: {s}", .{ entry.name, if (definition.diagnostic.len > 0) definition.diagnostic else "validation failed" });
                    return;
                }
                if (definition.declaration) |owned| {
                    const behavior_name = owned.decl.name;
                    const changed = self.state.addNodeBehavior(node_id, behavior_name) catch |err| {
                        self.setStatusFmt("Attach behavior failed: {s}", .{@errorName(err)});
                        return;
                    };
                    if (changed) {
                        self.preview_dirty = true;
                        self.setStatusFmt("Attached behavior {s} from {s} to {s}", .{ behavior_name, entry.name, node.name });
                    } else {
                        self.setStatusFmt("{s} already has behavior {s}", .{ node.name, behavior_name });
                    }
                } else {
                    const changed = self.state.setNodeScript(node_id, definition.name) catch |err| {
                        self.setStatusFmt("Attach script failed: {s}", .{@errorName(err)});
                        return;
                    };
                    if (changed) {
                        self.preview_dirty = true;
                        self.setStatusFmt("Attached script {s} to {s}", .{ definition.name, node.name });
                    }
                }
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            },
            .mesh => {
                const handle = self.meshHandleForAsset(entry.name) orelse {
                    self.setStatusFmt("Mesh asset {s} has no loaded render handle", .{entry.name});
                    return;
                };
                const node_id = self.allocateNodeId(0xED17000B);
                const serial = self.next_node_id;
                const node_name = std.fmt.allocPrint(self.allocator, "{s} {d}", .{ entry.name, serial }) catch return;
                defer self.allocator.free(node_name);
                const tint = [4]f32{ 0.82, 0.82, 0.88, 1.0 };
                var fields = [_]model.FieldValue{
                    .{ .name = "mesh", .value = .{ .u64 = handle } },
                    .{ .name = "tint", .value = .{ .bytes = std.mem.sliceAsBytes(&tint) } },
                    .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
                };
                var components = [_]model.GeneratedComponent{
                    .{ .name = "render.MeshInstance3D", .fields = &fields },
                };
                const node = scene_document.SceneNode{
                    .id = node_id,
                    .parent = parent orelse self.defaultParentId(),
                    .name = node_name,
                    .kind = .mesh,
                    .transform = .{ .position = position },
                    .components = &components,
                };
                self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
                    self.setStatusFmt("Place mesh failed: {s}", .{@errorName(err)});
                    return;
                };
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatusFmt("Placed mesh {s}", .{entry.name});
            },
            .model => {
                const definition = model.findDefinition(self.definitions, entry.name) orelse {
                    self.setStatusFmt("Model definition {s} is not loaded", .{entry.name});
                    return;
                };
                const node_id = self.allocateNodeId(0xED17000C);
                const instance_id = self.allocateModelInstanceId(0xED170020);
                const serial = self.next_node_id;
                const node_name = std.fmt.allocPrint(self.allocator, "{s} {d}", .{ entry.name, serial }) catch return;
                defer self.allocator.free(node_name);
                const node = scene_document.SceneNode{
                    .id = node_id,
                    .parent = parent orelse self.defaultParentId(),
                    .name = node_name,
                    .kind = .model_instance,
                    .model_instance = instance_id,
                    .transform = .{ .position = position },
                };
                self.state.addModelNode(
                    self.definitions,
                    self.state.document.nodes.items.len,
                    node,
                    instance_id,
                    definition,
                    "Place model instance",
                ) catch |err| {
                    self.setStatusFmt("Place model failed: {s}", .{@errorName(err)});
                    return;
                };
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatusFmt("Placed model {s}", .{entry.name});
            },
            .tilemap => {
                var tilemap_handle: u64 = 1;
                var atlas_columns: u64 = 4;
                var atlas_rows: u64 = 4;
                var tile_size: f32 = 1.0;
                if (self.findTilemap(entry.name)) |map| {
                    if (map.render_handle != 0) tilemap_handle = map.render_handle;
                    tile_size = map.asset.tile_size;
                    if (self.findTileset(map.asset.tileset)) |tileset| {
                        atlas_columns = @max(tileset.asset.columns(), 1);
                        atlas_rows = @max(tileset.asset.rows(), 1);
                    }
                }
                var fields = [_]model.FieldValue{
                    .{ .name = "tilemap", .value = .{ .u64 = tilemap_handle } },
                    .{ .name = "layer_mask", .value = .{ .u64 = 1 } },
                    .{ .name = "atlas_columns", .value = .{ .u64 = atlas_columns } },
                    .{ .name = "atlas_rows", .value = .{ .u64 = atlas_rows } },
                    .{ .name = "tile_size", .value = .{ .f32 = tile_size } },
                    .{ .name = "dual_grid", .value = .{ .u64 = 0 } },
                };
                var components = [_]model.GeneratedComponent{
                    .{ .name = "render.TilemapRenderer", .fields = &fields },
                };
                const node_id = self.allocateNodeId(0xED17000D);
                const serial = self.next_node_id;
                const node_name = std.fmt.allocPrint(self.allocator, "{s} {d}", .{ entry.name, serial }) catch return;
                defer self.allocator.free(node_name);
                const node = scene_document.SceneNode{
                    .id = node_id,
                    .parent = parent orelse self.defaultParentId(),
                    .name = node_name,
                    .kind = .tilemap,
                    .tilemap_asset = entry.name,
                    .transform = .{ .position = position },
                    .components = &components,
                };
                self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
                    self.setStatusFmt("Place tilemap failed: {s}", .{@errorName(err)});
                    return;
                };
                self.replaceOptionalName(&self.active_tilemap_name, entry.name);
                if (self.findTilemap(entry.name)) |map| {
                    self.replaceOptionalName(&self.active_tileset_name, map.asset.tileset);
                }
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatusFmt("Placed tilemap {s}", .{entry.name});
            },
            .level => {
                const node_id = self.allocateNodeId(0xED17000F);
                const serial = self.next_node_id;
                const node_name = std.fmt.allocPrint(self.allocator, "{s} {d}", .{ entry.name, serial }) catch return;
                defer self.allocator.free(node_name);
                const node = scene_document.SceneNode{
                    .id = node_id,
                    .parent = parent orelse self.defaultParentId(),
                    .name = node_name,
                    .kind = .level,
                    .level_asset = entry.name,
                    .transform = .{ .position = position },
                };
                self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
                    self.setStatusFmt("Place level failed: {s}", .{@errorName(err)});
                    return;
                };
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatusFmt("Placed level {s}", .{entry.name});
            },
            .texture => {
                const texture_id: u64 = loomis.ui.texture.idFromName(entry.name);
                if (self.selectedNode()) |node| {
                    if (node.locked) {
                        self.setStatus("Node is locked");
                        return;
                    }
                    const ui_image = self.state.document.findNodeComponentConst(node.id, "ui.Image") != null;
                    const sprite = node.kind == .sprite or self.state.document.findNodeComponentConst(node.id, "render.Sprite") != null;
                    if (ui_image or sprite) {
                        const component_name: []const u8 = if (ui_image) "ui.Image" else "render.Sprite";
                        const field_name: []const u8 = if (ui_image) "texture" else "texture_asset";
                        const changed = self.state.setNodeField(node.id, component_name, field_name, .{ .u64 = texture_id }) catch |err| {
                            self.setStatusFmt("Assign texture failed: {s}", .{@errorName(err)});
                            return;
                        };
                        if (changed) {
                            self.ui_model_dirty = true;
                            self.redraw_requested = true;
                            self.setStatusFmt("Assigned texture {s} to {s}", .{ entry.name, node.name });
                        }
                        return;
                    }
                }
                // No image or sprite selected: create a new sprite node at the drop/default position.
                const node_id = self.allocateNodeId(0xED170010);
                const serial = self.next_node_id;
                const node_name = std.fmt.allocPrint(self.allocator, "{s} {d}", .{ entry.name, serial }) catch return;
                defer self.allocator.free(node_name);
                const size = [2]f32{ 1, 1 };
                const uv = [4]f32{ 0, 0, 1, 1 };
                const color = [4]f32{ 1, 1, 1, 1 };
                var fields = [_]model.FieldValue{
                    .{ .name = "size", .value = .{ .bytes = std.mem.sliceAsBytes(&size) } },
                    .{ .name = "uv", .value = .{ .bytes = std.mem.sliceAsBytes(&uv) } },
                    .{ .name = "color", .value = .{ .bytes = std.mem.sliceAsBytes(&color) } },
                    .{ .name = "layer_mask", .value = .{ .u64 = 1 } },
                    .{ .name = "texture_asset", .value = .{ .u64 = texture_id } },
                };
                var components = [_]model.GeneratedComponent{
                    .{ .name = "render.Sprite", .fields = &fields },
                };
                const node = scene_document.SceneNode{
                    .id = node_id,
                    .parent = parent orelse self.defaultParentId(),
                    .name = node_name,
                    .kind = .sprite,
                    .transform = .{ .position = position },
                    .components = &components,
                };
                self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
                    self.setStatusFmt("Place sprite failed: {s}", .{@errorName(err)});
                    return;
                };
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.redraw_requested = true;
                self.setStatusFmt("Placed sprite {s}", .{entry.name});
            },
            .prefab => {
                self.placePrefabAsset(entry.name, parent, position);
            },
            .sound, .tileset => {
                self.setStatusFmt("{s} assets are assigned through reference fields or the tile palette", .{entry.kind.pluralLabel()});
            },
        }
    }

    fn placeSelectedAsset(self: *Runtime) void {
        const index = self.selected_asset orelse {
            self.setStatus("Select an asset to place");
            return;
        };
        const target = if (self.state.selectedNode()) |node| node.id else null;
        self.placeAsset(index, null, self.defaultPlacementPosition(), target);
    }

    fn removeSelected(self: *Runtime) void {
        if (self.prefab_selection != null) {
            self.removePrefabChild();
            return;
        }
        const selected = self.state.selectedIds();
        if (selected.len == 0) {
            self.setStatus("No node selected");
            return;
        }
        for (selected) |id| {
            if (self.state.document.findNodeConst(id)) |node| {
                if (node.locked) {
                    self.setStatus("Cannot delete locked nodes");
                    return;
                }
            }
        }
        const ids = self.allocator.dupe(Id, selected) catch return;
        defer self.allocator.free(ids);
        const removed = self.state.removeNodes(ids, "Remove nodes") catch |err| {
            self.setStatusFmt("remove failed: {s}", .{@errorName(err)});
            return;
        };
        if (removed > 0) {
            self.preview_dirty = true;
            self.setStatusFmt("Removed {d} node(s)", .{removed});
        }
    }

    fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
        if (needle.len == 0) return true;
        if (needle.len > haystack.len) return false;
        var index: usize = 0;
        while (index + needle.len <= haystack.len) : (index += 1) {
            if (std.ascii.eqlIgnoreCase(haystack[index .. index + needle.len], needle)) return true;
        }
        return false;
    }

    fn depthOf(document: *const scene_document.SceneDocument, node: scene_document.SceneNode) usize {
        var depth: usize = 0;
        var current = node.parent;
        var guard: usize = 0;
        while (current) |parent_id| {
            const parent = document.findNodeConst(parent_id) orelse break;
            current = parent.parent;
            depth += 1;
            guard += 1;
            if (guard > document.nodes.items.len + 1) break;
        }
        return @min(depth, 5);
    }

    fn behaviorEntryAt(self: *Runtime, schema_index: usize) ?*BehaviorUiEntry {
        const base = component_schema.components.len;
        if (schema_index < base) return null;
        const index = schema_index - base;
        if (index >= self.behavior_entries.items.len) return null;
        return &self.behavior_entries.items[index];
    }

    fn declarationForBehaviorEntry(self: *Runtime, entry: *const BehaviorUiEntry) ?*const behavior_schema.Declaration {
        const definition_index = entry.declaration_index orelse return null;
        const definition = self.scripts.definitionAt(definition_index) orelse return null;
        const owned = definition.declaration orelse return null;
        return &owned.decl;
    }

    fn rebuildBehaviorEntries(self: *Runtime, node: ?*const scene_document.SceneNode) void {
        self.clearBehaviorEntries();
        const selected = node orelse return;
        for (selected.behaviors) |attachment| {
            var declaration_index: ?usize = null;
            for (self.scripts.definitions.items, 0..) |definition, index| {
                if (!definition.valid) continue;
                const owned = definition.declaration orelse continue;
                if (std.mem.eql(u8, owned.decl.name, attachment.name)) {
                    declaration_index = index;
                    break;
                }
            }
            const name = self.allocator.dupe(u8, attachment.name) catch continue;
            self.behavior_entries.append(self.allocator, .{
                .name = name,
                .declaration_index = declaration_index,
                .attached = true,
            }) catch self.allocator.free(name);
        }
        for (self.scripts.definitions.items, 0..) |definition, index| {
            if (!definition.valid) continue;
            const owned = definition.declaration orelse continue;
            var already_listed = false;
            for (self.behavior_entries.items) |entry| {
                if (std.mem.eql(u8, entry.name, owned.decl.name)) {
                    already_listed = true;
                    break;
                }
            }
            if (already_listed) continue;
            const name = self.allocator.dupe(u8, owned.decl.name) catch continue;
            self.behavior_entries.append(self.allocator, .{
                .name = name,
                .declaration_index = index,
                .attached = false,
            }) catch self.allocator.free(name);
        }
    }

    fn rebuildBehaviorEntriesMulti(self: *Runtime) void {
        self.clearBehaviorEntries();
        for (self.state.selectedIds()) |id| {
            const node = self.state.document.findNodeConst(id) orelse continue;
            for (node.behaviors) |attachment| {
                var already_listed = false;
                for (self.behavior_entries.items) |entry| {
                    if (std.mem.eql(u8, entry.name, attachment.name)) {
                        already_listed = true;
                        break;
                    }
                }
                if (already_listed) continue;
                var declaration_index: ?usize = null;
                for (self.scripts.definitions.items, 0..) |definition, index| {
                    if (!definition.valid) continue;
                    const owned = definition.declaration orelse continue;
                    if (std.mem.eql(u8, owned.decl.name, attachment.name)) {
                        declaration_index = index;
                        break;
                    }
                }
                const name = self.allocator.dupe(u8, attachment.name) catch continue;
                self.behavior_entries.append(self.allocator, .{
                    .name = name,
                    .declaration_index = declaration_index,
                    .attached = true,
                }) catch self.allocator.free(name);
            }
        }
    }

    fn storedBehaviorValue(attachment: *const scene_document.BehaviorAttachment, name: []const u8) ?ecs.Value {
        for (attachment.params) |param| {
            if (std.mem.eql(u8, param.name, name)) return param.value;
        }
        return null;
    }

    fn behaviorKindAcceptsValue(kind: behavior_schema.ParamKind, value: ecs.Value) bool {
        return switch (kind) {
            .number => value == .f64 or value == .f32 or value == .i64 or value == .u64,
            .boolean => value == .boolean,
            else => value == .bytes,
        };
    }

    fn behaviorInvalidOverrideSuffix(param: *const behavior_schema.ParamDecl, value: ecs.Value) []const u8 {
        if (!behaviorKindAcceptsValue(param.kind, value)) return " (type changed)";
        return switch (param.kind) {
            .enumeration => " (invalid option)",
            .number => " (out of range)",
            else => " (invalid)",
        };
    }

    fn setSelectedBehaviorField(
        self: *Runtime,
        node: *scene_document.SceneNode,
        schema_index: usize,
        field_index: i32,
        raw_text: []const u8,
    ) void {
        const entry = self.behaviorEntryAt(schema_index) orelse return;
        if (!entry.attached) return;
        const declaration = self.declarationForBehaviorEntry(entry) orelse {
            self.setStatusFmt("Behavior {s} is unresolved; stored values are preserved", .{entry.name});
            return;
        };
        if (field_index < 0) return;
        const param_index: usize = @intCast(field_index);
        if (param_index >= declaration.params.len) {
            self.setStatusFmt("Stored {s} value is preserved; use Def to clear it", .{entry.name});
            return;
        }
        const param = &declaration.params[param_index];
        var parsed = behavior_schema.parseValue(self.allocator, param, raw_text) catch |err| {
            self.setStatusFmt("Invalid {s}.{s}: {s}", .{ entry.name, param.name, @errorName(err) });
            return;
        };
        defer parsed.deinit(self.allocator);
        const default_value = behavior_schema.resolveValue(param, null);
        if (behavior_schema.valueEql(parsed.value, default_value)) {
            const changed = self.state.clearNodeBehaviorParam(node.id, entry.name, param.name) catch |err| {
                self.setStatusFmt("Clear behavior override failed: {s}", .{@errorName(err)});
                return;
            };
            if (changed) {
                self.preview_dirty = true;
                self.ui_model_dirty = true;
            }
            self.setStatusFmt("Updated {s}.{s} (default)", .{ entry.name, param.name });
            return;
        }
        const changed = self.state.setNodeBehaviorParam(node.id, entry.name, param.name, parsed.value) catch |err| {
            self.setStatusFmt("Set behavior parameter failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Updated {s}.{s}", .{ entry.name, param.name });
        }
    }

    fn resetSelectedBehaviorField(
        self: *Runtime,
        node: *scene_document.SceneNode,
        schema_index: usize,
        field_index: i32,
    ) void {
        const entry = self.behaviorEntryAt(schema_index) orelse return;
        if (!entry.attached or field_index < 0) return;
        const field: usize = @intCast(field_index);
        const declaration = self.declarationForBehaviorEntry(entry);
        const attachment = self.state.document.findBehaviorConst(node.id, entry.name) orelse return;
        var param_name: ?[]const u8 = null;
        if (declaration) |decl| {
            if (field < decl.params.len) {
                param_name = decl.params[field].name;
            } else {
                var orphan_index = field - decl.params.len;
                for (attachment.params) |stored| {
                    if (decl.findParam(stored.name) != null) continue;
                    if (orphan_index == 0) {
                        param_name = stored.name;
                        break;
                    }
                    orphan_index -= 1;
                }
            }
        } else if (field < attachment.params.len) {
            param_name = attachment.params[field].name;
        }
        const name = param_name orelse {
            self.setStatusFmt("Behavior data on {s} is preserved and not reset here", .{entry.name});
            return;
        };
        const changed = self.state.clearNodeBehaviorParam(node.id, entry.name, name) catch |err| {
            self.setStatusFmt("Reset behavior parameter failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Reset {s}.{s}", .{ entry.name, name });
        }
    }

    fn nextSiblingId(self: *Runtime, node_id: Id) ?Id {
        const node = self.state.document.findNodeConst(node_id) orelse return null;
        const index = self.state.document.nodeIndex(node_id) orelse return null;
        for (self.state.document.nodes.items[index + 1 ..]) |candidate| {
            if (candidate.parent == null and node.parent == null) return candidate.id;
            if (candidate.parent != null and node.parent != null and candidate.parent.?.eql(node.parent.?)) return candidate.id;
        }
        return null;
    }

    fn previousSiblingId(self: *Runtime, node_id: Id) ?Id {
        const node = self.state.document.findNodeConst(node_id) orelse return null;
        const index = self.state.document.nodeIndex(node_id) orelse return null;
        var previous: ?Id = null;
        for (self.state.document.nodes.items[0..index]) |candidate| {
            if (candidate.parent == null and node.parent == null) {
                previous = candidate.id;
            } else if (candidate.parent != null and node.parent != null and candidate.parent.?.eql(node.parent.?)) {
                previous = candidate.id;
            }
        }
        return previous;
    }

    fn duplicateSelected(self: *Runtime) void {
        if (self.prefab_selection != null) {
            self.setStatus("Select the prefab instance node to duplicate; child variations are prefab overrides");
            return;
        }
        const selected = self.state.selectedIds();
        if (selected.len == 0) {
            self.setStatus("Select a node to duplicate");
            return;
        }
        if (selected.len == 1) {
            const node = self.selectedNode() orelse return;
            var new_id = Id.fromWords(0xED17000C, self.next_node_id);
            while (self.state.document.findNodeConst(new_id) != null) {
                self.next_node_id += 1;
                new_id = Id.fromWords(0xED17000C, self.next_node_id);
            }
            self.next_node_id += 1;
            const created = self.state.duplicateNode(node.id, new_id) catch |err| {
                self.setStatusFmt("Duplicate node failed: {s}", .{@errorName(err)});
                return;
            };
            if (created != null) {
                self.preview_dirty = true;
                self.ui_model_dirty = true;
                self.setStatusFmt("Duplicated {s}", .{node.name});
            }
            return;
        }
        var clipboard = editor.history.Clipboard.init(self.allocator);
        defer clipboard.deinit();
        _ = clipboard.capture(&self.state.document, selected) catch |err| {
            self.setStatusFmt("Duplicate failed: {s}", .{@errorName(err)});
            return;
        };
        const root_count = clipboard.rootCount();
        if (root_count == 0) return;
        const new_ids = self.allocator.alloc(Id, root_count) catch return;
        defer self.allocator.free(new_ids);
        const parents = self.allocator.alloc(?Id, root_count) catch return;
        defer self.allocator.free(parents);
        for (0..root_count) |index| {
            new_ids[index] = self.allocateNodeId(0xED17000C);
            parents[index] = clipboard.rootParentAt(index);
        }
        self.state.pasteClipboard(&clipboard, new_ids, parents, true, "Duplicate nodes") catch |err| {
            self.setStatusFmt("Duplicate node failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.setStatusFmt("Duplicated {d} nodes", .{root_count});
    }

    fn allocateNodeId(self: *Runtime, prefix: u32) Id {
        var id = Id.fromWords(prefix, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(prefix, self.next_node_id);
        }
        self.next_node_id += 1;
        return id;
    }

    fn copySelectedNodes(self: *Runtime) void {
        if (self.prefab_selection != null) {
            self.setStatus("Select the prefab instance node to copy; child variations are prefab overrides");
            return;
        }
        const selected = self.state.selectedIds();
        if (selected.len == 0) {
            self.setStatus("Select a node to copy");
            return;
        }
        const clipboard = if (self.node_clipboard) |*value| value else return;
        const count = clipboard.capture(&self.state.document, selected) catch |err| {
            self.setStatusFmt("Copy failed: {s}", .{@errorName(err)});
            return;
        };
        if (count == 0) return;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Copied {d} node(s) to clipboard", .{count});
    }

    fn cutSelectedNodes(self: *Runtime) void {
        if (self.prefab_selection != null) {
            self.setStatus("Select the prefab instance node to cut; child variations are prefab overrides");
            return;
        }
        const selected = self.state.selectedIds();
        if (selected.len == 0) {
            self.setStatus("Select a node to cut");
            return;
        }
        for (selected) |id| {
            if (self.state.document.findNodeConst(id)) |node| {
                if (node.locked) {
                    self.setStatus("Cannot cut locked nodes");
                    return;
                }
            }
        }
        const clipboard = if (self.node_clipboard) |*value| value else return;
        _ = clipboard.capture(&self.state.document, selected) catch |err| {
            self.setStatusFmt("Cut failed: {s}", .{@errorName(err)});
            return;
        };
        const ids = self.allocator.dupe(Id, selected) catch return;
        defer self.allocator.free(ids);
        const removed = self.state.removeNodes(ids, "Cut nodes") catch |err| {
            self.setStatusFmt("Cut failed: {s}", .{@errorName(err)});
            return;
        };
        if (removed > 0) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Cut {d} node(s)", .{removed});
        }
    }

    fn pasteNodesFromClipboard(self: *Runtime) void {
        const clipboard = if (self.node_clipboard) |*value| value else return;
        const root_count = clipboard.rootCount();
        if (root_count == 0) {
            self.setStatus("Clipboard is empty");
            return;
        }
        var target_parent: ?Id = null;
        if (self.selectedNode()) |node| {
            if (node.locked) {
                self.setStatus("Target node is locked");
                return;
            }
            target_parent = node.id;
        }
        const new_ids = self.allocator.alloc(Id, root_count) catch return;
        defer self.allocator.free(new_ids);
        const parents = self.allocator.alloc(?Id, root_count) catch return;
        defer self.allocator.free(parents);
        for (0..root_count) |index| {
            new_ids[index] = self.allocateNodeId(0xED17000D);
            parents[index] = target_parent;
        }
        self.state.pasteClipboard(clipboard, new_ids, parents, false, "Paste nodes") catch |err| {
            self.setStatusFmt("Paste failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.setStatusFmt("Pasted {d} node(s)", .{root_count});
    }

    fn toggleSelectedLock(self: *Runtime) void {
        const node = self.selectedNode() orelse {
            self.setStatus("Select a node to lock or unlock");
            return;
        };
        const next_locked = !node.locked;
        const changed = self.state.setNodeLocked(node.id, next_locked) catch |err| {
            self.setStatusFmt("lock failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            if (next_locked) {
                self.setStatusFmt("Locked {s}", .{node.name});
            } else {
                self.setStatusFmt("Unlocked {s}", .{node.name});
            }
        }
    }

    fn reorderSelectedSibling(self: *Runtime, direction: i32) void {
        const node = self.selectedNode() orelse {
            self.setStatus("Select a node to reorder");
            return;
        };
        if (node.locked) {
            self.setStatus("Node is locked");
            return;
        }
        const before_id = if (direction < 0) blk: {
            const previous = self.previousSiblingId(node.id) orelse {
                self.setStatus("Node is already first among siblings");
                return;
            };
            break :blk previous;
        } else blk: {
            const next = self.nextSiblingId(node.id) orelse {
                self.setStatus("Node is already last among siblings");
                return;
            };
            break :blk self.nextSiblingId(next);
        };
        const new_parent = node.parent;
        const changed = self.state.moveNode(node.id, new_parent, before_id) catch |err| {
            self.setStatusFmt("reorder failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Reordered {s}", .{node.name});
        }
    }

    fn outdentSelectedNode(self: *Runtime) void {
        const node = self.selectedNode() orelse {
            self.setStatus("Select a node to outdent");
            return;
        };
        if (node.locked) {
            self.setStatus("Node is locked");
            return;
        }
        const parent_id = node.parent orelse {
            self.setStatus("Node is already at root");
            return;
        };
        const parent = self.state.document.findNodeConst(parent_id) orelse return;
        if (parent.locked) {
            self.setStatus("Parent node is locked");
            return;
        }
        const before_id = self.nextSiblingId(parent_id);
        const changed = self.state.moveNode(node.id, parent.parent, before_id) catch |err| {
            self.setStatusFmt("outdent failed: {s}", .{@errorName(err)});
            return;
        };
        if (changed) {
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.setStatusFmt("Outdented {s}", .{node.name});
        }
    }

    fn setTreeFilter(self: *Runtime, raw: []const u8) void {
        const text = std.mem.trim(u8, raw, " \t\r\n");
        const length = @min(text.len, self.tree_filter.len - 1);
        @memset(&self.tree_filter, 0);
        @memcpy(self.tree_filter[0..length], text[0..length]);
        self.tree_filter_len = length;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        if (length == 0) {
            self.setStatus("Scene filter cleared");
        } else {
            self.setStatusFmt("Scene filter: {s}", .{self.tree_filter[0..length]});
        }
    }

    fn clearTreeFilter(self: *Runtime) void {
        self.tree_filter_len = 0;
        @memset(&self.tree_filter, 0);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatus("Scene filter cleared");
    }

    fn syncUi(self: *Runtime) void {
        if (self.player_mode) return;
        self.syncEditorShell();
    }

    fn findOrCreateCamera(world: *ecs.World, fallback: *?ecs.Entity) !ecs.Entity {
        var query3d = try world.query(.{comp.Camera3D}, .{});
        if (query3d.next()) |item| return item.entity;
        var query2d = try world.query(.{comp.Camera2D}, .{});
        if (query2d.next()) |item| return item.entity;
        return createEditorFreeCamera(world, fallback);
    }

    /// Dedicated runtime-only editor camera used when a scene has no sole authored camera to
    /// adopt. It is never added to the scene document, so it cannot become a node or be saved.
    fn createEditorFreeCamera(world: *ecs.World, fallback: *?ecs.Entity) !ecs.Entity {
        if (fallback.*) |entity| {
            if (world.isAlive(entity)) return entity;
        }
        const entity = try world.spawn();
        try world.set(entity, comp.Camera3D{
            .eye = .{ 6.0, 4.2, 8.0 },
            .target = .{ 0.0, 0.8, 0.0 },
            .fov_degrees = 48.0,
            .near = 0.05,
            .far = 200.0,
            .layer_mask = 2,
            .background = .{ .r = 0.045, .g = 0.07, .b = 0.11, .a = 1 },
        });
        fallback.* = entity;
        return entity;
    }

    fn loadMeshFiles(self: *Runtime, mesh_files: []const MeshFile) !void {
        for (mesh_files) |mesh_file| {
            if (mesh_file.name.len == 0) continue;
            if (self.cooked_pack) |*pack| {
                var packed_count: usize = 0;
                for (pack.meshes.items) |mesh| {
                    const exact = std.mem.eql(u8, mesh.name, mesh_file.name);
                    const prefixed = mesh.name.len > mesh_file.name.len and
                        std.mem.startsWith(u8, mesh.name, mesh_file.name) and
                        mesh.name[mesh_file.name.len] == '/';
                    if (!exact and !prefixed) continue;
                    const handle = if (self.gpu)
                        self.assets.addMesh(&self.renderer, .{ .vertices = mesh.vertices, .indices = mesh.indices }) catch continue
                    else blk: {
                        try self.assets.meshes.append(self.allocator, .{ .gpu = std.mem.zeroes(rhi.GpuMesh), .bounds_radius = 0.5 });
                        break :blk @as(u32, @intCast(self.assets.meshes.items.len));
                    };
                    self.scripts.addMeshName(mesh.name, handle) catch {};
                    try self.meshes.append(self.allocator, .{
                        .name = try self.allocator.dupe(u8, mesh.name),
                        .base_name = try self.allocator.dupe(u8, mesh_file.name),
                        .path = try self.allocator.dupe(u8, mesh_file.path),
                        .handle = handle,
                        .scale = mesh_file.scale,
                        .fit = mesh_file.fit,
                    });
                    packed_count += 1;
                }
                if (packed_count > 0) continue;
            }
            var arena = std.heap.ArenaAllocator.init(self.allocator);
            defer arena.deinit();
            var parts: std.ArrayList(ParsedMeshPart) = .empty;
            parseMeshParts(arena.allocator(), mesh_file.name, mesh_file.path, mesh_file.bytes, mesh_file.scale, mesh_file.fit, &parts) catch |err| {
                if (comptime builtin.target.os.tag != .freestanding) {
                    std.debug.print("loomis-editor: mesh asset {s} failed: {s}\n", .{ mesh_file.path, @errorName(err) });
                }
                continue;
            };
            for (parts.items) |part| {
                const handle = if (self.gpu)
                    self.assets.addMesh(&self.renderer, part.data) catch continue
                else blk: {
                    try self.assets.meshes.append(self.allocator, .{ .gpu = std.mem.zeroes(rhi.GpuMesh), .bounds_radius = 0.5 });
                    break :blk @as(u32, @intCast(self.assets.meshes.items.len));
                };
                self.scripts.addMeshName(part.name, handle) catch {};
                try self.meshes.append(self.allocator, .{
                    .name = try self.allocator.dupe(u8, part.name),
                    .base_name = try self.allocator.dupe(u8, mesh_file.name),
                    .path = try self.allocator.dupe(u8, mesh_file.path),
                    .handle = handle,
                    .scale = mesh_file.scale,
                    .fit = mesh_file.fit,
                });
            }
        }
    }

    fn readCamera2D(node: *const scene_document.SceneNode) comp.Camera2D {
        var camera = comp.Camera2D{};
        for (node.components) |component| {
            if (!std.mem.eql(u8, component.name, "render.Camera2D")) continue;
            for (component.fields) |field| {
                if (std.mem.eql(u8, field.name, "center")) {
                    if (field.value == .bytes and field.value.bytes.len == @sizeOf([2]f32)) {
                        camera.center = @as(*align(1) const [2]f32, @ptrCast(field.value.bytes.ptr)).*;
                    }
                } else if (std.mem.eql(u8, field.name, "half_height")) {
                    if (field.value == .f32) camera.half_height = field.value.f32;
                } else if (std.mem.eql(u8, field.name, "layer_mask")) {
                    if (field.value == .u64) camera.layer_mask = @intCast(@min(field.value.u64, std.math.maxInt(u32)));
                } else if (std.mem.eql(u8, field.name, "background")) {
                    if (field.value == .bytes and field.value.bytes.len == @sizeOf([4]f32)) {
                        const rgba = @as(*align(1) const [4]f32, @ptrCast(field.value.bytes.ptr)).*;
                        camera.background = .{ .r = rgba[0], .g = rgba[1], .b = rgba[2], .a = rgba[3] };
                    }
                }
            }
            break;
        }
        return camera;
    }

    fn addCamera2DNode(self: *Runtime) void {
        self.addCamera2DNodeForView(.{ 0.0, 0.0 }, 6.0);
    }

    fn addCamera2DNodeForView(self: *Runtime, initial_center: [2]f32, initial_half_height: f32) void {
        var id = Id.fromWords(0xED17000A, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(0xED17000A, self.next_node_id);
        }
        self.next_node_id += 1;
        const center = [_]f32{ initial_center[0], initial_center[1] };
        const background = [_]f32{ 0.078, 0.11, 0.172, 1.0 };
        var fields = [_]model.FieldValue{
            .{ .name = "center", .value = .{ .bytes = std.mem.sliceAsBytes(&center) } },
            .{ .name = "half_height", .value = .{ .f32 = initial_half_height } },
            .{ .name = "layer_mask", .value = .{ .u64 = 1 } },
            .{ .name = "background", .value = .{ .bytes = std.mem.sliceAsBytes(&background) } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.Camera2D", .fields = &fields },
        };
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        const name = std.fmt.allocPrint(self.allocator, "Camera2D {d}", .{self.next_node_id}) catch return;
        defer self.allocator.free(name);
        const node = scene_document.SceneNode{
            .id = id,
            .parent = parent_id,
            .name = name,
            .kind = .camera2d,
            .components = &components,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("add camera2d failed: {s}", .{@errorName(err)});
            return;
        };
        self.active_camera_node_id = id;
        self.camera_manual_override = false;
        self.authored_camera_valid = false;
        self.editor_camera_2d = .{ .center = initial_center, .half_height = initial_half_height };
        self.camera_2d_manual = false;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Added Camera2D {s}", .{name});
    }

    fn setSelectedCamera2DField(self: *Runtime, field: i32, raw_text: []const u8) void {
        const node_id = self.state.selection orelse {
            self.setStatus("Select a Camera2D node first");
            return;
        };
        const node = self.state.document.findNode(node_id) orelse return;
        if (node.kind != .camera2d) {
            self.setStatus("Selected node is not a Camera2D");
            return;
        }
        const text = std.mem.trim(u8, raw_text, " \t\r\n");
        if (text.len == 0) {
            self.setStatus("Camera2D field cannot be empty");
            return;
        }
        var camera = readCamera2D(node);
        const field_name: []const u8 = switch (field) {
            0, 1 => "center",
            2 => "half_height",
            3 => "layer_mask",
            4, 5, 6 => "background",
            else => return,
        };
        const parsed = std.fmt.parseFloat(f64, text) catch {
            self.setStatusFmt("Invalid number for camera2d.{s}: {s}", .{ field_name, text });
            return;
        };
        if (!std.math.isFinite(parsed)) {
            self.setStatusFmt("Invalid number for camera2d.{s}: {s}", .{ field_name, text });
            return;
        }
        var center_value: [2]f32 = camera.center;
        var bg_value: [4]f32 = .{ camera.background.r, camera.background.g, camera.background.b, camera.background.a };
        var value: ecs.Value = undefined;
        var label: []const u8 = "";
        switch (field) {
            0 => {
                camera.center[0] = @floatCast(parsed);
                center_value = camera.center;
                value = .{ .bytes = std.mem.sliceAsBytes(&center_value) };
                label = "center.x";
            },
            1 => {
                camera.center[1] = @floatCast(parsed);
                center_value = camera.center;
                value = .{ .bytes = std.mem.sliceAsBytes(&center_value) };
                label = "center.y";
            },
            2 => {
                camera.half_height = @floatCast(std.math.clamp(parsed, 0.125, 4096.0));
                value = .{ .f32 = camera.half_height };
                label = "half_height";
            },
            3 => {
                if (parsed < 0) {
                    self.setStatus("camera2d.layer_mask must be non-negative");
                    return;
                }
                const mask: u64 = @intFromFloat(@min(parsed, @as(f64, @floatFromInt(std.math.maxInt(u32)))));
                camera.layer_mask = @intCast(mask);
                value = .{ .u64 = mask };
                label = "layer_mask";
            },
            4 => {
                camera.background.r = @floatCast(std.math.clamp(parsed, 0.0, 1.0));
                bg_value = .{ camera.background.r, camera.background.g, camera.background.b, camera.background.a };
                value = .{ .bytes = std.mem.sliceAsBytes(&bg_value) };
                label = "background.r";
            },
            5 => {
                camera.background.g = @floatCast(std.math.clamp(parsed, 0.0, 1.0));
                bg_value = .{ camera.background.r, camera.background.g, camera.background.b, camera.background.a };
                value = .{ .bytes = std.mem.sliceAsBytes(&bg_value) };
                label = "background.g";
            },
            else => {
                camera.background.b = @floatCast(std.math.clamp(parsed, 0.0, 1.0));
                bg_value = .{ camera.background.r, camera.background.g, camera.background.b, camera.background.a };
                value = .{ .bytes = std.mem.sliceAsBytes(&bg_value) };
                label = "background.b";
            },
        }
        _ = self.state.setNodeField(node_id, "render.Camera2D", field_name, value) catch |err| {
            self.setStatusFmt("camera2d field failed: {s}", .{@errorName(err)});
            return;
        };
        if (self.active_camera_node_id != null and self.active_camera_node_id.?.eql(node_id)) {
            const current = readCamera2D(node);
            self.editor_camera_2d.center = current.center;
            self.editor_camera_2d.half_height = current.half_height;
            self.camera_2d_manual = false;
        }
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Updated camera2d.{s}", .{label});
    }
    pub fn reloadPrefabSource(self: *Runtime, name: []const u8, bytes: []const u8) bool {
        const source = self.project.findPrefab(name) orelse return false;
        if (bytes.len == 0) {
            source.status = .missing;
            source.setDiagnostic(self.allocator, "prefab file missing or empty");
            self.asset_catalog_dirty = true;
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            _ = self.validateProjectInternal(false);
            self.setStatusFmt("Reload prefab {s} failed: file missing", .{name});
            return false;
        }
        var decoded = prefab_mod.decodeSource(self.allocator, bytes, self.definitions) catch |err| {
            source.status = .invalid;
            const message = std.fmt.allocPrint(self.allocator, "prefab file malformed: {s}", .{@errorName(err)}) catch "prefab file malformed";
            defer self.allocator.free(message);
            source.setDiagnostic(self.allocator, message);
            self.asset_catalog_dirty = true;
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            _ = self.validateProjectInternal(false);
            self.setStatusFmt("Reload prefab {s} failed: {s}", .{ name, @errorName(err) });
            return false;
        };
        defer decoded.deinit(self.allocator);
        if (!std.mem.eql(u8, decoded.name, name)) {
            source.status = .invalid;
            const message = std.fmt.allocPrint(self.allocator, "prefab name '{s}' does not match manifest name '{s}'", .{ decoded.name, name }) catch "prefab name mismatch";
            defer self.allocator.free(message);
            source.setDiagnostic(self.allocator, message);
            self.asset_catalog_dirty = true;
            self.preview_dirty = true;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
            _ = self.validateProjectInternal(false);
            self.setStatusFmt("Reload prefab {s} failed: name mismatch", .{name});
            return false;
        }
        source.document.deinit();
        source.document = decoded.document;
        decoded.document = scene_document.SceneDocument.init(self.allocator);
        source.status = .ok;
        source.setDiagnostic(self.allocator, "");
        if (source.description.len != 0) self.allocator.free(source.description);
        source.description = self.allocator.dupe(u8, decoded.description) catch &.{};
        source.preview_color = decoded.preview_color;
        source.dirty = false;
        self.asset_catalog_dirty = true;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        _ = self.validateProjectInternal(false);
        if (self.prefab_edit != null and std.mem.eql(u8, self.prefab_edit.?.name, name)) {
            self.setStatusFmt("Reloaded prefab source {s}; finish editing to apply it to the scene", .{name});
        } else {
            self.setStatusFmt("Reloaded prefab {s}; instances updated", .{name});
        }
        return true;
    }

    pub fn reloadMeshSource(self: *Runtime, path: []const u8, bytes: []const u8) bool {
        self.asset_catalog_dirty = true;
        var existing: std.ArrayList(usize) = .empty;
        defer existing.deinit(self.allocator);
        for (self.meshes.items, 0..) |mesh, index| {
            if (std.mem.eql(u8, mesh.path, path)) existing.append(self.allocator, index) catch return false;
        }
        if (existing.items.len == 0) return false;
        const base_name = self.meshes.items[existing.items[0]].base_name;
        const scale = self.meshes.items[existing.items[0]].scale;
        const fit = self.meshes.items[existing.items[0]].fit;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        var parts: std.ArrayList(ParsedMeshPart) = .empty;
        parseMeshParts(arena.allocator(), base_name, path, bytes, scale, fit, &parts) catch |err| {
            self.setStatusFmt("Mesh {s} reload failed: {s}", .{ path, @errorName(err) });
            return false;
        };
        if (parts.items.len == 0) return false;
        for (parts.items, 0..) |part, part_index| {
            if (part_index < existing.items.len) {
                const entry = &self.meshes.items[existing.items[part_index]];
                if (self.gpu) {
                    self.assets.replaceMesh(&self.renderer, entry.handle, part.data) catch |err| {
                        self.setStatusFmt("Mesh {s} upload failed: {s}", .{ path, @errorName(err) });
                        return false;
                    };
                }
                self.scripts.addMeshName(part.name, entry.handle) catch {};
            } else {
                const handle = if (self.gpu)
                    self.assets.addMesh(&self.renderer, part.data) catch continue
                else blk: {
                    self.assets.meshes.append(self.allocator, .{ .gpu = std.mem.zeroes(rhi.GpuMesh), .bounds_radius = 0.5 }) catch continue;
                    break :blk @as(u32, @intCast(self.assets.meshes.items.len));
                };
                self.scripts.addMeshName(part.name, handle) catch {};
                self.meshes.append(self.allocator, .{
                    .name = self.allocator.dupe(u8, part.name) catch continue,
                    .base_name = self.allocator.dupe(u8, base_name) catch continue,
                    .path = self.allocator.dupe(u8, path) catch continue,
                    .handle = handle,
                    .scale = scale,
                    .fit = fit,
                }) catch {};
            }
        }
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Reloaded mesh {s} ({d} part(s))", .{ path, parts.items.len });
        return true;
    }

    pub fn reloadModelDefinition(self: *Runtime, name: []const u8, source: []const u8) bool {
        self.asset_catalog_dirty = true;
        if (builtin_definitions.len > self.definitions.len) return false;
        var definition_index: ?usize = null;
        for (self.definitions, 0..) |definition, index| {
            if (std.mem.eql(u8, definition.name, name)) {
                definition_index = index;
                break;
            }
        }
        const index = definition_index orelse return false;
        if (index < builtin_definitions.len) return false;
        const parsed_index = index - builtin_definitions.len;
        if (parsed_index >= self.model_definitions.items.len) return false;
        var parsed = model_definition.parse(self.allocator, source) catch |err| {
            self.setStatusFmt("Model definition {s} reload failed: {s}", .{ name, @errorName(err) });
            return false;
        };
        const previous = &self.model_definitions.items[parsed_index];
        if (parsed.specs.len != previous.specs.len or !std.mem.eql(u8, parsed.name, previous.name)) {
            parsed.deinit();
            self.setStatusFmt("Model definition {s} reload rejected: parameters changed", .{name});
            return false;
        }
        for (parsed.specs, previous.specs) |new_spec, old_spec| {
            if (!std.mem.eql(u8, new_spec.name, old_spec.name) or new_spec.kind != old_spec.kind) {
                parsed.deinit();
                self.setStatusFmt("Model definition {s} reload rejected: parameter schema changed", .{name});
                return false;
            }
        }
        previous.deinit();
        previous.* = parsed;
        self.definitions[index] = previous.definition();
        self.definitions[index].version = 2;
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Reloaded model definition {s}", .{name});
        return true;
    }

    pub fn reloadTextureSource(self: *Runtime, path: []const u8, bytes: []const u8) bool {
        self.asset_catalog_dirty = true;
        const image = decodeImage(self.allocator, bytes) catch {
            self.setStatusFmt("Texture {s} reload failed (invalid PPM/PGM/PNG)", .{path});
            return false;
        };
        var image_owned = image;
        var target_index: ?usize = null;
        for (self.textures.items, 0..) |texture, index| {
            if (std.mem.eql(u8, texture.path, path) or std.mem.eql(u8, texture.name, path)) {
                target_index = index;
                break;
            }
        }
        const stem = std.fs.path.stem(path);
        if (target_index == null) {
            for (self.textures.items, 0..) |texture, index| {
                if (std.mem.eql(u8, texture.name, stem) or std.mem.eql(u8, std.fs.path.stem(texture.path), stem)) {
                    target_index = index;
                    break;
                }
            }
        }
        const handle: types.TextureHandle = if (self.gpu and self.renderer.initialized)
            self.renderer.createTextureRgba(image_owned.width, image_owned.height, image_owned.rgba) catch |err| {
                image_owned.deinit(self.allocator);
                self.setStatusFmt("Texture {s} upload failed: {s}", .{ path, @errorName(err) });
                return false;
            }
        else
            .{};
        const old_handle: types.TextureHandle = if (target_index) |index| self.textures.items[index].handle else .{};
        if (target_index) |index| {
            if (self.textures.items[index].rgba.len != 0) self.allocator.free(self.textures.items[index].rgba);
            self.textures.items[index].handle = handle;
            self.textures.items[index].width = image_owned.width;
            self.textures.items[index].height = image_owned.height;
            self.textures.items[index].rgba = image_owned.rgba;
            self.ui_textures.registerOrUpdate(
                loomis.ui.texture.idFromName(self.textures.items[index].name),
                image_owned.width,
                image_owned.height,
                handle,
            ) catch {};
            self.ui_textures.registerOrUpdate(
                loomis.ui.texture.idFromName(self.textures.items[index].path),
                image_owned.width,
                image_owned.height,
                handle,
            ) catch {};
        } else {
            const name_copy = self.allocator.dupe(u8, stem) catch {
                image_owned.deinit(self.allocator);
                if (handle.id != 0) self.renderer.destroyTexture(handle);
                return false;
            };
            const path_copy = self.allocator.dupe(u8, path) catch {
                self.allocator.free(name_copy);
                image_owned.deinit(self.allocator);
                if (handle.id != 0) self.renderer.destroyTexture(handle);
                return false;
            };
            self.textures.append(self.allocator, .{
                .name = name_copy,
                .path = path_copy,
                .handle = handle,
                .width = image_owned.width,
                .height = image_owned.height,
                .rgba = image_owned.rgba,
            }) catch {
                self.allocator.free(name_copy);
                self.allocator.free(path_copy);
                image_owned.deinit(self.allocator);
                if (handle.id != 0) self.renderer.destroyTexture(handle);
                return false;
            };
            const added = &self.textures.items[self.textures.items.len - 1];
            self.ui_textures.registerOrUpdate(
                loomis.ui.texture.idFromName(added.name),
                added.width,
                added.height,
                added.handle,
            ) catch {};
            self.ui_textures.registerOrUpdate(
                loomis.ui.texture.idFromName(added.path),
                added.width,
                added.height,
                added.handle,
            ) catch {};
        }
        // Scene entities cache raw GPU handles; repoint them before releasing the old texture.
        if (self.preview.world()) |world| {
            self.resolveSpriteTextures(world);
            self.applyAuthoredTilemapsToSession(&self.preview);
        }
        if (self.play.world()) |world| {
            self.resolveSpriteTextures(world);
            self.applyAuthoredTilemapsToSession(&self.play);
        }
        if (self.gpu and self.renderer.initialized and old_handle.id != 0 and old_handle.id != handle.id) {
            self.renderer.destroyTexture(old_handle);
        }
        self.ui_atlas_version +%= 1;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Reloaded texture {s} ({d}x{d})", .{ path, image_owned.width, image_owned.height });
        return true;
    }

    fn findReferenceTexture(self: *const Runtime, path: []const u8) ?*const EditorTexture {
        for (self.textures.items) |*texture| {
            if (std.mem.eql(u8, texture.path, path) or std.mem.eql(u8, texture.name, path)) return texture;
        }
        const stem = std.fs.path.stem(path);
        for (self.textures.items) |*texture| {
            if (std.mem.eql(u8, texture.name, stem) or std.mem.eql(u8, std.fs.path.stem(texture.path), stem)) return texture;
        }
        return null;
    }

    fn drawReferenceOverlay(self: *Runtime, rx: i32, ry: i32, rw: i32, rh: i32) void {
        const reference = self.state.document.reference orelse return;
        if (!reference.visible) return;
        const opacity = std.math.clamp(reference.opacity, 0.0, 1.0);
        if (opacity <= 0.001) return;
        const texture = self.findReferenceTexture(reference.asset_path) orelse return;
        if (texture.width == 0 or texture.height == 0) return;
        const view_w: f32 = @floatFromInt(@max(rw, 1));
        const view_h: f32 = @floatFromInt(@max(rh, 1));
        const aspect = @as(f32, @floatFromInt(texture.width)) / @as(f32, @floatFromInt(texture.height));
        var quad_w = view_w * 0.68;
        var quad_h = quad_w / aspect;
        const max_h = view_h * 0.72;
        if (quad_h > max_h) {
            quad_h = max_h;
            quad_w = quad_h * aspect;
        }
        const center_x = @as(f32, @floatFromInt(rx)) + view_w * 0.5;
        const center_y = @as(f32, @floatFromInt(ry)) + view_h * 0.5;
        const x0 = center_x - quad_w * 0.5;
        const x1 = center_x + quad_w * 0.5;
        const y0 = center_y - quad_h * 0.5;
        const y1 = center_y + quad_h * 0.5;
        const color = types.Color{ .r = 1, .g = 1, .b = 1, .a = opacity };
        const vertices = [_]types.Vertex{
            .{ .position = .{ x0, y0, 0 }, .uv = .{ 0, 0 }, .color = color },
            .{ .position = .{ x1, y0, 0 }, .uv = .{ 1, 0 }, .color = color },
            .{ .position = .{ x1, y1, 0 }, .uv = .{ 1, 1 }, .color = color },
            .{ .position = .{ x0, y0, 0 }, .uv = .{ 0, 0 }, .color = color },
            .{ .position = .{ x1, y1, 0 }, .uv = .{ 1, 1 }, .color = color },
            .{ .position = .{ x0, y1, 0 }, .uv = .{ 0, 1 }, .color = color },
        };
        self.renderer.beginOverlay(self.width, self.height);
        const screen = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(&vertices, texture.handle, screen, false);
    }

    fn drawBoxSelectionOverlay(self: *Runtime) void {
        if (self.state.playing) return;
        const drag = self.box_select orelse return;
        const x0 = @min(drag.start_x, drag.current_x);
        const x1 = @max(drag.start_x, drag.current_x);
        const y0 = @min(drag.start_y, drag.current_y);
        const y1 = @max(drag.start_y, drag.current_y);
        if (x1 - x0 < 1.0 and y1 - y0 < 1.0) return;
        self.overlay_vertices.clearRetainingCapacity();
        appendOverlayQuad(
            &self.overlay_vertices,
            self.allocator,
            .{ .x = x0, .y = y0 },
            .{ .x = x1, .y = y0 },
            .{ .x = x1, .y = y1 },
            .{ .x = x0, .y = y1 },
            .{ .r = 0.25, .g = 0.82, .b = 1.0, .a = 0.16 },
        );
        const border = types.Color{ .r = 0.35, .g = 0.88, .b = 1.0, .a = 0.9 };
        const thickness = @max(1.0, self.dp_ratio);
        appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = x0, .y = y0 }, .{ .x = x1, .y = y0 }, thickness, border);
        appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = x1, .y = y0 }, .{ .x = x1, .y = y1 }, thickness, border);
        appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = x1, .y = y1 }, .{ .x = x0, .y = y1 }, thickness, border);
        appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = x0, .y = y1 }, .{ .x = x0, .y = y0 }, thickness, border);
        self.renderer.beginOverlay(self.width, self.height);
        const screen = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), screen, false);
    }

    fn clipGridSegment(a: gizmo.ScreenPoint, b: gizmo.ScreenPoint, x0: f32, y0: f32, x1: f32, y1: f32) ?[2]gizmo.ScreenPoint {
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        var t0: f32 = 0;
        var t1: f32 = 1;
        const p = [4]f32{ -dx, dx, -dy, dy };
        const q = [4]f32{ a.x - x0, x1 - a.x, a.y - y0, y1 - a.y };
        for (0..4) |index| {
            if (@abs(p[index]) < 0.00001) {
                if (q[index] < 0) return null;
                continue;
            }
            const r = q[index] / p[index];
            if (p[index] < 0) {
                if (r > t1) return null;
                if (r > t0) t0 = r;
            } else {
                if (r < t0) return null;
                if (r < t1) t1 = r;
            }
        }
        return .{
            .{ .x = a.x + t0 * dx, .y = a.y + t0 * dy },
            .{ .x = a.x + t1 * dx, .y = a.y + t1 * dy },
        };
    }

    fn appendGridLine(self: *Runtime, a: gizmo.ScreenPoint, b: gizmo.ScreenPoint, x0: f32, y0: f32, x1: f32, y1: f32, thickness: f32, color: types.Color) void {
        const clipped = clipGridSegment(a, b, x0, y0, x1, y1) orelse return;
        appendOverlayLine(&self.overlay_vertices, self.allocator, clipped[0], clipped[1], thickness, color);
    }

    fn drawEditorGridOverlay(self: *Runtime, rx: i32, ry: i32, rw: i32, rh: i32) void {
        if (self.state.playing or !self.grid_visible or rw <= 0 or rh <= 0) return;
        self.overlay_vertices.clearRetainingCapacity();
        const x0: f32 = @floatFromInt(rx);
        const y0: f32 = @floatFromInt(ry);
        const x1 = x0 + @as(f32, @floatFromInt(rw));
        const y1 = y0 + @as(f32, @floatFromInt(rh));
        const base_step: f32 = if (self.snap_move > 0.0001) self.snap_move else 0.5;
        const thickness = @max(1.0, self.dp_ratio * 0.65);
        const grid_color = types.Color{ .r = 0.55, .g = 0.7, .b = 0.85, .a = 0.18 };
        const axis_color = types.Color{ .r = 0.72, .g = 0.83, .b = 0.97, .a = 0.34 };

        if (self.camera_matches_2d) {
            const viewport = self.viewport2D();
            const bounds = self.editor_camera_2d.bounds(viewport);
            const ppu = viewport_2d.pixelsPerUnit(self.editor_camera_2d, viewport);
            var step = base_step;
            var guard: usize = 0;
            while (step * ppu < 18.0 and step < 1.0e6 and guard < 32) : (guard += 1) step *= 2.0;
            var x = @floor(bounds.min_x / step) * step;
            var count: usize = 0;
            while (x <= bounds.max_x + step * 0.5 and count < 320) : ({
                x += step;
                count += 1;
            }) {
                const screen_x = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ x, bounds.min_y })[0];
                if (screen_x < x0 or screen_x > x1) continue;
                const is_axis = @abs(x) <= step * 0.001;
                appendGridLine(self, .{ .x = screen_x, .y = y0 }, .{ .x = screen_x, .y = y1 }, x0, y0, x1, y1, if (is_axis) thickness * 1.5 else thickness, if (is_axis) axis_color else grid_color);
            }
            var y = @floor(bounds.min_y / step) * step;
            count = 0;
            while (y <= bounds.max_y + step * 0.5 and count < 320) : ({
                y += step;
                count += 1;
            }) {
                const screen_y = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ bounds.min_x, y })[1];
                if (screen_y < y0 or screen_y > y1) continue;
                const is_axis = @abs(y) <= step * 0.001;
                appendGridLine(self, .{ .x = x0, .y = screen_y }, .{ .x = x1, .y = screen_y }, x0, y0, x1, y1, if (is_axis) thickness * 1.5 else thickness, if (is_axis) axis_color else grid_color);
            }
        } else if (self.currentCamera3D()) |camera| {
            const width: f32 = @floatFromInt(@max(rw, 1));
            const height: f32 = @floatFromInt(@max(rh, 1));
            const view_projection = scene_renderer.camera3DViewProjection(camera, width / height);
            const size = gizmo.ScreenSize{ .width = width, .height = height };
            const distance = vlength(vsub(self.camera_eye, self.camera_target));
            var step = base_step;
            var guard: usize = 0;
            while (step < distance / 18.0 and step < 1.0e6 and guard < 32) : (guard += 1) step *= 2.0;
            const cells: f32 = 12.0;
            const extent = step * cells;
            const center_x = @round(self.camera_target[0] / step) * step;
            const center_z = @round(self.camera_target[2] / step) * step;
            const min_x = center_x - extent;
            const max_x = center_x + extent;
            const min_z = center_z - extent;
            const max_z = center_z + extent;
            var x = min_x;
            var count: usize = 0;
            while (x <= max_x + step * 0.5 and count < 64) : ({
                x += step;
                count += 1;
            }) {
                const a = gizmo.projectToScreen(.{ x, 0, min_z }, view_projection, size) orelse continue;
                const b = gizmo.projectToScreen(.{ x, 0, max_z }, view_projection, size) orelse continue;
                const is_axis = @abs(x) <= step * 0.001;
                appendGridLine(self, .{ .x = a.x + x0, .y = a.y + y0 }, .{ .x = b.x + x0, .y = b.y + y0 }, x0, y0, x1, y1, if (is_axis) thickness * 1.5 else thickness, if (is_axis) axis_color else grid_color);
            }
            var z = min_z;
            count = 0;
            while (z <= max_z + step * 0.5 and count < 64) : ({
                z += step;
                count += 1;
            }) {
                const a = gizmo.projectToScreen(.{ min_x, 0, z }, view_projection, size) orelse continue;
                const b = gizmo.projectToScreen(.{ max_x, 0, z }, view_projection, size) orelse continue;
                const is_axis = @abs(z) <= step * 0.001;
                appendGridLine(self, .{ .x = a.x + x0, .y = a.y + y0 }, .{ .x = b.x + x0, .y = b.y + y0 }, x0, y0, x1, y1, if (is_axis) thickness * 1.5 else thickness, if (is_axis) axis_color else grid_color);
            }
        }

        if (self.overlay_vertices.items.len == 0) return;
        self.renderer.beginOverlay(self.width, self.height);
        const screen = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), screen, false);
    }

    fn drawGizmoOverlay(self: *Runtime, rx: i32, ry: i32, rw: i32, rh: i32) void {
        _ = rw;
        _ = rh;
        if (self.state.playing or self.state.gizmo == .none) return;
        const gizmo_frame = self.currentGizmoFrame() orelse return;
        self.overlay_vertices.clearRetainingCapacity();
        const offset_x: f32 = @floatFromInt(rx);
        const offset_y: f32 = @floatFromInt(ry);
        const origin = gizmo.ScreenPoint{ .x = gizmo_frame.origin.x + offset_x, .y = gizmo_frame.origin.y + offset_y };
        const held = self.active_gizmo_axis;
        const hub_color = types.Color{ .r = 0.9, .g = 0.94, .b = 1.0, .a = 0.9 };
        const ui_scale = @max(self.dp_ratio, 0.001);

        switch (self.state.gizmo) {
            .move => {
                for (gizmo_frame.arms) |maybe_arm| {
                    const arm = maybe_arm orelse continue;
                    const is_held = if (held) |axis| axis == arm.axis else false;
                    const color = overlayAxisColor(arm.axis, is_held);
                    const from = gizmo.ScreenPoint{ .x = arm.from.x + offset_x, .y = arm.from.y + offset_y };
                    const to = gizmo.ScreenPoint{ .x = arm.to.x + offset_x, .y = arm.to.y + offset_y };
                    appendOverlayLine(&self.overlay_vertices, self.allocator, from, to, if (is_held) 5.0 * ui_scale else 3.0 * ui_scale, color);
                    const dx = to.x - from.x;
                    const dy = to.y - from.y;
                    const length = @sqrt(dx * dx + dy * dy);
                    if (length > 9.0 * ui_scale) {
                        const dir_x = dx / length;
                        const dir_y = dy / length;
                        const base_x = to.x - dir_x * 10.0 * ui_scale;
                        const base_y = to.y - dir_y * 10.0 * ui_scale;
                        const half: f32 = if (is_held) 6.5 * ui_scale else 5.5 * ui_scale;
                        appendOverlayTri(
                            &self.overlay_vertices,
                            self.allocator,
                            .{ .x = base_x - dir_y * half, .y = base_y + dir_x * half },
                            .{ .x = base_x + dir_y * half, .y = base_y - dir_x * half },
                            to,
                            color,
                        );
                    }
                }
                appendOverlayDisc(&self.overlay_vertices, self.allocator, origin, 4.5 * ui_scale, hub_color, 12);
            },
            .scale => {
                for (gizmo_frame.arms) |maybe_arm| {
                    const arm = maybe_arm orelse continue;
                    const is_held = if (held) |axis| axis == arm.axis else false;
                    const color = overlayAxisColor(arm.axis, is_held);
                    const from = gizmo.ScreenPoint{ .x = arm.from.x + offset_x, .y = arm.from.y + offset_y };
                    const to = gizmo.ScreenPoint{ .x = arm.to.x + offset_x, .y = arm.to.y + offset_y };
                    appendOverlayLine(&self.overlay_vertices, self.allocator, from, to, if (is_held) 5.0 * ui_scale else 3.0 * ui_scale, color);
                    appendOverlaySquare(&self.overlay_vertices, self.allocator, to, (if (is_held) @as(f32, 6.5) else @as(f32, 5.0)) * ui_scale, color);
                }
                appendOverlaySquare(&self.overlay_vertices, self.allocator, origin, 4.0 * ui_scale, hub_color);
            },
            .rotate => {
                for (gizmo_frame.rings) |maybe_ring| {
                    const ring = maybe_ring orelse continue;
                    const is_held = if (held) |axis| axis == ring.axis else false;
                    const color = overlayAxisColor(ring.axis, is_held);
                    for (0..gizmo.around_count) |step| {
                        const a = ring.around[step];
                        const b = ring.around[(step + 1) % gizmo.around_count];
                        appendOverlayLine(
                            &self.overlay_vertices,
                            self.allocator,
                            .{ .x = a.x + offset_x, .y = a.y + offset_y },
                            .{ .x = b.x + offset_x, .y = b.y + offset_y },
                            if (is_held) 4.5 * ui_scale else 2.5 * ui_scale,
                            color,
                        );
                    }
                }
                appendOverlayDisc(&self.overlay_vertices, self.allocator, origin, 3.0 * ui_scale, hub_color, 10);
            },
            .none => {},
        }

        if (self.overlay_vertices.items.len == 0) return;
        self.renderer.beginOverlay(self.width, self.height);
        const screen = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), screen, false);
    }

    fn cameraEntityInSession(session: *project.session.PlaySession, node_id: Id) ?ecs.Entity {
        const scene_rt = session.sceneRuntime() orelse return null;
        const entity = scene_rt.entityFor(node_id) orelse return null;
        const world = session.world() orelse return null;
        if (!world.isAlive(entity)) return null;
        return entity;
    }

    fn previewCameraEntity(self: *Runtime) ?ecs.Entity {
        if (self.resolveActiveCameraNode()) |node| {
            if (cameraEntityInSession(&self.preview, node.id)) |entity| return entity;
        }
        const preview_world = self.preview.world() orelse return null;
        if (self.cameraNodeCount() == 0) {
            return findOrCreateCamera(preview_world, &self.preview_camera) catch null;
        }
        // Multiple authored cameras with none explicitly activated: use the editor's own free
        // camera rather than implicitly picking one for preview (Play still uses the authored
        // active/player camera). The camera is runtime-only and never enters the document.
        return createEditorFreeCamera(preview_world, &self.preview_camera) catch null;
    }

    fn playCameraEntity(self: *Runtime) ?ecs.Entity {
        if (self.play_player.camera_id) |id| {
            if (cameraEntityInSession(&self.play, id)) |entity| return entity;
        }
        // Play Here override: the selected camera node, resolved through its stable
        // address in the play world. The authored camera choice is untouched.
        if (self.play_here_camera_id) |id| {
            if (self.state.document.findNodeConst(id)) |node| {
                if (cameraEntityInSession(&self.play, node.id)) |entity| return entity;
            }
        }
        if (self.resolveActiveCameraNode()) |node| {
            return cameraEntityInSession(&self.play, node.id);
        }
        if (self.cameraNodeCount() != 0) return null;
        const play_world = self.play.world() orelse return null;
        return findOrCreateCamera(play_world, &self.play_camera) catch null;
    }

    fn refreshAuthoredCamera(self: *Runtime) void {
        const preview_world = self.preview.world() orelse return;
        const camera_entity = self.previewCameraEntity() orelse return;
        if (preview_world.get(camera_entity, comp.Camera2D)) |camera| {
            if (!self.camera_2d_manual) {
                self.editor_camera_2d.center = camera.center;
                self.editor_camera_2d.half_height = camera.half_height;
            }
            self.camera_matches_2d = true;
            self.camera_matches_3d = false;
            return;
        }
        const camera = preview_world.get(camera_entity, comp.Camera3D) orelse return;
        self.authored_camera_eye = camera.eye;
        self.authored_camera_target = camera.target;
        self.authored_camera_up = camera.up;
        self.authored_camera_fov = camera.fov_degrees;
        self.authored_camera_near = camera.near;
        self.authored_camera_far = camera.far;
        self.authored_camera_valid = true;
    }

    fn syncPreviewCamera(self: *Runtime, world: *ecs.World, camera_entity: ecs.Entity) void {
        if (world.get(camera_entity, comp.Camera2D)) |camera| {
            const switched = self.last_preview_camera == null or !self.last_preview_camera.?.eql(camera_entity) or !self.camera_matches_2d;
            if (switched) {
                self.last_preview_camera = camera_entity;
                self.last_editor_camera_2d_entity = camera_entity;
                self.camera_manual_override = false;
                self.authored_camera_valid = false;
                self.camera_matches_2d = true;
                self.camera_matches_3d = false;
                self.camera_2d_manual = false;
            }
            if (!self.camera_2d_manual) {
                self.editor_camera_2d.center = camera.center;
                self.editor_camera_2d.half_height = camera.half_height;
            }
            return;
        }
        self.camera_matches_2d = false;
        if (world.getMut(camera_entity, comp.Camera3D) catch null) |camera| {
            const switched = self.last_preview_camera == null or !self.last_preview_camera.?.eql(camera_entity) or !self.camera_matches_3d;
            if (switched) {
                self.last_preview_camera = camera_entity;
                self.last_editor_camera_2d_entity = null;
                self.authored_camera_valid = false;
                self.camera_manual_override = false;
            }
            self.camera_matches_3d = true;
            self.camera_2d_manual = false;
            if (!self.authored_camera_valid) {
                self.authored_camera_eye = camera.eye;
                self.authored_camera_target = camera.target;
                self.authored_camera_up = camera.up;
                self.authored_camera_fov = camera.fov_degrees;
                self.authored_camera_near = camera.near;
                self.authored_camera_far = camera.far;
                self.authored_camera_valid = true;
            }
            if (self.camera_manual_override) {
                camera.eye = self.camera_eye;
                camera.target = self.camera_target;
                camera.up = self.camera_up;
                camera.fov_degrees = self.camera_fov;
                camera.near = self.camera_near;
                camera.far = self.camera_far;
            } else {
                camera.eye = self.authored_camera_eye;
                camera.target = self.authored_camera_target;
                camera.up = self.authored_camera_up;
                camera.fov_degrees = self.authored_camera_fov;
                camera.near = self.authored_camera_near;
                camera.far = self.authored_camera_far;
                self.camera_eye = self.authored_camera_eye;
                self.camera_target = self.authored_camera_target;
                self.camera_up = self.authored_camera_up;
                self.camera_fov = self.authored_camera_fov;
                self.camera_near = self.authored_camera_near;
                self.camera_far = self.authored_camera_far;
            }
        } else {
            self.camera_matches_3d = false;
        }
    }

    fn viewport2D(self: *const Runtime) viewport_2d.Viewport {
        return .{
            .x = @floatFromInt(self.viewport_rect[0]),
            .y = @floatFromInt(self.viewport_rect[1]),
            .width = @floatFromInt(@max(self.viewport_rect[2], 1)),
            .height = @floatFromInt(@max(self.viewport_rect[3], 1)),
        };
    }

    fn resetEditorCamera2DFromAuthored(self: *Runtime) void {
        self.camera_2d_manual = false;
        const camera_entity = self.previewCameraEntity() orelse return;
        const preview_world = self.preview.world() orelse return;
        if (preview_world.get(camera_entity, comp.Camera2D)) |camera| {
            self.editor_camera_2d.center = camera.center;
            self.editor_camera_2d.half_height = camera.half_height;
        }
    }

    fn fitEditorCamera2DToTilemap(self: *Runtime) bool {
        self.updateViewportRect();
        const vp = self.viewport2D();
        var bounds: ?viewport_2d.Bounds = null;
        var chosen: ?*scene_document.SceneNode = null;
        if (self.state.selectedNodeMut()) |node| {
            if (node.kind == .tilemap) chosen = node;
        }
        if (chosen == null) {
            for (self.state.document.nodes.items) |*node| {
                if (node.kind == .tilemap) {
                    chosen = node;
                    break;
                }
            }
        }
        if (chosen) |node| {
            if (node.tilemap_asset) |asset_name| {
                if (self.findTilemap(asset_name)) |map| {
                    const tile_size = map.asset.tile_size;
                    const world_w = @as(f32, @floatFromInt(map.asset.width)) * tile_size;
                    const world_h = @as(f32, @floatFromInt(map.asset.height)) * tile_size;
                    const origin_x = node.transform.position[0];
                    const origin_y = node.transform.position[1];
                    bounds = .{
                        .min_x = origin_x,
                        .max_x = origin_x + world_w,
                        .min_y = origin_y,
                        .max_y = origin_y + world_h,
                    };
                }
            }
        }
        const target = bounds orelse return false;
        viewport_2d.fitBounds(&self.editor_camera_2d, vp, target, 24.0);
        self.camera_2d_manual = true;
        self.redraw_requested = true;
        return true;
    }

    fn updateUiLayout(self: *Runtime, world: *ecs.World) void {
        const scale = @max(self.dp_ratio, 0.001);
        const logical = loomis.ui.layout.Size{
            .width = @max(@as(f32, @floatFromInt(self.viewport_rect[2])) / scale, 1.0),
            .height = @max(@as(f32, @floatFromInt(self.viewport_rect[3])) / scale, 1.0),
        };
        _ = loomis.ui.world.updateWithProviders(self.allocator, world, logical, .{
            .fonts = &self.ui_fonts,
            .textures = &self.ui_textures,
            .scroll = self.ui_input.scrollResolver(),
        }) catch return;
    }

    fn activeUiWorld(self: *Runtime) ?*ecs.World {
        if (self.play.world()) |play_world| return play_world;
        if (self.preview.world()) |preview_world| return preview_world;
        return null;
    }

    fn uiPointerCoords(self: *const Runtime, x: f32, y: f32) [2]f32 {
        const scale = @max(self.dp_ratio, 0.001);
        return .{
            (x - @as(f32, @floatFromInt(self.viewport_rect[0]))) / scale,
            (y - @as(f32, @floatFromInt(self.viewport_rect[1]))) / scale,
        };
    }

    fn shellPointerCoords(self: *const Runtime, x: f32, y: f32) [2]f32 {
        const scale = @max(self.dp_ratio, 0.001);
        return .{ x / scale, y / scale };
    }

    /// Returns true when any editor shell widget is under the given
    /// (device-pixel) position. Host event routing uses this to let taps
    /// that land on editor UI reach the shell input even while the game
    /// is running (for example the stop button or the full screen toggle).
    pub fn uiWidgetHit(self: *const Runtime, x: f32, y: f32) bool {
        if (!self.initialized or self.player_mode) return false;
        if (self.editor_shell) |*shell| {
            const point = self.shellPointerCoords(x, y);
            if (shell.input.hitWidget(&shell.world, point[0], point[1]) != null) return true;
        }
        return false;
    }

    fn dispatchUiEvents(self: *Runtime, play_world: *ecs.World) void {
        if (self.ui_input.events.items.len == 0) return;
        for (self.ui_input.events.items) |event| {
            const mapped = loomis.ui.play.mapScriptEvent(play_world, event);
            _ = self.scripts.emitEvent(
                mapped.name,
                @backingInt(mapped.kind),
                mapped.number,
                mapped.boolean,
                mapped.textSlice(),
            );
        }
        self.ui_input.clearEvents();
    }

    fn drawUiHud(self: *Runtime, world: *const ecs.World) void {
        const viewport = loomis.ui.renderer.Viewport{
            .x = self.viewport_rect[0],
            .y = self.viewport_rect[1],
            .width = self.viewport_rect[2],
            .height = self.viewport_rect[3],
            .frame_width = self.width,
            .frame_height = self.height,
            .dp_ratio = self.dp_ratio,
        };
        loomis.ui.renderer.draw(self.allocator, &self.renderer, world, viewport, &self.ui_fonts, &self.ui_textures, &self.ui_input) catch return;
    }

    fn syncHeadlessViewport(self: *Runtime) void {
        if (self.pixel_editor != null or self.codeEditorIsOpen()) return;
        var world: *ecs.World = undefined;
        var is_play_world = false;
        if (self.play.world()) |play_world| {
            world = play_world;
            is_play_world = true;
        } else if (self.preview.world()) |preview_world| {
            world = preview_world;
        } else return;

        self.updateViewportRect();
        self.resolveSpriteTextures(world);
        // Lay out UI trees in the selected world (play world or preview world), so the
        // HUD is updated in non-playing mode as well.
        _ = loomis.render.local_transform.updateWorld(self.allocator, world) catch {};
        self.updateUiLayout(world);
        if (!is_play_world) {
            const camera_entity = self.previewCameraEntity() orelse return;
            self.syncPreviewCamera(world, camera_entity);
        }
    }

    fn renderViewport(self: *Runtime) void {
        if (self.pixel_editor != null) {
            self.updateEditorShellLayout();
            self.renderer.beginFrame(self.width, self.height, .{ .r = 0.035, .g = 0.04, .b = 0.055, .a = 1 });
            self.drawPixelEditorCanvas();
            self.drawEditorShell();
            return;
        }
        if (self.codeEditorIsOpen()) {
            self.updateEditorShellLayout();
            self.renderer.beginFrame(self.width, self.height, .{ .r = 0.02, .g = 0.03, .b = 0.05, .a = 1 });
            self.drawEditorShell();
            return;
        }
        var world: *ecs.World = undefined;
        var is_play_world = false;
        if (self.play.world()) |play_world| {
            world = play_world;
            is_play_world = true;
        } else if (self.preview.world()) |preview_world| {
            world = preview_world;
        } else return;

        self.updateViewportRect();
        self.resolveSpriteTextures(world);
        // Lay out UI trees in the selected world (play world or preview world), so the
        // HUD is updated in non-playing mode as well.
        self.updateUiLayout(world);
        _ = loomis.render.local_transform.updateWorld(self.allocator, world) catch {};
        self.spatial_ui.prepare(&self.renderer, self.allocator, world, .{
            .fonts = &self.ui_fonts,
            .textures = &self.ui_textures,
        }) catch {};
        self.scene_renderer.setUiSurfaces(self.spatial_ui.surfaceSlice());
        const rx = self.viewport_rect[0];
        const ry = self.viewport_rect[1];
        const rw = self.viewport_rect[2];
        const rh = self.viewport_rect[3];
        if (!is_play_world) {
            // Preview path: sync camera state, render the scene region, chrome overlays,
            // then the UI HUD. A missing preview camera or scene render error must still leave
            // the editor shell visible and interactive.
            if (self.previewCameraEntity()) |camera_entity| {
                self.syncPreviewCamera(world, camera_entity);
                if (self.camera_matches_2d) {
                    var override_camera = comp.Camera2D{};
                    if (world.get(camera_entity, comp.Camera2D)) |camera| {
                        override_camera = camera.*;
                    }
                    override_camera.center = self.editor_camera_2d.center;
                    override_camera.half_height = self.editor_camera_2d.half_height;
                    // The free editor camera pans/zooms over the whole pane; pixel-perfect
                    // letterboxing only applies to Play Here with the authored camera so the
                    // editor's tile/screen coordinate mapping stays exact.
                    override_camera.logical_width = 0;
                    override_camera.logical_height = 0;
                    self.scene_renderer.renderCameraRegionWith2DOverride(world, camera_entity, self.width, self.height, rx, ry, rw, rh, null, override_camera) catch {};
                } else {
                    self.scene_renderer.renderCameraRegion(world, camera_entity, self.width, self.height, rx, ry, rw, rh, null) catch {};
                }
                self.drawReferenceOverlay(rx, ry, rw, rh);
                self.drawEditorGridOverlay(rx, ry, rw, rh);
                self.drawLevelAuthoringOverlay(rx, ry, rw, rh);
                self.drawGizmoOverlay(rx, ry, rw, rh);
                self.drawBoxSelectionOverlay();
                self.drawTilemapOverlay(rx, ry, rw, rh);
                self.drawUiHud(world);
            } else {
                self.renderer.beginFrame(self.width, self.height, .{ .r = 0.045, .g = 0.07, .b = 0.11, .a = 1 });
                self.drawUiHud(world);
            }
        } else {
            // Play world: render the scene with the play camera when available, then draw the HUD.
            if (self.playCameraEntity()) |camera_entity| {
                self.scene_renderer.renderCameraRegion(world, camera_entity, self.width, self.height, rx, ry, rw, rh, null) catch {};
            }
            self.drawUiHud(world);
        }
        self.drawEditorShell();
        self.drawTreeDropOverlay();
        self.drawAssetDropOverlay();
    }

    fn drawTileGhostQuad(
        self: *Runtime,
        viewport: viewport_2d.Viewport,
        tile_size: f32,
        cell_x: i32,
        cell_y: i32,
        tileset: *const EditorTileset,
        texture: *const EditorTexture,
        tile_id: u32,
        alpha: f32,
    ) void {
        if (tile_id == 0 or tile_id > tileset.asset.tileCount()) return;
        const columns = tileset.asset.columns();
        if (columns == 0 or tileset.asset.atlas_width == 0 or tileset.asset.atlas_height == 0) return;
        const min_x = @as(f32, @floatFromInt(cell_x)) * tile_size;
        const min_y = @as(f32, @floatFromInt(cell_y)) * tile_size;
        // Match scene_renderer.zig corner-to-UV mapping so ghost pixels align with placed tiles.
        const bottom_left = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x, min_y });
        const bottom_right = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x + tile_size, min_y });
        const top_right = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x + tile_size, min_y + tile_size });
        const top_left = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x, min_y + tile_size });
        const tile_index = tile_id - 1;
        const source_x = tileset.asset.margin + (tile_index % columns) * (tileset.asset.tile_width + tileset.asset.spacing);
        const source_y = tileset.asset.margin + (tile_index / columns) * (tileset.asset.tile_height + tileset.asset.spacing);
        const inv_w = 1.0 / @as(f32, @floatFromInt(tileset.asset.atlas_width));
        const inv_h = 1.0 / @as(f32, @floatFromInt(tileset.asset.atlas_height));
        const uv_left = @as(f32, @floatFromInt(source_x)) * inv_w;
        const uv_top = @as(f32, @floatFromInt(source_y)) * inv_h;
        const uv_right = @as(f32, @floatFromInt(source_x + tileset.asset.tile_width)) * inv_w;
        const uv_bottom = @as(f32, @floatFromInt(source_y + tileset.asset.tile_height)) * inv_h;
        const tint = types.Color{ .r = 1, .g = 1, .b = 1, .a = alpha };
        // Top-down textures: the bottom screen edge samples the larger v (image bottom).
        const vertices = [_]types.Vertex{
            .{ .position = .{ bottom_left[0], bottom_left[1], 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ uv_left, uv_bottom }, .color = tint },
            .{ .position = .{ bottom_right[0], bottom_right[1], 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ uv_right, uv_bottom }, .color = tint },
            .{ .position = .{ top_right[0], top_right[1], 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ uv_right, uv_top }, .color = tint },
            .{ .position = .{ bottom_left[0], bottom_left[1], 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ uv_left, uv_bottom }, .color = tint },
            .{ .position = .{ top_right[0], top_right[1], 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ uv_right, uv_top }, .color = tint },
            .{ .position = .{ top_left[0], top_left[1], 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ uv_left, uv_top }, .color = tint },
        };
        self.renderer.beginOverlay(self.width, self.height);
        const projection = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(&vertices, texture.handle, projection, false);
    }

    fn drawLowerTileGhosts(
        self: *Runtime,
        viewport: viewport_2d.Viewport,
        tilemap: *const tile_assets.Tilemap,
        tileset: *const EditorTileset,
        texture: *const EditorTexture,
        layer_index: usize,
        cell_x: i32,
        cell_y: i32,
        tile_size: f32,
    ) void {
        if (self.solo_layer or cell_x < 0 or cell_y < 0) return;
        const ucx: u32 = @intCast(cell_x);
        const ucy: u32 = @intCast(cell_y);
        if (ucx >= tilemap.width or ucy >= tilemap.height) return;
        var lower_index: usize = 0;
        while (lower_index < layer_index) : (lower_index += 1) {
            if (!tilemap.layers.items[lower_index].visible) continue;
            if (tilemap.resolveCell(&tileset.asset, lower_index, ucx, ucy) catch null) |tile_id| {
                self.drawTileGhostQuad(viewport, tile_size, cell_x, cell_y, tileset, texture, tile_id, 0.92);
            }
        }
    }

    fn autoGhostTileForCell(
        tilemap: *const tile_assets.Tilemap,
        tileset: *const EditorTileset,
        layer_index: usize,
        hit: viewport_2d.TileHit,
        cell_x: i32,
        cell_y: i32,
        is_eraser: bool,
    ) ?u32 {
        if (layer_index >= tilemap.layers.items.len or cell_x < 0 or cell_y < 0) return null;
        const ucx: u32 = @intCast(cell_x);
        const ucy: u32 = @intCast(cell_y);
        if (ucx >= tilemap.width or ucy >= tilemap.height) return null;
        const layer = &tilemap.layers.items[layer_index];
        if (layer.kind != .auto_tile) return null;
        const set_index = tileset.asset.findAutoTileSet(layer.auto_set) orelse return null;
        const dx = hit.x - cell_x;
        const dy = hit.y - cell_y;
        if (dx < 0 or dx > 1 or dy < 0 or dy > 1) return null;
        const shift: u3 = @intCast(dx + (1 - dy) * 2);
        const bit: u8 = @as(u8, 1) << shift;
        const current_mask = tilemap.autoMaskAt(layer_index, ucx, ucy) catch 0;
        const next_mask = if (is_eraser) (current_mask & ~bit) else (current_mask | bit);
        return tileset.asset.tileForMask(set_index, next_mask);
    }

    fn drawTilemapOverlay(self: *Runtime, rx: i32, ry: i32, rw: i32, rh: i32) void {
        if (!self.camera_matches_2d or rw <= 0 or rh <= 0) return;
        const name = self.active_tilemap_name orelse return;
        const tilemap = self.findTilemap(name) orelse return;
        if (self.active_layer_index >= tilemap.asset.layers.items.len) return;
        const layer = tilemap.asset.layers.items[self.active_layer_index];
        const tile_size = tilemap.asset.tile_size;
        if (!(tile_size > 0.0001)) return;
        const viewport = self.viewport2D();
        const auto_tile = layer.kind == .auto_tile;
        const range = viewport_2d.visibleTileRange(
            self.editor_camera_2d,
            viewport,
            .{ 0, 0 },
            tile_size,
            tilemap.asset.width,
            tilemap.asset.height,
        );
        if (range.min_x >= range.max_x or range.min_y >= range.max_y) return;
        const x0: f32 = @floatFromInt(rx);
        const y0: f32 = @floatFromInt(ry);
        const x1 = x0 + @as(f32, @floatFromInt(rw));
        const y1 = y0 + @as(f32, @floatFromInt(rh));
        self.overlay_vertices.clearRetainingCapacity();
        const grid_color = types.Color{ .r = 0.63, .g = 0.76, .b = 0.92, .a = 0.2 };
        const thickness = @max(1.0, self.dp_ratio * 0.75);
        var gx = range.min_x;
        while (gx <= range.max_x) : (gx += 1) {
            const wx = @as(f32, @floatFromInt(gx)) * tile_size;
            const screen = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ wx, 0 });
            if (screen[0] >= x0 and screen[0] <= x1) {
                appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = screen[0], .y = y0 }, .{ .x = screen[0], .y = y1 }, thickness, grid_color);
            }
        }
        var gy = range.min_y;
        while (gy <= range.max_y) : (gy += 1) {
            const wy = @as(f32, @floatFromInt(gy)) * tile_size;
            const screen = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ 0, wy });
            if (screen[1] >= y0 and screen[1] <= y1) {
                appendOverlayLine(&self.overlay_vertices, self.allocator, .{ .x = x0, .y = screen[1] }, .{ .x = x1, .y = screen[1] }, thickness, grid_color);
            }
        }
        if (self.hover_tile) |hit| {
            const ghost_tools = (self.state.tool == .brush or self.state.tool == .eraser or self.state.tool == .rectangle) and
                layer.visible and !layer.locked;
            if (ghost_tools) {
                const is_eraser = self.state.tool == .eraser;
                const ghost_color = if (is_eraser)
                    types.Color{ .r = 1, .g = 0.32, .b = 0.24, .a = 0.26 }
                else
                    types.Color{ .r = 0.25, .g = 0.82, .b = 1, .a = 0.28 };
                if (auto_tile) {
                    const maybe_tileset = self.findTileset(tilemap.asset.tileset);
                    const maybe_texture = if (maybe_tileset) |ts| self.findReferenceTexture(ts.asset.atlas_texture) else null;
                    const offsets = [_][2]i32{ .{ -1, -1 }, .{ 0, -1 }, .{ -1, 0 }, .{ 0, 0 } };
                    for (offsets) |offset| {
                        const cx = hit.x + offset[0];
                        const cy = hit.y + offset[1];
                        if (cx < 0 or cy < 0) continue;
                        const ucx: u32 = @intCast(cx);
                        const ucy: u32 = @intCast(cy);
                        if (ucx >= tilemap.asset.width or ucy >= tilemap.asset.height) continue;
                        const min_x = @as(f32, @floatFromInt(cx)) * tile_size;
                        const min_y = @as(f32, @floatFromInt(cy)) * tile_size;
                        const top_left = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x, min_y + tile_size });
                        const top_right = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x + tile_size, min_y + tile_size });
                        const bottom_right = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x + tile_size, min_y });
                        const bottom_left = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x, min_y });
                        if (maybe_tileset) |tileset| {
                            if (maybe_texture) |texture| {
                                // Preview the visible lower stack before the active layer's next tile,
                                // so transparent overlay sets show the material beneath them.
                                self.drawLowerTileGhosts(viewport, &tilemap.asset, tileset, texture, self.active_layer_index, cx, cy, tile_size);
                                if (autoGhostTileForCell(&tilemap.asset, tileset, self.active_layer_index, hit, cx, cy, is_eraser)) |resolved_tile| {
                                    self.drawTileGhostQuad(viewport, tile_size, cx, cy, tileset, texture, resolved_tile, if (is_eraser) 0.85 else 0.72);
                                }
                            }
                        }
                        appendOverlayQuad(
                            &self.overlay_vertices,
                            self.allocator,
                            .{ .x = top_left[0], .y = top_left[1] },
                            .{ .x = top_right[0], .y = top_right[1] },
                            .{ .x = bottom_right[0], .y = bottom_right[1] },
                            .{ .x = bottom_left[0], .y = bottom_left[1] },
                            .{ .r = ghost_color.r, .g = ghost_color.g, .b = ghost_color.b, .a = 0.14 },
                        );
                    }
                    const world = .{
                        @as(f32, @floatFromInt(hit.x)) * tile_size,
                        @as(f32, @floatFromInt(hit.y)) * tile_size,
                    };
                    const position = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, world);
                    appendOverlayDisc(
                        &self.overlay_vertices,
                        self.allocator,
                        .{ .x = position[0], .y = position[1] },
                        @max(4.0, self.dp_ratio * 6.0),
                        .{ .r = ghost_color.r, .g = ghost_color.g, .b = ghost_color.b, .a = 0.75 },
                        12,
                    );
                } else {
                    const min_x = @as(f32, @floatFromInt(hit.x)) * tile_size;
                    const min_y = @as(f32, @floatFromInt(hit.y)) * tile_size;
                    const top_left = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x, min_y + tile_size });
                    const top_right = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x + tile_size, min_y + tile_size });
                    const bottom_right = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x + tile_size, min_y });
                    const bottom_left = viewport_2d.worldToScreen(self.editor_camera_2d, viewport, .{ min_x, min_y });
                    if (self.findTileset(tilemap.asset.tileset)) |tileset| {
                        if (self.findReferenceTexture(tileset.asset.atlas_texture)) |texture| {
                            self.drawLowerTileGhosts(viewport, &tilemap.asset, tileset, texture, self.active_layer_index, hit.x, hit.y, tile_size);
                            if (!is_eraser) {
                                self.drawTileGhostQuad(viewport, tile_size, hit.x, hit.y, tileset, texture, self.palette_tile, 0.65);
                            }
                        }
                    }
                    appendOverlayQuad(
                        &self.overlay_vertices,
                        self.allocator,
                        .{ .x = top_left[0], .y = top_left[1] },
                        .{ .x = top_right[0], .y = top_right[1] },
                        .{ .x = bottom_right[0], .y = bottom_right[1] },
                        .{ .x = bottom_left[0], .y = bottom_left[1] },
                        ghost_color,
                    );
                }
            }
        }
        if (self.overlay_vertices.items.len == 0) return;
        self.renderer.beginOverlay(self.width, self.height);
        const screen = math.ortho(0, @floatFromInt(self.width), @floatFromInt(self.height), 0, -1, 1);
        self.renderer.drawBatch(self.overlay_vertices.items, self.renderer.solidTexture(), screen, false);
    }

    // ---- Debug/test inspection (used by host smoke tests) ----

    pub fn debugNodeCount(self: *const Runtime) i32 {
        return @intCast(self.state.document.nodes.items.len);
    }

    pub fn debugSelectedIndex(self: *const Runtime) i32 {
        const id = self.state.selection orelse return -1;
        for (self.state.document.nodes.items, 0..) |node, index| {
            if (node.id.eql(id)) return @intCast(index);
        }
        return -1;
    }

    pub fn debugSelectedName(self: *const Runtime) []const u8 {
        if (self.state.selectedNode()) |node| return node.name;
        return "";
    }

    pub fn debugSelectedCount(self: *const Runtime) i32 {
        return @intCast(self.state.selectedCount());
    }

    pub fn debugNodeSelected(self: *const Runtime, index: i32) bool {
        if (index < 0 or index >= self.state.document.nodes.items.len) return false;
        return self.state.isNodeSelected(self.state.document.nodes.items[@intCast(index)].id);
    }

    pub fn debugNodeKind(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or @as(usize, @intCast(index)) >= self.state.document.nodes.items.len) return "";
        return @tagName(self.state.document.nodes.items[@intCast(index)].kind);
    }

    pub fn debugNodeName(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or index >= self.state.document.nodes.items.len) return "";
        return self.state.document.nodes.items[@intCast(index)].name;
    }

    pub fn debugSceneRowCount(self: *const Runtime) i32 {
        return @intCast(self.ui_node_row_count);
    }

    pub fn debugNodeLocked(self: *const Runtime, index: i32) bool {
        if (index < 0 or index >= self.state.document.nodes.items.len) return false;
        return self.state.document.nodes.items[@intCast(index)].locked;
    }

    pub fn debugNodeVisible(self: *const Runtime, index: i32) bool {
        if (index < 0 or index >= self.state.document.nodes.items.len) return false;
        return self.state.document.nodes.items[@intCast(index)].visible;
    }

    pub fn debugNodeParentName(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or index >= self.state.document.nodes.items.len) return "";
        const node = self.state.document.nodes.items[@intCast(index)];
        const parent_id = node.parent orelse return "";
        const parent = self.state.document.findNodeConst(parent_id) orelse return "";
        return parent.name;
    }

    pub fn debugNodeIndexByName(self: *const Runtime, name: []const u8) i32 {
        for (self.state.document.nodes.items, 0..) |node, index| {
            if (std.mem.eql(u8, node.name, name)) return @intCast(index);
        }
        return -1;
    }

    pub fn debugNodePosition(self: *const Runtime, index: i32) [3]f32 {
        if (index < 0 or index >= self.state.document.nodes.items.len) return .{ 0, 0, 0 };
        return self.state.document.nodes.items[@intCast(index)].transform.position;
    }

    pub fn debugNodeFieldNumber(self: *const Runtime, index: i32, component_name: []const u8, field_name: []const u8) f64 {
        if (index < 0 or index >= self.state.document.nodes.items.len) return std.math.nan(f64);
        const node = self.state.document.nodes.items[@intCast(index)];
        const component = self.state.document.findNodeComponentConst(node.id, component_name) orelse return std.math.nan(f64);
        for (component.fields) |field| {
            if (!std.mem.eql(u8, field.name, field_name)) continue;
            return switch (field.value) {
                .f32 => |number| number,
                .f64 => |number| number,
                .i64 => |number| @floatFromInt(number),
                .u64 => |number| @floatFromInt(number),
                else => std.math.nan(f64),
            };
        }
        return std.math.nan(f64);
    }

    pub fn debugComponentSchemaIndex(self: *const Runtime, component_name: []const u8) i32 {
        _ = self;
        for (&component_schema.components, 0..) |*spec, index| {
            if (std.mem.eql(u8, spec.name, component_name)) return @intCast(index);
        }
        return -1;
    }

    pub fn debugInspectorMixedTransform(self: *const Runtime, field_index: i32) bool {
        if (field_index < 0 or field_index >= 7) return false;
        const shell = self.editor_shell orelse return false;
        return shell.last_view.inspector.mixed_transform[@intCast(field_index)];
    }

    pub fn debugInspectorFieldMixed(self: *const Runtime, schema_index: i32, field_index: i32) bool {
        if (schema_index < 0 or field_index < 0) return false;
        const requested: usize = @intCast(schema_index);
        if (requested >= component_schema.components.len) return false;
        const spec = &component_schema.components[requested];
        const field = &spec.fields[@intCast(field_index)];
        var first: ?ecs.Value = null;
        var mixed = false;
        for (self.state.selectedIds()) |id| {
            const node = self.state.document.findNodeConst(id) orelse continue;
            if (!component_schema.providedByKind(node.kind, spec.name) and
                self.state.document.findNodeComponentConst(id, spec.name) == null) continue;
            const value = self.authoredComponentValue(id, spec, field);
            if (first) |existing| {
                if (!component_schema.valueEql(existing, value)) mixed = true;
            } else {
                first = value;
            }
        }
        return mixed;
    }

    pub fn debugNodeScreenPoint(self: *const Runtime, index: i32) ?[2]f32 {
        if (index < 0 or index >= self.state.document.nodes.items.len) return null;
        return self.projectNodeToScreen(&self.state.document.nodes.items[@intCast(index)]);
    }

    pub fn debugGizmo(self: *const Runtime) i32 {
        return @backingInt(self.state.gizmo);
    }

    pub fn debugPivotCenter(self: *const Runtime) bool {
        return self.state.pivot_center;
    }

    pub fn debugSnapEnabled(self: *const Runtime) bool {
        return self.snap_enabled;
    }

    pub fn debugGridVisible(self: *const Runtime) bool {
        return self.grid_visible;
    }

    pub fn debugSnapIncrement(self: *const Runtime, kind: i32) f32 {
        return switch (kind) {
            0 => self.snap_move,
            1 => self.snap_rotate,
            2 => self.snap_scale,
            else => 0,
        };
    }

    pub fn debugCommandPaletteOpen(self: *const Runtime) bool {
        return self.command_palette_open;
    }

    pub fn debugShortcutsOpen(self: *const Runtime) bool {
        return self.shortcuts_open;
    }

    pub fn debugPaletteResultCount(self: *Runtime) i32 {
        return @intCast(editor_ui_mod.paletteResultCount(self.paletteQuerySlice()));
    }

    pub fn debugRecoveryAvailable(self: *const Runtime) bool {
        return self.activeRecovery() != null;
    }

    pub fn debugRecoveryDiffers(self: *const Runtime) bool {
        const entry = self.activeRecovery() orelse return false;
        return entry.differs_from_saved;
    }

    pub fn debugAssetCount(self: *Runtime) i32 {
        self.ensureAssetCatalog();
        return @intCast(self.asset_catalog.items.len);
    }

    pub fn debugVisibleAssetCount(self: *Runtime) i32 {
        self.ensureAssetCatalog();
        const query = self.assetQuerySlice();
        var count: usize = 0;
        for (self.asset_catalog.items) |*entry| {
            if (self.asset_kind_filter != 0 and @backingInt(entry.kind) != self.asset_kind_filter - 1) continue;
            if (!assetMatchesQuery(entry, query)) continue;
            count += 1;
        }
        return @intCast(count);
    }

    pub fn debugAssetIndexByName(self: *Runtime, kind_label: []const u8, name: []const u8) i32 {
        self.ensureAssetCatalog();
        const kind = validation_mod.AssetKind.parseLabel(kind_label) orelse return -1;
        for (self.asset_catalog.items, 0..) |entry, index| {
            if (entry.kind == kind and std.mem.eql(u8, entry.name, name)) return @intCast(index);
        }
        return -1;
    }

    pub fn debugAssetStatus(self: *Runtime, index: i32) i32 {
        self.ensureAssetCatalog();
        if (index < 0 or @as(usize, @intCast(index)) >= self.asset_catalog.items.len) return -1;
        return switch (self.asset_catalog.items[@intCast(index)].status) {
            .ok => 0,
            .missing => 1,
            .invalid => 2,
        };
    }

    pub fn debugSelectedAssetName(self: *Runtime) []const u8 {
        self.ensureAssetCatalog();
        const index = self.selected_asset orelse return "";
        if (index >= self.asset_catalog.items.len) return "";
        return self.asset_catalog.items[index].name;
    }

    pub fn debugAssetPickerOpen(self: *const Runtime) bool {
        return self.asset_picker != null;
    }

    pub fn debugPixelEditorOpen(self: *const Runtime) bool {
        return self.pixel_editor != null;
    }

    pub fn debugPixelEditorDirty(self: *const Runtime) bool {
        const session = if (self.pixel_editor) |*active| active else return false;
        return session.document.isDirty();
    }

    pub fn debugPixelEditorCanUndo(self: *const Runtime) bool {
        const session = if (self.pixel_editor) |*active| active else return false;
        return session.document.canUndo();
    }

    pub fn debugPixelEditorCanRedo(self: *const Runtime) bool {
        const session = if (self.pixel_editor) |*active| active else return false;
        return session.document.canRedo();
    }

    pub fn debugPixelEditorWidth(self: *const Runtime) i32 {
        const session = if (self.pixel_editor) |*active| active else return 0;
        return @intCast(session.document.width);
    }

    pub fn debugPixelEditorHeight(self: *const Runtime) i32 {
        const session = if (self.pixel_editor) |*active| active else return 0;
        return @intCast(session.document.height);
    }

    pub fn debugPixelEditorTool(self: *const Runtime) i32 {
        const session = if (self.pixel_editor) |*active| active else return -1;
        return @backingInt(session.tool);
    }

    pub fn debugPixelEditorColor(self: *const Runtime) [4]u8 {
        const session = if (self.pixel_editor) |*active| active else return .{ 0, 0, 0, 0 };
        return session.color;
    }

    pub fn debugPixelEditorPaletteColor(self: *const Runtime, index: i32) [4]u8 {
        const session = if (self.pixel_editor) |*active| active else return .{ 0, 0, 0, 0 };
        if (index < 0 or @as(usize, @intCast(index)) >= session.palette.len) return .{ 0, 0, 0, 0 };
        return session.palette[@intCast(index)];
    }

    pub fn debugPixelEditorColorPickerOpen(self: *const Runtime) bool {
        const session = if (self.pixel_editor) |*active| active else return false;
        return session.color_picker_open;
    }

    pub fn debugPixelEditorZoomPercent(self: *const Runtime) i32 {
        const session = if (self.pixel_editor) |*active| active else return 0;
        return @intFromFloat(@round(session.zoom * 100.0));
    }

    pub fn debugPixelEditorZoomValue(self: *const Runtime) f32 {
        const session = if (self.pixel_editor) |*active| active else return 0;
        return session.zoom;
    }

    pub fn debugPixelEditorPanValue(self: *const Runtime) [2]f32 {
        const session = if (self.pixel_editor) |*active| active else return .{ 0, 0 };
        return .{ session.pan_x, session.pan_y };
    }

    pub fn debugPixelEditorPixelAtScreen(self: *Runtime, x: f32, y: f32) [2]i32 {
        const session = if (self.pixel_editor) |*active| active else return .{ -1, -1 };
        const rect = self.pixelCanvasRect() orelse return .{ -1, -1 };
        const point = self.shellPointerCoords(x, y);
        return pixelEditorPixelAt(session, rect, point[0], point[1], true) orelse .{ -1, -1 };
    }

    pub fn debugPixelEditorConfirmClose(self: *const Runtime) bool {
        const session = if (self.pixel_editor) |*active| active else return false;
        return session.confirm_close;
    }

    pub fn debugPixelEditorGridVisible(self: *const Runtime) bool {
        const session = if (self.pixel_editor) |*active| active else return false;
        return session.show_grid;
    }

    pub fn debugPixelEditorStatus(self: *const Runtime) []const u8 {
        const session = if (self.pixel_editor) |*active| active else return "";
        return session.status();
    }

    pub fn debugPixelEditorPixel(self: *const Runtime, x: i32, y: i32) [4]u8 {
        const session = if (self.pixel_editor) |*active| active else return .{ 0, 0, 0, 0 };
        return session.document.getPixel(x, y) orelse .{ 0, 0, 0, 0 };
    }

    pub fn debugSelectedKind(self: *const Runtime) []const u8 {
        const node = self.state.selectedNode() orelse return "";
        return @tagName(node.kind);
    }

    pub fn debugNodeBehaviorCount(self: *const Runtime, index: i32) i32 {
        if (index < 0 or @as(usize, @intCast(index)) >= self.state.document.nodes.items.len) return -1;
        return @intCast(self.state.document.nodes.items[@intCast(index)].behaviors.len);
    }

    pub fn debugNodeHasBehavior(self: *const Runtime, index: i32, name: []const u8) bool {
        if (index < 0 or @as(usize, @intCast(index)) >= self.state.document.nodes.items.len) return false;
        for (self.state.document.nodes.items[@intCast(index)].behaviors) |behavior| {
            if (std.mem.eql(u8, behavior.name, name)) return true;
        }
        return false;
    }

    pub fn debugValidationIssueCount(self: *const Runtime) i32 {
        const report = if (self.validation_report) |*value| value else return 0;
        return @intCast(report.issueCount());
    }

    pub fn debugValidationErrorCount(self: *const Runtime) i32 {
        const report = if (self.validation_report) |*value| value else return 0;
        return @intCast(report.errorCount());
    }

    pub fn debugValidationWarningCount(self: *const Runtime) i32 {
        const report = if (self.validation_report) |*value| value else return 0;
        return @intCast(report.warningCount());
    }

    pub fn debugValidationMessage(self: *const Runtime, index: i32) []const u8 {
        const report = if (self.validation_report) |*value| value else return "";
        if (index < 0 or @as(usize, @intCast(index)) >= report.issues.len) return "";
        return report.issues[@intCast(index)].message;
    }

    pub fn debugValidationSceneIndex(self: *const Runtime, index: i32) i32 {
        const report = if (self.validation_report) |*value| value else return -1;
        if (index < 0 or @as(usize, @intCast(index)) >= report.issues.len) return -1;
        return if (report.issues[@intCast(index)].scene_index) |scene_index| @intCast(scene_index) else -1;
    }

    pub fn debugValidationNodeName(self: *const Runtime, index: i32) []const u8 {
        const report = if (self.validation_report) |*value| value else return "";
        if (index < 0 or @as(usize, @intCast(index)) >= report.issues.len) return "";
        return report.issues[@intCast(index)].node_name;
    }

    pub fn debugMultiSelect(self: *const Runtime) bool {
        return self.state.multi_select;
    }

    pub fn debugPlaying(self: *const Runtime) bool {
        return self.state.playing;
    }

    pub fn debugPlayPaused(self: *const Runtime) bool {
        return self.state.playing and self.play.isPaused();
    }

    pub fn debugPlayTimeScale(self: *const Runtime) f32 {
        return self.play.timeScale();
    }

    pub fn debugPlaySimElapsed(self: *const Runtime) f32 {
        return self.play.simElapsed();
    }

    pub fn debugPlayRunning(self: *const Runtime) bool {
        return self.playRunning();
    }

    pub fn debugDirty(self: *const Runtime) bool {
        return self.state.isDirty();
    }

    pub fn debugMobile(self: *const Runtime) bool {
        return self.state.layout == .mobile;
    }

    pub fn debugDrawerOpen(self: *const Runtime) bool {
        return self.state.drawer_open;
    }

    pub fn debugStatus(self: *const Runtime) []const u8 {
        return self.statusSlice();
    }

    fn scriptMeshBounds(userdata: ?*anyopaque, handle: u32) ?collision_mod.Aabb {
        const runtime: *Runtime = @ptrCast(@alignCast(userdata orelse return null));
        const mesh = runtime.assets.getMesh(handle) orelse return null;
        return .{ .min = mesh.bounds_min, .max = mesh.bounds_max };
    }

    fn scriptMeshRay(userdata: ?*anyopaque, handle: u32, origin: [3]f32, direction: [3]f32, max_distance: f32) ?collision_mod.RayHitData {
        const runtime: *Runtime = @ptrCast(@alignCast(userdata orelse return null));
        const hit = runtime.assets.raycastMesh(handle, origin, direction, max_distance) orelse return null;
        return .{ .distance = hit.distance, .point = hit.point, .normal = hit.normal };
    }

    pub fn debugCookedPackLoaded(self: *const Runtime) bool {
        return self.cooked_pack != null;
    }

    pub fn debugCookedPackTextureCount(self: *const Runtime) i32 {
        const pack = if (self.cooked_pack) |*value| value else return 0;
        return @intCast(pack.textures.items.len);
    }

    pub fn debugCookedPackMeshCount(self: *const Runtime) i32 {
        const pack = if (self.cooked_pack) |*value| value else return 0;
        return @intCast(pack.meshes.items.len);
    }

    pub fn debugCookedPackAudioCount(self: *const Runtime) i32 {
        const pack = if (self.cooked_pack) |*value| value else return 0;
        return @intCast(pack.audios.items.len);
    }

    pub fn debugCookedPackScriptCount(self: *const Runtime) i32 {
        const pack = if (self.cooked_pack) |*value| value else return 0;
        return @intCast(pack.scripts.items.len);
    }

    pub fn debugCookedPackFontCount(self: *const Runtime) i32 {
        const pack = if (self.cooked_pack) |*value| value else return 0;
        return @intCast(pack.fonts.items.len);
    }

    pub fn debugCookedPackFontName(self: *const Runtime, index: i32) []const u8 {
        const pack = if (self.cooked_pack) |*value| value else return "";
        if (index < 0 or @as(usize, @intCast(index)) >= pack.fonts.items.len) return "";
        return pack.fonts.items[@intCast(index)].name;
    }

    pub fn debugTextureCount(self: *const Runtime) i32 {
        return @intCast(self.textures.items.len);
    }

    pub fn debugTextureWidth(self: *const Runtime, name: []const u8) i32 {
        for (self.textures.items) |texture| {
            if (std.mem.eql(u8, texture.name, name)) return @intCast(texture.width);
        }
        return -1;
    }

    pub fn debugTexturePixel(self: *const Runtime, name: []const u8, x: i32, y: i32) [4]u8 {
        const texture = self.findEditorTexture(name) orelse return .{ 0, 0, 0, 0 };
        if (x < 0 or y < 0 or x >= @as(i32, @intCast(texture.width)) or y >= @as(i32, @intCast(texture.height))) return .{ 0, 0, 0, 0 };
        const offset = (@as(usize, @intCast(y)) * @as(usize, texture.width) + @as(usize, @intCast(x))) * 4;
        if (offset + 4 > texture.rgba.len) return .{ 0, 0, 0, 0 };
        return texture.rgba[offset..][0..4].*;
    }

    pub fn debugTextureSourceKind(self: *const Runtime, name: []const u8) []const u8 {
        const pack = if (self.cooked_pack) |*value| value else return "source";
        if (pack.findTexture(name) != null) return "pack";
        return "source";
    }

    pub fn debugDataTableCount(self: *const Runtime) i32 {
        return @intCast(self.project.data.tables.items.len);
    }

    pub fn debugDataTableName(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or @as(usize, @intCast(index)) >= self.project.data.tables.items.len) return "";
        return self.project.data.tables.items[@intCast(index)].name;
    }

    pub fn debugDataSchemaCount(self: *const Runtime) i32 {
        return @intCast(self.project.data.schemas.items.len);
    }

    pub fn debugDataDirtyCount(self: *const Runtime) usize {
        return self.project.dirtyDataCount();
    }

    pub fn debugDataRecordCountForTable(self: *const Runtime, table_name: []const u8) i32 {
        const table = self.project.data.findTableConst(table_name) orelse return -1;
        return @intCast(table.records.len);
    }

    pub fn debugDataTableStatus(self: *const Runtime, table_name: []const u8) []const u8 {
        const table = self.project.data.findTableConst(table_name) orelse return "missing";
        return @tagName(table.status);
    }

    pub fn debugDataRecordFieldText(self: *Runtime, table_name: []const u8, record_id: []const u8, field_name: []const u8) []const u8 {
        const table = self.project.data.findTable(table_name) orelse return "";
        const record_index = table.findRecordIndex(record_id) orelse return "";
        const field = table.records[record_index].findField(field_name) orelse return "";
        return field.text;
    }

    pub fn debugDataTableSourceContribution(self: *Runtime, table_name: []const u8, needle: []const u8) bool {
        const table = self.project.data.findTable(table_name) orelse return false;
        const bytes = table.encode() catch return false;
        defer self.allocator.free(bytes);
        return std.mem.indexOf(u8, bytes, needle) != null;
    }

    pub fn debugSelectedDataRecordId(self: *const Runtime) []const u8 {
        return if (self.data_selected_record_id) |id| id else "";
    }

    pub fn debugActiveDataTable(self: *const Runtime) []const u8 {
        return self.activeDataTableName();
    }

    pub fn debugDataRecordVisibleCount(self: *Runtime) i32 {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const view = self.buildDataView(arena_state.allocator()) catch return 0;
        return @intCast(view.records.len);
    }

    pub fn debugDataFieldDisplayValue(self: *Runtime, field_index: i32) []const u8 {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const view = self.buildDataView(arena_state.allocator()) catch return "";
        if (field_index < 0 or @as(usize, @intCast(field_index)) >= view.fields.len) return "";
        const value = view.fields[@intCast(field_index)].value;
        const length = @min(value.len, self.data_debug_scratch.len - 1);
        @memcpy(self.data_debug_scratch[0..length], value[0..length]);
        self.data_debug_scratch[length] = 0;
        return self.data_debug_scratch[0..length];
    }

    pub fn debugDataFieldInvalid(self: *Runtime, field_index: i32) bool {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const view = self.buildDataView(arena_state.allocator()) catch return false;
        if (field_index < 0 or @as(usize, @intCast(field_index)) >= view.fields.len) return false;
        return view.fields[@intCast(field_index)].invalid;
    }

    pub fn debugDataPickerOpen(self: *const Runtime) bool {
        return self.data_picker != null;
    }

    pub fn debugDataPickerRecordCount(self: *const Runtime) i32 {
        return @intCast(self.data_picker_targets.items.len);
    }

    pub fn debugDataPickerRecordId(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or @as(usize, @intCast(index)) >= self.data_picker_targets.items.len) return "";
        return self.data_picker_targets.items[@intCast(index)].record_id;
    }

    pub fn debugScenarioCount(self: *const Runtime) i32 {
        return @intCast(self.project.scenarios.items.len);
    }

    pub fn debugScenarioName(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or @as(usize, @intCast(index)) >= self.project.scenarios.items.len) return "";
        return self.project.scenarios.items[@intCast(index)].name;
    }

    pub fn debugScenarioStatus(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or @as(usize, @intCast(index)) >= self.project.scenarios.items.len) return "";
        return @tagName(self.project.scenarios.items[@intCast(index)].status);
    }

    pub fn debugScenarioReport(self: *const Runtime) []const u8 {
        return self.scenario_report;
    }

    pub fn debugScenarioPassed(self: *const Runtime) i32 {
        return @intCast(self.scenario_passed);
    }

    pub fn debugScenarioFailed(self: *const Runtime) i32 {
        return @intCast(self.scenario_failed);
    }

    pub fn debugScenarioRan(self: *const Runtime) bool {
        return self.scenario_ran;
    }

    pub fn debugRunScenario(self: *Runtime, index: i32) void {
        if (index < 0) return;
        self.runScenario(@intCast(index));
    }

    pub fn debugRunAllScenarios(self: *Runtime) void {
        self.runAllScenarios();
    }

    pub fn debugSelectedX(self: *const Runtime) f64 {
        if (self.state.selectedNode()) |node| return node.transform.position[0];
        return 0;
    }

    pub fn debugCanUndo(self: *const Runtime) bool {
        return self.state.canUndo();
    }

    pub fn debugMeshesDrawn(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.meshes_drawn);
    }

    pub fn debugGizmoArm(self: *const Runtime, axis_index: i32) ?[4]f32 {
        if (axis_index < 0 or axis_index >= 3) return null;
        const gizmo_frame = self.currentGizmoFrame() orelse return null;
        const arm = gizmo_frame.arms[@intCast(axis_index)] orelse return null;
        const offset_x: f32 = @floatFromInt(self.viewport_rect[0]);
        const offset_y: f32 = @floatFromInt(self.viewport_rect[1]);
        return .{ arm.from.x + offset_x, arm.from.y + offset_y, arm.to.x + offset_x, arm.to.y + offset_y };
    }

    pub fn debugGizmoRingPoint(self: *const Runtime, axis_index: i32) ?[4]f32 {
        if (axis_index < 0 or axis_index >= 3) return null;
        const gizmo_frame = self.currentGizmoFrame() orelse return null;
        const ring = gizmo_frame.rings[@intCast(axis_index)] orelse return null;
        const offset_x: f32 = @floatFromInt(self.viewport_rect[0]);
        const offset_y: f32 = @floatFromInt(self.viewport_rect[1]);
        const a = ring.around[4];
        const b = ring.around[4 + gizmo.around_count / 4];
        return .{ a.x + offset_x, a.y + offset_y, b.x + offset_x, b.y + offset_y };
    }

    pub fn debugSelectedScaleX(self: *const Runtime) f64 {
        if (self.state.selectedNode()) |node| return node.transform.scale[0];
        return 1;
    }

    pub fn debugSelectedModelParam(self: *Runtime, index: i32) f64 {
        const context = self.selectedModelContext() orelse return 0;
        if (index < 0 or @as(usize, @intCast(index)) >= context.definition.specs.len) return 0;
        for (self.state.document.models.instances.items) |instance| {
            if (!instance.id.eql(context.instance_id)) continue;
            if (@as(usize, @intCast(index)) < instance.values.len) return instance.values[@intCast(index)].asFloat();
            return 0;
        }
        return 0;
    }

    pub fn debugSelectedModelWidth(self: *const Runtime) f64 {
        const node = self.state.selectedNode() orelse return 0;
        if (node.kind != .model_instance) return 0;
        const instance_id = node.model_instance orelse return 0;
        for (self.state.document.models.instances.items) |instance| {
            if (!instance.id.eql(instance_id)) continue;
            const definition = model.findDefinition(self.definitions, instance.definition_name) orelse return 0;
            const value = self.state.document.models.param(instance_id, definition, "width") orelse return 0;
            return value.asFloat();
        }
        return 0;
    }

    pub fn debugSelectedModelOverrideCount(self: *const Runtime) i32 {
        const node = self.state.selectedNode() orelse return -1;
        if (node.kind != .model_instance) return -1;
        const instance_id = node.model_instance orelse return -1;
        const override = self.state.document.models.getOverride(instance_id, "") orelse return 0;
        return @intCast(override.fields.len + @intFromBool(override.removed) + @intFromBool(override.local != null) + @intFromBool(override.visible != null) + @intFromBool(override.material != null));
    }

    pub fn debugSelectedModelRemoved(self: *const Runtime) bool {
        const node = self.state.selectedNode() orelse return false;
        if (node.kind != .model_instance) return false;
        const instance_id = node.model_instance orelse return false;
        const override = self.state.document.models.getOverride(instance_id, "") orelse return false;
        return override.removed;
    }

    pub fn debugSelectedYaw(self: *const Runtime) f64 {
        if (self.state.selectedNode()) |node| return node.transform.rotation_degrees[1];
        return 0;
    }

    pub fn debugGizmoAxis(self: *const Runtime) i32 {
        const axis = self.active_gizmo_axis orelse return -1;
        return @backingInt(axis);
    }

    pub fn debugDraggingGizmo(self: *const Runtime) bool {
        return self.gizmo_drag != null;
    }

    pub fn debugCameraEyeX(self: *const Runtime) f64 {
        return self.camera_eye[0];
    }

    pub fn debugCameraTargetX(self: *const Runtime) f64 {
        return self.camera_target[0];
    }

    pub fn debugViewportWidth(self: *const Runtime) i32 {
        return self.viewport_rect[2];
    }

    pub fn debugViewportHeight(self: *const Runtime) i32 {
        return self.viewport_rect[3];
    }

    pub fn debugUiFontLoaded(self: *const Runtime) bool {
        return self.ui_fonts.loaded();
    }

    /// Number of baked raster sizes in the runtime UI font provider. Zero while the
    /// provider is still the live TrueType provider (not yet re-baked).
    pub fn debugUiFontSizeCount(self: *const Runtime) i32 {
        if (self.ui_fonts.cookedLoaded()) {
            return @intCast(self.ui_fonts.cooked.?.sizes.len);
        }
        return 0;
    }

    pub const DebugUiDrawSummary = struct {
        shapes: i32 = 0,
        images: i32 = 0,
        texts: i32 = 0,
        glyphs: i32 = 0,
    };

    pub fn debugUiDrawSummary(self: *Runtime, world: *const ecs.World) DebugUiDrawSummary {
        var list = loomis.ui.renderer.buildDrawList(self.allocator, world, .{
            .dp_ratio = self.dp_ratio,
            .fonts = &self.ui_fonts,
            .textures = &self.ui_textures,
            .input = &self.ui_input,
        }) catch return .{};
        defer list.deinit();
        return .{
            .shapes = @intCast(list.shapeCount()),
            .images = @intCast(list.imageCount()),
            .texts = @intCast(list.textCount()),
            .glyphs = @intCast(list.glyphs.items.len),
        };
    }

    pub fn debugViewportX(self: *const Runtime) i32 {
        return self.viewport_rect[0];
    }

    pub fn playing(self: *const Runtime) bool {
        return self.state.playing;
    }

    fn activeTextInput(self: *Runtime) ?struct { input: *loomis.ui.input.InputState, world: *ecs.World } {
        if (!self.player_mode) {
            if (self.editor_shell) |*shell| {
                if (shell.input.edit != null) return .{ .input = &shell.input, .world = &shell.world };
            }
        }
        if (self.ui_input.edit != null) {
            if (self.activeUiWorld()) |world| return .{ .input = &self.ui_input, .world = world };
        }
        return null;
    }

    fn requestTextInputShow(self: *Runtime) void {
        self.text_input_show_request +%= 1;
    }

    /// Changes whenever a tap/focus interaction wants the platform soft keyboard shown even
    /// if text-input focus was already active. Native hosts compare it with their last request.
    pub fn debugTextInputShowRequest(self: *const Runtime) u64 {
        return self.text_input_show_request;
    }

    pub fn debugTextInputActive(self: *Runtime) bool {
        if (!self.initialized) return false;
        if (self.code_editor) |*state| {
            if (state.open) return true;
        }
        return self.activeTextInput() != null;
    }

    pub fn textInputValue(self: *Runtime) []const u8 {
        const state = self.activeTextInput() orelse return "";
        const edit = if (state.input.edit) |*value| value else return "";
        return edit.bufferSlice();
    }

    pub fn textInputValueCopy(self: *const Runtime, out: []u8) usize {
        if (out.len == 0) return 0;
        if (!self.player_mode) {
            if (self.editor_shell) |*shell| {
                if (shell.input.edit) |*edit| {
                    const source = edit.bufferSlice();
                    const length = @min(source.len, out.len);
                    if (length > 0) @memcpy(out[0..length], source[0..length]);
                    return length;
                }
            }
        }
        if (self.ui_input.edit) |*edit| {
            const source = edit.bufferSlice();
            const length = @min(source.len, out.len);
            if (length > 0) @memcpy(out[0..length], source[0..length]);
            return length;
        }
        return 0;
    }

    pub fn textInputRect(self: *Runtime) ?[4]i32 {
        if (self.activeTextInput()) |state| {
            const edit = if (state.input.edit) |*value| value else return self.codeEditorTextInputRect();
            const bounds = state.world.get(edit.entity, loomis.ui.components.Bounds) orelse return self.codeEditorTextInputRect();
            if (!bounds.laid_out or !bounds.visible) return self.codeEditorTextInputRect();
            const rect = bounds.rect;
            if (rect.width <= 0 or rect.height <= 0) return self.codeEditorTextInputRect();
            const scale = @max(self.dp_ratio, 0.001);
            var offset_x: f32 = 0;
            var offset_y: f32 = 0;
            if (self.editor_shell) |*shell| {
                if (state.world != &shell.world) {
                    offset_x = @floatFromInt(self.viewport_rect[0]);
                    offset_y = @floatFromInt(self.viewport_rect[1]);
                }
            }
            return .{
                @intFromFloat(@round(offset_x + rect.x * scale)),
                @intFromFloat(@round(offset_y + rect.y * scale)),
                @intFromFloat(@round(rect.width * scale)),
                @intFromFloat(@round(rect.height * scale)),
            };
        }
        return self.codeEditorTextInputRect();
    }

    fn codeEditorTextInputRect(self: *Runtime) ?[4]i32 {
        const state = if (self.code_editor) |*value| value else return null;
        if (!state.open) return null;
        if (self.debugUiRect("code-editor-area")) |rect| return rect;
        // Fallback: center of screen so mobile IME focuses.
        const w = @max(self.width, 1);
        const h = @max(self.height, 1);
        return .{ @divTrunc(w, 4), @divTrunc(h, 4), @divTrunc(w, 2), @divTrunc(h, 2) };
    }

    pub fn debugTerrainChunksDrawn(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.terrain_chunks_drawn);
    }

    pub fn debugTerrainChunksResident(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.terrain_chunks_resident);
    }

    pub fn debugTerrainTriangles(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.terrain_triangles);
    }

    pub fn debugTerrainLod(self: *const Runtime, lod: i32) i32 {
        if (lod < 0 or lod >= 3) return 0;
        return @intCast(self.scene_renderer.stats.terrain_lods[@intCast(lod)]);
    }

    pub fn debugTerrainResidentLod(self: *const Runtime, lod: i32) i32 {
        if (lod < 0 or lod >= 3) return 0;
        return @intCast(self.scene_renderer.stats.terrain_resident_lods[@intCast(lod)]);
    }

    pub fn debugTerrainMeshBuilds(self: *const Runtime) i32 {
        return @intCast(@min(self.scene_renderer.terrain.stats.mesh_builds, std.math.maxInt(i32)));
    }

    pub fn debugTerrainBusy(self: *const Runtime) bool {
        return self.scene_renderer.terrainBusy();
    }

    pub fn debugSdfChunksDrawn(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.sdf_chunks_drawn);
    }

    pub fn debugSdfChunksResident(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.sdf_chunks_resident);
    }

    pub fn debugSdfTriangles(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.sdf_triangles);
    }

    pub fn debugSdfResidentLod(self: *const Runtime, lod: i32) i32 {
        if (lod < 0 or lod >= 3) return 0;
        return @intCast(self.scene_renderer.stats.sdf_resident_lods[@intCast(lod)]);
    }

    pub fn debugSdfMeshBuilds(self: *const Runtime) i32 {
        return @intCast(@min(self.scene_renderer.sdf.stats.mesh_builds, std.math.maxInt(i32)));
    }

    pub fn debugSdfBusy(self: *const Runtime) bool {
        return self.scene_renderer.sdfBusy();
    }

    pub fn debugVoxelChunksDrawn(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.voxel_chunks_drawn);
    }

    pub fn debugVoxelChunksResident(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.voxel_chunks_resident);
    }

    pub fn debugVoxelTriangles(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.voxel_triangles);
    }

    pub fn debugVoxelResidentLod(self: *const Runtime, lod: i32) i32 {
        if (lod < 0 or lod >= 3) return 0;
        return @intCast(self.scene_renderer.stats.voxel_resident_lods[@intCast(lod)]);
    }

    pub fn debugVoxelMeshBuilds(self: *const Runtime) i32 {
        return @intCast(@min(self.scene_renderer.voxel.stats.mesh_builds, std.math.maxInt(i32)));
    }

    pub fn debugVoxelBusy(self: *const Runtime) bool {
        return self.scene_renderer.voxelBusy();
    }

    pub fn debugTilesDrawn(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.tiles_drawn);
    }

    pub fn debugActiveTilemapLayerCount(self: *const Runtime) i32 {
        const name = self.active_tilemap_name orelse return 0;
        const map = self.findTilemap(name) orelse return 0;
        return @intCast(map.asset.layers.items.len);
    }

    pub fn debugActiveTileLayer(self: *const Runtime) i32 {
        return @intCast(self.active_layer_index);
    }

    pub fn debugTileLayerKind(self: *const Runtime, layer_index: i32) i32 {
        if (layer_index < 0) return -1;
        const name = self.active_tilemap_name orelse return -1;
        const map = self.findTilemap(name) orelse return -1;
        const index: usize = @intCast(layer_index);
        if (index >= map.asset.layers.items.len) return -1;
        return switch (map.asset.layers.items[index].kind) {
            .plain => 0,
            .auto_tile => 1,
        };
    }

    pub fn debugTileSourceValue(self: *const Runtime, layer_index: i32, x: i32, y: i32) u32 {
        if (layer_index < 0 or x < 0 or y < 0) return 0;
        const name = self.active_tilemap_name orelse return 0;
        const map = self.findTilemap(name) orelse return 0;
        const index: usize = @intCast(layer_index);
        if (index >= map.asset.layers.items.len) return 0;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux >= map.asset.width or uy >= map.asset.height) return 0;
        const cell: usize = @intCast(@as(u64, uy) * map.asset.width + ux);
        return map.asset.sourceValue(index, cell) catch 0;
    }

    pub fn debugTileResolvedValue(self: *const Runtime, layer_index: i32, x: i32, y: i32) u32 {
        if (layer_index < 0 or x < 0 or y < 0) return 0;
        const name = self.active_tilemap_name orelse return 0;
        const map = self.findTilemap(name) orelse return 0;
        const index: usize = @intCast(layer_index);
        if (index >= map.asset.layers.items.len) return 0;
        const tileset = self.findTileset(map.asset.tileset) orelse return 0;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux >= map.asset.width or uy >= map.asset.height) return 0;
        const tile = map.asset.resolveCell(&tileset.asset, index, ux, uy) catch null;
        return tile orelse 0;
    }

    pub fn debugTileCompositedValue(self: *const Runtime, x: i32, y: i32) u32 {
        if (x < 0 or y < 0) return 0;
        const name = self.active_tilemap_name orelse return 0;
        const map = self.findTilemap(name) orelse return 0;
        const tileset = self.findTileset(map.asset.tileset) orelse return 0;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux >= map.asset.width or uy >= map.asset.height) return 0;
        const tile = map.asset.compositedTileAt(&tileset.asset, ux, uy) catch null;
        return tile orelse 0;
    }

    pub fn debugPaletteTile(self: *const Runtime) u32 {
        return self.palette_tile;
    }

    pub fn debugAutoSlot(self: *const Runtime, mask: i32) u32 {
        if (mask < 0 or mask >= 16) return 0;
        const tileset_name = self.active_tileset_name orelse return 0;
        const tileset = self.findTileset(tileset_name) orelse return 0;
        const set_index = self.activeAutoSetIndex(tileset) orelse return 0;
        return tileset.asset.auto_sets.items[set_index].tiles[@intCast(mask)];
    }

    pub fn debugAutoGhostTile(self: *const Runtime, cell_x: i32, cell_y: i32) u32 {
        if (!self.camera_matches_2d) return 0;
        if (self.state.tool != .brush and self.state.tool != .eraser and self.state.tool != .rectangle) return 0;
        const hit = self.hover_tile orelse return 0;
        const name = self.active_tilemap_name orelse return 0;
        const map = self.findTilemap(name) orelse return 0;
        if (self.active_layer_index >= map.asset.layers.items.len) return 0;
        const layer = map.asset.layers.items[self.active_layer_index];
        if (!layer.visible or layer.locked) return 0;
        const tileset = self.findTileset(map.asset.tileset) orelse return 0;
        return autoGhostTileForCell(&map.asset, tileset, self.active_layer_index, hit, cell_x, cell_y, self.state.tool == .eraser) orelse 0;
    }

    pub fn debugEditorCamera2D(self: *const Runtime) [3]f32 {
        return .{
            self.editor_camera_2d.center[0],
            self.editor_camera_2d.center[1],
            self.editor_camera_2d.half_height,
        };
    }

    pub fn debugTileScreenPoint(self: *const Runtime, tile_x: i32, tile_y: i32, sample: bool) [2]f32 {
        if (!self.camera_matches_2d) return .{ 0, 0 };
        const name = self.active_tilemap_name orelse return .{ 0, 0 };
        const map = self.findTilemap(name) orelse return .{ 0, 0 };
        const tile_size = map.asset.tile_size;
        const world: [2]f32 = if (sample)
            .{ @as(f32, @floatFromInt(tile_x)) * tile_size, @as(f32, @floatFromInt(tile_y)) * tile_size }
        else
            viewport_2d.tileCenterWorld(.{ 0, 0 }, tile_size, tile_x, tile_y);
        return viewport_2d.worldToScreen(self.editor_camera_2d, self.viewport2D(), world);
    }

    pub fn debugProfilerText(self: *const Runtime) []const u8 {
        return self.profile_text[0..self.profile_len];
    }

    pub fn debugBackendMaxTextureSize(self: *const Runtime) i32 {
        return self.renderer.backend.max_texture_size;
    }

    pub fn debugBackendMaxLights(self: *const Runtime) i32 {
        return self.renderer.backend.max_lights;
    }

    pub fn debugBackendRendererText(self: *const Runtime) []const u8 {
        return self.renderer.backend.rendererText();
    }

    pub fn debugBackendVersionText(self: *const Runtime) []const u8 {
        return self.renderer.backend.versionText();
    }

    pub fn debugSwitchScene(self: *Runtime, index: i32) void {
        self.switchScene(index);
    }

    pub fn debugUiRect(self: *const Runtime, id: []const u8) ?[4]i32 {
        if (!self.initialized) return null;
        const shell = if (self.editor_shell) |*value| value else return null;
        const rect = shell.debugRect(id) orelse return null;
        const scale = @max(self.dp_ratio, 0.001);
        return .{
            @intFromFloat(@round(rect.x * scale)),
            @intFromFloat(@round(rect.y * scale)),
            @intFromFloat(@round(rect.width * scale)),
            @intFromFloat(@round(rect.height * scale)),
        };
    }

    pub fn debugUiChildCount(self: *const Runtime, id: []const u8) i32 {
        if (!self.initialized) return 0;
        const shell = if (self.editor_shell) |*value| value else return 0;
        return shell.debugChildCount(id);
    }

    pub fn debugCodeEditorScrollLine(self: *const Runtime) f32 {
        if (self.code_editor) |state| {
            if (state.open) return state.buffer.scroll_line;
        }
        return 0;
    }

    pub fn debugCodeEditorVisibleLineCount(self: *const Runtime) usize {
        if (self.code_editor) |state| {
            if (state.open) return self.codeEditorVisibleLineCount();
        }
        return 0;
    }

    pub fn debugCodeEditorDiagnosticCount(self: *const Runtime) usize {
        if (self.code_editor) |state| {
            if (state.open) return state.diagnostic_count;
        }
        return 0;
    }

    pub fn debugCodeEditorDiagnosticLine(self: *const Runtime, index: usize) i32 {
        if (self.code_editor) |state| {
            if (state.open and index < state.diagnostic_count) return @intCast(state.diagnostics[index].line);
        }
        return -1;
    }

    pub fn debugCodeEditorCompletionVisible(self: *const Runtime) bool {
        if (self.code_editor) |state| {
            if (state.open) return state.completion_visible;
        }
        return false;
    }

    pub fn debugCodeEditorCompletionCount(self: *const Runtime) usize {
        if (self.code_editor) |state| {
            if (state.open) return state.completion_count;
        }
        return 0;
    }

    pub fn debugCodeEditorCompletionLabel(self: *const Runtime, index: usize) []const u8 {
        if (self.code_editor) |state| {
            if (state.open and index < state.completion_count) return state.completion_items[index].labelSlice();
        }
        return "";
    }

    pub fn debugCodeEditorBufferSlice(self: *const Runtime) []const u8 {
        if (self.code_editor) |state| {
            if (state.open) return state.buffer.slice();
        }
        return "";
    }

    pub fn debugCodeEditorSetSource(self: *Runtime, source: []const u8) void {
        if (self.code_editor) |*state| {
            if (!state.open) return;
            state.buffer.setText(source) catch return;
            state.buffer.setCaret(state.buffer.slice().len);
            state.follow_caret = true;
            state.visible_lines = self.codeEditorVisibleLineCount();
            state.buffer.ensureCaretVisible(state.visible_lines);
            state.completion_visible = false;
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
    }

    pub fn scrollUiElementIntoView(self: *Runtime, id: []const u8) void {
        if (!self.initialized) return;
        if (self.editor_shell) |*shell| {
            if (shell.scrollKeyIntoView(id)) {
                self.ui_model_dirty = true;
                self.redraw_requested = true;
            }
        }
    }

    /// Update the optional relay indicator shown at the right end of the editor status bar.
    pub fn setAgentRelayStatus(self: *Runtime, status: editor.state.AgentRelayStatus) void {
        if (self.state.agent_relay == status) return;
        self.state.agent_relay = status;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    /// Apply one query/command request from an external controller on the main thread.
    /// The caller owns the returned JSON bytes. Successful commands immediately invalidate
    /// the same preview/UI caches as user edits, so a visible editor updates on the next frame.
    fn agentSaveProject(userdata: ?*anyopaque) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        self.saveProject();
        return !self.state.isDirty();
    }

    fn agentSetPlaying(userdata: ?*anyopaque, play: bool) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        if (self.state.playing == play) return true;
        self.togglePlay();
        return self.state.playing == play;
    }

    fn agentResetCamera(userdata: ?*anyopaque) void {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
        if (self.camera_matches_2d) {
            self.resetEditorCamera2DFromAuthored();
        } else {
            self.camera_manual_override = false;
        }
        self.redraw_requested = true;
        self.setStatus("Reset camera view");
    }

    fn agentListScenes(userdata: ?*anyopaque, allocator: Allocator) ![]editor.commands.HostScene {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return error.InvalidHost));
        const scenes = try allocator.alloc(editor.commands.HostScene, self.project.sceneCount());
        errdefer allocator.free(scenes);
        for (scenes, 0..) |*scene, index| {
            const entry = self.project.sceneEntry(index) orelse return error.SceneMissing;
            scene.* = .{
                .path = entry.path,
                .active = index == self.project.active_scene,
                .dirty = entry.dirty,
            };
        }
        return scenes;
    }

    fn agentOpenScene(userdata: ?*anyopaque, path: []const u8) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        const index = self.project.findSceneIndex(path) orelse return false;
        if (index == self.project.active_scene) return true;
        self.switchScene(@intCast(index));
        return self.project.active_scene == index;
    }

    fn agentCreateScene(userdata: ?*anyopaque) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        const before = self.project.sceneCount();
        self.createScene();
        return self.project.sceneCount() > before;
    }

    fn agentListAssets(userdata: ?*anyopaque, allocator: Allocator) ![]editor.commands.HostAsset {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return error.InvalidHost));
        self.ensureAssetCatalog();
        const assets = try allocator.alloc(editor.commands.HostAsset, self.asset_catalog.items.len);
        errdefer allocator.free(assets);
        for (assets, self.asset_catalog.items) |*asset, entry| {
            asset.* = .{
                .kind = entry.kind.label(),
                .name = entry.name,
                .path = entry.path,
                .status = @tagName(entry.status),
                .detail = entry.detail,
            };
        }
        return assets;
    }

    fn agentPlacePrefab(userdata: ?*anyopaque, name: []const u8, parent: ?Id, position: [3]f32) ?Id {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return null));
        const before = self.state.document.nodes.items.len;
        self.placePrefabAsset(name, parent, position);
        if (self.state.document.nodes.items.len == before) return null;
        const selected = self.state.selection orelse return null;
        const node = self.state.document.findNodeConst(selected) orelse return null;
        if (node.kind != .prefab_instance) return null;
        const placed = node.prefab_asset orelse return null;
        if (!std.mem.eql(u8, placed, name)) return null;
        return selected;
    }

    fn agentPromotePrefab(userdata: ?*anyopaque, node_id: Id, name: []const u8) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        if (self.project.findPrefabConst(name) != null) return false;
        if (self.state.document.findNodeConst(node_id) == null) return false;
        self.prefab_selection = null;
        _ = self.state.selectNode(node_id);
        self.setPrefabPromoteName(name);
        self.promoteSelectedToPrefab();
        return self.project.findPrefabConst(name) != null;
    }

    fn agentHostScript(
        self: *Runtime,
        arena: Allocator,
        definition: *const script_runtime_mod.ScriptDefinition,
        index: usize,
        include_source: bool,
    ) !editor.commands.HostScript {
        return .{
            .name = try arena.dupe(u8, definition.name),
            .path = try arena.dupe(u8, definition.path),
            .selected = index == self.selected_script,
            .valid = definition.valid and definition.diagnostic.len == 0,
            .diagnostic = try arena.dupe(u8, definition.diagnostic),
            .source = if (include_source) try arena.dupe(u8, definition.source) else "",
            .behavior = if (definition.declaration) |owned| try arena.dupe(u8, owned.decl.name) else null,
        };
    }

    fn agentListScripts(userdata: ?*anyopaque, arena: Allocator) ![]editor.commands.HostScript {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return error.InvalidHost));
        const scripts = try arena.alloc(editor.commands.HostScript, self.scripts.definitionCount());
        for (self.scripts.definitions.items, 0..) |*definition, index| {
            scripts[index] = try self.agentHostScript(arena, definition, index, false);
        }
        return scripts;
    }

    fn agentReadScript(userdata: ?*anyopaque, arena: Allocator, name: ?[]const u8) !?editor.commands.HostScript {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return error.InvalidHost));
        const index = if (name) |script_name|
            self.scripts.definitionIndex(script_name) orelse return null
        else blk: {
            if (self.selected_script >= self.scripts.definitionCount()) return null;
            break :blk self.selected_script;
        };
        const definition = self.scripts.definitionAt(index) orelse return null;
        return try self.agentHostScript(arena, definition, index, true);
    }

    fn agentCreateScript(userdata: ?*anyopaque, name: []const u8, source: ?[]const u8) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        return self.createScriptWithSource(name, source);
    }

    fn agentSelectScript(userdata: ?*anyopaque, name: []const u8) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        const index = self.scripts.definitionIndex(name) orelse return false;
        if (self.code_editor) |*code_editor| {
            if (code_editor.open and code_editor.isDirty() and code_editor.script_index != index) return false;
        }
        self.selectScript(@intCast(index));
        return self.selected_script == index;
    }

    fn agentReloadScript(userdata: ?*anyopaque, name: []const u8) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        return self.reloadScriptByName(name);
    }

    fn agentListBehaviors(userdata: ?*anyopaque, arena: Allocator) ![]editor.commands.HostBehavior {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return error.InvalidHost));
        var count: usize = 0;
        for (self.scripts.definitions.items) |definition| {
            if (!definition.valid or definition.declaration == null) continue;
            count += 1;
        }
        const behaviors = try arena.alloc(editor.commands.HostBehavior, count);
        var write_index: usize = 0;
        for (self.scripts.definitions.items) |definition| {
            const owned = definition.declaration orelse continue;
            if (!definition.valid) continue;
            const decl = &owned.decl;
            const params = try arena.alloc(editor.commands.HostBehaviorParam, decl.params.len);
            for (decl.params, 0..) |*param, param_index| {
                const default_value = behavior_schema.resolveValue(param, null);
                const default_text = behavior_schema.formatValue(arena, param, default_value) catch try arena.dupe(u8, "");
                var options: []const []const u8 = &.{};
                if (param.options.len > 0) {
                    const choices = try arena.alloc([]const u8, param.options.len);
                    for (param.options, 0..) |option, choice_index| {
                        choices[choice_index] = try arena.dupe(u8, option);
                    }
                    options = choices;
                }
                params[param_index] = .{
                    .name = try arena.dupe(u8, param.name),
                    .label = try arena.dupe(u8, param.displayLabel()),
                    .kind = @tagName(param.kind),
                    .default = default_text,
                    .options = options,
                    .schema = try arena.dupe(u8, param.schema),
                    .min = param.min,
                    .max = param.max,
                    .step = param.step,
                };
            }
            behaviors[write_index] = .{
                .name = try arena.dupe(u8, decl.name),
                .label = try arena.dupe(u8, decl.displayLabel()),
                .script = try arena.dupe(u8, definition.name),
                .params = params,
            };
            write_index += 1;
        }
        return behaviors;
    }

    fn agentCodeEditorState(userdata: ?*anyopaque, arena: Allocator) !editor.commands.HostCodeEditorState {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return error.InvalidHost));
        var result = editor.commands.HostCodeEditorState{};
        if (self.scripts.definitionAt(self.selected_script)) |definition| {
            result.selected_script = try arena.dupe(u8, definition.name);
        }
        const state = if (self.code_editor) |*value| value else return result;
        if (!state.open) return result;
        result.open = true;
        result.script_name = try arena.dupe(u8, state.name());
        result.script_path = try arena.dupe(u8, state.path());
        result.dirty = state.isDirty();
        result.buffer_revision = state.buffer.revision;
        result.buffer_length = state.buffer.slice().len;
        const caret = state.buffer.caretPosition();
        result.caret_line = caret.line + 1;
        result.caret_column = caret.column + 1;
        result.caret_offset = state.buffer.caret;
        result.status = try arena.dupe(u8, state.statusText());
        result.source = try arena.dupe(u8, state.buffer.slice());
        if (self.scripts.definitionAt(state.script_index)) |definition| {
            result.script_valid = definition.valid and definition.diagnostic.len == 0;
            result.script_diagnostic = try arena.dupe(u8, definition.diagnostic);
        }
        result.analysis_available = state.analysis_available;
        const analysis_is_current = state.analysis_checked and
            state.analysis_has_revision and state.analysis_last_revision == state.buffer.revision;
        result.analysis_checked = analysis_is_current;
        result.analysis_pending = state.analysis_available and
            (state.analysis_dirty or state.completion_pending or !analysis_is_current);
        if (analysis_is_current and state.diagnostic_count > 0) {
            const diagnostics = try arena.alloc(editor.commands.HostCodeDiagnostic, state.diagnostic_count);
            for (state.diagnostics[0..state.diagnostic_count], 0..) |diagnostic, index| {
                diagnostics[index] = .{
                    .line = diagnostic.line + 1,
                    .column = diagnostic.column + 1,
                    .end_line = diagnostic.end_line + 1,
                    .end_column = diagnostic.end_column + 1,
                    .message = try arena.dupe(u8, diagnostic.messageSlice()),
                };
            }
            result.diagnostics = diagnostics;
        }
        return result;
    }

    fn agentCodeEditorOpen(userdata: ?*anyopaque, name: []const u8) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        const index = self.scripts.definitionIndex(name) orelse return false;
        if (self.code_editor) |*existing| {
            if (existing.open and existing.script_index == index and std.mem.eql(u8, existing.name(), name)) {
                self.selected_script = index;
                return true;
            }
            if (existing.open and existing.isDirty()) return false;
        }
        self.selected_script = index;
        self.openSelectedScriptInCodeEditor();
        const state = if (self.code_editor) |*value| value else return false;
        return state.open and std.mem.eql(u8, state.name(), name);
    }

    fn agentCodeEditorClose(userdata: ?*anyopaque, force: bool) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        self.closeCodeEditor(force);
        return !self.codeEditorIsOpen();
    }

    fn agentCodeEditorSave(userdata: ?*anyopaque) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        return self.saveCodeEditor();
    }

    fn agentCodeEditorRevert(userdata: ?*anyopaque) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        return self.revertCodeEditor();
    }

    fn agentCodeEditorSetSource(userdata: ?*anyopaque, source: []const u8) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        const state = if (self.code_editor) |*value| value else return false;
        if (!state.open) return false;
        const previous_caret: usize = state.buffer.caret;
        state.buffer.setText(source) catch return false;
        state.buffer.setCaret(@min(previous_caret, state.buffer.slice().len));
        state.completion_visible = false;
        state.completion_pending = false;
        state.setStatus("Updated script buffer");
        state.ensureCaretVisible(self.codeEditorVisibleLineCount());
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return true;
    }

    fn agentCodeEditorReplaceRange(userdata: ?*anyopaque, start: usize, end: usize, text: []const u8) bool {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
        const state = if (self.code_editor) |*value| value else return false;
        if (!state.open) return false;
        state.buffer.replaceRange(start, end, text) catch return false;
        state.completion_visible = false;
        state.completion_pending = false;
        state.setStatus("Updated script buffer");
        state.ensureCaretVisible(self.codeEditorVisibleLineCount());
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        return true;
    }

    pub fn handleAgentRequest(self: *Runtime, allocator: Allocator, request_bytes: []const u8) ![]u8 {
        const result = try editor.commands.handle(allocator, &self.state, request_bytes, .{
            .playing = self.state.playing,
            .tilemap_context = self.historyTilemapContext(),
            .host = .{
                .userdata = self,
                .save_project = agentSaveProject,
                .set_playing = agentSetPlaying,
                .reset_camera = agentResetCamera,
                .list_scenes = agentListScenes,
                .open_scene = agentOpenScene,
                .create_scene = agentCreateScene,
                .list_scripts = agentListScripts,
                .read_script = agentReadScript,
                .create_script = agentCreateScript,
                .select_script = agentSelectScript,
                .reload_script = agentReloadScript,
                .list_behaviors = agentListBehaviors,
                .code_editor_state = agentCodeEditorState,
                .code_editor_open = agentCodeEditorOpen,
                .code_editor_close = agentCodeEditorClose,
                .code_editor_save = agentCodeEditorSave,
                .code_editor_revert = agentCodeEditorRevert,
                .code_editor_set_source = agentCodeEditorSetSource,
                .code_editor_replace_range = agentCodeEditorReplaceRange,
                .list_assets = agentListAssets,
                .place_prefab = agentPlacePrefab,
                .promote_prefab = agentPromotePrefab,
            },
        });
        if (result.command_applied) {
            if (result.document_changed) {
                self.preview_dirty = true;
                self.setStatus("Agent updated the scene");
            }
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
        return result.bytes;
    }

    pub fn debugAddNodes(self: *Runtime, count: i32) i32 {
        var added: i32 = 0;
        var remaining = @max(count, 0);
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        while (remaining > 0) : (remaining -= 1) {
            var id = Id.fromWords(0xED170101, self.next_node_id);
            while (self.state.document.findNodeConst(id) != null) {
                self.next_node_id += 1;
                id = Id.fromWords(0xED170101, self.next_node_id);
            }
            self.next_node_id += 1;
            const name = std.fmt.allocPrint(self.allocator, "Debug Node {d}", .{self.next_node_id}) catch break;
            defer self.allocator.free(name);
            const node = scene_document.SceneNode{
                .id = id,
                .parent = parent_id,
                .name = name,
                .kind = .group,
            };
            self.state.addNode(self.state.document.nodes.items.len, node) catch break;
            added += 1;
        }
        self.preview_dirty = true;
        self.ui_model_dirty = true;
        self.redraw_requested = true;
        self.setStatusFmt("Added {d} debug nodes", .{added});
        return added;
    }

    pub fn debugSceneCount(self: *const Runtime) i32 {
        return @intCast(self.project.sceneCount());
    }

    pub fn debugActiveScene(self: *const Runtime) i32 {
        return @intCast(self.project.active_scene);
    }

    pub fn debugScriptCount(self: *const Runtime) i32 {
        return @intCast(self.scripts.definitionCount());
    }

    pub fn debugSelectedScript(self: *const Runtime) i32 {
        return @intCast(self.selected_script);
    }

    pub fn debugScriptOK(self: *const Runtime, index: i32) bool {
        if (index < 0) return false;
        const definition = self.scripts.definitionAt(@intCast(index)) orelse return false;
        return definition.valid and definition.diagnostic.len == 0;
    }

    pub fn debugScriptDiagnostic(self: *const Runtime, index: i32) []const u8 {
        if (index < 0) return "";
        const definition = self.scripts.definitionAt(@intCast(index)) orelse return "";
        return definition.diagnostic;
    }

    pub fn debugScriptInstances(self: *const Runtime) i32 {
        return @intCast(self.scripts.instances.items.len);
    }

    fn debugPlayEntityPosition(self: *Runtime, name: []const u8, axis: usize) f64 {
        const world = self.play.world() orelse return std.math.nan(f64);
        var query = world.query(.{scene_runtime.SceneName}, .{}) catch return std.math.nan(f64);
        while (query.next()) |item| {
            if (!std.mem.eql(u8, item.values[0].asSlice(), name)) continue;
            if (world.get(item.entity, comp.Transform2D)) |transform| return transform.position[axis];
            if (world.get(item.entity, comp.Transform3D)) |transform| return transform.position[axis];
            return std.math.nan(f64);
        }
        return std.math.nan(f64);
    }

    pub fn debugPlayEntityY(self: *Runtime, name: []const u8) f64 {
        return self.debugPlayEntityPosition(name, 1);
    }

    pub fn debugPlayEntityX(self: *Runtime, name: []const u8) f64 {
        return self.debugPlayEntityPosition(name, 0);
    }

    pub fn debugPlaySelectedName(self: *Runtime) []const u8 {
        const entity = self.playSelectionAlive() orelse return "";
        const world = self.play.world() orelse return "";
        return self.playEntityLabel(world, entity);
    }

    pub fn debugPlaySelectedRuntimeOnly(self: *Runtime) bool {
        const entity = self.playSelectionAlive() orelse return false;
        const world = self.play.world() orelse return false;
        return self.playEntityAuthoredId(world, entity) == null;
    }

    pub fn debugPlayPendingEdits(self: *const Runtime) i32 {
        return @intCast(self.play_edits.items.len);
    }

    pub fn debugPauseOnScriptError(self: *const Runtime) bool {
        return self.pause_on_script_error;
    }

    pub fn debugPlayLogCount(self: *const Runtime) i32 {
        return @intCast(self.scripts.logCount());
    }

    pub fn debugPlayLogScript(self: *const Runtime, index: i32) []const u8 {
        if (index < 0) return "";
        const entry = self.scripts.logAt(@intCast(index)) orelse return "";
        return entry.script_name;
    }

    pub fn debugPlayLogMessage(self: *const Runtime, index: i32) []const u8 {
        if (index < 0) return "";
        const entry = self.scripts.logAt(@intCast(index)) orelse return "";
        return entry.message;
    }

    pub fn debugPlayLogIsError(self: *const Runtime, index: i32) bool {
        if (index < 0) return false;
        const entry = self.scripts.logAt(@intCast(index)) orelse return false;
        return entry.kind == .error_event;
    }

    pub fn debugPlayLogNodeName(self: *Runtime, index: i32) []const u8 {
        if (index < 0) return "";
        const entry = self.scripts.logAt(@intCast(index)) orelse return "";
        if (entry.entity_bits == 0) return "";
        const world = self.play.world() orelse return "";
        const entity = ecs.Entity.fromBits(entry.entity_bits);
        if (!world.isAlive(entity)) return "";
        return self.playEntityLabel(world, entity);
    }

    pub fn debugAuthoredBehaviorParamNumber(self: *Runtime, node_name: []const u8, behavior_name: []const u8, param_name: []const u8) f64 {
        for (self.state.document.nodes.items) |node| {
            if (!std.mem.eql(u8, node.name, node_name)) continue;
            const attachment = self.state.document.findBehaviorConst(node.id, behavior_name) orelse return std.math.nan(f64);
            const declaration = self.scripts.behaviorDeclaration(behavior_name) orelse return std.math.nan(f64);
            const param = declaration.findParam(param_name) orelse return std.math.nan(f64);
            const value = storedBehaviorValue(attachment, param_name) orelse behavior_schema.resolveValue(param, null);
            return switch (value) {
                .f32 => |number| number,
                .f64 => |number| number,
                .i64 => |number| @floatFromInt(number),
                .u64 => |number| @floatFromInt(number),
                else => std.math.nan(f64),
            };
        }
        return std.math.nan(f64);
    }

    pub fn debugPlayBehaviorParamNumber(self: *Runtime, entity_name: []const u8, behavior_name: []const u8, param_name: []const u8) f64 {
        const world = self.play.world() orelse return std.math.nan(f64);
        const declaration = self.scripts.behaviorDeclaration(behavior_name) orelse return std.math.nan(f64);
        const param = declaration.findParam(param_name) orelse return std.math.nan(f64);
        var query = world.query(.{scene_runtime.SceneName}, .{}) catch return std.math.nan(f64);
        while (query.next()) |item| {
            if (!std.mem.eql(u8, item.values[0].asSlice(), entity_name)) continue;
            var ordinal: usize = 0;
            while (self.scripts.behaviorBindingAt(item.entity, ordinal)) |binding| : (ordinal += 1) {
                if (!std.mem.eql(u8, binding.name, behavior_name)) continue;
                for (binding.params) |stored| {
                    if (!std.mem.eql(u8, stored.name, param_name)) continue;
                    return switch (stored.value) {
                        .f32 => |number| number,
                        .f64 => |number| number,
                        .i64 => |number| @floatFromInt(number),
                        .u64 => |number| @floatFromInt(number),
                        else => std.math.nan(f64),
                    };
                }
                const value = behavior_schema.resolveValue(param, null);
                return switch (value) {
                    .f32 => |number| number,
                    .f64 => |number| number,
                    .i64 => |number| @floatFromInt(number),
                    .u64 => |number| @floatFromInt(number),
                    else => std.math.nan(f64),
                };
            }
        }
        return std.math.nan(f64);
    }

    pub fn debugBehaviorEntryCount(self: *const Runtime) i32 {
        return @intCast(self.behavior_entries.items.len);
    }

    pub fn debugBehaviorEntryName(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or index >= self.behavior_entries.items.len) return "";
        return self.behavior_entries.items[@intCast(index)].name;
    }

    pub fn debugBehaviorEntryAttached(self: *const Runtime, index: i32) bool {
        if (index < 0 or index >= self.behavior_entries.items.len) return false;
        return self.behavior_entries.items[@intCast(index)].attached;
    }

    fn debugExpand(self: *Runtime) ?prefab_mod.Expanded {
        return prefab_mod.expand(self.allocator, &self.state.document, self.project.prefabs.items, self.definitions) catch null;
    }

    pub fn debugExpandedNodeCount(self: *Runtime) i32 {
        var expanded = self.debugExpand() orelse return 0;
        defer expanded.deinit();
        return @intCast(expanded.document.nodes.items.len);
    }

    pub fn debugExpandedNodeName(self: *Runtime, index: i32) []const u8 {
        if (index < 0) return "";
        var expanded = self.debugExpand() orelse return "";
        defer expanded.deinit();
        if (@as(usize, @intCast(index)) >= expanded.document.nodes.items.len) return "";
        const name = expanded.document.nodes.items[@intCast(index)].name;
        const length = @min(name.len, self.debug_text_buffer.len - 1);
        @memcpy(self.debug_text_buffer[0..length], name[0..length]);
        self.debug_text_buffer[length] = 0;
        return self.debug_text_buffer[0..length];
    }

    pub fn debugExpandedNodeIndexByName(self: *Runtime, name: []const u8) i32 {
        var expanded = self.debugExpand() orelse return -1;
        defer expanded.deinit();
        for (expanded.document.nodes.items, 0..) |node, index| {
            if (std.mem.eql(u8, node.name, name)) return @intCast(index);
        }
        return -1;
    }

    pub fn debugExpandedNodeKind(self: *Runtime, index: i32) []const u8 {
        if (index < 0) return "";
        var expanded = self.debugExpand() orelse return "";
        defer expanded.deinit();
        if (@as(usize, @intCast(index)) >= expanded.document.nodes.items.len) return "";
        return @tagName(expanded.document.nodes.items[@intCast(index)].kind);
    }

    pub fn debugExpandedNodeX(self: *Runtime, index: i32) f64 {
        if (index < 0) return 0;
        var expanded = self.debugExpand() orelse return 0;
        defer expanded.deinit();
        if (@as(usize, @intCast(index)) >= expanded.document.nodes.items.len) return 0;
        return expanded.document.nodes.items[@intCast(index)].transform.position[0];
    }

    pub fn debugExpandedNodeY(self: *Runtime, index: i32) f64 {
        if (index < 0) return 0;
        var expanded = self.debugExpand() orelse return 0;
        defer expanded.deinit();
        if (@as(usize, @intCast(index)) >= expanded.document.nodes.items.len) return 0;
        return expanded.document.nodes.items[@intCast(index)].transform.position[1];
    }

    pub fn debugExpandedNodeVisible(self: *Runtime, index: i32) bool {
        if (index < 0) return false;
        var expanded = self.debugExpand() orelse return false;
        defer expanded.deinit();
        if (@as(usize, @intCast(index)) >= expanded.document.nodes.items.len) return false;
        return expanded.document.nodes.items[@intCast(index)].visible;
    }

    pub fn debugExpandedNodeBehaviorParamNumber(self: *Runtime, index: i32, behavior_name: []const u8, param_name: []const u8) f64 {
        if (index < 0) return std.math.nan(f64);
        var expanded = self.debugExpand() orelse return std.math.nan(f64);
        defer expanded.deinit();
        if (@as(usize, @intCast(index)) >= expanded.document.nodes.items.len) return std.math.nan(f64);
        const node = expanded.document.nodes.items[@intCast(index)];
        for (node.behaviors) |behavior| {
            if (!std.mem.eql(u8, behavior.name, behavior_name)) continue;
            for (behavior.params) |param| {
                if (!std.mem.eql(u8, param.name, param_name)) continue;
                return switch (param.value) {
                    .f32 => |number| number,
                    .f64 => |number| number,
                    .i64 => |number| @floatFromInt(number),
                    .u64 => |number| @floatFromInt(number),
                    else => std.math.nan(f64),
                };
            }
            if (self.scripts.behaviorDeclaration(behavior_name)) |decl| {
                for (decl.params) |*param| {
                    if (!std.mem.eql(u8, param.name, param_name)) continue;
                    const value = behavior_schema.resolveValue(param, null);
                    return switch (value) {
                        .f32 => |number| number,
                        .f64 => |number| number,
                        .i64 => |number| @floatFromInt(number),
                        .u64 => |number| @floatFromInt(number),
                        else => std.math.nan(f64),
                    };
                }
            }
        }
        if (self.scripts.behaviorDeclaration(behavior_name)) |decl| {
            for (decl.params) |*param| {
                if (!std.mem.eql(u8, param.name, param_name)) continue;
                const value = behavior_schema.resolveValue(param, null);
                return switch (value) {
                    .f32 => |number| number,
                    .f64 => |number| number,
                    .i64 => |number| @floatFromInt(number),
                    .u64 => |number| @floatFromInt(number),
                    else => std.math.nan(f64),
                };
            }
        }
        return std.math.nan(f64);
    }

    pub fn debugPrefabSourceCount(self: *const Runtime) i32 {
        return @intCast(self.project.prefabs.items.len);
    }

    pub fn debugPrefabSourceName(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or @as(usize, @intCast(index)) >= self.project.prefabs.items.len) return "";
        return self.project.prefabs.items[@intCast(index)].name;
    }

    pub fn debugPrefabSourceStatus(self: *const Runtime, name: []const u8) i32 {
        const source = self.project.findPrefabConst(name) orelse return -1;
        return switch (source.status) {
            .ok => 0,
            .missing => 1,
            .invalid => 2,
        };
    }

    pub fn debugPrefabSourceNodeCount(self: *const Runtime, name: []const u8) i32 {
        const source = self.project.findPrefabConst(name) orelse return -1;
        return @intCast(source.document.nodes.items.len);
    }

    pub fn debugPrefabSourceNodeName(self: *const Runtime, name: []const u8, index: i32) []const u8 {
        const source = self.project.findPrefabConst(name) orelse return "";
        if (index < 0 or @as(usize, @intCast(index)) >= source.document.nodes.items.len) return "";
        return source.document.nodes.items[@intCast(index)].name;
    }

    pub fn debugPrefabSourceNodeX(self: *const Runtime, name: []const u8, index: i32) f64 {
        const source = self.project.findPrefabConst(name) orelse return 0;
        if (index < 0 or @as(usize, @intCast(index)) >= source.document.nodes.items.len) return 0;
        return source.document.nodes.items[@intCast(index)].transform.position[0];
    }

    pub fn debugPrefabSourceNodeFieldNumber(self: *const Runtime, name: []const u8, index: i32, component_name: []const u8, field_name: []const u8) f64 {
        const source = self.project.findPrefabConst(name) orelse return std.math.nan(f64);
        if (index < 0 or @as(usize, @intCast(index)) >= source.document.nodes.items.len) return std.math.nan(f64);
        const node = source.document.nodes.items[@intCast(index)];
        for (node.components) |component| {
            if (!std.mem.eql(u8, component.name, component_name)) continue;
            for (component.fields) |field| {
                if (!std.mem.eql(u8, field.name, field_name)) continue;
                return switch (field.value) {
                    .f32 => |number| number,
                    .f64 => |number| number,
                    .i64 => |number| @floatFromInt(number),
                    .u64 => |number| @floatFromInt(number),
                    else => std.math.nan(f64),
                };
            }
        }
        return std.math.nan(f64);
    }

    pub fn debugNodePrefabAssetName(self: *const Runtime, index: i32) []const u8 {
        if (index < 0 or @as(usize, @intCast(index)) >= self.state.document.nodes.items.len) return "";
        return self.state.document.nodes.items[@intCast(index)].prefab_asset orelse "";
    }

    pub fn debugPrefabInstanceDataCount(self: *const Runtime) i32 {
        return @intCast(self.state.document.prefabs.instances.items.len);
    }

    pub fn debugPrefabSelected(self: *const Runtime) bool {
        return self.prefab_selection != null;
    }

    pub fn debugPrefabSelectedLocalIdHex(self: *Runtime) []const u8 {
        const selection = self.prefab_selection orelse return "";
        const hex = selection.local_id.toHex();
        @memcpy(self.debug_text_buffer[0..32], &hex);
        self.debug_text_buffer[32] = 0;
        return self.debug_text_buffer[0..32];
    }

    pub fn debugPrefabOverrideCountForNode(self: *Runtime, node_name: []const u8) i32 {
        var expanded = self.debugExpand() orelse return -1;
        defer expanded.deinit();
        for (self.state.document.nodes.items) |node| {
            if (!std.mem.eql(u8, node.name, node_name)) continue;
            if (node.kind != .prefab_instance) continue;
            const asset_name = node.prefab_asset orelse return -1;
            var arena = std.heap.ArenaAllocator.init(self.allocator);
            defer arena.deinit();
            const summaries = prefab_mod.collectOverrideSummaries(arena.allocator(), &self.state.document, self.project.prefabs.items, node.id, asset_name) catch return -1;
            return @intCast(summaries.len);
        }
        return -1;
    }

    pub fn debugPrefabSourceExistsOnDisk(self: *Runtime, name: []const u8) bool {
        const io = self.io orelse return false;
        const directory = self.project.project_dir orelse return false;
        const source = self.project.findPrefabConst(name) orelse return false;
        const full_path = std.fs.path.join(self.allocator, &.{ directory, source.path }) catch return false;
        defer self.allocator.free(full_path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, self.allocator, .limited(32 * 1024 * 1024)) catch return false;
        self.allocator.free(bytes);
        return true;
    }

    pub fn debugBehaviorSchemaIndex(self: *const Runtime, index: i32) i32 {
        if (index < 0 or index >= self.behavior_entries.items.len) return -1;
        return @intCast(component_schema.components.len + @as(usize, @intCast(index)));
    }
};

fn cbEditorEnterRoom(userdata: ?*anyopaque, room: []const u8, entry: []const u8) bool {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
    return self.enterRoomFromScript(room, entry);
}

fn cbEditorStorageWrite(userdata: ?*anyopaque, key: []const u8, data: []const u8) bool {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
    return self.storageWrite(key, data);
}

fn cbEditorStorageRead(userdata: ?*anyopaque, key: []const u8, out: []u8) i64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return -1));
    return self.storageRead(key, out);
}

fn cbEditorStorageClear(userdata: ?*anyopaque, key: []const u8) bool {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
    return self.storageClear(key);
}

fn cbEditorAudioPlay(userdata: ?*anyopaque, asset: []const u8, channel: []const u8, volume: f32, loop: bool, fade: f32) bool {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return false));
    return self.soundPlay(asset, channel, volume, loop, fade);
}

fn cbEditorAudioStop(userdata: ?*anyopaque, channel: []const u8, fade: f32) void {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
    _ = self.soundStop(channel, fade);
}

fn cbEditorAudioVolume(userdata: ?*anyopaque, channel: []const u8, volume: f32, fade: f32) void {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
    _ = self.soundVolume(channel, volume, fade);
}

test "editor runtime module compiles" {
    _ = Runtime;
    _ = math;
}
