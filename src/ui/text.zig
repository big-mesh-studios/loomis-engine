//! Engine font provider and text layout for UI components.
//!
//! TrueType decoding/rasterisation is isolated behind a small C wrapper over the vendored
//! stb_truetype header (`font_stb.c`). Layout is UTF-8, logical-pixel based, and deterministic;
//! raster glyphs are cached into atlas pages keyed by font, physical pixel height, and
//! codepoint. The provider is also usable headlessly (measurement and glyph coverage tests)
//! without a GL context; pages upload to the RHI only when a renderer prepares them.

const std = @import("std");
const components = @import("components.zig");
const rhi = @import("../render/rhi.zig");
const types = @import("../render/types.zig");
const pack_mod = @import("../assets/pack.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const FontHandle = opaque {};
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

pub const atlas_page_size: u32 = 1024;
const atlas_padding: u32 = 1;

pub const Glyph = struct {
    width_px: f32 = 0,
    height_px: f32 = 0,
    xoff_px: f32 = 0,
    yoff_px: f32 = 0,
    u0: f32 = 0,
    v0: f32 = 0,
    u1: f32 = 0,
    v1: f32 = 0,
    page: u16 = 0,
};

const AtlasPage = struct {
    width: u32 = atlas_page_size,
    height: u32 = atlas_page_size,
    pixels: []u8,
    cursor_x: u32 = atlas_padding,
    cursor_y: u32 = atlas_padding,
    row_height: u32 = 0,
    dirty: bool = true,
    handle: types.TextureHandle = .{},
};

const CookedFont = struct {
    sizes: []pack_mod.FontSizeMetric,
    glyphs: []pack_mod.FontGlyph,
    kerning: []pack_mod.FontKerning,
    /// Hash lookups by (raster_px, codepoint) and (raster_px, first, second). Cooked packs
    /// contain hundreds to thousands of entries; measuring text must not linearly scan them
    /// on every character of every frame.
    glyph_index: std.AutoHashMapUnmanaged(u64, usize) = .empty,
    kerning_index: std.AutoHashMapUnmanaged(u64, usize) = .empty,

    fn glyphKey(raster_px: u16, codepoint: u32) u64 {
        return (@as(u64, raster_px) << 32) | @as(u64, codepoint);
    }

    fn kerningKey(raster_px: u16, first: u32, second: u32) u64 {
        return (@as(u64, raster_px) << 42) |
            (@as(u64, first & 0x1F_FFFF) << 21) |
            @as(u64, second & 0x1F_FFFF);
    }

    fn init(allocator: Allocator, asset: *const pack_mod.FontAsset) !CookedFont {
        const sizes = try allocator.dupe(pack_mod.FontSizeMetric, asset.sizes);
        errdefer allocator.free(sizes);
        const glyphs = try allocator.dupe(pack_mod.FontGlyph, asset.glyphs);
        errdefer allocator.free(glyphs);
        const kerning_pairs = try allocator.dupe(pack_mod.FontKerning, asset.kerning);
        errdefer allocator.free(kerning_pairs);
        var glyph_index: std.AutoHashMapUnmanaged(u64, usize) = .empty;
        errdefer glyph_index.deinit(allocator);
        try glyph_index.ensureTotalCapacity(allocator, @intCast(glyphs.len));
        for (glyphs, 0..) |glyph, index| {
            try glyph_index.put(allocator, glyphKey(glyph.raster_px, glyph.codepoint), index);
        }
        var kerning_index: std.AutoHashMapUnmanaged(u64, usize) = .empty;
        errdefer kerning_index.deinit(allocator);
        try kerning_index.ensureTotalCapacity(allocator, @intCast(kerning_pairs.len));
        for (kerning_pairs, 0..) |pair, index| {
            try kerning_index.put(allocator, kerningKey(pair.raster_px, pair.first, pair.second), index);
        }
        return .{
            .sizes = sizes,
            .glyphs = glyphs,
            .kerning = kerning_pairs,
            .glyph_index = glyph_index,
            .kerning_index = kerning_index,
        };
    }

    fn deinit(self: *CookedFont, allocator: Allocator) void {
        self.glyph_index.deinit(allocator);
        self.kerning_index.deinit(allocator);
        allocator.free(self.sizes);
        allocator.free(self.glyphs);
        allocator.free(self.kerning);
        self.* = undefined;
    }
};

pub const GlyphRun = struct {
    glyph: Glyph,
    rect: []const u8,
};

pub const Line = struct {
    start: usize = 0,
    end: usize = 0,
    width: f32 = 0,
    truncated: bool = false,
};

pub const TextMetrics = struct {
    width: f32 = 0,
    height: f32 = 0,
    line_count: u32 = 0,
};

pub const VerticalMetrics = struct {
    ascent: f32,
    descent: f32,
    line_gap: f32,
    line_height: f32,
};

pub const FontProvider = struct {
    allocator: Allocator,
    font_bytes: []u8 = &.{},
    handle: ?*FontHandle = null,
    cooked: ?CookedFont = null,
    pages: ArrayList(AtlasPage) = .empty,
    glyphs: std.AutoHashMapUnmanaged(u64, Glyph) = .empty,

    pub fn init(allocator: Allocator, font_bytes: []const u8) !FontProvider {
        var provider = FontProvider{ .allocator = allocator };
        errdefer provider.deinit();
        if (font_bytes.len > 0 and font_bytes.len <= std.math.maxInt(c_int)) {
            provider.font_bytes = try allocator.dupe(u8, font_bytes);
            provider.handle = loomis_font_create(provider.font_bytes.ptr, @intCast(provider.font_bytes.len));
        }
        return provider;
    }

    /// Initialise from a cooked font asset. Pages are expanded to RGBA atlas pages ready for
    /// RHI upload; glyph and metric metadata is copied so the source AssetPack may be freed.
    pub fn initCooked(allocator: Allocator, asset: *const pack_mod.FontAsset) !FontProvider {
        var provider = FontProvider{ .allocator = allocator };
        errdefer provider.deinit();
        if (asset.sizes.len == 0 or asset.glyphs.len == 0) return error.InvalidFontData;
        provider.cooked = try CookedFont.init(allocator, asset);
        for (asset.pages) |source_page| {
            if (source_page.width == 0 or source_page.height == 0) return error.InvalidFontData;
            if (source_page.alpha.len != @as(usize, source_page.width) * source_page.height) return error.InvalidFontData;
            const pixels = try allocator.alloc(u8, @as(usize, source_page.width) * source_page.height * 4);
            errdefer allocator.free(pixels);
            for (source_page.alpha, 0..) |coverage, index| {
                pixels[index * 4 + 0] = 255;
                pixels[index * 4 + 1] = 255;
                pixels[index * 4 + 2] = 255;
                pixels[index * 4 + 3] = coverage;
            }
            try provider.pages.append(allocator, .{
                .width = source_page.width,
                .height = source_page.height,
                .pixels = pixels,
                .dirty = true,
            });
        }
        return provider;
    }

    pub fn deinit(self: *FontProvider) void {
        if (self.handle) |handle| loomis_font_destroy(handle);
        self.handle = null;
        if (self.cooked) |*cooked| {
            cooked.deinit(self.allocator);
            self.cooked = null;
        }
        if (self.font_bytes.len != 0) self.allocator.free(self.font_bytes);
        self.font_bytes = &.{};
        for (self.pages.items) |*page| self.allocator.free(page.pixels);
        self.pages.deinit(self.allocator);
        self.glyphs.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn loaded(self: *const FontProvider) bool {
        return self.handle != null or self.cooked != null;
    }

    pub fn cookedLoaded(self: *const FontProvider) bool {
        return self.cooked != null;
    }

    fn selectCookedSize(self: *const FontProvider, raster_px: f32) ?struct { size: pack_mod.FontSizeMetric, factor: f32 } {
        const cooked = self.cooked orelse return null;
        if (cooked.sizes.len == 0) return null;
        const target = std.math.clamp(raster_px, 1.0, 256.0);
        var best = cooked.sizes[0];
        var best_delta = @abs(@as(f32, @floatFromInt(best.raster_px)) - target);
        for (cooked.sizes[1..]) |metric| {
            const delta = @abs(@as(f32, @floatFromInt(metric.raster_px)) - target);
            if (delta < best_delta) {
                best = metric;
                best_delta = delta;
            }
        }
        return .{
            .size = best,
            .factor = target / @as(f32, @floatFromInt(best.raster_px)),
        };
    }

    fn cookedGlyph(self: *const FontProvider, raster_px: u16, codepoint: u21) ?*const pack_mod.FontGlyph {
        const cooked = if (self.cooked) |*value| value else return null;
        const index = cooked.glyph_index.get(CookedFont.glyphKey(raster_px, codepoint)) orelse return null;
        return &cooked.glyphs[index];
    }

    pub fn pageCount(self: *const FontProvider) usize {
        return self.pages.items.len;
    }

    pub fn pageTexture(self: *const FontProvider, page: usize) types.TextureHandle {
        if (page >= self.pages.items.len) return .{};
        return self.pages.items[page].handle;
    }

    pub fn verticalMetrics(self: *const FontProvider, font_id: u32, pixel_size: f32) VerticalMetrics {
        _ = font_id;
        const size = @max(pixel_size, 1.0);
        if (self.selectCookedSize(size)) |selected| {
            const ascent = selected.size.ascent * selected.factor;
            const descent = selected.size.descent * selected.factor;
            const gap = selected.size.line_gap * selected.factor;
            const height = @max(ascent - descent + gap, size * 0.75);
            return .{ .ascent = ascent, .descent = descent, .line_gap = gap, .line_height = height };
        }
        if (self.handle) |handle| {
            var ascent: f32 = 0;
            var descent: f32 = 0;
            var gap: f32 = 0;
            if (loomis_font_metrics(handle, size, &ascent, &descent, &gap) != 0) {
                const height = @max(ascent - descent + gap, size * 0.75);
                return .{ .ascent = ascent, .descent = descent, .line_gap = gap, .line_height = height };
            }
        }
        const ascent = size * 0.8;
        const descent = -size * 0.2;
        return .{ .ascent = ascent, .descent = descent, .line_gap = size * 0.2, .line_height = size * 1.2 };
    }

    pub fn glyphAdvance(self: *const FontProvider, font_id: u32, pixel_size: f32, codepoint: u21) f32 {
        _ = font_id;
        const size = @max(pixel_size, 1.0);
        if (self.selectCookedSize(size)) |selected| {
            if (self.cookedGlyph(selected.size.raster_px, codepoint)) |glyph| {
                return @max(glyph.advance * selected.factor, 0);
            }
            if (codepoint == ' ') return size * 0.33;
            if (codepoint == '\t') return size * 1.32;
            return size * 0.6;
        }
        if (self.handle) |handle| {
            var advance: f32 = 0;
            var x0: c_int = 0;
            var y0: c_int = 0;
            var x1: c_int = 0;
            var y1: c_int = 0;
            if (loomis_font_glyph_metrics(handle, @max(pixel_size, 1.0), @intCast(codepoint), &advance, &x0, &y0, &x1, &y1) != 0) {
                return @max(advance, 0);
            }
        }
        if (codepoint == ' ') return @max(pixel_size, 1.0) * 0.33;
        if (codepoint == '\t') return @max(pixel_size, 1.0) * 1.32;
        return @max(pixel_size, 1.0) * 0.6;
    }

    fn kerning(self: *const FontProvider, font_id: u32, pixel_size: f32, first: u21, second: u21) f32 {
        _ = font_id;
        const size = @max(pixel_size, 1.0);
        if (self.selectCookedSize(size)) |selected| {
            const cooked = if (self.cooked) |*value| value else return 0;
            const index = cooked.kerning_index.get(CookedFont.kerningKey(selected.size.raster_px, first, second)) orelse return 0;
            return cooked.kerning[index].amount * selected.factor;
        }
        const handle = self.handle orelse return 0;
        return loomis_font_kerning(handle, size, @intCast(first), @intCast(second));
    }

    pub fn codepointAdvance(self: *const FontProvider, font_id: u32, pixel_size: f32, previous: ?u21, codepoint: u21) f32 {
        var advance = self.glyphAdvance(font_id, pixel_size, codepoint);
        if (previous) |prev| advance += self.kerning(font_id, pixel_size, prev, codepoint);
        return advance;
    }

    pub fn rangeWidth(self: *const FontProvider, font_id: u32, pixel_size: f32, text: []const u8) f32 {
        var width: f32 = 0;
        var previous: ?u21 = null;
        var index: usize = 0;
        while (index < text.len) {
            const decoded = decodeNext(text, index);
            width += self.codepointAdvance(font_id, pixel_size, previous, decoded.codepoint);
            previous = decoded.codepoint;
            index += decoded.length;
        }
        return width;
    }

    /// Break `text` into logical-pixel lines constrained to `max_width`. The returned line
    /// ranges are byte offsets into `text`; `out` owns its storage. A non-positive or infinite
    /// `max_width` disables wrapping.
    pub fn layoutLines(
        self: *const FontProvider,
        allocator: Allocator,
        text: []const u8,
        font_id: u32,
        pixel_size: f32,
        wrap: bool,
        overflow: components.TextOverflow,
        max_width: f32,
        out: *ArrayList(Line),
    ) !void {
        out.clearRetainingCapacity();
        const size = @max(pixel_size, 1.0);
        const width_limit = if ((wrap or overflow == .ellipsis) and std.math.isFinite(max_width) and max_width > 0)
            max_width
        else
            std.math.inf(f32);
        var paragraph_start: usize = 0;
        var index: usize = 0;

        while (index <= text.len) {
            const at_end = index == text.len;
            const is_newline = !at_end and text[index] == '\n';
            if (at_end or is_newline) {
                try self.layoutParagraph(allocator, text[paragraph_start..index], font_id, size, wrap, overflow, width_limit, out);
                if (at_end) break;
                index += 1;
                paragraph_start = index;
                continue;
            }
            index += 1;
        }
    }

    fn layoutParagraph(
        self: *const FontProvider,
        allocator: Allocator,
        paragraph: []const u8,
        font_id: u32,
        pixel_size: f32,
        wrap: bool,
        overflow: components.TextOverflow,
        width_limit: f32,
        out: *ArrayList(Line),
    ) !void {
        if (paragraph.len == 0) {
            try out.append(allocator, .{ .start = 0, .end = 0 });
            return;
        }
        if (!wrap or !std.math.isFinite(width_limit) or width_limit <= 0) {
            try appendLineWithOverflow(self, allocator, paragraph, 0, paragraph.len, font_id, pixel_size, overflow, width_limit, out);
            return;
        }

        var line_start: usize = 0;
        var index: usize = 0;
        var previous: ?u21 = null;
        var line_width: f32 = 0;
        var break_end: ?usize = null;
        var break_next: ?usize = null;

        while (index < paragraph.len) {
            const decoded = decodeNext(paragraph, index);
            const next_index = index + decoded.length;
            const is_space = decoded.codepoint == ' ' or decoded.codepoint == '\t';
            if (is_space) {
                break_end = index;
                break_next = next_index;
            }
            var advance = self.codepointAdvance(font_id, pixel_size, previous, decoded.codepoint);
            if (line_width + advance > width_limit + 0.001 and index > line_start) {
                if (break_end != null and break_end.? > line_start and break_next != null) {
                    const line_end = break_end.?;
                    try appendLineWithOverflow(self, allocator, paragraph, line_start, line_end, font_id, pixel_size, overflow, width_limit, out);
                    line_start = break_next.?;
                    break_end = null;
                    break_next = null;
                    previous = null;
                    line_width = 0;
                    // Re-scan the remainder of the current line up to `next_index`.
                    var recompute = line_start;
                    while (recompute < next_index) {
                        const red = decodeNext(paragraph, recompute);
                        advance = self.codepointAdvance(font_id, pixel_size, previous, red.codepoint);
                        line_width += advance;
                        previous = red.codepoint;
                        if (red.codepoint == ' ' or red.codepoint == '\t') {
                            break_end = recompute;
                            break_next = recompute + red.length;
                        }
                        recompute += red.length;
                    }
                    index = next_index;
                    continue;
                }
                try appendLineWithOverflow(self, allocator, paragraph, line_start, index, font_id, pixel_size, overflow, width_limit, out);
                line_start = index;
                previous = null;
                line_width = 0;
                if (is_space) {
                    break_end = null;
                    break_next = null;
                    index = next_index;
                    continue;
                }
                advance = self.codepointAdvance(font_id, pixel_size, previous, decoded.codepoint);
            }
            line_width += advance;
            previous = decoded.codepoint;
            index = next_index;
        }

        if (line_start < paragraph.len or out.items.len == 0) {
            try appendLineWithOverflow(self, allocator, paragraph, line_start, paragraph.len, font_id, pixel_size, overflow, width_limit, out);
        }
    }

    pub fn measure(
        self: *const FontProvider,
        allocator: Allocator,
        text: []const u8,
        font_id: u32,
        pixel_size: f32,
        line_height: f32,
        wrap: bool,
        overflow: components.TextOverflow,
        max_width: f32,
    ) !TextMetrics {
        var lines: ArrayList(Line) = .empty;
        defer lines.deinit(allocator);
        try self.layoutLines(allocator, text, font_id, pixel_size, wrap, overflow, max_width, &lines);
        var width: f32 = 0;
        for (lines.items) |line| width = @max(width, line.width);
        const metrics = self.verticalMetrics(font_id, pixel_size);
        const resolved_line_height = if (line_height > 0) line_height else metrics.line_height;
        const count: u32 = @intCast(@max(lines.items.len, 1));
        return .{
            .width = width,
            .height = resolved_line_height * @as(f32, @floatFromInt(count)),
            .line_count = count,
        };
    }

    fn glyphCacheKey(font_id: u32, raster_px: u32, codepoint: u21) u64 {
        return (@as(u64, font_id & 0xFF) << 56) |
            (@as(u64, raster_px & 0xFFFF) << 32) |
            @as(u64, codepoint);
    }

    /// Ensure a glyph is rasterised into an atlas page at the physical pixel height selected
    /// by `pixel_size * dp_ratio`. Safe to call headlessly; GPU pages are uploaded later.
    pub fn ensureGlyph(self: *FontProvider, font_id: u32, pixel_size: f32, dp_ratio: f32, codepoint: u21) !Glyph {
        const ratio = if (std.math.isFinite(dp_ratio) and dp_ratio > 0) dp_ratio else 1.0;
        const raster_float = std.math.clamp(@round(@max(pixel_size, 1.0) * ratio), 1.0, 256.0);
        const raster_px: u32 = @intFromFloat(raster_float);
        const key = glyphCacheKey(font_id, raster_px, codepoint);
        if (self.glyphs.get(key)) |existing| return existing;

        if (self.selectCookedSize(raster_float)) |selected| {
            var glyph = Glyph{};
            if (self.cookedGlyph(selected.size.raster_px, codepoint)) |source_glyph| {
                glyph.width_px = @as(f32, @floatFromInt(source_glyph.width)) * selected.factor;
                glyph.height_px = @as(f32, @floatFromInt(source_glyph.height)) * selected.factor;
                glyph.xoff_px = @as(f32, @floatFromInt(source_glyph.xoff)) * selected.factor;
                glyph.yoff_px = @as(f32, @floatFromInt(source_glyph.yoff)) * selected.factor;
                if (source_glyph.width > 0 and source_glyph.height > 0 and source_glyph.page < self.pages.items.len) {
                    const page = self.pages.items[source_glyph.page];
                    const page_width: f32 = @floatFromInt(page.width);
                    const page_height: f32 = @floatFromInt(page.height);
                    glyph.page = source_glyph.page;
                    glyph.u0 = @as(f32, @floatFromInt(source_glyph.atlas_x)) / page_width;
                    glyph.v0 = @as(f32, @floatFromInt(source_glyph.atlas_y)) / page_height;
                    glyph.u1 = @as(f32, @floatFromInt(source_glyph.atlas_x + source_glyph.width)) / page_width;
                    glyph.v1 = @as(f32, @floatFromInt(source_glyph.atlas_y + source_glyph.height)) / page_height;
                }
            }
            try self.glyphs.put(self.allocator, key, glyph);
            return glyph;
        }

        var x0: c_int = 0;
        var y0: c_int = 0;
        var x1: c_int = 0;
        var y1: c_int = 0;
        if (self.handle) |handle| {
            var advance: f32 = 0;
            _ = loomis_font_glyph_metrics(handle, raster_float, @intCast(codepoint), &advance, &x0, &y0, &x1, &y1);
        }
        const width_i = @max(x1 - x0, 0);
        const height_i = @max(y1 - y0, 0);
        var glyph = Glyph{
            .width_px = @floatFromInt(width_i),
            .height_px = @floatFromInt(height_i),
            .xoff_px = @floatFromInt(x0),
            .yoff_px = @floatFromInt(y0),
        };

        if (self.handle != null and width_i > 0 and height_i > 0) {
            const width: u32 = @intCast(width_i);
            const height: u32 = @intCast(height_i);
            if (width + atlas_padding * 2 <= atlas_page_size and height + atlas_padding * 2 <= atlas_page_size) {
                const page_index = try self.allocateGlyphRect(width, height);
                const page = &self.pages.items[page_index];
                const x = page.cursor_x;
                const y = page.cursor_y;
                const alpha = try self.allocator.alloc(u8, width * height);
                defer self.allocator.free(alpha);
                @memset(alpha, 0);
                _ = loomis_font_render_glyph(self.handle.?, raster_float, @intCast(codepoint), alpha.ptr, @intCast(width));
                for (0..height) |row| {
                    for (0..width) |column| {
                        const alpha_value = alpha[row * width + column];
                        const dst = ((y + row) * page.width + (x + column)) * 4;
                        page.pixels[dst + 0] = 255;
                        page.pixels[dst + 1] = 255;
                        page.pixels[dst + 2] = 255;
                        page.pixels[dst + 3] = alpha_value;
                    }
                }
                page.cursor_x = x + width + atlas_padding;
                page.dirty = true;
                glyph.page = @intCast(page_index);
                glyph.u0 = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(page.width));
                glyph.v0 = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(page.height));
                glyph.u1 = @as(f32, @floatFromInt(x + width)) / @as(f32, @floatFromInt(page.width));
                glyph.v1 = @as(f32, @floatFromInt(y + height)) / @as(f32, @floatFromInt(page.height));
            }
        }

        try self.glyphs.put(self.allocator, key, glyph);
        return glyph;
    }

    fn allocateGlyphRect(self: *FontProvider, width: u32, height: u32) !usize {
        if (self.pages.items.len == 0) try self.addPage();
        var page_index = self.pages.items.len - 1;
        var page = &self.pages.items[page_index];
        if (page.cursor_x + width + atlas_padding > atlas_page_size) {
            page.cursor_x = atlas_padding;
            page.cursor_y += page.row_height + atlas_padding;
            page.row_height = 0;
        }
        if (page.cursor_y + height + atlas_padding > atlas_page_size) {
            try self.addPage();
            page_index = self.pages.items.len - 1;
            page = &self.pages.items[page_index];
        }
        page.row_height = @max(page.row_height, height);
        return page_index;
    }

    fn addPage(self: *FontProvider) !void {
        const pixels = try self.allocator.alloc(u8, atlasPageBytes());
        @memset(pixels, 0);
        try self.pages.append(self.allocator, .{
            .width = atlas_page_size,
            .height = atlas_page_size,
            .pixels = pixels,
        });
    }

    /// Upload new or modified atlas pages through the shared RHI.
    pub fn uploadPages(self: *FontProvider, renderer: *rhi.Renderer) !void {
        for (self.pages.items) |*page| {
            if (page.handle.id == 0) {
                page.handle = try renderer.createTextureRgba(page.width, page.height, page.pixels);
                page.dirty = false;
            } else if (page.dirty) {
                try renderer.updateTextureRgba(page.handle, page.width, page.height, page.pixels);
                page.dirty = false;
            }
        }
    }
};

fn atlasPageBytes() usize {
    return @as(usize, atlas_page_size) * @as(usize, atlas_page_size) * 4;
}

const Decoded = struct { codepoint: u21, length: usize };

pub fn decodeNext(text: []const u8, index: usize) Decoded {
    const first = text[index];
    const length = std.unicode.utf8ByteSequenceLength(first) catch return .{ .codepoint = 0xFFFD, .length = 1 };
    if (index + length > text.len) return .{ .codepoint = 0xFFFD, .length = 1 };
    const codepoint = std.unicode.utf8Decode(text[index .. index + length]) catch return .{ .codepoint = 0xFFFD, .length = 1 };
    return .{ .codepoint = codepoint, .length = length };
}

fn appendLineWithOverflow(
    provider: *const FontProvider,
    allocator: Allocator,
    paragraph: []const u8,
    start: usize,
    end: usize,
    font_id: u32,
    pixel_size: f32,
    overflow: components.TextOverflow,
    width_limit: f32,
    out: *ArrayList(Line),
) !void {
    var line_end = end;
    var width = provider.rangeWidth(font_id, pixel_size, paragraph[start..line_end]);
    var truncated = false;
    if (overflow == .ellipsis and std.math.isFinite(width_limit) and width > width_limit + 0.001) {
        const ellipsis = "...";
        const ellipsis_width = provider.rangeWidth(font_id, pixel_size, ellipsis);
        while (line_end > start and width + ellipsis_width > width_limit + 0.001) {
            // Remove one UTF-8 codepoint from the end.
            var back = line_end - 1;
            while (back > start and (paragraph[back] & 0xC0) == 0x80) back -= 1;
            line_end = back;
            width = provider.rangeWidth(font_id, pixel_size, paragraph[start..line_end]);
        }
        truncated = true;
        width = @min(width + ellipsis_width, @max(width_limit, ellipsis_width));
    }
    try out.append(allocator, .{
        .start = start,
        .end = line_end,
        .width = width,
        .truncated = truncated,
    });
}

const testing = std.testing;

test "font provider measures UTF-8 and wraps lines deterministically" {
    const font_path = "apps/editor/assets/LatoLatin-Regular.ttf";
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, font_path, testing.allocator, .limited(8 * 1024 * 1024));
    defer testing.allocator.free(bytes);
    var fonts = try FontProvider.init(testing.allocator, bytes);
    defer fonts.deinit();
    try testing.expect(fonts.loaded());

    const one = try fonts.measure(testing.allocator, "Hello", 0, 16, 0, true, .clip, 1000);
    const two = try fonts.measure(testing.allocator, "Hello World", 0, 16, 0, true, .clip, 1000);
    try testing.expect(one.width > 0);
    try testing.expect(two.width > one.width);
    try testing.expect(one.height > 0);
    try testing.expectEqual(@as(u32, 1), one.line_count);

    const wrapped = try fonts.measure(testing.allocator, "Hello World", 0, 16, 0, true, .clip, 50);
    try testing.expectEqual(@as(u32, 2), wrapped.line_count);
    try testing.expect(wrapped.height > one.height);

    const utf8 = try fonts.measure(testing.allocator, "Caf\u{00E9} \u{2713}", 0, 16, 0, false, .clip, 1000);
    try testing.expect(utf8.width > one.width);
    const repeat = try fonts.measure(testing.allocator, "Caf\u{00E9} \u{2713}", 0, 16, 0, false, .clip, 1000);
    try testing.expectEqual(utf8.width, repeat.width);

    const ellipsized = try fonts.measure(testing.allocator, "Very long HUD status label", 0, 16, 0, false, .ellipsis, 40);
    try testing.expectEqual(@as(u32, 1), ellipsized.line_count);
    try testing.expect(ellipsized.width <= 40.001);
}

test "font provider rasterises glyphs into atlas pages at DPR-selected sizes" {
    const font_path = "apps/editor/assets/LatoLatin-Regular.ttf";
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, font_path, testing.allocator, .limited(8 * 1024 * 1024));
    defer testing.allocator.free(bytes);
    var fonts = try FontProvider.init(testing.allocator, bytes);
    defer fonts.deinit();

    const low = try fonts.ensureGlyph(0, 16, 1, 'A');
    const high = try fonts.ensureGlyph(0, 16, 2, 'A');
    try testing.expect(low.width_px > 0 and low.height_px > 0);
    try testing.expect(high.width_px > low.width_px);
    try testing.expect(high.height_px > low.height_px);
    try testing.expectEqual(@as(u16, 0), low.page);
    try testing.expect(fonts.pageCount() >= 1);

    // Repeated queries reuse the cached glyph. Mip/DPR size changes select another cache entry.
    const again = try fonts.ensureGlyph(0, 16, 1, 'A');
    try testing.expectEqual(low.width_px, again.width_px);
    try testing.expectEqual(low.u0, again.u0);
    try testing.expectEqual(low.v0, again.v0);

    const space = try fonts.ensureGlyph(0, 16, 1, ' ');
    try testing.expectEqual(@as(f32, 0), space.width_px);
    var coverage: usize = 0;
    const page = fonts.pages.items[0];
    for (page.pixels, 0..) |pixel, index| {
        if (index % 4 == 3 and pixel != 0) coverage += 1;
    }
    try testing.expect(coverage > 10);
}

test "font provider falls back gracefully without a font file" {
    var fonts = try FontProvider.init(testing.allocator, &.{});
    defer fonts.deinit();
    try testing.expect(!fonts.loaded());
    const metrics = try fonts.measure(testing.allocator, "HUD 123", 0, 14, 0, true, .clip, 200);
    try testing.expect(metrics.width > 0);
    try testing.expect(metrics.height > 0);
    const glyph = try fonts.ensureGlyph(0, 14, 1, 'A');
    try testing.expectEqual(@as(f32, 0), glyph.width_px);
}
