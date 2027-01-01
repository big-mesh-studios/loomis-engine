//! Project manifest (`loomis.project`) parsing and serialization.
//!
//! The manifest is a small line-oriented text file so it stays friendly to version control and
//! external tools. Asset entries map a runtime/pack name to a source file relative to the
//! project folder.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const versioning = @import("../versioning.zig");
const input_actions = @import("../input_actions.zig");

pub const format_version = "2";
pub const legacy_format_version = "1";

/// Optional mesh import transform applied by the cooker before vertices enter a pack.
/// `scale` multiplies all positions; `fit` instead scales the longest mesh axis to that size.
pub const MeshImportOptions = struct {
    scale: f32 = 1.0,
    fit: ?f32 = null,
};

pub const SourceAsset = struct {
    name: []const u8,
    path: []const u8,
    import: MeshImportOptions = .{},
};

pub const InputAction = struct {
    name: []const u8,
    keys: []const []const u8 = &.{},
};

pub const Project = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8 = "",
    scenes: ArrayList([]const u8) = .empty,
    scripts: ArrayList(SourceAsset) = .empty,
    models: ArrayList(SourceAsset) = .empty,
    textures: ArrayList(SourceAsset) = .empty,
    meshes: ArrayList(SourceAsset) = .empty,
    sounds: ArrayList(SourceAsset) = .empty,
    fonts: ArrayList(SourceAsset) = .empty,
    tilesets: ArrayList(SourceAsset) = .empty,
    tilemaps: ArrayList(SourceAsset) = .empty,
    levels: ArrayList(SourceAsset) = .empty,
    prefabs: ArrayList(SourceAsset) = .empty,
    animations: ArrayList(SourceAsset) = .empty,
    data_schemas: ArrayList(SourceAsset) = .empty,
    data_tables: ArrayList(SourceAsset) = .empty,
    scenarios: ArrayList(SourceAsset) = .empty,
    input_actions: ArrayList(InputAction) = .empty,

    pub fn init(backing: Allocator) Project {
        return .{ .arena = std.heap.ArenaAllocator.init(backing) };
    }

    pub fn deinit(self: *Project) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn parse(backing: Allocator, bytes: []const u8) !Project {
        var project = Project.init(backing);
        errdefer project.deinit();
        var saw_header = false;

        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |raw_line| {
            const comment = std.mem.indexOfScalar(u8, raw_line, '#') orelse raw_line.len;
            const line = std.mem.trim(u8, raw_line[0..comment], " \t\r");
            if (line.len == 0) continue;
            const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidProjectLine;
            const key = std.mem.trim(u8, line[0..equals], " \t");
            const value = std.mem.trim(u8, line[equals + 1 ..], " \t");
            if (value.len == 0) return error.InvalidProjectLine;

            if (std.mem.eql(u8, key, "loomis_project")) {
                const header_version = versioning.parseHeaderLine(line, "loomis_project") orelse return error.UnsupportedProjectVersion;
                if (!versioning.isSupported(.project_manifest, header_version)) return error.UnsupportedProjectVersion;
                saw_header = true;
            } else if (std.mem.eql(u8, key, "name")) {
                project.name = try project.arena.allocator().dupe(u8, value);
            } else if (std.mem.eql(u8, key, "scene")) {
                try project.scenes.append(project.arena.allocator(), try project.arena.allocator().dupe(u8, value));
            } else if (std.mem.eql(u8, key, "script")) {
                var name: []const u8 = undefined;
                var script_path: []const u8 = value;
                if (std.mem.indexOfScalar(u8, value, '=')) |inner_equals| {
                    name = std.mem.trim(u8, value[0..inner_equals], " \t");
                    script_path = std.mem.trim(u8, value[inner_equals + 1 ..], " \t");
                } else {
                    const base = std.fs.path.basename(value);
                    name = if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| base[0..dot] else base;
                }
                if (name.len == 0 or script_path.len == 0) return error.InvalidAssetEntry;
                for (project.scripts.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                try project.scripts.append(project.arena.allocator(), .{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .path = try project.arena.allocator().dupe(u8, script_path),
                });
            } else if (std.mem.eql(u8, key, "model")) {
                const inner_equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidAssetEntry;
                const name = std.mem.trim(u8, value[0..inner_equals], " \t");
                const path = std.mem.trim(u8, value[inner_equals + 1 ..], " \t");
                if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
                for (project.models.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                try project.models.append(project.arena.allocator(), .{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .path = try project.arena.allocator().dupe(u8, path),
                });
            } else if (std.mem.eql(u8, key, "tileset") or std.mem.eql(u8, key, "tilemap")) {
                const inner_equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidAssetEntry;
                const name = std.mem.trim(u8, value[0..inner_equals], " \t");
                const path = std.mem.trim(u8, value[inner_equals + 1 ..], " \t");
                if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
                for (project.tilesets.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                for (project.tilemaps.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                const list = if (std.mem.eql(u8, key, "tileset")) &project.tilesets else &project.tilemaps;
                try list.append(project.arena.allocator(), .{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .path = try project.arena.allocator().dupe(u8, path),
                });
            } else if (std.mem.eql(u8, key, "level")) {
                const inner_equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidAssetEntry;
                const name = std.mem.trim(u8, value[0..inner_equals], " \t");
                const path = std.mem.trim(u8, value[inner_equals + 1 ..], " \t");
                if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
                for (project.levels.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                try project.levels.append(project.arena.allocator(), .{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .path = try project.arena.allocator().dupe(u8, path),
                });
            } else if (std.mem.eql(u8, key, "dataschema") or std.mem.eql(u8, key, "data") or std.mem.eql(u8, key, "scenario")) {
                const inner_equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidAssetEntry;
                const name = std.mem.trim(u8, value[0..inner_equals], " \t");
                const path = std.mem.trim(u8, value[inner_equals + 1 ..], " \t");
                if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
                const list = if (std.mem.eql(u8, key, "dataschema"))
                    &project.data_schemas
                else if (std.mem.eql(u8, key, "data"))
                    &project.data_tables
                else
                    &project.scenarios;
                for (list.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                try list.append(project.arena.allocator(), .{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .path = try project.arena.allocator().dupe(u8, path),
                });
            } else if (std.mem.eql(u8, key, "input_action")) {
                const inner_equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidAssetEntry;
                const name = std.mem.trim(u8, value[0..inner_equals], " \t");
                const keys_text = std.mem.trim(u8, value[inner_equals + 1 ..], " \t");
                if (name.len == 0 or keys_text.len == 0) return error.InvalidAssetEntry;
                for (project.input_actions.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                var keys: ArrayList([]const u8) = .empty;
                var tokens = std.mem.tokenizeScalar(u8, keys_text, ',');
                while (tokens.next()) |raw_key| {
                    const trimmed_key = std.mem.trim(u8, raw_key, " \t");
                    if (trimmed_key.len == 0) continue;
                    if (input_actions.keyFromName(trimmed_key) == null) return error.InvalidAssetEntry;
                    try keys.append(project.arena.allocator(), try project.arena.allocator().dupe(u8, trimmed_key));
                }
                if (keys.items.len == 0) return error.InvalidAssetEntry;
                try project.input_actions.append(project.arena.allocator(), .{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .keys = try keys.toOwnedSlice(project.arena.allocator()),
                });
            } else if (std.mem.eql(u8, key, "prefab")) {
                const inner_equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidAssetEntry;
                const name = std.mem.trim(u8, value[0..inner_equals], " \t");
                const path = std.mem.trim(u8, value[inner_equals + 1 ..], " \t");
                if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
                for (project.prefabs.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                try project.prefabs.append(project.arena.allocator(), .{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .path = try project.arena.allocator().dupe(u8, path),
                });
            } else if (std.mem.eql(u8, key, "animation")) {
                const inner_equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.InvalidAssetEntry;
                const name = std.mem.trim(u8, value[0..inner_equals], " \t");
                const path = std.mem.trim(u8, value[inner_equals + 1 ..], " \t");
                if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
                for (project.animations.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                try project.animations.append(project.arena.allocator(), .{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .path = try project.arena.allocator().dupe(u8, path),
                });
            } else if (std.mem.eql(u8, key, "texture") or std.mem.eql(u8, key, "mesh") or std.mem.eql(u8, key, "sound") or std.mem.eql(u8, key, "font")) {
                const bar = std.mem.indexOfScalar(u8, value, '|');
                const asset_value = if (bar) |index| std.mem.trim(u8, value[0..index], " \t") else value;
                const options_text = if (bar) |index| std.mem.trim(u8, value[index + 1 ..], " \t") else null;
                const inner_equals = std.mem.indexOfScalar(u8, asset_value, '=') orelse return error.InvalidAssetEntry;
                const name = std.mem.trim(u8, asset_value[0..inner_equals], " \t");
                const path = std.mem.trim(u8, asset_value[inner_equals + 1 ..], " \t");
                if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
                var import_options = MeshImportOptions{};
                if (options_text) |raw_options| {
                    if (!std.mem.eql(u8, key, "mesh") or raw_options.len == 0) return error.InvalidAssetOption;
                    const option_equals = std.mem.indexOfScalar(u8, raw_options, '=') orelse return error.InvalidAssetOption;
                    const option_key = std.mem.trim(u8, raw_options[0..option_equals], " \t");
                    const option_value = std.mem.trim(u8, raw_options[option_equals + 1 ..], " \t");
                    const number = std.fmt.parseFloat(f32, option_value) catch return error.InvalidAssetOption;
                    if (!std.math.isFinite(number) or number <= 0) return error.InvalidAssetOption;
                    if (std.mem.eql(u8, option_key, "scale")) {
                        import_options.scale = number;
                    } else if (std.mem.eql(u8, option_key, "fit")) {
                        import_options.fit = number;
                    } else {
                        return error.InvalidAssetOption;
                    }
                }
                const entry = SourceAsset{
                    .name = try project.arena.allocator().dupe(u8, name),
                    .path = try project.arena.allocator().dupe(u8, path),
                    .import = import_options,
                };
                const list = if (std.mem.eql(u8, key, "texture"))
                    &project.textures
                else if (std.mem.eql(u8, key, "mesh"))
                    &project.meshes
                else if (std.mem.eql(u8, key, "sound"))
                    &project.sounds
                else
                    &project.fonts;
                for (list.items) |existing| {
                    if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
                }
                try list.append(project.arena.allocator(), entry);
            } else {
                return error.UnknownProjectKey;
            }
        }
        if (!saw_header) return error.MissingProjectHeader;
        return project;
    }

    pub fn encode(self: *const Project, allocator: Allocator) ![]u8 {
        var output: ArrayList(u8) = .empty;
        errdefer output.deinit(allocator);
        try output.appendSlice(allocator, "loomis_project = " ++ format_version ++ "\n");
        if (self.name.len != 0) try output.print(allocator, "name = {s}\n", .{self.name});
        for (self.scenes.items) |path| try output.print(allocator, "scene = {s}\n", .{path});
        for (self.scripts.items) |script| try output.print(allocator, "script = {s} = {s}\n", .{ script.name, script.path });
        for (self.models.items) |asset| try output.print(allocator, "model = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.prefabs.items) |asset| try output.print(allocator, "prefab = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.animations.items) |asset| try output.print(allocator, "animation = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.data_schemas.items) |asset| try output.print(allocator, "dataschema = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.data_tables.items) |asset| try output.print(allocator, "data = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.scenarios.items) |asset| try output.print(allocator, "scenario = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.input_actions.items) |action| {
            try output.print(allocator, "input_action = {s} = ", .{action.name});
            for (action.keys, 0..) |key_name, index| {
                if (index != 0) try output.appendSlice(allocator, ", ");
                try output.appendSlice(allocator, key_name);
            }
            try output.append(allocator, '\n');
        }
        for (self.textures.items) |asset| try output.print(allocator, "texture = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.tilesets.items) |asset| try output.print(allocator, "tileset = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.tilemaps.items) |asset| try output.print(allocator, "tilemap = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.levels.items) |asset| try output.print(allocator, "level = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.meshes.items) |asset| {
            try output.print(allocator, "mesh = {s} = {s}", .{ asset.name, asset.path });
            if (asset.import.fit) |fit| {
                try output.print(allocator, " | fit = {d}", .{fit});
            } else if (asset.import.scale != 1.0) {
                try output.print(allocator, " | scale = {d}", .{asset.import.scale});
            }
            try output.append(allocator, '\n');
        }
        for (self.sounds.items) |asset| try output.print(allocator, "sound = {s} = {s}\n", .{ asset.name, asset.path });
        for (self.fonts.items) |asset| try output.print(allocator, "font = {s} = {s}\n", .{ asset.name, asset.path });
        return output.toOwnedSlice(allocator);
    }

    pub fn findModel(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.models.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findPrefab(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.prefabs.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findAnimation(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.animations.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findTexture(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.textures.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findMesh(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.meshes.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findSound(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.sounds.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findFont(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.fonts.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findTileset(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.tilesets.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findTilemap(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.tilemaps.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    pub fn findLevel(self: *const Project, name: []const u8) ?*const SourceAsset {
        for (self.levels.items) |*asset| if (std.mem.eql(u8, asset.name, name)) return asset;
        return null;
    }

    /// Register a level asset entry if the manifest does not already declare it. Returns true
    /// when the manifest changed.
    pub fn ensureLevelAsset(self: *Project, name: []const u8, path: []const u8) !bool {
        if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
        for (self.levels.items) |existing| {
            if (std.mem.eql(u8, existing.name, name)) return !std.mem.eql(u8, existing.path, path);
        }
        const allocator = self.arena.allocator();
        try self.levels.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .path = try allocator.dupe(u8, path),
        });
        return true;
    }

    /// Register a tileset or tilemap asset entry if the manifest does not already declare it.
    /// Returns true when the manifest changed.
    pub fn ensureTileAsset(self: *Project, kind: TileAssetKind, name: []const u8, path: []const u8) !bool {
        if (name.len == 0 or path.len == 0) return error.InvalidAssetEntry;
        for (self.tilesets.items) |existing| {
            if (std.mem.eql(u8, existing.name, name)) {
                return !std.mem.eql(u8, existing.path, path) and kind == .tileset;
            }
        }
        for (self.tilemaps.items) |existing| {
            if (std.mem.eql(u8, existing.name, name)) {
                return !std.mem.eql(u8, existing.path, path) and kind == .tilemap;
            }
        }
        const allocator = self.arena.allocator();
        const entry = SourceAsset{
            .name = try allocator.dupe(u8, name),
            .path = try allocator.dupe(u8, path),
        };
        switch (kind) {
            .tileset => try self.tilesets.append(allocator, entry),
            .tilemap => try self.tilemaps.append(allocator, entry),
        }
        return true;
    }
};

pub const TileAssetKind = enum {
    tileset,
    tilemap,
};

const testing = std.testing;

test "project manifest parses, encodes, and finds assets" {
    const source =
        \\# sample project
        \\loomis_project = 1
        \\name = Sandbox
        \\scene = scenes/main.scene
        \\script = scripts/player.luau
        \\texture = tiles = assets/tiles.ppm
        \\texture = font = assets/font.pgm
        \\mesh = cube = assets/cube.obj
        \\mesh = crate = assets/crate.stl | scale = 0.001
        \\mesh = hero = assets/hero.obj | fit = 1.75
        \\prefab = door = prefabs/door.lprefab
        \\animation = bob = animations/bob.lanim
        \\dataschema = item = data/item.ldschema
        \\data = items = data/items.ldata
        \\scenario = pickup_flow = scenarios/pickup_flow.lscenario
        \\sound = blip = assets/blip.ogg
        \\font = ui = assets/ui.ttf
        \\tileset = tiles = assets/tiles.png
        \\tilemap = map = scenes/map.tm
        \\level = hospital = levels/hospital.llevel
    ;
    var project = try Project.parse(testing.allocator, source);
    defer project.deinit();
    try testing.expectEqualStrings("Sandbox", project.name);
    try testing.expectEqual(@as(usize, 1), project.scenes.items.len);
    try testing.expectEqualStrings("player", project.scripts.items[0].name);
    try testing.expectEqualStrings("scripts/player.luau", project.scripts.items[0].path);
    try testing.expectEqualStrings("assets/font.pgm", project.findTexture("font").?.path);
    try testing.expectEqualStrings("assets/cube.obj", project.findMesh("cube").?.path);
    try testing.expectEqual(@as(f32, 0.001), project.findMesh("crate").?.import.scale);
    try testing.expectEqual(@as(?f32, 1.75), project.findMesh("hero").?.import.fit);
    try testing.expectEqualStrings("assets/blip.ogg", project.findSound("blip").?.path);
    try testing.expectEqualStrings("assets/tiles.png", project.findTileset("tiles").?.path);
    try testing.expectEqualStrings("scenes/map.tm", project.findTilemap("map").?.path);
    try testing.expectEqualStrings("levels/hospital.llevel", project.findLevel("hospital").?.path);
    try testing.expectEqualStrings("prefabs/door.lprefab", project.findPrefab("door").?.path);
    try testing.expectEqualStrings("animations/bob.lanim", project.findAnimation("bob").?.path);
    try testing.expectEqualStrings("assets/ui.ttf", project.findFont("ui").?.path);
    try testing.expectEqualStrings("data/item.ldschema", project.data_schemas.items[0].path);
    try testing.expectEqualStrings("data/items.ldata", project.data_tables.items[0].path);
    try testing.expectEqualStrings("scenarios/pickup_flow.lscenario", project.scenarios.items[0].path);
    try testing.expect(project.findTexture("missing") == null);

    const encoded = try project.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    var reparsed = try Project.parse(testing.allocator, encoded);
    defer reparsed.deinit();
    try testing.expectEqualStrings("assets/tiles.png", reparsed.findTileset("tiles").?.path);
    try testing.expectEqualStrings("scenes/map.tm", reparsed.findTilemap("map").?.path);
    try testing.expectEqualStrings("levels/hospital.llevel", reparsed.findLevel("hospital").?.path);
    try testing.expectEqualStrings("prefabs/door.lprefab", reparsed.findPrefab("door").?.path);
    try testing.expectEqualStrings("animations/bob.lanim", reparsed.findAnimation("bob").?.path);
    try testing.expectEqualStrings("assets/ui.ttf", reparsed.findFont("ui").?.path);
    try testing.expectEqualStrings("data/items.ldata", reparsed.data_tables.items[0].path);
    try testing.expectEqualStrings("scenarios/pickup_flow.lscenario", reparsed.scenarios.items[0].path);
    const encoded_again = try reparsed.encode(testing.allocator);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);
}

test "project manifest rejects malformed or conflicting entries" {
    try testing.expectError(error.MissingProjectHeader, Project.parse(testing.allocator, "name = X\n"));
    try testing.expectError(error.UnsupportedProjectVersion, Project.parse(testing.allocator, "loomis_project = 3\n"));
    try testing.expectError(error.InvalidProjectLine, Project.parse(testing.allocator, "loomis_project = 1\nbroken\n"));
    try testing.expectError(error.InvalidAssetEntry, Project.parse(testing.allocator, "loomis_project = 1\ntexture = missing_separator\n"));
    try testing.expectError(error.DuplicateAssetName, Project.parse(testing.allocator, "loomis_project = 1\ntexture = a = x.ppm\ntexture = a = y.ppm\n"));
    try testing.expectError(error.UnknownProjectKey, Project.parse(testing.allocator, "loomis_project = 1\nmystery = 1\n"));
    try testing.expectError(error.InvalidAssetOption, Project.parse(testing.allocator, "loomis_project = 1\ntexture = a = x.ppm | scale = 2\n"));
    try testing.expectError(error.InvalidAssetOption, Project.parse(testing.allocator, "loomis_project = 1\nmesh = a = x.obj | scale = 0\n"));
    try testing.expectError(error.InvalidAssetOption, Project.parse(testing.allocator, "loomis_project = 1\nmesh = a = x.obj | mystery = 1\n"));
}
