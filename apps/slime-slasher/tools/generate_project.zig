//! Deterministic project-asset generator for the Slime Slasher 2D example.
//!
//! Run from the repository root:
//!   zig run --dep loomis -Mroot=apps/slime-slasher/tools/generate_project.zig -Mloomis=src/loomis.zig
//!
//! It writes `assets/glade.tileset`, `assets/glade.tilemap`, and `scenes/slime_glade.scene`
//! into apps/slime-slasher/project. PNG assets, scripts, the manifest, and the scenario are
//! hand-authored/checked-in source files.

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
    id_prefix: u32 = 0x51A5E000,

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

    fn addWith(self: *NodeBuilder, parent: ?Id, name: []const u8, kind: scene_document.NodeKind, position: [3]f32, script: ?[]const u8, specs: []const CompSpec) !Id {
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

fn inLongGrass(x: i32, y: i32) bool {
    return (x >= 2 and x <= 7 and y >= 2 and y <= 5) or
        (x >= 20 and x <= 25 and y >= 2 and y <= 5) or
        (x >= 2 and x <= 7 and y >= 12 and y <= 15) or
        (x >= 20 and x <= 25 and y >= 12 and y <= 15);
}

fn inPlaza(x: i32, y: i32) bool {
    if (x < 10 or x > 17 or y < 6 or y > 11) return false;
    if ((x == 10 or x == 17) and (y == 6 or y == 11)) return false;
    return true;
}

fn inPath(x: i32, y: i32) bool {
    if (y == 8 or y == 9) return x >= 1 and x <= 26;
    if (x == 13 or x == 14) return y >= 1 and y <= 16;
    return false;
}

pub fn main(init: std.process.Init) !void {
    const backing = std.heap.page_allocator;
    var temp_arena_state = std.heap.ArenaAllocator.init(backing);
    defer temp_arena_state.deinit();
    const temp = temp_arena_state.allocator();
    const io = init.io;

    // ---- Tileset + layered tilemap (short grass, long grass, stone path) ----
    var tileset = try tile_assets.Tileset.init(temp, "tiles", 64, 32, 16, 16, 0, 0);
    defer tileset.deinit();
    const tileset_bytes = try tile_assets.encodeTileset(temp, &tileset);
    try writeFile(io, "apps/slime-slasher/project/assets/glade.tileset", tileset_bytes);

    const map_width: i32 = 28;
    const map_height: i32 = 18;
    var tilemap = try tile_assets.Tilemap.init(temp, "glade_tiles", @intCast(map_width), @intCast(map_height), 1.0);
    defer tilemap.deinit();
    const ground_layer = try tilemap.addPlainLayer("Ground");
    const detail_layer = try tilemap.addPlainLayer("Details");
    for (0..@as(usize, @intCast(map_height))) |uy| {
        for (0..@as(usize, @intCast(map_width))) |ux| {
            const x: i32 = @intCast(ux);
            const y: i32 = @intCast(uy);
            const cell = uy * @as(usize, @intCast(map_width)) + ux;
            const hash: u32 = @intCast((ux * 73 + uy * 131 + ux * uy * 17) % 11);
            const border = x == 0 or x == map_width - 1 or y == 0 or y == map_height - 1;
            var ground: u32 = 1; // short grass
            if (border or inPlaza(x, y) or inPath(x, y)) {
                ground = 4 + (hash % 3); // stone variants 4..6
            }
            _ = try tilemap.setSourceValue(ground_layer, cell, ground);
            if (ground == 1) {
                var detail: u32 = 0;
                if (inLongGrass(x, y)) {
                    detail = if (hash % 5 == 0) 3 else 2;
                } else if (hash == 3 and (ux + uy) % 3 == 0) {
                    detail = 7; // scattered flowers
                }
                if (detail != 0) _ = try tilemap.setSourceValue(detail_layer, cell, detail);
            }
        }
    }
    try tilemap.validateAgainstTileset(&tileset);
    const tilemap_bytes = try tile_assets.encodeTilemap(temp, &tilemap);
    try writeFile(io, "apps/slime-slasher/project/assets/glade.tilemap", tilemap_bytes);

    // ---- Scene ----
    var doc = scene_document.SceneDocument.init(backing);
    defer doc.deinit();
    try doc.setName("Slime Glade");
    var builder = NodeBuilder{ .allocator = temp, .arena = temp, .doc = &doc };

    const hero_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("hero")});
    const slime_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("slime")});
    const sword_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("sword")});

    // Camera 2D: centred on the map, showing a 16:10 slice of the glade.
    const camera_id = try builder.addWith(null, "Main Camera 2D", .camera2d, .{ 0, 0, 0 }, null, &.{
        .{ .name = "render.Camera2D", .overrides = &.{
            .{ .field = "center", .value = "14, 9" },
            .{ .field = "half_height", .value = "5.2" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "background", .value = "0.07, 0.12, 0.07, 1" },
        } },
    });
    _ = camera_id;

    // Tilemap nodes get their renderer component from the node kind; the editor/runtime
    // resolves the authored tilemap asset into render.TilemapRenderer when syncing play.
    const tilemap_id = try builder.add(null, "Glade Tilemap", .tilemap, .{ 0, 0, 0 }, null, &.{});
    try doc.setNodeTilemapAsset(tilemap_id, "glade_map");

    // 12 pooled slimes authored hidden; the script activates them wave by wave.
    for (0..12) |i| {
        const name = try std.fmt.allocPrint(temp, "Slime {d}", .{i});
        _ = try builder.addWith(null, name, .sprite, .{ 0, 0, 0 }, null, &.{
            .{ .name = "render.Sprite", .overrides = &.{
                .{ .field = "size", .value = "0.86, 0.86" },
                .{ .field = "uv", .value = "0, 0, 1, 1" },
                .{ .field = "color", .value = "1, 1, 1, 1" },
                .{ .field = "layer_mask", .value = "0" },
                .{ .field = "texture_asset", .value = slime_texture },
            } },
        });
    }

    // Player: the game script is attached here.
    const player_id = try builder.addWith(null, "Player", .sprite, .{ 14, 9, 0 }, "game", &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "0.95, 0.95" },
            .{ .field = "uv", .value = "0, 0, 1, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = hero_texture },
        } },
    });
    _ = player_id;

    _ = try builder.addWith(null, "Sword", .sprite, .{ 14, 9, 0 }, null, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "0.9, 0.9" },
            .{ .field = "uv", .value = "0, 0, 1, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "0" },
            .{ .field = "texture_asset", .value = sword_texture },
        } },
    });

    // ---- HUD ----
    const root_id = try builder.addWith(null, "HUD Root", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Root", .overrides = &.{.{ .field = "enabled", .value = "true" }} },
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "width", .value = "100%" },
            .{ .field = "height", .value = "100%" },
            .{ .field = "flex_direction", .value = "column" },
        } },
    });

    const panel_bg = "0.045, 0.065, 0.085, 0.72";
    const panel_border = "0.62, 0.78, 0.52, 0.70";

    // Health panel (top-left)
    const health_panel = try builder.addWith(root_id, "HUD Health Panel", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "16px" },
            .{ .field = "top", .value = "14px" },
            .{ .field = "padding", .value = "7, 12, 7, 12" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = panel_bg },
            .{ .field = "border", .value = panel_border },
            .{ .field = "border_width", .value = "1.5" },
            .{ .field = "corner_radius", .value = "8" },
        } },
    });
    _ = try builder.addWith(health_panel, "HUD Health", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "HP 5/5" },
            .{ .field = "pixel_size", .value = "20" },
            .{ .field = "color", .value = "0.94, 0.98, 0.90, 1" },
            .{ .field = "alignment", .value = "0" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    // Wave panel (below health)
    const wave_panel = try builder.addWith(root_id, "HUD Wave Panel", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "16px" },
            .{ .field = "top", .value = "64px" },
            .{ .field = "padding", .value = "6, 12, 6, 12" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = panel_bg },
            .{ .field = "border", .value = "0.42, 0.55, 0.62, 0.65" },
            .{ .field = "border_width", .value = "1" },
            .{ .field = "corner_radius", .value = "8" },
        } },
    });
    _ = try builder.addWith(wave_panel, "HUD Wave", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "WAVE 1/3" },
            .{ .field = "pixel_size", .value = "15" },
            .{ .field = "color", .value = "0.84, 0.93, 0.82, 1" },
            .{ .field = "alignment", .value = "0" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    // Score panel (top-right)
    const score_panel = try builder.addWith(root_id, "HUD Score Panel", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "right", .value = "16px" },
            .{ .field = "top", .value = "14px" },
            .{ .field = "padding", .value = "7, 12, 7, 12" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = panel_bg },
            .{ .field = "border", .value = panel_border },
            .{ .field = "border_width", .value = "1.5" },
            .{ .field = "corner_radius", .value = "8" },
        } },
    });
    _ = try builder.addWith(score_panel, "HUD Score", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "SCORE 0" },
            .{ .field = "pixel_size", .value = "20" },
            .{ .field = "color", .value = "1.0, 0.95, 0.72, 1" },
            .{ .field = "alignment", .value = "2" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    // Center-top message banner (shown for game over / victory).
    const message_panel = try builder.addWith(root_id, "HUD Message Panel", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "anchor", .value = "0.5, 0.12" },
            .{ .field = "padding", .value = "12, 20, 12, 20" },
            .{ .field = "visible", .value = "false" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.05, 0.06, 0.08, 0.88" },
            .{ .field = "border", .value = "0.95, 0.83, 0.45, 0.85" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "10" },
        } },
    });
    _ = try builder.addWith(message_panel, "HUD Message", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "" },
            .{ .field = "pixel_size", .value = "21" },
            .{ .field = "color", .value = "1.0, 0.94, 0.72, 1" },
            .{ .field = "alignment", .value = "1" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    // Touch joystick (bottom-left) and attack button (bottom-right): shared ui.Joystick /
    // ui.Button widgets from Animal Hospital's mobile controls, restyled for this game.
    _ = try builder.addWith(root_id, "Touch Joystick", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "24px" },
            .{ .field = "bottom", .value = "28px" },
            .{ .field = "width", .value = "120px" },
            .{ .field = "height", .value = "120px" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.04, 0.06, 0.09, 0.42" },
            .{ .field = "border", .value = "1, 1, 1, 0.42" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "60" },
        } },
        .{ .name = "ui.Joystick", .overrides = &.{
            .{ .field = "dead_zone", .value = "0.15" },
        } },
    });

    const attack_button = try builder.addWith(root_id, "Touch Attack", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "right", .value = "24px" },
            .{ .field = "bottom", .value = "36px" },
            .{ .field = "width", .value = "76px" },
            .{ .field = "height", .value = "76px" },
            .{ .field = "justify_content", .value = "center" },
            .{ .field = "align_items", .value = "center" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.22, 0.12, 0.10, 0.72" },
            .{ .field = "border", .value = "1.0, 0.86, 0.60, 0.85" },
            .{ .field = "border_width", .value = "2" },
            .{ .field = "corner_radius", .value = "38" },
        } },
        .{ .name = "ui.Button", .overrides = &.{} },
    });
    _ = try builder.addWith(attack_button, "Touch Attack Label", .group, .{ 0, 0, 0 }, null, &.{
        .{ .name = "ui.Layout", .overrides = &.{} },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "ATK" },
            .{ .field = "pixel_size", .value = "18" },
            .{ .field = "color", .value = "1.0, 0.94, 0.78, 1" },
            .{ .field = "alignment", .value = "1" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

    try doc.validate();
    const scene_bytes = try scene_document.encode(temp, &doc, &.{});
    try writeFile(io, "apps/slime-slasher/project/scenes/slime_glade.scene", scene_bytes);

    std.debug.print("generated glade.tileset ({d} bytes), glade.tilemap ({d} bytes), slime_glade.scene ({d} bytes)\n", .{
        tileset_bytes.len,
        tilemap_bytes.len,
        scene_bytes.len,
    });
}
