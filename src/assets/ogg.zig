//! OGG Vorbis importer for project/unpacked sounds.
//!
//! Decodes through the vendored public-domain/MIT `stb_vorbis` C source (the same decoder used
//! by the native cooker) and returns interleaved signed 16-bit PCM for `loomis.audio.upload`.
//! Browser hosts still decode OGG directly through WebAudio; this importer is for native,
//! headless, and Android runtimes that load manifest sounds from the project directory.

const std = @import("std");
const Allocator = std.mem.Allocator;
const wav = @import("wav.zig");

/// OGG decoding returns the same interleaved PCM shape as the WAV importer so callers can
/// parse either format through one variable.
pub const Audio = wav.Audio;

extern fn stb_vorbis_decode_memory(
    memory: [*]const u8,
    length: c_int,
    channels: *c_int,
    sample_rate: *c_int,
    output: *?[*]i16,
) c_int;

pub fn parse(allocator: Allocator, bytes: []const u8) !Audio {
    if (bytes.len == 0 or bytes.len > std.math.maxInt(c_int)) return error.InvalidOggSize;
    var channels: c_int = 0;
    var sample_rate: c_int = 0;
    var output: ?[*]i16 = null;
    const sample_count = stb_vorbis_decode_memory(bytes.ptr, @intCast(bytes.len), &channels, &sample_rate, &output);
    if (sample_count <= 0 or output == null or channels <= 0 or channels > 2 or sample_rate <= 0) {
        return error.OggDecodeFailed;
    }
    defer std.c.free(@ptrCast(output.?));
    const count: usize = @intCast(sample_count);
    const pcm = try allocator.alloc(i16, count);
    errdefer allocator.free(pcm);
    @memcpy(pcm, output.?[0..count]);
    return .{
        .sample_rate = @intCast(sample_rate),
        .channels = @intCast(channels),
        .pcm = pcm,
    };
}
