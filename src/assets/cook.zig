//! Source-to-pack cooking helpers built on the individual importers.
//!
//! Importers decode source formats (PNG, WAV, glTF, ...) into the deterministic `AssetPack`
//! container so native and web runtimes consume the same cooked bytes.

const std = @import("std");
const pack_mod = @import("pack.zig");
const png = @import("png.zig");
const ppm = @import("ppm.zig");
const wav = @import("wav.zig");
const obj = @import("obj.zig");
const stl = @import("stl.zig");
const three_mf = @import("three_mf.zig");
const gltf = @import("gltf.zig");
const mesh_mod = @import("../render/mesh.zig");
const types = @import("../render/types.zig");
const font_cook = @import("font_cook.zig");

pub const AssetPack = pack_mod.AssetPack;
pub const cookFont = font_cook.cookFont;
pub const FontCookOptions = font_cook.FontCookOptions;

pub fn cookPngTexture(pack: *AssetPack, name: []const u8, bytes: []const u8) !void {
    const allocator = pack.arena.allocator();
    var image = try png.parse(allocator, bytes);
    try pack.addTexture(name, image.width, image.height, image.rgba);
    image.deinit(allocator);
}

pub fn cookTexture(pack: *AssetPack, name: []const u8, bytes: []const u8) !void {
    if (bytes.len >= png.signature.len and std.mem.eql(u8, bytes[0..png.signature.len], &png.signature)) {
        return cookPngTexture(pack, name, bytes);
    }
    if (std.mem.startsWith(u8, bytes, "P5")) {
        const allocator = pack.arena.allocator();
        var image = try ppm.parsePgm(allocator, bytes);
        try pack.addTexture(name, image.width, image.height, image.rgba);
        image.deinit(allocator);
        return;
    }
    if (std.mem.startsWith(u8, bytes, "P6")) {
        const allocator = pack.arena.allocator();
        var image = try ppm.parse(allocator, bytes);
        try pack.addTexture(name, image.width, image.height, image.rgba);
        image.deinit(allocator);
        return;
    }
    return error.UnsupportedTextureFormat;
}

pub fn cookWavAudio(pack: *AssetPack, name: []const u8, bytes: []const u8) !void {
    const allocator = pack.arena.allocator();
    var audio = try wav.parse(allocator, bytes);
    try pack.addAudio(name, audio.sample_rate, audio.channels, audio.pcm);
    audio.deinit(allocator);
}

const ParsedMeshPart = struct {
    name: []const u8,
    vertices: []types.Vertex,
    indices: []u32,
};

fn parseMeshSource(allocator: std.mem.Allocator, base_name: []const u8, path: []const u8, bytes: []const u8, out: *std.ArrayList(ParsedMeshPart)) !void {
    if (std.mem.endsWith(u8, path, ".3mf") or std.mem.endsWith(u8, path, ".3MF")) {
        const model = try three_mf.parse(allocator, bytes);
        if (model.parts.len == 1) {
            try out.append(allocator, .{ .name = base_name, .vertices = model.parts[0].vertices, .indices = model.parts[0].indices });
        } else {
            for (model.parts) |part| {
                const part_name = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_name, part.name });
                try out.append(allocator, .{ .name = part_name, .vertices = part.vertices, .indices = part.indices });
            }
        }
    } else if (std.mem.endsWith(u8, path, ".stl") or std.mem.endsWith(u8, path, ".STL")) {
        const mesh = try stl.parse(allocator, bytes);
        try out.append(allocator, .{ .name = base_name, .vertices = mesh.vertices, .indices = mesh.indices });
    } else if (std.mem.endsWith(u8, path, ".gltf") or std.mem.endsWith(u8, path, ".GLTF") or
        std.mem.endsWith(u8, path, ".glb") or std.mem.endsWith(u8, path, ".GLB"))
    {
        const model = try gltf.parse(allocator, bytes);
        if (model.parts.len == 1) {
            try out.append(allocator, .{ .name = base_name, .vertices = model.parts[0].vertices, .indices = model.parts[0].indices });
        } else {
            for (model.parts) |part| {
                const part_name = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ base_name, part.name });
                try out.append(allocator, .{ .name = part_name, .vertices = part.vertices, .indices = part.indices });
            }
        }
    } else {
        const mesh = try obj.parse(allocator, bytes);
        try out.append(allocator, .{ .name = base_name, .vertices = mesh.vertices, .indices = mesh.indices });
    }
}

pub fn cookMesh(pack: *AssetPack, name: []const u8, path: []const u8, bytes: []const u8, scale: f32, fit: ?f32) !void {
    const allocator = pack.arena.allocator();
    var parts: std.ArrayList(ParsedMeshPart) = .empty;
    try parseMeshSource(allocator, name, path, bytes, &parts);
    var bounds = mesh_mod.Bounds{};
    for (parts.items) |part| bounds.includeMesh(part.vertices);
    var factor: f32 = scale;
    if (fit) |target| {
        const extent = bounds.maxExtent();
        if (!(extent > 0)) return error.DegenerateMeshExtent;
        factor = target / extent;
    }
    for (parts.items) |part| {
        if (factor != 1.0) mesh_mod.applyUniformScale(part.vertices, factor);
        try pack.addMesh(part.name, .{ .vertices = part.vertices, .indices = part.indices });
    }
}

const testing = std.testing;

test "cook helpers populate an asset pack that round trips" {
    // 2x1 RGB PNG fixture.
    const png_bytes = [_]u8{ 137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 1, 8, 2, 0, 0, 0, 123, 64, 232, 221, 0, 0, 0, 15, 73, 68, 65, 84, 120, 156, 99, 224, 18, 145, 211, 48, 178, 1, 0, 2, 55, 0, 211, 91, 86, 81, 216, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130 };
    const pcm_bytes = [_]u8{ 0x00, 0x00, 0x34, 0x12 };
    var wav_bytes: [44 + pcm_bytes.len]u8 = undefined;
    @memset(&wav_bytes, 0);
    @memcpy(wav_bytes[0..4], "RIFF");
    std.mem.writeInt(u32, wav_bytes[4..8], @intCast(wav_bytes.len - 8), .little);
    @memcpy(wav_bytes[8..12], "WAVE");
    @memcpy(wav_bytes[12..16], "fmt ");
    std.mem.writeInt(u32, wav_bytes[16..20], 16, .little);
    std.mem.writeInt(u16, wav_bytes[20..22], 1, .little);
    std.mem.writeInt(u16, wav_bytes[22..24], 1, .little);
    std.mem.writeInt(u32, wav_bytes[24..28], 22050, .little);
    std.mem.writeInt(u32, wav_bytes[28..32], 44100, .little);
    std.mem.writeInt(u16, wav_bytes[32..34], 2, .little);
    std.mem.writeInt(u16, wav_bytes[34..36], 16, .little);
    @memcpy(wav_bytes[36..40], "data");
    std.mem.writeInt(u32, wav_bytes[40..44], pcm_bytes.len, .little);
    @memcpy(wav_bytes[44..], &pcm_bytes);

    var pack = AssetPack.init(testing.allocator);
    defer pack.deinit();
    try cookPngTexture(&pack, "glyph", &png_bytes);
    try cookWavAudio(&pack, "blip", &wav_bytes);
    const encoded = try pack.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    var decoded = try AssetPack.decode(testing.allocator, encoded);
    defer decoded.deinit();
    const texture = decoded.findTexture("glyph").?;
    try testing.expectEqual(@as(u32, 2), texture.width);
    try testing.expectEqualSlices(u8, &.{ 10, 20, 30, 255, 40, 50, 60, 255 }, texture.rgba);
    const audio = decoded.findAudio("blip").?;
    try testing.expectEqual(@as(u32, 22050), audio.sample_rate);
    try testing.expectEqualSlices(i16, &.{ 0, 0x1234 }, audio.pcm);
}

test "cook mesh and ppm texture populate asset pack" {
    const obj_text =
        \\v 0 0 0
        \\v 1 0 0
        \\v 0 1 0
        \\f 1 2 3
    ;
    const ppm_text = "P6\n1 1\n255\n" ++ [_]u8{ 255, 128, 0 };
    var pack = AssetPack.init(testing.allocator);
    defer pack.deinit();
    try cookMesh(&pack, "tri", "tri.obj", obj_text, 2.0, null);
    try cookTexture(&pack, "pixel", ppm_text);
    const mesh = pack.findMesh("tri").?;
    try testing.expectEqual(@as(usize, 3), mesh.vertices.len);
    try testing.expectApproxEqAbs(@as(f32, 2), mesh.vertices[1].position[0], 0.001);
    const texture = pack.findTexture("pixel").?;
    try testing.expectEqualSlices(u8, &.{ 255, 128, 0, 255 }, texture.rgba);
}
