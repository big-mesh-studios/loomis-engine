//! Source asset cooker for the first runtime pack format.
//!
//! Usage:
//!   assetc <output.pack> [texture:<name>=<path.ppm>] [mesh:<name>=<path.obj>] ...
//!
//! The CLI is native-only; wasm games consume the resulting pack bytes through their host.

const std = @import("std");
const loomis = @import("loomis");

const max_source_bytes = 64 * 1024 * 1024;

fn usage() void {
    std.debug.print(
        "usage: assetc <output.pack> [texture:<name>=<path.ppm>] [mesh:<name>=<path.obj>] ...\n",
        .{},
    );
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

    for (args[2..]) |argument| {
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
            var image = try loomis.assets.ppm.parse(arena, source);
            defer image.deinit(arena);
            try pack.addTexture(name, image.width, image.height, image.rgba);
        } else if (std.mem.eql(u8, kind, "mesh")) {
            var mesh = try loomis.assets.obj.parse(arena, source);
            defer mesh.deinit(arena);
            try pack.addMesh(name, mesh.data());
        } else {
            return error.UnknownAssetKind;
        }
    }

    const bytes = try pack.encode(arena);
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = args[1],
        .data = bytes,
    });
    std.debug.print("assetc: wrote {s} ({d} bytes, {d} textures, {d} meshes)\n", .{
        args[1],
        bytes.len,
        pack.textures.items.len,
        pack.meshes.items.len,
    });
}
