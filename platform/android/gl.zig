//! Android GLES3 host wrappers for the Loomis RHI.
//!
//! The shared renderer imports the same `loomis_gl_*` symbols as the native/wasm hosts;
//! here they bind directly to libGLESv3 entry points provided by the Android NDK.

const std = @import("std");

const gl_color_buffer_bit: u32 = 0x00004000;
const gl_vertex_shader: u32 = 0x8B31;
const gl_fragment_shader: u32 = 0x8B30;
const gl_compile_status: u32 = 0x8B81;
const gl_link_status: u32 = 0x8B82;
const gl_array_buffer: u32 = 0x8892;
const gl_dynamic_draw: u32 = 0x88E8;
const gl_float: u32 = 0x1406;
const gl_texture_2d: u32 = 0x0DE1;
const gl_texture0: u32 = 0x84C0;
const gl_rgba: u32 = 0x1908;
const gl_rgba8: i32 = 0x8058;
const gl_unsigned_byte: u32 = 0x1401;
const gl_texture_min_filter: u32 = 0x2801;
const gl_texture_mag_filter: u32 = 0x2800;
const gl_nearest: i32 = 0x2600;
const gl_linear: i32 = 0x2601;
const gl_linear_mipmap_linear: i32 = 0x2703;
const gl_texture_wrap_s: u32 = 0x2802;
const gl_texture_wrap_t: u32 = 0x2803;
const gl_clamp_to_edge: i32 = 0x812F;
const gl_blend: u32 = 0x0BE2;
const gl_one: u32 = 1;
const gl_src_alpha: u32 = 0x0302;
const gl_one_minus_src_alpha: u32 = 0x0303;
const gl_triangles: u32 = 0x0004;
const gl_depth_test: u32 = 0x0B71;
const gl_cull_face: u32 = 0x0B44;
const gl_depth_buffer_bit: u32 = 0x0100;
const gl_lequal: u32 = 0x0203;
const gl_element_array_buffer: u32 = 0x8893;
const gl_static_draw: u32 = 0x88E4;
const gl_unsigned_int: u32 = 0x1405;
const gl_scissor_test: u32 = 0x0C11;
const gl_max_texture_size: u32 = 0x0D33;
const gl_max_texture_image_units: u32 = 0x8872;
const gl_max_vertex_uniform_vectors: u32 = 0x8DFB;
const gl_max_fragment_uniform_vectors: u32 = 0x8DFD;
const gl_vendor: u32 = 0x1F00;
const gl_renderer: u32 = 0x1F01;
const gl_framebuffer: u32 = 0x8D40;
const gl_color_attachment0: u32 = 0x8CE0;
const gl_framebuffer_complete: u32 = 0x8CD5;
const gl_version: u32 = 0x1F02;
const gl_shading_language_version: u32 = 0x8B8C;

extern fn glClearColor(r: f32, g: f32, b: f32, a: f32) callconv(.c) void;
extern fn glClear(mask: u32) callconv(.c) void;
extern fn glViewport(x: i32, y: i32, width: i32, height: i32) callconv(.c) void;
extern fn glCreateShader(kind: u32) callconv(.c) u32;
extern fn glShaderSource(shader: u32, count: i32, strings: *const [*]const u8, lengths: *const i32) callconv(.c) void;
extern fn glCompileShader(shader: u32) callconv(.c) void;
extern fn glGetShaderiv(shader: u32, pname: u32, params: *i32) callconv(.c) void;
extern fn glCreateProgram() callconv(.c) u32;
extern fn glAttachShader(program: u32, shader: u32) callconv(.c) void;
extern fn glLinkProgram(program: u32) callconv(.c) void;
extern fn glGetProgramiv(program: u32, pname: u32, params: *i32) callconv(.c) void;
extern fn glUseProgram(program: u32) callconv(.c) void;
extern fn glGetUniformLocation(program: u32, name: [*:0]const u8) callconv(.c) i32;
extern fn glGetIntegerv(pname: u32, params: *i32) callconv(.c) void;
extern fn glGetString(name: u32) callconv(.c) ?[*:0]const u8;
extern fn glUniform1i(location: i32, value: i32) callconv(.c) void;
extern fn glUniform2f(location: i32, x: f32, y: f32) callconv(.c) void;
extern fn glUniformMatrix4fv(location: i32, count: i32, transpose: u8, value: [*]const f32) callconv(.c) void;
extern fn glUniform1f(location: i32, value: f32) callconv(.c) void;
extern fn glUniform3f(location: i32, x: f32, y: f32, z: f32) callconv(.c) void;
extern fn glUniform4f(location: i32, x: f32, y: f32, z: f32, w: f32) callconv(.c) void;
extern fn glGenVertexArrays(count: i32, arrays: [*]u32) callconv(.c) void;
extern fn glBindVertexArray(array: u32) callconv(.c) void;
extern fn glDeleteVertexArrays(count: i32, arrays: [*]const u32) callconv(.c) void;
extern fn glGenBuffers(count: i32, buffers: [*]u32) callconv(.c) void;
extern fn glDeleteBuffers(count: i32, buffers: [*]const u32) callconv(.c) void;
extern fn glBindBuffer(target: u32, buffer: u32) callconv(.c) void;
extern fn glBufferData(target: u32, size: isize, data: ?*const anyopaque, usage: u32) callconv(.c) void;
extern fn glEnableVertexAttribArray(index: u32) callconv(.c) void;
extern fn glVertexAttribPointer(index: u32, size: i32, kind: u32, normalized: u8, stride: i32, pointer: ?*const anyopaque) callconv(.c) void;
extern fn glGenTextures(count: i32, textures: [*]u32) callconv(.c) void;
extern fn glDeleteTextures(count: i32, textures: [*]const u32) callconv(.c) void;
extern fn glGenerateMipmap(target: u32) callconv(.c) void;
extern fn glGenFramebuffers(count: i32, framebuffers: [*]u32) callconv(.c) void;
extern fn glDeleteFramebuffers(count: i32, framebuffers: [*]const u32) callconv(.c) void;
extern fn glBindFramebuffer(target: u32, framebuffer: u32) callconv(.c) void;
extern fn glFramebufferTexture2D(target: u32, attachment: u32, textarget: u32, texture: u32, level: i32) callconv(.c) void;
extern fn glCheckFramebufferStatus(target: u32) callconv(.c) u32;
extern fn glBlendFuncSeparate(src_rgb: u32, dst_rgb: u32, src_alpha: u32, dst_alpha: u32) callconv(.c) void;
extern fn glDepthMask(flag: u8) callconv(.c) void;
extern fn glBindTexture(target: u32, texture: u32) callconv(.c) void;
extern fn glTexImage2D(target: u32, level: i32, internal_format: i32, width: i32, height: i32, border: i32, format: u32, kind: u32, pixels: ?*const anyopaque) callconv(.c) void;
extern fn glTexParameteri(target: u32, pname: u32, value: i32) callconv(.c) void;
extern fn glActiveTexture(texture: u32) callconv(.c) void;
extern fn glEnable(cap: u32) callconv(.c) void;
extern fn glDisable(cap: u32) callconv(.c) void;
extern fn glDepthFunc(func: u32) callconv(.c) void;
extern fn glClearDepthf(depth: f32) callconv(.c) void;
extern fn glBlendFunc(src: u32, dst: u32) callconv(.c) void;
extern fn glDrawArrays(mode: u32, first: i32, count: i32) callconv(.c) void;
extern fn glDrawElements(mode: u32, count: i32, kind: u32, indices: ?*const anyopaque) callconv(.c) void;
extern fn glScissor(x: i32, y: i32, width: i32, height: i32) callconv(.c) void;

export fn loomis_gl_clear(r: f32, g: f32, b: f32, a: f32) callconv(.c) void {
    glClearColor(r, g, b, a);
    glClear(gl_color_buffer_bit);
}

export fn loomis_gl_viewport(width: i32, height: i32) callconv(.c) void {
    glViewport(0, 0, width, height);
}

export fn loomis_gl_set_viewport(x: i32, y: i32, width: i32, height: i32) callconv(.c) void {
    glViewport(x, y, width, height);
}

export fn loomis_gl_create_shader(kind: u32) callconv(.c) u32 {
    return glCreateShader(if (kind == 0) gl_vertex_shader else gl_fragment_shader);
}

export fn loomis_gl_shader_source(shader: u32, source: [*]const u8, len: usize) callconv(.c) void {
    var strings = [1][*]const u8{source};
    var lengths = [1]i32{@intCast(len)};
    glShaderSource(shader, 1, @ptrCast(&strings), &lengths[0]);
}

export fn loomis_gl_compile_shader(shader: u32) callconv(.c) void {
    glCompileShader(shader);
}

export fn loomis_gl_shader_compiled(shader: u32) callconv(.c) u32 {
    var status: i32 = 0;
    glGetShaderiv(shader, gl_compile_status, &status);
    return if (status != 0) 1 else 0;
}

export fn loomis_gl_create_program() callconv(.c) u32 {
    return glCreateProgram();
}

export fn loomis_gl_attach_shader(program: u32, shader: u32) callconv(.c) void {
    glAttachShader(program, shader);
}

export fn loomis_gl_link_program(program: u32) callconv(.c) void {
    glLinkProgram(program);
}

export fn loomis_gl_program_linked(program: u32) callconv(.c) u32 {
    var status: i32 = 0;
    glGetProgramiv(program, gl_link_status, &status);
    return if (status != 0) 1 else 0;
}

export fn loomis_gl_use_program(program: u32) callconv(.c) void {
    glUseProgram(program);
}

export fn loomis_gl_get_uniform(program: u32, name: [*]const u8, len: usize) callconv(.c) i32 {
    var buffer: [256]u8 = undefined;
    if (len >= buffer.len) return -1;
    @memcpy(buffer[0..len], name[0..len]);
    buffer[len] = 0;
    return glGetUniformLocation(program, @ptrCast(&buffer));
}

export fn loomis_gl_get_integer(capability: u32) callconv(.c) i32 {
    var value: i32 = 0;
    switch (capability) {
        1 => glGetIntegerv(gl_max_texture_size, &value),
        2 => glGetIntegerv(gl_max_vertex_uniform_vectors, &value),
        3 => glGetIntegerv(gl_max_fragment_uniform_vectors, &value),
        4 => glGetIntegerv(gl_max_texture_image_units, &value),
        else => return 0,
    }
    return value;
}

export fn loomis_gl_get_string(kind: u32, output: [*]u8, capacity: i32) callconv(.c) i32 {
    const parameter: u32 = switch (kind) {
        0 => gl_vendor,
        1 => gl_renderer,
        2 => gl_version,
        3 => gl_shading_language_version,
        else => return -1,
    };
    const pointer = glGetString(parameter) orelse return -1;
    const text = std.mem.span(pointer);
    if (capacity <= 0) return @intCast(@min(text.len, @as(usize, std.math.maxInt(i32))));
    const limit: usize = @intCast(capacity - 1);
    const length = @min(text.len, limit);
    if (length > 0) @memcpy(output[0..length], text[0..length]);
    output[length] = 0;
    return @intCast(length);
}

export fn loomis_gl_uniform_1i(location: i32, value: i32) callconv(.c) void {
    glUniform1i(location, value);
}

export fn loomis_gl_uniform_2f(location: i32, x: f32, y: f32) callconv(.c) void {
    glUniform2f(location, x, y);
}

export fn loomis_gl_uniform_mat4(location: i32, matrix: [*]const f32) callconv(.c) void {
    glUniformMatrix4fv(location, 1, 0, matrix);
}

export fn loomis_gl_uniform_1f(location: i32, value: f32) callconv(.c) void {
    glUniform1f(location, value);
}

export fn loomis_gl_uniform_3f(location: i32, x: f32, y: f32, z: f32) callconv(.c) void {
    glUniform3f(location, x, y, z);
}

export fn loomis_gl_uniform_4f(location: i32, x: f32, y: f32, z: f32, w: f32) callconv(.c) void {
    glUniform4f(location, x, y, z, w);
}

export fn loomis_gl_create_vertex_array() callconv(.c) u32 {
    var vertex_array: u32 = 0;
    glGenVertexArrays(1, @ptrCast(&vertex_array));
    return vertex_array;
}

export fn loomis_gl_delete_vertex_array(vertex_array: u32) callconv(.c) void {
    const arrays = [1]u32{vertex_array};
    glDeleteVertexArrays(1, @ptrCast(&arrays));
}

export fn loomis_gl_bind_vertex_array(vertex_array: u32) callconv(.c) void {
    glBindVertexArray(vertex_array);
}

export fn loomis_gl_create_buffer() callconv(.c) u32 {
    var buffer: u32 = 0;
    glGenBuffers(1, @ptrCast(&buffer));
    return buffer;
}

export fn loomis_gl_delete_buffer(buffer: u32) callconv(.c) void {
    const buffers = [1]u32{buffer};
    glDeleteBuffers(1, @ptrCast(&buffers));
}

export fn loomis_gl_bind_array_buffer(buffer: u32) callconv(.c) void {
    glBindBuffer(gl_array_buffer, buffer);
}

export fn loomis_gl_upload_array_buffer(data: [*]const u8, len: usize) callconv(.c) void {
    glBufferData(gl_array_buffer, @intCast(len), @ptrCast(data), gl_dynamic_draw);
}

export fn loomis_gl_bind_element_array_buffer(buffer: u32) callconv(.c) void {
    glBindBuffer(gl_element_array_buffer, buffer);
}

export fn loomis_gl_upload_element_buffer(data: [*]const u8, len: usize) callconv(.c) void {
    glBufferData(gl_element_array_buffer, @intCast(len), @ptrCast(data), gl_static_draw);
}

export fn loomis_gl_enable_attribute(index: u32) callconv(.c) void {
    glEnableVertexAttribArray(index);
}

export fn loomis_gl_set_attribute(index: u32, component_count: i32, stride_bytes: i32, offset_bytes: usize) callconv(.c) void {
    const offset: ?*const anyopaque = if (offset_bytes == 0) null else @ptrFromInt(offset_bytes);
    glVertexAttribPointer(index, component_count, gl_float, 0, stride_bytes, offset);
}

export fn loomis_gl_create_texture() callconv(.c) u32 {
    var texture: u32 = 0;
    glGenTextures(1, @ptrCast(&texture));
    return texture;
}

export fn loomis_gl_delete_texture(texture: u32) callconv(.c) void {
    const textures = [1]u32{texture};
    glDeleteTextures(1, @ptrCast(&textures));
}

export fn loomis_gl_bind_texture_2d(texture: u32) callconv(.c) void {
    glBindTexture(gl_texture_2d, texture);
}

export fn loomis_gl_upload_rgba_texture(width: i32, height: i32, pixels: [*]const u8) callconv(.c) void {
    glTexImage2D(gl_texture_2d, 0, gl_rgba8, width, height, 0, gl_rgba, gl_unsigned_byte, @ptrCast(pixels));
}

export fn loomis_gl_allocate_rgba_texture(width: i32, height: i32) callconv(.c) void {
    glTexImage2D(gl_texture_2d, 0, gl_rgba8, width, height, 0, gl_rgba, gl_unsigned_byte, null);
}

export fn loomis_gl_texture_nearest_clamp() callconv(.c) void {
    glTexParameteri(gl_texture_2d, gl_texture_min_filter, gl_nearest);
    glTexParameteri(gl_texture_2d, gl_texture_mag_filter, gl_nearest);
    glTexParameteri(gl_texture_2d, gl_texture_wrap_s, gl_clamp_to_edge);
    glTexParameteri(gl_texture_2d, gl_texture_wrap_t, gl_clamp_to_edge);
}

export fn loomis_gl_texture_linear_mipmap_clamp() callconv(.c) void {
    glTexParameteri(gl_texture_2d, gl_texture_min_filter, gl_linear_mipmap_linear);
    glTexParameteri(gl_texture_2d, gl_texture_mag_filter, gl_linear);
    glTexParameteri(gl_texture_2d, gl_texture_wrap_s, gl_clamp_to_edge);
    glTexParameteri(gl_texture_2d, gl_texture_wrap_t, gl_clamp_to_edge);
}

export fn loomis_gl_generate_mipmap() callconv(.c) void {
    glGenerateMipmap(gl_texture_2d);
}

export fn loomis_gl_create_framebuffer() callconv(.c) u32 {
    var framebuffer: u32 = 0;
    glGenFramebuffers(1, @ptrCast(&framebuffer));
    return framebuffer;
}

export fn loomis_gl_delete_framebuffer(framebuffer: u32) callconv(.c) void {
    const framebuffers = [1]u32{framebuffer};
    glDeleteFramebuffers(1, @ptrCast(&framebuffers));
}

export fn loomis_gl_bind_framebuffer(framebuffer: u32) callconv(.c) void {
    glBindFramebuffer(gl_framebuffer, framebuffer);
}

export fn loomis_gl_attach_color_texture(texture: u32) callconv(.c) u32 {
    glFramebufferTexture2D(gl_framebuffer, gl_color_attachment0, gl_texture_2d, texture, 0);
    return if (glCheckFramebufferStatus(gl_framebuffer) == gl_framebuffer_complete) 1 else 0;
}

export fn loomis_gl_active_texture_zero() callconv(.c) void {
    glActiveTexture(gl_texture0);
}

export fn loomis_gl_enable_blend() callconv(.c) void {
    glEnable(gl_blend);
    glBlendFunc(gl_src_alpha, gl_one_minus_src_alpha);
}

export fn loomis_gl_enable_blend_premultiplied_source() callconv(.c) void {
    glEnable(gl_blend);
    glBlendFuncSeparate(gl_src_alpha, gl_one_minus_src_alpha, gl_one, gl_one_minus_src_alpha);
}

export fn loomis_gl_enable_blend_premultiplied() callconv(.c) void {
    glEnable(gl_blend);
    glBlendFunc(gl_one, gl_one_minus_src_alpha);
}

export fn loomis_gl_depth_mask(write: u32) callconv(.c) void {
    glDepthMask(if (write != 0) 1 else 0);
}

export fn loomis_gl_disable_blend() callconv(.c) void {
    glDisable(gl_blend);
}

export fn loomis_gl_enable_cull() callconv(.c) void {
    glEnable(gl_cull_face);
}

export fn loomis_gl_disable_cull() callconv(.c) void {
    glDisable(gl_cull_face);
}

export fn loomis_gl_enable_depth() callconv(.c) void {
    glEnable(gl_depth_test);
    glDepthFunc(gl_lequal);
}

export fn loomis_gl_disable_depth() callconv(.c) void {
    glDisable(gl_depth_test);
}

export fn loomis_gl_clear_depth() callconv(.c) void {
    glClearDepthf(1.0);
    glClear(gl_depth_buffer_bit);
}

export fn loomis_gl_set_scissor(x: i32, y: i32, width: i32, height: i32) callconv(.c) void {
    glScissor(x, y, width, height);
    glEnable(gl_scissor_test);
}

export fn loomis_gl_clear_scissor() callconv(.c) void {
    glDisable(gl_scissor_test);
}

export fn loomis_gl_draw_triangles(first: i32, count: i32) callconv(.c) void {
    glDrawArrays(gl_triangles, first, count);
}

export fn loomis_gl_draw_elements_triangles(count: i32) callconv(.c) void {
    glDrawElements(gl_triangles, count, gl_unsigned_int, null);
}

export fn loomis_log(pointer: [*]const u8, length: usize) callconv(.c) void {
    std.debug.print("{s}\n", .{pointer[0..length]});
}
