//! Native Luau direct-binding probe.
//!
//! Built as a Zig object by spikes/luau/build.sh and called from a tiny C++ main. Arguments
//! and results cross as numeric values. The host loop owns the probe lifetime here; engine
//! systems will own their Luau contexts later.

const std = @import("std");

extern fn loomis_luau_coroutine_probe(
    input: f64,
    yielded: *f64,
    finished: *f64,
    error_buffer: [*]u8,
    error_capacity: c_int,
) c_int;

export fn loomis_probe_main() c_int {
    var yielded: f64 = 0;
    var finished: f64 = 0;
    var error_buffer: [256]u8 = @splat(0);
    const status = loomis_luau_coroutine_probe(21.0, &yielded, &finished, &error_buffer, error_buffer.len);

    if (status != 0) {
        std.debug.print("luau probe failed status={d}: {s}\n", .{ status, std.mem.sliceTo(&error_buffer, 0) });
        return 1;
    }

    std.debug.print("luau native probe: input=21 yielded={d} finished={d}\n", .{ yielded, finished });
    if (yielded != 42.0 or finished != 42.5) return 2;
    return 0;
}
