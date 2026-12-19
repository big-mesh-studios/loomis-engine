//! Minimal shared 2D renderer used by both Phase 0 hosts.
//!
//! One vertex buffer, one shader program, one texture atlas, one draw call per frame. The
//! important part is not the feature count: it is that the same shader body, vertex layout,
//! draw list, and upload path run through WebGL2 and desktop OpenGL.

const std = @import("std");
const builtin = @import("builtin");
const gl = @import("gl_api.zig");
const app_mod = @import("app.zig");
const font = @import("font.zig");

const Color = app_mod.Color;
const Vertex = app_mod.Vertex;

const is_wasm = builtin.cpu.arch.isWasm();

const vertex_header = if (is_wasm)
    "#version 300 es\nprecision highp float;\n"
else
    "#version 330 core\n";

const fragment_header = if (is_wasm)
    "#version 300 es\nprecision mediump float;\n"
else
    "#version 330 core\n";

const vertex_body =
    \\layout(location = 0) in vec2 a_position;
    \\layout(location = 1) in vec2 a_uv;
    \\layout(location = 2) in vec4 a_color;
    \\uniform vec2 u_viewport;
    \\out vec2 v_uv;
    \\out vec4 v_color;
    \\void main() {
    \\    vec2 ndc = vec2(
    \\        (a_position.x / u_viewport.x) * 2.0 - 1.0,
    \\        1.0 - (a_position.y / u_viewport.y) * 2.0
    \\    );
    \\    gl_Position = vec4(ndc, 0.0, 1.0);
    \\    v_uv = a_uv;
    \\    v_color = a_color;
    \\}
;

const fragment_body =
    \\in vec2 v_uv;
    \\in vec4 v_color;
    \\uniform sampler2D u_atlas;
    \\out vec4 frag_color;
    \\void main() {
    \\    float coverage = texture(u_atlas, v_uv).a;
    \\    frag_color = vec4(v_color.rgb, v_color.a * coverage);
    \\}
;

const vertex_source = vertex_header ++ vertex_body;
const fragment_source = fragment_header ++ fragment_body;

pub const Renderer = struct {
    initialized: bool = false,
    program: u32 = 0,
    vertex_array: u32 = 0,
    vertex_buffer: u32 = 0,
    atlas_texture: u32 = 0,
    viewport_uniform: i32 = -1,
    atlas_uniform: i32 = -1,

    pub fn init(self: *Renderer) !void {
        if (self.initialized) return;

        const vertex_shader = gl.createShader(.vertex);
        gl.shaderSource(vertex_shader, vertex_source);
        gl.compileShader(vertex_shader);
        if (!gl.shaderCompiled(vertex_shader)) {
            gl.log("loomis: vertex shader compilation failed");
            return error.ShaderCompilationFailed;
        }

        const fragment_shader = gl.createShader(.fragment);
        gl.shaderSource(fragment_shader, fragment_source);
        gl.compileShader(fragment_shader);
        if (!gl.shaderCompiled(fragment_shader)) {
            gl.log("loomis: fragment shader compilation failed");
            return error.ShaderCompilationFailed;
        }

        const program = gl.createProgram();
        gl.attachShader(program, vertex_shader);
        gl.attachShader(program, fragment_shader);
        gl.linkProgram(program);
        if (!gl.programLinked(program)) {
            gl.log("loomis: shader program linking failed");
            return error.ProgramLinkFailed;
        }
        self.program = program;
        self.viewport_uniform = gl.getUniform(program, "u_viewport");
        self.atlas_uniform = gl.getUniform(program, "u_atlas");

        self.vertex_array = gl.createVertexArray();
        gl.bindVertexArray(self.vertex_array);
        self.vertex_buffer = gl.createBuffer();
        gl.bindArrayBuffer(self.vertex_buffer);

        const stride: i32 = @intCast(@sizeOf(Vertex));
        gl.enableAttribute(0);
        gl.setAttribute(0, 2, stride, @offsetOf(Vertex, "x"));
        gl.enableAttribute(1);
        gl.setAttribute(1, 2, stride, @offsetOf(Vertex, "u"));
        gl.enableAttribute(2);
        gl.setAttribute(2, 4, stride, @offsetOf(Vertex, "r"));

        self.atlas_texture = gl.createTexture();
        gl.bindTexture2d(self.atlas_texture);
        gl.uploadRgbaTexture(font.atlas_width, font.atlas_height, &font.atlas_pixels);
        gl.textureNearestClamp();

        gl.enableBlend();
        self.initialized = true;
    }

    pub fn draw(self: *Renderer, width: i32, height: i32, clear_color: Color, vertices: []const Vertex) void {
        gl.viewport(width, height);
        gl.clear(clear_color.r, clear_color.g, clear_color.b, clear_color.a);
        if (!self.initialized or vertices.len == 0) return;

        gl.useProgram(self.program);
        gl.uniform2f(self.viewport_uniform, @floatFromInt(width), @floatFromInt(height));
        gl.uniform1i(self.atlas_uniform, 0);

        gl.activeTextureZero();
        gl.bindTexture2d(self.atlas_texture);

        gl.bindVertexArray(self.vertex_array);
        gl.bindArrayBuffer(self.vertex_buffer);
        const bytes: [*]const u8 = @ptrCast(vertices.ptr);
        gl.uploadArrayBuffer(bytes[0 .. vertices.len * @sizeOf(Vertex)]);
        gl.drawTriangles(0, @intCast(vertices.len));
    }
};

test "shared shader bodies compile to a consistently shaped source on the test target" {
    try std.testing.expect(std.mem.startsWith(u8, vertex_source, "#version "));
    try std.testing.expect(std.mem.endsWith(u8, vertex_source, "}"));
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "texture(u_atlas") != null);
    try std.testing.expectEqual(@as(usize, 32), @sizeOf(Vertex));
}
