//! Central file-format version registry and compatibility policy.
//!
//! Format readers may accept released older layouts and migrate them in memory; writers always
//! emit the current version. Readers must reject unknown newer versions instead of guessing.
//! Version numbers are part of the on-disk contract and are only raised when a layout change
//! requires it. See `docs/adr/0008-file-format-versioning.md` for the full policy.

const std = @import("std");

pub const Policy = enum {
    /// Reader accepts released older layouts and upgrades them in memory; writer emits current.
    migrate_forward,
    /// Only the current layout has been released so far; any other version is rejected.
    exact_current,
};

pub const Format = enum {
    project_manifest,
    scene_document,
    asset_pack,
    prefab_asset,
    prefab_document,
    model_document,
    model_definition,
    tileset,
    tilemap,
    level_geometry,
    data_schema,
    data_table,
    scenario,
    animation_clip,
    ecs_snapshot,
};

pub const VersionSpan = struct {
    current: u32,
    min_supported: u32,
};

pub const project_manifest = VersionSpan{ .current = 2, .min_supported = 1 };
pub const scene_document = VersionSpan{ .current = 6, .min_supported = 1 };
pub const asset_pack = VersionSpan{ .current = 4, .min_supported = 1 };
pub const prefab_asset = VersionSpan{ .current = 1, .min_supported = 1 };
pub const prefab_document = VersionSpan{ .current = 1, .min_supported = 1 };
pub const model_document = VersionSpan{ .current = 1, .min_supported = 1 };
pub const model_definition = VersionSpan{ .current = 1, .min_supported = 1 };
pub const tileset = VersionSpan{ .current = 2, .min_supported = 2 };
pub const tilemap = VersionSpan{ .current = 1, .min_supported = 1 };
pub const level_geometry = VersionSpan{ .current = 1, .min_supported = 1 };
pub const data_schema = VersionSpan{ .current = 1, .min_supported = 1 };
pub const data_table = VersionSpan{ .current = 1, .min_supported = 1 };
pub const scenario = VersionSpan{ .current = 1, .min_supported = 1 };
pub const animation_clip = VersionSpan{ .current = 2, .min_supported = 1 };
pub const ecs_snapshot = VersionSpan{ .current = 3, .min_supported = 3 };

pub const FormatInfo = struct {
    format: Format,
    name: []const u8,
    extension: []const u8,
    owner: []const u8,
    current: u32,
    min_supported: u32,
    policy: Policy,
};

pub const formats = [_]FormatInfo{
    .{ .format = .project_manifest, .name = "loomis.project", .extension = ".project", .owner = "src/project/manifest.zig", .current = project_manifest.current, .min_supported = project_manifest.min_supported, .policy = .migrate_forward },
    .{ .format = .scene_document, .name = "Scene document", .extension = ".scene", .owner = "src/scene_document.zig", .current = scene_document.current, .min_supported = scene_document.min_supported, .policy = .migrate_forward },
    .{ .format = .asset_pack, .name = "Cooked asset pack", .extension = ".lmpack", .owner = "src/assets/pack.zig", .current = asset_pack.current, .min_supported = asset_pack.min_supported, .policy = .migrate_forward },
    .{ .format = .prefab_asset, .name = "Prefab asset", .extension = ".lprefab", .owner = "src/prefab.zig", .current = prefab_asset.current, .min_supported = prefab_asset.min_supported, .policy = .exact_current },
    .{ .format = .prefab_document, .name = "Scene prefab overrides", .extension = "(embedded)", .owner = "src/prefab.zig", .current = prefab_document.current, .min_supported = prefab_document.min_supported, .policy = .exact_current },
    .{ .format = .model_document, .name = "Embedded model document", .extension = "(embedded)", .owner = "src/model_io.zig", .current = model_document.current, .min_supported = model_document.min_supported, .policy = .exact_current },
    .{ .format = .model_definition, .name = "Project model definition", .extension = ".lmdef", .owner = "src/model_definition.zig", .current = model_definition.current, .min_supported = model_definition.min_supported, .policy = .exact_current },
    .{ .format = .tileset, .name = "Tileset asset", .extension = ".ltileset", .owner = "src/tile_assets.zig", .current = tileset.current, .min_supported = tileset.min_supported, .policy = .exact_current },
    .{ .format = .tilemap, .name = "Tilemap asset", .extension = ".ltilemap", .owner = "src/tile_assets.zig", .current = tilemap.current, .min_supported = tilemap.min_supported, .policy = .exact_current },
    .{ .format = .level_geometry, .name = "Structural level geometry asset", .extension = ".llevel", .owner = "src/level_geometry.zig", .current = level_geometry.current, .min_supported = level_geometry.min_supported, .policy = .exact_current },
    .{ .format = .data_schema, .name = "Typed data schema", .extension = ".ldschema", .owner = "src/data_assets.zig", .current = data_schema.current, .min_supported = data_schema.min_supported, .policy = .exact_current },
    .{ .format = .data_table, .name = "Typed data table", .extension = ".ldata", .owner = "src/data_assets.zig", .current = data_table.current, .min_supported = data_table.min_supported, .policy = .exact_current },
    .{ .format = .scenario, .name = "Project smoke scenario", .extension = ".lscenario", .owner = "src/project/scenario.zig", .current = scenario.current, .min_supported = scenario.min_supported, .policy = .exact_current },
    .{ .format = .animation_clip, .name = "Animation clip", .extension = ".lanim", .owner = "src/animation.zig", .current = animation_clip.current, .min_supported = animation_clip.min_supported, .policy = .migrate_forward },
    .{ .format = .ecs_snapshot, .name = "Runtime ECS snapshot", .extension = "(internal)", .owner = "src/ecs/snapshot.zig", .current = ecs_snapshot.current, .min_supported = ecs_snapshot.min_supported, .policy = .exact_current },
};

pub const Compatibility = enum {
    current,
    legacy,
    unsupported_older,
    unsupported_newer,
};

pub fn info(format: Format) *const FormatInfo {
    return &formats[@backingInt(format)];
}

pub fn classify(format: Format, version: u32) Compatibility {
    const entry = info(format);
    if (version == entry.current) return .current;
    if (version > entry.current) return .unsupported_newer;
    if (version < entry.min_supported) return .unsupported_older;
    return .legacy;
}

pub fn isSupported(format: Format, version: u32) bool {
    return switch (classify(format, version)) {
        .current, .legacy => true,
        .unsupported_older, .unsupported_newer => false,
    };
}

/// Parse a text header line of the form `key = <unsigned integer>`. Returns null for a
/// missing/malformed key-to-value separator, a non-numeric version, or overflow.
pub fn parseHeaderLine(line: []const u8, key: []const u8) ?u32 {
    const equals = std.mem.indexOfScalar(u8, line, '=') orelse return null;
    const actual_key = std.mem.trim(u8, line[0..equals], " \t\r");
    if (!std.mem.eql(u8, actual_key, key)) return null;
    const value = std.mem.trim(u8, line[equals + 1 ..], " \t\r");
    if (value.len == 0) return null;
    return std.fmt.parseInt(u32, value, 10) catch null;
}

const testing = std.testing;

test "format registry records compatible spans and policies" {
    try testing.expectEqual(@as(usize, @typeInfo(Format).@"enum".field_names.len), formats.len);
    for (formats, 0..) |entry, index| {
        try testing.expectEqual(@as(usize, @backingInt(entry.format)), index);
        try testing.expect(entry.current >= entry.min_supported);
        try testing.expect(entry.min_supported >= 1);
        try testing.expect(entry.name.len != 0 and entry.owner.len != 0 and entry.extension.len != 0);
        if (entry.policy == .exact_current) {
            try testing.expectEqual(entry.min_supported, entry.current);
        }
    }
}

test "format compatibility classifies current, legacy, older, and newer versions" {
    try testing.expectEqual(Compatibility.current, classify(.scene_document, 6));
    try testing.expectEqual(Compatibility.legacy, classify(.scene_document, 4));
    try testing.expectEqual(Compatibility.legacy, classify(.scene_document, 1));
    try testing.expectEqual(Compatibility.unsupported_older, classify(.scene_document, 0));
    try testing.expectEqual(Compatibility.unsupported_newer, classify(.scene_document, 7));
    try testing.expect(isSupported(.scene_document, 6));
    try testing.expect(isSupported(.scene_document, 1));
    try testing.expect(!isSupported(.scene_document, 7));

    try testing.expectEqual(Compatibility.current, classify(.asset_pack, 4));
    try testing.expectEqual(Compatibility.legacy, classify(.asset_pack, 1));
    try testing.expectEqual(Compatibility.unsupported_newer, classify(.asset_pack, 5));

    try testing.expectEqual(Compatibility.current, classify(.prefab_asset, 1));
    try testing.expectEqual(Compatibility.unsupported_older, classify(.prefab_asset, 0));
    try testing.expectEqual(Compatibility.unsupported_newer, classify(.prefab_asset, 2));
    try testing.expect(isSupported(.project_manifest, 1));
    try testing.expect(isSupported(.project_manifest, 2));
    try testing.expect(!isSupported(.project_manifest, 3));
}

test "text header version parser requires exact key and numeric value" {
    try testing.expectEqual(@as(?u32, 2), parseHeaderLine("loomis_project = 2", "loomis_project"));
    try testing.expectEqual(@as(?u32, 1), parseHeaderLine(" loomis_data_schema = 1 ", "loomis_data_schema"));
    try testing.expect(parseHeaderLine("loomis_project = nope", "loomis_project") == null);
    try testing.expect(parseHeaderLine("loomis_project = 2", "loomis_scenario") == null);
    try testing.expect(parseHeaderLine("loomis_project 2", "loomis_project") == null);
    try testing.expect(parseHeaderLine("loomis_project =", "loomis_project") == null);
}
