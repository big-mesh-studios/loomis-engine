//! Native GL wrappers for the Phase 3 sandbox.
//!
//! GL function pointers are resolved after SDL creates the OpenGL context. The symbols have
//! the same names as the wasm imports, so the shared renderer in rhi.zig does not know which
//! host it is running on. GL enums stay in this file.

const std = @import("std");
const sdl = @import("sdl3");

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
const gl_unsigned_byte: u32 = 0x1401;
const gl_texture_min_filter: u32 = 0x2801;
const gl_texture_mag_filter: u32 = 0x2800;
const gl_nearest: i32 = 0x2600;
const gl_linear: i32 = 0x2601;
const gl_linear_mipmap_linear: i32 = 0x2703;
const gl_rgba8: u32 = 0x8058;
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
const gl_max_vertex_uniform_components: u32 = 0x8B4A;
const gl_max_fragment_uniform_components: u32 = 0x8B49;
const gl_vendor: u32 = 0x1F00;
const gl_renderer: u32 = 0x1F01;
const gl_version: u32 = 0x1F02;
const gl_shading_language_version: u32 = 0x8B8C;
const gl_framebuffer: u32 = 0x8D40;
const gl_color_attachment0: u32 = 0x8CE0;
const gl_framebuffer_complete: u32 = 0x8CD5;

const GlClearColor = *const fn (f32, f32, f32, f32) callconv(.c) void;
const GlClear = *const fn (u32) callconv(.c) void;
const GlViewport = *const fn (i32, i32, i32, i32) callconv(.c) void;
const GlCreateShader = *const fn (u32) callconv(.c) u32;
const GlShaderSource = *const fn (u32, i32, *const [*]const u8, *const i32) callconv(.c) void;
const GlCompileShader = *const fn (u32) callconv(.c) void;
const GlGetShaderiv = *const fn (u32, u32, *i32) callconv(.c) void;
const GlCreateProgram = *const fn () callconv(.c) u32;
const GlAttachShader = *const fn (u32, u32) callconv(.c) void;
const GlLinkProgram = *const fn (u32) callconv(.c) void;
const GlGetProgramiv = *const fn (u32, u32, *i32) callconv(.c) void;
const GlUseProgram = *const fn (u32) callconv(.c) void;
const GlGetUniformLocation = *const fn (u32, [*]const u8) callconv(.c) i32;
const GlGetIntegerv = *const fn (u32, *i32) callconv(.c) void;
const GlGetString = *const fn (u32) callconv(.c) ?[*:0]const u8;
const GlUniform1i = *const fn (i32, i32) callconv(.c) void;
const GlUniform2f = *const fn (i32, f32, f32) callconv(.c) void;
const GlUniformMat4 = *const fn (i32, u32, u8, [*]const f32) callconv(.c) void;
const GlUniform1f = *const fn (i32, f32) callconv(.c) void;
const GlUniform3f = *const fn (i32, f32, f32, f32) callconv(.c) void;
const GlUniform4f = *const fn (i32, f32, f32, f32, f32) callconv(.c) void;
const GlGenVertexArrays = *const fn (i32, [*]u32) callconv(.c) void;
const GlBindVertexArray = *const fn (u32) callconv(.c) void;
const GlDeleteVertexArrays = *const fn (i32, [*]const u32) callconv(.c) void;
const GlGenBuffers = *const fn (i32, [*]u32) callconv(.c) void;
const GlDeleteBuffers = *const fn (i32, [*]const u32) callconv(.c) void;
const GlBindBuffer = *const fn (u32, u32) callconv(.c) void;
const GlBufferData = *const fn (u32, isize, ?*const anyopaque, u32) callconv(.c) void;
const GlEnableVertexAttribArray = *const fn (u32) callconv(.c) void;
const GlVertexAttribPointer = *const fn (u32, i32, u32, u8, i32, ?*const anyopaque) callconv(.c) void;
const GlGenTextures = *const fn (i32, [*]u32) callconv(.c) void;
const GlBindTexture = *const fn (u32, u32) callconv(.c) void;
const GlTexImage2D = *const fn (u32, i32, i32, i32, i32, i32, u32, u32, ?*const anyopaque) callconv(.c) void;
const GlTexParameteri = *const fn (u32, u32, i32) callconv(.c) void;
const GlDeleteTextures = *const fn (i32, [*]const u32) callconv(.c) void;
const GlGenerateMipmap = *const fn (u32) callconv(.c) void;
const GlGenFramebuffers = *const fn (i32, [*]u32) callconv(.c) void;
const GlDeleteFramebuffers = *const fn (i32, [*]const u32) callconv(.c) void;
const GlBindFramebuffer = *const fn (u32, u32) callconv(.c) void;
const GlFramebufferTexture2D = *const fn (u32, u32, u32, u32, i32) callconv(.c) void;
const GlCheckFramebufferStatus = *const fn (u32) callconv(.c) u32;
const GlActiveTexture = *const fn (u32) callconv(.c) void;
const GlEnable = *const fn (u32) callconv(.c) void;
const GlDisable = *const fn (u32) callconv(.c) void;
const GlDepthFunc = *const fn (u32) callconv(.c) void;
const GlClearDepth = *const fn (f64) callconv(.c) void;
const GlBlendFunc = *const fn (u32, u32) callconv(.c) void;
const GlBlendFuncSeparate = *const fn (u32, u32, u32, u32) callconv(.c) void;
const GlDepthMask = *const fn (u8) callconv(.c) void;
const GlDrawArrays = *const fn (u32, i32, i32) callconv(.c) void;
const GlDrawElements = *const fn (u32, i32, u32, ?*const anyopaque) callconv(.c) void;
const GlScissor = *const fn (i32, i32, i32, i32) callconv(.c) void;

const Functions = struct {
    clear_color: GlClearColor,
    clear: GlClear,
    viewport: GlViewport,
    create_shader: GlCreateShader,
    shader_source: GlShaderSource,
    compile_shader: GlCompileShader,
    get_shaderiv: GlGetShaderiv,
    create_program: GlCreateProgram,
    attach_shader: GlAttachShader,
    link_program: GlLinkProgram,
    get_programiv: GlGetProgramiv,
    use_program: GlUseProgram,
    get_uniform_location: GlGetUniformLocation,
    get_integerv: GlGetIntegerv,
    get_string: GlGetString,
    uniform1i: GlUniform1i,
    uniform2f: GlUniform2f,
    uniform_matrix4fv: GlUniformMat4,
    uniform1f: GlUniform1f,
    uniform3f: GlUniform3f,
    uniform4f: GlUniform4f,
    gen_vertex_arrays: GlGenVertexArrays,
    bind_vertex_array: GlBindVertexArray,
    delete_vertex_arrays: GlDeleteVertexArrays,
    gen_buffers: GlGenBuffers,
    delete_buffers: GlDeleteBuffers,
    bind_buffer: GlBindBuffer,
    buffer_data: GlBufferData,
    enable_vertex_attrib_array: GlEnableVertexAttribArray,
    vertex_attrib_pointer: GlVertexAttribPointer,
    gen_textures: GlGenTextures,
    bind_texture: GlBindTexture,
    tex_image_2d: GlTexImage2D,
    tex_parameteri: GlTexParameteri,
    delete_textures: GlDeleteTextures,
    generate_mipmap: GlGenerateMipmap,
    gen_framebuffers: GlGenFramebuffers,
    delete_framebuffers: GlDeleteFramebuffers,
    bind_framebuffer: GlBindFramebuffer,
    framebuffer_texture_2d: GlFramebufferTexture2D,
    check_framebuffer_status: GlCheckFramebufferStatus,
    active_texture: GlActiveTexture,
    enable: GlEnable,
    disable: GlDisable,
    depth_func: GlDepthFunc,
    clear_depth: GlClearDepth,
    blend_func: GlBlendFunc,
    blend_func_separate: GlBlendFuncSeparate,
    depth_mask: GlDepthMask,
    draw_arrays: GlDrawArrays,
    draw_elements: GlDrawElements,
    scissor: GlScissor,
};

var functions: Functions = undefined;

fn loadProc(comptime T: type, name: [*:0]const u8) !T {
    const proc = sdl.SDL_GL_GetProcAddress(name) orelse {
        std.debug.print("loomis: missing required GL function {s}\n", .{std.mem.span(name)});
        return error.MissingGlFunction;
    };
    return @ptrCast(@alignCast(proc));
}

/// Resolve OpenGL entry points. Must run while the SDL OpenGL context is current.
pub fn load() !void {
    functions.clear_color = try loadProc(GlClearColor, "glClearColor");
    functions.clear = try loadProc(GlClear, "glClear");
    functions.viewport = try loadProc(GlViewport, "glViewport");
    functions.create_shader = try loadProc(GlCreateShader, "glCreateShader");
    functions.shader_source = try loadProc(GlShaderSource, "glShaderSource");
    functions.compile_shader = try loadProc(GlCompileShader, "glCompileShader");
    functions.get_shaderiv = try loadProc(GlGetShaderiv, "glGetShaderiv");
    functions.create_program = try loadProc(GlCreateProgram, "glCreateProgram");
    functions.attach_shader = try loadProc(GlAttachShader, "glAttachShader");
    functions.link_program = try loadProc(GlLinkProgram, "glLinkProgram");
    functions.get_programiv = try loadProc(GlGetProgramiv, "glGetProgramiv");
    functions.use_program = try loadProc(GlUseProgram, "glUseProgram");
    functions.get_uniform_location = try loadProc(GlGetUniformLocation, "glGetUniformLocation");
    functions.get_integerv = try loadProc(GlGetIntegerv, "glGetIntegerv");
    functions.get_string = try loadProc(GlGetString, "glGetString");
    functions.uniform1i = try loadProc(GlUniform1i, "glUniform1i");
    functions.uniform2f = try loadProc(GlUniform2f, "glUniform2f");
    functions.uniform_matrix4fv = try loadProc(GlUniformMat4, "glUniformMatrix4fv");
    functions.uniform1f = try loadProc(GlUniform1f, "glUniform1f");
    functions.uniform3f = try loadProc(GlUniform3f, "glUniform3f");
    functions.uniform4f = try loadProc(GlUniform4f, "glUniform4f");
    functions.gen_vertex_arrays = try loadProc(GlGenVertexArrays, "glGenVertexArrays");
    functions.bind_vertex_array = try loadProc(GlBindVertexArray, "glBindVertexArray");
    functions.delete_vertex_arrays = try loadProc(GlDeleteVertexArrays, "glDeleteVertexArrays");
    functions.gen_buffers = try loadProc(GlGenBuffers, "glGenBuffers");
    functions.delete_buffers = try loadProc(GlDeleteBuffers, "glDeleteBuffers");
    functions.bind_buffer = try loadProc(GlBindBuffer, "glBindBuffer");
    functions.buffer_data = try loadProc(GlBufferData, "glBufferData");
    functions.enable_vertex_attrib_array = try loadProc(GlEnableVertexAttribArray, "glEnableVertexAttribArray");
    functions.vertex_attrib_pointer = try loadProc(GlVertexAttribPointer, "glVertexAttribPointer");
    functions.gen_textures = try loadProc(GlGenTextures, "glGenTextures");
    functions.bind_texture = try loadProc(GlBindTexture, "glBindTexture");
    functions.tex_image_2d = try loadProc(GlTexImage2D, "glTexImage2D");
    functions.tex_parameteri = try loadProc(GlTexParameteri, "glTexParameteri");
    functions.delete_textures = try loadProc(GlDeleteTextures, "glDeleteTextures");
    functions.generate_mipmap = try loadProc(GlGenerateMipmap, "glGenerateMipmap");
    functions.gen_framebuffers = try loadProc(GlGenFramebuffers, "glGenFramebuffers");
    functions.delete_framebuffers = try loadProc(GlDeleteFramebuffers, "glDeleteFramebuffers");
    functions.bind_framebuffer = try loadProc(GlBindFramebuffer, "glBindFramebuffer");
    functions.framebuffer_texture_2d = try loadProc(GlFramebufferTexture2D, "glFramebufferTexture2D");
    functions.check_framebuffer_status = try loadProc(GlCheckFramebufferStatus, "glCheckFramebufferStatus");
    functions.active_texture = try loadProc(GlActiveTexture, "glActiveTexture");
    functions.enable = try loadProc(GlEnable, "glEnable");
    functions.disable = try loadProc(GlDisable, "glDisable");
    functions.depth_func = try loadProc(GlDepthFunc, "glDepthFunc");
    functions.clear_depth = try loadProc(GlClearDepth, "glClearDepth");
    functions.blend_func = try loadProc(GlBlendFunc, "glBlendFunc");
    functions.blend_func_separate = try loadProc(GlBlendFuncSeparate, "glBlendFuncSeparate");
    functions.depth_mask = try loadProc(GlDepthMask, "glDepthMask");
    functions.draw_arrays = try loadProc(GlDrawArrays, "glDrawArrays");
    functions.draw_elements = try loadProc(GlDrawElements, "glDrawElements");
    functions.scissor = try loadProc(GlScissor, "glScissor");
}

export fn loomis_gl_clear(r: f32, g: f32, b: f32, a: f32) callconv(.c) void {
    functions.clear_color(r, g, b, a);
    functions.clear(gl_color_buffer_bit);
}

export fn loomis_gl_viewport(width: i32, height: i32) callconv(.c) void {
    functions.viewport(0, 0, width, height);
}

export fn loomis_gl_set_viewport(x: i32, y: i32, width: i32, height: i32) callconv(.c) void {
    functions.viewport(x, y, width, height);
}

export fn loomis_gl_create_shader(kind: u32) callconv(.c) u32 {
    return functions.create_shader(if (kind == 0) gl_vertex_shader else gl_fragment_shader);
}

export fn loomis_gl_shader_source(shader: u32, source: [*]const u8, len: usize) callconv(.c) void {
    var strings = [1][*]const u8{source};
    var lengths = [1]i32{@intCast(len)};
    functions.shader_source(shader, 1, @ptrCast(&strings), &lengths[0]);
}

export fn loomis_gl_compile_shader(shader: u32) callconv(.c) void {
    functions.compile_shader(shader);
}

export fn loomis_gl_shader_compiled(shader: u32) callconv(.c) u32 {
    var status: i32 = 0;
    functions.get_shaderiv(shader, gl_compile_status, &status);
    return if (status != 0) 1 else 0;
}

export fn loomis_gl_create_program() callconv(.c) u32 {
    return functions.create_program();
}

export fn loomis_gl_attach_shader(program: u32, shader: u32) callconv(.c) void {
    functions.attach_shader(program, shader);
}

export fn loomis_gl_link_program(program: u32) callconv(.c) void {
    functions.link_program(program);
}

export fn loomis_gl_program_linked(program: u32) callconv(.c) u32 {
    var status: i32 = 0;
    functions.get_programiv(program, gl_link_status, &status);
    return if (status != 0) 1 else 0;
}

export fn loomis_gl_use_program(program: u32) callconv(.c) void {
    functions.use_program(program);
}

export fn loomis_gl_get_uniform(program: u32, name: [*]const u8, len: usize) callconv(.c) i32 {
    var buffer: [256]u8 = undefined;
    if (len >= buffer.len) return -1;
    @memcpy(buffer[0..len], name[0..len]);
    buffer[len] = 0;
    return functions.get_uniform_location(program, &buffer);
}

export fn loomis_gl_get_integer(capability: u32) callconv(.c) i32 {
    var value: i32 = 0;
    switch (capability) {
        1 => functions.get_integerv(gl_max_texture_size, &value),
        2 => {
            functions.get_integerv(gl_max_vertex_uniform_components, &value);
            value = @divTrunc(@max(value, 0), 4);
        },
        3 => {
            functions.get_integerv(gl_max_fragment_uniform_components, &value);
            value = @divTrunc(@max(value, 0), 4);
        },
        4 => functions.get_integerv(gl_max_texture_image_units, &value),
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
    const pointer = functions.get_string(parameter) orelse return -1;
    const text = std.mem.span(pointer);
    if (capacity <= 0) return @intCast(@min(text.len, @as(usize, std.math.maxInt(i32))));
    const limit: usize = @intCast(capacity - 1);
    const length = @min(text.len, limit);
    if (length > 0) @memcpy(output[0..length], text[0..length]);
    output[length] = 0;
    return @intCast(length);
}

export fn loomis_gl_uniform_1i(location: i32, value: i32) callconv(.c) void {
    functions.uniform1i(location, value);
}

export fn loomis_gl_uniform_2f(location: i32, x: f32, y: f32) callconv(.c) void {
    functions.uniform2f(location, x, y);
}

export fn loomis_gl_uniform_mat4(location: i32, matrix: [*]const f32) callconv(.c) void {
    functions.uniform_matrix4fv(location, 1, 0, matrix);
}

export fn loomis_gl_uniform_1f(location: i32, value: f32) callconv(.c) void {
    functions.uniform1f(location, value);
}

export fn loomis_gl_uniform_3f(location: i32, x: f32, y: f32, z: f32) callconv(.c) void {
    functions.uniform3f(location, x, y, z);
}

export fn loomis_gl_uniform_4f(location: i32, x: f32, y: f32, z: f32, w: f32) callconv(.c) void {
    functions.uniform4f(location, x, y, z, w);
}

export fn loomis_gl_create_vertex_array() callconv(.c) u32 {
    var vertex_array: u32 = 0;
    functions.gen_vertex_arrays(1, @ptrCast(&vertex_array));
    return vertex_array;
}

export fn loomis_gl_delete_vertex_array(vertex_array: u32) callconv(.c) void {
    const arrays = [1]u32{vertex_array};
    functions.delete_vertex_arrays(1, @ptrCast(&arrays));
}

export fn loomis_gl_bind_vertex_array(vertex_array: u32) callconv(.c) void {
    functions.bind_vertex_array(vertex_array);
}

export fn loomis_gl_create_buffer() callconv(.c) u32 {
    var buffer: u32 = 0;
    functions.gen_buffers(1, @ptrCast(&buffer));
    return buffer;
}

export fn loomis_gl_delete_buffer(buffer: u32) callconv(.c) void {
    const buffers = [1]u32{buffer};
    functions.delete_buffers(1, @ptrCast(&buffers));
}

export fn loomis_gl_bind_array_buffer(buffer: u32) callconv(.c) void {
    functions.bind_buffer(gl_array_buffer, buffer);
}

export fn loomis_gl_upload_array_buffer(data: [*]const u8, len: usize) callconv(.c) void {
    functions.buffer_data(gl_array_buffer, @intCast(len), @ptrCast(data), gl_dynamic_draw);
}

export fn loomis_gl_bind_element_array_buffer(buffer: u32) callconv(.c) void {
    functions.bind_buffer(gl_element_array_buffer, buffer);
}

export fn loomis_gl_upload_element_buffer(data: [*]const u8, len: usize) callconv(.c) void {
    functions.buffer_data(gl_element_array_buffer, @intCast(len), @ptrCast(data), gl_static_draw);
}

export fn loomis_gl_enable_attribute(index: u32) callconv(.c) void {
    functions.enable_vertex_attrib_array(index);
}

export fn loomis_gl_set_attribute(
    index: u32,
    component_count: i32,
    stride_bytes: i32,
    offset_bytes: usize,
) callconv(.c) void {
    const offset: ?*const anyopaque = if (offset_bytes == 0) null else @ptrFromInt(offset_bytes);
    functions.vertex_attrib_pointer(index, component_count, gl_float, 0, stride_bytes, offset);
}

export fn loomis_gl_create_texture() callconv(.c) u32 {
    var texture: u32 = 0;
    functions.gen_textures(1, @ptrCast(&texture));
    return texture;
}

export fn loomis_gl_delete_texture(texture: u32) callconv(.c) void {
    const textures = [1]u32{texture};
    functions.delete_textures(1, @ptrCast(&textures));
}

export fn loomis_gl_bind_texture_2d(texture: u32) callconv(.c) void {
    functions.bind_texture(gl_texture_2d, texture);
}

export fn loomis_gl_upload_rgba_texture(width: i32, height: i32, pixels: [*]const u8) callconv(.c) void {
    functions.tex_image_2d(
        gl_texture_2d,
        0,
        @intCast(gl_rgba),
        width,
        height,
        0,
        gl_rgba,
        gl_unsigned_byte,
        @ptrCast(pixels),
    );
}

export fn loomis_gl_allocate_rgba_texture(width: i32, height: i32) callconv(.c) void {
    functions.tex_image_2d(
        gl_texture_2d,
        0,
        @intCast(gl_rgba8),
        width,
        height,
        0,
        gl_rgba,
        gl_unsigned_byte,
        null,
    );
}

export fn loomis_gl_texture_nearest_clamp() callconv(.c) void {
    functions.tex_parameteri(gl_texture_2d, gl_texture_min_filter, gl_nearest);
    functions.tex_parameteri(gl_texture_2d, gl_texture_mag_filter, gl_nearest);
    functions.tex_parameteri(gl_texture_2d, gl_texture_wrap_s, gl_clamp_to_edge);
    functions.tex_parameteri(gl_texture_2d, gl_texture_wrap_t, gl_clamp_to_edge);
}

export fn loomis_gl_texture_linear_mipmap_clamp() callconv(.c) void {
    functions.tex_parameteri(gl_texture_2d, gl_texture_min_filter, gl_linear_mipmap_linear);
    functions.tex_parameteri(gl_texture_2d, gl_texture_mag_filter, gl_linear);
    functions.tex_parameteri(gl_texture_2d, gl_texture_wrap_s, gl_clamp_to_edge);
    functions.tex_parameteri(gl_texture_2d, gl_texture_wrap_t, gl_clamp_to_edge);
}

export fn loomis_gl_generate_mipmap() callconv(.c) void {
    functions.generate_mipmap(gl_texture_2d);
}

export fn loomis_gl_create_framebuffer() callconv(.c) u32 {
    var framebuffer: u32 = 0;
    functions.gen_framebuffers(1, @ptrCast(&framebuffer));
    return framebuffer;
}

export fn loomis_gl_delete_framebuffer(framebuffer: u32) callconv(.c) void {
    const framebuffers = [1]u32{framebuffer};
    functions.delete_framebuffers(1, @ptrCast(&framebuffers));
}

export fn loomis_gl_bind_framebuffer(framebuffer: u32) callconv(.c) void {
    functions.bind_framebuffer(gl_framebuffer, framebuffer);
}

export fn loomis_gl_attach_color_texture(texture: u32) callconv(.c) u32 {
    functions.framebuffer_texture_2d(gl_framebuffer, gl_color_attachment0, gl_texture_2d, texture, 0);
    return if (functions.check_framebuffer_status(gl_framebuffer) == gl_framebuffer_complete) 1 else 0;
}

export fn loomis_gl_active_texture_zero() callconv(.c) void {
    functions.active_texture(gl_texture0);
}

export fn loomis_gl_enable_blend() callconv(.c) void {
    functions.enable(gl_blend);
    functions.blend_func(gl_src_alpha, gl_one_minus_src_alpha);
}

export fn loomis_gl_enable_blend_premultiplied_source() callconv(.c) void {
    functions.enable(gl_blend);
    functions.blend_func_separate(gl_src_alpha, gl_one_minus_src_alpha, gl_one, gl_one_minus_src_alpha);
}

export fn loomis_gl_enable_blend_premultiplied() callconv(.c) void {
    functions.enable(gl_blend);
    functions.blend_func(gl_one, gl_one_minus_src_alpha);
}

export fn loomis_gl_depth_mask(write: u32) callconv(.c) void {
    functions.depth_mask(if (write != 0) 1 else 0);
}

export fn loomis_gl_disable_blend() callconv(.c) void {
    functions.disable(gl_blend);
}

export fn loomis_gl_enable_cull() callconv(.c) void {
    functions.enable(gl_cull_face);
}

export fn loomis_gl_disable_cull() callconv(.c) void {
    functions.disable(gl_cull_face);
}

export fn loomis_gl_enable_depth() callconv(.c) void {
    functions.enable(gl_depth_test);
    functions.depth_func(gl_lequal);
}

export fn loomis_gl_disable_depth() callconv(.c) void {
    functions.disable(gl_depth_test);
}

export fn loomis_gl_clear_depth() callconv(.c) void {
    functions.clear_depth(1.0);
    functions.clear(gl_depth_buffer_bit);
}

export fn loomis_gl_set_scissor(x: i32, y: i32, width: i32, height: i32) callconv(.c) void {
    functions.scissor(x, y, width, height);
    functions.enable(gl_scissor_test);
}

export fn loomis_gl_clear_scissor() callconv(.c) void {
    functions.disable(gl_scissor_test);
}

export fn loomis_gl_draw_triangles(first: i32, count: i32) callconv(.c) void {
    functions.draw_arrays(gl_triangles, first, count);
}

export fn loomis_gl_draw_elements_triangles(count: i32) callconv(.c) void {
    functions.draw_elements(gl_triangles, count, gl_unsigned_int, null);
}

export fn loomis_log(pointer: [*]const u8, length: usize) callconv(.c) void {
    std.debug.print("{s}\n", .{pointer[0..length]});
}
