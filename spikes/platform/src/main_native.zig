//! Native SDL3 + OpenGL 3.3 host for the Phase 0 platform spike.
//!
//! SDL supplies the window, context, input events, and vsync. The app and renderer are the
//! same modules used by the wasm build; native_gl.zig supplies the GL call wrappers.

const std = @import("std");
const sdl = @import("sdl3");

const app_mod = @import("app.zig");
const runtime_mod = @import("runtime.zig");
const native_gl = @import("native_gl.zig");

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

fn specialKey(key: sdl.SDL_Keycode) ?app_mod.SpecialKey {
    if (key == sdl.SDLK_BACKSPACE) return .backspace;
    if (key == sdl.SDLK_LEFT) return .left;
    if (key == sdl.SDLK_RIGHT) return .right;
    if (key == sdl.SDLK_RETURN or key == sdl.SDLK_KP_ENTER) return .enter;
    if (key == sdl.SDLK_ESCAPE) return .escape;
    return null;
}

pub fn main(init: std.process.Init) !void {
    _ = init;

    try require(sdl.SDL_Init(sdl.SDL_INIT_VIDEO), "SDL_Init");
    defer sdl.SDL_Quit();

    try setGlAttribute(sdl.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_MINOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_PROFILE_MASK, sdl.SDL_GL_CONTEXT_PROFILE_CORE);
    try setGlAttribute(sdl.SDL_GL_DOUBLEBUFFER, 1);

    const window = sdl.SDL_CreateWindow(
        "Loomis Phase 0",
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
    // Vsync is a hint. If the driver ignores it, the loop still runs correctly.
    _ = sdl.SDL_GL_SetSwapInterval(1);

    native_gl.load() catch return error.GlLoadFailed;

    var pixel_width: c_int = 0;
    var pixel_height: c_int = 0;
    try require(
        sdl.SDL_GetWindowSizeInPixels(window, &pixel_width, &pixel_height),
        "SDL_GetWindowSizeInPixels",
    );

    var runtime: runtime_mod.Runtime = .{};
    runtime.init(pixel_width, pixel_height, .native);

    _ = sdl.SDL_StartTextInput(window);
    defer _ = sdl.SDL_StopTextInput(window);

    var running = true;
    var event: sdl.SDL_Event = undefined;

    while (running) {
        while (sdl.SDL_PollEvent(&event)) {
            switch (event.type) {
                sdl.SDL_EVENT_QUIT => running = false,
                sdl.SDL_EVENT_WINDOW_RESIZED, sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED => {
                    if (sdl.SDL_GetWindowSizeInPixels(window, &pixel_width, &pixel_height)) {
                        runtime.resize(pixel_width, pixel_height);
                    }
                },
                sdl.SDL_EVENT_MOUSE_MOTION => {
                    runtime.pointerMove(event.motion.x, event.motion.y);
                },
                sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
                    if (event.button.button == sdl.SDL_BUTTON_LEFT) {
                        runtime.pointerDown(event.button.x, event.button.y);
                    }
                },
                sdl.SDL_EVENT_MOUSE_BUTTON_UP => {
                    if (event.button.button == sdl.SDL_BUTTON_LEFT) {
                        runtime.pointerUp(event.button.x, event.button.y);
                    }
                },
                sdl.SDL_EVENT_TEXT_INPUT => {
                    if (event.text.text) |text| {
                        var index: usize = 0;
                        while (text[index] != 0) : (index += 1) {
                            runtime.charInput(text[index]);
                        }
                    }
                },
                sdl.SDL_EVENT_KEY_DOWN => {
                    if (specialKey(event.key.key)) |key| runtime.specialKey(key);
                },
                else => {},
            }
        }

        if (!running) break;
        runtime.frame();
        _ = sdl.SDL_GL_SwapWindow(window);
    }
}
