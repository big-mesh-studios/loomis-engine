//! Native audio backend for the Phase 3 sandbox.
//!
//! Opens an SDL3 audio stream lazily; if no playback device is available the app keeps running
//! silently. Uploaded PCM is copied into host memory. Playback currently replaces the current
//! queued sound (one-shot sounds, enough for UI/game blips; real voice mixing comes later).

const std = @import("std");
const sdl = @import("sdl3");

const Allocator = std.mem.Allocator;

const Sound = struct {
    pcm: []i16,
    sample_rate: c_int,
    channels: c_int,
};

var sounds: [64]?Sound = @splat(null);
var stream: ?*sdl.SDL_AudioStream = null;
var audio_failed = false;

pub fn init() void {}

fn ensureStream() ?*sdl.SDL_AudioStream {
    if (stream) |existing| return existing;
    if (audio_failed) return null;
    if (!sdl.SDL_InitSubSystem(sdl.SDL_INIT_AUDIO)) {
        audio_failed = true;
        return null;
    }
    const spec = sdl.SDL_AudioSpec{
        .format = sdl.SDL_AUDIO_S16,
        .channels = 2,
        .freq = 48000,
    };
    stream = sdl.SDL_OpenAudioDeviceStream(sdl.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, null, null) orelse {
        audio_failed = true;
        return null;
    };
    _ = sdl.SDL_ResumeAudioStreamDevice(stream.?);
    return stream;
}

export fn loomis_audio_upload(sample_rate: u32, channels: u32, pcm: [*]const i16, frame_count: u32) u32 {
    if (sample_rate == 0 or channels == 0 or channels > 2 or frame_count == 0) return 0;
    const sample_count = std.math.mul(usize, frame_count, channels) catch return 0;
    for (&sounds, 0..) |*slot, index| {
        if (index == 0 or slot.* != null) continue;
        const copy = std.heap.c_allocator.alloc(i16, sample_count) catch return 0;
        @memcpy(copy, pcm[0..sample_count]);
        slot.* = .{
            .pcm = copy,
            .sample_rate = @intCast(sample_rate),
            .channels = @intCast(channels),
        };
        return @intCast(index);
    }
    return 0;
}

export fn loomis_audio_play(handle: u32, volume: f32, loop: u32) void {
    _ = loop; // Native one-shot backend; WebAudio honours loop.
    if (handle == 0 or handle >= sounds.len) return;
    const sound = sounds[handle] orelse return;
    const audio_stream = ensureStream() orelse return;

    var source_spec = sdl.SDL_AudioSpec{
        .format = sdl.SDL_AUDIO_S16,
        .channels = sound.channels,
        .freq = sound.sample_rate,
    };
    _ = sdl.SDL_SetAudioStreamFormat(audio_stream, &source_spec, null);
    _ = sdl.SDL_ClearAudioStream(audio_stream);

    const gain = std.math.clamp(volume, 0.0, 4.0);
    const scaled = std.heap.c_allocator.alloc(i16, sound.pcm.len) catch return;
    defer std.heap.c_allocator.free(scaled);
    for (sound.pcm, scaled) |sample, *destination| {
        const value = @as(f32, @floatFromInt(sample)) * gain;
        destination.* = @intFromFloat(std.math.clamp(value, -32768.0, 32767.0));
    }
    const byte_count = std.math.mul(usize, scaled.len, @sizeOf(i16)) catch return;
    if (byte_count > std.math.maxInt(c_int)) return;
    _ = sdl.SDL_PutAudioStreamData(audio_stream, @ptrCast(scaled.ptr), @intCast(byte_count));
    _ = sdl.SDL_ResumeAudioStreamDevice(audio_stream);
}
