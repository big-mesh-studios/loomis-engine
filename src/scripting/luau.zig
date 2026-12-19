//! Direct native Luau script context wrapper.
//!
//! The C++ bridge (`luau_bridge.cpp`) owns the pinned Luau VM and calls back into Zig through
//! the function pointers in `Host`. Functions exposed to project scripts are registered by the
//! bridge as typed `loomis.*` functions; no JSON or string protocol is used for values.

pub const Host = extern struct {
    userdata: ?*anyopaque = null,
    log_message: ?*const fn (?*anyopaque, [*:0]const u8) callconv(.c) void = null,
    input_axis: ?*const fn (?*anyopaque, i32) callconv(.c) f64 = null,
    move_player: ?*const fn (?*anyopaque, f64, f64) callconv(.c) void = null,
    orbit_camera: ?*const fn (?*anyopaque, f64, f64, f64) callconv(.c) void = null,
    find_entity: ?*const fn (?*anyopaque, [*:0]const u8) callconv(.c) f64 = null,
    get_position2d: ?*const fn (?*anyopaque, f64, *f64, *f64) callconv(.c) c_int = null,
    set_position2d: ?*const fn (?*anyopaque, f64, f64, f64) callconv(.c) c_int = null,
    get_position3d: ?*const fn (?*anyopaque, f64, *f64, *f64, *f64) callconv(.c) c_int = null,
    set_position3d: ?*const fn (?*anyopaque, f64, f64, f64, f64) callconv(.c) c_int = null,
    play_sound: ?*const fn (?*anyopaque, c_int, f64, c_int) callconv(.c) void = null,
    get_field: ?*const fn (?*anyopaque, f64, [*:0]const u8, [*:0]const u8, *f64, *c_int) callconv(.c) c_int = null,
    set_field: ?*const fn (?*anyopaque, f64, [*:0]const u8, [*:0]const u8, c_int, f64, c_int) callconv(.c) c_int = null,
    query_count: ?*const fn (?*anyopaque, ?[*:0]const u8, ?[*:0]const u8, ?[*:0]const u8) callconv(.c) c_int = null,
    query_entity: ?*const fn (?*anyopaque, ?[*:0]const u8, ?[*:0]const u8, ?[*:0]const u8, c_int) callconv(.c) f64 = null,
    despawn: ?*const fn (?*anyopaque, f64) callconv(.c) c_int = null,
    is_alive: ?*const fn (?*anyopaque, f64) callconv(.c) c_int = null,
    spawn: ?*const fn (?*anyopaque) callconv(.c) f64 = null,
    insert: ?*const fn (?*anyopaque, f64, [*:0]const u8) callconv(.c) c_int = null,
    remove: ?*const fn (?*anyopaque, f64, [*:0]const u8) callconv(.c) c_int = null,
    get_vector: ?*const fn (?*anyopaque, f64, [*:0]const u8, [*:0]const u8, [*]f64, c_int) callconv(.c) c_int = null,
    set_vector: ?*const fn (?*anyopaque, f64, [*:0]const u8, [*:0]const u8, [*]const f64, c_int) callconv(.c) c_int = null,
    get_scale3d: ?*const fn (?*anyopaque, f64, *f64, *f64, *f64) callconv(.c) c_int = null,
    set_scale3d: ?*const fn (?*anyopaque, f64, f64, f64, f64) callconv(.c) c_int = null,
    emit_event: ?*const fn (?*anyopaque, [*:0]const u8, c_int, f64, c_int, ?[*:0]const u8) callconv(.c) c_int = null,
    mesh_handle: ?*const fn (?*anyopaque, [*:0]const u8) callconv(.c) f64 = null,
    set_hud: ?*const fn (?*anyopaque, c_int, [*:0]const u8) callconv(.c) void = null,
    set_hud_panel: ?*const fn (?*anyopaque, [*:0]const u8, f64, f64) callconv(.c) void = null,
    load_module: ?*const fn (?*anyopaque, [*:0]const u8, ?[*]u8, c_int) callconv(.c) c_int = null,
};

pub const Context = opaque {};

extern fn loomis_luau_context_create(
    host: *const Host,
    name: [*]const u8,
    name_length: usize,
    source: [*]const u8,
    length: usize,
    error_buffer: [*]u8,
    error_capacity: usize,
) ?*Context;
extern fn loomis_luau_context_update(context: *Context, entity: f64, dt: f64) c_int;
extern fn loomis_luau_context_start(context: *Context, entity: f64) c_int;
extern fn loomis_luau_context_destroy_entity(context: *Context, entity: f64) c_int;
extern fn loomis_luau_context_frame(context: *Context, dt: f64) c_int;
extern fn loomis_luau_context_advance(context: *Context, dt: f64) c_int;
extern fn loomis_luau_context_dispatch_event(
    context: *Context,
    name: [*]const u8,
    name_length: usize,
    kind: c_int,
    number: f64,
    boolean: c_int,
    text: [*]const u8,
    text_length: usize,
) c_int;
extern fn loomis_luau_context_validate_source(
    name: [*]const u8,
    name_length: usize,
    source: [*]const u8,
    length: usize,
    error_buffer: [*]u8,
    error_capacity: usize,
) c_int;
extern fn loomis_luau_context_reload(
    context: *Context,
    name: [*]const u8,
    name_length: usize,
    source: [*]const u8,
    length: usize,
    entity: f64,
    error_buffer: [*]u8,
    error_capacity: usize,
) c_int;
extern fn loomis_luau_context_set_budget(context: *Context, check_budget: c_int, time_budget_seconds: f64) void;
extern fn loomis_luau_context_set_memory_budget(context: *Context, budget_bytes: f64) void;
extern fn loomis_luau_context_destroy(context: *Context) void;

pub fn create(host: *const Host, name: []const u8, source: []const u8, error_buffer: []u8) ?*Context {
    return loomis_luau_context_create(
        host,
        name.ptr,
        name.len,
        source.ptr,
        source.len,
        error_buffer.ptr,
        error_buffer.len,
    );
}

/// Configure per-entry safeguards. Zero disables either budget; negative values are treated as 0.
pub fn setBudget(context: *Context, check_budget: c_int, time_budget_seconds: f64) void {
    loomis_luau_context_set_budget(context, check_budget, time_budget_seconds);
}

/// Optional per-VM memory budget in bytes. Zero or negative disables the limit.
pub fn setMemoryBudget(context: *Context, budget_bytes: f64) void {
    loomis_luau_context_set_memory_budget(context, budget_bytes);
}

/// Returns true when the lifecycle call succeeded.
pub fn update(context: *Context, entity: u64, dt: f64) bool {
    return loomis_luau_context_update(context, @floatFromInt(entity), dt) == 0;
}

pub fn start(context: *Context, entity: u64) bool {
    return loomis_luau_context_start(context, @floatFromInt(entity)) == 0;
}

pub fn destroyEntity(context: *Context, entity: u64) bool {
    return loomis_luau_context_destroy_entity(context, @floatFromInt(entity)) == 0;
}

pub fn frame(context: *Context, dt: f64) bool {
    return loomis_luau_context_frame(context, dt) == 0;
}

pub fn advance(context: *Context, dt: f64) bool {
    return loomis_luau_context_advance(context, dt) == 0;
}

pub fn dispatchEvent(
    context: *Context,
    name: []const u8,
    kind: c_int,
    number: f64,
    boolean: bool,
    text: []const u8,
) bool {
    return loomis_luau_context_dispatch_event(
        context,
        name.ptr,
        name.len,
        kind,
        number,
        @intFromBool(boolean),
        text.ptr,
        text.len,
    ) != 0;
}

/// Compile-check a script source without executing it or touching any VM.
pub fn validateSource(name: []const u8, source: []const u8, error_buffer: []u8) bool {
    return loomis_luau_context_validate_source(
        name.ptr,
        name.len,
        source.ptr,
        source.len,
        error_buffer.ptr,
        error_buffer.len,
    ) != 0;
}

/// Reload script source into the same Lua VM. Returns 1 when `on_load_state` ran, 0 when the
/// caller should fall back to `on_start`, or -1 on failure (the previous callbacks remain active).
pub fn reload(context: *Context, name: []const u8, source: []const u8, entity: u64, error_buffer: []u8) c_int {
    return loomis_luau_context_reload(
        context,
        name.ptr,
        name.len,
        source.ptr,
        source.len,
        @floatFromInt(entity),
        error_buffer.ptr,
        error_buffer.len,
    );
}

pub fn destroy(context: *Context) void {
    loomis_luau_context_destroy(context);
}
