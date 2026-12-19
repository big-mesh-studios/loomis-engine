//! Source asset cooker for the first runtime pack format.
//!
//! Usage:
//!   assetc <output.pack> [texture:<name>=<path.ppm|pgm>] [mesh:<name>=<path.obj|stl|3mf>] ...
//!   assetc cook <project-dir> <output.pack>
//!
//! The second form reads `<project-dir>/loomis.project` and cooks every declared texture and
//! mesh into one runtime pack. The CLI is native-only; wasm games consume the resulting pack
//! bytes through their host.

const std = @import("std");
const loomis = @import("loomis");

const max_source_bytes = 64 * 1024 * 1024;

fn usage() void {
    std.debug.print(
        "usage: assetc <output.pack> [texture:<name>=<path.ppm|pgm>] [mesh:<name>=<path.obj|stl|3mf>] ...\n" ++
            "       assetc cook <project-dir> <output.pack>\n",
        .{},
    );
}

fn loadImage(arena: std.mem.Allocator, bytes: []const u8) !loomis.assets.ppm.Image {
    if (std.mem.startsWith(u8, bytes, "P5")) return loomis.assets.ppm.parsePgm(arena, bytes);
    return loomis.assets.ppm.parse(arena, bytes);
}

fn addMeshSource(pack: *loomis.assets.AssetPack, arena: std.mem.Allocator, name: []const u8, source: []const u8, path: []const u8) !void {
    if (std.mem.endsWith(u8, path, ".3mf") or std.mem.endsWith(u8, path, ".3MF")) {
        var model = try loomis.assets.three_mf.parse(arena, source);
        defer model.deinit(arena);
        if (model.parts.len == 1) {
            try pack.addMesh(name, model.parts[0].data());
        } else {
            for (model.parts) |part| {
                const part_name = try std.fmt.allocPrint(arena, "{s}/{s}", .{ name, part.name });
                try pack.addMesh(part_name, part.data());
            }
        }
    } else if (std.mem.endsWith(u8, path, ".stl") or std.mem.endsWith(u8, path, ".STL")) {
        var mesh = try loomis.assets.stl.parse(arena, source);
        defer mesh.deinit(arena);
        try pack.addMesh(name, mesh.data());
    } else {
        var mesh = try loomis.assets.obj.parse(arena, source);
        defer mesh.deinit(arena);
        try pack.addMesh(name, mesh.data());
    }
}

fn cookProject(init: std.process.Init, arena: std.mem.Allocator, pack: *loomis.assets.AssetPack, project_dir: []const u8) !void {
    const manifest_path = try std.fs.path.join(arena, &.{ project_dir, "loomis.project" });
    const manifest_bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, manifest_path, arena, .limited(max_source_bytes));
    var project = try loomis.project.Project.parse(arena, manifest_bytes);
    defer project.deinit();

    for (project.textures.items) |asset| {
        const path = try std.fs.path.join(arena, &.{ project_dir, asset.path });
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(max_source_bytes));
        var image = try loadImage(arena, source);
        defer image.deinit(arena);
        try pack.addTexture(asset.name, image.width, image.height, image.rgba);
    }
    for (project.meshes.items) |asset| {
        const path = try std.fs.path.join(arena, &.{ project_dir, asset.path });
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(max_source_bytes));
        try addMeshSource(pack, arena, asset.name, source, asset.path);
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2) {
        usage();
        return error.InvalidArguments;
    }

    var pack = loomis.assets.AssetPack.init(arena);
    defer pack.deinit();

    const cook_mode = std.mem.eql(u8, args[1], "cook");
    if (cook_mode) {
        if (args.len != 4) {
            usage();
            return error.InvalidArguments;
        }
        try cookProject(init, arena, &pack, args[2]);
    } else for (args[2..]) |argument| {
        const equals = std.mem.indexOfScalar(u8, argument, '=') orelse return error.InvalidAssetSpec;
        const selector = argument[0..equals];
        const path = argument[equals + 1 ..];
        const colon = std.mem.indexOfScalar(u8, selector, ':') orelse return error.InvalidAssetSpec;
        const kind = selector[0..colon];
        const name = selector[colon + 1 ..];
        if (name.len == 0 or path.len == 0) return error.InvalidAssetSpec;

        const source = try std.Io.Dir.cwd().readFileAlloc(
            init.io,
            path,
            arena,
            .limited(max_source_bytes),
        );

        if (std.mem.eql(u8, kind, "texture")) {
            var image = try loadImage(arena, source);
            defer image.deinit(arena);
            try pack.addTexture(name, image.width, image.height, image.rgba);
        } else if (std.mem.eql(u8, kind, "mesh")) {
            try addMeshSource(&pack, arena, name, source, path);
        } else {
            return error.UnknownAssetKind;
        }
    }

    const output_path = if (cook_mode) args[3] else args[1];
    const bytes = try pack.encode(arena);
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = output_path,
        .data = bytes,
    });
    std.debug.print("assetc: wrote {s} ({d} bytes, {d} textures, {d} meshes)\n", .{
        output_path,
        bytes.len,
        pack.textures.items.len,
        pack.meshes.items.len,
    });
}
