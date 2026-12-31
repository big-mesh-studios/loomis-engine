//! Android NativeActivity host for the Loomis editor.
//!
//! The C glue in `android_main.c` owns the EGL/GLES3 context, copies the bundled editor
//! project out of the APK into app-private storage, and forwards lifecycle/input events here.
//! This module owns the shared editor runtime: project session, authored scene, preview/play
//! worlds, the real RHI viewport, and the shared ECS UI editor shell.

const std = @import("std");
const builtin = @import("builtin");
const loomis = @import("loomis");
const runtime_mod = @import("editor_runtime");
const gl_impl = @import("gl.zig");

comptime {
    _ = gl_impl;
}

const Allocator = std.mem.Allocator;

extern fn loomis_android_request_project_folder() void;
extern fn loomis_android_poll_project_folder(path: [*]u8, path_cap: usize, error_text: [*]u8, error_cap: usize) c_int;
extern fn loomis_android_ime_show() void;
extern fn loomis_android_ime_hide() void;
extern fn loomis_android_set_fullscreen_mode(fullscreen: c_int) void;
extern fn loomis_android_notify_project_file_written(relative_path: [*:0]const u8) void;

fn androidFullscreenHook(_: ?*anyopaque, fullscreen: bool) void {
    loomis_android_set_fullscreen_mode(@intFromBool(fullscreen));
}

fn androidProjectFileWritten(_: ?*anyopaque, relative_path: []const u8) void {
    var buffer: [1024]u8 = undefined;
    if (relative_path.len == 0 or relative_path.len >= buffer.len) return;
    @memcpy(buffer[0..relative_path.len], relative_path);
    buffer[relative_path.len] = 0;
    loomis_android_notify_project_file_written(@ptrCast(&buffer));
}

var runtime: runtime_mod.Runtime = undefined;
var initialized = false;
var soft_keyboard_active = false;
var last_text_input_show_request: u64 = 0;
var threaded_io: std.Io.Threaded = .init_single_threaded;

const OwnedScene = struct {
    path: []u8,
    bytes: []u8,
};
const OwnedScript = struct {
    name: []u8,
    path: []u8,
    source: []u8,
};
const OwnedTexture = struct {
    name: []u8,
    path: []u8,
    bytes: []u8,
};
const OwnedModel = struct {
    name: []u8,
    path: []u8,
    bytes: []u8,
};
const OwnedMesh = struct {
    name: []u8,
    path: []u8,
    bytes: []u8,
    scale: f32,
    fit: ?f32,
};
const OwnedTileAsset = struct {
    name: []u8,
    path: []u8,
    bytes: []u8,
};
const OwnedLevelAsset = struct {
    name: []u8,
    path: []u8,
    bytes: []u8,
};
const OwnedPrefabAsset = struct {
    name: []u8,
    path: []u8,
    bytes: []u8,
};
const OwnedDataFile = struct {
    kind: runtime_mod.DataFileKind,
    name: []u8,
    path: []u8,
    bytes: []u8,
};

var manifest_bytes: []u8 = &.{};
var scenes: std.ArrayList(OwnedScene) = .empty;
var scripts: std.ArrayList(OwnedScript) = .empty;
var textures: std.ArrayList(OwnedTexture) = .empty;
var models: std.ArrayList(OwnedModel) = .empty;
var meshes: std.ArrayList(OwnedMesh) = .empty;
var tile_assets: std.ArrayList(OwnedTileAsset) = .empty;
var level_assets: std.ArrayList(OwnedLevelAsset) = .empty;
var prefab_assets: std.ArrayList(OwnedPrefabAsset) = .empty;
var data_files: std.ArrayList(OwnedDataFile) = .empty;
var font_bytes: []u8 = &.{};

fn dupe(allocator: Allocator, bytes: []const u8) ![]u8 {
    return allocator.dupe(u8, bytes);
}

fn readFile(allocator: Allocator, io: std.Io, path: []const u8, max_bytes: usize) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_bytes));
}

fn clearLoadedProject(allocator: Allocator) void {
    if (manifest_bytes.len != 0) allocator.free(manifest_bytes);
    manifest_bytes = &.{};
    for (scenes.items) |entry| {
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    scenes.clearRetainingCapacity();
    for (scripts.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.source);
    }
    scripts.clearRetainingCapacity();
    for (textures.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    textures.clearRetainingCapacity();
    for (models.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    models.clearRetainingCapacity();
    for (meshes.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    meshes.clearRetainingCapacity();
    for (tile_assets.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    tile_assets.clearRetainingCapacity();
    for (level_assets.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    level_assets.clearRetainingCapacity();
    for (prefab_assets.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    prefab_assets.clearRetainingCapacity();
    for (data_files.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    data_files.clearRetainingCapacity();
    if (font_bytes.len != 0) allocator.free(font_bytes);
    font_bytes = &.{};
}

fn loadProject(allocator: Allocator, io: std.Io, project_dir: []const u8, font_path: []const u8) !void {
    clearLoadedProject(allocator);
    const manifest_path = try std.fs.path.join(allocator, &.{ project_dir, "loomis.project" });
    manifest_bytes = try readFile(allocator, io, manifest_path, 4 * 1024 * 1024);
    const project = try loomis.project.Project.parse(allocator, manifest_bytes);
    if (project.scenes.items.len == 0) return error.NoScenesInProject;

    for (project.scenes.items) |scene_path| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, scene_path });
        const bytes = try readFile(allocator, io, full_path, 32 * 1024 * 1024);
        try scenes.append(allocator, .{
            .path = try dupe(allocator, scene_path),
            .bytes = bytes,
        });
    }
    for (project.scripts.items) |script| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, script.path });
        const source = readFile(allocator, io, full_path, 4 * 1024 * 1024) catch try dupe(allocator, "");
        try scripts.append(allocator, .{
            .name = try dupe(allocator, script.name),
            .path = try dupe(allocator, script.path),
            .source = source,
        });
    }
    for (project.textures.items) |texture| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, texture.path });
        const bytes = readFile(allocator, io, full_path, 16 * 1024 * 1024) catch try dupe(allocator, "");
        try textures.append(allocator, .{
            .name = try dupe(allocator, texture.name),
            .path = try dupe(allocator, texture.path),
            .bytes = bytes,
        });
    }
    for (project.models.items) |model_file| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, model_file.path });
        const bytes = readFile(allocator, io, full_path, 4 * 1024 * 1024) catch try dupe(allocator, "");
        try models.append(allocator, .{
            .name = try dupe(allocator, model_file.name),
            .path = try dupe(allocator, model_file.path),
            .bytes = bytes,
        });
    }
    for (project.meshes.items) |mesh_file| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, mesh_file.path });
        const bytes = readFile(allocator, io, full_path, 32 * 1024 * 1024) catch try dupe(allocator, "");
        try meshes.append(allocator, .{
            .name = try dupe(allocator, mesh_file.name),
            .path = try dupe(allocator, mesh_file.path),
            .bytes = bytes,
            .scale = mesh_file.import.scale,
            .fit = mesh_file.import.fit,
        });
    }
    for (project.tilesets.items) |tile_file| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, tile_file.path });
        const bytes = readFile(allocator, io, full_path, 16 * 1024 * 1024) catch try dupe(allocator, "");
        try tile_assets.append(allocator, .{
            .name = try dupe(allocator, tile_file.name),
            .path = try dupe(allocator, tile_file.path),
            .bytes = bytes,
        });
    }
    for (project.tilemaps.items) |tile_file| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, tile_file.path });
        const bytes = readFile(allocator, io, full_path, 16 * 1024 * 1024) catch try dupe(allocator, "");
        try tile_assets.append(allocator, .{
            .name = try dupe(allocator, tile_file.name),
            .path = try dupe(allocator, tile_file.path),
            .bytes = bytes,
        });
    }
    for (project.levels.items) |level_file| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, level_file.path });
        const bytes = try readFile(allocator, io, full_path, 16 * 1024 * 1024);
        try level_assets.append(allocator, .{
            .name = try dupe(allocator, level_file.name),
            .path = try dupe(allocator, level_file.path),
            .bytes = bytes,
        });
    }
    for (project.prefabs.items) |prefab_file| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, prefab_file.path });
        const bytes = readFile(allocator, io, full_path, 32 * 1024 * 1024) catch try dupe(allocator, "");
        try prefab_assets.append(allocator, .{
            .name = try dupe(allocator, prefab_file.name),
            .path = try dupe(allocator, prefab_file.path),
            .bytes = bytes,
        });
    }
    for (project.data_schemas.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = readFile(allocator, io, full_path, 16 * 1024 * 1024) catch try dupe(allocator, "");
        try data_files.append(allocator, .{ .kind = .schema, .name = try dupe(allocator, asset.name), .path = try dupe(allocator, asset.path), .bytes = bytes });
    }
    for (project.data_tables.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = readFile(allocator, io, full_path, 16 * 1024 * 1024) catch try dupe(allocator, "");
        try data_files.append(allocator, .{ .kind = .table, .name = try dupe(allocator, asset.name), .path = try dupe(allocator, asset.path), .bytes = bytes });
    }
    for (project.scenarios.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = readFile(allocator, io, full_path, 16 * 1024 * 1024) catch try dupe(allocator, "");
        try data_files.append(allocator, .{ .kind = .scenario, .name = try dupe(allocator, asset.name), .path = try dupe(allocator, asset.path), .bytes = bytes });
    }
    for (project.animations.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = readFile(allocator, io, full_path, 16 * 1024 * 1024) catch try dupe(allocator, "");
        try data_files.append(allocator, .{ .kind = .animation, .name = try dupe(allocator, asset.name), .path = try dupe(allocator, asset.path), .bytes = bytes });
    }
    font_bytes = try readFile(allocator, io, font_path, 8 * 1024 * 1024);
}

fn sceneSlices(allocator: Allocator) ![]runtime_mod.SceneFile {
    const result = try allocator.alloc(runtime_mod.SceneFile, scenes.items.len);
    for (scenes.items, 0..) |entry, index| result[index] = .{ .path = entry.path, .bytes = entry.bytes };
    return result;
}

fn scriptSlices(allocator: Allocator) ![]runtime_mod.ScriptFile {
    const result = try allocator.alloc(runtime_mod.ScriptFile, scripts.items.len);
    for (scripts.items, 0..) |entry, index| result[index] = .{ .name = entry.name, .path = entry.path, .source = entry.source };
    return result;
}

fn textureSlices(allocator: Allocator) ![]runtime_mod.TextureFile {
    const result = try allocator.alloc(runtime_mod.TextureFile, textures.items.len);
    for (textures.items, 0..) |entry, index| result[index] = .{ .name = entry.name, .path = entry.path, .bytes = entry.bytes };
    return result;
}

fn modelSlices(allocator: Allocator) ![]runtime_mod.ModelFile {
    const result = try allocator.alloc(runtime_mod.ModelFile, models.items.len);
    for (models.items, 0..) |entry, index| result[index] = .{ .name = entry.name, .path = entry.path, .bytes = entry.bytes };
    return result;
}

fn meshSlices(allocator: Allocator) ![]runtime_mod.MeshFile {
    const result = try allocator.alloc(runtime_mod.MeshFile, meshes.items.len);
    for (meshes.items, 0..) |entry, index| result[index] = .{
        .name = entry.name,
        .path = entry.path,
        .bytes = entry.bytes,
        .scale = entry.scale,
        .fit = entry.fit,
    };
    return result;
}

fn tileSlices(allocator: Allocator) ![]runtime_mod.TileFile {
    const result = try allocator.alloc(runtime_mod.TileFile, tile_assets.items.len);
    for (tile_assets.items, 0..) |entry, index| result[index] = .{
        .name = entry.name,
        .path = entry.path,
        .bytes = entry.bytes,
    };
    return result;
}

fn levelSlices(allocator: Allocator) ![]runtime_mod.LevelFile {
    const result = try allocator.alloc(runtime_mod.LevelFile, level_assets.items.len);
    for (level_assets.items, 0..) |entry, index| result[index] = .{
        .name = entry.name,
        .path = entry.path,
        .bytes = entry.bytes,
    };
    return result;
}

fn prefabSlices(allocator: Allocator) ![]runtime_mod.PrefabFile {
    const result = try allocator.alloc(runtime_mod.PrefabFile, prefab_assets.items.len);
    for (prefab_assets.items, 0..) |entry, index| result[index] = .{
        .name = entry.name,
        .path = entry.path,
        .bytes = entry.bytes,
    };
    return result;
}

fn dataFileSlices(allocator: Allocator) ![]runtime_mod.DataFile {
    const result = try allocator.alloc(runtime_mod.DataFile, data_files.items.len);
    for (data_files.items, 0..) |entry, index| result[index] = .{
        .kind = entry.kind,
        .name = entry.name,
        .path = entry.path,
        .bytes = entry.bytes,
    };
    return result;
}

fn syncSoftKeyboard() void {
    if (!initialized) return;
    const active = runtime.debugTextInputActive();
    const show_request = runtime.debugTextInputShowRequest();
    if (!active) {
        last_text_input_show_request = show_request;
        if (soft_keyboard_active) {
            soft_keyboard_active = false;
            loomis_android_ime_hide();
        }
        return;
    }
    if (!soft_keyboard_active or show_request != last_text_input_show_request) {
        soft_keyboard_active = true;
        last_text_input_show_request = show_request;
        loomis_android_ime_show();
    }
}

fn initAndroidHost(
    project_dir_ptr: [*:0]const u8,
    font_path_ptr: [*:0]const u8,
    width: i32,
    height: i32,
    dp_ratio: f32,
    player_mode: bool,
) i32 {
    if (initialized) return 1;
    const allocator = std.heap.page_allocator;
    const io = threaded_io.io();
    const project_dir = std.mem.span(project_dir_ptr);
    const font_path = std.mem.span(font_path_ptr);
    loadProject(allocator, io, project_dir, font_path) catch |err| {
        std.debug.print("loomis-android: project load failed: {s}\n", .{@errorName(err)});
        return 0;
    };
    const scene_files = sceneSlices(allocator) catch return 0;
    const script_files = scriptSlices(allocator) catch return 0;
    const texture_files = textureSlices(allocator) catch return 0;
    const model_files = modelSlices(allocator) catch return 0;
    const mesh_files = meshSlices(allocator) catch return 0;
    const tile_files = tileSlices(allocator) catch return 0;
    const level_files = levelSlices(allocator) catch return 0;
    const prefab_files = prefabSlices(allocator) catch return 0;
    const data_file_slices = dataFileSlices(allocator) catch return 0;
    runtime.init(
        @max(width, 1),
        @max(height, 1),
        dp_ratio,
        io,
        project_dir,
        manifest_bytes,
        scene_files,
        script_files,
        texture_files,
        model_files,
        mesh_files,
        tile_files,
        level_files,
        prefab_files,
        data_file_slices,
        &.{},
        font_bytes,
    ) catch |err| {
        std.debug.print("loomis-android: runtime init failed: {s}\n", .{@errorName(err)});
        return 0;
    };
    runtime.setProcessIo(io);
    runtime.setCoarsePointer(true);
    runtime.setFullscreenHook(null, androidFullscreenHook);
    runtime.setFileWriteHook(null, androidProjectFileWritten);
    if (player_mode and !runtime.startPlayerMode()) {
        std.debug.print("loomis-android: player start failed: {s}\n", .{runtime.debugStatus()});
        runtime.deinit();
        clearLoadedProject(allocator);
        return 0;
    }
    initialized = true;
    return 1;
}

export fn loomis_android_editor_init(
    project_dir_ptr: [*:0]const u8,
    font_path_ptr: [*:0]const u8,
    width: i32,
    height: i32,
    dp_ratio: f32,
) callconv(.c) i32 {
    return initAndroidHost(project_dir_ptr, font_path_ptr, width, height, dp_ratio, false);
}

/// Standalone player entry for the Wickhaven Android host: load the bundled project and
/// start its root scene directly in player mode (no editor chrome or folder picker).
export fn loomis_android_player_init(
    project_dir_ptr: [*:0]const u8,
    font_path_ptr: [*:0]const u8,
    width: i32,
    height: i32,
    dp_ratio: f32,
) callconv(.c) i32 {
    return initAndroidHost(project_dir_ptr, font_path_ptr, width, height, dp_ratio, true);
}

export fn loomis_android_editor_shutdown() callconv(.c) void {
    if (!initialized) return;
    last_text_input_show_request = 0;
    if (soft_keyboard_active) {
        soft_keyboard_active = false;
        loomis_android_ime_hide();
    }
    runtime.deinit();
    clearLoadedProject(std.heap.page_allocator);
    initialized = false;
}

export fn loomis_android_editor_clear_input() callconv(.c) void {
    if (!initialized) return;
    runtime.clearPlayInput();
}

export fn loomis_android_editor_resize(width: i32, height: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.resize(width, height);
}

export fn loomis_android_editor_set_dp_ratio(ratio: f32) callconv(.c) void {
    if (!initialized) return;
    runtime.setDpRatio(ratio);
}

export fn loomis_android_editor_set_safe_area(left: i32, top: i32, right: i32, bottom: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.setSafeAreaInsets(left, top, right, bottom);
}

/// Poll host folder-picker requests and results. Called by the NativeActivity loop even while
/// the window is not actively rendering (for example while the Storage Access Framework picker
/// owns the foreground).
export fn loomis_android_editor_poll() callconv(.c) void {
    if (!initialized) return;
    if (runtime.takeFolderPickRequest()) {
        runtime.setHostStatus("Choose a project folder...");
        loomis_android_request_project_folder();
    }
    var path: [1024]u8 = @splat(0);
    var error_text: [256]u8 = @splat(0);
    const result = loomis_android_poll_project_folder(&path, path.len, &error_text, error_text.len);
    switch (result) {
        1 => {
            const selected = std.mem.sliceTo(path[0..], 0);
            _ = runtime.openProjectDirectory(selected);
        },
        2 => runtime.setHostStatus("Folder selection canceled"),
        3 => {
            var message: [320]u8 = undefined;
            const text = std.fmt.bufPrint(&message, "Folder picker failed: {s}", .{std.mem.sliceTo(error_text[0..], 0)}) catch "Folder picker failed";
            runtime.setHostStatus(text);
        },
        else => {},
    }
    syncSoftKeyboard();
}

export fn loomis_android_editor_render(dt: f32) callconv(.c) void {
    if (!initialized) return;
    _ = runtime.frame(dt);
    syncSoftKeyboard();
}

export fn loomis_android_editor_needs_redraw() callconv(.c) i32 {
    if (!initialized) return 0;
    return if (runtime.needsRedraw()) 1 else 0;
}

export fn loomis_android_editor_pointer_event_time(seconds: f64) callconv(.c) void {
    if (!initialized) return;
    runtime.setPointerEventTime(seconds);
}

export fn loomis_android_editor_pointer_move_id(x: f32, y: f32, id: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.pointerMoveId(x, y, id);
}

export fn loomis_android_editor_pointer_down_id(x: f32, y: f32, button: i32, id: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.pointerDownWithModifiersId(x, y, button, 0, id);
}

export fn loomis_android_editor_pointer_down_touch_id(x: f32, y: f32, button: i32, id: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.pointerDownWithModifiersTouchId(x, y, button, 0, id);
}

export fn loomis_android_editor_pointer_up_id(x: f32, y: f32, button: i32, id: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.pointerUpId(x, y, button, id);
}

export fn loomis_android_editor_pointer_cancel_id(id: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.cancelPointerId(id);
}

export fn loomis_android_editor_pointer_look(dx: f32, dy: f32) callconv(.c) void {
    if (!initialized) return;
    runtime.pointerLook(dx, dy);
}

export fn loomis_android_editor_pointer_lock_active() callconv(.c) i32 {
    if (!initialized) return 0;
    return if (runtime.pointerLockActive()) 1 else 0;
}

export fn loomis_android_editor_pointer_lock_allowed(x: f32, y: f32) callconv(.c) i32 {
    if (!initialized) return 0;
    return if (runtime.pointerLockAllowed(x, y)) 1 else 0;
}

export fn loomis_android_editor_ui_capture_active() callconv(.c) i32 {
    if (!initialized) return 0;
    return if (runtime.uiInputCaptured()) 1 else 0;
}

export fn loomis_android_editor_ui_capture_active_id(pointer_id: i32) callconv(.c) i32 {
    if (!initialized) return 0;
    return if (runtime.uiInputCapturedByPointer(pointer_id)) 1 else 0;
}

export fn loomis_android_editor_ui_widget_at(x: f32, y: f32) callconv(.c) i32 {
    if (!initialized) return 0;
    return if (runtime.uiWidgetHit(x, y)) 1 else 0;
}

export fn loomis_android_editor_touch_orbit_begin(x: f32, y: f32) callconv(.c) i32 {
    return if (initialized and runtime.beginTouchOrbit(x, y)) 1 else 0;
}

export fn loomis_android_editor_touch_orbit(x: f32, y: f32) callconv(.c) void {
    if (initialized) runtime.updateTouchOrbit(x, y);
}

export fn loomis_android_editor_touch_orbit_end() callconv(.c) void {
    if (initialized) runtime.endTouchOrbit();
}

export fn loomis_android_editor_touch_begin(x: f32, y: f32) callconv(.c) i32 {
    return if (initialized and runtime.canStartTouchGesture(x, y)) 1 else 0;
}

export fn loomis_android_editor_touch_pinch(prev_mid_x: f32, prev_mid_y: f32, next_mid_x: f32, next_mid_y: f32, prev_distance: f32, next_distance: f32) callconv(.c) void {
    if (initialized) runtime.touchPinch(prev_mid_x, prev_mid_y, next_mid_x, next_mid_y, prev_distance, next_distance);
}

export fn loomis_android_editor_touch_scroll_begin(x: f32, y: f32) callconv(.c) i32 {
    return if (initialized and runtime.beginUiTouchScroll(x, y)) 1 else 0;
}

export fn loomis_android_editor_touch_scroll_by(delta_y: f32) callconv(.c) void {
    if (initialized) runtime.updateUiTouchScroll(delta_y);
}

export fn loomis_android_editor_touch_scroll_end() callconv(.c) void {
    if (initialized) runtime.endUiTouchScroll();
}

export fn loomis_android_editor_wheel(dx: f32, dy: f32) callconv(.c) void {
    if (!initialized) return;
    runtime.wheel(dx, dy);
}

export fn loomis_android_editor_key_down(key: i32, modifiers: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.keyDown(key, modifiers);
}

export fn loomis_android_editor_key_up(key: i32, modifiers: i32) callconv(.c) void {
    if (!initialized) return;
    runtime.keyUp(key, modifiers);
}

export fn loomis_android_editor_text_utf8(data: [*]const u8, length: usize) callconv(.c) void {
    if (!initialized or length == 0) return;
    if (length == 1 and data[0] == '\n') {
        runtime.keyDown(3, 0);
        runtime.keyUp(3, 0);
        return;
    }
    runtime.textInputUtf8(data[0..length]);
}
