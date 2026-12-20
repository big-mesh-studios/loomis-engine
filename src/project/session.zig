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

pub const ProjectSession = struct {
    allocator: Allocator,
    manifest: project.Project,
    definitions: []const model.Definition,
    scenes: ArrayList(SceneEntry) = .empty,
    tilesets: ArrayList(TileAssetEntry) = .empty,
    tilemaps: ArrayList(TileAssetEntry) = .empty,
    active_scene: usize = 0,
    project_dir: ?[]u8 = null,
    manifest_dirty: bool = false,

    /// Take ownership of a parsed manifest. Callers must not deinit `manifest` afterwards.
    pub fn init(allocator: Allocator, manifest: project.Project, definitions: []const model.Definition) ProjectSession {
        return .{
            .allocator = allocator,
            .manifest = manifest,
            .definitions = definitions,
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
        self.scenes.deinit(self.allocator);
        self.tilesets.deinit(self.allocator);
        self.tilemaps.deinit(self.allocator);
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
        return self.manifest_dirty or self.dirtySceneCount() > 0 or self.dirtyTileAssetCount() > 0;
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
        try play.start(&entry.document, self.definitions, binder);
    }
};

/// One forked runtime world for play-in-editor. Ownership of the world and its scene bridge
/// lives here; stopping discards both.
pub const PlaySession = struct {
    allocator: Allocator,
    runtime: ?*Runtime = null,

    pub const Runtime = struct {
        world: World,
        scene: scene_runtime.SceneRuntime,
    };

    pub fn init(allocator: Allocator) PlaySession {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *PlaySession) void {
        self.stop();
        self.* = undefined;
    }

    pub fn start(
        self: *PlaySession,
        document: *const scene_document.SceneDocument,
        definitions: []const model.Definition,
        binder: scene_runtime.ScriptBinder,
    ) !void {
        if (self.runtime != null) return error.AlreadyPlaying;
        const runtime = try self.allocator.create(Runtime);
        errdefer self.allocator.destroy(runtime);
        runtime.world = World.init(self.allocator);
        errdefer runtime.world.deinit();
        runtime.scene = try scene_runtime.SceneRuntime.init(self.allocator, &runtime.world, definitions, binder);
        errdefer runtime.scene.deinit();
        _ = try runtime.scene.sync(document);
        self.runtime = runtime;
    }

    pub fn stop(self: *PlaySession) void {
        const runtime = self.runtime orelse return;
        runtime.scene.deinit();
        runtime.world.deinit();
        self.allocator.destroy(runtime);
        self.runtime = null;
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
        return runtime.scene.sync(document);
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

    try testing.expectError(error.AlreadyPlaying, play.start(&document, &session_definitions, .{}));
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

test "play session rejects starting without an active scene" {
    const manifest = try project.Project.parse(testing.allocator, "loomis_project = 1\nname = Empty\n");
    var session = ProjectSession.init(testing.allocator, manifest, &session_definitions);
    defer session.deinit();
    var play = PlaySession.init(testing.allocator);
    defer play.deinit();
    try testing.expectError(error.NoActiveScene, session.beginPlay(&play, .{}));
}
