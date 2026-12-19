//! ECS-driven scene rendering for the first Phase 3 slice.
//!
//! A camera entity selects either the 2D or 3D render domain. A Camera2D sees TilemapRenderer
//! and Sprite entities whose layer mask intersects its own; a Camera3D sees MeshInstance3D
//! entities. Geometry is built on the CPU for this slice, keeping the ECS/render contracts
//! visible before batching and GPU resource caches arrive.

const std = @import("std");
const World = @import("../ecs/world.zig").World;
const Entity = @import("../ecs/entity.zig").Entity;
const math = @import("math.zig");
const rhi = @import("rhi.zig");
const types = @import("types.zig");
const components = @import("components.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;
const Color = types.Color;
const TextureHandle = types.TextureHandle;

pub const Tilemap = struct {
    width: u32,
    height: u32,
    /// Row-major tile IDs; zero is empty, non-zero selects an atlas tile (one-based).
    tiles: []const u32,
};

pub const RenderAssets = struct {
    allocator: Allocator,
    tilemaps: ArrayList(Tilemap) = .empty,

    pub fn init(allocator: Allocator) RenderAssets {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *RenderAssets) void {
        self.tilemaps.deinit(self.allocator);
        self.* = undefined;
    }

    /// Returns a one-based tilemap handle for TilemapRenderer.tilemap.
    pub fn addTilemap(self: *RenderAssets, tilemap: Tilemap) !u32 {
        try self.tilemaps.append(self.allocator, tilemap);
        return @intCast(self.tilemaps.items.len);
    }

    pub fn getTilemap(self: *const RenderAssets, handle: u32) ?*const Tilemap {
        if (handle == 0 or handle > self.tilemaps.items.len) return null;
        return &self.tilemaps.items[handle - 1];
    }
};

pub fn camera2DViewProjection(camera: components.Camera2D, aspect: f32) math.Mat4 {
    const half_width = camera.half_height * aspect;
    return math.ortho(
        camera.center[0] - half_width,
        camera.center[0] + half_width,
        camera.center[1] - camera.half_height,
        camera.center[1] + camera.half_height,
        -1,
        1,
    );
}

pub fn camera3DViewProjection(camera: components.Camera3D, aspect: f32) math.Mat4 {
    const view = math.lookAt(camera.eye, camera.target, camera.up);
    const projection = math.perspective(
        camera.fov_degrees * std.math.pi / 180.0,
        aspect,
        camera.near,
        camera.far,
    );
    return math.multiply(projection, view);
}

pub const SceneRenderer = struct {
    allocator: Allocator,
    renderer: *rhi.Renderer,
    assets: *const RenderAssets,
    scratch: ArrayList(Vertex) = .empty,

    pub fn init(allocator: Allocator, renderer: *rhi.Renderer, assets: *const RenderAssets) SceneRenderer {
        return .{ .allocator = allocator, .renderer = renderer, .assets = assets };
    }

    pub fn deinit(self: *SceneRenderer) void {
        self.scratch.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn renderCamera(
        self: *SceneRenderer,
        world: *const World,
        camera_entity: Entity,
        width: i32,
        height: i32,
    ) !void {
        const aspect = @as(f32, @floatFromInt(@max(width, 1))) / @as(f32, @floatFromInt(@max(height, 1)));
        if (world.get(camera_entity, components.Camera2D)) |camera| {
            self.renderer.beginFrame(width, height, camera.background);
            try self.render2D(world, camera.*, aspect);
        } else if (world.get(camera_entity, components.Camera3D)) |camera| {
            self.renderer.beginFrame(width, height, camera.background);
            self.render3D(world, camera.*, aspect);
        } else {
            return error.EntityIsNotACamera;
        }
        self.renderer.endFrame();
    }

    fn render2D(self: *SceneRenderer, world: *const World, camera: components.Camera2D, aspect: f32) !void {
        const view_projection = camera2DViewProjection(camera, aspect);

        var tilemaps = try world.query(.{components.TilemapRenderer}, .{});
        while (tilemaps.next()) |item| {
            const map_renderer = item.values[0];
            if ((map_renderer.layer_mask & camera.layer_mask) == 0) continue;
            const tilemap = self.assets.getTilemap(map_renderer.tilemap) orelse return error.InvalidTilemapHandle;
            const columns: f32 = @floatFromInt(@max(map_renderer.atlas_columns, 1));
            const rows: f32 = @floatFromInt(@max(map_renderer.atlas_rows, 1));
            for (0..tilemap.height) |y| {
                for (0..tilemap.width) |x| {
                    const tile = tilemap.tiles[y * tilemap.width + x];
                    if (tile == 0) continue;
                    const atlas_index = tile - 1;
                    const column = @as(f32, @floatFromInt(atlas_index % map_renderer.atlas_columns));
                    const row = @as(f32, @floatFromInt(atlas_index / map_renderer.atlas_columns));
                    const tex_u0 = column / columns;
                    const tex_v0 = row / rows;
                    const x0 = @as(f32, @floatFromInt(x)) * map_renderer.tile_size;
                    const y0 = @as(f32, @floatFromInt(y)) * map_renderer.tile_size;
                    try appendQuad2D(
                        &self.scratch,
                        self.allocator,
                        .{ x0, y0 },
                        .{ x0 + map_renderer.tile_size, y0 + map_renderer.tile_size },
                        .{ tex_u0, tex_v0, tex_u0 + 1.0 / columns, tex_v0 + 1.0 / rows },
                        types.white,
                    );
                }
            }
            self.flush(map_renderer.texture, view_projection, false);
        }

        var sprites = try world.query(.{ components.Transform2D, components.Sprite }, .{});
        var current_texture: TextureHandle = .{};
        var have_batch = false;
        while (sprites.next()) |item| {
            const transform = item.values[0];
            const sprite = item.values[1];
            if ((sprite.layer_mask & camera.layer_mask) == 0) continue;
            if (have_batch and sprite.texture.id != current_texture.id) {
                self.flush(current_texture, view_projection, false);
                have_batch = false;
            }
            current_texture = sprite.texture;
            have_batch = true;

            const cos_r = @cos(transform.rotation_radians);
            const sin_r = @sin(transform.rotation_radians);
            const hx = sprite.size[0] * transform.scale[0] * 0.5;
            const hy = sprite.size[1] * transform.scale[1] * 0.5;
            const local = [4][2]f32{ .{ -hx, -hy }, .{ hx, -hy }, .{ hx, hy }, .{ -hx, hy } };
            var corners: [4][2]f32 = undefined;
            for (local, 0..) |point, index| {
                corners[index] = .{
                    transform.position[0] + point[0] * cos_r - point[1] * sin_r,
                    transform.position[1] + point[0] * sin_r + point[1] * cos_r,
                };
            }
            try appendQuadCorners(
                &self.scratch,
                self.allocator,
                corners,
                .{ sprite.uv[0], sprite.uv[1], sprite.uv[2], sprite.uv[3] },
                sprite.color,
            );
        }
        if (have_batch) self.flush(current_texture, view_projection, false);
    }

    fn render3D(self: *SceneRenderer, world: *const World, camera: components.Camera3D, aspect: f32) void {
        const view_projection = camera3DViewProjection(camera, aspect);
        var meshes = world.query(.{ components.Transform3D, components.MeshInstance3D }, .{}) catch return;
        while (meshes.next()) |item| {
            const transform = item.values[0];
            const instance = item.values[1];
            if ((instance.layer_mask & camera.layer_mask) == 0) continue;
            const scale = if (world.get(item.entity, components.Scale3D)) |scale_component| scale_component.scale else [3]f32{ 1, 1, 1 };
            switch (instance.mesh) {
                .cube => {
                    self.scratch.clearRetainingCapacity();
                    appendCube(&self.scratch, self.allocator, instance.color) catch continue;
                    const model_view_projection = math.multiply(view_projection, transform.modelMatrix(scale));
                    self.renderer.drawBatch(
                        self.scratch.items,
                        self.renderer.solidTexture(),
                        model_view_projection,
                        true,
                    );
                    self.scratch.clearRetainingCapacity();
                },
            }
        }
    }

    fn flush(self: *SceneRenderer, texture: TextureHandle, view_projection: math.Mat4, use_depth: bool) void {
        if (self.scratch.items.len == 0) return;
        self.renderer.drawBatch(self.scratch.items, texture, view_projection, use_depth);
        self.scratch.clearRetainingCapacity();
    }
};

fn appendQuad2D(
    scratch: *ArrayList(Vertex),
    allocator: Allocator,
    min: [2]f32,
    max: [2]f32,
    uv: [4]f32,
    color: Color,
) !void {
    try appendQuadCorners(
        scratch,
        allocator,
        .{ .{ min[0], min[1] }, .{ max[0], min[1] }, .{ max[0], max[1] }, .{ min[0], max[1] } },
        uv,
        color,
    );
}

fn appendQuadCorners(
    scratch: *ArrayList(Vertex),
    allocator: Allocator,
    corners: [4][2]f32,
    uv: [4]f32,
    color: Color,
) !void {
    const uvs = [4][2]f32{
        .{ uv[0], uv[1] },
        .{ uv[2], uv[1] },
        .{ uv[2], uv[3] },
        .{ uv[0], uv[3] },
    };
    const order = [6]usize{ 0, 1, 2, 0, 2, 3 };
    for (order) |index| {
        try scratch.append(allocator, .{
            .position = .{ corners[index][0], corners[index][1], 0 },
            .uv = uvs[index],
            .color = color,
        });
    }
}

fn appendQuad3D(
    scratch: *ArrayList(Vertex),
    allocator: Allocator,
    a: [3]f32,
    b: [3]f32,
    c: [3]f32,
    d: [3]f32,
    color: Color,
) !void {
    const corners = [4][3]f32{ a, b, c, d };
    const order = [6]usize{ 0, 1, 2, 0, 2, 3 };
    for (order) |index| {
        try scratch.append(allocator, .{
            .position = corners[index],
            .uv = .{ 0.5, 0.5 },
            .color = color,
        });
    }
}

fn shaded(color: Color, factor: f32) Color {
    return .{ .r = color.r * factor, .g = color.g * factor, .b = color.b * factor, .a = color.a };
}

fn appendCube(scratch: *ArrayList(Vertex), allocator: Allocator, color: Color) !void {
    try appendQuad3D(scratch, allocator, .{ -1, -1, 1 }, .{ 1, -1, 1 }, .{ 1, 1, 1 }, .{ -1, 1, 1 }, shaded(color, 1.0));
    try appendQuad3D(scratch, allocator, .{ 1, -1, -1 }, .{ -1, -1, -1 }, .{ -1, 1, -1 }, .{ 1, 1, -1 }, shaded(color, 0.6));
    try appendQuad3D(scratch, allocator, .{ 1, -1, 1 }, .{ 1, -1, -1 }, .{ 1, 1, -1 }, .{ 1, 1, 1 }, shaded(color, 0.85));
    try appendQuad3D(scratch, allocator, .{ -1, -1, -1 }, .{ -1, -1, 1 }, .{ -1, 1, 1 }, .{ -1, 1, -1 }, shaded(color, 0.7));
    try appendQuad3D(scratch, allocator, .{ -1, 1, 1 }, .{ 1, 1, 1 }, .{ 1, 1, -1 }, .{ -1, 1, -1 }, shaded(color, 0.95));
    try appendQuad3D(scratch, allocator, .{ -1, -1, -1 }, .{ 1, -1, -1 }, .{ 1, -1, 1 }, .{ -1, -1, 1 }, shaded(color, 0.45));
}

const testing = std.testing;

test "2d and 3d camera projections differ by domain" {
    const camera2d = components.Camera2D{ .center = .{ 2, 3 }, .half_height = 4 };
    const projection = camera2DViewProjection(camera2d, 2.0);
    const center = math.transformPoint(projection, .{ 2, 3, 0 });
    try testing.expectApproxEqAbs(@as(f32, 0), center[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0), center[1], 0.0001);

    const camera3d = components.Camera3D{ .eye = .{ 0, 0, 5 }, .target = .{ 0, 0, 0 } };
    const clip = math.transformPoint(camera3DViewProjection(camera3d, 1.0), .{ 0, 0, 0 });
    try testing.expectApproxEqAbs(@as(f32, 0), clip[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0), clip[1], 0.0001);
    try testing.expect(clip[2] > 0);
}

test "render assets assign one-based tilemap handles" {
    var assets = RenderAssets.init(testing.allocator);
    defer assets.deinit();
    const tiles = [_]u32{ 1, 2, 0, 3 };
    const handle = try assets.addTilemap(.{ .width = 2, .height = 2, .tiles = &tiles });
    try testing.expectEqual(@as(u32, 1), handle);
    try testing.expectEqual(@as(u32, 3), assets.getTilemap(handle).?.tiles[3]);
    try testing.expect(assets.getTilemap(0) == null);
    try testing.expect(assets.getTilemap(2) == null);
}

test "cube geometry has six coloured quads and a stable vertex count" {
    var vertices: ArrayList(Vertex) = .empty;
    defer vertices.deinit(testing.allocator);
    try appendCube(&vertices, testing.allocator, .{ .r = 1, .g = 0, .b = 0, .a = 1 });
    try testing.expectEqual(@as(usize, 36), vertices.items.len);
    var min: f32 = 10;
    var max: f32 = -10;
    for (vertices.items) |vertex| {
        for (vertex.position) |coordinate| {
            min = @min(min, coordinate);
            max = @max(max, coordinate);
        }
    }
    try testing.expectEqual(@as(f32, -1), min);
    try testing.expectEqual(@as(f32, 1), max);
}
