//! Sparse authored edits in procedural domains.
//!
//! These are inputs to generators, not edits to generated meshes. A landscape generator reads
//! height deltas over its procedural base field; tile, voxel, and SDF generators use the same
//! layer idea. Multiple edits combine in a fixed order (layer order, then insertion order
//! within a layer), making the result independent of hash maps or worker completion order.

const std = @import("std");

pub const HeightDelta = struct {
    x: i32,
    z: i32,
    delta: f32,
};

pub const TilePaint = struct {
    x: i32,
    y: i32,
    /// Zero means erase the tile; any other value is a project-defined tile ID.
    tile: u32 = 0,
};

pub const VoxelChange = struct {
    x: i32,
    y: i32,
    z: i32,
    solid: bool,
    material: u16 = 0,
};

pub const VoxelSample = struct {
    solid: bool,
    material: u16,
};

pub const SdfOperation = enum {
    union_,
    subtract,
    intersect,
};

pub const SdfPrimitive = union(enum) {
    sphere: struct {
        center: [3]f32,
        radius: f32,
    },
    box: struct {
        center: [3]f32,
        half_extents: [3]f32,
    },
    cylinder: struct {
        center: [3]f32,
        radius: f32,
        half_height: f32,
    },
    capsule: struct {
        a: [3]f32,
        b: [3]f32,
        radius: f32,
    },
    torus: struct {
        center: [3]f32,
        major_radius: f32,
        minor_radius: f32,
    },

    pub fn distance(self: SdfPrimitive, point: [3]f32) f32 {
        return switch (self) {
            .sphere => |sphere| blk: {
                var sum: f32 = 0;
                for (0..3) |axis| {
                    const delta = point[axis] - sphere.center[axis];
                    sum += delta * delta;
                }
                break :blk @sqrt(sum) - sphere.radius;
            },
            .box => |box| blk: {
                var outside_squared: f32 = 0;
                var largest_face_distance: f32 = -std.math.inf(f32);
                for (0..3) |axis| {
                    const q = @abs(point[axis] - box.center[axis]) - box.half_extents[axis];
                    if (q > 0) outside_squared += q * q;
                    largest_face_distance = @max(largest_face_distance, q);
                }
                const outside = @sqrt(outside_squared);
                break :blk outside + @min(largest_face_distance, 0.0);
            },
            .cylinder => |cylinder| blk: {
                const dx = point[0] - cylinder.center[0];
                const dz = point[2] - cylinder.center[2];
                const radial = @sqrt(dx * dx + dz * dz) - cylinder.radius;
                const vertical = @abs(point[1] - cylinder.center[1]) - cylinder.half_height;
                const qx = @max(radial, 0.0);
                const qy = @max(vertical, 0.0);
                break :blk @sqrt(qx * qx + qy * qy) + @min(@max(radial, vertical), 0.0);
            },
            .capsule => |capsule| blk: {
                const ab = [3]f32{ capsule.b[0] - capsule.a[0], capsule.b[1] - capsule.a[1], capsule.b[2] - capsule.a[2] };
                const ap = [3]f32{ point[0] - capsule.a[0], point[1] - capsule.a[1], point[2] - capsule.a[2] };
                const length_squared = ab[0] * ab[0] + ab[1] * ab[1] + ab[2] * ab[2];
                const t = if (length_squared > 0.0000001) std.math.clamp((ap[0] * ab[0] + ap[1] * ab[1] + ap[2] * ab[2]) / length_squared, 0.0, 1.0) else 0.0;
                const closest = [3]f32{ capsule.a[0] + ab[0] * t, capsule.a[1] + ab[1] * t, capsule.a[2] + ab[2] * t };
                const dx = point[0] - closest[0];
                const dy = point[1] - closest[1];
                const dz = point[2] - closest[2];
                break :blk @sqrt(dx * dx + dy * dy + dz * dz) - capsule.radius;
            },
            .torus => |torus| blk: {
                const dx = point[0] - torus.center[0];
                const dy = point[1] - torus.center[1];
                const dz = point[2] - torus.center[2];
                const radial = @sqrt(dx * dx + dz * dz) - torus.major_radius;
                break :blk @sqrt(radial * radial + dy * dy) - torus.minor_radius;
            },
        };
    }

    /// Outward-pointing unit gradient of the primitive's signed distance.
    pub fn gradient(self: SdfPrimitive, point: [3]f32) [3]f32 {
        return switch (self) {
            .sphere => |sphere| blk: {
                var delta = [3]f32{ 0, 0, 0 };
                var length_squared: f32 = 0;
                for (0..3) |axis| {
                    delta[axis] = point[axis] - sphere.center[axis];
                    length_squared += delta[axis] * delta[axis];
                }
                const length = @sqrt(length_squared);
                if (!(length > 0.000001)) return .{ 0, 1, 0 };
                for (0..3) |axis| delta[axis] /= length;
                break :blk delta;
            },
            .box => |box| blk: {
                var grad = [3]f32{ 0, 0, 0 };
                var q = [3]f32{ 0, 0, 0 };
                var outside = false;
                for (0..3) |axis| {
                    const delta = point[axis] - box.center[axis];
                    q[axis] = @abs(delta) - box.half_extents[axis];
                    if (q[axis] > 0) {
                        grad[axis] = if (delta >= 0) 1 else -1;
                        outside = true;
                    }
                }
                if (outside) {
                    const length = @sqrt(grad[0] * grad[0] + grad[1] * grad[1] + grad[2] * grad[2]);
                    if (length > 0.000001) {
                        for (0..3) |axis| grad[axis] /= length;
                    }
                    break :blk grad;
                }
                var best_axis: usize = 0;
                for (1..3) |axis| {
                    if (q[axis] > q[best_axis]) best_axis = axis;
                }
                const delta = point[best_axis] - box.center[best_axis];
                grad[best_axis] = if (delta >= 0) 1 else -1;
                break :blk grad;
            },
            .cylinder => |cylinder| blk: {
                const dx = point[0] - cylinder.center[0];
                const dy = point[1] - cylinder.center[1];
                const dz = point[2] - cylinder.center[2];
                const r = @sqrt(dx * dx + dz * dz);
                const radial = r - cylinder.radius;
                const vertical = @abs(dy) - cylinder.half_height;
                if (radial > 0 and vertical > 0) {
                    const length = @sqrt(radial * radial + vertical * vertical);
                    const radial_scale = if (r > 0.000001) radial / (length * r) else 0.0;
                    break :blk .{ dx * radial_scale, @as(f32, if (dy >= 0) 1 else -1) * vertical / length, dz * radial_scale };
                }
                if (radial >= vertical) {
                    break :blk if (r > 0.000001) .{ dx / r, 0, dz / r } else .{ 1, 0, 0 };
                }
                break :blk .{ 0, if (dy >= 0) 1 else -1, 0 };
            },
            .capsule => |capsule| blk: {
                const ab = [3]f32{ capsule.b[0] - capsule.a[0], capsule.b[1] - capsule.a[1], capsule.b[2] - capsule.a[2] };
                const ap = [3]f32{ point[0] - capsule.a[0], point[1] - capsule.a[1], point[2] - capsule.a[2] };
                const length_squared = ab[0] * ab[0] + ab[1] * ab[1] + ab[2] * ab[2];
                const t = if (length_squared > 0.0000001) std.math.clamp((ap[0] * ab[0] + ap[1] * ab[1] + ap[2] * ab[2]) / length_squared, 0.0, 1.0) else 0.0;
                const delta = [3]f32{
                    point[0] - (capsule.a[0] + ab[0] * t),
                    point[1] - (capsule.a[1] + ab[1] * t),
                    point[2] - (capsule.a[2] + ab[2] * t),
                };
                const length = @sqrt(delta[0] * delta[0] + delta[1] * delta[1] + delta[2] * delta[2]);
                if (!(length > 0.000001)) return .{ 0, 1, 0 };
                break :blk .{ delta[0] / length, delta[1] / length, delta[2] / length };
            },
            .torus => |torus| blk: {
                const dx = point[0] - torus.center[0];
                const dy = point[1] - torus.center[1];
                const dz = point[2] - torus.center[2];
                const r = @sqrt(dx * dx + dz * dz);
                const radial = r - torus.major_radius;
                const length = @sqrt(radial * radial + dy * dy);
                if (!(length > 0.000001)) {
                    break :blk if (r > 0.000001) .{ dx / r, 0, dz / r } else .{ 1, 0, 0 };
                }
                const radial_scale = if (r > 0.000001) radial / (length * r) else 0.0;
                break :blk .{ dx * radial_scale, dy / length, dz * radial_scale };
            },
        };
    }
};

pub fn applySdfOperation(base_distance: f32, sdf: SdfEdit, point: [3]f32) f32 {
    const primitive_distance = sdf.primitive.distance(point);
    return switch (sdf.operation) {
        .union_ => @min(base_distance, primitive_distance),
        .subtract => @max(base_distance, -primitive_distance),
        .intersect => @max(base_distance, primitive_distance),
    };
}

/// Apply an ordered list of CSG primitive edits to a base signed distance.
pub fn applySdfOperations(base_distance: f32, operations: []const SdfEdit, point: [3]f32) f32 {
    var distance = base_distance;
    for (operations) |operation| distance = applySdfOperation(distance, operation, point);
    return distance;
}

pub const SdfEdit = struct {
    operation: SdfOperation,
    primitive: SdfPrimitive,
};

pub const DomainEdit = union(enum) {
    height_delta: HeightDelta,
    tile_paint: TilePaint,
    voxel_change: VoxelChange,
    sdf_edit: SdfEdit,
};

pub const EditLayer = struct {
    name: []const u8,
    edits: std.ArrayListUnmanaged(DomainEdit) = .empty,
};

/// Add all height deltas targeting (x,z) to a procedural base height.
pub fn applyHeightEdits(base_height: f32, edits: []const DomainEdit, x: i32, z: i32) f32 {
    var height = base_height;
    for (edits) |edit| {
        switch (edit) {
            .height_delta => |delta| {
                if (delta.x == x and delta.z == z) height += delta.delta;
            },
            else => {},
        }
    }
    return height;
}

/// Last paint targeting (x,y) wins; zero means empty.
pub fn applyTileEdits(base_tile: u32, edits: []const DomainEdit, x: i32, y: i32) u32 {
    var tile = base_tile;
    for (edits) |edit| {
        switch (edit) {
            .tile_paint => |paint| {
                if (paint.x == x and paint.y == y) tile = paint.tile;
            },
            else => {},
        }
    }
    return tile;
}

/// Last voxel change targeting (x,y,z) wins.
pub fn applyVoxelEdits(base: VoxelSample, edits: []const DomainEdit, x: i32, y: i32, z: i32) VoxelSample {
    var sample = base;
    for (edits) |edit| {
        switch (edit) {
            .voxel_change => |change| {
                if (change.x == x and change.y == y and change.z == z) {
                    sample = .{ .solid = change.solid, .material = change.material };
                }
            },
            else => {},
        }
    }
    return sample;
}

/// Apply an ordered inline list of voxel changes with last-write-wins semantics.
pub fn applyVoxelChangeList(base: VoxelSample, changes: []const VoxelChange, x: i32, y: i32, z: i32) VoxelSample {
    var sample = base;
    for (changes) |change| {
        if (change.x == x and change.y == y and change.z == z) {
            sample = .{ .solid = change.solid, .material = change.material };
        }
    }
    return sample;
}

/// Apply SDF union/subtract/intersect edits in order to a base signed distance.
pub fn applySdfEdits(base_distance: f32, edits: []const DomainEdit, point: [3]f32) f32 {
    var distance = base_distance;
    for (edits) |edit| {
        switch (edit) {
            .sdf_edit => |sdf| distance = applySdfOperation(distance, sdf, point),
            else => {},
        }
    }
    return distance;
}

/// Apply every layer in document order. Layers are sparse, so an edit on one layer does not
/// rewrite or invalidate edits on another.
pub fn applyHeightLayers(base_height: f32, layers: []const EditLayer, x: i32, z: i32) f32 {
    var height = base_height;
    for (layers) |layer| height = applyHeightEdits(height, layer.edits.items, x, z);
    return height;
}

const testing = std.testing;

test "height edits accumulate per cell and layers apply deterministically" {
    var edits = [_]DomainEdit{
        .{ .height_delta = .{ .x = 1, .z = 2, .delta = 0.5 } },
        .{ .height_delta = .{ .x = 1, .z = 2, .delta = -0.25 } },
        .{ .height_delta = .{ .x = 0, .z = 0, .delta = 9.0 } },
    };
    try testing.expectApproxEqAbs(@as(f32, 10.25), applyHeightEdits(10.0, &edits, 1, 2), 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 10.0), applyHeightEdits(10.0, &edits, 2, 1), 0.0001);

    var lower: std.ArrayList(DomainEdit) = .empty;
    defer lower.deinit(testing.allocator);
    try lower.append(testing.allocator, .{ .height_delta = .{ .x = 4, .z = 4, .delta = 2.0 } });
    var upper: std.ArrayList(DomainEdit) = .empty;
    defer upper.deinit(testing.allocator);
    try upper.append(testing.allocator, .{ .height_delta = .{ .x = 4, .z = 4, .delta = 3.0 } });
    const layers = [_]EditLayer{
        .{ .name = "lower", .edits = lower },
        .{ .name = "upper", .edits = upper },
    };
    try testing.expectApproxEqAbs(@as(f32, 105.0), applyHeightLayers(100.0, &layers, 4, 4), 0.0001);
}

test "tile and voxel edits use last-write-wins order and leave other cells alone" {
    const edits = [_]DomainEdit{
        .{ .tile_paint = .{ .x = 2, .y = 3, .tile = 7 } },
        .{ .tile_paint = .{ .x = 2, .y = 3, .tile = 4 } },
        .{ .tile_paint = .{ .x = 5, .y = 5, .tile = 0 } },
        .{ .voxel_change = .{ .x = 1, .y = 2, .z = 3, .solid = false } },
        .{ .voxel_change = .{ .x = 1, .y = 2, .z = 3, .solid = true, .material = 12 } },
    };
    try testing.expectEqual(@as(u32, 4), applyTileEdits(1, &edits, 2, 3));
    try testing.expectEqual(@as(u32, 0), applyTileEdits(1, &edits, 5, 5));
    try testing.expectEqual(@as(u32, 1), applyTileEdits(1, &edits, 0, 0));

    const sample = applyVoxelEdits(.{ .solid = false, .material = 0 }, &edits, 1, 2, 3);
    try testing.expect(sample.solid);
    try testing.expectEqual(@as(u16, 12), sample.material);
    const untouched = applyVoxelEdits(.{ .solid = true, .material = 2 }, &edits, 0, 0, 0);
    try testing.expect(untouched.solid);
    try testing.expectEqual(@as(u16, 2), untouched.material);
}

test "SDF edits follow union, subtract, and intersect semantics" {
    const edits = [_]DomainEdit{
        .{ .sdf_edit = .{
            .operation = .union_,
            .primitive = .{ .sphere = .{ .center = .{ 0, 0, 0 }, .radius = 1.0 } },
        } },
        .{ .sdf_edit = .{
            .operation = .subtract,
            .primitive = .{ .sphere = .{ .center = .{ 0.5, 0, 0 }, .radius = 0.25 } },
        } },
    };
    // Far outside base becomes the union sphere; this point is inside the union sphere but
    // outside the subtracted sphere.
    try testing.expectApproxEqAbs(@as(f32, -0.5), applySdfEdits(10.0, &edits, .{ -0.5, 0, 0 }), 0.0001);
    // Point in the subtracted sphere is removed from the union solid.
    try testing.expectApproxEqAbs(@as(f32, 0.25), applySdfEdits(10.0, &edits, .{ 0.5, 0, 0 }), 0.0001);
    // Intersect with a box keeps only points inside both.
    const intersect = [_]DomainEdit{.{ .sdf_edit = .{
        .operation = .intersect,
        .primitive = .{ .box = .{ .center = .{ 0, 0, 0 }, .half_extents = .{ 1, 1, 1 } } },
    } }};
    try testing.expect(applySdfEdits(-0.1, &intersect, .{ 0, 0, 0 }) < 0);
    try testing.expect(applySdfEdits(-0.1, &intersect, .{ 2, 0, 0 }) > 0);
}
