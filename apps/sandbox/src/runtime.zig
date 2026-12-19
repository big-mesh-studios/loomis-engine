//! Phase 3 sandbox world: one ECS world with a 2D tilemap/sprites and rotating 3D cubes.
//! Keys 1/2 (or Space) choose the active 2D/3D camera.

const std = @import("std");
const builtin = @import("builtin");
const loomis = @import("loomis");
const ecs = loomis.ecs;
const render = loomis.render;
const math = render.math;
const comp = render.components;
const rhi = render.rhi;
const scene = render.scene_renderer;
const types = render.types;
const luau = loomis.scripting.luau;
const ScriptEvents = loomis.scripting.events;

const Entity = ecs.Entity;
const ComponentId = ecs.ComponentId;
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

pub const InputState = struct {
    move_forward: bool = false,
    move_back: bool = false,
    move_left: bool = false,
    move_right: bool = false,
    orbit_left: bool = false,
    orbit_right: bool = false,
    orbit_up: bool = false,
    orbit_down: bool = false,
    zoom_in: bool = false,
    zoom_out: bool = false,
};

pub const TileGrid = struct {
    width: u32 = map_width,
    height: u32 = map_height,
    tile_size: f32 = 1.0,
    blocked: [map_width * map_height]bool = @splat(false),
};

pub const Player2D = struct {
    speed: f32 = 4.2,
    radius: f32 = 0.28,
};

pub const Collectible = struct {
    points: u32 = 1,
};

pub const ScriptId = struct {
    bytes: [24]u8 = @splat(0),
};

fn makeScriptId(name: []const u8) ScriptId {
    var id: ScriptId = .{};
    const length = @min(name.len, id.bytes.len);
    @memcpy(id.bytes[0..length], name[0..length]);
    return id;
}

const ScriptCommand = union(enum) {
    spawn: u64,
    despawn: u64,
    insert: struct { entity: u64, component: ComponentId },
    remove: struct { entity: u64, component: ComponentId },
    set_field: struct { entity: u64, component: ComponentId, field: []const u8, value: ecs.Value },
    set_vector: struct { entity: u64, component: ComponentId, field: []const u8, values: [16]f32, count: u8 },
    set_scale3d: struct { entity: u64, x: f32, y: f32, z: f32 },
    set_position2d: struct { entity: u64, x: f32, y: f32 },
    set_position3d: struct { entity: u64, x: f32, y: f32, z: f32 },
};

pub const ScriptComponent = struct {
    script_id: u32 = 0,
};

const script_slot_limit = 16;
const script_instance_limit = 64;
const ScriptSlot = struct {
    name: [64]u8 = @splat(0),
    source: []u8 = &.{},
};

const ScriptInstance = struct {
    entity: Entity,
    script_id: u32,
    context: *luau.Context,
};

pub const GameState = struct {
    score: u32 = 0,
    remaining: u32 = 0,
    total: u32 = 0,
    won: bool = false,
    blip_sound: u32 = 0,
};

pub const OrbitController = struct {
    yaw: f32,
    pitch: f32,
    distance: f32,
    target: [3]f32,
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

fn cellBlocked(grid: *const TileGrid, x: f32, y: f32, radius: f32) bool {
    const offsets = [5][2]f32{ .{ 0, 0 }, .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } };
    for (offsets) |offset| {
        const px = x + offset[0] * radius;
        const py = y + offset[1] * radius;
        const cx = @floor(px / grid.tile_size);
        const cy = @floor(py / grid.tile_size);
        if (cx < 0 or cy < 0) return true;
        const ix: i32 = @intFromFloat(cx);
        const iy: i32 = @intFromFloat(cy);
        if (ix >= grid.width or iy >= grid.height) return true;
        if (grid.blocked[@as(usize, @intCast(iy)) * grid.width + @as(usize, @intCast(ix))]) return true;
    }
    return false;
}

fn systemPlayer2D(world: *World) anyerror!void {
    const time = world.resource(TimeState) orelse return;
    const input = world.resource(InputState) orelse return;
    const grid = world.resource(TileGrid) orelse return;
    var dx: f32 = @as(f32, @floatFromInt(@intFromBool(input.move_right))) - @as(f32, @floatFromInt(@intFromBool(input.move_left)));
    var dy: f32 = @as(f32, @floatFromInt(@intFromBool(input.move_forward))) - @as(f32, @floatFromInt(@intFromBool(input.move_back)));
    if (dx == 0 and dy == 0) return;
    const length = @sqrt(dx * dx + dy * dy);
    dx /= length;
    dy /= length;

    var query = try world.query(.{ comp.Transform2D, Player2D }, .{});
    while (query.next()) |item| {
        const player = item.values[1];
        const transform = (try world.getMut(item.entity, comp.Transform2D)).?;
        const step = player.speed * time.delta_seconds;
        const next_x = transform.position[0] + dx * step;
        if (!cellBlocked(grid, next_x, transform.position[1], player.radius)) transform.position[0] = next_x;
        const next_y = transform.position[1] + dy * step;
        if (!cellBlocked(grid, transform.position[0], next_y, player.radius)) transform.position[1] = next_y;
        transform.rotation_radians = 0;
    }
}

fn systemOrbit3D(world: *World) anyerror!void {
    const time = world.resource(TimeState) orelse return;
    const input = world.resource(InputState) orelse return;
    var query = try world.query(.{ comp.Camera3D, OrbitController }, .{});
    while (query.next()) |item| {
        const orbit = (try world.getMut(item.entity, OrbitController)).?;
        const camera = (try world.getMut(item.entity, comp.Camera3D)).?;
        const yaw_input: f32 = @as(f32, @floatFromInt(@intFromBool(input.orbit_right))) - @as(f32, @floatFromInt(@intFromBool(input.orbit_left)));
        const pitch_input: f32 = @as(f32, @floatFromInt(@intFromBool(input.orbit_up))) - @as(f32, @floatFromInt(@intFromBool(input.orbit_down)));
        const zoom_input: f32 = @as(f32, @floatFromInt(@intFromBool(input.zoom_out))) - @as(f32, @floatFromInt(@intFromBool(input.zoom_in)));
        orbit.yaw += yaw_input * 1.8 * time.delta_seconds;
        orbit.pitch = std.math.clamp(orbit.pitch + pitch_input * 1.2 * time.delta_seconds, 0.08, 1.25);
        orbit.distance = std.math.clamp(orbit.distance + zoom_input * 5.0 * time.delta_seconds, 4.0, 14.0);
        const horizontal = @cos(orbit.pitch) * orbit.distance;
        camera.target = orbit.target;
        camera.eye = .{
            orbit.target[0] + @sin(orbit.yaw) * horizontal,
            orbit.target[1] + @sin(orbit.pitch) * orbit.distance,
            orbit.target[2] + @cos(orbit.yaw) * horizontal,
        };
    }
}

fn systemCollect(world: *World) anyerror!void {
    var player_query = try world.query(.{ comp.Transform2D, Player2D }, .{});
    const player_item = player_query.next() orelse return;
    const player_position = player_item.values[0].position;

    var collected: [32]Entity = undefined;
    var count: usize = 0;
    var points: u32 = 0;
    var collect_query = try world.query(.{ comp.Transform2D, Collectible }, .{});
    while (collect_query.next()) |item| {
        const position = item.values[0].position;
        const dx = position[0] - player_position[0];
        const dy = position[1] - player_position[1];
        if (dx * dx + dy * dy <= 0.58 * 0.58 and count < collected.len) {
            collected[count] = item.entity;
            count += 1;
            points += item.values[1].points;
        }
    }
    if (count == 0) return;

    var commands = ecs.Commands.init(world.allocator, world);
    defer commands.deinit();
    for (collected[0..count]) |entity| try commands.despawn(entity);
    try commands.apply();

    var won = false;
    var blip_sound: u32 = 0;
    {
        const game = (try world.resourceMut(GameState)).?;
        game.score += points;
        game.remaining -|= @intCast(count);
        if (game.remaining == 0) game.won = true;
        won = game.won;
        blip_sound = game.blip_sound;
    }
    if (world.resourceMut(ScriptEvents.Queue) catch null) |queue| {
        if (ScriptEvents.Event.make("collected", .number, .{ .number = @floatFromInt(points) })) |event| {
            _ = queue.push(event);
        }
        if (won) {
            if (ScriptEvents.Event.make("game_won", .none, .{})) |event| _ = queue.push(event);
        }
    }
    loomis.audio.play(blip_sound, 0.6, false);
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
    blip_sound: u32 = 0,
    scripts: [script_slot_limit]ScriptSlot = undefined,
    script_count: usize = 0,
    script_instances: [script_instance_limit]ScriptInstance = undefined,
    script_instance_count: usize = 0,
    script_commands: [256]ScriptCommand = undefined,
    script_command_count: usize = 0,
    script_check_budget: i32 = 100_000,
    script_time_budget_seconds: f64 = 0.1,
    script_memory_budget_bytes: f64 = 16 * 1024 * 1024,
    ui: render.ui.UiRenderer = undefined,
    initialized: bool = false,
    map_tiles: [map_width * map_height]u32 = undefined,

    pub fn init(self: *Runtime, width: i32, height: i32, pack_bytes: []const u8) !void {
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
        _ = try self.world.registerComponent(comp.Shear3D, "render.Shear3D");
        _ = try self.world.registerComponent(Mover2D, "sandbox.Mover2D");
        _ = try self.world.registerComponent(Spinner3D, "sandbox.Spinner3D");
        _ = try self.world.registerComponent(Player2D, "sandbox.Player2D");
        _ = try self.world.registerComponent(OrbitController, "sandbox.OrbitController");
        _ = try self.world.registerComponent(Collectible, "sandbox.Collectible");
        _ = try self.world.registerComponent(ScriptId, "sandbox.ScriptId");
        _ = try self.world.registerComponent(ScriptComponent, "sandbox.ScriptComponent");
        _ = try self.world.registerResource(TimeState, "sandbox.Time");
        _ = try self.world.registerResource(ScriptEvents.Queue, "loomis.ScriptEvents");
        _ = try self.world.registerResource(ViewState, "sandbox.View");
        _ = try self.world.registerResource(InputState, "sandbox.Input");
        _ = try self.world.registerResource(TileGrid, "sandbox.TileGrid");
        _ = try self.world.registerResource(GameState, "sandbox.GameState");

        try self.renderer.init();
        self.scene_renderer = scene.SceneRenderer.init(allocator, &self.renderer, &self.assets);

        // Decode the cooked project pack supplied by the host, then upload its assets.
        var loaded_pack = try loomis.assets.AssetPack.decode(allocator, pack_bytes);
        defer loaded_pack.deinit();

        for (loaded_pack.scripts.items) |script_asset| {
            if (self.script_count >= self.scripts.len) break;
            const source = allocator.dupe(u8, script_asset.source) catch continue;
            var slot = ScriptSlot{ .source = source };
            const name_length = @min(script_asset.name.len, slot.name.len);
            @memcpy(slot.name[0..name_length], script_asset.name[0..name_length]);
            self.scripts[self.script_count] = slot;
            self.script_count += 1;
        }

        const atlas_asset = loaded_pack.findTexture("tiles").?;
        self.tile_atlas = try self.renderer.createTextureRgba(atlas_asset.width, atlas_asset.height, atlas_asset.rgba);
        const font_asset = loaded_pack.findTexture("font").?;
        self.font_texture = try self.renderer.createTextureRgba(font_asset.width, font_asset.height, font_asset.rgba);
        self.ui = render.ui.UiRenderer.init(allocator, &self.renderer, self.font_texture);
        const cube_asset = loaded_pack.findMesh("cube").?;
        const plane_asset = loaded_pack.findMesh("plane").?;
        const pyramid_asset = loaded_pack.findMesh("pyramid").?;
        const cube_mesh = try self.assets.addMesh(&self.renderer, .{ .vertices = cube_asset.vertices, .indices = cube_asset.indices });
        const plane_mesh = try self.assets.addMesh(&self.renderer, .{ .vertices = plane_asset.vertices, .indices = plane_asset.indices });
        const pyramid_mesh = try self.assets.addMesh(&self.renderer, .{ .vertices = pyramid_asset.vertices, .indices = pyramid_asset.indices });
        if (loaded_pack.findAudio("blip")) |audio| {
            self.blip_sound = loomis.audio.upload(audio.pcm, audio.sample_rate, audio.channels);
        }

        self.camera2d = try self.world.spawn();
        try self.world.set(self.camera2d, comp.Camera2D{
            .center = .{ 8.0, 5.0 },
            .half_height = 6.2,
            .layer_mask = 1,
            .background = .{ .r = 0.035, .g = 0.05, .b = 0.085, .a = 1 },
        });
        try self.world.set(self.camera2d, makeScriptId("camera_2d"));
        self.camera3d = try self.world.spawn();
        try self.world.set(self.camera3d, comp.Camera3D{
            .eye = .{ 5.2, 3.8, 7.0 },
            .target = .{ 0.2, 0.3, 0.0 },
            .fov_degrees = 48.0,
            .layer_mask = 2,
        });
        try self.world.set(self.camera3d, makeScriptId("camera_3d"));
        try self.world.set(self.camera3d, OrbitController{
            .yaw = 0.62,
            .pitch = 0.38,
            .distance = 9.3,
            .target = .{ 0.2, 0.9, 0.0 },
        });

        try self.world.insertResource(ViewState{
            .active_camera = self.camera2d,
            .width = width,
            .height = height,
        });
        try self.world.insertResource(TimeState{});
        try self.world.insertResource(ScriptEvents.Queue{});
        try self.world.insertResource(InputState{});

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
        var grid = TileGrid{};
        for (self.map_tiles, 0..) |tile, index| {
            grid.blocked[index] = tile == 3 or tile == 4; // water and stone walls
        }
        try self.world.insertResource(grid);
        const tilemap_handle = try self.assets.addTilemap(.{
            .width = map_width,
            .height = map_height,
            .tiles = self.map_tiles[0..],
        });
        const map_entity = try self.world.spawn();
        try self.world.set(map_entity, makeScriptId("tilemap"));
        try self.world.set(map_entity, comp.TilemapRenderer{
            .tilemap = tilemap_handle,
            .texture = self.tile_atlas,
            .layer_mask = 1,
            .atlas_columns = 4,
            .atlas_rows = 1,
            .tile_size = 1.0,
        });

        // Player-controlled 2D sprite with tile collision.
        const player = try self.world.spawn();
        try self.world.set(player, comp.Transform2D{ .position = .{ 2.5, 2.5 } });
        try self.world.set(player, comp.Sprite{
            .size = .{ 0.78, 0.78 },
            .color = .{ .r = 1.0, .g = 0.96, .b = 0.72, .a = 1 },
            .texture = self.renderer.solidTexture(),
            .layer_mask = 1,
        });
        try self.world.set(player, Player2D{});
        try self.world.set(player, makeScriptId("player"));
        self.attachScript(player, "player");
        try self.spawnCollectible("gem_0", 5.5, 2.5);
        try self.spawnCollectible("gem_1", 8.5, 6.5);
        try self.spawnCollectible("gem_2", 11.5, 3.5);
        try self.world.insertResource(GameState{
            .remaining = 3,
            .total = 3,
            .blip_sound = self.blip_sound,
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
        try self.world.set(ground, makeScriptId("ground"));
        self.attachScript(ground, "bobber");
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
            const object_name = try std.fmt.allocPrint(allocator, "object_{d}", .{index});
            try self.world.set(entity, makeScriptId(object_name));
            self.attachScript(entity, "bobber");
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

        // Scripts with no available Luau VM (browser fallback stub) use built-in systems.
        self.schedule = ecs.Schedule.init(allocator, &self.world);
        try self.schedule.add("animate_2d", systemAnimate2D, .{});
        try self.schedule.add("spin_3d", systemSpin3D, .{});
        try self.schedule.add("collect", systemCollect, .{});
        if (self.script_count == 0) {
            try self.schedule.add("player_2d", systemPlayer2D, .{});
            try self.schedule.add("orbit_3d", systemOrbit3D, .{});
        }
        self.syncScripts();
        self.applyScriptCommands();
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
        if (code_point == '1') {
            self.selectCamera(self.camera2d);
            self.playBlip();
        }
        if (code_point == '2') {
            self.selectCamera(self.camera3d);
            self.playBlip();
        }
        if (code_point == ' ' or code_point == '\t') {
            const view = self.world.resource(ViewState) orelse return;
            self.selectCamera(if (view.active_camera.eql(self.camera2d)) self.camera3d else self.camera2d);
            self.playBlip();
        }
        if (code_point == 'r' or code_point == 'R') self.resetGame();
    }

    fn spawnCollectible(self: *Runtime, name: []const u8, x: f32, y: f32) !void {
        const entity = try self.world.spawn();
        try self.world.set(entity, makeScriptId(name));
        try self.world.set(entity, comp.Transform2D{ .position = .{ x, y } });
        try self.world.set(entity, comp.Sprite{
            .size = .{ 0.48, 0.48 },
            .color = .{ .r = 0.25, .g = 0.95, .b = 0.92, .a = 1 },
            .texture = self.renderer.solidTexture(),
            .layer_mask = 1,
        });
        try self.world.set(entity, Collectible{});
    }

    fn resetGame(self: *Runtime) void {
        var entities: [32]Entity = undefined;
        var count: usize = 0;
        {
            var query = self.world.query(.{Collectible}, .{}) catch return;
            while (query.next()) |item| {
                if (count < entities.len) {
                    entities[count] = item.entity;
                    count += 1;
                }
            }
        }
        for (entities[0..count]) |entity| self.world.despawn(entity) catch {};

        self.spawnCollectible("gem_0", 5.5, 2.5) catch {};
        self.spawnCollectible("gem_1", 8.5, 6.5) catch {};
        self.spawnCollectible("gem_2", 11.5, 3.5) catch {};

        {
            var query = self.world.query(.{ comp.Transform2D, Player2D }, .{}) catch return;
            if (query.next()) |item| {
                if (self.world.getMut(item.entity, comp.Transform2D) catch null) |transform| {
                    transform.position = .{ 2.5, 2.5 };
                    transform.rotation_radians = 0;
                }
            }
        }
        if (self.world.resourceMut(GameState) catch null) |game| {
            game.score = 0;
            game.remaining = 3;
            game.total = 3;
            game.won = false;
            game.blip_sound = self.blip_sound;
        }
        self.playBlip();
    }

    fn playBlip(self: *Runtime) void {
        loomis.audio.play(self.blip_sound, 0.35, false);
    }

    pub fn scriptAxis(self: *Runtime, axis: i32) f64 {
        return scriptInputAxis(self, axis);
    }

    pub fn scriptMove(self: *Runtime, dx: f64, dy: f64) void {
        self.movePlayerBy(@floatCast(dx), @floatCast(dy));
    }

    pub fn scriptOrbit(self: *Runtime, yaw: f64, pitch: f64, zoom: f64) void {
        self.orbitCameraBy(@floatCast(yaw), @floatCast(pitch), @floatCast(zoom));
    }

    pub fn scriptFind(self: *Runtime, name: []const u8) f64 {
        var query = self.world.query(.{ScriptId}, .{}) catch return 0;
        while (query.next()) |item| {
            const id = item.values[0];
            if (std.mem.eql(u8, std.mem.sliceTo(&id.bytes, 0), name)) return @floatFromInt(item.entity.toBits());
        }
        return 0;
    }

    fn entityFromScript(self: *Runtime, bits: f64) ?Entity {
        if (!(bits > 0) or bits > @as(f64, @floatFromInt(std.math.maxInt(u64)))) return null;
        const entity = Entity.fromBits(@intFromFloat(bits));
        if (!self.world.isAlive(entity)) return null;
        return entity;
    }

    fn entityForCommand(self: *Runtime, bits: f64) ?Entity {
        if (!(bits > 0) or bits > @as(f64, @floatFromInt(std.math.maxInt(u64)))) return null;
        const entity = Entity.fromBits(@intFromFloat(bits));
        if (self.world.isAlive(entity) or self.world.isReserved(entity)) return entity;
        return null;
    }

    fn queueCommand(self: *Runtime, command: ScriptCommand) bool {
        if (self.script_command_count >= self.script_commands.len) return false;
        self.script_commands[self.script_command_count] = command;
        self.script_command_count += 1;
        return true;
    }

    fn hasPendingDespawn(self: *const Runtime, bits: u64) bool {
        for (self.script_commands[0..self.script_command_count]) |command| {
            switch (command) {
                .despawn => |pending| if (pending == bits) return true,
                else => {},
            }
        }
        return false;
    }

    pub fn scriptEmitEvent(self: *Runtime, name: []const u8, kind: c_int, number: f64, boolean: bool, text: []const u8) bool {
        const event_kind: ScriptEvents.Kind = switch (kind) {
            0 => .none,
            1 => .number,
            2 => .boolean,
            3 => .string,
            else => return false,
        };
        const event = ScriptEvents.Event.make(name, event_kind, .{
            .number = number,
            .boolean = boolean,
            .text = text,
        }) orelse return false;
        const queue = (self.world.resourceMut(ScriptEvents.Queue) catch return false) orelse return false;
        return queue.push(event);
    }

    pub fn scriptGet2D(self: *Runtime, bits: f64, out_x: *f64, out_y: *f64) bool {
        const entity = self.entityFromScript(bits) orelse return false;
        const transform = self.world.get(entity, comp.Transform2D) orelse return false;
        out_x.* = transform.position[0];
        out_y.* = transform.position[1];
        return true;
    }

    pub fn scriptSet2D(self: *Runtime, bits: f64, x: f64, y: f64) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        if (self.world.isAlive(entity)) {
            if (!self.world.has(entity, comp.Transform2D)) return false;
        }
        return self.queueCommand(.{ .set_position2d = .{ .entity = entity.toBits(), .x = @floatCast(x), .y = @floatCast(y) } });
    }

    pub fn scriptGet3D(self: *Runtime, bits: f64, out_x: *f64, out_y: *f64, out_z: *f64) bool {
        const entity = self.entityFromScript(bits) orelse return false;
        const transform = self.world.get(entity, comp.Transform3D) orelse return false;
        out_x.* = transform.position[0];
        out_y.* = transform.position[1];
        out_z.* = transform.position[2];
        return true;
    }

    pub fn scriptSet3D(self: *Runtime, bits: f64, x: f64, y: f64, z: f64) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        if (self.world.isAlive(entity)) {
            if (!self.world.has(entity, comp.Transform3D)) return false;
        }
        return self.queueCommand(.{ .set_position3d = .{ .entity = entity.toBits(), .x = @floatCast(x), .y = @floatCast(y), .z = @floatCast(z) } });
    }

    fn queryIds(self: *const Runtime, names: [3]?[]const u8, ids: *[3]ComponentId) ?usize {
        var count: usize = 0;
        for (names) |maybe_name| {
            const name = maybe_name orelse continue;
            if (name.len == 0) continue;
            ids[count] = self.world.componentIdByName(name) orelse return null;
            count += 1;
        }
        if (count == 0) return null;
        return count;
    }

    fn queryNth(self: *Runtime, names: [3]?[]const u8, wanted_index: i32, count_only: bool) struct { count: i32, entity: Entity } {
        var ids: [3]ComponentId = undefined;
        const component_count = self.queryIds(names, &ids) orelse return .{ .count = 0, .entity = Entity.null_entity };
        var driver: usize = 0;
        var smallest: usize = std.math.maxInt(usize);
        for (ids[0..component_count], 0..) |id, index| {
            const len = self.world.column(id).len();
            if (len < smallest) {
                smallest = len;
                driver = index;
            }
        }
        const driver_column = self.world.column(ids[driver]);
        var total: i32 = 0;
        for (0..driver_column.len()) |dense_index| {
            const entity_index = driver_column.entityIndexAt(dense_index);
            const entity = self.world.entityAtSlot(entity_index);
            if (!self.world.isAlive(entity)) continue;
            var matches = true;
            for (ids[0..component_count]) |id| {
                if (!self.world.hasId(entity, id)) {
                    matches = false;
                    break;
                }
            }
            if (!matches) continue;
            if (!count_only and total == wanted_index) return .{ .count = total + 1, .entity = entity };
            total += 1;
        }
        return .{ .count = total, .entity = Entity.null_entity };
    }

    pub fn scriptQueryCount(self: *Runtime, c1: ?[]const u8, c2: ?[]const u8, c3: ?[]const u8) i32 {
        return self.queryNth(.{ c1, c2, c3 }, 0, true).count;
    }

    pub fn scriptQueryEntity(self: *Runtime, c1: ?[]const u8, c2: ?[]const u8, c3: ?[]const u8, index: i32) f64 {
        const result = self.queryNth(.{ c1, c2, c3 }, index, false);
        if (result.entity.isNull()) return 0;
        return @floatFromInt(result.entity.toBits());
    }

    pub fn scriptIsAlive(self: *Runtime, bits: f64) bool {
        const entity = self.entityFromScript(bits) orelse return false;
        return !self.hasPendingDespawn(entity.toBits());
    }

    pub fn scriptSpawn(self: *Runtime) f64 {
        const entity = self.world.reserveEntity() catch return 0;
        if (!self.queueCommand(.{ .spawn = entity.toBits() })) {
            self.world.cancelReserved(entity) catch {};
            return 0;
        }
        return @floatFromInt(entity.toBits());
    }

    pub fn scriptInsert(self: *Runtime, bits: f64, component_name: []const u8) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = self.world.componentIdByName(component_name) orelse return false;
        return self.queueCommand(.{ .insert = .{ .entity = entity.toBits(), .component = component_id } });
    }

    pub fn scriptRemove(self: *Runtime, bits: f64, component_name: []const u8) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = self.world.componentIdByName(component_name) orelse return false;
        if (self.world.isAlive(entity) and !self.world.hasId(entity, component_id)) return false;
        return self.queueCommand(.{ .remove = .{ .entity = entity.toBits(), .component = component_id } });
    }

    pub fn scriptDespawn(self: *Runtime, bits: f64) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        return self.queueCommand(.{ .despawn = entity.toBits() });
    }

    fn applyScriptCommands(self: *Runtime) void {
        var scratch: [256]u8 align(16) = undefined;
        for (self.script_commands[0..self.script_command_count]) |command| {
            switch (command) {
                .spawn => |bits| {
                    const entity = Entity.fromBits(bits);
                    if (self.world.isReserved(entity)) self.world.activateReserved(entity) catch {};
                },
                .despawn => |bits| {
                    const entity = Entity.fromBits(bits);
                    if (self.world.isAlive(entity)) {
                        if (self.contextForEntity(entity)) |context| _ = luau.destroyEntity(context, entity.toBits());
                        self.removeInstanceForEntity(entity);
                        self.world.despawn(entity) catch {};
                    } else if (self.world.isReserved(entity)) {
                        self.world.cancelReserved(entity) catch {};
                    }
                },
                .insert => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const meta = self.world.componentMeta(op.component);
                    if (meta.size > scratch.len) continue;
                    @memset(scratch[0..meta.size], 0);
                    self.world.setWithId(entity, op.component, &scratch) catch {};
                },
                .remove => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    _ = self.world.removeWithId(entity, op.component) catch {};
                },
                .set_field => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    self.world.setField(entity, op.component, op.field, op.value) catch {};
                },
                .set_vector => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const bytes = std.mem.sliceAsBytes(op.values[0..op.count]);
                    self.world.setField(entity, op.component, op.field, .{ .bytes = bytes }) catch {};
                },
                .set_scale3d => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const value = [3]f32{ op.x, op.y, op.z };
                    if (self.world.getMut(entity, comp.Scale3D) catch null) |scale| {
                        scale.scale = value;
                    } else {
                        self.world.set(entity, comp.Scale3D{ .scale = value }) catch {};
                    }
                },
                .set_position2d => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const transform = (self.world.getMut(entity, comp.Transform2D) catch null) orelse continue;
                    transform.position = .{ op.x, op.y };
                },
                .set_position3d => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const transform = (self.world.getMut(entity, comp.Transform3D) catch null) orelse continue;
                    transform.position = .{ op.x, op.y, op.z };
                },
            }
        }
        self.script_command_count = 0;
    }

    pub fn scriptGetScale3D(self: *Runtime, bits: f64, out_x: *f64, out_y: *f64, out_z: *f64) bool {
        const entity = self.entityFromScript(bits) orelse return false;
        const scale = self.world.get(entity, comp.Scale3D) orelse return false;
        out_x.* = scale.scale[0];
        out_y.* = scale.scale[1];
        out_z.* = scale.scale[2];
        return true;
    }

    pub fn scriptSetScale3D(self: *Runtime, bits: f64, x: f64, y: f64, z: f64) bool {
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) return false;
        const entity = self.entityForCommand(bits) orelse return false;
        return self.queueCommand(.{ .set_scale3d = .{
            .entity = entity.toBits(),
            .x = @floatCast(x),
            .y = @floatCast(y),
            .z = @floatCast(z),
        } });
    }

    pub fn scriptGetScale3DX(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGetScale3D(bits, &x, &y, &z)) x else std.math.nan(f64);
    }

    pub fn scriptGetScale3DY(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGetScale3D(bits, &x, &y, &z)) y else std.math.nan(f64);
    }

    pub fn scriptGetScale3DZ(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGetScale3D(bits, &x, &y, &z)) z else std.math.nan(f64);
    }

    pub fn scriptGetVector(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, out_values: [*]f64, max_values: i32) i32 {
        const entity = self.entityFromScript(bits) orelse return 0;
        const component_id = self.world.componentIdByName(component_name) orelse return 0;
        const field_meta = (self.world.findFieldMeta(component_id, field_name) catch return 0) orelse return 0;
        if (field_meta.kind != .bytes or field_meta.size == 0 or field_meta.size % 4 != 0) return 0;
        const count: usize = field_meta.size / 4;
        if (count > 16 or count > @as(usize, @intCast(@max(max_values, 0)))) return 0;
        const value = (self.world.getField(entity, component_id, field_name) catch return 0) orelse return 0;
        const bytes = switch (value) {
            .bytes => |data| data,
            else => return 0,
        };
        for (0..count) |index| {
            const scalar: *align(1) const f32 = @ptrCast(bytes.ptr + index * 4);
            out_values[index] = scalar.*;
        }
        return @intCast(count);
    }

    pub fn scriptSetVector(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, values: [*]const f64, count: i32) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = self.world.componentIdByName(component_name) orelse return false;
        if (self.world.isAlive(entity) and !self.world.hasId(entity, component_id)) return false;
        const field_meta = (self.world.findFieldMeta(component_id, field_name) catch return false) orelse return false;
        if (field_meta.kind != .bytes or field_meta.size == 0 or field_meta.size % 4 != 0) return false;
        const expected: i32 = @intCast(field_meta.size / 4);
        if (count != expected or count <= 0 or count > 16) return false;
        var stored: [16]f32 = undefined;
        for (0..@intCast(count)) |index| stored[index] = @floatCast(values[index]);
        return self.queueCommand(.{ .set_vector = .{
            .entity = entity.toBits(),
            .component = component_id,
            .field = field_meta.name,
            .values = stored,
            .count = @intCast(count),
        } });
    }

    pub fn scriptGetField(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, out_number: *f64, out_boolean: *c_int) i32 {
        const entity = self.entityFromScript(bits) orelse return 0;
        const component_id = self.world.componentIdByName(component_name) orelse return 0;
        const value = (self.world.getField(entity, component_id, field_name) catch return 0) orelse return 0;
        return switch (value) {
            .f32 => |number| blk: {
                out_number.* = number;
                break :blk 1;
            },
            .f64 => |number| blk: {
                out_number.* = number;
                break :blk 1;
            },
            .i64 => |number| blk: {
                out_number.* = @floatFromInt(number);
                break :blk 1;
            },
            .u64 => |number| blk: {
                out_number.* = @floatFromInt(number);
                break :blk 1;
            },
            .boolean => |flag| blk: {
                out_boolean.* = @intFromBool(flag);
                break :blk 2;
            },
            .bytes => 0,
        };
    }

    pub fn scriptSetField(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, is_boolean: c_int, number: f64, boolean: c_int) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = self.world.componentIdByName(component_name) orelse return false;
        if (self.world.isAlive(entity) and !self.world.hasId(entity, component_id)) return false;
        const field_meta = (self.world.findFieldMeta(component_id, field_name) catch return false) orelse return false;
        const value: ecs.Value = switch (field_meta.kind) {
            .f32 => .{ .f32 = @floatCast(number) },
            .f64 => .{ .f64 = number },
            .i64 => blk: {
                if (!std.math.isFinite(number) or number < -9.2e18 or number > 9.2e18) return false;
                break :blk .{ .i64 = @intFromFloat(number) };
            },
            .u64 => blk: {
                if (!std.math.isFinite(number) or number < 0 or number > 1.8e19) return false;
                break :blk .{ .u64 = @intFromFloat(number) };
            },
            .boolean => .{ .boolean = if (is_boolean != 0) boolean != 0 else number != 0 },
            .bytes => return false,
        };
        return self.queueCommand(.{ .set_field = .{
            .entity = entity.toBits(),
            .component = component_id,
            .field = field_meta.name,
            .value = value,
        } });
    }

    pub fn scriptPlaySound(self: *Runtime, sound: i32, volume: f64, loop: bool) void {
        if (sound != 0) return;
        loomis.audio.play(self.blip_sound, @floatCast(volume), loop);
    }

    pub fn scriptGet2DX(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        return if (self.scriptGet2D(bits, &x, &y)) x else std.math.nan(f64);
    }

    pub fn scriptGet2DY(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        return if (self.scriptGet2D(bits, &x, &y)) y else std.math.nan(f64);
    }

    pub fn scriptGet3DX(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGet3D(bits, &x, &y, &z)) x else std.math.nan(f64);
    }

    pub fn scriptGet3DY(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGet3D(bits, &x, &y, &z)) y else std.math.nan(f64);
    }

    pub fn scriptGet3DZ(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGet3D(bits, &x, &y, &z)) z else std.math.nan(f64);
    }

    pub fn keyEvent(self: *Runtime, code: u32, down: bool) void {
        if (!self.initialized) return;
        const input = (self.world.resourceMut(InputState) catch return) orelse return;
        switch (code) {
            'W', 'w' => input.move_forward = down,
            'S', 's' => input.move_back = down,
            'A', 'a' => input.move_left = down,
            'D', 'd' => input.move_right = down,
            37 => input.orbit_left = down,
            38 => input.orbit_up = down,
            39 => input.orbit_right = down,
            40 => input.orbit_down = down,
            'Q', 'q' => input.zoom_in = down,
            'E', 'e' => input.zoom_out = down,
            else => {},
        }
    }

    fn scriptSlotIndex(self: *Runtime, name: []const u8) ?usize {
        for (self.scripts[0..self.script_count], 0..) |slot, index| {
            if (std.mem.eql(u8, std.mem.sliceTo(&slot.name, 0), name)) return index;
        }
        return null;
    }

    fn configureContext(self: *Runtime, context: *luau.Context) void {
        luau.setBudget(context, self.script_check_budget, self.script_time_budget_seconds);
        luau.setMemoryBudget(context, self.script_memory_budget_bytes);
    }

    fn createScriptContext(self: *Runtime, name: []const u8, source: []const u8) ?*luau.Context {
        const host = scriptHost(self);
        var error_buffer: [512]u8 = @splat(0);
        const context = luau.create(&host, name, source, &error_buffer) orelse return null;
        self.configureContext(context);
        return context;
    }

    fn attachScript(self: *Runtime, entity: Entity, name: []const u8) void {
        const index = self.scriptSlotIndex(name) orelse return;
        self.world.set(entity, ScriptComponent{ .script_id = @intCast(index + 1) }) catch {};
    }

    fn instanceIndexForEntity(self: *Runtime, entity: Entity) ?usize {
        for (self.script_instances[0..self.script_instance_count], 0..) |instance, index| {
            if (instance.entity.eql(entity)) return index;
        }
        return null;
    }

    fn contextForEntity(self: *Runtime, entity: Entity) ?*luau.Context {
        const index = self.instanceIndexForEntity(entity) orelse return null;
        return self.script_instances[index].context;
    }

    fn removeInstanceAt(self: *Runtime, index: usize) void {
        if (index >= self.script_instance_count) return;
        luau.destroy(self.script_instances[index].context);
        self.script_instances[index] = self.script_instances[self.script_instance_count - 1];
        self.script_instance_count -= 1;
    }

    fn removeInstanceForEntity(self: *Runtime, entity: Entity) void {
        if (self.instanceIndexForEntity(entity)) |index| self.removeInstanceAt(index);
    }

    fn syncScripts(self: *Runtime) void {
        var index: usize = 0;
        while (index < self.script_instance_count) {
            if (!self.world.isAlive(self.script_instances[index].entity)) {
                self.removeInstanceAt(index);
            } else {
                index += 1;
            }
        }
        var query = self.world.query(.{ScriptComponent}, .{}) catch return;
        while (query.next()) |item| {
            const component = item.values[0];
            if (component.script_id == 0 or component.script_id > self.script_count) continue;
            if (self.instanceIndexForEntity(item.entity) != null) continue;
            if (self.script_instance_count >= self.script_instances.len) break;
            const definition = &self.scripts[component.script_id - 1];
            const context = self.createScriptContext(
                std.mem.sliceTo(&definition.name, 0),
                definition.source,
            ) orelse continue;
            self.script_instances[self.script_instance_count] = .{
                .entity = item.entity,
                .script_id = component.script_id,
                .context = context,
            };
            self.script_instance_count += 1;
            _ = luau.start(context, item.entity.toBits());
        }
    }

    fn updateScripts(self: *Runtime, dt: f32) void {
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            _ = luau.frame(instance.context, dt);
            _ = luau.update(instance.context, instance.entity.toBits(), dt);
        }
    }

    fn advanceScripts(self: *Runtime, dt: f32) void {
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            _ = luau.advance(instance.context, dt);
        }
    }

    fn flushScriptEvents(self: *Runtime) void {
        var remaining = if (self.world.resource(ScriptEvents.Queue)) |queue| queue.count else 0;
        while (remaining > 0) : (remaining -= 1) {
            const event = if (self.world.resourceMut(ScriptEvents.Queue) catch null) |queue|
                queue.pop()
            else
                break;
            const current = event orelse break;
            for (self.script_instances[0..self.script_instance_count]) |instance| {
                _ = luau.dispatchEvent(
                    instance.context,
                    current.nameSlice(),
                    @backingInt(current.kind),
                    current.number,
                    current.boolean,
                    current.textSlice(),
                );
            }
        }
    }

    fn reloadInstance(self: *Runtime, index: usize, name: []const u8, source: []const u8) bool {
        if (index >= self.script_instance_count) return false;
        const instance = self.script_instances[index];
        var error_buffer: [512]u8 = @splat(0);
        const result = luau.reload(instance.context, name, source, instance.entity.toBits(), &error_buffer);
        if (result < 0) return false;
        if (result == 0) _ = luau.start(instance.context, instance.entity.toBits());
        return true;
    }

    /// Reload a named script definition. Scripts with attached entities reload in place in each
    /// existing VM, letting `on_save_state`/`on_load_state` preserve Lua state; module-only
    /// definitions reload every live script instance so fresh `require` caches pick up the change.
    pub fn reloadScript(self: *Runtime, name: []const u8, source: []const u8) bool {
        if (source.len == 0) return false;
        const definition_index = self.scriptSlotIndex(name) orelse return false;
        var error_buffer: [512]u8 = @splat(0);
        if (!luau.validateSource(name, source, &error_buffer)) {
            if (comptime builtin.target.os.tag != .freestanding) {
                std.debug.print("[loomis luau] Luau reload failed: {s}\n", .{std.mem.sliceTo(&error_buffer, 0)});
            }
            return false;
        }
        const old_source = self.scripts[definition_index].source;
        const new_definition_source = std.heap.page_allocator.dupe(u8, source) catch return false;
        self.scripts[definition_index].source = new_definition_source;

        const script_id: u32 = @intCast(definition_index + 1);
        var target_indices: [script_instance_limit]usize = undefined;
        var target_count: usize = 0;
        for (self.script_instances[0..self.script_instance_count], 0..) |instance, index| {
            if (instance.script_id == script_id and target_count < target_indices.len) {
                target_indices[target_count] = index;
                target_count += 1;
            }
        }
        var succeeded: usize = 0;
        if (target_count > 0) {
            for (target_indices[0..target_count]) |index| {
                if (self.reloadInstance(index, name, source)) succeeded += 1;
            }
        } else {
            var all_ok = true;
            for (self.script_instances[0..self.script_instance_count], 0..) |instance, index| {
                const definition = &self.scripts[instance.script_id - 1];
                const definition_name = std.mem.sliceTo(&definition.name, 0);
                if (self.reloadInstance(index, definition_name, definition.source)) {
                    succeeded += 1;
                } else {
                    all_ok = false;
                }
            }
            if (!all_ok) succeeded = 0;
            if (self.script_instance_count == 0) succeeded = 1;
        }
        if (succeeded == 0) {
            self.scripts[definition_index].source = old_source;
            std.heap.page_allocator.free(new_definition_source);
            return false;
        }
        if (old_source.len > 0) std.heap.page_allocator.free(old_source);
        self.applyScriptCommands();
        return true;
    }

    pub fn scriptCount(self: *const Runtime) u32 {
        return @intCast(self.script_count);
    }

    pub fn scriptName(self: *const Runtime, index: u32) ?[]const u8 {
        if (index >= self.script_count) return null;
        return std.mem.sliceTo(&self.scripts[index].name, 0);
    }

    pub fn scriptSource(self: *const Runtime, name: []const u8) ?[]const u8 {
        for (self.scripts[0..self.script_count]) |slot| {
            if (std.mem.eql(u8, std.mem.sliceTo(&slot.name, 0), name)) return slot.source;
        }
        return null;
    }

    /// Configure per-entry runaway-loop guards for all script instances (and future contexts).
    pub fn setScriptBudget(self: *Runtime, check_budget: i32, time_budget_seconds: f64) void {
        self.script_check_budget = @max(check_budget, 0);
        self.script_time_budget_seconds = if (std.math.isFinite(time_budget_seconds) and time_budget_seconds > 0)
            time_budget_seconds
        else
            0;
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            luau.setBudget(instance.context, self.script_check_budget, self.script_time_budget_seconds);
        }
    }

    /// Configure the per-VM memory limit in bytes for all instances and future contexts.
    pub fn setScriptMemoryBudget(self: *Runtime, budget_bytes: f64) void {
        self.script_memory_budget_bytes = if (std.math.isFinite(budget_bytes) and budget_bytes > 0)
            budget_bytes
        else
            0;
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            luau.setMemoryBudget(instance.context, self.script_memory_budget_bytes);
        }
    }

    pub fn clearKeys(self: *Runtime) void {
        if (!self.initialized) return;
        if (self.world.resourceMut(InputState) catch null) |input| input.* = .{};
    }

    pub fn frame(self: *Runtime, delta_seconds: f32) void {
        if (!self.initialized) return;
        const dt = std.math.clamp(delta_seconds, 0.0, 0.05);
        if (self.world.resourceMut(TimeState) catch null) |time| {
            time.delta_seconds = dt;
            time.elapsed_seconds += dt;
        }
        self.syncScripts();
        self.advanceScripts(dt);
        self.schedule.run() catch return;
        self.updateScripts(dt);
        self.flushScriptEvents();
        self.applyScriptCommands();
        const view = self.world.resource(ViewState) orelse return;
        self.scene_renderer.renderCamera(&self.world, view.active_camera, view.width, view.height) catch return;
        const is_2d = view.active_camera.eql(self.camera2d);
        const base_title = if (is_2d)
            "LOOMIS SANDBOX / 2D TILE GAME"
        else
            "LOOMIS SANDBOX / 3D WALKABLE VIEW";
        var title_buffer: [80]u8 = undefined;
        const title = if (self.script_count > 0)
            std.fmt.bufPrint(&title_buffer, "{s} / LUAU", .{base_title}) catch base_title
        else
            base_title;
        const controls = if (is_2d)
            "WASD: MOVE  R: RESET  1/2: CAMERAS  SPACE: TOGGLE"
        else
            "ARROWS: ORBIT  Q/E: ZOOM  1/2: CAMERAS";
        const panel_height: f32 = if (is_2d) 108 else 84;
        self.ui.drawRect(view.width, view.height, 16, 14, 640, panel_height, .{ .r = 0.015, .g = 0.025, .b = 0.045, .a = 0.62 });
        self.ui.drawText(view.width, view.height, 28, 24, 2.0, title, .{ .r = 0.93, .g = 0.96, .b = 1.0, .a = 1.0 });
        self.ui.drawText(view.width, view.height, 28, 52, 2.0, controls, .{ .r = 0.60, .g = 0.72, .b = 0.86, .a = 1.0 });
        if (is_2d) {
            if (self.world.resource(GameState)) |game| {
                var status_buffer: [96]u8 = undefined;
                const status = if (game.won)
                    "ALL COLLECTED! PRESS R TO RESET"
                else
                    std.fmt.bufPrint(&status_buffer, "SCORE: {d} / {d}   COLLECT THE CYAN GEMS", .{ game.score, game.total }) catch "";
                self.ui.drawText(view.width, view.height, 28, 80, 2.0, status, .{ .r = 0.98, .g = 0.84, .b = 0.35, .a = 1.0 });
            }
        }
    }

    fn movePlayerBy(self: *Runtime, dx: f32, dy: f32) void {
        const grid = self.world.resource(TileGrid) orelse return;
        var query = self.world.query(.{ comp.Transform2D, Player2D }, .{}) catch return;
        while (query.next()) |item| {
            const player = item.values[1];
            const transform = (self.world.getMut(item.entity, comp.Transform2D) catch null) orelse continue;
            const next_x = transform.position[0] + dx;
            if (!cellBlocked(grid, next_x, transform.position[1], player.radius)) transform.position[0] = next_x;
            const next_y = transform.position[1] + dy;
            if (!cellBlocked(grid, transform.position[0], next_y, player.radius)) transform.position[1] = next_y;
            transform.rotation_radians = 0;
        }
    }

    fn orbitCameraBy(self: *Runtime, yaw_delta: f32, pitch_delta: f32, distance_delta: f32) void {
        var query = self.world.query(.{ comp.Camera3D, OrbitController }, .{}) catch return;
        while (query.next()) |item| {
            const orbit = (self.world.getMut(item.entity, OrbitController) catch null) orelse continue;
            const camera = (self.world.getMut(item.entity, comp.Camera3D) catch null) orelse continue;
            orbit.yaw += yaw_delta;
            orbit.pitch = std.math.clamp(orbit.pitch + pitch_delta, 0.08, 1.25);
            orbit.distance = std.math.clamp(orbit.distance + distance_delta, 4.0, 14.0);
            const horizontal = @cos(orbit.pitch) * orbit.distance;
            camera.target = orbit.target;
            camera.eye = .{
                orbit.target[0] + @sin(orbit.yaw) * horizontal,
                orbit.target[1] + @sin(orbit.pitch) * orbit.distance,
                orbit.target[2] + @cos(orbit.yaw) * horizontal,
            };
        }
    }

    fn selectCamera(self: *Runtime, camera: Entity) void {
        if (self.world.resourceMut(ViewState) catch null) |view| view.active_camera = camera;
    }
};

fn scriptInputAxis(userdata: ?*anyopaque, axis: i32) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    const input = self.world.resource(InputState) orelse return 0;
    return switch (axis) {
        0 => @as(f64, @floatFromInt(@intFromBool(input.move_right))) - @as(f64, @floatFromInt(@intFromBool(input.move_left))),
        1 => @as(f64, @floatFromInt(@intFromBool(input.move_forward))) - @as(f64, @floatFromInt(@intFromBool(input.move_back))),
        2 => @as(f64, @floatFromInt(@intFromBool(input.orbit_right))) - @as(f64, @floatFromInt(@intFromBool(input.orbit_left))),
        3 => @as(f64, @floatFromInt(@intFromBool(input.orbit_up))) - @as(f64, @floatFromInt(@intFromBool(input.orbit_down))),
        4 => @as(f64, @floatFromInt(@intFromBool(input.zoom_out))) - @as(f64, @floatFromInt(@intFromBool(input.zoom_in))),
        else => 0,
    };
}

fn scriptMovePlayer(userdata: ?*anyopaque, dx: f64, dy: f64) callconv(.c) void {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
    self.movePlayerBy(@floatCast(dx), @floatCast(dy));
}

fn scriptOrbitCamera(userdata: ?*anyopaque, yaw: f64, pitch: f64, zoom: f64) callconv(.c) void {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
    self.orbitCameraBy(@floatCast(yaw), @floatCast(pitch), @floatCast(zoom));
}

fn cbLog(userdata: ?*anyopaque, message: [*:0]const u8) callconv(.c) void {
    _ = userdata;
    if (comptime builtin.target.os.tag != .freestanding) {
        std.debug.print("[loomis luau] {s}\n", .{std.mem.sliceTo(message, 0)});
    }
}

fn cbLoadModule(userdata: ?*anyopaque, name: [*:0]const u8, buffer: ?[*]u8, capacity: c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return -1));
    const source = self.scriptSource(std.mem.sliceTo(name, 0)) orelse return -1;
    if (source.len > std.math.maxInt(c_int)) return -1;
    if (capacity <= 0 or buffer == null) return @intCast(source.len);
    if (capacity < source.len) return -1;
    @memcpy(buffer.?[0..source.len], source);
    return @intCast(source.len);
}

fn scriptHost(self: *Runtime) luau.Host {
    return .{
        .userdata = self,
        .log_message = cbLog,
        .input_axis = scriptInputAxis,
        .move_player = scriptMovePlayer,
        .orbit_camera = scriptOrbitCamera,
        .find_entity = cbFindEntity,
        .get_position2d = cbGetPosition2D,
        .set_position2d = cbSetPosition2D,
        .get_position3d = cbGetPosition3D,
        .set_position3d = cbSetPosition3D,
        .play_sound = cbPlaySound,
        .get_field = cbGetField,
        .set_field = cbSetField,
        .query_count = cbQueryCount,
        .query_entity = cbQueryEntity,
        .despawn = cbDespawn,
        .is_alive = cbIsAlive,
        .spawn = cbSpawn,
        .insert = cbInsert,
        .remove = cbRemove,
        .get_vector = cbGetVector,
        .set_vector = cbSetVector,
        .get_scale3d = cbGetScale3D,
        .set_scale3d = cbSetScale3D,
        .emit_event = cbEmitEvent,
        .load_module = cbLoadModule,
    };
}

fn cbFindEntity(userdata: ?*anyopaque, name: [*:0]const u8) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptFind(std.mem.sliceTo(name, 0));
}

fn cbGetPosition2D(userdata: ?*anyopaque, entity: f64, x: *f64, y: *f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptGet2D(entity, x, y));
}

fn cbSetPosition2D(userdata: ?*anyopaque, entity: f64, x: f64, y: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSet2D(entity, x, y));
}

fn cbGetPosition3D(userdata: ?*anyopaque, entity: f64, x: *f64, y: *f64, z: *f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptGet3D(entity, x, y, z));
}

fn cbSetPosition3D(userdata: ?*anyopaque, entity: f64, x: f64, y: f64, z: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSet3D(entity, x, y, z));
}

fn cbPlaySound(userdata: ?*anyopaque, sound: c_int, volume: f64, loop: c_int) callconv(.c) void {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
    self.scriptPlaySound(sound, volume, loop != 0);
}

fn cbGetField(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, number: *f64, boolean: *c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptGetField(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), number, boolean);
}

fn cbSetField(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, is_boolean: c_int, number: f64, boolean: c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSetField(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), is_boolean, number, boolean));
}

fn optionalCName(pointer: ?[*:0]const u8) ?[]const u8 {
    const valid = pointer orelse return null;
    return std.mem.sliceTo(valid, 0);
}

fn cbQueryCount(userdata: ?*anyopaque, c1: ?[*:0]const u8, c2: ?[*:0]const u8, c3: ?[*:0]const u8) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptQueryCount(optionalCName(c1), optionalCName(c2), optionalCName(c3));
}

fn cbQueryEntity(userdata: ?*anyopaque, c1: ?[*:0]const u8, c2: ?[*:0]const u8, c3: ?[*:0]const u8, index: c_int) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptQueryEntity(optionalCName(c1), optionalCName(c2), optionalCName(c3), index);
}

fn cbDespawn(userdata: ?*anyopaque, entity: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptDespawn(entity));
}

fn cbIsAlive(userdata: ?*anyopaque, entity: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptIsAlive(entity));
}

fn cbSpawn(userdata: ?*anyopaque) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptSpawn();
}

fn cbInsert(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptInsert(entity, std.mem.sliceTo(component, 0)));
}

fn cbRemove(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptRemove(entity, std.mem.sliceTo(component, 0)));
}

fn cbGetVector(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, values: [*]f64, max_values: c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptGetVector(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), values, max_values);
}

fn cbSetVector(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, values: [*]const f64, count: c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSetVector(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), values, count));
}

fn cbGetScale3D(userdata: ?*anyopaque, entity: f64, x: *f64, y: *f64, z: *f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptGetScale3D(entity, x, y, z));
}

fn cbSetScale3D(userdata: ?*anyopaque, entity: f64, x: f64, y: f64, z: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSetScale3D(entity, x, y, z));
}

fn cbEmitEvent(
    userdata: ?*anyopaque,
    name: [*:0]const u8,
    kind: c_int,
    number: f64,
    boolean: c_int,
    text: ?[*:0]const u8,
) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    const text_slice: []const u8 = if (text) |pointer| std.mem.sliceTo(pointer, 0) else "";
    return @intFromBool(self.scriptEmitEvent(std.mem.sliceTo(name, 0), kind, number, boolean != 0, text_slice));
}
