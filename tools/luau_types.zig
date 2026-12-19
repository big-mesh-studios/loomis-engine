//! Generate Luau/LuaLS type definitions into a project's generated folder.
//!
//! Usage: loomis-luau-types [output-file]
//! Default output: .loomis/generated/loomis.d.luau

const std = @import("std");
const loomis = @import("loomis");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const output_path: []const u8 = if (args.len >= 2) args[1] else ".loomis/generated/loomis.d.luau";
    const bytes = try loomis.scripting.typings.generate(arena);
    if (std.fs.path.dirname(output_path)) |directory| {
        try std.Io.Dir.cwd().createDirPath(init.io, directory);
    }
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = output_path,
        .data = bytes,
    });
    std.debug.print("loomis-luau-types: wrote {s} ({d} bytes)\n", .{ output_path, bytes.len });
}
