//! Minimal RIFF/WAVE PCM importer for cooked sound assets.
//!
//! Supports uncompressed 16-bit PCM mono/stereo WAV files, which cook directly into the
//! engine's interleaved i16 PCM audio format. Compressed, 8-bit, and multichannel beyond
//! stereo variants fail explicitly.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Audio = struct {
    sample_rate: u32,
    channels: u32,
    pcm: []i16,

    pub fn deinit(self: *Audio, allocator: Allocator) void {
        allocator.free(self.pcm);
        self.* = undefined;
    }
};

fn readU16(bytes: []const u8, offset: usize) !u16 {
    if (offset + 2 > bytes.len) return error.CorruptWav;
    var buffer: [2]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 2]);
    return std.mem.readInt(u16, &buffer, .little);
}

fn readU32(bytes: []const u8, offset: usize) !u32 {
    if (offset + 4 > bytes.len) return error.CorruptWav;
    var buffer: [4]u8 = undefined;
    @memcpy(&buffer, bytes[offset .. offset + 4]);
    return std.mem.readInt(u32, &buffer, .little);
}

pub fn parse(allocator: Allocator, bytes: []const u8) !Audio {
    if (bytes.len < 12 or !std.mem.eql(u8, bytes[0..4], "RIFF") or !std.mem.eql(u8, bytes[8..12], "WAVE")) {
        return error.InvalidWavHeader;
    }
    var cursor: usize = 12;
    var format: ?u16 = null;
    var channels: ?u32 = null;
    var sample_rate: ?u32 = null;
    var bits: ?u16 = null;
    var data_slice: ?[]const u8 = null;
    while (cursor + 8 <= bytes.len) {
        const id = bytes[cursor .. cursor + 4];
        const size = try readU32(bytes, cursor + 4);
        const data_start = cursor + 8;
        if (data_start + size > bytes.len) return error.CorruptWav;
        const payload = bytes[data_start .. data_start + size];
        if (std.mem.eql(u8, id, "fmt ")) {
            if (size < 16) return error.CorruptWav;
            format = try readU16(payload, 0);
            const channel_count = try readU16(payload, 2);
            if (channel_count == 0 or channel_count > 2) return error.UnsupportedWavChannels;
            channels = channel_count;
            sample_rate = try readU32(payload, 4);
            bits = try readU16(payload, 14);
        } else if (std.mem.eql(u8, id, "data")) {
            data_slice = payload;
        }
        cursor = data_start + @as(usize, size) + (@as(usize, size) & 1);
    }
    if (format == null or channels == null or sample_rate == null or bits == null or data_slice == null) return error.CorruptWav;
    if (format.? != 1) return error.UnsupportedWavFormat;
    if (bits.? != 16) return error.UnsupportedWavBits;
    if (sample_rate.? == 0) return error.InvalidWavSampleRate;
    const data = data_slice.?;
    if (data.len % 2 != 0) return error.CorruptWav;
    const sample_count = data.len / 2;
    if (sample_count % channels.? != 0) return error.CorruptWav;
    const pcm = try allocator.alloc(i16, sample_count);
    errdefer allocator.free(pcm);
    for (pcm, 0..) |*sample, index| {
        var buffer: [2]u8 = undefined;
        @memcpy(&buffer, data[index * 2 .. index * 2 + 2]);
        sample.* = @bitCast(std.mem.readInt(u16, &buffer, .little));
    }
    return .{
        .sample_rate = sample_rate.?,
        .channels = channels.?,
        .pcm = pcm,
    };
}

const testing = std.testing;

test "wav parser reads PCM16 stereo samples and rejects unsupported bits" {
    const pcm_bytes = [_]u8{ 0x00, 0x00, 0x34, 0x12, 0x00, 0x80, 0xFF, 0x7F };
    var buffer: [44 + pcm_bytes.len]u8 = undefined;
    @memset(&buffer, 0);
    @memcpy(buffer[0..4], "RIFF");
    std.mem.writeInt(u32, buffer[4..8], @intCast(buffer.len - 8), .little);
    @memcpy(buffer[8..12], "WAVE");
    @memcpy(buffer[12..16], "fmt ");
    std.mem.writeInt(u32, buffer[16..20], 16, .little);
    std.mem.writeInt(u16, buffer[20..22], 1, .little);
    std.mem.writeInt(u16, buffer[22..24], 2, .little);
    std.mem.writeInt(u32, buffer[24..28], 48000, .little);
    std.mem.writeInt(u32, buffer[28..32], 48000 * 4, .little);
    std.mem.writeInt(u16, buffer[32..34], 4, .little);
    std.mem.writeInt(u16, buffer[34..36], 16, .little);
    @memcpy(buffer[36..40], "data");
    std.mem.writeInt(u32, buffer[40..44], pcm_bytes.len, .little);
    @memcpy(buffer[44..], &pcm_bytes);
    var audio = try parse(testing.allocator, &buffer);
    defer audio.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 2), audio.channels);
    try testing.expectEqual(@as(u32, 48000), audio.sample_rate);
    try testing.expectEqualSlices(i16, &.{ 0, 0x1234, -32768, 32767 }, audio.pcm);
    try testing.expectError(error.InvalidWavHeader, parse(testing.allocator, "not wav"));
    std.mem.writeInt(u16, buffer[34..36], 8, .little);
    try testing.expectError(error.UnsupportedWavBits, parse(testing.allocator, &buffer));
}
