//! Project sessions and play-mode worlds.
//!
//! A `ProjectSession` owns the parsed `loomis.project` manifest plus every declared scene
//! document, tracks authoring dirty state, and saves scenes/manifest back to a project folder.
//! A `PlaySession` starts a fresh runtime ECS world from the active scene document and
//! reconciles it through `scene_runtime`; gameplay mutations stay in that forked world and are
//! discarded on stop, never written back into the authored document.

const std = @import("std");
const Id = @import("../core/id.zig").Id;
const project = @import("manifest.zig");
const model = @import("../model.zig");
const scene_document = @import("../scene_document.zig");
const scene_runtime = @import("../scene_runtime.zig");
const tile_assets = @import("../tile_assets.zig");
const level_geometry = @import("../level_geometry.zig");
const prefab = @import("../prefab.zig");
const data_assets = @import("../data_assets.zig");
const scenario_mod = @import("scenario.zig");
const animation_mod = @import("../animation.zig");
const world_mod = @import("../ecs/world.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const World = world_mod.World;

pub const max_file_bytes = 64 * 1024 * 1024;

pub const SessionError = error{
    InvalidScenePath,
    DuplicateScenePath,
    SceneIndexOutOfBounds,
    NoActiveScene,
    MissingProjectDirectory,
    AlreadyPlaying,
    NotPlaying,
} || scene_document.Error;

pub const SceneEntry = struct {
    path: []u8,
    document: scene_document.SceneDocument,
    dirty: bool = false,
};

pub const TileAssetEntry = struct {
    name: []u8,
    path: []u8,
    bytes: []const u8,
    dirty: bool = false,
    owns_bytes: bool = false,
};

/// Receives the project-relative path after a session save writes a file to disk. Hosts with
/// a mirrored project folder (for example Android's Storage Access Framework copy) use this
/// to write the same file back to the user's real folder.
pub const WriteObserver = struct {
    context: ?*anyopaque = null,
    callback: *const fn (?*anyopaque, []const u8) void,
};

pub const ProjectSession = struct {
    allocator: Allocator,
    manifest: project.Project,
    definitions: []const model.Definition,
    scenes: ArrayList(SceneEntry) = .empty,
    tilesets: ArrayList(TileAssetEntry) = .empty,
    tilemaps: ArrayList(TileAssetEntry) = .empty,
    levels: ArrayList(TileAssetEntry) = .empty,
    prefabs: ArrayList(prefab.Source) = .empty,
    data: data_assets.Store,
    scenarios: ArrayList(scenario_mod.ScenarioAsset) = .empty,
    animations: ArrayList(animation_mod.ClipAsset) = .empty,
    active_scene: usize = 0,
    project_dir: ?[]u8 = null,
    manifest_dirty: bool = false,
    write_observer: ?WriteObserver = null,

    /// Register a host callback invoked after each successful project file write.
    pub fn setWriteObserver(self: *ProjectSession, observer: ?WriteObserver) void {
        self.write_observer = observer;
    }

    /// Take ownership of a parsed manifest. Callers must not deinit `manifest` afterwards.
    pub fn init(allocator: Allocator, manifest: project.Project, definitions: []const model.Definition) ProjectSession {
        return .{
            .allocator = allocator,
            .manifest = manifest,
            .definitions = definitions,
            .data = data_assets.Store.init(allocator),
        };
    }

    pub fn deinit(self: *ProjectSession) void {
        for (self.scenes.items) |*entry| {
            self.allocator.free(entry.path);
            entry.document.deinit();
        }
        for (self.tilesets.items) |*entry| {
            self.allocator.free(entry.name);
            self.allocator.free(entry.path);
            if (entry.owns_bytes) self.allocator.free(entry.bytes);
        }
        for (self.tilemaps.items) |*entry| {
            self.allocator.free(entry.name);
            self.allocator.free(entry.path);
            if (entry.owns_bytes) self.allocator.free(entry.bytes);
        }
        for (self.levels.items) |*entry| {
            self.allocator.free(entry.name);
            self.allocator.free(entry.path);
            if (entry.owns_bytes) self.allocator.free(entry.bytes);
        }
        for (self.prefabs.items) |*source| source.deinit(self.allocator);
        for (self.scenarios.items) |*scenario| scenario.deinit();
        for (self.animations.items) |*asset| asset.deinit();
        self.data.deinit();
        self.scenarios.deinit(self.allocator);
        self.animations.deinit(self.allocator);
        self.scenes.deinit(self.allocator);
        self.tilesets.deinit(self.allocator);
        self.tilemaps.deinit(self.allocator);
        self.levels.deinit(self.allocator);
        self.prefabs.deinit(self.allocator);
        if (self.project_dir) |directory| self.allocator.free(directory);
        self.manifest.deinit();
        self.* = undefined;
    }

    /// Load `loomis.project` and every scene it declares from `project_dir` (relative to cwd or
    /// absolute). Missing or malformed scenes fail the open rather than yielding a partial
    /// session.
    pub fn open(
        allocator: Allocator,
        io: std.Io,
        project_dir: []const u8,
        definitions: []const model.Definition,
    ) !ProjectSession {
        const manifest_path = try std.fs.path.join(allocator, &.{ project_dir, "loomis.project" });
        defer allocator.free(manifest_path);
        const manifest_bytes = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path, allocator, .limited(max_file_bytes));
        defer allocator.free(manifest_bytes);

        const manifest = try project.Project.parse(allocator, manifest_bytes);
        var session = ProjectSession.init(allocator, manifest, definitions);
        errdefer session.deinit();
        session.project_dir = try allocator.dupe(u8, project_dir);

        // Load declared tileset and tilemap assets, failing the open when a declared file
        // is missing (decode happens in the runtime).
        for (session.manifest.tilesets.items) |asset| {
            _ = try session.loadTileAssetKind(asset.name, asset.path, io, .tileset);
        }
        for (session.manifest.tilemaps.items) |asset| {
            _ = try session.loadTileAssetKind(asset.name, asset.path, io, .tilemap);
        }
        for (session.manifest.levels.items) |asset| {
            try session.loadLevelAsset(asset.name, asset.path, io);
        }
        for (session.manifest.prefabs.items) |asset| {
            const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
            defer allocator.free(full_path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(max_file_bytes)) catch try allocator.dupe(u8, "");
            defer allocator.free(bytes);
            var source = try prefab.makeSource(session.allocator, asset.name, asset.path, bytes, definitions);
            errdefer source.deinit(session.allocator);
            try session.prefabs.append(session.allocator, source);
        }
        for (session.manifest.data_schemas.items) |asset| {
            const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
            defer allocator.free(full_path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(max_file_bytes)) catch try allocator.dupe(u8, "");
            defer allocator.free(bytes);
            _ = try session.addDataSchemaSource(asset.name, asset.path, bytes);
        }
        for (session.manifest.data_tables.items) |asset| {
            const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
            defer allocator.free(full_path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(max_file_bytes)) catch try allocator.dupe(u8, "");
            defer allocator.free(bytes);
            _ = try session.addDataTableSource(asset.name, asset.path, bytes);
        }
        for (session.manifest.scenarios.items) |asset| {
            const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
            defer allocator.free(full_path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(max_file_bytes)) catch try allocator.dupe(u8, "");
            defer allocator.free(bytes);
            _ = try session.addScenarioSource(asset.name, asset.path, bytes);
        }
        for (session.manifest.animations.items) |asset| {
            const full_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
            defer allocator.free(full_path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(max_file_bytes)) catch try allocator.dupe(u8, "");
            defer allocator.free(bytes);
            _ = try session.addAnimationSource(asset.name, asset.path, bytes);
        }

        const scene_count = session.manifest.scenes.items.len;
        var index: usize = 0;
        while (index < scene_count) : (index += 1) {
            const scene_path = session.manifest.scenes.items[index];
            const full_path = try std.fs.path.join(allocator, &.{ project_dir, scene_path });
            defer allocator.free(full_path);
            const scene_bytes = try std.Io.Dir.cwd().readFileAlloc(io, full_path, allocator, .limited(max_file_bytes));
            defer allocator.free(scene_bytes);
            var document = try scene_document.decode(allocator, scene_bytes, definitions);
            errdefer document.deinit();
            _ = try session.addScene(scene_path, document);
        }
        session.active_scene = 0;
        session.manifest_dirty = false;
        return session;
    }

    /// Add a scene document to the session (taking ownership on success) and ensure its path
    /// is present in the manifest.
    pub fn addScene(self: *ProjectSession, path: []const u8, document: scene_document.SceneDocument) SessionError!usize {
        if (path.len == 0) return error.InvalidScenePath;
        if (self.findSceneIndex(path) != null) return error.DuplicateScenePath;
        var manifest_has_path = false;
        for (self.manifest.scenes.items) |existing| {
            if (std.mem.eql(u8, existing, path)) {
                manifest_has_path = true;
                break;
            }
        }
        if (!manifest_has_path) {
            const manifest_allocator = self.manifest.arena.allocator();
            try self.manifest.scenes.append(manifest_allocator, try manifest_allocator.dupe(u8, path));
            self.manifest_dirty = true;
        }
        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);
        try self.scenes.append(self.allocator, .{ .path = owned_path, .document = document, .dirty = false });
        return self.scenes.items.len - 1;
    }

    pub fn loadSceneBytes(self: *ProjectSession, path: []const u8, bytes: []const u8) !usize {
        var document = try scene_document.decode(self.allocator, bytes, self.definitions);
        errdefer document.deinit();
        return self.addScene(path, document);
    }

    fn classifyTileAsset(self: *const ProjectSession, name: []const u8, bytes: []const u8) project.TileAssetKind {
        if (self.manifest.findTileset(name) != null) return .tileset;
        if (self.manifest.findTilemap(name) != null) return .tilemap;
        if (std.mem.startsWith(u8, bytes, tile_assets.tileset_magic)) return .tileset;
        if (std.mem.startsWith(u8, bytes, tile_assets.tilemap_magic)) return .tilemap;
        return if (std.mem.eql(u8, name, "tileset")) .tileset else .tilemap;
    }

    fn loadTileAssetKind(
        self: *ProjectSession,
        name: []const u8,
        path: []const u8,
        io: std.Io,
        kind: project.TileAssetKind,
    ) !void {
        if (name.len == 0 or path.len == 0) return error.InvalidScenePath;
        const directory = self.project_dir orelse return error.MissingProjectDirectory;
        const full_path = try std.fs.path.join(self.allocator, &.{ directory, path });
        defer self.allocator.free(full_path);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, full_path, self.allocator, .limited(max_file_bytes));
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);
        const entry = TileAssetEntry{ .name = owned_name, .path = owned_path, .bytes = bytes, .owns_bytes = true };
        switch (kind) {
            .tileset => try self.tilesets.append(self.allocator, entry),
            .tilemap => try self.tilemaps.append(self.allocator, entry),
        }
    }

    pub fn loadTileAsset(
        self: *ProjectSession,
        name: []const u8,
        path: []const u8,
        io: std.Io,
    ) !void {
        if (name.len == 0 or path.len == 0) return error.InvalidScenePath;
        const directory = self.project_dir orelse return error.MissingProjectDirectory;
        const full_path = try std.fs.path.join(self.allocator, &.{ directory, path });
        defer self.allocator.free(full_path);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, full_path, self.allocator, .limited(max_file_bytes));
        const kind = self.classifyTileAsset(name, bytes);
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);
        const entry = TileAssetEntry{ .name = owned_name, .path = owned_path, .bytes = bytes, .owns_bytes = true };
        switch (kind) {
            .tileset => try self.tilesets.append(self.allocator, entry),
            .tilemap => try self.tilemaps.append(self.allocator, entry),
        }
    }

    fn addTileAssetKind(
        self: *ProjectSession,
        name: []const u8,
        path: []const u8,
        bytes: []const u8,
        kind: project.TileAssetKind,
    ) !void {
        if (name.len == 0 or path.len == 0 or bytes.len == 0) return error.InvalidScenePath;
        if (self.findTileAsset(name) != null) return;
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);
        const owned_bytes = try self.allocator.dupe(u8, bytes);
        errdefer self.allocator.free(owned_bytes);
        const entry = TileAssetEntry{ .name = owned_name, .path = owned_path, .bytes = owned_bytes, .owns_bytes = true };
        switch (kind) {
            .tileset => try self.tilesets.append(self.allocator, entry),
            .tilemap => try self.tilemaps.append(self.allocator, entry),
        }
        if (try self.manifest.ensureTileAsset(kind, name, path)) self.manifest_dirty = true;
    }

    pub fn addTileAsset(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !void {
        const kind = self.classifyTileAsset(name, bytes);
        try self.addTileAssetKind(name, path, bytes, kind);
    }

    pub fn addTilesetAsset(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !void {
        if (!std.mem.startsWith(u8, bytes, tile_assets.tileset_magic)) return error.InvalidTileset;
        try self.addTileAssetKind(name, path, bytes, .tileset);
    }

    pub fn addTilemapAsset(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !void {
        if (!std.mem.startsWith(u8, bytes, tile_assets.tilemap_magic)) return error.InvalidTilemap;
        try self.addTileAssetKind(name, path, bytes, .tilemap);
    }

    /// Find a stored tile asset entry by manifest name.
    pub fn findTileAsset(self: *const ProjectSession, name: []const u8) ?*TileAssetEntry {
        for (self.tilesets.items) |*entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        for (self.tilemaps.items) |*entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        return null;
    }

    pub fn findTileAssetEntry(self: *ProjectSession, name: []const u8) ?*TileAssetEntry {
        for (self.tilesets.items) |*entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        for (self.tilemaps.items) |*entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        return null;
    }

    /// Replace stored tile asset bytes with an owned copy and mark the asset dirty.
    pub fn replaceTileAssetBytes(self: *ProjectSession, name: []const u8, bytes: []const u8) !void {
        const entry = self.findTileAssetEntry(name) orelse return error.TileAssetNotFound;
        const owned = try self.allocator.dupe(u8, bytes);
        if (entry.owns_bytes) self.allocator.free(entry.bytes);
        entry.bytes = owned;
        entry.owns_bytes = true;
        entry.dirty = true;
    }

    pub fn markTileAssetDirty(self: *ProjectSession, name: []const u8) void {
        if (self.findTileAssetEntry(name)) |entry| entry.dirty = true;
    }

    pub fn markTileAssetClean(self: *ProjectSession, name: []const u8) void {
        if (self.findTileAssetEntry(name)) |entry| entry.dirty = false;
    }

    pub fn dirtyTileAssetCount(self: *const ProjectSession) usize {
        var count: usize = 0;
        for (self.tilesets.items) |entry| if (entry.dirty) {
            count += 1;
        };
        for (self.tilemaps.items) |entry| if (entry.dirty) {
            count += 1;
        };
        return count;
    }

    pub fn saveTileAsset(self: *ProjectSession, io: std.Io, name: []const u8) !void {
        const entry = self.findTileAssetEntry(name) orelse return error.TileAssetNotFound;
        try self.writeProjectFile(io, entry.path, entry.bytes);
        entry.dirty = false;
    }

    pub fn saveTileAssets(self: *ProjectSession, io: std.Io) !void {
        for (self.tilesets.items) |*entry| {
            try self.writeProjectFile(io, entry.path, entry.bytes);
            entry.dirty = false;
        }
        for (self.tilemaps.items) |*entry| {
            try self.writeProjectFile(io, entry.path, entry.bytes);
            entry.dirty = false;
        }
    }

    pub fn encodeTileAsset(self: *ProjectSession, name: []const u8) ![]u8 {
        const entry = self.findTileAssetEntry(name) orelse return error.TileAssetNotFound;
        return self.allocator.dupe(u8, entry.bytes);
    }

    fn loadLevelAsset(self: *ProjectSession, name: []const u8, path: []const u8, io: std.Io) !void {
        if (name.len == 0 or path.len == 0) return error.InvalidScenePath;
        const directory = self.project_dir orelse return error.MissingProjectDirectory;
        const full_path = try std.fs.path.join(self.allocator, &.{ directory, path });
        defer self.allocator.free(full_path);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, full_path, self.allocator, .limited(max_file_bytes));
        errdefer self.allocator.free(bytes);
        // Validate the asset up front so a broken level fails project open cleanly.
        var level = level_geometry.decode(self.allocator, bytes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidLevelAsset,
        };
        level.deinit();
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);
        try self.levels.append(self.allocator, .{
            .name = owned_name,
            .path = owned_path,
            .bytes = bytes,
            .owns_bytes = true,
        });
    }

    pub fn findLevelAsset(self: *const ProjectSession, name: []const u8) ?*TileAssetEntry {
        for (self.levels.items) |*entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        return null;
    }

    pub fn findLevelAssetConst(self: *const ProjectSession, name: []const u8) ?*const TileAssetEntry {
        for (self.levels.items) |*entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        return null;
    }

    pub fn addLevelAsset(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !void {
        if (name.len == 0 or path.len == 0 or bytes.len == 0) return error.InvalidScenePath;
        var level = level_geometry.decode(self.allocator, bytes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidLevelAsset,
        };
        level.deinit();
        if (self.findLevelAsset(name) != null) return error.DuplicateAssetName;
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);
        const owned_bytes = try self.allocator.dupe(u8, bytes);
        errdefer self.allocator.free(owned_bytes);
        try self.levels.append(self.allocator, .{
            .name = owned_name,
            .path = owned_path,
            .bytes = owned_bytes,
            .owns_bytes = true,
        });
        if (try self.manifest.ensureLevelAsset(name, path)) self.manifest_dirty = true;
    }

    pub fn replaceLevelAssetBytes(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !void {
        var level = level_geometry.decode(self.allocator, bytes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidLevelAsset,
        };
        level.deinit();
        if (self.findLevelAsset(name)) |entry| {
            const owned = try self.allocator.dupe(u8, bytes);
            if (entry.owns_bytes) self.allocator.free(entry.bytes);
            entry.bytes = owned;
            entry.owns_bytes = true;
            entry.dirty = true;
            if (path.len != 0 and !std.mem.eql(u8, entry.path, path)) {
                const owned_path = try self.allocator.dupe(u8, path);
                self.allocator.free(entry.path);
                entry.path = owned_path;
            }
            return;
        }
        try self.addLevelAsset(name, path, bytes);
    }

    pub fn markLevelAssetDirty(self: *ProjectSession, name: []const u8) void {
        if (self.findLevelAsset(name)) |entry| entry.dirty = true;
    }

    pub fn markLevelAssetClean(self: *ProjectSession, name: []const u8) void {
        if (self.findLevelAsset(name)) |entry| entry.dirty = false;
    }

    pub fn dirtyLevelAssetCount(self: *const ProjectSession) usize {
        var count: usize = 0;
        for (self.levels.items) |entry| if (entry.dirty) {
            count += 1;
        };
        return count;
    }

    pub fn saveLevelAsset(self: *ProjectSession, io: std.Io, name: []const u8) !void {
        const entry = self.findLevelAsset(name) orelse return error.LevelAssetNotFound;
        try self.writeProjectFile(io, entry.path, entry.bytes);
        entry.dirty = false;
    }

    pub fn saveLevelAssets(self: *ProjectSession, io: std.Io) !void {
        for (self.levels.items) |*entry| {
            if (!entry.dirty) continue;
            try self.writeProjectFile(io, entry.path, entry.bytes);
            entry.dirty = false;
        }
    }

    pub fn encodeLevelAsset(self: *ProjectSession, name: []const u8) ![]u8 {
        const entry = self.findLevelAsset(name) orelse return error.LevelAssetNotFound;
        return self.allocator.dupe(u8, entry.bytes);
    }

    pub fn findPrefab(self: *ProjectSession, name: []const u8) ?*prefab.Source {
        for (self.prefabs.items) |*source| {
            if (std.mem.eql(u8, source.name, name)) return source;
        }
        return null;
    }

    pub fn findPrefabConst(self: *const ProjectSession, name: []const u8) ?*const prefab.Source {
        for (self.prefabs.items) |*source| {
            if (std.mem.eql(u8, source.name, name)) return source;
        }
        return null;
    }

    /// Take ownership of a prefab source and register its manifest entry if needed.
    pub fn addPrefabSource(self: *ProjectSession, source: prefab.Source) !usize {
        for (self.prefabs.items) |existing| {
            if (std.mem.eql(u8, existing.name, source.name)) return error.DuplicateAssetName;
        }
        var manifest_has_path = false;
        for (self.manifest.prefabs.items) |existing| {
            if (!std.mem.eql(u8, existing.name, source.name)) continue;
            manifest_has_path = true;
            break;
        }
        if (!manifest_has_path) {
            const manifest_allocator = self.manifest.arena.allocator();
            try self.manifest.prefabs.append(manifest_allocator, .{
                .name = try manifest_allocator.dupe(u8, source.name),
                .path = try manifest_allocator.dupe(u8, source.path),
            });
            self.manifest_dirty = true;
        }
        try self.prefabs.append(self.allocator, source);
        return self.prefabs.items.len - 1;
    }

    pub fn markPrefabDirty(self: *ProjectSession, name: []const u8) void {
        if (self.findPrefab(name)) |source| source.dirty = true;
    }

    pub fn markPrefabClean(self: *ProjectSession, name: []const u8) void {
        if (self.findPrefab(name)) |source| source.dirty = false;
    }

    pub fn dirtyPrefabCount(self: *const ProjectSession) usize {
        var count: usize = 0;
        for (self.prefabs.items) |source| {
            if (source.dirty) count += 1;
        }
        return count;
    }

    pub fn encodePrefab(self: *ProjectSession, name: []const u8) ![]u8 {
        const source = self.findPrefabConst(name) orelse return error.PrefabNotFound;
        if (source.status != .ok) return error.PrefabUnavailable;
        return prefab.encodeSource(self.allocator, source, self.definitions);
    }

    pub fn savePrefab(self: *ProjectSession, io: std.Io, name: []const u8) !void {
        const source = self.findPrefab(name) orelse return error.PrefabNotFound;
        if (source.status != .ok) return error.PrefabUnavailable;
        const bytes = try prefab.encodeSource(self.allocator, source, self.definitions);
        defer self.allocator.free(bytes);
        try self.writeProjectFile(io, source.path, bytes);
        source.dirty = false;
    }

    pub fn savePrefabs(self: *ProjectSession, io: std.Io) !void {
        for (self.prefabs.items) |*source| {
            if (source.status != .ok) continue;
            const bytes = try prefab.encodeSource(self.allocator, source, self.definitions);
            defer self.allocator.free(bytes);
            try self.writeProjectFile(io, source.path, bytes);
            source.dirty = false;
        }
    }

    pub fn addDataSchemaSource(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !usize {
        return self.data.addSchemaBytes(name, path, bytes);
    }

    pub fn addDataTableSource(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !usize {
        return self.data.addTableBytes(name, path, bytes);
    }

    pub fn addScenarioSource(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !usize {
        for (self.scenarios.items) |existing| {
            if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
        }
        var asset = try scenario_mod.ScenarioAsset.init(self.allocator, name, path, bytes);
        errdefer asset.deinit();
        try self.scenarios.append(self.allocator, asset);
        return self.scenarios.items.len - 1;
    }

    pub fn findScenarioIndex(self: *const ProjectSession, name: []const u8) ?usize {
        for (self.scenarios.items, 0..) |scenario, index| {
            if (std.mem.eql(u8, scenario.name, name)) return index;
        }
        return null;
    }

    pub fn findScenario(self: *ProjectSession, name: []const u8) ?*scenario_mod.ScenarioAsset {
        const index = self.findScenarioIndex(name) orelse return null;
        return &self.scenarios.items[index];
    }

    pub fn findScenarioConst(self: *const ProjectSession, name: []const u8) ?*const scenario_mod.ScenarioAsset {
        const index = self.findScenarioIndex(name) orelse return null;
        return &self.scenarios.items[index];
    }

    pub fn addAnimationSource(self: *ProjectSession, name: []const u8, path: []const u8, bytes: []const u8) !usize {
        for (self.animations.items) |existing| {
            if (std.mem.eql(u8, existing.name, name)) return error.DuplicateAssetName;
        }
        var asset = try animation_mod.ClipAsset.init(self.allocator, name, path, bytes);
        errdefer asset.deinit();
        try self.animations.append(self.allocator, asset);
        return self.animations.items.len - 1;
    }

    pub fn findAnimationIndex(self: *const ProjectSession, name: []const u8) ?usize {
        for (self.animations.items, 0..) |asset, index| {
            if (std.mem.eql(u8, asset.name, name)) return index;
        }
        return null;
    }

    pub fn findAnimation(self: *ProjectSession, name: []const u8) ?*animation_mod.ClipAsset {
        const index = self.findAnimationIndex(name) orelse return null;
        return &self.animations.items[index];
    }

    pub fn findAnimationConst(self: *const ProjectSession, name: []const u8) ?*const animation_mod.ClipAsset {
        const index = self.findAnimationIndex(name) orelse return null;
        return &self.animations.items[index];
    }

    pub fn dirtyDataCount(self: *const ProjectSession) usize {
        var count = self.data.dirtyCount();
        for (self.scenarios.items) |scenario| if (scenario.dirty) {
            count += 1;
        };
        for (self.animations.items) |asset| if (asset.dirty) {
            count += 1;
        };
        return count;
    }

    pub fn saveDataAssets(self: *ProjectSession, io: std.Io) !void {
        for (self.data.schemas.items) |*schema| {
            if (schema.status != .ok or !schema.dirty) continue;
            const bytes = try schema.encode();
            defer self.allocator.free(bytes);
            try self.writeProjectFile(io, schema.path, bytes);
            schema.dirty = false;
        }
        for (self.data.tables.items) |*table| {
            if (table.status != .ok or !table.dirty) continue;
            const bytes = try table.encode();
            defer self.allocator.free(bytes);
            try self.writeProjectFile(io, table.path, bytes);
            table.dirty = false;
        }
        for (self.scenarios.items) |*scenario| {
            if (!scenario.dirty) continue;
            const bytes = try scenario.encode();
            defer self.allocator.free(bytes);
            try self.writeProjectFile(io, scenario.path, bytes);
            scenario.dirty = false;
        }
        for (self.animations.items) |*asset| {
            if (!asset.dirty) continue;
            const bytes = try asset.encode();
            defer self.allocator.free(bytes);
            try self.writeProjectFile(io, asset.path, bytes);
            asset.dirty = false;
        }
    }

    pub fn findSceneIndex(self: *const ProjectSession, path: []const u8) ?usize {
        for (self.scenes.items, 0..) |entry, index| {
            if (std.mem.eql(u8, entry.path, path)) return index;
        }
        return null;
    }

    pub fn findScene(self: *ProjectSession, path: []const u8) ?*SceneEntry {
        const index = self.findSceneIndex(path) orelse return null;
        return &self.scenes.items[index];
    }

    pub fn findSceneConst(self: *const ProjectSession, path: []const u8) ?*const SceneEntry {
        const index = self.findSceneIndex(path) orelse return null;
        return &self.scenes.items[index];
    }

    pub fn sceneCount(self: *const ProjectSession) usize {
        return self.scenes.items.len;
    }

    pub fn sceneEntry(self: *ProjectSession, index: usize) ?*SceneEntry {
        if (index >= self.scenes.items.len) return null;
        return &self.scenes.items[index];
    }

    pub fn sceneDocument(self: *ProjectSession, index: usize) ?*scene_document.SceneDocument {
        const entry = self.sceneEntry(index) orelse return null;
        return &entry.document;
    }

    pub fn setActive(self: *ProjectSession, index: usize) SessionError!void {
        if (index >= self.scenes.items.len) return error.SceneIndexOutOfBounds;
        self.active_scene = index;
    }

    pub fn setActivePath(self: *ProjectSession, path: []const u8) SessionError!void {
        const index = self.findSceneIndex(path) orelse return error.SceneIndexOutOfBounds;
        self.active_scene = index;
    }

    pub fn activeEntry(self: *ProjectSession) ?*SceneEntry {
        if (self.scenes.items.len == 0) return null;
        const index = @min(self.active_scene, self.scenes.items.len - 1);
        return &self.scenes.items[index];
    }

    pub fn activeDocument(self: *ProjectSession) ?*scene_document.SceneDocument {
        const entry = self.activeEntry() orelse return null;
        return &entry.document;
    }

    pub fn markSceneDirty(self: *ProjectSession, index: usize) SessionError!void {
        const entry = self.sceneEntry(index) orelse return error.SceneIndexOutOfBounds;
        entry.dirty = true;
    }

    pub fn markSceneClean(self: *ProjectSession, index: usize) SessionError!void {
        const entry = self.sceneEntry(index) orelse return error.SceneIndexOutOfBounds;
        entry.dirty = false;
    }

    pub fn setProjectDirectory(self: *ProjectSession, directory: []const u8) !void {
        if (self.project_dir) |existing| self.allocator.free(existing);
        self.project_dir = try self.allocator.dupe(u8, directory);
    }

    /// Replace an authored scene document from encoded scene bytes (used by the editor after
    /// state edits) and mark that scene dirty.
    pub fn replaceSceneBytes(self: *ProjectSession, index: usize, bytes: []const u8) !void {
        if (index >= self.scenes.items.len) return error.SceneIndexOutOfBounds;
        var document = try scene_document.decode(self.allocator, bytes, self.definitions);
        errdefer document.deinit();
        const entry = &self.scenes.items[index];
        entry.document.deinit();
        entry.document = document;
        entry.dirty = true;
    }

    pub fn markManifestDirty(self: *ProjectSession) void {
        self.manifest_dirty = true;
    }

    pub fn markManifestClean(self: *ProjectSession) void {
        self.manifest_dirty = false;
    }

    pub fn dirtySceneCount(self: *const ProjectSession) usize {
        var count: usize = 0;
        for (self.scenes.items) |entry| {
            if (entry.dirty) count += 1;
        }
        return count;
    }

    pub fn hasUnsavedChanges(self: *const ProjectSession) bool {
        return self.manifest_dirty or self.dirtySceneCount() > 0 or self.dirtyTileAssetCount() > 0 or self.dirtyLevelAssetCount() > 0 or self.dirtyPrefabCount() > 0 or self.dirtyDataCount() > 0;
    }

    pub fn encodeScene(self: *ProjectSession, index: usize) ![]u8 {
        const entry = self.sceneEntry(index) orelse return error.SceneIndexOutOfBounds;
        return scene_document.encode(self.allocator, &entry.document, self.definitions) catch |err| return err;
    }

    pub fn encodeManifest(self: *ProjectSession) ![]u8 {
        return self.manifest.encode(self.allocator) catch |err| return err;
    }

    fn writeProjectFile(self: *ProjectSession, io: std.Io, relative_path: []const u8, bytes: []const u8) !void {
        const project_dir = self.project_dir orelse return error.MissingProjectDirectory;
        const full_path = try std.fs.path.join(self.allocator, &.{ project_dir, relative_path });
        defer self.allocator.free(full_path);
        if (std.fs.path.dirname(full_path)) |parent| {
            if (parent.len > 0) try std.Io.Dir.cwd().createDirPath(io, parent);
        }
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = full_path, .data = bytes });
        if (self.write_observer) |observer| observer.callback(observer.context, relative_path);
    }

    pub fn saveScene(self: *ProjectSession, io: std.Io, index: usize) !void {
        const entry = self.sceneEntry(index) orelse return error.SceneIndexOutOfBounds;
        const bytes = try self.encodeScene(index);
        defer self.allocator.free(bytes);
        try self.writeProjectFile(io, entry.path, bytes);
        entry.dirty = false;
    }

    pub fn saveManifest(self: *ProjectSession, io: std.Io) !void {
        const bytes = try self.encodeManifest();
        defer self.allocator.free(bytes);
        try self.writeProjectFile(io, "loomis.project", bytes);
        self.manifest_dirty = false;
    }

    pub fn saveAll(self: *ProjectSession, io: std.Io) !void {
        for (self.scenes.items, 0..) |_, index| try self.saveScene(io, index);
        try self.saveTileAssets(io);
        try self.saveLevelAssets(io);
        try self.savePrefabs(io);
        try self.saveDataAssets(io);
        try self.saveManifest(io);
    }

    /// Start a fresh play-mode world from the active scene. Runtime changes never write back
    /// to this session's authored document.
    pub fn beginPlay(
        self: *ProjectSession,
        play: *PlaySession,
        binder: scene_runtime.ScriptBinder,
    ) !void {
        const entry = self.activeEntry() orelse return error.NoActiveScene;
        try play.start(&entry.document, self.definitions, self.prefabs.items, binder);
    }
};

/// One forked runtime world for play-in-editor. Ownership of the world and its scene bridge
/// lives here; stopping discards both.
pub const PlaySession = struct {
    allocator: Allocator,
    runtime: ?*Runtime = null,

    /// Play timing state. Reset on start/stop; paused freezes simulation time and script
    /// timers together (the editor runtime stops calling `scripts.frame` while paused).
    paused: bool = false,
    time_scale: f32 = 1.0,
    sim_elapsed: f32 = 0.0,

    /// One fixed simulation step (seconds of simulated time).
    pub const fixed_step: f32 = 1.0 / 60.0;

    pub const Runtime = struct {
        world: World,
        scene: scene_runtime.SceneRuntime,
        root_document: *const scene_document.SceneDocument,
        room_document: ?*const scene_document.SceneDocument = null,
    };

    pub fn init(allocator: Allocator) PlaySession {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *PlaySession) void {
        self.stop();
        self.* = undefined;
    }

    /// Reset play timing (used on start and on stop/restart).
    pub fn resetTiming(self: *PlaySession) void {
        self.paused = false;
        self.time_scale = 1.0;
        self.sim_elapsed = 0.0;
    }

    pub fn isPaused(self: *const PlaySession) bool {
        return self.paused;
    }

    /// True when a play world exists and is not paused.
    pub fn isRunning(self: *const PlaySession) bool {
        return self.runtime != null and !self.paused;
    }

    pub fn timeScale(self: *const PlaySession) f32 {
        return self.time_scale;
    }

    pub fn simElapsed(self: *const PlaySession) f32 {
        return self.sim_elapsed;
    }

    /// Advance simulated time by `dt` (the caller scales `dt` by the time scale).
    pub fn advance(self: *PlaySession, dt: f32) void {
        if (self.paused or dt <= 0.0) return;
        self.sim_elapsed += dt;
    }

    pub fn pause(self: *PlaySession) void {
        self.paused = true;
    }

    pub fn resumeRun(self: *PlaySession) void {
        self.paused = false;
    }

    pub fn togglePause(self: *PlaySession) void {
        self.paused = !self.paused;
    }

    /// Single-step: advance exactly one fixed simulation step and force paused.
    pub fn stepOnce(self: *PlaySession) void {
        if (self.runtime == null) return;
        self.sim_elapsed += fixed_step;
        self.paused = true;
    }

    /// Cycle slow motion: 1x -> 0.5x -> 0.25x -> 1x.
    pub fn cycleTimeScale(self: *PlaySession) void {
        if (self.time_scale > 0.5) {
            self.time_scale = 0.5;
        } else if (self.time_scale > 0.25) {
            self.time_scale = 0.25;
        } else {
            self.time_scale = 1.0;
        }
    }

    pub fn start(
        self: *PlaySession,
        document: *const scene_document.SceneDocument,
        definitions: []const model.Definition,
        prefabs: []const prefab.Source,
        binder: scene_runtime.ScriptBinder,
    ) !void {
        if (self.runtime != null) return error.AlreadyPlaying;
        const runtime = try self.allocator.create(Runtime);
        errdefer self.allocator.destroy(runtime);
        runtime.world = World.init(self.allocator);
        errdefer runtime.world.deinit();
        runtime.scene = try scene_runtime.SceneRuntime.init(self.allocator, &runtime.world, definitions, binder);
        runtime.scene.prefabs = prefabs;
        errdefer runtime.scene.deinit();
        runtime.root_document = document;
        runtime.room_document = null;
        _ = try runtime.scene.syncDocuments(document, null);
        self.resetTiming();
        self.runtime = runtime;
    }

    pub fn stop(self: *PlaySession) void {
        const runtime = self.runtime orelse return;
        runtime.scene.deinit();
        runtime.world.deinit();
        self.allocator.destroy(runtime);
        self.runtime = null;
        self.resetTiming();
    }

    pub fn isPlaying(self: *const PlaySession) bool {
        return self.runtime != null;
    }

    pub fn world(self: *PlaySession) ?*World {
        const runtime = self.runtime orelse return null;
        return &runtime.world;
    }

    pub fn sceneRuntime(self: *PlaySession) ?*scene_runtime.SceneRuntime {
        const runtime = self.runtime orelse return null;
        return &runtime.scene;
    }

    pub fn sync(self: *PlaySession, document: *const scene_document.SceneDocument) !scene_runtime.Stats {
        const runtime = self.runtime orelse return error.NotPlaying;
        const stats = try runtime.scene.syncDocuments(document, runtime.room_document);
        runtime.root_document = document;
        return stats;
    }

    /// The persistent/root document (HUD, player, campaign controller) that stays loaded
    /// across room changes. `sceneRuntime()` owns its entities in the shared world.
    pub fn rootDocument(self: *PlaySession) ?*const scene_document.SceneDocument {
        const runtime = self.runtime orelse return null;
        return runtime.root_document;
    }

    pub fn roomDocument(self: *PlaySession) ?*const scene_document.SceneDocument {
        const runtime = self.runtime orelse return null;
        return runtime.room_document;
    }

    /// Load `document` as the active room overlay in the same world. Any previous room's
    /// entities are detached and despawned; root-document entities stay alive. Node IDs must
    /// be unique across the root and room documents.
    pub fn enterRoom(self: *PlaySession, document: *const scene_document.SceneDocument) !scene_runtime.Stats {
        const runtime = self.runtime orelse return error.NotPlaying;
        const stats = try runtime.scene.syncOverlay(runtime.root_document, document);
        runtime.room_document = document;
        return stats;
    }

    /// Unload the active room overlay, leaving only the root document's entities alive.
    pub fn leaveRoom(self: *PlaySession) !scene_runtime.Stats {
        const runtime = self.runtime orelse return error.NotPlaying;
        if (runtime.room_document == null) return .{};
        const stats = try runtime.scene.syncOverlay(runtime.root_document, null);
        runtime.room_document = null;
        return stats;
    }
};

const testing = std.testing;
const render = @import("../render/components.zig");

const session_specs = [_]model.ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 3.0 } },
};
fn sessionGenerator(allocator: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    const width: f32 = @floatCast(params.float("width"));
    const children = try allocator.dupe(model.GeneratedNode, &.{
        .{ .key = "body", .local = .{ .scale = .{ width, 1, 1 } }, .material = "wood" },
    });
    return .{ .key = "", .children = children };
}
const session_definition = model.Definition{ .name = "session-box", .specs = &session_specs, .generate = sessionGenerator };
const session_definitions = [_]model.Definition{session_definition};

const WriteProbe = struct {
    allocator: Allocator,
    paths: ArrayList([]u8) = .empty,

    fn callback(context: ?*anyopaque, path: []const u8) void {
        const self: *WriteProbe = @ptrCast(@alignCast(context orelse return));
        const copy = self.allocator.dupe(u8, path) catch return;
        self.paths.append(self.allocator, copy) catch self.allocator.free(copy);
    }

    fn deinit(self: *WriteProbe) void {
        for (self.paths.items) |path| self.allocator.free(path);
        self.paths.deinit(self.allocator);
    }

    fn contains(self: *const WriteProbe, path: []const u8) bool {
        for (self.paths.items) |entry| {
            if (std.mem.eql(u8, entry, path)) return true;
        }
        return false;
    }
};

fn makeSessionScene(allocator: Allocator, with_model: bool) ![]u8 {
    var document = scene_document.SceneDocument.init(allocator);
    defer document.deinit();
    try document.setName("main");
    const root = Id.fromWords(500, 1);
    try document.addNode(.{ .id = root, .name = "World", .kind = .group });
    try document.addNode(.{
        .id = Id.fromWords(500, 2),
        .parent = root,
        .name = "Box",
        .kind = .mesh,
        .transform = .{ .position = .{ 1, 2, 3 } },
        .components = &.{.{
            .name = "render.MeshInstance3D",
            .fields = &.{.{ .name = "layer_mask", .value = .{ .u64 = 2 } }},
        }},
    });
    if (with_model) {
        const instance_id = Id.fromWords(500, 3);
        try document.addModelInstance(instance_id, &session_definition, &.{
            .{ .name = "width", .value = .{ .float = 4.0 } },
        });
        try document.addNode(.{
            .id = Id.fromWords(500, 4),
            .parent = root,
            .name = "Shed",
            .kind = .model_instance,
            .model_instance = instance_id,
        });
    }
    return scene_document.encode(allocator, &document, &session_definitions);
}

test "project session opens, dirties, saves, and reloads scenes and manifest on disk" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const project_dir = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path[0..]});
    defer testing.allocator.free(project_dir);

    const scene_bytes = try makeSessionScene(testing.allocator, true);
    defer testing.allocator.free(scene_bytes);
    const manifest_text =
        \\loomis_project = 1
        \\name = Session Test
        \\scene = scenes/main.scene
        \\script = main = scripts/main.luau
        \\mesh = cube = assets/cube.obj
    ;
    try tmp.dir.createDirPath(testing.io, "scenes");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "loomis.project", .data = manifest_text });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "scenes/main.scene", .data = scene_bytes });

    var session = try ProjectSession.open(testing.allocator, testing.io, project_dir, &session_definitions);
    defer session.deinit();
    var writes = WriteProbe{ .allocator = testing.allocator };
    defer writes.deinit();
    session.setWriteObserver(.{ .context = &writes, .callback = WriteProbe.callback });
    try testing.expectEqualStrings("Session Test", session.manifest.name);
    try testing.expectEqual(@as(usize, 1), session.sceneCount());
    try testing.expectEqualStrings("scenes/main.scene", session.activeEntry().?.path);
    try testing.expectEqual(@as(usize, 3), session.activeDocument().?.nodes.items.len);
    try testing.expect(!session.hasUnsavedChanges());

    // Authoring edits mark the scene dirty and save back only scene bytes.
    try session.activeDocument().?.addNode(.{ .id = Id.fromWords(500, 9), .name = "Added", .kind = .group });
    try session.markSceneDirty(0);
    try testing.expect(session.hasUnsavedChanges());
    try testing.expectEqual(@as(usize, 1), session.dirtySceneCount());
    try session.saveScene(testing.io, 0);
    try testing.expect(!session.hasUnsavedChanges());
    try testing.expect(writes.contains("scenes/main.scene"));

    const saved_scene = try tmp.dir.readFileAlloc(testing.io, "scenes/main.scene", testing.allocator, .limited(max_file_bytes));
    defer testing.allocator.free(saved_scene);
    var decoded = try scene_document.decode(testing.allocator, saved_scene, &session_definitions);
    defer decoded.deinit();
    try testing.expectEqual(@as(usize, 4), decoded.nodes.items.len);
    try testing.expect(decoded.findNodeConst(Id.fromWords(500, 9)) != null);

    // A newly added scene is appended to the manifest and created on saveAll.
    const second_bytes = try makeSessionScene(testing.allocator, false);
    defer testing.allocator.free(second_bytes);
    _ = try session.loadSceneBytes("scenes/second.scene", second_bytes);
    try session.markSceneDirty(1);
    try session.saveAll(testing.io);
    try testing.expect(!session.hasUnsavedChanges());
    try testing.expect(writes.contains("scenes/main.scene"));
    try testing.expect(writes.contains("scenes/second.scene"));
    try testing.expect(writes.contains("loomis.project"));

    const saved_manifest = try tmp.dir.readFileAlloc(testing.io, "loomis.project", testing.allocator, .limited(max_file_bytes));
    defer testing.allocator.free(saved_manifest);
    var manifest = try project.Project.parse(testing.allocator, saved_manifest);
    defer manifest.deinit();
    try testing.expectEqual(@as(usize, 2), manifest.scenes.items.len);
    try testing.expectEqualStrings("scenes/second.scene", manifest.scenes.items[1]);
    const saved_second = try tmp.dir.readFileAlloc(testing.io, "scenes/second.scene", testing.allocator, .limited(max_file_bytes));
    defer testing.allocator.free(saved_second);
    var second_document = try scene_document.decode(testing.allocator, saved_second, &session_definitions);
    defer second_document.deinit();
    try testing.expectEqual(@as(usize, 2), second_document.nodes.items.len);
}

test "project session validates scene paths and missing project files" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const project_dir = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path[0..]});
    defer testing.allocator.free(project_dir);
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "loomis.project",
        .data = "loomis_project = 1\nname = Missing Scene\nscene = scenes/missing.scene\n",
    });
    try testing.expectError(error.FileNotFound, ProjectSession.open(testing.allocator, testing.io, project_dir, &session_definitions));

    const manifest_text = "loomis_project = 1\nname = In Memory\n";
    const manifest = try project.Project.parse(testing.allocator, manifest_text);
    var session = ProjectSession.init(testing.allocator, manifest, &session_definitions);
    defer session.deinit();
    const bytes = try makeSessionScene(testing.allocator, false);
    defer testing.allocator.free(bytes);
    _ = try session.loadSceneBytes("scenes/a.scene", bytes);
    try testing.expectError(error.DuplicateScenePath, session.loadSceneBytes("scenes/a.scene", bytes));
    try testing.expectError(error.InvalidScenePath, session.loadSceneBytes("", bytes));
    try testing.expectError(error.MissingProjectDirectory, session.saveManifest(testing.io));
    try testing.expectError(error.SceneIndexOutOfBounds, session.setActive(9));
}

test "play session starts a fresh forked world and discards gameplay mutations on stop" {
    const scene_bytes = try makeSessionScene(testing.allocator, true);
    defer testing.allocator.free(scene_bytes);
    var document = try scene_document.decode(testing.allocator, scene_bytes, &session_definitions);
    defer document.deinit();

    const manifest = try project.Project.parse(testing.allocator, "loomis_project = 1\nname = Play\n");
    var session = ProjectSession.init(testing.allocator, manifest, &session_definitions);
    defer session.deinit();
    _ = try session.loadSceneBytes("scenes/main.scene", scene_bytes);

    var play = PlaySession.init(testing.allocator);
    defer play.deinit();
    try session.beginPlay(&play, .{});
    try testing.expect(play.isPlaying());
    try testing.expectEqual(@as(usize, 4), play.world().?.entityCount());

    const box_entity = play.sceneRuntime().?.entityFor(Id.fromWords(500, 2)).?;
    const model_entity = play.sceneRuntime().?.entityFor(Id.fromWords(500, 4)).?;
    const moved = (try play.world().?.getMut(box_entity, render.Transform3D)).?;
    moved.position[0] = 99;
    const scale = (try play.world().?.getMut(play.sceneRuntime().?.entityFor(Id.derive(Id.fromWords(500, 4), "body")).?, render.Scale3D)).?;
    scale.scale[0] = 12;
    try play.world().?.despawn(model_entity);

    // Authored document is untouched by gameplay mutations.
    const authored_box = document.findNodeConst(Id.fromWords(500, 2)).?;
    try testing.expectEqual(@as(f32, 1), authored_box.transform.position[0]);
    try testing.expect(document.findNodeConst(Id.fromWords(500, 4)) != null);
    try testing.expectEqual(@as(f32, 4.0), document.models.instances.items[0].values[0].float);

    try testing.expectError(error.AlreadyPlaying, play.start(&document, &session_definitions, &.{}, .{}));
    play.stop();
    try testing.expect(!play.isPlaying());
    try testing.expect(play.world() == null);
    try testing.expectError(error.NotPlaying, play.sync(&document));

    // Starting again rebuilds the world from the authored document, not the old play state.
    try session.beginPlay(&play, .{});
    try testing.expectEqual(@as(usize, 4), play.world().?.entityCount());
    const box_again = play.sceneRuntime().?.entityFor(Id.fromWords(500, 2)).?;
    try testing.expectEqual(@as(f32, 1), play.world().?.get(box_again, render.Transform3D).?.position[0]);
    const body_entity = play.sceneRuntime().?.entityFor(Id.derive(Id.fromWords(500, 4), "body")).?;
    try testing.expectEqual(@as(f32, 4), play.world().?.get(body_entity, render.Scale3D).?.scale[0]);
}

test "play session loads and replaces room overlays while keeping root entities alive" {
    var root_doc = scene_document.SceneDocument.init(testing.allocator);
    defer root_doc.deinit();
    const root_id = Id.fromWords(510, 1);
    try root_doc.addNode(.{ .id = root_id, .name = "Persistent", .kind = .group });

    var room_a = scene_document.SceneDocument.init(testing.allocator);
    defer room_a.deinit();
    const room_a_id = Id.fromWords(511, 1);
    try room_a.addNode(.{ .id = room_a_id, .name = "Room A", .kind = .group });

    var room_b = scene_document.SceneDocument.init(testing.allocator);
    defer room_b.deinit();
    const room_b_id = Id.fromWords(512, 1);
    try room_b.addNode(.{ .id = room_b_id, .name = "Room B", .kind = .group });

    var play = PlaySession.init(testing.allocator);
    defer play.deinit();
    try play.start(&root_doc, &session_definitions, &.{}, .{});
    try testing.expect(play.rootDocument() == &root_doc);
    try testing.expect(play.roomDocument() == null);
    const root_entity = play.sceneRuntime().?.entityFor(root_id).?;

    _ = try play.enterRoom(&room_a);
    try testing.expect(play.roomDocument() == &room_a);
    try testing.expectEqual(@as(usize, 2), play.world().?.entityCount());
    const room_a_entity = play.sceneRuntime().?.entityFor(room_a_id).?;
    try testing.expect(play.world().?.isAlive(root_entity));
    try testing.expect(play.world().?.isAlive(room_a_entity));

    _ = try play.enterRoom(&room_b);
    try testing.expectEqual(@as(usize, 2), play.world().?.entityCount());
    try testing.expect(play.world().?.isAlive(root_entity));
    try testing.expect(!play.world().?.isAlive(room_a_entity));
    try testing.expect(play.world().?.isAlive(play.sceneRuntime().?.entityFor(room_b_id).?));

    _ = try play.leaveRoom();
    try testing.expect(play.roomDocument() == null);
    try testing.expectEqual(@as(usize, 1), play.world().?.entityCount());
    try testing.expect(play.world().?.isAlive(root_entity));

    play.stop();
    try testing.expectError(error.NotPlaying, play.enterRoom(&room_a));
    try testing.expectError(error.NotPlaying, play.leaveRoom());
}

test "play session timing supports pause, step, slow motion, and reset" {
    const scene_bytes = try makeSessionScene(testing.allocator, false);
    defer testing.allocator.free(scene_bytes);
    var document = try scene_document.decode(testing.allocator, scene_bytes, &session_definitions);
    defer document.deinit();

    var play = PlaySession.init(testing.allocator);
    defer play.deinit();
    try play.start(&document, &session_definitions, &.{}, .{});
    try testing.expect(!play.isPaused());
    try testing.expect(play.isRunning());
    try testing.expectEqual(@as(f32, 1.0), play.timeScale());

    play.pause();
    try testing.expect(play.isPaused());
    try testing.expect(!play.isRunning());
    try testing.expectEqual(@as(f32, 0.0), play.simElapsed());
    play.advance(0.1);
    try testing.expectEqual(@as(f32, 0.0), play.simElapsed());

    play.resumeRun();
    try testing.expect(!play.isPaused());
    play.advance(0.1);
    try testing.expect(play.simElapsed() > 0.099);
    try testing.expectEqual(@as(f32, 1.0), play.timeScale());

    // Single-step advances exactly one fixed step and forces paused.
    const before_step = play.simElapsed();
    play.stepOnce();
    try testing.expect(play.isPaused());
    try testing.expect((play.simElapsed() - before_step) - PlaySession.fixed_step < 1e-6);
    play.resumeRun();

    // Slow motion cycles 1x -> 0.5x -> 0.25x -> 1x.
    play.cycleTimeScale();
    try testing.expectEqual(@as(f32, 0.5), play.timeScale());
    play.cycleTimeScale();
    try testing.expectEqual(@as(f32, 0.25), play.timeScale());
    play.cycleTimeScale();
    try testing.expectEqual(@as(f32, 1.0), play.timeScale());

    play.resetTiming();
    try testing.expectEqual(@as(f32, 0.0), play.simElapsed());
    try testing.expectEqual(@as(f32, 1.0), play.timeScale());
    try testing.expect(!play.isPaused());

    play.stop();
    try testing.expect(!play.isRunning());
    try testing.expectEqual(@as(f32, 0.0), play.simElapsed());
    try testing.expectEqual(@as(f32, 1.0), play.timeScale());
}

test "play session rejects starting without an active scene" {
    const manifest = try project.Project.parse(testing.allocator, "loomis_project = 1\nname = Empty\n");
    var session = ProjectSession.init(testing.allocator, manifest, &session_definitions);
    defer session.deinit();
    var play = PlaySession.init(testing.allocator);
    defer play.deinit();
    try testing.expectError(error.NoActiveScene, session.beginPlay(&play, .{}));
}

test "2d project saves and reopens tileset, layered tilemap, Camera2D, and isolates play mode" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const project_dir = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path[0..]});
    defer testing.allocator.free(project_dir);

    // Build a tileset with a sand base auto-tile set and a transparent rock overlay set.
    var tileset = try tile_assets.Tileset.init(testing.allocator, "assets/atlas.png", 64, 64, 16, 16, 0, 0);
    defer tileset.deinit();
    var sand_slots: [16]u32 = @splat(1);
    sand_slots[0] = 0;
    sand_slots[15] = 2;
    _ = try tileset.addAutoTileSet("Sand", sand_slots);
    var rock_slots: [16]u32 = @splat(0);
    rock_slots[4] = 3;
    rock_slots[5] = 4;
    rock_slots[15] = 5;
    _ = try tileset.addAutoTileSet("Rock", rock_slots);
    const tileset_bytes = try tile_assets.encodeTileset(testing.allocator, &tileset);
    defer testing.allocator.free(tileset_bytes);

    // Build a layered tilemap: plain grass base, sand auto-tile middle, rock overlay top.
    var tilemap = try tile_assets.Tilemap.init(testing.allocator, "world_tiles", 6, 4, 1.0);
    defer tilemap.deinit();
    const grass = try tilemap.addPlainLayer("Grass");
    _ = try tilemap.setSourceValue(grass, 0, 6);
    _ = try tilemap.setSourceValue(grass, 1, 6);
    const sand = try tilemap.addAutoTileLayer("Sand", "Sand");
    _ = try tilemap.setSourceValue(sand, 0, 1);
    const rock = try tilemap.addAutoTileLayer("Rock", "Rock");
    _ = try tilemap.setSourceValue(rock, 1, 1);
    const tilemap_bytes = try tile_assets.encodeTilemap(testing.allocator, &tilemap);
    defer testing.allocator.free(tilemap_bytes);

    // Create a 2D scene with an authored Camera2D and a Tilemap node referencing the asset.
    var doc = scene_document.SceneDocument.init(testing.allocator);
    defer doc.deinit();
    var cam_fields = [_]model.FieldValue{
        .{ .name = "center", .value = .{ .bytes = std.mem.sliceAsBytes(&[_]f32{ 3.0, 2.0 }) } },
        .{ .name = "half_height", .value = .{ .f32 = 4.0 } },
        .{ .name = "layer_mask", .value = .{ .u64 = 1 } },
    };
    var cam_components = [_]model.GeneratedComponent{
        .{ .name = "render.Camera2D", .fields = &cam_fields },
    };
    try doc.addNode(.{
        .id = Id.fromWords(700, 1),
        .name = "Main Camera 2D",
        .kind = .camera2d,
        .components = &cam_components,
    });
    try doc.addNode(.{
        .id = Id.fromWords(700, 2),
        .name = "Level Tilemap",
        .kind = .tilemap,
        .tilemap_asset = "level1",
    });
    const scene_bytes = try scene_document.encode(testing.allocator, &doc, &session_definitions);
    defer testing.allocator.free(scene_bytes);

    const manifest_text =
        \\loomis_project = 2
        \\name = 2D Roundtrip
        \\scene = scenes/main.scene
        \\tileset = world_tiles = tilesets/world_tiles.lstiles
        \\tilemap = level1 = tilemaps/level1.ltmap
    ;
    try tmp.dir.createDirPath(testing.io, "scenes");
    try tmp.dir.createDirPath(testing.io, "tilesets");
    try tmp.dir.createDirPath(testing.io, "tilemaps");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "loomis.project", .data = manifest_text });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "scenes/main.scene", .data = scene_bytes });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "tilesets/world_tiles.lstiles", .data = tileset_bytes });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "tilemaps/level1.ltmap", .data = tilemap_bytes });

    // Reopen project from disk and validate manifest, assets, and deterministic encoding.
    var reopened = try ProjectSession.open(testing.allocator, testing.io, project_dir, &session_definitions);
    defer reopened.deinit();
    try testing.expectEqual(@as(usize, 1), reopened.manifest.tilesets.items.len);
    try testing.expectEqualStrings("world_tiles", reopened.manifest.tilesets.items[0].name);
    try testing.expectEqual(@as(usize, 1), reopened.manifest.tilemaps.items.len);
    try testing.expectEqualStrings("level1", reopened.manifest.tilemaps.items[0].name);

    const reloaded_ts_bytes = try tmp.dir.readFileAlloc(testing.io, "tilesets/world_tiles.lstiles", testing.allocator, .limited(max_file_bytes));
    defer testing.allocator.free(reloaded_ts_bytes);
    var reloaded_ts = try tile_assets.decodeTileset(testing.allocator, reloaded_ts_bytes);
    defer reloaded_ts.deinit();
    try reloaded_ts.validate();

    const reloaded_tm_bytes = try tmp.dir.readFileAlloc(testing.io, "tilemaps/level1.ltmap", testing.allocator, .limited(max_file_bytes));
    defer testing.allocator.free(reloaded_tm_bytes);
    var reloaded_tm = try tile_assets.decodeTilemap(testing.allocator, reloaded_tm_bytes);
    defer reloaded_tm.deinit();
    try reloaded_tm.validateAgainstTileset(&reloaded_ts);

    const reencoded_ts = try tile_assets.encodeTileset(testing.allocator, &reloaded_ts);
    defer testing.allocator.free(reencoded_ts);
    try testing.expectEqualSlices(u8, tileset_bytes, reencoded_ts);

    const reencoded_tm = try tile_assets.encodeTilemap(testing.allocator, &reloaded_tm);
    defer testing.allocator.free(reencoded_tm);
    try testing.expectEqualSlices(u8, tilemap_bytes, reencoded_tm);

    // Verify rock sample at (1, 0) sets bit 8 (bottom-right) on cell (0, 0) and bit 4
    // (bottom-left) on cell (1, 0), with sample rows ordered bottom-up in world space.
    try testing.expectEqual(@as(u8, 8), try reloaded_tm.autoMaskAt(rock, 0, 0));
    try testing.expectEqual(@as(u8, 4), try reloaded_tm.autoMaskAt(rock, 1, 0));
    try testing.expectEqual(@as(?u32, 3), try reloaded_tm.resolveCell(&reloaded_ts, rock, 1, 0));
    try testing.expectEqual(@as(?u32, 3), try reloaded_tm.compositedTileAt(&reloaded_ts, 1, 0));
    // Verify sand overlay falls through to grass base where unassigned/hidden.
    try testing.expectEqual(@as(?u32, 1), try reloaded_tm.resolveCell(&reloaded_ts, sand, 0, 0));
    try testing.expectEqual(@as(?u32, null), try reloaded_tm.resolveCell(&reloaded_ts, rock, 0, 0));
    try testing.expectEqual(@as(?u32, 1), try reloaded_tm.compositedTileAt(&reloaded_ts, 0, 0));
    reloaded_tm.layers.items[sand].visible = false;
    try testing.expectEqual(@as(?u32, 6), try reloaded_tm.compositedTileAt(&reloaded_ts, 0, 0));

    // Verify PlaySession forks the 2D scene with Camera2D and discards mutations on stop.
    const cam_node = reopened.activeDocument().?.findNodeConst(Id.fromWords(700, 1)).?;
    try testing.expectEqual(scene_document.NodeKind.camera2d, cam_node.kind);
    const map_node = reopened.activeDocument().?.findNodeConst(Id.fromWords(700, 2)).?;
    try testing.expectEqualStrings("level1", map_node.tilemap_asset.?);

    var play = PlaySession.init(testing.allocator);
    defer play.deinit();
    try reopened.beginPlay(&play, .{});
    try testing.expect(play.isPlaying());
    const play_map_entity = play.sceneRuntime().?.entityFor(Id.fromWords(700, 2)).?;
    const play_transform = (try play.world().?.getMut(play_map_entity, render.Transform2D)).?;
    play_transform.position[0] = 42.0;
    try testing.expectEqual(@as(f32, 0.0), map_node.transform.position[0]);
    play.stop();
    try testing.expect(!play.isPlaying());
}

test "project session loads and saves prefab assets and play expands prefab instances" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const project_dir = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path[0..]});
    defer testing.allocator.free(project_dir);

    var source = try prefab.Source.init(testing.allocator, "door", "prefabs/door.lprefab");
    defer source.deinit(testing.allocator);
    try source.document.setName("door");
    const src_root = Id.fromWords(0xD101, 1);
    const src_child = Id.fromWords(0xD101, 2);
    try source.document.addNode(.{ .id = src_root, .name = "Door", .kind = .group });
    try source.document.addNode(.{ .id = src_child, .parent = src_root, .name = "Panel", .kind = .mesh });
    const prefab_bytes = try prefab.encodeSource(testing.allocator, &source, &session_definitions);
    defer testing.allocator.free(prefab_bytes);

    var scene = scene_document.SceneDocument.init(testing.allocator);
    defer scene.deinit();
    const instance_id = Id.fromWords(0xD101, 10);
    try scene.addNode(.{
        .id = instance_id,
        .name = "Door Instance",
        .kind = .prefab_instance,
        .prefab_asset = "door",
    });
    try scene.prefabs.setAssetName(instance_id, "door");
    const scene_bytes = try scene_document.encode(testing.allocator, &scene, &session_definitions);
    defer testing.allocator.free(scene_bytes);

    try tmp.dir.createDirPath(testing.io, "scenes");
    try tmp.dir.createDirPath(testing.io, "prefabs");
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "loomis.project",
        .data = "loomis_project = 1\nname = Prefab Project\nscene = scenes/main.scene\nprefab = door = prefabs/door.lprefab\nprefab = broken = prefabs/broken.lprefab\n",
    });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "scenes/main.scene", .data = scene_bytes });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "prefabs/door.lprefab", .data = prefab_bytes });

    var session = try ProjectSession.open(testing.allocator, testing.io, project_dir, &session_definitions);
    defer session.deinit();
    try testing.expectEqual(@as(usize, 2), session.prefabs.items.len);
    try testing.expectEqual(prefab.AssetStatus.ok, session.findPrefabConst("door").?.status);
    try testing.expectEqual(@as(usize, 2), session.findPrefabConst("door").?.document.nodes.items.len);
    try testing.expectEqual(prefab.AssetStatus.missing, session.findPrefabConst("broken").?.status);
    try testing.expect(!session.hasUnsavedChanges());

    // Play expands the prefab through the runtime bridge: root + child entities.
    var play = PlaySession.init(testing.allocator);
    defer play.deinit();
    try session.beginPlay(&play, .{});
    try testing.expectEqual(@as(usize, 2), play.world().?.entityCount());
    try testing.expect(play.sceneRuntime().?.entityFor(instance_id) != null);
    try testing.expect(play.sceneRuntime().?.entityFor(Id.derive(instance_id, &src_child.toHex())) != null);
    play.stop();

    // Editing the source marks the asset dirty and saveAll writes the updated source.
    const mutable = session.findPrefab("door").?;
    try mutable.document.addNode(.{ .id = Id.fromWords(0xD101, 3), .parent = src_root, .name = "Latch", .kind = .mesh });
    session.markPrefabDirty("door");
    try testing.expect(session.hasUnsavedChanges() and session.dirtyPrefabCount() == 1);
    try session.saveAll(testing.io);
    try testing.expect(!session.hasUnsavedChanges());
    const saved = try tmp.dir.readFileAlloc(testing.io, "prefabs/door.lprefab", testing.allocator, .limited(max_file_bytes));
    defer testing.allocator.free(saved);
    var decoded = try prefab.decodeSource(testing.allocator, saved, &session_definitions);
    defer decoded.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), decoded.document.nodes.items.len);
}
