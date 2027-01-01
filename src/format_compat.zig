//! Cross-format compatibility checks against checked-in released fixtures.
//!
//! These tests exercise the public decoders with static files under
//! `tests/fixtures/formats/`. They cover the Phase 7 policy in
//! `docs/adr/0008-file-format-versioning.md`: released layouts decode and upgrade
//! deterministically, current writers emit the current version, and unknown newer (or retired
//! older) versions fail explicitly instead of being guessed at.

const std = @import("std");
const versioning = @import("versioning.zig");
const scene_document = @import("scene_document.zig");
const pack_mod = @import("assets/pack.zig");
const manifest = @import("project/manifest.zig");
const scenario = @import("project/scenario.zig");
const prefab = @import("prefab.zig");
const model_io = @import("model_io.zig");
const model_definition = @import("model_definition.zig");
const tile_assets = @import("tile_assets.zig");
const data_assets = @import("data_assets.zig");
const snapshot = @import("ecs/snapshot.zig");
const animation = @import("animation.zig");
const World = @import("ecs/world.zig").World;

const testing = std.testing;

fn readFixture(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    var path_buffer: [256]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "tests/fixtures/formats/{s}", .{name});
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, allocator, .limited(4 * 1024 * 1024));
}

fn setVersion(bytes: []u8, offset: usize, version: u32) void {
    std.mem.writeInt(u32, bytes[offset .. offset + 4][0..4], version, .little);
}

fn versionAt(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset .. offset + 4][0..4], .little);
}

test "version registry matches parser constants and policy spans" {
    try testing.expectEqual(versioning.project_manifest.current, 2);
    try testing.expectEqualStrings("2", manifest.format_version);
    try testing.expectEqualStrings("1", manifest.legacy_format_version);
    try testing.expectEqual(versioning.scene_document.current, scene_document.format_version);
    try testing.expectEqual(versioning.scene_document.min_supported, scene_document.legacy_format_version);
    try testing.expectEqual(versioning.asset_pack.current, pack_mod.format_version);
    try testing.expectEqual(versioning.asset_pack.min_supported, pack_mod.min_supported_format_version);
    try testing.expectEqual(versioning.prefab_asset.current, prefab.asset_format_version);
    try testing.expectEqual(versioning.prefab_document.current, prefab.document_format_version);
    try testing.expectEqual(versioning.model_document.current, model_io.format_version);
    try testing.expectEqual(versioning.tileset.current, tile_assets.tileset_format_version);
    try testing.expectEqual(versioning.tilemap.current, tile_assets.tilemap_format_version);
    try testing.expectEqual(versioning.data_schema.current, 1);
    try testing.expectEqualStrings("loomis_data_schema = 1", data_assets.schema_header);
    try testing.expectEqualStrings("loomis_data = 1", data_assets.data_header);
    try testing.expectEqualStrings("loomis_scenario = 1", scenario.header);
    try testing.expectEqual(versioning.animation_clip.current, 1);
    try testing.expectEqualStrings("loomis_animation = 1", animation.header);
    try testing.expectEqual(versioning.ecs_snapshot.current, snapshot.format_version);
}

test "released scene fixtures v1-v4 decode, upgrade, and reject unknown versions" {
    const cases = [_]struct { version: u32, file: []const u8, name: []const u8 }{
        .{ .version = 1, .file = "scene_v1.scene", .name = "legacy-v1" },
        .{ .version = 2, .file = "scene_v2.scene", .name = "legacy-v2" },
        .{ .version = 3, .file = "scene_v3.scene", .name = "legacy-v3" },
        .{ .version = 4, .file = "scene_v4.scene", .name = "legacy-v4" },
    };
    for (cases) |case| {
        const bytes = try readFixture(testing.allocator, case.file);
        defer testing.allocator.free(bytes);
        try testing.expectEqual(case.version, versionAt(bytes, scene_document.magic.len));

        var document = try scene_document.decode(testing.allocator, bytes, &.{});
        defer document.deinit();
        try testing.expectEqualStrings(case.name, document.name);
        try testing.expectEqual(@as(usize, 1), document.nodes.items.len);
        const node = document.nodes.items[0];
        try testing.expectEqualStrings("Root", node.name);
        try testing.expect(!node.locked);
        try testing.expectEqual(@as(usize, 0), node.behaviors.len);
        try testing.expect(node.prefab_asset == null);

        const upgraded = try scene_document.encode(testing.allocator, &document, &.{});
        defer testing.allocator.free(upgraded);
        try testing.expectEqual(versioning.scene_document.current, versionAt(upgraded, scene_document.magic.len));
        var restored = try scene_document.decode(testing.allocator, upgraded, &.{});
        defer restored.deinit();
        try testing.expectEqualStrings(case.name, restored.name);

        const future = try testing.allocator.dupe(u8, bytes);
        defer testing.allocator.free(future);
        setVersion(future, scene_document.magic.len, versioning.scene_document.current + 1);
        try testing.expectError(error.UnsupportedSceneDocumentVersion, scene_document.decode(testing.allocator, future, &.{}));
        setVersion(future, scene_document.magic.len, 0);
        try testing.expectError(error.UnsupportedSceneDocumentVersion, scene_document.decode(testing.allocator, future, &.{}));
    }
}

test "released asset pack fixtures v1-v3 decode, upgrade, and reject unknown versions" {
    const cases = [_]struct { version: u32, file: []const u8, audio: bool, scripts: bool }{
        .{ .version = 1, .file = "pack_v1.lmpack", .audio = false, .scripts = false },
        .{ .version = 2, .file = "pack_v2.lmpack", .audio = true, .scripts = false },
        .{ .version = 3, .file = "pack_v3.lmpack", .audio = true, .scripts = true },
    };
    for (cases) |case| {
        const bytes = try readFixture(testing.allocator, case.file);
        defer testing.allocator.free(bytes);
        try testing.expectEqual(case.version, versionAt(bytes, pack_mod.magic.len));

        var decoded = try pack_mod.AssetPack.decode(testing.allocator, bytes);
        defer decoded.deinit();
        try testing.expectEqualSlices(u8, &.{ 9, 8, 7, 6 }, decoded.findTexture("pixel").?.rgba);
        try testing.expectEqual(@as(usize, if (case.audio) 1 else 0), decoded.audios.items.len);
        if (case.audio) try testing.expectEqual(@as(i16, 0x1234), decoded.findAudio("blip").?.pcm[0]);
        try testing.expectEqual(@as(usize, if (case.scripts) 1 else 0), decoded.scripts.items.len);
        if (case.scripts) try testing.expectEqualStrings("return {}", decoded.findScript("main").?.source);
        try testing.expectError(error.UnindexedAssetPack, pack_mod.PackDirectory.open(bytes));

        const upgraded = try decoded.encode(testing.allocator);
        defer testing.allocator.free(upgraded);
        try testing.expectEqual(versioning.asset_pack.current, versionAt(upgraded, pack_mod.magic.len));
        const directory = try pack_mod.PackDirectory.open(upgraded);
        try testing.expectEqual(versioning.asset_pack.current, directory.version);
        var restored = try pack_mod.AssetPack.decode(testing.allocator, upgraded);
        defer restored.deinit();
        try testing.expectEqualStrings("pixel", restored.textures.items[0].name);

        const future = try testing.allocator.dupe(u8, bytes);
        defer testing.allocator.free(future);
        setVersion(future, pack_mod.magic.len, versioning.asset_pack.current + 1);
        try testing.expectError(error.UnsupportedAssetPackVersion, pack_mod.AssetPack.decode(testing.allocator, future));
        setVersion(future, pack_mod.magic.len, 0);
        try testing.expectError(error.UnsupportedAssetPackVersion, pack_mod.AssetPack.decode(testing.allocator, future));
    }
}

test "released prefab, model, tileset, and tilemap fixtures decode and reject unknown versions" {
    const prefab_bytes = try readFixture(testing.allocator, "prefab_v1.lprefab");
    defer testing.allocator.free(prefab_bytes);
    try testing.expectEqual(@as(u32, 1), versionAt(prefab_bytes, prefab.asset_magic.len));
    var source = try prefab.decodeSource(testing.allocator, prefab_bytes, &.{});
    defer source.deinit(testing.allocator);
    try testing.expectEqualStrings("door", source.name);
    try testing.expectEqualStrings("Legacy fixture prefab", source.description);
    try testing.expectEqual(@as(usize, 1), source.document.nodes.items.len);
    var loaded = try prefab.makeSource(testing.allocator, "door", "prefabs/door.lprefab", prefab_bytes, &.{});
    defer loaded.deinit(testing.allocator);
    try testing.expectEqual(prefab.AssetStatus.ok, loaded.status);
    const prefab_future = try testing.allocator.dupe(u8, prefab_bytes);
    defer testing.allocator.free(prefab_future);
    setVersion(prefab_future, prefab.asset_magic.len, versioning.prefab_asset.current + 1);
    try testing.expectError(error.UnsupportedPrefabAssetVersion, prefab.decodeSource(testing.allocator, prefab_future, &.{}));
    setVersion(prefab_future, prefab.asset_magic.len, 0);
    try testing.expectError(error.UnsupportedPrefabAssetVersion, prefab.decodeSource(testing.allocator, prefab_future, &.{}));

    const prefab_doc_bytes = try readFixture(testing.allocator, "prefab_doc_v1.bin");
    defer testing.allocator.free(prefab_doc_bytes);
    try testing.expectEqual(@as(u32, 1), versionAt(prefab_doc_bytes, prefab.document_magic.len));
    var prefab_doc = try prefab.decodeDocument(testing.allocator, prefab_doc_bytes);
    defer prefab_doc.deinit();
    try testing.expectEqual(@as(usize, 0), prefab_doc.instances.items.len);
    const prefab_doc_future = try testing.allocator.dupe(u8, prefab_doc_bytes);
    defer testing.allocator.free(prefab_doc_future);
    setVersion(prefab_doc_future, prefab.document_magic.len, versioning.prefab_document.current + 1);
    try testing.expectError(error.UnsupportedPrefabDocumentVersion, prefab.decodeDocument(testing.allocator, prefab_doc_future));

    const model_doc_bytes = try readFixture(testing.allocator, "model_doc_v1.bin");
    defer testing.allocator.free(model_doc_bytes);
    try testing.expectEqual(@as(u32, 1), versionAt(model_doc_bytes, model_io.magic.len));
    var model_doc = try model_io.decode(testing.allocator, model_doc_bytes, &.{});
    defer model_doc.deinit();
    try testing.expectEqual(@as(usize, 0), model_doc.instances.items.len);
    const model_doc_future = try testing.allocator.dupe(u8, model_doc_bytes);
    defer testing.allocator.free(model_doc_future);
    setVersion(model_doc_future, model_io.magic.len, versioning.model_document.current + 1);
    try testing.expectError(error.UnsupportedDocumentVersion, model_io.decode(testing.allocator, model_doc_future, &.{}));

    const tileset_bytes = try readFixture(testing.allocator, "tileset_v2.ltileset");
    defer testing.allocator.free(tileset_bytes);
    try testing.expectEqual(@as(u32, 2), versionAt(tileset_bytes, tile_assets.tileset_magic.len));
    var tileset = try tile_assets.decodeTileset(testing.allocator, tileset_bytes);
    defer tileset.deinit();
    try testing.expectEqual(@as(u32, 2), tileset.columns());
    try testing.expectEqual(@as(u32, 1), tileset.rows());
    try testing.expectEqual(@as(u8, 0), tileset.tileFlags(1));
    const tileset_future = try testing.allocator.dupe(u8, tileset_bytes);
    defer testing.allocator.free(tileset_future);
    setVersion(tileset_future, tile_assets.tileset_magic.len, versioning.tileset.current + 1);
    try testing.expectError(error.UnsupportedVersion, tile_assets.decodeTileset(testing.allocator, tileset_future));
    setVersion(tileset_future, tile_assets.tileset_magic.len, 0);
    try testing.expectError(error.UnsupportedVersion, tile_assets.decodeTileset(testing.allocator, tileset_future));

    const tilemap_bytes = try readFixture(testing.allocator, "tilemap_v1.ltilemap");
    defer testing.allocator.free(tilemap_bytes);
    try testing.expectEqual(@as(u32, 1), versionAt(tilemap_bytes, tile_assets.tilemap_magic.len));
    var tilemap = try tile_assets.decodeTilemap(testing.allocator, tilemap_bytes);
    defer tilemap.deinit();
    try testing.expectEqual(@as(u32, 2), tilemap.width);
    try testing.expectEqual(@as(u32, 1), tilemap.height);
    try testing.expectEqual(@as(usize, 1), tilemap.layers.items.len);
    const tilemap_future = try testing.allocator.dupe(u8, tilemap_bytes);
    defer testing.allocator.free(tilemap_future);
    setVersion(tilemap_future, tile_assets.tilemap_magic.len, versioning.tilemap.current + 1);
    try testing.expectError(error.UnsupportedVersion, tile_assets.decodeTilemap(testing.allocator, tilemap_future));
}

test "released text fixtures parse, upgrade, and reject unknown versions" {
    const manifest_bytes = try readFixture(testing.allocator, "manifest_v1.project");
    defer testing.allocator.free(manifest_bytes);
    var project = try manifest.Project.parse(testing.allocator, manifest_bytes);
    defer project.deinit();
    try testing.expectEqualStrings("Legacy Fixture", project.name);
    try testing.expectEqual(@as(usize, 1), project.scenes.items.len);
    try testing.expectEqualStrings("player", project.scripts.items[0].name);
    try testing.expectEqual(@as(f32, 0.5), project.findMesh("box").?.import.scale);
    const upgraded_manifest = try project.encode(testing.allocator);
    defer testing.allocator.free(upgraded_manifest);
    try testing.expect(std.mem.startsWith(u8, upgraded_manifest, "loomis_project = 2\n"));
    try testing.expectError(error.UnsupportedProjectVersion, manifest.Project.parse(testing.allocator, "loomis_project = 3\nname = Future\n"));
    try testing.expectError(error.UnsupportedProjectVersion, manifest.Project.parse(testing.allocator, "loomis_project = 0\nname = Old\n"));

    const schema_bytes = try readFixture(testing.allocator, "schema_v1.ldschema");
    defer testing.allocator.free(schema_bytes);
    var schema = try data_assets.SchemaAsset.init(testing.allocator, "item", "data/item.ldschema", schema_bytes);
    defer schema.deinit();
    try testing.expectEqual(data_assets.AssetStatus.ok, schema.status);
    try testing.expectEqualStrings("item", schema.schema.?.name);
    try testing.expectEqual(@as(usize, 2), schema.schema.?.fields.len);
    var future_schema = try data_assets.SchemaAsset.init(testing.allocator, "item", "data/item.ldschema",
        \\loomis_data_schema = 2
        \\name = item
        \\field = name
        \\type = string
    );
    defer future_schema.deinit();
    try testing.expectEqual(data_assets.AssetStatus.invalid, future_schema.status);
    try testing.expect(std.mem.indexOf(u8, future_schema.diagnostic, "unsupported loomis_data_schema version") != null);

    const data_bytes = try readFixture(testing.allocator, "data_v1.ldata");
    defer testing.allocator.free(data_bytes);
    var table = try data_assets.TableAsset.init(testing.allocator, "items", "data/items.ldata", data_bytes);
    defer table.deinit();
    try testing.expectEqual(data_assets.AssetStatus.ok, table.status);
    try testing.expectEqualStrings("item", table.schema_name);
    try testing.expectEqual(@as(usize, 1), table.records.len);
    try testing.expectEqual(@as(usize, 3), table.records[0].fields.len);
    try testing.expectEqualStrings("raw_new_value", table.records[0].findField("future_flag").?.text);
    var future_table = try data_assets.TableAsset.init(testing.allocator, "items", "data/items.ldata",
        \\loomis_data = 2
        \\schema = item
        \\record = future
    );
    defer future_table.deinit();
    try testing.expectEqual(data_assets.AssetStatus.invalid, future_table.status);
    try testing.expect(std.mem.indexOf(u8, future_table.diagnostic, "unsupported loomis_data version") != null);

    const scenario_bytes = try readFixture(testing.allocator, "scenario_v1.lscenario");
    defer testing.allocator.free(scenario_bytes);
    var parsed_scenario = try scenario.ScenarioAsset.init(testing.allocator, "legacy_flow", "scenarios/legacy_flow.lscenario", scenario_bytes);
    defer parsed_scenario.deinit();
    try testing.expectEqual(scenario.AssetStatus.ok, parsed_scenario.status);
    try testing.expectEqualStrings("legacy_flow", parsed_scenario.scenario.?.name);
    try testing.expectEqual(@as(usize, 2), parsed_scenario.scenario.?.steps.len);
    var future_scenario = try scenario.ScenarioAsset.init(testing.allocator, "future_flow", "scenarios/future_flow.lscenario",
        \\loomis_scenario = 2
        \\name = future_flow
        \\scene = scenes/main.scene
    );
    defer future_scenario.deinit();
    try testing.expectEqual(scenario.AssetStatus.invalid, future_scenario.status);
    try testing.expect(std.mem.indexOf(u8, future_scenario.diagnostic, "unsupported loomis_scenario version") != null);

    const model_bytes = try readFixture(testing.allocator, "model_v1.lmdef");
    defer testing.allocator.free(model_bytes);
    var parsed_model = try model_definition.parse(testing.allocator, model_bytes);
    defer parsed_model.deinit();
    try testing.expectEqualStrings("legacy_box", parsed_model.name);
    try testing.expectEqual(@as(usize, 1), parsed_model.specs.len);
    try testing.expectEqual(@as(usize, 1), parsed_model.nodes.len);
    try testing.expectError(error.UnsupportedModelDefVersion, model_definition.parse(testing.allocator,
        \\loomis_model_def = 2
        \\name = future_box
        \\node = @root mesh=1
    ));
    try testing.expectError(error.UnsupportedModelDefVersion, model_definition.parse(testing.allocator,
        \\loomis_model_def = 0
        \\name = old_box
        \\node = @root mesh=1
    ));
}

test "released animation clip fixture parses, round-trips, and rejects unknown versions" {
    const bytes = try readFixture(testing.allocator, "animation_v1.lanim");
    defer testing.allocator.free(bytes);
    var clip = try animation.parse(testing.allocator, bytes);
    defer clip.deinit();
    try testing.expectEqualStrings("legacy_bob", clip.name);
    try testing.expectEqual(@as(f32, 2), clip.duration);
    try testing.expectEqual(@as(usize, 1), clip.tracks.len);
    try testing.expectEqual(animation.Property.position, clip.tracks[0].property);
    try testing.expectEqualStrings("@self", clip.tracks[0].target);

    const encoded = try clip.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    var reparsed = try animation.parse(testing.allocator, encoded);
    defer reparsed.deinit();
    try testing.expectEqualStrings("legacy_bob", reparsed.name);
    try testing.expectError(error.UnsupportedAnimationVersion, animation.parse(testing.allocator,
        \\loomis_animation = 2
        \\name = future_clip
        \\duration = 1
        \\track = position | @self | linear
        \\key = 0 | 0, 0, 0
    ));
    try testing.expectError(error.UnsupportedAnimationVersion, animation.parse(testing.allocator,
        \\loomis_animation = 0
        \\name = old_clip
        \\duration = 1
        \\track = position | @self | linear
        \\key = 0 | 0, 0, 0
    ));
    var asset = try animation.ClipAsset.init(testing.allocator, "legacy_bob", "animations/legacy_bob.lanim", bytes);
    defer asset.deinit();
    try testing.expectEqual(animation.AssetStatus.ok, asset.status);
}

test "internal snapshot version rejects unknown layouts" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    const bytes = try snapshot.encode(testing.allocator, &world);
    defer testing.allocator.free(bytes);
    try testing.expectEqual(versioning.ecs_snapshot.current, versionAt(bytes, snapshot.magic.len));
    const future = try testing.allocator.dupe(u8, bytes);
    defer testing.allocator.free(future);
    setVersion(future, snapshot.magic.len, versioning.ecs_snapshot.current + 1);
    try testing.expectError(error.UnsupportedSnapshotVersion, snapshot.decode(testing.allocator, &world, future));
    setVersion(future, snapshot.magic.len, versioning.ecs_snapshot.current - 1);
    try testing.expectError(error.UnsupportedSnapshotVersion, snapshot.decode(testing.allocator, &world, future));
}
