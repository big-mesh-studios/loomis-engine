//! Browser entry points for the Phase 3 sandbox.

const std = @import("std");
const runtime_mod = @import("runtime.zig");

var runtime: runtime_mod.Runtime = undefined;

/// Allocate host-provided pack bytes in wasm memory. Returns the wasm pointer as u32, or 0.
export fn loomis_alloc(size: u32) u32 {
    const memory = std.heap.page_allocator.alloc(u8, size) catch return 0;
    return @intCast(@intFromPtr(memory.ptr));
}

export fn loomis_free(pointer: u32, size: u32) void {
    const memory: [*]u8 = @ptrFromInt(pointer);
    std.heap.page_allocator.free(memory[0..size]);
}

export fn loomis_init_with_pack(
    width: i32,
    height: i32,
    package: [*]const u8,
    package_length: usize,
    script: [*]const u8,
    script_length: usize,
) void {
    runtime.init(width, height, package[0..package_length], script[0..script_length]) catch {};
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
    if (code == 4) runtime.charInput(' ');
}

export fn loomis_key_event(code: u32, down: u32) void {
    runtime.keyEvent(code, down != 0);
}

export fn loomis_clear_keys() void {
    runtime.clearKeys();
}

// Direct typed callbacks used by the browser Luau module's JS closures.
export fn loomis_script_input_axis(axis: i32) f64 {
    return runtime.scriptAxis(axis);
}

export fn loomis_script_move_player(dx: f64, dy: f64) void {
    runtime.scriptMove(dx, dy);
}

export fn loomis_script_orbit_camera(yaw: f64, pitch: f64, zoom: f64) void {
    runtime.scriptOrbit(yaw, pitch, zoom);
}

export fn loomis_frame(delta_seconds: f32) void {
    runtime.frame(delta_seconds);
}
