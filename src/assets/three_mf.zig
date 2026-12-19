//! 3MF baked-model importer for the format written by rm-stacker and sdf-modeller.
//!
//! Reads the 3D Manufacturing Format ZIP container, extracts the model XML part, and converts
//! its meshes into Loomis `MeshData` parts. Handles stored and deflated ZIP entries, the shared
//! `m:colorgroup` palette layout, per-triangle/per-corner colour indices, multiple objects,
//! model units, and the print Z-up orientation -> engine Y-up conversion.
//!
//! Not yet handled: 3MF production/beam extensions, non-colour materials, component/assembly
//! transforms, and ZIP64. Those are outside what the two modellers emit today.

const std = @import("std");
const types = @import("../render/types.zig");
const mesh_mod = @import("../render/mesh.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;
const Color = types.Color;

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

fn readU16(bytes: []const u8, offset: usize) !u16 {
    if (offset + 2 > bytes.len) return error.CorruptZip;
    var buffer: [2]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 2]);
    return std.mem.readInt(u16, &buffer, .little);
}

fn readU32(bytes: []const u8, offset: usize) !u32 {
    if (offset + 4 > bytes.len) return error.CorruptZip;
    var buffer: [4]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 4]);
    return std.mem.readInt(u32, &buffer, .little);
}

const ZipEntry = struct {
    name: []const u8,
    method: u16,
    compressed_size: u32,
    uncompressed_size: u32,
    local_header_offset: u32,
};

fn findZipEntry(bytes: []const u8, wanted_suffix: []const u8) !?ZipEntry {
    const eocd_sig = [_]u8{ 'P', 'K', 5, 6 };
    var search_end = bytes.len;
    var eocd_pos: ?usize = null;
    while (search_end > 4) {
        const pos = std.mem.findLast(u8, bytes[0..search_end], &eocd_sig) orelse break;
        if (pos + 22 <= bytes.len) {
            eocd_pos = pos;
            break;
        }
        if (pos == 0) break;
        search_end = pos;
    }
    const eocd = eocd_pos orelse return error.ZipNoEndRecord;
    const entry_count = try readU16(bytes, eocd + 10);
    const directory_offset = try readU32(bytes, eocd + 16);
    var cursor: usize = directory_offset;
    var found: ?ZipEntry = null;
    for (0..entry_count) |_| {
        if (try readU32(bytes, cursor) != 0x02014b50) return error.CorruptZip;
        const method = try readU16(bytes, cursor + 10);
        const compressed_size = try readU32(bytes, cursor + 20);
        const uncompressed_size = try readU32(bytes, cursor + 24);
        const name_length = try readU16(bytes, cursor + 28);
        const extra_length = try readU16(bytes, cursor + 30);
        const comment_length = try readU16(bytes, cursor + 32);
        const local_offset = try readU32(bytes, cursor + 42);
        if (cursor + 46 + name_length > bytes.len) return error.CorruptZip;
        const name = bytes[cursor + 46 .. cursor + 46 + name_length];
        if (std.mem.endsWith(u8, name, wanted_suffix)) {
            found = .{
                .name = name,
                .method = method,
                .compressed_size = compressed_size,
                .uncompressed_size = uncompressed_size,
                .local_header_offset = local_offset,
            };
            break;
        }
        cursor += 46 + name_length + extra_length + comment_length;
    }
    return found;
}

fn extractEntry(allocator: Allocator, archive: []const u8, entry: ZipEntry) ![]u8 {
    if (try readU32(archive, entry.local_header_offset) != 0x04034b50) return error.CorruptZip;
    const name_length = try readU16(archive, entry.local_header_offset + 26);
    const extra_length = try readU16(archive, entry.local_header_offset + 28);
    const data_start = entry.local_header_offset + 30 + name_length + extra_length;
    const data_end = data_start + entry.compressed_size;
    if (data_end > archive.len) return error.CorruptZip;
    const compressed = archive[data_start..data_end];

    if (entry.method == 0) return allocator.dupe(u8, compressed);
    if (entry.method != 8) return error.UnsupportedZipCompression;

    var input = std.Io.Reader.fixed(compressed);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decompress = std.compress.flate.Decompress.init(&input, .raw, &window);
    return decompress.reader.readAllocAll(allocator, entry.uncompressed_size) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.CorruptZip,
    };
}

const Tag = struct {
    name: []const u8,
    attributes: []const u8,
    closing: bool,
    self_closing: bool,
};

fn isTagNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == ':' or c == '_' or c == '-' or c == '.';
}

fn nextTag(xml: []const u8, cursor: *usize) ?Tag {
    while (cursor.* < xml.len) {
        const open = std.mem.indexOfScalarPos(u8, xml, cursor.*, '<') orelse return null;
        if (std.mem.startsWith(u8, xml[open..], "<!--")) {
            const end = std.mem.indexOfPos(u8, xml, open + 4, "-->") orelse return null;
            cursor.* = end + 3;
            continue;
        }
        if (std.mem.startsWith(u8, xml[open..], "<?")) {
            const end = std.mem.indexOfPos(u8, xml, open + 2, "?>") orelse return null;
            cursor.* = end + 2;
            continue;
        }
        if (std.mem.startsWith(u8, xml[open..], "<![CDATA[")) {
            const end = std.mem.indexOfPos(u8, xml, open + 9, "]]>") orelse return null;
            cursor.* = end + 3;
            continue;
        }
        if (std.mem.startsWith(u8, xml[open..], "<!")) {
            const end = std.mem.indexOfScalarPos(u8, xml, open + 2, '>') orelse return null;
            cursor.* = end + 1;
            continue;
        }
        const close = std.mem.indexOfScalarPos(u8, xml, open + 1, '>') orelse return null;
        cursor.* = close + 1;
        var index = open + 1;
        const closing = index < xml.len and xml[index] == '/';
        if (closing) index += 1;
        const name_start = index;
        while (index < close and isTagNameChar(xml[index])) index += 1;
        const name = xml[name_start..index];
        if (name.len == 0) continue;
        const attrs_start = index;
        const attributes_raw = std.mem.trim(u8, xml[attrs_start..close], " \t\r\n");
        const self_closing = attributes_raw.len > 0 and attributes_raw[attributes_raw.len - 1] == '/';
        const attributes = if (self_closing) std.mem.trimEnd(u8, attributes_raw[0 .. attributes_raw.len - 1], " \t\r\n") else attributes_raw;
        return .{ .name = name, .attributes = attributes, .closing = closing, .self_closing = self_closing };
    }
    return null;
}

fn attribute(attributes: []const u8, wanted: []const u8) ?[]const u8 {
    var index: usize = 0;
    while (index < attributes.len) {
        while (index < attributes.len and std.ascii.isWhitespace(attributes[index])) index += 1;
        const name_start = index;
        while (index < attributes.len and attributes[index] != '=' and !std.ascii.isWhitespace(attributes[index])) index += 1;
        const name = attributes[name_start..index];
        while (index < attributes.len and std.ascii.isWhitespace(attributes[index])) index += 1;
        if (index >= attributes.len or attributes[index] != '=') return null;
        index += 1;
        while (index < attributes.len and std.ascii.isWhitespace(attributes[index])) index += 1;
        if (index >= attributes.len or (attributes[index] != '"' and attributes[index] != '\'')) return null;
        const quote = attributes[index];
        index += 1;
        const value_start = index;
        while (index < attributes.len and attributes[index] != quote) index += 1;
        const value = attributes[value_start..index];
        if (index < attributes.len) index += 1;
        if (std.mem.eql(u8, name, wanted)) return value;
    }
    return null;
}

fn unitScale(unit: []const u8) f32 {
    if (std.mem.eql(u8, unit, "micron")) return 0.000001;
    if (std.mem.eql(u8, unit, "centimeter")) return 0.01;
    if (std.mem.eql(u8, unit, "inch")) return 0.0254;
    if (std.mem.eql(u8, unit, "foot")) return 0.3048;
    if (std.mem.eql(u8, unit, "meter")) return 1.0;
    return 0.001; // 3MF default and the unit both tools write.
}

fn convertPosition(x: f32, y: f32, z: f32, scale: f32) [3]f32 {
    return .{ x * scale, z * scale, -y * scale };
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

fn parseColor(text: []const u8) !Color {
    const hex = if (text.len > 0 and text[0] == '#') text[1..] else text;
    if (hex.len != 6 and hex.len != 8) return error.Invalid3mfColor;
    const r = std.fmt.parseInt(u8, hex[0..2], 16) catch return error.Invalid3mfColor;
    const g = std.fmt.parseInt(u8, hex[2..4], 16) catch return error.Invalid3mfColor;
    const b = std.fmt.parseInt(u8, hex[4..6], 16) catch return error.Invalid3mfColor;
    const a: u8 = if (hex.len == 8) (std.fmt.parseInt(u8, hex[6..8], 16) catch return error.Invalid3mfColor) else 255;
    return .{ .r = @as(f32, @floatFromInt(r)) / 255.0, .g = @as(f32, @floatFromInt(g)) / 255.0, .b = @as(f32, @floatFromInt(b)) / 255.0, .a = @as(f32, @floatFromInt(a)) / 255.0 };
}

const PendingPart = struct {
    name: []const u8,
    source_vertices: ArrayList([3]f32) = .empty,
    vertices: ArrayList(Vertex) = .empty,
    indices: ArrayList(u32) = .empty,
    default_color: Color = types.white,
};

fn parseModelXml(allocator: Allocator, xml: []const u8) !ImportedModel {
    var palette: ArrayList(Color) = .empty;
    defer palette.deinit(allocator);
    var parts: ArrayList(ImportedPart) = .empty;
    errdefer {
        for (parts.items) |part| {
            allocator.free(part.name);
            allocator.free(part.vertices);
            allocator.free(part.indices);
        }
        parts.deinit(allocator);
    }
    var pending: ?PendingPart = null;
    defer if (pending) |*part| {
        allocator.free(part.name);
        part.source_vertices.deinit(allocator);
        part.vertices.deinit(allocator);
        part.indices.deinit(allocator);
    };

    var scale: f32 = 0.001;
    var cursor: usize = 0;
    var in_color_group = false;
    while (nextTag(xml, &cursor)) |tag| {
        if (std.mem.eql(u8, tag.name, "model") and !tag.closing) {
            scale = unitScale(attribute(tag.attributes, "unit") orelse "millimeter");
        } else if (std.mem.eql(u8, tag.name, "m:colorgroup") or std.mem.endsWith(u8, tag.name, ":colorgroup")) {
            in_color_group = !tag.closing;
        } else if (in_color_group and (std.mem.eql(u8, tag.name, "m:color") or std.mem.endsWith(u8, tag.name, ":color")) and !tag.closing) {
            const text = attribute(tag.attributes, "color") orelse return error.Invalid3mfColor;
            try palette.append(allocator, try parseColor(text));
        } else if (std.mem.eql(u8, tag.name, "object")) {
            if (tag.closing) {
                if (pending) |*part| {
                    const name = part.name;
                    const vertices = try part.vertices.toOwnedSlice(allocator);
                    const indices = try part.indices.toOwnedSlice(allocator);
                    part.source_vertices.deinit(allocator);
                    parts.append(allocator, .{ .name = name, .vertices = vertices, .indices = indices }) catch |err| {
                        allocator.free(name);
                        allocator.free(vertices);
                        allocator.free(indices);
                        return err;
                    };
                    pending = null;
                }
            } else if (!tag.self_closing) {
                const id_text = attribute(tag.attributes, "id") orelse "0";
                const id = std.fmt.parseInt(u32, id_text, 10) catch 0;
                const pindex = if (attribute(tag.attributes, "pindex")) |text| std.fmt.parseInt(u32, text, 10) catch 0 else 0;
                const default_color = if (pindex < palette.items.len) palette.items[pindex] else types.white;
                const name = try std.fmt.allocPrint(allocator, "object_{d}", .{id});
                pending = .{ .name = name, .default_color = default_color };
            }
        } else if (pending != null and std.mem.eql(u8, tag.name, "vertex") and !tag.closing) {
            const x = std.fmt.parseFloat(f32, attribute(tag.attributes, "x") orelse return error.Invalid3mfVertex) catch return error.Invalid3mfVertex;
            const y = std.fmt.parseFloat(f32, attribute(tag.attributes, "y") orelse return error.Invalid3mfVertex) catch return error.Invalid3mfVertex;
            const z = std.fmt.parseFloat(f32, attribute(tag.attributes, "z") orelse return error.Invalid3mfVertex) catch return error.Invalid3mfVertex;
            try pending.?.source_vertices.append(allocator, convertPosition(x, y, z, scale));
        } else if (pending != null and std.mem.eql(u8, tag.name, "triangle") and !tag.closing) {
            const part = &pending.?;
            const index1 = std.fmt.parseInt(u32, attribute(tag.attributes, "v1") orelse return error.Invalid3mfTriangle, 10) catch return error.Invalid3mfTriangle;
            const index2 = std.fmt.parseInt(u32, attribute(tag.attributes, "v2") orelse return error.Invalid3mfTriangle, 10) catch return error.Invalid3mfTriangle;
            const index3 = std.fmt.parseInt(u32, attribute(tag.attributes, "v3") orelse return error.Invalid3mfTriangle, 10) catch return error.Invalid3mfTriangle;
            if (index1 >= part.source_vertices.items.len or index2 >= part.source_vertices.items.len or index3 >= part.source_vertices.items.len) return error.Invalid3mfTriangle;
            const positions = [3][3]f32{ part.source_vertices.items[index1], part.source_vertices.items[index2], part.source_vertices.items[index3] };
            const normal = normalize(cross(subtract(positions[1], positions[0]), subtract(positions[2], positions[0])));
            const p1_text = attribute(tag.attributes, "p1");
            const p2_text = attribute(tag.attributes, "p2");
            const p3_text = attribute(tag.attributes, "p3");
            var colors = [3]Color{ part.default_color, part.default_color, part.default_color };
            if (p1_text != null and p2_text == null and p3_text == null) {
                // rm-stacker writes one colour per face as p1; apply it to the whole triangle.
                const index = std.fmt.parseInt(u32, p1_text.?, 10) catch std.math.maxInt(u32);
                const color = if (index < palette.items.len) palette.items[index] else part.default_color;
                colors = .{ color, color, color };
            } else {
                const texts = [3]?[]const u8{ p1_text, p2_text, p3_text };
                for (texts, 0..) |text, corner| {
                    if (text) |index_text| {
                        const index = std.fmt.parseInt(u32, index_text, 10) catch continue;
                        if (index < palette.items.len) colors[corner] = palette.items[index];
                    }
                }
            }
            for (positions, colors) |position, color| {
                try part.vertices.append(allocator, .{
                    .position = position,
                    .normal = normal,
                    .uv = .{ 0, 0 },
                    .color = color,
                });
                try part.indices.append(allocator, @intCast(part.vertices.items.len - 1));
            }
        }
    }

    if (pending != null) return error.Corrupt3mfModel;
    if (parts.items.len == 0) return error.ThreeMfHasNoMeshes;
    // Free the temporary source buffers for any parts already finalized (done at finalize);
    // the pending defer covers the in-progress part on error.
    const owned_parts = try parts.toOwnedSlice(allocator);
    return .{ .parts = owned_parts };
}

pub fn parse(allocator: Allocator, archive: []const u8) !ImportedModel {
    const entry = (try findZipEntry(archive, ".model")) orelse return error.Missing3mfModelPart;
    const xml = try extractEntry(allocator, archive, entry);
    defer allocator.free(xml);
    return parseModelXml(allocator, xml);
}

const testing = std.testing;

test "3MF model XML parsed from inflated data handles colour groups and per-corner colours" {
    const xml =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:m="http://schemas.microsoft.com/3dmanufacturing/material/2015/02">
        \\  <resources>
        \\    <m:colorgroup id="1">
        \\      <m:color color="#FF0000FF" />
        \\      <m:color color="#00FF00FF" />
        \\    </m:colorgroup>
        \\    <object id="2" type="model" pid="1" pindex="0">
        \\      <mesh>
        \\        <vertices>
        \\          <vertex x="0" y="0" z="1000" />
        \\          <vertex x="1000" y="0" z="1000" />
        \\          <vertex x="0" y="1000" z="1000" />
        \\        </vertices>
        \\        <triangles>
        \\          <triangle v1="0" v2="1" v3="2" p1="0" p2="1" p3="0" />
        \\        </triangles>
        \\      </mesh>
        \\    </object>
        \\  </resources>
        \\  <build><item objectid="2" /></build>
        \\</model>
    ;
    const model = try parseModelXml(testing.allocator, xml);
    var owned = model;
    defer owned.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), owned.parts.len);
    try testing.expectEqualStrings("object_2", owned.parts[0].name);
    try testing.expectEqual(@as(usize, 3), owned.parts[0].vertices.len);
    try testing.expectEqualSlices(f32, &.{ 0, 1, 0 }, &owned.parts[0].vertices[0].position);
    try testing.expectEqual(@as(f32, 1), owned.parts[0].vertices[0].color.r);
    try testing.expectEqual(@as(f32, 1), owned.parts[0].vertices[1].color.g);
}

test "3MF p1-only face colour applies to all three triangle corners" {
    const xml =
        \\<model unit="millimeter"><resources><m:colorgroup id="1">
        \\<m:color color="#112233FF" /><m:color color="#AABBCCFF" /></m:colorgroup>
        \\<object id="2" pid="1" pindex="0"><mesh><vertices>
        \\<vertex x="0" y="0" z="0" /><vertex x="1" y="0" z="0" /><vertex x="0" y="1" z="0" />
        \\</vertices><triangles><triangle v1="0" v2="1" v3="2" p1="1" /></triangles></mesh></object>
        \\</resources></model>
    ;
    const parsed = try parseModelXml(testing.allocator, xml);
    var model = parsed;
    defer model.deinit(testing.allocator);
    const c = model.parts[0].vertices[0].color;
    try testing.expectApproxEqAbs(@as(f32, 170.0) / 255.0, c.r, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 187.0) / 255.0, model.parts[0].vertices[2].color.g, 0.001);
}

test "3MF zip reader extracts a stored model part and rejects bad containers" {
    // Minimal stored ZIP with one entry named 3D/3dmodel.model.
    const name = "3D/3dmodel.model";
    const xml = "<model unit=\"millimeter\"><resources></resources></model>";
    var archive: ArrayList(u8) = .empty;
    defer archive.deinit(testing.allocator);
    // local header
    try archive.appendSlice(testing.allocator, &[_]u8{ 'P', 'K', 3, 4, 20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 });
    // recompute local header properly below
    archive.clearRetainingCapacity();
    var local = @as([30]u8, @splat(0));
    local[0..4].* = .{ 'P', 'K', 3, 4 };
    std.mem.writeInt(u16, local[4..6], 20, .little);
    std.mem.writeInt(u32, local[18..22], @intCast(xml.len), .little);
    std.mem.writeInt(u32, local[22..26], @intCast(xml.len), .little);
    std.mem.writeInt(u16, local[26..28], @intCast(name.len), .little);
    try archive.appendSlice(testing.allocator, &local);
    try archive.appendSlice(testing.allocator, name);
    try archive.appendSlice(testing.allocator, xml);
    const central_offset = archive.items.len;
    var central = @as([46]u8, @splat(0));
    central[0..4].* = .{ 'P', 'K', 1, 2 };
    std.mem.writeInt(u16, central[10..12], 0, .little);
    std.mem.writeInt(u32, central[20..24], @intCast(xml.len), .little);
    std.mem.writeInt(u32, central[24..28], @intCast(xml.len), .little);
    std.mem.writeInt(u16, central[28..30], @intCast(name.len), .little);
    try archive.appendSlice(testing.allocator, &central);
    try archive.appendSlice(testing.allocator, name);
    var eocd = @as([22]u8, @splat(0));
    eocd[0..4].* = .{ 'P', 'K', 5, 6 };
    std.mem.writeInt(u16, eocd[8..10], 1, .little);
    std.mem.writeInt(u16, eocd[10..12], 1, .little);
    std.mem.writeInt(u32, eocd[12..16], @intCast(central.len + name.len), .little);
    std.mem.writeInt(u32, eocd[16..20], @intCast(central_offset), .little);
    try archive.appendSlice(testing.allocator, &eocd);

    const entry = (try findZipEntry(archive.items, ".model")).?;
    const extracted = try extractEntry(testing.allocator, archive.items, entry);
    defer testing.allocator.free(extracted);
    try testing.expectEqualStrings(xml, extracted);
    try testing.expectError(error.ZipNoEndRecord, findZipEntry("not a zip", ".model"));
    try testing.expectError(error.ThreeMfHasNoMeshes, parse(testing.allocator, archive.items));
}
