//! Browser entry points for the Loomis editor.
//!
//! The freestanding Zig module owns the project/editor state, preview/play worlds, script
//! runtime, the Loomis RHI viewport, and the shared ECS UI editor shell. The minimal JS host
//! supplies WebGL2 through `loomis_gl_*`, bridges hidden-input/IME/clipboard host hooks, and
//! bridges the Luau module's direct typed callbacks.

const std = @import("std");
const loomis = @import("loomis");
const runtime_mod = @import("runtime.zig");

const allocator = std.heap.page_allocator;

var runtime: runtime_mod.Runtime = undefined;
var initialized = false;
var initializing = false;
var pending_dp_ratio: f32 = 1.0;
var error_buffer: [128]u8 = @splat(0);
var error_length: usize = 0;
var agent_response: []u8 = &.{};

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
    fit: f32,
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
const OwnedPrefab = struct {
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

const OwnedRecovery = struct {
    scene_path: []u8,
    bytes: []u8,
};

var preload_manifest: []u8 = &.{};
var preload_scenes: std.ArrayList(OwnedScene) = .empty;
var preload_scripts: std.ArrayList(OwnedScript) = .empty;
var preload_textures: std.ArrayList(OwnedTexture) = .empty;
var preload_models: std.ArrayList(OwnedModel) = .empty;
var preload_meshes: std.ArrayList(OwnedMesh) = .empty;
var preload_tile_assets: std.ArrayList(OwnedTileAsset) = .empty;
var preload_level_assets: std.ArrayList(OwnedLevelAsset) = .empty;
var preload_prefabs: std.ArrayList(OwnedPrefab) = .empty;
var preload_data_files: std.ArrayList(OwnedDataFile) = .empty;
var preload_pack: []u8 = &.{};
var preload_recoveries: std.ArrayList(OwnedRecovery) = .empty;

fn setError(err: anyerror) void {
    const name = @errorName(err);
    const length = @min(name.len, error_buffer.len);
    @memcpy(error_buffer[0..length], name[0..length]);
    error_length = length;
}

fn dupeBytes(pointer: [*]const u8, length: usize) ?[]u8 {
    const bytes = allocator.alloc(u8, length) catch return null;
    if (length > 0) @memcpy(bytes, pointer[0..length]);
    return bytes;
}

fn freePreload() void {
    if (preload_manifest.len != 0) allocator.free(preload_manifest);
    preload_manifest = &.{};
    for (preload_scenes.items) |entry| {
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    preload_scenes.clearRetainingCapacity();
    for (preload_scripts.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.source);
    }
    preload_scripts.clearRetainingCapacity();
    for (preload_textures.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    preload_textures.clearRetainingCapacity();
    for (preload_models.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    preload_models.clearRetainingCapacity();
    for (preload_meshes.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    preload_meshes.clearRetainingCapacity();
    for (preload_tile_assets.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    preload_tile_assets.clearRetainingCapacity();
    for (preload_level_assets.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    preload_level_assets.clearRetainingCapacity();
    for (preload_prefabs.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    preload_prefabs.clearRetainingCapacity();
    for (preload_data_files.items) |entry| {
        allocator.free(entry.name);
        allocator.free(entry.path);
        allocator.free(entry.bytes);
    }
    preload_data_files.clearRetainingCapacity();
    if (preload_pack.len != 0) allocator.free(preload_pack);
    preload_pack = &.{};
    for (preload_recoveries.items) |entry| {
        allocator.free(entry.scene_path);
        allocator.free(entry.bytes);
    }
    preload_recoveries.clearRetainingCapacity();
}

export fn loomis_alloc(size: u32) u32 {
    const memory = allocator.alloc(u8, size) catch return 0;
    return @intCast(@intFromPtr(memory.ptr));
}

export fn loomis_free(pointer: u32, size: u32) void {
    const memory: [*]u8 = @ptrFromInt(pointer);
    allocator.free(memory[0..size]);
}

export fn loomis_editor_preload_reset() void {
    freePreload();
}

export fn loomis_editor_preload_manifest(pointer: [*]const u8, length: usize) u32 {
    if (preload_manifest.len != 0) allocator.free(preload_manifest);
    preload_manifest = dupeBytes(pointer, length) orelse return 0;
    return 1;
}

export fn loomis_editor_preload_scene(path_pointer: [*]const u8, path_length: usize, bytes_pointer: [*]const u8, bytes_length: usize) u32 {
    if (path_length == 0) return 0;
    const path = dupeBytes(path_pointer, path_length) orelse return 0;
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(path);
        return 0;
    };
    preload_scenes.append(allocator, .{ .path = path, .bytes = bytes }) catch {
        allocator.free(path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_script(
    name_pointer: [*]const u8,
    name_length: usize,
    path_pointer: [*]const u8,
    path_length: usize,
    source_pointer: [*]const u8,
    source_length: usize,
) u32 {
    if (name_length == 0) return 0;
    const name = dupeBytes(name_pointer, name_length) orelse return 0;
    const path = dupeBytes(path_pointer, path_length) orelse {
        allocator.free(name);
        return 0;
    };
    const source = dupeBytes(source_pointer, source_length) orelse {
        allocator.free(name);
        allocator.free(path);
        return 0;
    };
    preload_scripts.append(allocator, .{ .name = name, .path = path, .source = source }) catch {
        allocator.free(name);
        allocator.free(path);
        allocator.free(source);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_texture(
    name_pointer: [*]const u8,
    name_length: usize,
    path_pointer: [*]const u8,
    path_length: usize,
    bytes_pointer: [*]const u8,
    bytes_length: usize,
) u32 {
    if (name_length == 0 or path_length == 0) return 0;
    const name = dupeBytes(name_pointer, name_length) orelse return 0;
    const path = dupeBytes(path_pointer, path_length) orelse {
        allocator.free(name);
        return 0;
    };
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(name);
        allocator.free(path);
        return 0;
    };
    preload_textures.append(allocator, .{ .name = name, .path = path, .bytes = bytes }) catch {
        allocator.free(name);
        allocator.free(path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_model(name_pointer: [*]const u8, name_length: usize, path_pointer: [*]const u8, path_length: usize, bytes_pointer: [*]const u8, bytes_length: usize) u32 {
    if (name_length == 0 or path_length == 0) return 0;
    const name = dupeBytes(name_pointer, name_length) orelse return 0;
    const path = dupeBytes(path_pointer, path_length) orelse {
        allocator.free(name);
        return 0;
    };
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(name);
        allocator.free(path);
        return 0;
    };
    preload_models.append(allocator, .{ .name = name, .path = path, .bytes = bytes }) catch {
        allocator.free(name);
        allocator.free(path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_mesh(
    name_pointer: [*]const u8,
    name_length: usize,
    path_pointer: [*]const u8,
    path_length: usize,
    bytes_pointer: [*]const u8,
    bytes_length: usize,
    scale: f32,
    fit: f32,
) u32 {
    if (name_length == 0 or path_length == 0) return 0;
    const name = dupeBytes(name_pointer, name_length) orelse return 0;
    const path = dupeBytes(path_pointer, path_length) orelse {
        allocator.free(name);
        return 0;
    };
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(name);
        allocator.free(path);
        return 0;
    };
    preload_meshes.append(allocator, .{ .name = name, .path = path, .bytes = bytes, .scale = scale, .fit = fit }) catch {
        allocator.free(name);
        allocator.free(path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_tile(
    name_pointer: [*]const u8,
    name_length: usize,
    path_pointer: [*]const u8,
    path_length: usize,
    bytes_pointer: [*]const u8,
    bytes_length: usize,
) u32 {
    if (name_length == 0 or path_length == 0) return 0;
    const name = dupeBytes(name_pointer, name_length) orelse return 0;
    const path = dupeBytes(path_pointer, path_length) orelse {
        allocator.free(name);
        return 0;
    };
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(name);
        allocator.free(path);
        return 0;
    };
    preload_tile_assets.append(allocator, .{ .name = name, .path = path, .bytes = bytes }) catch {
        allocator.free(name);
        allocator.free(path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_level(
    name_pointer: [*]const u8,
    name_length: usize,
    path_pointer: [*]const u8,
    path_length: usize,
    bytes_pointer: [*]const u8,
    bytes_length: usize,
) u32 {
    if (name_length == 0 or path_length == 0) return 0;
    const name = dupeBytes(name_pointer, name_length) orelse return 0;
    const path = dupeBytes(path_pointer, path_length) orelse {
        allocator.free(name);
        return 0;
    };
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(name);
        allocator.free(path);
        return 0;
    };
    preload_level_assets.append(allocator, .{ .name = name, .path = path, .bytes = bytes }) catch {
        allocator.free(name);
        allocator.free(path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_prefab(name_pointer: [*]const u8, name_length: usize, path_pointer: [*]const u8, path_length: usize, bytes_pointer: [*]const u8, bytes_length: usize) u32 {
    if (name_length == 0 or path_length == 0) return 0;
    const name = dupeBytes(name_pointer, name_length) orelse return 0;
    const path = dupeBytes(path_pointer, path_length) orelse {
        allocator.free(name);
        return 0;
    };
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(name);
        allocator.free(path);
        return 0;
    };
    preload_prefabs.append(allocator, .{ .name = name, .path = path, .bytes = bytes }) catch {
        allocator.free(name);
        allocator.free(path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_data(
    kind_value: u32,
    name_pointer: [*]const u8,
    name_length: usize,
    path_pointer: [*]const u8,
    path_length: usize,
    bytes_pointer: [*]const u8,
    bytes_length: usize,
) u32 {
    if (name_length == 0 or path_length == 0) return 0;
    const kind: runtime_mod.DataFileKind = switch (kind_value) {
        0 => .schema,
        1 => .table,
        2 => .scenario,
        3 => .animation,
        else => return 0,
    };
    const name = dupeBytes(name_pointer, name_length) orelse return 0;
    const path = dupeBytes(path_pointer, path_length) orelse {
        allocator.free(name);
        return 0;
    };
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(name);
        allocator.free(path);
        return 0;
    };
    preload_data_files.append(allocator, .{ .kind = kind, .name = name, .path = path, .bytes = bytes }) catch {
        allocator.free(name);
        allocator.free(path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_preload_pack(pointer: [*]const u8, length: usize) u32 {
    if (preload_pack.len != 0) allocator.free(preload_pack);
    preload_pack = &.{};
    if (length == 0) return 1;
    preload_pack = dupeBytes(pointer, length) orelse return 0;
    return 1;
}

export fn loomis_editor_preload_recovery(scene_path_pointer: [*]const u8, scene_path_length: usize, bytes_pointer: [*]const u8, bytes_length: usize) u32 {
    if (scene_path_length == 0 or bytes_length == 0) return 0;
    const scene_path = dupeBytes(scene_path_pointer, scene_path_length) orelse return 0;
    const bytes = dupeBytes(bytes_pointer, bytes_length) orelse {
        allocator.free(scene_path);
        return 0;
    };
    preload_recoveries.append(allocator, .{ .scene_path = scene_path, .bytes = bytes }) catch {
        allocator.free(scene_path);
        allocator.free(bytes);
        return 0;
    };
    return 1;
}

export fn loomis_editor_init(width: i32, height: i32, font_pointer: [*]const u8, font_length: usize) i32 {
    if (initialized) return 1;
    if (preload_manifest.len == 0 or preload_scenes.items.len == 0) {
        const message = "missing project preload";
        @memcpy(error_buffer[0..message.len], message);
        error_length = message.len;
        return 0;
    }
    const scene_files = allocator.alloc(runtime_mod.SceneFile, preload_scenes.items.len) catch return 0;
    defer allocator.free(scene_files);
    for (preload_scenes.items, 0..) |scene, index| {
        scene_files[index] = .{ .path = scene.path, .bytes = scene.bytes };
    }
    const script_files = allocator.alloc(runtime_mod.ScriptFile, preload_scripts.items.len) catch return 0;
    defer allocator.free(script_files);
    for (preload_scripts.items, 0..) |script, index| {
        script_files[index] = .{ .name = script.name, .path = script.path, .source = script.source };
    }
    const texture_files = allocator.alloc(runtime_mod.TextureFile, preload_textures.items.len) catch return 0;
    defer allocator.free(texture_files);
    for (preload_textures.items, 0..) |texture, index| {
        texture_files[index] = .{ .name = texture.name, .path = texture.path, .bytes = texture.bytes };
    }
    const model_files = allocator.alloc(runtime_mod.ModelFile, preload_models.items.len) catch return 0;
    defer allocator.free(model_files);
    for (preload_models.items, 0..) |model_file, index| {
        model_files[index] = .{ .name = model_file.name, .path = model_file.path, .bytes = model_file.bytes };
    }
    const mesh_files = allocator.alloc(runtime_mod.MeshFile, preload_meshes.items.len) catch return 0;
    defer allocator.free(mesh_files);
    for (preload_meshes.items, 0..) |mesh_file, index| {
        mesh_files[index] = .{
            .name = mesh_file.name,
            .path = mesh_file.path,
            .bytes = mesh_file.bytes,
            .scale = mesh_file.scale,
            .fit = if (mesh_file.fit > 0) mesh_file.fit else null,
        };
    }
    const tile_files = allocator.alloc(runtime_mod.TileFile, preload_tile_assets.items.len) catch return 0;
    defer allocator.free(tile_files);
    for (preload_tile_assets.items, 0..) |tile_asset, index| {
        tile_files[index] = .{
            .name = tile_asset.name,
            .path = tile_asset.path,
            .bytes = tile_asset.bytes,
        };
    }
    const level_files = allocator.alloc(runtime_mod.LevelFile, preload_level_assets.items.len) catch return 0;
    defer allocator.free(level_files);
    for (preload_level_assets.items, 0..) |level_asset, index| {
        level_files[index] = .{
            .name = level_asset.name,
            .path = level_asset.path,
            .bytes = level_asset.bytes,
        };
    }
    const prefab_files = allocator.alloc(runtime_mod.PrefabFile, preload_prefabs.items.len) catch return 0;
    defer allocator.free(prefab_files);
    for (preload_prefabs.items, 0..) |prefab_file, index| {
        prefab_files[index] = .{ .name = prefab_file.name, .path = prefab_file.path, .bytes = prefab_file.bytes };
    }
    const data_files = allocator.alloc(runtime_mod.DataFile, preload_data_files.items.len) catch return 0;
    defer allocator.free(data_files);
    for (preload_data_files.items, 0..) |data_file, index| {
        data_files[index] = .{ .kind = data_file.kind, .name = data_file.name, .path = data_file.path, .bytes = data_file.bytes };
    }
    initializing = true;
    defer initializing = false;
    runtime.init(
        width,
        height,
        pending_dp_ratio,
        null,
        null,
        preload_manifest,
        scene_files,
        script_files,
        texture_files,
        model_files,
        mesh_files,
        tile_files,
        level_files,
        prefab_files,
        data_files,
        preload_pack,
        font_pointer[0..font_length],
    ) catch |err| {
        setError(err);
        freePreload();
        return 0;
    };
    for (preload_recoveries.items) |entry| {
        runtime.addRecoveryPreload(entry.scene_path, entry.bytes);
    }
    freePreload();
    initialized = true;
    return 1;
}

/// Standalone player entry: run the manifest's first scene as the game root in player
/// mode (no editor chrome or editor input shortcuts). Used by browser standalone hosts.
export fn loomis_editor_start_player() i32 {
    if (!initialized) return 0;
    if (!runtime.startPlayerMode()) {
        const message = runtime.debugStatus();
        const length = @min(message.len, error_buffer.len);
        if (length > 0) @memcpy(error_buffer[0..length], message[0..length]);
        error_length = length;
        return 0;
    }
    return 1;
}

export fn loomis_editor_clear_input() void {
    if (initialized) runtime.clearPlayInput();
}

export fn loomis_editor_reopen_project() i32 {
    if (!initialized) return 0;
    if (preload_manifest.len == 0 or preload_scenes.items.len == 0) {
        const message = "missing project preload";
        @memcpy(error_buffer[0..message.len], message);
        error_length = message.len;
        return 0;
    }
    const scene_files = allocator.alloc(runtime_mod.SceneFile, preload_scenes.items.len) catch return 0;
    defer allocator.free(scene_files);
    for (preload_scenes.items, 0..) |scene, index| {
        scene_files[index] = .{ .path = scene.path, .bytes = scene.bytes };
    }
    const script_files = allocator.alloc(runtime_mod.ScriptFile, preload_scripts.items.len) catch return 0;
    defer allocator.free(script_files);
    for (preload_scripts.items, 0..) |script, index| {
        script_files[index] = .{ .name = script.name, .path = script.path, .source = script.source };
    }
    const texture_files = allocator.alloc(runtime_mod.TextureFile, preload_textures.items.len) catch return 0;
    defer allocator.free(texture_files);
    for (preload_textures.items, 0..) |texture, index| {
        texture_files[index] = .{ .name = texture.name, .path = texture.path, .bytes = texture.bytes };
    }
    const model_files = allocator.alloc(runtime_mod.ModelFile, preload_models.items.len) catch return 0;
    defer allocator.free(model_files);
    for (preload_models.items, 0..) |model_file, index| {
        model_files[index] = .{ .name = model_file.name, .path = model_file.path, .bytes = model_file.bytes };
    }
    const mesh_files = allocator.alloc(runtime_mod.MeshFile, preload_meshes.items.len) catch return 0;
    defer allocator.free(mesh_files);
    for (preload_meshes.items, 0..) |mesh_file, index| {
        mesh_files[index] = .{
            .name = mesh_file.name,
            .path = mesh_file.path,
            .bytes = mesh_file.bytes,
            .scale = mesh_file.scale,
            .fit = if (mesh_file.fit > 0) mesh_file.fit else null,
        };
    }
    const tile_files = allocator.alloc(runtime_mod.TileFile, preload_tile_assets.items.len) catch return 0;
    defer allocator.free(tile_files);
    for (preload_tile_assets.items, 0..) |tile_asset, index| {
        tile_files[index] = .{
            .name = tile_asset.name,
            .path = tile_asset.path,
            .bytes = tile_asset.bytes,
        };
    }
    const level_files = allocator.alloc(runtime_mod.LevelFile, preload_level_assets.items.len) catch return 0;
    defer allocator.free(level_files);
    for (preload_level_assets.items, 0..) |level_asset, index| {
        level_files[index] = .{
            .name = level_asset.name,
            .path = level_asset.path,
            .bytes = level_asset.bytes,
        };
    }
    const prefab_files = allocator.alloc(runtime_mod.PrefabFile, preload_prefabs.items.len) catch return 0;
    defer allocator.free(prefab_files);
    for (preload_prefabs.items, 0..) |prefab_file, index| {
        prefab_files[index] = .{ .name = prefab_file.name, .path = prefab_file.path, .bytes = prefab_file.bytes };
    }
    const data_files = allocator.alloc(runtime_mod.DataFile, preload_data_files.items.len) catch return 0;
    defer allocator.free(data_files);
    for (preload_data_files.items, 0..) |data_file, index| {
        data_files[index] = .{ .kind = data_file.kind, .name = data_file.name, .path = data_file.path, .bytes = data_file.bytes };
    }
    runtime.openProject(null, preload_manifest, scene_files, script_files, texture_files, model_files, mesh_files, tile_files, level_files, prefab_files, data_files, preload_pack) catch |err| {
        setError(err);
        freePreload();
        return 0;
    };
    for (preload_recoveries.items) |entry| {
        runtime.addRecoveryPreload(entry.scene_path, entry.bytes);
    }
    freePreload();
    return 1;
}

export fn loomis_editor_pointer_look(dx: f32, dy: f32) void {
    if (!initialized) return;
    runtime.pointerLook(dx, dy);
}

export fn loomis_editor_pointer_lock_active() u32 {
    if (!initialized) return 0;
    return if (runtime.pointerLockActive()) 1 else 0;
}

export fn loomis_editor_pointer_lock_allowed(x: f32, y: f32) u32 {
    if (!initialized) return 0;
    return if (runtime.pointerLockAllowed(x, y)) 1 else 0;
}

export fn loomis_editor_ui_capture_active() u32 {
    if (!initialized) return 0;
    return if (runtime.uiInputCaptured()) 1 else 0;
}

export fn loomis_editor_ui_capture_active_id(pointer_id: i32) u32 {
    if (!initialized) return 0;
    return if (runtime.uiInputCapturedByPointer(pointer_id)) 1 else 0;
}

export fn loomis_editor_ui_widget_at(x: f32, y: f32) u32 {
    if (!initialized) return 0;
    return if (runtime.uiWidgetHit(x, y)) 1 else 0;
}

export fn loomis_editor_host_status(text_pointer: [*]const u8, text_length: usize) void {
    if (!initialized) return;
    runtime.setHostStatus(text_pointer[0..text_length]);
}

export fn loomis_editor_write_result(path_pointer: [*]const u8, path_length: usize, ok: u32) void {
    if (!initialized) return;
    runtime.notifyWriteResult(path_pointer[0..path_length], ok != 0);
}

export fn loomis_editor_show_project_menu() void {
    if (!initialized) return;
    runtime.showProjectMenu();
}

export fn loomis_editor_hide_project_menu() void {
    if (!initialized) return;
    runtime.hideProjectMenu();
}

export fn loomis_editor_set_project_menu_continue(available: u32, name_pointer: [*]const u8, name_length: usize) void {
    if (!initialized) return;
    runtime.setProjectMenuContinue(available != 0, name_pointer[0..name_length]);
}

export fn loomis_editor_set_project_menu_status(pointer: [*]const u8, length: usize) void {
    if (!initialized) return;
    runtime.setProjectMenuStatus(pointer[0..length]);
}

export fn loomis_editor_set_project_menu_busy(busy: u32) void {
    if (!initialized) return;
    runtime.setProjectMenuBusy(busy != 0);
}

export fn loomis_editor_debug_project_menu_open() i32 {
    if (!initialized) return 0;
    return if (runtime.debugProjectMenuOpen()) 1 else 0;
}

export fn loomis_editor_debug_project_menu_busy() i32 {
    if (!initialized) return 0;
    return if (runtime.debugProjectMenuBusy()) 1 else 0;
}

export fn loomis_editor_debug_project_menu_continue() i32 {
    if (!initialized) return 0;
    return if (runtime.debugProjectMenuContinueAvailable()) 1 else 0;
}

export fn loomis_editor_error_pointer() u32 {
    return @intCast(@intFromPtr(&error_buffer));
}

export fn loomis_editor_error_length() u32 {
    return @intCast(error_length);
}

export fn loomis_editor_resize(width: i32, height: i32) void {
    if (initialized) runtime.resize(width, height);
}

export fn loomis_editor_set_dp_ratio(ratio: f32) void {
    if (initialized) {
        runtime.setDpRatio(ratio);
    } else {
        pending_dp_ratio = ratio;
    }
}

export fn loomis_editor_set_coarse_pointer(coarse: i32) void {
    if (initialized) runtime.setCoarsePointer(coarse != 0);
}

export fn loomis_editor_set_safe_area(left: i32, top: i32, right: i32, bottom: i32) void {
    if (initialized) runtime.setSafeAreaInsets(left, top, right, bottom);
}

export fn loomis_editor_pointer_event_time(seconds: f64) void {
    if (initialized) runtime.setPointerEventTime(seconds);
}

export fn loomis_editor_pointer_move(x: f32, y: f32) void {
    if (initialized) runtime.pointerMove(x, y);
}

export fn loomis_editor_pointer_move_id(x: f32, y: f32, pointer_id: i32) void {
    if (initialized) runtime.pointerMoveId(x, y, pointer_id);
}

export fn loomis_editor_pointer_down(x: f32, y: f32, button: i32) void {
    if (initialized) runtime.pointerDown(x, y, button);
}

export fn loomis_editor_pointer_down_id(x: f32, y: f32, button: i32, pointer_id: i32) void {
    if (initialized) runtime.pointerDownWithModifiersId(x, y, button, 0, pointer_id);
}

export fn loomis_editor_pointer_down_mod(x: f32, y: f32, button: i32, modifiers: i32) void {
    if (initialized) runtime.pointerDownWithModifiers(x, y, button, modifiers);
}

export fn loomis_editor_pointer_down_mod_id(x: f32, y: f32, button: i32, modifiers: i32, pointer_id: i32) void {
    if (initialized) runtime.pointerDownWithModifiersId(x, y, button, modifiers, pointer_id);
}

export fn loomis_editor_pointer_down_touch_mod_id(x: f32, y: f32, button: i32, modifiers: i32, pointer_id: i32) void {
    if (initialized) runtime.pointerDownWithModifiersTouchId(x, y, button, modifiers, pointer_id);
}

export fn loomis_editor_pointer_down_touch(x: f32, y: f32) u32 {
    if (!initialized) return 0;
    runtime.pointerDownTouch(x, y);
    return if (runtime.uiInputCapturedByPointer(loomis.ui.input.default_pointer_id)) 1 else 0;
}

export fn loomis_editor_pointer_down_touch_id(x: f32, y: f32, pointer_id: i32) u32 {
    if (!initialized) return 0;
    runtime.pointerDownTouchId(x, y, pointer_id);
    return if (runtime.uiInputCapturedByPointer(pointer_id)) 1 else 0;
}

export fn loomis_editor_pointer_up(x: f32, y: f32, button: i32) void {
    if (initialized) runtime.pointerUp(x, y, button);
}

export fn loomis_editor_pointer_up_id(x: f32, y: f32, button: i32, pointer_id: i32) void {
    if (initialized) runtime.pointerUpId(x, y, button, pointer_id);
}

export fn loomis_editor_pointer_cancel_id(pointer_id: i32) void {
    if (initialized) runtime.cancelPointerId(pointer_id);
}

export fn loomis_editor_touch_begin(x: f32, y: f32) i32 {
    if (initialized and runtime.canStartTouchGesture(x, y)) return 1;
    return 0;
}

export fn loomis_editor_touch_pan_begin(x: f32, y: f32) i32 {
    if (initialized and runtime.beginTouchPan(x, y)) return 1;
    return 0;
}

export fn loomis_editor_touch_pan(x: f32, y: f32) void {
    if (initialized) runtime.updateTouchPan(x, y);
}

export fn loomis_editor_touch_pan_end() void {
    if (initialized) runtime.endTouchPan();
}

export fn loomis_editor_touch_orbit_begin(x: f32, y: f32) i32 {
    return if (initialized and runtime.beginTouchOrbit(x, y)) 1 else 0;
}

export fn loomis_editor_touch_orbit(x: f32, y: f32) void {
    if (initialized) runtime.updateTouchOrbit(x, y);
}

export fn loomis_editor_touch_orbit_end() void {
    if (initialized) runtime.endTouchOrbit();
}

export fn loomis_editor_touch_scroll_begin(x: f32, y: f32) i32 {
    return if (initialized and runtime.beginUiTouchScroll(x, y)) 1 else 0;
}

export fn loomis_editor_touch_scroll_by(delta_y: f32) void {
    if (initialized) runtime.updateUiTouchScroll(delta_y);
}

export fn loomis_editor_touch_scroll_end() void {
    if (initialized) runtime.endUiTouchScroll();
}

export fn loomis_editor_touch_pinch(prev_mid_x: f32, prev_mid_y: f32, next_mid_x: f32, next_mid_y: f32, prev_distance: f32, next_distance: f32) void {
    if (initialized) runtime.touchPinch(prev_mid_x, prev_mid_y, next_mid_x, next_mid_y, prev_distance, next_distance);
}

export fn loomis_editor_pointer_leave() void {
    if (initialized) runtime.pointerLeave();
}

export fn loomis_editor_wheel(dx: f32, dy: f32) void {
    if (initialized) runtime.wheel(dx, dy);
}

export fn loomis_editor_key_down(key: i32, modifiers: i32) void {
    if (initialized) runtime.keyDown(key, modifiers);
}

export fn loomis_editor_key_up(key: i32, modifiers: i32) void {
    if (initialized) runtime.keyUp(key, modifiers);
}

export fn loomis_editor_text_input_codepoint(codepoint: u32) void {
    if (initialized) runtime.textInputCodepoint(codepoint);
}

export fn loomis_editor_text_input(pointer: [*]const u8, length: usize) void {
    if (initialized) runtime.textInputUtf8(pointer[0..length]);
}

export fn loomis_editor_ime_begin() void {
    if (initialized) runtime.imeBegin();
}

export fn loomis_editor_ime_update(pointer: [*]const u8, length: usize) void {
    if (initialized) runtime.imeUpdateUtf8(pointer[0..length]);
}

export fn loomis_editor_ime_commit(pointer: [*]const u8, length: usize) void {
    if (initialized) runtime.imeCommitUtf8(pointer[0..length]);
}

export fn loomis_editor_ime_cancel() void {
    if (initialized) runtime.imeCancel();
}

export fn loomis_editor_debug_text_input_active() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugTextInputActive());
}

export fn loomis_editor_text_input_rect(out: [*]i32) i32 {
    if (!initialized) return 0;
    const rect = runtime.textInputRect() orelse return 0;
    out[0] = rect[0];
    out[1] = rect[1];
    out[2] = rect[2];
    out[3] = rect[3];
    return 1;
}

export fn loomis_editor_text_input_value_copy(out: [*]u8, capacity: i32) i32 {
    if (!initialized or capacity <= 0) return 0;
    const buf = out[0..@intCast(capacity)];
    return @intCast(runtime.textInputValueCopy(buf));
}

export fn loomis_editor_debug_ui_rect(id_pointer: [*]const u8, id_length: usize, out: [*]i32) i32 {
    if (!initialized) return 0;
    const rect = runtime.debugUiRect(id_pointer[0..id_length]) orelse return 0;
    out[0] = rect[0];
    out[1] = rect[1];
    out[2] = rect[2];
    out[3] = rect[3];
    return 1;
}

export fn loomis_editor_debug_child_count(id_pointer: [*]const u8, id_length: usize) i32 {
    if (!initialized) return 0;
    return runtime.debugUiChildCount(id_pointer[0..id_length]);
}

export fn loomis_editor_scroll_ui_element_into_view(id_pointer: [*]const u8, id_length: usize) i32 {
    if (!initialized) return 0;
    runtime.scrollUiElementIntoView(id_pointer[0..id_length]);
    return 1;
}

/// Handle one versioned query/command JSON request from the optional agent bridge script.
/// The caller owns neither buffer: the request lives in wasm memory only for this call and
/// the response remains valid until the next request or shutdown.
export fn loomis_editor_agent_request(pointer: [*]const u8, length: usize) u32 {
    if (!initialized) return 0;
    if (agent_response.len != 0) allocator.free(agent_response);
    agent_response = &.{};
    agent_response = runtime.handleAgentRequest(allocator, pointer[0..length]) catch return 0;
    return 1;
}

export fn loomis_editor_agent_response_pointer() u32 {
    if (agent_response.len == 0) return 0;
    return @intCast(@intFromPtr(agent_response.ptr));
}

export fn loomis_editor_agent_response_length() u32 {
    return @intCast(agent_response.len);
}

export fn loomis_editor_debug_add_nodes(count: i32) i32 {
    if (!initialized) return 0;
    return runtime.debugAddNodes(count);
}

export fn loomis_editor_set_agent_relay(status: i32) void {
    if (!initialized) return;
    const value = std.enums.fromInt(loomis.editor.state.AgentRelayStatus, status) orelse return;
    runtime.setAgentRelayStatus(value);
}

export fn loomis_editor_needs_redraw() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.needsRedraw());
}

export fn loomis_editor_frame(delta_seconds: f32) i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.frame(delta_seconds));
}

export fn loomis_editor_shutdown() void {
    if (!initialized) return;
    runtime.deinit();
    if (agent_response.len != 0) allocator.free(agent_response);
    agent_response = &.{};
    initialized = false;
}

// ---- Luau direct-callback bridge (called by the JS host closures) ----

export fn loomis_script_input_axis(axis: i32) f64 {
    return if (initialized) runtime.scripts.inputAxis(axis) else 0;
}

export fn loomis_script_move_player(_: f64, _: f64) void {}
export fn loomis_script_orbit_camera(_: f64, _: f64, _: f64) void {}

export fn loomis_script_find_entity(name_pointer: [*]const u8, length: usize) f64 {
    return if (initialized) runtime.scripts.findEntity(name_pointer[0..length]) else 0;
}

export fn loomis_script_get2d_x(entity: f64) f64 {
    if (!initialized) return std.math.nan(f64);
    var x: f64 = 0;
    var y: f64 = 0;
    return if (runtime.scripts.getPosition2D(entity, &x, &y)) x else std.math.nan(f64);
}

export fn loomis_script_get2d_y(entity: f64) f64 {
    if (!initialized) return std.math.nan(f64);
    var x: f64 = 0;
    var y: f64 = 0;
    return if (runtime.scripts.getPosition2D(entity, &x, &y)) y else std.math.nan(f64);
}

export fn loomis_script_set2d(entity: f64, x: f64, y: f64) u32 {
    return if (initialized) @intFromBool(runtime.scripts.setPosition2D(entity, x, y)) else 0;
}

export fn loomis_script_get3d_x(entity: f64) f64 {
    if (!initialized) return std.math.nan(f64);
    var x: f64 = 0;
    var y: f64 = 0;
    var z: f64 = 0;
    return if (runtime.scripts.getPosition3D(entity, &x, &y, &z)) x else std.math.nan(f64);
}

export fn loomis_script_get3d_y(entity: f64) f64 {
    if (!initialized) return std.math.nan(f64);
    var x: f64 = 0;
    var y: f64 = 0;
    var z: f64 = 0;
    return if (runtime.scripts.getPosition3D(entity, &x, &y, &z)) y else std.math.nan(f64);
}

export fn loomis_script_get3d_z(entity: f64) f64 {
    if (!initialized) return std.math.nan(f64);
    var x: f64 = 0;
    var y: f64 = 0;
    var z: f64 = 0;
    return if (runtime.scripts.getPosition3D(entity, &x, &y, &z)) z else std.math.nan(f64);
}

export fn loomis_script_set3d(entity: f64, x: f64, y: f64, z: f64) u32 {
    return if (initialized) @intFromBool(runtime.scripts.setPosition3D(entity, x, y, z)) else 0;
}

export fn loomis_script_get_scale3d_x(entity: f64) f64 {
    if (!initialized) return std.math.nan(f64);
    var x: f64 = 0;
    var y: f64 = 0;
    var z: f64 = 0;
    return if (runtime.scripts.getScale3D(entity, &x, &y, &z)) x else std.math.nan(f64);
}

export fn loomis_script_get_scale3d_y(entity: f64) f64 {
    if (!initialized) return std.math.nan(f64);
    var x: f64 = 0;
    var y: f64 = 0;
    var z: f64 = 0;
    return if (runtime.scripts.getScale3D(entity, &x, &y, &z)) y else std.math.nan(f64);
}

export fn loomis_script_get_scale3d_z(entity: f64) f64 {
    if (!initialized) return std.math.nan(f64);
    var x: f64 = 0;
    var y: f64 = 0;
    var z: f64 = 0;
    return if (runtime.scripts.getScale3D(entity, &x, &y, &z)) z else std.math.nan(f64);
}

export fn loomis_script_set_scale3d(entity: f64, x: f64, y: f64, z: f64) u32 {
    return if (initialized) @intFromBool(runtime.scripts.setScale3D(entity, x, y, z)) else 0;
}

export fn loomis_script_play_sound(_: i32, _: f64, _: u32) void {}

export fn loomis_script_get_field(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    output: [*]f64,
) u32 {
    if (!initialized) return 0;
    var number: f64 = 0;
    var boolean: c_int = 0;
    const kind = runtime.scripts.getField(entity, component[0..component_length], field[0..field_length], &number, &boolean);
    if (kind == 1) output[0] = number else if (kind == 2) output[0] = @floatFromInt(boolean);
    return @intCast(kind);
}

export fn loomis_script_set_field(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    is_boolean: u32,
    number: f64,
    boolean: u32,
) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scripts.setField(
        entity,
        component[0..component_length],
        field[0..field_length],
        @intCast(is_boolean),
        number,
        @intCast(boolean),
    ));
}

export fn loomis_script_get_text(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    output: [*]u8,
    capacity: i32,
) i32 {
    if (!initialized) return -1;
    return runtime.scripts.getText(
        entity,
        component[0..component_length],
        field[0..field_length],
        output,
        capacity,
    );
}

export fn loomis_script_set_text(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    text: [*]const u8,
    text_length: usize,
) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scripts.setText(
        entity,
        component[0..component_length],
        field[0..field_length],
        text[0..text_length],
    ));
}

export fn loomis_script_set_parent(child: f64, parent: f64) u32 {
    return @intFromBool(runtime.scripts.setParent(child, parent));
}

export fn loomis_script_enter_room(
    room: [*]const u8,
    room_length: usize,
    entry: [*]const u8,
    entry_length: usize,
) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scriptEnterRoom(room[0..room_length], entry[0..entry_length]));
}

export fn loomis_script_storage_write(
    key: [*]const u8,
    key_length: usize,
    data: [*]const u8,
    data_length: usize,
) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scriptStorageWrite(key[0..key_length], data[0..data_length]));
}

export fn loomis_script_storage_read(
    key: [*]const u8,
    key_length: usize,
    out: ?[*]u8,
    capacity: c_int,
) c_int {
    if (!initialized) return -1;
    if (capacity <= 0 or out == null) {
        const needed = runtime.scriptStorageRead(key[0..key_length], &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const copied = runtime.scriptStorageRead(key[0..key_length], out.?[0..@intCast(capacity)]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

export fn loomis_script_storage_clear(key: [*]const u8, key_length: usize) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scriptStorageClear(key[0..key_length]));
}

export fn loomis_script_audio_play(
    asset: [*]const u8,
    asset_length: usize,
    channel: [*]const u8,
    channel_length: usize,
    volume: f64,
    loop: u32,
    fade: f64,
) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scriptAudioPlay(
        asset[0..asset_length],
        channel[0..channel_length],
        @floatCast(volume),
        loop != 0,
        @floatCast(fade),
    ));
}

export fn loomis_script_audio_stop(channel: [*]const u8, channel_length: usize, fade: f64) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scriptAudioStop(channel[0..channel_length], @floatCast(fade)));
}

export fn loomis_script_audio_volume(
    channel: [*]const u8,
    channel_length: usize,
    volume: f64,
    fade: f64,
) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scriptAudioVolume(channel[0..channel_length], @floatCast(volume), @floatCast(fade)));
}

export fn loomis_script_action(name: [*]const u8, name_length: usize, mode: i32) f64 {
    if (!initialized) return 0;
    return runtime.scripts.actionState(name[0..name_length], mode);
}

export fn loomis_script_play_animation(entity: f64, name: [*]const u8, name_length: usize, loop: i32) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scripts.playAnimation(entity, name[0..name_length], loop));
}

export fn loomis_script_texture_id(name: [*]const u8, name_length: usize) f64 {
    if (!initialized) return 0;
    return @floatFromInt(runtime.scripts.textureId(name[0..name_length]));
}

export fn loomis_script_spawn_prefab(
    name: [*]const u8,
    name_length: usize,
    x: f64,
    y: f64,
    z: f64,
) f64 {
    if (!initialized) return 0;
    return runtime.scripts.spawnPrefab(name[0..name_length], x, y, z);
}

export fn loomis_script_tilemap_info(
    map: [*]const u8,
    map_length: usize,
    out_width: *u32,
    out_height: *u32,
    out_layers: *u32,
) u32 {
    if (!initialized) return 0;
    const info = runtime.scripts.tilemapInfo(map[0..map_length]) orelse return 0;
    out_width.* = info.width;
    out_height.* = info.height;
    out_layers.* = info.layer_count;
    return 1;
}

export fn loomis_script_tilemap_tileset(
    map: [*]const u8,
    map_length: usize,
    out: ?[*]u8,
    capacity: c_int,
) c_int {
    if (!initialized) return -1;
    const map_slice = map[0..map_length];
    if (capacity <= 0 or out == null) {
        const needed = runtime.scripts.tilemapTileset(map_slice, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const copied = runtime.scripts.tilemapTileset(map_slice, out.?[0..@intCast(capacity)]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

export fn loomis_script_tilemap_layer_name(
    map: [*]const u8,
    map_length: usize,
    layer_index: c_int,
    out: ?[*]u8,
    capacity: c_int,
) c_int {
    if (!initialized or layer_index < 0) return -1;
    const map_slice = map[0..map_length];
    const index: u32 = @intCast(layer_index);
    if (capacity <= 0 or out == null) {
        const needed = runtime.scripts.tilemapLayerName(map_slice, index, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const copied = runtime.scripts.tilemapLayerName(map_slice, index, out.?[0..@intCast(capacity)]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

export fn loomis_script_tilemap_layer_tiles(
    map: [*]const u8,
    map_length: usize,
    layer_index: c_int,
    out: ?[*]u32,
    capacity: c_int,
) c_int {
    if (!initialized or layer_index < 0) return -1;
    const map_slice = map[0..map_length];
    const index: u32 = @intCast(layer_index);
    if (capacity <= 0 or out == null) {
        const needed = runtime.scripts.tilemapLayerTiles(map_slice, index, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const copied = runtime.scripts.tilemapLayerTiles(map_slice, index, out.?[0..@intCast(capacity)]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

export fn loomis_script_tilemap_collision(
    map: [*]const u8,
    map_length: usize,
    out: ?[*]u8,
    capacity: c_int,
) c_int {
    if (!initialized) return -1;
    const map_slice = map[0..map_length];
    if (capacity <= 0 or out == null) {
        const needed = runtime.scripts.tilemapCollision(map_slice, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const copied = runtime.scripts.tilemapCollision(map_slice, out.?[0..@intCast(capacity)]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

export fn loomis_script_raycast3d(
    ox: f64,
    oy: f64,
    oz: f64,
    dx: f64,
    dy: f64,
    dz: f64,
    max_distance: f64,
    layer_mask: u32,
    out_values: [*]f64,
    max_values: c_int,
) f64 {
    if (!initialized or max_values < 8) return 0;
    const hit = runtime.scripts.raycast3D(
        .{ @floatCast(ox), @floatCast(oy), @floatCast(oz) },
        .{ @floatCast(dx), @floatCast(dy), @floatCast(dz) },
        @floatCast(max_distance),
        layer_mask,
    ) orelse return 0;
    out_values[0] = hit.distance;
    out_values[1] = hit.point[0];
    out_values[2] = hit.point[1];
    out_values[3] = hit.point[2];
    out_values[4] = hit.normal[0];
    out_values[5] = hit.normal[1];
    out_values[6] = hit.normal[2];
    out_values[7] = @floatFromInt(@backingInt(hit.kind));
    return if (hit.entity) |entity| @floatFromInt(entity.toBits()) else 0;
}

export fn loomis_script_overlap_sphere3d(
    x: f64,
    y: f64,
    z: f64,
    radius: f64,
    layer_mask: u32,
    out_entities: [*]f64,
    max_count: c_int,
) c_int {
    if (!initialized) return 0;
    return runtime.scripts.overlapSphere3D(
        .{ @floatCast(x), @floatCast(y), @floatCast(z) },
        @floatCast(radius),
        layer_mask,
        out_entities,
        max_count,
    );
}

export fn loomis_script_set_move_input(x: f64, y: f64) void {
    if (initialized) runtime.scripts.setMoveInput(x, y);
}

export fn loomis_script_jump() void {
    if (initialized) runtime.scripts.requestJump();
}

export fn loomis_script_move_and_slide3d(
    entity: f64,
    dx: f64,
    dy: f64,
    dz: f64,
    out_values: [*]f64,
    max_values: c_int,
) c_int {
    if (!initialized) return 0;
    return runtime.scripts.moveAndSlide3D(entity, @floatCast(dx), @floatCast(dy), @floatCast(dz), out_values, max_values);
}

export fn loomis_script_query_count(
    c1_pointer: [*]const u8,
    c1_length: usize,
    c2_pointer: [*]const u8,
    c2_length: usize,
    c3_pointer: [*]const u8,
    c3_length: usize,
) u32 {
    if (!initialized) return 0;
    const c1: ?[]const u8 = if (c1_length == 0) null else c1_pointer[0..c1_length];
    const c2: ?[]const u8 = if (c2_length == 0) null else c2_pointer[0..c2_length];
    const c3: ?[]const u8 = if (c3_length == 0) null else c3_pointer[0..c3_length];
    return @intCast(runtime.scripts.queryCount(c1, c2, c3));
}

export fn loomis_script_query_entity(
    c1_pointer: [*]const u8,
    c1_length: usize,
    c2_pointer: [*]const u8,
    c2_length: usize,
    c3_pointer: [*]const u8,
    c3_length: usize,
    index: u32,
) f64 {
    if (!initialized) return 0;
    const c1: ?[]const u8 = if (c1_length == 0) null else c1_pointer[0..c1_length];
    const c2: ?[]const u8 = if (c2_length == 0) null else c2_pointer[0..c2_length];
    const c3: ?[]const u8 = if (c3_length == 0) null else c3_pointer[0..c3_length];
    return runtime.scripts.queryEntity(c1, c2, c3, @intCast(index));
}

export fn loomis_script_is_alive(entity: f64) u32 {
    return if (initialized) @intFromBool(runtime.scripts.isAlive(entity)) else 0;
}

export fn loomis_script_despawn(entity: f64) u32 {
    return if (initialized) @intFromBool(runtime.scripts.despawn(entity)) else 0;
}

export fn loomis_script_spawn() f64 {
    return if (initialized) runtime.scripts.spawn() else 0;
}

export fn loomis_script_insert(entity: f64, component: [*]const u8, component_length: usize) u32 {
    return if (initialized) @intFromBool(runtime.scripts.insert(entity, component[0..component_length])) else 0;
}

export fn loomis_script_remove(entity: f64, component: [*]const u8, component_length: usize) u32 {
    return if (initialized) @intFromBool(runtime.scripts.remove(entity, component[0..component_length])) else 0;
}

export fn loomis_script_get_vector(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    output: [*]f64,
    max_values: i32,
) u32 {
    if (!initialized) return 0;
    return @intCast(runtime.scripts.getVector(entity, component[0..component_length], field[0..field_length], output, max_values));
}

export fn loomis_script_set_vector(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    values: [*]const f64,
    count: i32,
) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scripts.setVector(entity, component[0..component_length], field[0..field_length], values, count));
}

export fn loomis_script_emit_event(
    name: [*]const u8,
    name_length: usize,
    kind: i32,
    number: f64,
    boolean: u32,
    text: [*]const u8,
    text_length: usize,
) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.scripts.emitEvent(name[0..name_length], kind, number, boolean != 0, text[0..text_length]));
}

export fn loomis_script_mesh_handle(name: [*]const u8, length: usize) f64 {
    return if (initialized) runtime.scripts.meshHandle(name[0..length]) else 0;
}

export fn loomis_script_set_hud(_: i32, _: [*]const u8, _: usize) void {}
export fn loomis_script_set_hud_panel(_: [*]const u8, _: usize, _: f64, _: f64) void {}

export fn loomis_script_count() u32 {
    return if (initialized) @intCast(runtime.scripts.definitionCount()) else 0;
}

export fn loomis_script_name_pointer(index: u32) u32 {
    if (!initialized) return 0;
    const definition = runtime.scripts.definitionAt(index) orelse return 0;
    return @intCast(@intFromPtr(definition.name.ptr));
}

export fn loomis_script_name_length(index: u32) u32 {
    if (!initialized) return 0;
    const definition = runtime.scripts.definitionAt(index) orelse return 0;
    return @intCast(definition.name.len);
}

export fn loomis_script_source(name_pointer: [*]const u8, name_length: usize, output: ?[*]u8, capacity: u32) i32 {
    // Script validation during runtime.init can call require() before `initialized` is set.
    if (!initialized and !initializing) return -1;
    const source = runtime.scripts.scriptSource(name_pointer[0..name_length]) orelse return -1;
    if (source.len > std.math.maxInt(i32)) return -1;
    if (output == null or capacity == 0) return @intCast(source.len);
    if (capacity < source.len) return -1;
    @memcpy(output.?[0..source.len], source);
    return @intCast(source.len);
}

export fn loomis_reload_script(name_pointer: [*]const u8, name_length: usize, source_pointer: [*]const u8, source_length: usize) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.reloadScriptSource(name_pointer[0..name_length], source_pointer[0..source_length]));
}

// ---- Read-only state/debug getters for hosts and smoke tests ----

export fn loomis_editor_debug_node_count() i32 {
    if (!initialized) return 0;
    return runtime.debugNodeCount();
}

export fn loomis_editor_debug_selected_index() i32 {
    if (!initialized) return -1;
    return runtime.debugSelectedIndex();
}

export fn loomis_editor_debug_selected_name_pointer() u32 {
    if (!initialized) return 0;
    return @intCast(@intFromPtr(runtime.debugSelectedName().ptr));
}

export fn loomis_editor_debug_selected_name_length() u32 {
    if (!initialized) return 0;
    return @intCast(runtime.debugSelectedName().len);
}

export fn loomis_editor_debug_gizmo() i32 {
    if (!initialized) return 0;
    return runtime.debugGizmo();
}

export fn loomis_editor_debug_playing() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugPlaying());
}

export fn loomis_editor_debug_player_mode() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.isPlayerMode());
}

export fn loomis_editor_debug_dirty() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugDirty());
}

export fn loomis_editor_debug_play_paused() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugPlayPaused());
}

export fn loomis_editor_debug_play_time_scale() f64 {
    if (!initialized) return 1.0;
    return runtime.debugPlayTimeScale();
}

export fn loomis_editor_debug_play_sim_elapsed() f64 {
    if (!initialized) return 0.0;
    return runtime.debugPlaySimElapsed();
}

export fn loomis_editor_debug_play_running() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugPlayRunning());
}

export fn loomis_editor_debug_mobile() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugMobile());
}

export fn loomis_editor_debug_drawer_open() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugDrawerOpen());
}

export fn loomis_editor_debug_selected_x() f64 {
    if (!initialized) return 0;
    return runtime.debugSelectedX();
}

export fn loomis_editor_debug_can_undo() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugCanUndo());
}

export fn loomis_editor_debug_meshes_drawn() i32 {
    if (!initialized) return 0;
    return runtime.debugMeshesDrawn();
}

export fn loomis_editor_debug_status_pointer() u32 {
    if (!initialized) return 0;
    return @intCast(@intFromPtr(runtime.debugStatus().ptr));
}

export fn loomis_editor_debug_status_length() u32 {
    if (!initialized) return 0;
    return @intCast(runtime.debugStatus().len);
}

export fn loomis_editor_debug_profiler_pointer() u32 {
    if (!initialized) return 0;
    return @intCast(@intFromPtr(runtime.debugProfilerText().ptr));
}

export fn loomis_editor_debug_profiler_length() u32 {
    if (!initialized) return 0;
    return @intCast(runtime.debugProfilerText().len);
}

export fn loomis_editor_debug_scene_count() i32 {
    if (!initialized) return 0;
    return runtime.debugSceneCount();
}

export fn loomis_editor_debug_active_scene() i32 {
    if (!initialized) return 0;
    return runtime.debugActiveScene();
}

export fn loomis_editor_debug_script_count() i32 {
    if (!initialized) return 0;
    return runtime.debugScriptCount();
}

export fn loomis_editor_debug_selected_script() i32 {
    if (!initialized) return 0;
    return runtime.debugSelectedScript();
}

export fn loomis_editor_debug_script_ok(index: i32) i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugScriptOK(index));
}

export fn loomis_editor_debug_script_diagnostic_pointer(index: i32) u32 {
    if (!initialized) return 0;
    return @intCast(@intFromPtr(runtime.debugScriptDiagnostic(index).ptr));
}

export fn loomis_editor_debug_script_diagnostic_length(index: i32) u32 {
    if (!initialized) return 0;
    return @intCast(runtime.debugScriptDiagnostic(index).len);
}

export fn loomis_editor_debug_script_instances() i32 {
    if (!initialized) return 0;
    return runtime.debugScriptInstances();
}

export fn loomis_editor_debug_play_log_count() i32 {
    if (!initialized) return 0;
    return runtime.debugPlayLogCount();
}

export fn loomis_editor_debug_play_log_pointer(index: i32) u32 {
    if (!initialized) return 0;
    const message = runtime.debugPlayLogMessage(index);
    return if (message.len > 0) @intCast(@intFromPtr(message.ptr)) else 0;
}

export fn loomis_editor_debug_play_log_length(index: i32) u32 {
    if (!initialized) return 0;
    return @intCast(runtime.debugPlayLogMessage(index).len);
}

export fn loomis_editor_debug_play_entity_y(name_pointer: [*]const u8, name_length: usize) f64 {
    if (!initialized) return std.math.nan(f64);
    return runtime.debugPlayEntityY(name_pointer[0..name_length]);
}

export fn loomis_editor_debug_play_entity_x(name_pointer: [*]const u8, name_length: usize) f64 {
    if (!initialized) return std.math.nan(f64);
    return runtime.debugPlayEntityX(name_pointer[0..name_length]);
}

export fn loomis_editor_debug_camera_eye_x() f64 {
    if (!initialized) return 0;
    return runtime.debugCameraEyeX();
}

export fn loomis_editor_debug_camera_target_x() f64 {
    if (!initialized) return 0;
    return runtime.debugCameraTargetX();
}

export fn loomis_editor_debug_camera_2d_center_x() f64 {
    if (!initialized) return 0;
    return runtime.editor_camera_2d.center[0];
}

export fn loomis_editor_debug_camera_2d_center_y() f64 {
    if (!initialized) return 0;
    return runtime.editor_camera_2d.center[1];
}

export fn loomis_editor_debug_camera_2d_half_height() f64 {
    if (!initialized) return 0;
    return runtime.editor_camera_2d.half_height;
}

export fn loomis_editor_debug_gizmo_axis() i32 {
    if (!initialized) return -1;
    return runtime.debugGizmoAxis();
}

export fn loomis_editor_debug_gizmo_arm(axis: i32, output: [*]f32) u32 {
    if (!initialized) return 0;
    const arm = runtime.debugGizmoArm(axis) orelse return 0;
    for (arm, 0..) |value, index| output[index] = value;
    return 1;
}

export fn loomis_editor_debug_gizmo_ring(axis: i32, output: [*]f32) u32 {
    if (!initialized) return 0;
    const ring = runtime.debugGizmoRingPoint(axis) orelse return 0;
    for (ring, 0..) |value, index| output[index] = value;
    return 1;
}

export fn loomis_editor_debug_selected_scale_x() f64 {
    if (!initialized) return 1;
    return runtime.debugSelectedScaleX();
}

export fn loomis_editor_debug_selected_yaw() f64 {
    if (!initialized) return 0;
    return runtime.debugSelectedYaw();
}

export fn loomis_editor_debug_terrain_chunks_drawn() i32 {
    if (!initialized) return 0;
    return runtime.debugTerrainChunksDrawn();
}

export fn loomis_editor_debug_terrain_chunks_resident() i32 {
    if (!initialized) return 0;
    return runtime.debugTerrainChunksResident();
}

export fn loomis_editor_debug_terrain_triangles() i32 {
    if (!initialized) return 0;
    return runtime.debugTerrainTriangles();
}

export fn loomis_editor_debug_terrain_lod(lod: i32) i32 {
    if (!initialized) return 0;
    return runtime.debugTerrainLod(lod);
}

export fn loomis_editor_debug_terrain_resident_lod(lod: i32) i32 {
    if (!initialized) return 0;
    return runtime.debugTerrainResidentLod(lod);
}

export fn loomis_editor_debug_terrain_mesh_builds() i32 {
    if (!initialized) return 0;
    return runtime.debugTerrainMeshBuilds();
}

export fn loomis_editor_debug_terrain_busy() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugTerrainBusy());
}

export fn loomis_editor_debug_sdf_chunks_drawn() i32 {
    if (!initialized) return 0;
    return runtime.debugSdfChunksDrawn();
}

export fn loomis_editor_debug_sdf_chunks_resident() i32 {
    if (!initialized) return 0;
    return runtime.debugSdfChunksResident();
}

export fn loomis_editor_debug_sdf_triangles() i32 {
    if (!initialized) return 0;
    return runtime.debugSdfTriangles();
}

export fn loomis_editor_debug_sdf_resident_lod(lod: i32) i32 {
    if (!initialized) return 0;
    return runtime.debugSdfResidentLod(lod);
}

export fn loomis_editor_debug_sdf_mesh_builds() i32 {
    if (!initialized) return 0;
    return runtime.debugSdfMeshBuilds();
}

export fn loomis_editor_debug_sdf_busy() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugSdfBusy());
}

export fn loomis_editor_debug_voxel_chunks_drawn() i32 {
    if (!initialized) return 0;
    return runtime.debugVoxelChunksDrawn();
}

export fn loomis_editor_debug_voxel_chunks_resident() i32 {
    if (!initialized) return 0;
    return runtime.debugVoxelChunksResident();
}

export fn loomis_editor_debug_voxel_triangles() i32 {
    if (!initialized) return 0;
    return runtime.debugVoxelTriangles();
}

export fn loomis_editor_debug_voxel_resident_lod(lod: i32) i32 {
    if (!initialized) return 0;
    return runtime.debugVoxelResidentLod(lod);
}

export fn loomis_editor_debug_voxel_mesh_builds() i32 {
    if (!initialized) return 0;
    return runtime.debugVoxelMeshBuilds();
}

export fn loomis_editor_debug_voxel_busy() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugVoxelBusy());
}

export fn loomis_editor_debug_selected_model_param(index: i32) f64 {
    if (!initialized) return 0;
    return runtime.debugSelectedModelParam(index);
}

export fn loomis_editor_debug_selected_model_width() f64 {
    if (!initialized) return 0;
    return runtime.debugSelectedModelWidth();
}

export fn loomis_editor_debug_selected_model_override_count() i32 {
    if (!initialized) return -1;
    return runtime.debugSelectedModelOverrideCount();
}

export fn loomis_editor_debug_selected_model_removed() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugSelectedModelRemoved());
}

export fn loomis_reload_texture(path_pointer: [*]const u8, path_length: usize, bytes_pointer: [*]const u8, bytes_length: usize) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.reloadTextureSource(path_pointer[0..path_length], bytes_pointer[0..bytes_length]));
}

export fn loomis_reload_model_def(name_pointer: [*]const u8, name_length: usize, source_pointer: [*]const u8, source_length: usize) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.reloadModelDefinition(name_pointer[0..name_length], source_pointer[0..source_length]));
}

export fn loomis_reload_mesh(path_pointer: [*]const u8, path_length: usize, bytes_pointer: [*]const u8, bytes_length: usize) u32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.reloadMeshSource(path_pointer[0..path_length], bytes_pointer[0..bytes_length]));
}
