//! Minimal runtime audio API.
//!
//! Sounds are uploaded as signed 16-bit PCM (decoded at cook time, OGG Vorbis in the source
//! project) and played through host backends: SDL3 audio natively and WebAudio in the browser.
//! The current API supports one-shot/loop playback of uploaded buffers and no streaming.

extern fn loomis_audio_upload(
    sample_rate: u32,
    channels: u32,
    pcm: [*]const i16,
    frame_count: u32,
) u32;
extern fn loomis_audio_play(handle: u32, volume: f32, loop: u32) void;

/// Upload interleaved i16 PCM. Returns a zero handle on invalid input or backend failure.
pub fn isValidUpload(pcm_length: usize, sample_rate: u32, channels: u32) bool {
    if (channels == 0 or channels > 2 or sample_rate == 0 or pcm_length == 0 or pcm_length % channels != 0) return false;
    return pcm_length / channels <= std.math.maxInt(u32);
}

pub fn upload(pcm: []const i16, sample_rate: u32, channels: u32) u32 {
    if (!isValidUpload(pcm.len, sample_rate, channels)) return 0;
    return loomis_audio_upload(sample_rate, channels, pcm.ptr, @intCast(pcm.len / channels));
}

pub fn play(handle: u32, volume: f32, loop: bool) void {
    if (handle == 0) return;
    loomis_audio_play(handle, volume, @intFromBool(loop));
}

const std = @import("std");

test "audio upload rejects malformed PCM descriptors" {
    const samples = [_]i16{ 0, 1, 2, 3 };
    try std.testing.expect(!isValidUpload(samples.len, 0, 2));
    try std.testing.expect(!isValidUpload(samples.len, 44100, 0));
    try std.testing.expect(!isValidUpload(samples.len, 44100, 3));
    try std.testing.expect(!isValidUpload(3, 44100, 2));
    try std.testing.expect(!isValidUpload(0, 44100, 1));
    try std.testing.expect(isValidUpload(samples.len, 44100, 2));
}
