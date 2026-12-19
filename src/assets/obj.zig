//! Minimal Wavefront OBJ mesh importer.
//!
//! Supports vertices, normals, UVs, and polygonal faces (fan-triangulated) with the usual
//! `v`, `v/vt`, `v//vn`, and `v/vt/vn` index forms, including negative relative indices.
//! Materials and texture references in MTL files are intentionally not parsed yet; callers
//! get a plain `MeshData` with white vertex colour.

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

const ObjIndex = struct {
    position: usize,
    normal: ?usize = null,
    uv: ?usize = null,
};

fn resolveIndex(raw: i32, count: usize) !usize {
    if (raw > 0) {
        const index: usize = @intCast(raw - 1);
        if (index >= count) return error.ObjIndexOutOfRange;
        return index;
    }
    if (raw < 0) {
        const backward: usize = @intCast(-raw);
        if (backward > count) return error.ObjIndexOutOfRange;
        return count - backward;
    }
    return error.ObjInvalidIndex;
}

fn parseFaceToken(
    token: []const u8,
    position_count: usize,
    normal_count: usize,
    uv_count: usize,
) !ObjIndex {
    var parts = std.mem.splitScalar(u8, token, '/');
    const position_text = parts.next() orelse return error.ObjInvalidFace;
    const position_raw = std.fmt.parseInt(i32, position_text, 10) catch return error.ObjInvalidFace;
    var result = ObjIndex{ .position = try resolveIndex(position_raw, position_count) };

    if (parts.next()) |uv_text| {
        if (uv_text.len != 0) {
            const uv_raw = std.fmt.parseInt(i32, uv_text, 10) catch return error.ObjInvalidFace;
            result.uv = try resolveIndex(uv_raw, uv_count);
        }
    }
    if (parts.next()) |normal_text| {
        if (normal_text.len != 0) {
            const normal_raw = std.fmt.parseInt(i32, normal_text, 10) catch return error.ObjInvalidFace;
            result.normal = try resolveIndex(normal_raw, normal_count);
        }
    }
    if (parts.next() != null) return error.ObjInvalidFace;
    return result;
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
    if (length == 0) return .{ 0, 0, 1 };
    return .{ v[0] / length, v[1] / length, v[2] / length };
}

pub fn parse(allocator: Allocator, bytes: []const u8) !ImportedMesh {
    var positions: ArrayList([3]f32) = .empty;
    defer positions.deinit(allocator);
    var normals: ArrayList([3]f32) = .empty;
    defer normals.deinit(allocator);
    var uvs: ArrayList([2]f32) = .empty;
    defer uvs.deinit(allocator);
    var corners: ArrayList(ObjIndex) = .empty;
    defer corners.deinit(allocator);
    var vertices: ArrayList(Vertex) = .empty;
    errdefer vertices.deinit(allocator);
    var indices: ArrayList(u32) = .empty;
    errdefer indices.deinit(allocator);

    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const comment_start = std.mem.indexOfScalar(u8, raw_line, '#') orelse raw_line.len;
        const line = std.mem.trim(u8, raw_line[0..comment_start], " \t\r");
        if (line.len == 0) continue;

        var tokens = std.mem.tokenizeAny(u8, line, " \t");
        const tag = tokens.next() orelse continue;
        if (std.mem.eql(u8, tag, "v")) {
            var value: [3]f32 = undefined;
            for (&value) |*component| {
                const text = tokens.next() orelse return error.ObjMalformedVertex;
                component.* = std.fmt.parseFloat(f32, text) catch return error.ObjMalformedVertex;
            }
            try positions.append(allocator, value);
        } else if (std.mem.eql(u8, tag, "vn")) {
            var value: [3]f32 = undefined;
            for (&value) |*component| {
                const text = tokens.next() orelse return error.ObjMalformedNormal;
                component.* = std.fmt.parseFloat(f32, text) catch return error.ObjMalformedNormal;
            }
            try normals.append(allocator, value);
        } else if (std.mem.eql(u8, tag, "vt")) {
            var uv: [2]f32 = .{ 0, 0 };
            const u_text = tokens.next() orelse return error.ObjMalformedUv;
            uv[0] = std.fmt.parseFloat(f32, u_text) catch return error.ObjMalformedUv;
            if (tokens.next()) |v_text| uv[1] = std.fmt.parseFloat(f32, v_text) catch return error.ObjMalformedUv;
            try uvs.append(allocator, uv);
        } else if (std.mem.eql(u8, tag, "f")) {
            corners.clearRetainingCapacity();
            while (tokens.next()) |token| {
                try corners.append(allocator, try parseFaceToken(token, positions.items.len, normals.items.len, uvs.items.len));
            }
            if (corners.items.len < 3) return error.ObjFaceTooSmall;

            const first = positions.items[corners.items[0].position];
            const second = positions.items[corners.items[1].position];
            const third = positions.items[corners.items[2].position];
            const face_normal = normalize(cross(subtract(second, first), subtract(third, first)));

            var triangle_index: usize = 1;
            while (triangle_index + 1 < corners.items.len) : (triangle_index += 1) {
                const tri = [3]ObjIndex{ corners.items[0], corners.items[triangle_index], corners.items[triangle_index + 1] };
                for (tri) |corner| {
                    const normal = if (corner.normal) |normal_index| normals.items[normal_index] else face_normal;
                    const uv = if (corner.uv) |uv_index| uvs.items[uv_index] else [2]f32{ 0, 0 };
                    try vertices.append(allocator, .{
                        .position = positions.items[corner.position],
                        .normal = normal,
                        .uv = uv,
                        .color = types.white,
                    });
                    try indices.append(allocator, @intCast(vertices.items.len - 1));
                }
            }
        } else {
            // Unknown tags (o, g, s, usemtl, mtllib, ...) are ignored in this slice.
            continue;
        }
    }

    if (vertices.items.len == 0) return error.ObjHasNoFaces;
    return .{
        .vertices = try vertices.toOwnedSlice(allocator),
        .indices = try indices.toOwnedSlice(allocator),
    };
}

const testing = std.testing;

test "OBJ parser triangulates quads and resolves normal and uv references" {
    const source =
        \\# square
        \\v -1 -1 0
        \\v 1 -1 0
        \\v 1 1 0
        \\v -1 1 0
        \\vt 0 0
        \\vt 1 0
        \\vt 1 1
        \\vt 0 1
        \\vn 0 0 1
        \\f 1/1/1 2/2/1 3/3/1 4/4/1
    ;
    var mesh = try parse(testing.allocator, source);
    defer mesh.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 6), mesh.vertices.len);
    try testing.expectEqual(@as(usize, 6), mesh.indices.len);
    try testing.expectEqual(@as(f32, -1), mesh.vertices[0].position[0]);
    try testing.expectEqual(@as(f32, 1), mesh.vertices[2].normal[2]);
    try testing.expectEqual(@as(f32, 1), mesh.vertices[2].uv[1]);
}

test "OBJ parser computes a face normal when normals are absent and supports negative indices" {
    const source =
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 1 0
        \\f -3 -2 -1
    ;
    var mesh = try parse(testing.allocator, source);
    defer mesh.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), mesh.vertices.len);
    try testing.expectApproxEqAbs(@as(f32, 1), mesh.vertices[0].normal[2], 0.0001);
    try testing.expectError(error.ObjIndexOutOfRange, parse(testing.allocator, "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 9\n"));
    try testing.expectError(error.ObjHasNoFaces, parse(testing.allocator, "v 0 0 0\n"));
}
