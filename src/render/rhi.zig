//! First engine RHI: coloured/textured triangles with optional directional lighting.
//!
//! 2D sprites/tile maps submit CPU-built vertex batches. 3D meshes are indexed GPU meshes drawn
//! with a model matrix and lighting. Both paths use the same vertex layout and shader program,
//! staying inside the GL 3.3 / WebGL2 common subset.

const std = @import("std");
const builtin = @import("builtin");
const gl = @import("gl_api.zig");
const types = @import("types.zig");
const math = @import("math.zig");
const mesh_data = @import("mesh.zig");

pub const Vertex = types.Vertex;
pub const UiShapeVertex = types.UiShapeVertex;
pub const Color = types.Color;
pub const TextureHandle = types.TextureHandle;
pub const Material = types.Material;
pub const Lighting = types.Lighting;
pub const MeshData = mesh_data.MeshData;
pub const Mat4 = math.Mat4;

const is_gles = builtin.cpu.arch.isWasm() or builtin.target.abi.isAndroid();

const shader_header = if (is_gles)
    "#version 300 es\nprecision highp float;\n"
else
    "#version 330 core\n";

const vertex_body =
    \\layout(location = 0) in vec3 a_position;
    \\layout(location = 1) in vec3 a_normal;
    \\layout(location = 2) in vec2 a_uv;
    \\layout(location = 3) in vec4 a_color;
    \\uniform mat4 u_view_projection;
    \\uniform mat4 u_model;
    \\out vec2 v_uv;
    \\out vec4 v_color;
    \\out vec3 v_world_normal;
    \\void main() {
    \\    vec4 world_position = u_model * vec4(a_position, 1.0);
    \\    gl_Position = u_view_projection * world_position;
    \\    v_world_normal = mat3(u_model[0].xyz, u_model[1].xyz, u_model[2].xyz) * a_normal;
    \\    v_uv = a_uv;
    \\    v_color = a_color;
    \\}
;

const fragment_body =
    \\in vec2 v_uv;
    \\in vec4 v_color;
    \\in vec3 v_world_normal;
    \\uniform sampler2D u_atlas;
    \\uniform vec4 u_tint;
    \\uniform vec3 u_light_direction;
    \\uniform float u_ambient;
    \\uniform float u_diffuse;
    \\uniform int u_lighting;
    \\out vec4 frag_color;
    \\void main() {
    \\    vec4 base = texture(u_atlas, v_uv) * v_color * u_tint;
    \\    vec3 lit_color = base.rgb;
    \\    if (u_lighting != 0) {
    \\        vec3 normal = normalize(v_world_normal);
    \\        float direct = max(dot(normal, normalize(u_light_direction)), 0.0);
    \\        lit_color *= u_ambient + u_diffuse * direct;
    \\    }
    \\    frag_color = vec4(lit_color, base.a);
    \\}
;

const vertex_source = shader_header ++ vertex_body;
const fragment_source = shader_header ++ fragment_body;

const shape_vertex_body =
    \\layout(location = 0) in vec3 a_position;
    \\layout(location = 1) in vec2 a_local;
    \\layout(location = 2) in vec2 a_size;
    \\layout(location = 3) in vec4 a_color;
    \\layout(location = 4) in vec4 a_border_color;
    \\layout(location = 5) in float a_radius;
    \\layout(location = 6) in float a_border_width;
    \\uniform mat4 u_view_projection;
    \\out vec2 v_local;
    \\out vec2 v_size;
    \\out vec4 v_color;
    \\out vec4 v_border_color;
    \\out float v_radius;
    \\out float v_border_width;
    \\void main() {
    \\    gl_Position = u_view_projection * vec4(a_position, 1.0);
    \\    v_local = a_local;
    \\    v_size = a_size;
    \\    v_color = a_color;
    \\    v_border_color = a_border_color;
    \\    v_radius = a_radius;
    \\    v_border_width = a_border_width;
    \\}
;

const shape_fragment_body =
    \\in vec2 v_local;
    \\in vec2 v_size;
    \\in vec4 v_color;
    \\in vec4 v_border_color;
    \\in float v_radius;
    \\in float v_border_width;
    \\out vec4 frag_color;
    \\void main() {
    \\    float radius = clamp(v_radius, 0.0, min(v_size.x, v_size.y) * 0.5);
    \\    vec2 half_size = v_size * 0.5;
    \\    vec2 point = v_local - half_size;
    \\    vec2 q = abs(point) - (half_size - vec2(radius));
    \\    float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    \\    float aa = 1.0;
    \\    float fill_coverage = clamp(0.5 - distance / aa, 0.0, 1.0);
    \\    float inner_coverage = v_border_width > 0.0
    \\        ? clamp(0.5 - (distance + v_border_width) / aa, 0.0, 1.0)
    \\        : fill_coverage;
    \\    float border_coverage = max(fill_coverage - inner_coverage, 0.0);
    \\    float fill_alpha = v_color.a * inner_coverage;
    \\    float border_alpha = v_border_color.a * border_coverage;
    \\    float out_alpha = border_alpha + fill_alpha * (1.0 - border_alpha);
    \\    if (out_alpha <= 0.0001) discard;
    \\    vec3 out_rgb = (v_border_color.rgb * border_alpha +
    \\        v_color.rgb * fill_alpha * (1.0 - border_alpha)) / out_alpha;
    \\    frag_color = vec4(out_rgb, out_alpha);
    \\}
;

const shape_vertex_source = shader_header ++ shape_vertex_body;
const shape_fragment_source = shader_header ++ shape_fragment_body;

pub const GpuMesh = struct {
    vertex_array: u32,
    vertex_buffer: u32,
    index_buffer: u32,
    index_count: u32,
};

pub const Renderer = struct {
    initialized: bool = false,
    program: u32 = 0,
    vertex_array: u32 = 0,
    vertex_buffer: u32 = 0,
    solid_texture: TextureHandle = .{},
    view_projection_uniform: i32 = -1,
    model_uniform: i32 = -1,
    atlas_uniform: i32 = -1,
    tint_uniform: i32 = -1,
    light_direction_uniform: i32 = -1,
    ambient_uniform: i32 = -1,
    diffuse_uniform: i32 = -1,
    lighting_uniform: i32 = -1,
    depth_enabled: bool = false,
    frame_width: i32 = 1,
    frame_height: i32 = 1,
    shape_program: u32 = 0,
    shape_vertex_array: u32 = 0,
    shape_vertex_buffer: u32 = 0,
    shape_view_projection_uniform: i32 = -1,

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
        self.model_uniform = gl.getUniform(self.program, "u_model");
        self.atlas_uniform = gl.getUniform(self.program, "u_atlas");
        self.tint_uniform = gl.getUniform(self.program, "u_tint");
        self.light_direction_uniform = gl.getUniform(self.program, "u_light_direction");
        self.ambient_uniform = gl.getUniform(self.program, "u_ambient");
        self.diffuse_uniform = gl.getUniform(self.program, "u_diffuse");
        self.lighting_uniform = gl.getUniform(self.program, "u_lighting");

        self.vertex_array = gl.createVertexArray();
        self.vertex_buffer = gl.createBuffer();
        gl.bindVertexArray(self.vertex_array);
        gl.bindArrayBuffer(self.vertex_buffer);
        configureVertexAttributes();

        const shape_vertex_shader = gl.createShader(.vertex);
        gl.shaderSource(shape_vertex_shader, shape_vertex_source);
        gl.compileShader(shape_vertex_shader);
        if (!gl.shaderCompiled(shape_vertex_shader)) {
            gl.log("loomis: ui shape vertex shader compilation failed");
            return error.ShaderCompilationFailed;
        }
        const shape_fragment_shader = gl.createShader(.fragment);
        gl.shaderSource(shape_fragment_shader, shape_fragment_source);
        gl.compileShader(shape_fragment_shader);
        if (!gl.shaderCompiled(shape_fragment_shader)) {
            gl.log("loomis: ui shape fragment shader compilation failed");
            return error.ShaderCompilationFailed;
        }
        self.shape_program = gl.createProgram();
        gl.attachShader(self.shape_program, shape_vertex_shader);
        gl.attachShader(self.shape_program, shape_fragment_shader);
        gl.linkProgram(self.shape_program);
        if (!gl.programLinked(self.shape_program)) {
            gl.log("loomis: ui shape shader program linking failed");
            return error.ProgramLinkFailed;
        }
        self.shape_view_projection_uniform = gl.getUniform(self.shape_program, "u_view_projection");
        self.shape_vertex_array = gl.createVertexArray();
        self.shape_vertex_buffer = gl.createBuffer();
        gl.bindVertexArray(self.shape_vertex_array);
        gl.bindArrayBuffer(self.shape_vertex_buffer);
        configureShapeVertexAttributes();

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

    pub fn updateTextureRgba(self: *Renderer, handle: TextureHandle, width: u32, height: u32, pixels: []const u8) !void {
        _ = self;
        if (handle.id == 0) return error.InvalidTexture;
        gl.bindTexture2d(handle.id);
        gl.uploadRgbaTexture(@intCast(width), @intCast(height), pixels.ptr);
        gl.textureNearestClamp();
    }

    /// Upload an indexed CPU mesh into a dedicated VAO/VBO/EBO.
    pub fn createMesh(self: *Renderer, data: *const MeshData) !GpuMesh {
        _ = self;
        if (data.vertices.len == 0 or data.indices.len == 0) return error.EmptyMesh;
        const vertex_array = gl.createVertexArray();
        const vertex_buffer = gl.createBuffer();
        const index_buffer = gl.createBuffer();
        if (vertex_array == 0 or vertex_buffer == 0 or index_buffer == 0) return error.MeshCreationFailed;

        gl.bindVertexArray(vertex_array);
        gl.bindArrayBuffer(vertex_buffer);
        const vertex_bytes: [*]const u8 = @ptrCast(data.vertices.ptr);
        gl.uploadArrayBuffer(vertex_bytes[0 .. data.vertices.len * @sizeOf(Vertex)]);

        gl.bindElementArrayBuffer(index_buffer);
        const index_bytes: [*]const u8 = @ptrCast(data.indices.ptr);
        gl.uploadElementBuffer(index_bytes[0 .. data.indices.len * @sizeOf(u32)]);
        configureVertexAttributes();

        return .{
            .vertex_array = vertex_array,
            .vertex_buffer = vertex_buffer,
            .index_buffer = index_buffer,
            .index_count = @intCast(data.indices.len),
        };
    }

    /// Release a mesh's GPU buffers. Used by chunk streaming when a chunk leaves the window;
    /// stale vertex/index buffers would otherwise accumulate for the renderer's lifetime.
    pub fn deleteMesh(self: *Renderer, mesh: GpuMesh) void {
        _ = self;
        if (mesh.vertex_array != 0) gl.deleteVertexArray(mesh.vertex_array);
        if (mesh.vertex_buffer != 0) gl.deleteBuffer(mesh.vertex_buffer);
        if (mesh.index_buffer != 0) gl.deleteBuffer(mesh.index_buffer);
    }

    /// Reset the viewport to the full frame for an overlay pass without clearing. Depth test
    /// is turned off so editor gizmos draw over the scene.
    pub fn beginOverlay(self: *Renderer, width: i32, height: i32) void {
        self.frame_width = @max(width, 1);
        self.frame_height = @max(height, 1);
        gl.viewport(self.frame_width, self.frame_height);
        if (self.depth_enabled) {
            gl.disableDepth();
            self.depth_enabled = false;
        }
    }

    /// Start a full-frame pass. Colour and depth are cleared once; batches choose whether
    /// depth test is active (2D off, 3D on).
    pub fn beginFrame(self: *Renderer, width: i32, height: i32, clear: Color) void {
        self.beginFrameRegion(width, height, 0, 0, width, height, clear);
    }

    /// Clear the full frame, then restrict scene drawing to a top-left-origin pixel region
    /// (used by the editor so the real viewport renders under/inside retained UI chrome).
    pub fn beginFrameRegion(
        self: *Renderer,
        width: i32,
        height: i32,
        region_x: i32,
        region_y: i32,
        region_width: i32,
        region_height: i32,
        clear: Color,
    ) void {
        self.frame_width = @max(width, 1);
        self.frame_height = @max(height, 1);
        gl.clearScissor();
        const frame_width = self.frame_width;
        const frame_height = self.frame_height;
        gl.viewport(frame_width, frame_height);
        gl.clear(clear.r, clear.g, clear.b, clear.a);
        gl.clearDepth();
        gl.setViewport(
            region_x,
            frame_height - (region_y + region_height),
            @max(region_width, 1),
            @max(region_height, 1),
        );
    }

    /// Draw a CPU-built triangle batch in world space (2D or unlit use).
    pub fn drawBatch(
        self: *Renderer,
        vertices: []const Vertex,
        texture: TextureHandle,
        view_projection: Mat4,
        use_depth: bool,
    ) void {
        if (!self.initialized or vertices.len == 0) return;
        self.setDepth(use_depth);
        gl.useProgram(self.program);
        gl.uniformMat4(self.view_projection_uniform, &view_projection);
        gl.uniformMat4(self.model_uniform, &math.identity);
        self.bindTextures(texture);
        gl.uniform4f(self.tint_uniform, 1, 1, 1, 1);
        gl.uniform1i(self.lighting_uniform, 0);

        gl.bindVertexArray(self.vertex_array);
        gl.bindArrayBuffer(self.vertex_buffer);
        const bytes: [*]const u8 = @ptrCast(vertices.ptr);
        gl.uploadArrayBuffer(bytes[0 .. vertices.len * @sizeOf(Vertex)]);
        gl.drawTriangles(0, @intCast(vertices.len));
    }

    /// Draw an indexed GPU mesh with a model matrix, optional directional lighting, and a
    /// material tint/texture.
    pub fn drawMesh(
        self: *Renderer,
        mesh: GpuMesh,
        material: Material,
        view_projection: Mat4,
        model: Mat4,
        lighting: Lighting,
    ) void {
        if (!self.initialized or mesh.index_count == 0) return;
        self.setDepth(true);
        gl.useProgram(self.program);
        gl.uniformMat4(self.view_projection_uniform, &view_projection);
        gl.uniformMat4(self.model_uniform, &model);
        self.bindTextures(material.texture);
        gl.uniform4f(self.tint_uniform, material.tint.r, material.tint.g, material.tint.b, material.tint.a);
        gl.uniform3f(self.light_direction_uniform, lighting.direction[0], lighting.direction[1], lighting.direction[2]);
        gl.uniform1f(self.ambient_uniform, lighting.ambient);
        gl.uniform1f(self.diffuse_uniform, lighting.diffuse);
        gl.uniform1i(self.lighting_uniform, if (lighting.enabled) 1 else 0);

        gl.bindVertexArray(mesh.vertex_array);
        gl.drawElementsTriangles(@intCast(mesh.index_count));
    }

    pub fn endFrame(self: *Renderer) void {
        gl.clearScissor();
        if (self.depth_enabled) {
            gl.disableDepth();
            self.depth_enabled = false;
        }
    }

    /// Draw antialiased rounded/bordered rectangles through the dedicated UI shape shader.
    pub fn drawUiShapes(
        self: *Renderer,
        vertices: []const UiShapeVertex,
        view_projection: Mat4,
    ) void {
        if (!self.initialized or vertices.len == 0) return;
        self.setDepth(false);
        gl.useProgram(self.shape_program);
        gl.uniformMat4(self.shape_view_projection_uniform, &view_projection);
        gl.bindVertexArray(self.shape_vertex_array);
        gl.bindArrayBuffer(self.shape_vertex_buffer);
        const bytes: [*]const u8 = @ptrCast(vertices.ptr);
        gl.uploadArrayBuffer(bytes[0 .. vertices.len * @sizeOf(UiShapeVertex)]);
        gl.drawTriangles(0, @intCast(vertices.len));
    }

    /// Set a scissor rectangle in physical pixels with a top-left frame origin. The RHI flips
    /// to GL's bottom-left convention using the current frame height.
    pub fn setScissor(self: *const Renderer, x: i32, y: i32, width: i32, height: i32) void {
        const bottom_y = self.frame_height - (y + height);
        gl.setScissor(x, bottom_y, width, height);
    }

    pub fn clearScissor(self: *const Renderer) void {
        _ = self;
        gl.clearScissor();
    }

    pub fn solidTexture(self: *const Renderer) TextureHandle {
        return self.solid_texture;
    }

    fn setDepth(self: *Renderer, use_depth: bool) void {
        if (use_depth == self.depth_enabled) return;
        if (use_depth) gl.enableDepth() else gl.disableDepth();
        self.depth_enabled = use_depth;
    }

    fn bindTextures(self: *Renderer, texture: TextureHandle) void {
        gl.uniform1i(self.atlas_uniform, 0);
        gl.activeTextureZero();
        gl.bindTexture2d(if (texture.id != 0) texture.id else self.solid_texture.id);
    }
};

fn configureVertexAttributes() void {
    const stride: i32 = @intCast(@sizeOf(Vertex));
    gl.enableAttribute(0);
    gl.setAttribute(0, 3, stride, @offsetOf(Vertex, "position"));
    gl.enableAttribute(1);
    gl.setAttribute(1, 3, stride, @offsetOf(Vertex, "normal"));
    gl.enableAttribute(2);
    gl.setAttribute(2, 2, stride, @offsetOf(Vertex, "uv"));
    gl.enableAttribute(3);
    gl.setAttribute(3, 4, stride, @offsetOf(Vertex, "color"));
}

fn configureShapeVertexAttributes() void {
    const stride: i32 = @intCast(@sizeOf(UiShapeVertex));
    gl.enableAttribute(0);
    gl.setAttribute(0, 3, stride, @offsetOf(UiShapeVertex, "position"));
    gl.enableAttribute(1);
    gl.setAttribute(1, 2, stride, @offsetOf(UiShapeVertex, "local"));
    gl.enableAttribute(2);
    gl.setAttribute(2, 2, stride, @offsetOf(UiShapeVertex, "size"));
    gl.enableAttribute(3);
    gl.setAttribute(3, 4, stride, @offsetOf(UiShapeVertex, "color"));
    gl.enableAttribute(4);
    gl.setAttribute(4, 4, stride, @offsetOf(UiShapeVertex, "border_color"));
    gl.enableAttribute(5);
    gl.setAttribute(5, 1, stride, @offsetOf(UiShapeVertex, "radius"));
    gl.enableAttribute(6);
    gl.setAttribute(6, 1, stride, @offsetOf(UiShapeVertex, "border_width"));
}

test "engine vertex layout is tightly packed for the shader attribute offsets" {
    try std.testing.expectEqual(@as(usize, 48), @sizeOf(Vertex));
    try std.testing.expectEqual(@as(usize, 0), @offsetOf(Vertex, "position"));
    try std.testing.expectEqual(@as(usize, 12), @offsetOf(Vertex, "normal"));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(Vertex, "uv"));
    try std.testing.expectEqual(@as(usize, 32), @offsetOf(Vertex, "color"));
    try std.testing.expect(std.mem.indexOf(u8, vertex_source, "u_view_projection") != null);
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "u_lighting") != null);
    try std.testing.expect(std.mem.indexOf(u8, shape_fragment_source, "v_border_width") != null);
}

test "built-in meshes have valid index ranges and vertex normals" {
    const meshes = [_]MeshData{ mesh_data.cube(), mesh_data.plane(), mesh_data.pyramid() };
    for (meshes) |data| {
        try std.testing.expect(data.indices.len % 3 == 0);
        for (data.indices) |index| try std.testing.expect(index < data.vertices.len);
        for (data.vertices) |vertex| {
            const length = @sqrt(vertex.normal[0] * vertex.normal[0] + vertex.normal[1] * vertex.normal[1] + vertex.normal[2] * vertex.normal[2]);
            try std.testing.expect(length > 0.5);
        }
    }
    try std.testing.expectEqual(@as(usize, 36), mesh_data.cube().indices.len);
}
