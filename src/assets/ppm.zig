//! Minimal binary PPM (P6) texture importer producing RGBA8 pixels.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Image = struct {
    width: u32,
    height: u32,
    rgba: []u8,

    pub fn deinit(self: *Image, allocator: Allocator) void {
        allocator.free(self.rgba);
        self.* = undefined;
    }
};

fn nextHeaderToken(bytes: []const u8, cursor: *usize) ![]const u8 {
    while (cursor.* < bytes.len) {
        if (bytes[cursor.*] == '#') {
            while (cursor.* < bytes.len and bytes[cursor.*] != '\n') cursor.* += 1;
        } else if (std.ascii.isWhitespace(bytes[cursor.*])) {
            cursor.* += 1;
        } else break;
    }
    if (cursor.* >= bytes.len) return error.PpmUnexpectedEnd;
    const start = cursor.*;
    while (cursor.* < bytes.len and !std.ascii.isWhitespace(bytes[cursor.*]) and bytes[cursor.*] != '#') cursor.* += 1;
    return bytes[start..cursor.*];
}

pub fn parse(allocator: Allocator, bytes: []const u8) !Image {
    var cursor: usize = 0;
    const format = try nextHeaderToken(bytes, &cursor);
    if (!std.mem.eql(u8, format, "P6")) return error.UnsupportedPpmFormat;
    const width = std.fmt.parseInt(u32, try nextHeaderToken(bytes, &cursor), 10) catch return error.InvalidPpmHeader;
    const height = std.fmt.parseInt(u32, try nextHeaderToken(bytes, &cursor), 10) catch return error.InvalidPpmHeader;
    const max_value = std.fmt.parseInt(u32, try nextHeaderToken(bytes, &cursor), 10) catch return error.InvalidPpmHeader;
    if (width == 0 or height == 0) return error.InvalidPpmHeader;
    if (max_value == 0 or max_value > 255) return error.UnsupportedPpmMaxValue;
    if (cursor >= bytes.len or !std.ascii.isWhitespace(bytes[cursor])) return error.InvalidPpmHeader;
    // Exactly one whitespace byte separates the header from the raster. Treat CRLF as one.
    if (bytes[cursor] == '\r' and cursor + 1 < bytes.len and bytes[cursor + 1] == '\n') {
        cursor += 2;
    } else {
        cursor += 1;
    }

    const pixel_count = @as(u64, width) * @as(u64, height);
    const rgb_bytes = pixel_count * 3;
    if (rgb_bytes > bytes.len - cursor) return error.PpmUnexpectedEnd;
    const rgba = try allocator.alloc(u8, @intCast(pixel_count * 4));
    errdefer allocator.free(rgba);
    const raster = bytes[cursor .. cursor + @as(usize, @intCast(rgb_bytes))];
    for (0..@intCast(pixel_count)) |pixel| {
        rgba[pixel * 4] = raster[pixel * 3];
        rgba[pixel * 4 + 1] = raster[pixel * 3 + 1];
        rgba[pixel * 4 + 2] = raster[pixel * 3 + 2];
        rgba[pixel * 4 + 3] = 255;
    }
    return .{ .width = width, .height = height, .rgba = rgba };
}

const testing = std.testing;

test "PPM parser reads comments, dimensions, and RGB -> RGBA bytes" {
    const source = "P6\n# tiny image\n2 1\n255\n" ++ [_]u8{ 255, 0, 0, 0, 128, 255 };
    var image = try parse(testing.allocator, source);
    defer image.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 2), image.width);
    try testing.expectEqual(@as(u32, 1), image.height);
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 128, 255, 255 }, image.rgba);
}

test "PPM parser rejects other formats and truncated raster data" {
    try testing.expectError(error.UnsupportedPpmFormat, parse(testing.allocator, "P3\n1 1\n255\n0 0 0\n"));
    try testing.expectError(error.PpmUnexpectedEnd, parse(testing.allocator, "P6\n2 2\n255\nabc"));
    try testing.expectError(error.InvalidPpmHeader, parse(testing.allocator, "P6\n0 2\n255\n"));
}

/// Parse a binary PGM (P5) with max value <= 255 into RGBA where alpha is luminance and RGB
/// is white, suitable for alpha-mask font atlases.
pub fn parsePgm(allocator: Allocator, bytes: []const u8) !Image {
    var cursor: usize = 0;
    const format = try nextHeaderToken(bytes, &cursor);
    if (!std.mem.eql(u8, format, "P5")) return error.UnsupportedPgmFormat;
    const width = std.fmt.parseInt(u32, try nextHeaderToken(bytes, &cursor), 10) catch return error.InvalidPgmHeader;
    const height = std.fmt.parseInt(u32, try nextHeaderToken(bytes, &cursor), 10) catch return error.InvalidPgmHeader;
    const max_value = std.fmt.parseInt(u32, try nextHeaderToken(bytes, &cursor), 10) catch return error.InvalidPgmHeader;
    if (width == 0 or height == 0) return error.InvalidPgmHeader;
    if (max_value == 0 or max_value > 255) return error.UnsupportedPgmMaxValue;
    if (cursor >= bytes.len or !std.ascii.isWhitespace(bytes[cursor])) return error.InvalidPgmHeader;
    if (bytes[cursor] == '\r' and cursor + 1 < bytes.len and bytes[cursor + 1] == '\n') {
        cursor += 2;
    } else {
        cursor += 1;
    }

    const pixel_count = @as(u64, width) * @as(u64, height);
    if (pixel_count > bytes.len - cursor) return error.PgmUnexpectedEnd;
    const count: usize = @intCast(pixel_count);
    const rgba = try allocator.alloc(u8, count * 4);
    errdefer allocator.free(rgba);
    const raster = bytes[cursor .. cursor + count];
    for (0..count) |pixel| {
        const alpha_u32 = @as(u32, raster[pixel]) * 255 / max_value;
        rgba[pixel * 4] = 255;
        rgba[pixel * 4 + 1] = 255;
        rgba[pixel * 4 + 2] = 255;
        rgba[pixel * 4 + 3] = @intCast(alpha_u32);
    }
    return .{ .width = width, .height = height, .rgba = rgba };
}

test "PGM parser creates a white alpha mask from luminance" {
    const source = "P5\n2 1\n255\n" ++ [_]u8{ 0, 255 };
    var image = try parsePgm(testing.allocator, source);
    defer image.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 0, 255, 255, 255, 255 }, image.rgba);
    try testing.expectError(error.UnsupportedPgmFormat, parsePgm(testing.allocator, "P6\n1 1\n255\nabc"));
}
