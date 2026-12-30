//! Deterministic generator for the Wickhaven vertical-slice game project.
//!
//! Run from the repository root:
//!   zig run --dep loomis -Mroot=apps/wickhaven/tools/generate_game_project.zig -Mloomis=src/loomis.zig
//!
//! Writes:
//!   apps/wickhaven/project/assets/maps/<slug>.tilemap  (12 room tilemaps, Ground + Foreground)
//!   apps/wickhaven/project/scenes/room_<slug>.scene    (12 room scenes with a Tilemap node)
//!   apps/wickhaven/project/scenes/game.scene           (persistent shell: camera, player, HUD, pools)
//!   apps/wickhaven/project/scripts/content/layouts.luau (generated solidity/layout grids)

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
    id_prefix: u32 = 0x51A0E000,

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

    fn addWithScript(self: *NodeBuilder, parent: ?Id, name: []const u8, kind: scene_document.NodeKind, position: [3]f32, script: ?[]const u8, specs: []const CompSpec) !Id {
        var comps: std.ArrayList(model.GeneratedComponent) = .empty;
        defer comps.deinit(self.arena);
        for (specs) |spec| {
            try comps.append(self.arena, try makeComponent(self.allocator, spec.name, spec.overrides));
        }
        return self.add(parent, name, kind, position, script, comps.items);
    }

    fn addWith(self: *NodeBuilder, parent: ?Id, name: []const u8, kind: scene_document.NodeKind, position: [3]f32, specs: []const CompSpec) !Id {
        return self.addWithScript(parent, name, kind, position, null, specs);
    }
};

fn writeFile(io: std.Io, path: []const u8, bytes: []const u8) !void {
    try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(path) orelse ".");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

const DoorDir = enum { north, south, east, west };

const Obstacle = struct {
    col: u8,
    row: u8,
    width: u8,
    height: u8,
    ch: u8,
};

const RoomSpec = struct {
    id: []const u8,
    slug: []const u8,
    doors: []const DoorDir,
    obstacles: []const Obstacle = &.{},
};

const rooms = [_]RoomSpec{
    .{ .id = "room.village", .slug = "village", .doors = &.{.east}, .obstacles = &.{
        .{ .col = 1, .row = 8, .width = 3, .height = 2, .ch = 'w' },
        .{ .col = 15, .row = 2, .width = 3, .height = 2, .ch = 't' },
        .{ .col = 2, .row = 2, .width = 1, .height = 1, .ch = 'p' },
    } },
    .{ .id = "room.cliff_path", .slug = "cliff_path", .doors = &.{ .west, .east }, .obstacles = &.{
        .{ .col = 7, .row = 1, .width = 3, .height = 2, .ch = 'w' },
        .{ .col = 13, .row = 8, .width = 2, .height = 2, .ch = 't' },
        .{ .col = 3, .row = 8, .width = 2, .height = 1, .ch = 'p' },
    } },
    .{ .id = "room.pine_hollow", .slug = "pine_hollow", .doors = &.{ .west, .north }, .obstacles = &.{
        .{ .col = 4, .row = 7, .width = 3, .height = 3, .ch = 't' },
        .{ .col = 14, .row = 7, .width = 3, .height = 3, .ch = 't' },
        .{ .col = 2, .row = 2, .width = 2, .height = 2, .ch = 't' },
        .{ .col = 16, .row = 2, .width = 2, .height = 2, .ch = 'w' },
    } },
    .{ .id = "room.lighthouse_approach", .slug = "lighthouse_approach", .doors = &.{ .south, .north }, .obstacles = &.{
        .{ .col = 2, .row = 4, .width = 2, .height = 4, .ch = 'w' },
        .{ .col = 16, .row = 4, .width = 2, .height = 4, .ch = 'w' },
        .{ .col = 5, .row = 2, .width = 2, .height = 2, .ch = 't' },
        .{ .col = 13, .row = 2, .width = 2, .height = 2, .ch = 't' },
    } },
    .{ .id = "room.lantern_entrance", .slug = "lantern_entrance", .doors = &.{ .south, .north }, .obstacles = &.{
        .{ .col = 2, .row = 4, .width = 2, .height = 4, .ch = 'w' },
        .{ .col = 16, .row = 4, .width = 2, .height = 4, .ch = 'w' },
        .{ .col = 4, .row = 2, .width = 1, .height = 1, .ch = 'p' },
        .{ .col = 15, .row = 2, .width = 1, .height = 1, .ch = 'p' },
    } },
    .{ .id = "room.lantern_hub", .slug = "lantern_hub", .doors = &.{ .south, .west, .east, .north }, .obstacles = &.{
        .{ .col = 2, .row = 1, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 16, .row = 1, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 2, .row = 9, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 16, .row = 9, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 7, .row = 8, .width = 1, .height = 1, .ch = 'p' },
        .{ .col = 12, .row = 8, .width = 1, .height = 1, .ch = 'p' },
    } },
    .{ .id = "room.lantern_combat_a", .slug = "lantern_combat_a", .doors = &.{ .east, .north }, .obstacles = &.{
        .{ .col = 3, .row = 2, .width = 2, .height = 2, .ch = 'p' },
        .{ .col = 4, .row = 8, .width = 3, .height = 2, .ch = 'w' },
        .{ .col = 14, .row = 8, .width = 2, .height = 2, .ch = 'p' },
    } },
    .{ .id = "room.lantern_key_room", .slug = "lantern_key_room", .doors = &.{.south}, .obstacles = &.{
        .{ .col = 2, .row = 3, .width = 2, .height = 2, .ch = 'p' },
        .{ .col = 16, .row = 3, .width = 2, .height = 2, .ch = 'p' },
        .{ .col = 9, .row = 1, .width = 2, .height = 1, .ch = 'w' },
    } },
    .{ .id = "room.lantern_combat_b", .slug = "lantern_combat_b", .doors = &.{.west}, .obstacles = &.{
        .{ .col = 3, .row = 2, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 15, .row = 2, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 8, .row = 2, .width = 1, .height = 1, .ch = 'p' },
        .{ .col = 11, .row = 2, .width = 1, .height = 1, .ch = 'p' },
    } },
    .{ .id = "room.lantern_item_room", .slug = "lantern_item_room", .doors = &.{ .south, .north }, .obstacles = &.{
        .{ .col = 3, .row = 3, .width = 2, .height = 2, .ch = 'p' },
        .{ .col = 15, .row = 3, .width = 2, .height = 2, .ch = 'p' },
        .{ .col = 5, .row = 6, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 13, .row = 6, .width = 2, .height = 2, .ch = 'w' },
    } },
    .{ .id = "room.lantern_boss", .slug = "lantern_boss", .doors = &.{ .south, .north }, .obstacles = &.{
        .{ .col = 1, .row = 1, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 17, .row = 1, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 1, .row = 9, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 17, .row = 9, .width = 2, .height = 2, .ch = 'w' },
    } },
    .{ .id = "room.lantern_ending", .slug = "lantern_ending", .doors = &.{.south}, .obstacles = &.{
        .{ .col = 2, .row = 2, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 16, .row = 2, .width = 2, .height = 2, .ch = 'w' },
        .{ .col = 9, .row = 4, .width = 2, .height = 1, .ch = 'p' },
    } },
};

const map_width: usize = 20;
const map_height: usize = 12;

fn hasDoor(spec: RoomSpec, dir: DoorDir) bool {
    for (spec.doors) |door| if (door == dir) return true;
    return false;
}

fn buildLayout(spec: RoomSpec) [map_height][map_width]u8 {
    var grid: [map_height][map_width]u8 = undefined;
    for (0..map_height) |row| {
        for (0..map_width) |col| {
            const border = row == 0 or row == map_height - 1 or col == 0 or col == map_width - 1;
            grid[row][col] = if (border) '#' else '.';
        }
    }
    // Central path cross keeps every doorway connected.
    for (0..map_width) |col| {
        grid[5][col] = '_';
        grid[6][col] = '_';
    }
    for (0..map_height) |row| {
        grid[row][9] = '_';
        grid[row][10] = '_';
    }
    // Keep floor away from walls for readability.
    for (1..map_height - 1) |row| {
        for (1..map_width - 1) |col| {
            if (grid[row][col] == '_' and (row < 3 or row > 8) and col != 9 and col != 10) grid[row][col] = '.';
            if (grid[row][col] == '_' and (col < 3 or col > 16) and row != 5 and row != 6) grid[row][col] = '.';
        }
    }
    // Carve doors and short interior approach paths.
    if (hasDoor(spec, .north)) {
        grid[0][9] = '_';
        grid[0][10] = '_';
        grid[1][9] = '_';
        grid[1][10] = '_';
        grid[2][9] = '_';
        grid[2][10] = '_';
        grid[3][9] = '_';
        grid[3][10] = '_';
    }
    if (hasDoor(spec, .south)) {
        grid[11][9] = '_';
        grid[11][10] = '_';
        grid[10][9] = '_';
        grid[10][10] = '_';
        grid[9][9] = '_';
        grid[9][10] = '_';
        grid[8][9] = '_';
        grid[8][10] = '_';
    }
    if (hasDoor(spec, .west)) {
        grid[5][0] = '_';
        grid[6][0] = '_';
        grid[5][1] = '_';
        grid[6][1] = '_';
        grid[5][2] = '_';
        grid[6][2] = '_';
        grid[5][3] = '_';
        grid[6][3] = '_';
    }
    if (hasDoor(spec, .east)) {
        grid[5][19] = '_';
        grid[6][19] = '_';
        grid[5][18] = '_';
        grid[6][18] = '_';
        grid[5][17] = '_';
        grid[6][17] = '_';
        grid[5][16] = '_';
        grid[6][16] = '_';
    }
    // Obstacles only replace plain grass cells, never carved paths or door openings.
    for (spec.obstacles) |obstacle| {
        for (0..obstacle.height) |dy| {
            for (0..obstacle.width) |dx| {
                const row = @as(usize, obstacle.row) + dy;
                const col = @as(usize, obstacle.col) + dx;
                if (row >= map_height or col >= map_width) continue;
                if (grid[row][col] == '.') grid[row][col] = obstacle.ch;
            }
        }
    }
    return grid;
}

fn tileForCell(ch: u8, col: usize, row: usize) u32 {
    return switch (ch) {
        '#' => 6,
        'w' => 5,
        'p' => 11,
        '_' => 3,
        '.' => if ((col * 37 + row * 61 + col * row * 13) % 3 == 0) 2 else 1,
        else => 1,
    };
}

fn addTileSprite(
    builder: *NodeBuilder,
    arena: std.mem.Allocator,
    name: []const u8,
    position: [3]f32,
    tile_index: u32,
    texture_id: []const u8,
) !void {
    const col = @as(f32, @floatFromInt(tile_index % 8));
    const row = @as(f32, @floatFromInt(tile_index / 8));
    const uv_text = try std.fmt.allocPrint(arena, "{d}, {d}, {d}, {d}", .{ col / 8.0, row / 2.0, (col + 1.0) / 8.0, (row + 1.0) / 2.0 });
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

fn addUiText(
    builder: *NodeBuilder,
    parent: ?Id,
    name: []const u8,
    text: []const u8,
    pixel_size: []const u8,
    color: []const u8,
    alignment: []const u8,
    wrap: []const u8,
) !Id {
    var comps = [_]model.GeneratedComponent{
        try makeComponent(builder.allocator, "ui.Layout", &.{}),
        try makeComponent(builder.allocator, "ui.Text", &.{
            .{ .field = "text", .value = text },
            .{ .field = "pixel_size", .value = pixel_size },
            .{ .field = "color", .value = color },
            .{ .field = "alignment", .value = alignment },
            .{ .field = "wrap", .value = wrap },
        }),
    };
    return builder.add(parent, name, .group, .{ 0, 0, 0 }, null, &comps);
}

fn writeGameShell(temp: std.mem.Allocator, io: std.Io) !void {
    const hero_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("hero")});
    const objects_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("objects")});
    var doc = scene_document.SceneDocument.init(std.heap.page_allocator);
    defer doc.deinit();
    try doc.setName("Wickhaven Game");
    var builder = NodeBuilder{ .allocator = temp, .arena = temp, .doc = &doc, .id_prefix = 0x51A00000 };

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
    _ = try builder.addWithScript(null, "Game Controller", .group, .{ 0, 0, 0 }, "game", &.{});

    // Player sprite (dedicated hero sheet; bottom-center feet anchor + Y-sort).
    _ = try builder.addWith(null, "Player", .sprite, .{ 3.0, 4.0, 0 }, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "1.0, 1.5" },
            .{ .field = "anchor", .value = "0.5, 0" },
            .{ .field = "y_sort", .value = "1" },
            .{ .field = "uv", .value = "0, 0, 0.25, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = hero_texture },
        } },
    });

    // Pooled object sprites assigned by the game controller (objects.png 8x2 16x16 tiles).
    var pool_index: u32 = 0;
    while (pool_index < 48) : (pool_index += 1) {
        const name = try std.fmt.allocPrint(temp, "Pool {d}", .{pool_index});
        const col = @as(f32, @floatFromInt(pool_index % 8));
        const row = @as(f32, @floatFromInt((pool_index % 16) / 8));
        _ = col;
        _ = row;
        _ = try builder.addWith(null, name, .sprite, .{ 0, 0, 0 }, &.{
            .{ .name = "render.Sprite", .overrides = &.{
                .{ .field = "size", .value = "1, 1" },
                .{ .field = "anchor", .value = "0.5, 0" },
                .{ .field = "y_sort", .value = "1" },
                .{ .field = "uv", .value = "0, 0, 0.125, 0.5" },
                .{ .field = "color", .value = "1, 1, 1, 1" },
                .{ .field = "layer_mask", .value = "0" },
                .{ .field = "texture_asset", .value = objects_texture },
            } },
        });
    }

    const hud_root = try builder.addWith(null, "HUD Root", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Root", .overrides = &.{.{ .field = "enabled", .value = "true" }} },
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "width", .value = "100%" },
            .{ .field = "height", .value = "100%" },
            .{ .field = "flex_direction", .value = "column" },
        } },
    });

    const stats_panel = try builder.addWith(hud_root, "HUD Stats Panel", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "12px" },
            .{ .field = "top", .value = "12px" },
            .{ .field = "padding", .value = "5, 10, 5, 10" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.04, 0.06, 0.09, 0.82" },
            .{ .field = "border", .value = "0.94, 0.64, 0.24, 0.85" },
            .{ .field = "border_width", .value = "1.5" },
            .{ .field = "corner_radius", .value = "6" },
        } },
    });
    _ = try addUiText(&builder, stats_panel, "HUD Stats", "HP 3/3  KEYS 0  FLARES 0/8", "13", "0.96, 0.90, 0.76, 1", "0", "false");

    const message_panel = try builder.addWith(hud_root, "HUD Message Panel", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "22px" },
            .{ .field = "right", .value = "22px" },
            .{ .field = "bottom", .value = "20px" },
            .{ .field = "padding", .value = "10, 14, 10, 14" },
            .{ .field = "visible", .value = "false" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.04, 0.06, 0.09, 0.92" },
            .{ .field = "border", .value = "0.75, 0.85, 0.82, 0.85" },
            .{ .field = "border_width", .value = "1.5" },
            .{ .field = "corner_radius", .value = "6" },
        } },
    });
    _ = try addUiText(&builder, message_panel, "HUD Message", "", "13", "0.96, 0.94, 0.85, 1", "0", "true");

    const title_panel = try builder.addWith(hud_root, "Title Panel", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "0px" },
            .{ .field = "top", .value = "0px" },
            .{ .field = "width", .value = "100%" },
            .{ .field = "height", .value = "100%" },
            .{ .field = "flex_direction", .value = "column" },
            .{ .field = "justify_content", .value = "1" },
            .{ .field = "align_items", .value = "1" },
            .{ .field = "gap", .value = "8" },
            .{ .field = "visible", .value = "true" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.05, 0.08, 0.12, 0.94" },
        } },
    });
    _ = try addUiText(&builder, title_panel, "Title Heading", "WICKHAVEN'S LAST LIGHT", "24", "1.0, 0.82, 0.40, 1", "1", "false");
    _ = try addUiText(&builder, title_panel, "Title Sub", "Recover the Everflame from the Sunken Lantern", "13", "0.75, 0.90, 0.85, 1", "1", "false");
    _ = try addUiText(&builder, title_panel, "Title Prompt", "[E] New Game    [Q] Continue", "14", "0.96, 0.90, 0.76, 1", "1", "false");
    _ = try addUiText(&builder, title_panel, "Title Save", "", "12", "0.75, 0.85, 0.82, 1", "1", "false");

    const pause_panel = try builder.addWith(hud_root, "Pause Panel", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "80px" },
            .{ .field = "right", .value = "80px" },
            .{ .field = "top", .value = "70px" },
            .{ .field = "padding", .value = "12, 16, 12, 16" },
            .{ .field = "visible", .value = "false" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.04, 0.06, 0.09, 0.95" },
            .{ .field = "border", .value = "0.94, 0.64, 0.24, 0.85" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "8" },
        } },
    });
    _ = try addUiText(&builder, pause_panel, "Pause Text", "PAUSED\n[E] Resume   [Q] Save", "14", "0.96, 0.90, 0.76, 1", "1", "true");

    const ending_panel = try builder.addWith(hud_root, "Ending Panel", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "0px" },
            .{ .field = "top", .value = "0px" },
            .{ .field = "width", .value = "100%" },
            .{ .field = "height", .value = "100%" },
            .{ .field = "padding", .value = "28, 34, 28, 34" },
            .{ .field = "flex_direction", .value = "column" },
            .{ .field = "justify_content", .value = "1" },
            .{ .field = "align_items", .value = "1" },
            .{ .field = "visible", .value = "false" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.05, 0.08, 0.12, 0.96" },
        } },
    });
    _ = try addUiText(&builder, ending_panel, "Ending Text", "", "15", "0.96, 0.90, 0.76, 1", "1", "true");

    const fade_panel = try builder.addWith(hud_root, "Fade Panel", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "0px" },
            .{ .field = "top", .value = "0px" },
            .{ .field = "width", .value = "100%" },
            .{ .field = "height", .value = "100%" },
            .{ .field = "visible", .value = "false" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.02, 0.03, 0.05, 0.85" },
        } },
    });
    _ = fade_panel;

    // Touch controls: shared ui.Joystick + four modal-safe ui.Button widgets.
    _ = try builder.addWith(hud_root, "Touch Joystick", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "18px" },
            .{ .field = "bottom", .value = "20px" },
            .{ .field = "width", .value = "108px" },
            .{ .field = "height", .value = "108px" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.04, 0.06, 0.09, 0.42" },
            .{ .field = "border", .value = "1, 1, 1, 0.42" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "54" },
        } },
        .{ .name = "ui.Joystick", .overrides = &.{.{ .field = "dead_zone", .value = "0.15" }} },
    });

    const touch_specs = [_]struct {
        name: []const u8,
        label: []const u8,
        right: []const u8,
        bottom: []const u8,
        width: []const u8,
        height: []const u8,
        bg: []const u8,
        border: []const u8,
        radius: []const u8,
    }{
        .{ .name = "Touch Use", .label = "USE", .right = "112px", .bottom = "86px", .width = "62px", .height = "52px", .bg = "0.16, 0.28, 0.24, 0.78", .border = "0.75, 0.95, 0.82, 0.9", .radius = "12" },
        .{ .name = "Touch Attack", .label = "ATK", .right = "26px", .bottom = "86px", .width = "76px", .height = "62px", .bg = "0.28, 0.16, 0.10, 0.78", .border = "1.0, 0.86, 0.60, 0.9", .radius = "16" },
        .{ .name = "Touch Item", .label = "ITEM", .right = "112px", .bottom = "22px", .width = "62px", .height = "52px", .bg = "0.28, 0.20, 0.12, 0.78", .border = "1.0, 0.86, 0.60, 0.9", .radius = "12" },
        .{ .name = "Touch Pause", .label = "MENU", .right = "26px", .bottom = "22px", .width = "76px", .height = "52px", .bg = "0.14, 0.16, 0.22, 0.78", .border = "0.80, 0.86, 0.95, 0.9", .radius = "12" },
    };
    for (touch_specs) |spec| {
        const button = try builder.addWith(hud_root, spec.name, .group, .{ 0, 0, 0 }, &.{
            .{ .name = "ui.Layout", .overrides = &.{
                .{ .field = "position", .value = "absolute" },
                .{ .field = "right", .value = spec.right },
                .{ .field = "bottom", .value = spec.bottom },
                .{ .field = "width", .value = spec.width },
                .{ .field = "height", .value = spec.height },
                .{ .field = "justify_content", .value = "1" },
                .{ .field = "align_items", .value = "1" },
            } },
            .{ .name = "ui.Style", .overrides = &.{
                .{ .field = "background", .value = spec.bg },
                .{ .field = "border", .value = spec.border },
                .{ .field = "border_width", .value = "1.5" },
                .{ .field = "corner_radius", .value = spec.radius },
            } },
            .{ .name = "ui.Button", .overrides = &.{} },
        });
        _ = try addUiText(&builder, button, try std.fmt.allocPrint(temp, "{s} Label", .{spec.name}), spec.label, "13", "1.0, 0.95, 0.82, 1", "1", "false");
    }

    try doc.validate();
    const bytes = try scene_document.encode(temp, &doc, &.{});
    try writeFile(io, "apps/wickhaven/project/scenes/game.scene", bytes);
}

pub fn main(init: std.process.Init) !void {
    const backing = std.heap.page_allocator;
    var temp_arena_state = std.heap.ArenaAllocator.init(backing);
    defer temp_arena_state.deinit();
    const temp = temp_arena_state.allocator();
    const io = init.io;

    var layouts_source: std.ArrayList(u8) = .empty;
    defer layouts_source.deinit(temp);
    try layouts_source.appendSlice(temp, "-- Generated by tools/generate_game_project.zig. Do not edit by hand.\nreturn {\n");

    for (rooms, 0..) |spec, room_index| {
        const grid = buildLayout(spec);

        var tileset = try tile_assets.Tileset.init(temp, "tiles_village", 128, 32, 16, 16, 0, 0);
        defer tileset.deinit();
        var tilemap = try tile_assets.Tilemap.init(temp, "pipeline_tiles", map_width, map_height, 1.0);
        defer tilemap.deinit();
        const ground = try tilemap.addPlainLayer("Ground");
        const foreground = try tilemap.addPlainLayer("Foreground");
        for (0..map_height) |row| {
            for (0..map_width) |col| {
                const tile_y = map_height - 1 - row;
                const cell = tile_y * map_width + col;
                const ch = grid[row][col];
                _ = try tilemap.setSourceValue(ground, cell, tileForCell(ch, col, row));
                _ = try tilemap.setSourceValue(foreground, cell, if (ch == 't') 12 else 0);
            }
        }
        try tilemap.validateAgainstTileset(&tileset);
        const map_bytes = try tile_assets.encodeTilemap(temp, &tilemap);
        const map_path = try std.fmt.allocPrint(temp, "apps/wickhaven/project/assets/maps/{s}.tilemap", .{spec.slug});
        try writeFile(io, map_path, map_bytes);

        // Room scene with one authored tilemap node; Foreground layer is bit 1.
        var doc = scene_document.SceneDocument.init(backing);
        defer doc.deinit();
        try doc.setName(try std.fmt.allocPrint(temp, "Room {s}", .{spec.slug}));
        var builder = NodeBuilder{ .allocator = temp, .arena = temp, .doc = &doc, .id_prefix = 0x51000000 + @as(u32, @intCast(room_index)) * 0x1000 };
        const map_asset_name = try std.fmt.allocPrint(temp, "map_{s}", .{spec.slug});
        const map_node = try builder.addWith(null, "Room Map", .tilemap, .{ 0, 0, 0 }, &.{
            .{ .name = "render.TilemapRenderer", .overrides = &.{
                .{ .field = "layer_mask", .value = "1" },
                .{ .field = "foreground_layer_mask", .value = "2" },
            } },
        });
        try doc.setNodeTilemapAsset(map_node, map_asset_name);
        try doc.validate();
        const scene_bytes = try scene_document.encode(temp, &doc, &.{});
        const scene_path = try std.fmt.allocPrint(temp, "apps/wickhaven/project/scenes/room_{s}.scene", .{spec.slug});
        try writeFile(io, scene_path, scene_bytes);

        // Generated layout table used by Luau collision/placement code.
        try layouts_source.appendSlice(temp, "\n  [\"");
        try layouts_source.appendSlice(temp, spec.id);
        try layouts_source.appendSlice(temp, "\"] = {\n    scene = \"");
        try layouts_source.appendSlice(temp, try std.fmt.allocPrint(temp, "scenes/room_{s}.scene", .{spec.slug}));
        try layouts_source.appendSlice(temp, "\",\n    map = \"");
        try layouts_source.appendSlice(temp, map_asset_name);
        try layouts_source.appendSlice(temp, "\",\n    rows = {\n");
        for (0..map_height) |row| {
            try layouts_source.appendSlice(temp, "      \"");
            try layouts_source.appendSlice(temp, &grid[row]);
            try layouts_source.appendSlice(temp, "\",\n");
        }
        try layouts_source.appendSlice(temp, "    },\n  },\n");
    }
    try layouts_source.appendSlice(temp, "}\n");
    try writeFile(io, "apps/wickhaven/project/scripts/content/layouts.luau", layouts_source.items);

    try writeGameShell(temp, io);
    std.debug.print("generated {d} room tilemaps/scenes, layouts.luau ({d} bytes), and game.scene\n", .{ rooms.len, layouts_source.items.len });
}
