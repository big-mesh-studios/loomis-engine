//! Browser entry points for the Loomis Animal Hospital proof slice.

const std = @import("std");
const runtime_mod = @import("runtime.zig");

var runtime: runtime_mod.Runtime = undefined;

export fn loomis_alloc(size: u32) u32 {
    const memory = std.heap.page_allocator.alloc(u8, size) catch return 0;
    return @intCast(@intFromPtr(memory.ptr));
}

export fn loomis_free(pointer: u32, size: u32) void {
    const memory: [*]u8 = @ptrFromInt(pointer);
    std.heap.page_allocator.free(memory[0..size]);
}

export fn loomis_init_with_pack(width: i32, height: i32, package: [*]const u8, package_length: usize) void {
    runtime.init(width, height, package[0..package_length]) catch {};
}

export fn loomis_resize(width: i32, height: i32) void {
    runtime.resize(width, height);
}

export fn loomis_pointer_move(_: f32, _: f32) void {}
export fn loomis_pointer_down(_: f32, _: f32) void {
    runtime.pointerDown();
}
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

export fn loomis_script_input_axis(axis: i32) f64 {
    return runtime.scriptInputAxis(axis);
}

export fn loomis_script_move_player(_: f64, _: f64) void {}
export fn loomis_script_orbit_camera(_: f64, _: f64, _: f64) void {}

export fn loomis_script_find_entity(name: [*]const u8, length: usize) f64 {
    return runtime.scriptFind(name[0..length]);
}

export fn loomis_script_get2d_x(_: f64) f64 {
    return std.math.nan(f64);
}

export fn loomis_script_get2d_y(_: f64) f64 {
    return std.math.nan(f64);
}

export fn loomis_script_set2d(_: f64, _: f64, _: f64) u32 {
    return 0;
}

export fn loomis_script_get3d_x(entity: f64) f64 {
    return runtime.scriptGet3DX(entity);
}

export fn loomis_script_get3d_y(entity: f64) f64 {
    return runtime.scriptGet3DY(entity);
}

export fn loomis_script_get3d_z(entity: f64) f64 {
    return runtime.scriptGet3DZ(entity);
}

export fn loomis_script_set3d(entity: f64, x: f64, y: f64, z: f64) u32 {
    return @intFromBool(runtime.scriptSet3D(entity, x, y, z));
}

export fn loomis_script_play_sound(sound: i32, volume: f64, loop: u32) void {
    runtime.scriptPlaySound(sound, volume, loop != 0);
}

export fn loomis_script_get_field(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    output: [*]f64,
) u32 {
    var number: f64 = 0;
    var boolean: c_int = 0;
    const kind = runtime.scriptGetField(entity, component[0..component_length], field[0..field_length], &number, &boolean);
    if (kind == 1) {
        output[0] = number;
    } else if (kind == 2) {
        output[0] = @floatFromInt(boolean);
    }
    return @intCast(kind);
}

export fn loomis_script_set_field(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    is_boolean: u32,
    number: f64,
    boolean: u32,
) u32 {
    return @intFromBool(runtime.scriptSetField(entity, component[0..component_length], field[0..field_length], @intCast(is_boolean), number, @intCast(boolean)));
}

export fn loomis_script_query_count(
    c1_pointer: [*]const u8,
    c1_length: usize,
    c2_pointer: [*]const u8,
    c2_length: usize,
    c3_pointer: [*]const u8,
    c3_length: usize,
) u32 {
    const c1: ?[]const u8 = if (c1_length == 0) null else c1_pointer[0..c1_length];
    const c2: ?[]const u8 = if (c2_length == 0) null else c2_pointer[0..c2_length];
    const c3: ?[]const u8 = if (c3_length == 0) null else c3_pointer[0..c3_length];
    return @intCast(runtime.scriptQueryCount(c1, c2, c3));
}

export fn loomis_script_query_entity(
    c1_pointer: [*]const u8,
    c1_length: usize,
    c2_pointer: [*]const u8,
    c2_length: usize,
    c3_pointer: [*]const u8,
    c3_length: usize,
    index: u32,
) f64 {
    const c1: ?[]const u8 = if (c1_length == 0) null else c1_pointer[0..c1_length];
    const c2: ?[]const u8 = if (c2_length == 0) null else c2_pointer[0..c2_length];
    const c3: ?[]const u8 = if (c3_length == 0) null else c3_pointer[0..c3_length];
    return runtime.scriptQueryEntity(c1, c2, c3, @intCast(index));
}

export fn loomis_script_is_alive(entity: f64) u32 {
    return @intFromBool(runtime.scriptIsAlive(entity));
}

export fn loomis_script_despawn(entity: f64) u32 {
    return @intFromBool(runtime.scriptDespawn(entity));
}

export fn loomis_script_get_vector(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    output: [*]f64,
    max_values: i32,
) u32 {
    return @intCast(runtime.scriptGetVector(entity, component[0..component_length], field[0..field_length], output, max_values));
}

export fn loomis_script_set_vector(
    entity: f64,
    component: [*]const u8,
    component_length: usize,
    field: [*]const u8,
    field_length: usize,
    values: [*]const f64,
    count: i32,
) u32 {
    return @intFromBool(runtime.scriptSetVector(entity, component[0..component_length], field[0..field_length], values, count));
}

export fn loomis_script_get_scale3d_x(entity: f64) f64 {
    return runtime.scriptGetScale3DX(entity);
}

export fn loomis_script_get_scale3d_y(entity: f64) f64 {
    return runtime.scriptGetScale3DY(entity);
}

export fn loomis_script_get_scale3d_z(entity: f64) f64 {
    return runtime.scriptGetScale3DZ(entity);
}

export fn loomis_script_set_scale3d(entity: f64, x: f64, y: f64, z: f64) u32 {
    return @intFromBool(runtime.scriptSetScale3D(entity, x, y, z));
}

export fn loomis_script_spawn() f64 {
    return runtime.scriptSpawn();
}

export fn loomis_script_insert(entity: f64, component: [*]const u8, component_length: usize) u32 {
    return @intFromBool(runtime.scriptInsert(entity, component[0..component_length]));
}

export fn loomis_script_remove(entity: f64, component: [*]const u8, component_length: usize) u32 {
    return @intFromBool(runtime.scriptRemove(entity, component[0..component_length]));
}

export fn loomis_script_mesh_handle(name: [*]const u8, name_length: usize) f64 {
    return runtime.scriptMeshHandle(name[0..name_length]);
}

export fn loomis_script_set_hud(slot: i32, text: [*]const u8, text_length: usize) void {
    _ = runtime.scriptSetHud(slot, text[0..text_length]);
}

export fn loomis_script_set_hud_panel(label: [*]const u8, label_length: usize, value: f64, max: f64) void {
    _ = runtime.scriptSetHudPanel(label[0..label_length], value, max);
}

export fn loomis_script_emit_event(
    _: [*]const u8,
    _: usize,
    _: i32,
    _: f64,
    _: u32,
    _: [*]const u8,
    _: usize,
) u32 {
    return 0;
}

export fn loomis_script_count() u32 {
    return runtime.scriptCount();
}

export fn loomis_script_name_pointer(index: u32) u32 {
    const name = runtime.scriptName(index) orelse return 0;
    return @intCast(@intFromPtr(name.ptr));
}

export fn loomis_script_name_length(index: u32) u32 {
    const name = runtime.scriptName(index) orelse return 0;
    return @intCast(name.len);
}

export fn loomis_reload_script(name: [*]const u8, name_length: usize, source: [*]const u8, source_length: usize) u32 {
    return @intFromBool(runtime.reloadScript(name[0..name_length], source[0..source_length]));
}

export fn loomis_script_source(name: [*]const u8, name_length: usize, output: ?[*]u8, capacity: u32) i32 {
    const source = runtime.scriptSource(name[0..name_length]) orelse return -1;
    if (source.len > std.math.maxInt(i32)) return -1;
    if (output == null or capacity == 0) return @intCast(source.len);
    if (capacity < source.len) return -1;
    @memcpy(output.?[0..source.len], source);
    return @intCast(source.len);
}

export fn loomis_frame(delta_seconds: f32) void {
    runtime.frame(delta_seconds);
}
