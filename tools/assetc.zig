//! Source asset cooker for the first runtime pack format.
//!
//! Usage:
//!   assetc <output.pack> [texture:<name>=<path.ppm|pgm>] [mesh:<name>=<path.obj|stl|3mf>] [sound:<name>=<path.ogg>] ...
//!   assetc cook <project-dir> <output.pack>
//!
//! The second form reads `<project-dir>/loomis.project` and cooks every declared texture and
//! mesh into one runtime pack. The CLI is native-only; wasm games consume the resulting pack
//! bytes through their host.

const std = @import("std");
const loomis = @import("loomis");

const max_source_bytes = 64 * 1024 * 1024;

extern fn stb_vorbis_decode_memory(
    memory: [*]const u8,
    length: c_int,
    channels: *c_int,
    sample_rate: *c_int,
    output: *?[*]i16,
) c_int;

fn addSoundSource(pack: *loomis.assets.AssetPack, name: []const u8, source: []const u8) !void {
    if (source.len > std.math.maxInt(c_int)) return error.OggTooLarge;
    var channels: c_int = 0;
    var sample_rate: c_int = 0;
    var output: ?[*]i16 = null;
    const sample_count = stb_vorbis_decode_memory(source.ptr, @intCast(source.len), &channels, &sample_rate, &output);
    if (sample_count <= 0 or output == null or channels <= 0 or sample_rate <= 0) return error.OggDecodeFailed;
    defer std.c.free(@ptrCast(output.?));
    const pcm = output.?[0..@intCast(sample_count)];
    try pack.addAudio(name, @intCast(sample_rate), @intCast(channels), pcm);
}

fn usage() void {
    std.debug.print(
        "usage: assetc <output.pack> [texture:<name>=<path.ppm|pgm>] [mesh:<name>=<path.obj|stl|3mf>] [sound:<name>=<path.ogg>] ...\n" ++
            "       assetc cook <project-dir> <output.pack>\n",
        .{},
    );
}

fn loadImage(arena: std.mem.Allocator, bytes: []const u8) !loomis.assets.ppm.Image {
    if (std.mem.startsWith(u8, bytes, "P5")) return loomis.assets.ppm.parsePgm(arena, bytes);
    return loomis.assets.ppm.parse(arena, bytes);
}

fn resolveImportFactor(options: loomis.project.MeshImportOptions, parts: []const []loomis.render.types.Vertex) !f32 {
    if (options.fit) |target| {
        var bounds: loomis.render.mesh.Bounds = .{};
        for (parts) |vertices| bounds.includeMesh(vertices);
        const extent = bounds.maxExtent();
        if (!(extent > 0)) return error.DegenerateMeshExtent;
        return target / extent;
    }
    return options.scale;
}

fn addMeshSource(
    pack: *loomis.assets.AssetPack,
    arena: std.mem.Allocator,
    name: []const u8,
    source: []const u8,
    path: []const u8,
    options: loomis.project.MeshImportOptions,
) !void {
    if (std.mem.endsWith(u8, path, ".3mf") or std.mem.endsWith(u8, path, ".3MF")) {
        var model = try loomis.assets.three_mf.parse(arena, source);
        defer model.deinit(arena);
        const parts = try arena.alloc([]loomis.render.types.Vertex, model.parts.len);
        for (model.parts, 0..) |part, index| parts[index] = part.vertices;
        const factor = try resolveImportFactor(options, parts);
        if (factor != 1.0) {
            for (model.parts) |part| loomis.render.mesh.applyUniformScale(part.vertices, factor);
        }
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
        const parts = [_][]loomis.render.types.Vertex{mesh.vertices};
        const factor = try resolveImportFactor(options, &parts);
        if (factor != 1.0) loomis.render.mesh.applyUniformScale(mesh.vertices, factor);
        try pack.addMesh(name, mesh.data());
    } else {
        var mesh = try loomis.assets.obj.parse(arena, source);
        defer mesh.deinit(arena);
        const parts = [_][]loomis.render.types.Vertex{mesh.vertices};
        const factor = try resolveImportFactor(options, &parts);
        if (factor != 1.0) loomis.render.mesh.applyUniformScale(mesh.vertices, factor);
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
        try addMeshSource(pack, arena, asset.name, source, asset.path, asset.import);
    }
    for (project.sounds.items) |asset| {
        const path = try std.fs.path.join(arena, &.{ project_dir, asset.path });
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(max_source_bytes));
        try addSoundSource(pack, asset.name, source);
    }
    for (project.scripts.items) |script| {
        const path = try std.fs.path.join(arena, &.{ project_dir, script.path });
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(max_source_bytes));
        try pack.addScript(script.name, source);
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
            try addMeshSource(&pack, arena, name, source, path, .{});
        } else if (std.mem.eql(u8, kind, "sound")) {
            try addSoundSource(&pack, name, source);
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
    std.debug.print("assetc: wrote {s} ({d} bytes, {d} textures, {d} meshes, {d} sounds, {d} scripts)\n", .{
        output_path,
        bytes.len,
        pack.textures.items.len,
        pack.meshes.items.len,
        pack.audios.items.len,
        pack.scripts.items.len,
    });
}
