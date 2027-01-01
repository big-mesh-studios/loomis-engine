//! Deterministic generator for the Wickhaven Phase 0 pixel-pipeline test room.
//!
//! Run from the repository root:
//!   zig run --dep loomis -Mroot=apps/wickhaven/tools/generate_pipeline_test.zig -Mloomis=src/loomis.zig
//!
//! It writes `assets/pipeline.tileset`, `assets/pipeline.tilemap`, and
//! `scenes/pipeline_test.scene` into apps/wickhaven/project. The source PNGs are the active
//! curated ArMM1998 atlases produced by `tools/curate_armm_assets.py`.

const std = @import("std");
const loomis = @import("loomis");

const Id = loomis.Id;
const scene_document = loomis.scene_document;
const tile_assets = loomis.tile_assets;
const component_schema = loomis.editor.component_schema;
const model = loomis.model;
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

const NodeBuilder = struct {
    allocator: std.mem.Allocator,
    arena: std.mem.Allocator,
    doc: *scene_document.SceneDocument,
    next_serial: u32 = 1,
    id_prefix: u32 = 0x51C0E000,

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
        components: []const model.GeneratedComponent,
    ) !Id {
        const id = self.nextId();
        try self.doc.addNode(.{
            .id = id,
            .parent = parent,
            .name = name,
            .kind = kind,
            .transform = .{ .position = position },
            .script = script,
            .components = components,
        });
        return id;
    }

    fn addWith(self: *NodeBuilder, parent: ?Id, name: []const u8, kind: scene_document.NodeKind, position: [3]f32, specs: []const CompSpec) !Id {
        return self.addWithScript(parent, name, kind, position, null, specs);
    }

    fn addWithScript(self: *NodeBuilder, parent: ?Id, name: []const u8, kind: scene_document.NodeKind, position: [3]f32, script: ?[]const u8, specs: []const CompSpec) !Id {
        var comps: std.ArrayList(model.GeneratedComponent) = .empty;
        defer comps.deinit(self.arena);
        for (specs) |spec| {
            try comps.append(self.arena, try makeComponent(self.allocator, spec.name, spec.overrides));
        }
        return self.add(parent, name, kind, position, script, comps.items);
    }
};

fn writeFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(path) orelse ".");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

fn formatUv(arena: std.mem.Allocator, left: f32, top: f32, right: f32, bottom: f32) ![]const u8 {
    return std.fmt.allocPrint(arena, "{d}, {d}, {d}, {d}", .{ left, top, right, bottom });
}

fn formatSize(arena: std.mem.Allocator, w: f32, h: f32) ![]const u8 {
    return std.fmt.allocPrint(arena, "{d}, {d}", .{ w, h });
}

fn addSprite(
    builder: *NodeBuilder,
    arena: std.mem.Allocator,
    name: []const u8,
    position: [3]f32,
    size: [2]f32,
    anchor: [2]f32,
    uv: [4]f32,
    texture_id: []const u8,
) !void {
    const size_text = try formatSize(arena, size[0], size[1]);
    const uv_text = try formatUv(arena, uv[0], uv[1], uv[2], uv[3]);
    const anchor_field = try std.fmt.allocPrint(arena, "{d}, {d}", .{ anchor[0], anchor[1] });
    _ = try builder.addWith(null, name, .sprite, position, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = size_text },
            .{ .field = "anchor", .value = anchor_field },
            .{ .field = "uv", .value = uv_text },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = texture_id },
        } },
    });
}

fn uvForTile(arena: std.mem.Allocator, columns: f32, rows: f32, index: u32) ![]const u8 {
    const col = @as(f32, @floatFromInt(index % 8));
    const row = @as(f32, @floatFromInt(index / 8));
    return formatUv(arena, col / columns, row / rows, (col + 1) / columns, (row + 1) / rows);
}

fn addTileSprite(
    builder: *NodeBuilder,
    arena: std.mem.Allocator,
    name: []const u8,
    position: [3]f32,
    tile_index: u32,
    texture_id: []const u8,
) !void {
    const uv_text = try uvForTile(arena, 16, 8, tile_index);
    _ = try builder.addWith(null, name, .sprite, position, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "1, 1" },
            .{ .field = "uv", .value = uv_text },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = texture_id },
        } },
    });
}

pub fn main(init: std.process.Init) !void {
    const backing = std.heap.page_allocator;
    var temp_arena_state = std.heap.ArenaAllocator.init(backing);
    defer temp_arena_state.deinit();
    const temp = temp_arena_state.allocator();
    const io = init.io;

    // ---- Tileset: tiles_village.png is 8x2 tiles of 16x16 (128x32) ----
    var tileset = try tile_assets.Tileset.init(temp, "tiles_village", 256, 128, 16, 16, 0, 0);
    defer tileset.deinit();
    for (21..31) |tile_id| try tileset.setTileFlags(@intCast(tile_id), tile_assets.tile_flag_solid | tile_assets.tile_flag_water);
    try tileset.setTileFlags(13, tile_assets.tile_flag_solid);
    try tileset.setTileFlags(14, tile_assets.tile_flag_solid);
    const tileset_bytes = try tile_assets.encodeTileset(temp, &tileset);
    try writeFile(io, "apps/wickhaven/project/assets/pipeline.tileset", tileset_bytes);

    const map_width: i32 = 20;
    const map_height: i32 = 12;
    var tilemap = try tile_assets.Tilemap.init(temp, "pipeline_tiles", @intCast(map_width), @intCast(map_height), 1.0);
    defer tilemap.deinit();
    const ground = try tilemap.addPlainLayer("Ground");
    const details = try tilemap.addPlainLayer("Details");
    for (0..@as(usize, @intCast(map_height))) |uy| {
        for (0..@as(usize, @intCast(map_width))) |ux| {
            const x: i32 = @intCast(ux);
            const y: i32 = @intCast(uy);
            const cell = uy * @as(usize, @intCast(map_width)) + ux;
            const hash: u32 = @intCast((ux * 37 + uy * 61 + ux * uy * 13) % 7);
            var tile: u32 = if (hash % 3 == 0) 2 else 1; // grass A/B
            // Stone path cross.
            if (y == 5 or y == 6 or x == 9 or x == 10) tile = 3;
            // Water pond upper-left.
            if (x >= 1 and x <= 4 and y >= 8 and y <= 10) tile = 5;
            // Brick block upper-right.
            if (x >= 15 and x <= 18 and y >= 8 and y <= 10) tile = 6;
            // Test cards: 2x2 checker/ruler swap bottom-left.
            if (x >= 1 and x <= 4 and y >= 1 and y <= 2) {
                tile = if (@mod(x + y, 2) == 0) 14 else 15;
            }
            // Door/cracked wall/pillar/canopy accents bottom-right.
            if (x == 16 and y == 2) tile = 9;
            if (x == 17 and y == 2) tile = 10;
            if (x == 18 and y == 2) tile = 11;
            if (x == 18 and y == 3) tile = 12;
            if (x == 1 and y == 4) tile = 13;
            _ = try tilemap.setSourceValue(ground, cell, tile);

            if (tile == 1 or tile == 2) {
                if (hash == 2 and (ux + uy) % 2 == 0) {
                    _ = try tilemap.setSourceValue(details, cell, 7); // flowers
                } else if (hash == 5) {
                    _ = try tilemap.setSourceValue(details, cell, 8); // pebbles
                }
            }
        }
    }
    try tilemap.validateAgainstTileset(&tileset);
    const tilemap_bytes = try tile_assets.encodeTilemap(temp, &tilemap);
    try writeFile(io, "apps/wickhaven/project/assets/pipeline.tilemap", tilemap_bytes);

    // ---- Scene ----
    var doc = scene_document.SceneDocument.init(backing);
    defer doc.deinit();
    try doc.setName("Wickhaven Pipeline Test");
    var builder = NodeBuilder{ .allocator = temp, .arena = temp, .doc = &doc };

    const hero_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("hero_base")});
    const objects_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("objects")});

    _ = try builder.addWith(null, "Main Camera 2D", .camera2d, .{ 0, 0, 0 }, &.{
        .{ .name = "render.Camera2D", .overrides = &.{
            .{ .field = "center", .value = "10, 6" },
            .{ .field = "half_height", .value = "6" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "background", .value = "0.07, 0.11, 0.17, 1" },
            .{ .field = "logical_width", .value = "320" },
            .{ .field = "logical_height", .value = "192" },
        } },
    });

    const tilemap_id = try builder.add(null, "Ground Tilemap", .tilemap, .{ 0, 0, 0 }, null, &.{});
    try doc.setNodeTilemapAsset(tilemap_id, "pipeline_map");

    // Four hero-sheet frames laid out with feet on y = 3. The bottom-center anchor (0.5, 0)
    // maps Transform2D.position directly to the feet point, so no half-height offset is needed.
    var frame_index: u32 = 0;
    while (frame_index < 4) : (frame_index += 1) {
        const uv_left = @as(f32, @floatFromInt(frame_index)) * 0.125;
        const name = try std.fmt.allocPrint(temp, "Hero Frame {d}", .{frame_index});
        const x = 4.0 + @as(f32, @floatFromInt(frame_index)) * 1.5;
        try addSprite(&builder, temp, name, .{ x, 3.0, 0 }, .{ 2.0, 2.0 }, .{ 0.5, 0.0 }, .{ uv_left, 0, uv_left + 0.125, 0.25 }, hero_texture);
    }
    // Feet marker at the first hero's foot anchor point (4, 3).
    try addTileSprite(&builder, temp, "Foot Marker", .{ 4, 3, 0 }, 10, objects_texture);

    // Object-sheet icons along the upper grass strip.
    const object_names = [_][]const u8{
        "Sign", "Chest Closed", "Chest Open", "Heart", "Key", "Signal Flare", "Steam Vent", "Everflame",
    };
    for (object_names, 0..) |label, index| {
        const name = try std.fmt.allocPrint(temp, "Object {s}", .{label});
        const x = 6.0 + @as(f32, @floatFromInt(index));
        try addTileSprite(&builder, temp, name, .{ x, 4.5, 0 }, @intCast(index), objects_texture);
    }

    try doc.validate();
    const scene_bytes = try scene_document.encode(temp, &doc, &.{});
    try writeFile(io, "apps/wickhaven/project/scenes/pipeline_test.scene", scene_bytes);

    try writeRoomTestScenes(temp, io, hero_texture);

    std.debug.print("generated pipeline.tileset ({d} bytes), pipeline.tilemap ({d} bytes), pipeline_test.scene ({d} bytes)\n", .{
        tileset_bytes.len,
        tilemap_bytes.len,
        scene_bytes.len,
    });
}

fn addSpawnMarker(builder: *NodeBuilder, arena: std.mem.Allocator, name: []const u8, position: [3]f32) !void {
    _ = arena;
    _ = try builder.addWith(null, name, .sprite, position, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "0.1, 0.1" },
            .{ .field = "anchor", .value = "0.5, 0.5" },
            .{ .field = "layer_mask", .value = "0" },
        } },
    });
}

fn writeRoomTestScenes(temp: std.mem.Allocator, io: std.Io, hero_texture: []const u8) !void {
    // Persistent root shell: camera, player, HUD status text, campaign/controller script.
    {
        var doc = scene_document.SceneDocument.init(std.heap.page_allocator);
        defer doc.deinit();
        try doc.setName("Room Test Shell");
        var builder = NodeBuilder{ .allocator = temp, .arena = temp, .doc = &doc, .id_prefix = 0x51C0F000 };
        _ = try builder.addWith(null, "Main Camera 2D", .camera2d, .{ 0, 0, 0 }, &.{
            .{ .name = "render.Camera2D", .overrides = &.{
                .{ .field = "center", .value = "10, 6" },
                .{ .field = "half_height", .value = "6" },
                .{ .field = "layer_mask", .value = "1" },
                .{ .field = "logical_width", .value = "320" },
                .{ .field = "logical_height", .value = "192" },
            } },
        });
        _ = try builder.addWithScript(null, "Room Controller", .group, .{ 0, 0, 0 }, "room_test", &.{});
        try addSprite(&builder, temp, "Player", .{ 1, 1, 0 }, .{ 2.0, 2.0 }, .{ 0.5, 0.0 }, .{ 0, 0, 0.125, 0.25 }, hero_texture);
        const hud_root = try builder.addWith(null, "HUD Root", .group, .{ 0, 0, 0 }, &.{
            .{ .name = "ui.Root", .overrides = &.{.{ .field = "enabled", .value = "true" }} },
            .{ .name = "ui.Layout", .overrides = &.{
                .{ .field = "width", .value = "100%" },
                .{ .field = "height", .value = "100%" },
            } },
        });
        _ = try builder.addWith(hud_root, "HUD Status", .group, .{ 0, 0, 0 }, &.{
            .{ .name = "ui.Layout", .overrides = &.{} },
            .{ .name = "ui.Text", .overrides = &.{
                .{ .field = "text", .value = "none" },
                .{ .field = "pixel_size", .value = "16" },
                .{ .field = "color", .value = "1, 1, 1, 1" },
                .{ .field = "alignment", .value = "0" },
                .{ .field = "wrap", .value = "false" },
            } },
        });
        try doc.validate();
        const bytes = try scene_document.encode(temp, &doc, &.{});
        try writeFile(io, "apps/wickhaven/project/scenes/room_shell.scene", bytes);
    }

    // Room A: entry/return spawn markers + a scripted probe entity.
    {
        var doc = scene_document.SceneDocument.init(std.heap.page_allocator);
        defer doc.deinit();
        try doc.setName("Room A");
        var builder = NodeBuilder{ .allocator = temp, .arena = temp, .doc = &doc, .id_prefix = 0x51C0F100 };
        _ = try builder.addWith(null, "Room A Marker", .group, .{ 0, 0, 0 }, &.{});
        try addSpawnMarker(&builder, temp, "Spawn start", .{ 2, 3, 0 });
        try addSpawnMarker(&builder, temp, "Spawn east", .{ 8, 3, 0 });
        _ = try builder.addWithScript(null, "Room A Probe", .group, .{ 0, 0, 0 }, "probe_a", &.{});
        try doc.validate();
        const bytes = try scene_document.encode(temp, &doc, &.{});
        try writeFile(io, "apps/wickhaven/project/scenes/room_a.scene", bytes);
    }

    // Room B: west spawn marker + a scripted probe entity.
    {
        var doc = scene_document.SceneDocument.init(std.heap.page_allocator);
        defer doc.deinit();
        try doc.setName("Room B");
        var builder = NodeBuilder{ .allocator = temp, .arena = temp, .doc = &doc, .id_prefix = 0x51C0F200 };
        _ = try builder.addWith(null, "Room B Marker", .group, .{ 0, 0, 0 }, &.{});
        try addSpawnMarker(&builder, temp, "Spawn west", .{ 5, 4, 0 });
        _ = try builder.addWithScript(null, "Room B Probe", .group, .{ 0, 0, 0 }, "probe_b", &.{});
        try doc.validate();
        const bytes = try scene_document.encode(temp, &doc, &.{});
        try writeFile(io, "apps/wickhaven/project/scenes/room_b.scene", bytes);
    }
}
