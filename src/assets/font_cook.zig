//! Offline TrueType -> cooked glyph atlas cooking.
//!
//! Fonts are baked into deterministic glyph records, metrics, kerning pairs, and coverage
//! atlas pages in an `AssetPack`. Runtime UI text can then measure and draw without a
//! TrueType parser; arbitrary requested logical sizes select the nearest baked raster size.

const std = @import("std");
const pack_mod = @import("pack.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const AssetPack = pack_mod.AssetPack;

const FontHandle = opaque {};
extern fn loomis_font_create(data: [*]const u8, length: c_int) ?*FontHandle;
extern fn loomis_font_destroy(font: *FontHandle) void;
extern fn loomis_font_metrics(font: *FontHandle, pixel_height: f32, ascent: *f32, descent: *f32, line_gap: *f32) c_int;
extern fn loomis_font_glyph_metrics(
    font: *FontHandle,
    pixel_height: f32,
    codepoint: c_uint,
    advance: *f32,
    x0: *c_int,
    y0: *c_int,
    x1: *c_int,
    y1: *c_int,
) c_int;
extern fn loomis_font_kerning(font: *FontHandle, pixel_height: f32, first: c_uint, second: c_uint) f32;
extern fn loomis_font_render_glyph(font: *FontHandle, pixel_height: f32, codepoint: c_uint, output: [*]u8, stride: c_int) c_int;

pub const default_pixel_sizes = [_]u16{ 12, 16, 20, 24, 32 };
const extra_codepoints = [_]u21{ 0x2013, 0x2014, 0x2022, 0x2026, 0x2713 };
const atlas_padding: u32 = 1;

pub const FontCookOptions = struct {
    pixel_sizes: []const u16 = &default_pixel_sizes,
    /// Empty uses printable ASCII, Latin-1, and a few punctuation/symbol glyphs.
    codepoints: []const u21 = &.{},
    include_latin1: bool = true,
    kerning: bool = true,
};

fn appendUniqueSorted(allocator: Allocator, list: *ArrayList(u21), value: u21) !void {
    for (list.items) |existing| {
        if (existing == value) return;
    }
    try list.append(allocator, value);
}

fn buildDefaultCodepoints(allocator: Allocator, include_latin1: bool) ![]u21 {
    var list: ArrayList(u21) = .empty;
    for (32..127) |value| try list.append(allocator, @intCast(value));
    if (include_latin1) {
        for (0xA0..0x100) |value| try list.append(allocator, @intCast(value));
    }
    for (extra_codepoints) |value| try appendUniqueSorted(allocator, &list, value);
    std.mem.sort(u21, list.items, {}, std.sort.asc(u21));
    return list.toOwnedSlice(allocator);
}

fn buildSortedSizes(allocator: Allocator, source: []const u16) ![]u16 {
    const result = try allocator.alloc(u16, source.len);
    @memcpy(result, source);
    std.mem.sort(u16, result, {}, std.sort.asc(u16));
    var write: usize = 0;
    for (result) |size| {
        if (size == 0 or size > 256) continue;
        if (write > 0 and result[write - 1] == size) continue;
        result[write] = size;
        write += 1;
    }
    if (write == 0) return error.InvalidFontCookOptions;
    return result[0..write];
}

const PageBuilder = struct {
    pixels: []u8,
    cursor_x: u32 = atlas_padding,
    cursor_y: u32 = atlas_padding,
    row_height: u32 = 0,
};

const AtlasBuilder = struct {
    allocator: Allocator,
    pages: ArrayList(PageBuilder) = .empty,
    page_width: u32,

    fn addPage(self: *AtlasBuilder) !usize {
        const pixels = try self.allocator.alloc(u8, @as(usize, self.page_width) * self.page_width);
        @memset(pixels, 0);
        try self.pages.append(self.allocator, .{ .pixels = pixels });
        return self.pages.items.len - 1;
    }

    fn place(self: *AtlasBuilder, width: u32, height: u32, alpha: []const u8) !struct { page: usize, x: u32, y: u32 } {
        if (width + atlas_padding * 2 > self.page_width or height + atlas_padding * 2 > self.page_width) {
            return error.GlyphTooLarge;
        }
        if (self.pages.items.len == 0) _ = try self.addPage();
        var page_index = self.pages.items.len - 1;
        var page = &self.pages.items[page_index];
        if (page.cursor_x + width + atlas_padding > self.page_width) {
            page.cursor_x = atlas_padding;
            page.cursor_y += page.row_height + atlas_padding;
            page.row_height = 0;
        }
        if (page.cursor_y + height + atlas_padding > self.page_width) {
            page_index = try self.addPage();
            page = &self.pages.items[page_index];
        }
        const x = page.cursor_x;
        const y = page.cursor_y;
        for (0..height) |row| {
            @memcpy(
                page.pixels[@intCast((y + @as(u32, @intCast(row))) * self.page_width + x)..][0..width],
                alpha[@intCast(row * width)..][0..width],
            );
        }
        page.cursor_x = x + width + atlas_padding;
        page.row_height = @max(page.row_height, height);
        return .{ .page = page_index, .x = x, .y = y };
    }

    fn finish(self: *AtlasBuilder, allocator: Allocator) ![]pack_mod.FontPage {
        const pages = try allocator.alloc(pack_mod.FontPage, self.pages.items.len);
        for (self.pages.items, 0..) |page, index| {
            pages[index] = .{
                .width = self.page_width,
                .height = self.page_width,
                .alpha = page.pixels,
            };
        }
        return pages;
    }
};

/// Rasterise a TrueType/OpenType font into an `AssetPack` font asset.
pub fn cookFont(pack: *AssetPack, name: []const u8, ttf_bytes: []const u8, options: FontCookOptions) !void {
    if (name.len == 0 or ttf_bytes.len == 0 or ttf_bytes.len > std.math.maxInt(c_int)) return error.InvalidFontData;
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const allocator = arena_state.allocator();

    const handle = loomis_font_create(ttf_bytes.ptr, @intCast(ttf_bytes.len)) orelse return error.InvalidFontData;
    defer loomis_font_destroy(handle);

    const sizes = try buildSortedSizes(allocator, options.pixel_sizes);
    const codepoints = if (options.codepoints.len != 0)
        try allocator.dupe(u21, options.codepoints)
    else
        try buildDefaultCodepoints(allocator, options.include_latin1);
    if (codepoints.len == 0) return error.InvalidFontCookOptions;
    std.mem.sort(u21, codepoints, {}, std.sort.asc(u21));

    // Kerning is baked for the default printable ASCII subset unless explicit codepoints were
    // supplied, keeping large Unicode ranges cheap to cook.
    var kerning_codepoints: []u21 = codepoints;
    if (options.codepoints.len == 0) {
        var ascii: ArrayList(u21) = .empty;
        for (codepoints) |codepoint| {
            if (codepoint >= 32 and codepoint <= 126) try ascii.append(allocator, codepoint);
        }
        kerning_codepoints = try ascii.toOwnedSlice(allocator);
    }

    var metrics_list: ArrayList(pack_mod.FontSizeMetric) = .empty;
    var glyph_list: ArrayList(pack_mod.FontGlyph) = .empty;
    var kerning_list: ArrayList(pack_mod.FontKerning) = .empty;
    var atlas: AtlasBuilder = .{ .allocator = allocator, .page_width = pack_mod.font_atlas_page_size };

    for (sizes) |size| {
        const pixel_height: f32 = @floatFromInt(size);
        var ascent: f32 = 0;
        var descent: f32 = 0;
        var line_gap: f32 = 0;
        if (loomis_font_metrics(handle, pixel_height, &ascent, &descent, &line_gap) == 0) return error.InvalidFontData;
        try metrics_list.append(allocator, .{
            .raster_px = size,
            .ascent = ascent,
            .descent = descent,
            .line_gap = line_gap,
        });

        for (codepoints) |codepoint| {
            var advance: f32 = 0;
            var x0: c_int = 0;
            var y0: c_int = 0;
            var x1: c_int = 0;
            var y1: c_int = 0;
            if (loomis_font_glyph_metrics(handle, pixel_height, @intCast(codepoint), &advance, &x0, &y0, &x1, &y1) == 0) {
                return error.InvalidFontData;
            }
            const width_i = @max(x1 - x0, 0);
            const height_i = @max(y1 - y0, 0);
            if (width_i > std.math.maxInt(u16) or height_i > std.math.maxInt(u16)) return error.GlyphTooLarge;
            var glyph = pack_mod.FontGlyph{
                .raster_px = size,
                .codepoint = codepoint,
                .advance = @max(advance, 0),
                .xoff = @intCast(std.math.clamp(x0, std.math.minInt(i16), std.math.maxInt(i16))),
                .yoff = @intCast(std.math.clamp(y0, std.math.minInt(i16), std.math.maxInt(i16))),
                .width = @intCast(width_i),
                .height = @intCast(height_i),
                .page = 0,
                .atlas_x = 0,
                .atlas_y = 0,
            };
            if (width_i > 0 and height_i > 0) {
                const width: u32 = @intCast(width_i);
                const height: u32 = @intCast(height_i);
                const alpha = try allocator.alloc(u8, @as(usize, width) * height);
                @memset(alpha, 0);
                _ = loomis_font_render_glyph(handle, pixel_height, @intCast(codepoint), alpha.ptr, @intCast(width));
                const placed = try atlas.place(width, height, alpha);
                glyph.page = @intCast(placed.page);
                glyph.atlas_x = @intCast(placed.x);
                glyph.atlas_y = @intCast(placed.y);
            }
            try glyph_list.append(allocator, glyph);
        }

        if (options.kerning and kerning_codepoints.len > 1) {
            for (kerning_codepoints) |first| {
                for (kerning_codepoints) |second| {
                    const amount = loomis_font_kerning(handle, pixel_height, @intCast(first), @intCast(second));
                    if (amount != 0 and std.math.isFinite(amount)) {
                        try kerning_list.append(allocator, .{
                            .raster_px = size,
                            .first = first,
                            .second = second,
                            .amount = amount,
                        });
                    }
                }
            }
        }
    }

    const pages = try atlas.finish(allocator);
    try pack.addFont(.{
        .name = name,
        .sizes = metrics_list.items,
        .glyphs = glyph_list.items,
        .kerning = kerning_list.items,
        .pages = pages,
    });
}

const testing = std.testing;

test "font cooking bakes deterministic glyphs and cooked FontProvider matches TTF" {
    const font_path = "apps/editor/assets/LatoLatin-Regular.ttf";
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, font_path, testing.allocator, .limited(8 * 1024 * 1024));
    defer testing.allocator.free(bytes);

    const codepoints = [_]u21{ ' ', 'A', 'V', 'C', 'a', 'e', 'f', 0x00E9, 0x2713 };
    var pack = AssetPack.init(testing.allocator);
    defer pack.deinit();
    try cookFont(&pack, "ui", bytes, .{
        .pixel_sizes = &.{ 32, 16 },
        .codepoints = &codepoints,
    });
    const cooked_asset = pack.findFont("ui").?;
    try testing.expectEqual(@as(usize, 2), cooked_asset.sizes.len);
    try testing.expectEqual(@as(usize, codepoints.len * 2), cooked_asset.glyphs.len);
    try testing.expect(cooked_asset.pages.len >= 1);
    try testing.expect(cooked_asset.findGlyph(16, 'A') != null);
    try testing.expect(cooked_asset.findGlyph(32, 'A') != null);
    try testing.expect(cooked_asset.findGlyph(16, 'f') != null);

    const encoded = try pack.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    var decoded = try pack_mod.AssetPack.decode(testing.allocator, encoded);
    defer decoded.deinit();
    const encoded_again = try decoded.encode(testing.allocator);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);

    const font = decoded.findFont("ui").?;
    var ttf = try @import("../ui/text.zig").FontProvider.init(testing.allocator, bytes);
    defer ttf.deinit();
    var cooked = try @import("../ui/text.zig").FontProvider.initCooked(testing.allocator, font);
    defer cooked.deinit();
    try testing.expect(ttf.loaded());
    try testing.expect(cooked.loaded() and cooked.cookedLoaded());

    for ([_]u16{ 16, 32 }) |size| {
        const pixel_size: f32 = @floatFromInt(size);
        const expected_metrics = ttf.verticalMetrics(0, pixel_size);
        const actual_metrics = cooked.verticalMetrics(0, pixel_size);
        try testing.expectApproxEqAbs(expected_metrics.ascent, actual_metrics.ascent, 0.001);
        try testing.expectApproxEqAbs(expected_metrics.descent, actual_metrics.descent, 0.001);
        try testing.expectApproxEqAbs(expected_metrics.line_gap, actual_metrics.line_gap, 0.001);

        const sample = "AV Cafe \u{00E9} \u{2713}";
        try testing.expectApproxEqAbs(ttf.rangeWidth(0, pixel_size, sample), cooked.rangeWidth(0, pixel_size, sample), 0.05);
        for (codepoints) |codepoint| {
            try testing.expectApproxEqAbs(
                ttf.glyphAdvance(0, pixel_size, codepoint),
                cooked.glyphAdvance(0, pixel_size, codepoint),
                0.01,
            );
        }

        const expected_glyph = try ttf.ensureGlyph(0, pixel_size, 1, 'A');
        const actual_glyph = try cooked.ensureGlyph(0, pixel_size, 1, 'A');
        try testing.expect(actual_glyph.width_px > 0 and actual_glyph.height_px > 0);
        try testing.expectApproxEqAbs(expected_glyph.width_px, actual_glyph.width_px, 0.001);
        try testing.expectApproxEqAbs(expected_glyph.height_px, actual_glyph.height_px, 0.001);
        try testing.expectApproxEqAbs(expected_glyph.xoff_px, actual_glyph.xoff_px, 0.001);
        try testing.expectApproxEqAbs(expected_glyph.yoff_px, actual_glyph.yoff_px, 0.001);
        try testing.expect(actual_glyph.u1 > actual_glyph.u0 and actual_glyph.v1 > actual_glyph.v0);
    }

    // DPR-scaled requests pick the baked 32px glyph for 16px logical text at 2x and divide
    // back to logical sizes in the renderer; the raw physical bounds match TTF at 32px.
    const ttf_dpr = try ttf.ensureGlyph(0, 16, 2, 'A');
    const cooked_dpr = try cooked.ensureGlyph(0, 16, 2, 'A');
    try testing.expectApproxEqAbs(ttf_dpr.width_px, cooked_dpr.width_px, 0.001);
    try testing.expectApproxEqAbs(ttf_dpr.height_px, cooked_dpr.height_px, 0.001);

    const page = cooked.pages.items[0];
    var coverage: usize = 0;
    for (page.pixels, 0..) |pixel, index| {
        if (index % 4 == 3 and pixel != 0) coverage += 1;
    }
    try testing.expect(coverage > 10);
}

test "font cooking rejects invalid fonts and options" {
    var pack = AssetPack.init(testing.allocator);
    defer pack.deinit();
    try testing.expectError(error.InvalidFontData, cookFont(&pack, "bad", "not a font", .{ .pixel_sizes = &.{16} }));
    try testing.expectError(error.InvalidFontData, cookFont(&pack, "", "not a font", .{ .pixel_sizes = &.{16} }));
}
