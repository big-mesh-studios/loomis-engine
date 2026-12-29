//! Semantic GL operations used by the Loomis renderer.
//!
//! On wasm these are imports supplied by the checked-in host script. On native they are
//! exported wrappers around function pointers loaded through SDL_GL_GetProcAddress. Keeping
//! GL enums and state details inside the backends lets the shared renderer stay
//! target-agnostic.

pub const ShaderKind = enum(u32) {
    vertex = 0,
    fragment = 1,
};

/// Semantic backend capability queries. Hosts translate these to the right GL/GLES/WebGL
/// enum and normalize component counts to vec4 uniform slots where APIs differ.
pub const Capability = enum(u32) {
    max_texture_size = 1,
    max_vertex_uniform_vectors = 2,
    max_fragment_uniform_vectors = 3,
    max_texture_image_units = 4,
};

pub const BackendString = enum(u32) {
    vendor = 0,
    renderer = 1,
    version = 2,
    shading_language = 3,
};

extern fn loomis_gl_clear(r: f32, g: f32, b: f32, a: f32) void;
extern fn loomis_gl_viewport(width: i32, height: i32) void;
extern fn loomis_gl_set_viewport(x: i32, y: i32, width: i32, height: i32) void;

extern fn loomis_gl_create_shader(kind: ShaderKind) u32;
extern fn loomis_gl_shader_source(shader: u32, source: [*]const u8, len: usize) void;
extern fn loomis_gl_compile_shader(shader: u32) void;
extern fn loomis_gl_shader_compiled(shader: u32) u32;

extern fn loomis_gl_create_program() u32;
extern fn loomis_gl_attach_shader(program: u32, shader: u32) void;
extern fn loomis_gl_link_program(program: u32) void;
extern fn loomis_gl_program_linked(program: u32) u32;
extern fn loomis_gl_use_program(program: u32) void;
extern fn loomis_gl_get_uniform(program: u32, name: [*]const u8, len: usize) i32;
extern fn loomis_gl_get_integer(capability: u32) i32;
extern fn loomis_gl_get_string(kind: u32, output: [*]u8, capacity: i32) i32;
extern fn loomis_gl_uniform_1i(location: i32, value: i32) void;
extern fn loomis_gl_uniform_2f(location: i32, x: f32, y: f32) void;
extern fn loomis_gl_uniform_mat4(location: i32, matrix: [*]const f32) void;
extern fn loomis_gl_uniform_1f(location: i32, value: f32) void;
extern fn loomis_gl_uniform_3f(location: i32, x: f32, y: f32, z: f32) void;
extern fn loomis_gl_uniform_4f(location: i32, x: f32, y: f32, z: f32, w: f32) void;

extern fn loomis_gl_create_vertex_array() u32;
extern fn loomis_gl_delete_vertex_array(vertex_array: u32) void;
extern fn loomis_gl_bind_vertex_array(vertex_array: u32) void;
extern fn loomis_gl_create_buffer() u32;
extern fn loomis_gl_delete_buffer(buffer: u32) void;
extern fn loomis_gl_bind_array_buffer(buffer: u32) void;
extern fn loomis_gl_upload_array_buffer(data: [*]const u8, len: usize) void;
extern fn loomis_gl_bind_element_array_buffer(buffer: u32) void;
extern fn loomis_gl_upload_element_buffer(data: [*]const u8, len: usize) void;
extern fn loomis_gl_enable_attribute(index: u32) void;
extern fn loomis_gl_set_attribute(
    index: u32,
    component_count: i32,
    stride_bytes: i32,
    offset_bytes: usize,
) void;

extern fn loomis_gl_create_texture() u32;
extern fn loomis_gl_delete_texture(texture: u32) void;
extern fn loomis_gl_bind_texture_2d(texture: u32) void;
extern fn loomis_gl_upload_rgba_texture(width: i32, height: i32, pixels: [*]const u8) void;
extern fn loomis_gl_allocate_rgba_texture(width: i32, height: i32) void;
extern fn loomis_gl_texture_nearest_clamp() void;
extern fn loomis_gl_texture_linear_mipmap_clamp() void;
extern fn loomis_gl_generate_mipmap() void;
extern fn loomis_gl_create_framebuffer() u32;
extern fn loomis_gl_delete_framebuffer(framebuffer: u32) void;
extern fn loomis_gl_bind_framebuffer(framebuffer: u32) void;
extern fn loomis_gl_attach_color_texture(texture: u32) u32;
extern fn loomis_gl_active_texture_zero() void;

extern fn loomis_gl_enable_blend() void;
extern fn loomis_gl_enable_blend_premultiplied_source() void;
extern fn loomis_gl_enable_blend_premultiplied() void;
extern fn loomis_gl_disable_blend() void;
extern fn loomis_gl_depth_mask(write: u32) void;
extern fn loomis_gl_enable_cull() void;
extern fn loomis_gl_disable_cull() void;
extern fn loomis_gl_enable_depth() void;
extern fn loomis_gl_disable_depth() void;
extern fn loomis_gl_clear_depth() void;
extern fn loomis_gl_draw_triangles(first: i32, count: i32) void;
extern fn loomis_gl_draw_elements_triangles(count: i32) void;
extern fn loomis_gl_set_scissor(x: i32, y: i32, width: i32, height: i32) void;
extern fn loomis_gl_clear_scissor() void;

pub fn clear(r: f32, g: f32, b: f32, a: f32) void {
    loomis_gl_clear(r, g, b, a);
}

pub fn viewport(width: i32, height: i32) void {
    loomis_gl_viewport(width, height);
}

pub fn setViewport(x: i32, y: i32, width: i32, height: i32) void {
    loomis_gl_set_viewport(x, y, width, height);
}

pub fn createShader(kind: ShaderKind) u32 {
    return loomis_gl_create_shader(kind);
}

pub fn shaderSource(shader: u32, source: []const u8) void {
    loomis_gl_shader_source(shader, source.ptr, source.len);
}

pub fn compileShader(shader: u32) void {
    loomis_gl_compile_shader(shader);
}

pub fn shaderCompiled(shader: u32) bool {
    return loomis_gl_shader_compiled(shader) != 0;
}

pub fn createProgram() u32 {
    return loomis_gl_create_program();
}

pub fn attachShader(program: u32, shader: u32) void {
    loomis_gl_attach_shader(program, shader);
}

pub fn linkProgram(program: u32) void {
    loomis_gl_link_program(program);
}

pub fn programLinked(program: u32) bool {
    return loomis_gl_program_linked(program) != 0;
}

pub fn useProgram(program: u32) void {
    loomis_gl_use_program(program);
}

pub fn getUniform(program: u32, name: []const u8) i32 {
    return loomis_gl_get_uniform(program, name.ptr, name.len);
}

pub fn getInteger(capability: Capability) i32 {
    return loomis_gl_get_integer(@backingInt(capability));
}

/// Copy a backend string into `output`, null-terminating when possible. Returns the written
/// prefix without the terminator, or an empty slice when the host has no value.
pub fn getString(kind: BackendString, output: []u8) []const u8 {
    if (output.len == 0) return "";
    const written = loomis_gl_get_string(@backingInt(kind), output.ptr, @intCast(output.len));
    if (written <= 0) return "";
    const length = @min(@as(usize, @intCast(written)), output.len - 1);
    return output[0..length];
}

pub fn uniform1i(location: i32, value: i32) void {
    loomis_gl_uniform_1i(location, value);
}

pub fn uniform2f(location: i32, x: f32, y: f32) void {
    loomis_gl_uniform_2f(location, x, y);
}

pub fn uniformMat4(location: i32, matrix: *const [16]f32) void {
    loomis_gl_uniform_mat4(location, matrix);
}

pub fn uniform1f(location: i32, value: f32) void {
    loomis_gl_uniform_1f(location, value);
}

pub fn uniform3f(location: i32, x: f32, y: f32, z: f32) void {
    loomis_gl_uniform_3f(location, x, y, z);
}

pub fn uniform4f(location: i32, x: f32, y: f32, z: f32, w: f32) void {
    loomis_gl_uniform_4f(location, x, y, z, w);
}

pub fn createVertexArray() u32 {
    return loomis_gl_create_vertex_array();
}

pub fn deleteVertexArray(vertex_array: u32) void {
    loomis_gl_delete_vertex_array(vertex_array);
}

pub fn bindVertexArray(vertex_array: u32) void {
    loomis_gl_bind_vertex_array(vertex_array);
}

pub fn createBuffer() u32 {
    return loomis_gl_create_buffer();
}

pub fn deleteBuffer(buffer: u32) void {
    loomis_gl_delete_buffer(buffer);
}

pub fn bindArrayBuffer(buffer: u32) void {
    loomis_gl_bind_array_buffer(buffer);
}

pub fn uploadArrayBuffer(data: []const u8) void {
    loomis_gl_upload_array_buffer(data.ptr, data.len);
}

pub fn bindElementArrayBuffer(buffer: u32) void {
    loomis_gl_bind_element_array_buffer(buffer);
}

pub fn uploadElementBuffer(data: []const u8) void {
    loomis_gl_upload_element_buffer(data.ptr, data.len);
}

pub fn enableAttribute(index: u32) void {
    loomis_gl_enable_attribute(index);
}

pub fn setAttribute(index: u32, component_count: i32, stride_bytes: i32, offset_bytes: usize) void {
    loomis_gl_set_attribute(index, component_count, stride_bytes, offset_bytes);
}

pub fn createTexture() u32 {
    return loomis_gl_create_texture();
}

pub fn deleteTexture(texture: u32) void {
    loomis_gl_delete_texture(texture);
}

pub fn bindTexture2d(texture: u32) void {
    loomis_gl_bind_texture_2d(texture);
}

pub fn uploadRgbaTexture(width: i32, height: i32, pixels: [*]const u8) void {
    loomis_gl_upload_rgba_texture(width, height, pixels);
}

/// Allocate an empty RGBA texture that will be rendered into through a framebuffer.
pub fn allocateRgbaTexture(width: i32, height: i32) void {
    loomis_gl_allocate_rgba_texture(width, height);
}

pub fn textureNearestClamp() void {
    loomis_gl_texture_nearest_clamp();
}

pub fn textureLinearMipmapClamp() void {
    loomis_gl_texture_linear_mipmap_clamp();
}

pub fn generateMipmap() void {
    loomis_gl_generate_mipmap();
}

pub fn createFramebuffer() u32 {
    return loomis_gl_create_framebuffer();
}

pub fn deleteFramebuffer(framebuffer: u32) void {
    loomis_gl_delete_framebuffer(framebuffer);
}

pub fn bindFramebuffer(framebuffer: u32) void {
    loomis_gl_bind_framebuffer(framebuffer);
}

/// Attach `texture` to the currently bound framebuffer's colour slot and report completeness.
pub fn attachColorTexture(texture: u32) bool {
    return loomis_gl_attach_color_texture(texture) != 0;
}

pub fn activeTextureZero() void {
    loomis_gl_active_texture_zero();
}

pub fn enableBlend() void {
    loomis_gl_enable_blend();
}

/// Blend straight-alpha source colours into a transparent render target while accumulating
/// alpha correctly, leaving premultiplied colour in the target.
pub fn enableBlendPremultipliedSource() void {
    loomis_gl_enable_blend_premultiplied_source();
}

/// Composite an already-premultiplied texture onto the destination.
pub fn enableBlendPremultiplied() void {
    loomis_gl_enable_blend_premultiplied();
}

pub fn disableBlend() void {
    loomis_gl_disable_blend();
}

pub fn depthMask(write: u32) void {
    loomis_gl_depth_mask(write);
}

pub fn enableCull() void {
    loomis_gl_enable_cull();
}

pub fn disableCull() void {
    loomis_gl_disable_cull();
}

pub fn enableDepth() void {
    loomis_gl_enable_depth();
}

pub fn disableDepth() void {
    loomis_gl_disable_depth();
}

pub fn clearDepth() void {
    loomis_gl_clear_depth();
}

pub fn drawTriangles(first: i32, count: i32) void {
    loomis_gl_draw_triangles(first, count);
}

/// Host logging import. The web backend writes to the console; native writes to stderr.
extern fn loomis_log(ptr: [*]const u8, len: usize) void;

pub fn drawElementsTriangles(count: i32) void {
    loomis_gl_draw_elements_triangles(count);
}

/// Set a GL bottom-left-origin scissor rectangle in physical pixels.
pub fn setScissor(x: i32, y: i32, width: i32, height: i32) void {
    loomis_gl_set_scissor(x, y, width, height);
}

pub fn clearScissor() void {
    loomis_gl_clear_scissor();
}

pub fn log(comptime message: []const u8) void {
    loomis_log(message.ptr, message.len);
}
