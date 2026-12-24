//! Project-level deterministic asset cooking with a disposable incremental cache.
//!
//! The cache lives under `<project>/.loomis/cook/` and stores the last cooked pack plus
//! source SHA-256 metadata. Unchanged sources copy their cooked records from the cached pack,
//! so importers, audio decoders, and font rasterisation are skipped; the resulting pack bytes
//! are identical to a cold cook.

const std = @import("std");
const pack_mod = @import("pack.zig");
const cook = @import("cook.zig");
const font_cook = @import("font_cook.zig");
const project_mod = @import("../project/manifest.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const AssetPack = pack_mod.AssetPack;

pub const cache_header = "loomis_cook_cache = 1";

pub const AudioCookFn = *const fn (pack: *AssetPack, name: []const u8, path: []const u8, bytes: []const u8) anyerror!void;

pub const Options = struct {
    use_cache: bool = true,
    cache_dir: ?[]const u8 = null,
    font_pixel_sizes: []const u16 = &font_cook.default_pixel_sizes,
    audio_cook: ?AudioCookFn = null,
};

pub const Stats = struct {
    textures: usize = 0,
    meshes: usize = 0,
    audios: usize = 0,
    scripts: usize = 0,
    fonts: usize = 0,
    reused: usize = 0,
    cooked: usize = 0,
    bytes: usize = 0,
};

const CacheEntry = struct {
    kind: []const u8,
    name: []const u8,
    path: []const u8,
    options: []const u8,
    source_hash: [64]u8,
};

fn sourceHash(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r");
}

fn parseCacheMetadata(arena: Allocator, bytes: []const u8) ![]CacheEntry {
    var entries: ArrayList(CacheEntry) = .empty;
    var saw_header = false;
    var lines = std.mem.splitScalar(u8, bytes, '\n');
    while (lines.next()) |raw_line| {
        const line = trim(raw_line);
        if (line.len == 0 or line[0] == '#') continue;
        if (!saw_header) {
            if (!std.mem.eql(u8, line, cache_header)) return error.InvalidCookCache;
            saw_header = true;
            continue;
        }
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidCookCache;
        const key = trim(line[0..equals]);
        const value = trim(line[equals + 1 ..]);
        if (std.mem.eql(u8, key, "count")) {
            _ = std.fmt.parseInt(usize, value, 10) catch return error.InvalidCookCache;
            continue;
        }
        if (!std.mem.eql(u8, key, "entry")) return error.InvalidCookCache;
        var parts: [5][]const u8 = undefined;
        var part_count: usize = 0;
        var tokens = std.mem.splitScalar(u8, value, '|');
        while (tokens.next()) |token| {
            if (part_count >= parts.len) return error.InvalidCookCache;
            parts[part_count] = trim(token);
            part_count += 1;
        }
        if (part_count != 5) return error.InvalidCookCache;
        if (parts[4].len != 64) return error.InvalidCookCache;
        var hash: [64]u8 = undefined;
        for (parts[4], 0..) |char, index| {
            if (!std.ascii.isHex(char)) return error.InvalidCookCache;
            hash[index] = std.ascii.toLower(char);
        }
        try entries.append(arena, .{
            .kind = try arena.dupe(u8, parts[0]),
            .name = try arena.dupe(u8, parts[1]),
            .path = try arena.dupe(u8, parts[2]),
            .options = try arena.dupe(u8, parts[3]),
            .source_hash = hash,
        });
    }
    if (!saw_header) return error.InvalidCookCache;
    return entries.toOwnedSlice(arena);
}

fn findCacheEntry(entries: []const CacheEntry, kind: []const u8, name: []const u8, path: []const u8, options: []const u8, hash: [64]u8) ?*const CacheEntry {
    for (entries) |*entry| {
        if (!std.mem.eql(u8, entry.kind, kind)) continue;
        if (!std.mem.eql(u8, entry.name, name)) continue;
        if (!std.mem.eql(u8, entry.path, path)) continue;
        if (!std.mem.eql(u8, entry.options, options)) continue;
        if (!std.mem.eql(u8, &entry.source_hash, &hash)) continue;
        return entry;
    }
    return null;
}

fn appendCacheEntry(allocator: Allocator, entries: *ArrayList(CacheEntry), kind: []const u8, name: []const u8, path: []const u8, options: []const u8, hash: [64]u8) !void {
    try entries.append(allocator, .{
        .kind = try allocator.dupe(u8, kind),
        .name = try allocator.dupe(u8, name),
        .path = try allocator.dupe(u8, path),
        .options = try allocator.dupe(u8, options),
        .source_hash = hash,
    });
}

fn encodeCacheMetadata(allocator: Allocator, entries: []const CacheEntry) ![]u8 {
    var output: ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    try output.print(allocator, "{s}\ncount = {d}\n", .{ cache_header, entries.len });
    for (entries) |entry| {
        try output.print(allocator, "entry = {s} | {s} | {s} | {s} | {s}\n", .{
            entry.kind,
            entry.name,
            entry.path,
            entry.options,
            entry.source_hash[0..],
        });
    }
    return output.toOwnedSlice(allocator);
}

fn meshOptionsText(allocator: Allocator, asset: project_mod.SourceAsset) ![]const u8 {
    if (asset.import.fit) |fit| {
        return std.fmt.allocPrint(allocator, "scale={d};fit={d}", .{ asset.import.scale, fit });
    }
    return std.fmt.allocPrint(allocator, "scale={d}", .{asset.import.scale});
}

fn fontOptionsText(allocator: Allocator, sizes: []const u16) ![]const u8 {
    var output: ArrayList(u8) = .empty;
    try output.print(allocator, "sizes=", .{});
    for (sizes, 0..) |size, index| {
        if (index != 0) try output.append(allocator, ',');
        try output.print(allocator, "{d}", .{size});
    }
    return output.toOwnedSlice(allocator);
}

fn copyCachedMeshes(pack: *AssetPack, cached: *const AssetPack, base_name: []const u8) !bool {
    var copied = false;
    for (cached.meshes.items) |mesh| {
        const exact = std.mem.eql(u8, mesh.name, base_name);
        const prefixed = mesh.name.len > base_name.len and
            std.mem.startsWith(u8, mesh.name, base_name) and
            mesh.name[base_name.len] == '/';
        if (!exact and !prefixed) continue;
        try pack.addMesh(mesh.name, .{ .vertices = mesh.vertices, .indices = mesh.indices });
        copied = true;
    }
    return copied;
}

fn writeFileCreatingParents(io: std.Io, allocator: Allocator, path: []const u8, bytes: []const u8) !void {
    if (std.fs.path.dirname(path)) |parent| {
        if (parent.len > 0) std.Io.Dir.cwd().createDirPath(io, parent) catch {};
    }
    _ = allocator;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes });
}

pub fn cookProject(io: std.Io, allocator: Allocator, project_dir: []const u8, output_path: []const u8, options: Options) !Stats {
    const manifest_path = try std.fs.path.join(allocator, &.{ project_dir, "loomis.project" });
    defer allocator.free(manifest_path);
    const manifest_bytes = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path, allocator, .limited(4 * 1024 * 1024));
    defer allocator.free(manifest_bytes);
    var project = try project_mod.Project.parse(allocator, manifest_bytes);
    defer project.deinit();

    var meta_arena_state = std.heap.ArenaAllocator.init(allocator);
    defer meta_arena_state.deinit();
    const meta_allocator = meta_arena_state.allocator();

    const cache_dir = if (options.cache_dir) |dir|
        try meta_allocator.dupe(u8, dir)
    else
        try std.fs.path.join(meta_allocator, &.{ project_dir, ".loomis", "cook" });
    const cache_meta_path = try std.fs.path.join(meta_allocator, &.{ cache_dir, "cache.txt" });
    const cache_pack_path = try std.fs.path.join(meta_allocator, &.{ cache_dir, "cooked.lmpack" });

    var cached_entries: []CacheEntry = &.{};
    var cached_pack: ?AssetPack = null;
    defer if (cached_pack) |*cache| cache.deinit();
    if (options.use_cache) {
        const meta_bytes = std.Io.Dir.cwd().readFileAlloc(io, cache_meta_path, meta_allocator, .limited(16 * 1024 * 1024)) catch null;
        const pack_bytes = std.Io.Dir.cwd().readFileAlloc(io, cache_pack_path, meta_allocator, .limited(256 * 1024 * 1024)) catch null;
        if (meta_bytes != null and pack_bytes != null) {
            const entries_result = parseCacheMetadata(meta_allocator, meta_bytes.?);
            const pack_result = AssetPack.decode(meta_allocator, pack_bytes.?);
            if (entries_result) |entries| {
                cached_entries = entries;
                cached_pack = pack_result catch null;
            } else |_| {}
        }
    }

    var pack = AssetPack.init(meta_allocator);
    defer pack.deinit();
    var new_entries: ArrayList(CacheEntry) = .empty;
    var stats = Stats{};

    const max_source_bytes = 64 * 1024 * 1024;
    const font_options = try fontOptionsText(meta_allocator, options.font_pixel_sizes);

    for (project.textures.items) |asset| {
        const source_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        defer allocator.free(source_path);
        const source = try std.Io.Dir.cwd().readFileAlloc(io, source_path, allocator, .limited(max_source_bytes));
        defer allocator.free(source);
        const hash = sourceHash(source);
        var reused = false;
        if (cached_pack) |*cache| {
            if (findCacheEntry(cached_entries, "texture", asset.name, asset.path, "", hash) != null) {
                if (cache.findTexture(asset.name)) |texture| {
                    try pack.addTexture(asset.name, texture.width, texture.height, texture.rgba);
                    reused = true;
                }
            }
        }
        if (!reused) {
            cook.cookTexture(&pack, asset.name, source) catch |err| {
                std.debug.print("cook: texture {s} failed: {s}\n", .{ asset.path, @errorName(err) });
                return err;
            };
        }
        try appendCacheEntry(meta_allocator, &new_entries, "texture", asset.name, asset.path, "", hash);
        if (reused) stats.reused += 1 else stats.cooked += 1;
        stats.textures += 1;
    }

    for (project.meshes.items) |asset| {
        const source_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        defer allocator.free(source_path);
        const source = try std.Io.Dir.cwd().readFileAlloc(io, source_path, allocator, .limited(max_source_bytes));
        defer allocator.free(source);
        const hash = sourceHash(source);
        const mesh_options = try meshOptionsText(meta_allocator, asset);
        var reused = false;
        if (cached_pack) |*cache| {
            if (findCacheEntry(cached_entries, "mesh", asset.name, asset.path, mesh_options, hash) != null) {
                reused = try copyCachedMeshes(&pack, cache, asset.name);
            }
        }
        if (!reused) {
            cook.cookMesh(&pack, asset.name, asset.path, source, asset.import.scale, asset.import.fit) catch |err| {
                std.debug.print("cook: mesh {s} failed: {s}\n", .{ asset.path, @errorName(err) });
                return err;
            };
        }
        try appendCacheEntry(meta_allocator, &new_entries, "mesh", asset.name, asset.path, mesh_options, hash);
        if (reused) stats.reused += 1 else stats.cooked += 1;
        stats.meshes += 1;
    }

    for (project.sounds.items) |asset| {
        const source_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        defer allocator.free(source_path);
        const source = try std.Io.Dir.cwd().readFileAlloc(io, source_path, allocator, .limited(max_source_bytes));
        defer allocator.free(source);
        const hash = sourceHash(source);
        var reused = false;
        if (cached_pack) |*cache| {
            if (findCacheEntry(cached_entries, "sound", asset.name, asset.path, "", hash) != null) {
                if (cache.findAudio(asset.name)) |audio| {
                    try pack.addAudio(asset.name, audio.sample_rate, audio.channels, audio.pcm);
                    reused = true;
                }
            }
        }
        if (!reused) {
            if (options.audio_cook) |audio_cook| {
                audio_cook(&pack, asset.name, asset.path, source) catch |err| {
                    std.debug.print("cook: sound {s} failed: {s}\n", .{ asset.path, @errorName(err) });
                    return err;
                };
            } else {
                cook.cookWavAudio(&pack, asset.name, source) catch |err| {
                    std.debug.print("cook: sound {s} failed: {s}\n", .{ asset.path, @errorName(err) });
                    return err;
                };
            }
        }
        try appendCacheEntry(meta_allocator, &new_entries, "sound", asset.name, asset.path, "", hash);
        if (reused) stats.reused += 1 else stats.cooked += 1;
        stats.audios += 1;
    }

    for (project.scripts.items) |asset| {
        const source_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        defer allocator.free(source_path);
        const source = try std.Io.Dir.cwd().readFileAlloc(io, source_path, allocator, .limited(8 * 1024 * 1024));
        defer allocator.free(source);
        const hash = sourceHash(source);
        var reused = false;
        if (cached_pack) |*cache| {
            if (findCacheEntry(cached_entries, "script", asset.name, asset.path, "", hash) != null) {
                if (cache.findScript(asset.name)) |script| {
                    try pack.addScript(asset.name, script.source);
                    reused = true;
                }
            }
        }
        if (!reused) try pack.addScript(asset.name, source);
        try appendCacheEntry(meta_allocator, &new_entries, "script", asset.name, asset.path, "", hash);
        if (reused) stats.reused += 1 else stats.cooked += 1;
        stats.scripts += 1;
    }

    for (project.fonts.items) |asset| {
        const source_path = try std.fs.path.join(allocator, &.{ project_dir, asset.path });
        defer allocator.free(source_path);
        const source = try std.Io.Dir.cwd().readFileAlloc(io, source_path, allocator, .limited(max_source_bytes));
        defer allocator.free(source);
        const hash = sourceHash(source);
        var reused = false;
        if (cached_pack) |*cache| {
            if (findCacheEntry(cached_entries, "font", asset.name, asset.path, font_options, hash) != null) {
                if (cache.findFont(asset.name)) |font| {
                    try pack.addFont(font.*);
                    reused = true;
                }
            }
        }
        if (!reused) {
            font_cook.cookFont(&pack, asset.name, source, .{ .pixel_sizes = options.font_pixel_sizes }) catch |err| {
                std.debug.print("cook: font {s} failed: {s}\n", .{ asset.path, @errorName(err) });
                return err;
            };
        }
        try appendCacheEntry(meta_allocator, &new_entries, "font", asset.name, asset.path, font_options, hash);
        if (reused) stats.reused += 1 else stats.cooked += 1;
        stats.fonts += 1;
    }

    const bytes = try pack.encode(meta_allocator);
    try writeFileCreatingParents(io, allocator, output_path, bytes);
    stats.bytes = bytes.len;

    if (options.use_cache) {
        try writeFileCreatingParents(io, allocator, cache_pack_path, bytes);
        const metadata = try encodeCacheMetadata(meta_allocator, new_entries.items);
        try writeFileCreatingParents(io, allocator, cache_meta_path, metadata);
    }
    return stats;
}

const testing = std.testing;

test "incremental project cooking reuses unchanged assets and equals a cold pack" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const project_dir = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path[0..]});
    defer testing.allocator.free(project_dir);

    try tmp.dir.createDirPath(testing.io, "assets");
    try tmp.dir.createDirPath(testing.io, "scripts");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "loomis.project", .data =
        \\loomis_project = 1
        \\name = Cook Cache Test
        \\texture = pixel = assets/pixel.ppm
        \\mesh = tri = assets/tri.obj
        \\script = main = scripts/main.luau
    });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "assets/pixel.ppm", .data = "P6\n1 1\n255\n" ++ [_]u8{ 10, 20, 30 } });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "assets/tri.obj", .data = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "scripts/main.luau", .data = "return { update = function() end }" });

    const output_a = try std.fs.path.join(testing.allocator, &.{ project_dir, "out-a.pack" });
    defer testing.allocator.free(output_a);
    const output_b = try std.fs.path.join(testing.allocator, &.{ project_dir, "out-b.pack" });
    defer testing.allocator.free(output_b);
    const output_cold = try std.fs.path.join(testing.allocator, &.{ project_dir, "out-cold.pack" });
    defer testing.allocator.free(output_cold);

    const first = try cookProject(testing.io, testing.allocator, project_dir, output_a, .{});
    try testing.expectEqual(@as(usize, 3), first.cooked);
    try testing.expectEqual(@as(usize, 0), first.reused);
    try testing.expectEqual(@as(usize, 1), first.textures);
    try testing.expectEqual(@as(usize, 1), first.meshes);
    try testing.expectEqual(@as(usize, 1), first.scripts);

    const second = try cookProject(testing.io, testing.allocator, project_dir, output_b, .{});
    try testing.expectEqual(@as(usize, 0), second.cooked);
    try testing.expectEqual(@as(usize, 3), second.reused);

    const bytes_a = try std.Io.Dir.cwd().readFileAlloc(testing.io, output_a, testing.allocator, .limited(1024 * 1024));
    defer testing.allocator.free(bytes_a);
    const bytes_b = try std.Io.Dir.cwd().readFileAlloc(testing.io, output_b, testing.allocator, .limited(1024 * 1024));
    defer testing.allocator.free(bytes_b);
    try testing.expectEqualSlices(u8, bytes_a, bytes_b);

    // One changed script re-cooks only that asset and still matches a cold cook exactly.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "scripts/main.luau", .data = "return { update = function() return 1 end }" });
    const third = try cookProject(testing.io, testing.allocator, project_dir, output_b, .{});
    try testing.expectEqual(@as(usize, 1), third.cooked);
    try testing.expectEqual(@as(usize, 2), third.reused);
    const cold = try cookProject(testing.io, testing.allocator, project_dir, output_cold, .{ .use_cache = false });
    try testing.expectEqual(@as(usize, 3), cold.cooked);
    try testing.expectEqual(@as(usize, 0), cold.reused);
    const bytes_incremental = try std.Io.Dir.cwd().readFileAlloc(testing.io, output_b, testing.allocator, .limited(1024 * 1024));
    defer testing.allocator.free(bytes_incremental);
    const bytes_cold = try std.Io.Dir.cwd().readFileAlloc(testing.io, output_cold, testing.allocator, .limited(1024 * 1024));
    defer testing.allocator.free(bytes_cold);
    try testing.expectEqualSlices(u8, bytes_incremental, bytes_cold);

    // Corrupt cache metadata falls back to a cold cook and is repaired.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".loomis/cook/cache.txt", .data = "not a cache" });
    const repaired = try cookProject(testing.io, testing.allocator, project_dir, output_a, .{});
    try testing.expectEqual(@as(usize, 0), repaired.reused);
    try testing.expectEqual(@as(usize, 3), repaired.cooked);

    var decoded = try AssetPack.decode(testing.allocator, bytes_incremental);
    defer decoded.deinit();
    try testing.expect(decoded.findTexture("pixel") != null);
    try testing.expect(decoded.findMesh("tri") != null);
    try testing.expectEqualStrings("return { update = function() return 1 end }", decoded.findScript("main").?.source);
}
