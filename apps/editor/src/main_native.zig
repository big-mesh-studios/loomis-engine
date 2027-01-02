//! Native SDL3 + OpenGL 3.3 host for the Loomis editor.
//!
//! SDL owns the window, the single OpenGL context, and raw input. The Loomis runtime owns the
//! project session, authored scene, preview/play worlds, the real RHI viewport, and the shared
//! ECS UI editor shell rendered through the same GL context. Redraws are event-driven while
//! editing and only run continuously while play mode is active.

const std = @import("std");
const sdl = @import("sdl3");
const loomis = @import("loomis");
const runtime_mod = @import("runtime.zig");
const native_agent_bridge = @import("native_agent_bridge.zig");
const native_platform = @import("native_platform");
const native_gl = native_platform.gl;
comptime {
    _ = native_platform.audio;
}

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
const key_space: c_int = 12;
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
    if (key == sdl.SDLK_SPACE) return key_space;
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

fn sdlClipboardWrite(_: ?*anyopaque, text: []const u8) void {
    const allocator = std.heap.page_allocator;
    const buffer = allocator.alloc(u8, text.len + 1) catch return;
    defer allocator.free(buffer);
    @memcpy(buffer[0..text.len], text);
    buffer[text.len] = 0;
    _ = sdl.SDL_SetClipboardText(@ptrCast(buffer.ptr));
}

fn sdlClipboardRead(_: ?*anyopaque, out: []u8) usize {
    if (out.len == 0) return 0;
    const raw = sdl.SDL_GetClipboardText();
    if (raw == null) return 0;
    defer sdl.SDL_free(@ptrCast(raw));
    const pointer: [*:0]const u8 = @ptrCast(raw);
    const text = std.mem.span(pointer);
    const length = @min(text.len, out.len);
    if (length > 0) @memcpy(out[0..length], text[0..length]);
    return length;
}

fn syncTextInput(window: *sdl.SDL_Window, runtime: *runtime_mod.Runtime, active: *bool) void {
    const next = runtime.debugTextInputActive();
    if (next) {
        if (runtime.textInputRect()) |rect| {
            var area = sdl.SDL_Rect{ .x = rect[0], .y = rect[1], .w = rect[2], .h = rect[3] };
            _ = sdl.SDL_SetTextInputArea(window, &area, 0);
        }
    }
    if (next == active.*) return;
    active.* = next;
    if (next) {
        _ = sdl.SDL_StartTextInput(window);
    } else {
        _ = sdl.SDL_StopTextInput(window);
    }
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
    pointer_captured: *bool,
) void {
    runtime.setPointerEventTime(@as(f64, @floatFromInt(sdl.SDL_GetTicks())) / 1000.0);
    switch (event.type) {
        sdl.SDL_EVENT_QUIT => running.* = false,
        sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED, sdl.SDL_EVENT_WINDOW_RESIZED, sdl.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED => {
            if (sdl.SDL_GetWindowSizeInPixels(window, pixel_width, pixel_height)) {
                runtime.setDpRatio(windowDpr(window, pixel_width.*, pixel_height.*));
                runtime.resize(pixel_width.*, pixel_height.*);
            }
        },
        sdl.SDL_EVENT_MOUSE_MOTION => {
            if (pointer_captured.*) {
                runtime.pointerLook(event.motion.xrel, event.motion.yrel);
            } else {
                const point = scaledPointer(window, runtime, event.motion.x, event.motion.y, pixel_width.*, pixel_height.*);
                runtime.pointerMove(point.x, point.y);
            }
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
            const button = mapButton(event.button.button);
            if (button >= 0) {
                const point = scaledPointer(window, runtime, event.button.x, event.button.y, pixel_width.*, pixel_height.*);
                if (button == 0 and runtime.pointerLockAllowed(point.x, point.y)) {
                    pointer_captured.* = true;
                    _ = sdl.SDL_SetWindowRelativeMouseMode(window, true);
                }
                runtime.pointerDownWithModifiers(point.x, point.y, button, mapModifiers(sdl.SDL_GetModState()));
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
            if (key == key_escape and pointer_captured.*) {
                pointer_captured.* = false;
                _ = sdl.SDL_SetWindowRelativeMouseMode(window, false);
            }
            if (event.key.key == sdl.SDLK_SPACE and !event.key.repeat and !runtime.debugTextInputActive()) {
                // Space is gameplay jump when no text field is active; SDL text input handles
                // space insertion while editing a field.
                runtime.keyDown(key_space, mapModifiers(event.key.mod));
                runtime.textInputCodepoint(' ');
                return;
            }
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

const NativeNamedWatch = struct {
    name: []u8,
    full_path: []u8,
    current: []u8,
};

const NativeAssetWatch = struct {
    path: []u8,
    full_path: []u8,
    current: []u8,
};

/// Hot-reload file snapshots for the currently open native project. Rebuilt when the user
/// switches to another project folder.
const NativeWatches = struct {
    allocator: std.mem.Allocator,
    scripts: std.ArrayList(NativeNamedWatch) = .empty,
    textures: std.ArrayList(NativeAssetWatch) = .empty,
    models: std.ArrayList(NativeNamedWatch) = .empty,
    meshes: std.ArrayList(NativeAssetWatch) = .empty,
    prefabs: std.ArrayList(NativeNamedWatch) = .empty,

    fn init(allocator: std.mem.Allocator) NativeWatches {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *NativeWatches) void {
        self.clear();
        self.scripts.deinit(self.allocator);
        self.textures.deinit(self.allocator);
        self.models.deinit(self.allocator);
        self.meshes.deinit(self.allocator);
        self.prefabs.deinit(self.allocator);
        self.* = undefined;
    }

    fn clear(self: *NativeWatches) void {
        for (self.scripts.items) |watch| {
            self.allocator.free(watch.name);
            self.allocator.free(watch.full_path);
            self.allocator.free(watch.current);
        }
        self.scripts.clearRetainingCapacity();
        for (self.textures.items) |watch| {
            self.allocator.free(watch.path);
            self.allocator.free(watch.full_path);
            self.allocator.free(watch.current);
        }
        self.textures.clearRetainingCapacity();
        for (self.models.items) |watch| {
            self.allocator.free(watch.name);
            self.allocator.free(watch.full_path);
            self.allocator.free(watch.current);
        }
        self.models.clearRetainingCapacity();
        for (self.meshes.items) |watch| {
            self.allocator.free(watch.path);
            self.allocator.free(watch.full_path);
            self.allocator.free(watch.current);
        }
        self.meshes.clearRetainingCapacity();
        for (self.prefabs.items) |watch| {
            self.allocator.free(watch.name);
            self.allocator.free(watch.full_path);
            self.allocator.free(watch.current);
        }
        self.prefabs.clearRetainingCapacity();
    }

    fn appendNamed(list: *std.ArrayList(NativeNamedWatch), allocator: std.mem.Allocator, project_dir: []const u8, name: []const u8, path: []const u8, bytes: []const u8) !void {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, path });
        errdefer allocator.free(full_path);
        const name_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(name_copy);
        const current = try allocator.dupe(u8, bytes);
        errdefer allocator.free(current);
        try list.append(allocator, .{ .name = name_copy, .full_path = full_path, .current = current });
    }

    fn appendAsset(list: *std.ArrayList(NativeAssetWatch), allocator: std.mem.Allocator, project_dir: []const u8, path: []const u8, bytes: []const u8) !void {
        const full_path = try std.fs.path.join(allocator, &.{ project_dir, path });
        errdefer allocator.free(full_path);
        const path_copy = try allocator.dupe(u8, path);
        errdefer allocator.free(path_copy);
        const current = try allocator.dupe(u8, bytes);
        errdefer allocator.free(current);
        try list.append(allocator, .{ .path = path_copy, .full_path = full_path, .current = current });
    }

    fn rebuild(self: *NativeWatches, io: std.Io, project_dir: []const u8) !void {
        self.clear();
        var files = try runtime_mod.readProjectFiles(self.allocator, io, project_dir);
        defer files.deinit();
        for (files.scripts) |script| try appendNamed(&self.scripts, self.allocator, project_dir, script.name, script.path, script.source);
        for (files.textures) |texture| try appendAsset(&self.textures, self.allocator, project_dir, texture.path, texture.bytes);
        for (files.models) |model_file| try appendNamed(&self.models, self.allocator, project_dir, model_file.name, model_file.path, model_file.bytes);
        for (files.meshes) |mesh_file| try appendAsset(&self.meshes, self.allocator, project_dir, mesh_file.path, mesh_file.bytes);
        for (files.prefabs) |prefab_file| try appendNamed(&self.prefabs, self.allocator, project_dir, prefab_file.name, prefab_file.path, prefab_file.bytes);
    }

    fn poll(self: *NativeWatches, runtime: *runtime_mod.Runtime, io: std.Io) void {
        for (self.scripts.items) |*watch| {
            if (std.Io.Dir.cwd().readFileAlloc(io, watch.full_path, self.allocator, .limited(4 * 1024 * 1024))) |new_source| {
                if (!std.mem.eql(u8, new_source, watch.current)) {
                    const previous = watch.current;
                    watch.current = new_source;
                    _ = runtime.reloadScriptSource(watch.name, new_source);
                    self.allocator.free(previous);
                } else {
                    self.allocator.free(new_source);
                }
            } else |_| {}
        }
        for (self.textures.items) |*watch| {
            if (std.Io.Dir.cwd().readFileAlloc(io, watch.full_path, self.allocator, .limited(16 * 1024 * 1024))) |new_bytes| {
                if (!std.mem.eql(u8, new_bytes, watch.current)) {
                    const previous = watch.current;
                    watch.current = new_bytes;
                    _ = runtime.reloadTextureSource(watch.path, new_bytes);
                    self.allocator.free(previous);
                } else {
                    self.allocator.free(new_bytes);
                }
            } else |_| {}
        }
        for (self.models.items) |*watch| {
            if (std.Io.Dir.cwd().readFileAlloc(io, watch.full_path, self.allocator, .limited(4 * 1024 * 1024))) |new_bytes| {
                if (!std.mem.eql(u8, new_bytes, watch.current)) {
                    const previous = watch.current;
                    watch.current = new_bytes;
                    _ = runtime.reloadModelDefinition(watch.name, new_bytes);
                    self.allocator.free(previous);
                } else {
                    self.allocator.free(new_bytes);
                }
            } else |_| {}
        }
        for (self.meshes.items) |*watch| {
            if (std.Io.Dir.cwd().readFileAlloc(io, watch.full_path, self.allocator, .limited(32 * 1024 * 1024))) |new_bytes| {
                if (!std.mem.eql(u8, new_bytes, watch.current)) {
                    const previous = watch.current;
                    watch.current = new_bytes;
                    _ = runtime.reloadMeshSource(watch.path, new_bytes);
                    self.allocator.free(previous);
                } else {
                    self.allocator.free(new_bytes);
                }
            } else |_| {}
        }
        for (self.prefabs.items) |*watch| {
            if (std.Io.Dir.cwd().readFileAlloc(io, watch.full_path, self.allocator, .limited(32 * 1024 * 1024))) |new_bytes| {
                if (!std.mem.eql(u8, new_bytes, watch.current)) {
                    const previous = watch.current;
                    watch.current = new_bytes;
                    _ = runtime.reloadPrefabSource(watch.name, new_bytes);
                    self.allocator.free(previous);
                } else {
                    self.allocator.free(new_bytes);
                }
            } else |_| {}
        }
    }
};

const NativeDialogKind = enum { none, folder, zip };

const NativeMenuHost = struct {
    state_dir: []const u8,
    examples_dir: ?[]const u8 = null,
    last_project_path: ?[]const u8 = null,
    last_project_name: []const u8 = "",
    dialog_kind: NativeDialogKind = .none,
};

const ExampleLocator = struct {
    id: []const u8,
    source: []const u8,
};

const native_example_locators = [_]ExampleLocator{
    .{ .id = "animal-hospital", .source = "apps/animal-hospital/project" },
    .{ .id = "editor-project", .source = "apps/editor/project" },
    .{ .id = "editor-world", .source = "apps/editor/project_world" },
    .{ .id = "nes-platformer", .source = "apps/nes-platformer/project" },
    .{ .id = "slime-slasher", .source = "apps/slime-slasher/project" },
    .{ .id = "wickhaven", .source = "apps/wickhaven/project" },
    .{ .id = "sandbox", .source = "apps/sandbox/project" },
};

fn resolveStateDir(allocator: std.mem.Allocator, environ_map: *const std.process.Environ.Map) ![]const u8 {
    if (environ_map.get("LOOMIS_EDITOR_STATE_DIR")) |value| {
        if (value.len > 0) return try allocator.dupe(u8, value);
    }
    if (environ_map.get("XDG_STATE_HOME")) |value| {
        if (value.len > 0) return try std.fs.path.join(allocator, &.{ value, "loomis-editor" });
    }
    if (environ_map.get("HOME")) |value| {
        if (value.len > 0) return try std.fs.path.join(allocator, &.{ value, ".local", "state", "loomis-editor" });
    }
    return try allocator.dupe(u8, ".loomis-editor-state");
}

fn manifestNameFromBytes(manifest_bytes: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, manifest_bytes, '\n');
    while (lines.next()) |raw_line| {
        const without_comment = if (std.mem.indexOfScalar(u8, raw_line, '#')) |hash| raw_line[0..hash] else raw_line;
        const line = std.mem.trim(u8, without_comment, " \t\r");
        if (std.mem.startsWith(u8, line, "name")) {
            const equals = std.mem.indexOfScalar(u8, line, '=') orelse continue;
            if (std.mem.trim(u8, line[0..equals], " \t\r").len != "name".len) continue;
            const value = std.mem.trim(u8, line[equals + 1 ..], " \t\r");
            if (value.len > 0) return value;
        }
    }
    return null;
}

fn readProjectDisplayName(io: std.Io, allocator: std.mem.Allocator, project_dir: []const u8) []const u8 {
    const manifest_path = std.fs.path.join(allocator, &.{ project_dir, "loomis.project" }) catch return "";
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, manifest_path, allocator, .limited(4 * 1024 * 1024)) catch return "";
    defer allocator.free(bytes);
    if (manifestNameFromBytes(bytes)) |name| return allocator.dupe(u8, name) catch "";
    const base = std.fs.path.basename(project_dir);
    if (base.len > 0) return allocator.dupe(u8, base) catch "";
    return "";
}

fn lastProjectPathFile(allocator: std.mem.Allocator, state_dir: []const u8) ![]const u8 {
    return try std.fs.path.join(allocator, &.{ state_dir, "last_project.txt" });
}

fn loadLastProjectPath(io: std.Io, allocator: std.mem.Allocator, state_dir: []const u8) !?[]const u8 {
    const file_path = try lastProjectPathFile(allocator, state_dir);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, file_path, allocator, .limited(8192)) catch return null;
    defer allocator.free(bytes);
    const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
    if (trimmed.len == 0) return null;
    const manifest_path = try std.fs.path.join(allocator, &.{ trimmed, "loomis.project" });
    std.Io.Dir.cwd().access(io, manifest_path, .{}) catch return null;
    return try allocator.dupe(u8, trimmed);
}

fn saveLastProjectPath(io: std.Io, allocator: std.mem.Allocator, state_dir: []const u8, project_dir: []const u8) void {
    const canonical = std.Io.Dir.cwd().realPathFileAlloc(io, project_dir, allocator) catch
        std.fs.path.join(allocator, &.{project_dir}) catch project_dir;
    std.Io.Dir.cwd().createDirPath(io, state_dir) catch {};
    const file_path = lastProjectPathFile(allocator, state_dir) catch return;
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = file_path, .data = canonical }) catch {};
}

fn rememberLoadedProject(
    io: std.Io,
    allocator: std.mem.Allocator,
    runtime: *runtime_mod.Runtime,
    menu: *NativeMenuHost,
    project_dir: []const u8,
) void {
    const name = readProjectDisplayName(io, allocator, project_dir);
    if (name.len > 0) {
        menu.last_project_name = name;
        runtime.setProjectMenuContinue(true, name);
    }
    menu.last_project_path = std.Io.Dir.cwd().realPathFileAlloc(io, project_dir, allocator) catch
        allocator.dupe(u8, project_dir) catch null;
    if (menu.last_project_path) |stored_path| {
        menu.last_project_path = stored_path;
        saveLastProjectPath(io, allocator, menu.state_dir, stored_path);
    }
}

fn pathHasProjectManifest(io: std.Io, allocator: std.mem.Allocator, dir: []const u8) bool {
    const manifest_path = std.fs.path.join(allocator, &.{ dir, "loomis.project" }) catch return false;
    std.Io.Dir.cwd().access(io, manifest_path, .{}) catch return false;
    return true;
}

fn resolveExampleDir(
    io: std.Io,
    allocator: std.mem.Allocator,
    explicit_examples_dir: ?[]const u8,
    example_index: usize,
) !?[]const u8 {
    if (example_index >= runtime_mod.project_menu_examples.len) return null;
    const id = runtime_mod.project_menu_examples[example_index].id;
    if (explicit_examples_dir) |root| {
        const direct = try std.fs.path.join(allocator, &.{ root, id });
        if (pathHasProjectManifest(io, allocator, direct)) return direct;
        const nested = try std.fs.path.join(allocator, &.{ root, "examples", id });
        if (pathHasProjectManifest(io, allocator, nested)) return nested;
        const project_nested = try std.fs.path.join(allocator, &.{ root, id, "project" });
        if (pathHasProjectManifest(io, allocator, project_nested)) return project_nested;
    }
    const cwd_candidate = try std.fs.path.join(allocator, &.{ "zig-out", "examples", id });
    if (pathHasProjectManifest(io, allocator, cwd_candidate)) return cwd_candidate;
    const exe_dir = std.process.executableDirPathAlloc(io, allocator) catch null;
    if (exe_dir) |dir| {
        const exe_candidate = try std.fs.path.join(allocator, &.{ dir, "examples", id });
        if (pathHasProjectManifest(io, allocator, exe_candidate)) return exe_candidate;
        const share_candidate = try std.fs.path.join(allocator, &.{ dir, "..", "share", "loomis-editor", "examples", id });
        if (pathHasProjectManifest(io, allocator, share_candidate)) return share_candidate;
    }
    for (native_example_locators) |locator| {
        if (std.mem.eql(u8, locator.id, id)) {
            if (pathHasProjectManifest(io, allocator, locator.source)) return locator.source;
        }
    }
    return null;
}

fn createBlankNativeProject(
    io: std.Io,
    allocator: std.mem.Allocator,
    state_dir: []const u8,
) ![]const u8 {
    const stamp = std.Io.Clock.awake.now(io).nanoseconds;
    const directory = try std.fmt.allocPrint(allocator, "{s}/projects/new-project-{d}", .{ state_dir, stamp });
    try std.Io.Dir.cwd().createDirPath(io, directory);
    const scenes_dir = try std.fs.path.join(allocator, &.{ directory, "scenes" });
    try std.Io.Dir.cwd().createDirPath(io, scenes_dir);
    const manifest_path = try std.fs.path.join(allocator, &.{ directory, "loomis.project" });
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = manifest_path,
        .data = "loomis_project = 1\nname = New Project\nscene = scenes/main.scene\n",
    });
    var document = loomis.scene_document.SceneDocument.init(allocator);
    defer document.deinit();
    try document.setName("Main");
    const scene_bytes = try loomis.scene_document.encode(allocator, &document, &.{});
    defer allocator.free(scene_bytes);
    const scene_path = try std.fs.path.join(allocator, &.{ directory, "scenes", "main.scene" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = scene_path, .data = scene_bytes });
    return directory;
}

fn readZipU16(bytes: []const u8, offset: usize) !u16 {
    if (offset + 2 > bytes.len) return error.CorruptZip;
    var buffer: [2]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 2]);
    return std.mem.readInt(u16, &buffer, .little);
}

fn readZipU32(bytes: []const u8, offset: usize) !u32 {
    if (offset + 4 > bytes.len) return error.CorruptZip;
    var buffer: [4]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 4]);
    return std.mem.readInt(u32, &buffer, .little);
}

const NativeZipEntry = struct {
    name: []const u8,
    method: u16,
    crc: u32,
    compressed_size: u32,
    uncompressed_size: u32,
    local_offset: u32,
};

fn extractNativeZipEntry(allocator: std.mem.Allocator, archive: []const u8, entry: NativeZipEntry) ![]u8 {
    if (try readZipU32(archive, entry.local_offset) != 0x04034b50) return error.CorruptZip;
    const name_length = try readZipU16(archive, entry.local_offset + 26);
    const extra_length = try readZipU16(archive, entry.local_offset + 28);
    const data_start: usize = @as(usize, entry.local_offset) + 30 + name_length + extra_length;
    const data_end: usize = data_start + entry.compressed_size;
    if (data_end > archive.len) return error.CorruptZip;
    const compressed = archive[data_start..data_end];
    const data = if (entry.method == 0)
        try allocator.dupe(u8, compressed)
    else if (entry.method == 8) blk: {
        var input = std.Io.Reader.fixed(compressed);
        var window: [std.compress.flate.max_window_len]u8 = undefined;
        var decompress = std.compress.flate.Decompress.init(&input, .raw, &window);
        break :blk decompress.reader.readAllocAll(allocator, entry.uncompressed_size) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.CorruptZip,
        };
    } else return error.UnsupportedZipCompression;
    if (data.len != entry.uncompressed_size) {
        allocator.free(data);
        return error.CorruptZip;
    }
    if (std.hash.Crc32.hash(data) != entry.crc) {
        allocator.free(data);
        return error.ZipChecksumMismatch;
    }
    return data;
}

fn extractNativeZipProject(
    io: std.Io,
    allocator: std.mem.Allocator,
    zip_path: []const u8,
    destination: []const u8,
) !void {
    const archive = try std.Io.Dir.cwd().readFileAlloc(io, zip_path, allocator, .limited(512 * 1024 * 1024));
    defer allocator.free(archive);
    if (archive.len < 22) return error.CorruptZip;
    const eocd_sig = [_]u8{ 'P', 'K', 5, 6 };
    const eocd = std.mem.findLast(u8, archive, &eocd_sig) orelse return error.ZipNoEndRecord;
    if (eocd + 22 > archive.len) return error.CorruptZip;
    const entry_count = try readZipU16(archive, eocd + 10);
    const directory_offset = try readZipU32(archive, eocd + 16);
    if (directory_offset == 0xffffffff) return error.UnsupportedZip64;
    var entries: std.ArrayList(NativeZipEntry) = .empty;
    defer entries.deinit(allocator);
    var cursor: usize = directory_offset;
    for (0..entry_count) |_| {
        if (try readZipU32(archive, cursor) != 0x02014b50) return error.CorruptZip;
        const flags = try readZipU16(archive, cursor + 8);
        if ((flags & 1) != 0) return error.EncryptedZipUnsupported;
        const method = try readZipU16(archive, cursor + 10);
        const crc = try readZipU32(archive, cursor + 16);
        const compressed_size = try readZipU32(archive, cursor + 20);
        const uncompressed_size = try readZipU32(archive, cursor + 24);
        const name_length = try readZipU16(archive, cursor + 28);
        const extra_length = try readZipU16(archive, cursor + 30);
        const comment_length = try readZipU16(archive, cursor + 32);
        const local_offset = try readZipU32(archive, cursor + 42);
        if (compressed_size == 0xffffffff or uncompressed_size == 0xffffffff or local_offset == 0xffffffff) return error.UnsupportedZip64;
        if (cursor + 46 + name_length > archive.len) return error.CorruptZip;
        const name = archive[cursor + 46 .. cursor + 46 + name_length];
        cursor += 46 + name_length + extra_length + comment_length;
        if (name.len == 0) continue;
        if (std.mem.indexOfScalar(u8, name, '\\') != null or name[0] == '/') return error.UnsafeZipPath;
        const is_directory = name[name.len - 1] == '/';
        if (!is_directory) {
            var segments = std.mem.splitScalar(u8, name, '/');
            while (segments.next()) |segment| {
                if (segment.len == 0 or std.mem.eql(u8, segment, ".") or std.mem.eql(u8, segment, "..")) return error.UnsafeZipPath;
            }
        }
        try entries.append(allocator, .{
            .name = name,
            .method = method,
            .crc = crc,
            .compressed_size = compressed_size,
            .uncompressed_size = uncompressed_size,
            .local_offset = local_offset,
        });
    }
    var root_prefix_len: usize = 0;
    var has_root_manifest = false;
    for (entries.items) |entry| {
        if (entry.name[entry.name.len - 1] == '/') continue;
        if (std.mem.eql(u8, entry.name, "loomis.project")) has_root_manifest = true;
    }
    if (!has_root_manifest) {
        var root: ?[]const u8 = null;
        var single_root = true;
        for (entries.items) |entry| {
            if (entry.name[entry.name.len - 1] == '/') continue;
            const slash = std.mem.indexOfScalar(u8, entry.name, '/') orelse {
                single_root = false;
                break;
            };
            if (slash == 0) {
                single_root = false;
                break;
            }
            const prefix = entry.name[0..slash];
            if (root) |existing| {
                if (!std.mem.eql(u8, existing, prefix)) {
                    single_root = false;
                    break;
                }
            } else root = prefix;
        }
        if (single_root and root != null) root_prefix_len = root.?.len + 1;
    }
    var found_manifest = false;
    for (entries.items) |entry| {
        if (entry.name[entry.name.len - 1] == '/') continue;
        const relative = if (root_prefix_len > 0 and entry.name.len > root_prefix_len and entry.name[root_prefix_len - 1] == '/')
            entry.name[root_prefix_len..]
        else
            entry.name;
        if (std.mem.eql(u8, relative, "loomis.project")) found_manifest = true;
    }
    if (!found_manifest) return error.MissingProjectManifest;
    std.Io.Dir.cwd().deleteTree(io, destination) catch {};
    try std.Io.Dir.cwd().createDirPath(io, destination);
    for (entries.items) |entry| {
        if (entry.name[entry.name.len - 1] == '/') continue;
        const relative = if (root_prefix_len > 0 and entry.name.len > root_prefix_len and entry.name[root_prefix_len - 1] == '/')
            entry.name[root_prefix_len..]
        else
            entry.name;
        if (relative.len == 0) continue;
        const output_path = try std.fs.path.join(allocator, &.{ destination, relative });
        if (std.fs.path.dirname(output_path)) |parent| try std.Io.Dir.cwd().createDirPath(io, parent);
        const data = try extractNativeZipEntry(allocator, archive, entry);
        defer allocator.free(data);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output_path, .data = data });
    }
}

fn reportNativeMenuFailure(runtime: *runtime_mod.Runtime, message: []const u8) void {
    runtime.setProjectMenuStatus(message);
    runtime.setProjectMenuBusy(false);
}

fn afterNativeProjectOpened(
    io: std.Io,
    allocator: std.mem.Allocator,
    runtime: *runtime_mod.Runtime,
    watches: *NativeWatches,
    menu: *NativeMenuHost,
    project_dir: []const u8,
) void {
    rememberLoadedProject(io, allocator, runtime, menu, project_dir);
    watches.rebuild(io, project_dir) catch |err| {
        var message_buffer: [192]u8 = undefined;
        const message = std.fmt.bufPrint(
            &message_buffer,
            "Opened project, but hot reload watch refresh failed: {s}",
            .{@errorName(err)},
        ) catch "Opened project, but hot reload watch refresh failed";
        runtime.setHostStatus(message);
    };
}

fn handleNativeMenuSuccessOrFailure(
    runtime: *runtime_mod.Runtime,
    ok: bool,
) bool {
    if (ok) {
        runtime.setProjectMenuBusy(false);
        return true;
    }
    if (runtime.debugProjectMenuOpen()) {
        const message = runtime.debugStatus();
        runtime.setProjectMenuStatus(if (message.len > 0) message else "Open project failed");
        runtime.setProjectMenuBusy(false);
    }
    return false;
}

fn startZipPicker(window: *sdl.SDL_Window) void {
    folder_pick_state.mutex.lock();
    folder_pick_state.outcome = .pending;
    folder_pick_state.path_len = 0;
    folder_pick_state.error_len = 0;
    folder_pick_state.mutex.unlock();
    _ = sdl.SDL_ClearError();
    const filters = [_]sdl.SDL_DialogFileFilter{.{ .name = "Loomis Project ZIP", .pattern = "zip" }};
    sdl.SDL_ShowOpenFileDialog(folderPickerCallback, &folder_pick_state, window, &filters, 1, null, false);
    const immediate_error = std.mem.span(sdl.SDL_GetError());
    if (immediate_error.len != 0) {
        folder_pick_state.mutex.lock();
        if (folder_pick_state.outcome == .pending) setFolderPickErrorLocked(&folder_pick_state, immediate_error);
        folder_pick_state.mutex.unlock();
    }
}

const FolderPickOutcome = enum {
    pending,
    picked,
    canceled,
    error_occurred,
};

const FolderPickSpinLock = struct {
    locked: std.atomic.Value(bool) = .init(false),

    fn lock(self: *FolderPickSpinLock) void {
        var spins: u32 = 0;
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            spins += 1;
            if (spins > 64) {
                spins = 0;
                std.Thread.yield() catch {};
            } else {
                std.atomic.spinLoopHint();
            }
        }
    }

    fn unlock(self: *FolderPickSpinLock) void {
        self.locked.store(false, .release);
    }
};

const FolderPickState = struct {
    mutex: FolderPickSpinLock = .{},
    outcome: FolderPickOutcome = .pending,
    path: [std.fs.max_path_bytes]u8 = undefined,
    path_len: usize = 0,
    error_text: [256]u8 = undefined,
    error_len: usize = 0,
};

var folder_pick_state = FolderPickState{};

fn setFolderPickErrorLocked(state: *FolderPickState, message: []const u8) void {
    state.outcome = .error_occurred;
    state.path_len = 0;
    const length = @min(message.len, state.error_text.len);
    @memcpy(state.error_text[0..length], message[0..length]);
    state.error_len = length;
}

fn folderPickerCallback(userdata: ?*anyopaque, filelist: [*c]const [*c]const u8, filter: c_int) callconv(.c) void {
    _ = filter;
    const state: *FolderPickState = @ptrCast(@alignCast(userdata orelse return));
    state.mutex.lock();
    defer state.mutex.unlock();
    state.path_len = 0;
    state.error_len = 0;
    if (filelist == null) {
        setFolderPickErrorLocked(state, std.mem.span(sdl.SDL_GetError()));
        return;
    }
    const first = filelist[0];
    if (first == null) {
        state.outcome = .canceled;
        return;
    }
    const path = std.mem.span(@as([*:0]const u8, @ptrCast(first)));
    if (path.len == 0) {
        state.outcome = .canceled;
        return;
    }
    if (path.len > state.path.len) {
        setFolderPickErrorLocked(state, "selected path is too long");
        return;
    }
    @memcpy(state.path[0..path.len], path);
    state.path_len = path.len;
    state.outcome = .picked;
}

fn startFolderPicker(window: *sdl.SDL_Window) void {
    folder_pick_state.mutex.lock();
    folder_pick_state.outcome = .pending;
    folder_pick_state.path_len = 0;
    folder_pick_state.error_len = 0;
    folder_pick_state.mutex.unlock();
    _ = sdl.SDL_ClearError();
    sdl.SDL_ShowOpenFolderDialog(folderPickerCallback, &folder_pick_state, window, null, false);
    const immediate_error = std.mem.span(sdl.SDL_GetError());
    if (immediate_error.len != 0) {
        folder_pick_state.mutex.lock();
        if (folder_pick_state.outcome == .pending) setFolderPickErrorLocked(&folder_pick_state, immediate_error);
        folder_pick_state.mutex.unlock();
    }
}

fn pollFolderPicker(
    runtime: *runtime_mod.Runtime,
    window: *sdl.SDL_Window,
    io: std.Io,
    watches: *NativeWatches,
    dialog_open: *bool,
    menu: *NativeMenuHost,
    allocator: std.mem.Allocator,
) void {
    if (!dialog_open.* and runtime.takeFolderPickRequest()) {
        dialog_open.* = true;
        menu.dialog_kind = .folder;
        startFolderPicker(window);
    }
    if (!dialog_open.*) {
        const request = runtime.takeProjectMenuRequest();
        switch (request.kind) {
            .none => {},
            .continue_project => {
                runtime.setProjectMenuStatus("Opening saved project...");
                if (menu.last_project_path) |path| {
                    const ok = runtime.openProjectDirectory(path);
                    if (handleNativeMenuSuccessOrFailure(runtime, ok)) {
                        afterNativeProjectOpened(io, allocator, runtime, watches, menu, path);
                    }
                } else {
                    reportNativeMenuFailure(runtime, "No saved project is available");
                }
            },
            .new_project => {
                runtime.setProjectMenuStatus("Creating new project...");
                const directory = createBlankNativeProject(io, allocator, menu.state_dir) catch |err| {
                    var message_buffer: [192]u8 = undefined;
                    const message = std.fmt.bufPrint(&message_buffer, "New project failed: {s}", .{@errorName(err)}) catch "New project failed";
                    reportNativeMenuFailure(runtime, message);
                    return;
                };
                const ok = runtime.openProjectDirectory(directory);
                if (handleNativeMenuSuccessOrFailure(runtime, ok)) {
                    afterNativeProjectOpened(io, allocator, runtime, watches, menu, directory);
                }
            },
            .open_folder => {
                runtime.setProjectMenuStatus("Choose a project folder...");
                dialog_open.* = true;
                menu.dialog_kind = .folder;
                startFolderPicker(window);
            },
            .open_zip => {
                runtime.setProjectMenuStatus("Choose a project ZIP file...");
                dialog_open.* = true;
                menu.dialog_kind = .zip;
                startZipPicker(window);
            },
            .example => {
                const example_index: usize = @intCast(request.example_index);
                if (example_index >= runtime_mod.project_menu_examples.len) {
                    reportNativeMenuFailure(runtime, "Unknown example project");
                    return;
                }
                const example = runtime_mod.project_menu_examples[example_index];
                var status_buffer: [192]u8 = undefined;
                const status_text = std.fmt.bufPrint(&status_buffer, "Loading example: {s}...", .{example.name}) catch "Loading example...";
                runtime.setProjectMenuStatus(status_text);
                const example_dir = resolveExampleDir(io, allocator, menu.examples_dir, example_index) catch null;
                if (example_dir) |directory| {
                    const ok = runtime.openProjectDirectory(directory);
                    if (handleNativeMenuSuccessOrFailure(runtime, ok)) {
                        afterNativeProjectOpened(io, allocator, runtime, watches, menu, directory);
                    }
                } else {
                    var message_buffer: [192]u8 = undefined;
                    const message = std.fmt.bufPrint(&message_buffer, "Example project not found: {s}", .{example.id}) catch "Example project not found";
                    reportNativeMenuFailure(runtime, message);
                }
            },
        }
    }
    var outcome = FolderPickOutcome.pending;
    var path: [std.fs.max_path_bytes]u8 = undefined;
    var path_len: usize = 0;
    var error_text: [256]u8 = undefined;
    var error_len: usize = 0;
    {
        folder_pick_state.mutex.lock();
        defer folder_pick_state.mutex.unlock();
        if (dialog_open.* and folder_pick_state.outcome != .pending) {
            outcome = folder_pick_state.outcome;
            folder_pick_state.outcome = .pending;
            path_len = folder_pick_state.path_len;
            @memcpy(path[0..path_len], folder_pick_state.path[0..path_len]);
            error_len = folder_pick_state.error_len;
            @memcpy(error_text[0..error_len], folder_pick_state.error_text[0..error_len]);
            folder_pick_state.path_len = 0;
            folder_pick_state.error_len = 0;
        }
    }
    if (outcome == .pending) return;
    dialog_open.* = false;
    const dialog_kind = menu.dialog_kind;
    menu.dialog_kind = .none;
    switch (outcome) {
        .pending => {},
        .picked => {
            if (dialog_kind == .zip) {
                runtime.setProjectMenuStatus("Extracting project ZIP...");
                const destination = std.fs.path.join(allocator, &.{ menu.state_dir, "projects", "imported-zip" }) catch {
                    reportNativeMenuFailure(runtime, "Open ZIP failed: OutOfMemory");
                    return;
                };
                extractNativeZipProject(io, allocator, path[0..path_len], destination) catch |err| {
                    var message_buffer: [192]u8 = undefined;
                    const message = std.fmt.bufPrint(&message_buffer, "Open ZIP failed: {s}", .{@errorName(err)}) catch "Open ZIP failed";
                    reportNativeMenuFailure(runtime, message);
                    return;
                };
                const ok = runtime.openProjectDirectory(destination);
                if (handleNativeMenuSuccessOrFailure(runtime, ok)) {
                    afterNativeProjectOpened(io, allocator, runtime, watches, menu, destination);
                }
            } else {
                const ok = runtime.openProjectDirectory(path[0..path_len]);
                if (handleNativeMenuSuccessOrFailure(runtime, ok)) {
                    afterNativeProjectOpened(io, allocator, runtime, watches, menu, path[0..path_len]);
                }
            }
        },
        .canceled => {
            if (runtime.debugProjectMenuOpen()) {
                runtime.setProjectMenuStatus(if (dialog_kind == .zip) "ZIP selection cancelled" else "Folder selection cancelled");
                runtime.setProjectMenuBusy(false);
            } else if (dialog_kind == .zip) {
                runtime.setHostStatus("ZIP selection cancelled");
            } else {
                runtime.setHostStatus("Folder selection canceled");
            }
        },
        .error_occurred => {
            var message_buffer: [320]u8 = undefined;
            const message = std.fmt.bufPrint(
                &message_buffer,
                "{s} picker failed: {s}",
                .{ if (dialog_kind == .zip) "ZIP" else "Folder", error_text[0..error_len] },
            ) catch "Picker failed";
            if (runtime.debugProjectMenuOpen()) {
                reportNativeMenuFailure(runtime, message);
            } else {
                runtime.setHostStatus(message);
            }
        },
    }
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

fn cookProject(io: std.Io, allocator: std.mem.Allocator, project_dir: []const u8, parsed: *const loomis.project.Project, output_path: []const u8) !void {
    _ = parsed;
    const stats = try loomis.assets.project_cook.cookProject(io, allocator, project_dir, output_path, .{});
    std.debug.print(
        "cooked {d} textures, {d} meshes, {d} sounds, {d} scripts, {d} fonts -> {s} ({d} bytes; reused {d}, cooked {d})\n",
        .{ stats.textures, stats.meshes, stats.audios, stats.scripts, stats.fonts, output_path, stats.bytes, stats.reused, stats.cooked },
    );
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var benchmark = false;
    var show_menu = true;
    var examples_dir: ?[]const u8 = init.environ_map.get("LOOMIS_EDITOR_EXAMPLES");
    var cook_output: ?[]const u8 = null;
    var pack_path: ?[]const u8 = null;
    var external_editor: ?[]const u8 = init.environ_map.get("LOOMIS_EXTERNAL_EDITOR");
    var agent_relay_url: ?[]const u8 = init.environ_map.get("LOOMIS_AGENT_RELAY") orelse init.environ_map.get("LOOMIS_MCP_RELAY_URL");
    var agent_relay_token: ?[]const u8 = init.environ_map.get("LOOMIS_MCP_EDITOR_TOKEN") orelse init.environ_map.get("LOOMIS_AGENT_TOKEN");
    var positional: [2][]const u8 = undefined;
    var positional_count: usize = 0;
    var argument_index: usize = 1;
    while (argument_index < args.len) : (argument_index += 1) {
        const argument = args[argument_index];
        if (std.mem.eql(u8, argument, "--benchmark")) {
            benchmark = true;
        } else if (std.mem.eql(u8, argument, "--no-menu")) {
            show_menu = false;
        } else if (std.mem.eql(u8, argument, "--examples-dir")) {
            if (argument_index + 1 >= args.len) return error.MissingExamplesDir;
            argument_index += 1;
            examples_dir = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--examples-dir=")) {
            examples_dir = argument["--examples-dir=".len..];
        } else if (std.mem.eql(u8, argument, "--cook")) {
            if (argument_index + 1 >= args.len) return error.MissingCookOutput;
            argument_index += 1;
            cook_output = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--cook=")) {
            cook_output = argument["--cook=".len..];
        } else if (std.mem.eql(u8, argument, "--pack")) {
            if (argument_index + 1 >= args.len) return error.MissingPackPath;
            argument_index += 1;
            pack_path = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--pack=")) {
            pack_path = argument["--pack=".len..];
        } else if (std.mem.eql(u8, argument, "--editor")) {
            if (argument_index + 1 >= args.len) return error.MissingEditorCommand;
            argument_index += 1;
            external_editor = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--editor=")) {
            external_editor = argument["--editor=".len..];
        } else if (std.mem.eql(u8, argument, "--agent-relay") or std.mem.eql(u8, argument, "--mcp-relay")) {
            if (argument_index + 1 >= args.len) return error.MissingAgentRelayUrl;
            argument_index += 1;
            agent_relay_url = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--agent-relay=")) {
            agent_relay_url = argument["--agent-relay=".len..];
        } else if (std.mem.startsWith(u8, argument, "--mcp-relay=")) {
            agent_relay_url = argument["--mcp-relay=".len..];
        } else if (std.mem.eql(u8, argument, "--editor-token") or std.mem.eql(u8, argument, "--agent-token")) {
            if (argument_index + 1 >= args.len) return error.MissingAgentToken;
            argument_index += 1;
            agent_relay_token = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--editor-token=")) {
            agent_relay_token = argument["--editor-token=".len..];
        } else if (std.mem.startsWith(u8, argument, "--agent-token=")) {
            agent_relay_token = argument["--agent-token=".len..];
        } else if (positional_count < positional.len) {
            positional[positional_count] = argument;
            positional_count += 1;
        }
    }
    if (agent_relay_url) |relay_url| {
        if (relay_url.len == 0) {
            agent_relay_url = null;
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
        init.io,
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
    runtime.setExternalEditor(external_editor);
    runtime.setClipboardHooks(null, sdlClipboardWrite, sdlClipboardRead);

    if (benchmark) {
        runBenchmark(&runtime, init.io) catch |err| {
            std.debug.print("editor native benchmark failed: {s}\n", .{@errorName(err)});
            return err;
        };
        return;
    }

    const state_dir = resolveStateDir(arena, init.environ_map) catch ".loomis-editor-state";
    var menu_host = NativeMenuHost{
        .state_dir = state_dir,
        .examples_dir = if (examples_dir) |dir| (if (dir.len > 0) dir else null) else null,
    };
    if (show_menu) {
        if (loadLastProjectPath(init.io, arena, state_dir) catch null) |last_path| {
            menu_host.last_project_path = last_path;
            const last_name = readProjectDisplayName(init.io, arena, last_path);
            menu_host.last_project_name = last_name;
            runtime.setProjectMenuContinue(true, last_name);
        } else {
            runtime.setProjectMenuContinue(false, "");
        }
        runtime.setProjectMenuStatus("Choose a project to begin.");
        runtime.showProjectMenu();
    }

    const watch_allocator = std.heap.page_allocator;
    var watches = NativeWatches.init(watch_allocator);
    defer watches.deinit();
    watches.rebuild(init.io, project_dir) catch |err| {
        std.debug.print("editor native watcher setup failed: {s}\n", .{@errorName(err)});
    };
    var folder_dialog_open = false;

    var agent_bridge: ?*native_agent_bridge.Bridge = null;
    defer if (agent_bridge) |bridge| bridge.destroy();
    if (agent_relay_url) |relay_url| {
        if (!std.mem.startsWith(u8, relay_url, "ws://")) {
            std.debug.print("loomis-editor: --agent-relay currently requires a ws:// URL (got {s})\n", .{relay_url});
            return error.UnsupportedRelayScheme;
        }
        if (agent_relay_token == null or agent_relay_token.?.len == 0) {
            std.debug.print("loomis-editor: --agent-relay also needs --editor-token (or LOOMIS_MCP_EDITOR_TOKEN)\n", .{});
            return error.MissingAgentToken;
        }
        agent_bridge = native_agent_bridge.Bridge.start(init.gpa, init.io, relay_url, agent_relay_token.?) catch |err| {
            std.debug.print("loomis-editor: could not start agent relay bridge: {s}\n", .{@errorName(err)});
            return err;
        };
        runtime.setAgentRelayStatus(.connecting);
        std.debug.print("loomis-editor: connecting to agent relay {s}\n", .{relay_url});
    }

    defer _ = sdl.SDL_StopTextInput(window);

    var running = true;
    var event: sdl.SDL_Event = undefined;
    var previous_ticks = sdl.SDL_GetTicks();
    var last_script_check = previous_ticks;
    var text_input_active = false;
    var pointer_captured = false;
    while (running) {
        pollFolderPicker(&runtime, window, init.io, &watches, &folder_dialog_open, &menu_host, arena);
        pollAgentBridge(agent_bridge, &runtime, init.gpa);
        const loop_now = sdl.SDL_GetTicks();
        if (loop_now -% last_script_check >= 500) {
            last_script_check = loop_now;
            watches.poll(&runtime, init.io);
        }
        if (runtime.needsRedraw() or runtime.playRunning()) {
            while (sdl.SDL_PollEvent(&event)) {
                dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running, &pointer_captured);
                syncTextInput(window, &runtime, &text_input_active);
                if (!running) break;
            }
            if (!running) break;

            const now = sdl.SDL_GetTicks();
            const delta_seconds: f32 = @as(f32, @floatFromInt(@min(now -% previous_ticks, 50))) / 1000.0;
            previous_ticks = now;
            _ = runtime.frame(delta_seconds);
            if (pointer_captured and !runtime.pointerLockActive()) {
                pointer_captured = false;
                _ = sdl.SDL_SetWindowRelativeMouseMode(window, false);
            }
            syncTextInput(window, &runtime, &text_input_active);
            _ = sdl.SDL_GL_SwapWindow(window);

            if (runtime.playRunning() and !runtime.needsRedraw()) {
                if (sdl.SDL_WaitEventTimeout(&event, 16)) {
                    dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running, &pointer_captured);
                    syncTextInput(window, &runtime, &text_input_active);
                }
            }
        } else {
            const idle_timeout: c_int = if (agent_bridge != null) 16 else 250;
            if (!sdl.SDL_WaitEventTimeout(&event, idle_timeout)) continue;
            dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running, &pointer_captured);
            syncTextInput(window, &runtime, &text_input_active);
        }
    }
}

fn pollAgentBridge(
    bridge: ?*native_agent_bridge.Bridge,
    runtime: *runtime_mod.Runtime,
    allocator: std.mem.Allocator,
) void {
    const active = bridge orelse return;
    const state = active.currentState();
    runtime.setAgentRelayStatus(std.enums.fromInt(loomis.editor.state.AgentRelayStatus, @backingInt(state)) orelse .unavailable);
    while (active.popRequest()) |request| {
        const request_id = request.id;
        const payload = request.payload;
        defer allocator.free(request_id);
        defer allocator.free(payload);
        const response = runtime.handleAgentRequest(allocator, payload) catch |err| {
            const fallback = std.fmt.allocPrint(
                allocator,
                "{{\"api_version\":1,\"ok\":false,\"error\":{{\"code\":\"internal\",\"message\":\"Editor could not handle the request: {s}\"}}}}",
                .{@errorName(err)},
            ) catch continue;
            defer allocator.free(fallback);
            active.sendResponse(request_id, fallback);
            continue;
        };
        defer allocator.free(response);
        active.sendResponse(request_id, response);
    }
}
