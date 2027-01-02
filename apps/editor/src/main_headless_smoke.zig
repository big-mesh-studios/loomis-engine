const std = @import("std");
const loomis = @import("loomis");
const runtime_mod = @import("runtime.zig");
const smoke = @import("smoke.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var positional: [2][]const u8 = undefined;
    var positional_count: usize = 0;
    var run_scenarios_only = false;
    var player_smoke = false;
    var pack_path: ?[]const u8 = null;
    var cook_output: ?[]const u8 = null;
    var arg_index: usize = 1;
    while (arg_index < args.len) : (arg_index += 1) {
        const argument = args[arg_index];
        if (std.mem.eql(u8, argument, "--smoke")) continue;
        if (std.mem.eql(u8, argument, "--scenarios")) {
            run_scenarios_only = true;
            continue;
        }
        if (std.mem.eql(u8, argument, "--player-smoke")) {
            player_smoke = true;
            continue;
        }
        if (std.mem.eql(u8, argument, "--pack")) {
            if (arg_index + 1 >= args.len) return error.MissingPackPath;
            arg_index += 1;
            pack_path = args[arg_index];
            continue;
        }
        if (std.mem.startsWith(u8, argument, "--pack=")) {
            pack_path = argument["--pack=".len..];
            continue;
        }
        if (std.mem.eql(u8, argument, "--cook")) {
            if (arg_index + 1 >= args.len) return error.MissingCookOutput;
            arg_index += 1;
            cook_output = args[arg_index];
            continue;
        }
        if (std.mem.startsWith(u8, argument, "--cook=")) {
            cook_output = argument["--cook=".len..];
            continue;
        }
        if (positional_count < positional.len) {
            positional[positional_count] = argument;
            positional_count += 1;
        }
    }
    const project_dir: []const u8 = if (positional_count >= 1) positional[0] else "apps/editor/project";
    const font_path: []const u8 = if (positional_count >= 2) positional[1] else "apps/editor/assets/LatoLatin-Regular.ttf";

    const manifest_path = try std.fs.path.join(arena, &.{ project_dir, "loomis.project" });
    const manifest_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, manifest_path, arena, .limited(4 * 1024 * 1024));
    const parsed_project = try loomis.project.Project.parse(arena, manifest_bytes);
    if (cook_output) |output| {
        const stats = try loomis.assets.project_cook.cookProject(init.io, arena, project_dir, output, .{});
        std.debug.print(
            "cooked {d} textures, {d} meshes, {d} sounds, {d} scripts, {d} fonts -> {s} ({d} bytes; reused {d}, cooked {d})\n",
            .{ stats.textures, stats.meshes, stats.audios, stats.scripts, stats.fonts, output, stats.bytes, stats.reused, stats.cooked },
        );
        return;
    }
    if (parsed_project.scenes.items.len == 0) return error.NoScenesInProject;

    var scene_files = try arena.alloc(runtime_mod.SceneFile, parsed_project.scenes.items.len);
    for (parsed_project.scenes.items, 0..) |scene_path, index| {
        const scene_full_path = try std.fs.path.join(arena, &.{ project_dir, scene_path });
        const scene_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, scene_full_path, arena, .limited(32 * 1024 * 1024));
        scene_files[index] = .{ .path = scene_path, .bytes = scene_bytes };
    }
    var script_files = try arena.alloc(runtime_mod.ScriptFile, parsed_project.scripts.items.len);
    for (parsed_project.scripts.items, 0..) |script, index| {
        const script_full_path = try std.fs.path.join(arena, &.{ project_dir, script.path });
        const source = std.Io.Dir.cwd().readFileAlloc(init.io, script_full_path, arena, .limited(4 * 1024 * 1024)) catch try arena.dupe(u8, "");
        script_files[index] = .{ .name = script.name, .path = script.path, .source = source };
    }
    var texture_files = try arena.alloc(runtime_mod.TextureFile, parsed_project.textures.items.len);
    for (parsed_project.textures.items, 0..) |texture, index| {
        const texture_full_path = try std.fs.path.join(arena, &.{ project_dir, texture.path });
        const texture_bytes = std.Io.Dir.cwd().readFileAlloc(init.io, texture_full_path, arena, .limited(16 * 1024 * 1024)) catch try arena.dupe(u8, "");
        texture_files[index] = .{ .name = texture.name, .path = texture.path, .bytes = texture_bytes };
    }
    var model_files = try arena.alloc(runtime_mod.ModelFile, parsed_project.models.items.len);
    for (parsed_project.models.items, 0..) |model_file, index| {
        const model_full_path = try std.fs.path.join(arena, &.{ project_dir, model_file.path });
        const model_bytes = std.Io.Dir.cwd().readFileAlloc(init.io, model_full_path, arena, .limited(4 * 1024 * 1024)) catch try arena.dupe(u8, "");
        model_files[index] = .{ .name = model_file.name, .path = model_file.path, .bytes = model_bytes };
    }
    var tile_files = try arena.alloc(runtime_mod.TileFile, parsed_project.tilesets.items.len + parsed_project.tilemaps.items.len);
    var tile_index: usize = 0;
    for (parsed_project.tilesets.items) |tile| {
        const tile_full_path = try std.fs.path.join(arena, &.{ project_dir, tile.path });
        const tile_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, tile_full_path, arena, .limited(16 * 1024 * 1024));
        tile_files[tile_index] = .{ .name = tile.name, .path = tile.path, .bytes = tile_bytes };
        tile_index += 1;
    }
    for (parsed_project.tilemaps.items) |tile| {
        const tile_full_path = try std.fs.path.join(arena, &.{ project_dir, tile.path });
        const tile_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, tile_full_path, arena, .limited(16 * 1024 * 1024));
        tile_files[tile_index] = .{ .name = tile.name, .path = tile.path, .bytes = tile_bytes };
        tile_index += 1;
    }
    var level_files = try arena.alloc(runtime_mod.LevelFile, parsed_project.levels.items.len);
    for (parsed_project.levels.items, 0..) |level, index| {
        const level_full_path = try std.fs.path.join(arena, &.{ project_dir, level.path });
        const level_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, level_full_path, arena, .limited(16 * 1024 * 1024));
        level_files[index] = .{ .name = level.name, .path = level.path, .bytes = level_bytes };
    }
    var mesh_files = try arena.alloc(runtime_mod.MeshFile, parsed_project.meshes.items.len);
    for (parsed_project.meshes.items, 0..) |mesh_file, index| {
        const mesh_full_path = try std.fs.path.join(arena, &.{ project_dir, mesh_file.path });
        const mesh_bytes = std.Io.Dir.cwd().readFileAlloc(init.io, mesh_full_path, arena, .limited(32 * 1024 * 1024)) catch try arena.dupe(u8, "");
        mesh_files[index] = .{ .name = mesh_file.name, .path = mesh_file.path, .bytes = mesh_bytes, .scale = mesh_file.import.scale, .fit = mesh_file.import.fit };
    }
    var prefab_files = try arena.alloc(runtime_mod.PrefabFile, parsed_project.prefabs.items.len);
    for (parsed_project.prefabs.items, 0..) |prefab_file, index| {
        const prefab_full_path = try std.fs.path.join(arena, &.{ project_dir, prefab_file.path });
        const prefab_bytes = std.Io.Dir.cwd().readFileAlloc(init.io, prefab_full_path, arena, .limited(32 * 1024 * 1024)) catch try arena.dupe(u8, "");
        prefab_files[index] = .{ .name = prefab_file.name, .path = prefab_file.path, .bytes = prefab_bytes };
    }
    const data_count = parsed_project.data_schemas.items.len + parsed_project.data_tables.items.len + parsed_project.scenarios.items.len + parsed_project.animations.items.len;
    const data_files = try arena.alloc(runtime_mod.DataFile, data_count);
    var data_index: usize = 0;
    for (parsed_project.data_schemas.items) |asset| {
        const full_path = try std.fs.path.join(arena, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, full_path, arena, .limited(16 * 1024 * 1024)) catch try arena.dupe(u8, "");
        data_files[data_index] = .{ .kind = .schema, .name = asset.name, .path = asset.path, .bytes = bytes };
        data_index += 1;
    }
    for (parsed_project.data_tables.items) |asset| {
        const full_path = try std.fs.path.join(arena, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, full_path, arena, .limited(16 * 1024 * 1024)) catch try arena.dupe(u8, "");
        data_files[data_index] = .{ .kind = .table, .name = asset.name, .path = asset.path, .bytes = bytes };
        data_index += 1;
    }
    for (parsed_project.scenarios.items) |asset| {
        const full_path = try std.fs.path.join(arena, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, full_path, arena, .limited(16 * 1024 * 1024)) catch try arena.dupe(u8, "");
        data_files[data_index] = .{ .kind = .scenario, .name = asset.name, .path = asset.path, .bytes = bytes };
        data_index += 1;
    }
    for (parsed_project.animations.items) |asset| {
        const full_path = try std.fs.path.join(arena, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, full_path, arena, .limited(16 * 1024 * 1024)) catch try arena.dupe(u8, "");
        data_files[data_index] = .{ .kind = .animation, .name = asset.name, .path = asset.path, .bytes = bytes };
        data_index += 1;
    }
    const font_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, font_path, arena, .limited(8 * 1024 * 1024));
    const pack_data: []const u8 = if (pack_path) |path|
        try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(256 * 1024 * 1024))
    else
        &.{};

    var runtime: runtime_mod.Runtime = undefined;
    try runtime.initHeadless(
        1280,
        800,
        1.0,
        null,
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
        data_files,
        pack_data,
        font_bytes,
    );
    defer runtime.deinit();
    runtime.setProcessIo(init.io);

    // The project menu is closed by default; it opens as an exclusive screen.
    if (runtime.debugProjectMenuOpen()) return error.MenuOpenByDefault;
    if (runtime.debugUiRect("project-menu") != null) return error.MenuScreenBuiltByDefault;
    const menu_request = runtime.takeProjectMenuRequest();
    if (menu_request.kind != .none) return error.UnexpectedProjectMenuRequest;
    runtime.showProjectMenu();
    _ = runtime.frame(0);
    if (!runtime.debugProjectMenuOpen()) return error.MenuShouldBeOpen;
    if (runtime.debugUiRect("project-menu") == null) return error.MenuScreenMissing;
    if (runtime.debugUiRect("btn-project-new") == null) return error.MenuNewButtonMissing;
    runtime.hideProjectMenu();
    _ = runtime.frame(0);
    if (runtime.debugProjectMenuOpen()) return error.MenuShouldBeClosedAfterHide;
    if (runtime.debugUiRect("project-menu") != null) return error.MenuScreenShouldBeClosedAfterHide;

    if (player_smoke) {
        try runPlayerSmoke(&runtime);
        return;
    }

    if (run_scenarios_only) {
        runtime.debugRunAllScenarios();
        if (runtime.debugScenarioReport().len > 0) std.debug.print("{s}", .{runtime.debugScenarioReport()});
        if (runtime.debugScenarioFailed() != 0) return error.ProjectScenariosFailed;
        return;
    }

    smoke.run(&runtime, script_files, model_files, mesh_files, false) catch |err| {
        std.debug.print("editor headless smoke failed: {s}\n", .{@errorName(err)});
        return err;
    };
}

fn playerLogContains(runtime: *runtime_mod.Runtime, needle: []const u8) bool {
    const count = runtime.debugPlayLogCount();
    var index: i32 = 0;
    while (index < count) : (index += 1) {
        if (std.mem.indexOf(u8, runtime.debugPlayLogMessage(index), needle) != null) return true;
    }
    return false;
}

fn playerSmokeKey(runtime: *runtime_mod.Runtime, letter: u8, frames: usize) void {
    const code: c_int = 32 + @as(c_int, @intCast(letter - 'A'));
    runtime.keyDown(code, 0);
    _ = runtime.frame(1.0 / 60.0);
    runtime.keyUp(code, 0);
    var index: usize = 0;
    while (index < frames) : (index += 1) _ = runtime.frame(1.0 / 60.0);
}

fn runPlayerSmoke(runtime: *runtime_mod.Runtime) !void {
    try std.testing.expect(runtime.startPlayerMode());
    try std.testing.expect(runtime.isPlayerMode());
    try std.testing.expect(runtime.debugPlaying());
    _ = runtime.frame(1.0 / 60.0);
    try std.testing.expectEqual(@as(i32, 0), runtime.debugViewportX());
    try std.testing.expectEqual(@as(i32, 1280), runtime.debugViewportWidth());
    try std.testing.expectEqual(@as(i32, 800), runtime.debugViewportHeight());
    try std.testing.expect(!runtime.uiWidgetHit(8, 8));
    try std.testing.expect(playerLogContains(runtime, "wickhaven start"));
    playerSmokeKey(runtime, 'E', 20);
    try std.testing.expect(playerLogContains(runtime, "new game"));
    try std.testing.expect(playerLogContains(runtime, "entered room room.village start"));
    playerSmokeKey(runtime, 'P', 4);
    playerSmokeKey(runtime, 'Q', 4);
    try std.testing.expect(playerLogContains(runtime, "progress saved room.village start"));
    playerSmokeKey(runtime, 'E', 4);
    // A held direction key moves the player through the same script input path used by
    // keyboard hosts; no editor shortcut consumes the key.
    const right_code: c_int = 32 + @as(c_int, @intCast('D' - 'A'));
    const before_x = runtime.debugPlayEntityX("Player");
    runtime.keyDown(right_code, 0);
    var frame_index: usize = 0;
    while (frame_index < 30) : (frame_index += 1) _ = runtime.frame(1.0 / 60.0);
    runtime.keyUp(right_code, 0);
    const after_x = runtime.debugPlayEntityX("Player");
    try std.testing.expect(after_x > before_x);
    std.debug.print("PASS  standalone player mode starts, routes keyboard input, pauses, saves, and moves\n", .{});
}
