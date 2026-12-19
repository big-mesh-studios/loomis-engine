//! glTF 2.0 / GLB mesh importer.
//!
//! Reads self-contained glTF JSON (embedded base64 buffers) and binary GLB files, expands
//! triangle primitives from their accessors, applies node/scene transforms, and converts
//! material baseColorFactor into vertex colours. External `.bin` buffer URIs and non-triangle
//! primitive modes are intentionally rejected until the cooker has multi-file resource access.

const std = @import("std");
const types = @import("../render/types.zig");
const mesh_mod = @import("../render/mesh.zig");
const math = @import("../render/math.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;
const Color = types.Color;
const Value = std.json.Value;

pub const ImportedPart = struct {
    name: []const u8,
    vertices: []Vertex,
    indices: []u32,

    pub fn data(self: *const ImportedPart) mesh_mod.MeshData {
        return .{ .vertices = self.vertices, .indices = self.indices };
    }
};

pub const ImportedModel = struct {
    parts: []ImportedPart,

    pub fn deinit(self: *ImportedModel, allocator: Allocator) void {
        for (self.parts) |part| {
            allocator.free(part.name);
            allocator.free(part.vertices);
            allocator.free(part.indices);
        }
        allocator.free(self.parts);
        self.* = undefined;
    }
};

const BufferView = struct {
    buffer: usize,
    byte_offset: usize,
    byte_length: usize,
    byte_stride: ?usize,
};

const Accessor = struct {
    buffer_view: usize,
    byte_offset: usize,
    component_type: u32,
    count: usize,
    type_name: []const u8,
    normalized: bool,
};

fn readIntAt(comptime T: type, bytes: []const u8, offset: usize) T {
    var buffer: [@sizeOf(T)]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + @sizeOf(T)]);
    return std.mem.readInt(T, &buffer, .little);
}

fn writeIntAt(comptime T: type, bytes: []u8, offset: usize, value: T) void {
    var buffer: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buffer, value, .little);
    @memcpy(bytes[offset .. offset + @sizeOf(T)], &buffer);
}

const ParseContext = struct {
    allocator: Allocator,
    temp: Allocator,
    root: std.json.ObjectMap,
    buffers: []const []const u8,
    views: []const BufferView,
    accessors: []const Accessor,
    materials: ?std.json.Array,
    nodes: ?std.json.Array,
    parts: ArrayList(ImportedPart) = .empty,
};

fn asObject(value: Value) ?std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => null,
    };
}

fn asArray(value: Value) ?std.json.Array {
    return switch (value) {
        .array => |array| array,
        else => null,
    };
}

fn asString(value: Value) ?[]const u8 {
    return switch (value) {
        .string => |string| string,
        else => null,
    };
}

fn asIndex(value: Value) ?usize {
    return switch (value) {
        .integer => |integer| if (integer >= 0) @intCast(integer) else null,
        .float => |float| if (float >= 0 and @floor(float) == float) @intFromFloat(float) else null,
        else => null,
    };
}

fn asF32(value: Value) ?f32 {
    return switch (value) {
        .integer => |integer| @floatFromInt(integer),
        .float => |float| @floatCast(float),
        else => null,
    };
}

fn objectArrayField(object: std.json.ObjectMap, name: []const u8) ?std.json.Array {
    const value = object.get(name) orelse return null;
    return asArray(value);
}

fn decodeDataUri(temp: Allocator, uri: []const u8) ![]const u8 {
    if (!std.mem.startsWith(u8, uri, "data:")) return error.UnsupportedExternalBuffer;
    const comma = std.mem.indexOfScalar(u8, uri, ',') orelse return error.InvalidDataUri;
    const header = uri[0..comma];
    if (std.mem.indexOf(u8, header, ";base64") == null) return error.InvalidDataUri;
    const encoded = uri[comma + 1 ..];
    const decoder = std.base64.standard.Decoder;
    const size = decoder.calcSizeForSlice(encoded) catch return error.InvalidDataUri;
    const decoded = try temp.alloc(u8, size);
    decoder.decode(decoded, encoded) catch return error.InvalidDataUri;
    return decoded;
}

fn parseGlb(bytes: []const u8) !struct { json: []const u8, bin: ?[]const u8 } {
    if (bytes.len < 20) return error.CorruptGlb;
    const magic = readIntAt(u32, bytes, 0);
    const version = readIntAt(u32, bytes, 4);
    const length = readIntAt(u32, bytes, 8);
    if (magic != 0x46546C67 or version != 2) return error.InvalidGlbHeader;
    if (length > bytes.len or length < 20) return error.CorruptGlb;
    var cursor: usize = 12;
    var json: ?[]const u8 = null;
    var bin: ?[]const u8 = null;
    while (cursor + 8 <= length) {
        const chunk_length = readIntAt(u32, bytes, cursor);
        const chunk_type = readIntAt(u32, bytes, cursor + 4);
        cursor += 8;
        if (cursor + chunk_length > length) return error.CorruptGlb;
        const chunk = bytes[cursor .. cursor + chunk_length];
        if (chunk_type == 0x4E4F534A) {
            json = chunk;
        } else if (chunk_type == 0x004E4942) {
            bin = chunk;
        }
        cursor += chunk_length;
    }
    return .{ .json = json orelse return error.CorruptGlb, .bin = bin };
}

fn parseContext(temp: Allocator, bytes: []const u8) !struct { root: std.json.ObjectMap, buffers: []const []const u8, views: []const BufferView, accessors: []const Accessor, materials: ?std.json.Array, nodes: ?std.json.Array } {
    var json_bytes: []const u8 = bytes;
    var bin_chunk: ?[]const u8 = null;
    if (bytes.len >= 4 and readIntAt(u32, bytes, 0) == 0x46546C67) {
        const glb = try parseGlb(bytes);
        json_bytes = glb.json;
        bin_chunk = glb.bin;
    }
    const parsed = std.json.parseFromSliceLeaky(Value, temp, json_bytes, .{ .allocate = .alloc_always }) catch return error.InvalidGltf;
    const root = asObject(parsed) orelse return error.InvalidGltf;
    const asset_obj = if (root.get("asset")) |asset| asObject(asset) orelse return error.InvalidGltf else return error.InvalidGltf;
    const version_text = if (asset_obj.get("version")) |v| asString(v) orelse return error.InvalidGltf else return error.InvalidGltf;
    if (!std.mem.startsWith(u8, version_text, "2")) return error.UnsupportedGltfVersion;

    var buffers_list: ArrayList([]const u8) = .empty;
    if (objectArrayField(root, "buffers")) |buffers| {
        for (buffers.items, 0..) |buffer_value, index| {
            const buffer_obj = asObject(buffer_value) orelse return error.InvalidGltf;
            if (buffer_obj.get("uri")) |uri_value| {
                const uri = asString(uri_value) orelse return error.InvalidGltf;
                try buffers_list.append(temp, try decodeDataUri(temp, uri));
            } else if (index == 0 and bin_chunk != null) {
                try buffers_list.append(temp, bin_chunk.?);
            } else {
                return error.UnsupportedExternalBuffer;
            }
        }
    }

    var views_list: ArrayList(BufferView) = .empty;
    if (objectArrayField(root, "bufferViews")) |views| {
        for (views.items) |view_value| {
            const view_obj = asObject(view_value) orelse return error.InvalidGltf;
            const buffer_index = if (view_obj.get("buffer")) |v| asIndex(v) orelse return error.InvalidGltf else return error.InvalidGltf;
            const byte_offset = if (view_obj.get("byteOffset")) |v| asIndex(v) orelse return error.InvalidGltf else 0;
            const byte_length = if (view_obj.get("byteLength")) |v| asIndex(v) orelse return error.InvalidGltf else return error.InvalidGltf;
            const byte_stride = if (view_obj.get("byteStride")) |v| asIndex(v) else null;
            try views_list.append(temp, .{
                .buffer = buffer_index,
                .byte_offset = byte_offset,
                .byte_length = byte_length,
                .byte_stride = byte_stride,
            });
        }
    }

    var accessors_list: ArrayList(Accessor) = .empty;
    if (objectArrayField(root, "accessors")) |accessors| {
        for (accessors.items) |accessor_value| {
            const accessor_obj = asObject(accessor_value) orelse return error.InvalidGltf;
            const buffer_view = if (accessor_obj.get("bufferView")) |v| asIndex(v) orelse return error.InvalidGltf else return error.UnsupportedSparseAccessor;
            const byte_offset = if (accessor_obj.get("byteOffset")) |v| asIndex(v) orelse return error.InvalidGltf else 0;
            const component_type = if (accessor_obj.get("componentType")) |v| asIndex(v) orelse return error.InvalidGltf else return error.InvalidGltf;
            const count = if (accessor_obj.get("count")) |v| asIndex(v) orelse return error.InvalidGltf else return error.InvalidGltf;
            const type_name = if (accessor_obj.get("type")) |v| asString(v) orelse return error.InvalidGltf else return error.InvalidGltf;
            const normalized = if (accessor_obj.get("normalized")) |v| switch (v) {
                .bool => |b| b,
                else => false,
            } else false;
            try accessors_list.append(temp, .{
                .buffer_view = buffer_view,
                .byte_offset = byte_offset,
                .component_type = @intCast(component_type),
                .count = count,
                .type_name = type_name,
                .normalized = normalized,
            });
        }
    }

    const materials = if (root.get("materials")) |v| asArray(v) else null;
    const nodes = if (root.get("nodes")) |v| asArray(v) else null;
    return .{
        .root = root,
        .buffers = try buffers_list.toOwnedSlice(temp),
        .views = try views_list.toOwnedSlice(temp),
        .accessors = try accessors_list.toOwnedSlice(temp),
        .materials = materials,
        .nodes = nodes,
    };
}

fn componentSize(component_type: u32) !usize {
    return switch (component_type) {
        5120, 5121 => 1,
        5122, 5123 => 2,
        5125, 5126 => 4,
        else => error.UnsupportedComponentType,
    };
}

fn componentCount(type_name: []const u8) !usize {
    if (std.mem.eql(u8, type_name, "SCALAR")) return 1;
    if (std.mem.eql(u8, type_name, "VEC2")) return 2;
    if (std.mem.eql(u8, type_name, "VEC3")) return 3;
    if (std.mem.eql(u8, type_name, "VEC4")) return 4;
    if (std.mem.eql(u8, type_name, "MAT4")) return 16;
    return error.UnsupportedAccessorType;
}

fn accessorInfo(ctx: *const ParseContext, accessor_index: usize) !Accessor {
    if (accessor_index >= ctx.accessors.len) return error.InvalidAccessorIndex;
    const accessor = ctx.accessors[accessor_index];
    if (accessor.buffer_view >= ctx.views.len) return error.InvalidBufferViewIndex;
    const view = ctx.views[accessor.buffer_view];
    if (view.buffer >= ctx.buffers.len) return error.InvalidBufferIndex;
    if (view.byte_offset + view.byte_length > ctx.buffers[view.buffer].len) return error.CorruptGltfBuffer;
    return accessor;
}

fn accessorFloat(ctx: *const ParseContext, accessor_index: usize, element: usize, component: usize) !f32 {
    const accessor = try accessorInfo(ctx, accessor_index);
    if (element >= accessor.count) return error.AccessorOutOfRange;
    const components = try componentCount(accessor.type_name);
    if (component >= components) return error.AccessorOutOfRange;
    const csize = try componentSize(accessor.component_type);
    const view = ctx.views[accessor.buffer_view];
    const stride = view.byte_stride orelse csize * components;
    const offset = view.byte_offset + accessor.byte_offset + element * stride + component * csize;
    const bytes = ctx.buffers[view.buffer];
    if (offset + csize > bytes.len) return error.CorruptGltfBuffer;
    const raw: f32 = switch (accessor.component_type) {
        5120 => @floatFromInt(@as(i8, @bitCast(bytes[offset]))),
        5121 => @floatFromInt(bytes[offset]),
        5122 => blk: {
            var buffer: [2]u8 = undefined;
            @memcpy(&buffer, bytes[offset .. offset + 2]);
            break :blk @floatFromInt(@as(i16, @bitCast(std.mem.readInt(u16, &buffer, .little))));
        },
        5123 => blk: {
            var buffer: [2]u8 = undefined;
            @memcpy(&buffer, bytes[offset .. offset + 2]);
            break :blk @floatFromInt(std.mem.readInt(u16, &buffer, .little));
        },
        5125 => blk: {
            var buffer: [4]u8 = undefined;
            @memcpy(&buffer, bytes[offset .. offset + 4]);
            break :blk @floatFromInt(std.mem.readInt(u32, &buffer, .little));
        },
        5126 => blk: {
            var buffer: [4]u8 = undefined;
            @memcpy(&buffer, bytes[offset .. offset + 4]);
            break :blk @bitCast(std.mem.readInt(u32, &buffer, .little));
        },
        else => return error.UnsupportedComponentType,
    };
    if (!accessor.normalized) return raw;
    return switch (accessor.component_type) {
        5120 => @max(raw / 127.0, -1.0),
        5121 => raw / 255.0,
        5122 => @max(raw / 32767.0, -1.0),
        5123 => raw / 65535.0,
        else => raw,
    };
}

fn accessorIndexValue(ctx: *const ParseContext, accessor_index: usize, element: usize) !u32 {
    const accessor = try accessorInfo(ctx, accessor_index);
    if (element >= accessor.count) return error.AccessorOutOfRange;
    if (!std.mem.eql(u8, accessor.type_name, "SCALAR")) return error.InvalidIndexAccessor;
    const csize = try componentSize(accessor.component_type);
    const view = ctx.views[accessor.buffer_view];
    const stride = view.byte_stride orelse csize;
    const offset = view.byte_offset + accessor.byte_offset + element * stride;
    const bytes = ctx.buffers[view.buffer];
    if (offset + csize > bytes.len) return error.CorruptGltfBuffer;
    return switch (accessor.component_type) {
        5121 => bytes[offset],
        5123 => blk: {
            var buffer: [2]u8 = undefined;
            @memcpy(&buffer, bytes[offset .. offset + 2]);
            break :blk std.mem.readInt(u16, &buffer, .little);
        },
        5125 => blk: {
            var buffer: [4]u8 = undefined;
            @memcpy(&buffer, bytes[offset .. offset + 4]);
            break :blk std.mem.readInt(u32, &buffer, .little);
        },
        else => error.UnsupportedIndexComponentType,
    };
}

fn asVec3(value: Value, default: [3]f32) [3]f32 {
    const array = asArray(value) orelse return default;
    if (array.items.len < 3) return default;
    return .{
        asF32(array.items[0]) orelse default[0],
        asF32(array.items[1]) orelse default[1],
        asF32(array.items[2]) orelse default[2],
    };
}

fn nodeLocalMatrix(node: std.json.ObjectMap) math.Mat4 {
    if (node.get("matrix")) |matrix_value| {
        if (asArray(matrix_value)) |array| {
            if (array.items.len >= 16) {
                var matrix: math.Mat4 = undefined;
                for (0..16) |i| matrix[i] = asF32(array.items[i]) orelse if (i % 5 == 0) 1 else 0;
                return matrix;
            }
        }
    }
    const translation = if (node.get("translation")) |v| asVec3(v, .{ 0, 0, 0 }) else [3]f32{ 0, 0, 0 };
    const scale = if (node.get("scale")) |v| asVec3(v, .{ 1, 1, 1 }) else [3]f32{ 1, 1, 1 };
    var rotation = math.Quat{};
    if (node.get("rotation")) |v| {
        if (asArray(v)) |array| {
            if (array.items.len >= 4) {
                rotation = .{
                    .x = asF32(array.items[0]) orelse 0,
                    .y = asF32(array.items[1]) orelse 0,
                    .z = asF32(array.items[2]) orelse 0,
                    .w = asF32(array.items[3]) orelse 1,
                };
            }
        }
    }
    const t = math.translation(translation[0], translation[1], translation[2]);
    const r = rotation.toMat4();
    const s = math.scaling(scale[0], scale[1], scale[2]);
    return math.multiply(t, math.multiply(r, s));
}

const Vec3 = [3]f32;

fn sub3(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn cross3(a: Vec3, b: Vec3) Vec3 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

fn normalize3(a: Vec3, fallback: Vec3) Vec3 {
    const length = @sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]);
    if (!(length > 0.000001) or !std.math.isFinite(length)) return fallback;
    return .{ a[0] / length, a[1] / length, a[2] / length };
}

fn transformNormal(matrix: math.Mat4, normal: Vec3) Vec3 {
    const c0 = Vec3{ matrix[0], matrix[1], matrix[2] };
    const c1 = Vec3{ matrix[4], matrix[5], matrix[6] };
    const c2 = Vec3{ matrix[8], matrix[9], matrix[10] };
    const r0 = cross3(c1, c2);
    const r1 = cross3(c2, c0);
    const r2 = cross3(c0, c1);
    return normalize3(.{
        r0[0] * normal[0] + r1[0] * normal[1] + r2[0] * normal[2],
        r0[1] * normal[0] + r1[1] * normal[1] + r2[1] * normal[2],
        r0[2] * normal[0] + r1[2] * normal[1] + r2[2] * normal[2],
    }, .{ 0, 1, 0 });
}

fn materialColor(ctx: *const ParseContext, material_index: ?usize) Color {
    const index = material_index orelse return types.white;
    const materials = ctx.materials orelse return types.white;
    if (index >= materials.items.len) return types.white;
    const material_obj = asObject(materials.items[index]) orelse return types.white;
    const pbr = if (material_obj.get("pbrMetallicRoughness")) |v| asObject(v) else null;
    const factor_value = if (pbr) |p| p.get("baseColorFactor") else null;
    if (factor_value) |value| {
        if (asArray(value)) |array| {
            if (array.items.len >= 4) {
                return .{
                    .r = asF32(array.items[0]) orelse 1,
                    .g = asF32(array.items[1]) orelse 1,
                    .b = asF32(array.items[2]) orelse 1,
                    .a = asF32(array.items[3]) orelse 1,
                };
            }
        }
    }
    return types.white;
}

fn emitPrimitive(ctx: *ParseContext, mesh_obj: std.json.ObjectMap, mesh_index: usize, primitive: std.json.ObjectMap, primitive_index: usize, world: math.Mat4, node_name: ?[]const u8) !void {
    const mode = if (primitive.get("mode")) |v| asIndex(v) orelse 4 else 4;
    if (mode != 4) return error.UnsupportedPrimitiveMode;
    const attributes = if (primitive.get("attributes")) |v| asObject(v) orelse return error.InvalidGltf else return error.InvalidGltf;
    const position_accessor_index = if (attributes.get("POSITION")) |v| asIndex(v) orelse return error.InvalidGltf else return error.MissingPositions;
    const position_info = try accessorInfo(ctx, position_accessor_index);
    if (!std.mem.eql(u8, position_info.type_name, "VEC3")) return error.InvalidPositionAccessor;
    const normal_accessor: ?usize = if (attributes.get("NORMAL")) |v| asIndex(v) else null;
    const uv_accessor: ?usize = if (attributes.get("TEXCOORD_0")) |v| asIndex(v) else null;
    const color_accessor: ?usize = if (attributes.get("COLOR_0")) |v| asIndex(v) else null;
    const material_index: ?usize = if (primitive.get("material")) |v| asIndex(v) else null;
    const base_color = materialColor(ctx, material_index);

    const vertex_count = position_info.count;
    const vertices = try ctx.allocator.alloc(Vertex, vertex_count);
    errdefer ctx.allocator.free(vertices);
    for (0..vertex_count) |i| {
        const p = Vec3{
            try accessorFloat(ctx, position_accessor_index, i, 0),
            try accessorFloat(ctx, position_accessor_index, i, 1),
            try accessorFloat(ctx, position_accessor_index, i, 2),
        };
        const position = math.transformPoint(world, p);
        var normal = Vec3{ 0, 1, 0 };
        if (normal_accessor) |accessor| {
            const n = Vec3{
                try accessorFloat(ctx, accessor, i, 0),
                try accessorFloat(ctx, accessor, i, 1),
                try accessorFloat(ctx, accessor, i, 2),
            };
            normal = transformNormal(world, n);
        }
        var uv = [2]f32{ 0, 0 };
        if (uv_accessor) |accessor| {
            uv = .{ try accessorFloat(ctx, accessor, i, 0), try accessorFloat(ctx, accessor, i, 1) };
        }
        var color = base_color;
        if (color_accessor) |accessor| {
            color.r *= try accessorFloat(ctx, accessor, i, 0);
            color.g *= try accessorFloat(ctx, accessor, i, 1);
            color.b *= try accessorFloat(ctx, accessor, i, 2);
            if ((try componentCount(ctx.accessors[accessor].type_name)) >= 4) {
                color.a *= try accessorFloat(ctx, accessor, i, 3);
            }
        }
        vertices[i] = .{
            .position = position,
            .normal = normal,
            .uv = uv,
            .color = .{
                .r = std.math.clamp(color.r, 0, 1),
                .g = std.math.clamp(color.g, 0, 1),
                .b = std.math.clamp(color.b, 0, 1),
                .a = std.math.clamp(color.a, 0, 1),
            },
        };
    }

    var indices_list: ArrayList(u32) = .empty;
    errdefer indices_list.deinit(ctx.allocator);
    if (primitive.get("indices")) |index_value| {
        const index_accessor = asIndex(index_value) orelse return error.InvalidGltf;
        const index_count = (try accessorInfo(ctx, index_accessor)).count;
        try indices_list.ensureTotalCapacity(ctx.allocator, index_count);
        for (0..index_count) |i| {
            const index = try accessorIndexValue(ctx, index_accessor, i);
            if (index >= vertex_count) return error.IndexOutOfRange;
            try indices_list.append(ctx.allocator, index);
        }
    } else {
        try indices_list.ensureTotalCapacity(ctx.allocator, vertex_count);
        for (0..vertex_count) |i| try indices_list.append(ctx.allocator, @intCast(i));
    }
    if (indices_list.items.len % 3 != 0) return error.InvalidTriangleCount;

    if (normal_accessor == null) {
        var accum = try ctx.temp.alloc(Vec3, vertex_count);
        @memset(accum, .{ 0, 0, 0 });
        var tri: usize = 0;
        while (tri + 2 < indices_list.items.len) : (tri += 3) {
            const ia = indices_list.items[tri];
            const ib = indices_list.items[tri + 1];
            const ic = indices_list.items[tri + 2];
            const face = cross3(sub3(vertices[ib].position, vertices[ia].position), sub3(vertices[ic].position, vertices[ia].position));
            for ([_]u32{ ia, ib, ic }) |index| {
                accum[index][0] += face[0];
                accum[index][1] += face[1];
                accum[index][2] += face[2];
            }
        }
        for (vertices, accum) |*vertex, normal| vertex.normal = normalize3(normal, .{ 0, 1, 0 });
    }

    const base_name: []const u8 = if (node_name) |n| n else if (mesh_obj.get("name")) |v| asString(v) orelse "mesh" else "mesh";
    const primitive_count: usize = if (mesh_obj.get("primitives")) |prims_value| (if (asArray(prims_value)) |prims| prims.items.len else 1) else 1;
    const part_name = if (primitive_count <= 1)
        try ctx.allocator.dupe(u8, base_name)
    else
        try std.fmt.allocPrint(ctx.allocator, "{s}/mesh{d}/primitive{d}", .{ base_name, mesh_index, primitive_index });
    errdefer ctx.allocator.free(part_name);
    try ctx.parts.append(ctx.allocator, .{
        .name = part_name,
        .vertices = vertices,
        .indices = try indices_list.toOwnedSlice(ctx.allocator),
    });
}

fn emitMesh(ctx: *ParseContext, mesh_index: usize, world: math.Mat4, node_name: ?[]const u8, depth: usize) !void {
    if (depth > 64) return error.NodeDepthExceeded;
    const meshes = objectArrayField(ctx.root, "meshes") orelse return;
    if (mesh_index >= meshes.items.len) return error.InvalidMeshIndex;
    const mesh_obj = asObject(meshes.items[mesh_index]) orelse return error.InvalidGltf;
    const primitives = if (mesh_obj.get("primitives")) |v| asArray(v) orelse return error.InvalidGltf else return error.InvalidGltf;
    for (primitives.items, 0..) |primitive_value, primitive_index| {
        const primitive = asObject(primitive_value) orelse return error.InvalidGltf;
        try emitPrimitive(ctx, mesh_obj, mesh_index, primitive, primitive_index, world, node_name);
    }
}

fn emitNode(ctx: *ParseContext, node_index: usize, parent_world: math.Mat4, depth: usize) !void {
    if (depth > 64) return error.NodeDepthExceeded;
    const nodes = ctx.nodes orelse return error.InvalidNodeIndex;
    if (node_index >= nodes.items.len) return error.InvalidNodeIndex;
    const node_obj = asObject(nodes.items[node_index]) orelse return error.InvalidGltf;
    const local = nodeLocalMatrix(node_obj);
    const world = math.multiply(parent_world, local);
    const node_name = if (node_obj.get("name")) |v| asString(v) else null;
    if (node_obj.get("mesh")) |mesh_value| {
        if (asIndex(mesh_value)) |mesh_index| try emitMesh(ctx, mesh_index, world, node_name, depth);
    }
    if (node_obj.get("children")) |children_value| {
        if (asArray(children_value)) |children| {
            for (children.items) |child| {
                const child_index = asIndex(child) orelse return error.InvalidNodeIndex;
                try emitNode(ctx, child_index, world, depth + 1);
            }
        }
    }
}

pub fn parse(allocator: Allocator, bytes: []const u8) !ImportedModel {
    var temp_arena = std.heap.ArenaAllocator.init(allocator);
    defer temp_arena.deinit();
    const temp = temp_arena.allocator();
    const parsed = try parseContext(temp, bytes);
    var ctx = ParseContext{
        .allocator = allocator,
        .temp = temp,
        .root = parsed.root,
        .buffers = parsed.buffers,
        .views = parsed.views,
        .accessors = parsed.accessors,
        .materials = parsed.materials,
        .nodes = parsed.nodes,
    };
    errdefer {
        for (ctx.parts.items) |part| {
            allocator.free(part.name);
            allocator.free(part.vertices);
            allocator.free(part.indices);
        }
        ctx.parts.deinit(allocator);
    }
    const identity = math.identity;
    var emitted_any = false;
    if (objectArrayField(ctx.root, "scenes")) |scenes| {
        if (scenes.items.len > 0) {
            const scene_obj = asObject(scenes.items[0]) orelse return error.InvalidGltf;
            if (scene_obj.get("nodes")) |roots_value| {
                if (asArray(roots_value)) |roots| {
                    for (roots.items) |root_value| {
                        const root_index = asIndex(root_value) orelse return error.InvalidNodeIndex;
                        try emitNode(&ctx, root_index, identity, 0);
                        emitted_any = true;
                    }
                }
            }
        }
    }
    if (!emitted_any) {
        if (ctx.nodes) |nodes| {
            const parent_marked = try temp.alloc(bool, nodes.items.len);
            @memset(parent_marked, false);
            for (nodes.items) |node_value| {
                const node_obj = asObject(node_value) orelse continue;
                if (node_obj.get("children")) |children_value| {
                    if (asArray(children_value)) |children| {
                        for (children.items) |child| {
                            if (asIndex(child)) |child_index| {
                                if (child_index < parent_marked.len) parent_marked[child_index] = true;
                            }
                        }
                    }
                }
            }
            for (0..nodes.items.len) |node_index| {
                if (!parent_marked[node_index]) {
                    try emitNode(&ctx, node_index, identity, 0);
                    emitted_any = true;
                }
            }
        }
    }
    if (!emitted_any) {
        if (objectArrayField(ctx.root, "meshes")) |meshes| {
            for (0..meshes.items.len) |mesh_index| try emitMesh(&ctx, mesh_index, identity, null, 0);
        }
    }
    if (ctx.parts.items.len == 0) return error.NoMeshPrimitives;
    return .{ .parts = try ctx.parts.toOwnedSlice(allocator) };
}

const testing = std.testing;

fn base64(allocator: Allocator, bytes: []const u8) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    const dest = try allocator.alloc(u8, encoder.calcSize(bytes.len));
    _ = encoder.encode(dest, bytes);
    return dest;
}

test "gltf parses embedded triangle, node transform, and material colour" {
    // Triangle positions (3 vec3), indices (3 u16).
    const positions = [_]f32{ 0, 0, 0, 1, 0, 0, 0, 1, 0 };
    const indices = [_]u16{ 0, 1, 2 };
    var binary: ArrayList(u8) = .empty;
    defer binary.deinit(testing.allocator);
    for (positions) |value| {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, @bitCast(value), .little);
        try binary.appendSlice(testing.allocator, &buffer);
    }
    const index_offset = binary.items.len;
    for (indices) |value| {
        var buffer: [2]u8 = undefined;
        std.mem.writeInt(u16, &buffer, value, .little);
        try binary.appendSlice(testing.allocator, &buffer);
    }
    const encoded = try base64(testing.allocator, binary.items);
    defer testing.allocator.free(encoded);
    const json = try std.fmt.allocPrint(testing.allocator,
        \\{{"asset":{{"version":"2.0"}},"buffers":[{{"byteLength":{d},"uri":"data:application/octet-stream;base64,{s}"}}],
        \\"bufferViews":[{{"buffer":0,"byteOffset":0,"byteLength":36}},{{"buffer":0,"byteOffset":{d},"byteLength":6}}],
        \\"accessors":[{{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}},{{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}}],
        \\"materials":[{{"pbrMetallicRoughness":{{"baseColorFactor":[0.5,0.75,1.0,1.0]}}}}],
        \\"meshes":[{{"name":"tri","primitives":[{{"attributes":{{"POSITION":0}},"indices":1,"material":0}}]}}],
        \\"nodes":[{{"name":"node","mesh":0,"translation":[10,0,0],"scale":[2,2,2]}}],"scenes":[{{"nodes":[0]}}]}}
    , .{ binary.items.len, encoded, index_offset });
    defer testing.allocator.free(json);
    var model = try parse(testing.allocator, json);
    defer model.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), model.parts.len);
    try testing.expectEqualStrings("node", model.parts[0].name);
    try testing.expectEqual(@as(usize, 3), model.parts[0].vertices.len);
    try testing.expectEqual(@as(usize, 3), model.parts[0].indices.len);
    try testing.expectApproxEqAbs(@as(f32, 10), model.parts[0].vertices[0].position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 12), model.parts[0].vertices[1].position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), model.parts[0].vertices[0].color.r, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.75), model.parts[0].vertices[0].color.g, 0.001);
    const normal = model.parts[0].vertices[0].normal;
    try testing.expectApproxEqAbs(@as(f32, 1), normal[2], 0.001);
}

test "glb parses binary chunk and rejects malformed headers" {
    const positions = [_]f32{ 0, 0, 0, 1, 0, 0, 0, 1, 0 };
    var binary: ArrayList(u8) = .empty;
    defer binary.deinit(testing.allocator);
    for (positions) |value| {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, @bitCast(value), .little);
        try binary.appendSlice(testing.allocator, &buffer);
    }
    const json_text =
        \\{"asset":{"version":"2.0"},"buffers":[{"byteLength":36}],"bufferViews":[{"buffer":0,"byteLength":36}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}],"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}]}
    ;
    const json_len = (json_text.len + 3) & ~@as(usize, 3);
    const bin_len = (binary.items.len + 3) & ~@as(usize, 3);
    const total = 12 + 8 + json_len + 8 + bin_len;
    var glb: ArrayList(u8) = .empty;
    defer glb.deinit(testing.allocator);
    try glb.resize(testing.allocator, total);
    @memset(glb.items, 0);
    writeIntAt(u32, glb.items, 0, 0x46546C67);
    writeIntAt(u32, glb.items, 4, 2);
    writeIntAt(u32, glb.items, 8, @intCast(total));
    writeIntAt(u32, glb.items, 12, @intCast(json_len));
    writeIntAt(u32, glb.items, 16, 0x4E4F534A);
    @memcpy(glb.items[20 .. 20 + json_text.len], json_text);
    const bin_header = 20 + json_len;
    writeIntAt(u32, glb.items, bin_header, @intCast(bin_len));
    writeIntAt(u32, glb.items, bin_header + 4, 0x004E4942);
    @memcpy(glb.items[bin_header + 8 .. bin_header + 8 + binary.items.len], binary.items);

    var model = try parse(testing.allocator, glb.items);
    defer model.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), model.parts.len);
    try testing.expectEqual(@as(usize, 3), model.parts[0].vertices.len);
    try testing.expectEqual(@as(usize, 3), model.parts[0].indices.len);
    try testing.expectError(error.CorruptGlb, parse(testing.allocator, glb.items[0..16]));
    try testing.expectError(error.InvalidGltf, parse(testing.allocator, "{}"));
}
