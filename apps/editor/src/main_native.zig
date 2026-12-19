//! Native SDL3 + OpenGL 3.3 host for the Loomis editor.
//!
//! SDL owns the window, the single OpenGL context, and raw input. The Loomis runtime owns the
//! project session, authored scene, preview/play worlds, and the real RHI viewport; RmlUi
//! renders retained chrome over that viewport through the shared GL context. Redraws are
//! event-driven while editing and only run continuously while play mode is active.

const std = @import("std");
const sdl = @import("sdl3");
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
        sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED, sdl.SDL_EVENT_WINDOW_RESIZED => {
            if (sdl.SDL_GetWindowSizeInPixels(window, pixel_width, pixel_height)) {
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
            runtime.wheel(event.wheel.x, -event.wheel.y);
        },
        sdl.SDL_EVENT_WINDOW_MOUSE_LEAVE => {
            runtime.pointerLeave();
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

fn scenePathFromManifest(manifest_bytes: []const u8, buffer: []u8) []const u8 {
    var lines = std.mem.splitScalar(u8, manifest_bytes, '\n');
    while (lines.next()) |raw_line| {
        const comment = std.mem.indexOfScalar(u8, raw_line, '#') orelse raw_line.len;
        const line = std.mem.trim(u8, raw_line[0..comment], " \t\r");
        if (!std.mem.startsWith(u8, line, "scene")) continue;
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..equals], " \t"), "scene")) continue;
        const value = std.mem.trim(u8, line[equals + 1 ..], " \t");
        if (value.len > 0 and value.len <= buffer.len) {
            @memcpy(buffer[0..value.len], value);
            return buffer[0..value.len];
        }
    }
    const fallback = "scenes/main.scene";
    @memcpy(buffer[0..fallback.len], fallback);
    return buffer[0..fallback.len];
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

fn runSmoke(runtime: *runtime_mod.Runtime) !void {
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugNodeCount() == 6, "smoke: six authored nodes loaded");
    try smokeExpect(runtime.debugSelectedIndex() == -1, "smoke: no initial selection");
    try smokeExpect(runtime.debugMeshesDrawn() >= 3, "smoke: real RHI viewport drew meshes");

    smokeClick(runtime, 120, 192);
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Crate"), "smoke: scene graph click selects Crate");

    smokeClick(runtime, 1120, 132);
    smokeSelectAllAndType(runtime, "Native Crate");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Native Crate"), "smoke: inspector rename commits");
    try smokeExpect(runtime.debugDirty() and runtime.debugCanUndo(), "smoke: edit marks dirty and builds history");

    smokeClick(runtime, 1066, 279);
    smokeSelectAllAndType(runtime, "2.5");
    try smokeExpect(@abs(runtime.debugSelectedX() - 2.5) < 0.001, "smoke: transform edit updates authored preview");
    try smokeExpect(runtime.debugMeshesDrawn() >= 3, "smoke: preview still renders after edit");
    smokeClick(runtime, 1147, 22);
    try smokeExpect(@abs(runtime.debugSelectedX()) < 0.001, "smoke: undo restores transform");
    smokeClick(runtime, 1201, 22);
    try smokeExpect(@abs(runtime.debugSelectedX() - 2.5) < 0.001, "smoke: redo reapplies transform");

    smokeClick(runtime, 982, 66);
    smokeClick(runtime, 1069, 197);
    try smokeExpect(runtime.debugGizmo() == 2, "smoke: rotate gizmo selection");

    smokeClick(runtime, 60, 750);
    try smokeExpect(runtime.debugNodeCount() == 7 and std.mem.eql(u8, runtime.debugSelectedName(), "Cube 2"), "smoke: add cube command");
    smokeClick(runtime, 178, 750);
    try smokeExpect(runtime.debugNodeCount() == 6, "smoke: delete node command");
    smokeClick(runtime, 1147, 22);
    try smokeExpect(runtime.debugNodeCount() == 7, "smoke: undo delete restores node");

    smokeClick(runtime, 1237, 66);
    smokeClick(runtime, 976, 135);
    try smokeExpect(!runtime.debugDirty(), "smoke: save clears dirty in memory");
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Saved scene"), "smoke: save status");

    smokeClick(runtime, 1255, 22);
    try smokeExpect(runtime.debugPlaying(), "smoke: play mode starts forked world");
    try smokeExpect(runtime.needsRedraw(), "smoke: play mode keeps redraw active");
    smokeClick(runtime, 1255, 22);
    try smokeExpect(!runtime.debugPlaying(), "smoke: play mode stops and discards fresh world");

    runtime.resize(390, 780);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugMobile(), "smoke: narrow viewport switches to mobile layout");
    try smokeExpect(!runtime.debugDrawerOpen(), "smoke: mobile drawer starts closed (viewport-first)");
    smokeClick(runtime, 30, 22);
    try smokeExpect(runtime.debugDrawerOpen(), "smoke: mobile Menu opens drawer");
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var smoke = false;
    var positional: [2][]const u8 = undefined;
    var positional_count: usize = 0;
    for (args[1..]) |argument| {
        if (std.mem.eql(u8, argument, "--smoke")) {
            smoke = true;
        } else if (positional_count < positional.len) {
            positional[positional_count] = argument;
            positional_count += 1;
        }
    }
    const project_dir: []const u8 = if (positional_count >= 1) positional[0] else "apps/editor/project";
    const font_path: []const u8 = if (positional_count >= 2) positional[1] else "apps/editor/assets/LatoLatin-Regular.ttf";

    const manifest_path = try std.fs.path.join(arena, &.{ project_dir, "loomis.project" });
    const manifest_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, manifest_path, arena, .limited(4 * 1024 * 1024));
    var scene_path_buffer: [256]u8 = undefined;
    const scene_path = scenePathFromManifest(manifest_bytes, &scene_path_buffer);
    const scene_full_path = try std.fs.path.join(arena, &.{ project_dir, scene_path });
    const scene_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, scene_full_path, arena, .limited(32 * 1024 * 1024));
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

    var runtime: runtime_mod.Runtime = undefined;
    try runtime.init(
        pixel_width,
        pixel_height,
        if (smoke) null else init.io,
        project_dir,
        manifest_bytes,
        scene_path,
        scene_bytes,
        font_bytes,
    );
    defer runtime.deinit();

    if (smoke) {
        runSmoke(&runtime) catch |err| {
            std.debug.print("editor native smoke failed: {s}\n", .{@errorName(err)});
            return err;
        };
        return;
    }

    _ = sdl.SDL_StartTextInput(window);
    defer _ = sdl.SDL_StopTextInput(window);

    var running = true;
    var event: sdl.SDL_Event = undefined;
    var previous_ticks = sdl.SDL_GetTicks();
    while (running) {
        if (runtime.needsRedraw() or runtime.playing()) {
            while (sdl.SDL_PollEvent(&event)) {
                dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running);
                if (!running) break;
            }
            if (!running) break;

            const now = sdl.SDL_GetTicks();
            const delta_seconds: f32 = if (runtime.playing())
                @as(f32, @floatFromInt(@min(now -% previous_ticks, 50))) / 1000.0
            else
                0;
            previous_ticks = now;
            _ = runtime.frame(delta_seconds);
            _ = sdl.SDL_GL_SwapWindow(window);

            if (runtime.playing() and !runtime.needsRedraw()) {
                if (sdl.SDL_WaitEventTimeout(&event, 16)) {
                    dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running);
                }
            }
        } else {
            if (!sdl.SDL_WaitEvent(&event)) continue;
            dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running);
        }
    }
}
