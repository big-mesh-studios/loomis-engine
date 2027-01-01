//! Editor authoring metadata for runtime ECS components.
//!
//! Runtime component reflection describes storage (field names, scalar kinds, offsets). The
//! editor additionally needs labels, categories, defaults, and editing ranges. The catalogue
//! here is the single source for the generic Add Component picker and generated inspector.
//! Field names must match the registered ECS component exactly; tests check the catalogue
//! against runtime reflection so a renamed or retyped field fails before it reaches the UI.

const std = @import("std");
const component = @import("../ecs/component.zig");
const model = @import("../model.zig");
const scene_document = @import("../scene_document.zig");
const render = @import("../render/components.zig");
const collision = @import("../collision.zig");
const animation = @import("../animation.zig");
const ui_components = @import("../ui/components.zig");
const ui_layout = @import("../ui/layout.zig");
const marker_mod = @import("../marker.zig");
const gameplay2d = @import("../gameplay2d.zig");

const Allocator = std.mem.Allocator;
const NodeKind = scene_document.NodeKind;

pub const FieldKind = enum {
    number,
    signed_integer,
    unsigned_integer,
    boolean,
    vector,
    color,
    text,
    enum_value,
    length,
    edges,
    data_ref,
};

pub const FieldSpec = struct {
    name: []const u8,
    label: []const u8,
    kind: FieldKind,
    /// Scalar defaults. Vector/color defaults live in `default_vector`.
    default_number: f64 = 0,
    default_integer: i64 = 0,
    default_unsigned: u64 = 0,
    default_boolean: bool = false,
    default_vector: []const f32 = &.{},
    default_length: ui_layout.Length = .auto,
    default_edges: ui_layout.Edges = .{},
    /// Optional display/parse names for enum fields.
    enum_names: []const []const u8 = &.{},
    /// Fixed inline string capacity for `text`/`data_ref` fields (matches reflected storage).
    fixed_size: usize = 0,
    /// Optional static data schema hint for typed data-reference fields.
    data_schema: []const u8 = "",
    min: ?f64 = null,
    max: ?f64 = null,
    step: ?f64 = null,
};

const zero_text_storage: [256]u8 = @splat(0);
const enum_byte_storage: [256][1]u8 = blk: {
    var values: [256][1]u8 = undefined;
    for (&values, 0..) |*slot, index| slot[0] = @intCast(index);
    break :blk values;
};

pub const ComponentSpec = struct {
    name: []const u8,
    label: []const u8,
    category: []const u8,
    fields: []const FieldSpec,
};

pub const components = [_]ComponentSpec{
    .{
        .name = "render.LocalTransform3D",
        .label = "Local Transform 3D",
        .category = "Rendering",
        .fields = &.{
            .{ .name = "position", .label = "Local position", .kind = .vector, .default_vector = &.{ 0, 0, 0 }, .step = 0.1 },
            .{ .name = "rotation", .label = "Local rotation quaternion x, y, z, w", .kind = .vector, .default_vector = &.{ 0, 0, 0, 1 }, .min = -1, .max = 1, .step = 0.01 },
            .{ .name = "scale", .label = "Local scale", .kind = .vector, .default_vector = &.{ 1, 1, 1 }, .min = 0.001, .step = 0.05 },
        },
    },
    .{
        .name = "render.Shear3D",
        .label = "Shear 3D",
        .category = "Rendering",
        .fields = &.{
            .{ .name = "shear", .label = "Shear xy, xz, yx, yz, zx, zy", .kind = .vector, .default_vector = &.{ 0, 0, 0, 0, 0, 0 }, .min = -4, .max = 4, .step = 0.05 },
        },
    },
    .{
        .name = "render.MeshInstance3D",
        .label = "Mesh Instance 3D",
        .category = "Rendering",
        .fields = &.{
            .{ .name = "mesh", .label = "Mesh handle", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .step = 1 },
            .{ .name = "tint", .label = "Tint RGBA", .kind = .color, .default_vector = &.{ 0.8, 0.8, 0.85, 1.0 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 2, .min = 0, .step = 1 },
        },
    },
    .{
        .name = "render.Sprite",
        .label = "Sprite",
        .category = "Rendering",
        .fields = &.{
            .{ .name = "size", .label = "Size", .kind = .vector, .default_vector = &.{ 1, 1 }, .min = 0, .step = 0.1 },
            .{ .name = "anchor", .label = "Anchor x, y (0,0 bottom-left, 1,1 top-right)", .kind = .vector, .default_vector = &.{ 0.5, 0.5 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "y_sort", .label = "Y-sort (1 = sort by feet Y)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1 },
            .{ .name = "uv", .label = "UV u0, v_top, u1, v_bottom (top-left origin)", .kind = .vector, .default_vector = &.{ 0, 0, 1, 1 }, .step = 0.01 },
            .{ .name = "color", .label = "Color RGBA", .kind = .color, .default_vector = &.{ 1, 1, 1, 1 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .step = 1 },
            .{ .name = "texture_asset", .label = "Texture asset ID", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .step = 1 },
        },
    },
    .{
        .name = "render.TilemapRenderer",
        .label = "Tilemap Renderer",
        .category = "Rendering",
        .fields = &.{
            .{ .name = "tilemap", .label = "Tilemap handle", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0 },
            .{ .name = "atlas_columns", .label = "Atlas columns", .kind = .unsigned_integer, .default_unsigned = 4, .min = 1 },
            .{ .name = "atlas_rows", .label = "Atlas rows", .kind = .unsigned_integer, .default_unsigned = 1, .min = 1 },
            .{ .name = "tile_size", .label = "Tile size (world units)", .kind = .number, .default_number = 1, .min = 0.0001, .step = 0.1 },
            .{ .name = "dual_grid", .label = "Dual grid", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1 },
            .{ .name = "foreground_layer_mask", .label = "Foreground layer bits (bit N = layer N)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0 },
        },
    },
    .{
        .name = "render.Camera3D",
        .label = "Camera 3D",
        .category = "Cameras",
        .fields = &.{
            .{ .name = "eye", .label = "Eye", .kind = .vector, .default_vector = &.{ 5, 4, 6 }, .step = 0.1 },
            .{ .name = "target", .label = "Target", .kind = .vector, .default_vector = &.{ 0, 0.5, 0 }, .step = 0.1 },
            .{ .name = "up", .label = "Up", .kind = .vector, .default_vector = &.{ 0, 1, 0 }, .step = 0.1 },
            .{ .name = "fov_degrees", .label = "Field of view", .kind = .number, .default_number = 50, .min = 1, .max = 179, .step = 1 },
            .{ .name = "near", .label = "Near plane", .kind = .number, .default_number = 0.1, .min = 0.001, .step = 0.01 },
            .{ .name = "far", .label = "Far plane", .kind = .number, .default_number = 200, .min = 0.01, .step = 1 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 2, .min = 0, .step = 1 },
            .{ .name = "background", .label = "Background RGBA", .kind = .color, .default_vector = &.{ 0.06, 0.09, 0.14, 1 }, .min = 0, .max = 1, .step = 0.01 },
        },
    },
    .{
        .name = "render.Camera2D",
        .label = "Camera 2D",
        .category = "Cameras",
        .fields = &.{
            .{ .name = "center", .label = "Center", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.1 },
            .{ .name = "half_height", .label = "Half height", .kind = .number, .default_number = 6, .min = 0.01, .step = 0.1 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .step = 1 },
            .{ .name = "background", .label = "Background RGBA", .kind = .color, .default_vector = &.{ 20.0 / 255.0, 28.0 / 255.0, 44.0 / 255.0, 1 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "logical_width", .label = "Logical width px (0 = off)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .step = 1 },
            .{ .name = "logical_height", .label = "Logical height px (0 = off)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .step = 1 },
        },
    },
    .{
        .name = "render.Terrain3D",
        .label = "Terrain 3D",
        .category = "World",
        .fields = &.{
            .{ .name = "seed", .label = "Seed", .kind = .unsigned_integer, .default_unsigned = 1337 },
            .{ .name = "amplitude", .label = "Amplitude", .kind = .number, .default_number = 7, .step = 0.1 },
            .{ .name = "frequency", .label = "Frequency", .kind = .number, .default_number = 0.032, .step = 0.001 },
            .{ .name = "base_height", .label = "Base height", .kind = .number, .default_number = 0, .step = 0.1 },
            .{ .name = "chunk_size", .label = "Chunk size", .kind = .number, .default_number = 32, .min = 1, .step = 1 },
            .{ .name = "view_radius", .label = "View radius", .kind = .unsigned_integer, .default_unsigned = 4, .min = 0 },
            .{ .name = "lod_full", .label = "Full-detail LOD radius", .kind = .unsigned_integer, .default_unsigned = 2, .min = 0 },
            .{ .name = "lod_coarse", .label = "Coarse LOD radius", .kind = .unsigned_integer, .default_unsigned = 3, .min = 0 },
            .{ .name = "segments", .label = "Chunk segments", .kind = .unsigned_integer, .default_unsigned = 16, .min = 1 },
            .{ .name = "upload_budget", .label = "Uploads per frame", .kind = .unsigned_integer, .default_unsigned = 2, .min = 1 },
            .{ .name = "edit_x", .label = "Edit X", .kind = .signed_integer, .default_integer = 0 },
            .{ .name = "edit_z", .label = "Edit Z", .kind = .signed_integer, .default_integer = 0 },
            .{ .name = "edit_delta", .label = "Edit delta", .kind = .number, .default_number = 0, .step = 0.1 },
        },
    },
    .{
        .name = "render.Sdf3D",
        .label = "SDF 3D",
        .category = "World",
        .fields = &.{
            .{ .name = "base_shape", .label = "Base shape (0 sphere, 1 box, 2 cylinder, 3 capsule, 4 torus)", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 4 },
            .{ .name = "base_size", .label = "Base size", .kind = .number, .default_number = 2, .min = 0.01, .step = 0.1 },
            .{ .name = "base_secondary", .label = "Base secondary", .kind = .number, .default_number = 1, .min = 0, .step = 0.1 },
            .{ .name = "base_x", .label = "Base X", .kind = .number, .default_number = 0, .step = 0.1 },
            .{ .name = "base_y", .label = "Base Y", .kind = .number, .default_number = 2, .step = 0.1 },
            .{ .name = "base_z", .label = "Base Z", .kind = .number, .default_number = 0, .step = 0.1 },
            .{ .name = "operand_shape", .label = "Operand shape (0 sphere, 1 box, 2 cylinder, 3 capsule, 4 torus)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 4 },
            .{ .name = "operand_op", .label = "Operand operation (0 union, 1 subtract, 2 intersect)", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 2 },
            .{ .name = "operand_size", .label = "Operand size", .kind = .number, .default_number = 1.25, .min = 0.01, .step = 0.1 },
            .{ .name = "operand_secondary", .label = "Operand secondary", .kind = .number, .default_number = 0.35, .min = 0, .step = 0.05 },
            .{ .name = "operand_x", .label = "Operand X", .kind = .number, .default_number = 0.8, .step = 0.1 },
            .{ .name = "operand_y", .label = "Operand Y", .kind = .number, .default_number = 2.6, .step = 0.1 },
            .{ .name = "operand_z", .label = "Operand Z", .kind = .number, .default_number = 0.8, .step = 0.1 },
            .{ .name = "cell_size", .label = "Cell size", .kind = .number, .default_number = 0.5, .min = 0.01, .step = 0.05 },
            .{ .name = "chunk_cells", .label = "Chunk cells", .kind = .unsigned_integer, .default_unsigned = 16, .min = 1 },
            .{ .name = "view_radius", .label = "View radius", .kind = .unsigned_integer, .default_unsigned = 3, .min = 0 },
            .{ .name = "lod_full", .label = "Full-detail LOD radius", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0 },
            .{ .name = "lod_coarse", .label = "Coarse LOD radius", .kind = .unsigned_integer, .default_unsigned = 2, .min = 0 },
            .{ .name = "sharp_edges", .label = "Sharp edges", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1 },
            .{ .name = "upload_budget", .label = "Uploads per frame", .kind = .unsigned_integer, .default_unsigned = 2, .min = 1 },
            .{ .name = "edit_active", .label = "Edit active", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1 },
            .{ .name = "edit_op", .label = "Edit operation (0 add, 1 subtract)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1 },
            .{ .name = "edit_shape", .label = "Edit shape", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 4 },
            .{ .name = "edit_size", .label = "Edit size", .kind = .number, .default_number = 0.8, .min = 0.01, .step = 0.05 },
            .{ .name = "edit_secondary", .label = "Edit secondary", .kind = .number, .default_number = 0.35, .min = 0, .step = 0.05 },
            .{ .name = "edit_x", .label = "Edit X", .kind = .number, .default_number = -1.2, .step = 0.1 },
            .{ .name = "edit_y", .label = "Edit Y", .kind = .number, .default_number = 2, .step = 0.1 },
            .{ .name = "edit_z", .label = "Edit Z", .kind = .number, .default_number = -1.2, .step = 0.1 },
        },
    },
    .{
        .name = "render.Voxel3D",
        .label = "Voxel 3D",
        .category = "World",
        .fields = &.{
            .{ .name = "shape", .label = "Shape (0 sphere, 1 box)", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1 },
            .{ .name = "size", .label = "Size", .kind = .number, .default_number = 2, .min = 0.01, .step = 0.1 },
            .{ .name = "center_x", .label = "Center X", .kind = .number, .default_number = 0, .step = 0.1 },
            .{ .name = "center_y", .label = "Center Y", .kind = .number, .default_number = 2, .step = 0.1 },
            .{ .name = "center_z", .label = "Center Z", .kind = .number, .default_number = 0, .step = 0.1 },
            .{ .name = "voxel_size", .label = "Voxel size", .kind = .number, .default_number = 0.5, .min = 0.01, .step = 0.05 },
            .{ .name = "chunk_voxels", .label = "Chunk voxels", .kind = .unsigned_integer, .default_unsigned = 8, .min = 1 },
            .{ .name = "view_radius", .label = "View radius", .kind = .unsigned_integer, .default_unsigned = 4, .min = 0 },
            .{ .name = "lod_full", .label = "Full-detail LOD radius", .kind = .unsigned_integer, .default_unsigned = 2, .min = 0 },
            .{ .name = "lod_coarse", .label = "Coarse LOD radius", .kind = .unsigned_integer, .default_unsigned = 4, .min = 0 },
            .{ .name = "greedy", .label = "Greedy meshing", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1 },
            .{ .name = "upload_budget", .label = "Uploads per frame", .kind = .unsigned_integer, .default_unsigned = 2, .min = 1 },
            .{ .name = "edit_active", .label = "Edit active", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1 },
            .{ .name = "edit_x", .label = "Edit X", .kind = .signed_integer, .default_integer = 0 },
            .{ .name = "edit_y", .label = "Edit Y", .kind = .signed_integer, .default_integer = 0 },
            .{ .name = "edit_z", .label = "Edit Z", .kind = .signed_integer, .default_integer = 0 },
            .{ .name = "edit_solid", .label = "Edit solid", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1 },
            .{ .name = "edit_material", .label = "Edit material", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0 },
        },
    },
    .{
        .name = "render.Material3D",
        .label = "Material 3D",
        .category = "Rendering",
        .fields = &.{
            .{ .name = "tint", .label = "Tint RGBA", .kind = .color, .default_vector = &.{ 1, 1, 1, 1 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "roughness", .label = "Roughness", .kind = .number, .default_number = 0.85, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "metallic", .label = "Metallic", .kind = .number, .default_number = 0, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "emissive", .label = "Emissive RGBA", .kind = .color, .default_vector = &.{ 0, 0, 0, 1 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "unlit", .label = "Unlit", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1, .step = 1 },
            .{ .name = "simple", .label = "Simple directional shading", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1, .step = 1 },
        },
    },
    .{
        .name = "render.Light3D",
        .label = "Light 3D",
        .category = "Rendering",
        .fields = &.{
            .{ .name = "kind", .label = "Kind (directional, point, spot)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "directional", "point", "spot" } },
            .{ .name = "color", .label = "Color RGBA", .kind = .color, .default_vector = &.{ 1, 1, 1, 1 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "intensity", .label = "Intensity", .kind = .number, .default_number = 1, .min = 0, .step = 0.05 },
            .{ .name = "range", .label = "Range", .kind = .number, .default_number = 12, .min = 0.001, .step = 0.1 },
            .{ .name = "inner_angle_degrees", .label = "Spot inner angle", .kind = .number, .default_number = 25, .min = 0, .max = 89, .step = 1 },
            .{ .name = "outer_angle_degrees", .label = "Spot outer angle", .kind = .number, .default_number = 45, .min = 0, .max = 89, .step = 1 },
            .{ .name = "enabled", .label = "Enabled", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1, .step = 1 },
        },
    },
    .{
        .name = "collision.Box3D",
        .label = "Box Collider 3D",
        .category = "Collision",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.5, 0.5, 0.5 }, .min = 0, .step = 0.05 },
            .{ .name = "center", .label = "Center", .kind = .vector, .default_vector = &.{ 0, 0, 0 }, .step = 0.05 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .step = 1 },
            .{ .name = "enabled", .label = "Enabled", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1, .step = 1 },
        },
    },
    .{
        .name = "collision.Sphere3D",
        .label = "Sphere Collider 3D",
        .category = "Collision",
        .fields = &.{
            .{ .name = "radius", .label = "Radius", .kind = .number, .default_number = 0.5, .min = 0.001, .step = 0.05 },
            .{ .name = "center", .label = "Center", .kind = .vector, .default_vector = &.{ 0, 0, 0 }, .step = 0.05 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .step = 1 },
            .{ .name = "enabled", .label = "Enabled", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1, .step = 1 },
        },
    },
    .{
        .name = "collision.Box2D",
        .label = "Box Collider 2D",
        .category = "Collision",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.5, 0.5 }, .min = 0, .step = 0.05 },
            .{ .name = "center", .label = "Center", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.05 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .step = 1 },
            .{ .name = "enabled", .label = "Enabled", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1, .step = 1 },
            .{ .name = "one_way", .label = "One-way platform", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1, .step = 1 },
        },
    },
    .{
        .name = "collision.Character3D",
        .label = "Character Controller 3D",
        .category = "Collision",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.4, 0.9, 0.4 }, .min = 0.01, .step = 0.05 },
            .{ .name = "grounded", .label = "Grounded", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1, .step = 1 },
            .{ .name = "collision_mask", .label = "Collision mask", .kind = .unsigned_integer, .default_unsigned = 4294967295, .min = 0, .step = 1 },
            .{ .name = "enabled", .label = "Enabled", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1, .step = 1 },
            .{ .name = "eye_offset", .label = "Eye offset above center", .kind = .number, .default_number = 0.75, .min = 0, .step = 0.05 },
        },
    },
    .{
        .name = "animation.Animator",
        .label = "Animator",
        .category = "Animation",
        .fields = &.{
            .{ .name = "clip", .label = "Clip asset name", .kind = .text, .fixed_size = ui_components.text_capacity },
            .{ .name = "time", .label = "Time (s)", .kind = .number, .default_number = 0, .min = 0, .step = 0.05 },
            .{ .name = "speed", .label = "Speed", .kind = .number, .default_number = 1, .step = 0.05 },
            .{ .name = "loop", .label = "Loop", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1, .step = 1 },
            .{ .name = "playing", .label = "Playing", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .max = 1, .step = 1 },
        },
    },
    .{
        .name = "gameplay.Marker",
        .label = "Gameplay Marker",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "kind", .label = "Kind (prop, door, npc, enemy, ...)", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "variant", .label = "Variant / subtype", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "id", .label = "Stable id", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "group", .label = "Group / crack set", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "target", .label = "Door target room", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "entry", .label = "Door target entry", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "flag", .label = "State flag", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "requires_flag", .label = "Requires flag", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "drop", .label = "Drop / reward", .kind = .text, .fixed_size = marker_mod.text_capacity },
            .{ .name = "tx", .label = "Tile X", .kind = .signed_integer, .default_integer = 0, .step = 1 },
            .{ .name = "ty", .label = "Tile Y (top-down)", .kind = .signed_integer, .default_integer = 0, .step = 1 },
            .{ .name = "order", .label = "Authored order", .kind = .signed_integer, .default_integer = 0, .step = 1 },
            .{ .name = "locked_key", .label = "Locked key door", .kind = .boolean, .default_boolean = false },
            .{ .name = "hint", .label = "Crack hint", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "gameplay.Character2D",
        .label = "Character 2D",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.35, 0.45 }, .min = 0.01, .step = 0.05 },
            .{ .name = "move_speed", .label = "Move speed", .kind = .number, .default_number = 6, .min = 0, .step = 0.1 },
            .{ .name = "acceleration", .label = "Acceleration", .kind = .number, .default_number = 50, .min = 0, .step = 1 },
            .{ .name = "friction", .label = "Friction", .kind = .number, .default_number = 45, .min = 0, .step = 1 },
            .{ .name = "gravity", .label = "Gravity", .kind = .number, .default_number = 24, .min = 0, .step = 0.5 },
            .{ .name = "max_fall_speed", .label = "Max fall speed", .kind = .number, .default_number = 20, .min = 0, .step = 0.5 },
            .{ .name = "jump_speed", .label = "Jump speed", .kind = .number, .default_number = 9, .min = 0, .step = 0.1 },
            .{ .name = "velocity", .label = "Velocity", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.1 },
            .{ .name = "input_x", .label = "Input X (-1..1)", .kind = .number, .default_number = 0, .min = -1, .max = 1, .step = 0.1 },
            .{ .name = "jump_requested", .label = "Jump requested", .kind = .boolean, .default_boolean = false },
            .{ .name = "grounded", .label = "Grounded", .kind = .boolean, .default_boolean = false },
            .{ .name = "enabled", .label = "Enabled", .kind = .boolean, .default_boolean = true },
            .{ .name = "one_way_platforms", .label = "One-way platforms", .kind = .boolean, .default_boolean = true },
            .{ .name = "collision_mask", .label = "Collision mask", .kind = .unsigned_integer, .default_unsigned = 4294967295, .min = 0, .step = 1 },
            .{ .name = "tilemap", .label = "Tilemap asset (optional)", .kind = .text, .fixed_size = gameplay2d.text_capacity },
            .{ .name = "tile_size", .label = "Tile size (world units)", .kind = .number, .default_number = 1, .min = 0.0001, .step = 0.1 },
        },
    },
    .{
        .name = "gameplay.Health",
        .label = "Health",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "current", .label = "Current HP", .kind = .number, .default_number = 3, .min = 0, .step = 1 },
            .{ .name = "max", .label = "Max HP", .kind = .number, .default_number = 3, .min = 0, .step = 1 },
            .{ .name = "invulnerable", .label = "Invulnerable time left", .kind = .number, .default_number = 0, .min = 0, .step = 0.05 },
            .{ .name = "invulnerable_time", .label = "I-frame duration", .kind = .number, .default_number = 0.75, .min = 0, .step = 0.05 },
            .{ .name = "dead", .label = "Dead", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "gameplay.Hitbox2D",
        .label = "Hitbox 2D",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.4, 0.3 }, .min = 0.01, .step = 0.05 },
            .{ .name = "center", .label = "Center offset", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.05 },
            .{ .name = "damage", .label = "Damage", .kind = .number, .default_number = 1, .min = 0, .step = 0.5 },
            .{ .name = "team", .label = "Team", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .step = 1 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .step = 1 },
            .{ .name = "active", .label = "Active", .kind = .boolean, .default_boolean = true },
        },
    },
    .{
        .name = "gameplay.Hurtbox2D",
        .label = "Hurtbox 2D",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.35, 0.45 }, .min = 0.01, .step = 0.05 },
            .{ .name = "center", .label = "Center offset", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.05 },
            .{ .name = "team", .label = "Team", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .step = 1 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 4294967295, .min = 0, .step = 1 },
            .{ .name = "active", .label = "Active", .kind = .boolean, .default_boolean = true },
        },
    },
    .{
        .name = "gameplay.Hazard",
        .label = "Hazard",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.45, 0.45 }, .min = 0.01, .step = 0.05 },
            .{ .name = "center", .label = "Center offset", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.05 },
            .{ .name = "damage", .label = "Damage", .kind = .number, .default_number = 1, .min = 0, .step = 0.5 },
            .{ .name = "team", .label = "Team", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .step = 1 },
            .{ .name = "layer_mask", .label = "Layer mask", .kind = .unsigned_integer, .default_unsigned = 1, .min = 0, .step = 1 },
            .{ .name = "active", .label = "Active", .kind = .boolean, .default_boolean = true },
        },
    },
    .{
        .name = "gameplay.Pickup",
        .label = "Pickup",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "radius", .label = "Pickup radius", .kind = .number, .default_number = 0.6, .min = 0.01, .step = 0.05 },
            .{ .name = "center", .label = "Center offset", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.05 },
            .{ .name = "kind", .label = "Pickup kind", .kind = .text, .fixed_size = gameplay2d.text_capacity },
            .{ .name = "amount", .label = "Amount", .kind = .number, .default_number = 1, .min = 0, .step = 1 },
            .{ .name = "active", .label = "Active", .kind = .boolean, .default_boolean = true },
            .{ .name = "consume", .label = "Despawn on collect", .kind = .boolean, .default_boolean = true },
        },
    },
    .{
        .name = "gameplay.Trigger",
        .label = "Trigger",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.5, 0.5 }, .min = 0.01, .step = 0.05 },
            .{ .name = "center", .label = "Center offset", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.05 },
            .{ .name = "id", .label = "Trigger id", .kind = .text, .fixed_size = gameplay2d.text_capacity },
            .{ .name = "once", .label = "Fire once", .kind = .boolean, .default_boolean = false },
            .{ .name = "active", .label = "Active", .kind = .boolean, .default_boolean = true },
            .{ .name = "occupied", .label = "Occupied", .kind = .boolean, .default_boolean = false },
            .{ .name = "fired", .label = "Fired", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "gameplay.Door",
        .label = "Door",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "half_extents", .label = "Half extents", .kind = .vector, .default_vector = &.{ 0.5, 0.75 }, .min = 0.01, .step = 0.05 },
            .{ .name = "center", .label = "Center offset", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.05 },
            .{ .name = "target_room", .label = "Target room/scene", .kind = .text, .fixed_size = gameplay2d.text_capacity },
            .{ .name = "target_entry", .label = "Target entry", .kind = .text, .fixed_size = gameplay2d.text_capacity },
            .{ .name = "active", .label = "Active", .kind = .boolean, .default_boolean = true },
            .{ .name = "occupied", .label = "Occupied", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "gameplay.CameraFollow2D",
        .label = "Camera Follow 2D",
        .category = "Gameplay",
        .fields = &.{
            .{ .name = "target", .label = "Target entity name (blank = first Character2D)", .kind = .text, .fixed_size = gameplay2d.text_capacity },
            .{ .name = "smoothing", .label = "Smoothing", .kind = .number, .default_number = 8, .min = 0, .step = 0.5 },
            .{ .name = "deadzone", .label = "Deadzone", .kind = .vector, .default_vector = &.{ 0, 0 }, .min = 0, .step = 0.05 },
            .{ .name = "offset", .label = "Offset", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 0.05 },
            .{ .name = "clamp_to_map", .label = "Clamp to tilemap", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "data.RecordRef",
        .label = "Data Record Reference",
        .category = "Data",
        .fields = &.{
            .{ .name = "schema", .label = "Schema", .kind = .text, .fixed_size = ui_components.text_capacity },
            .{ .name = "record", .label = "Record", .kind = .data_ref, .fixed_size = ui_components.text_capacity },
        },
    },
    .{
        .name = "ui.Root",
        .label = "UI Root",
        .category = "UI",
        .fields = &.{
            .{ .name = "enabled", .label = "Enabled", .kind = .boolean, .default_boolean = true },
        },
    },
    .{
        .name = "ui.Root3D",
        .label = "UI Root 3D",
        .category = "UI",
        .fields = &.{
            .{ .name = "enabled", .label = "Enabled", .kind = .boolean, .default_boolean = true },
            .{ .name = "width", .label = "Width (world units)", .kind = .number, .default_number = 1, .min = 0.001, .max = 1000, .step = 0.05 },
            .{ .name = "height", .label = "Height (world units)", .kind = .number, .default_number = 0.5, .min = 0.001, .max = 1000, .step = 0.05 },
            .{ .name = "pixels_per_unit", .label = "Pixels per world unit", .kind = .number, .default_number = 512, .min = 1, .max = 8192, .step = 16 },
        },
    },
    .{
        .name = "ui.Style",
        .label = "UI Style",
        .category = "UI",
        .fields = &.{
            .{ .name = "background", .label = "Background RGBA", .kind = .color, .default_vector = &.{ 0, 0, 0, 0 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "border", .label = "Border RGBA", .kind = .color, .default_vector = &.{ 0, 0, 0, 0 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "border_width", .label = "Border width", .kind = .number, .default_number = 0, .min = 0, .step = 0.5 },
            .{ .name = "corner_radius", .label = "Corner radius", .kind = .number, .default_number = 0, .min = 0, .step = 1 },
        },
    },
    .{
        .name = "ui.Text",
        .label = "UI Text",
        .category = "UI",
        .fields = &.{
            .{ .name = "text", .label = "Text", .kind = .text, .fixed_size = 128 },
            .{ .name = "font", .label = "Font asset ID", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .step = 1 },
            .{ .name = "pixel_size", .label = "Pixel size", .kind = .number, .default_number = 14, .min = 1, .max = 256, .step = 1 },
            .{ .name = "line_height", .label = "Line height (0 = auto)", .kind = .number, .default_number = 0, .min = 0, .step = 1 },
            .{ .name = "color", .label = "Color RGBA", .kind = .color, .default_vector = &.{ 1, 1, 1, 1 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "alignment", .label = "Alignment (0 left, 1 center, 2 right)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 2, .step = 1 },
            .{ .name = "wrap", .label = "Wrap", .kind = .boolean, .default_boolean = true },
            .{ .name = "overflow", .label = "Overflow (0 clip, 1 ellipsis)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 1, .step = 1 },
        },
    },
    .{
        .name = "ui.Image",
        .label = "UI Image",
        .category = "UI",
        .fields = &.{
            .{ .name = "texture", .label = "Texture asset ID", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .step = 1 },
            .{ .name = "tint", .label = "Tint RGBA", .kind = .color, .default_vector = &.{ 1, 1, 1, 1 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "uv", .label = "Source UV u0, v0, u1, v1", .kind = .vector, .default_vector = &.{ 0, 0, 1, 1 }, .step = 0.01 },
            .{ .name = "fit", .label = "Fit (0 stretch, 1 contain, 2 cover)", .kind = .unsigned_integer, .default_unsigned = 0, .min = 0, .max = 2, .step = 1 },
        },
    },
    .{
        .name = "ui.Button",
        .label = "UI Button",
        .category = "UI",
        .fields = &.{
            .{ .name = "kind", .label = "Kind (button, tab)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "button", "tab" } },
            .{ .name = "disabled", .label = "Disabled", .kind = .boolean, .default_boolean = false },
            .{ .name = "selected", .label = "Selected", .kind = .boolean, .default_boolean = false },
            .{ .name = "toggle", .label = "Toggle", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "ui.Toggle",
        .label = "UI Toggle",
        .category = "UI",
        .fields = &.{
            .{ .name = "checked", .label = "Checked", .kind = .boolean, .default_boolean = false },
            .{ .name = "disabled", .label = "Disabled", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "ui.Range",
        .label = "UI Range",
        .category = "UI",
        .fields = &.{
            .{ .name = "value", .label = "Value", .kind = .number, .default_number = 0, .step = 0.01 },
            .{ .name = "min", .label = "Minimum", .kind = .number, .default_number = 0, .step = 0.01 },
            .{ .name = "max", .label = "Maximum", .kind = .number, .default_number = 1, .step = 0.01 },
            .{ .name = "step", .label = "Step (0 continuous)", .kind = .number, .default_number = 0, .min = 0, .step = 0.01 },
            .{ .name = "disabled", .label = "Disabled", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "ui.TextInput",
        .label = "UI Text Input",
        .category = "UI",
        .fields = &.{
            .{ .name = "value", .label = "Value", .kind = .text, .fixed_size = 128 },
            .{ .name = "placeholder", .label = "Placeholder", .kind = .text, .fixed_size = 64 },
            .{ .name = "kind", .label = "Kind (text, numeric)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "text", "numeric" } },
            .{ .name = "disabled", .label = "Disabled", .kind = .boolean, .default_boolean = false },
            .{ .name = "read_only", .label = "Read only", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "ui.Scroll",
        .label = "UI Scroll",
        .category = "UI",
        .fields = &.{
            .{ .name = "horizontal", .label = "Horizontal scrolling", .kind = .boolean, .default_boolean = false },
            .{ .name = "vertical", .label = "Vertical scrolling", .kind = .boolean, .default_boolean = true },
        },
    },
    .{
        .name = "ui.Splitter",
        .label = "UI Splitter",
        .category = "UI",
        .fields = &.{
            .{ .name = "axis", .label = "Drag axis (horizontal, vertical)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "horizontal", "vertical" } },
            .{ .name = "disabled", .label = "Disabled", .kind = .boolean, .default_boolean = false },
        },
    },
    .{
        .name = "ui.Joystick",
        .label = "UI Joystick",
        .category = "UI",
        .fields = &.{
            .{ .name = "x", .label = "X axis (-1 left, +1 right)", .kind = .number, .default_number = 0, .min = -1, .max = 1, .step = 0.01 },
            .{ .name = "y", .label = "Y axis (-1 down, +1 up)", .kind = .number, .default_number = 0, .min = -1, .max = 1, .step = 0.01 },
            .{ .name = "dead_zone", .label = "Dead zone (0..1)", .kind = .number, .default_number = 0.15, .min = 0, .max = 0.95, .step = 0.01 },
            .{ .name = "disabled", .label = "Disabled", .kind = .boolean, .default_boolean = false },
            .{ .name = "jump", .label = "Jump base to pointer on press", .kind = .boolean, .default_boolean = true },
        },
    },
    .{
        .name = "ui.Layout",
        .label = "UI Layout",
        .category = "UI",
        .fields = &.{
            .{ .name = "position", .label = "Position (relative, absolute)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "relative", "absolute" } },
            .{ .name = "width", .label = "Width (auto, px, %, vw, vh)", .kind = .length, .default_length = .auto },
            .{ .name = "height", .label = "Height (auto, px, %, vw, vh)", .kind = .length, .default_length = .auto },
            .{ .name = "min_width", .label = "Min width", .kind = .length, .default_length = .auto },
            .{ .name = "max_width", .label = "Max width", .kind = .length, .default_length = .auto },
            .{ .name = "min_height", .label = "Min height", .kind = .length, .default_length = .auto },
            .{ .name = "max_height", .label = "Max height", .kind = .length, .default_length = .auto },
            .{ .name = "flex_direction", .label = "Flex direction (row, column)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "row", "column" } },
            .{ .name = "justify_content", .label = "Justify (flex_start, flex_end, center, space_between, space_around, space_evenly)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "flex_start", "flex_end", "center", "space_between", "space_around", "space_evenly" } },
            .{ .name = "align_items", .label = "Align items (stretch, flex_start, flex_end, center)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "stretch", "flex_start", "flex_end", "center" } },
            .{ .name = "align_self", .label = "Align self (auto, stretch, flex_start, flex_end, center)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "auto", "stretch", "flex_start", "flex_end", "center" } },
            .{ .name = "flex_grow", .label = "Flex grow", .kind = .number, .default_number = 0, .min = 0, .step = 0.1 },
            .{ .name = "flex_shrink", .label = "Flex shrink", .kind = .number, .default_number = 1, .min = 0, .step = 0.1 },
            .{ .name = "flex_basis", .label = "Flex basis", .kind = .length, .default_length = .auto },
            .{ .name = "padding", .label = "Padding (top, right, bottom, left)", .kind = .edges, .default_edges = .{} },
            .{ .name = "margin", .label = "Margin (top, right, bottom, left)", .kind = .edges, .default_edges = .{} },
            .{ .name = "gap", .label = "Gap (px)", .kind = .number, .default_number = 0, .min = 0, .step = 1 },
            .{ .name = "left", .label = "Left inset / offset", .kind = .length, .default_length = .auto },
            .{ .name = "right", .label = "Right inset / offset", .kind = .length, .default_length = .auto },
            .{ .name = "top", .label = "Top inset / offset", .kind = .length, .default_length = .auto },
            .{ .name = "bottom", .label = "Bottom inset / offset", .kind = .length, .default_length = .auto },
            .{ .name = "anchor", .label = "Anchor x, y (0..1)", .kind = .vector, .default_vector = &.{ 0, 0 }, .min = 0, .max = 1, .step = 0.01 },
            .{ .name = "offset", .label = "Anchor offset x, y (px)", .kind = .vector, .default_vector = &.{ 0, 0 }, .step = 1 },
            .{ .name = "overflow", .label = "Overflow (visible, hidden)", .kind = .enum_value, .default_unsigned = 0, .enum_names = &.{ "visible", "hidden" } },
            .{ .name = "visible", .label = "Visible", .kind = .boolean, .default_boolean = true },
        },
    },
};

pub fn componentIndex(name: []const u8) ?usize {
    for (components, 0..) |spec, index| {
        if (std.mem.eql(u8, spec.name, name)) return index;
    }
    return null;
}

/// Components a node kind creates on its own at runtime. They are present even when the
/// authored document has no explicit field overrides for them; they can still be removed.
pub fn providedByKind(kind: NodeKind, component_name: []const u8) bool {
    return switch (kind) {
        .mesh, .prop, .level => std.mem.eql(u8, component_name, "render.MeshInstance3D"),
        .sprite => std.mem.eql(u8, component_name, "render.Sprite"),
        .camera3d => std.mem.eql(u8, component_name, "render.Camera3D"),
        .camera2d => std.mem.eql(u8, component_name, "render.Camera2D"),
        .terrain => std.mem.eql(u8, component_name, "render.Terrain3D"),
        .sdf => std.mem.eql(u8, component_name, "render.Sdf3D"),
        .voxel => std.mem.eql(u8, component_name, "render.Voxel3D"),
        else => false,
    };
}

fn lengthFinite(length: ui_layout.Length) bool {
    return switch (length) {
        .auto => true,
        .px => |value| std.math.isFinite(value),
        .percent => |value| std.math.isFinite(value),
        .vw => |value| std.math.isFinite(value),
        .vh => |value| std.math.isFinite(value),
    };
}

fn decodeLength(bytes: []const u8) ?ui_layout.Length {
    if (bytes.len != @sizeOf(ui_layout.Length)) return null;
    var value: ui_layout.Length = undefined;
    @memcpy(std.mem.asBytes(&value), bytes);
    if (!lengthFinite(value)) return null;
    return value;
}

fn encodeLength(allocator: Allocator, value: ui_layout.Length) ![]u8 {
    var zeroed: ui_layout.Length = undefined;
    @memset(std.mem.asBytes(&zeroed), 0);
    zeroed = value;
    const bytes = try allocator.alloc(u8, @sizeOf(ui_layout.Length));
    @memcpy(bytes, std.mem.asBytes(&zeroed));
    return bytes;
}

fn encodeEdges(allocator: Allocator, value: ui_layout.Edges) ![]u8 {
    var zeroed: ui_layout.Edges = undefined;
    @memset(std.mem.asBytes(&zeroed), 0);
    zeroed = value;
    const bytes = try allocator.alloc(u8, @sizeOf(ui_layout.Edges));
    @memcpy(bytes, std.mem.asBytes(&zeroed));
    return bytes;
}

fn decodeEdges(bytes: []const u8) ?ui_layout.Edges {
    if (bytes.len != @sizeOf(ui_layout.Edges)) return null;
    var value: ui_layout.Edges = undefined;
    @memcpy(std.mem.asBytes(&value), bytes);
    if (!lengthFinite(value.left) or !lengthFinite(value.right) or
        !lengthFinite(value.top) or !lengthFinite(value.bottom)) return null;
    return value;
}

fn endsWithIgnoreCase(text: []const u8, suffix: []const u8) bool {
    if (text.len < suffix.len) return false;
    return std.ascii.eqlIgnoreCase(text[text.len - suffix.len ..], suffix);
}

fn parseLengthToken(token: []const u8) !ui_layout.Length {
    const trimmed = std.mem.trim(u8, token, " \t\r\n");
    if (trimmed.len == 0) return error.InvalidLength;
    if (std.ascii.eqlIgnoreCase(trimmed, "auto")) return .auto;
    var number_text = trimmed;
    var result: ui_layout.Length = undefined;
    if (endsWithIgnoreCase(trimmed, "vw")) {
        number_text = trimmed[0 .. trimmed.len - 2];
        result = .{ .vw = 0 };
    } else if (endsWithIgnoreCase(trimmed, "vh")) {
        number_text = trimmed[0 .. trimmed.len - 2];
        result = .{ .vh = 0 };
    } else if (endsWithIgnoreCase(trimmed, "px")) {
        number_text = trimmed[0 .. trimmed.len - 2];
        result = .{ .px = 0 };
    } else if (trimmed[trimmed.len - 1] == '%') {
        number_text = trimmed[0 .. trimmed.len - 1];
        result = .{ .percent = 0 };
    } else {
        result = .{ .px = 0 };
    }
    const parsed = std.fmt.parseFloat(f32, std.mem.trim(u8, number_text, " \t\r\n")) catch return error.InvalidNumber;
    if (!std.math.isFinite(parsed)) return error.InvalidNumber;
    switch (result) {
        .auto => unreachable,
        .px => |*value| value.* = parsed,
        .percent => |*value| value.* = parsed,
        .vw => |*value| value.* = parsed,
        .vh => |*value| value.* = parsed,
    }
    return result;
}

fn appendFormattedLength(output: *std.ArrayList(u8), allocator: Allocator, length: ui_layout.Length) !void {
    switch (length) {
        .auto => try output.appendSlice(allocator, "auto"),
        .px => |value| try output.print(allocator, "{d}px", .{value}),
        .percent => |value| try output.print(allocator, "{d}%", .{value}),
        .vw => |value| try output.print(allocator, "{d}vw", .{value}),
        .vh => |value| try output.print(allocator, "{d}vh", .{value}),
    }
}

pub fn defaultValue(field: *const FieldSpec) component.Value {
    return switch (field.kind) {
        .number => .{ .f32 = @floatCast(field.default_number) },
        .signed_integer => .{ .i64 = field.default_integer },
        .unsigned_integer => .{ .u64 = field.default_unsigned },
        .boolean => .{ .boolean = field.default_boolean },
        .vector, .color => .{ .bytes = std.mem.sliceAsBytes(field.default_vector) },
        .text, .data_ref => .{ .bytes = zero_text_storage[0..field.fixed_size] },
        .enum_value => .{ .bytes = &enum_byte_storage[@min(field.default_unsigned, 255)] },
        .length => .{ .bytes = std.mem.asBytes(&field.default_length) },
        .edges => .{ .bytes = std.mem.asBytes(&field.default_edges) },
    };
}

pub fn valueEql(a: component.Value, b: component.Value) bool {
    if (a.kind() != b.kind()) return false;
    return switch (a) {
        .f32 => |value| b.f32 == value,
        .f64 => |value| b.f64 == value,
        .i64 => |value| b.i64 == value,
        .u64 => |value| b.u64 == value,
        .boolean => |value| b.boolean == value,
        .bytes => |value| std.mem.eql(u8, value, b.bytes),
    };
}

pub fn validateValue(field: *const FieldSpec, value: component.Value) bool {
    switch (field.kind) {
        .number => {
            if (value != .f32 or !std.math.isFinite(value.f32)) return false;
            return inRange(field, value.f32);
        },
        .signed_integer => {
            if (value != .i64) return false;
            if (field.min) |min| if (@as(f64, @floatFromInt(value.i64)) < min) return false;
            if (field.max) |max| if (@as(f64, @floatFromInt(value.i64)) > max) return false;
            return true;
        },
        .unsigned_integer => {
            if (value != .u64) return false;
            if (field.min) |min| if (@as(f64, @floatFromInt(value.u64)) < min) return false;
            if (field.max) |max| if (@as(f64, @floatFromInt(value.u64)) > max) return false;
            return true;
        },
        .boolean => return value == .boolean,
        .vector, .color => {
            if (value != .bytes) return false;
            if (value.bytes.len != field.default_vector.len * @sizeOf(f32)) return false;
            for (field.default_vector, 0..) |_, index| {
                const scalar = std.mem.bytesToValue(f32, value.bytes[index * @sizeOf(f32) ..][0..@sizeOf(f32)]);
                if (!std.math.isFinite(scalar) or !inRange(field, scalar)) return false;
            }
            return true;
        },
        .text, .data_ref => {
            if (value != .bytes) return false;
            return value.bytes.len == field.fixed_size;
        },
        .enum_value => {
            if (value != .bytes or value.bytes.len != 1) return false;
            if (field.enum_names.len > 0) return value.bytes[0] < field.enum_names.len;
            return true;
        },
        .length => {
            if (value != .bytes) return false;
            return decodeLength(value.bytes) != null;
        },
        .edges => {
            if (value != .bytes) return false;
            return decodeEdges(value.bytes) != null;
        },
    }
}

fn inRange(field: *const FieldSpec, value: f32) bool {
    if (field.min) |min| if (@as(f64, value) < min) return false;
    if (field.max) |max| if (@as(f64, value) > max) return false;
    return true;
}

pub fn formatValue(allocator: Allocator, field: *const FieldSpec, value: component.Value) ![]u8 {
    switch (field.kind) {
        .number => {
            if (value != .f32) return error.FieldTypeMismatch;
            return std.fmt.allocPrint(allocator, "{d}", .{value.f32});
        },
        .signed_integer => {
            if (value != .i64) return error.FieldTypeMismatch;
            return std.fmt.allocPrint(allocator, "{d}", .{value.i64});
        },
        .unsigned_integer => {
            if (value != .u64) return error.FieldTypeMismatch;
            return std.fmt.allocPrint(allocator, "{d}", .{value.u64});
        },
        .boolean => {
            if (value != .boolean) return error.FieldTypeMismatch;
            return allocator.dupe(u8, if (value.boolean) "true" else "false");
        },
        .vector, .color => {
            if (value != .bytes or value.bytes.len != field.default_vector.len * @sizeOf(f32)) return error.FieldTypeMismatch;
            var output: std.ArrayList(u8) = .empty;
            errdefer output.deinit(allocator);
            for (field.default_vector, 0..) |_, index| {
                if (index != 0) try output.appendSlice(allocator, ", ");
                const scalar = std.mem.bytesToValue(f32, value.bytes[index * @sizeOf(f32) ..][0..@sizeOf(f32)]);
                try output.print(allocator, "{d}", .{scalar});
            }
            return output.toOwnedSlice(allocator);
        },
        .text, .data_ref => {
            if (value != .bytes or value.bytes.len != field.fixed_size) return error.FieldTypeMismatch;
            return allocator.dupe(u8, std.mem.sliceTo(value.bytes, 0));
        },
        .enum_value => {
            if (value != .bytes or value.bytes.len != 1) return error.FieldTypeMismatch;
            if (field.enum_names.len > 0 and value.bytes[0] < field.enum_names.len) {
                return allocator.dupe(u8, field.enum_names[value.bytes[0]]);
            }
            return std.fmt.allocPrint(allocator, "{d}", .{value.bytes[0]});
        },
        .length => {
            if (value != .bytes) return error.FieldTypeMismatch;
            const length = decodeLength(value.bytes) orelse return error.FieldTypeMismatch;
            var output: std.ArrayList(u8) = .empty;
            errdefer output.deinit(allocator);
            try appendFormattedLength(&output, allocator, length);
            return output.toOwnedSlice(allocator);
        },
        .edges => {
            if (value != .bytes) return error.FieldTypeMismatch;
            const edges = decodeEdges(value.bytes) orelse return error.FieldTypeMismatch;
            var output: std.ArrayList(u8) = .empty;
            errdefer output.deinit(allocator);
            try appendFormattedLength(&output, allocator, edges.top);
            try output.appendSlice(allocator, ", ");
            try appendFormattedLength(&output, allocator, edges.right);
            try output.appendSlice(allocator, ", ");
            try appendFormattedLength(&output, allocator, edges.bottom);
            try output.appendSlice(allocator, ", ");
            try appendFormattedLength(&output, allocator, edges.left);
            return output.toOwnedSlice(allocator);
        },
    }
}

pub const ParsedValue = struct {
    value: component.Value,
    owned_bytes: ?[]u8 = null,

    pub fn deinit(self: *ParsedValue, allocator: Allocator) void {
        if (self.owned_bytes) |bytes| allocator.free(bytes);
        self.* = undefined;
    }
};

/// Parse inspector text into a typed reflected value. Vectors/colors are comma- or
/// whitespace-separated and produce a native-endian f32 byte buffer owned by the result.
pub fn parseValue(allocator: Allocator, field: *const FieldSpec, text: []const u8) !ParsedValue {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    switch (field.kind) {
        .number => {
            const parsed = std.fmt.parseFloat(f64, trimmed) catch return error.InvalidNumber;
            if (!std.math.isFinite(parsed)) return error.InvalidNumber;
            const narrowed: f32 = @floatCast(parsed);
            const value: component.Value = .{ .f32 = narrowed };
            if (!validateValue(field, value)) return error.OutOfRange;
            return .{ .value = value };
        },
        .signed_integer => {
            const parsed = std.fmt.parseInt(i64, trimmed, 10) catch return error.InvalidNumber;
            const value: component.Value = .{ .i64 = parsed };
            if (!validateValue(field, value)) return error.OutOfRange;
            return .{ .value = value };
        },
        .unsigned_integer => {
            const parsed = std.fmt.parseInt(u64, trimmed, 10) catch return error.InvalidNumber;
            const value: component.Value = .{ .u64 = parsed };
            if (!validateValue(field, value)) return error.OutOfRange;
            return .{ .value = value };
        },
        .boolean => {
            if (std.ascii.eqlIgnoreCase(trimmed, "true") or std.mem.eql(u8, trimmed, "1") or std.ascii.eqlIgnoreCase(trimmed, "yes")) {
                return .{ .value = .{ .boolean = true } };
            }
            if (std.ascii.eqlIgnoreCase(trimmed, "false") or std.mem.eql(u8, trimmed, "0") or std.ascii.eqlIgnoreCase(trimmed, "no")) {
                return .{ .value = .{ .boolean = false } };
            }
            return error.InvalidBoolean;
        },
        .vector, .color => {
            var tokens = std.mem.tokenizeAny(u8, trimmed, ", \t\r\n");
            const expected = field.default_vector.len;
            const bytes = try allocator.alloc(u8, expected * @sizeOf(f32));
            errdefer allocator.free(bytes);
            var count: usize = 0;
            while (tokens.next()) |token| {
                if (count >= expected) return error.InvalidVectorLength;
                const parsed = std.fmt.parseFloat(f32, token) catch return error.InvalidNumber;
                if (!std.math.isFinite(parsed)) return error.InvalidNumber;
                std.mem.writeInt(u32, bytes[count * @sizeOf(f32) ..][0..4], @bitCast(parsed), .little);
                count += 1;
            }
            if (count != expected) return error.InvalidVectorLength;
            // The runtime stores f32 arrays as native-endian memory; supported targets are
            // little-endian, so the explicit little-endian encoding above is byte-identical.
            const value: component.Value = .{ .bytes = bytes };
            if (!validateValue(field, value)) return error.OutOfRange;
            return .{ .value = value, .owned_bytes = bytes };
        },
        .text, .data_ref => {
            if (field.fixed_size == 0) return error.InvalidFieldSpec;
            if (text.len >= field.fixed_size) return error.TextTooLong;
            const bytes = try allocator.alloc(u8, field.fixed_size);
            errdefer allocator.free(bytes);
            @memset(bytes, 0);
            @memcpy(bytes[0..text.len], text);
            const value: component.Value = .{ .bytes = bytes };
            if (!validateValue(field, value)) return error.InvalidValue;
            return .{ .value = value, .owned_bytes = bytes };
        },
        .enum_value => {
            var parsed = std.fmt.parseInt(u64, trimmed, 10) catch |err| blk: {
                for (field.enum_names, 0..) |name, index| {
                    if (std.ascii.eqlIgnoreCase(name, trimmed)) break :blk @as(u64, @intCast(index));
                }
                return err;
            };
            if (field.enum_names.len > 0 and parsed >= field.enum_names.len) parsed = 0;
            if (parsed > 255) return error.OutOfRange;
            const bytes = try allocator.alloc(u8, 1);
            bytes[0] = @intCast(parsed);
            const value: component.Value = .{ .bytes = bytes };
            if (!validateValue(field, value)) {
                allocator.free(bytes);
                return error.OutOfRange;
            }
            return .{ .value = value, .owned_bytes = bytes };
        },
        .length => {
            const length = try parseLengthToken(trimmed);
            const bytes = try encodeLength(allocator, length);
            const value: component.Value = .{ .bytes = bytes };
            if (!validateValue(field, value)) {
                allocator.free(bytes);
                return error.OutOfRange;
            }
            return .{ .value = value, .owned_bytes = bytes };
        },
        .edges => {
            var tokens = std.mem.tokenizeAny(u8, trimmed, ", \t\r\n");
            var values: [4]ui_layout.Length = undefined;
            var count: usize = 0;
            while (tokens.next()) |token| {
                if (count >= values.len) {
                    _ = tokens.next();
                    return error.InvalidEdges;
                }
                values[count] = try parseLengthToken(token);
                count += 1;
            }
            if (count != 1 and count != 4) return error.InvalidEdges;
            if (count == 1) {
                values[1] = values[0];
                values[2] = values[0];
                values[3] = values[0];
            }
            const edges = ui_layout.Edges{
                .top = values[0],
                .right = values[1],
                .bottom = values[2],
                .left = values[3],
            };
            const bytes = try encodeEdges(allocator, edges);
            const value: component.Value = .{ .bytes = bytes };
            if (!validateValue(field, value)) {
                allocator.free(bytes);
                return error.OutOfRange;
            }
            return .{ .value = value, .owned_bytes = bytes };
        },
    }
}

/// Build the initial authored component with every catalogue field set to its default.
/// Keeping explicit defaults makes an optional component's presence independent of a
/// zero-initialised runtime component buffer.
pub fn makeDefaultComponent(allocator: Allocator, spec: *const ComponentSpec) !model.GeneratedComponent {
    const fields = try allocator.alloc(model.FieldValue, spec.fields.len);
    var initialized: usize = 0;
    errdefer {
        for (fields[0..initialized]) |field| {
            allocator.free(field.name);
            if (field.value == .bytes) allocator.free(field.value.bytes);
        }
        allocator.free(fields);
    }
    for (spec.fields, 0..) |*field_spec, index| {
        const value = defaultValue(field_spec);
        const owned_value: component.Value = if (value == .bytes)
            .{ .bytes = try allocator.dupe(u8, value.bytes) }
        else
            value;
        errdefer if (owned_value == .bytes) allocator.free(owned_value.bytes);
        const field_name = try allocator.dupe(u8, field_spec.name);
        fields[index] = .{
            .name = field_name,
            .value = owned_value,
        };
        initialized = index + 1;
    }
    return .{
        .name = try allocator.dupe(u8, spec.name),
        .fields = fields,
    };
}

pub fn freeGeneratedComponent(allocator: Allocator, component_value: *model.GeneratedComponent) void {
    allocator.free(component_value.name);
    for (component_value.fields) |field| {
        allocator.free(field.name);
        if (field.value == .bytes) allocator.free(field.value.bytes);
    }
    if (component_value.fields.len != 0) allocator.free(component_value.fields);
    component_value.* = undefined;
}

const testing = std.testing;

test "component catalogue matches runtime reflection field names and storage" {
    const checks = [_]struct { spec: []const u8, T: type }{
        .{ .spec = "render.LocalTransform3D", .T = render.LocalTransform3D },
        .{ .spec = "render.Shear3D", .T = render.Shear3D },
        .{ .spec = "render.MeshInstance3D", .T = render.MeshInstance3D },
        .{ .spec = "render.Sprite", .T = render.Sprite },
        .{ .spec = "render.Camera3D", .T = render.Camera3D },
        .{ .spec = "render.Camera2D", .T = render.Camera2D },
        .{ .spec = "render.Terrain3D", .T = render.Terrain3D },
        .{ .spec = "render.Sdf3D", .T = render.Sdf3D },
        .{ .spec = "render.Voxel3D", .T = render.Voxel3D },
        .{ .spec = "render.Material3D", .T = render.Material3D },
        .{ .spec = "render.Light3D", .T = render.Light3D },
        .{ .spec = "collision.Box3D", .T = collision.BoxCollider3D },
        .{ .spec = "collision.Sphere3D", .T = collision.SphereCollider3D },
        .{ .spec = "collision.Box2D", .T = collision.BoxCollider2D },
        .{ .spec = "collision.Character3D", .T = collision.CharacterController3D },
        .{ .spec = "animation.Animator", .T = animation.Animator },
        .{ .spec = "gameplay.Marker", .T = marker_mod.Marker },
        .{ .spec = "gameplay.Character2D", .T = gameplay2d.Character2D },
        .{ .spec = "gameplay.Health", .T = gameplay2d.Health },
        .{ .spec = "gameplay.Hitbox2D", .T = gameplay2d.Hitbox2D },
        .{ .spec = "gameplay.Hurtbox2D", .T = gameplay2d.Hurtbox2D },
        .{ .spec = "gameplay.Hazard", .T = gameplay2d.Hazard },
        .{ .spec = "gameplay.Pickup", .T = gameplay2d.Pickup },
        .{ .spec = "gameplay.Trigger", .T = gameplay2d.Trigger },
        .{ .spec = "gameplay.Door", .T = gameplay2d.Door },
        .{ .spec = "gameplay.CameraFollow2D", .T = gameplay2d.CameraFollow2D },
        .{ .spec = "data.RecordRef", .T = render.DataRecordRef },
        .{ .spec = "ui.Root", .T = ui_components.Root },
        .{ .spec = "ui.Root3D", .T = ui_components.Root3D },
        .{ .spec = "ui.Style", .T = ui_components.Style },
        .{ .spec = "ui.Text", .T = ui_components.Text },
        .{ .spec = "ui.Image", .T = ui_components.Image },
        .{ .spec = "ui.Button", .T = ui_components.Button },
        .{ .spec = "ui.Toggle", .T = ui_components.Toggle },
        .{ .spec = "ui.Range", .T = ui_components.Range },
        .{ .spec = "ui.TextInput", .T = ui_components.TextInput },
        .{ .spec = "ui.Scroll", .T = ui_components.Scroll },
        .{ .spec = "ui.Splitter", .T = ui_components.Splitter },
        .{ .spec = "ui.Joystick", .T = ui_components.Joystick },
        .{ .spec = "ui.Layout", .T = ui_components.Layout },
    };
    inline for (checks) |check| {
        const index = componentIndex(check.spec) orelse return error.UnknownComponent;
        const spec = &components[index];
        const metas = comptime component.fieldMetas(check.T);
        for (spec.fields) |field| {
            const meta = component.findField(metas, field.name) orelse {
                std.debug.print("{s}.{s} is missing from runtime reflection\n", .{ spec.name, field.name });
                return error.UnknownField;
            };
            const expected: component.FieldKind = switch (field.kind) {
                .number => .f32,
                .signed_integer => .i64,
                .unsigned_integer => .u64,
                .boolean => .boolean,
                .vector, .color, .text, .enum_value, .length, .edges, .data_ref => .bytes,
            };
            if (field.kind == .enum_value) {
                try testing.expect(meta.kind == .bytes or meta.kind == .u64);
            } else {
                try testing.expectEqual(expected, meta.kind);
            }
            if (field.kind == .vector or field.kind == .color) {
                try testing.expectEqual(field.default_vector.len * @sizeOf(f32), meta.size);
            }
            if (field.kind == .text or field.kind == .data_ref) {
                try testing.expectEqual(field.fixed_size, meta.size);
                if (std.mem.eql(u8, field.name, "placeholder")) {
                    try testing.expectEqual(ui_components.placeholder_capacity, field.fixed_size);
                } else if (std.mem.startsWith(u8, spec.name, "gameplay.")) {
                    try testing.expectEqual(gameplay2d.text_capacity, field.fixed_size);
                } else {
                    try testing.expectEqual(ui_components.text_capacity, field.fixed_size);
                }
            }
            if (field.kind == .enum_value) try testing.expectEqual(@as(usize, 1), meta.size);
            if (field.kind == .length) try testing.expectEqual(@sizeOf(ui_layout.Length), meta.size);
            if (field.kind == .edges) try testing.expectEqual(@sizeOf(ui_layout.Edges), meta.size);
        }
    }
}

test "component schema formats, parses, validates, and round-trips defaults" {
    const shear = &components[componentIndex("render.Shear3D").?].fields[0];
    var parsed = try parseValue(testing.allocator, shear, "0.1, -0.2 0.3,0.4,0.5,0.6");
    defer parsed.deinit(testing.allocator);
    try testing.expect(validateValue(shear, parsed.value));
    const text = try formatValue(testing.allocator, shear, parsed.value);
    defer testing.allocator.free(text);
    var reparsed = try parseValue(testing.allocator, shear, text);
    defer reparsed.deinit(testing.allocator);
    try testing.expect(valueEql(parsed.value, reparsed.value));
    try testing.expectError(error.InvalidVectorLength, parseValue(testing.allocator, shear, "1, 2, 3"));
    try testing.expectError(error.OutOfRange, parseValue(testing.allocator, shear, "9, 0, 0, 0, 0, 0"));

    const mesh_spec = &components[componentIndex("render.MeshInstance3D").?];
    const built = try makeDefaultComponent(testing.allocator, mesh_spec);
    defer {
        var copy = built;
        freeGeneratedComponent(testing.allocator, &copy);
    }
    for (mesh_spec.fields, 0..) |*field, index| {
        try testing.expect(valueEql(defaultValue(field), built.fields[index].value));
        const formatted = try formatValue(testing.allocator, field, built.fields[index].value);
        defer testing.allocator.free(formatted);
        var round_trip = try parseValue(testing.allocator, field, formatted);
        defer round_trip.deinit(testing.allocator);
        try testing.expect(valueEql(built.fields[index].value, round_trip.value));
    }
}

test "ui components are registered in the authoring catalogue" {
    const ui_names = [_][]const u8{
        "ui.Root",      "ui.Root3D", "ui.Style",    "ui.Text",
        "ui.Image",     "ui.Button", "ui.Toggle",   "ui.Range",
        "ui.TextInput", "ui.Scroll", "ui.Splitter", "ui.Joystick",
        "ui.Layout",
    };
    for (ui_names) |name| {
        if (componentIndex(name) == null) {
            std.debug.print("missing catalogue entry for {s}\n", .{name});
            return error.UnknownComponent;
        }
    }
    // ui.Bounds is derived runtime-only state and must not be authorable in the picker.
    try testing.expect(componentIndex("ui.Bounds") == null);
    const root_index = componentIndex("ui.Root").?;
    try testing.expectEqual(@as(usize, 1), components[root_index].fields.len);
    const style_index = componentIndex("ui.Style").?;
    try testing.expectEqual(@as(usize, 4), components[style_index].fields.len);
    const text_index = componentIndex("ui.Text").?;
    try testing.expectEqual(@as(usize, 8), components[text_index].fields.len);
    const image_index = componentIndex("ui.Image").?;
    try testing.expectEqual(@as(usize, 4), components[image_index].fields.len);
    try testing.expectEqual(@as(usize, 4), components[componentIndex("ui.Button").?].fields.len);
    try testing.expectEqual(@as(usize, 2), components[componentIndex("ui.Toggle").?].fields.len);
    try testing.expectEqual(@as(usize, 5), components[componentIndex("ui.Range").?].fields.len);
    try testing.expectEqual(@as(usize, 5), components[componentIndex("ui.TextInput").?].fields.len);
    try testing.expectEqual(@as(usize, 2), components[componentIndex("ui.Scroll").?].fields.len);
    try testing.expectEqual(@as(usize, 2), components[componentIndex("ui.Splitter").?].fields.len);
    try testing.expectEqual(@as(usize, 5), components[componentIndex("ui.Joystick").?].fields.len);
    const layout_index = componentIndex("ui.Layout").?;
    try testing.expectEqual(@as(usize, 25), components[layout_index].fields.len);

    // Text field parsing round-trips with fixed-capacity padding and rejects overflow.
    const text_field = &components[text_index].fields[0];
    var parsed_text = try parseValue(testing.allocator, text_field, "HUD Label");
    defer parsed_text.deinit(testing.allocator);
    try testing.expect(validateValue(text_field, parsed_text.value));
    try testing.expectEqual(@as(usize, ui_components.text_capacity), parsed_text.value.bytes.len);
    const formatted = try formatValue(testing.allocator, text_field, parsed_text.value);
    defer testing.allocator.free(formatted);
    try testing.expectEqualStrings("HUD Label", formatted);
    var too_long: [ui_components.text_capacity + 8]u8 = @splat('x');
    try testing.expectError(error.TextTooLong, parseValue(testing.allocator, text_field, &too_long));

    // Layout lengths, edges, and named enums round-trip through inspector text.
    const layout_fields = components[layout_index].fields;
    const width_field = &layout_fields[1];
    const default_width_text = try formatValue(testing.allocator, width_field, defaultValue(width_field));
    defer testing.allocator.free(default_width_text);
    try testing.expectEqualStrings("auto", default_width_text);
    var parsed_width = try parseValue(testing.allocator, width_field, "50%");
    defer parsed_width.deinit(testing.allocator);
    const width_text = try formatValue(testing.allocator, width_field, parsed_width.value);
    defer testing.allocator.free(width_text);
    try testing.expectEqualStrings("50%", width_text);
    var parsed_vw = try parseValue(testing.allocator, width_field, "12.5vw");
    defer parsed_vw.deinit(testing.allocator);
    try testing.expect(validateValue(width_field, parsed_vw.value));
    try testing.expectError(error.InvalidNumber, parseValue(testing.allocator, width_field, "12qq"));

    const padding_field = &layout_fields[14];
    var parsed_padding = try parseValue(testing.allocator, padding_field, "4px, 8px, 4px, 8px");
    defer parsed_padding.deinit(testing.allocator);
    const padding_text = try formatValue(testing.allocator, padding_field, parsed_padding.value);
    defer testing.allocator.free(padding_text);
    try testing.expectEqualStrings("4px, 8px, 4px, 8px", padding_text);
    var parsed_padding_short = try parseValue(testing.allocator, padding_field, "6");
    defer parsed_padding_short.deinit(testing.allocator);
    const short_text = try formatValue(testing.allocator, padding_field, parsed_padding_short.value);
    defer testing.allocator.free(short_text);
    try testing.expectEqualStrings("6px, 6px, 6px, 6px", short_text);
    try testing.expectError(error.InvalidEdges, parseValue(testing.allocator, padding_field, "1px, 2px"));

    const direction_field = &layout_fields[7];
    var parsed_direction = try parseValue(testing.allocator, direction_field, "column");
    defer parsed_direction.deinit(testing.allocator);
    const direction_text = try formatValue(testing.allocator, direction_field, parsed_direction.value);
    defer testing.allocator.free(direction_text);
    try testing.expectEqualStrings("column", direction_text);
    try testing.expectEqual(@as(u8, 1), parsed_direction.value.bytes[0]);

    // Default component creation works for every UI entry.
    for (&components) |*spec| {
        if (!std.mem.startsWith(u8, spec.name, "ui.")) continue;
        const built = try makeDefaultComponent(testing.allocator, spec);
        defer {
            var copy = built;
            freeGeneratedComponent(testing.allocator, &copy);
        }
        try testing.expect(std.mem.eql(u8, spec.name, built.name));
    }
}
