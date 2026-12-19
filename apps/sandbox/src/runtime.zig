//! Phase 3 sandbox world: one ECS world with a 2D tilemap/sprites and rotating 3D cubes.
//! Keys 1/2 (or Space) choose the active 2D/3D camera.

const std = @import("std");
const loomis = @import("loomis");
const ecs = loomis.ecs;
const render = loomis.render;
const math = render.math;
const comp = render.components;
const rhi = render.rhi;
const scene = render.scene_renderer;
const types = render.types;

const Entity = ecs.Entity;
const World = ecs.World;
const Color = types.Color;
const TextureHandle = types.TextureHandle;

const map_width = 16;
const map_height = 10;
const atlas_tile = 32;

pub const TimeState = struct {
    elapsed_seconds: f32 = 0,
    delta_seconds: f32 = 0,
};

pub const ViewState = struct {
    active_camera: Entity = Entity.null_entity,
    width: i32 = 960,
    height: i32 = 640,
};

pub const Mover2D = struct {
    center: [2]f32,
    radius: [2]f32,
    angular_speed: f32,
    phase: f32,
};

pub const Spinner3D = struct {
    speed: f32,
    tilt_speed: f32,
};

fn systemAnimate2D(world: *World) anyerror!void {
    const time = world.resource(TimeState) orelse return;
    var query = try world.query(.{ comp.Transform2D, Mover2D }, .{});
    while (query.next()) |item| {
        const transform = (try world.getMut(item.entity, comp.Transform2D)).?;
        const mover = item.values[1];
        const angle = time.elapsed_seconds * mover.angular_speed + mover.phase;
        transform.position = .{
            mover.center[0] + @cos(angle) * mover.radius[0],
            mover.center[1] + @sin(angle) * mover.radius[1],
        };
        transform.rotation_radians = angle * 1.7;
    }
}

fn systemSpin3D(world: *World) anyerror!void {
    const time = world.resource(TimeState) orelse return;
    var query = try world.query(.{ comp.Transform3D, Spinner3D }, .{});
    while (query.next()) |item| {
        const transform = (try world.getMut(item.entity, comp.Transform3D)).?;
        const spinner = item.values[1];
        const yaw = math.Quat.fromAxisAngle(.{ 0, 1, 0 }, time.elapsed_seconds * spinner.speed);
        const tilt = math.Quat.fromAxisAngle(.{ 1, 0, 0 }, time.elapsed_seconds * spinner.tilt_speed);
        transform.rotation = math.Quat.multiply(yaw, tilt);
    }
}

pub const Runtime = struct {
    world: World,
    renderer: rhi.Renderer = .{},
    assets: scene.RenderAssets,
    scene_renderer: scene.SceneRenderer = undefined,
    schedule: ecs.Schedule,
    camera2d: Entity = Entity.null_entity,
    camera3d: Entity = Entity.null_entity,
    tile_atlas: TextureHandle = .{},
    font_texture: TextureHandle = .{},
    ui: render.ui.UiRenderer = undefined,
    initialized: bool = false,
    map_tiles: [map_width * map_height]u32 = undefined,

    pub fn init(self: *Runtime, width: i32, height: i32) !void {
        const allocator = std.heap.page_allocator;
        self.* = .{
            .world = World.init(allocator),
            .assets = scene.RenderAssets.init(allocator),
            .schedule = undefined,
        };
        _ = try self.world.registerComponent(comp.Transform2D, "render.Transform2D");
        _ = try self.world.registerComponent(comp.Transform3D, "render.Transform3D");
        _ = try self.world.registerComponent(comp.Camera2D, "render.Camera2D");
        _ = try self.world.registerComponent(comp.Camera3D, "render.Camera3D");
        _ = try self.world.registerComponent(comp.Sprite, "render.Sprite");
        _ = try self.world.registerComponent(comp.TilemapRenderer, "render.TilemapRenderer");
        _ = try self.world.registerComponent(comp.MeshInstance3D, "render.MeshInstance3D");
        _ = try self.world.registerComponent(comp.Scale3D, "render.Scale3D");
        _ = try self.world.registerComponent(Mover2D, "sandbox.Mover2D");
        _ = try self.world.registerComponent(Spinner3D, "sandbox.Spinner3D");
        _ = try self.world.registerResource(TimeState, "sandbox.Time");
        _ = try self.world.registerResource(ViewState, "sandbox.View");

        try self.renderer.init();
        self.scene_renderer = scene.SceneRenderer.init(allocator, &self.renderer, &self.assets);

        // Author a cooked pack, encode and decode it, then upload only the decoded assets.
        // This exercises the runtime pack path rather than constructing GPU resources directly.
        var authored_pack = loomis.assets.AssetPack.init(allocator);
        defer authored_pack.deinit();
        try addSandboxAssets(&authored_pack);
        const pack_bytes = try authored_pack.encode(allocator);
        defer allocator.free(pack_bytes);
        var loaded_pack = try loomis.assets.AssetPack.decode(allocator, pack_bytes);
        defer loaded_pack.deinit();

        const atlas_asset = loaded_pack.findTexture("sandbox/tiles").?;
        self.tile_atlas = try self.renderer.createTextureRgba(atlas_asset.width, atlas_asset.height, atlas_asset.rgba);
        const font_asset = loaded_pack.findTexture("ui/font").?;
        self.font_texture = try self.renderer.createTextureRgba(font_asset.width, font_asset.height, font_asset.rgba);
        self.ui = render.ui.UiRenderer.init(allocator, &self.renderer, self.font_texture);
        const cube_asset = loaded_pack.findMesh("builtin/cube").?;
        const plane_asset = loaded_pack.findMesh("builtin/plane").?;
        const pyramid_asset = loaded_pack.findMesh("builtin/pyramid").?;
        const cube_mesh = try self.assets.addMesh(&self.renderer, .{ .vertices = cube_asset.vertices, .indices = cube_asset.indices });
        const plane_mesh = try self.assets.addMesh(&self.renderer, .{ .vertices = plane_asset.vertices, .indices = plane_asset.indices });
        const pyramid_mesh = try self.assets.addMesh(&self.renderer, .{ .vertices = pyramid_asset.vertices, .indices = pyramid_asset.indices });

        self.camera2d = try self.world.spawn();
        try self.world.set(self.camera2d, comp.Camera2D{
            .center = .{ 8.0, 5.0 },
            .half_height = 6.2,
            .layer_mask = 1,
            .background = .{ .r = 0.035, .g = 0.05, .b = 0.085, .a = 1 },
        });
        self.camera3d = try self.world.spawn();
        try self.world.set(self.camera3d, comp.Camera3D{
            .eye = .{ 5.2, 3.8, 7.0 },
            .target = .{ 0.2, 0.3, 0.0 },
            .fov_degrees = 48.0,
            .layer_mask = 2,
        });

        try self.world.insertResource(ViewState{
            .active_camera = self.camera2d,
            .width = width,
            .height = height,
        });
        try self.world.insertResource(TimeState{});

        // Build a small procedural tile map. 0 empty, 1 grass, 2 dirt, 3 water, 4 stone.
        for (0..map_height) |y| {
            for (0..map_width) |x| {
                const tile: u32 = if (y == 0 or y == map_height - 1)
                    3
                else if (x == 0 or x == map_width - 1)
                    4
                else blk: {
                    const checker = (x * 7 + y * 13) % 11;
                    break :blk if (checker < 2) 2 else 1;
                };
                self.map_tiles[y * map_width + x] = tile;
            }
        }
        const tilemap_handle = try self.assets.addTilemap(.{
            .width = map_width,
            .height = map_height,
            .tiles = self.map_tiles[0..],
        });
        const map_entity = try self.world.spawn();
        try self.world.set(map_entity, comp.TilemapRenderer{
            .tilemap = tilemap_handle,
            .texture = self.tile_atlas,
            .layer_mask = 1,
            .atlas_columns = 4,
            .atlas_rows = 1,
            .tile_size = 1.0,
        });

        // Moving 2D sprites over the tile map.
        const sprite_colors = [_]Color{
            .{ .r = 1.0, .g = 0.84, .b = 0.25, .a = 1 },
            .{ .r = 1.0, .g = 0.38, .b = 0.35, .a = 1 },
            .{ .r = 0.45, .g = 0.95, .b = 0.72, .a = 1 },
            .{ .r = 0.65, .g = 0.55, .b = 1.0, .a = 1 },
            .{ .r = 1.0, .g = 0.55, .b = 0.85, .a = 1 },
        };
        for (sprite_colors, 0..) |color, index| {
            const entity = try self.world.spawn();
            try self.world.set(entity, comp.Transform2D{});
            try self.world.set(entity, comp.Sprite{
                .size = .{ 0.72, 0.72 },
                .color = color,
                .texture = self.renderer.solidTexture(),
                .layer_mask = 1,
            });
            try self.world.set(entity, Mover2D{
                .center = .{ 4.0 + @as(f32, @floatFromInt(index)) * 2.0, 5.0 },
                .radius = .{ 1.2 + @as(f32, @floatFromInt(index % 3)) * 0.35, 1.8 + @as(f32, @floatFromInt(index % 2)) * 0.5 },
                .angular_speed = 0.9 + @as(f32, @floatFromInt(index)) * 0.23,
                .phase = @as(f32, @floatFromInt(index)) * 1.1,
            });
        }

        // Rotating 3D cubes, including one stacked above the centre.
        const ground = try self.world.spawn();
        try self.world.set(ground, comp.Transform3D{ .position = .{ 0, 0, 0 } });
        try self.world.set(ground, comp.MeshInstance3D{
            .mesh = plane_mesh,
            .tint = .{ .r = 0.42, .g = 0.48, .b = 0.44, .a = 1 },
            .texture = self.renderer.solidTexture(),
            .layer_mask = 2,
        });

        const cube_colors = [_]Color{
            .{ .r = 0.96, .g = 0.52, .b = 0.24, .a = 1 },
            .{ .r = 0.25, .g = 0.78, .b = 0.90, .a = 1 },
            .{ .r = 0.70, .g = 0.50, .b = 0.95, .a = 1 },
            .{ .r = 0.45, .g = 0.85, .b = 0.45, .a = 1 },
        };
        const cube_positions = [_][3]f32{
            .{ 0.0, 0.65, 0.0 },
            .{ 2.5, 0.45, -0.8 },
            .{ -2.4, 0.55, -0.5 },
            .{ 0.0, 2.25, 0.0 },
        };
        const cube_scales = [_]f32{ 1.0, 0.65, 1.15, 0.55 };
        for (cube_colors, 0..) |color, index| {
            const entity = try self.world.spawn();
            try self.world.set(entity, comp.Transform3D{
                .position = cube_positions[index],
            });
            try self.world.set(entity, comp.Scale3D{
                .scale = .{ cube_scales[index], cube_scales[index], cube_scales[index] },
            });
            try self.world.set(entity, comp.MeshInstance3D{
                .mesh = if (index == 2) pyramid_mesh else cube_mesh,
                .tint = color,
                .texture = self.renderer.solidTexture(),
                .layer_mask = 2,
            });
            try self.world.set(entity, Spinner3D{
                .speed = 0.7 + @as(f32, @floatFromInt(index)) * 0.12,
                .tilt_speed = 0.35 - @as(f32, @floatFromInt(index)) * 0.04,
            });
        }

        self.schedule = ecs.Schedule.init(allocator, &self.world);
        try self.schedule.add("animate_2d", systemAnimate2D, .{});
        try self.schedule.add("spin_3d", systemSpin3D, .{});
        self.initialized = true;
    }

    pub fn resize(self: *Runtime, width: i32, height: i32) void {
        if (!self.initialized) return;
        if (self.world.resourceMut(ViewState) catch null) |view| {
            view.width = @max(width, 1);
            view.height = @max(height, 1);
        }
    }

    pub fn charInput(self: *Runtime, code_point: u32) void {
        if (!self.initialized) return;
        if (code_point == '1') self.selectCamera(self.camera2d);
        if (code_point == '2') self.selectCamera(self.camera3d);
        if (code_point == ' ' or code_point == '\t') {
            const view = self.world.resource(ViewState) orelse return;
            self.selectCamera(if (view.active_camera.eql(self.camera2d)) self.camera3d else self.camera2d);
        }
    }

    pub fn frame(self: *Runtime, delta_seconds: f32) void {
        if (!self.initialized) return;
        const dt = std.math.clamp(delta_seconds, 0.0, 0.05);
        if (self.world.resourceMut(TimeState) catch null) |time| {
            time.delta_seconds = dt;
            time.elapsed_seconds += dt;
        }
        self.schedule.run() catch return;
        const view = self.world.resource(ViewState) orelse return;
        self.scene_renderer.renderCamera(&self.world, view.active_camera, view.width, view.height) catch return;
        const title = if (view.active_camera.eql(self.camera2d))
            "LOOMIS SANDBOX / 2D TILEMAP"
        else
            "LOOMIS SANDBOX / 3D MESHES";
        self.ui.drawRect(view.width, view.height, 16, 14, 560, 84, .{ .r = 0.015, .g = 0.025, .b = 0.045, .a = 0.62 });
        self.ui.drawText(view.width, view.height, 28, 24, 2.0, title, .{ .r = 0.93, .g = 0.96, .b = 1.0, .a = 1.0 });
        self.ui.drawText(view.width, view.height, 28, 52, 2.0, "1: 2D  2: 3D  SPACE: TOGGLE  ESC: QUIT", .{ .r = 0.60, .g = 0.72, .b = 0.86, .a = 1.0 });
    }

    fn selectCamera(self: *Runtime, camera: Entity) void {
        if (self.world.resourceMut(ViewState) catch null) |view| view.active_camera = camera;
    }
};

fn addSandboxAssets(pack: *loomis.assets.AssetPack) !void {
    var pixels: [atlas_tile * 4 * atlas_tile * 4]u8 = undefined;
    const palette = [4][3]u8{
        .{ 86, 170, 96 },
        .{ 155, 112, 76 },
        .{ 68, 132, 190 },
        .{ 126, 132, 148 },
    };
    for (0..4) |tile| {
        const base = palette[tile];
        for (0..atlas_tile) |y| {
            for (0..atlas_tile) |x| {
                const checker = ((x / 8) + (y / 8)) & 1;
                const noise: i32 = @as(i32, @intCast((x * 17 + y * 29 + tile * 7) % 9)) - 4;
                const shade: i32 = @as(i32, if (checker == 0) 10 else -4) + noise;
                const px = tile * atlas_tile + x;
                const offset = (y * atlas_tile * 4 + px) * 4;
                pixels[offset] = @intCast(std.math.clamp(@as(i32, base[0]) + shade, 0, 255));
                pixels[offset + 1] = @intCast(std.math.clamp(@as(i32, base[1]) + shade, 0, 255));
                pixels[offset + 2] = @intCast(std.math.clamp(@as(i32, base[2]) + shade, 0, 255));
                pixels[offset + 3] = 255;
            }
        }
    }
    try pack.addTexture("sandbox/tiles", atlas_tile * 4, atlas_tile, &pixels);
    try pack.addTexture("ui/font", render.font.atlas_width, render.font.atlas_height, &render.font.atlas_pixels);
    try pack.addMesh("builtin/cube", render.mesh.cube());
    try pack.addMesh("builtin/plane", render.mesh.plane());
    try pack.addMesh("builtin/pyramid", render.mesh.pyramid());
}
