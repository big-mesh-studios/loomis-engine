//! First engine RHI: one coloured/textured triangle shader over the GL/WebGL2 common subset.
//!
//! It is intentionally small. 2D sprites/tile maps and unlit 3D meshes both submit `Vertex`
//! arrays with a model/view-projection matrix and a texture. Lighting, multi-texture batches,
//! render targets, and advanced backends arrive in later slices without changing this API.

const std = @import("std");
const builtin = @import("builtin");
const gl = @import("gl_api.zig");
const types = @import("types.zig");
const math = @import("math.zig");

pub const Vertex = types.Vertex;
pub const Color = types.Color;
pub const TextureHandle = types.TextureHandle;
pub const Mat4 = math.Mat4;

const is_wasm = builtin.cpu.arch.isWasm();

const shader_header = if (is_wasm)
    "#version 300 es\nprecision highp float;\n"
else
    "#version 330 core\n";

const vertex_body =
    \\layout(location = 0) in vec3 a_position;
    \\layout(location = 1) in vec2 a_uv;
    \\layout(location = 2) in vec4 a_color;
    \\uniform mat4 u_view_projection;
    \\out vec2 v_uv;
    \\out vec4 v_color;
    \\void main() {
    \\    gl_Position = u_view_projection * vec4(a_position, 1.0);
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

const vertex_source = shader_header ++ vertex_body;
const fragment_source = shader_header ++ fragment_body;

pub const Renderer = struct {
    initialized: bool = false,
    program: u32 = 0,
    vertex_array: u32 = 0,
    vertex_buffer: u32 = 0,
    solid_texture: TextureHandle = .{},
    view_projection_uniform: i32 = -1,
    atlas_uniform: i32 = -1,
    depth_enabled: bool = false,

    pub fn init(self: *Renderer) !void {
        if (self.initialized) return;

        const vertex_shader = gl.createShader(.vertex);
        gl.shaderSource(vertex_shader, vertex_source);
        gl.compileShader(vertex_shader);
        if (!gl.shaderCompiled(vertex_shader)) {
            gl.log("loomis: engine vertex shader compilation failed");
            return error.ShaderCompilationFailed;
        }
        const fragment_shader = gl.createShader(.fragment);
        gl.shaderSource(fragment_shader, fragment_source);
        gl.compileShader(fragment_shader);
        if (!gl.shaderCompiled(fragment_shader)) {
            gl.log("loomis: engine fragment shader compilation failed");
            return error.ShaderCompilationFailed;
        }

        self.program = gl.createProgram();
        gl.attachShader(self.program, vertex_shader);
        gl.attachShader(self.program, fragment_shader);
        gl.linkProgram(self.program);
        if (!gl.programLinked(self.program)) {
            gl.log("loomis: engine shader program linking failed");
            return error.ProgramLinkFailed;
        }
        self.view_projection_uniform = gl.getUniform(self.program, "u_view_projection");
        self.atlas_uniform = gl.getUniform(self.program, "u_atlas");

        self.vertex_array = gl.createVertexArray();
        gl.bindVertexArray(self.vertex_array);
        self.vertex_buffer = gl.createBuffer();
        gl.bindArrayBuffer(self.vertex_buffer);
        const stride: i32 = @intCast(@sizeOf(Vertex));
        gl.enableAttribute(0);
        gl.setAttribute(0, 3, stride, @offsetOf(Vertex, "position"));
        gl.enableAttribute(1);
        gl.setAttribute(1, 2, stride, @offsetOf(Vertex, "uv"));
        gl.enableAttribute(2);
        gl.setAttribute(2, 4, stride, @offsetOf(Vertex, "color"));

        gl.enableBlend();
        const white = [4]u8{ 255, 255, 255, 255 };
        self.solid_texture = try self.createTextureRgba(1, 1, &white);
        self.initialized = true;
    }

    pub fn createTextureRgba(self: *Renderer, width: u32, height: u32, pixels: []const u8) !TextureHandle {
        _ = self;
        const texture = gl.createTexture();
        if (texture == 0) return error.TextureCreationFailed;
        gl.bindTexture2d(texture);
        gl.uploadRgbaTexture(@intCast(width), @intCast(height), pixels.ptr);
        gl.textureNearestClamp();
        return .{ .id = texture };
    }

    /// Start a frame. Colour and depth are cleared once; batches choose whether depth test is
    /// active (2D off, 3D on).
    pub fn beginFrame(self: *Renderer, width: i32, height: i32, clear: Color) void {
        _ = self;
        gl.viewport(@max(width, 1), @max(height, 1));
        gl.clear(clear.r, clear.g, clear.b, clear.a);
        gl.clearDepth();
    }

    pub fn drawBatch(
        self: *Renderer,
        vertices: []const Vertex,
        texture: TextureHandle,
        view_projection: Mat4,
        use_depth: bool,
    ) void {
        if (!self.initialized or vertices.len == 0) return;
        if (use_depth != self.depth_enabled) {
            if (use_depth) gl.enableDepth() else gl.disableDepth();
            self.depth_enabled = use_depth;
        }

        gl.useProgram(self.program);
        gl.uniformMat4(self.view_projection_uniform, &view_projection);
        gl.uniform1i(self.atlas_uniform, 0);
        gl.activeTextureZero();
        gl.bindTexture2d(if (texture.id != 0) texture.id else self.solid_texture.id);

        gl.bindVertexArray(self.vertex_array);
        gl.bindArrayBuffer(self.vertex_buffer);
        const bytes: [*]const u8 = @ptrCast(vertices.ptr);
        gl.uploadArrayBuffer(bytes[0 .. vertices.len * @sizeOf(Vertex)]);
        gl.drawTriangles(0, @intCast(vertices.len));
    }

    pub fn endFrame(self: *Renderer) void {
        if (self.depth_enabled) {
            gl.disableDepth();
            self.depth_enabled = false;
        }
    }

    pub fn solidTexture(self: *const Renderer) TextureHandle {
        return self.solid_texture;
    }
};

test "engine vertex layout is tightly packed for the shader attribute offsets" {
    try std.testing.expectEqual(@as(usize, 36), @sizeOf(Vertex));
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Vertex, "position"));
    try std.testing.expectEqual(@as(usize, 12), @offsetOf(Vertex, "uv"));
    try std.testing.expectEqual(@as(usize, 20), @offsetOf(Vertex, "color"));
    try std.testing.expect(std.mem.indexOf(u8, vertex_source, "u_view_projection") != null);
}
