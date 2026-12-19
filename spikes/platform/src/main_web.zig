//! Browser/wasm entry points for the Phase 0 platform spike.
//!
//! web/host.js loads the wasm module, supplies the `loomis_gl_*` imports (WebGL2) and
//! `loomis_log`, and calls these exports from canvas events and requestAnimationFrame.

const app_mod = @import("app.zig");
const runtime_mod = @import("runtime.zig");

var runtime: runtime_mod.Runtime = .{};

export fn loomis_init(width: i32, height: i32) void {
    runtime.init(width, height, .web);
}

export fn loomis_resize(width: i32, height: i32) void {
    runtime.resize(width, height);
}

export fn loomis_pointer_move(x: f32, y: f32) void {
    runtime.pointerMove(x, y);
}

export fn loomis_pointer_down(x: f32, y: f32) void {
    runtime.pointerDown(x, y);
}

export fn loomis_pointer_up(x: f32, y: f32) void {
    runtime.pointerUp(x, y);
}

export fn loomis_char_input(code_point: u32) void {
    runtime.charInput(code_point);
}

export fn loomis_special_key(code: u32) void {
    runtime.specialKey(switch (code) {
        1 => .backspace,
        2 => .left,
        3 => .right,
        4 => .enter,
        5 => .escape,
        else => return,
    });
}

export fn loomis_frame() void {
    runtime.frame();
}
