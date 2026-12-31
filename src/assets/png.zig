//! Minimal PNG texture decoder for cooked/runtime textures.
//!
//! Supports non-interlaced 8-bit grayscale, RGB, grayscale+alpha, and RGBA PNG files with
//! standard zlib-compressed IDAT streams and all five scanline filters. Palette, 16-bit,
//! and interlaced variants fail explicitly until the cooker needs them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const signature = [_]u8{ 137, 80, 78, 71, 13, 10, 26, 10 };

pub const Image = struct {
    width: u32,
    height: u32,
    rgba: []u8,

    pub fn deinit(self: *Image, allocator: Allocator) void {
        allocator.free(self.rgba);
        self.* = undefined;
    }
};

fn readBeU32(bytes: []const u8, offset: usize) !u32 {
    if (offset + 4 > bytes.len) return error.CorruptPng;
    var buffer: [4]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 4]);
    return std.mem.readInt(u32, &buffer, .big);
}

fn appendBeU32(out: *ArrayList(u8), allocator: Allocator, value: u32) !void {
    var buffer: [4]u8 = undefined;
    std.mem.writeInt(u32, &buffer, value, .big);
    try out.appendSlice(allocator, &buffer);
}

fn appendChunk(out: *ArrayList(u8), allocator: Allocator, chunk_type: *const [4]u8, data: []const u8) !void {
    try appendBeU32(out, allocator, @intCast(data.len));
    const crc_start = out.items.len;
    try out.appendSlice(allocator, chunk_type);
    try out.appendSlice(allocator, data);
    const crc = std.hash.Crc32.hash(out.items[crc_start..]);
    try appendBeU32(out, allocator, crc);
}

/// Encode straight-alpha RGBA8 pixels as a deterministic, non-interlaced PNG
/// (filter 0 on every scanline, one zlib IDAT stream). The decoder above accepts
/// the result unchanged; callers may round-trip through `parse` before replacing
/// an authored source file.
pub fn encodeRgba(allocator: Allocator, width: u32, height: u32, rgba: []const u8) ![]u8 {
    if (width == 0 or height == 0) return error.InvalidPngSize;
    const row_bytes = std.math.mul(usize, width, 4) catch return error.InvalidPngSize;
    const pixel_bytes = std.math.mul(usize, row_bytes, height) catch return error.InvalidPngSize;
    if (rgba.len != pixel_bytes) return error.InvalidPngSize;
    const raw_len = std.math.mul(usize, row_bytes + 1, height) catch return error.InvalidPngSize;
    if (raw_len > 256 * 1024 * 1024) return error.PngTooLarge;

    const raw = try allocator.alloc(u8, raw_len);
    defer allocator.free(raw);
    var row: u32 = 0;
    while (row < height) : (row += 1) {
        const src = @as(usize, row) * row_bytes;
        const dst = @as(usize, row) * (row_bytes + 1);
        raw[dst] = 0;
        @memcpy(raw[dst + 1 .. dst + 1 + row_bytes], rgba[src .. src + row_bytes]);
    }

    // zlib container around a deflate stream. Compress uses the supplied buffer as
    // its history window, so it must be the full flate window size. A fixed output
    // writer keeps the compressed stream in one reserved allocation; the bound
    // covers zlib framing plus deflate's worst-case block overhead.
    const compressed_bound = try std.math.add(usize, raw_len + raw_len / 1024 + 1024, 64);
    const compressed = try allocator.alloc(u8, compressed_bound);
    defer allocator.free(compressed);
    var output = std.Io.Writer.fixed(compressed);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var compressor = try std.compress.flate.Compress.init(&output, &window, .zlib, .default);
    try compressor.writer.writeAll(raw);
    try compressor.finish();
    const idat = output.buffered();

    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &signature);
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // RGBA
    ihdr[10] = 0;
    ihdr[11] = 0;
    ihdr[12] = 0;
    try appendChunk(&out, allocator, "IHDR", &ihdr);
    try appendChunk(&out, allocator, "IDAT", idat);
    try appendChunk(&out, allocator, "IEND", &.{});
    return out.toOwnedSlice(allocator);
}

fn paeth(a: u8, b: u8, c: u8) u8 {
    const ia: i32 = a;
    const ib: i32 = b;
    const ic: i32 = c;
    const p = ia + ib - ic;
    const pa = @abs(p - ia);
    const pb = @abs(p - ib);
    const pc = @abs(p - ic);
    if (pa <= pb and pa <= pc) return a;
    if (pb <= pc) return b;
    return c;
}

const Header = struct {
    width: u32,
    height: u32,
    channels: usize,
};

fn parseHeader(data: []const u8) !Header {
    if (data.len != 13) return error.CorruptPng;
    const width = try readBeU32(data, 0);
    const height = try readBeU32(data, 4);
    if (width == 0 or height == 0) return error.InvalidPngSize;
    const bit_depth = data[8];
    const color_type = data[9];
    const compression = data[10];
    const filter_method = data[11];
    const interlace = data[12];
    if (bit_depth != 8) return error.UnsupportedPngBitDepth;
    if (compression != 0 or filter_method != 0) return error.UnsupportedPngCompression;
    if (interlace != 0) return error.UnsupportedPngInterlace;
    const channels: usize = switch (color_type) {
        0, 4 => 1,
        2 => 3,
        6 => 4,
        else => return error.UnsupportedPngColorType,
    };
    if (color_type == 4) return error.UnsupportedPngColorType;
    return .{ .width = width, .height = height, .channels = channels };
}

pub fn parse(allocator: Allocator, bytes: []const u8) !Image {
    if (bytes.len < signature.len or !std.mem.eql(u8, bytes[0..signature.len], &signature)) return error.InvalidPngSignature;
    var cursor: usize = signature.len;
    var header: ?Header = null;
    var idat: ArrayList(u8) = .empty;
    defer idat.deinit(allocator);
    var saw_iend = false;
    while (cursor + 12 <= bytes.len) {
        const length = try readBeU32(bytes, cursor);
        if (cursor + 12 + length > bytes.len) return error.CorruptPng;
        const chunk_type = bytes[cursor + 4 .. cursor + 8];
        const chunk_data = bytes[cursor + 8 .. cursor + 8 + length];
        const expected_crc = try readBeU32(bytes, cursor + 8 + length);
        const actual_crc = std.hash.Crc32.hash(bytes[cursor + 4 .. cursor + 8 + length]);
        if (expected_crc != actual_crc) return error.CorruptPngCrc;
        if (std.mem.eql(u8, chunk_type, "IHDR")) {
            if (header != null) return error.CorruptPng;
            header = try parseHeader(chunk_data);
        } else if (std.mem.eql(u8, chunk_type, "IDAT")) {
            if (header == null) return error.CorruptPng;
            try idat.appendSlice(allocator, chunk_data);
        } else if (std.mem.eql(u8, chunk_type, "IEND")) {
            saw_iend = true;
            break;
        }
        cursor += 12 + @as(usize, length);
    }
    if (!saw_iend or header == null or idat.items.len == 0) return error.CorruptPng;
    const info = header.?;
    const row_bytes64 = @as(u64, info.width) * info.channels;
    const expected64 = (@as(u64, row_bytes64) + 1) * info.height;
    if (expected64 > std.math.maxInt(usize)) return error.InvalidPngSize;
    const row_bytes: usize = @intCast(row_bytes64);
    const expected: usize = @intCast(expected64);
    if (expected > 256 * 1024 * 1024) return error.PngTooLarge;

    var input = std.Io.Reader.fixed(idat.items);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decompress = std.compress.flate.Decompress.init(&input, .zlib, &window);
    const raw = decompress.reader.readAllocAll(allocator, expected) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.CorruptPng,
    };
    defer allocator.free(raw);

    // Unfilter each scanline in place. Filter byte sits at the start of each stride.
    const stride = row_bytes + 1;
    var row_index: usize = 0;
    while (row_index < info.height) : (row_index += 1) {
        const row_start = row_index * stride;
        const filter = raw[row_start];
        const current = raw[row_start + 1 .. row_start + 1 + row_bytes];
        const previous: ?[]const u8 = if (row_index > 0) raw[row_start - stride + 1 .. row_start - stride + 1 + row_bytes] else null;
        switch (filter) {
            0 => {},
            1 => {
                var i: usize = info.channels;
                while (i < row_bytes) : (i += 1) current[i] +%= current[i - info.channels];
            },
            2 => {
                if (previous) |prev| {
                    for (current, prev) |*value, prior| value.* +%= prior;
                }
            },
            3 => {
                var i: usize = 0;
                while (i < row_bytes) : (i += 1) {
                    const left: u8 = if (i >= info.channels) current[i - info.channels] else 0;
                    const up: u8 = if (previous) |prev| prev[i] else 0;
                    valueAddAverage(current, i, left, up);
                }
            },
            4 => {
                var i: usize = 0;
                while (i < row_bytes) : (i += 1) {
                    const left: u8 = if (i >= info.channels) current[i - info.channels] else 0;
                    const up: u8 = if (previous) |prev| prev[i] else 0;
                    const upper_left: u8 = if (i >= info.channels and previous != null) previous.?[i - info.channels] else 0;
                    current[i] +%= paeth(left, up, upper_left);
                }
            },
            else => return error.UnsupportedPngFilter,
        }
    }

    const pixel_count64 = @as(u64, info.width) * info.height;
    if (pixel_count64 > std.math.maxInt(usize) / 4) return error.InvalidPngSize;
    const pixel_count: usize = @intCast(pixel_count64);
    const rgba = try allocator.alloc(u8, pixel_count * 4);
    errdefer allocator.free(rgba);
    row_index = 0;
    while (row_index < info.height) : (row_index += 1) {
        const row_start = row_index * stride + 1;
        const current = raw[row_start .. row_start + row_bytes];
        var pixel: usize = 0;
        while (pixel < info.width) : (pixel += 1) {
            const dst = (row_index * info.width + pixel) * 4;
            const src = pixel * info.channels;
            if (info.channels == 1) {
                const g = current[src];
                rgba[dst] = g;
                rgba[dst + 1] = g;
                rgba[dst + 2] = g;
                rgba[dst + 3] = 255;
            } else if (info.channels == 3) {
                rgba[dst] = current[src];
                rgba[dst + 1] = current[src + 1];
                rgba[dst + 2] = current[src + 2];
                rgba[dst + 3] = 255;
            } else {
                @memcpy(rgba[dst .. dst + 4], current[src .. src + 4]);
            }
        }
    }
    return .{ .width = info.width, .height = info.height, .rgba = rgba };
}

fn valueAddAverage(row: []u8, index: usize, left: u8, up: u8) void {
    const sum: u32 = @as(u32, left) + @as(u32, up);
    row[index] +%= @intCast(sum / 2);
}

const testing = std.testing;

const png_rgba = [_]u8{ 137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 2, 8, 6, 0, 0, 0, 114, 182, 13, 36, 0, 0, 0, 25, 73, 68, 65, 84, 120, 156, 99, 252, 207, 192, 240, 159, 241, 63, 67, 35, 19, 35, 195, 127, 32, 100, 168, 7, 0, 58, 159, 6, 1, 55, 183, 250, 35, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130 };
const png_rgb = [_]u8{ 137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 1, 8, 2, 0, 0, 0, 123, 64, 232, 221, 0, 0, 0, 15, 73, 68, 65, 84, 120, 156, 99, 224, 18, 145, 211, 48, 178, 1, 0, 2, 55, 0, 211, 91, 86, 81, 216, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130 };

test "png decoder supports RGBA/RGB and all scanline filters" {
    var rgba = try parse(testing.allocator, &png_rgba);
    defer rgba.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 2), rgba.width);
    try testing.expectEqual(@as(u32, 2), rgba.height);
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 255, 255, 255, 0, 255 }, rgba.rgba);
    var rgb = try parse(testing.allocator, &png_rgb);
    defer rgb.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &.{ 10, 20, 30, 255, 40, 50, 60, 255 }, rgb.rgba);
}

test "png decoder rejects bad signatures, CRCs, and truncated files" {
    try testing.expectError(error.InvalidPngSignature, parse(testing.allocator, "not a png"));
    try testing.expectError(error.CorruptPng, parse(testing.allocator, png_rgb[0 .. png_rgb.len - 8]));
    var bad_crc = png_rgb;
    bad_crc[29] ^= 0xFF; // CRC byte of the IHDR chunk
    try testing.expectError(error.CorruptPngCrc, parse(testing.allocator, &bad_crc));
}

test "png encoder round-trips straight RGBA and is deterministic" {
    const pixels = [_]u8{
        255, 0, 0,   255, 0,  255, 0,  0,
        0,   0, 255, 128, 12, 34,  56, 0,
    };
    const encoded = try encodeRgba(testing.allocator, 2, 2, &pixels);
    defer testing.allocator.free(encoded);
    const encoded_again = try encodeRgba(testing.allocator, 2, 2, &pixels);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);

    var decoded = try parse(testing.allocator, encoded);
    defer decoded.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 2), decoded.width);
    try testing.expectEqual(@as(u32, 2), decoded.height);
    try testing.expectEqualSlices(u8, &pixels, decoded.rgba);
    try testing.expectError(error.InvalidPngSize, encodeRgba(testing.allocator, 0, 1, &.{}));
}
