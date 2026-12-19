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
/// z is zero; for 3D it is world/model space in metres.
pub const Vertex = extern struct {
    position: [3]f32,
    uv: [2]f32,
    color: Color,
};

/// Opaque GPU texture ID returned by the RHI. Zero means no texture.
pub const TextureHandle = struct {
    id: u32 = 0,
};
