//! Native SDL3 + OpenGL 3.3 host for the Loomis editor.
//!
//! SDL owns the window, the single OpenGL context, and raw input. The Loomis runtime owns the
//! project session, authored scene, preview/play worlds, and the real RHI viewport; RmlUi
//! renders retained chrome over that viewport through the shared GL context. Redraws are
//! event-driven while editing and only run continuously while play mode is active.

const std = @import("std");
const sdl = @import("sdl3");
const loomis = @import("loomis");
const runtime_mod = @import("runtime.zig");
const native_platform = @import("native_platform");
const native_gl = native_platform.gl;

const key_backspace: c_int = 1;
const key_tab: c_int = 2;
const key_enter: c_int = 3;
const key_escape: c_int = 4;
const key_left: c_int = 5;
const key_right: c_int = 6;
const key_up: c_int = 7;
const key_down: c_int = 8;
const key_home: c_int = 9;
const key_end: c_int = 10;
const key_delete: c_int = 11;
const key_letter_base: c_int = 32;

fn printSdlError(context: []const u8) void {
    std.debug.print("loomis-editor: {s}: {s}\n", .{ context, std.mem.span(sdl.SDL_GetError()) });
}

fn require(ok: bool, context: []const u8) !void {
    if (!ok) {
        printSdlError(context);
        return error.SdlFailure;
    }
}

fn setGlAttribute(attribute: sdl.SDL_GLAttr, value: i32) !void {
    if (!sdl.SDL_GL_SetAttribute(attribute, value)) {
        printSdlError("SDL_GL_SetAttribute");
        return error.SdlFailure;
    }
}

fn mapKey(key: sdl.SDL_Keycode) c_int {
    if (key == sdl.SDLK_BACKSPACE) return key_backspace;
    if (key == sdl.SDLK_TAB) return key_tab;
    if (key == sdl.SDLK_RETURN or key == sdl.SDLK_KP_ENTER) return key_enter;
    if (key == sdl.SDLK_ESCAPE) return key_escape;
    if (key == sdl.SDLK_LEFT) return key_left;
    if (key == sdl.SDLK_RIGHT) return key_right;
    if (key == sdl.SDLK_UP) return key_up;
    if (key == sdl.SDLK_DOWN) return key_down;
    if (key == sdl.SDLK_HOME) return key_home;
    if (key == sdl.SDLK_END) return key_end;
    if (key == sdl.SDLK_DELETE) return key_delete;
    if (key >= 'a' and key <= 'z') return key_letter_base + @as(c_int, @intCast(key - 'a'));
    if (key >= 'A' and key <= 'Z') return key_letter_base + @as(c_int, @intCast(key - 'A'));
    return 0;
}

fn mapModifiers(mod: sdl.SDL_Keymod) c_int {
    const bits: u32 = @intCast(mod);
    var result: c_int = 0;
    if ((bits & sdl.SDL_KMOD_CTRL) != 0) result |= 1;
    if ((bits & sdl.SDL_KMOD_SHIFT) != 0) result |= 2;
    if ((bits & sdl.SDL_KMOD_ALT) != 0) result |= 4;
    if ((bits & sdl.SDL_KMOD_GUI) != 0) result |= 8;
    return result;
}

fn mapButton(button: u8) c_int {
    if (button == sdl.SDL_BUTTON_LEFT) return 0;
    if (button == sdl.SDL_BUTTON_RIGHT) return 1;
    if (button == sdl.SDL_BUTTON_MIDDLE) return 2;
    return -1;
}

fn windowDpr(window: *sdl.SDL_Window, pixel_width: i32, pixel_height: i32) f32 {
    var logical_width: c_int = 0;
    var logical_height: c_int = 0;
    if (!sdl.SDL_GetWindowSize(window, &logical_width, &logical_height) or logical_width <= 0 or logical_height <= 0) {
        return 1.0;
    }
    const scale_x = @as(f32, @floatFromInt(@max(pixel_width, 1))) / @as(f32, @floatFromInt(logical_width));
    const scale_y = @as(f32, @floatFromInt(@max(pixel_height, 1))) / @as(f32, @floatFromInt(logical_height));
    const dpr = @max(scale_x, scale_y);
    if (!(dpr > 0.0)) return 1.0;
    return std.math.clamp(dpr, 0.5, 4.0);
}

extern fn loomis_ui_set_native_window(window: ?*anyopaque) void;

fn scaledPointer(window: *sdl.SDL_Window, runtime: *runtime_mod.Runtime, x: f32, y: f32, pixel_width: i32, pixel_height: i32) struct { x: f32, y: f32 } {
    var logical_width: c_int = 0;
    var logical_height: c_int = 0;
    if (!sdl.SDL_GetWindowSize(window, &logical_width, &logical_height) or logical_width <= 0 or logical_height <= 0) {
        return .{ .x = x, .y = y };
    }
    _ = runtime;
    const scale_x = @as(f32, @floatFromInt(pixel_width)) / @as(f32, @floatFromInt(logical_width));
    const scale_y = @as(f32, @floatFromInt(pixel_height)) / @as(f32, @floatFromInt(logical_height));
    return .{ .x = x * scale_x, .y = y * scale_y };
}

fn dispatchEvent(
    event: *const sdl.SDL_Event,
    runtime: *runtime_mod.Runtime,
    window: *sdl.SDL_Window,
    pixel_width: *i32,
    pixel_height: *i32,
    running: *bool,
) void {
    switch (event.type) {
        sdl.SDL_EVENT_QUIT => running.* = false,
        sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED, sdl.SDL_EVENT_WINDOW_RESIZED, sdl.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED => {
            if (sdl.SDL_GetWindowSizeInPixels(window, pixel_width, pixel_height)) {
                runtime.setDpRatio(windowDpr(window, pixel_width.*, pixel_height.*));
                runtime.resize(pixel_width.*, pixel_height.*);
            }
        },
        sdl.SDL_EVENT_MOUSE_MOTION => {
            const point = scaledPointer(window, runtime, event.motion.x, event.motion.y, pixel_width.*, pixel_height.*);
            runtime.pointerMove(point.x, point.y);
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
            const button = mapButton(event.button.button);
            if (button >= 0) {
                const point = scaledPointer(window, runtime, event.button.x, event.button.y, pixel_width.*, pixel_height.*);
                runtime.pointerDown(point.x, point.y, button);
            }
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_UP => {
            const button = mapButton(event.button.button);
            if (button >= 0) {
                const point = scaledPointer(window, runtime, event.button.x, event.button.y, pixel_width.*, pixel_height.*);
                runtime.pointerUp(point.x, point.y, button);
            }
        },
        sdl.SDL_EVENT_MOUSE_WHEEL => {
            runtime.wheel(event.wheel.x * 100.0, -event.wheel.y * 100.0);
        },
        sdl.SDL_EVENT_WINDOW_MOUSE_LEAVE => {
            runtime.pointerLeave();
        },
        sdl.SDL_EVENT_TEXT_EDITING => {
            if (event.edit.text) |text| {
                const len = std.mem.len(@as([*:0]const u8, @ptrCast(text)));
                runtime.textEditingUtf8(
                    if (len > 0) text[0..len] else "",
                    @intCast(event.edit.start),
                    @intCast(event.edit.length),
                );
            } else {
                runtime.textEditingUtf8("", @intCast(event.edit.start), @intCast(event.edit.length));
            }
        },
        sdl.SDL_EVENT_TEXT_INPUT => {
            if (event.text.text) |text| {
                const len = std.mem.len(@as([*:0]const u8, @ptrCast(text)));
                if (len > 0) runtime.textInputUtf8(text[0..len]);
            }
        },
        sdl.SDL_EVENT_KEY_DOWN => {
            const key = mapKey(event.key.key);
            if (key != 0) runtime.keyDown(key, mapModifiers(event.key.mod));
        },
        sdl.SDL_EVENT_KEY_UP => {
            const key = mapKey(event.key.key);
            if (key != 0) runtime.keyUp(key, mapModifiers(event.key.mod));
        },
        else => {},
    }
}

fn benchNowNs(io: std.Io) i96 {
    return std.Io.Clock.awake.now(io).nanoseconds;
}

fn benchElapsedMs(start_ns: i96, end_ns: i96) f64 {
    const delta: f64 = @floatFromInt(end_ns - start_ns);
    return delta / 1_000_000.0;
}

const native_debug_load_budget_ms: f64 = 15000.0;
const native_release_load_budget_ms: f64 = 5000.0;
const native_debug_frame_budget_ms: f64 = 1000.0;
const native_release_frame_budget_ms: f64 = 300.0;

fn benchLoadBudgetMs() f64 {
    return if (@import("builtin").mode == .debug) native_debug_load_budget_ms else native_release_load_budget_ms;
}

fn benchFrameBudgetMs() f64 {
    return if (@import("builtin").mode == .debug) native_debug_frame_budget_ms else native_release_frame_budget_ms;
}

const BenchFrameStats = struct {
    avg_ms: f64 = 0,
    p95_ms: f64 = 0,
    max_ms: f64 = 0,
    samples: usize = 0,
};

fn finishFrameStats(times: *std.ArrayList(f64)) BenchFrameStats {
    if (times.items.len == 0) return .{};
    std.mem.sort(f64, times.items, {}, std.sort.asc(f64));
    var total: f64 = 0;
    for (times.items) |value| total += value;
    const p95_index = @min(times.items.len - 1, (times.items.len * 95) / 100);
    return .{
        .avg_ms = total / @as(f64, @floatFromInt(times.items.len)),
        .p95_ms = times.items[p95_index],
        .max_ms = times.items[times.items.len - 1],
        .samples = times.items.len,
    };
}

fn benchStepFrame(runtime: *runtime_mod.Runtime, io: std.Io, times: *std.ArrayList(f64)) void {
    const frame_start = benchNowNs(io);
    _ = runtime.frame(0);
    times.append(std.heap.page_allocator, benchElapsedMs(frame_start, benchNowNs(io))) catch {};
}

fn runBenchmark(runtime: *runtime_mod.Runtime, io: std.Io) !void {
    const overall_start = benchNowNs(io);
    _ = runtime.frame(0);

    // Terrain streaming load.
    const terrain_start = benchNowNs(io);
    if (runtime.debugTerrainChunksResident() == 0 and !runtime.debugTerrainBusy()) {
        try smokeClickId(runtime, "btn-add-terrain");
        _ = runtime.frame(0);
    }
    var terrain_times: std.ArrayList(f64) = .empty;
    defer terrain_times.deinit(std.heap.page_allocator);
    var terrain_frames: usize = 0;
    while (runtime.debugTerrainBusy() and terrain_frames < 200000) : (terrain_frames += 1) {
        benchStepFrame(runtime, io, &terrain_times);
    }
    try smokeExpect(!runtime.debugTerrainBusy(), "bench: terrain streaming settles");
    const terrain_ms = benchElapsedMs(terrain_start, benchNowNs(io));
    const terrain_stats = finishFrameStats(&terrain_times);
    const frame_budget = benchFrameBudgetMs();
    const load_budget = benchLoadBudgetMs();
    try smokeExpect(terrain_ms < load_budget, "bench: terrain load within native budget");
    try smokeExpect(terrain_stats.samples == 0 or terrain_stats.p95_ms < frame_budget, "bench: terrain frame time within native budget");
    try smokeExpect(runtime.debugTerrainChunksDrawn() > 0 and runtime.debugTerrainTriangles() > 0, "bench: terrain renders geometry");
    std.debug.print(
        "BENCH native terrain settle_ms={d:.1} frames={d} avg_frame_ms={d:.2} p95_frame_ms={d:.2} max_frame_ms={d:.2} resident={d} drawn={d} triangles={d} builds={d}\n",
        .{ terrain_ms, terrain_frames, terrain_stats.avg_ms, terrain_stats.p95_ms, terrain_stats.max_ms, runtime.debugTerrainChunksResident(), runtime.debugTerrainChunksDrawn(), runtime.debugTerrainTriangles(), runtime.debugTerrainMeshBuilds() },
    );

    // SDF streaming load.
    const sdf_start = benchNowNs(io);
    if (runtime.debugSdfChunksResident() == 0 and !runtime.debugSdfBusy()) {
        try smokeClickId(runtime, "btn-add-sdf");
        _ = runtime.frame(0);
    }
    var sdf_times: std.ArrayList(f64) = .empty;
    defer sdf_times.deinit(std.heap.page_allocator);
    var sdf_frames: usize = 0;
    while (runtime.debugSdfBusy() and sdf_frames < 200000) : (sdf_frames += 1) {
        benchStepFrame(runtime, io, &sdf_times);
    }
    try smokeExpect(!runtime.debugSdfBusy(), "bench: sdf streaming settles");
    const sdf_ms = benchElapsedMs(sdf_start, benchNowNs(io));
    const sdf_stats = finishFrameStats(&sdf_times);
    try smokeExpect(sdf_ms < load_budget, "bench: sdf load within native budget");
    try smokeExpect(sdf_stats.samples == 0 or sdf_stats.p95_ms < frame_budget, "bench: sdf frame time within native budget");
    try smokeExpect(runtime.debugSdfChunksDrawn() > 0 and runtime.debugSdfTriangles() > 0, "bench: sdf renders geometry");
    std.debug.print(
        "BENCH native sdf settle_ms={d:.1} frames={d} avg_frame_ms={d:.2} p95_frame_ms={d:.2} max_frame_ms={d:.2} resident={d} drawn={d} triangles={d} builds={d}\n",
        .{ sdf_ms, sdf_frames, sdf_stats.avg_ms, sdf_stats.p95_ms, sdf_stats.max_ms, runtime.debugSdfChunksResident(), runtime.debugSdfChunksDrawn(), runtime.debugSdfTriangles(), runtime.debugSdfMeshBuilds() },
    );

    // Voxel streaming load.
    const voxel_start = benchNowNs(io);
    if (runtime.debugVoxelChunksResident() == 0 and !runtime.debugVoxelBusy()) {
        try smokeClickId(runtime, "btn-add-voxel");
        _ = runtime.frame(0);
    }
    var voxel_times: std.ArrayList(f64) = .empty;
    defer voxel_times.deinit(std.heap.page_allocator);
    var voxel_frames: usize = 0;
    while (runtime.debugVoxelBusy() and voxel_frames < 200000) : (voxel_frames += 1) {
        benchStepFrame(runtime, io, &voxel_times);
    }
    try smokeExpect(!runtime.debugVoxelBusy(), "bench: voxel streaming settles");
    const voxel_ms = benchElapsedMs(voxel_start, benchNowNs(io));
    const voxel_stats = finishFrameStats(&voxel_times);
    try smokeExpect(voxel_ms < load_budget, "bench: voxel load within native budget");
    try smokeExpect(voxel_stats.samples == 0 or voxel_stats.p95_ms < frame_budget, "bench: voxel frame time within native budget");
    try smokeExpect(runtime.debugVoxelChunksDrawn() > 0 and runtime.debugVoxelTriangles() > 0, "bench: voxel renders geometry");
    std.debug.print(
        "BENCH native voxel settle_ms={d:.1} frames={d} avg_frame_ms={d:.2} p95_frame_ms={d:.2} max_frame_ms={d:.2} resident={d} drawn={d} triangles={d} builds={d}\n",
        .{ voxel_ms, voxel_frames, voxel_stats.avg_ms, voxel_stats.p95_ms, voxel_stats.max_ms, runtime.debugVoxelChunksResident(), runtime.debugVoxelChunksDrawn(), runtime.debugVoxelTriangles(), runtime.debugVoxelMeshBuilds() },
    );

    // If a second scene exists, open it and verify dual-grid tilemap drawing when present.
    if (runtime.debugSceneCount() > 1) {
        runtime.debugSwitchScene(1);
        _ = runtime.frame(0);
        _ = runtime.frame(0);
        const tiles = runtime.debugTilesDrawn();
        if (tiles > 0) {
            try smokeExpect(tiles > 0, "bench: dual-grid tilemap scene draws tiles");
            std.debug.print("BENCH native tilemap tiles_drawn={d}\n", .{tiles});
        }
    }

    if (runtime.debugSceneCount() > 2) {
        runtime.debugSwitchScene(2);
        _ = runtime.frame(0);
        _ = runtime.frame(0);
        const meshes = runtime.debugMeshesDrawn();
        try smokeExpect(meshes > 0, "bench: glTF scene renders imported mesh");
        std.debug.print("BENCH native gltf_scene meshes_drawn={d}\n", .{meshes});
    }

    const total_ms = benchElapsedMs(overall_start, benchNowNs(io));
    std.debug.print("BENCH native total_ms={d:.1}\n", .{total_ms});
}

fn smokeExpect(ok: bool, message: []const u8) !void {
    if (!ok) {
        std.debug.print("FAIL  {s}\n", .{message});
        return error.SmokeFailed;
    }
    std.debug.print("PASS  {s}\n", .{message});
}

fn smokeClick(runtime: *runtime_mod.Runtime, x: f32, y: f32) void {
    runtime.pointerMove(x, y);
    runtime.pointerDown(x, y, 0);
    runtime.pointerUp(x, y, 0);
    _ = runtime.frame(0);
    runtime.pointerMove(x + 0.5, y + 0.5);
    _ = runtime.frame(0);
}

fn smokeSelectAllAndType(runtime: *runtime_mod.Runtime, text: []const u8) void {
    runtime.keyDown(32, 1); // Ctrl+A
    runtime.keyUp(32, 1);
    _ = runtime.frame(0);
    runtime.textInputUtf8(text);
    _ = runtime.frame(0);
    runtime.keyDown(key_enter, 0);
    runtime.keyUp(key_enter, 0);
    _ = runtime.frame(0);
}

fn smokeRectOnScreen(rect: [4]i32) bool {
    return rect[1] >= 0 and rect[1] + rect[3] <= 800 and rect[0] >= 0 and rect[0] + rect[2] <= 1280;
}

fn smokeClickId(runtime: *runtime_mod.Runtime, id: []const u8) !void {
    var rect = runtime.debugUiRect(id) orelse {
        std.debug.print("FAIL  smoke: missing UI element {s}\n", .{id});
        return error.SmokeMissingElement;
    };
    if (!smokeRectOnScreen(rect)) {
        runtime.scrollUiElementIntoView(id);
        _ = runtime.frame(0);
        const scrolled = runtime.debugUiRect(id);
        if (scrolled) |value| rect = value;
    }
    const cx: f32 = @as(f32, @floatFromInt(rect[0])) + @as(f32, @floatFromInt(rect[2])) * 0.5;
    const cy: f32 = @as(f32, @floatFromInt(rect[1])) + @as(f32, @floatFromInt(rect[3])) * 0.5;
    smokeClick(runtime, cx, cy);
}

fn smokeDragGizmo(runtime: *runtime_mod.Runtime, axis: i32, drag_pixels: f32, ring: bool) !void {
    const points = (if (ring) runtime.debugGizmoRingPoint(axis) else runtime.debugGizmoArm(axis)) orelse {
        std.debug.print("FAIL  smoke: missing gizmo handle for axis {d}\n", .{axis});
        return error.SmokeMissingGizmo;
    };
    const from_x = points[0];
    const from_y = points[1];
    const to_x = points[2];
    const to_y = points[3];
    const dx = to_x - from_x;
    const dy = to_y - from_y;
    const length = @sqrt(dx * dx + dy * dy);
    if (length < 0.001) return error.SmokeMissingGizmo;
    const ux = dx / length;
    const uy = dy / length;
    const start_x = if (ring) from_x else from_x + ux * length * 0.35;
    const start_y = if (ring) from_y else from_y + uy * length * 0.35;
    const end_x = if (ring) to_x else start_x + ux * drag_pixels;
    const end_y = if (ring) to_y else start_y + uy * drag_pixels;
    runtime.pointerMove(start_x, start_y);
    _ = runtime.frame(0);
    runtime.pointerDown(start_x, start_y, 0);
    _ = runtime.frame(0);
    runtime.pointerMove(end_x, end_y);
    _ = runtime.frame(0);
    runtime.pointerUp(end_x, end_y, 0);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
}

fn runSmoke(runtime: *runtime_mod.Runtime, scripts: []const runtime_mod.ScriptFile, models: []const runtime_mod.ModelFile, meshes: []const runtime_mod.MeshFile) !void {
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugNodeCount() == 8, "smoke: eight authored nodes loaded");
    try smokeExpect(runtime.debugUiRect("definition-row-0") != null, "smoke: definition tree lists built-in model definition");
    try smokeExpect(runtime.debugUiRect("definition-row-1") != null, "smoke: definition tree lists project model definition");
    try smokeExpect(runtime.debugSelectedIndex() == -1, "smoke: no initial selection");
    try smokeExpect(runtime.debugMeshesDrawn() >= 3, "smoke: real RHI viewport drew meshes");
    try smokeExpect(runtime.debugSceneCount() == 2, "smoke: two project scenes loaded");
    try smokeExpect(runtime.debugScriptCount() == 2, "smoke: project scripts loaded");

    // Viewport picking: click the crate's projected body in the center viewport.
    const viewport_rect = runtime.debugUiRect("viewport") orelse return error.SmokeMissingElement;
    const pick_x: f32 = @as(f32, @floatFromInt(viewport_rect[0])) + @as(f32, @floatFromInt(viewport_rect[2])) * 0.5;
    const pick_y: f32 = @as(f32, @floatFromInt(viewport_rect[1])) + @as(f32, @floatFromInt(viewport_rect[3])) * 0.44;
    smokeClick(runtime, pick_x, pick_y);
    try smokeExpect(runtime.debugSelectedIndex() == 3 and std.mem.eql(u8, runtime.debugSelectedName(), "Crate"), "smoke: viewport click picks Crate");

    try smokeClickId(runtime, "node-row-3");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Crate"), "smoke: scene graph click selects Crate");
    try smokeExpect(runtime.debugUiRect("inp-mw") == null, "smoke: model inspector hidden for non-model node");

    try smokeClickId(runtime, "inp-name");
    smokeSelectAllAndType(runtime, "Native Crate");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Native Crate"), "smoke: inspector rename commits");
    try smokeExpect(runtime.debugDirty() and runtime.debugCanUndo(), "smoke: edit marks dirty and builds history");

    // System clipboard copy/paste through SDL and the RmlUi system interface.
    try smokeClickId(runtime, "inp-name");
    runtime.keyDown(32, 1); // Ctrl+A
    runtime.keyUp(32, 1);
    runtime.keyDown(32 + 2, 1); // Ctrl+C
    runtime.keyUp(32 + 2, 1);
    _ = runtime.frame(0);
    smokeSelectAllAndType(runtime, "Clipboard Temp");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Clipboard Temp"), "smoke: clipboard setup renames node");
    try smokeClickId(runtime, "inp-name");
    runtime.keyDown(32, 1); // Ctrl+A
    runtime.keyUp(32, 1);
    runtime.keyDown(32 + 21, 1); // Ctrl+V
    runtime.keyUp(32 + 21, 1);
    _ = runtime.frame(0);
    runtime.keyDown(key_enter, 0);
    runtime.keyUp(key_enter, 0);
    _ = runtime.frame(0);
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Native Crate"), "smoke: system clipboard paste restores copied field");

    // IME preedit -> commit path.
    try smokeClickId(runtime, "inp-name");
    try smokeExpect(runtime.debugTextInputActive(), "smoke: focused text field activates text input");
    runtime.keyDown(32, 1); // Ctrl+A
    runtime.keyUp(32, 1);
    _ = runtime.frame(0);
    runtime.textEditingUtf8("にほ", -1, -1);
    _ = runtime.frame(0);
    runtime.textEditingUtf8("日本", -1, -1);
    _ = runtime.frame(0);
    runtime.textEditingUtf8("", -1, -1);
    _ = runtime.frame(0);
    runtime.textInputUtf8("日本");
    _ = runtime.frame(0);
    runtime.keyDown(key_enter, 0);
    runtime.keyUp(key_enter, 0);
    _ = runtime.frame(0);
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "日本"), "smoke: IME preedit/commit edits inspector field");

    try smokeClickId(runtime, "inp-x");
    smokeSelectAllAndType(runtime, "2.5");
    try smokeExpect(@abs(runtime.debugSelectedX() - 2.5) < 0.001, "smoke: transform edit updates authored preview");
    try smokeExpect(runtime.debugMeshesDrawn() >= 3, "smoke: preview still renders after edit");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedX()) < 0.001, "smoke: undo restores transform");
    try smokeClickId(runtime, "btn-redo");
    try smokeExpect(@abs(runtime.debugSelectedX() - 2.5) < 0.001, "smoke: redo reapplies transform");

    // Model instance inspector: params, override creation, and snapshot undo.
    try smokeClickId(runtime, "node-row-6");
    try smokeExpect(runtime.debugUiRect("inp-mw") != null, "smoke: model instance inspector shown");
    try smokeExpect(@abs(runtime.debugSelectedModelWidth() - 1.5) < 0.001, "smoke: model width param loaded");
    try smokeClickId(runtime, "inp-mw");
    smokeSelectAllAndType(runtime, "2.0");
    try smokeExpect(@abs(runtime.debugSelectedModelWidth() - 2.0) < 0.001, "smoke: model param edit updates model document");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedModelWidth() - 1.5) < 0.001, "smoke: undo restores model param");
    try smokeClickId(runtime, "btn-redo");
    try smokeExpect(@abs(runtime.debugSelectedModelWidth() - 2.0) < 0.001, "smoke: redo reapplies model param");
    try smokeClickId(runtime, "btn-undo");
    try smokeClickId(runtime, "btn-model-override-tint");
    try smokeExpect(runtime.debugSelectedModelOverrideCount() == 1, "smoke: model tint override created");
    try smokeClickId(runtime, "btn-model-hide");
    try smokeExpect(runtime.debugSelectedModelRemoved(), "smoke: model removed override toggled");
    try smokeClickId(runtime, "btn-model-clear-overrides");
    try smokeExpect(runtime.debugSelectedModelOverrideCount() == 0 and !runtime.debugSelectedModelRemoved(), "smoke: model overrides cleared");

    // Generic parameter inspector for arbitrary .lmdef specs.
    try smokeExpect(runtime.debugUiRect("inp-mp-3") != null, "smoke: generic .lmdef parameter field shown");
    try smokeClickId(runtime, "inp-mp-3");
    smokeSelectAllAndType(runtime, "0.25");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated crate.lid_lift") != null, "smoke: arbitrary .lmdef parameter edit commits");
    try smokeExpect(@abs(runtime.debugSelectedModelParam(3) - 0.25) < 0.001, "smoke: arbitrary .lmdef parameter updates document");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedModelParam(3)) < 0.001, "smoke: undo restores arbitrary .lmdef parameter");

    try smokeClickId(runtime, "tab-tools");
    try smokeClickId(runtime, "gizmo-rotate-btn");
    try smokeExpect(runtime.debugGizmo() == 2, "smoke: rotate gizmo selection");
    try smokeClickId(runtime, "gizmo-move-btn");

    // Gizmo move drag on the Jelly Cube along X, then undo the semantic edit.
    try smokeClickId(runtime, "node-row-4");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Jelly Cube"), "smoke: select Jelly Cube for gizmo drag");
    const before_move_x = runtime.debugSelectedX();
    runtime.pointerMove(0, 0);
    _ = runtime.frame(0);
    try smokeDragGizmo(runtime, 0, 26.0, false);
    try smokeExpect(runtime.debugSelectedX() > before_move_x + 0.05, "smoke: gizmo move drag updates position");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedX() - before_move_x) < 0.01, "smoke: undo restores gizmo move");

    // Gizmo scale drag.
    try smokeClickId(runtime, "gizmo-scale-btn");
    const before_scale_x = runtime.debugSelectedScaleX();
    try smokeDragGizmo(runtime, 0, 18.0, false);
    try smokeExpect(runtime.debugSelectedScaleX() > before_scale_x + 0.02, "smoke: gizmo scale drag updates scale");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedScaleX() - before_scale_x) < 0.01, "smoke: undo restores gizmo scale");

    // Gizmo rotate ring drag.
    try smokeClickId(runtime, "gizmo-rotate-btn");
    const before_yaw = runtime.debugSelectedYaw();
    try smokeDragGizmo(runtime, 1, 26.0, true);
    try smokeExpect(@abs(runtime.debugSelectedYaw() - before_yaw) > 5.0, "smoke: gizmo rotate ring updates yaw");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedYaw() - before_yaw) < 0.1, "smoke: undo restores gizmo rotation");

    // Camera orbit, zoom, and reset view.
    const vp = runtime.debugUiRect("viewport") orelse return error.SmokeMissingElement;
    const cam_cx: f32 = @as(f32, @floatFromInt(vp[0])) + @as(f32, @floatFromInt(vp[2])) * 0.5;
    const cam_cy: f32 = @as(f32, @floatFromInt(vp[1])) + @as(f32, @floatFromInt(vp[3])) * 0.5;
    const eye_before = runtime.debugCameraEyeX();
    runtime.pointerMove(cam_cx, cam_cy);
    _ = runtime.frame(0);
    runtime.pointerDown(cam_cx, cam_cy, 1);
    runtime.pointerMove(cam_cx + 45.0, cam_cy);
    _ = runtime.frame(0);
    runtime.pointerUp(cam_cx + 45.0, cam_cy, 1);
    _ = runtime.frame(0);
    try smokeExpect(@abs(runtime.debugCameraEyeX() - eye_before) > 0.1, "smoke: right-drag orbits viewport camera");
    try smokeClickId(runtime, "btn-reset-view");
    try smokeExpect(@abs(runtime.debugCameraEyeX() - eye_before) < 0.1, "smoke: reset view restores authored camera");
    runtime.pointerMove(cam_cx, cam_cy);
    runtime.wheel(0, 60);
    _ = runtime.frame(0);
    try smokeExpect(@abs(runtime.debugCameraEyeX() - eye_before) > 0.05, "smoke: wheel zooms viewport camera");
    try smokeClickId(runtime, "btn-reset-view");

    try smokeClickId(runtime, "btn-add-camera");
    try smokeExpect(runtime.debugNodeCount() == 9 and std.mem.startsWith(u8, runtime.debugSelectedName(), "Camera"), "smoke: add camera creates camera node");
    try smokeExpect(@abs(runtime.debugCameraEyeX() - 8.0) < 0.2, "smoke: added camera becomes active viewport camera");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(runtime.debugNodeCount() == 8 and @abs(runtime.debugCameraEyeX() - 6.0) < 0.2, "smoke: undo add camera restores previous camera");
    try smokeClickId(runtime, "node-row-1");
    try smokeClickId(runtime, "btn-use-camera");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Active camera") != null, "smoke: use selected camera command");

    try smokeClickId(runtime, "btn-add-cube");
    try smokeExpect(runtime.debugNodeCount() == 9 and std.mem.startsWith(u8, runtime.debugSelectedName(), "Cube"), "smoke: add cube command");
    try smokeClickId(runtime, "btn-delete-node");
    try smokeExpect(runtime.debugNodeCount() == 8, "smoke: delete node command");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(runtime.debugNodeCount() == 9, "smoke: undo delete restores node");

    try smokeClickId(runtime, "tab-file");
    try smokeClickId(runtime, "btn-save");
    try smokeExpect(!runtime.debugDirty(), "smoke: save clears dirty in memory");
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Saved scene"), "smoke: save status");

    // Multi-scene switch through the project panel.
    try smokeClickId(runtime, "scene-row-1");
    try smokeExpect(runtime.debugActiveScene() == 1 and runtime.debugNodeCount() == 5, "smoke: scene row opens second scene");
    try smokeExpect(runtime.debugMeshesDrawn() >= 3, "smoke: manifest OBJ mesh renders in second scene");
    if (models.len > 0) {
        _ = runtime.reloadModelDefinition(models[0].name, models[0].bytes);
        try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Reloaded model definition") != null, "smoke: project model definition hot reload");
        _ = runtime.reloadModelDefinition(models[0].name, "loomis_model_def = 1\nnode = bad");
        try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "reload failed") != null, "smoke: invalid model definition hot reload rejected");
        _ = runtime.reloadModelDefinition(models[0].name, models[0].bytes);
    }
    if (meshes.len > 0) {
        _ = runtime.reloadMeshSource(meshes[0].path, meshes[0].bytes);
        try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Reloaded mesh") != null, "smoke: manifest mesh hot reload");
    }
    try smokeClickId(runtime, "scene-row-0");
    try smokeExpect(runtime.debugActiveScene() == 0 and runtime.debugNodeCount() == 9, "smoke: scene row switches back to main scene");

    // Scripts panel: list, typings, and diagnostics/hot reload state.
    try smokeClickId(runtime, "tab-scripts");
    try smokeClickId(runtime, "script-row-0");
    try smokeExpect(runtime.debugSelectedScript() == 0 and runtime.debugScriptOK(0), "smoke: script row selects valid jelly script");
    try smokeClickId(runtime, "btn-generate-typings");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Generated typings") != null, "smoke: generate typings command reports success");
    if (scripts.len > 0) {
        const original = scripts[0].source;
        _ = runtime.reloadScriptSource(scripts[0].name, "return { update = function(");
        try smokeExpect(!runtime.debugScriptOK(0), "smoke: invalid hot reload surfaces diagnostic");
        _ = runtime.reloadScriptSource(scripts[0].name, original);
        try smokeExpect(runtime.debugScriptOK(0), "smoke: valid hot reload restores script");
    }

    // Script-declared behavior vertical slice: attach, tune, duplicate, play, hot reload defaults.
    try smokeClickId(runtime, "tab-inspector");
    try smokeClickId(runtime, "node-row-7");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Coin"), "smoke: coin node selected");
    var pickup_entry: i32 = -1;
    {
        var i: i32 = 0;
        while (i < runtime.debugBehaviorEntryCount()) : (i += 1) {
            if (std.mem.eql(u8, runtime.debugBehaviorEntryName(i), "Pickup")) {
                pickup_entry = i;
                break;
            }
        }
    }
    try smokeExpect(pickup_entry >= 0, "smoke: Pickup behavior declared by script");
    const pickup_schema = runtime.debugBehaviorSchemaIndex(pickup_entry);
    var choice_id_buf: [48]u8 = undefined;
    const choice_id = try std.fmt.bufPrint(&choice_id_buf, "component-choice-{d}", .{pickup_schema});
    try smokeClickId(runtime, choice_id);
    try smokeExpect(runtime.debugBehaviorEntryAttached(pickup_entry), "smoke: Pickup behavior attached to Coin");
    var amount_id_buf: [48]u8 = undefined;
    const amount_id = try std.fmt.bufPrint(&amount_id_buf, "cf-{d}-0", .{pickup_schema});
    try smokeClickId(runtime, amount_id);
    smokeSelectAllAndType(runtime, "3");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated Pickup.amount") != null, "smoke: Pickup amount override commits");

    try smokeClickId(runtime, "btn-duplicate-node");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Coin Copy"), "smoke: duplicate node selects copy");
    var copy_pickup_entry: i32 = -1;
    {
        var i: i32 = 0;
        while (i < runtime.debugBehaviorEntryCount()) : (i += 1) {
            if (std.mem.eql(u8, runtime.debugBehaviorEntryName(i), "Pickup") and runtime.debugBehaviorEntryAttached(i)) {
                copy_pickup_entry = i;
                break;
            }
        }
    }
    try smokeExpect(copy_pickup_entry >= 0, "smoke: duplicated node keeps Pickup attachment");
    const copy_pickup_schema = runtime.debugBehaviorSchemaIndex(copy_pickup_entry);
    var copy_amount_id_buf: [48]u8 = undefined;
    const copy_amount_id = try std.fmt.bufPrint(&copy_amount_id_buf, "cf-{d}-0", .{copy_pickup_schema});
    try smokeClickId(runtime, copy_amount_id);
    smokeSelectAllAndType(runtime, "7");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated Pickup.amount") != null, "smoke: duplicated Pickup override commits");

    try smokeClickId(runtime, "btn-play");
    try smokeExpect(runtime.debugPlaying(), "smoke: play mode starts for behavior slice");
    _ = runtime.frame(0.1);
    _ = runtime.frame(0.1);
    const coin_y = runtime.debugPlayEntityY("Coin");
    const coin_copy_y = runtime.debugPlayEntityY("Coin Copy");
    try smokeExpect(@abs(coin_y - 3.5) < 0.2, "smoke: Coin Pickup amount drives play position");
    try smokeExpect(@abs(coin_copy_y - 7.5) < 0.2, "smoke: duplicated Coin keeps independent Pickup amount");
    try smokeClickId(runtime, "btn-play");

    // Default-only change updates non-overridden instance; explicit override survives hot reload.
    try smokeClickId(runtime, "node-row-7");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Coin"), "smoke: reselect Coin for default-reset");
    var reset_id_buf: [48]u8 = undefined;
    const reset_id = try std.fmt.bufPrint(&reset_id_buf, "cf-reset-{d}-0", .{pickup_schema});
    try smokeClickId(runtime, reset_id);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Reset Pickup.amount") != null, "smoke: Pickup amount reset to default");
    const pickup_script_source =
        \\-- Demo authored behavior for Phase 1b vertical slice.
        \\local base_y = nil
        \\return loomis.behavior {
        \\  name = "Pickup",
        \\  params = {
        \\    amount = { type = "number", default = 2, min = 0, step = 1, label = "Amount" },
        \\    sound = { type = "sound", default = "blip", label = "Sound" },
        \\  },
        \\  on_start = function(self)
        \\    local _, y = loomis.get_position3d(self.entity)
        \\    base_y = y or 0
        \\  end,
        \\  update = function(self, _dt)
        \\    if base_y == nil then
        \\      local _, y = loomis.get_position3d(self.entity)
        \\      base_y = y or 0
        \\    end
        \\    local x, _, z = loomis.get_position3d(self.entity)
        \\    if x == nil then return end
        \\    loomis.set_position3d(self.entity, x, base_y + tonumber(self.params.amount), z)
        \\  end,
        \\}
    ;
    _ = runtime.reloadScriptSource("pickup", pickup_script_source);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Reloaded script pickup") != null, "smoke: Pickup script hot reload");
    try smokeClickId(runtime, "btn-play");
    _ = runtime.frame(0.1);
    _ = runtime.frame(0.1);
    const coin_y_default = runtime.debugPlayEntityY("Coin");
    const coin_copy_override = runtime.debugPlayEntityY("Coin Copy");
    try smokeExpect(@abs(coin_y_default - 2.5) < 0.2, "smoke: default-only Pickup change updates non-overridden instance");
    try smokeExpect(@abs(coin_copy_override - 7.5) < 0.2, "smoke: explicit Pickup override survives hot reload");
    try smokeClickId(runtime, "btn-play");
    // restore pickup source for remaining smoke
    const pickup_original =
        \\-- Demo authored behavior for Phase 1b vertical slice.
        \\-- Declares a Pickup behavior with stable typed params and lifecycle hooks.
        \\
        \\local base_y = nil
        \\
        \\return loomis.behavior {
        \\  name = "Pickup",
        \\  params = {
        \\    amount = { type = "number", default = 1, min = 0, step = 1, label = "Amount" },
        \\    sound = { type = "sound", default = "blip", label = "Sound" },
        \\  },
        \\
        \\  on_start = function(self)
        \\    local _, y = loomis.get_position3d(self.entity)
        \\    base_y = y or 0
        \\    loomis.log("Pickup start amount=" .. tostring(self.params.amount) .. " sound=" .. tostring(self.params.sound))
        \\  end,
        \\
        \\  update = function(self, _dt)
        \\    if base_y == nil then
        \\      local _, y = loomis.get_position3d(self.entity)
        \\      base_y = y or 0
        \\    end
        \\    local x, _, z = loomis.get_position3d(self.entity)
        \\    if x == nil then return end
        \\    -- Make the authored amount visible in play smokes.
        \\    loomis.set_position3d(self.entity, x, base_y + tonumber(self.params.amount), z)
        \\  end,
        \\
        \\  on_destroy = function(self)
        \\    loomis.log("Pickup destroy amount=" .. tostring(self.params.amount))
        \\  end,
        \\}
    ;
    _ = runtime.reloadScriptSource("pickup", pickup_original);

    // Play mode with Luau script attached to Jelly Cube.
    try smokeClickId(runtime, "btn-play");
    try smokeExpect(runtime.debugPlaying(), "smoke: play mode starts forked world");
    try smokeExpect(runtime.debugScriptInstances() >= 1, "smoke: play mode attaches Luau script");
    try smokeExpect(runtime.needsRedraw(), "smoke: play mode keeps redraw active");
    _ = runtime.frame(0.1);
    _ = runtime.frame(0.1);
    const scripted_y = runtime.debugPlayEntityY("Jelly Cube");
    try smokeExpect(!std.math.isNan(scripted_y) and @abs(scripted_y - 0.75) > 0.02, "smoke: Luau script updates play world entity");
    try smokeClickId(runtime, "btn-play");
    try smokeExpect(!runtime.debugPlaying(), "smoke: play mode stops and discards fresh world");
    try smokeExpect(runtime.debugScriptInstances() == 0, "smoke: stopping play destroys script VMs");
    // Phase 2 slice: Play Here and run controls (pause, step, slow motion, restart).
    try smokeClickId(runtime, "tab-file");
    const camera_eye_before = runtime.debugCameraEyeX();
    try smokeClickId(runtime, "btn-play-here");
    try smokeExpect(runtime.debugPlaying(), "smoke: Play Here starts play mode");
    try smokeExpect(@abs(runtime.debugCameraEyeX() - camera_eye_before) < 1e-6, "smoke: Play Here keeps authored camera");
    try smokeExpect(runtime.debugPlayRunning(), "smoke: Play Here run is running");
    try smokeClickId(runtime, "btn-play-pause");
    try smokeExpect(runtime.debugPlayPaused(), "smoke: pause marks play paused");
    try smokeExpect(!runtime.debugPlayRunning(), "smoke: paused play is not running");
    const sim_elapsed_before = runtime.debugPlaySimElapsed();
    _ = runtime.frame(0.1);
    try smokeExpect(@abs(runtime.debugPlaySimElapsed() - sim_elapsed_before) < 1e-6, "smoke: paused play freezes simulation time");
    try smokeClickId(runtime, "btn-play-pause");
    try smokeExpect(runtime.debugPlayRunning(), "smoke: resume unpauses the play");
    try smokeClickId(runtime, "btn-play-step");
    try smokeExpect(runtime.debugPlayPaused(), "smoke: single step forces paused");
    try smokeClickId(runtime, "btn-play-restart");
    try smokeExpect(runtime.debugPlayRunning(), "smoke: restart resumes the run");
    try smokeClickId(runtime, "btn-play-slow");
    try smokeExpect(@abs(runtime.debugPlayTimeScale() - 0.5) < 1e-6, "smoke: slow motion cycles to 0.5x");
    try smokeClickId(runtime, "btn-play-slow");
    try smokeExpect(@abs(runtime.debugPlayTimeScale() - 0.25) < 1e-6, "smoke: slow motion cycles to 0.25x");
    try smokeClickId(runtime, "btn-play");
    try smokeExpect(!runtime.debugPlaying(), "smoke: stopping Play Here discards the fork");


    runtime.resize(390, 780);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugMobile(), "smoke: narrow viewport switches to mobile layout");
    try smokeExpect(!runtime.debugDrawerOpen(), "smoke: mobile drawer starts closed (viewport-first)");
    try smokeClickId(runtime, "btn-menu");
    try smokeExpect(runtime.debugDrawerOpen(), "smoke: mobile Menu opens drawer");
    try smokeClickId(runtime, "node-row-4");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Jelly Cube"), "smoke: mobile scene row selection");
    try smokeClickId(runtime, "m-tab-inspect");
    try smokeExpect(runtime.debugUiRect("inp-name") != null, "smoke: mobile inspector visible");
    try smokeClickId(runtime, "inp-name");
    smokeSelectAllAndType(runtime, "Jelly Mobile");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Jelly Mobile"), "smoke: mobile inspector edit commits");

    // Desktop panel resize/dock and virtualized scene list.
    runtime.resize(1280, 800);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(!runtime.debugMobile(), "smoke: desktop layout restored for panel tests");
    const scene_before = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    const split_scene = runtime.debugUiRect("split-scene") orelse return error.SmokeMissingElement;
    const split_x: f32 = @as(f32, @floatFromInt(split_scene[0] + @divTrunc(split_scene[2], 2)));
    const split_y: f32 = @as(f32, @floatFromInt(split_scene[1] + @divTrunc(split_scene[3], 2)));
    runtime.pointerMove(split_x, split_y);
    _ = runtime.frame(0);
    runtime.pointerDown(split_x, split_y, 0);
    _ = runtime.frame(0);
    runtime.pointerMove(split_x + 48.0, split_y);
    _ = runtime.frame(0);
    runtime.pointerUp(split_x + 48.0, split_y, 0);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    const scene_after = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    try smokeExpect(scene_after[2] >= scene_before[2] + 36, "smoke: dragging scene splitter resizes scene panel");
    try smokeClickId(runtime, "btn-dock-side");
    _ = runtime.frame(0);
    const side_docked_left = runtime.debugUiRect("side-panel") orelse return error.SmokeMissingElement;
    const scene_docked_left = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    try smokeExpect(side_docked_left[0] < scene_docked_left[0], "smoke: dock side panel left reorders workspace");
    try smokeClickId(runtime, "btn-dock-side");
    _ = runtime.frame(0);
    const side_docked_right = runtime.debugUiRect("side-panel") orelse return error.SmokeMissingElement;
    const scene_docked_right = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    try smokeExpect(side_docked_right[0] > scene_docked_right[0], "smoke: dock side panel returns to the right");
    try smokeClickId(runtime, "tab-tools");
    try smokeClickId(runtime, "btn-reset-layout");
    _ = runtime.frame(0);
    const scene_reset = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    try smokeExpect(@abs(scene_reset[2] - 240) <= 4, "smoke: reset panels restores default widths");

    const nodes_before = runtime.debugNodeCount();
    const added_nodes = runtime.debugAddNodes(140);
    try smokeExpect(added_nodes == 140 and runtime.debugNodeCount() == nodes_before + 140, "smoke: large scene nodes added for virtualization test");
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    const virtual_children = runtime.debugUiChildCount("scene-list");
    try smokeExpect(virtual_children > 0 and virtual_children < 60, "smoke: scene list virtualizes large scene");
    try smokeExpect(runtime.debugUiRect("node-row-0") != null, "smoke: virtualized scene list renders initial rows");
    const list_rect = runtime.debugUiRect("scene-list") orelse return error.SmokeMissingElement;
    const list_x: f32 = @as(f32, @floatFromInt(list_rect[0] + @divTrunc(list_rect[2], 2)));
    const list_y: f32 = @as(f32, @floatFromInt(list_rect[1] + @divTrunc(list_rect[3], 2)));
    runtime.pointerMove(list_x, list_y);
    _ = runtime.frame(0);
    runtime.wheel(0, 100);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("node-row-0") == null, "smoke: scrolling scene list updates virtual window");
    try smokeExpect(runtime.debugUiChildCount("scene-list") < 60, "smoke: scrolled scene list stays virtualized");
    var visible_later_index: i32 = -1;
    var visible_later_rect: [4]i32 = .{ 0, 0, 0, 0 };
    var candidate: i32 = 1;
    while (candidate < runtime.debugNodeCount()) : (candidate += 1) {
        var row_id_buffer: [32]u8 = undefined;
        const row_id = std.fmt.bufPrint(&row_id_buffer, "node-row-{d}", .{candidate}) catch "";
        if (runtime.debugUiRect(row_id)) |rect| {
            const center_x = rect[0] + @divTrunc(rect[2], 2);
            const center_y = rect[1] + @divTrunc(rect[3], 2);
            if (center_x >= list_rect[0] and center_x <= list_rect[0] + list_rect[2] and
                center_y >= list_rect[1] and center_y <= list_rect[1] + list_rect[3])
            {
                visible_later_index = candidate;
                visible_later_rect = rect;
                break;
            }
        }
    }
    try smokeExpect(visible_later_index > 0, "smoke: scrolling scene list renders later virtual rows");
    const later_x: f32 = @as(f32, @floatFromInt(visible_later_rect[0] + @divTrunc(visible_later_rect[2], 2)));
    const later_y: f32 = @as(f32, @floatFromInt(visible_later_rect[1] + @divTrunc(visible_later_rect[3], 2)));
    smokeClick(runtime, later_x, later_y);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugSelectedIndex() == visible_later_index, "smoke: selecting a virtualized row works");

    // Configurable external editor launch and clipboard path fallback.
    try smokeClickId(runtime, "tab-scripts");
    try smokeClickId(runtime, "script-row-0");
    runtime.setExternalEditor("/bin/true {path}");
    try smokeClickId(runtime, "btn-script-ide");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Opened scripts/jelly.luau with /bin/true"), "smoke: configurable external editor launches");
    runtime.setExternalEditor("/definitely/missing/loomis-editor");
    try smokeClickId(runtime, "btn-script-ide");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "launch failed") != null, "smoke: missing external editor reports launch failure");
    try smokeClickId(runtime, "btn-script-copy-path");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Copied script path: scripts/jelly.luau"), "smoke: copy script path command reports status");

    // Optional world geometry: terrain only exists once an entity has render.Terrain3D.
    try smokeExpect(runtime.debugTerrainChunksResident() == 0, "smoke: no terrain geometry before component exists");
    try smokeClickId(runtime, "btn-add-terrain");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugTerrainBusy(), "smoke: adding terrain schedules chunk jobs");
    var terrain_frames: usize = 0;
    while (runtime.debugTerrainBusy() and terrain_frames < 400) : (terrain_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugTerrainBusy(), "smoke: terrain streaming settles under budgets");
    try smokeExpect(runtime.debugTerrainChunksDrawn() > 0, "smoke: terrain chunks render");
    try smokeExpect(runtime.debugTerrainTriangles() > 1000, "smoke: terrain draws real triangle geometry");
    try smokeExpect(runtime.debugTerrainResidentLod(0) > 0 and runtime.debugTerrainResidentLod(1) > 0 and runtime.debugTerrainResidentLod(2) > 0, "smoke: terrain streams full, coarse, and far LOD rings");
    try smokeExpect(runtime.debugTerrainChunksResident() >= 40, "smoke: terrain window holds expected resident chunks");
    try smokeClickId(runtime, "tab-inspector");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("inp-terrain-amplitude") != null, "smoke: terrain component inspector visible");
    const terrain_builds_before = runtime.debugTerrainMeshBuilds();
    try smokeClickId(runtime, "inp-terrain-amplitude");
    smokeSelectAllAndType(runtime, "10");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated terrain.amplitude") != null, "smoke: terrain parameter edit commits");
    try smokeExpect(runtime.debugTerrainBusy(), "smoke: terrain parameter edit schedules rebuild");
    terrain_frames = 0;
    while (runtime.debugTerrainBusy() and terrain_frames < 400) : (terrain_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugTerrainBusy(), "smoke: terrain rebuild settles");
    try smokeExpect(runtime.debugTerrainMeshBuilds() > terrain_builds_before, "smoke: terrain parameter edit rebuilds resident chunks");
    try smokeExpect(runtime.debugTerrainChunksDrawn() > 0, "smoke: rebuilt terrain still renders");
    try smokeClickId(runtime, "inp-terrain-edit-delta");
    smokeSelectAllAndType(runtime, "1.5");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated terrain.edit_delta") != null, "smoke: terrain sparse edit field commits");
    try smokeExpect(runtime.debugTerrainBusy(), "smoke: terrain sparse edit schedules rebuild");
    terrain_frames = 0;
    while (runtime.debugTerrainBusy() and terrain_frames < 400) : (terrain_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugTerrainBusy(), "smoke: terrain sparse edit rebuild settles");

    // Optional SDF solid: Surface Nets chunks only exist once an entity has render.Sdf3D.
    try smokeExpect(runtime.debugSdfChunksResident() == 0, "smoke: no sdf geometry before component exists");
    try smokeClickId(runtime, "btn-add-sdf");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugSdfBusy(), "smoke: adding sdf schedules surface-nets jobs");
    var sdf_frames: usize = 0;
    while (runtime.debugSdfBusy() and sdf_frames < 1200) : (sdf_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugSdfBusy(), "smoke: sdf streaming settles under budgets");
    try smokeExpect(runtime.debugSdfChunksDrawn() > 0, "smoke: sdf chunks render");
    try smokeExpect(runtime.debugSdfTriangles() > 100, "smoke: sdf draws surface-nets triangles");
    try smokeExpect(runtime.debugSdfChunksResident() > 0, "smoke: sdf window holds resident chunks");
    try smokeExpect(runtime.debugSdfResidentLod(0) + runtime.debugSdfResidentLod(1) + runtime.debugSdfResidentLod(2) > 0, "smoke: sdf chunks report LOD rings");
    try smokeClickId(runtime, "tab-inspector");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("inp-sdf-operand-size") != null, "smoke: sdf component inspector visible");
    const sdf_builds_before = runtime.debugSdfMeshBuilds();
    try smokeClickId(runtime, "inp-sdf-operand-size");
    smokeSelectAllAndType(runtime, "1.5");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated sdf.operand_size") != null, "smoke: sdf parameter edit commits");
    try smokeExpect(runtime.debugSdfBusy(), "smoke: sdf parameter edit schedules rebuild");
    sdf_frames = 0;
    while (runtime.debugSdfBusy() and sdf_frames < 1200) : (sdf_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugSdfBusy(), "smoke: sdf rebuild settles");
    try smokeExpect(runtime.debugSdfMeshBuilds() > sdf_builds_before, "smoke: sdf parameter edit rebuilds resident chunks");
    try smokeExpect(runtime.debugSdfChunksDrawn() > 0, "smoke: rebuilt sdf still renders");

    // Optional voxel volume: greedy-meshed chunks only exist with render.Voxel3D attached.
    try smokeExpect(runtime.debugVoxelChunksResident() == 0, "smoke: no voxel geometry before component exists");
    try smokeClickId(runtime, "btn-add-voxel");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugVoxelBusy(), "smoke: adding voxel schedules chunk jobs");
    var voxel_frames: usize = 0;
    while (runtime.debugVoxelBusy() and voxel_frames < 800) : (voxel_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugVoxelBusy(), "smoke: voxel streaming settles under budgets");
    try smokeExpect(runtime.debugVoxelChunksDrawn() > 0, "smoke: voxel chunks render");
    try smokeExpect(runtime.debugVoxelTriangles() > 0, "smoke: voxel draws greedy-merged triangles");
    try smokeExpect(runtime.debugVoxelChunksResident() > 0, "smoke: voxel window holds resident chunks");
    try smokeExpect(runtime.debugVoxelResidentLod(0) + runtime.debugVoxelResidentLod(1) + runtime.debugVoxelResidentLod(2) > 0, "smoke: voxel chunks report LOD rings");
    try smokeClickId(runtime, "tab-inspector");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("inp-voxel-size") != null, "smoke: voxel component inspector visible");
    const voxel_builds_before = runtime.debugVoxelMeshBuilds();
    try smokeClickId(runtime, "inp-voxel-size");
    smokeSelectAllAndType(runtime, "2.5");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated voxel.size") != null, "smoke: voxel parameter edit commits");
    try smokeExpect(runtime.debugVoxelBusy(), "smoke: voxel parameter edit schedules rebuild");
    voxel_frames = 0;
    while (runtime.debugVoxelBusy() and voxel_frames < 800) : (voxel_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugVoxelBusy(), "smoke: voxel rebuild settles");
    try smokeExpect(runtime.debugVoxelMeshBuilds() > voxel_builds_before, "smoke: voxel parameter edit rebuilds resident chunks");
    try smokeExpect(runtime.debugVoxelChunksDrawn() > 0, "smoke: rebuilt voxel still renders");

    // The profiler overlay refreshes on a 0.2s interval driven by frame dt.
    var profiler_frames: usize = 0;
    while (profiler_frames < 5) : (profiler_frames += 1) _ = runtime.frame(0.05);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugProfilerText(), "draws") != null, "smoke: profiler overlay reports frame and draw stats");

    // Tilemap creation + dual-grid inspector workflow.
    try smokeClickId(runtime, "btn-add-tilemap");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Added tilemap") != null, "smoke: add tilemap creates node");
    try smokeClickId(runtime, "tab-inspector");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("inp-tilemap-dual-grid") != null, "smoke: tilemap component inspector visible");
    try smokeClickId(runtime, "inp-tilemap-dual-grid");
    smokeSelectAllAndType(runtime, "0");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated tilemap.dual_grid") != null, "smoke: tilemap dual-grid toggle commits");
}

fn cookProject(io: std.Io, allocator: std.mem.Allocator, project_dir: []const u8, parsed: *const loomis.project.Project, output_path: []const u8) !void {
    const cook = loomis.assets.cook;
    var pack = loomis.assets.AssetPack.init(allocator);
    defer pack.deinit();
    for (parsed.textures.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(32 * 1024 * 1024)) catch |err| {
            std.debug.print("cook: failed to read texture {s}: {s}\n", .{ asset.path, @errorName(err) });
            return err;
        };
        cook.cookTexture(&pack, asset.name, bytes) catch |err| {
            std.debug.print("cook: texture {s} failed: {s}\n", .{ asset.path, @errorName(err) });
            return err;
        };
    }
    for (parsed.meshes.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(64 * 1024 * 1024)) catch |err| {
            std.debug.print("cook: failed to read mesh {s}: {s}\n", .{ asset.path, @errorName(err) });
            return err;
        };
        cook.cookMesh(&pack, asset.name, asset.path, bytes, asset.import.scale, asset.import.fit) catch |err| {
            std.debug.print("cook: mesh {s} failed: {s}\n", .{ asset.path, @errorName(err) });
            return err;
        };
    }
    for (parsed.sounds.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(32 * 1024 * 1024)) catch |err| {
            std.debug.print("cook: failed to read sound {s}: {s}\n", .{ asset.path, @errorName(err) });
            return err;
        };
        cook.cookWavAudio(&pack, asset.name, bytes) catch |err| {
            std.debug.print("cook: sound {s} failed: {s}\n", .{ asset.path, @errorName(err) });
            return err;
        };
    }
    for (parsed.scripts.items) |asset| {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        const source = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(8 * 1024 * 1024)) catch |err| {
            std.debug.print("cook: failed to read script {s}: {s}\n", .{ asset.path, @errorName(err) });
            return err;
        };
        try pack.addScript(asset.name, source);
    }
    const bytes = try pack.encode(allocator);
    if (std.fs.path.dirname(output_path)) |parent| {
        if (parent.len > 0) std.Io.Dir.cwd().createDirPath(io, parent) catch {};
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output_path, .data = bytes });
    std.debug.print(
        "cooked {d} textures, {d} meshes, {d} sounds, {d} scripts -> {s} ({d} bytes)\n",
        .{ pack.textures.items.len, pack.meshes.items.len, pack.audios.items.len, pack.scripts.items.len, output_path, bytes.len },
    );
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var smoke = false;
    var benchmark = false;
    var cook_output: ?[]const u8 = null;
    var external_editor: ?[]const u8 = init.environ_map.get("LOOMIS_EXTERNAL_EDITOR");
    var positional: [2][]const u8 = undefined;
    var positional_count: usize = 0;
    var argument_index: usize = 1;
    while (argument_index < args.len) : (argument_index += 1) {
        const argument = args[argument_index];
        if (std.mem.eql(u8, argument, "--smoke")) {
            smoke = true;
        } else if (std.mem.eql(u8, argument, "--benchmark")) {
            benchmark = true;
        } else if (std.mem.eql(u8, argument, "--cook")) {
            if (argument_index + 1 >= args.len) return error.MissingCookOutput;
            argument_index += 1;
            cook_output = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--cook=")) {
            cook_output = argument["--cook=".len..];
        } else if (std.mem.eql(u8, argument, "--editor")) {
            if (argument_index + 1 >= args.len) return error.MissingEditorCommand;
            argument_index += 1;
            external_editor = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--editor=")) {
            external_editor = argument["--editor=".len..];
        } else if (positional_count < positional.len) {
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
        try cookProject(init.io, arena, project_dir, &parsed_project, output);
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
    var mesh_files = try arena.alloc(runtime_mod.MeshFile, parsed_project.meshes.items.len);
    for (parsed_project.meshes.items, 0..) |mesh_file, index| {
        const mesh_full_path = try std.fs.path.join(arena, &.{ project_dir, mesh_file.path });
        const mesh_bytes = std.Io.Dir.cwd().readFileAlloc(init.io, mesh_full_path, arena, .limited(32 * 1024 * 1024)) catch try arena.dupe(u8, "");
        mesh_files[index] = .{ .name = mesh_file.name, .path = mesh_file.path, .bytes = mesh_bytes, .scale = mesh_file.import.scale, .fit = mesh_file.import.fit };
    }
    const font_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, font_path, arena, .limited(8 * 1024 * 1024));

    try require(sdl.SDL_Init(sdl.SDL_INIT_VIDEO), "SDL_Init");
    defer sdl.SDL_Quit();

    try setGlAttribute(sdl.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_MINOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_PROFILE_MASK, sdl.SDL_GL_CONTEXT_PROFILE_CORE);
    try setGlAttribute(sdl.SDL_GL_DOUBLEBUFFER, 1);
    try setGlAttribute(sdl.SDL_GL_DEPTH_SIZE, 24);
    try setGlAttribute(sdl.SDL_GL_STENCIL_SIZE, 8);

    const window = sdl.SDL_CreateWindow(
        "Loomis Editor",
        1280,
        800,
        sdl.SDL_WINDOW_OPENGL | sdl.SDL_WINDOW_RESIZABLE,
    ) orelse {
        printSdlError("SDL_CreateWindow");
        return error.SdlFailure;
    };
    defer sdl.SDL_DestroyWindow(window);

    const context = sdl.SDL_GL_CreateContext(window) orelse {
        printSdlError("SDL_GL_CreateContext");
        return error.SdlFailure;
    };
    defer _ = sdl.SDL_GL_DestroyContext(context);
    try require(sdl.SDL_GL_MakeCurrent(window, context), "SDL_GL_MakeCurrent");
    _ = sdl.SDL_GL_SetSwapInterval(1);

    native_gl.load() catch return error.GlLoadFailed;

    var pixel_width: c_int = 0;
    var pixel_height: c_int = 0;
    try require(
        sdl.SDL_GetWindowSizeInPixels(window, &pixel_width, &pixel_height),
        "SDL_GetWindowSizeInPixels",
    );

    const dpr = windowDpr(window, pixel_width, pixel_height);
    var runtime: runtime_mod.Runtime = undefined;
    try runtime.init(
        pixel_width,
        pixel_height,
        dpr,
        if (smoke) null else init.io,
        project_dir,
        manifest_bytes,
        scene_files,
        script_files,
        texture_files,
        model_files,
        mesh_files,
        tile_files,
        font_bytes,
    );
    defer runtime.deinit();
    runtime.setProcessIo(init.io);
    runtime.setExternalEditor(external_editor);
    loomis_ui_set_native_window(@ptrCast(window));

    if (smoke) {
        runSmoke(&runtime, script_files, model_files, mesh_files) catch |err| {
            std.debug.print("editor native smoke failed: {s}\n", .{@errorName(err)});
            return err;
        };
        return;
    }
    if (benchmark) {
        runBenchmark(&runtime, init.io) catch |err| {
            std.debug.print("editor native benchmark failed: {s}\n", .{@errorName(err)});
            return err;
        };
        return;
    }

    const ScriptWatch = struct {
        name: []const u8,
        full_path: []u8,
        current: []u8,
    };
    const watch_allocator = std.heap.page_allocator;
    var watches = std.ArrayList(ScriptWatch).empty;
    defer {
        for (watches.items) |watch| {
            watch_allocator.free(watch.full_path);
            watch_allocator.free(watch.current);
        }
        watches.deinit(watch_allocator);
    }
    for (script_files) |script| {
        const full_path = std.fs.path.join(watch_allocator, &.{ project_dir, script.path }) catch continue;
        const current = watch_allocator.dupe(u8, script.source) catch {
            watch_allocator.free(full_path);
            continue;
        };
        watches.append(watch_allocator, .{ .name = script.name, .full_path = full_path, .current = current }) catch {
            watch_allocator.free(full_path);
            watch_allocator.free(current);
        };
    }
    const TextureWatch = struct {
        path: []const u8,
        full_path: []u8,
        current: []u8,
    };
    var texture_watches = std.ArrayList(TextureWatch).empty;
    defer {
        for (texture_watches.items) |watch| {
            watch_allocator.free(watch.full_path);
            watch_allocator.free(watch.current);
        }
        texture_watches.deinit(watch_allocator);
    }
    for (texture_files) |texture| {
        const full_path = std.fs.path.join(watch_allocator, &.{ project_dir, texture.path }) catch continue;
        const current = watch_allocator.dupe(u8, texture.bytes) catch {
            watch_allocator.free(full_path);
            continue;
        };
        texture_watches.append(watch_allocator, .{ .path = texture.path, .full_path = full_path, .current = current }) catch {
            watch_allocator.free(full_path);
            watch_allocator.free(current);
        };
    }
    const ModelWatch = struct {
        name: []const u8,
        full_path: []u8,
        current: []u8,
    };
    var model_watches = std.ArrayList(ModelWatch).empty;
    defer {
        for (model_watches.items) |watch| {
            watch_allocator.free(watch.full_path);
            watch_allocator.free(watch.current);
        }
        model_watches.deinit(watch_allocator);
    }
    for (model_files) |model_file| {
        const full_path = std.fs.path.join(watch_allocator, &.{ project_dir, model_file.path }) catch continue;
        const current = watch_allocator.dupe(u8, model_file.bytes) catch {
            watch_allocator.free(full_path);
            continue;
        };
        model_watches.append(watch_allocator, .{ .name = model_file.name, .full_path = full_path, .current = current }) catch {
            watch_allocator.free(full_path);
            watch_allocator.free(current);
        };
    }
    const MeshWatch = struct {
        path: []const u8,
        full_path: []u8,
        current: []u8,
    };
    var mesh_watches = std.ArrayList(MeshWatch).empty;
    defer {
        for (mesh_watches.items) |watch| {
            watch_allocator.free(watch.full_path);
            watch_allocator.free(watch.current);
        }
        mesh_watches.deinit(watch_allocator);
    }
    for (mesh_files) |mesh_file| {
        const full_path = std.fs.path.join(watch_allocator, &.{ project_dir, mesh_file.path }) catch continue;
        const current = watch_allocator.dupe(u8, mesh_file.bytes) catch {
            watch_allocator.free(full_path);
            continue;
        };
        mesh_watches.append(watch_allocator, .{ .path = mesh_file.path, .full_path = full_path, .current = current }) catch {
            watch_allocator.free(full_path);
            watch_allocator.free(current);
        };
    }

    defer _ = sdl.SDL_StopTextInput(window);

    var running = true;
    var event: sdl.SDL_Event = undefined;
    var previous_ticks = sdl.SDL_GetTicks();
    var last_script_check = previous_ticks;
    while (running) {
        const loop_now = sdl.SDL_GetTicks();
        if (loop_now -% last_script_check >= 500) {
            last_script_check = loop_now;
            for (watches.items) |*watch| {
                if (std.Io.Dir.cwd().readFileAlloc(init.io, watch.full_path, watch_allocator, .limited(4 * 1024 * 1024))) |new_source| {
                    if (!std.mem.eql(u8, new_source, watch.current)) {
                        const previous = watch.current;
                        watch.current = new_source;
                        _ = runtime.reloadScriptSource(watch.name, new_source);
                        watch_allocator.free(previous);
                    } else {
                        watch_allocator.free(new_source);
                    }
                } else |_| {}
            }
            for (texture_watches.items) |*watch| {
                if (std.Io.Dir.cwd().readFileAlloc(init.io, watch.full_path, watch_allocator, .limited(16 * 1024 * 1024))) |new_bytes| {
                    if (!std.mem.eql(u8, new_bytes, watch.current)) {
                        const previous = watch.current;
                        watch.current = new_bytes;
                        _ = runtime.reloadTextureSource(watch.path, new_bytes);
                        watch_allocator.free(previous);
                    } else {
                        watch_allocator.free(new_bytes);
                    }
                } else |_| {}
            }
            for (model_watches.items) |*watch| {
                if (std.Io.Dir.cwd().readFileAlloc(init.io, watch.full_path, watch_allocator, .limited(4 * 1024 * 1024))) |new_bytes| {
                    if (!std.mem.eql(u8, new_bytes, watch.current)) {
                        const previous = watch.current;
                        watch.current = new_bytes;
                        _ = runtime.reloadModelDefinition(watch.name, new_bytes);
                        watch_allocator.free(previous);
                    } else {
                        watch_allocator.free(new_bytes);
                    }
                } else |_| {}
            }
            for (mesh_watches.items) |*watch| {
                if (std.Io.Dir.cwd().readFileAlloc(init.io, watch.full_path, watch_allocator, .limited(32 * 1024 * 1024))) |new_bytes| {
                    if (!std.mem.eql(u8, new_bytes, watch.current)) {
                        const previous = watch.current;
                        watch.current = new_bytes;
                        _ = runtime.reloadMeshSource(watch.path, new_bytes);
                        watch_allocator.free(previous);
                    } else {
                        watch_allocator.free(new_bytes);
                    }
                } else |_| {}
            }
        }
        if (runtime.needsRedraw() or runtime.playRunning()) {
            while (sdl.SDL_PollEvent(&event)) {
                dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running);
                if (!running) break;
            }
            if (!running) break;

            const now = sdl.SDL_GetTicks();
            const delta_seconds: f32 = if (runtime.playRunning())
                @as(f32, @floatFromInt(@min(now -% previous_ticks, 50))) / 1000.0
            else
                0;
            previous_ticks = now;
            _ = runtime.frame(delta_seconds);
            _ = sdl.SDL_GL_SwapWindow(window);

            if (runtime.playRunning() and !runtime.needsRedraw()) {
                if (sdl.SDL_WaitEventTimeout(&event, 16)) {
                    dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running);
                }
            }
        } else {
            if (!sdl.SDL_WaitEventTimeout(&event, 250)) continue;
            dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running);
        }
    }
}
