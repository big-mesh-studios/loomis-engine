//! Browser entry points for the Loomis editor.
//!
//! The freestanding Zig module owns the project/editor state, preview/play worlds, and the
//! Loomis RHI viewport. The minimal JS host supplies WebGL2 through `loomis_gl_*` and forwards
//! the retained RmlUi facade calls to the co-loaded Emscripten UI module on the same canvas
//! context.

const std = @import("std");
const runtime_mod = @import("runtime.zig");

var runtime: runtime_mod.Runtime = undefined;
var initialized = false;
var error_buffer: [128]u8 = @splat(0);
var error_length: usize = 0;

fn setError(err: anyerror) void {
    const name = @errorName(err);
    const length = @min(name.len, error_buffer.len);
    @memcpy(error_buffer[0..length], name[0..length]);
    error_length = length;
}

export fn loomis_alloc(size: u32) u32 {
    const memory = std.heap.page_allocator.alloc(u8, size) catch return 0;
    return @intCast(@intFromPtr(memory.ptr));
}

export fn loomis_free(pointer: u32, size: u32) void {
    const memory: [*]u8 = @ptrFromInt(pointer);
    std.heap.page_allocator.free(memory[0..size]);
}

export fn loomis_editor_init(
    width: i32,
    height: i32,
    manifest_pointer: [*]const u8,
    manifest_length: usize,
    scene_path_pointer: [*]const u8,
    scene_path_length: usize,
    scene_pointer: [*]const u8,
    scene_length: usize,
    font_pointer: [*]const u8,
    font_length: usize,
) i32 {
    if (initialized) return 1;
    runtime.init(
        width,
        height,
        null,
        null,
        manifest_pointer[0..manifest_length],
        scene_path_pointer[0..scene_path_length],
        scene_pointer[0..scene_length],
        font_pointer[0..font_length],
    ) catch |err| {
        setError(err);
        return 0;
    };
    initialized = true;
    return 1;
}

export fn loomis_editor_error_pointer() u32 {
    return @intCast(@intFromPtr(&error_buffer));
}

export fn loomis_editor_error_length() u32 {
    return @intCast(error_length);
}

export fn loomis_editor_resize(width: i32, height: i32) void {
    if (initialized) runtime.resize(width, height);
}

export fn loomis_editor_set_coarse_pointer(coarse: i32) void {
    if (initialized) runtime.setCoarsePointer(coarse != 0);
}

export fn loomis_editor_pointer_move(x: f32, y: f32) void {
    if (initialized) runtime.pointerMove(x, y);
}

export fn loomis_editor_pointer_down(x: f32, y: f32, button: i32) void {
    if (initialized) runtime.pointerDown(x, y, button);
}

export fn loomis_editor_pointer_up(x: f32, y: f32, button: i32) void {
    if (initialized) runtime.pointerUp(x, y, button);
}

export fn loomis_editor_pointer_leave() void {
    if (initialized) runtime.pointerLeave();
}

export fn loomis_editor_wheel(dx: f32, dy: f32) void {
    if (initialized) runtime.wheel(dx, dy);
}

export fn loomis_editor_key_down(key: i32, modifiers: i32) void {
    if (initialized) runtime.keyDown(key, modifiers);
}

export fn loomis_editor_key_up(key: i32, modifiers: i32) void {
    if (initialized) runtime.keyUp(key, modifiers);
}

export fn loomis_editor_text_input_codepoint(codepoint: u32) void {
    if (initialized) runtime.textInputCodepoint(codepoint);
}

export fn loomis_editor_text_input(pointer: [*]const u8, length: usize) void {
    if (initialized) runtime.textInputUtf8(pointer[0..length]);
}

export fn loomis_editor_needs_redraw() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.needsRedraw());
}

export fn loomis_editor_frame(delta_seconds: f32) i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.frame(delta_seconds));
}

export fn loomis_editor_shutdown() void {
    if (!initialized) return;
    runtime.deinit();
    initialized = false;
}

// ---- Read-only state/debug getters for hosts and smoke tests ----

export fn loomis_editor_debug_node_count() i32 {
    if (!initialized) return 0;
    return runtime.debugNodeCount();
}

export fn loomis_editor_debug_selected_index() i32 {
    if (!initialized) return -1;
    return runtime.debugSelectedIndex();
}

export fn loomis_editor_debug_selected_name_pointer() u32 {
    if (!initialized) return 0;
    return @intCast(@intFromPtr(runtime.debugSelectedName().ptr));
}

export fn loomis_editor_debug_selected_name_length() u32 {
    if (!initialized) return 0;
    return @intCast(runtime.debugSelectedName().len);
}

export fn loomis_editor_debug_gizmo() i32 {
    if (!initialized) return 0;
    return runtime.debugGizmo();
}

export fn loomis_editor_debug_playing() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugPlaying());
}

export fn loomis_editor_debug_dirty() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugDirty());
}

export fn loomis_editor_debug_mobile() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugMobile());
}

export fn loomis_editor_debug_drawer_open() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugDrawerOpen());
}

export fn loomis_editor_debug_selected_x() f64 {
    if (!initialized) return 0;
    return runtime.debugSelectedX();
}

export fn loomis_editor_debug_can_undo() i32 {
    if (!initialized) return 0;
    return @intFromBool(runtime.debugCanUndo());
}

export fn loomis_editor_debug_meshes_drawn() i32 {
    if (!initialized) return 0;
    return runtime.debugMeshesDrawn();
}

export fn loomis_editor_debug_status_pointer() u32 {
    if (!initialized) return 0;
    return @intCast(@intFromPtr(runtime.debugStatus().ptr));
}

export fn loomis_editor_debug_status_length() u32 {
    if (!initialized) return 0;
    return @intCast(runtime.debugStatus().len);
}
