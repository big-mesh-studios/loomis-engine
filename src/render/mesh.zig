//! CPU mesh data and built-in procedural meshes for the first general mesh path.

const std = @import("std");
const types = @import("types.zig");
const Vertex = types.Vertex;

pub const MeshData = struct {
    vertices: []const Vertex,
    indices: []const u32,
};

/// Axis-aligned bounds used while validating and scaling imported meshes.
pub const Bounds = struct {
    min: [3]f32 = .{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) },
    max: [3]f32 = .{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) },

    pub fn includePoint(self: *Bounds, point: [3]f32) void {
        for (&self.min, &self.max, point) |*minimum, *maximum, value| {
            minimum.* = @min(minimum.*, value);
            maximum.* = @max(maximum.*, value);
        }
    }

    pub fn includeMesh(self: *Bounds, vertices: []const Vertex) void {
        for (vertices) |vertex| self.includePoint(vertex.position);
    }

    /// Longest AABB axis, or zero for empty bounds. Useful for fitting a model to a target size.
    pub fn maxExtent(self: Bounds) f32 {
        var extent: f32 = 0;
        for (self.min, self.max) |minimum, maximum| {
            extent = @max(extent, maximum - minimum);
        }
        return extent;
    }
};

/// Bake a uniform import scale into a mesh. Positive uniform scale does not change normals
/// or triangle winding, so only positions need updating.
pub fn applyUniformScale(vertices: []Vertex, factor: f32) void {
    for (vertices) |*vertex| {
        for (&vertex.position) |*component| component.* *= factor;
    }
}

fn v(position: [3]f32, normal: [3]f32) Vertex {
    return .{
        .position = position,
        .normal = normal,
        .uv = .{ 0, 0 },
        .color = types.white,
    };
}

const cube_vertices = [_]Vertex{
    // +X
    v(.{ 1, -1, -1 }, .{ 1, 0, 0 }),
    v(.{ 1, 1, -1 }, .{ 1, 0, 0 }),
    v(.{ 1, 1, 1 }, .{ 1, 0, 0 }),
    v(.{ 1, -1, 1 }, .{ 1, 0, 0 }),
    // -X
    v(.{ -1, -1, 1 }, .{ -1, 0, 0 }),
    v(.{ -1, 1, 1 }, .{ -1, 0, 0 }),
    v(.{ -1, 1, -1 }, .{ -1, 0, 0 }),
    v(.{ -1, -1, -1 }, .{ -1, 0, 0 }),
    // +Y
    v(.{ -1, 1, -1 }, .{ 0, 1, 0 }),
    v(.{ -1, 1, 1 }, .{ 0, 1, 0 }),
    v(.{ 1, 1, 1 }, .{ 0, 1, 0 }),
    v(.{ 1, 1, -1 }, .{ 0, 1, 0 }),
    // -Y
    v(.{ -1, -1, 1 }, .{ 0, -1, 0 }),
    v(.{ -1, -1, -1 }, .{ 0, -1, 0 }),
    v(.{ 1, -1, -1 }, .{ 0, -1, 0 }),
    v(.{ 1, -1, 1 }, .{ 0, -1, 0 }),
    // +Z
    v(.{ -1, -1, 1 }, .{ 0, 0, 1 }),
    v(.{ 1, -1, 1 }, .{ 0, 0, 1 }),
    v(.{ 1, 1, 1 }, .{ 0, 0, 1 }),
    v(.{ -1, 1, 1 }, .{ 0, 0, 1 }),
    // -Z
    v(.{ 1, -1, -1 }, .{ 0, 0, -1 }),
    v(.{ -1, -1, -1 }, .{ 0, 0, -1 }),
    v(.{ -1, 1, -1 }, .{ 0, 0, -1 }),
    v(.{ 1, 1, -1 }, .{ 0, 0, -1 }),
};

const cube_indices = [_]u32{
    0,  1,  2,  0,  2,  3,  4,  5,  6,  4,  6,  7,  8,  9,  10, 8,  10, 11,
    12, 13, 14, 12, 14, 15, 16, 17, 18, 16, 18, 19, 20, 21, 22, 20, 22, 23,
};

const plane_vertices = [_]Vertex{
    v(.{ -5, 0, -5 }, .{ 0, 1, 0 }),
    v(.{ 5, 0, -5 }, .{ 0, 1, 0 }),
    v(.{ 5, 0, 5 }, .{ 0, 1, 0 }),
    v(.{ -5, 0, 5 }, .{ 0, 1, 0 }),
};
const plane_indices = [_]u32{ 0, 2, 1, 0, 3, 2 };

const pyramid_vertices = [_]Vertex{
    // +Z
    v(.{ -1, 0, 1 }, .{ 0, 0.65, 0.76 }),
    v(.{ 1, 0, 1 }, .{ 0, 0.65, 0.76 }),
    v(.{ 0, 1.4, 0 }, .{ 0, 0.65, 0.76 }),
    // +X
    v(.{ 1, 0, 1 }, .{ 0.76, 0.65, 0 }),
    v(.{ 1, 0, -1 }, .{ 0.76, 0.65, 0 }),
    v(.{ 0, 1.4, 0 }, .{ 0.76, 0.65, 0 }),
    // -Z
    v(.{ 1, 0, -1 }, .{ 0, 0.65, -0.76 }),
    v(.{ -1, 0, -1 }, .{ 0, 0.65, -0.76 }),
    v(.{ 0, 1.4, 0 }, .{ 0, 0.65, -0.76 }),
    // -X
    v(.{ -1, 0, -1 }, .{ -0.76, 0.65, 0 }),
    v(.{ -1, 0, 1 }, .{ -0.76, 0.65, 0 }),
    v(.{ 0, 1.4, 0 }, .{ -0.76, 0.65, 0 }),
    // base
    v(.{ -1, 0, 1 }, .{ 0, -1, 0 }),
    v(.{ -1, 0, -1 }, .{ 0, -1, 0 }),
    v(.{ 1, 0, -1 }, .{ 0, -1, 0 }),
    v(.{ 1, 0, 1 }, .{ 0, -1, 0 }),
};
const pyramid_indices = [_]u32{
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 12, 14, 15,
};

pub fn cube() MeshData {
    return .{ .vertices = &cube_vertices, .indices = &cube_indices };
}

pub fn plane() MeshData {
    return .{ .vertices = &plane_vertices, .indices = &plane_indices };
}

pub fn pyramid() MeshData {
    return .{ .vertices = &pyramid_vertices, .indices = &pyramid_indices };
}

pub const RayHit = struct {
    distance: f32,
    point: [3]f32,
    normal: [3]f32,
};

fn sub3(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn cross3(a: [3]f32, b: [3]f32) [3]f32 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

fn dot3(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

/// Möller–Trumbore ray/triangle intersection used for the fine phase of mesh picking.
/// `direction` need not be unit length; `distance` is its ray parameter. Both triangle faces
/// are tested because authored meshes are treated as double-sided during picking.
pub fn raycastTriangles(positions: []const [3]f32, indices: []const u32, origin: [3]f32, direction: [3]f32, max_distance: f32) ?RayHit {
    if (positions.len == 0 or indices.len < 3) return null;
    var best: ?RayHit = null;
    var cursor: usize = 0;
    while (cursor + 2 < indices.len) : (cursor += 3) {
        const ia = indices[cursor];
        const ib = indices[cursor + 1];
        const ic = indices[cursor + 2];
        if (ia >= positions.len or ib >= positions.len or ic >= positions.len) continue;
        const a = positions[ia];
        const b = positions[ib];
        const c = positions[ic];
        const edge1 = sub3(b, a);
        const edge2 = sub3(c, a);
        const pvec = cross3(direction, edge2);
        const determinant = dot3(edge1, pvec);
        if (@abs(determinant) <= 1.0e-8) continue;
        const inverse = 1.0 / determinant;
        const tvec = sub3(origin, a);
        const bary_u = dot3(tvec, pvec) * inverse;
        if (bary_u < -1.0e-5 or bary_u > 1.0 + 1.0e-5) continue;
        const qvec = cross3(tvec, edge1);
        const bary_v = dot3(direction, qvec) * inverse;
        if (bary_v < -1.0e-5 or bary_u + bary_v > 1.0 + 1.0e-5) continue;
        const distance = dot3(edge2, qvec) * inverse;
        if (distance < 0 or distance > max_distance) continue;
        if (best) |current| {
            if (distance >= current.distance) continue;
        }
        var normal = cross3(edge1, edge2);
        const length = @sqrt(dot3(normal, normal));
        if (length <= 1.0e-8) continue;
        normal[0] /= length;
        normal[1] /= length;
        normal[2] /= length;
        if (dot3(normal, direction) > 0) {
            normal[0] = -normal[0];
            normal[1] = -normal[1];
            normal[2] = -normal[2];
        }
        best = .{
            .distance = distance,
            .point = .{
                origin[0] + direction[0] * distance,
                origin[1] + direction[1] * distance,
                origin[2] + direction[2] * distance,
            },
            .normal = normal,
        };
    }
    return best;
}

const testing = std.testing;

test "built-in mesh triangle winding faces along authored normals" {
    const meshes = [_]MeshData{ cube(), plane(), pyramid() };
    for (meshes) |data| {
        var triangle: usize = 0;
        while (triangle + 2 < data.indices.len) : (triangle += 3) {
            const a = data.vertices[data.indices[triangle]].position;
            const b = data.vertices[data.indices[triangle + 1]].position;
            const c = data.vertices[data.indices[triangle + 2]].position;
            const ab = [3]f32{ b[0] - a[0], b[1] - a[1], b[2] - a[2] };
            const ac = [3]f32{ c[0] - a[0], c[1] - a[1], c[2] - a[2] };
            const face = [3]f32{
                ab[1] * ac[2] - ab[2] * ac[1],
                ab[2] * ac[0] - ab[0] * ac[2],
                ab[0] * ac[1] - ab[1] * ac[0],
            };
            const normal = data.vertices[data.indices[triangle]].normal;
            try testing.expect(face[0] * normal[0] + face[1] * normal[1] + face[2] * normal[2] > 0);
        }
    }
}

test "mesh triangle ray picking finds nearest surface and rejects misses" {
    const positions = [_][3]f32{
        .{ -1, -1, 1 },
        .{ 1, -1, 1 },
        .{ 1, 1, 1 },
        .{ -1, 1, 1 },
    };
    const indices = [_]u32{ 0, 1, 2, 0, 2, 3 };
    const hit = raycastTriangles(&positions, &indices, .{ 0, 0, 5 }, .{ 0, 0, -1 }, 10).?;
    try testing.expectApproxEqAbs(@as(f32, 4.0), hit.distance, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), hit.point[2], 0.0001);
    try testing.expect(raycastTriangles(&positions, &indices, .{ 2, 0, 5 }, .{ 0, 0, -1 }, 10) == null);
    try testing.expect(raycastTriangles(&positions, &indices, .{ 0, 0, 5 }, .{ 0, 0, -1 }, 2) == null);
}

test "mesh bounds and uniform import scaling" {
    var vertices = [_]Vertex{
        .{ .position = .{ 0, 0, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ 0, 0 }, .color = types.white },
        .{ .position = .{ 2, 3, 4 }, .normal = .{ 0, 0, 1 }, .uv = .{ 0, 0 }, .color = types.white },
        .{ .position = .{ -1, 1, 2 }, .normal = .{ 0, 0, 1 }, .uv = .{ 0, 0 }, .color = types.white },
    };
    var bounds = Bounds{};
    bounds.includeMesh(&vertices);
    try testing.expectEqualSlices(f32, &.{ -1, 0, 0 }, &bounds.min);
    try testing.expectEqualSlices(f32, &.{ 2, 3, 4 }, &bounds.max);
    try testing.expectEqual(@as(f32, 4), bounds.maxExtent());

    applyUniformScale(&vertices, 0.5);
    try testing.expectEqualSlices(f32, &.{ 0, 0, 0 }, &vertices[0].position);
    try testing.expectEqualSlices(f32, &.{ 1, 1.5, 2 }, &vertices[1].position);
    try testing.expectEqualSlices(f32, &.{ -0.5, 0.5, 1 }, &vertices[2].position);
    try testing.expectEqualSlices(f32, &.{ 0, 0, 1 }, &vertices[1].normal);
}
