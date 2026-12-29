//! Plain render data shared by RHI, render extraction, and game components.

pub const Color = extern struct {
    r: f32 = 1,
    g: f32 = 1,
    b: f32 = 1,
    a: f32 = 1,
};

pub const white: Color = .{};
pub const black: Color = .{ .r = 0, .g = 0, .b = 0, .a = 1 };

/// `position` is in the space selected by the draw's model/view-projection matrix. For 2D the
/// z is zero; for 3D it is world/model space in metres. Normals are used by the lighting path;
/// 2D batches set a constant +Z normal and disable lighting.
pub const Vertex = extern struct {
    position: [3]f32,
    normal: [3]f32 = .{ 0, 0, 1 },
    uv: [2]f32,
    color: Color,
};

/// UI rounded/bordered shape vertex. `local` is the physical-pixel offset from the shape's
/// top-left corner and `size` its physical dimensions; the fragment shader evaluates a
/// rounded-box signed distance field for antialiased corners and inward borders.
pub const UiShapeVertex = extern struct {
    position: [3]f32,
    local: [2]f32,
    size: [2]f32,
    color: Color,
    border_color: Color,
    radius: f32,
    border_width: f32,
};

/// Opaque GPU texture ID returned by the RHI. Zero means no texture.
pub const TextureHandle = struct {
    id: u32 = 0,
};

/// One prepared `ui.Root3D` surface ready for the scene's transparent 3D pass. `texture`
/// holds premultiplied-alpha UI pixels; the scene renderer reads the physical rectangle size
/// and transform from the referenced entity.
pub const UiSurface = struct {
    entity: @import("../ecs/entity.zig").Entity,
    texture: TextureHandle,
    width: f32,
    height: f32,
};

/// Per-draw material inputs for the lit 3D shader. Tint and texture multiply the vertex
/// colour; roughness/metallic control the specular response; emissive adds self-lit colour.
pub const Material = struct {
    tint: Color = .{},
    texture: TextureHandle = .{},
    roughness: f32 = 1.0,
    metallic: f32 = 0.0,
    emissive: Color = .{ .r = 0, .g = 0, .b = 0, .a = 1 },
    unlit: bool = false,
    simple: bool = false,
};

pub const max_lights: u32 = 8;

/// A runtime light consumed by the 3D shader. Directional lights use `direction` pointing
/// from the surface toward the light; point lights use `position`; spot lights use `position`
/// and `direction` pointing outward from the light with `inner_cos`/`outer_cos` cone limits.
pub const Light = struct {
    kind: u32 = 0,
    color: [3]f32 = .{ 1, 1, 1 },
    intensity: f32 = 1.0,
    position: [3]f32 = .{ 0, 0, 0 },
    direction: [3]f32 = .{ 0.45, 0.8, 0.35 },
    range: f32 = 12.0,
    inner_cos: f32 = 0.9,
    outer_cos: f32 = 0.7,
};

/// Legacy fallback light used when a scene has no `render.Light3D` components. It preserves
/// the original single directional light response.
pub const default_light: Light = .{
    .kind = 0,
    .color = .{ 1, 1, 1 },
    .intensity = 0.78,
    .direction = .{ 0.45, 0.8, 0.35 },
};

const default_lights: [max_lights]Light = blk: {
    var result: [max_lights]Light = undefined;
    for (&result) |*entry| entry.* = .{};
    result[0] = default_light;
    break :blk result;
};

/// A fixed-size lighting packet shared by all lit 3D draws in a frame. The renderer uploads
/// up to `max_lights` authored lights plus the ambient term and camera position for specular.
pub const Lighting = struct {
    lights: [max_lights]Light = default_lights,
    light_count: u32 = 1,
    ambient: f32 = 0.28,
    enabled: bool = true,
    view_position: [3]f32 = .{ 0, 0, 0 },
};
