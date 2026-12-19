//! Native SDL3 + OpenGL 3.3 host for the RmlUi retained-UI spike.
//!
//! SDL owns the window, GL context, and raw input. All widget/layout/rendering work lives in the
//! C++ facade (behind a Loomis-owned C ABI), and this host only translates SDL events and
//! presents frames when the facade reports a dirty UI.

const std = @import("std");
const sdl = @import("sdl3");

extern fn loomis_ui_init(width: i32, height: i32, font_path: [*]const u8, font_path_length: c_int) c_int;
extern fn loomis_ui_shutdown() void;
extern fn loomis_ui_resize(width: i32, height: i32) void;
extern fn loomis_ui_is_dirty() c_int;
extern fn loomis_ui_frame() c_int;
extern fn loomis_ui_pointer_move(x: f64, y: f64) void;
extern fn loomis_ui_pointer_down(x: f64, y: f64, button: c_int) void;
extern fn loomis_ui_pointer_up(x: f64, y: f64, button: c_int) void;
extern fn loomis_ui_pointer_leave() void;
extern fn loomis_ui_wheel(dx: f64, dy: f64) void;
extern fn loomis_ui_key_down(key: c_int, modifiers: c_int) void;
extern fn loomis_ui_key_up(key: c_int, modifiers: c_int) void;
extern fn loomis_ui_text_input(text: [*]const u8, length: c_int) void;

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
    std.debug.print("loomis-rmlui: {s}: {s}\n", .{ context, std.mem.span(sdl.SDL_GetError()) });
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

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const font_path: []const u8 = if (args.len >= 2) args[1] else "spikes/rmlui/assets/LatoLatin-Regular.ttf";

    try require(sdl.SDL_Init(sdl.SDL_INIT_VIDEO), "SDL_Init");
    defer sdl.SDL_Quit();

    try setGlAttribute(sdl.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_MINOR_VERSION, 3);
    try setGlAttribute(sdl.SDL_GL_CONTEXT_PROFILE_MASK, sdl.SDL_GL_CONTEXT_PROFILE_CORE);
    try setGlAttribute(sdl.SDL_GL_DOUBLEBUFFER, 1);
    try setGlAttribute(sdl.SDL_GL_DEPTH_SIZE, 24);
    try setGlAttribute(sdl.SDL_GL_STENCIL_SIZE, 8);

    const window = sdl.SDL_CreateWindow(
        "Loomis RmlUi Spike",
        1100,
        700,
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

    var pixel_width: c_int = 0;
    var pixel_height: c_int = 0;
    try require(
        sdl.SDL_GetWindowSizeInPixels(window, &pixel_width, &pixel_height),
        "SDL_GetWindowSizeInPixels",
    );

    if (loomis_ui_init(pixel_width, pixel_height, font_path.ptr, @intCast(font_path.len)) == 0) {
        std.debug.print("loomis-rmlui: UI initialisation failed\n", .{});
        return error.UiInitFailed;
    }
    defer loomis_ui_shutdown();

    _ = sdl.SDL_StartTextInput(window);
    defer _ = sdl.SDL_StopTextInput(window);

    var running = true;
    var event: sdl.SDL_Event = undefined;
    while (running) {
        if (loomis_ui_is_dirty() != 0) {
            if (loomis_ui_frame() != 0) _ = sdl.SDL_GL_SwapWindow(window);
        }

        if (!sdl.SDL_WaitEvent(&event)) continue;
        var poll_more = true;
        while (poll_more) {
            switch (event.type) {
                sdl.SDL_EVENT_QUIT => {
                    running = false;
                    poll_more = false;
                },
                sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED, sdl.SDL_EVENT_WINDOW_RESIZED => {
                    if (sdl.SDL_GetWindowSizeInPixels(window, &pixel_width, &pixel_height)) {
                        loomis_ui_resize(pixel_width, pixel_height);
                    }
                },
                sdl.SDL_EVENT_MOUSE_MOTION => {
                    loomis_ui_pointer_move(event.motion.x, event.motion.y);
                },
                sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
                    const button = mapButton(event.button.button);
                    if (button >= 0) loomis_ui_pointer_down(event.button.x, event.button.y, button);
                },
                sdl.SDL_EVENT_MOUSE_BUTTON_UP => {
                    const button = mapButton(event.button.button);
                    if (button >= 0) loomis_ui_pointer_up(event.button.x, event.button.y, button);
                },
                sdl.SDL_EVENT_MOUSE_WHEEL => {
                    loomis_ui_wheel(event.wheel.x, -event.wheel.y);
                },
                sdl.SDL_EVENT_WINDOW_MOUSE_LEAVE => {
                    loomis_ui_pointer_leave();
                },
                sdl.SDL_EVENT_TEXT_INPUT => {
                    if (event.text.text) |text| {
                        const len = std.mem.len(@as([*:0]const u8, @ptrCast(text)));
                        if (len > 0) loomis_ui_text_input(@ptrCast(text), @intCast(len));
                    }
                },
                sdl.SDL_EVENT_KEY_DOWN => {
                    const key = mapKey(event.key.key);
                    if (key != 0) loomis_ui_key_down(key, mapModifiers(event.key.mod));
                },
                sdl.SDL_EVENT_KEY_UP => {
                    const key = mapKey(event.key.key);
                    if (key != 0) loomis_ui_key_up(key, mapModifiers(event.key.mod));
                },
                else => {},
            }
            if (!running) break;
            poll_more = sdl.SDL_PollEvent(&event);
        }
    }
}
