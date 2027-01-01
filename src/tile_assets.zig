//! Tileset and layered tilemap assets for 2D tile authoring.
//!
//! A tileset owns an RGBA atlas texture reference, slicing metadata, and named 16-entry
//! auto-tile sets (`mask -> tile id`, zero means unassigned). A tilemap owns dimensions,
//! a tile size, and ordered plain or dual-grid auto-tile layers. Only source cells and
//! occupancy samples are stored; derived dual-grid corner tiles are never persisted.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const versioning = @import("versioning.zig");

pub const tileset_magic = "LSTILES1";
pub const tilemap_magic = "LTMAP001";
pub const tileset_format_version: u32 = versioning.tileset.current;
pub const tilemap_format_version: u32 = versioning.tilemap.current;
pub const format_version: u32 = tileset_format_version;

pub const max_dimension: u32 = 4096;
pub const max_tile_dimension: u32 = 4096;

/// Per-tile collision metadata bits stored on the tileset (one byte per one-based tile id).
/// The engine uses these flags to derive a cached collision mask for each tilemap; scripts
/// can read either the raw flags or the derived mask through the tilemap Luau API.
pub const tile_flag_solid: u8 = 1;
pub const tile_flag_water: u8 = 2;
pub const tile_flag_hazard: u8 = 4;
pub const tile_flag_one_way: u8 = 8;
pub const tile_flag_mask: u8 = 15;

pub const Error = error{
    OutOfMemory,
    InvalidTileset,
    InvalidTilemap,
    InvalidLayer,
    DuplicateAutoTileSet,
    DuplicateLayer,
    AutoTileSetNotFound,
    LayerIndexOutOfBounds,
    LayerLocked,
    CellOutOfBounds,
    InvalidPatch,
    UnsupportedVersion,
    CorruptTileset,
    CorruptTilemap,
};

/// One named 16-entry auto-tile mapping. Index is the four-corner occupancy mask:
/// bit 0 = top-left, bit 1 = top-right, bit 2 = bottom-left, bit 3 = bottom-right.
/// A zero tile id means the mask is unassigned and draws nothing.
pub const AutoTileSet = struct {
    name: []u8,
    tiles: [16]u32 = @splat(0),

    pub fn deinit(self: *AutoTileSet, allocator: Allocator) void {
        allocator.free(self.name);
        self.* = undefined;
    }
};

pub const Tileset = struct {
    allocator: Allocator,
    atlas_texture: []u8,
    atlas_width: u32,
    atlas_height: u32,
    tile_width: u32,
    tile_height: u32,
    margin: u32,
    spacing: u32,
    auto_sets: ArrayList(AutoTileSet) = .empty,
    /// One byte per one-based atlas tile id (`tile_flags[tile_id - 1]`).
    tile_flags: []u8 = &.{},

    pub fn init(
        allocator: Allocator,
        atlas_texture: []const u8,
        atlas_width: u32,
        atlas_height: u32,
        tile_width: u32,
        tile_height: u32,
        margin: u32,
        spacing: u32,
    ) Error!Tileset {
        if (atlas_texture.len == 0) return error.InvalidTileset;
        var tileset = Tileset{
            .allocator = allocator,
            .atlas_texture = try allocator.dupe(u8, atlas_texture),
            .atlas_width = atlas_width,
            .atlas_height = atlas_height,
            .tile_width = tile_width,
            .tile_height = tile_height,
            .margin = margin,
            .spacing = spacing,
        };
        errdefer tileset.deinit();
        const count = tileset.columns() *% tileset.rows();
        if (count != 0 and count <= max_dimension * max_dimension) {
            tileset.tile_flags = try allocator.alloc(u8, count);
            @memset(tileset.tile_flags, 0);
        }
        tileset.validate() catch |err| return err;
        return tileset;
    }

    pub fn deinit(self: *Tileset) void {
        self.allocator.free(self.atlas_texture);
        for (self.auto_sets.items) |*set| set.deinit(self.allocator);
        self.auto_sets.deinit(self.allocator);
        if (self.tile_flags.len != 0) self.allocator.free(self.tile_flags);
        self.* = undefined;
    }

    pub fn columns(self: *const Tileset) u32 {
        return deriveCount(self.atlas_width, self.tile_width, self.margin, self.spacing);
    }

    pub fn rows(self: *const Tileset) u32 {
        return deriveCount(self.atlas_height, self.tile_height, self.margin, self.spacing);
    }

    pub fn tileCount(self: *const Tileset) u32 {
        return self.columns() *% self.rows();
    }

    pub fn validate(self: *const Tileset) Error!void {
        if (self.atlas_texture.len == 0) return error.InvalidTileset;
        if (self.tile_width == 0 or self.tile_height == 0) return error.InvalidTileset;
        if (self.tile_width > max_tile_dimension or self.tile_height > max_tile_dimension) return error.InvalidTileset;
        if (self.atlas_width == 0 or self.atlas_height == 0) return error.InvalidTileset;
        if (self.atlas_width > 16384 or self.atlas_height > 16384) return error.InvalidTileset;
        const min_extent_x = @as(u64, self.margin) * 2 + self.tile_width;
        const min_extent_y = @as(u64, self.margin) * 2 + self.tile_height;
        if (min_extent_x > self.atlas_width or min_extent_y > self.atlas_height) return error.InvalidTileset;
        const count64 = @as(u64, self.columns()) * @as(u64, self.rows());
        if (count64 == 0 or count64 > max_dimension * max_dimension) return error.InvalidTileset;
        if (self.tile_flags.len != count64) return error.InvalidTileset;
        for (self.tile_flags) |flags| {
            if ((flags & ~tile_flag_mask) != 0) return error.InvalidTileset;
        }
        for (self.auto_sets.items, 0..) |set, index| {
            if (set.name.len == 0) return error.InvalidTileset;
            for (self.auto_sets.items[0..index]) |earlier| {
                if (std.mem.eql(u8, earlier.name, set.name)) return error.DuplicateAutoTileSet;
            }
            for (set.tiles) |tile| {
                if (tile > count64) return error.InvalidTileset;
            }
        }
    }

    pub fn findAutoTileSet(self: *const Tileset, name: []const u8) ?usize {
        for (self.auto_sets.items, 0..) |set, index| {
            if (std.mem.eql(u8, set.name, name)) return index;
        }
        return null;
    }

    pub fn findAutoTileSetConst(self: *const Tileset, name: []const u8) ?*const AutoTileSet {
        const index = self.findAutoTileSet(name) orelse return null;
        return &self.auto_sets.items[index];
    }

    pub fn addAutoTileSet(self: *Tileset, name: []const u8, tiles: [16]u32) Error!usize {
        if (name.len == 0) return error.InvalidTileset;
        if (self.findAutoTileSet(name) != null) return error.DuplicateAutoTileSet;
        const max_tile = @as(u64, self.columns()) * @as(u64, self.rows());
        for (tiles) |tile| if (tile > max_tile) return error.InvalidTileset;
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        try self.auto_sets.append(self.allocator, .{ .name = owned_name, .tiles = tiles });
        return self.auto_sets.items.len - 1;
    }

    pub fn setAutoTile(self: *Tileset, set_index: usize, mask: u8, tile: u32) Error!void {
        if (set_index >= self.auto_sets.items.len) return error.AutoTileSetNotFound;
        if (mask >= 16) return error.InvalidTileset;
        if (tile > self.tileCount()) return error.InvalidTileset;
        self.auto_sets.items[set_index].tiles[mask] = tile;
    }

    pub fn tileForMask(self: *const Tileset, set_index: usize, mask: u8) ?u32 {
        if (set_index >= self.auto_sets.items.len or mask >= 16) return null;
        const tile = self.auto_sets.items[set_index].tiles[mask];
        return if (tile == 0) null else tile;
    }

    /// Collision flags for a one-based tile id. Zero/out-of-range ids are walkable.
    pub fn tileFlags(self: *const Tileset, tile_id: u32) u8 {
        if (tile_id == 0 or tile_id > self.tile_flags.len) return 0;
        return self.tile_flags[tile_id - 1];
    }

    pub fn setTileFlags(self: *Tileset, tile_id: u32, flags: u8) Error!void {
        if (tile_id == 0 or tile_id > self.tile_flags.len) return error.InvalidTileset;
        if ((flags & ~tile_flag_mask) != 0) return error.InvalidTileset;
        self.tile_flags[tile_id - 1] = flags;
    }
};

fn deriveCount(extent: u32, tile: u32, margin: u32, spacing: u32) u32 {
    const covered = @as(u64, margin) * 2;
    if (covered > extent or tile == 0) return 0;
    const usable: u64 = @as(u64, extent) - covered;
    const stride: u64 = @as(u64, tile) + spacing;
    if (stride == 0 or usable < tile) return 0;
    return @intCast((usable + spacing) / stride);
}

pub const LayerKind = enum(u8) {
    plain = 0,
    auto_tile = 1,
};

pub const TilemapLayer = struct {
    kind: LayerKind,
    name: []u8,
    visible: bool = true,
    locked: bool = false,
    /// Plain layers: row-major one-based atlas tile IDs (zero empty).
    plain_tiles: []u32 = &.{},
    /// Auto-tile layers: row-major occupancy samples on the sample lattice (zero/one).
    samples: []u8 = &.{},
    /// Auto-tile layers: name of the `AutoTileSet` in the tileset.
    auto_set: []u8 = &.{},

    fn deinit(self: *TilemapLayer, allocator: Allocator) void {
        allocator.free(self.name);
        if (self.plain_tiles.len != 0) allocator.free(self.plain_tiles);
        if (self.samples.len != 0) allocator.free(self.samples);
        if (self.auto_set.len != 0) allocator.free(self.auto_set);
        self.* = undefined;
    }
};

pub const Tilemap = struct {
    allocator: Allocator,
    tileset: []u8,
    width: u32,
    height: u32,
    tile_size: f32,
    layers: ArrayList(TilemapLayer) = .empty,

    pub fn init(
        allocator: Allocator,
        tileset: []const u8,
        width: u32,
        height: u32,
        tile_size: f32,
    ) Error!Tilemap {
        if (tileset.len == 0) return error.InvalidTilemap;
        if (width == 0 or height == 0 or width > max_dimension or height > max_dimension) return error.InvalidTilemap;
        if (!(tile_size > 0) or !std.math.isFinite(tile_size)) return error.InvalidTilemap;
        const owned_tileset = try allocator.dupe(u8, tileset);
        errdefer allocator.free(owned_tileset);
        return .{
            .allocator = allocator,
            .tileset = owned_tileset,
            .width = width,
            .height = height,
            .tile_size = tile_size,
        };
    }

    pub fn deinit(self: *Tilemap) void {
        self.allocator.free(self.tileset);
        for (self.layers.items) |*layer| layer.deinit(self.allocator);
        self.layers.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn cellCount(self: *const Tilemap) usize {
        return @as(usize, self.width) * @as(usize, self.height);
    }

    pub fn validate(self: *const Tilemap) Error!void {
        if (self.tileset.len == 0) return error.InvalidTilemap;
        if (self.width == 0 or self.height == 0 or self.width > max_dimension or self.height > max_dimension) return error.InvalidTilemap;
        if (!(self.tile_size > 0) or !std.math.isFinite(self.tile_size)) return error.InvalidTilemap;
        const cells = self.cellCount();
        for (self.layers.items, 0..) |layer, index| {
            if (layer.name.len == 0) return error.InvalidLayer;
            for (self.layers.items[0..index]) |earlier| {
                if (std.mem.eql(u8, earlier.name, layer.name)) return error.DuplicateLayer;
            }
            switch (layer.kind) {
                .plain => {
                    if (layer.plain_tiles.len != cells) return error.InvalidLayer;
                    if (layer.samples.len != 0 or layer.auto_set.len != 0) return error.InvalidLayer;
                },
                .auto_tile => {
                    if (layer.samples.len != cells) return error.InvalidLayer;
                    if (layer.plain_tiles.len != 0 or layer.auto_set.len == 0) return error.InvalidLayer;
                    for (layer.samples) |sample| if (sample > 1) return error.InvalidLayer;
                },
            }
        }
    }

    pub fn addPlainLayer(self: *Tilemap, name: []const u8) Error!usize {
        if (name.len == 0) return error.InvalidLayer;
        for (self.layers.items) |layer| if (std.mem.eql(u8, layer.name, name)) return error.DuplicateLayer;
        const tiles = try self.allocator.alloc(u32, self.cellCount());
        @memset(tiles, 0);
        errdefer self.allocator.free(tiles);
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        try self.layers.append(self.allocator, .{
            .kind = .plain,
            .name = owned_name,
            .plain_tiles = tiles,
        });
        return self.layers.items.len - 1;
    }

    pub fn addAutoTileLayer(self: *Tilemap, name: []const u8, auto_set: []const u8) Error!usize {
        if (name.len == 0 or auto_set.len == 0) return error.InvalidLayer;
        for (self.layers.items) |layer| if (std.mem.eql(u8, layer.name, name)) return error.DuplicateLayer;
        const samples = try self.allocator.alloc(u8, self.cellCount());
        @memset(samples, 0);
        errdefer self.allocator.free(samples);
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        const owned_set = try self.allocator.dupe(u8, auto_set);
        errdefer self.allocator.free(owned_set);
        try self.layers.append(self.allocator, .{
            .kind = .auto_tile,
            .name = owned_name,
            .samples = samples,
            .auto_set = owned_set,
        });
        return self.layers.items.len - 1;
    }

    pub fn removeLayer(self: *Tilemap, index: usize) Error!void {
        if (index >= self.layers.items.len) return error.LayerIndexOutOfBounds;
        var removed = self.layers.orderedRemove(index);
        removed.deinit(self.allocator);
    }

    pub fn moveLayer(self: *Tilemap, from: usize, to: usize) Error!void {
        if (from >= self.layers.items.len or to >= self.layers.items.len) return error.LayerIndexOutOfBounds;
        if (from == to) return;
        const layer = self.layers.orderedRemove(from);
        try self.layers.insert(self.allocator, to, layer);
    }

    pub fn layerIndex(self: *const Tilemap, name: []const u8) ?usize {
        for (self.layers.items, 0..) |layer, index| {
            if (std.mem.eql(u8, layer.name, name)) return index;
        }
        return null;
    }

    pub fn sourceValue(self: *const Tilemap, layer_index: usize, cell_index: usize) Error!u32 {
        if (layer_index >= self.layers.items.len) return error.LayerIndexOutOfBounds;
        const layer = &self.layers.items[layer_index];
        if (cell_index >= self.cellCount()) return error.CellOutOfBounds;
        return switch (layer.kind) {
            .plain => layer.plain_tiles[cell_index],
            .auto_tile => layer.samples[cell_index],
        };
    }

    pub fn setSourceValue(self: *Tilemap, layer_index: usize, cell_index: usize, value: u32) Error!bool {
        if (layer_index >= self.layers.items.len) return error.LayerIndexOutOfBounds;
        const layer = &self.layers.items[layer_index];
        if (cell_index >= self.cellCount()) return error.CellOutOfBounds;
        return switch (layer.kind) {
            .plain => blk: {
                if (layer.plain_tiles[cell_index] == value) break :blk false;
                layer.plain_tiles[cell_index] = value;
                break :blk true;
            },
            .auto_tile => blk: {
                if (value > 1) return error.InvalidLayer;
                const sample: u8 = @intCast(value);
                if (layer.samples[cell_index] == sample) break :blk false;
                layer.samples[cell_index] = sample;
                break :blk true;
            },
        };
    }

    /// Four-corner occupancy mask for one output cell on an auto-tile layer. Samples
    /// outside the right/bottom bounds are empty, matching the built-in dual-grid demo.
    pub fn autoMaskAt(self: *const Tilemap, layer_index: usize, x: u32, y: u32) Error!u8 {
        if (layer_index >= self.layers.items.len) return error.LayerIndexOutOfBounds;
        if (x >= self.width or y >= self.height) return error.CellOutOfBounds;
        if (self.layers.items[layer_index].kind != .auto_tile) return 0;
        return sampleMask(self.layers.items[layer_index].samples, @intCast(self.width), @intCast(self.height), @intCast(x), @intCast(y));
    }

    /// Resolve one output cell to a one-based atlas tile ID, or null when nothing draws.
    pub fn resolveCell(self: *const Tilemap, tileset: *const Tileset, layer_index: usize, x: u32, y: u32) Error!?u32 {
        if (self.layers.items.len <= layer_index) return error.LayerIndexOutOfBounds;
        if (x >= self.width or y >= self.height) return error.CellOutOfBounds;
        const layer = &self.layers.items[layer_index];
        switch (layer.kind) {
            .plain => {
                const tile = layer.plain_tiles[@as(usize, y) * self.width + x];
                return if (tile == 0) null else tile;
            },
            .auto_tile => {
                const set_index = tileset.findAutoTileSet(layer.auto_set) orelse return error.AutoTileSetNotFound;
                const mask = try self.autoMaskAt(layer_index, x, y);
                return tileset.tileForMask(set_index, mask);
            },
        }
    }

    /// Topmost visible layer tile at an output cell (used for composited ghost previews
    /// and tests; the renderer draws every visible layer bottom-to-top to blend alpha).
    pub fn compositedTileAt(self: *const Tilemap, tileset: *const Tileset, x: u32, y: u32) Error!?u32 {
        var index = self.layers.items.len;
        while (index > 0) {
            index -= 1;
            if (!self.layers.items[index].visible) continue;
            const tile = try self.resolveCell(tileset, index, x, y);
            if (tile) |value| return value;
        }
        return null;
    }

    pub fn validateAgainstTileset(self: *const Tilemap, tileset: *const Tileset) Error!void {
        try checkTilemapAgainstTileset(self, tileset);
    }
};

fn sampleMask(samples: []const u8, width: usize, height: usize, x: usize, y: usize) u8 {
    const occupied = struct {
        fn at(data: []const u8, w: usize, h: usize, sx: usize, sy: usize) bool {
            if (sx >= w or sy >= h) return false;
            return data[sy * w + sx] != 0;
        }
    }.at;
    // Sample rows use world +Y up, while tileset masks are authored top-down:
    // bit 0 = top-left, 1 = top-right, 2 = bottom-left, 3 = bottom-right.
    var mask: u8 = 0;
    if (occupied(samples, width, height, x, y + 1)) mask |= 1;
    if (occupied(samples, width, height, x + 1, y + 1)) mask |= 2;
    if (occupied(samples, width, height, x, y)) mask |= 4;
    if (occupied(samples, width, height, x + 1, y)) mask |= 8;
    return mask;
}

pub fn dualGridMask(tiles: []const u32, width: usize, height: usize, x: usize, y: usize) u8 {
    const occupied = struct {
        fn at(data: []const u32, w: usize, h: usize, sx: usize, sy: usize) bool {
            if (sx >= w or sy >= h) return false;
            return data[sy * w + sx] != 0;
        }
    }.at;
    // Same top-left-origin bit convention as auto-tile samples.
    var mask: u8 = 0;
    if (occupied(tiles, width, height, x, y + 1)) mask |= 1;
    if (occupied(tiles, width, height, x + 1, y + 1)) mask |= 2;
    if (occupied(tiles, width, height, x, y)) mask |= 4;
    if (occupied(tiles, width, height, x + 1, y)) mask |= 8;
    return mask;
}

/// Clamp and normalize an inclusive rectangle of cells to the map bounds. Returns an
/// empty slice when the rectangle lies completely outside the map.
pub fn rectangleIndices(allocator: Allocator, width: u32, height: u32, x0: i32, y0: i32, x1: i32, y1: i32) ![]u32 {
    if (width == 0 or height == 0) return allocator.alloc(u32, 0);
    const min_x = @max(0, @min(x0, x1));
    const max_x = @min(@as(i32, @intCast(width)) - 1, @max(x0, x1));
    const min_y = @max(0, @min(y0, y1));
    const max_y = @min(@as(i32, @intCast(height)) - 1, @max(y0, y1));
    if (min_x > max_x or min_y > max_y) return allocator.alloc(u32, 0);
    const count = @as(usize, @intCast(max_x - min_x + 1)) * @as(usize, @intCast(max_y - min_y + 1));
    const result = try allocator.alloc(u32, count);
    var write: usize = 0;
    var y: i32 = min_y;
    while (y <= max_y) : (y += 1) {
        var x: i32 = min_x;
        while (x <= max_x) : (x += 1) {
            result[write] = @intCast(@as(u32, @intCast(y)) * width + @as(u32, @intCast(x)));
            write += 1;
        }
    }
    return result;
}

/// Bresenham line of cell indices clamped to map bounds, used for drag interpolation.
pub fn lineIndices(allocator: Allocator, width: u32, height: u32, x0: i32, y0: i32, x1: i32, y1: i32) ![]u32 {
    var result: ArrayList(u32) = .empty;
    errdefer result.deinit(allocator);
    if (width == 0 or height == 0) return result.toOwnedSlice(allocator);
    var x = x0;
    var y = y0;
    const dx: i32 = @intCast(@abs(x1 - x0));
    const dy: i32 = -@as(i32, @intCast(@abs(y1 - y0)));
    const sx: i32 = if (x0 < x1) 1 else -1;
    const sy: i32 = if (y0 < y1) 1 else -1;
    var err: i32 = dx + dy;
    while (true) {
        if (x >= 0 and y >= 0 and x < @as(i32, @intCast(width)) and y < @as(i32, @intCast(height))) {
            const index: u32 = @as(u32, @intCast(y)) * width + @as(u32, @intCast(x));
            if (result.items.len == 0 or result.items[result.items.len - 1] != index) {
                try result.append(allocator, index);
            }
        }
        if (x == x1 and y == y1) break;
        const e2 = err * 2;
        if (e2 >= dy) {
            err += dy;
            x += sx;
        }
        if (e2 <= dx) {
            err += dx;
            y += sy;
        }
    }
    return result.toOwnedSlice(allocator);
}

/// Flood fill a bounded 4-connected region matching the source value under the seed.
pub fn floodFillIndices(
    allocator: Allocator,
    tilemap: *const Tilemap,
    layer_index: usize,
    start_x: i32,
    start_y: i32,
    replacement: u32,
) Error![]u32 {
    if (layer_index >= tilemap.layers.items.len) return error.LayerIndexOutOfBounds;
    if (start_x < 0 or start_y < 0 or start_x >= @as(i32, @intCast(tilemap.width)) or start_y >= @as(i32, @intCast(tilemap.height))) {
        return allocator.alloc(u32, 0);
    }
    const width: usize = tilemap.width;
    const height: usize = tilemap.height;
    const start: usize = @as(usize, @intCast(start_y)) * width + @as(usize, @intCast(start_x));
    const target: u32 = switch (tilemap.layers.items[layer_index].kind) {
        .plain => tilemap.layers.items[layer_index].plain_tiles[start],
        .auto_tile => @as(u32, tilemap.layers.items[layer_index].samples[start]),
    };
    if (target == replacement) return allocator.alloc(u32, 0);
    var visited = try allocator.alloc(u8, width * height);
    defer allocator.free(visited);
    @memset(visited, 0);
    var queue: ArrayList(u32) = .empty;
    defer queue.deinit(allocator);
    var result: ArrayList(u32) = .empty;
    errdefer result.deinit(allocator);
    visited[start] = 1;
    try queue.append(allocator, @intCast(start));
    var head: usize = 0;
    while (head < queue.items.len) : (head += 1) {
        const index = queue.items[head];
        const value = try tilemap.sourceValue(layer_index, index);
        if (value != target) continue;
        try result.append(allocator, index);
        const x = index % tilemap.width;
        const y = index / tilemap.width;
        if (x > 0 and visited[index - 1] == 0) {
            visited[index - 1] = 1;
            try queue.append(allocator, index - 1);
        }
        if (x + 1 < tilemap.width and visited[index + 1] == 0) {
            visited[index + 1] = 1;
            try queue.append(allocator, index + 1);
        }
        if (y > 0 and visited[index - tilemap.width] == 0) {
            visited[index - tilemap.width] = 1;
            try queue.append(allocator, index - tilemap.width);
        }
        if (y + 1 < tilemap.height and visited[index + tilemap.width] == 0) {
            visited[index + tilemap.width] = 1;
            try queue.append(allocator, index + tilemap.width);
        }
    }
    return result.toOwnedSlice(allocator);
}

// ---- Deterministic binary encoding ----

const Writer = struct {
    allocator: Allocator,
    bytes: ArrayList(u8) = .empty,

    fn deinit(self: *Writer) void {
        self.bytes.deinit(self.allocator);
    }
    fn raw(self: *Writer, data: []const u8) !void {
        try self.bytes.appendSlice(self.allocator, data);
    }
    fn u8v(self: *Writer, value: u8) !void {
        try self.bytes.append(self.allocator, value);
    }
    fn u32v(self: *Writer, value: u32) !void {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, value, .little);
        try self.raw(&buffer);
    }
    fn f32v(self: *Writer, value: f32) !void {
        try self.u32v(@bitCast(value));
    }
    fn string(self: *Writer, value: []const u8) !void {
        try self.u32v(@intCast(value.len));
        try self.raw(value);
    }
    fn finish(self: *Writer) ![]u8 {
        return self.bytes.toOwnedSlice(self.allocator);
    }
};

const Reader = struct {
    bytes: []const u8,
    cursor: usize = 0,

    fn take(self: *Reader, length: usize) ![]const u8 {
        if (length > self.bytes.len - self.cursor) return error.CorruptAsset;
        const result = self.bytes[self.cursor .. self.cursor + length];
        self.cursor += length;
        return result;
    }
    fn u8v(self: *Reader) !u8 {
        return (try self.take(1))[0];
    }
    fn u32v(self: *Reader) !u32 {
        var buffer: [4]u8 = undefined;
        @memcpy(&buffer, try self.take(4));
        return std.mem.readInt(u32, &buffer, .little);
    }
    fn f32v(self: *Reader) !f32 {
        return @bitCast(try self.u32v());
    }
    fn string(self: *Reader) ![]const u8 {
        return self.take(try self.u32v());
    }
};

pub fn encodeTileset(allocator: Allocator, tileset: *const Tileset) Error![]u8 {
    try tileset.validate();
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();
    try writer.raw(tileset_magic);
    try writer.u32v(tileset_format_version);
    try writer.string(tileset.atlas_texture);
    try writer.u32v(tileset.atlas_width);
    try writer.u32v(tileset.atlas_height);
    try writer.u32v(tileset.tile_width);
    try writer.u32v(tileset.tile_height);
    try writer.u32v(tileset.margin);
    try writer.u32v(tileset.spacing);
    try writer.u32v(@intCast(tileset.auto_sets.items.len));
    for (tileset.auto_sets.items) |set| {
        try writer.string(set.name);
        for (set.tiles) |tile| try writer.u32v(tile);
    }
    for (tileset.tile_flags) |flags| try writer.u8v(flags);
    return writer.finish();
}

pub fn decodeTileset(allocator: Allocator, bytes: []const u8) Error!Tileset {
    var reader: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, reader.take(tileset_magic.len) catch return error.CorruptTileset, tileset_magic)) return error.CorruptTileset;
    const tileset_version = reader.u32v() catch return error.CorruptTileset;
    if (!versioning.isSupported(.tileset, tileset_version)) return error.UnsupportedVersion;
    const texture = reader.string() catch return error.CorruptTileset;
    const atlas_width = reader.u32v() catch return error.CorruptTileset;
    const atlas_height = reader.u32v() catch return error.CorruptTileset;
    const tile_width = reader.u32v() catch return error.CorruptTileset;
    const tile_height = reader.u32v() catch return error.CorruptTileset;
    const margin = reader.u32v() catch return error.CorruptTileset;
    const spacing = reader.u32v() catch return error.CorruptTileset;
    var tileset = try Tileset.init(allocator, texture, atlas_width, atlas_height, tile_width, tile_height, margin, spacing);
    errdefer tileset.deinit();
    const set_count = reader.u32v() catch return error.CorruptTileset;
    if (set_count > 4096) return error.CorruptTileset;
    for (0..set_count) |_| {
        const name = reader.string() catch return error.CorruptTileset;
        var tiles: [16]u32 = undefined;
        for (&tiles) |*tile| tile.* = reader.u32v() catch return error.CorruptTileset;
        _ = tileset.addAutoTileSet(name, tiles) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.CorruptTileset,
        };
    }
    for (tileset.tile_flags) |*flags| {
        const value = reader.u8v() catch return error.CorruptTileset;
        if ((value & ~tile_flag_mask) != 0) return error.CorruptTileset;
        flags.* = value;
    }
    if (reader.cursor != reader.bytes.len) return error.CorruptTileset;
    return tileset;
}

pub fn encodeTilemap(allocator: Allocator, tilemap: *const Tilemap) Error![]u8 {
    try tilemap.validate();
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();
    try writer.raw(tilemap_magic);
    try writer.u32v(tilemap_format_version);
    try writer.string(tilemap.tileset);
    try writer.u32v(tilemap.width);
    try writer.u32v(tilemap.height);
    try writer.f32v(tilemap.tile_size);
    try writer.u32v(@intCast(tilemap.layers.items.len));
    for (tilemap.layers.items) |layer| {
        try writer.u8v(@backingInt(layer.kind));
        try writer.string(layer.name);
        try writer.u8v(@intFromBool(layer.visible));
        try writer.u8v(@intFromBool(layer.locked));
        switch (layer.kind) {
            .plain => for (layer.plain_tiles) |tile| try writer.u32v(tile),
            .auto_tile => {
                try writer.string(layer.auto_set);
                for (layer.samples) |sample| try writer.u8v(sample);
            },
        }
    }
    return writer.finish();
}

pub fn decodeTilemap(allocator: Allocator, bytes: []const u8) Error!Tilemap {
    var reader: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, reader.take(tilemap_magic.len) catch return error.CorruptTilemap, tilemap_magic)) return error.CorruptTilemap;
    const tilemap_version = reader.u32v() catch return error.CorruptTilemap;
    if (!versioning.isSupported(.tilemap, tilemap_version)) return error.UnsupportedVersion;
    const tileset_name = reader.string() catch return error.CorruptTilemap;
    const width = reader.u32v() catch return error.CorruptTilemap;
    const height = reader.u32v() catch return error.CorruptTilemap;
    const tile_size = reader.f32v() catch return error.CorruptTilemap;
    var tilemap = Tilemap.init(allocator, tileset_name, width, height, tile_size) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.CorruptTilemap,
    };
    errdefer tilemap.deinit();
    const layer_count = reader.u32v() catch return error.CorruptTilemap;
    if (layer_count > 4096) return error.CorruptTilemap;
    for (0..layer_count) |_| {
        const kind_byte = reader.u8v() catch return error.CorruptTilemap;
        const kind = std.enums.fromInt(LayerKind, kind_byte) orelse return error.CorruptTilemap;
        const name = reader.string() catch return error.CorruptTilemap;
        const visible_byte = reader.u8v() catch return error.CorruptTilemap;
        const locked_byte = reader.u8v() catch return error.CorruptTilemap;
        if (visible_byte > 1 or locked_byte > 1) return error.CorruptTilemap;
        switch (kind) {
            .plain => {
                const index = tilemap.addPlainLayer(name) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return error.CorruptTilemap,
                };
                const layer = &tilemap.layers.items[index];
                layer.visible = visible_byte != 0;
                layer.locked = locked_byte != 0;
                for (layer.plain_tiles) |*tile| tile.* = reader.u32v() catch return error.CorruptTilemap;
            },
            .auto_tile => {
                const auto_set = reader.string() catch return error.CorruptTilemap;
                const index = tilemap.addAutoTileLayer(name, auto_set) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => return error.CorruptTilemap,
                };
                const layer = &tilemap.layers.items[index];
                layer.visible = visible_byte != 0;
                layer.locked = locked_byte != 0;
                for (layer.samples) |*sample| {
                    const value = reader.u8v() catch return error.CorruptTilemap;
                    if (value > 1) return error.CorruptTilemap;
                    sample.* = value;
                }
            },
        }
    }
    if (reader.cursor != reader.bytes.len) return error.CorruptTilemap;
    tilemap.validate() catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.CorruptTilemap,
    };
    return tilemap;
}

fn checkTilemapAgainstTileset(tilemap: *const Tilemap, tileset: *const Tileset) Error!void {
    try tilemap.validate();
    // `tilemap.tileset` is the project tileset asset name, not the atlas texture path, so
    // identity is resolved by the caller before validating tile IDs and auto-tile sets.
    const max_tile = tileset.tileCount();
    for (tilemap.layers.items) |layer| {
        switch (layer.kind) {
            .plain => for (layer.plain_tiles) |tile| {
                if (tile > max_tile) return error.InvalidLayer;
            },
            .auto_tile => {
                if (tileset.findAutoTileSet(layer.auto_set) == null) return error.AutoTileSetNotFound;
            },
        }
    }
}

fn applyCellPatch(tilemap: *Tilemap, layer_index: usize, entries: []const PatchEntry, forward: bool) Error!void {
    if (layer_index >= tilemap.layers.items.len) return error.LayerIndexOutOfBounds;
    for (entries) |entry| {
        const value = if (forward) entry.after else entry.before;
        _ = try tilemap.setSourceValue(layer_index, entry.index, value);
    }
}

pub const PatchEntry = struct {
    index: u32,
    before: u32,
    after: u32,
};

pub const CellUpdate = struct {
    index: u32,
    value: u32,
};

/// Capture changed cells for one layer and apply them. Returns null when nothing changed.
pub fn applyLayerPatch(
    allocator: Allocator,
    tilemap: *Tilemap,
    layer_index: usize,
    updates: []const CellUpdate,
) Error!?[]PatchEntry {
    if (layer_index >= tilemap.layers.items.len) return error.LayerIndexOutOfBounds;
    var entries: ArrayList(PatchEntry) = .empty;
    errdefer entries.deinit(allocator);
    for (updates) |update| {
        if (update.index >= tilemap.cellCount()) return error.CellOutOfBounds;
        const before = try tilemap.sourceValue(layer_index, update.index);
        if (before == update.value) continue;
        try entries.append(allocator, .{ .index = update.index, .before = before, .after = update.value });
        _ = try tilemap.setSourceValue(layer_index, update.index, update.value);
    }
    if (entries.items.len == 0) {
        entries.deinit(allocator);
        return null;
    }
    const result = try entries.toOwnedSlice(allocator);
    return result;
}

pub fn applyPatch(tilemap: *Tilemap, layer_index: usize, entries: []const PatchEntry, forward: bool) Error!void {
    // Validate all indices before mutating to keep history replay atomic.
    if (layer_index >= tilemap.layers.items.len) return error.LayerIndexOutOfBounds;
    const cells = tilemap.cellCount();
    for (entries) |entry| {
        if (entry.index >= cells) return error.InvalidPatch;
        if (forward) {
            if (entry.after > 1 and tilemap.layers.items[layer_index].kind == .auto_tile) return error.InvalidPatch;
        } else {
            if (entry.before > 1 and tilemap.layers.items[layer_index].kind == .auto_tile) return error.InvalidPatch;
        }
    }
    try applyCellPatch(tilemap, layer_index, entries, forward);
}

const testing = std.testing;

test "tileset derives slicing columns/rows with margin and spacing" {
    var tileset = try Tileset.init(testing.allocator, "tiles", 130, 72, 16, 16, 2, 2);
    defer tileset.deinit();
    try testing.expectEqual(@as(u32, 7), tileset.columns());
    try testing.expectEqual(@as(u32, 3), tileset.rows());
    try testing.expectEqual(@as(u32, 21), tileset.tileCount());
    try testing.expectError(error.InvalidTileset, Tileset.init(testing.allocator, "", 32, 32, 16, 16, 0, 0));
    try testing.expectError(error.InvalidTileset, Tileset.init(testing.allocator, "tiles", 10, 10, 16, 16, 0, 0));
    try testing.expectError(error.InvalidTileset, Tileset.init(testing.allocator, "tiles", 32, 32, 0, 16, 0, 0));
}

test "tilemap validates by asset name semantics and rejects out-of-range tiles" {
    var tileset = try Tileset.init(testing.allocator, "assets/atlas.png", 32, 32, 16, 16, 0, 0);
    defer tileset.deinit();
    var map = try Tilemap.init(testing.allocator, "tiles/main", 2, 2, 1.0);
    defer map.deinit();
    const layer = try map.addPlainLayer("ground");
    try map.validateAgainstTileset(&tileset);
    _ = try map.setSourceValue(layer, 0, 5);
    try testing.expectError(error.InvalidLayer, map.validateAgainstTileset(&tileset));
    _ = try map.setSourceValue(layer, 0, 1);
    _ = try map.addAutoTileLayer("overlay", "missing");
    try testing.expectError(error.AutoTileSetNotFound, map.validateAgainstTileset(&tileset));
}

test "tileset auto-tile sets resolve masks and reject invalid tile ids" {
    var tileset = try Tileset.init(testing.allocator, "tiles", 64, 64, 16, 16, 0, 0);
    defer tileset.deinit();
    var mapping: [16]u32 = @splat(0);
    for (&mapping, 0..) |*slot, mask| slot.* = if (mask == 0 or mask == 3) 0 else @intCast(mask + 1);
    const index = try tileset.addAutoTileSet("grass", mapping);
    try testing.expectEqual(index, tileset.findAutoTileSet("grass").?);
    for (0..16) |mask| {
        const expected: ?u32 = if (mask == 0 or mask == 3) null else @intCast(mask + 1);
        try testing.expectEqual(expected, tileset.tileForMask(index, @intCast(mask)));
    }
    try testing.expectError(error.DuplicateAutoTileSet, tileset.addAutoTileSet("grass", mapping));
    try testing.expectError(error.InvalidTileset, tileset.addAutoTileSet("bad", @splat(99)));
    try testing.expectError(error.InvalidTileset, tileset.setAutoTile(index, 0, 99));
}

test "tilemap dual-grid masks, out-of-bounds samples, unassigned masks, and custom mapping" {
    var tileset = try Tileset.init(testing.allocator, "tiles", 64, 64, 16, 16, 0, 0);
    defer tileset.deinit();
    var grass: [16]u32 = @splat(0);
    grass[0] = 0;
    grass[4] = 1;
    _ = try tileset.addAutoTileSet("grass", grass);
    var rock: [16]u32 = @splat(0);
    rock[15] = 16;
    _ = try tileset.addAutoTileSet("rock", rock);

    var map = try Tilemap.init(testing.allocator, "tiles", 2, 2, 1.0);
    defer map.deinit();
    const grass_layer = try map.addAutoTileLayer("grass", "grass");
    const rock_layer = try map.addAutoTileLayer("rock", "rock");
    _ = try map.setSourceValue(grass_layer, 0, 1);
    for ([_]u32{ 0, 1, 2, 3 }) |index| _ = try map.setSourceValue(rock_layer, index, 1);
    try testing.expectEqual(@as(u8, 4), try map.autoMaskAt(grass_layer, 0, 0));
    try testing.expectEqual(@as(?u32, 1), try map.resolveCell(&tileset, grass_layer, 0, 0));
    try testing.expectEqual(@as(?u32, null), try map.resolveCell(&tileset, grass_layer, 1, 1));
    try testing.expectEqual(@as(?u32, 16), try map.resolveCell(&tileset, rock_layer, 0, 0));
    try testing.expectEqual(@as(?u32, null), try map.compositedTileAt(&tileset, 1, 1));
}

test "tilemap plain layers, visibility, layer order, and validation" {
    var tileset = try Tileset.init(testing.allocator, "tiles", 64, 64, 16, 16, 0, 0);
    defer tileset.deinit();
    const set: [16]u32 = @splat(1);
    _ = try tileset.addAutoTileSet("auto", set);

    var map = try Tilemap.init(testing.allocator, "tiles", 2, 2, 0.5);
    defer map.deinit();
    const plain = try map.addPlainLayer("ground");
    const overlay = try map.addAutoTileLayer("overlay", "auto");
    try testing.expectError(error.DuplicateLayer, map.addPlainLayer("ground"));
    _ = try map.setSourceValue(plain, 0, 3);
    _ = try map.setSourceValue(plain, 1, 5);
    map.layers.items[overlay].visible = false;
    try testing.expectEqual(@as(?u32, 3), try map.compositedTileAt(&tileset, 0, 0));
    try testing.expectEqual(@as(?u32, 5), try map.compositedTileAt(&tileset, 1, 0));
    map.layers.items[overlay].visible = false;
    try testing.expectEqual(@as(?u32, 3), try map.compositedTileAt(&tileset, 0, 0));
    try map.moveLayer(plain, 1);
    try testing.expectEqual(@as(usize, 1), map.layerIndex("ground").?);
    try map.validateAgainstTileset(&tileset);
    try map.removeLayer(0);
    try testing.expectEqual(@as(usize, 1), map.layers.items.len);
}

test "rectangle, line, and flood fill stay bounds confined" {
    const rect = try rectangleIndices(testing.allocator, 4, 3, -2, 1, 2, 9);
    defer testing.allocator.free(rect);
    try testing.expectEqual(@as(usize, 6), rect.len);
    try testing.expectEqual(@as(u32, 4), rect[0]);
    try testing.expectEqual(@as(u32, 10), rect[5]);
    const outside = try rectangleIndices(testing.allocator, 4, 3, 10, 10, 20, 20);
    defer testing.allocator.free(outside);
    try testing.expectEqual(@as(usize, 0), outside.len);

    const line = try lineIndices(testing.allocator, 5, 5, 0, 0, 4, 4);
    defer testing.allocator.free(line);
    try testing.expectEqual(@as(usize, 5), line.len);
    try testing.expectEqual(@as(u32, 18), line[3]);
    const clipped = try lineIndices(testing.allocator, 5, 5, -2, 0, 2, 0);
    defer testing.allocator.free(clipped);
    try testing.expectEqual(@as(usize, 3), clipped.len);

    var map = try Tilemap.init(testing.allocator, "tiles", 4, 4, 1.0);
    defer map.deinit();
    const layer = try map.addPlainLayer("ground");
    const fill = try floodFillIndices(testing.allocator, &map, layer, 1, 1, 7);
    defer testing.allocator.free(fill);
    try testing.expectEqual(@as(usize, 16), fill.len);
    const same = try floodFillIndices(testing.allocator, &map, layer, 0, 0, 0);
    defer testing.allocator.free(same);
    try testing.expectEqual(@as(usize, 0), same.len);
}

test "tilemap sparse patches and deterministic encode/decode round-trip" {
    var tileset = try Tileset.init(testing.allocator, "tiles", 64, 64, 16, 16, 1, 0);
    defer tileset.deinit();
    const mapping: [16]u32 = @splat(1);
    _ = try tileset.addAutoTileSet("rock", mapping);

    var map = try Tilemap.init(testing.allocator, "tiles", 3, 2, 0.75);
    defer map.deinit();
    const ground = try map.addPlainLayer("ground");
    const rock = try map.addAutoTileLayer("rock", "rock");
    const updates = [_]CellUpdate{
        .{ .index = 0, .value = 3 },
        .{ .index = 4, .value = 3 },
        .{ .index = 1, .value = 0 },
    };
    const patch = (try applyLayerPatch(testing.allocator, &map, ground, &updates)).?;
    defer testing.allocator.free(patch);
    try testing.expectEqual(@as(usize, 2), patch.len);
    try testing.expectEqual(@as(u32, 3), patch[0].after);
    try testing.expectEqual(@as(u32, 0), patch[1].before);
    try applyPatch(&map, ground, patch, false);
    try testing.expectEqual(@as(?u32, null), try map.resolveCell(&tileset, ground, 0, 0));
    try applyPatch(&map, ground, patch, true);
    try testing.expectEqual(@as(?u32, 3), try map.resolveCell(&tileset, ground, 0, 0));
    _ = try map.setSourceValue(rock, 1, 1);

    const encoded = try encodeTilemap(testing.allocator, &map);
    defer testing.allocator.free(encoded);
    var decoded = try decodeTilemap(testing.allocator, encoded);
    defer decoded.deinit();
    try testing.expectEqual(map.width, decoded.width);
    try testing.expectEqual(map.height, decoded.height);
    try testing.expectEqual(@as(f32, 0.75), decoded.tile_size);
    try testing.expectEqual(@as(usize, 2), decoded.layers.items.len);
    try testing.expectEqualStrings("rock", decoded.layers.items[1].auto_set);
    try testing.expectEqual(@as(u32, 3), decoded.layers.items[0].plain_tiles[0]);
    try testing.expectEqual(@as(u8, 1), decoded.layers.items[1].samples[1]);
    const encoded_again = try encodeTilemap(testing.allocator, &decoded);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);

    try tileset.setTileFlags(2, tile_flag_solid | tile_flag_water);
    try tileset.setTileFlags(4, tile_flag_hazard);
    const tileset_bytes = try encodeTileset(testing.allocator, &tileset);
    defer testing.allocator.free(tileset_bytes);
    var decoded_tileset = try decodeTileset(testing.allocator, tileset_bytes);
    defer decoded_tileset.deinit();
    try testing.expectEqual(@as(u32, 3), decoded_tileset.columns());
    try testing.expectEqual(@as(u32, 3), decoded_tileset.rows());
    try testing.expectEqual(@as(u32, 1), decoded_tileset.auto_sets.items[0].tiles[15]);
    try testing.expectEqual(@as(u8, tile_flag_solid | tile_flag_water), decoded_tileset.tileFlags(2));
    try testing.expectEqual(@as(u8, tile_flag_hazard), decoded_tileset.tileFlags(4));
    const tileset_again = try encodeTileset(testing.allocator, &decoded_tileset);
    defer testing.allocator.free(tileset_again);
    try testing.expectEqualSlices(u8, tileset_bytes, tileset_again);

    try testing.expectError(error.CorruptTilemap, decodeTilemap(testing.allocator, encoded[0 .. encoded.len - 1]));
    try testing.expectError(error.CorruptTileset, decodeTileset(testing.allocator, "nope"));
}
