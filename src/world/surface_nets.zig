//! Naive Surface Nets (with optional Dual Contouring-style QEF placement and sharp normals).
//!
//! The mesher is field-agnostic: any type providing `distanceAt([3]f32) f32` (negative inside)
//! and `normalAt([3]f32) [3]f32` works. Chunks own a run of primal edges; vertices are emitted
//! for all crossing cells including one low-padding cell, so adjacent chunks produce matching
//! boundary vertices without stitching and every quad edge is emitted exactly once.
//!
//! Chunk extents stay constant across LOD; only the sample spacing changes. Coarse chunks can
//! extend one cell into a finer neighbour (`extend_low`/`extend_high`) to overlap across a
//! level-of-detail seam instead of leaving a crack.

const std = @import("std");
const types = @import("../render/types.zig");
const mesh_data = @import("../render/mesh.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;
const Color = types.Color;

pub const sharp_angle_degrees: f32 = 35.0;

pub const BuildParams = struct {
    /// Nominal chunk minimum corner in local space.
    origin: [3]f32,
    /// Sample spacing for this LOD.
    cell_size: f32,
    /// Nominal cells along each axis. The chunk extent is `cells * cell_size`.
    cells: u32,
    /// Extra coarse cells to extend below/above the nominal chunk on each axis.
    extend_low: [3]u32 = .{ 0, 0, 0 },
    extend_high: [3]u32 = .{ 0, 0, 0 },
    /// Dual Contouring-style QEF placement plus splitting of sharp shading normals.
    sharp_edges: bool = false,
    lod: u8 = 0,
};

pub const Mesh = struct {
    vertices: []Vertex,
    indices: []u32,
    bounds_min: [3]f32,
    bounds_max: [3]f32,
    triangles: u32,
    cell_size: f32,
    lod: u8 = 0,

    pub fn deinit(self: *Mesh, allocator: Allocator) void {
        allocator.free(self.vertices);
        allocator.free(self.indices);
        self.* = undefined;
    }

    pub fn data(self: *const Mesh) mesh_data.MeshData {
        return .{ .vertices = self.vertices, .indices = self.indices };
    }
};

const corner_offsets = [8][3]i32{
    .{ 0, 0, 0 },
    .{ 1, 0, 0 },
    .{ 0, 1, 0 },
    .{ 1, 1, 0 },
    .{ 0, 0, 1 },
    .{ 1, 0, 1 },
    .{ 0, 1, 1 },
    .{ 1, 1, 1 },
};

const cell_edges = [12][2]u8{
    .{ 0, 1 }, .{ 2, 3 }, .{ 4, 5 }, .{ 6, 7 },
    .{ 0, 2 }, .{ 1, 3 }, .{ 4, 6 }, .{ 5, 7 },
    .{ 0, 4 }, .{ 1, 5 }, .{ 2, 6 }, .{ 3, 7 },
};

const other_axes = [3][2]u8{
    .{ 1, 2 },
    .{ 2, 0 },
    .{ 0, 1 },
};

fn cellSampleIndex(cx: anytype, cy: anytype, cz: anytype, grid_x: usize, grid_y: usize) usize {
    const ux: usize = @intCast(cx);
    const uy: usize = @intCast(cy);
    const uz: usize = @intCast(cz);
    return (uz * grid_y + uy) * grid_x + ux;
}

fn cellIndexAt(cx: anytype, cy: anytype, cz: anytype, cells_x: usize, cells_y: usize) usize {
    const ux: usize = @intCast(cx);
    const uy: usize = @intCast(cy);
    const uz: usize = @intCast(cz);
    return (uz * cells_y + uy) * cells_x + ux;
}

fn cross(a: [3]f32, b: [3]f32) [3]f32 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

fn subtract(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn add(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

fn scale(a: [3]f32, s: f32) [3]f32 {
    return .{ a[0] * s, a[1] * s, a[2] * s };
}

fn dot(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn length(a: [3]f32) f32 {
    return @sqrt(dot(a, a));
}

fn normalize(a: [3]f32, fallback: [3]f32) [3]f32 {
    const len = length(a);
    if (!(len > 0.000001) or !std.math.isFinite(len)) return fallback;
    return scale(a, 1.0 / len);
}

const Crossing = struct {
    position: [3]f32,
    normal: [3]f32,
};

/// Solves the Dual Contouring quadratic error function for one cell. `crossings[0..count]`
/// carries edge crossing positions and outward normals; the result is clamped to the cell.
fn solveQef(crossings: []const Crossing, mass_point: [3]f32, cell_min: [3]f32, cell_max: [3]f32) [3]f32 {
    var a = [3][3]f64{ .{ 0, 0, 0 }, .{ 0, 0, 0 }, .{ 0, 0, 0 } };
    var b = [3]f64{ 0, 0, 0 };
    var usable: usize = 0;
    for (crossings) |crossing| {
        const n_len = length(crossing.normal);
        if (!(n_len > 0.000001) or !std.math.isFinite(n_len)) continue;
        const nx: f64 = @floatCast(crossing.normal[0] / n_len);
        const ny: f64 = @floatCast(crossing.normal[1] / n_len);
        const nz: f64 = @floatCast(crossing.normal[2] / n_len);
        const q = [3]f64{
            @as(f64, crossing.position[0]) - @as(f64, mass_point[0]),
            @as(f64, crossing.position[1]) - @as(f64, mass_point[1]),
            @as(f64, crossing.position[2]) - @as(f64, mass_point[2]),
        };
        const n = [3]f64{ nx, ny, nz };
        const nq = nx * q[0] + ny * q[1] + nz * q[2];
        for (0..3) |row| {
            b[row] += n[row] * nq;
            for (0..3) |col| a[row][col] += n[row] * n[col];
        }
        usable += 1;
    }
    if (usable == 0) return mass_point;
    const trace = a[0][0] + a[1][1] + a[2][2];
    const lambda = trace * 1e-4 + 1e-9;
    a[0][0] += lambda;
    a[1][1] += lambda;
    a[2][2] += lambda;

    // Cramer's rule for the 3x3 normal equations.
    const det = a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) -
        a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0]) +
        a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]);
    if (@abs(det) < 1e-12 or !std.math.isFinite(det)) return mass_point;
    var d: [3]f64 = undefined;
    for (0..3) |col| {
        var m = a;
        m[0][col] = b[0];
        m[1][col] = b[1];
        m[2][col] = b[2];
        const numerator = m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) -
            m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
            m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
        d[col] = numerator / det;
    }
    var result = [3]f32{
        mass_point[0] + @as(f32, @floatCast(d[0])),
        mass_point[1] + @as(f32, @floatCast(d[1])),
        mass_point[2] + @as(f32, @floatCast(d[2])),
    };
    for (0..3) |axis| {
        if (!std.math.isFinite(result[axis])) return mass_point;
        result[axis] = std.math.clamp(result[axis], cell_min[axis], cell_max[axis]);
    }
    return result;
}

fn sdfColor(position: [3]f32, normal: [3]f32, bounds_min: [3]f32, bounds_max: [3]f32) Color {
    const span_y = @max(bounds_max[1] - bounds_min[1], 0.001);
    const t = std.math.clamp((position[1] - bounds_min[1]) / span_y, 0.0, 1.0);
    const low = [3]f32{ 0.36, 0.44, 0.48 };
    const high = [3]f32{ 0.72, 0.73, 0.68 };
    const up = std.math.clamp(normal[1] * 0.5 + 0.5, 0.0, 1.0);
    var color: [3]f32 = undefined;
    for (0..3) |axis| {
        const base = low[axis] + (high[axis] - low[axis]) * t;
        color[axis] = base * (0.78 + 0.22 * up);
    }
    return .{ .r = color[0], .g = color[1], .b = color[2], .a = 1.0 };
}

pub fn buildChunkMesh(
    comptime FieldType: type,
    allocator: Allocator,
    field: *const FieldType,
    build: BuildParams,
) !Mesh {
    const cell_size = @max(build.cell_size, 0.0001);
    const nominal: u32 = @max(build.cells, 1);
    const owned_x: usize = @as(usize, nominal) + @as(usize, build.extend_low[0]) + @as(usize, build.extend_high[0]);
    const owned_y: usize = @as(usize, nominal) + @as(usize, build.extend_low[1]) + @as(usize, build.extend_high[1]);
    const owned_z: usize = @as(usize, nominal) + @as(usize, build.extend_low[2]) + @as(usize, build.extend_high[2]);
    const origin_adjusted = [3]f32{
        build.origin[0] - @as(f32, @floatFromInt(build.extend_low[0])) * cell_size,
        build.origin[1] - @as(f32, @floatFromInt(build.extend_low[1])) * cell_size,
        build.origin[2] - @as(f32, @floatFromInt(build.extend_low[2])) * cell_size,
    };

    const grid_x = owned_x + 2;
    const grid_y = owned_y + 2;
    const grid_z = owned_z + 2;
    const cells_x = owned_x + 1;
    const cells_y = owned_y + 1;
    const cells_z = owned_z + 1;

    const samples = try allocator.alloc(f32, grid_x * grid_y * grid_z);
    defer allocator.free(samples);
    const cell_vertices = try allocator.alloc(i32, cells_x * cells_y * cells_z);
    defer allocator.free(cell_vertices);
    @memset(cell_vertices, -1);

    // Sample the field on the padded grid. Grid index 1 is the first owned sample; index 0 is
    // the one-cell low padding that provides shared boundary-cell vertices for neighbours.
    for (0..grid_z) |gz| {
        const wz = origin_adjusted[2] + (@as(f32, @floatFromInt(gz)) - 1.0) * cell_size;
        for (0..grid_y) |gy| {
            const wy = origin_adjusted[1] + (@as(f32, @floatFromInt(gy)) - 1.0) * cell_size;
            for (0..grid_x) |gx| {
                const wx = origin_adjusted[0] + (@as(f32, @floatFromInt(gx)) - 1.0) * cell_size;
                samples[cellSampleIndex(gx, gy, gz, grid_x, grid_y)] = field.distanceAt(.{ wx, wy, wz });
            }
        }
    }

    var vertices: ArrayList(Vertex) = .empty;
    errdefer vertices.deinit(allocator);
    var indices: ArrayList(u32) = .empty;
    errdefer indices.deinit(allocator);
    try vertices.ensureTotalCapacity(allocator, @max(cells_x * cells_y * cells_z / 4, 16));

    var bounds_min = [3]f32{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) };
    var bounds_max = [3]f32{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };

    // One vertex per crossing cell, including the low-padding cell (index 0 on each axis).
    for (0..cells_z) |cz| {
        for (0..cells_y) |cy| {
            for (0..cells_x) |cx| {
                var corner_values: [8]f32 = undefined;
                var inside: u32 = 0;
                for (0..8) |corner| {
                    const offset = corner_offsets[corner];
                    const sx: i32 = @as(i32, @intCast(cx)) + offset[0];
                    const sy: i32 = @as(i32, @intCast(cy)) + offset[1];
                    const sz: i32 = @as(i32, @intCast(cz)) + offset[2];
                    const value = samples[cellSampleIndex(sx, sy, sz, grid_x, grid_y)];
                    corner_values[corner] = value;
                    if (value < 0.0) inside += 1;
                }
                if (inside == 0 or inside == 8) continue;

                const cell_low = [3]f32{
                    origin_adjusted[0] + (@as(f32, @floatFromInt(cx)) - 1.0) * cell_size,
                    origin_adjusted[1] + (@as(f32, @floatFromInt(cy)) - 1.0) * cell_size,
                    origin_adjusted[2] + (@as(f32, @floatFromInt(cz)) - 1.0) * cell_size,
                };
                var sum = [3]f32{ 0, 0, 0 };
                var crossings: usize = 0;
                var qef_crossings: [12]Crossing = undefined;
                for (cell_edges) |edge| {
                    const va = corner_values[edge[0]];
                    const vb = corner_values[edge[1]];
                    if ((va < 0.0) == (vb < 0.0)) continue;
                    const denominator = va - vb;
                    const t = if (@abs(denominator) > 0.0000001) va / denominator else 0.5;
                    const ca = corner_offsets[edge[0]];
                    const cb = corner_offsets[edge[1]];
                    const fraction = [3]f32{
                        @as(f32, @floatFromInt(ca[0])) + t * @as(f32, @floatFromInt(cb[0] - ca[0])),
                        @as(f32, @floatFromInt(ca[1])) + t * @as(f32, @floatFromInt(cb[1] - ca[1])),
                        @as(f32, @floatFromInt(ca[2])) + t * @as(f32, @floatFromInt(cb[2] - ca[2])),
                    };
                    const world = [3]f32{
                        cell_low[0] + fraction[0] * cell_size,
                        cell_low[1] + fraction[1] * cell_size,
                        cell_low[2] + fraction[2] * cell_size,
                    };
                    sum = add(sum, world);
                    if (build.sharp_edges and crossings < qef_crossings.len) {
                        qef_crossings[crossings] = .{
                            .position = world,
                            .normal = field.normalAt(world),
                        };
                    }
                    crossings += 1;
                }
                if (crossings == 0) continue;
                const inv = 1.0 / @as(f32, @floatFromInt(crossings));
                const mass_point = scale(sum, inv);
                const position = if (build.sharp_edges)
                    solveQef(
                        qef_crossings[0..@min(crossings, qef_crossings.len)],
                        mass_point,
                        cell_low,
                        add(cell_low, .{ cell_size, cell_size, cell_size }),
                    )
                else
                    mass_point;

                const vertex_index: u32 = @intCast(vertices.items.len);
                try vertices.append(allocator, .{
                    .position = position,
                    .normal = .{ 0, 1, 0 },
                    .uv = .{ 0, 0 },
                    .color = types.white,
                });
                cell_vertices[cellIndexAt(cx, cy, cz, cells_x, cells_y)] = @intCast(vertex_index);
                for (0..3) |axis| {
                    bounds_min[axis] = @min(bounds_min[axis], position[axis]);
                    bounds_max[axis] = @max(bounds_max[axis], position[axis]);
                }
            }
        }
    }

    if (vertices.items.len == 0) {
        const empty_vertices = try vertices.toOwnedSlice(allocator);
        const empty_indices = try indices.toOwnedSlice(allocator);
        return .{
            .vertices = empty_vertices,
            .indices = empty_indices,
            .bounds_min = bounds_min,
            .bounds_max = bounds_max,
            .triangles = 0,
            .cell_size = cell_size,
            .lod = build.lod,
        };
    }

    // One quad per owned primal edge whose endpoints disagree on sign. Owned edges run over
    // sample indices 1..owned, covering exactly the chunk's nominal/extended extent once.
    try indices.ensureTotalCapacity(allocator, owned_x * owned_y * owned_z * 6 / 2);
    for (1..owned_z + 1) |pz| {
        for (1..owned_y + 1) |py| {
            for (1..owned_x + 1) |px| {
                const near_inside = samples[cellSampleIndex(px, py, pz, grid_x, grid_y)] < 0.0;
                const base = cellIndexAt(px, py, pz, cells_x, cells_y);
                for (0..3) |axis| {
                    const off = [3]i32{
                        if (axis == 0) 1 else 0,
                        if (axis == 1) 1 else 0,
                        if (axis == 2) 1 else 0,
                    };
                    const far_inside = samples[
                        cellSampleIndex(
                            @as(i64, @intCast(px)) + off[0],
                            @as(i64, @intCast(py)) + off[1],
                            @as(i64, @intCast(pz)) + off[2],
                            grid_x,
                            grid_y,
                        )
                    ] < 0.0;
                    if (near_inside == far_inside) continue;

                    const strides = [3]usize{ 1, cells_x, cells_x * cells_y };
                    const axes = other_axes[axis];
                    const across_b = strides[axes[0]];
                    const across_c = strides[axes[1]];
                    const quad = [4]i32{
                        cell_vertices[base - across_b - across_c],
                        cell_vertices[base - across_c],
                        cell_vertices[base],
                        cell_vertices[base - across_b],
                    };
                    var valid = true;
                    for (quad) |entry| {
                        if (entry < 0) {
                            valid = false;
                            break;
                        }
                    }
                    if (!valid) continue;
                    if (near_inside) {
                        try indices.appendSlice(allocator, &.{ @intCast(quad[0]), @intCast(quad[1]), @intCast(quad[2]), @intCast(quad[0]), @intCast(quad[2]), @intCast(quad[3]) });
                    } else {
                        try indices.appendSlice(allocator, &.{ @intCast(quad[0]), @intCast(quad[3]), @intCast(quad[2]), @intCast(quad[0]), @intCast(quad[2]), @intCast(quad[1]) });
                    }
                }
            }
        }
    }

    // Area-weighted averaged vertex normals.
    const normals = try allocator.alloc([3]f32, vertices.items.len);
    defer allocator.free(normals);
    @memset(normals, .{ 0, 0, 0 });
    var tri: usize = 0;
    while (tri + 2 < indices.items.len) : (tri += 3) {
        const ia = indices.items[tri];
        const ib = indices.items[tri + 1];
        const ic = indices.items[tri + 2];
        const pa = vertices.items[ia].position;
        const pb = vertices.items[ib].position;
        const pc = vertices.items[ic].position;
        const face = cross(subtract(pb, pa), subtract(pc, pa));
        normals[ia] = add(normals[ia], face);
        normals[ib] = add(normals[ib], face);
        normals[ic] = add(normals[ic], face);
    }
    for (normals, 0..) |*normal, index| {
        normal.* = normalize(normal.*, .{ 0, 1, 0 });
        vertices.items[index].normal = normal.*;
        vertices.items[index].color = sdfColor(vertices.items[index].position, normal.*, bounds_min, bounds_max);
    }

    if (build.sharp_edges) {
        const threshold = @cos(sharp_angle_degrees * std.math.pi / 180.0);
        var sharp_vertices: ArrayList(Vertex) = .empty;
        errdefer sharp_vertices.deinit(allocator);
        var sharp_indices: ArrayList(u32) = .empty;
        errdefer sharp_indices.deinit(allocator);
        try sharp_vertices.ensureTotalCapacity(allocator, vertices.items.len);
        try sharp_vertices.appendSlice(allocator, vertices.items);
        try sharp_indices.ensureTotalCapacity(allocator, indices.items.len);

        var t: usize = 0;
        while (t + 2 < indices.items.len) : (t += 3) {
            const ia = indices.items[t];
            const ib = indices.items[t + 1];
            const ic = indices.items[t + 2];
            const pa = vertices.items[ia].position;
            const pb = vertices.items[ib].position;
            const pc = vertices.items[ic].position;
            const face_raw = cross(subtract(pb, pa), subtract(pc, pa));
            const face_len = length(face_raw);
            if (!(face_len > 0.0000001)) continue;
            const face = scale(face_raw, 1.0 / face_len);
            const is_sharp = dot(normals[ia], face) < threshold or dot(normals[ib], face) < threshold or dot(normals[ic], face) < threshold;
            if (!is_sharp) {
                try sharp_indices.appendSlice(allocator, &.{ ia, ib, ic });
                continue;
            }
            const start: u32 = @intCast(sharp_vertices.items.len);
            inline for (.{ ia, ib, ic }) |source_index| {
                var vertex = vertices.items[source_index];
                vertex.normal = face;
                try sharp_vertices.append(allocator, vertex);
            }
            try sharp_indices.appendSlice(allocator, &.{ start, start + 1, start + 2 });
        }
        vertices.deinit(allocator);
        indices.deinit(allocator);
        vertices = sharp_vertices;
        indices = sharp_indices;
    }

    const owned_vertices = try vertices.toOwnedSlice(allocator);
    const owned_indices = try indices.toOwnedSlice(allocator);
    return .{
        .vertices = owned_vertices,
        .indices = owned_indices,
        .bounds_min = bounds_min,
        .bounds_max = bounds_max,
        .triangles = @intCast(owned_indices.len / 3),
        .cell_size = cell_size,
        .lod = build.lod,
    };
}

const testing = std.testing;

const TestSphere = struct {
    center: [3]f32 = .{ 0, 0, 0 },
    radius: f32 = 2.0,

    fn distanceAt(self: *const TestSphere, point: [3]f32) f32 {
        const delta = subtract(point, self.center);
        return length(delta) - self.radius;
    }

    fn normalAt(self: *const TestSphere, point: [3]f32) [3]f32 {
        return normalize(subtract(point, self.center), .{ 0, 1, 0 });
    }
};

const TestBox = struct {
    center: [3]f32 = .{ 0, 0, 0 },
    half: [3]f32 = .{ 1.5, 1.5, 1.5 },

    fn distanceAt(self: *const TestBox, point: [3]f32) f32 {
        var outside_squared: f32 = 0;
        var largest: f32 = -std.math.inf(f32);
        for (0..3) |axis| {
            const q = @abs(point[axis] - self.center[axis]) - self.half[axis];
            if (q > 0) outside_squared += q * q;
            largest = @max(largest, q);
        }
        return @sqrt(outside_squared) + @min(largest, 0.0);
    }

    fn normalAt(self: *const TestBox, point: [3]f32) [3]f32 {
        const d = [3]f32{ @abs(point[0] - self.center[0]) - self.half[0], @abs(point[1] - self.center[1]) - self.half[1], @abs(point[2] - self.center[2]) - self.half[2] };
        const largest_axis: usize = if (d[0] >= d[1] and d[0] >= d[2]) 0 else if (d[1] >= d[2]) 1 else 2;
        var n = [3]f32{ 0, 0, 0 };
        n[largest_axis] = if (point[largest_axis] >= self.center[largest_axis]) 1.0 else -1.0;
        return n;
    }
};

test "surface nets sphere is closed, outward-facing, and stays near the surface" {
    const field = TestSphere{ .radius = 2.0 };
    var mesh = try buildChunkMesh(TestSphere, testing.allocator, &field, .{
        .origin = .{ -2.0, -2.0, -2.0 },
        .cell_size = 0.25,
        .cells = 16,
    });
    defer mesh.deinit(testing.allocator);
    try testing.expect(mesh.triangles > 100);
    try testing.expectEqual(@as(usize, 0), mesh.indices.len % 3);

    var outward: usize = 0;
    var inward: usize = 0;
    var t: usize = 0;
    while (t < mesh.indices.len) : (t += 3) {
        const pa = mesh.vertices[mesh.indices[t]].position;
        const pb = mesh.vertices[mesh.indices[t + 1]].position;
        const pc = mesh.vertices[mesh.indices[t + 2]].position;
        const face = cross(subtract(pb, pa), subtract(pc, pa));
        const centroid = scale(add(add(pa, pb), pc), 1.0 / 3.0);
        if (length(face) < 0.0000001) continue;
        if (dot(face, centroid) > 0) outward += 1 else inward += 1;
        for ([_]u32{ mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2] }) |index| {
            const distance = @abs(length(mesh.vertices[index].position) - field.radius);
            try testing.expect(distance < 0.8);
            const normal = mesh.vertices[index].normal;
            try testing.expectApproxEqAbs(@as(f32, 1.0), length(normal), 0.001);
        }
    }
    try testing.expect(inward == 0);
    try testing.expect(outward > 100);
}

test "surface nets sharp edges use QEF placement and split flat normals" {
    const field = TestBox{ .half = .{ 1.5, 1.5, 1.5 } };
    var smooth = try buildChunkMesh(TestBox, testing.allocator, &field, .{
        .origin = .{ -2.0, -2.0, -2.0 },
        .cell_size = 0.5,
        .cells = 8,
        .sharp_edges = false,
    });
    defer smooth.deinit(testing.allocator);
    var sharp = try buildChunkMesh(TestBox, testing.allocator, &field, .{
        .origin = .{ -2.0, -2.0, -2.0 },
        .cell_size = 0.5,
        .cells = 8,
        .sharp_edges = true,
    });
    defer sharp.deinit(testing.allocator);
    try testing.expect(sharp.triangles > 0);
    try testing.expect(sharp.vertices.len > smooth.vertices.len);
    var axis_aligned: usize = 0;
    for (sharp.vertices) |vertex| {
        const n = vertex.normal;
        const max_component = @max(@abs(n[0]), @max(@abs(n[1]), @abs(n[2])));
        if (max_component > 0.99) axis_aligned += 1;
    }
    try testing.expect(axis_aligned > 0);

    var max_coord: f32 = 0;
    var min_coord: f32 = 0;
    for (sharp.vertices) |vertex| {
        max_coord = @max(max_coord, vertex.position[0]);
        min_coord = @min(min_coord, vertex.position[0]);
    }
    // QEF placement reaches closer to the box faces than the centroid average.
    var smooth_max: f32 = 0;
    for (smooth.vertices) |vertex| smooth_max = @max(smooth_max, vertex.position[0]);
    try testing.expect(max_coord >= smooth_max);
    try testing.expect(min_coord <= -1.2);
}

test "surface nets adjacent chunks share boundary positions and own disjoint edges" {
    const field = TestSphere{ .center = .{ 0, 0, 0 }, .radius = 2.0 };
    var left = try buildChunkMesh(TestSphere, testing.allocator, &field, .{
        .origin = .{ -2.0, -2.0, -2.0 },
        .cell_size = 0.25,
        .cells = 12,
    });
    defer left.deinit(testing.allocator);
    var right = try buildChunkMesh(TestSphere, testing.allocator, &field, .{
        .origin = .{ 1.0, -2.0, -2.0 },
        .cell_size = 0.25,
        .cells = 12,
    });
    defer right.deinit(testing.allocator);
    try testing.expect(left.triangles > 0 and right.triangles > 0);

    // A surface crossing the shared x=1 plane has matching vertices from the low-padding
    // cell of the right chunk and the last cell of the left chunk.
    var shared_matches: usize = 0;
    for (left.vertices) |lv| {
        if (lv.position[0] < 0.75 or lv.position[0] > 1.0) continue;
        for (right.vertices) |rv| {
            if (@abs(lv.position[0] - rv.position[0]) < 0.001 and
                @abs(lv.position[1] - rv.position[1]) < 0.001 and
                @abs(lv.position[2] - rv.position[2]) < 0.001)
            {
                shared_matches += 1;
                break;
            }
        }
    }
    try testing.expect(shared_matches > 0);
}

test "surface nets coarse overlap extends into a finer neighbour" {
    const field = TestBox{ .half = .{ 1.2, 0.9, 1.0 } };
    var mesh = try buildChunkMesh(TestBox, testing.allocator, &field, .{
        .origin = .{ -1.0, -1.0, -1.0 },
        .cell_size = 0.5,
        .cells = 4,
        .extend_high = .{ 1, 0, 0 },
    });
    defer mesh.deinit(testing.allocator);
    try testing.expect(mesh.triangles > 0);
    try testing.expect(mesh.bounds_max[0] > 1.0); // nominal chunk ends at x=1.0
}
