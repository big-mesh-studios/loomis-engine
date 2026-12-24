//! UI texture registry and generated tile/mask preview cache.
//!
//! `ui.Image.texture` stores a stable application texture ID, never a transient GPU handle.
//! Hosts register project textures by ID with their GPU handle and dimensions. Generated tile
//! palette thumbnails and 16-mask auto-tile glyphs live in the same registry so the future
//! editor chrome and game HUD resolve images through one path.

const std = @import("std");
const rhi = @import("../render/rhi.zig");
const types = @import("../render/types.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const TextureId = u32;

pub fn idFromName(name: []const u8) TextureId {
    var hash: u32 = 2166136261;
    for (name) |byte| {
        hash ^= byte;
        hash *%= 16777619;
    }
    return if (hash == 0) 1 else hash;
}

pub const Size = struct {
    width: u32 = 0,
    height: u32 = 0,
};

pub const Entry = struct {
    width: u32 = 0,
    height: u32 = 0,
    handle: types.TextureHandle = .{},
    /// Optional CPU pixels for provider-generated textures (previews, masks). Project
    /// textures borrow their pixel data from the host and upload themselves.
    pixels: ?[]u8 = null,
    dirty: bool = false,
};

pub const TextureProvider = struct {
    allocator: Allocator,
    entries: std.AutoHashMapUnmanaged(TextureId, Entry) = .empty,

    pub fn init(allocator: Allocator) TextureProvider {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *TextureProvider) void {
        var iterator = self.entries.valueIterator();
        while (iterator.next()) |entry| {
            if (entry.pixels) |pixels| self.allocator.free(pixels);
        }
        self.entries.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clearRetainingCapacity(self: *TextureProvider) void {
        var iterator = self.entries.valueIterator();
        while (iterator.next()) |entry| {
            if (entry.pixels) |pixels| self.allocator.free(pixels);
        }
        self.entries.clearRetainingCapacity();
    }

    /// Register a host-owned texture. `pixels` remain owned by the host.
    pub fn register(self: *TextureProvider, id: TextureId, width: u32, height: u32, texture_handle: types.TextureHandle) !void {
        try self.entries.put(self.allocator, id, .{
            .width = width,
            .height = height,
            .handle = texture_handle,
        });
    }

    /// Register or replace a host-owned texture entry without changing its GPU handle.
    pub fn registerOrUpdate(self: *TextureProvider, id: TextureId, width: u32, height: u32, texture_handle: types.TextureHandle) !void {
        const entry = try self.entries.getOrPut(self.allocator, id);
        if (!entry.found_existing) {
            entry.value_ptr.* = .{};
        } else if (entry.value_ptr.pixels) |pixels| {
            self.allocator.free(pixels);
            entry.value_ptr.pixels = null;
        }
        entry.value_ptr.width = width;
        entry.value_ptr.height = height;
        entry.value_ptr.handle = texture_handle;
        entry.value_ptr.dirty = false;
    }

    /// Register provider-generated pixels. Ownership of `pixels` transfers to the provider.
    pub fn registerGenerated(self: *TextureProvider, id: TextureId, width: u32, height: u32, pixels: []u8) !void {
        const entry = try self.entries.getOrPut(self.allocator, id);
        if (entry.found_existing) {
            if (entry.value_ptr.pixels) |old| self.allocator.free(old);
        }
        entry.value_ptr.* = .{
            .width = width,
            .height = height,
            .pixels = pixels,
            .dirty = true,
        };
    }

    pub fn remove(self: *TextureProvider, id: TextureId) void {
        if (self.entries.fetchRemove(id)) |removed| {
            if (removed.value.pixels) |pixels| self.allocator.free(pixels);
        }
    }

    pub fn has(self: *const TextureProvider, id: TextureId) bool {
        return self.entries.contains(id);
    }

    pub fn sizeOf(self: *const TextureProvider, id: TextureId) ?Size {
        const entry = self.entries.get(id) orelse return null;
        return .{ .width = entry.width, .height = entry.height };
    }

    pub fn handle(self: *const TextureProvider, id: TextureId) types.TextureHandle {
        const entry = self.entries.get(id) orelse return .{};
        return entry.handle;
    }

    /// Upload any provider-generated textures that are new or changed.
    pub fn prepareRenderer(self: *TextureProvider, renderer: *rhi.Renderer) !void {
        var iterator = self.entries.valueIterator();
        while (iterator.next()) |entry| {
            const pixels = entry.pixels orelse continue;
            if (entry.handle.id == 0) {
                entry.handle = try renderer.createTextureRgba(entry.width, entry.height, pixels);
                entry.dirty = false;
            } else if (entry.dirty) {
                try renderer.updateTextureRgba(entry.handle, entry.width, entry.height, pixels);
                entry.dirty = false;
            }
        }
    }
};

pub const ImageData = struct {
    width: u32,
    height: u32,
    pixels: []u8,

    pub fn deinit(self: *ImageData, allocator: Allocator) void {
        allocator.free(self.pixels);
        self.* = undefined;
    }
};

pub const PreviewCache = struct {
    allocator: Allocator,
    provider: *TextureProvider,
    atlas_generation: u64 = 0,
    atlas_texture_id: TextureId = 0,
    atlas_width: u32 = 0,
    atlas_height: u32 = 0,
    tile_width: u32 = 0,
    tile_height: u32 = 0,
    margin: u32 = 0,
    spacing: u32 = 0,
    tile_count: u32 = 0,
    atlas_rgba: []const u8 = &.{},
    tile_ids: ArrayList(TextureId) = .empty,
    mask_ids: [16]TextureId = @splat(0),

    pub fn init(allocator: Allocator, provider: *TextureProvider) !PreviewCache {
        var cache = PreviewCache{ .allocator = allocator, .provider = provider };
        errdefer cache.deinit();
        for (0..16) |mask| {
            const id = maskIdFor(@intCast(mask));
            cache.mask_ids[mask] = id;
            const pixels = try buildCornerMaskGlyph(allocator, @intCast(mask));
            try provider.registerGenerated(id, 16, 16, pixels);
        }
        return cache;
    }

    pub fn deinit(self: *PreviewCache) void {
        for (self.tile_ids.items) |id| self.provider.remove(id);
        self.tile_ids.deinit(self.allocator);
        for (self.mask_ids) |id| self.provider.remove(id);
        self.* = undefined;
    }

    /// Replace the atlas used for tile thumbnails. Calling with the same atlas key/generation
    /// is a no-op; otherwise old tile preview texture IDs are removed and regenerated.
    pub fn setAtlas(
        self: *PreviewCache,
        atlas_texture_id: TextureId,
        generation: u64,
        rgba: []const u8,
        width: u32,
        height: u32,
        tile_width: u32,
        tile_height: u32,
        margin: u32,
        spacing: u32,
        tile_count: u32,
    ) !void {
        if (self.atlas_generation == generation and self.atlas_texture_id == atlas_texture_id and
            self.atlas_width == width and self.atlas_height == height and
            self.tile_width == tile_width and self.tile_height == tile_height and
            self.margin == margin and self.spacing == spacing and
            self.atlas_rgba.ptr == rgba.ptr) return;
        if (rgba.len != @as(usize, width) * @as(usize, height) * 4) {
            self.clearAtlas();
            return;
        }
        for (self.tile_ids.items) |id| self.provider.remove(id);
        self.tile_ids.clearRetainingCapacity();
        self.atlas_generation = generation;
        self.atlas_texture_id = atlas_texture_id;
        self.atlas_rgba = rgba;
        self.atlas_width = width;
        self.atlas_height = height;
        self.tile_width = tile_width;
        self.tile_height = tile_height;
        self.margin = margin;
        self.spacing = spacing;
        self.tile_count = @min(tile_count, 256);
        if (tile_width == 0 or tile_height == 0 or self.tile_count == 0) return;
        try self.tile_ids.ensureTotalCapacity(self.allocator, self.tile_count);
        var tile: u32 = 1;
        while (tile <= self.tile_count) : (tile += 1) {
            const id = tileIdFor(atlas_texture_id, generation, tile);
            self.tile_ids.appendAssumeCapacity(id);
            const thumbnail = try self.buildCheckerTileThumbnail(tile) orelse continue;
            try self.provider.registerGenerated(id, thumbnail.width, thumbnail.height, thumbnail.pixels);
        }
    }

    pub fn clearAtlas(self: *PreviewCache) void {
        for (self.tile_ids.items) |id| self.provider.remove(id);
        self.tile_ids.clearRetainingCapacity();
        self.atlas_generation = 0;
        self.atlas_texture_id = 0;
        self.atlas_rgba = &.{};
        self.atlas_width = 0;
        self.atlas_height = 0;
        self.tile_count = 0;
    }

    pub fn tileTextureId(self: *const PreviewCache, tile: u32) ?TextureId {
        if (tile == 0 or tile > self.tile_count) return null;
        return tileIdFor(self.atlas_texture_id, self.atlas_generation, tile);
    }

    pub fn maskTextureId(self: *const PreviewCache, mask: u8) TextureId {
        return self.mask_ids[@min(mask, 15)];
    }

    fn buildCheckerTileThumbnail(self: *const PreviewCache, tile: u32) !?ImageData {
        const tw = self.tile_width;
        const th = self.tile_height;
        const cols = atlasColumns(self.atlas_width, tw, self.margin, self.spacing);
        if (tile == 0 or cols == 0 or tw == 0 or th == 0 or self.atlas_rgba.len == 0) return null;
        const idx = tile - 1;
        const src_x = self.margin + (idx % cols) * (tw + self.spacing);
        const src_y = self.margin + (idx / cols) * (th + self.spacing);
        if (src_x + tw > self.atlas_width or src_y + th > self.atlas_height) return null;
        const max_dim = @max(tw, th);
        const scale = @max(@as(u32, 1), @min(@as(u32, 4), 48 / @max(max_dim, 1)));
        const out_w = tw * scale;
        const out_h = th * scale;
        const pixels = try self.allocator.alloc(u8, @as(usize, out_w) * @as(usize, out_h) * 4);
        errdefer self.allocator.free(pixels);
        const check_size = @max(@as(u32, 4), out_w / 4);
        var y: u32 = 0;
        while (y < out_h) : (y += 1) {
            const sy = src_y + y / scale;
            var x: u32 = 0;
            while (x < out_w) : (x += 1) {
                const sx = src_x + x / scale;
                const src_off = (@as(usize, sy) * @as(usize, self.atlas_width) + @as(usize, sx)) * 4;
                const light = (((x / check_size) + (y / check_size)) & 1) == 0;
                const br: u32 = if (light) 44 else 28;
                const bg: u32 = if (light) 56 else 37;
                const bb: u32 = if (light) 74 else 51;
                const sr: u32 = self.atlas_rgba[src_off + 0];
                const sg: u32 = self.atlas_rgba[src_off + 1];
                const sb: u32 = self.atlas_rgba[src_off + 2];
                const sa: u32 = self.atlas_rgba[src_off + 3];
                const inv: u32 = 255 - sa;
                const dst_off = (@as(usize, y) * @as(usize, out_w) + @as(usize, x)) * 4;
                pixels[dst_off + 0] = @intCast((sr * sa + br * inv + 127) / 255);
                pixels[dst_off + 1] = @intCast((sg * sa + bg * inv + 127) / 255);
                pixels[dst_off + 2] = @intCast((sb * sa + bb * inv + 127) / 255);
                pixels[dst_off + 3] = 255;
            }
        }
        return .{ .width = out_w, .height = out_h, .pixels = pixels };
    }
};

fn atlasColumns(width: u32, tile_width: u32, margin: u32, spacing: u32) u32 {
    const covered = @as(u64, margin) * 2;
    if (covered > width or tile_width == 0) return 0;
    const stride = @as(u64, tile_width) + spacing;
    if (stride == 0) return 0;
    const usable = @as(u64, width) - covered;
    if (usable < tile_width) return 0;
    return @intCast((usable + spacing) / stride);
}

fn tileIdFor(atlas_texture_id: TextureId, generation: u64, tile: u32) TextureId {
    var hash: u32 = 2166136261;
    const mix = struct {
        fn byte(h: *u32, value: u8) void {
            h.* ^= value;
            h.* *%= 16777619;
        }
        fn putU64(h: *u32, value: u64) void {
            var index: usize = 0;
            while (index < 8) : (index += 1) {
                const shift: u6 = @intCast(index * 8);
                byte(h, @truncate(value >> shift));
            }
        }
        fn putU32(h: *u32, value: u32) void {
            var index: usize = 0;
            while (index < 4) : (index += 1) {
                const shift: u5 = @intCast(index * 8);
                byte(h, @truncate(value >> shift));
            }
        }
    };
    mix.byte(&hash, 't');
    mix.byte(&hash, 'i');
    mix.byte(&hash, 'l');
    mix.byte(&hash, 'e');
    mix.putU32(&hash, atlas_texture_id);
    mix.putU64(&hash, generation);
    mix.putU32(&hash, tile);
    return if (hash == 0) 1 else hash;
}

fn maskIdFor(mask: u8) TextureId {
    var hash: u32 = 2166136261;
    for ("ui-corner-mask") |byte| {
        hash ^= byte;
        hash *%= 16777619;
    }
    hash ^= mask;
    hash *%= 16777619;
    return if (hash == 0) 1 else hash;
}

fn buildCornerMaskGlyph(allocator: Allocator, mask: u8) ![]u8 {
    const size = 16;
    const pixels = try allocator.alloc(u8, size * size * 4);
    @memset(pixels, 255);
    var y: usize = 0;
    while (y < size) : (y += 1) {
        var x: usize = 0;
        while (x < size) : (x += 1) {
            const is_gap = x == 7 or x == 8 or y == 7 or y == 8;
            const right = x >= 8;
            const bottom = y >= 8;
            const bit: u8 = if (bottom) (if (right) 8 else 4) else (if (right) 2 else 1);
            const on = !is_gap and (mask & bit) != 0;
            const off = (y * size + x) * 4;
            if (is_gap) {
                pixels[off + 0] = 14;
                pixels[off + 1] = 21;
                pixels[off + 2] = 33;
            } else if (on) {
                pixels[off + 0] = 112;
                pixels[off + 1] = 212;
                pixels[off + 2] = 255;
            } else {
                pixels[off + 0] = 30;
                pixels[off + 1] = 43;
                pixels[off + 2] = 61;
            }
            pixels[off + 3] = 255;
        }
    }
    return pixels;
}

const testing = std.testing;

test "ui texture provider registers images and uploads generated entries" {
    var provider = TextureProvider.init(testing.allocator);
    defer provider.deinit();
    const id = idFromName("tiles");
    try testing.expect(id != 0);
    try testing.expectEqual(id, idFromName("tiles"));
    try testing.expect(id != idFromName("other"));
    try provider.register(id, 64, 32, .{ .id = 7 });
    try testing.expectEqual(@as(u32, 64), provider.sizeOf(id).?.width);
    try testing.expectEqual(@as(u32, 7), provider.handle(id).id);

    const generated = idFromName("generated");
    const pixels = try testing.allocator.alloc(u8, 4);
    @memset(pixels, 255);
    try provider.registerGenerated(generated, 1, 1, pixels);
    try testing.expect(provider.has(generated));
    provider.remove(generated);
    try testing.expect(!provider.has(generated));
}

test "ui preview cache generates checkerboard tiles and corner masks and invalidates by atlas generation" {
    var provider = TextureProvider.init(testing.allocator);
    defer provider.deinit();
    var cache = try PreviewCache.init(testing.allocator, &provider);
    defer cache.deinit();

    const mask0 = cache.maskTextureId(0);
    const mask15 = cache.maskTextureId(15);
    try testing.expect(mask0 != mask15);
    try testing.expectEqual(@as(u32, 16), provider.sizeOf(mask15).?.width);
    const mask_pixels = provider.entries.get(mask15).?.pixels.?;
    // Mask 15 sets all four corner bits; the center is the dark gap.
    try testing.expectEqual(@as(u8, 112), mask_pixels[(0 * 16 + 0) * 4]);
    try testing.expectEqual(@as(u8, 112), mask_pixels[(0 * 16 + 12) * 4]);
    try testing.expectEqual(@as(u8, 14), mask_pixels[(7 * 16 + 7) * 4]);

    var atlas: [2 * 2 * 4]u8 = undefined;
    @memset(&atlas, 255);
    // Make tile 1 opaque red.
    atlas[0] = 255;
    atlas[1] = 0;
    atlas[2] = 0;
    atlas[3] = 255;
    try cache.setAtlas(idFromName("atlas"), 1, &atlas, 2, 2, 2, 2, 0, 0, 1);
    const tile_id = cache.tileTextureId(1).?;
    const tile_size = provider.sizeOf(tile_id).?;
    try testing.expect(tile_size.width > 0 and tile_size.height > 0);
    const tile_pixels = provider.entries.get(tile_id).?.pixels.?;
    try testing.expectEqual(@as(u8, 255), tile_pixels[0]);
    try testing.expectEqual(@as(u8, 0), tile_pixels[1]);

    try cache.setAtlas(idFromName("atlas"), 2, &atlas, 2, 2, 2, 2, 0, 0, 1);
    const new_id = cache.tileTextureId(1).?;
    try testing.expect(new_id != tile_id);
    try testing.expect(!provider.has(tile_id));
    try testing.expect(provider.has(new_id));

    cache.clearAtlas();
    try testing.expect(!provider.has(new_id));
    try testing.expect(cache.tileTextureId(1) == null);
}
