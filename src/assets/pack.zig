//! Small runtime asset pack for mesh and RGBA texture data.
//!
//! This is the first cooked-asset container: deterministic, self-contained, and independent
//! of source file formats. Importers/cookers produce a pack; native and web runtimes decode
//! the same bytes. GPU resource creation happens after decoding.

const std = @import("std");
const types = @import("../render/types.zig");
const mesh_mod = @import("../render/mesh.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;

pub const magic = "LMPACK01";
pub const format_version: u32 = 3;

pub const TextureAsset = struct {
    name: []const u8,
    width: u32,
    height: u32,
    /// Tightly packed RGBA8, width * height * 4 bytes.
    rgba: []const u8,
};

pub const MeshAsset = struct {
    name: []const u8,
    vertices: []const Vertex,
    indices: []const u32,
};

pub const ScriptAsset = struct {
    name: []const u8,
    source: []const u8,
};

pub const AudioAsset = struct {
    name: []const u8,
    sample_rate: u32,
    channels: u32,
    /// Interleaved signed 16-bit PCM samples (frames * channels entries).
    pcm: []const i16,
};

const Writer = struct {
    allocator: Allocator,
    bytes: ArrayList(u8) = .empty,

    fn deinit(self: *Writer) void {
        self.bytes.deinit(self.allocator);
    }

    fn raw(self: *Writer, data: []const u8) !void {
        try self.bytes.appendSlice(self.allocator, data);
    }

    fn writeU32(self: *Writer, value: u32) !void {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, value, .little);
        try self.raw(&buffer);
    }

    fn writeF32(self: *Writer, value: f32) !void {
        try self.writeU32(@bitCast(value));
    }

    fn writeString(self: *Writer, value: []const u8) !void {
        try self.writeU32(@intCast(value.len));
        try self.raw(value);
    }

    fn writeVertex(self: *Writer, vertex: Vertex) !void {
        for (vertex.position) |value| try self.writeF32(value);
        for (vertex.normal) |value| try self.writeF32(value);
        for (vertex.uv) |value| try self.writeF32(value);
        try self.writeF32(vertex.color.r);
        try self.writeF32(vertex.color.g);
        try self.writeF32(vertex.color.b);
        try self.writeF32(vertex.color.a);
    }

    fn finish(self: *Writer) ![]u8 {
        return self.bytes.toOwnedSlice(self.allocator);
    }
};

const Reader = struct {
    bytes: []const u8,
    cursor: usize = 0,

    fn take(self: *Reader, length: usize) ![]const u8 {
        if (length > self.bytes.len - self.cursor) return error.CorruptAssetPack;
        const result = self.bytes[self.cursor .. self.cursor + length];
        self.cursor += length;
        return result;
    }

    fn readU32(self: *Reader) !u32 {
        var buffer: [4]u8 = undefined;
        @memcpy(&buffer, try self.take(4));
        return std.mem.readInt(u32, &buffer, .little);
    }

    fn readF32(self: *Reader) !f32 {
        return @bitCast(try self.readU32());
    }

    fn readString(self: *Reader) ![]const u8 {
        return self.take(try self.readU32());
    }

    fn readVertex(self: *Reader) !Vertex {
        var vertex: Vertex = undefined;
        for (&vertex.position) |*value| value.* = try self.readF32();
        for (&vertex.normal) |*value| value.* = try self.readF32();
        for (&vertex.uv) |*value| value.* = try self.readF32();
        vertex.color = .{
            .r = try self.readF32(),
            .g = try self.readF32(),
            .b = try self.readF32(),
            .a = try self.readF32(),
        };
        return vertex;
    }
};

pub const AssetPack = struct {
    arena: std.heap.ArenaAllocator,
    textures: ArrayList(TextureAsset) = .empty,
    meshes: ArrayList(MeshAsset) = .empty,
    audios: ArrayList(AudioAsset) = .empty,
    scripts: ArrayList(ScriptAsset) = .empty,

    pub fn init(backing_allocator: Allocator) AssetPack {
        return .{ .arena = std.heap.ArenaAllocator.init(backing_allocator) };
    }

    pub fn deinit(self: *AssetPack) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn addTexture(
        self: *AssetPack,
        name: []const u8,
        width: u32,
        height: u32,
        rgba: []const u8,
    ) !void {
        if (rgba.len != @as(usize, width) * height * 4) return error.InvalidTextureData;
        const allocator = self.arena.allocator();
        try self.textures.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .width = width,
            .height = height,
            .rgba = try allocator.dupe(u8, rgba),
        });
    }

    pub fn addMesh(self: *AssetPack, name: []const u8, data: mesh_mod.MeshData) !void {
        const allocator = self.arena.allocator();
        try self.meshes.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .vertices = try allocator.dupe(Vertex, data.vertices),
            .indices = try allocator.dupe(u32, data.indices),
        });
    }

    pub fn findTexture(self: *const AssetPack, name: []const u8) ?*const TextureAsset {
        for (self.textures.items) |*texture| {
            if (std.mem.eql(u8, texture.name, name)) return texture;
        }
        return null;
    }

    pub fn findMesh(self: *const AssetPack, name: []const u8) ?*const MeshAsset {
        for (self.meshes.items) |*mesh| {
            if (std.mem.eql(u8, mesh.name, name)) return mesh;
        }
        return null;
    }

    pub fn addAudio(self: *AssetPack, name: []const u8, sample_rate: u32, channels: u32, pcm: []const i16) !void {
        if (channels == 0 or channels > 2 or sample_rate == 0 or pcm.len % channels != 0) return error.InvalidAudioData;
        const allocator = self.arena.allocator();
        try self.audios.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .sample_rate = sample_rate,
            .channels = channels,
            .pcm = try allocator.dupe(i16, pcm),
        });
    }

    pub fn findAudio(self: *const AssetPack, name: []const u8) ?*const AudioAsset {
        for (self.audios.items) |*audio| {
            if (std.mem.eql(u8, audio.name, name)) return audio;
        }
        return null;
    }

    pub fn addScript(self: *AssetPack, name: []const u8, source: []const u8) !void {
        if (name.len == 0) return error.InvalidScriptData;
        const allocator = self.arena.allocator();
        for (self.scripts.items) |existing| {
            if (std.mem.eql(u8, existing.name, name)) return error.DuplicateScriptName;
        }
        try self.scripts.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .source = try allocator.dupe(u8, source),
        });
    }

    pub fn findScript(self: *const AssetPack, name: []const u8) ?*const ScriptAsset {
        for (self.scripts.items) |*script| {
            if (std.mem.eql(u8, script.name, name)) return script;
        }
        return null;
    }

    pub fn encode(self: *const AssetPack, allocator: Allocator) ![]u8 {
        var writer: Writer = .{ .allocator = allocator };
        errdefer writer.deinit();

        try writer.raw(magic);
        try writer.writeU32(format_version);

        try writer.writeU32(@intCast(self.textures.items.len));
        for (self.textures.items) |texture| {
            try writer.writeString(texture.name);
            try writer.writeU32(texture.width);
            try writer.writeU32(texture.height);
            try writer.writeU32(@intCast(texture.rgba.len));
            try writer.raw(texture.rgba);
        }

        try writer.writeU32(@intCast(self.meshes.items.len));
        for (self.meshes.items) |mesh| {
            try writer.writeString(mesh.name);
            try writer.writeU32(@intCast(mesh.vertices.len));
            for (mesh.vertices) |vertex| try writer.writeVertex(vertex);
            try writer.writeU32(@intCast(mesh.indices.len));
            for (mesh.indices) |index| try writer.writeU32(index);
        }

        try writer.writeU32(@intCast(self.audios.items.len));
        for (self.audios.items) |audio| {
            try writer.writeString(audio.name);
            try writer.writeU32(audio.sample_rate);
            try writer.writeU32(audio.channels);
            try writer.writeU32(@intCast(audio.pcm.len));
            for (audio.pcm) |sample| {
                var buffer: [2]u8 = undefined;
                std.mem.writeInt(u16, &buffer, @bitCast(sample), .little);
                try writer.raw(&buffer);
            }
        }

        try writer.writeU32(@intCast(self.scripts.items.len));
        for (self.scripts.items) |script| {
            try writer.writeString(script.name);
            try writer.writeString(script.source);
        }

        return writer.finish();
    }

    pub fn decode(backing_allocator: Allocator, bytes: []const u8) !AssetPack {
        var reader: Reader = .{ .bytes = bytes };
        if (!std.mem.eql(u8, try reader.take(magic.len), magic)) return error.BadAssetPackMagic;
        if (try reader.readU32() != format_version) return error.UnsupportedAssetPackVersion;

        var pack = AssetPack.init(backing_allocator);
        errdefer pack.deinit();
        const allocator = pack.arena.allocator();

        const texture_count = try reader.readU32();
        if (texture_count > bytes.len) return error.CorruptAssetPack;
        for (0..texture_count) |_| {
            const name = try reader.readString();
            const width = try reader.readU32();
            const height = try reader.readU32();
            const rgba_length = try reader.readU32();
            const rgba = try reader.take(rgba_length);
            if (@as(u64, width) * @as(u64, height) * 4 != rgba_length) return error.CorruptAssetPack;
            try pack.textures.append(allocator, .{
                .name = try allocator.dupe(u8, name),
                .width = width,
                .height = height,
                .rgba = try allocator.dupe(u8, rgba),
            });
        }

        const mesh_count = try reader.readU32();
        if (mesh_count > bytes.len) return error.CorruptAssetPack;
        for (0..mesh_count) |_| {
            const name = try reader.readString();
            const vertex_count = try reader.readU32();
            if (vertex_count > bytes.len) return error.CorruptAssetPack;
            const vertices = try allocator.alloc(Vertex, vertex_count);
            for (vertices) |*vertex| vertex.* = try reader.readVertex();
            const index_count = try reader.readU32();
            if (index_count > bytes.len) return error.CorruptAssetPack;
            const indices = try allocator.alloc(u32, index_count);
            for (indices) |*index| index.* = try reader.readU32();
            for (indices) |index| if (index >= vertex_count) return error.CorruptAssetPack;
            try pack.meshes.append(allocator, .{
                .name = try allocator.dupe(u8, name),
                .vertices = vertices,
                .indices = indices,
            });
        }

        const audio_count = try reader.readU32();
        if (audio_count > bytes.len) return error.CorruptAssetPack;
        for (0..audio_count) |_| {
            const name = try reader.readString();
            const sample_rate = try reader.readU32();
            const channels = try reader.readU32();
            if (channels == 0 or channels > 2 or sample_rate == 0) return error.CorruptAssetPack;
            const sample_count = try reader.readU32();
            if (sample_count % channels != 0) return error.CorruptAssetPack;
            const pcm = try allocator.alloc(i16, sample_count);
            for (pcm) |*sample| {
                var buffer: [2]u8 = undefined;
                @memcpy(&buffer, try reader.take(2));
                sample.* = @bitCast(std.mem.readInt(u16, &buffer, .little));
            }
            try pack.audios.append(allocator, .{
                .name = try allocator.dupe(u8, name),
                .sample_rate = sample_rate,
                .channels = channels,
                .pcm = pcm,
            });
        }

        const script_count = try reader.readU32();
        if (script_count > bytes.len) return error.CorruptAssetPack;
        for (0..script_count) |_| {
            const name = try reader.readString();
            const source = try reader.readString();
            try pack.scripts.append(allocator, .{
                .name = try allocator.dupe(u8, name),
                .source = try allocator.dupe(u8, source),
            });
        }

        if (reader.cursor != reader.bytes.len) return error.CorruptAssetPack;
        return pack;
    }
};

const testing = std.testing;

test "asset pack round trips meshes and textures byte-stably" {
    var pack = AssetPack.init(testing.allocator);
    defer pack.deinit();
    const rgba = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 255 };
    try pack.addTexture("atlas", 2, 1, &rgba);
    try pack.addMesh("cube", mesh_mod.cube());
    try pack.addMesh("pyramid", mesh_mod.pyramid());
    const pcm = [_]i16{ 0, 1000, -1000, 2000 };
    try pack.addAudio("blip", 44100, 2, &pcm);
    try pack.addScript("player", "return { update = function(entity, dt) end }");

    const encoded = try pack.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    var decoded = try AssetPack.decode(testing.allocator, encoded);
    defer decoded.deinit();
    const encoded_again = try decoded.encode(testing.allocator);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);

    const texture = decoded.findTexture("atlas").?;
    try testing.expectEqual(@as(u32, 2), texture.width);
    try testing.expectEqualSlices(u8, &rgba, texture.rgba);
    const cube = decoded.findMesh("cube").?;
    try testing.expectEqual(@as(usize, 24), cube.vertices.len);
    try testing.expectEqual(@as(usize, 36), cube.indices.len);
    try testing.expectEqual(@as(f32, 1), cube.vertices[0].position[0]);
    try testing.expect(decoded.findMesh("missing") == null);
    try testing.expectEqualSlices(i16, &pcm, decoded.findAudio("blip").?.pcm);
    try testing.expectEqual(@as(u32, 44100), decoded.findAudio("blip").?.sample_rate);
    try testing.expectEqualStrings("player", decoded.findScript("player").?.name);
    try testing.expectError(error.InvalidAudioData, pack.addAudio("bad", 0, 2, &pcm));
    try testing.expectError(error.InvalidTextureData, pack.addTexture("bad", 2, 2, &rgba));
}

test "asset pack decoder rejects corrupt and truncated data" {
    try testing.expectError(error.BadAssetPackMagic, AssetPack.decode(testing.allocator, "NOTPACK!"));
    try testing.expectError(error.CorruptAssetPack, AssetPack.decode(testing.allocator, "LMPACK01"));
    var pack = AssetPack.init(testing.allocator);
    defer pack.deinit();
    try pack.addMesh("cube", mesh_mod.cube());
    const encoded = try pack.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    try testing.expectError(error.CorruptAssetPack, AssetPack.decode(testing.allocator, encoded[0 .. encoded.len - 1]));
}
