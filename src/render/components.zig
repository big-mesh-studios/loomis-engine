//! ECS components for the first engine renderer slice.
//!
//! 2D and 3D are separate render domains: a Camera2D reads 2D components and a Camera3D reads
//! 3D components. They share GPU submission but not transforms or projection assumptions.

const std = @import("std");
const types = @import("types.zig");
const math = @import("math.zig");

pub const Color = types.Color;
pub const TextureHandle = types.TextureHandle;
pub const Transform2D = struct {
    position: [2]f32 = .{ 0, 0 },
    rotation_radians: f32 = 0,
    scale: [2]f32 = .{ 1, 1 },
};

pub const Transform3D = struct {
    position: [3]f32 = .{ 0, 0, 0 },
    /// Runtime orientation is always a quaternion. Editors convert to/from Euler angles only
    /// at their UI boundary.
    rotation: math.Quat = .{},

    /// Translate * Rotation * Scale. Scale is supplied by the optional Scale3D component (or
    /// the identity when absent); shear will similarly become its own optional component.
    pub fn modelMatrix(self: Transform3D, scale: [3]f32) math.Mat4 {
        const translate = math.translation(self.position[0], self.position[1], self.position[2]);
        const scale_matrix = math.scaling(scale[0], scale[1], scale[2]);
        return math.multiply(translate, math.multiply(self.rotation.toMat4(), scale_matrix));
    }
};

/// Optional component. Entities without it use unit scale.
pub const Scale3D = struct {
    scale: [3]f32 = .{ 1, 1, 1 },
};

pub const Camera2D = struct {
    center: [2]f32 = .{ 0, 0 },
    half_height: f32 = 6.0,
    /// Bit N matches renderables whose layer_mask contains bit N.
    layer_mask: u32 = 1,
    background: Color = .{ .r = 20.0 / 255.0, .g = 28.0 / 255.0, .b = 44.0 / 255.0, .a = 1 },
};

pub const Camera3D = struct {
    eye: [3]f32 = .{ 5, 4, 6 },
    target: [3]f32 = .{ 0, 0.5, 0 },
    up: [3]f32 = .{ 0, 1, 0 },
    fov_degrees: f32 = 50.0,
    near: f32 = 0.1,
    far: f32 = 200.0,
    layer_mask: u32 = 2,
    background: Color = .{ .r = 0.06, .g = 0.09, .b = 0.14, .a = 1 },
};

pub const Sprite = struct {
    size: [2]f32 = .{ 1, 1 },
    /// u0, v0, u1, v1 in a texture atlas. Use 0,0,1,1 for a solid or whole texture.
    uv: [4]f32 = .{ 0, 0, 1, 1 },
    color: Color = .{},
    texture: TextureHandle = .{},
    layer_mask: u32 = 1,
};

pub const TilemapRenderer = struct {
    /// One-based handle into RenderAssets' tilemap table.
    tilemap: u32,
    texture: TextureHandle,
    layer_mask: u32 = 1,
    atlas_columns: u32 = 4,
    atlas_rows: u32 = 1,
    tile_size: f32 = 1.0,
};

/// One-based handle into RenderAssets' GPU mesh table.
pub const MeshInstance3D = struct {
    mesh: u32 = 0,
    tint: Color = .{ .r = 0.8, .g = 0.8, .b = 0.85, .a = 1 },
    texture: TextureHandle = .{},
    layer_mask: u32 = 2,
};

test "3d model matrix composes translation, rotation, and scale" {
    const transform = Transform3D{
        .position = .{ 2, 3, 4 },
        .rotation = math.Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi * 0.5),
    };
    const world = math.transformPoint(transform.modelMatrix(.{ 2, 2, 2 }), .{ 1, 0, 0 });
    try std.testing.expectApproxEqAbs(@as(f32, 2), world[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 3), world[1], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2), world[2], 0.0001);
}
