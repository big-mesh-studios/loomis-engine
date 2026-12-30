//! Deterministic generator for the Wickhaven living-slice game project.
//!
//! Run from the repository root (after curating assets so tools/generated_tiles.zig exists):
//!   zig run --dep loomis -Mroot=apps/wickhaven/tools/generate_game_project.zig -Mloomis=src/loomis.zig
//!
//! Writes:
//!   apps/wickhaven/project/assets/tiles_village.tileset / tiles_dungeon.tileset
//!   apps/wickhaven/project/assets/maps/<slug>.tilemap      (12 enlarged maps, 3 layers)
//!   apps/wickhaven/project/scenes/room_<slug>.scene        (12 room scenes)
//!   apps/wickhaven/project/scenes/game.scene               (persistent shell)
//!   apps/wickhaven/project/scripts/content/layouts.luau    (generated grids/dims)
//!   apps/wickhaven/project/scripts/content/rooms.luau      (generated room content)

const std = @import("std");
const loomis = @import("loomis");
const tiles = @import("generated_tiles.zig");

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

fn hash2(x: usize, y: usize, seed: u32) u32 {
    var h: u32 = seed;
    h ^= @as(u32, @intCast(x)) *% 0x9E3779B1;
    h = (h << 13) | (h >> 19);
    h ^= @as(u32, @intCast(y)) *% 0x85EBCA6B;
    h ^= h >> 16;
    h *%= 0x7FEB352D;
    h ^= h >> 15;
    return h;
}

const Biome = enum { village, dungeon };

const Door = struct {
    dir: []const u8, // north/south/east/west
    to: []const u8,
    entry: []const u8,
    locked_key: bool = false,
    requires_flag: ?[]const u8 = null,
};

const Npc = struct { id: []const u8, x: f32, y: f32 };
const Sign = struct { id: []const u8, x: f32, y: f32 };
const EnemySpec = struct { kind: []const u8, x: f32, y: f32 };
const Chest = struct { id: []const u8, gives: []const u8, x: f32, y: f32 };
const Pickup = struct { id: []const u8, kind: []const u8, x: f32, y: f32, requires_flag: ?[]const u8 = null };
const SavePoint = struct { id: []const u8, x: f32, y: f32 };
const Rack = struct { id: []const u8, x: f32, y: f32 };
const Prop = struct { kind: []const u8, x: f32, y: f32 };
const Breakable = struct { id: []const u8, kind: []const u8, x: f32, y: f32, drop: []const u8 };
const Crack = struct { group: []const u8, flag: []const u8, tx: usize, ty: usize, x: f32, y: f32, hint: bool };
const Hazard = struct { id: []const u8, x: f32, y: f32 };
const Brazier = struct { id: []const u8, x: f32, y: f32, flag: []const u8 };
const SecretWall = struct { flag: []const u8, cells: []const [2]usize };
const BrazierReward = struct {
    lit_flags: []const []const u8,
    opens_flag: []const u8,
    banner: []const u8,
};

const RoomDef = struct {
    a: std.mem.Allocator,
    id: []const u8,
    slug: []const u8,
    name: []const u8,
    music: []const u8,
    biome: Biome,
    w: usize,
    h: usize,
    cells: []u8,
    ground: []u32,
    detail: []u32,
    fore: []u32,
    dark_ground: bool = false,
    seed: u32 = 1,
    spawn: ?[2]f32 = null,
    auto_save_flag: ?[]const u8 = null,
    ending: bool = false,
    crack_hint: bool = false,
    boss: ?[2]f32 = null,
    brazier_reward: ?BrazierReward = null,
    props: std.ArrayList(Prop) = .empty,
    breakables: std.ArrayList(Breakable) = .empty,
    cracks: std.ArrayList(Crack) = .empty,
    hazards: std.ArrayList(Hazard) = .empty,
    braziers: std.ArrayList(Brazier) = .empty,
    secret_walls: std.ArrayList(SecretWall) = .empty,
    breakable_seq: usize = 0,
    hazard_seq: usize = 0,
    brazier_seq: usize = 0,

    fn init(a: std.mem.Allocator, id: []const u8, slug: []const u8, name: []const u8, music: []const u8, biome: Biome, w: usize, h: usize, base: u8, seed: u32) !*RoomDef {
        const rd = try a.create(RoomDef);
        rd.* = .{
            .a = a,
            .id = id,
            .slug = slug,
            .name = name,
            .music = music,
            .biome = biome,
            .w = w,
            .h = h,
            .cells = try a.alloc(u8, w * h),
            .ground = try a.alloc(u32, w * h),
            .detail = try a.alloc(u32, w * h),
            .fore = try a.alloc(u32, w * h),
            .seed = seed,
        };
        @memset(rd.cells, base);
        @memset(rd.ground, 0);
        @memset(rd.detail, 0);
        @memset(rd.fore, 0);
        rd.fillBorder('#');
        return rd;
    }

    fn idx(self: *const RoomDef, tx: usize, ty: usize) usize {
        return ty * self.w + tx;
    }

    fn cell(self: *const RoomDef, tx: usize, ty: usize) u8 {
        if (tx >= self.w or ty >= self.h) return '#';
        return self.cells[self.idx(tx, ty)];
    }

    fn setCell(self: *RoomDef, tx: usize, ty: usize, ch: u8) void {
        if (tx >= self.w or ty >= self.h) return;
        self.cells[self.idx(tx, ty)] = ch;
    }

    fn fillBorder(self: *RoomDef, ch: u8) void {
        for (0..self.w) |x| {
            self.setCell(x, 0, ch);
            self.setCell(x, self.h - 1, ch);
        }
        for (0..self.h) |y| {
            self.setCell(0, y, ch);
            self.setCell(self.w - 1, y, ch);
        }
    }

    fn fillRect(self: *RoomDef, x0: usize, y0: usize, x1: usize, y1: usize, ch: u8) void {
        var y = y0;
        while (y <= y1) : (y += 1) {
            var x = x0;
            while (x <= x1) : (x += 1) self.setCell(x, y, ch);
        }
    }

    fn bandH(self: *RoomDef, r0: usize, r1: usize, x0: usize, x1: usize, ch: u8) void {
        self.fillRect(x0, r0, x1, r1, ch);
    }

    fn bandV(self: *RoomDef, c0: usize, c1: usize, r0: usize, r1: usize, ch: u8) void {
        self.fillRect(c0, r0, c1, r1, ch);
    }

    fn cy(self: *const RoomDef, ty: usize) f32 {
        return @as(f32, @floatFromInt(self.h - 1 - ty)) + 0.5;
    }

    fn by(self: *const RoomDef, ty: usize) f32 {
        return @as(f32, @floatFromInt(self.h - 1 - ty));
    }

    fn cx(self: *const RoomDef, tx: usize) f32 {
        _ = self;
        return @as(f32, @floatFromInt(tx)) + 0.5;
    }

    fn addProp(self: *RoomDef, kind: []const u8, x: f32, y: f32) !void {
        try self.props.append(self.a, .{ .kind = kind, .x = x, .y = y });
    }

    fn plantTree(self: *RoomDef, tx: usize, ty: usize, kind: []const u8) !bool {
        const ch = self.cell(tx, ty);
        if (ch != '.' and ch != ',') return false;
        for (0..3) |dy_i| {
            for (0..3) |dx_i| {
                const nx = @as(i32, @intCast(tx)) + @as(i32, @intCast(dx_i)) - 1;
                const ny = @as(i32, @intCast(ty)) + @as(i32, @intCast(dy_i)) - 1;
                if (nx < 0 or ny < 0 or nx >= @as(i32, @intCast(self.w)) or ny >= @as(i32, @intCast(self.h))) continue;
                const nch = self.cell(@intCast(nx), @intCast(ny));
                if (nch == '_' or nch == ':' or nch == 'h' or nch == 'w' or nch == 'x' or nch == 'o' or nch == 'b' or nch == 'v' or nch == 'c' or nch == 's' or nch == 'r' or nch == 't') return false;
            }
        }
        // Keep a one-tile buffer around the spawn/interactable markers by never planting on `_`/`:`.
        self.setCell(tx, ty, 't');
        try self.addProp(kind, self.cx(tx), self.by(ty) + 0.22);
        return true;
    }

    fn scatterTrees(self: *RoomDef, allow_grass: bool, allow_dark: bool, every: usize, kinds: []const []const u8) !void {
        if (kinds.len == 0) return;
        for (1..self.h - 1) |y| {
            for (1..self.w - 1) |x| {
                const ch = self.cell(x, y);
                if (allow_grass and ch == '.') {} else if (allow_dark and ch == ',') {} else continue;
                const hsh = hash2(x, y, self.seed * 31 + 7);
                if (hsh % every != 0) continue;
                const kind = kinds[hsh % kinds.len];
                _ = try self.plantTree(x, y, kind);
            }
        }
    }

    fn plantRock(self: *RoomDef, tx: usize, ty: usize, kind: []const u8) !void {
        const ch = self.cell(tx, ty);
        if (ch != '.' and ch != ',' and ch != 'h' and ch != 'x') return;
        self.setCell(tx, ty, 'r');
        try self.addProp(kind, self.cx(tx), self.by(ty) + 0.16);
    }

    fn solidProp(self: *RoomDef, tx: usize, ty: usize, kind: []const u8) !void {
        self.setCell(tx, ty, 'x');
        try self.addProp(kind, self.cx(tx), self.by(ty) + 0.08);
    }

    fn breakable(self: *RoomDef, tx: usize, ty: usize, kind: []const u8, drop: []const u8) !void {
        const ch = self.cell(tx, ty);
        if (ch != '.' and ch != ',' and ch != ':' and ch != '_' and ch != 'v') return;
        self.setCell(tx, ty, if (std.mem.eql(u8, kind, "bush")) 'b' else 'o');
        self.breakable_seq += 1;
        const id = try std.fmt.allocPrint(self.a, "break.{s}.{d}", .{ self.slug, self.breakable_seq });
        try self.breakables.append(self.a, .{ .id = id, .kind = kind, .x = self.cx(tx), .y = self.cy(ty), .drop = drop });
    }

    fn placeHouse(self: *RoomDef, x0: usize, y0: usize, kind: []const u8) !void {
        if (x0 + 3 >= self.w or y0 + 2 >= self.h) return;
        var y = y0;
        while (y <= y0 + 2) : (y += 1) {
            var x = x0;
            while (x <= x0 + 3) : (x += 1) self.setCell(x, y, 'h');
        }
        try self.addProp(kind, @as(f32, @floatFromInt(x0)) + 2.0, self.by(y0 + 2) + 0.04);
    }

    fn addBrazier(self: *RoomDef, tx: usize, ty: usize, with_flag: bool, force: bool) ![]const u8 {
        const ch = self.cell(tx, ty);
        if (!force and ch != '.' and ch != ',' and ch != ':' and ch != '_') return "";
        if (force) self.setCell(tx, ty, '.');
        self.brazier_seq += 1;
        const id = try std.fmt.allocPrint(self.a, "brazier.{s}.{d}", .{ self.slug, self.brazier_seq });
        const flag = if (with_flag) try std.fmt.allocPrint(self.a, "flag.{s}", .{id}) else "";
        try self.braziers.append(self.a, .{ .id = id, .x = self.cx(tx), .y = self.cy(ty), .flag = flag });
        return id;
    }

    fn addCrack(self: *RoomDef, tx: usize, ty: usize, group: []const u8, flag: []const u8, hint: bool) !void {
        self.setCell(tx, ty, 'c');
        try self.cracks.append(self.a, .{
            .group = group,
            .flag = flag,
            .tx = tx,
            .ty = ty,
            .x = self.cx(tx),
            .y = self.cy(ty),
            .hint = hint,
        });
    }

    fn addSecretWall(self: *RoomDef, tx: usize, ty: usize, flag: []const u8) !void {
        self.setCell(tx, ty, 's');
        _ = flag;
    }

    fn openDoors(self: *RoomDef, doors: []const Door) void {
        const mx = self.w / 2;
        const my = self.h / 2;
        for (doors) |door| {
            if (std.mem.eql(u8, door.dir, "north")) {
                self.setCell(mx - 1, 0, '_');
                self.setCell(mx, 0, '_');
                self.bandV(mx - 1, mx, 0, 4, '_');
            } else if (std.mem.eql(u8, door.dir, "south")) {
                self.setCell(mx - 1, self.h - 1, '_');
                self.setCell(mx, self.h - 1, '_');
                self.bandV(mx - 1, mx, self.h - 5, self.h - 1, '_');
            } else if (std.mem.eql(u8, door.dir, "west")) {
                self.setCell(0, my - 1, '_');
                self.setCell(0, my, '_');
                self.bandH(my - 1, my, 0, 4, '_');
            } else if (std.mem.eql(u8, door.dir, "east")) {
                self.setCell(self.w - 1, my - 1, '_');
                self.setCell(self.w - 1, my, '_');
                self.bandH(my - 1, my, self.w - 5, self.w - 1, '_');
            }
        }
    }

    fn baseGroundTile(self: *const RoomDef, ch: u8, x: usize, y: usize) u32 {
        const hsh = hash2(x, y, self.seed * 17 + 3);
        if (self.biome == .village) {
            return switch (ch) {
                '#', 'c', 's' => if (hsh % 3 == 0) tiles.village.dirt_dark_a else tiles.village.dirt_dark,
                'w' => tiles.village.w_fill,
                'h', 't', 'r', 'x', 'b', 'o' => if (self.dark_ground) (if (hsh % 3 == 0) tiles.village.grass_dark_a else tiles.village.grass_dark) else (if (hsh % 5 == 0) tiles.village.grass_a else if (hsh % 7 == 0) tiles.village.grass_b else tiles.village.grass),
                ',' => if (hsh % 4 == 0) tiles.village.grass_dark_a else if (hsh % 5 == 0) tiles.village.grass_dark_b else tiles.village.grass_dark,
                '.' => if (self.dark_ground) (if (hsh % 3 == 0) tiles.village.grass_dark_a else tiles.village.grass_dark) else (if (hsh % 6 == 0) tiles.village.grass_a else if (hsh % 9 == 0) tiles.village.grass_b else if (hsh % 13 == 0) tiles.village.grass_c else if (hsh % 17 == 0) tiles.village.grass_d else tiles.village.grass),
                '_' => if (hsh % 4 == 0) tiles.village.dirt_b else if (hsh % 7 == 0) tiles.village.dirt_a else if (hsh % 11 == 0) tiles.village.dirt_c else tiles.village.dirt,
                ':' => if (hsh % 3 == 0) tiles.village.plaza_a else if (hsh % 5 == 0) tiles.village.plaza_b else tiles.village.plaza,
                'v' => tiles.village.dirt_dark,
                else => tiles.village.grass,
            };
        }
        return switch (ch) {
            '#', 'c', 's' => if (hsh % 3 == 0) tiles.dungeon.brick_a else if (hsh % 5 == 0) tiles.dungeon.brick_dark else tiles.dungeon.brick,
            'w' => tiles.dungeon.w_fill,
            'v' => tiles.dungeon.vent,
            'h', 't', 'r', 'x', 'b', 'o' => if (hsh % 4 == 0) tiles.dungeon.floor_a else tiles.dungeon.floor,
            ',' => if (hsh % 3 == 0) tiles.dungeon.floor_moss else if (hsh % 4 == 0) tiles.dungeon.floor_dark else tiles.dungeon.floor_b,
            // All base-floor variants alias the same seamless slate stone; paths/plazas
            // use the warm seamless stone so routes stay continuous with no hash holes.
            '.' => tiles.dungeon.floor,
            '_' => tiles.dungeon.floor_light,
            ':' => tiles.dungeon.floor_light,
            else => tiles.dungeon.floor,
        };
    }

    fn renderTiles(self: *RoomDef) void {
        const w = self.w;
        const h = self.h;
        for (0..h) |y| {
            for (0..w) |x| {
                const i = self.idx(x, y);
                const ch = self.cells[i];
                var g: u32 = 0;
                if (ch == 'w') {
                    const up_water = y > 0 and self.cells[self.idx(x, y - 1)] == 'w';
                    const down_water = y + 1 < h and self.cells[self.idx(x, y + 1)] == 'w';
                    const left_water = x > 0 and self.cells[self.idx(x - 1, y)] == 'w';
                    const right_water = x + 1 < w and self.cells[self.idx(x + 1, y)] == 'w';
                    const top = !up_water;
                    const bottom = !down_water;
                    const left = !left_water;
                    const right = !right_water;
                    if (self.biome == .village) {
                        if (top and left) g = tiles.village.w_tl else if (top and right) g = tiles.village.w_tr else if (bottom and left) g = tiles.village.w_bl else if (bottom and right) g = tiles.village.w_br else if (top) g = tiles.village.w_t else if (bottom) g = tiles.village.w_b else if (left) g = tiles.village.w_l else if (right) g = tiles.village.w_r else g = if (hash2(x, y, self.seed) % 3 == 0) tiles.village.w_fill_b else tiles.village.w_fill;
                    } else {
                        if (top and left) g = tiles.dungeon.w_tl else if (top and right) g = tiles.dungeon.w_tr else if (bottom and left) g = tiles.dungeon.w_bl else if (bottom and right) g = tiles.dungeon.w_br else if (top) g = tiles.dungeon.w_t else if (bottom) g = tiles.dungeon.w_b else if (left) g = tiles.dungeon.w_l else if (right) g = tiles.dungeon.w_r else g = if (hash2(x, y, self.seed) % 3 == 0) tiles.dungeon.w_fill_b else tiles.dungeon.w_fill;
                    }
                } else {
                    g = self.baseGroundTile(ch, x, y);
                }
                self.ground[i] = g;

                // Detail overlay scatter (kept sparse so terrain reads cleanly).
                const dh = hash2(x, y, self.seed * 13 + 5) % 100;
                if (self.biome == .village) {
                    if (ch == '.' and dh < 9) {
                        const choices = [_]u32{ tiles.village.green_tuft, tiles.village.green_sprout, tiles.village.green_fern, tiles.village.green_grass, tiles.village.green_leaf };
                        self.detail[i] = choices[dh % choices.len];
                    } else if (ch == ',' and dh < 11) {
                        const choices = [_]u32{ tiles.village.green_fern, tiles.village.green_tuft, tiles.village.green_bush, tiles.village.green_sprout_b };
                        self.detail[i] = choices[dh % choices.len];
                    } else if (ch == '_' and dh < 8) {
                        const choices = [_]u32{ tiles.village.dirt_twig, tiles.village.dirt_leaves, tiles.village.dirt_pebbles, tiles.village.dirt_pebble_a, tiles.village.dirt_twig_a };
                        self.detail[i] = choices[dh % choices.len];
                    } else if (ch == ':' and dh < 5) {
                        self.detail[i] = if (dh % 2 == 0) tiles.village.dirt_pebbles else tiles.village.dirt_twig_b;
                    }
                } else {
                    if ((ch == '.' or ch == '_') and dh < 7) {
                        const choices = [_]u32{ tiles.dungeon.dirt_pebbles, tiles.dungeon.dirt_leaves, tiles.dungeon.green_tuft, tiles.dungeon.green_sprout, tiles.dungeon.green_fern };
                        self.detail[i] = choices[dh % choices.len];
                    }
                }

                // Foreground wall tops for dungeon walls.
                if (self.biome == .dungeon and (ch == '#' or ch == 'c' or ch == 's')) {
                    const north_wall = y > 0 and (self.cells[self.idx(x, y - 1)] == '#' or self.cells[self.idx(x, y - 1)] == 'c' or self.cells[self.idx(x, y - 1)] == 's');
                    if (!north_wall) self.fore[i] = tiles.dungeon.brick_top;
                }
            }
        }
        // Village foreground canopy overhang along the top forest border.
        if (self.biome == .village) {
            const mx = self.w / 2;
            var x: usize = 2;
            while (x + 1 < self.w - 2) : (x += 5) {
                if (x + 4 >= mx and x <= mx + 4) continue;
                if (self.cell(x, 0) == '#' and self.cell(x + 1, 0) == '#') {
                    self.fore[self.idx(x, 0)] = tiles.village.canopy_0_0;
                    self.fore[self.idx(x + 1, 0)] = tiles.village.canopy_1_0;
                    if (self.h > 1) {
                        self.fore[self.idx(x, 1)] = tiles.village.canopy_0_1;
                        self.fore[self.idx(x + 1, 1)] = tiles.village.canopy_1_1;
                    }
                }
            }
        }
    }
};

const RoomBundle = struct {
    def: *RoomDef,
    doors: []const Door,
    npcs: []const Npc = &.{},
    signs: []const Sign = &.{},
    enemies: []const EnemySpec = &.{},
    chests: []const Chest = &.{},
    pickups: []const Pickup = &.{},
    save_points: []const SavePoint = &.{},
    racks: []const Rack = &.{},
};

fn enemyAt(rd: *RoomDef, kind: []const u8, tx: usize, ty: usize) EnemySpec {
    return .{ .kind = kind, .x = rd.cx(tx), .y = rd.cy(ty) };
}
fn npcAt(rd: *RoomDef, id: []const u8, tx: usize, ty: usize) Npc {
    return .{ .id = id, .x = rd.cx(tx), .y = rd.cy(ty) };
}
fn signAt(rd: *RoomDef, id: []const u8, tx: usize, ty: usize) Sign {
    return .{ .id = id, .x = rd.cx(tx), .y = rd.cy(ty) };
}
fn pickupAt(rd: *RoomDef, id: []const u8, kind: []const u8, tx: usize, ty: usize) Pickup {
    return .{ .id = id, .kind = kind, .x = rd.cx(tx), .y = rd.cy(ty) };
}
fn chestAt(rd: *RoomDef, id: []const u8, gives: []const u8, tx: usize, ty: usize) Chest {
    return .{ .id = id, .gives = gives, .x = rd.cx(tx), .y = rd.cy(ty) };
}

const village_trees = [_][]const u8{ "tree_green", "tree_green2", "tree_leafy", "tree_green" };
const forest_trees = [_][]const u8{ "tree_dark", "tree_dark2", "tree_dead", "tree_big", "tree_dark" };

fn buildVillage(a: std.mem.Allocator, io: std.Io) !RoomBundle {
    _ = io;
    const rd = try RoomDef.init(a, "room.village", "village", "Wickhaven", "village", .village, 44, 26, '.', 101);
    // plaza and paths
    rd.fillRect(10, 11, 20, 18, ':');
    rd.bandH(11, 13, 4, 42, '_');
    rd.bandV(10, 12, 14, 25, '_');
    // cluster of dark grass + pond in the south-east
    rd.fillRect(28, 16, 40, 24, ',');
    rd.fillRect(31, 19, 37, 23, 'w');
    // small ornamental pond north-west
    rd.fillRect(4, 3, 6, 5, 'w');
    // houses around the plaza
    try rd.placeHouse(11, 8, "house_orange");
    try rd.placeHouse(16, 7, "house_beige");
    try rd.placeHouse(22, 15, "house_shop");
    try rd.placeHouse(5, 15, "house_red");
    try rd.placeHouse(27, 6, "house_green");
    // scatter trees first so paths/props stay clear
    try rd.scatterTrees(true, true, 9, &village_trees);
    // extra curated trees framing the east road and pond
    const tree_cells = [_][2]usize{ .{ 26, 10 }, .{ 30, 9 }, .{ 34, 7 }, .{ 38, 8 }, .{ 41, 16 }, .{ 39, 21 }, .{ 28, 20 }, .{ 26, 22 }, .{ 4, 8 }, .{ 2, 14 }, .{ 6, 22 }, .{ 15, 21 }, .{ 20, 21 }, .{ 36, 3 }, .{ 41, 4 } };
    for (tree_cells, 0..) |tc, i| {
        const kind = if (tc[1] > 15) "tree_sakura" else village_trees[i % village_trees.len];
        _ = try rd.plantTree(tc[0], tc[1], kind);
    }
    // rocks and breakables
    try rd.plantRock(29, 15, "rock_brown");
    try rd.plantRock(40, 20, "rock_brown");
    try rd.plantRock(3, 10, "rock_brown");
    try rd.breakable(9, 10, "bush", "heart");
    try rd.breakable(21, 16, "pot", "flares");
    try rd.breakable(24, 17, "pot", "heart");
    try rd.breakable(15, 9, "pot", "flares");
    try rd.breakable(8, 16, "bush", "heart");
    try rd.breakable(35, 15, "bush", "flares");
    _ = try rd.addBrazier(13, 10, false, false);
    rd.openDoors(&.{.{ .dir = "east", .to = "room.cliff_path", .entry = "west" }});
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{.{ .dir = "east", .to = "room.cliff_path", .entry = "west" }});
    const npcs = try a.dupe(Npc, &.{
        npcAt(rd, "maren", 14, 11),
        npcAt(rd, "old_pell", 8, 13),
        npcAt(rd, "june", 21, 17),
        npcAt(rd, "tobin", 31, 14),
    });
    const signs = try a.dupe(Sign, &.{signAt(rd, "village_notice", 13, 14)});
    rd.spawn = .{ rd.cx(12), rd.cy(17) };
    return .{ .def = rd, .doors = doors, .npcs = npcs, .signs = signs };
}

fn buildCliffPath(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.cliff_path", "cliff_path", "Cliff Path", "field", .village, 52, 28, '.', 102);
    // southern coastline
    rd.fillRect(1, 22, 50, 26, 'w');
    rd.fillRect(1, 20, 8, 21, ',');
    rd.fillRect(14, 21, 21, 22, ',');
    rd.fillRect(42, 19, 50, 21, ',');
    // dark grass borders
    rd.fillRect(1, 1, 10, 6, ',');
    rd.fillRect(40, 1, 50, 8, ',');
    // upper and lower routes (two ways across the cliffs)
    rd.bandH(12, 14, 0, 25, '_');
    rd.bandV(22, 24, 5, 14, '_');
    rd.bandH(4, 6, 22, 42, '_');
    rd.bandV(40, 42, 4, 13, '_');
    rd.bandH(12, 14, 40, 51, '_');
    rd.bandV(22, 24, 14, 21, '_');
    rd.bandH(19, 21, 22, 48, '_');
    rd.bandV(46, 48, 12, 21, '_');
    // hidden side alcove off the upper route
    rd.bandV(9, 10, 7, 12, '_');
    rd.fillRect(6, 5, 12, 7, '.');
    // small ponds
    rd.fillRect(8, 8, 10, 10, 'w');
    rd.fillRect(29, 15, 32, 17, 'w');
    try rd.scatterTrees(true, true, 8, &village_trees);
    const trees = [_][2]usize{ .{ 17, 10 }, .{ 28, 11 }, .{ 37, 9 }, .{ 44, 10 }, .{ 48, 16 }, .{ 42, 16 }, .{ 14, 17 }, .{ 17, 20 }, .{ 30, 22 }, .{ 33, 17 }, .{ 5, 17 }, .{ 12, 6 }, .{ 15, 7 }, .{ 49, 3 } };
    for (trees, 0..) |tc, i| _ = try rd.plantTree(tc[0], tc[1], village_trees[i % village_trees.len]);
    try rd.plantRock(11, 16, "rock_brown");
    try rd.plantRock(26, 8, "rock_brown");
    try rd.plantRock(44, 8, "rock_brown");
    try rd.plantRock(35, 11, "rock_brown");
    try rd.plantRock(6, 12, "rock_brown");
    try rd.breakable(7, 6, "bush", "heart");
    try rd.breakable(11, 6, "bush", "flares");
    try rd.breakable(39, 9, "pot", "heart");
    try rd.breakable(16, 16, "bush", "flares");
    rd.openDoors(&.{ .{ .dir = "west", .to = "room.village", .entry = "east" }, .{ .dir = "east", .to = "room.pine_hollow", .entry = "west" } });
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{ .{ .dir = "west", .to = "room.village", .entry = "east" }, .{ .dir = "east", .to = "room.pine_hollow", .entry = "west" } });
    const enemies = try a.dupe(EnemySpec, &.{
        enemyAt(rd, "crawler", 15, 13),
        enemyAt(rd, "crawler", 36, 20),
        enemyAt(rd, "wisp", 32, 5),
        enemyAt(rd, "wisp", 25, 20),
    });
    const signs = try a.dupe(Sign, &.{signAt(rd, "cliff_trail", 6, 11)});
    const pickups = try a.dupe(Pickup, &.{
        pickupAt(rd, "pickup.cliff_heart", "heart", 8, 6),
    });
    return .{ .def = rd, .doors = doors, .signs = signs, .enemies = enemies, .pickups = pickups };
}

fn buildPineHollow(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.pine_hollow", "pine_hollow", "Pine Hollow", "field", .village, 54, 32, ',', 103);
    rd.dark_ground = true;
    rd.fillRect(3, 10, 15, 20, ',');
    // winding two-loop path network
    rd.bandH(14, 16, 0, 20, '_');
    rd.bandV(18, 20, 7, 16, '_');
    rd.bandH(7, 9, 18, 34, '_');
    rd.bandV(32, 34, 7, 24, '_');
    rd.bandH(22, 24, 12, 34, '_');
    rd.bandV(13, 15, 22, 28, '_');
    rd.bandH(26, 28, 13, 40, '_');
    rd.bandV(38, 40, 3, 28, '_');
    rd.bandH(2, 4, 26, 40, '_');
    // north door corridor connects to the upper loop
    rd.bandV(26, 27, 0, 4, '_');
    // side alcove west of the main path (heart + breakables)
    rd.bandV(8, 9, 8, 16, '_');
    rd.fillRect(5, 6, 12, 8, '.');
    // ponds
    rd.fillRect(23, 16, 27, 20, 'w');
    rd.fillRect(43, 19, 47, 22, 'w');
    rd.fillRect(43, 5, 46, 8, 'w');
    // scattered dark forest
    try rd.scatterTrees(false, true, 4, &forest_trees);
    const trees = [_][2]usize{ .{ 16, 11 }, .{ 29, 11 }, .{ 22, 5 }, .{ 36, 13 }, .{ 30, 19 }, .{ 20, 20 }, .{ 36, 24 }, .{ 44, 13 }, .{ 46, 15 }, .{ 4, 22 }, .{ 8, 24 }, .{ 11, 12 }, .{ 23, 29 }, .{ 32, 29 }, .{ 49, 9 }, .{ 51, 2 }, .{ 3, 5 } };
    for (trees, 0..) |tc, i| _ = try rd.plantTree(tc[0], tc[1], forest_trees[i % forest_trees.len]);
    try rd.plantRock(11, 18, "rock_brown");
    try rd.plantRock(30, 13, "rock_brown");
    try rd.plantRock(41, 18, "rock_brown");
    try rd.plantRock(35, 30, "rock_brown");
    try rd.plantRock(12, 5, "rock_brown");
    try rd.breakable(6, 7, "bush", "heart");
    try rd.breakable(11, 7, "bush", "flares");
    try rd.breakable(22, 8, "pot", "heart");
    try rd.breakable(44, 21, "bush", "flares");
    try rd.breakable(6, 18, "bush", "heart");
    try rd.breakable(36, 10, "pot", "flares");
    rd.openDoors(&.{ .{ .dir = "west", .to = "room.cliff_path", .entry = "east" }, .{ .dir = "north", .to = "room.lighthouse_approach", .entry = "south" } });
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{ .{ .dir = "west", .to = "room.cliff_path", .entry = "east" }, .{ .dir = "north", .to = "room.lighthouse_approach", .entry = "south" } });
    const enemies = try a.dupe(EnemySpec, &.{
        enemyAt(rd, "crawler", 15, 15),
        enemyAt(rd, "crawler", 33, 12),
        enemyAt(rd, "crawler", 28, 23),
        enemyAt(rd, "wisp", 24, 8),
        enemyAt(rd, "wisp", 39, 20),
    });
    const signs = try a.dupe(Sign, &.{signAt(rd, "pine_hollow", 5, 13)});
    const pickups = try a.dupe(Pickup, &.{
        pickupAt(rd, "pickup.pine_heart", "heart", 8, 7),
    });
    return .{ .def = rd, .doors = doors, .signs = signs, .enemies = enemies, .pickups = pickups };
}

fn buildLighthouseApproach(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lighthouse_approach", "lighthouse_approach", "Lighthouse Approach", "field", .village, 48, 28, '.', 104);
    // sea/lagoon edges
    rd.fillRect(39, 16, 46, 25, 'w');
    rd.fillRect(2, 17, 5, 24, 'w');
    rd.fillRect(42, 2, 46, 6, ',');
    // approach paths
    rd.bandV(22, 23, 21, 27, '_');
    rd.bandH(20, 22, 19, 27, '_');
    rd.bandV(21, 23, 10, 21, '_');
    rd.bandH(12, 14, 12, 36, '_');
    rd.bandV(33, 35, 4, 14, '_');
    rd.bandH(4, 6, 21, 35, '_');
    rd.bandV(22, 23, 0, 5, '_');
    // keeper's cottage and side glade
    try rd.placeHouse(9, 16, "house_beige");
    rd.bandH(17, 18, 13, 20, '.');
    // gate arch at the north doorway (visual only; door gap remains walkable)
    try rd.addProp("lantern_gate", @as(f32, @floatFromInt(rd.w / 2)), @as(f32, @floatFromInt(rd.h)) - 3.05);
    try rd.scatterTrees(true, true, 8, &village_trees);
    const trees = [_][2]usize{ .{ 14, 8 }, .{ 28, 9 }, .{ 37, 10 }, .{ 15, 18 }, .{ 17, 21 }, .{ 8, 11 }, .{ 4, 8 }, .{ 38, 3 }, .{ 18, 3 }, .{ 30, 17 }, .{ 35, 20 } };
    for (trees, 0..) |tc, i| _ = try rd.plantTree(tc[0], tc[1], village_trees[i % village_trees.len]);
    try rd.plantRock(12, 10, "rock_brown");
    try rd.plantRock(29, 15, "rock_brown");
    try rd.plantRock(37, 17, "rock_brown");
    try rd.plantRock(8, 22, "rock_brown");
    try rd.plantRock(18, 5, "rock_brown");
    try rd.breakable(12, 13, "bush", "heart");
    try rd.breakable(29, 11, "pot", "flares");
    try rd.breakable(24, 18, "pot", "heart");
    try rd.breakable(16, 19, "bush", "flares");
    _ = try rd.addBrazier(20, 12, false, false);
    _ = try rd.addBrazier(25, 12, false, false);
    rd.openDoors(&.{ .{ .dir = "south", .to = "room.pine_hollow", .entry = "north" }, .{ .dir = "north", .to = "room.lantern_entrance", .entry = "south" } });
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{ .{ .dir = "south", .to = "room.pine_hollow", .entry = "north" }, .{ .dir = "north", .to = "room.lantern_entrance", .entry = "south" } });
    const enemies = try a.dupe(EnemySpec, &.{
        enemyAt(rd, "crawler", 18, 13),
        enemyAt(rd, "crawler", 28, 21),
        enemyAt(rd, "wisp", 34, 8),
        enemyAt(rd, "wisp", 16, 6),
    });
    const signs = try a.dupe(Sign, &.{signAt(rd, "lighthouse_door", 20, 15)});
    return .{ .def = rd, .doors = doors, .signs = signs, .enemies = enemies };
}

fn buildLanternEntrance(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lantern_entrance", "lantern_entrance", "Sunken Lantern: Entry", "dungeon", .dungeon, 36, 24, '.', 105);
    rd.auto_save_flag = "save.dungeon_entrance";
    // entry hall and nave
    rd.fillRect(6, 7, 29, 18, '.');
    rd.bandV(17, 18, 0, 23, '_');
    rd.bandH(11, 13, 6, 29, '_');
    // wall masses framing the hall
    rd.fillRect(7, 4, 12, 6, '#');
    rd.fillRect(23, 4, 28, 6, '#');
    rd.fillRect(7, 16, 9, 18, '#');
    rd.fillRect(26, 16, 28, 18, '#');
    // water channels on both flanks
    rd.fillRect(2, 6, 3, 17, 'w');
    rd.fillRect(32, 6, 33, 17, 'w');
    // hazards
    rd.setCell(11, 12, 'v');
    rd.setCell(24, 12, 'v');
    rd.setCell(15, 9, 'v');
    rd.setCell(20, 9, 'v');
    // props and breakables
    _ = try rd.addBrazier(13, 10, false, false);
    _ = try rd.addBrazier(22, 10, false, false);
    try rd.breakable(8, 9, "pot", "heart");
    try rd.breakable(27, 9, "pot", "flares");
    try rd.breakable(8, 14, "pot", "heart");
    try rd.breakable(27, 14, "pot", "flares");
    try rd.solidProp(6, 7, "box");
    try rd.solidProp(29, 7, "urn_blue");
    try rd.solidProp(6, 18, "crate");
    try rd.solidProp(29, 18, "urn_gold");
    rd.openDoors(&.{ .{ .dir = "south", .to = "room.lighthouse_approach", .entry = "north" }, .{ .dir = "north", .to = "room.lantern_hub", .entry = "south" } });
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{ .{ .dir = "south", .to = "room.lighthouse_approach", .entry = "north" }, .{ .dir = "north", .to = "room.lantern_hub", .entry = "south" } });
    const enemies = try a.dupe(EnemySpec, &.{enemyAt(rd, "wisp", 24, 15)});
    return .{ .def = rd, .doors = doors, .enemies = enemies };
}

fn buildLanternHub(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lantern_hub", "lantern_hub", "Sunken Lantern: Cistern Hub", "dungeon", .dungeon, 44, 28, '.', 106);
    // central cistern basin (solid water) with a wraparound walkway
    rd.fillRect(4, 4, 39, 23, '.');
    rd.fillRect(17, 11, 26, 16, 'w');
    // walkways around the cistern
    rd.bandH(9, 10, 11, 32, '_');
    rd.bandH(18, 19, 11, 32, '_');
    rd.bandV(12, 13, 9, 19, '_');
    rd.bandV(30, 31, 9, 19, '_');
    // door approaches
    rd.bandH(13, 14, 0, 12, '_');
    rd.bandH(13, 14, 31, 43, '_');
    rd.bandV(21, 22, 0, 10, '_');
    rd.bandV(21, 22, 18, 27, '_');
    // pillars and walls at the hall corners
    rd.fillRect(5, 5, 7, 6, '#');
    rd.fillRect(36, 5, 38, 6, '#');
    rd.fillRect(5, 21, 7, 22, '#');
    rd.fillRect(36, 21, 38, 22, '#');
    // hazards & props
    rd.setCell(14, 11, 'v');
    rd.setCell(29, 16, 'v');
    rd.setCell(17, 20, 'v');
    rd.setCell(26, 7, 'v');
    _ = try rd.addBrazier(15, 8, false, false);
    _ = try rd.addBrazier(28, 8, false, false);
    _ = try rd.addBrazier(15, 20, false, false);
    _ = try rd.addBrazier(28, 20, false, false);
    try rd.breakable(8, 9, "pot", "heart");
    try rd.breakable(35, 9, "pot", "flares");
    try rd.breakable(8, 18, "pot", "flares");
    try rd.breakable(35, 18, "pot", "heart");
    try rd.solidProp(5, 9, "pillar");
    try rd.solidProp(38, 9, "pillar");
    try rd.solidProp(5, 18, "pillar");
    try rd.solidProp(38, 18, "pillar");
    rd.openDoors(&.{
        .{ .dir = "south", .to = "room.lantern_entrance", .entry = "north" },
        .{ .dir = "west", .to = "room.lantern_combat_a", .entry = "east" },
        .{ .dir = "east", .to = "room.lantern_combat_b", .entry = "west" },
        .{ .dir = "north", .to = "room.lantern_item_room", .entry = "south", .locked_key = true },
    });
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{
        .{ .dir = "south", .to = "room.lantern_entrance", .entry = "north" },
        .{ .dir = "west", .to = "room.lantern_combat_a", .entry = "east" },
        .{ .dir = "east", .to = "room.lantern_combat_b", .entry = "west" },
        .{ .dir = "north", .to = "room.lantern_item_room", .entry = "south", .locked_key = true },
    });
    const saves = try a.dupe(SavePoint, &.{.{ .id = "save.hub_lamp", .x = rd.cx(13), .y = rd.cy(15) }});
    return .{ .def = rd, .doors = doors, .save_points = saves };
}

fn buildLanternCombatA(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lantern_combat_a", "lantern_combat_a", "Sunken Lantern: Cistern Landing", "dungeon", .dungeon, 44, 28, '.', 107);
    rd.fillRect(5, 5, 38, 22, '.');
    // water basins in the corners
    rd.fillRect(5, 5, 9, 9, 'w');
    rd.fillRect(34, 5, 38, 9, 'w');
    rd.fillRect(5, 18, 9, 22, 'w');
    rd.fillRect(34, 18, 38, 22, 'w');
    // main landing route + loops
    rd.bandH(13, 14, 0, 43, '_');
    rd.bandV(21, 22, 0, 12, '_');
    rd.bandH(8, 9, 10, 32, '_');
    rd.bandH(18, 19, 10, 32, '_');
    rd.bandV(11, 12, 8, 19, '_');
    rd.bandV(31, 32, 8, 19, '_');
    // interior wall chunks (kept off the routes and water basins)
    rd.fillRect(15, 10, 19, 12, '#');
    rd.fillRect(24, 15, 28, 17, '#');
    rd.fillRect(24, 5, 28, 7, '#');
    rd.fillRect(15, 15, 19, 17, '#');
    // hazards
    rd.setCell(14, 13, 'v');
    rd.setCell(28, 14, 'v');
    rd.setCell(21, 10, 'v');
    rd.setCell(21, 17, 'v');
    rd.setCell(10, 11, 'v');
    rd.setCell(33, 16, 'v');
    // props and breakables
    _ = try rd.addBrazier(13, 7, false, false);
    _ = try rd.addBrazier(30, 7, false, false);
    _ = try rd.addBrazier(13, 20, false, false);
    _ = try rd.addBrazier(30, 20, false, false);
    try rd.breakable(6, 13, "pot", "heart");
    try rd.breakable(37, 13, "pot", "flares");
    try rd.breakable(17, 6, "pot", "flares");
    try rd.breakable(26, 20, "pot", "heart");
    try rd.solidProp(10, 14, "crate");
    try rd.solidProp(33, 14, "urn_red");
    try rd.solidProp(20, 20, "box_red");
    try rd.solidProp(23, 7, "box");
    rd.openDoors(&.{ .{ .dir = "east", .to = "room.lantern_hub", .entry = "west" }, .{ .dir = "north", .to = "room.lantern_key_room", .entry = "south" } });
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{ .{ .dir = "east", .to = "room.lantern_hub", .entry = "west" }, .{ .dir = "north", .to = "room.lantern_key_room", .entry = "south" } });
    const enemies = try a.dupe(EnemySpec, &.{
        enemyAt(rd, "crawler", 16, 13),
        enemyAt(rd, "crawler", 27, 13),
        enemyAt(rd, "wisp", 25, 9),
        enemyAt(rd, "wisp", 18, 18),
    });
    const pickups = try a.dupe(Pickup, &.{pickupAt(rd, "pickup.combat_a_heart", "heart", 36, 12)});
    return .{ .def = rd, .doors = doors, .enemies = enemies, .pickups = pickups };
}

fn buildLanternKeyRoom(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lantern_key_room", "lantern_key_room", "Sunken Lantern: Lamp Room", "dungeon", .dungeon, 36, 24, '.', 108);
    rd.fillRect(5, 4, 30, 19, '.');
    // entry corridor
    rd.bandV(17, 18, 18, 23, '_');
    rd.bandH(14, 15, 10, 25, '_');
    // moat basins split by a central bridge to the key dais
    rd.fillRect(11, 8, 15, 10, 'w');
    rd.fillRect(20, 8, 24, 10, 'w');
    rd.bandV(17, 18, 5, 11, '_');
    // wall chunks
    rd.fillRect(6, 5, 8, 6, '#');
    rd.fillRect(27, 5, 29, 6, '#');
    rd.fillRect(6, 17, 8, 18, '#');
    rd.fillRect(27, 17, 29, 18, '#');
    // hazards
    rd.setCell(12, 13, 'v');
    rd.setCell(23, 13, 'v');
    rd.setCell(15, 16, 'v');
    rd.setCell(20, 16, 'v');
    _ = try rd.addBrazier(14, 6, false, false);
    _ = try rd.addBrazier(21, 6, false, false);
    _ = try rd.addBrazier(10, 15, false, false);
    _ = try rd.addBrazier(25, 15, false, false);
    try rd.breakable(9, 9, "pot", "heart");
    try rd.breakable(26, 9, "pot", "flares");
    try rd.breakable(11, 16, "pot", "heart");
    try rd.breakable(24, 16, "pot", "flares");
    try rd.solidProp(6, 12, "urn_gold");
    try rd.solidProp(29, 12, "urn_gold");
    rd.openDoors(&.{.{ .dir = "south", .to = "room.lantern_combat_a", .entry = "north" }});
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{.{ .dir = "south", .to = "room.lantern_combat_a", .entry = "north" }});
    const enemies = try a.dupe(EnemySpec, &.{
        enemyAt(rd, "wisp", 12, 11),
        enemyAt(rd, "wisp", 23, 7),
        enemyAt(rd, "crawler", 18, 13),
    });
    const chests = try a.dupe(Chest, &.{chestAt(rd, "chest.key_room", "key", 18, 6)});
    return .{ .def = rd, .doors = doors, .enemies = enemies, .chests = chests };
}

fn buildLanternCombatB(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lantern_combat_b", "lantern_combat_b", "Sunken Lantern: Pump Room", "dungeon", .dungeon, 40, 26, '.', 109);
    rd.fillRect(5, 5, 34, 20, '.');
    // route network first so the pump basins always stay clean rectangles
    rd.bandH(12, 13, 0, 39, '_');
    rd.bandV(7, 8, 6, 20, '_');
    rd.bandV(32, 33, 6, 20, '_');
    rd.bandH(6, 7, 7, 33, '_');
    rd.bandH(19, 20, 7, 33, '_');
    // pump channels and basin (rows 8-11 and 15-18 sit between the path bands)
    rd.fillRect(10, 8, 11, 11, 'w');
    rd.fillRect(10, 15, 11, 18, 'w');
    rd.fillRect(25, 8, 26, 11, 'w');
    rd.fillRect(25, 15, 26, 18, 'w');
    rd.fillRect(16, 15, 20, 18, 'w');
    // corner wall chunks framing the pump room
    rd.fillRect(5, 5, 6, 6, '#');
    rd.fillRect(33, 5, 34, 6, '#');
    rd.fillRect(5, 19, 6, 20, '#');
    rd.fillRect(33, 19, 34, 20, '#');
    // hazards
    rd.setCell(13, 11, 'v');
    rd.setCell(22, 13, 'v');
    rd.setCell(27, 11, 'v');
    rd.setCell(18, 9, 'v');
    rd.setCell(18, 18, 'v');
    _ = try rd.addBrazier(9, 8, false, false);
    _ = try rd.addBrazier(30, 8, false, false);
    _ = try rd.addBrazier(9, 18, false, false);
    _ = try rd.addBrazier(30, 18, false, false);
    try rd.breakable(6, 10, "pot", "heart");
    try rd.breakable(34, 10, "pot", "flares");
    try rd.breakable(6, 16, "pot", "flares");
    try rd.breakable(34, 16, "pot", "heart");
    try rd.breakable(22, 6, "pot", "heart");
    try rd.solidProp(15, 12, "crate");
    try rd.solidProp(21, 14, "crate");
    try rd.solidProp(35, 6, "crystal");
    try rd.solidProp(5, 5, "urn_orange");
    rd.openDoors(&.{.{ .dir = "west", .to = "room.lantern_hub", .entry = "east" }});
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{.{ .dir = "west", .to = "room.lantern_hub", .entry = "east" }});
    const enemies = try a.dupe(EnemySpec, &.{
        enemyAt(rd, "crawler", 16, 13),
        enemyAt(rd, "crawler", 25, 13),
        enemyAt(rd, "wisp", 30, 11),
        enemyAt(rd, "wisp", 12, 15),
    });
    const pickups = try a.dupe(Pickup, &.{pickupAt(rd, "pickup.combat_b_heart_container", "tideheart", 34, 13)});
    return .{ .def = rd, .doors = doors, .enemies = enemies, .pickups = pickups };
}

fn openDoorsWithNorthCrack(rd: *RoomDef, doors: []const Door, flag: []const u8) !void {
    rd.openDoors(doors);
    const mx = rd.w / 2;
    try rd.addCrack(mx - 1, 0, "crack.item_boss", flag, true);
    try rd.addCrack(mx, 0, "crack.item_boss", flag, true);
}

fn buildLanternItemRoom(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lantern_item_room", "lantern_item_room", "Sunken Lantern: Flare Vault", "dungeon", .dungeon, 40, 26, '.', 110);
    rd.crack_hint = true;
    rd.fillRect(5, 5, 34, 20, '.');
    // south entry corridor and north exit corridor (blocked by the cracked wall)
    rd.bandV(19, 20, 0, 23, '_');
    // secret cache chamber on the east side behind a secret wall at col 34
    rd.fillRect(35, 10, 38, 13, '.');
    rd.fillRect(34, 8, 34, 17, '#');
    try rd.addSecretWall(34, 11, "flag.secret.item_room_open");
    try rd.addSecretWall(34, 12, "flag.secret.item_room_open");
    const secret_cells = try a.dupe([2]usize, &.{ .{ 34, 11 }, .{ 34, 12 } });
    try rd.secret_walls.append(a, .{ .flag = "flag.secret.item_room_open", .cells = secret_cells });
    // side wall chunks
    rd.fillRect(5, 5, 6, 7, '#');
    rd.fillRect(5, 18, 6, 20, '#');
    rd.fillRect(12, 5, 16, 6, '#');
    rd.fillRect(23, 5, 27, 6, '#');
    // hazards kept out of the rescue puzzle pockets
    rd.setCell(18, 13, 'v');
    rd.setCell(21, 13, 'v');
    // braziers and materials
    _ = try rd.addBrazier(10, 14, true, false);
    _ = try rd.addBrazier(29, 14, true, false);
    _ = try rd.addBrazier(13, 8, false, false);
    _ = try rd.addBrazier(26, 8, false, false);
    try rd.breakable(7, 10, "pot", "flares");
    try rd.breakable(7, 16, "pot", "heart");
    try rd.breakable(31, 6, "pot", "flares");
    try rd.breakable(11, 18, "pot", "heart");
    try rd.breakable(28, 18, "pot", "flares");
    try rd.solidProp(6, 13, "crystal");
    try rd.solidProp(33, 18, "urn_gold");
    try rd.solidProp(31, 19, "crate");
    // brazier pair reward opens the secret cache
    rd.brazier_reward = .{
        .lit_flags = try a.dupe([]const u8, &.{ "flag.brazier.lantern_item_room.1", "flag.brazier.lantern_item_room.2" }),
        .opens_flag = "flag.secret.item_room_open",
        .banner = "Both braziers flare! A hidden cache opens to the east.",
    };
    const doors = try a.dupe(Door, &.{
        .{ .dir = "south", .to = "room.lantern_hub", .entry = "north" },
        .{ .dir = "north", .to = "room.lantern_boss", .entry = "south", .requires_flag = "flag.crack.item_boss_open" },
    });
    try openDoorsWithNorthCrack(rd, doors, "flag.crack.item_boss_open");
    rd.renderTiles();
    const chests = try a.dupe(Chest, &.{chestAt(rd, "chest.item_room", "flares", 7, 8)});
    const racks = try a.dupe(Rack, &.{.{ .id = "supply.flare_rack", .x = rd.cx(31), .y = rd.cy(10) }});
    const pickups = try a.dupe(Pickup, &.{pickupAt(rd, "pickup.item_secret_heart", "heart", 37, 11)});
    return .{ .def = rd, .doors = doors, .chests = chests, .racks = racks, .pickups = pickups };
}

fn buildLanternBoss(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lantern_boss", "lantern_boss", "Sunken Lantern: Snuffer's Nest", "boss", .dungeon, 32, 22, '.', 111);
    rd.fillRect(5, 4, 26, 18, '.');
    rd.fillRect(11, 7, 20, 15, ':');
    // corner buttresses
    rd.fillRect(4, 4, 6, 5, '#');
    rd.fillRect(25, 4, 27, 5, '#');
    rd.fillRect(4, 17, 6, 18, '#');
    rd.fillRect(25, 17, 27, 18, '#');
    // hazards around the arena edges
    rd.setCell(7, 11, 'v');
    rd.setCell(24, 11, 'v');
    rd.setCell(16, 5, 'v');
    rd.setCell(16, 17, 'v');
    // decorative braziers
    _ = try rd.addBrazier(8, 7, false, false);
    _ = try rd.addBrazier(23, 7, false, false);
    _ = try rd.addBrazier(8, 15, false, false);
    _ = try rd.addBrazier(23, 15, false, false);
    try rd.solidProp(5, 10, "pillar");
    try rd.solidProp(26, 10, "pillar");
    try rd.solidProp(13, 18, "urn_red");
    try rd.solidProp(18, 18, "urn_red");
    rd.openDoors(&.{
        .{ .dir = "south", .to = "room.lantern_item_room", .entry = "north" },
        .{ .dir = "north", .to = "room.lantern_ending", .entry = "south", .requires_flag = "flag.everflame_recovered" },
    });
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{
        .{ .dir = "south", .to = "room.lantern_item_room", .entry = "north" },
        .{ .dir = "north", .to = "room.lantern_ending", .entry = "south", .requires_flag = "flag.everflame_recovered" },
    });
    const pickups = try a.dupe(Pickup, &.{.{ .id = "pickup.everflame", .kind = "everflame", .x = rd.cx(16), .y = rd.cy(10), .requires_flag = "flag.boss_snuffer_defeated" }});
    rd.boss = .{ rd.cx(16), rd.cy(10) };
    return .{ .def = rd, .doors = doors, .pickups = pickups };
}

fn buildLanternEnding(a: std.mem.Allocator) !RoomBundle {
    const rd = try RoomDef.init(a, "room.lantern_ending", "lantern_ending", "Sunken Lantern: Beacon Chamber", "ending", .dungeon, 32, 22, '.', 112);
    rd.ending = true;
    rd.fillRect(5, 4, 26, 18, ':');
    rd.bandV(15, 16, 8, 21, '_');
    rd.fillRect(10, 6, 21, 10, '.');
    // water basins framing the beacon dais
    rd.fillRect(6, 6, 8, 11, 'w');
    rd.fillRect(23, 6, 25, 11, 'w');
    rd.fillRect(6, 14, 8, 17, 'w');
    rd.fillRect(23, 14, 25, 17, 'w');
    // wall buttresses
    rd.fillRect(4, 4, 5, 5, '#');
    rd.fillRect(26, 4, 27, 5, '#');
    rd.fillRect(4, 17, 5, 18, '#');
    rd.fillRect(26, 17, 27, 18, '#');
    try rd.addProp("lantern_gate", 16.0, 15.05);
    try rd.addProp("everflame", 16.0, 13.6);
    try rd.addProp("brazier_lit", 12.5, 13.6);
    try rd.addProp("brazier_lit", 19.5, 13.6);
    try rd.addProp("crystal_white", 11.0, 15.2);
    try rd.addProp("crystal_white", 21.0, 15.2);
    _ = try rd.addBrazier(11, 10, false, false);
    _ = try rd.addBrazier(20, 10, false, false);
    rd.openDoors(&.{.{ .dir = "south", .to = "room.lantern_boss", .entry = "north" }});
    rd.renderTiles();
    const doors = try a.dupe(Door, &.{.{ .dir = "south", .to = "room.lantern_boss", .entry = "north" }});
    return .{ .def = rd, .doors = doors };
}

fn emitRooms(bundles: []const RoomBundle, out: *std.ArrayList(u8), a: std.mem.Allocator) !void {
    try out.appendSlice(a, "-- Generated by tools/generate_game_project.zig. Do not edit by hand.\n");
    try out.appendSlice(a, "local layouts = require(\"content/layouts\")\n\nlocal defs = {\n");
    for (bundles) |b| {
        const rd = b.def;
        try out.print(a, "  [\"{s}\"] = {{\n", .{rd.id});
        try out.print(a, "    name = \"{s}\",\n    music = \"{s}\",\n", .{ rd.name, rd.music });
        if (rd.spawn) |s| try out.print(a, "    spawn = {{ x = {d:.2}, y = {d:.2} }},\n", .{ s[0], s[1] });
        if (rd.auto_save_flag) |f| try out.print(a, "    auto_save_flag = \"{s}\",\n", .{f});
        if (rd.ending) try out.appendSlice(a, "    ending = true,\n");
        if (rd.crack_hint) try out.appendSlice(a, "    crack_hint = true,\n");
        try out.appendSlice(a, "    doors = {\n");
        for (b.doors) |d| {
            try out.print(a, "      {{ id = \"{s}\", dir = \"{s}\", to = \"{s}\", entry = \"{s}\"", .{ d.dir, d.dir, d.to, d.entry });
            if (d.locked_key) try out.appendSlice(a, ", locked_key = true");
            if (d.requires_flag) |f| try out.print(a, ", requires_flag = \"{s}\"", .{f});
            try out.appendSlice(a, " },\n");
        }
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    npcs = {\n");
        for (b.npcs) |n| try out.print(a, "      {{ id = \"{s}\", x = {d:.2}, y = {d:.2} }},\n", .{ n.id, n.x, n.y });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    signs = {\n");
        for (b.signs) |s| try out.print(a, "      {{ id = \"{s}\", x = {d:.2}, y = {d:.2} }},\n", .{ s.id, s.x, s.y });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    enemies = {\n");
        for (b.enemies) |e| try out.print(a, "      {{ kind = \"{s}\", x = {d:.2}, y = {d:.2} }},\n", .{ e.kind, e.x, e.y });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    chests = {\n");
        for (b.chests) |c| try out.print(a, "      {{ id = \"{s}\", gives = \"{s}\", x = {d:.2}, y = {d:.2} }},\n", .{ c.id, c.gives, c.x, c.y });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    pickups = {\n");
        for (b.pickups) |p| {
            try out.print(a, "      {{ id = \"{s}\", kind = \"{s}\", x = {d:.2}, y = {d:.2}", .{ p.id, p.kind, p.x, p.y });
            if (p.requires_flag) |f| try out.print(a, ", requires_flag = \"{s}\"", .{f});
            try out.appendSlice(a, " },\n");
        }
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    save_points = {\n");
        for (b.save_points) |s| try out.print(a, "      {{ id = \"{s}\", x = {d:.2}, y = {d:.2} }},\n", .{ s.id, s.x, s.y });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    racks = {\n");
        for (b.racks) |r| try out.print(a, "      {{ id = \"{s}\", x = {d:.2}, y = {d:.2} }},\n", .{ r.id, r.x, r.y });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    hazards = {\n");
        for (rd.hazards.items) |h| try out.print(a, "      {{ id = \"{s}\", x = {d:.2}, y = {d:.2} }},\n", .{ h.id, h.x, h.y });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    props = {\n");
        for (rd.props.items) |p| try out.print(a, "      {{ kind = \"{s}\", x = {d:.2}, y = {d:.2} }},\n", .{ p.kind, p.x, p.y });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    breakables = {\n");
        for (rd.breakables.items) |br| try out.print(a, "      {{ id = \"{s}\", kind = \"{s}\", x = {d:.2}, y = {d:.2}, drop = \"{s}\" }},\n", .{ br.id, br.kind, br.x, br.y, br.drop });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    cracks = {\n");
        for (rd.cracks.items) |c| try out.print(a, "      {{ group = \"{s}\", flag = \"{s}\", tx = {d}, ty = {d}, x = {d:.2}, y = {d:.2}, hint = {} }},\n", .{ c.group, c.flag, c.tx, c.ty, c.x, c.y, c.hint });
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    secret_walls = {\n");
        for (rd.secret_walls.items) |sw| {
            try out.print(a, "      {{ flag = \"{s}\", cells = {{", .{sw.flag});
            for (sw.cells, 0..) |cell, ci| {
                if (ci > 0) try out.appendSlice(a, ", ");
                try out.print(a, "{{ x = {d}, y = {d} }}", .{ cell[0], cell[1] });
            }
            try out.appendSlice(a, " } },\n");
        }
        try out.appendSlice(a, "    },\n");

        try out.appendSlice(a, "    braziers = {\n");
        for (rd.braziers.items) |bz| try out.print(a, "      {{ id = \"{s}\", x = {d:.2}, y = {d:.2}, flag = \"{s}\" }},\n", .{ bz.id, bz.x, bz.y, bz.flag });
        try out.appendSlice(a, "    },\n");

        if (rd.brazier_reward) |rew| {
            try out.appendSlice(a, "    brazier_reward = { lit_flags = {");
            for (rew.lit_flags, 0..) |f, fi| {
                if (fi > 0) try out.appendSlice(a, ", ");
                try out.print(a, "\"{s}\"", .{f});
            }
            try out.appendSlice(a, "}, opens_flag = \"");
            try out.appendSlice(a, rew.opens_flag);
            try out.appendSlice(a, "\", banner = \"");
            try out.appendSlice(a, rew.banner);
            try out.appendSlice(a, "\" },\n");
        }
        if (rd.boss) |boss_pos| {
            try out.print(a, "    boss = {{ id = \"boss.snuffer\", x = {d:.2}, y = {d:.2} }},\n", .{ boss_pos[0], boss_pos[1] });
        }
        try out.appendSlice(a, "  },\n");
    }
    try out.appendSlice(a, "}\n\nfor id, def in pairs(defs) do\n  local layout = layouts[id]\n  def.id = id\n  def.scene = layout.scene\n  def.map = layout.map\n  def.width = layout.width\n  def.height = layout.height\n  def.grid = layout\nend\n\nreturn defs\n");
}

fn emitLayouts(bundles: []const RoomBundle, out: *std.ArrayList(u8), a: std.mem.Allocator) !void {
    try out.appendSlice(a, "-- Generated by tools/generate_game_project.zig. Do not edit by hand.\nreturn {\n");
    for (bundles) |b| {
        const rd = b.def;
        try out.print(a, "\n  [\"{s}\"] = {{\n    scene = \"scenes/room_{s}.scene\",\n    map = \"map_{s}\",\n    width = {d},\n    height = {d},\n    rows = {{\n", .{ rd.id, rd.slug, rd.slug, rd.w, rd.h });
        for (0..rd.h) |row| {
            try out.appendSlice(a, "      \"");
            try out.appendSlice(a, rd.cells[row * rd.w .. (row + 1) * rd.w]);
            try out.appendSlice(a, "\",\n");
        }
        try out.appendSlice(a, "    },\n  },\n");
    }
    try out.appendSlice(a, "}\n");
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
    const hero_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("hero_base")});
    const sword_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("hero_sword")});
    const shield_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("hero_shield")});
    const boss_texture = try std.fmt.allocPrint(temp, "{d}", .{ui_texture.idFromName("boss")});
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
            .{ .field = "background", .value = "0.04, 0.07, 0.11, 1" },
            .{ .field = "logical_width", .value = "320" },
            .{ .field = "logical_height", .value = "192" },
        } },
    });
    _ = try builder.addWithScript(null, "Game Controller", .group, .{ 0, 0, 0 }, "game", &.{});

    // Composed hero layers: base + separate sword/shield overlays, all y-sorted.
    _ = try builder.addWith(null, "Player", .sprite, .{ 3.0, 4.0, 0 }, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "2.0, 2.0" },
            .{ .field = "anchor", .value = "0.5, 0" },
            .{ .field = "y_sort", .value = "1" },
            .{ .field = "uv", .value = "0, 0, 0.125, 0.25" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "1" },
            .{ .field = "texture_asset", .value = hero_texture },
        } },
    });
    _ = try builder.addWith(null, "Player Sword", .sprite, .{ 3.0, 4.0, 0 }, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "2.0, 2.0" },
            .{ .field = "anchor", .value = "0.5, 0" },
            .{ .field = "y_sort", .value = "1" },
            .{ .field = "uv", .value = "0, 0, 0.25, 0.25" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "0" },
            .{ .field = "texture_asset", .value = sword_texture },
        } },
    });
    _ = try builder.addWith(null, "Player Shield", .sprite, .{ 3.0, 4.0, 0 }, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "2.0, 2.0" },
            .{ .field = "anchor", .value = "0.5, 0" },
            .{ .field = "y_sort", .value = "1" },
            .{ .field = "uv", .value = "0, 0, 0.5, 1" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "0" },
            .{ .field = "texture_asset", .value = shield_texture },
        } },
    });
    // Dedicated boss sprite (82x82 frames, 4 columns x 2 rows).
    _ = try builder.addWith(null, "Boss", .sprite, .{ 16.0, 11.0, 0 }, &.{
        .{ .name = "render.Sprite", .overrides = &.{
            .{ .field = "size", .value = "5.125, 5.125" },
            .{ .field = "anchor", .value = "0.5, 0" },
            .{ .field = "y_sort", .value = "1" },
            .{ .field = "uv", .value = "0, 0, 0.25, 0.5" },
            .{ .field = "color", .value = "1, 1, 1, 1" },
            .{ .field = "layer_mask", .value = "0" },
            .{ .field = "texture_asset", .value = boss_texture },
        } },
    });

    // Pooled object sprites assigned by the game controller (curated atlas + UI table).
    var pool_index: u32 = 0;
    while (pool_index < 192) : (pool_index += 1) {
        const name = try std.fmt.allocPrint(temp, "Pool {d}", .{pool_index});
        _ = try builder.addWith(null, name, .sprite, .{ 0, 0, 0 }, &.{
            .{ .name = "render.Sprite", .overrides = &.{
                .{ .field = "size", .value = "1, 1" },
                .{ .field = "anchor", .value = "0.5, 0" },
                .{ .field = "y_sort", .value = "1" },
                .{ .field = "uv", .value = "0, 0, 1, 1" },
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

    const boss_panel = try builder.addWith(hud_root, "HUD Boss Panel", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "96px" },
            .{ .field = "right", .value = "96px" },
            .{ .field = "top", .value = "12px" },
            .{ .field = "padding", .value = "5, 10, 5, 10" },
            .{ .field = "visible", .value = "false" },
        } },
        .{ .name = "ui.Style", .overrides = &.{
            .{ .field = "background", .value = "0.10, 0.04, 0.06, 0.85" },
            .{ .field = "border", .value = "0.95, 0.38, 0.34, 0.9" },
            .{ .field = "border_width", .value = "1.5" },
            .{ .field = "corner_radius", .value = "6" },
        } },
    });
    _ = try addUiText(&builder, boss_panel, "HUD Boss", "THE SNUFFER", "12", "1.0, 0.86, 0.72, 1", "1", "false");

    _ = try builder.addWith(hud_root, "HUD Room Title", .group, .{ 0, 0, 0 }, &.{
        .{ .name = "ui.Layout", .overrides = &.{
            .{ .field = "position", .value = "absolute" },
            .{ .field = "left", .value = "0px" },
            .{ .field = "right", .value = "0px" },
            .{ .field = "top", .value = "40px" },
        } },
        .{ .name = "ui.Text", .overrides = &.{
            .{ .field = "text", .value = "" },
            .{ .field = "pixel_size", .value = "13" },
            .{ .field = "color", .value = "1.0, 0.92, 0.72, 0" },
            .{ .field = "alignment", .value = "1" },
            .{ .field = "wrap", .value = "false" },
        } },
    });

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
    _ = try addUiText(&builder, title_panel, "Title Hint", "Move: WASD/joystick  Attack: F  Guard/Parry: hold F  Flares: Q  Use: E", "11", "0.62, 0.74, 0.78, 1", "1", "false");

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

    // Tileset assets for both biomes (16 columns x 8 rows of 16x16 tiles).
    {
        var ts_v = try tile_assets.Tileset.init(temp, "tiles_village", 256, 128, 16, 16, 0, 0);
        defer ts_v.deinit();
        try writeFile(io, "apps/wickhaven/project/assets/tiles_village.tileset", try tile_assets.encodeTileset(temp, &ts_v));
        var ts_d = try tile_assets.Tileset.init(temp, "tiles_dungeon", 256, 128, 16, 16, 0, 0);
        defer ts_d.deinit();
        try writeFile(io, "apps/wickhaven/project/assets/tiles_dungeon.tileset", try tile_assets.encodeTileset(temp, &ts_d));
    }

    const bundles = [_]RoomBundle{
        try buildVillage(temp, io),
        try buildCliffPath(temp),
        try buildPineHollow(temp),
        try buildLighthouseApproach(temp),
        try buildLanternEntrance(temp),
        try buildLanternHub(temp),
        try buildLanternCombatA(temp),
        try buildLanternKeyRoom(temp),
        try buildLanternCombatB(temp),
        try buildLanternItemRoom(temp),
        try buildLanternBoss(temp),
        try buildLanternEnding(temp),
    };

    for (bundles, 0..) |b, room_index| {
        const rd = b.def;
        // Hazards come from `v` vent cells.
        for (0..rd.h) |y| {
            for (0..rd.w) |x| {
                if (rd.cell(x, y) == 'v') {
                    rd.hazard_seq += 1;
                    try rd.hazards.append(temp, .{
                        .id = try std.fmt.allocPrint(temp, "hazard.{s}.{d}", .{ rd.slug, rd.hazard_seq }),
                        .x = rd.cx(x),
                        .y = rd.cy(y),
                    });
                }
            }
        }
        const tileset_name = if (rd.biome == .village) "tiles_village" else "tiles_dungeon";
        var tileset = if (rd.biome == .village)
            try tile_assets.Tileset.init(temp, "tiles_village", 256, 128, 16, 16, 0, 0)
        else
            try tile_assets.Tileset.init(temp, "tiles_dungeon", 256, 128, 16, 16, 0, 0);
        defer tileset.deinit();
        var tilemap = try tile_assets.Tilemap.init(temp, tileset_name, @intCast(rd.w), @intCast(rd.h), 1.0);
        defer tilemap.deinit();
        const ground = try tilemap.addPlainLayer("Ground");
        const detail = try tilemap.addPlainLayer("Detail");
        const foreground = try tilemap.addPlainLayer("Foreground");
        for (0..rd.h) |row| {
            for (0..rd.w) |col| {
                const tile_y = rd.h - 1 - row;
                const cell = tile_y * rd.w + col;
                const src = row * rd.w + col;
                _ = try tilemap.setSourceValue(ground, cell, rd.ground[src]);
                _ = try tilemap.setSourceValue(detail, cell, rd.detail[src]);
                _ = try tilemap.setSourceValue(foreground, cell, rd.fore[src]);
            }
        }
        try tilemap.validateAgainstTileset(&tileset);
        const map_bytes = try tile_assets.encodeTilemap(temp, &tilemap);
        const map_path = try std.fmt.allocPrint(temp, "apps/wickhaven/project/assets/maps/{s}.tilemap", .{rd.slug});
        try writeFile(io, map_path, map_bytes);

        // Room scene with one authored tilemap node; layer 2 (Foreground) draws after sprites.
        var doc = scene_document.SceneDocument.init(backing);
        defer doc.deinit();
        try doc.setName(try std.fmt.allocPrint(temp, "Room {s}", .{rd.slug}));
        var builder = NodeBuilder{ .allocator = temp, .arena = temp, .doc = &doc, .id_prefix = 0x51000000 + @as(u32, @intCast(room_index)) * 0x1000 };
        const map_asset_name = try std.fmt.allocPrint(temp, "map_{s}", .{rd.slug});
        const map_node = try builder.addWith(null, "Room Map", .tilemap, .{ 0, 0, 0 }, &.{
            .{ .name = "render.TilemapRenderer", .overrides = &.{
                .{ .field = "layer_mask", .value = "1" },
                .{ .field = "foreground_layer_mask", .value = "4" },
            } },
        });
        try doc.setNodeTilemapAsset(map_node, map_asset_name);
        try doc.validate();
        const scene_bytes = try scene_document.encode(temp, &doc, &.{});
        const scene_path = try std.fmt.allocPrint(temp, "apps/wickhaven/project/scenes/room_{s}.scene", .{rd.slug});
        try writeFile(io, scene_path, scene_bytes);
    }

    var layouts_source: std.ArrayList(u8) = .empty;
    defer layouts_source.deinit(temp);
    try emitLayouts(&bundles, &layouts_source, temp);
    try writeFile(io, "apps/wickhaven/project/scripts/content/layouts.luau", layouts_source.items);

    var rooms_source: std.ArrayList(u8) = .empty;
    defer rooms_source.deinit(temp);
    try emitRooms(&bundles, &rooms_source, temp);
    try writeFile(io, "apps/wickhaven/project/scripts/content/rooms.luau", rooms_source.items);

    try writeGameShell(temp, io);
    var prop_total: usize = 0;
    for (bundles) |b| prop_total += b.def.props.items.len;
    std.debug.print("generated {d} room tilemaps/scenes, rooms.luau ({d} bytes), layouts.luau ({d} bytes), {d} static props, and game.scene\n", .{ bundles.len, rooms_source.items.len, layouts_source.items.len, prop_total });
}
