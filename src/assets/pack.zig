//! Small runtime asset pack for mesh and RGBA texture data.
//!
//! This is the first cooked-asset container: deterministic, self-contained, and independent
//! of source file formats. Importers/cookers produce a pack; native and web runtimes decode
//! the same bytes. GPU resource creation happens after decoding.

const std = @import("std");
const types = @import("../render/types.zig");
const mesh_mod = @import("../render/mesh.zig");
const versioning = @import("../versioning.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;

pub const magic = "LMPACK01";
pub const format_version: u32 = versioning.asset_pack.current;
pub const min_supported_format_version: u32 = versioning.asset_pack.min_supported;
pub const font_atlas_page_size: u32 = 512;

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

pub const FontGlyph = struct {
    raster_px: u16,
    codepoint: u32,
    advance: f32,
    xoff: i16,
    yoff: i16,
    width: u16,
    height: u16,
    page: u16,
    atlas_x: u16,
    atlas_y: u16,
};

pub const FontSizeMetric = struct {
    raster_px: u16,
    ascent: f32,
    descent: f32,
    line_gap: f32,
};

pub const FontKerning = struct {
    raster_px: u16,
    first: u32,
    second: u32,
    amount: f32,
};

pub const FontPage = struct {
    width: u32,
    height: u32,
    /// Tightly packed 8-bit glyph coverage atlas page pixels.
    alpha: []const u8,
};

/// Offline-baked font data: deterministic rasterised glyphs, metrics, kerning, and atlas pages
/// keyed by raster pixel height. Runtime text layout uses this without a TrueType parser.
pub const FontAsset = struct {
    name: []const u8,
    sizes: []const FontSizeMetric,
    glyphs: []const FontGlyph,
    kerning: []const FontKerning,
    pages: []const FontPage,

    pub fn findSizeMetric(self: *const FontAsset, raster_px: u16) ?*const FontSizeMetric {
        for (self.sizes) |*metric| {
            if (metric.raster_px == raster_px) return metric;
        }
        return null;
    }

    pub fn findGlyph(self: *const FontAsset, raster_px: u16, codepoint: u32) ?*const FontGlyph {
        for (self.glyphs) |*glyph| {
            if (glyph.raster_px == raster_px and glyph.codepoint == codepoint) return glyph;
        }
        return null;
    }

    pub fn kerningAmount(self: *const FontAsset, raster_px: u16, first: u32, second: u32) f32 {
        for (self.kerning) |pair| {
            if (pair.raster_px == raster_px and pair.first == first and pair.second == second) return pair.amount;
        }
        return 0;
    }
};

pub const SectionTag = enum(u32) {
    textures = 1,
    meshes = 2,
    audios = 3,
    scripts = 4,
    fonts = 5,
};

pub const section_tags = [_]SectionTag{ .textures, .meshes, .audios, .scripts, .fonts };

pub const Section = struct {
    tag: SectionTag,
    offset: u32,
    length: u32,
};

pub const PackDirectory = struct {
    version: u32,
    sections: [section_tags.len]Section,

    /// Parse the section directory of a v4+ pack. Legacy v1-v3 packs are sequential and do
    /// not expose a directory; callers can decode those with `AssetPack.decode`.
    pub fn open(bytes: []const u8) !PackDirectory {
        var reader: Reader = .{ .bytes = bytes };
        if (!std.mem.eql(u8, try reader.take(magic.len), magic)) return error.BadAssetPackMagic;
        const version = try reader.readU32();
        if (!versioning.isSupported(.asset_pack, version)) return error.UnsupportedAssetPackVersion;
        if (version < 4) return error.UnindexedAssetPack;
        const count = try reader.readU32();
        if (count != section_tags.len) return error.CorruptAssetPack;
        var sections: [section_tags.len]Section = undefined;
        var seen = [_]bool{ false, false, false, false, false };
        for (0..count) |_| {
            const tag_value = try reader.readU32();
            const tag = std.enums.fromInt(SectionTag, tag_value) orelse return error.CorruptAssetPack;
            const offset = try reader.readU32();
            const length = try reader.readU32();
            const tag_index = @backingInt(tag) - 1;
            if (tag_index >= section_tags.len or seen[tag_index]) return error.CorruptAssetPack;
            seen[tag_index] = true;
            const end = @as(u64, offset) + @as(u64, length);
            if (offset < reader.cursor or end > bytes.len) return error.CorruptAssetPack;
            sections[tag_index] = .{ .tag = tag, .offset = offset, .length = length };
        }
        for (seen) |present| if (!present) return error.CorruptAssetPack;
        return .{ .version = version, .sections = sections };
    }

    pub fn section(self: *const PackDirectory, tag: SectionTag) ?Section {
        for (self.sections) |entry| {
            if (entry.tag == tag) return entry;
        }
        return null;
    }

    pub fn sectionSlice(self: *const PackDirectory, bytes: []const u8, tag: SectionTag) ?[]const u8 {
        const entry = self.section(tag) orelse return null;
        return bytes[entry.offset .. entry.offset + entry.length];
    }
};

pub const SectionMask = struct {
    textures: bool = true,
    meshes: bool = true,
    audios: bool = true,
    scripts: bool = true,
    fonts: bool = true,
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

    fn writeU16(self: *Writer, value: u16) !void {
        var buffer: [2]u8 = undefined;
        std.mem.writeInt(u16, &buffer, value, .little);
        try self.raw(&buffer);
    }

    fn writeI16(self: *Writer, value: i16) !void {
        try self.writeU16(@bitCast(value));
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

    fn readU16(self: *Reader) !u16 {
        var buffer: [2]u8 = undefined;
        @memcpy(&buffer, try self.take(2));
        return std.mem.readInt(u16, &buffer, .little);
    }

    fn readI16(self: *Reader) !i16 {
        return @bitCast(try self.readU16());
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
    fonts: ArrayList(FontAsset) = .empty,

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

    pub fn addFont(self: *AssetPack, asset: FontAsset) !void {
        if (asset.name.len == 0) return error.InvalidFontData;
        for (asset.pages) |page| {
            if (page.width == 0 or page.height == 0) return error.InvalidFontData;
            if (page.alpha.len != @as(usize, page.width) * page.height) return error.InvalidFontData;
        }
        for (self.fonts.items) |existing| {
            if (std.mem.eql(u8, existing.name, asset.name)) return error.DuplicateFontName;
        }
        const allocator = self.arena.allocator();
        const sizes = try allocator.dupe(FontSizeMetric, asset.sizes);
        errdefer allocator.free(sizes);
        const glyphs = try allocator.dupe(FontGlyph, asset.glyphs);
        errdefer allocator.free(glyphs);
        const kerning = try allocator.dupe(FontKerning, asset.kerning);
        errdefer allocator.free(kerning);
        const pages = try allocator.alloc(FontPage, asset.pages.len);
        var initialized_pages: usize = 0;
        errdefer {
            for (pages[0..initialized_pages]) |page| allocator.free(page.alpha);
            allocator.free(pages);
        }
        for (asset.pages, 0..) |page, index| {
            pages[index] = .{
                .width = page.width,
                .height = page.height,
                .alpha = try allocator.dupe(u8, page.alpha),
            };
            initialized_pages += 1;
        }
        try self.fonts.append(allocator, .{
            .name = try allocator.dupe(u8, asset.name),
            .sizes = sizes,
            .glyphs = glyphs,
            .kerning = kerning,
            .pages = pages,
        });
    }

    pub fn findFont(self: *const AssetPack, name: []const u8) ?*const FontAsset {
        for (self.fonts.items) |*font| {
            if (std.mem.eql(u8, font.name, name)) return font;
        }
        return null;
    }

    fn encodeSection(self: *const AssetPack, tag: SectionTag, allocator: Allocator) ![]u8 {
        var writer: Writer = .{ .allocator = allocator };
        errdefer writer.deinit();
        switch (tag) {
            .textures => {
                try writer.writeU32(@intCast(self.textures.items.len));
                for (self.textures.items) |texture| {
                    try writer.writeString(texture.name);
                    try writer.writeU32(texture.width);
                    try writer.writeU32(texture.height);
                    try writer.writeU32(@intCast(texture.rgba.len));
                    try writer.raw(texture.rgba);
                }
            },
            .meshes => {
                try writer.writeU32(@intCast(self.meshes.items.len));
                for (self.meshes.items) |mesh| {
                    try writer.writeString(mesh.name);
                    try writer.writeU32(@intCast(mesh.vertices.len));
                    for (mesh.vertices) |vertex| try writer.writeVertex(vertex);
                    try writer.writeU32(@intCast(mesh.indices.len));
                    for (mesh.indices) |index| try writer.writeU32(index);
                }
            },
            .audios => {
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
            },
            .scripts => {
                try writer.writeU32(@intCast(self.scripts.items.len));
                for (self.scripts.items) |script| {
                    try writer.writeString(script.name);
                    try writer.writeString(script.source);
                }
            },
            .fonts => {
                try writer.writeU32(@intCast(self.fonts.items.len));
                for (self.fonts.items) |font| {
                    try writer.writeString(font.name);
                    try writer.writeU32(@intCast(font.sizes.len));
                    for (font.sizes) |metric| {
                        try writer.writeU16(metric.raster_px);
                        try writer.writeF32(metric.ascent);
                        try writer.writeF32(metric.descent);
                        try writer.writeF32(metric.line_gap);
                    }
                    try writer.writeU32(@intCast(font.glyphs.len));
                    for (font.glyphs) |glyph| {
                        try writer.writeU16(glyph.raster_px);
                        try writer.writeU32(glyph.codepoint);
                        try writer.writeF32(glyph.advance);
                        try writer.writeI16(glyph.xoff);
                        try writer.writeI16(glyph.yoff);
                        try writer.writeU16(glyph.width);
                        try writer.writeU16(glyph.height);
                        try writer.writeU16(glyph.page);
                        try writer.writeU16(glyph.atlas_x);
                        try writer.writeU16(glyph.atlas_y);
                    }
                    try writer.writeU32(@intCast(font.kerning.len));
                    for (font.kerning) |pair| {
                        try writer.writeU16(pair.raster_px);
                        try writer.writeU32(pair.first);
                        try writer.writeU32(pair.second);
                        try writer.writeF32(pair.amount);
                    }
                    try writer.writeU32(@intCast(font.pages.len));
                    for (font.pages) |page| {
                        try writer.writeU32(page.width);
                        try writer.writeU32(page.height);
                        try writer.writeU32(@intCast(page.alpha.len));
                        try writer.raw(page.alpha);
                    }
                }
            },
        }
        return writer.finish();
    }

    pub fn encode(self: *const AssetPack, allocator: Allocator) ![]u8 {
        var encoded_sections: [section_tags.len][]u8 = undefined;
        var initialized_sections: usize = 0;
        defer {
            for (encoded_sections[0..initialized_sections]) |bytes| allocator.free(bytes);
        }
        for (section_tags, 0..) |tag, index| {
            encoded_sections[index] = try self.encodeSection(tag, allocator);
            initialized_sections += 1;
        }
        const header_size: u32 = @intCast(magic.len + 4 + 4 + section_tags.len * 12);
        var offsets: [section_tags.len]u32 = undefined;
        var cursor = header_size;
        for (encoded_sections, 0..) |bytes, index| {
            offsets[index] = cursor;
            cursor += @intCast(bytes.len);
        }
        var writer: Writer = .{ .allocator = allocator };
        errdefer writer.deinit();
        try writer.raw(magic);
        try writer.writeU32(format_version);
        try writer.writeU32(section_tags.len);
        for (section_tags, 0..) |tag, index| {
            try writer.writeU32(@backingInt(tag));
            try writer.writeU32(offsets[index]);
            try writer.writeU32(@intCast(encoded_sections[index].len));
        }
        for (encoded_sections) |bytes| try writer.raw(bytes);
        return writer.finish();
    }

    fn decodeTexturesSection(reader: *Reader, pack: *AssetPack, bytes_len: usize) !void {
        const allocator = pack.arena.allocator();
        const texture_count = try reader.readU32();
        if (texture_count > bytes_len) return error.CorruptAssetPack;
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
    }

    fn decodeMeshesSection(reader: *Reader, pack: *AssetPack, bytes_len: usize) !void {
        const allocator = pack.arena.allocator();
        const mesh_count = try reader.readU32();
        if (mesh_count > bytes_len) return error.CorruptAssetPack;
        for (0..mesh_count) |_| {
            const name = try reader.readString();
            const vertex_count = try reader.readU32();
            if (vertex_count > bytes_len) return error.CorruptAssetPack;
            const vertices = try allocator.alloc(Vertex, vertex_count);
            for (vertices) |*vertex| vertex.* = try reader.readVertex();
            const index_count = try reader.readU32();
            if (index_count > bytes_len) return error.CorruptAssetPack;
            const indices = try allocator.alloc(u32, index_count);
            for (indices) |*index| index.* = try reader.readU32();
            for (indices) |index| if (index >= vertex_count) return error.CorruptAssetPack;
            try pack.meshes.append(allocator, .{
                .name = try allocator.dupe(u8, name),
                .vertices = vertices,
                .indices = indices,
            });
        }
    }

    fn decodeAudiosSection(reader: *Reader, pack: *AssetPack, bytes_len: usize) !void {
        const allocator = pack.arena.allocator();
        const audio_count = try reader.readU32();
        if (audio_count > bytes_len) return error.CorruptAssetPack;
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
    }

    fn decodeScriptsSection(reader: *Reader, pack: *AssetPack, bytes_len: usize) !void {
        const allocator = pack.arena.allocator();
        const script_count = try reader.readU32();
        if (script_count > bytes_len) return error.CorruptAssetPack;
        for (0..script_count) |_| {
            const name = try reader.readString();
            const source = try reader.readString();
            try pack.scripts.append(allocator, .{
                .name = try allocator.dupe(u8, name),
                .source = try allocator.dupe(u8, source),
            });
        }
    }

    fn decodeFontsSection(reader: *Reader, pack: *AssetPack, bytes_len: usize) !void {
        const allocator = pack.arena.allocator();
        const font_count = try reader.readU32();
        if (font_count > bytes_len) return error.CorruptAssetPack;
        for (0..font_count) |_| {
            const name = try reader.readString();
            const size_count = try reader.readU32();
            if (size_count > bytes_len) return error.CorruptAssetPack;
            const sizes = try allocator.alloc(FontSizeMetric, size_count);
            for (sizes) |*metric| {
                metric.* = .{
                    .raster_px = try reader.readU16(),
                    .ascent = try reader.readF32(),
                    .descent = try reader.readF32(),
                    .line_gap = try reader.readF32(),
                };
            }
            const glyph_count = try reader.readU32();
            if (glyph_count > bytes_len) return error.CorruptAssetPack;
            const glyphs = try allocator.alloc(FontGlyph, glyph_count);
            for (glyphs) |*glyph| {
                glyph.* = .{
                    .raster_px = try reader.readU16(),
                    .codepoint = try reader.readU32(),
                    .advance = try reader.readF32(),
                    .xoff = try reader.readI16(),
                    .yoff = try reader.readI16(),
                    .width = try reader.readU16(),
                    .height = try reader.readU16(),
                    .page = try reader.readU16(),
                    .atlas_x = try reader.readU16(),
                    .atlas_y = try reader.readU16(),
                };
            }
            const kerning_count = try reader.readU32();
            if (kerning_count > bytes_len) return error.CorruptAssetPack;
            const kerning = try allocator.alloc(FontKerning, kerning_count);
            for (kerning) |*pair| {
                pair.* = .{
                    .raster_px = try reader.readU16(),
                    .first = try reader.readU32(),
                    .second = try reader.readU32(),
                    .amount = try reader.readF32(),
                };
            }
            const page_count = try reader.readU32();
            if (page_count > bytes_len) return error.CorruptAssetPack;
            const pages = try allocator.alloc(FontPage, page_count);
            for (pages) |*page| {
                const width = try reader.readU32();
                const height = try reader.readU32();
                const alpha_length = try reader.readU32();
                const alpha = try reader.take(alpha_length);
                if (@as(u64, width) * @as(u64, height) != alpha_length) return error.CorruptAssetPack;
                page.* = .{
                    .width = width,
                    .height = height,
                    .alpha = try allocator.dupe(u8, alpha),
                };
            }
            for (glyphs) |glyph| {
                if (glyph.width == 0 or glyph.height == 0) continue;
                if (glyph.page >= page_count) return error.CorruptAssetPack;
                const page = pages[glyph.page];
                if (@as(u32, glyph.atlas_x) + glyph.width > page.width or @as(u32, glyph.atlas_y) + glyph.height > page.height) return error.CorruptAssetPack;
            }
            try pack.fonts.append(allocator, .{
                .name = try allocator.dupe(u8, name),
                .sizes = sizes,
                .glyphs = glyphs,
                .kerning = kerning,
                .pages = pages,
            });
        }
    }

    fn decodeSectionBytes(reader: *Reader, pack: *AssetPack, tag: SectionTag, bytes_len: usize) !void {
        switch (tag) {
            .textures => try decodeTexturesSection(reader, pack, bytes_len),
            .meshes => try decodeMeshesSection(reader, pack, bytes_len),
            .audios => try decodeAudiosSection(reader, pack, bytes_len),
            .scripts => try decodeScriptsSection(reader, pack, bytes_len),
            .fonts => try decodeFontsSection(reader, pack, bytes_len),
        }
    }

    pub fn decode(backing_allocator: Allocator, bytes: []const u8) !AssetPack {
        return decodeWithMask(backing_allocator, bytes, .{});
    }

    /// Decode a pack. With a v4 section directory, unselected sections are skipped entirely;
    /// legacy v1-v3 packs are decoded sequentially and ignored by the mask only where their
    /// format predates a section.
    pub fn decodeWithMask(backing_allocator: Allocator, bytes: []const u8, mask: SectionMask) !AssetPack {
        var header: Reader = .{ .bytes = bytes };
        if (!std.mem.eql(u8, try header.take(magic.len), magic)) return error.BadAssetPackMagic;
        const version = try header.readU32();
        if (!versioning.isSupported(.asset_pack, version)) return error.UnsupportedAssetPackVersion;

        var pack = AssetPack.init(backing_allocator);
        errdefer pack.deinit();

        if (version == 4) {
            const directory = try PackDirectory.open(bytes);
            const wants = [_]bool{ mask.textures, mask.meshes, mask.audios, mask.scripts, mask.fonts };
            for (section_tags, 0..) |tag, index| {
                if (!wants[index]) continue;
                const section = directory.section(tag) orelse return error.CorruptAssetPack;
                var reader: Reader = .{ .bytes = bytes[section.offset .. section.offset + section.length] };
                try decodeSectionBytes(&reader, &pack, tag, bytes.len);
                if (reader.cursor != reader.bytes.len) return error.CorruptAssetPack;
            }
            return pack;
        }

        // Released legacy layouts: v1 textures+meshes, v2 adds audio, v3 adds scripts.
        try decodeTexturesSection(&header, &pack, bytes.len);
        try decodeMeshesSection(&header, &pack, bytes.len);
        if (version >= 2) try decodeAudiosSection(&header, &pack, bytes.len);
        if (version >= 3) try decodeScriptsSection(&header, &pack, bytes.len);
        if (header.cursor != header.bytes.len) return error.CorruptAssetPack;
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

test "asset pack v4 exposes section directory and supports masked decoding" {
    var pack = AssetPack.init(testing.allocator);
    defer pack.deinit();
    const rgba = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    try pack.addTexture("atlas", 2, 1, &rgba);
    try pack.addMesh("cube", mesh_mod.cube());
    try pack.addAudio("blip", 22050, 1, &.{ 1, -2 });
    try pack.addScript("player", "return {}");
    var alpha: [64]u8 = @splat(0);
    try pack.addFont(.{
        .name = "ui",
        .sizes = &.{.{ .raster_px = 16, .ascent = 12, .descent = -3, .line_gap = 1 }},
        .glyphs = &.{.{ .raster_px = 16, .codepoint = 'A', .advance = 9, .xoff = 0, .yoff = -10, .width = 4, .height = 4, .page = 0, .atlas_x = 1, .atlas_y = 1 }},
        .kerning = &.{.{ .raster_px = 16, .first = 'A', .second = 'V', .amount = -1 }},
        .pages = &.{.{ .width = 8, .height = 8, .alpha = alpha[0..] }},
    });

    const encoded = try pack.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    const directory = try PackDirectory.open(encoded);
    try testing.expectEqual(@as(u32, format_version), directory.version);
    for (section_tags) |tag| {
        const slice = directory.sectionSlice(encoded, tag).?;
        try testing.expect(slice.len > 0);
        const entry = directory.section(tag).?;
        try testing.expect(entry.offset >= magic.len + 4 + 4 + section_tags.len * 12);
    }

    var only_fonts = try AssetPack.decodeWithMask(testing.allocator, encoded, .{ .textures = false, .meshes = false, .audios = false, .scripts = false, .fonts = true });
    defer only_fonts.deinit();
    try testing.expectEqual(@as(usize, 0), only_fonts.textures.items.len);
    try testing.expectEqual(@as(usize, 0), only_fonts.meshes.items.len);
    try testing.expectEqual(@as(usize, 0), only_fonts.audios.items.len);
    try testing.expectEqual(@as(usize, 0), only_fonts.scripts.items.len);
    const font = only_fonts.findFont("ui").?;
    try testing.expectEqual(@as(f32, 9), font.glyphs[0].advance);
    try testing.expectEqual(@as(f32, -1), font.kerningAmount(16, 'A', 'V'));
    try testing.expectEqualSlices(u8, &alpha, font.pages[0].alpha);

    var full = try AssetPack.decode(testing.allocator, encoded);
    defer full.deinit();
    const encoded_again = try full.encode(testing.allocator);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);
}

fn appendLegacyPack(allocator: Allocator, version: u32, with_audio: bool, with_scripts: bool) ![]u8 {
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();
    try writer.raw(magic);
    try writer.writeU32(version);
    try writer.writeU32(1);
    try writer.writeString("pixel");
    try writer.writeU32(1);
    try writer.writeU32(1);
    try writer.writeU32(4);
    try writer.raw(&.{ 9, 8, 7, 6 });
    try writer.writeU32(0);
    if (with_audio) {
        try writer.writeU32(1);
        try writer.writeString("blip");
        try writer.writeU32(11025);
        try writer.writeU32(1);
        try writer.writeU32(1);
        try writer.raw(&.{ 0x34, 0x12 });
    }
    if (with_scripts) {
        try writer.writeU32(1);
        try writer.writeString("main");
        try writer.writeString("return {}");
    }
    return writer.finish();
}

test "asset pack decoder reads released v1-v3 layouts" {
    const legacy_cases = [_]struct { version: u32, audio: bool, scripts: bool }{
        .{ .version = 1, .audio = false, .scripts = false },
        .{ .version = 2, .audio = true, .scripts = false },
        .{ .version = 3, .audio = true, .scripts = true },
    };
    for (legacy_cases) |case| {
        const bytes = try appendLegacyPack(testing.allocator, case.version, case.audio, case.scripts);
        defer testing.allocator.free(bytes);
        var decoded = try AssetPack.decode(testing.allocator, bytes);
        defer decoded.deinit();
        try testing.expectEqual(@as(usize, 1), decoded.textures.items.len);
        try testing.expectEqualSlices(u8, &.{ 9, 8, 7, 6 }, decoded.findTexture("pixel").?.rgba);
        try testing.expectEqual(@as(usize, if (case.audio) 1 else 0), decoded.audios.items.len);
        if (case.audio) try testing.expectEqual(@as(i16, 0x1234), decoded.findAudio("blip").?.pcm[0]);
        try testing.expectEqual(@as(usize, if (case.scripts) 1 else 0), decoded.scripts.items.len);
        if (case.scripts) try testing.expectEqualStrings("return {}", decoded.findScript("main").?.source);
    }
    const legacy_bytes = try appendLegacyPack(testing.allocator, 3, true, true);
    defer testing.allocator.free(legacy_bytes);
    try testing.expectError(error.UnindexedAssetPack, PackDirectory.open(legacy_bytes));
}
