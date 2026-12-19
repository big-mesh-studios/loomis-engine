//! STL mesh importer for print exports from rm-stacker and sdf-modeller.
//!
//! Both tools export millimetre, Z-up geometry standing on the print bed. Loomis meshes are
//! metres, Y-up, so positions and normals are converted at import time:
//!   engine = (x_mm, z_mm, -y_mm) * 0.001
//! This is a proper rotation (determinant +1), preserving triangle winding.

const std = @import("std");
const types = @import("../render/types.zig");
const mesh_mod = @import("../render/mesh.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;

pub const ImportedMesh = struct {
    vertices: []Vertex,
    indices: []u32,

    pub fn deinit(self: *ImportedMesh, allocator: Allocator) void {
        allocator.free(self.vertices);
        allocator.free(self.indices);
        self.* = undefined;
    }

    pub fn data(self: *const ImportedMesh) mesh_mod.MeshData {
        return .{ .vertices = self.vertices, .indices = self.indices };
    }
};

fn convertPosition(x: f32, y: f32, z: f32) [3]f32 {
    return .{ x * 0.001, z * 0.001, -y * 0.001 };
}

fn subtract(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn cross(a: [3]f32, b: [3]f32) [3]f32 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

fn normalize(v: [3]f32) [3]f32 {
    const length = @sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if (length == 0) return .{ 0, 1, 0 };
    return .{ v[0] / length, v[1] / length, v[2] / length };
}

fn readU16(bytes: []const u8, offset: usize) u16 {
    var buffer: [2]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 2]);
    return std.mem.readInt(u16, &buffer, .little);
}

fn readU32(bytes: []const u8, offset: usize) u32 {
    var buffer: [4]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 4]);
    return std.mem.readInt(u32, &buffer, .little);
}

fn readF32(bytes: []const u8, offset: usize) f32 {
    return @bitCast(readU32(bytes, offset));
}

fn appendTriangle(vertices: *ArrayList(Vertex), indices: *ArrayList(u32), allocator: Allocator, a: [3]f32, b: [3]f32, c: [3]f32) !void {
    const pa = convertPosition(a[0], a[1], a[2]);
    const pb = convertPosition(b[0], b[1], b[2]);
    const pc = convertPosition(c[0], c[1], c[2]);
    const normal = normalize(cross(subtract(pb, pa), subtract(pc, pa)));
    for ([3][3]f32{ pa, pb, pc }) |position| {
        try vertices.append(allocator, .{
            .position = position,
            .normal = normal,
            .uv = .{ 0, 0 },
            .color = types.white,
        });
        try indices.append(allocator, @intCast(vertices.items.len - 1));
    }
}

fn parseBinary(allocator: Allocator, bytes: []const u8, triangle_count: u32) !ImportedMesh {
    var vertices: ArrayList(Vertex) = .empty;
    errdefer vertices.deinit(allocator);
    var indices: ArrayList(u32) = .empty;
    errdefer indices.deinit(allocator);
    try vertices.ensureTotalCapacity(allocator, @as(usize, triangle_count) * 3);
    try indices.ensureTotalCapacity(allocator, @as(usize, triangle_count) * 3);

    var offset: usize = 84;
    for (0..triangle_count) |_| {
        // Normal is recomputed in engine space, so the stored normal is skipped.
        const a = [3]f32{ readF32(bytes, offset + 12), readF32(bytes, offset + 16), readF32(bytes, offset + 20) };
        const b = [3]f32{ readF32(bytes, offset + 24), readF32(bytes, offset + 28), readF32(bytes, offset + 32) };
        const c = [3]f32{ readF32(bytes, offset + 36), readF32(bytes, offset + 40), readF32(bytes, offset + 44) };
        try appendTriangle(&vertices, &indices, allocator, a, b, c);
        offset += 50;
    }
    return .{
        .vertices = try vertices.toOwnedSlice(allocator),
        .indices = try indices.toOwnedSlice(allocator),
    };
}

fn parseAscii(allocator: Allocator, bytes: []const u8) !ImportedMesh {
    var vertices: ArrayList(Vertex) = .empty;
    errdefer vertices.deinit(allocator);
    var indices: ArrayList(u32) = .empty;
    errdefer indices.deinit(allocator);
    var facet_vertices: [3][3]f32 = undefined;
    var facet_count: usize = 0;

    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0) continue;
        var tokens = std.mem.tokenizeAny(u8, line, " \t");
        const tag = tokens.next() orelse continue;
        if (std.mem.eql(u8, tag, "vertex")) {
            if (facet_count >= 3) return error.InvalidStlFace;
            var value: [3]f32 = undefined;
            for (&value) |*component| {
                const text = tokens.next() orelse return error.InvalidStlVertex;
                component.* = std.fmt.parseFloat(f32, text) catch return error.InvalidStlVertex;
            }
            facet_vertices[facet_count] = value;
            facet_count += 1;
        } else if (std.mem.eql(u8, tag, "endfacet")) {
            if (facet_count != 3) return error.InvalidStlFace;
            try appendTriangle(&vertices, &indices, allocator, facet_vertices[0], facet_vertices[1], facet_vertices[2]);
            facet_count = 0;
        }
    }
    if (facet_count != 0) return error.InvalidStlFace;
    if (vertices.items.len == 0) return error.StlHasNoFaces;
    return .{
        .vertices = try vertices.toOwnedSlice(allocator),
        .indices = try indices.toOwnedSlice(allocator),
    };
}

pub fn parse(allocator: Allocator, bytes: []const u8) !ImportedMesh {
    if (bytes.len >= 84) {
        const triangle_count = readU32(bytes, 80);
        const expected = 84 + @as(u64, triangle_count) * 50;
        if (expected == bytes.len and triangle_count > 0) {
            return parseBinary(allocator, bytes, triangle_count);
        }
    }
    const trimmed = std.mem.trim(u8, bytes[0..@min(bytes.len, 64)], " \t\r\n");
    if (std.mem.startsWith(u8, trimmed, "solid")) return parseAscii(allocator, bytes);
    return error.UnsupportedStlFormat;
}

const testing = std.testing;

test "binary STL import converts millimetres Z-up into metres Y-up" {
    var bytes: [84 + 50]u8 = @splat(0);
    std.mem.writeInt(u32, bytes[80..84], 1, .little);
    const triangle = [_]f32{
        // normal (ignored)
        0,    0,    1,
        // a, b, c in mm, Z-up
        0,    0,    1000,
        1000, 0,    1000,
        0,    1000, 1000,
    };
    for (triangle, 0..) |value, index| {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, @bitCast(value), .little);
        @memcpy(bytes[84 + index * 4 .. 84 + index * 4 + 4], &buffer);
    }
    var mesh = try parse(testing.allocator, &bytes);
    defer mesh.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), mesh.vertices.len);
    // (0, 0, 1000) mm Z-up -> (0, 1, 0) m Y-up.
    try testing.expectEqualSlices(f32, &.{ 0, 1, 0 }, &mesh.vertices[0].position);
    // (1000, 0, 1000) -> (1, 1, 0)
    try testing.expectEqualSlices(f32, &.{ 1, 1, 0 }, &mesh.vertices[1].position);
    // (0, 1000, 1000) -> (0, 1, -1)
    try testing.expectEqualSlices(f32, &.{ 0, 1, -1 }, &mesh.vertices[2].position);
}

test "ASCII STL import accepts facet blocks and rejects malformed faces" {
    const source =
        \\solid test
        \\facet normal 0 0 1
        \\  outer loop
        \\    vertex 0 0 0
        \\    vertex 1000 0 0
        \\    vertex 0 0 1000
        \\  endloop
        \\endfacet
        \\endsolid test
    ;
    var mesh = try parse(testing.allocator, source);
    defer mesh.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), mesh.vertices.len);
    try testing.expectEqualSlices(f32, &.{ 0, 1, 0 }, &mesh.vertices[2].position);
    try testing.expectError(error.InvalidStlFace, parse(testing.allocator, "solid x\nfacet\nvertex 0 0 0\nendfacet\nendsolid\n"));
    try testing.expectError(error.UnsupportedStlFormat, parse(testing.allocator, "not an stl"));
}
