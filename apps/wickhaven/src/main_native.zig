//! Standalone native SDL3 + OpenGL 3.3 player host for Wickhaven's Last Light.
//!
//! The host owns only the window, GL context, and SDL input plumbing; the shared Loomis
//! runtime loads the authored project, runs the game shell in standalone player mode, and
//! provides scene/tilemap/UI rendering, Luau scripting, durable saves, and mixed audio.

const std = @import("std");
const sdl = @import("sdl3");
const runtime_mod = @import("editor_runtime");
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
    std.debug.print("wickhaven: {s}: {s}\n", .{ context, std.mem.span(sdl.SDL_GetError()) });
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

fn scaledPointer(window: *sdl.SDL_Window, x: f32, y: f32, pixel_width: i32, pixel_height: i32) struct { x: f32, y: f32 } {
    var logical_width: c_int = 0;
    var logical_height: c_int = 0;
    if (!sdl.SDL_GetWindowSize(window, &logical_width, &logical_height) or logical_width <= 0 or logical_height <= 0) {
        return .{ .x = x, .y = y };
    }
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
            const point = scaledPointer(window, event.motion.x, event.motion.y, pixel_width.*, pixel_height.*);
            runtime.pointerMove(point.x, point.y);
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
            const button = mapButton(event.button.button);
            if (button >= 0) {
                const point = scaledPointer(window, event.button.x, event.button.y, pixel_width.*, pixel_height.*);
                runtime.pointerDownWithModifiers(point.x, point.y, button, mapModifiers(sdl.SDL_GetModState()));
            }
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_UP => {
            const button = mapButton(event.button.button);
            if (button >= 0) {
                const point = scaledPointer(window, event.button.x, event.button.y, pixel_width.*, pixel_height.*);
                runtime.pointerUp(point.x, point.y, button);
            }
        },
        sdl.SDL_EVENT_WINDOW_MOUSE_LEAVE => runtime.pointerLeave(),
        sdl.SDL_EVENT_WINDOW_FOCUS_LOST => runtime.clearPlayInput(),
        sdl.SDL_EVENT_KEY_DOWN => {
            if (event.key.repeat) return;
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

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var project_dir: []const u8 = "apps/wickhaven/project";
    var font_path: []const u8 = "apps/editor/assets/LatoLatin-Regular.ttf";
    var pack_path: ?[]const u8 = null;
    var positional: [2][]const u8 = undefined;
    var positional_count: usize = 0;
    var argument_index: usize = 1;
    while (argument_index < args.len) : (argument_index += 1) {
        const argument = args[argument_index];
        if (std.mem.eql(u8, argument, "--pack")) {
            if (argument_index + 1 >= args.len) return error.MissingPackPath;
            argument_index += 1;
            pack_path = args[argument_index];
        } else if (std.mem.startsWith(u8, argument, "--pack=")) {
            pack_path = argument["--pack=".len..];
        } else if (positional_count < positional.len) {
            positional[positional_count] = argument;
            positional_count += 1;
        }
    }
    if (positional_count >= 1) project_dir = positional[0];
    if (positional_count >= 2) font_path = positional[1];

    var files = try runtime_mod.readProjectFiles(std.heap.page_allocator, init.io, project_dir);
    defer files.deinit();
    const font_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, font_path, arena, .limited(8 * 1024 * 1024));
    const pack_data: []const u8 = if (pack_path) |path|
        try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(256 * 1024 * 1024))
    else
        &.{};

    _ = sdl.SDL_SetAppMetadata("Wickhaven's Last Light", "0.1.0", "dev.loomis.wickhaven");
    try require(sdl.SDL_Init(sdl.SDL_INIT_VIDEO), "SDL_Init");
    defer sdl.SDL_Quit();

    try setGlAttribute(sdl.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_MINOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_PROFILE_MASK, sdl.SDL_GL_CONTEXT_PROFILE_CORE);
    try setGlAttribute(sdl.SDL_GL_DOUBLEBUFFER, 1);
    try setGlAttribute(sdl.SDL_GL_DEPTH_SIZE, 24);
    try setGlAttribute(sdl.SDL_GL_STENCIL_SIZE, 8);

    const window = sdl.SDL_CreateWindow(
        "Wickhaven's Last Light",
        960,
        576,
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
    try require(sdl.SDL_GetWindowSizeInPixels(window, &pixel_width, &pixel_height), "SDL_GetWindowSizeInPixels");

    var runtime: runtime_mod.Runtime = undefined;
    try runtime.init(
        pixel_width,
        pixel_height,
        windowDpr(window, pixel_width, pixel_height),
        init.io,
        project_dir,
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
        font_bytes,
    );
    defer runtime.deinit();
    runtime.setProcessIo(init.io);

    if (!runtime.startPlayerMode()) {
        std.debug.print("wickhaven: failed to start player mode: {s}\n", .{runtime.debugStatus()});
        return error.PlayerStartFailed;
    }

    var running = true;
    var event: sdl.SDL_Event = undefined;
    var previous_ticks = sdl.SDL_GetTicks();
    while (running) {
        while (sdl.SDL_PollEvent(&event)) {
            dispatchEvent(&event, &runtime, window, &pixel_width, &pixel_height, &running);
            if (!running) break;
        }
        if (!running) break;
        const now = sdl.SDL_GetTicks();
        const delta_seconds: f32 = @as(f32, @floatFromInt(@min(now -% previous_ticks, 50))) / 1000.0;
        previous_ticks = now;
        _ = runtime.frame(delta_seconds);
        _ = sdl.SDL_GL_SwapWindow(window);
    }
}
