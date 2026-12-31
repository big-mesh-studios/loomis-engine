//! First engine RHI: coloured/textured triangles with optional multiple-light shading.
//!
//! 2D sprites/tile maps submit CPU-built vertex batches. 3D meshes are indexed GPU meshes drawn
//! with a model matrix, authored lights, and material parameters. Both paths use the same
//! vertex layout and shader program, staying inside the GL 3.3 / WebGL2 common subset.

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
    \\out vec3 v_world_position;
    \\void main() {
    \\    vec4 world_position = u_model * vec4(a_position, 1.0);
    \\    gl_Position = u_view_projection * world_position;
    \\    v_world_normal = mat3(u_model[0].xyz, u_model[1].xyz, u_model[2].xyz) * a_normal;
    \\    v_world_position = world_position.xyz;
    \\    v_uv = a_uv;
    \\    v_color = a_color;
    \\}
;

const fragment_body_template =
    \\in vec2 v_uv;
    \\in vec4 v_color;
    \\in vec3 v_world_normal;
    \\in vec3 v_world_position;
    \\uniform sampler2D u_atlas;
    \\uniform vec4 u_tint;
    \\uniform vec3 u_camera_position;
    \\uniform float u_ambient;
    \\uniform float u_roughness;
    \\uniform float u_metallic;
    \\uniform vec3 u_emissive;
    \\uniform int u_unlit;
    \\uniform int u_simple;
    \\uniform int u_light_count;
    \\uniform int u_light_kind[__MAX_LIGHTS__];
    \\uniform vec3 u_light_position[__MAX_LIGHTS__];
    \\uniform vec3 u_light_direction[__MAX_LIGHTS__];
    \\uniform vec3 u_light_color[__MAX_LIGHTS__];
    \\uniform vec4 u_light_params[__MAX_LIGHTS__];
    \\out vec4 frag_color;
    \\void main() {
    \\    vec4 base = texture(u_atlas, v_uv) * v_color * u_tint;
    \\    vec3 result = base.rgb;
    \\    if (u_unlit == 0) {
    \\        vec3 normal_raw = v_world_normal;
    \\        float normal_length = length(normal_raw);
    \\        vec3 normal = normal_length > 0.00001 ? normal_raw / normal_length : vec3(0.0, 1.0, 0.0);
    \\        if (u_simple != 0) {
    \\            float simple_key = max(dot(normal, vec3(-0.351, 0.803, 0.482)), 0.0);
    \\            float simple_fill = max(dot(normal, vec3(0.551, 0.150, -0.821)), 0.0);
    \\            float simple_up = normal.y * 0.5 + 0.5;
    \\            float simple_level = 0.62 + 0.36 * simple_key + 0.10 * simple_fill + 0.08 * simple_up;
    \\            vec3 simple_tint = mix(vec3(0.90, 0.93, 0.99), vec3(1.0, 0.98, 0.93), simple_up);
    \\            result = clamp(base.rgb * simple_tint * simple_level + u_emissive, 0.0, 1.0);
    \\        } else {
    \\            vec3 view_raw = u_camera_position - v_world_position;
    \\            float view_length = length(view_raw);
    \\            vec3 view_direction = view_length > 0.00001 ? view_raw / view_length : vec3(0.0, 0.0, 1.0);
    \\            vec3 diffuse_color = base.rgb * (1.0 - u_metallic);
    \\            vec3 specular_color = mix(vec3(0.04), base.rgb, u_metallic);
    \\            float roughness = clamp(u_roughness, 0.0, 1.0);
    \\            float shininess = mix(128.0, 4.0, roughness);
    \\            float specular_strength = 1.0 - roughness;
    \\            vec3 lit = base.rgb * u_ambient;
    \\            for (int index = 0; index < __MAX_LIGHTS__; ++index) {
    \\                if (index >= u_light_count) break;
    \\                vec3 light_direction;
    \\                float attenuation = 1.0;
    \\                int kind = u_light_kind[index];
    \\                if (kind == 0) {
    \\                    vec3 direction_raw = u_light_direction[index];
    \\                    float direction_length = length(direction_raw);
    \\                    light_direction = direction_length > 0.00001 ? direction_raw / direction_length : vec3(0.0, 1.0, 0.0);
    \\                } else {
    \\                    vec3 to_light = u_light_position[index] - v_world_position;
    \\                    float distance = length(to_light);
    \\                    light_direction = distance > 0.00001 ? to_light / distance : vec3(0.0, 1.0, 0.0);
    \\                    float range = max(u_light_params[index].x, 0.001);
    \\                    float falloff = clamp(1.0 - pow(distance / range, 4.0), 0.0, 1.0);
    \\                    attenuation = (falloff * falloff) / (1.0 + 0.1 * distance + 0.01 * distance * distance);
    \\                    if (kind == 2) {
    \\                        vec3 spot_raw = u_light_direction[index];
    \\                        float spot_length = length(spot_raw);
    \\                        vec3 spot_direction = spot_length > 0.00001 ? spot_raw / spot_length : vec3(0.0, -1.0, 0.0);
    \\                        float cone = dot(-light_direction, spot_direction);
    \\                        float outer_cos = u_light_params[index].z;
    \\                        float inner_cos = u_light_params[index].y;
    \\                        float cone_factor = inner_cos > outer_cos + 0.0001
    \\                            ? smoothstep(outer_cos, inner_cos, cone)
    \\                            : (cone >= inner_cos ? 1.0 : 0.0);
    \\                        attenuation *= cone_factor;
    \\                    }
    \\                }
    \\                float diffuse_amount = max(dot(normal, light_direction), 0.0);
    \\                vec3 halfway_raw = light_direction + view_direction;
    \\                float halfway_length = length(halfway_raw);
    \\                vec3 halfway = halfway_length > 0.00001 ? halfway_raw / halfway_length : normal;
    \\                float specular_amount = pow(max(dot(normal, halfway), 0.0), shininess) * specular_strength;
    \\                vec3 radiance = u_light_color[index] * attenuation;
    \\                lit += (diffuse_color * diffuse_amount + specular_color * specular_amount * diffuse_amount) * radiance;
    \\            }
    \\            result = clamp(lit + u_emissive, 0.0, 1.0);
    \\        }
    \\    }
    \\    frag_color = vec4(result, base.a);
    \\}
;

const light_capacity_token = "__MAX_LIGHTS__";

const vertex_source = shader_header ++ vertex_body;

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

pub const min_texture_size: i32 = 512;
pub const min_vertex_uniform_vectors: i32 = 16;
pub const fragment_uniform_base_vectors: i32 = 12;
pub const fragment_uniform_vectors_per_light: i32 = 5;

/// Queried backend limits and identity strings. A zero limit means the host could not report
/// a value; initialization then assumes the GL/GLES3/WebGL2 baseline instead of failing.
pub const BackendInfo = struct {
    max_texture_size: i32 = 0,
    max_vertex_uniform_vectors: i32 = 0,
    max_fragment_uniform_vectors: i32 = 0,
    max_texture_image_units: i32 = 0,
    max_lights: u8 = types.max_lights,
    vendor: [96]u8 = @splat(0),
    renderer: [128]u8 = @splat(0),
    version: [96]u8 = @splat(0),
    glsl: [96]u8 = @splat(0),

    pub fn vendorText(self: *const BackendInfo) []const u8 {
        return std.mem.sliceTo(&self.vendor, 0);
    }

    pub fn rendererText(self: *const BackendInfo) []const u8 {
        return std.mem.sliceTo(&self.renderer, 0);
    }

    pub fn versionText(self: *const BackendInfo) []const u8 {
        return std.mem.sliceTo(&self.version, 0);
    }

    pub fn glslText(self: *const BackendInfo) []const u8 {
        return std.mem.sliceTo(&self.glsl, 0);
    }
};

fn requiredFragmentUniformVectors(light_capacity: u8) i32 {
    return fragment_uniform_base_vectors + fragment_uniform_vectors_per_light * @as(i32, light_capacity);
}

fn chooseLightCapacity(fragment_vectors: i32) u8 {
    if (fragment_vectors <= 0) return types.max_lights;
    if (fragment_vectors >= requiredFragmentUniformVectors(types.max_lights)) return types.max_lights;
    if (fragment_vectors >= requiredFragmentUniformVectors(4)) return 4;
    if (fragment_vectors >= requiredFragmentUniformVectors(2)) return 2;
    if (fragment_vectors >= requiredFragmentUniformVectors(1)) return 1;
    return 0;
}

fn backendMeetsRequirements(info: BackendInfo) bool {
    if (info.max_lights == 0) return false;
    if (info.max_texture_size > 0 and info.max_texture_size < min_texture_size) return false;
    if (info.max_texture_image_units > 0 and info.max_texture_image_units < 1) return false;
    if (info.max_vertex_uniform_vectors > 0 and info.max_vertex_uniform_vectors < min_vertex_uniform_vectors) return false;
    return true;
}

fn textureFitsLimit(width: u32, height: u32, limit: i32) bool {
    if (limit <= 0) return true;
    const max_size: u32 = @intCast(limit);
    return width <= max_size and height <= max_size;
}

fn appendShaderPart(buffer: []u8, cursor: *usize, part: []const u8) !void {
    if (part.len > buffer.len - cursor.*) return error.ShaderSourceTooLarge;
    @memcpy(buffer[cursor.* .. cursor.* + part.len], part);
    cursor.* += part.len;
}

fn buildFragmentShaderSource(buffer: []u8, light_capacity: u8) ![]const u8 {
    var cursor: usize = 0;
    try appendShaderPart(buffer, &cursor, shader_header);
    var digits_buffer: [4]u8 = undefined;
    const digits = std.fmt.bufPrint(&digits_buffer, "{d}", .{light_capacity}) catch unreachable;
    var rest: []const u8 = fragment_body_template;
    while (std.mem.indexOf(u8, rest, light_capacity_token)) |index| {
        try appendShaderPart(buffer, &cursor, rest[0..index]);
        try appendShaderPart(buffer, &cursor, digits);
        rest = rest[index + light_capacity_token.len ..];
    }
    try appendShaderPart(buffer, &cursor, rest);
    return buffer[0..cursor];
}

fn finiteOr(value: f32, fallback: f32) f32 {
    return if (std.math.isFinite(value)) value else fallback;
}

fn clampFinite(value: f32, low: f32, high: f32, fallback: f32) f32 {
    return std.math.clamp(finiteOr(value, fallback), low, high);
}

fn queryBackendInfo() BackendInfo {
    var info = BackendInfo{};
    info.max_texture_size = gl.getInteger(.max_texture_size);
    info.max_vertex_uniform_vectors = gl.getInteger(.max_vertex_uniform_vectors);
    info.max_fragment_uniform_vectors = gl.getInteger(.max_fragment_uniform_vectors);
    info.max_texture_image_units = gl.getInteger(.max_texture_image_units);
    info.max_lights = chooseLightCapacity(info.max_fragment_uniform_vectors);
    _ = gl.getString(.vendor, &info.vendor);
    _ = gl.getString(.renderer, &info.renderer);
    _ = gl.getString(.version, &info.version);
    _ = gl.getString(.shading_language, &info.glsl);
    return info;
}

pub const BlendMode = enum {
    off,
    straight,
    /// Straight-alpha sources blended into a transparent target, leaving premultiplied colour.
    premultiplied_source,
    /// Already-premultiplied source composited over the destination.
    premultiplied,
};

pub const RenderTargetSampling = enum {
    /// Smooth UI/3D targets: linear filtering with mipmaps.
    linear_mipmap,
    /// Pixel-art targets: nearest sampling with no mipmap generation.
    nearest,
};

/// Offscreen colour texture and framebuffer owned by the renderer.
pub const RenderTarget = struct {
    framebuffer: u32 = 0,
    texture: TextureHandle = .{},
    width: u32 = 0,
    height: u32 = 0,
    sampling: RenderTargetSampling = .linear_mipmap,
};

pub const GpuMesh = struct {
    vertex_array: u32,
    vertex_buffer: u32,
    index_buffer: u32,
    index_count: u32,
};

pub const Renderer = struct {
    initialized: bool = false,
    backend: BackendInfo = .{},
    program: u32 = 0,
    vertex_array: u32 = 0,
    vertex_buffer: u32 = 0,
    solid_texture: TextureHandle = .{},
    view_projection_uniform: i32 = -1,
    model_uniform: i32 = -1,
    atlas_uniform: i32 = -1,
    tint_uniform: i32 = -1,
    camera_position_uniform: i32 = -1,
    ambient_uniform: i32 = -1,
    roughness_uniform: i32 = -1,
    metallic_uniform: i32 = -1,
    emissive_uniform: i32 = -1,
    unlit_uniform: i32 = -1,
    simple_uniform: i32 = -1,
    light_count_uniform: i32 = -1,
    light_kind_uniforms: [types.max_lights]i32 = @splat(-1),
    light_position_uniforms: [types.max_lights]i32 = @splat(-1),
    light_direction_uniforms: [types.max_lights]i32 = @splat(-1),
    light_color_uniforms: [types.max_lights]i32 = @splat(-1),
    light_params_uniforms: [types.max_lights]i32 = @splat(-1),
    depth_enabled: bool = false,
    blend_mode: BlendMode = .straight,
    active_framebuffer: u32 = 0,
    cull_enabled: bool = false,
    frame_width: i32 = 1,
    frame_height: i32 = 1,
    shape_program: u32 = 0,
    shape_vertex_array: u32 = 0,
    shape_vertex_buffer: u32 = 0,
    shape_view_projection_uniform: i32 = -1,

    pub fn init(self: *Renderer) !void {
        if (self.initialized) return;

        self.backend = queryBackendInfo();
        if (!backendMeetsRequirements(self.backend)) return error.InsufficientGlCapabilities;
        var fragment_source_buffer: [8192]u8 = undefined;
        const fragment_source = try buildFragmentShaderSource(&fragment_source_buffer, self.backend.max_lights);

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
        self.camera_position_uniform = gl.getUniform(self.program, "u_camera_position");
        self.ambient_uniform = gl.getUniform(self.program, "u_ambient");
        self.roughness_uniform = gl.getUniform(self.program, "u_roughness");
        self.metallic_uniform = gl.getUniform(self.program, "u_metallic");
        self.emissive_uniform = gl.getUniform(self.program, "u_emissive");
        self.unlit_uniform = gl.getUniform(self.program, "u_unlit");
        self.simple_uniform = gl.getUniform(self.program, "u_simple");
        self.light_count_uniform = gl.getUniform(self.program, "u_light_count");
        var uniform_name_buffer: [64]u8 = undefined;
        for (0..@as(usize, self.backend.max_lights)) |index| {
            self.light_kind_uniforms[index] = gl.getUniform(self.program, indexedUniformName(&uniform_name_buffer, "u_light_kind", index));
            self.light_position_uniforms[index] = gl.getUniform(self.program, indexedUniformName(&uniform_name_buffer, "u_light_position", index));
            self.light_direction_uniforms[index] = gl.getUniform(self.program, indexedUniformName(&uniform_name_buffer, "u_light_direction", index));
            self.light_color_uniforms[index] = gl.getUniform(self.program, indexedUniformName(&uniform_name_buffer, "u_light_color", index));
            self.light_params_uniforms[index] = gl.getUniform(self.program, indexedUniformName(&uniform_name_buffer, "u_light_params", index));
        }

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
        self.blend_mode = .straight;
        const white = [4]u8{ 255, 255, 255, 255 };
        self.solid_texture = try self.createTextureRgba(1, 1, &white);
        self.initialized = true;
    }

    pub fn createTextureRgba(self: *Renderer, width: u32, height: u32, pixels: []const u8) !TextureHandle {
        if (!textureFitsLimit(width, height, self.backend.max_texture_size)) return error.TextureTooLarge;
        const texture = gl.createTexture();
        if (texture == 0) return error.TextureCreationFailed;
        gl.bindTexture2d(texture);
        gl.uploadRgbaTexture(@intCast(width), @intCast(height), pixels.ptr);
        gl.textureNearestClamp();
        return .{ .id = texture };
    }

    pub fn updateTextureRgba(self: *Renderer, handle: TextureHandle, width: u32, height: u32, pixels: []const u8) !void {
        if (!textureFitsLimit(width, height, self.backend.max_texture_size)) return error.TextureTooLarge;
        if (handle.id == 0) return error.InvalidTexture;
        gl.bindTexture2d(handle.id);
        gl.uploadRgbaTexture(@intCast(width), @intCast(height), pixels.ptr);
        gl.textureNearestClamp();
    }

    /// Release a texture created with `createTextureRgba`. The caller must not use or
    /// destroy the handle again, and must not pass renderer-owned textures to it.
    pub fn destroyTexture(self: *Renderer, handle: TextureHandle) void {
        _ = self;
        if (handle.id != 0) gl.deleteTexture(handle.id);
    }

    /// Create an RGBA colour-only render target with linear, mipmapped sampling.
    pub fn createRenderTarget(self: *Renderer, width: u32, height: u32) !RenderTarget {
        return self.createRenderTargetWithSampling(width, height, .linear_mipmap);
    }

    /// Create an RGBA colour-only render target with an explicit sampling policy. Nearest
    /// targets skip mipmap generation and are meant to be upscaled with `GL_NEAREST`.
    pub fn createRenderTargetWithSampling(self: *Renderer, width: u32, height: u32, sampling: RenderTargetSampling) !RenderTarget {
        if (!self.initialized) return error.RendererNotInitialized;
        if (width == 0 or height == 0 or width > 8192 or height > 8192) return error.InvalidRenderTargetSize;
        if (!textureFitsLimit(width, height, self.backend.max_texture_size)) return error.TextureTooLarge;
        gl.activeTextureZero();
        const texture: TextureHandle = .{ .id = gl.createTexture() };
        if (texture.id == 0) return error.TextureCreationFailed;
        gl.bindTexture2d(texture.id);
        gl.allocateRgbaTexture(@intCast(width), @intCast(height));
        switch (sampling) {
            .linear_mipmap => gl.textureLinearMipmapClamp(),
            .nearest => gl.textureNearestClamp(),
        }
        const framebuffer = gl.createFramebuffer();
        if (framebuffer == 0) {
            gl.deleteTexture(texture.id);
            return error.FramebufferCreationFailed;
        }
        gl.bindFramebuffer(framebuffer);
        if (!gl.attachColorTexture(texture.id)) {
            gl.bindFramebuffer(0);
            gl.deleteFramebuffer(framebuffer);
            gl.deleteTexture(texture.id);
            return error.IncompleteFramebuffer;
        }
        gl.bindFramebuffer(0);
        return .{ .framebuffer = framebuffer, .texture = texture, .width = width, .height = height, .sampling = sampling };
    }

    pub fn deleteRenderTarget(self: *Renderer, target: *RenderTarget) void {
        if (target.framebuffer != 0) {
            if (self.active_framebuffer == target.framebuffer) {
                gl.bindFramebuffer(0);
                self.active_framebuffer = 0;
            }
            gl.deleteFramebuffer(target.framebuffer);
        }
        if (target.texture.id != 0) gl.deleteTexture(target.texture.id);
        target.* = .{};
    }

    /// Bind a target for a transparent UI pass, clearing it to transparent black.
    pub fn beginRenderTarget(self: *Renderer, target: RenderTarget) void {
        self.beginRenderTargetWithClear(target, .{ .r = 0, .g = 0, .b = 0, .a = 0 });
    }

    /// Bind a target and clear it to `clear` (for opaque scene targets such as pixel-art views).
    pub fn beginRenderTargetWithClear(self: *Renderer, target: RenderTarget, clear: Color) void {
        gl.activeTextureZero();
        gl.bindFramebuffer(target.framebuffer);
        self.active_framebuffer = target.framebuffer;
        self.frame_width = @intCast(@max(target.width, 1));
        self.frame_height = @intCast(@max(target.height, 1));
        gl.clearScissor();
        gl.viewport(self.frame_width, self.frame_height);
        self.setDepth(false);
        self.setCull(false);
        gl.clear(clear.r, clear.g, clear.b, clear.a);
    }

    /// Restore the default framebuffer and refresh mipmaps for mipmapped target textures.
    pub fn endRenderTarget(self: *Renderer, target: RenderTarget) void {
        gl.clearScissor();
        self.setDepth(false);
        gl.bindFramebuffer(0);
        self.active_framebuffer = 0;
        if (target.texture.id != 0 and target.sampling == .linear_mipmap) {
            gl.activeTextureZero();
            gl.bindTexture2d(target.texture.id);
            gl.generateMipmap();
        }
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
        if (self.active_framebuffer != 0) {
            gl.bindFramebuffer(0);
            self.active_framebuffer = 0;
        }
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
        self.drawBatchWithBlend(vertices, texture, view_projection, use_depth, .straight);
    }

    pub fn drawBatchWithBlend(
        self: *Renderer,
        vertices: []const Vertex,
        texture: TextureHandle,
        view_projection: Mat4,
        use_depth: bool,
        blend: BlendMode,
    ) void {
        if (!self.initialized or vertices.len == 0) return;
        self.setDepth(use_depth);
        self.setBlendMode(blend);
        self.setCull(false);
        gl.useProgram(self.program);
        gl.uniformMat4(self.view_projection_uniform, &view_projection);
        gl.uniformMat4(self.model_uniform, &math.identity);
        self.bindTextures(texture);
        gl.uniform4f(self.tint_uniform, 1, 1, 1, 1);
        gl.uniform1i(self.unlit_uniform, 1);
        gl.uniform1i(self.light_count_uniform, 0);

        gl.bindVertexArray(self.vertex_array);
        gl.bindArrayBuffer(self.vertex_buffer);
        const bytes: [*]const u8 = @ptrCast(vertices.ptr);
        gl.uploadArrayBuffer(bytes[0 .. vertices.len * @sizeOf(Vertex)]);
        gl.drawTriangles(0, @intCast(vertices.len));
    }

    /// Draw an indexed GPU mesh with a model matrix, bounded authored lighting, and sanitized
    /// material inputs.
    pub fn drawMesh(
        self: *Renderer,
        mesh: GpuMesh,
        material: Material,
        view_projection: Mat4,
        model: Mat4,
        lighting: Lighting,
    ) void {
        self.drawMeshWithBlend(mesh, material, view_projection, model, lighting, .off, false);
    }

    /// Draw an alpha-composited surface after opaque geometry. The caller selects the blend
    /// mode matching the texture's alpha convention; depth testing stays on without depth writes.
    pub fn drawMeshTransparent(
        self: *Renderer,
        mesh: GpuMesh,
        material: Material,
        view_projection: Mat4,
        model: Mat4,
        lighting: Lighting,
        blend: BlendMode,
    ) void {
        self.drawMeshWithBlend(mesh, material, view_projection, model, lighting, blend, true);
    }

    fn drawMeshWithBlend(
        self: *Renderer,
        mesh: GpuMesh,
        material: Material,
        view_projection: Mat4,
        model: Mat4,
        lighting: Lighting,
        blend: BlendMode,
        transparent: bool,
    ) void {
        if (!self.initialized or mesh.index_count == 0) return;
        self.setDepth(true);
        self.setBlendMode(if (transparent) blend else .off);
        self.setCull(!transparent);
        if (transparent) gl.depthMask(0);
        gl.useProgram(self.program);
        gl.uniformMat4(self.view_projection_uniform, &view_projection);
        gl.uniformMat4(self.model_uniform, &model);
        self.bindTextures(material.texture);
        gl.uniform4f(
            self.tint_uniform,
            clampFinite(material.tint.r, 0, 1, 1),
            clampFinite(material.tint.g, 0, 1, 1),
            clampFinite(material.tint.b, 0, 1, 1),
            clampFinite(material.tint.a, 0, 1, 1),
        );
        gl.uniform3f(
            self.camera_position_uniform,
            finiteOr(lighting.view_position[0], 0),
            finiteOr(lighting.view_position[1], 0),
            finiteOr(lighting.view_position[2], 0),
        );
        gl.uniform1f(self.ambient_uniform, clampFinite(lighting.ambient, 0, 4, 0.28));
        gl.uniform1f(self.roughness_uniform, clampFinite(material.roughness, 0, 1, 1));
        gl.uniform1f(self.metallic_uniform, clampFinite(material.metallic, 0, 1, 0));
        gl.uniform3f(
            self.emissive_uniform,
            clampFinite(material.emissive.r, 0, 1, 0),
            clampFinite(material.emissive.g, 0, 1, 0),
            clampFinite(material.emissive.b, 0, 1, 0),
        );
        gl.uniform1i(self.unlit_uniform, if (material.unlit) 1 else 0);
        gl.uniform1i(self.simple_uniform, if (material.simple) 1 else 0);
        const backend_light_limit: usize = @min(@as(usize, types.max_lights), @as(usize, self.backend.max_lights));
        const light_count: usize = if (lighting.enabled) @min(@as(usize, lighting.light_count), backend_light_limit) else 0;
        gl.uniform1i(self.light_count_uniform, @intCast(light_count));
        for (lighting.lights[0..light_count], 0..) |light, index| {
            const kind: u32 = if (light.kind <= 2) light.kind else 0;
            const direction_fallback: [3]f32 = if (kind == 2) .{ 0, -1, 0 } else .{ 0.45, 0.8, 0.35 };
            const intensity = clampFinite(light.intensity, 0, 64, 1);
            const inner_cos = clampFinite(light.inner_cos, -1, 1, 0.9);
            const outer_cos = @min(clampFinite(light.outer_cos, -1, 1, 0.7), inner_cos);
            gl.uniform1i(self.light_kind_uniforms[index], @intCast(kind));
            gl.uniform3f(
                self.light_position_uniforms[index],
                finiteOr(light.position[0], 0),
                finiteOr(light.position[1], 0),
                finiteOr(light.position[2], 0),
            );
            gl.uniform3f(
                self.light_direction_uniforms[index],
                finiteOr(light.direction[0], direction_fallback[0]),
                finiteOr(light.direction[1], direction_fallback[1]),
                finiteOr(light.direction[2], direction_fallback[2]),
            );
            gl.uniform3f(
                self.light_color_uniforms[index],
                clampFinite(light.color[0], 0, 1, 0) * intensity,
                clampFinite(light.color[1], 0, 1, 0) * intensity,
                clampFinite(light.color[2], 0, 1, 0) * intensity,
            );
            gl.uniform4f(
                self.light_params_uniforms[index],
                clampFinite(light.range, 0.001, 1_000_000, 12),
                inner_cos,
                outer_cos,
                0,
            );
        }

        gl.bindVertexArray(mesh.vertex_array);
        gl.drawElementsTriangles(@intCast(mesh.index_count));
        if (transparent) {
            gl.depthMask(1);
            self.setCull(true);
            self.setBlendMode(.off);
        }
    }

    pub fn endFrame(self: *Renderer) void {
        gl.clearScissor();
        if (self.depth_enabled) {
            gl.disableDepth();
            self.depth_enabled = false;
        }
        gl.depthMask(1);
    }

    /// Draw antialiased rounded/bordered rectangles through the dedicated UI shape shader.
    pub fn drawUiShapes(
        self: *Renderer,
        vertices: []const UiShapeVertex,
        view_projection: Mat4,
    ) void {
        self.drawUiShapesWithBlend(vertices, view_projection, .straight);
    }

    pub fn drawUiShapesWithBlend(
        self: *Renderer,
        vertices: []const UiShapeVertex,
        view_projection: Mat4,
        blend: BlendMode,
    ) void {
        if (!self.initialized or vertices.len == 0) return;
        self.setDepth(false);
        self.setBlendMode(blend);
        self.setCull(false);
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

    fn setBlendMode(self: *Renderer, mode: BlendMode) void {
        if (mode == self.blend_mode) return;
        switch (mode) {
            .off => gl.disableBlend(),
            .straight => gl.enableBlend(),
            .premultiplied_source => gl.enableBlendPremultipliedSource(),
            .premultiplied => gl.enableBlendPremultiplied(),
        }
        self.blend_mode = mode;
    }

    fn setCull(self: *Renderer, use_cull: bool) void {
        if (use_cull == self.cull_enabled) return;
        if (use_cull) gl.enableCull() else gl.disableCull();
        self.cull_enabled = use_cull;
    }

    fn bindTextures(self: *Renderer, texture: TextureHandle) void {
        gl.uniform1i(self.atlas_uniform, 0);
        gl.activeTextureZero();
        gl.bindTexture2d(if (texture.id != 0) texture.id else self.solid_texture.id);
    }
};

fn indexedUniformName(buffer: []u8, base: []const u8, index: usize) []const u8 {
    return std.fmt.bufPrint(buffer, "{s}[{d}]", .{ base, index }) catch base;
}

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
    var fragment_buffer: [8192]u8 = undefined;
    const fragment_source = try buildFragmentShaderSource(&fragment_buffer, types.max_lights);
    try std.testing.expect(std.mem.indexOf(u8, vertex_source, "u_view_projection") != null);
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "u_light_count") != null);
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "u_roughness") != null);
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "u_simple") != null);
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "simple_key") != null);
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "simple_level") != null);
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "u_light_kind[8]") != null);
    try std.testing.expect(std.mem.indexOf(u8, fragment_source, "__MAX_LIGHTS__") == null);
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

test "backend limits choose bounded light variants and validate minimums" {
    try std.testing.expectEqual(@as(u8, types.max_lights), chooseLightCapacity(0));
    try std.testing.expectEqual(@as(u8, types.max_lights), chooseLightCapacity(requiredFragmentUniformVectors(types.max_lights)));
    try std.testing.expectEqual(@as(u8, 4), chooseLightCapacity(requiredFragmentUniformVectors(4)));
    try std.testing.expectEqual(@as(u8, 2), chooseLightCapacity(requiredFragmentUniformVectors(2)));
    try std.testing.expectEqual(@as(u8, 1), chooseLightCapacity(requiredFragmentUniformVectors(1)));
    try std.testing.expectEqual(@as(u8, 0), chooseLightCapacity(requiredFragmentUniformVectors(1) - 1));

    const baseline = BackendInfo{
        .max_texture_size = 2048,
        .max_vertex_uniform_vectors = 256,
        .max_fragment_uniform_vectors = 224,
        .max_texture_image_units = 16,
        .max_lights = chooseLightCapacity(224),
    };
    try std.testing.expect(backendMeetsRequirements(baseline));
    var too_small_texture = baseline;
    too_small_texture.max_texture_size = 256;
    try std.testing.expect(!backendMeetsRequirements(too_small_texture));
    var too_few_lights = baseline;
    too_few_lights.max_lights = chooseLightCapacity(8);
    try std.testing.expect(!backendMeetsRequirements(too_few_lights));
    var low_end = baseline;
    low_end.max_fragment_uniform_vectors = requiredFragmentUniformVectors(2);
    low_end.max_lights = chooseLightCapacity(low_end.max_fragment_uniform_vectors);
    try std.testing.expectEqual(@as(u8, 2), low_end.max_lights);
    try std.testing.expect(backendMeetsRequirements(low_end));

    try std.testing.expect(textureFitsLimit(512, 512, 512));
    try std.testing.expect(!textureFitsLimit(1024, 512, 512));
    try std.testing.expect(textureFitsLimit(1024, 1024, 0));
}

test "fragment shader variant sizes light uniform arrays to the selected capacity" {
    var buffer: [8192]u8 = undefined;
    const source = try buildFragmentShaderSource(&buffer, 2);
    try std.testing.expect(std.mem.indexOf(u8, source, "u_light_kind[2]") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "index < 2") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "u_light_kind[8]") == null);
    try std.testing.expect(std.mem.indexOf(u8, source, "inner_cos > outer_cos + 0.0001") != null);
    try std.testing.expect(std.mem.indexOf(u8, source, "normal_length > 0.00001") != null);
    try std.testing.expectError(error.ShaderSourceTooLarge, buildFragmentShaderSource(buffer[0..64], 2));
}
