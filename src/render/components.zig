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

    /// Translate * Rotation * Shear * Scale. Scale and shear come from the optional Scale3D
    /// and Shear3D components (identity when absent).
    pub fn modelMatrix(self: Transform3D, scale: [3]f32) math.Mat4 {
        return self.modelMatrixWithShear(scale, Shear3D{});
    }

    pub fn modelMatrixWithShear(self: Transform3D, scale: [3]f32, shear: Shear3D) math.Mat4 {
        const translate = math.translation(self.position[0], self.position[1], self.position[2]);
        const scale_matrix = math.scaling(scale[0], scale[1], scale[2]);
        const local = math.multiply(shear.matrix(), scale_matrix);
        return math.multiply(translate, math.multiply(self.rotation.toMat4(), local));
    }
};

/// Optional local-space transform. When present, the runtime transform system derives the
/// entity's world `Transform3D` and `Scale3D` from its parent's world transform. Rotation is
/// a quaternion in the same x, y, z, w order as `Transform3D`. Owned shear is not inherited.
pub const LocalTransform3D = struct {
    position: [3]f32 = .{ 0, 0, 0 },
    rotation: math.Quat = .{},
    scale: [3]f32 = .{ 1, 1, 1 },
};

/// Optional component. Entities without it use unit scale.
pub const Scale3D = struct {
    scale: [3]f32 = .{ 1, 1, 1 },
};

/// Optional 3D shear component for cheap squash/skew/jelly effects. It is deliberately
/// separate from Transform3D, like Scale3D. Coefficients are off-diagonal entries of the
/// local shear matrix:
///   x' = x + xy*y + xz*z
///   y' = y + yx*x + yz*z
///   z' = z + zx*x + zy*y
/// Layout is `{ xy, xz, yx, yz, zx, zy }` (a single reflected composite field for scripting).
pub const Shear3D = struct {
    shear: [6]f32 = .{ 0, 0, 0, 0, 0, 0 },

    pub fn isIdentity(self: Shear3D) bool {
        for (self.shear) |value| if (value != 0) return false;
        return true;
    }

    pub fn matrix(self: Shear3D) math.Mat4 {
        const xy = self.shear[0];
        const xz = self.shear[1];
        const yx = self.shear[2];
        const yz = self.shear[3];
        const zx = self.shear[4];
        const zy = self.shear[5];
        // Column-major 4x4: columns are the transformed x/y/z axes and translation.
        return .{
            1,  yx, zx, 0,
            xy, 1,  zy, 0,
            xz, yz, 1,  0,
            0,  0,  0,  1,
        };
    }
};

pub const Camera2D = struct {
    center: [2]f32 = .{ 0, 0 },
    half_height: f32 = 6.0,
    /// Bit N matches renderables whose layer_mask contains bit N.
    layer_mask: u32 = 1,
    background: Color = .{ .r = 20.0 / 255.0, .g = 28.0 / 255.0, .b = 44.0 / 255.0, .a = 1 },
    /// Fixed logical resolution for pixel-art presentation. When both are nonzero, the 2D
    /// scene renders into a nearest-sampled target of this size and is presented at the
    /// largest integer scale that fits the viewport, centered with letterbox bars. Zero
    /// disables pixel-perfect presentation and keeps the legacy stretch-to-region path.
    logical_width: u32 = 0,
    logical_height: u32 = 0,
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
    /// Normalized anchor/pivot inside the sprite quad, from bottom-left `(0, 0)` to
    /// top-right `(1, 1)`. The entity's `Transform2D.position` maps to this point, so the
    /// default `(0.5, 0.5)` keeps the sprite centered while a feet anchor is `(0.5, 0)`.
    anchor: [2]f32 = .{ 0.5, 0.5 },
    /// Non-zero sorts this sprite with other y-sorted sprites by its foot (bottom) world Y,
    /// drawing farther (higher-Y) sprites first and nearer (lower-Y) sprites in front.
    y_sort: u32 = 0,
    /// Source rectangle `u0, v_top, u1, v_bottom` in a top-left-origin texture atlas (v=0 is
    /// the image's top edge, matching `ui.Image.uv`). Use 0,0,1,1 for a solid or whole texture.
    uv: [4]f32 = .{ 0, 0, 1, 1 },
    color: Color = .{},
    texture: TextureHandle = .{},
    layer_mask: u32 = 1,
    /// Stable application texture ID (`ui.texture.idFromName` of the manifest texture name).
    /// Hosts resolve it to the runtime GPU handle in `texture` before rendering, so authored
    /// scenes and scripts never depend on transient GL object IDs.
    texture_asset: u32 = 0,
};

pub const TilemapRenderer = struct {
    /// One-based handle into RenderAssets' tilemap table.
    tilemap: u32,
    texture: TextureHandle,
    layer_mask: u32 = 1,
    atlas_columns: u32 = 4,
    atlas_rows: u32 = 1,
    tile_size: f32 = 1.0,
    /// When non-zero, tilemap entries are corner samples on a dual grid and sprites are picked
    /// from the 16-tile atlas mask formed by the four corner samples around each cell.
    dual_grid: u32 = 0,
    /// Bit N marks authored tile layer N as a foreground/overhead layer drawn after all
    /// sprites (for example tree canopies or wall tops actors walk behind).
    foreground_layer_mask: u32 = 0,
};

/// Authored typed data-record reference. `schema` names a project data schema and `record`
/// stores the stable record ID. Runtime gameplay reads this through the same data store used
/// by behavior parameters.
pub const DataRecordRef = extern struct {
    schema: [128]u8 = @splat(0),
    record: [128]u8 = @splat(0),
};

/// One-based handle into RenderAssets' GPU mesh table.
pub const MeshInstance3D = struct {
    mesh: u32 = 0,
    tint: Color = .{ .r = 0.8, .g = 0.8, .b = 0.85, .a = 1 },
    texture: TextureHandle = .{},
    layer_mask: u32 = 2,
};

/// Optional material override for any 3D renderable (mesh, terrain, SDF, or voxel entity).
/// Tint multiplies the renderable's existing tint. Lower roughness adds sharper highlights;
/// metallic tints specular toward the base colour and removes diffuse; emissive adds unlit
/// colour; unlit bypasses scene lights entirely; simple uses a fixed directional key/fill and
/// ambient term on the surface normal instead of the scene's light loop (authored lights are
/// ignored, but form shading and emissive stay).
pub const Material3D = struct {
    tint: Color = .{},
    roughness: f32 = 0.85,
    metallic: f32 = 0.0,
    emissive: Color = .{ .r = 0, .g = 0, .b = 0, .a = 1 },
    unlit: u32 = 0,
    simple: u32 = 0,
};

pub const LightKind = enum {
    directional,
    point,
    spot,
};

/// Authored 3D light. Directional and spot lights use the entity's Transform3D rotation with
/// local -Y as the light ray direction; point/spot lights use the transform position. When a
/// scene has no enabled Light3D components, the renderer keeps its single fallback
/// directional light so existing scenes look unchanged.
pub const Light3D = struct {
    kind: LightKind = .directional,
    color: Color = .{},
    intensity: f32 = 1.0,
    range: f32 = 12.0,
    inner_angle_degrees: f32 = 25.0,
    outer_angle_degrees: f32 = 45.0,
    enabled: u32 = 1,
};

/// Optional chunked heightfield terrain component. Geometry only exists when an entity carries
/// this component; `TerrainRenderer` queries it and streams LOD chunks around the active
/// camera. Changing these fields invalidates and rebuilds resident chunks through the same
/// generation-tagged job path.
pub const Terrain3D = extern struct {
    seed: u64 = 1337,
    amplitude: f32 = 7.0,
    frequency: f32 = 0.032,
    base_height: f32 = 0.0,
    chunk_size: f32 = 32.0,
    view_radius: u32 = 4,
    lod_full: u32 = 2,
    lod_coarse: u32 = 3,
    segments: u32 = 16,
    upload_budget: u32 = 2,
    edit_x: i32 = 0,
    edit_z: i32 = 0,
    edit_delta: f32 = 0.0,
};

/// Optional chunked signed-distance-field solid component. Like terrain, geometry only exists
/// when an entity carries this component. Base primitive plus one CSG operand are streamed as
/// Surface Nets chunks at distance LODs.
pub const Sdf3D = extern struct {
    base_shape: u32 = 1,
    base_size: f32 = 2.0,
    base_secondary: f32 = 1.0,
    base_x: f32 = 0.0,
    base_y: f32 = 2.0,
    base_z: f32 = 0.0,
    operand_shape: u32 = 0,
    operand_op: u32 = 1,
    operand_size: f32 = 1.25,
    operand_secondary: f32 = 0.35,
    operand_x: f32 = 0.8,
    operand_y: f32 = 2.6,
    operand_z: f32 = 0.8,
    cell_size: f32 = 0.5,
    chunk_cells: u32 = 16,
    view_radius: u32 = 3,
    lod_full: u32 = 1,
    lod_coarse: u32 = 2,
    sharp_edges: u32 = 1,
    upload_budget: u32 = 2,
    edit_active: u32 = 0,
    edit_op: u32 = 0,
    edit_shape: u32 = 0,
    edit_size: f32 = 0.8,
    edit_secondary: f32 = 0.35,
    edit_x: f32 = -1.2,
    edit_y: f32 = 2.0,
    edit_z: f32 = -1.2,
};

/// Optional chunked voxel volume component. Geometry only exists when this component is
/// attached; `VoxelRenderer` greedily meshes bounded chunks with padding and distance LOD.
pub const Voxel3D = extern struct {
    shape: u32 = 1,
    size: f32 = 2.0,
    center_x: f32 = 0.0,
    center_y: f32 = 2.0,
    center_z: f32 = 0.0,
    voxel_size: f32 = 0.5,
    chunk_voxels: u32 = 8,
    view_radius: u32 = 4,
    lod_full: u32 = 2,
    lod_coarse: u32 = 4,
    greedy: u32 = 1,
    upload_budget: u32 = 2,
    edit_active: u32 = 0,
    edit_x: i32 = 0,
    edit_y: i32 = 0,
    edit_z: i32 = 0,
    edit_solid: u32 = 1,
    edit_material: u32 = 0,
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

test "3d shear composes after scale and before rotation" {
    const shear = Shear3D{ .shear = .{ 0.5, 0, 0, 0, 0, 0 } }; // x += 0.5 * y
    const identity = Transform3D{};
    const point = math.transformPoint(identity.modelMatrixWithShear(.{ 1, 1, 1 }, shear), .{ 0, 2, 0 });
    try std.testing.expectApproxEqAbs(@as(f32, 1), point[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 2), point[1], 0.0001);

    const scaled = math.transformPoint(identity.modelMatrixWithShear(.{ 2, 3, 1 }, shear), .{ 0, 2, 0 });
    try std.testing.expectApproxEqAbs(@as(f32, 3), scaled[0], 0.0001); // 2 * (0 + 0.5 * 3)
    try std.testing.expectApproxEqAbs(@as(f32, 6), scaled[1], 0.0001);

    const rotated = Transform3D{ .rotation = math.Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi * 0.5) };
    const turned = math.transformPoint(rotated.modelMatrixWithShear(.{ 1, 1, 1 }, shear), .{ 0, 2, 0 });
    try std.testing.expectApproxEqAbs(@as(f32, 0), turned[0], 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, -1), turned[2], 0.0001);
}
