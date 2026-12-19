//! CPU mesh data and built-in procedural meshes for the first general mesh path.

const types = @import("types.zig");
const Vertex = types.Vertex;

pub const MeshData = struct {
    vertices: []const Vertex,
    indices: []const u32,
};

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
const plane_indices = [_]u32{ 0, 1, 2, 0, 2, 3 };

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
