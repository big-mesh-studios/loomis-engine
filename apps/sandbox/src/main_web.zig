//! Browser entry points for the Phase 3 sandbox.

const runtime_mod = @import("runtime.zig");

var runtime: runtime_mod.Runtime = undefined;

export fn loomis_init(width: i32, height: i32) void {
    runtime.init(width, height) catch {};
}

export fn loomis_resize(width: i32, height: i32) void {
    runtime.resize(width, height);
}

export fn loomis_pointer_move(_: f32, _: f32) void {}
export fn loomis_pointer_down(_: f32, _: f32) void {}
export fn loomis_pointer_up(_: f32, _: f32) void {}

export fn loomis_char_input(code_point: u32) void {
    runtime.charInput(code_point);
}

export fn loomis_special_key(code: u32) void {
    // Enter also toggles the active camera; arrows/backspace are unused by the sandbox.
    if (code == 4) runtime.charInput(' ');
}

export fn loomis_frame(delta_seconds: f32) void {
    runtime.frame(delta_seconds);
}
