//! Native SDL3 + OpenGL 3.3 host for the Loomis Animal Hospital proof slice.

const std = @import("std");
const sdl = @import("sdl3");
const runtime_mod = @import("runtime.zig");
const native_platform = @import("native_platform");
const native_gl = native_platform.gl;
const native_audio = native_platform.audio;

fn printSdlError(context: []const u8) void {
    std.debug.print("loomis: {s}: {s}\n", .{ context, std.mem.span(sdl.SDL_GetError()) });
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

fn heldKeyCode(key: sdl.SDL_Keycode) ?u32 {
    if (key == sdl.SDLK_W) return 87;
    if (key == sdl.SDLK_A) return 65;
    if (key == sdl.SDLK_S) return 83;
    if (key == sdl.SDLK_D) return 68;
    if (key == sdl.SDLK_E) return 69;
    if (key == sdl.SDLK_F) return 70;
    if (key == sdl.SDLK_TAB) return 9;
    if (key == sdl.SDLK_1) return 49;
    if (key == sdl.SDLK_2) return 50;
    if (key == sdl.SDLK_3) return 51;
    if (key == sdl.SDLK_UP) return 38;
    if (key == sdl.SDLK_DOWN) return 40;
    if (key == sdl.SDLK_LEFT) return 37;
    if (key == sdl.SDLK_RIGHT) return 39;
    return null;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const pack_path: []const u8 = if (args.len >= 2) args[1] else "zig-out/animal-hospital-project/animal_hospital.pack";
    const pack_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, pack_path, arena, .limited(256 * 1024 * 1024));
    const script_path: []const u8 = if (args.len >= 3) args[2] else "apps/animal-hospital/project/scripts/main.luau";
    const scene_path: []const u8 = if (args.len >= 4) args[3] else "apps/animal-hospital/project/scenes/hospital.scene";
    const level_path: []const u8 = if (args.len >= 5) args[4] else "apps/animal-hospital/project/levels/hospital.llevel";
    const font_path: []const u8 = if (args.len >= 6) args[5] else "apps/editor/assets/LatoLatin-Regular.ttf";
    const scene_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, scene_path, arena, .limited(16 * 1024 * 1024));
    const level_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, level_path, arena, .limited(4 * 1024 * 1024));
    const font_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, font_path, arena, .limited(4 * 1024 * 1024));

    try require(sdl.SDL_Init(sdl.SDL_INIT_VIDEO), "SDL_Init");
    defer sdl.SDL_Quit();

    try setGlAttribute(sdl.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_MINOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_PROFILE_MASK, sdl.SDL_GL_CONTEXT_PROFILE_CORE);
    try setGlAttribute(sdl.SDL_GL_DOUBLEBUFFER, 1);
    try setGlAttribute(sdl.SDL_GL_DEPTH_SIZE, 24);

    const window = sdl.SDL_CreateWindow(
        "Loomis Animal Hospital",
        960,
        640,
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
    native_audio.init();

    var pixel_width: c_int = 0;
    var pixel_height: c_int = 0;
    try require(
        sdl.SDL_GetWindowSizeInPixels(window, &pixel_width, &pixel_height),
        "SDL_GetWindowSizeInPixels",
    );

    var runtime: runtime_mod.Runtime = undefined;
    try runtime.init(pixel_width, pixel_height, pack_bytes, scene_bytes, level_bytes, font_bytes);
    const script_allocator = std.heap.page_allocator;
    const ScriptWatch = struct {
        name: [64]u8 = @splat(0),
        path: []u8 = &.{},
        current: []u8 = &.{},
    };
    var watches: [16]ScriptWatch = undefined;
    var watch_count: usize = 0;
    const scripts_dir = std.fs.path.dirname(script_path) orelse ".";
    for (0..runtime.scriptCount()) |index| {
        if (watch_count >= watches.len) break;
        const name = runtime.scriptName(@intCast(index)) orelse continue;
        var watch = ScriptWatch{};
        const length = @min(name.len, watch.name.len - 1);
        @memcpy(watch.name[0..length], name[0..length]);
        const file_name = std.fmt.allocPrint(script_allocator, "{s}.luau", .{name}) catch continue;
        defer script_allocator.free(file_name);
        watch.path = std.fs.path.join(script_allocator, &.{ scripts_dir, file_name }) catch continue;
        watch.current = std.Io.Dir.cwd().readFileAlloc(init.io, watch.path, script_allocator, .limited(1024 * 1024)) catch try script_allocator.dupe(u8, "");
        watches[watch_count] = watch;
        watch_count += 1;
    }

    var fixed_step: ?f32 = null;
    var fixed_frames: ?u32 = null;
    for (args[1..]) |argument| {
        if (std.mem.startsWith(u8, argument, "--fixed-step=")) {
            fixed_step = std.fmt.parseFloat(f32, argument[13..]) catch null;
        } else if (std.mem.startsWith(u8, argument, "--fixed-frames=")) {
            fixed_frames = std.fmt.parseInt(u32, argument[15..], 10) catch null;
        }
    }
    if (fixed_step) |step| {
        if (fixed_frames) |frames| {
            var frame_index: u32 = 0;
            while (frame_index < frames) : (frame_index += 1) runtime.frame(step);
            return;
        }
    }

    var running = true;
    var event: sdl.SDL_Event = undefined;
    var previous_ticks = sdl.SDL_GetTicks();
    var last_script_check = previous_ticks;
    var pointer_captured = false;

    while (running) {
        while (sdl.SDL_PollEvent(&event)) {
            switch (event.type) {
                sdl.SDL_EVENT_QUIT => running = false,
                sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED, sdl.SDL_EVENT_WINDOW_RESIZED => {
                    if (sdl.SDL_GetWindowSizeInPixels(window, &pixel_width, &pixel_height)) {
                        runtime.resize(pixel_width, pixel_height);
                    }
                },
                sdl.SDL_EVENT_KEY_DOWN => {
                    if (heldKeyCode(event.key.key)) |code| {
                        runtime.keyEvent(code, true);
                        continue;
                    }
                    if (event.key.repeat) continue;
                    switch (event.key.key) {
                        sdl.SDLK_SPACE => runtime.charInput(' '),
                        sdl.SDLK_RETURN, sdl.SDLK_KP_ENTER => runtime.confirm(),
                        sdl.SDLK_ESCAPE => {
                            // Escape releases pointer lock and remains available for in-game UI
                            // shortcuts; the window close button ends the game.
                            if (pointer_captured) {
                                pointer_captured = false;
                                _ = sdl.SDL_SetWindowRelativeMouseMode(window, false);
                            }
                        },
                        else => {},
                    }
                },
                sdl.SDL_EVENT_KEY_UP => {
                    if (heldKeyCode(event.key.key)) |code| runtime.keyEvent(code, false);
                },
                sdl.SDL_EVENT_MOUSE_MOTION => {
                    if (pointer_captured) {
                        runtime.pointerLook(event.motion.xrel, event.motion.yrel);
                    }
                },
                sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
                    if (event.button.button == sdl.SDL_BUTTON_LEFT) {
                        if (runtime.pointerLockActive()) {
                            pointer_captured = true;
                            _ = sdl.SDL_SetWindowRelativeMouseMode(window, true);
                        }
                        runtime.pointerDown();
                    }
                },
                sdl.SDL_EVENT_WINDOW_FOCUS_LOST => {
                    runtime.clearKeys();
                    pointer_captured = false;
                    _ = sdl.SDL_SetWindowRelativeMouseMode(window, false);
                },
                else => {},
            }
        }

        if (!running) break;
        const now = sdl.SDL_GetTicks();
        if (now - last_script_check >= 500) {
            last_script_check = now;
            for (watches[0..watch_count]) |*watch| {
                if (std.Io.Dir.cwd().readFileAlloc(init.io, watch.path, script_allocator, .limited(1024 * 1024))) |new_source| {
                    if (!std.mem.eql(u8, new_source, watch.current)) {
                        _ = runtime.reloadScript(std.mem.sliceTo(&watch.name, 0), new_source);
                        script_allocator.free(watch.current);
                        watch.current = new_source;
                    } else {
                        script_allocator.free(new_source);
                    }
                } else |_| {}
            }
        }
        const delta_seconds: f32 = fixed_step orelse @as(f32, @floatFromInt(now - previous_ticks)) / 1000.0;
        previous_ticks = now;
        runtime.frame(delta_seconds);
        if (pointer_captured and !runtime.pointerLockActive()) {
            pointer_captured = false;
            _ = sdl.SDL_SetWindowRelativeMouseMode(window, false);
        }
        _ = sdl.SDL_GL_SwapWindow(window);
    }
}
