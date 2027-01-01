//! Deterministic project generator for the NES action-platformer slice.
//!
//! Run from the repository root:
//!   zig run --dep loomis -Mroot=apps/nes-platformer/tools/generate_project.zig -Mloomis=src/loomis.zig
//!
//! Curated PNGs and `.lanim` clips come from `tools/curate_assets.py`; scripts and the
//! manifest are hand-authored source files. This tool writes the tileset, layered tilemap,
//! prefab assets, and editor scene so the project stays reproducible while remaining fully
//! editable in the Loomis editor.

const std = @import("std");
const loomis = @import("loomis");

const Id = loomis.Id;
const scene_document = loomis.scene_document;
const tile_assets = loomis.tile_assets;
const component_schema = loomis.editor.component_schema;
const model = loomis.model;
const prefab = loomis.prefab;
const ui_texture = loomis.ui.texture;

const Override = struct {
    field: []const u8,
    value: []const u8,
};

const CompSpec = struct {
    name: []const u8,
    overrides: []const Override = &.{},
};

fn makeComponent(allocator: std.mem.Allocator, name: []const u8, overrides: []const Override) !model.GeneratedComponent {
    const index = component_schema.componentIndex(name) orelse return error.UnknownComponent;
    const spec = &component_schema.components[index];
    var comp = try component_schema.makeDefaultComponent(allocator, spec);
    const fields = try allocator.alloc(model.FieldValue, comp.fields.len);
    @memcpy(fields, comp.fields);
    for (overrides) |ov| {
        var found = false;
        for (spec.fields, 0..) |*field_spec, field_index| {
            if (!std.mem.eql(u8, field_spec.name, ov.field)) continue;
            const parsed = try component_schema.parseValue(allocator, field_spec, ov.value);
            fields[field_index].value = parsed.value;
            found = true;
            break;
        }
        if (!found) {
            std.debug.print("unknown field {s}.{s}\n", .{ name, ov.field });
            return error.UnknownField;
        }
    }
    comp.fields = fields;
    return comp;
}

fn writeFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(path) orelse ".");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

const PrefabRoots = struct {
    const player = Id.fromWords(0x4E455001, 1);
    const enemy = Id.fromWords(0x4E455002, 1);
    const shot = Id.fromWords(0x4E455003, 1);
    const spike = Id.fromWords(0x4E455004, 1);
    const pickup = Id.fromWords(0x4E455005, 1);
    const checkpoint = Id.fromWords(0x4E455006, 1);
    const goal = Id.fromWords(0x4E455007, 1);
};

fn writePrefab(
    io: std.Io,
    allocator: std.mem.Allocator,
    name: []const u8,
    root_id: Id,
    kind: scene_document.NodeKind,
    script: ?[]const u8,
    behaviors: []const scene_document.BehaviorAttachment,
    specs: []const CompSpec,
) !void {
    const path = try std.fmt.allocPrint(allocator, "prefabs/{s}.lprefab", .{name});
    var source = try prefab.Source.init(allocator, name, path);
    try source.document.setName(name);
    try source.document.addNode(.{
        .id = root_id,
        .name = name,
        .kind = kind,
        .script = script,
        .behaviors = behaviors,
        .components = &.{},
    });
    // Replace the empty component list with generated components parsed from the schema.
    var comps: std.ArrayList(model.GeneratedComponent) = .empty;
    for (specs) |spec| try comps.append(allocator, try makeComponent(allocator, spec.name, spec.overrides));
    source.document.findNode(root_id).?.components = try source.document.arena.allocator().dupe(model.GeneratedComponent, comps.items);
    const bytes = try prefab.encodeSource(allocator, &source, &.{});
    const full = try std.fmt.allocPrint(allocator, "apps/nes-platformer/project/{s}", .{path});
    try writeFile(io, full, bytes);
}

const NodeBuilder = struct {
    allocator: std.mem.Allocator,
    doc: *scene_document.SceneDocument,
    next_serial: u32 = 1,
    id_prefix: u32 = 0x4E455100,

    fn nextId(self: *NodeBuilder) Id {
        const id = Id.fromWords(self.id_prefix, self.next_serial);
        self.next_serial += 1;
        return id;
    }

    fn add(
        self: *NodeBuilder,
        parent: ?Id,
        name: []const u8,
        kind: scene_document.NodeKind,
        position: [3]f32,
        script: ?[]const u8,
        specs: []const CompSpec,
    ) !Id {
        const id = self.nextId();
        var comps: std.ArrayList(model.GeneratedComponent) = .empty;
        defer comps.deinit(self.allocator);
        for (specs) |spec| try comps.append(self.allocator, try makeComponent(self.allocator, spec.name, spec.overrides));
        try self.doc.addNode(.{
            .id = id,
            .parent = parent,
            .name = name,
            .kind = kind,
            .transform = .{ .position = position },
            .script = script,
            .components = comps.items,
        });
        return id;
    }

    fn addPrefabInstance(
        self: *NodeBuilder,
        name: []const u8,
        prefab_name: []const u8,
        position: [3]f32,
    ) !Id {
        const id = self.nextId();
        try self.doc.addNode(.{
            .id = id,
            .parent = null,
            .name = name,
            .kind = .prefab_instance,
            .prefab_asset = prefab_name,
            .transform = .{ .position = position },
        });
        try self.doc.prefabs.setAssetName(id, prefab_name);
        return id;
    }
};

fn blitRect(ground: []u32, width: u32, height: u32, x0: i32, y0: i32, x1: i32, y1: i32, tile: u32) void {
    var y = y0;
    while (y <= y1) : (y += 1) {
        if (y < 0 or y >= @as(i32, @intCast(height))) continue;
        var x = x0;
        while (x <= x1) : (x += 1) {
            if (x < 0 or x >= @as(i32, @intCast(width))) continue;
            const tx: usize = @intCast(x);
            const ty: usize = @intCast(y);
            // Deterministic surface/fill variation using the solid tech tiles 21..27.
            const top_surface = y == y1;
            const tile_id: u32 = if (top_surface)
                (switch (@mod(tx + ty, 4)) {
                    0 => 22,
                    1 => 23,
                    2 => 24,
                    else => 27,
                })
            else
                (switch (@mod(tx * 3 + ty * 5, 3)) {
                    0 => 27,
                    1 => 21,
                    else => 26,
                });
            ground[ty * width + tx] = if (tile == 0) tile_id else tile;
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const backing = std.heap.page_allocator;
    var arena_state = std.heap.ArenaAllocator.init(backing);
    defer arena_state.deinit();
    const temp = arena_state.allocator();
    const io = init.io;

    // ---- Tileset (96x80 = 6x5 16px tiles) ----
    var tileset = try tile_assets.Tileset.init(temp, "tiles", 96, 80, 16, 16, 0, 0);
    defer tileset.deinit();
    for (21..28) |tile_id| try tileset.setTileFlags(@intCast(tile_id), tile_assets.tile_flag_solid);
    try tileset.setTileFlags(16, tile_assets.tile_flag_one_way);
    try tileset.setTileFlags(28, tile_assets.tile_flag_hazard);
    const tileset_bytes = try tile_assets.encodeTileset(temp, &tileset);
    try writeFile(io, "apps/nes-platformer/project/assets/level1.tileset", tileset_bytes);

    // ---- Level 1 tilemap: 72x14 world tiles, Ground + Details plain layers ----
    const map_width: u32 = 72;
    const map_height: u32 = 14;
    var tilemap = try tile_assets.Tilemap.init(temp, "level1_tiles", map_width, map_height, 1.0);
    defer tilemap.deinit();
    const ground_layer = try tilemap.addPlainLayer("Ground");
    const detail_layer = try tilemap.addPlainLayer("Details");
    const ground = try temp.alloc(u32, @as(usize, map_width) * map_height);
    @memset(ground, 0);
    const details = try temp.alloc(u32, @as(usize, map_width) * map_height);
    @memset(details, 0);

    // Floor segments with pits between them (floor top surface at world y = 2).
    blitRect(ground, map_width, map_height, 0, 0, 17, 1, 0);
    blitRect(ground, map_width, map_height, 21, 0, 36, 1, 0);
    blitRect(ground, map_width, map_height, 40, 0, 71, 1, 0);
    // Left/right boundary walls.
    blitRect(ground, map_width, map_height, 0, 2, 0, 5, 0);
    blitRect(ground, map_width, map_height, 71, 2, 71, 5, 0);
    // Start-area one-tile step (top y=3) with a health pickup.
    blitRect(ground, map_width, map_height, 8, 2, 9, 2, 0);
    // One-way platform test ledge in the start area (tile 16, top y=4).
    for (4..7) |x| ground[3 * map_width + x] = 16;
    // Floating platform after the first pit (top y=4) with a patrolling enemy.
    blitRect(ground, map_width, map_height, 23, 3, 27, 3, 0);
    // Raised staircase/plateau after the second pit (step top y=4, plateau top y=5).
    blitRect(ground, map_width, map_height, 43, 2, 44, 3, 0);
    blitRect(ground, map_width, map_height, 45, 2, 50, 4, 0);

    // Details layer: background machinery/wires placed in empty cells above the ground.
    const deco_tiles = [_]u32{ 4, 5, 6, 7, 8, 9, 10, 11, 12 };
    var dx: u32 = 2;
    while (dx + 3 < map_width) : (dx += 7) {
        for (0..3) |i| {
            const x = dx + @as(u32, @intCast(i));
            if (x < map_width) details[10 * map_width + x] = deco_tiles[(dx / 7 + i) % deco_tiles.len];
        }
        if (dx + 4 < map_width) details[7 * map_width + (dx + 4)] = 11;
        if (dx + 8 < map_width) details[11 * map_width + (dx + 8)] = 12;
    }

    for (0..map_height) |y| {
        for (0..map_width) |x| {
            const idx = y * map_width + x;
            _ = try tilemap.setSourceValue(ground_layer, idx, ground[idx]);
            _ = try tilemap.setSourceValue(detail_layer, idx, details[idx]);
        }
    }
    try tilemap.validateAgainstTileset(&tileset);
    const tilemap_bytes = try tile_assets.encodeTilemap(temp, &tilemap);
    try writeFile(io, "apps/nes-platformer/project/assets/level1.tilemap", tilemap_bytes);

    // ---- Prefabs ----
    const player_tex = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("player")});
    const objects_tex = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("objects")});
    const tiles_tex = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("tiles")});
    const items_tex = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("items")});

    try writePrefab(io, temp, "player", PrefabRoots.player, .sprite, "player", &.{}, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "1.15, 1.15" },
            .{ .field = "anchor", .value = "0.5, 0.5" },
            .{ .field = "uv", .value = "0, 0, 1, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = player_tex },
        } },
        .{ .name = "gameplay.Character2D", .overrides = &.{
            .{ .field = "half_extents", .value = "0.28, 0.55" },
            .{ .field = "move_speed", .value = "5.2" },
            .{ .field = "acceleration", .value = "60" },
            .{ .field = "friction", .value = "70" },
            .{ .field = "gravity", .value = "26" },
            .{ .field = "max_fall_speed", .value = "18" },
            .{ .field = "jump_speed", .value = "11.5" },
            .{ .field = "one_way_platforms", .value = "true" },
            .{ .field = "collision_mask", .value = "65535" },
            .{ .field = "tilemap", .value = "level1_map" },
            .{ .field = "tile_size", .value = "1" },
        } },
        .{ .name = "gameplay.Health", .overrides = &.{
            .{ .field = "current", .value = "4" },
            .{ .field = "max", .value = "4" },
            .{ .field = "invulnerable_time", .value = "0.8" },
        } },
        .{ .name = "gameplay.Hurtbox2D", .overrides = &.{
            .{ .field = "half_extents", .value = "0.28, 0.55" },
            .{ .field = "center", .value = "0, 0" },
            .{ .field = "team", .value = "1" },
            .{ .field = "layer_mask", .value = "65535" },
        } },
    });

    const enemy_behaviors = [_]scene_document.BehaviorAttachment{.{ .name = "EnemyPatrol" }};
    try writePrefab(io, temp, "enemy_patrol", PrefabRoots.enemy, .sprite, null, &enemy_behaviors, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "0.95, 0.95" },
            .{ .field = "anchor", .value = "0.5, 0.5" },
            .{ .field = "uv", .value = "0, 0, 0.2, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = objects_tex },
        } },
        .{ .name = "gameplay.Health", .overrides = &.{
            .{ .field = "current", .value = "2" },
            .{ .field = "max", .value = "2" },
            .{ .field = "invulnerable_time", .value = "0.15" },
        } },
        .{ .name = "gameplay.Hurtbox2D", .overrides = &.{
            .{ .field = "half_extents", .value = "0.35, 0.35" },
            .{ .field = "center", .value = "0, 0" },
            .{ .field = "team", .value = "2" },
            .{ .field = "layer_mask", .value = "65535" },
        } },
        .{ .name = "gameplay.Hazard", .overrides = &.{
            .{ .field = "half_extents", .value = "0.38, 0.38" },
            .{ .field = "center", .value = "0, 0" },
            .{ .field = "damage", .value = "1" },
            .{ .field = "team", .value = "2" },
            .{ .field = "layer_mask", .value = "1" },
        } },
    });

    try writePrefab(io, temp, "player_shot", PrefabRoots.shot, .sprite, "player_shot", &.{}, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "0.80, 0.80" },
            .{ .field = "anchor", .value = "0.5, 0.5" },
            .{ .field = "uv", .value = "0.8, 0, 1, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = objects_tex },
        } },
        .{ .name = "gameplay.Hitbox2D", .overrides = &.{
            .{ .field = "half_extents", .value = "0.22, 0.16" },
            .{ .field = "center", .value = "0, 0" },
            .{ .field = "damage", .value = "1" },
            .{ .field = "team", .value = "1" },
            .{ .field = "layer_mask", .value = "1" },
        } },
    });

    try writePrefab(io, temp, "spike", PrefabRoots.spike, .sprite, null, &.{}, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "1, 1" },
            .{ .field = "anchor", .value = "0.5, 0.5" },
            .{ .field = "uv", .value = "0.5, 0.8, 0.666667, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = tiles_tex },
        } },
        .{ .name = "gameplay.Hazard", .overrides = &.{
            .{ .field = "half_extents", .value = "0.42, 0.22" },
            .{ .field = "center", .value = "0, -0.18" },
            .{ .field = "damage", .value = "2" },
            .{ .field = "team", .value = "0" },
            .{ .field = "layer_mask", .value = "1" },
        } },
    });

    try writePrefab(io, temp, "pickup_health", PrefabRoots.pickup, .sprite, null, &.{}, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "0.8, 0.8" },
            .{ .field = "anchor", .value = "0.5, 0.5" },
            .{ .field = "uv", .value = "0, 0, 0.166667, 0.25" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = items_tex },
        } },
        .{ .name = "gameplay.Pickup", .overrides = &.{
            .{ .field = "radius", .value = "0.55" },
            .{ .field = "center", .value = "0, 0" },
            .{ .field = "kind", .value = "health" },
            .{ .field = "amount", .value = "1" },
            .{ .field = "consume", .value = "true" },
        } },
    });

    try writePrefab(io, temp, "checkpoint", PrefabRoots.checkpoint, .sprite, null, &.{}, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "0.9, 0.9" },
            .{ .field = "anchor", .value = "0.5, 0.5" },
            .{ .field = "uv", .value = "0.6, 0, 0.8, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = objects_tex },
        } },
        .{ .name = "gameplay.Trigger", .overrides = &.{
            .{ .field = "half_extents", .value = "0.55, 0.8" },
            .{ .field = "center", .value = "0, 0.1" },
            .{ .field = "id", .value = "checkpoint" },
            .{ .field = "once", .value = "true" },
        } },
    });

    try writePrefab(io, temp, "goal", PrefabRoots.goal, .sprite, null, &.{}, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "1.1, 1.1" },
            .{ .field = "anchor", .value = "0.5, 0.5" },
            .{ .field = "uv", .value = "0.4, 0, 0.6, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = objects_tex },
        } },
        .{ .name = "gameplay.Trigger", .overrides = &.{
            .{ .field = "half_extents", .value = "0.55, 0.8" },
            .{ .field = "center", .value = "0, 0.1" },
            .{ .field = "id", .value = "goal" },
            .{ .field = "once", .value = "true" },
        } },
    });

    // ---- Scene ----
    var doc = scene_document.SceneDocument.init(backing);
    defer doc.deinit();
    try doc.setName("Blue Circuit - Stage 1");
    var builder = NodeBuilder{ .allocator = temp, .doc = &doc };

    _ = try builder.add(null, "Main Camera 2D", .camera2d, .{ 10, 7, 0 }, null, &.{
        .{ .name = "render.Camera2D", .overrides = &.{
            .{ .field = "center", .value = "10, 7" },
            .{ .field = "half_height", .value = "6" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "background", .value = "0.025, 0.045, 0.07, 1" },
            .{ .field = "logical_width", .value = "320" },
            .{ .field = "logical_height", .value = "192" },
        } },
        .{ .name = "gameplay.CameraFollow2D", .overrides = &.{
            .{ .field = "target", .value = "Player" },
            .{ .field = "smoothing", .value = "8" },
            .{ .field = "deadzone", .value = "1.5, 0.8" },
            .{ .field = "offset", .value = "0.7, 0.35" },
            .{ .field = "clamp_to_map", .value = "true" },
        } },
    });

    const map_node = try builder.add(null, "Level 1 Tilemap", .tilemap, .{ 0, 0, 0 }, null, &.{});
    try doc.setNodeTilemapAsset(map_node, "level1_map");

    _ = try builder.addPrefabInstance("Player", "player", .{ 3.0, 2.56, 0 });

    const enemy_specs = [_]struct { name: []const u8, x: f32, y: f32, range: f64, speed: f64, hp: f64 }{
        .{ .name = "Enemy 1", .x = 12.0, .y = 2.56, .range = 1.9, .speed = 1.5, .hp = 2 },
        .{ .name = "Enemy 2", .x = 25.0, .y = 4.56, .range = 1.5, .speed = 1.3, .hp = 2 },
        .{ .name = "Enemy 3", .x = 47.0, .y = 5.56, .range = 1.8, .speed = 1.8, .hp = 3 },
        .{ .name = "Enemy 4", .x = 58.5, .y = 2.56, .range = 1.6, .speed = 1.5, .hp = 2 },
        .{ .name = "Enemy 5", .x = 65.5, .y = 2.56, .range = 1.9, .speed = 1.7, .hp = 2 },
    };
    for (enemy_specs) |spec| {
        const enemy_id = try builder.addPrefabInstance(spec.name, "enemy_patrol", .{ spec.x, spec.y, 0 });
        try doc.prefabs.setBehaviorParamOverride(enemy_id, PrefabRoots.enemy, "EnemyPatrol", "range", .{ .f64 = spec.range });
        try doc.prefabs.setBehaviorParamOverride(enemy_id, PrefabRoots.enemy, "EnemyPatrol", "speed", .{ .f64 = spec.speed });
        try doc.prefabs.setBehaviorParamOverride(enemy_id, PrefabRoots.enemy, "EnemyPatrol", "hp", .{ .f64 = spec.hp });
    }

    for ([_]f32{ 30.5, 31.5, 54.5, 55.5 }) |sx| {
        const name = try std.fmt.allocPrint(temp, "Spikes {d}", .{@as(i32, @intFromFloat(sx * 10))});
        _ = try builder.addPrefabInstance(name, "spike", .{ sx, 2.5, 0 });
    }
    _ = try builder.addPrefabInstance("Health Pickup 1", "pickup_health", .{ 8.5, 3.55, 0 });
    _ = try builder.addPrefabInstance("Health Pickup 2", "pickup_health", .{ 48.5, 5.55, 0 });
    _ = try builder.addPrefabInstance("Checkpoint", "checkpoint", .{ 42.5, 2.56, 0 });
    _ = try builder.addPrefabInstance("Goal", "goal", .{ 69.5, 2.56, 0 });

    // Game controller (HUD/pickups/checkpoint/respawn/stage clear).
    const controller_id = try builder.add(null, "Game Controller", .group, .{ 0, 0, 0 }, "game", &.{});
    _ = controller_id;

    // ---- HUD ----
    const root_id = try builder.add(null, "HUD Root", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Root", .overrides = &.{.{ .field = "enabled", .value = "true" }} },
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "width", .value = "100%" },
            .{ .field = "height", .value = "100%" },
            .{ .field = "flex_direction", .value = "column" },
        } },
    });
    const panel_bg = "0.035, 0.06, 0.085, 0.78";
    const panel_border = "0.42, 0.82, 0.44, 0.75";

    const hp_panel = try builder.add(root_id, "HUD HP Panel", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "14px" },
            .{ .field = "top", .value = "12px" },
            .{ .field = "padding", .value = "6, 12, 6, 12" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = panel_bg },
            .{ .field = "border", .value = panel_border },
            .{ .field = "border_width", .value = "1.5" },
            .{ .field = "corner_radius", .value = "6" },
        } },
    });
    _ = try builder.add(hp_panel, "HUD HP", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "HP 4/4" },
            .{ .field = "pixel_size", .value = "20" },
            .{ .field = "color", .value = "0.88, 1.0, 0.80, 1" },
            .{ .field = "alignment", .value = "0" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    const score_panel = try builder.add(root_id, "HUD Score Panel", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "right", .value = "14px" },
            .{ .field = "top", .value = "12px" },
            .{ .field = "padding", .value = "6, 12, 6, 12" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = panel_bg },
            .{ .field = "border", .value = panel_border },
            .{ .field = "border_width", .value = "1.5" },
            .{ .field = "corner_radius", .value = "6" },
        } },
    });
    _ = try builder.add(score_panel, "HUD Score", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "SCORE 0" },
            .{ .field = "pixel_size", .value = "20" },
            .{ .field = "color", .value = "1.0, 0.95, 0.72, 1" },
            .{ .field = "alignment", .value = "2" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    _ = try builder.add(root_id, "HUD Hint", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "anchor", .value = "0.5, 0.02" },
            .{ .field = "padding", .value = "4, 10, 4, 10" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.03, 0.05, 0.07, 0.55" },
            .{ .field = "corner_radius", .value = "4" },
        } },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "A/D MOVE  SPACE JUMP  F SHOOT" },
            .{ .field = "pixel_size", .value = "13" },
            .{ .field = "color", .value = "0.72, 0.86, 0.92, 1" },
            .{ .field = "alignment", .value = "1" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    const message_panel = try builder.add(root_id, "HUD Message Panel", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "anchor", .value = "0.5, 0.30" },
            .{ .field = "padding", .value = "12, 22, 12, 22" },
            .{ .field = "visible", .value = "false" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.03, 0.055, 0.08, 0.90" },
            .{ .field = "border", .value = "0.95, 0.83, 0.45, 0.85" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "8" },
        } },
    });
    _ = try builder.add(message_panel, "HUD Message", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "" },
            .{ .field = "pixel_size", .value = "20" },
            .{ .field = "color", .value = "1.0, 0.94, 0.72, 1" },
            .{ .field = "alignment", .value = "1" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    // Touch controls: bottom-left analog joystick plus bottom-right Jump/Fire buttons.
    _ = try builder.add(root_id, "Touch Joystick", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "24px" },
            .{ .field = "bottom", .value = "26px" },
            .{ .field = "width", .value = "118px" },
            .{ .field = "height", .value = "118px" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.03, 0.07, 0.08, 0.45" },
            .{ .field = "border", .value = "0.42, 0.82, 0.44, 0.62" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "59" },
        } },
        .{ .name = "ui.Joystick", .overrides = &.{
            .{ .field = "dead_zone", .value = "0.15" },
        } },
    });

    const jump_button = try builder.add(root_id, "Touch Jump", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "right", .value = "108px" },
            .{ .field = "bottom", .value = "34px" },
            .{ .field = "width", .value = "74px" },
            .{ .field = "height", .value = "74px" },
            .{ .field = "justify_content", .value = "center" },
            .{ .field = "align_items", .value = "center" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.05, 0.18, 0.10, 0.72" },
            .{ .field = "border", .value = "0.42, 0.82, 0.44, 0.88" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "37" },
        } },
        .{ .name = "ui.Button", .overrides = &.{} },
    });
    _ = try builder.add(jump_button, "Touch Jump Label", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "JUMP" },
            .{ .field = "pixel_size", .value = "16" },
            .{ .field = "color", .value = "0.88, 1.0, 0.80, 1" },
            .{ .field = "alignment", .value = "1" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    const fire_button = try builder.add(root_id, "Touch Fire", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "right", .value = "22px" },
            .{ .field = "bottom", .value = "34px" },
            .{ .field = "width", .value = "74px" },
            .{ .field = "height", .value = "74px" },
            .{ .field = "justify_content", .value = "center" },
            .{ .field = "align_items", .value = "center" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.20, 0.10, 0.05, 0.72" },
            .{ .field = "border", .value = "1.0, 0.62, 0.32, 0.88" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "37" },
        } },
        .{ .name = "ui.Button", .overrides = &.{} },
    });
    _ = try builder.add(fire_button, "Touch Fire Label", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "FIRE" },
            .{ .field = "pixel_size", .value = "16" },
            .{ .field = "color", .value = "1.0, 0.95, 0.78, 1" },
            .{ .field = "alignment", .value = "1" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    try doc.validate();
    const scene_bytes = try scene_document.encode(temp, &doc, &.{});
    try writeFile(io, "apps/nes-platformer/project/scenes/level1.scene", scene_bytes);

    std.debug.print("generated level1.tileset ({d} bytes), level1.tilemap ({d} bytes), level1.scene ({d} bytes), 7 prefabs, touch controls\n", .{
        tileset_bytes.len,
        tilemap_bytes.len,
        scene_bytes.len,
    });
}
