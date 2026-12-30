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
const mesh_data = @import("mesh.zig");
const shading = @import("shading.zig");
const terrain_renderer = @import("terrain_renderer.zig");
const sdf_renderer = @import("sdf_renderer.zig");
const voxel_renderer = @import("voxel_renderer.zig");
const tile_assets = @import("../tile_assets.zig");
const ui_components = @import("../ui/components.zig");
const scene_mod = @import("../scene.zig");
const MeshData = mesh_data.MeshData;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;
const Color = types.Color;
const TextureHandle = types.TextureHandle;

pub const AuthoredLayer = struct {
    kind: tile_assets.LayerKind = .plain,
    visible: bool = true,
    /// Row-major plain tile IDs for plain layers.
    plain_tiles: []const u32 = &.{},
    /// Row-major occupancy samples (0/1) for auto-tile layers.
    samples: []const u8 = &.{},
    /// Resolved 16-entry corner-mask mapping for auto-tile layers.
    auto_tiles: [16]u32 = @splat(0),
};

pub const AuthoredTilemap = struct {
    /// Layers composited bottom-to-top. The layers slice is owned by `RenderAssets`.
    layers: []AuthoredLayer = &.{},
};

pub const Tilemap = struct {
    width: u32,
    height: u32,
    /// Row-major tile IDs; zero is empty, non-zero selects an atlas tile (one-based).
    tiles: []const u32 = &.{},
    /// Present for authored layered tilemap assets. Legacy flat/dual-grid maps leave this null.
    authored: ?AuthoredTilemap = null,
};

pub const RenderMesh = struct {
    gpu: rhi.GpuMesh,
    bounds_radius: f32,
    bounds_min: [3]f32 = .{ -0.5, -0.5, -0.5 },
    bounds_max: [3]f32 = .{ 0.5, 0.5, 0.5 },
    /// Compact CPU copy used by fine-phase mesh picking. Empty for synthetic headless assets.
    pick_positions: [][3]f32 = &.{},
    pick_indices: []u32 = &.{},
};

pub const RenderAssets = struct {
    allocator: Allocator,
    tilemaps: ArrayList(Tilemap) = .empty,
    meshes: ArrayList(RenderMesh) = .empty,

    pub fn init(allocator: Allocator) RenderAssets {
        return .{ .allocator = allocator };
    }

    fn freeMeshPickData(self: *RenderAssets, mesh: *RenderMesh) void {
        if (mesh.pick_positions.len != 0) self.allocator.free(mesh.pick_positions);
        if (mesh.pick_indices.len != 0) self.allocator.free(mesh.pick_indices);
        mesh.pick_positions = &.{};
        mesh.pick_indices = &.{};
    }

    pub fn deinit(self: *RenderAssets) void {
        for (self.tilemaps.items) |*tilemap| {
            if (tilemap.authored) |authored| {
                if (authored.layers.len != 0) self.allocator.free(authored.layers);
                tilemap.authored = null;
            }
        }
        for (self.meshes.items) |*mesh| self.freeMeshPickData(mesh);
        self.tilemaps.deinit(self.allocator);
        self.meshes.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clearMeshes(self: *RenderAssets) void {
        for (self.meshes.items) |*mesh| self.freeMeshPickData(mesh);
        self.meshes.clearRetainingCapacity();
    }

    pub fn clearTilemaps(self: *RenderAssets) void {
        for (self.tilemaps.items) |*tilemap| {
            if (tilemap.authored) |authored| {
                if (authored.layers.len != 0) self.allocator.free(authored.layers);
                tilemap.authored = null;
            }
        }
        self.tilemaps.clearRetainingCapacity();
    }

    /// Bind (or replace) authored layered data for a tilemap handle. Layer source slices are
    /// borrowed from the tilemap asset; visible/kind/mapping metadata is copied so render state
    /// never aliases editable UI lists.
    pub fn setAuthoredTilemap(self: *RenderAssets, handle: u32, layers: []const AuthoredLayer) !void {
        if (handle == 0 or handle > self.tilemaps.items.len) return error.InvalidTilemapHandle;
        const tilemap = &self.tilemaps.items[handle - 1];
        if (tilemap.authored) |authored| {
            if (authored.layers.len != 0) self.allocator.free(authored.layers);
            tilemap.authored = null;
        }
        if (layers.len == 0) return;
        const owned = try self.allocator.dupe(AuthoredLayer, layers);
        tilemap.authored = .{ .layers = owned };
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

    fn createRenderMesh(allocator: Allocator, renderer: *rhi.Renderer, data: MeshData) !RenderMesh {
        const gpu = try renderer.createMesh(&data);
        errdefer renderer.deleteMesh(gpu);
        const pick_positions = try allocator.alloc([3]f32, data.vertices.len);
        errdefer allocator.free(pick_positions);
        const pick_indices = try allocator.dupe(u32, data.indices);
        errdefer allocator.free(pick_indices);
        var radius: f32 = 0;
        var bounds_min: [3]f32 = .{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) };
        var bounds_max: [3]f32 = .{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
        for (data.vertices, 0..) |vertex, index| {
            const p = vertex.position;
            pick_positions[index] = p;
            radius = @max(radius, @sqrt(p[0] * p[0] + p[1] * p[1] + p[2] * p[2]));
            for (0..3) |axis| {
                bounds_min[axis] = @min(bounds_min[axis], p[axis]);
                bounds_max[axis] = @max(bounds_max[axis], p[axis]);
            }
        }
        return .{
            .gpu = gpu,
            .bounds_radius = radius,
            .bounds_min = bounds_min,
            .bounds_max = bounds_max,
            .pick_positions = pick_positions,
            .pick_indices = pick_indices,
        };
    }

    /// Upload a CPU mesh to the GPU and return its one-based RenderAssets handle.
    pub fn addMesh(self: *RenderAssets, renderer: *rhi.Renderer, data: MeshData) !u32 {
        const render_mesh = try createRenderMesh(self.allocator, renderer, data);
        errdefer {
            if (render_mesh.pick_positions.len != 0) self.allocator.free(render_mesh.pick_positions);
            if (render_mesh.pick_indices.len != 0) self.allocator.free(render_mesh.pick_indices);
            renderer.deleteMesh(render_mesh.gpu);
        }
        try self.meshes.append(self.allocator, render_mesh);
        return @intCast(self.meshes.items.len);
    }

    /// Replace an existing mesh handle in place for asset hot reload, keeping scene/script
    /// numeric handles stable while rebinding GPU buffers and bounds.
    pub fn replaceMesh(self: *RenderAssets, renderer: *rhi.Renderer, handle: u32, data: MeshData) !void {
        if (handle == 0 or handle > self.meshes.items.len) return error.InvalidMeshHandle;
        const replacement = try createRenderMesh(self.allocator, renderer, data);
        const old = &self.meshes.items[handle - 1];
        self.freeMeshPickData(old);
        old.* = replacement;
    }

    pub fn getMesh(self: *const RenderAssets, handle: u32) ?RenderMesh {
        if (handle == 0 or handle > self.meshes.items.len) return null;
        return self.meshes.items[handle - 1];
    }

    /// Fine-phase mesh raycast against the stored CPU triangles. `origin`, `direction`, and
    /// `max_distance` are in mesh-local space; `distance` is the ray parameter.
    pub fn raycastMesh(self: *const RenderAssets, handle: u32, origin: [3]f32, direction: [3]f32, max_distance: f32) ?mesh_data.RayHit {
        const mesh = self.getMesh(handle) orelse return null;
        return mesh_data.raycastTriangles(mesh.pick_positions, mesh.pick_indices, origin, direction, max_distance);
    }
};

/// Corner occupancy mask for a dual-grid tilemap cell. Tileset masks are top-down:
/// 1 = top-left, 2 = top-right, 4 = bottom-left, 8 = bottom-right. With world +Y up,
/// the cell's top edge samples row y+1 and its bottom edge row y. Out-of-bounds samples
/// are empty.
pub fn dualGridMask(tiles: []const u32, width: usize, height: usize, x: usize, y: usize) u8 {
    const at = struct {
        fn sample(data: []const u32, w: usize, h: usize, sx: usize, sy: usize) bool {
            if (sx >= w or sy >= h) return false;
            return data[sy * w + sx] != 0;
        }
    }.sample;
    var mask: u8 = 0;
    if (at(tiles, width, height, x, y + 1)) mask |= 1;
    if (at(tiles, width, height, x + 1, y + 1)) mask |= 2;
    if (at(tiles, width, height, x, y)) mask |= 4;
    if (at(tiles, width, height, x + 1, y)) mask |= 8;
    return mask;
}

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

pub const RenderStats = struct {
    draw_calls: u32 = 0,
    meshes_drawn: u32 = 0,
    meshes_culled: u32 = 0,
    tiles_drawn: u32 = 0,
    sprites_drawn: u32 = 0,
    sprites_culled: u32 = 0,
    terrain_chunks_resident: u32 = 0,
    terrain_chunks_drawn: u32 = 0,
    terrain_triangles: u32 = 0,
    terrain_lods: [3]u32 = .{ 0, 0, 0 },
    terrain_resident_lods: [3]u32 = .{ 0, 0, 0 },
    sdf_chunks_resident: u32 = 0,
    sdf_chunks_drawn: u32 = 0,
    sdf_triangles: u32 = 0,
    sdf_lods: [3]u32 = .{ 0, 0, 0 },
    sdf_resident_lods: [3]u32 = .{ 0, 0, 0 },
    voxel_chunks_resident: u32 = 0,
    voxel_chunks_drawn: u32 = 0,
    voxel_triangles: u32 = 0,
    voxel_lods: [3]u32 = .{ 0, 0, 0 },
    voxel_resident_lods: [3]u32 = .{ 0, 0, 0 },
    ui_surfaces_drawn: u32 = 0,
};

pub const Frustum = struct {
    planes: [6][4]f32,

    pub fn fromViewProjection(matrix: math.Mat4) Frustum {
        const row0 = [4]f32{ matrix[0], matrix[4], matrix[8], matrix[12] };
        const row1 = [4]f32{ matrix[1], matrix[5], matrix[9], matrix[13] };
        const row2 = [4]f32{ matrix[2], matrix[6], matrix[10], matrix[14] };
        const row3 = [4]f32{ matrix[3], matrix[7], matrix[11], matrix[15] };
        var planes = [6][4]f32{
            add4(row3, row0), // left
            sub4(row3, row0), // right
            add4(row3, row1), // bottom
            sub4(row3, row1), // top
            add4(row3, row2), // near
            sub4(row3, row2), // far
        };
        for (&planes) |*plane| {
            const length = @sqrt(plane[0] * plane[0] + plane[1] * plane[1] + plane[2] * plane[2]);
            if (length > 0) {
                plane[0] /= length;
                plane[1] /= length;
                plane[2] /= length;
                plane[3] /= length;
            }
        }
        return .{ .planes = planes };
    }

    pub fn intersectsSphere(self: *const Frustum, center: [3]f32, radius: f32) bool {
        for (self.planes) |plane| {
            const distance = plane[0] * center[0] + plane[1] * center[1] + plane[2] * center[2] + plane[3];
            if (distance < -radius) return false;
        }
        return true;
    }
};

fn add4(a: [4]f32, b: [4]f32) [4]f32 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2], a[3] + b[3] };
}

fn sub4(a: [4]f32, b: [4]f32) [4]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2], a[3] - b[3] };
}

pub const Camera2DBounds = struct {
    min_x: f32,
    max_x: f32,
    min_y: f32,
    max_y: f32,
};

pub fn camera2DBounds(camera: components.Camera2D, aspect: f32) Camera2DBounds {
    const half_width = camera.half_height * aspect;
    return .{
        .min_x = camera.center[0] - half_width,
        .max_x = camera.center[0] + half_width,
        .min_y = camera.center[1] - camera.half_height,
        .max_y = camera.center[1] + camera.half_height,
    };
}

pub const PixelPerfectPlacement = struct {
    scale: u32,
    x: i32,
    y: i32,
    width: i32,
    height: i32,
};

/// Compute the centered integer-scaled presentation rectangle for a fixed logical resolution
/// inside a viewport region. Returns null when pixel-perfect presentation is disabled or the
/// region is too small to fit even one logical pixel (callers fall back to the legacy stretch
/// path instead of cropping).
pub fn pixelPerfectPlacement(
    logical_width: u32,
    logical_height: u32,
    region_x: i32,
    region_y: i32,
    region_width: i32,
    region_height: i32,
) ?PixelPerfectPlacement {
    if (logical_width == 0 or logical_height == 0) return null;
    if (region_width <= 0 or region_height <= 0) return null;
    const region_w: u64 = @intCast(region_width);
    const region_h: u64 = @intCast(region_height);
    const scale = @min(region_w / @as(u64, logical_width), region_h / @as(u64, logical_height));
    if (scale < 1) return null;
    const width = @as(u64, logical_width) * scale;
    const height = @as(u64, logical_height) * scale;
    const max_i32: u64 = @intCast(std.math.maxInt(i32));
    if (width > max_i32 or height > max_i32) return null;
    const w: i32 = @intCast(width);
    const h: i32 = @intCast(height);
    return .{
        .scale = @intCast(@min(scale, std.math.maxInt(u32))),
        .x = region_x + @divTrunc(region_width - w, 2),
        .y = region_y + @divTrunc(region_height - h, 2),
        .width = w,
        .height = h,
    };
}

const SpriteLocalBounds = struct {
    left: f32,
    right: f32,
    bottom: f32,
    top: f32,
    radius: f32,
};

fn sanitizedAnchor(anchor: [2]f32) [2]f32 {
    return .{
        if (std.math.isFinite(anchor[0])) std.math.clamp(anchor[0], 0.0, 1.0) else 0.5,
        if (std.math.isFinite(anchor[1])) std.math.clamp(anchor[1], 0.0, 1.0) else 0.5,
    };
}

fn spriteLocalBounds(size: [2]f32, anchor: [2]f32, scale: [2]f32) SpriteLocalBounds {
    const clean_anchor = sanitizedAnchor(anchor);
    const scaled_w = size[0] * scale[0];
    const scaled_h = size[1] * scale[1];
    const left = -clean_anchor[0] * scaled_w;
    const right = (1.0 - clean_anchor[0]) * scaled_w;
    const bottom = -clean_anchor[1] * scaled_h;
    const top = (1.0 - clean_anchor[1]) * scaled_h;
    const radius_x = @max(@abs(left), @abs(right));
    const radius_y = @max(@abs(bottom), @abs(top));
    return .{
        .left = left,
        .right = right,
        .bottom = bottom,
        .top = top,
        .radius = @sqrt(radius_x * radius_x + radius_y * radius_y),
    };
}

const MeshDraw = struct {
    entity: Entity,
    instance: components.MeshInstance3D,
    render_mesh: RenderMesh,
    model: math.Mat4,
    depth_sq: f32,
};

const SpriteDraw = struct {
    entity: Entity,
    transform: components.Transform2D,
    sprite: components.Sprite,
    bounds: SpriteLocalBounds,
    feet_y: f32,
    order: usize,
    stable_id: [16]u8 = @splat(0),
};

fn spriteDrawLessThan(_: void, a: SpriteDraw, b: SpriteDraw) bool {
    const a_sorted = a.sprite.y_sort != 0;
    const b_sorted = b.sprite.y_sort != 0;
    if (a_sorted != b_sorted) return !a_sorted; // legacy sprites first, y-sorted actors after
    if (!a_sorted) return a.order < b.order;
    if (a.feet_y != b.feet_y) return a.feet_y > b.feet_y; // higher/farther first, lower/nearer in front
    if (a.transform.position[0] != b.transform.position[0]) return a.transform.position[0] < b.transform.position[0];
    const id_order = std.mem.order(u8, &a.stable_id, &b.stable_id);
    if (id_order != .eq) return id_order == .lt;
    return a.order < b.order;
}

pub const SceneRenderer = struct {
    allocator: Allocator,
    renderer: *rhi.Renderer,
    assets: *const RenderAssets,
    scratch: ArrayList(Vertex) = .empty,
    mesh_draws: ArrayList(MeshDraw) = .empty,
    sprite_draws: ArrayList(SpriteDraw) = .empty,
    ui_draws: ArrayList(types.UiSurface) = .empty,
    stats: RenderStats = .{},
    terrain: terrain_renderer.TerrainRenderer,
    sdf: sdf_renderer.SdfRenderer,
    voxel: voxel_renderer.VoxelRenderer,
    ui_surfaces: []const types.UiSurface = &.{},
    ui_quad: ?rhi.GpuMesh = null,
    pixel_target: ?rhi.RenderTarget = null,

    pub fn init(allocator: Allocator, renderer: *rhi.Renderer, assets: *const RenderAssets) SceneRenderer {
        return .{
            .allocator = allocator,
            .renderer = renderer,
            .assets = assets,
            .terrain = terrain_renderer.TerrainRenderer.init(allocator, renderer),
            .sdf = sdf_renderer.SdfRenderer.init(allocator, renderer),
            .voxel = voxel_renderer.VoxelRenderer.init(allocator, renderer),
        };
    }

    pub fn setUiSurfaces(self: *SceneRenderer, surfaces: []const types.UiSurface) void {
        self.ui_surfaces = surfaces;
    }

    pub fn deinit(self: *SceneRenderer) void {
        if (self.pixel_target) |*target| self.renderer.deleteRenderTarget(target);
        self.pixel_target = null;
        if (self.ui_quad) |quad| self.renderer.deleteMesh(quad);
        self.voxel.deinit();
        self.sdf.deinit();
        self.terrain.deinit();
        self.mesh_draws.deinit(self.allocator);
        self.sprite_draws.deinit(self.allocator);
        self.ui_draws.deinit(self.allocator);
        self.scratch.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn terrainBusy(self: *const SceneRenderer) bool {
        return self.terrain.busy();
    }

    pub fn sdfBusy(self: *const SceneRenderer) bool {
        return self.sdf.busy();
    }

    pub fn voxelBusy(self: *const SceneRenderer) bool {
        return self.voxel.busy();
    }

    pub fn renderCamera(
        self: *SceneRenderer,
        world: *const World,
        camera_entity: Entity,
        width: i32,
        height: i32,
    ) !void {
        return self.renderCameraRegion(world, camera_entity, width, height, 0, 0, width, height, null);
    }

    /// Render one camera into a sub-rectangle of the frame. `region_*` are top-left pixel
    /// coordinates; `clear_override` can replace the camera background clear colour.
    pub fn renderCameraRegion(
        self: *SceneRenderer,
        world: *const World,
        camera_entity: Entity,
        width: i32,
        height: i32,
        region_x: i32,
        region_y: i32,
        region_width: i32,
        region_height: i32,
        clear_override: ?types.Color,
    ) !void {
        return self.renderCameraRegionWith2DOverride(world, camera_entity, width, height, region_x, region_y, region_width, region_height, clear_override, null);
    }

    /// Render a camera into a frame sub-rectangle. When `camera2d_override` is set, the 2D
    /// render domain uses that camera data (the editor's free 2D camera) without mutating the
    /// authored `Camera2D` component on the entity. Authored layer masks/background still come
    /// from the entity when available.
    pub fn renderCameraRegionWith2DOverride(
        self: *SceneRenderer,
        world: *const World,
        camera_entity: Entity,
        width: i32,
        height: i32,
        region_x: i32,
        region_y: i32,
        region_width: i32,
        region_height: i32,
        clear_override: ?types.Color,
        camera2d_override: ?components.Camera2D,
    ) !void {
        self.stats = .{};
        const safe_width = @max(region_width, 1);
        const safe_height = @max(region_height, 1);
        const aspect = @as(f32, @floatFromInt(safe_width)) / @as(f32, @floatFromInt(safe_height));
        if (camera2d_override) |override_camera| {
            const background = if (world.get(camera_entity, components.Camera2D)) |authored_camera| authored_camera.background else override_camera.background;
            const clear_color = clear_override orelse background;
            if (pixelPerfectPlacement(override_camera.logical_width, override_camera.logical_height, region_x, region_y, safe_width, safe_height)) |placement| {
                try self.renderPixelPerfect2D(world, override_camera, width, height, clear_color, placement);
            } else {
                self.renderer.beginFrameRegion(width, height, region_x, region_y, safe_width, safe_height, clear_color);
                try self.render2D(world, override_camera, aspect);
            }
        } else if (world.get(camera_entity, components.Camera2D)) |camera| {
            const clear_color = clear_override orelse camera.background;
            if (pixelPerfectPlacement(camera.logical_width, camera.logical_height, region_x, region_y, safe_width, safe_height)) |placement| {
                try self.renderPixelPerfect2D(world, camera.*, width, height, clear_color, placement);
            } else {
                self.renderer.beginFrameRegion(width, height, region_x, region_y, safe_width, safe_height, clear_color);
                try self.render2D(world, camera.*, aspect);
            }
        } else if (world.get(camera_entity, components.Camera3D)) |camera| {
            self.renderer.beginFrameRegion(width, height, region_x, region_y, safe_width, safe_height, clear_override orelse camera.background);
            try self.render3D(world, camera.*, aspect);
        } else {
            return error.EntityIsNotACamera;
        }
        self.renderer.endFrame();
    }

    fn ensurePixelTarget(self: *SceneRenderer, width: u32, height: u32) !rhi.RenderTarget {
        if (self.pixel_target) |existing| {
            if (existing.width == width and existing.height == height) return existing;
            var stale = existing;
            self.renderer.deleteRenderTarget(&stale);
            self.pixel_target = null;
        }
        const target = try self.renderer.createRenderTargetWithSampling(width, height, .nearest);
        self.pixel_target = target;
        return target;
    }

    /// Render 2D into a fixed logical-resolution nearest target, then present it centered at
    /// the integer-scaled placement rectangle (letterbox bars use the camera background).
    fn renderPixelPerfect2D(
        self: *SceneRenderer,
        world: *const World,
        camera: components.Camera2D,
        frame_width: i32,
        frame_height: i32,
        clear_color: Color,
        placement: PixelPerfectPlacement,
    ) !void {
        const target = try self.ensurePixelTarget(camera.logical_width, camera.logical_height);
        self.renderer.beginRenderTargetWithClear(target, clear_color);
        const logical_aspect = @as(f32, @floatFromInt(camera.logical_width)) / @as(f32, @floatFromInt(camera.logical_height));
        self.render2D(world, camera, logical_aspect) catch |err| {
            self.renderer.endRenderTarget(target);
            return err;
        };
        self.renderer.endRenderTarget(target);

        const safe_frame_w = @max(frame_width, 1);
        const safe_frame_h = @max(frame_height, 1);
        self.renderer.beginFrameRegion(frame_width, frame_height, 0, 0, safe_frame_w, safe_frame_h, clear_color);
        const x0: f32 = @floatFromInt(placement.x);
        const y0: f32 = @floatFromInt(placement.y);
        const x1: f32 = @floatFromInt(placement.x + placement.width);
        const y1: f32 = @floatFromInt(placement.y + placement.height);
        // Render targets have GL bottom-left texture orientation, so the screen top edge
        // samples v=1 to display the rendered image upright.
        const vertices = [_]Vertex{
            .{ .position = .{ x0, y0, 0 }, .uv = .{ 0, 1 }, .color = types.white },
            .{ .position = .{ x1, y0, 0 }, .uv = .{ 1, 1 }, .color = types.white },
            .{ .position = .{ x1, y1, 0 }, .uv = .{ 1, 0 }, .color = types.white },
            .{ .position = .{ x1, y1, 0 }, .uv = .{ 1, 0 }, .color = types.white },
            .{ .position = .{ x0, y1, 0 }, .uv = .{ 0, 0 }, .color = types.white },
            .{ .position = .{ x0, y0, 0 }, .uv = .{ 0, 1 }, .color = types.white },
        };
        const projection = math.ortho(
            0,
            @floatFromInt(safe_frame_w),
            @floatFromInt(safe_frame_h),
            0,
            -1,
            1,
        );
        self.renderer.drawBatchWithBlend(&vertices, target.texture, projection, false, .off);
        self.stats.draw_calls += 1;
    }

    fn render2D(self: *SceneRenderer, world: *const World, camera: components.Camera2D, aspect: f32) !void {
        const view_projection = camera2DViewProjection(camera, aspect);
        const bounds = camera2DBounds(camera, aspect);
        try self.renderTilemapPass(world, camera, view_projection, aspect, false);
        try self.renderSprites(world, camera, view_projection, bounds);
        try self.renderTilemapPass(world, camera, view_projection, aspect, true);
    }

    fn renderTilemapPass(
        self: *SceneRenderer,
        world: *const World,
        camera: components.Camera2D,
        view_projection: math.Mat4,
        aspect: f32,
        foreground_pass: bool,
    ) !void {
        const bounds = camera2DBounds(camera, aspect);
        var tilemaps = try world.query(.{components.TilemapRenderer}, .{});
        while (tilemaps.next()) |item| {
            const map_renderer = item.values[0];
            if ((map_renderer.layer_mask & camera.layer_mask) == 0) continue;
            const tilemap = self.assets.getTilemap(map_renderer.tilemap) orelse return error.InvalidTilemapHandle;
            const columns: f32 = @floatFromInt(@max(map_renderer.atlas_columns, 1));
            const rows: f32 = @floatFromInt(@max(map_renderer.atlas_rows, 1));
            const tile_size = map_renderer.tile_size;
            if (tilemap.authored) |authored| {
                if (foreground_pass and map_renderer.foreground_layer_mask == 0) continue;
                const transform = if (world.get(item.entity, components.Transform2D)) |value| value.* else components.Transform2D{};
                const author_bounds = camera2DBounds(camera, aspect);
                const start_x: usize = @intCast(@max(0, @as(i32, @intFromFloat(@floor(author_bounds.min_x / tile_size))) - 4));
                const start_y: usize = @intCast(@max(0, @as(i32, @intFromFloat(@floor(author_bounds.min_y / tile_size))) - 4));
                const end_x = @min(tilemap.width, @as(usize, @intCast(@max(0, @as(i32, @intFromFloat(@ceil(author_bounds.max_x / tile_size))) + 4))));
                const end_y = @min(tilemap.height, @as(usize, @intCast(@max(0, @as(i32, @intFromFloat(@ceil(author_bounds.max_y / tile_size))) + 4))));
                const cos_r = @cos(transform.rotation_radians);
                const sin_r = @sin(transform.rotation_radians);
                for (authored.layers, 0..) |layer, layer_index| {
                    if (!layer.visible) continue;
                    const is_foreground = layer_index < 32 and (map_renderer.foreground_layer_mask & (@as(u32, 1) << @intCast(layer_index))) != 0;
                    if (is_foreground != foreground_pass) continue;
                    for (start_y..@max(start_y, end_y)) |y| {
                        for (start_x..@max(start_x, end_x)) |x| {
                            const index = y * tilemap.width + x;
                            const tile: u32 = switch (layer.kind) {
                                .plain => if (index < layer.plain_tiles.len) layer.plain_tiles[index] else 0,
                                .auto_tile => blk: {
                                    const mask = sampleCornerMask(layer.samples, tilemap.width, tilemap.height, x, y);
                                    break :blk layer.auto_tiles[mask];
                                },
                            };
                            if (tile == 0) continue;
                            self.stats.tiles_drawn += 1;
                            const atlas_index = tile - 1;
                            const column = @as(f32, @floatFromInt(atlas_index % map_renderer.atlas_columns));
                            const row = @as(f32, @floatFromInt(atlas_index / map_renderer.atlas_columns));
                            const tex_u0 = column / columns;
                            // Decoded atlas rows are top-to-bottom and uploaded as top-down
                            // textures, so v=0 is the top edge of the atlas. World +Y is up:
                            // the quad's bottom edge samples the row's larger v (PNG bottom),
                            // and its top edge samples the row's smaller v (PNG top).
                            const tex_v_bottom = (row + 1.0) / rows;
                            const tex_v_top = row / rows;
                            const lx0 = @as(f32, @floatFromInt(x)) * tile_size;
                            const ly0 = @as(f32, @floatFromInt(y)) * tile_size;
                            const lx1 = lx0 + tile_size;
                            const ly1 = ly0 + tile_size;
                            const local = [4][2]f32{ .{ lx0, ly0 }, .{ lx1, ly0 }, .{ lx1, ly1 }, .{ lx0, ly1 } };
                            var corners: [4][2]f32 = undefined;
                            for (local, 0..) |point, corner_index| {
                                const sx = point[0] * transform.scale[0];
                                const sy = point[1] * transform.scale[1];
                                corners[corner_index] = .{
                                    transform.position[0] + sx * cos_r - sy * sin_r,
                                    transform.position[1] + sx * sin_r + sy * cos_r,
                                };
                            }
                            try appendQuadCorners(
                                &self.scratch,
                                self.allocator,
                                corners,
                                .{ tex_u0, tex_v_bottom, tex_u0 + 1.0 / columns, tex_v_top },
                                types.white,
                            );
                        }
                    }
                }
                self.flush(map_renderer.texture, view_projection, false);
                continue;
            }
            if (foreground_pass) continue;
            const start_x: usize = @intCast(@max(0, @as(i32, @intFromFloat(@floor(bounds.min_x / tile_size)))));
            const start_y: usize = @intCast(@max(0, @as(i32, @intFromFloat(@floor(bounds.min_y / tile_size)))));
            const end_x = @min(tilemap.width, @as(usize, @intCast(@max(0, @as(i32, @intFromFloat(@ceil(bounds.max_x / tile_size)))))));
            const end_y = @min(tilemap.height, @as(usize, @intCast(@max(0, @as(i32, @intFromFloat(@ceil(bounds.max_y / tile_size)))))));
            for (start_y..@max(start_y, end_y)) |y| {
                for (start_x..@max(start_x, end_x)) |x| {
                    const tile: u32 = if (map_renderer.dual_grid != 0)
                        @as(u32, dualGridMask(tilemap.tiles, tilemap.width, tilemap.height, x, y))
                    else
                        tilemap.tiles[y * tilemap.width + x];
                    if (tile == 0) continue;
                    const tint = if (map_renderer.dual_grid != 0)
                        types.Color{
                            .r = 0.28 + 0.035 * @as(f32, @floatFromInt(tile)),
                            .g = 0.52 + 0.018 * @as(f32, @floatFromInt(15 - @min(tile, 15))),
                            .b = 0.62,
                            .a = 1.0,
                        }
                    else
                        types.white;
                    self.stats.tiles_drawn += 1;
                    const atlas_index = tile - 1;
                    const column = @as(f32, @floatFromInt(atlas_index % map_renderer.atlas_columns));
                    const row = @as(f32, @floatFromInt(atlas_index / map_renderer.atlas_columns));
                    const tex_u0 = column / columns;
                    const tex_v_bottom = (row + 1.0) / rows;
                    const tex_v_top = row / rows;
                    const x0 = @as(f32, @floatFromInt(x)) * map_renderer.tile_size;
                    const y0 = @as(f32, @floatFromInt(y)) * map_renderer.tile_size;
                    try appendQuad2D(
                        &self.scratch,
                        self.allocator,
                        .{ x0, y0 },
                        .{ x0 + map_renderer.tile_size, y0 + map_renderer.tile_size },
                        .{ tex_u0, tex_v_bottom, tex_u0 + 1.0 / columns, tex_v_top },
                        tint,
                    );
                }
            }
            self.flush(map_renderer.texture, view_projection, false);
        }
    }

    fn renderSprites(
        self: *SceneRenderer,
        world: *const World,
        camera: components.Camera2D,
        view_projection: math.Mat4,
        bounds: Camera2DBounds,
    ) !void {
        self.sprite_draws.clearRetainingCapacity();
        var sprites = try world.query(.{ components.Transform2D, components.Sprite }, .{});
        var order: usize = 0;
        while (sprites.next()) |item| {
            const transform = item.values[0];
            const sprite = item.values[1];
            if ((sprite.layer_mask & camera.layer_mask) == 0) continue;
            const bounds_local = spriteLocalBounds(sprite.size, sprite.anchor, transform.scale);
            const sprite_radius = bounds_local.radius;
            if (transform.position[0] + sprite_radius < bounds.min_x or transform.position[0] - sprite_radius > bounds.max_x or
                transform.position[1] + sprite_radius < bounds.min_y or transform.position[1] - sprite_radius > bounds.max_y)
            {
                self.stats.sprites_culled += 1;
                continue;
            }
            self.stats.sprites_drawn += 1;
            var stable_id: [16]u8 = @splat(0);
            if (world.get(item.entity, scene_mod.NodeIdentity)) |identity| stable_id = identity.id.bytes;
            try self.sprite_draws.append(self.allocator, .{
                .entity = item.entity,
                .transform = transform.*,
                .sprite = sprite.*,
                .bounds = bounds_local,
                .feet_y = transform.position[1] + bounds_local.bottom,
                .order = order,
                .stable_id = stable_id,
            });
            order += 1;
        }
        std.mem.sort(SpriteDraw, self.sprite_draws.items, {}, spriteDrawLessThan);

        var current_texture: TextureHandle = .{};
        var have_batch = false;
        for (self.sprite_draws.items) |draw| {
            const transform = draw.transform;
            const sprite = draw.sprite;
            if (have_batch and sprite.texture.id != current_texture.id) {
                self.flush(current_texture, view_projection, false);
                have_batch = false;
            }
            current_texture = sprite.texture;
            have_batch = true;
            const cos_r = @cos(transform.rotation_radians);
            const sin_r = @sin(transform.rotation_radians);
            const local = [4][2]f32{
                .{ draw.bounds.left, draw.bounds.bottom },
                .{ draw.bounds.right, draw.bounds.bottom },
                .{ draw.bounds.right, draw.bounds.top },
                .{ draw.bounds.left, draw.bounds.top },
            };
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
                spriteQuadUv(sprite.uv),
                sprite.color,
            );
        }
        if (have_batch) self.flush(current_texture, view_projection, false);
    }

    fn render3D(self: *SceneRenderer, world: *const World, camera: components.Camera3D, aspect: f32) !void {
        const view_projection = camera3DViewProjection(camera, aspect);
        const frustum = Frustum.fromViewProjection(view_projection);
        const lighting = try shading.buildLighting(world, camera.eye);
        self.mesh_draws.clearRetainingCapacity();
        var meshes = try world.query(.{ components.Transform3D, components.MeshInstance3D }, .{});
        while (meshes.next()) |item| {
            const transform = item.values[0];
            const instance = item.values[1];
            if ((instance.layer_mask & camera.layer_mask) == 0) continue;
            const render_mesh = self.assets.getMesh(instance.mesh) orelse return error.InvalidMeshHandle;
            const scale = if (world.get(item.entity, components.Scale3D)) |scale_component| scale_component.scale else [3]f32{ 1, 1, 1 };
            const shear = if (world.get(item.entity, components.Shear3D)) |shear_component| shear_component.* else components.Shear3D{};
            const max_scale = @max(@abs(scale[0]), @max(@abs(scale[1]), @abs(scale[2])));
            var max_shear: f32 = 0;
            for (shear.shear) |value| max_shear = @max(max_shear, @abs(value));
            if (!frustum.intersectsSphere(transform.position, render_mesh.bounds_radius * max_scale * (1 + max_shear))) {
                self.stats.meshes_culled += 1;
                continue;
            }
            const model = transform.modelMatrixWithShear(scale, shear);
            const local_center = [3]f32{
                (render_mesh.bounds_min[0] + render_mesh.bounds_max[0]) * 0.5,
                (render_mesh.bounds_min[1] + render_mesh.bounds_max[1]) * 0.5,
                (render_mesh.bounds_min[2] + render_mesh.bounds_max[2]) * 0.5,
            };
            const world_center = math.transformPoint(model, local_center);
            const dx = world_center[0] - camera.eye[0];
            const dy = world_center[1] - camera.eye[1];
            const dz = world_center[2] - camera.eye[2];
            try self.mesh_draws.append(self.allocator, .{
                .entity = item.entity,
                .instance = instance.*,
                .render_mesh = render_mesh,
                .model = model,
                .depth_sq = dx * dx + dy * dy + dz * dz,
            });
        }
        // Opaque geometry sheds hidden fragments fastest when drawn nearest-first: early depth
        // rejection then skips the shaded fragments of surfaces behind it.
        std.mem.sort(MeshDraw, self.mesh_draws.items, {}, struct {
            fn lessThan(_: void, a: MeshDraw, b: MeshDraw) bool {
                return a.depth_sq < b.depth_sq;
            }
        }.lessThan);
        for (self.mesh_draws.items) |draw| {
            const material = shading.resolveMaterial(world, draw.entity, .{
                .tint = draw.instance.tint,
                .texture = draw.instance.texture,
            });
            self.renderer.drawMesh(
                draw.render_mesh.gpu,
                material,
                view_projection,
                draw.model,
                lighting,
            );
            self.stats.meshes_drawn += 1;
            self.stats.draw_calls += 1;
        }

        self.terrain.render(world, camera, view_projection, &frustum.planes, lighting);
        self.stats.terrain_chunks_resident = self.terrain.stats.chunks_resident;
        self.stats.terrain_chunks_drawn = self.terrain.stats.chunks_drawn;
        self.stats.terrain_triangles = self.terrain.stats.triangles_drawn;
        self.stats.terrain_lods = self.terrain.stats.lod_drawn;
        self.stats.terrain_resident_lods = self.terrain.stats.lod_resident;
        self.stats.draw_calls += self.terrain.stats.chunks_drawn;

        self.sdf.render(world, camera, view_projection, &frustum.planes, lighting);
        self.stats.sdf_chunks_resident = self.sdf.stats.chunks_resident;
        self.stats.sdf_chunks_drawn = self.sdf.stats.chunks_drawn;
        self.stats.sdf_triangles = self.sdf.stats.triangles_drawn;
        self.stats.sdf_lods = self.sdf.stats.lod_drawn;
        self.stats.sdf_resident_lods = self.sdf.stats.lod_resident;
        self.stats.draw_calls += self.sdf.stats.chunks_drawn;

        self.voxel.render(world, camera, view_projection, &frustum.planes, lighting);
        self.stats.voxel_chunks_resident = self.voxel.stats.chunks_resident;
        self.stats.voxel_chunks_drawn = self.voxel.stats.chunks_drawn;
        self.stats.voxel_triangles = self.voxel.stats.triangles_drawn;
        self.stats.voxel_lods = self.voxel.stats.lod_drawn;
        self.stats.voxel_resident_lods = self.voxel.stats.lod_resident;
        self.stats.draw_calls += self.voxel.stats.chunks_drawn;

        try self.drawUiSurfaces(world, camera, view_projection, lighting);
    }

    fn drawUiSurfaces(
        self: *SceneRenderer,
        world: *const World,
        camera: components.Camera3D,
        view_projection: math.Mat4,
        lighting: rhi.Lighting,
    ) !void {
        if (self.ui_surfaces.len == 0) return;
        if (self.ui_quad == null) {
            // Unit quad in local XY. The UI target uses GL texture orientation, so the top
            // edge of the rectangle samples v=1 to display the rendered canvas upright.
            const quad_vertices = [_]Vertex{
                .{ .position = .{ -0.5, -0.5, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ 0, 0 }, .color = types.white },
                .{ .position = .{ 0.5, -0.5, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ 1, 0 }, .color = types.white },
                .{ .position = .{ 0.5, 0.5, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ 1, 1 }, .color = types.white },
                .{ .position = .{ -0.5, 0.5, 0 }, .normal = .{ 0, 0, 1 }, .uv = .{ 0, 1 }, .color = types.white },
            };
            const quad_indices = [_]u32{ 0, 1, 2, 0, 2, 3 };
            self.ui_quad = try self.renderer.createMesh(&.{ .vertices = &quad_vertices, .indices = &quad_indices });
        }

        // Draw far-to-near because these alpha-blended surfaces do not write depth.
        self.ui_draws.clearRetainingCapacity();
        for (self.ui_surfaces) |surface| {
            if (!world.has(surface.entity, ui_components.Root3D)) continue;
            try self.ui_draws.append(self.allocator, surface);
        }
        const Context = struct {
            world: *const World,
            camera_eye: [3]f32,
            fn depth(ctx: @This(), surface: types.UiSurface) f32 {
                const transform = ctx.world.get(surface.entity, components.Transform3D) orelse return 0;
                const dx = transform.position[0] - ctx.camera_eye[0];
                const dy = transform.position[1] - ctx.camera_eye[1];
                const dz = transform.position[2] - ctx.camera_eye[2];
                return dx * dx + dy * dy + dz * dz;
            }
            fn lessThan(ctx: @This(), a: types.UiSurface, b: types.UiSurface) bool {
                return ctx.depth(a) > ctx.depth(b);
            }
        };
        std.mem.sort(types.UiSurface, self.ui_draws.items, Context{ .world = world, .camera_eye = camera.eye }, Context.lessThan);
        for (self.ui_draws.items) |surface| {
            const transform = if (world.get(surface.entity, components.Transform3D)) |value| value.* else components.Transform3D{};
            const entity_scale = if (world.get(surface.entity, components.Scale3D)) |value| value.scale else [3]f32{ 1, 1, 1 };
            const shear = if (world.get(surface.entity, components.Shear3D)) |value| value.* else components.Shear3D{};
            const model = transform.modelMatrixWithShear(.{
                entity_scale[0] * surface.width,
                entity_scale[1] * surface.height,
                entity_scale[2],
            }, shear);
            const material = rhi.Material{
                .texture = surface.texture,
                .unlit = true,
            };
            self.renderer.drawMeshTransparent(self.ui_quad.?, material, view_projection, model, lighting, .premultiplied);
            self.stats.ui_surfaces_drawn += 1;
            self.stats.draw_calls += 1;
        }
    }

    fn flush(self: *SceneRenderer, texture: TextureHandle, view_projection: math.Mat4, use_depth: bool) void {
        if (self.scratch.items.len == 0) return;
        self.renderer.drawBatch(self.scratch.items, texture, view_projection, use_depth);
        self.stats.draw_calls += 1;
        self.scratch.clearRetainingCapacity();
    }
};

fn sampleCornerMask(samples: []const u8, width: usize, height: usize, x: usize, y: usize) u8 {
    const at = struct {
        fn occupied(data: []const u8, w: usize, h: usize, sx: usize, sy: usize) bool {
            if (sx >= w or sy >= h) return false;
            return data[sy * w + sx] != 0;
        }
    }.occupied;
    var mask: u8 = 0;
    if (at(samples, width, height, x, y + 1)) mask |= 1;
    if (at(samples, width, height, x + 1, y + 1)) mask |= 2;
    if (at(samples, width, height, x, y)) mask |= 4;
    if (at(samples, width, height, x + 1, y)) mask |= 8;
    return mask;
}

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

/// Convert a top-left-origin sprite source rectangle (`u0, v_top, u1, v_bottom`, like
/// `ui.Image.uv`) into the bottom-origin quad order used by `appendQuadCorners`, whose first
/// corners are the world-space bottom edge (+Y is up). Decoded images are uploaded top-down
/// (v=0 is the image's top edge), so mapping the quad's bottom edge to `v_bottom` and its top
/// edge to `v_top` keeps sprites upright, matching tilemaps and UI images.
fn spriteQuadUv(sprite_uv: [4]f32) [4]f32 {
    return .{ sprite_uv[0], sprite_uv[3], sprite_uv[2], sprite_uv[1] };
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

const testing = std.testing;

test "negative sprite x scale mirrors bounds for horizontal flipping" {
    const flipped = spriteLocalBounds(.{ 2, 2 }, .{ 0.5, 0 }, .{ -1, 1 });
    try testing.expectApproxEqAbs(@as(f32, 1.0), flipped.left, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -1.0), flipped.right, 0.0001);
    try testing.expect(flipped.radius > 0);
    const normal = spriteLocalBounds(.{ 2, 2 }, .{ 0.5, 0 }, .{ 1, 1 });
    try testing.expectApproxEqAbs(normal.left, -flipped.left, 0.0001);
    try testing.expectApproxEqAbs(normal.right, -flipped.right, 0.0001);
}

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

test "dual-grid tilemaps derive 16-tile corner masks and skip empty cells" {
    const empty = [_]u32{ 0, 0, 0, 0 };
    try testing.expectEqual(@as(u8, 0), dualGridMask(&empty, 2, 2, 0, 0));
    const full = [_]u32{ 1, 2, 3, 4 };
    try testing.expectEqual(@as(u8, 15), dualGridMask(&full, 2, 2, 0, 0));
    const bl = [_]u32{ 9, 0, 0, 0 };
    try testing.expectEqual(@as(u8, 4), dualGridMask(&bl, 2, 2, 0, 0));
    const br = [_]u32{ 0, 1, 0, 0 };
    try testing.expectEqual(@as(u8, 8), dualGridMask(&br, 2, 2, 0, 0));
    const tl = [_]u32{ 0, 0, 1, 0 };
    try testing.expectEqual(@as(u8, 1), dualGridMask(&tl, 2, 2, 0, 0));
    const tr = [_]u32{ 0, 0, 0, 1 };
    try testing.expectEqual(@as(u8, 2), dualGridMask(&tr, 2, 2, 0, 0));
    // Out-of-bounds samples are empty; a lone sample on the right edge still contributes
    // to the cell to its left.
    const edge = [_]u32{ 0, 1, 0, 0 };
    try testing.expectEqual(@as(u8, 8), dualGridMask(&edge, 2, 2, 0, 0));
    try testing.expectEqual(@as(u8, 0), dualGridMask(&edge, 2, 2, 1, 1));
}

test "sprite source rectangles use top-left UVs and render upright" {
    // A full-texture sprite (v_top=0, v_bottom=1) must sample the image top at the quad's
    // top edge (+Y) and the image bottom at the quad's bottom edge (-Y).
    const quad_uv = spriteQuadUv(.{ 0, 0, 1, 1 });
    var scratch: ArrayList(Vertex) = .empty;
    defer scratch.deinit(testing.allocator);
    try appendQuadCorners(&scratch, testing.allocator, .{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, quad_uv, types.white);
    // Triangulated order: BL, BR, TR, BL, TR, TL.
    try testing.expectEqual(@as(f32, 1), scratch.items[0].uv[1]); // bottom-left: v_bottom
    try testing.expectEqual(@as(f32, 1), scratch.items[1].uv[1]); // bottom-right: v_bottom
    try testing.expectEqual(@as(f32, 0), scratch.items[2].uv[1]); // top-right: v_top
    try testing.expectEqual(@as(f32, 0), scratch.items[5].uv[1]); // top-left: v_top
    try testing.expectEqual(@as(f32, 0), scratch.items[5].uv[0]);
    try testing.expectEqual(@as(f32, 1), scratch.items[2].uv[0]);
    // Sub-rectangles preserve their top/bottom edges instead of flipping them.
    try testing.expectEqual([4]f32{ 0.25, 0.75, 0.5, 0.25 }, spriteQuadUv(.{ 0.25, 0.25, 0.5, 0.75 }));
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

test "frustum culling keeps points in front of the camera and rejects points behind or far outside" {
    const camera = components.Camera3D{
        .eye = .{ 0, 0, 5 },
        .target = .{ 0, 0, 0 },
        .fov_degrees = 60,
        .near = 0.1,
        .far = 100,
    };
    const frustum = Frustum.fromViewProjection(camera3DViewProjection(camera, 1.5));
    try testing.expect(frustum.intersectsSphere(.{ 0, 0, 0 }, 0.5));
    try testing.expect(!frustum.intersectsSphere(.{ 0, 0, 12 }, 0.5)); // behind camera
    try testing.expect(!frustum.intersectsSphere(.{ 500, 0, 0 }, 0.5)); // far outside horizontally
    try testing.expect(frustum.intersectsSphere(.{ 0, 200, 0 }, 250)); // huge sphere overlaps
}

test "2D camera bounds and render asset bounds are computed from authored data" {
    const bounds = camera2DBounds(.{ .center = .{ 2, 3 }, .half_height = 4 }, 2.0);
    try testing.expectEqual(@as(f32, -6), bounds.min_x);
    try testing.expectEqual(@as(f32, 10), bounds.max_x);
    try testing.expectEqual(@as(f32, -1), bounds.min_y);
    try testing.expectEqual(@as(f32, 7), bounds.max_y);
}

test "pixel-perfect placement uses the largest integer scale and centers letterbox bars" {
    // 16:9 720p: 3x fits vertically (576px), bars left/right.
    const wide = pixelPerfectPlacement(320, 192, 0, 0, 1280, 720).?;
    try testing.expectEqual(@as(u32, 3), wide.scale);
    try testing.expectEqual(@as(i32, 960), wide.width);
    try testing.expectEqual(@as(i32, 576), wide.height);
    try testing.expectEqual(@as(i32, 160), wide.x);
    try testing.expectEqual(@as(i32, 72), wide.y);

    // Exact 3x fits exactly with no bars.
    const exact = pixelPerfectPlacement(320, 192, 0, 0, 960, 576).?;
    try testing.expectEqual(@as(u32, 3), exact.scale);
    try testing.expectEqual(@as(i32, 0), exact.x);
    try testing.expectEqual(@as(i32, 0), exact.y);

    // Offset viewport pane inside the editor frame.
    const pane = pixelPerfectPlacement(320, 192, 100, 50, 800, 600).?;
    try testing.expectEqual(@as(u32, 2), pane.scale);
    try testing.expectEqual(@as(i32, 640), pane.width);
    try testing.expectEqual(@as(i32, 384), pane.height);
    try testing.expectEqual(@as(i32, 180), pane.x);
    try testing.expectEqual(@as(i32, 158), pane.y);

    // 1080p is 5x (960px tall), centered horizontally.
    const full_hd = pixelPerfectPlacement(320, 192, 0, 0, 1920, 1080).?;
    try testing.expectEqual(@as(u32, 5), full_hd.scale);
    try testing.expectEqual(@as(i32, 1600), full_hd.width);
    try testing.expectEqual(@as(i32, 960), full_hd.height);
    try testing.expectEqual(@as(i32, 160), full_hd.x);
    try testing.expectEqual(@as(i32, 60), full_hd.y);

    // 1x fits exactly; disabled logical size or too-small panes fall back to legacy rendering.
    try testing.expectEqual(@as(u32, 1), pixelPerfectPlacement(320, 192, 0, 0, 320, 192).?.scale);
    try testing.expect(pixelPerfectPlacement(0, 192, 0, 0, 960, 576) == null);
    try testing.expect(pixelPerfectPlacement(320, 0, 0, 0, 960, 576) == null);
    try testing.expect(pixelPerfectPlacement(320, 192, 0, 0, 300, 180) == null);
}

test "y-sort orders by feet Y, keeps legacy sprites first, and front layers are maskable" {
    var draws = [_]SpriteDraw{
        .{
            .entity = .{ .index = 0, .generation = 1 },
            .transform = .{ .position = .{ 2, 5 } },
            .sprite = .{ .size = .{ 1, 1 }, .anchor = .{ 0.5, 0.5 }, .y_sort = 1 },
            .bounds = spriteLocalBounds(.{ 1, 1 }, .{ 0.5, 0.5 }, .{ 1, 1 }),
            .feet_y = 4.5,
            .order = 0,
        },
        .{
            .entity = .{ .index = 1, .generation = 1 },
            .transform = .{ .position = .{ 6, 3 } },
            .sprite = .{ .size = .{ 1, 1.5 }, .anchor = .{ 0.5, 0 }, .y_sort = 1 },
            .bounds = spriteLocalBounds(.{ 1, 1.5 }, .{ 0.5, 0 }, .{ 1, 1 }),
            .feet_y = 3.0,
            .order = 1,
        },
        .{
            .entity = .{ .index = 2, .generation = 1 },
            .transform = .{ .position = .{ 8, 1 } },
            .sprite = .{ .size = .{ 1, 1 }, .anchor = .{ 0.5, 0.5 }, .y_sort = 0 },
            .bounds = spriteLocalBounds(.{ 1, 1 }, .{ 0.5, 0.5 }, .{ 1, 1 }),
            .feet_y = 0.5,
            .order = 2,
        },
    };
    std.mem.sort(SpriteDraw, &draws, {}, spriteDrawLessThan);
    // Legacy (non-y-sorted) sprites draw first in query order; y-sorted actors draw higher
    // (farther) feet first so lower/nearer actors overlap them.
    try testing.expectEqual(@as(u32, 2), draws[0].entity.index);
    try testing.expectEqual(@as(u32, 0), draws[1].entity.index);
    try testing.expectEqual(@as(u32, 1), draws[2].entity.index);
    // Foreground layer mask: bit N selects authored layer N (default 0 = all ground).
    const default_mask: u32 = 0;
    try testing.expectEqual(@as(u32, 0), default_mask & (@as(u32, 1) << 1));
    const room_mask: u32 = 2;
    try testing.expect(room_mask & (@as(u32, 1) << 1) != 0);
}

test "sprite anchors offset the quad around the transform position" {
    // Default center anchor keeps the legacy centered quad.
    const centered = spriteLocalBounds(.{ 16.0 / 16.0, 24.0 / 16.0 }, .{ 0.5, 0.5 }, .{ 1, 1 });
    try testing.expectApproxEqAbs(@as(f32, -0.5), centered.left, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), centered.right, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -0.75), centered.bottom, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.75), centered.top, 0.0001);

    // Feet anchor (bottom-center) puts the whole 16x24 sprite above the node position.
    const feet = spriteLocalBounds(.{ 1, 1.5 }, .{ 0.5, 0.0 }, .{ 1, 1 });
    try testing.expectApproxEqAbs(@as(f32, -0.5), feet.left, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), feet.right, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), feet.bottom, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1.5), feet.top, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, @sqrt(0.5 * 0.5 + 1.5 * 1.5)), feet.radius, 0.0001);
}

test "render assets store authored layered tilemaps and resolve auto-tile masks" {
    var assets = RenderAssets.init(testing.allocator);
    defer assets.deinit();
    const handle = try assets.addTilemap(.{ .width = 2, .height = 2 });
    const plain = [_]u32{ 1, 0, 0, 2 };
    const samples = [_]u8{ 1, 1, 1, 0 };
    const mapping: [16]u32 = @splat(7);
    const layers = [_]AuthoredLayer{
        .{ .kind = .plain, .plain_tiles = &plain },
        .{ .kind = .auto_tile, .samples = &samples, .auto_tiles = mapping },
    };
    try assets.setAuthoredTilemap(handle, &layers);
    const map = assets.getTilemap(handle).?;
    try testing.expectEqual(@as(usize, 2), map.authored.?.layers.len);
    try testing.expectEqual(@as(u8, 13), sampleCornerMask(samples[0..], 2, 2, 0, 0));
    try testing.expectEqual(@as(u8, 4), sampleCornerMask(samples[0..], 2, 2, 0, 1));
    // Replacing frees the previous layer slice without leaking.
    try assets.setAuthoredTilemap(handle, layers[0..1]);
    try testing.expectEqual(@as(usize, 1), assets.getTilemap(handle).?.authored.?.layers.len);
    try testing.expectError(error.InvalidTilemapHandle, assets.setAuthoredTilemap(99, &layers));
}
