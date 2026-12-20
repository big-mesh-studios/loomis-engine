//! Shared 2D editor viewport math: free editor camera, screen/world/tile/sample transforms,
//! pan, zoom-at-anchor, fit, and two-finger pinch helpers.
//!
//! This module is pure and toolkit agnostic so the editor UI, pointer/touch input, and tests
//! share the exact same conversions. Screen coordinates are top-left origin pixels; world
//! coordinates are +X right, +Y up (matching `render.components.Camera2D` and tiles).

const std = @import("std");

pub const Vec2 = [2]f32;

pub const Viewport = struct {
    x: f32 = 0,
    y: f32 = 0,
    width: f32 = 1,
    height: f32 = 1,
};

pub const EditorCamera2D = struct {
    center: Vec2 = .{ 0, 0 },
    /// World units visible across the vertical extent of the viewport.
    half_height: f32 = 6.0,

    pub const min_half_height: f32 = 0.125;
    pub const max_half_height: f32 = 4096.0;
    pub const default_half_height: f32 = 6.0;

    pub fn halfWidth(self: EditorCamera2D, aspect: f32) f32 {
        return self.halfHeightClamped() * @max(aspect, 0.0001);
    }

    pub fn halfHeightClamped(self: EditorCamera2D) f32 {
        if (!(self.half_height > 0) or !std.math.isFinite(self.half_height)) return default_half_height;
        return std.math.clamp(self.half_height, min_half_height, max_half_height);
    }

    pub fn bounds(self: EditorCamera2D, viewport: Viewport) Bounds {
        const aspect = viewportAspect(viewport);
        const half_h = self.halfHeightClamped();
        const half_w = half_h * aspect;
        return .{
            .min_x = self.center[0] - half_w,
            .max_x = self.center[0] + half_w,
            .min_y = self.center[1] - half_h,
            .max_y = self.center[1] + half_h,
        };
    }
};

pub const Bounds = struct {
    min_x: f32,
    max_x: f32,
    min_y: f32,
    max_y: f32,
};

pub fn viewportAspect(viewport: Viewport) f32 {
    if (!(viewport.width > 0) or !(viewport.height > 0)) return 1.0;
    return viewport.width / viewport.height;
}

fn normalizeViewport(viewport: Viewport) Viewport {
    return .{
        .x = viewport.x,
        .y = viewport.y,
        .width = if (viewport.width > 0) viewport.width else 1.0,
        .height = if (viewport.height > 0) viewport.height else 1.0,
    };
}

pub fn screenToWorld(camera: EditorCamera2D, viewport: Viewport, screen: Vec2) Vec2 {
    const vp = normalizeViewport(viewport);
    const aspect = viewportAspect(vp);
    const half_h = camera.halfHeightClamped();
    const half_w = half_h * aspect;
    const nx = ((screen[0] - vp.x) / vp.width) * 2.0 - 1.0;
    const ny = 1.0 - ((screen[1] - vp.y) / vp.height) * 2.0;
    return .{ camera.center[0] + nx * half_w, camera.center[1] + ny * half_h };
}

pub fn worldToScreen(camera: EditorCamera2D, viewport: Viewport, world: Vec2) Vec2 {
    const vp = normalizeViewport(viewport);
    const aspect = viewportAspect(vp);
    const half_h = camera.halfHeightClamped();
    const half_w = half_h * aspect;
    const nx = (world[0] - camera.center[0]) / half_w;
    const ny = (world[1] - camera.center[1]) / half_h;
    return .{
        vp.x + (nx + 1.0) * 0.5 * vp.width,
        vp.y + (1.0 - ny) * 0.5 * vp.height,
    };
}

/// Pixels per world unit on screen (vertical).
pub fn pixelsPerUnit(camera: EditorCamera2D, viewport: Viewport) f32 {
    const vp = normalizeViewport(viewport);
    return vp.height / (camera.halfHeightClamped() * 2.0);
}

/// Drag-pan by screen pixel deltas. Dragging right moves the world right (camera left).
pub fn panByPixels(camera: *EditorCamera2D, viewport: Viewport, dx: f32, dy: f32) void {
    const vp = normalizeViewport(viewport);
    const aspect = viewportAspect(vp);
    const half_h = camera.halfHeightClamped();
    const half_w = half_h * aspect;
    camera.center[0] -= (dx / vp.width) * half_w * 2.0;
    camera.center[1] += (dy / vp.height) * half_h * 2.0;
}

/// Multiply the visible scale by `factor` while keeping the world point under `anchor`
/// (screen pixel) fixed. `factor > 1` zooms in.
pub fn zoomAtScreenPoint(camera: *EditorCamera2D, viewport: Viewport, anchor: Vec2, factor: f32) void {
    if (!(factor > 0.0) or !std.math.isFinite(factor)) return;
    const before = screenToWorld(camera.*, viewport, anchor);
    const next_half = std.math.clamp(
        camera.halfHeightClamped() / factor,
        EditorCamera2D.min_half_height,
        EditorCamera2D.max_half_height,
    );
    camera.half_height = next_half;

    // With the new scale, solve the center so `anchor` still maps to `before`.
    const vp = normalizeViewport(viewport);
    const aspect = viewportAspect(vp);
    const half_w = next_half * aspect;
    const nx = ((anchor[0] - vp.x) / vp.width) * 2.0 - 1.0;
    const ny = 1.0 - ((anchor[1] - vp.y) / vp.height) * 2.0;
    camera.center[0] = before[0] - nx * half_w;
    camera.center[1] = before[1] - ny * next_half;
}

/// Zoom about the viewport center by a wheel/input factor.
pub fn zoomAtCenter(camera: *EditorCamera2D, viewport: Viewport, factor: f32) void {
    const vp = normalizeViewport(viewport);
    zoomAtScreenPoint(camera, vp, .{ vp.x + vp.width * 0.5, vp.y + vp.height * 0.5 }, factor);
}

/// Fit world bounds into the viewport with padding pixels on every side.
pub fn fitBounds(camera: *EditorCamera2D, viewport: Viewport, bounds: Bounds, padding_pixels: f32) void {
    const vp = normalizeViewport(viewport);
    const aspect = viewportAspect(vp);
    const usable_w = @max(vp.width - @max(padding_pixels, 0.0) * 2.0, 1.0);
    const usable_h = @max(vp.height - @max(padding_pixels, 0.0) * 2.0, 1.0);
    const world_w = @max(bounds.max_x - bounds.min_x, 0.0001);
    const world_h = @max(bounds.max_y - bounds.min_y, 0.0001);
    const half_from_height = (world_h * 0.5) * (vp.height / usable_h);
    const half_from_width = (world_w * 0.5) * (vp.height / usable_w) / aspect;
    const needed_half_h = @max(half_from_height, half_from_width);
    camera.half_height = std.math.clamp(needed_half_h, EditorCamera2D.min_half_height, EditorCamera2D.max_half_height);
    camera.center = .{ (bounds.min_x + bounds.max_x) * 0.5, (bounds.min_y + bounds.max_y) * 0.5 };
}

pub fn reset(camera: *EditorCamera2D) void {
    camera.* = .{};
}

/// Two-finger gesture update: pan by centroid delta and zoom around the current centroid.
/// Distances are screen pixel distances between the two pointers.
pub fn pinch(camera: *EditorCamera2D, viewport: Viewport, prev_mid: Vec2, new_mid: Vec2, prev_distance: f32, new_distance: f32) void {
    if (prev_distance > 0.0001 and new_distance > 0.0001) {
        zoomAtScreenPoint(camera, viewport, new_mid, new_distance / prev_distance);
    }
    panByPixels(camera, viewport, new_mid[0] - prev_mid[0], new_mid[1] - prev_mid[1]);
}

// ---- World <-> tile/sample lattice ----

pub const TileHit = struct {
    x: i32,
    y: i32,
};

/// Floor world coordinates into tile cell coordinates relative to `origin`.
pub fn worldToTile(world: Vec2, origin: Vec2, tile_size: f32) TileHit {
    const size = if (tile_size > 0.0001) tile_size else 1.0;
    return .{
        .x = @intFromFloat(@floor((world[0] - origin[0]) / size)),
        .y = @intFromFloat(@floor((world[1] - origin[1]) / size)),
    };
}

pub fn tileMinWorld(origin: Vec2, tile_size: f32, x: i32, y: i32) Vec2 {
    const size = if (tile_size > 0.0001) tile_size else 1.0;
    return .{
        origin[0] + @as(f32, @floatFromInt(x)) * size,
        origin[1] + @as(f32, @floatFromInt(y)) * size,
    };
}

pub fn tileCenterWorld(origin: Vec2, tile_size: f32, x: i32, y: i32) Vec2 {
    const min = tileMinWorld(origin, tile_size, x, y);
    const size = if (tile_size > 0.0001) tile_size else 1.0;
    return .{ min[0] + size * 0.5, min[1] + size * 0.5 };
}

/// Nearest auto-tile sample lattice vertex to a world point. Samples sit on integer lattice
/// coordinates at tile corners; stored samples cover [0, width) x [0, height).
pub fn nearestSample(world: Vec2, origin: Vec2, tile_size: f32) TileHit {
    const size = if (tile_size > 0.0001) tile_size else 1.0;
    return .{
        .x = @intFromFloat(@round((world[0] - origin[0]) / size)),
        .y = @intFromFloat(@round((world[1] - origin[1]) / size)),
    };
}

pub fn sampleLatticeSize(width: u32, height: u32) struct { width: u32, height: u32 } {
    return .{ .width = width + 1, .height = height + 1 };
}

pub fn sampleExists(width: u32, height: u32, x: i32, y: i32) bool {
    return x >= 0 and y >= 0 and x < @as(i32, @intCast(width)) and y < @as(i32, @intCast(height));
}

/// Tile cell range intersecting the visible viewport, clamped to [0, width) x [0, height).
pub fn visibleTileRange(camera: EditorCamera2D, viewport: Viewport, origin: Vec2, tile_size: f32, width: u32, height: u32) struct {
    min_x: i32,
    min_y: i32,
    max_x: i32,
    max_y: i32,
} {
    const bounds = camera.bounds(viewport);
    const min = worldToTile(.{ bounds.min_x, bounds.min_y }, origin, tile_size);
    const max = worldToTile(.{ bounds.max_x, bounds.max_y }, origin, tile_size);
    const max_x: i32 = @intCast(width);
    const max_y: i32 = @intCast(height);
    return .{
        .min_x = std.math.clamp(min.x, 0, max_x),
        .min_y = std.math.clamp(min.y, 0, max_y),
        .max_x = std.math.clamp(max.x + 1, 0, max_x),
        .max_y = std.math.clamp(max.y + 1, 0, max_y),
    };
}

const testing = std.testing;

test "viewport 2d screen/world round-trip and camera bounds" {
    const camera = EditorCamera2D{ .center = .{ 2, -1 }, .half_height = 4 };
    const vp = Viewport{ .x = 100, .y = 50, .width = 800, .height = 400 };
    try testing.expectApproxEqAbs(@as(f32, 2), screenToWorld(camera, vp, .{ 500, 250 })[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -1), screenToWorld(camera, vp, .{ 500, 250 })[1], 0.0001);
    // Top-left of viewport: world left/top corner (aspect 2 => half width 8).
    const tl = screenToWorld(camera, vp, .{ 100, 50 });
    try testing.expectApproxEqAbs(@as(f32, -6), tl[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 3), tl[1], 0.0001);
    const br = screenToWorld(camera, vp, .{ 900, 450 });
    try testing.expectApproxEqAbs(@as(f32, 10), br[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -5), br[1], 0.0001);
    const screen = worldToScreen(camera, vp, .{ 10, 3 });
    try testing.expectApproxEqAbs(@as(f32, 900), screen[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 50), screen[1], 0.001);
}

test "viewport 2d pan zoom-at-anchor, fit and reset" {
    var camera = EditorCamera2D{};
    const vp = Viewport{ .x = 0, .y = 0, .width = 400, .height = 200 };
    const anchor = Vec2{ 320, 40 };
    const before = screenToWorld(camera, vp, anchor);
    zoomAtScreenPoint(&camera, vp, anchor, 2.0);
    const after = screenToWorld(camera, vp, anchor);
    try testing.expectApproxEqAbs(before[0], after[0], 0.001);
    try testing.expectApproxEqAbs(before[1], after[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 3.0), camera.half_height, 0.001);

    panByPixels(&camera, vp, 40, 0);
    try testing.expectApproxEqAbs(@as(f32, 2.4), camera.center[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1.8), camera.center[1], 0.001);

    fitBounds(&camera, vp, .{ .min_x = 0, .max_x = 16, .min_y = 0, .max_y = 8 }, 0);
    try testing.expectApproxEqAbs(@as(f32, 8), camera.center[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 4), camera.center[1], 0.001);
    // Aspect 2 viewport: world width 16 dominates height 8 -> half height 4.
    try testing.expectApproxEqAbs(@as(f32, 4), camera.half_height, 0.001);

    reset(&camera);
    try testing.expectEqual(@as(f32, 0), camera.center[0]);
    try testing.expectEqual(@as(f32, 0), camera.center[1]);
    try testing.expectEqual(EditorCamera2D.default_half_height, camera.half_height);
}

test "viewport 2d pinch pans and zooms around centroid" {
    var camera = EditorCamera2D{};
    const vp = Viewport{ .x = 0, .y = 0, .width = 400, .height = 200 };
    const world_before = screenToWorld(camera, vp, .{ 200, 100 });
    pinch(&camera, vp, .{ 180, 100 }, .{ 220, 100 }, 40, 80);
    // Zoom doubled around the new centroid, and panned right by 40px.
    try testing.expectApproxEqAbs(@as(f32, 3.0), camera.half_height, 0.001);
    const world_after = screenToWorld(camera, vp, .{ 220, 100 });
    try testing.expect(world_after[0] >= world_before[0]);
}

test "viewport 2d tile and sample lattice mapping" {
    try testing.expectEqual(TileHit{ .x = 0, .y = 0 }, worldToTile(.{ 0.5, 0.5 }, .{ 0, 0 }, 1.0));
    try testing.expectEqual(TileHit{ .x = -1, .y = -1 }, worldToTile(.{ -0.01, -0.2 }, .{ 0, 0 }, 1.0));
    try testing.expectEqual(TileHit{ .x = 2, .y = 1 }, worldToTile(.{ 5.2, 3.9 }, .{ 1, 1 }, 2.0));
    try testing.expectEqual(@as(f32, 3), tileMinWorld(.{ 1, 1 }, 2.0, 1, 0)[0]);
    try testing.expectEqual(@as(f32, 4), tileCenterWorld(.{ 1, 1 }, 2.0, 1, 0)[0]);
    try testing.expectEqual(TileHit{ .x = 0, .y = 1 }, nearestSample(.{ 0.2, 0.8 }, .{ 0, 0 }, 1.0));
    try testing.expectEqual(TileHit{ .x = 1, .y = 1 }, nearestSample(.{ 0.7, 0.8 }, .{ 0, 0 }, 1.0));
    const lattice = sampleLatticeSize(4, 3);
    try testing.expectEqual(@as(u32, 5), lattice.width);
    try testing.expectEqual(@as(u32, 4), lattice.height);
    try testing.expect(sampleExists(4, 3, 3, 2));
    try testing.expect(!sampleExists(4, 3, 4, 2));
    try testing.expect(!sampleExists(4, 3, -1, 0));
}

test "viewport 2d visible tile range clamps to map" {
    var camera = EditorCamera2D{ .center = .{ 8, 8 }, .half_height = 4 };
    const vp = Viewport{ .x = 0, .y = 0, .width = 800, .height = 400 };
    const range = visibleTileRange(camera, vp, .{ 0, 0 }, 1.0, 16, 16);
    try testing.expectEqual(@as(i32, 0), range.min_x);
    try testing.expectEqual(@as(i32, 16), range.max_x);
    camera.center = .{ 100, 100 };
    const clamped = visibleTileRange(camera, vp, .{ 0, 0 }, 1.0, 16, 16);
    try testing.expect(clamped.min_x >= 0 and clamped.max_x <= 16);
    try testing.expect(clamped.min_y >= 0 and clamped.max_y <= 16);
}
