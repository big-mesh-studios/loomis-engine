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

/// Per-instance material inputs for the first lit mesh shader.
pub const Material = struct {
    tint: Color = .{},
    texture: TextureHandle = .{},
};

/// One directional light shared by lit 3D draws in this slice. `direction` points from the
/// surface toward the light in world space.
pub const Lighting = struct {
    direction: [3]f32 = .{ 0.45, 0.8, 0.35 },
    ambient: f32 = 0.28,
    diffuse: f32 = 0.78,
    enabled: bool = true,
};
