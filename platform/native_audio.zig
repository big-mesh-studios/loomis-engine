//! Native audio backend for Loomis hosts using SDL3.
//!
//! Uploaded 16-bit PCM sounds are mixed on a dedicated audio thread into a 48 kHz stereo
//! SDL3 audio stream. Every `loomis_audio_play_channel` allocation owns an independent
//! voice with looping, per-channel volume, and stop support; the engine's `audio.Mixer`
//! layers fades on top through `loomis_audio_set_volume`. If no playback device is available
//! the game keeps running silently.

const std = @import("std");
const sdl = @import("sdl3");

const Sound = struct {
    pcm: []i16,
    sample_rate: c_int,
    channels: c_int,
};

const Channel = struct {
    active: bool = false,
    handle: u32 = 0,
    volume: f32 = 0.5,
    loop: bool = false,
    position: f64 = 0.0,
};

const sample_rate: u32 = 48000;
const buffer_frames: u32 = 480;

var sounds: [64]?Sound = @splat(null);
var channels: [32]Channel = @splat(.{});
var stream: ?*sdl.SDL_AudioStream = null;
var audio_failed = false;
var audio_started = false;
var audio_thread: ?std.Thread = null;

const Mutex = struct {
    inner: std.atomic.Mutex = .unlocked,

    fn lock(self: *Mutex) void {
        var spins: u32 = 0;
        while (!self.inner.tryLock()) {
            spins += 1;
            if (spins > 64) {
                spins = 0;
                std.Thread.yield() catch {};
            } else {
                std.atomic.spinLoopHint();
            }
        }
    }

    fn unlock(self: *Mutex) void {
        self.inner.unlock();
    }
};
var mutex: Mutex = .{};

pub fn init() void {}

fn clampVolume(value: f32) f32 {
    if (!std.math.isFinite(value)) return 0.5;
    return std.math.clamp(value, 0.0, 8.0);
}

fn ensureStreamLocked() ?*sdl.SDL_AudioStream {
    if (stream) |existing| return existing;
    if (audio_failed) return null;
    if (!sdl.SDL_InitSubSystem(sdl.SDL_INIT_AUDIO)) {
        audio_failed = true;
        return null;
    }
    const spec = sdl.SDL_AudioSpec{
        .format = sdl.SDL_AUDIO_S16,
        .channels = 2,
        .freq = sample_rate,
    };
    stream = sdl.SDL_OpenAudioDeviceStream(sdl.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, null, null) orelse {
        audio_failed = true;
        return null;
    };
    _ = sdl.SDL_ResumeAudioStreamDevice(stream.?);
    if (!audio_started) {
        audio_started = true;
        audio_thread = std.Thread.spawn(.{}, audioThreadMain, .{}) catch null;
    }
    return stream;
}

fn audioThreadMain() void {
    while (true) {
        sdl.SDL_Delay(5);
        mutex.lock();
        const audio_stream = ensureStreamLocked() orelse {
            mutex.unlock();
            return;
        };
        // Keep roughly 20-40 ms queued: enough to avoid underruns without drifting latency.
        const queued = sdl.SDL_GetAudioStreamQueued(audio_stream);
        if (queued > @as(c_int, buffer_frames * 2 * @sizeOf(i16) * 2)) {
            mutex.unlock();
            continue;
        }
        var output: [buffer_frames * 2]i16 = @splat(0);
        mixInto(&output);
        _ = sdl.SDL_PutAudioStreamData(audio_stream, @ptrCast(&output), @intCast(output.len * @sizeOf(i16)));
        mutex.unlock();
    }
}

fn mixInto(output: []i16) void {
    @memset(output, 0);
    const frames = output.len / 2;
    for (&channels) |*channel| {
        if (!channel.active) continue;
        if (channel.handle == 0 or channel.handle >= sounds.len) {
            channel.active = false;
            continue;
        }
        const sound = sounds[channel.handle] orelse {
            channel.active = false;
            continue;
        };
        const source_frames: f64 = @floatFromInt(sound.pcm.len / @as(usize, @intCast(sound.channels)));
        if (source_frames <= 0.0) {
            channel.active = false;
            continue;
        }
        const source_step = @as(f64, @floatFromInt(sound.sample_rate)) / @as(f64, @floatFromInt(sample_rate));
        const gain = channel.volume;
        var position = channel.position;
        var frame: usize = 0;
        while (frame < frames) : (frame += 1) {
            if (position >= source_frames) {
                if (channel.loop) {
                    position = @mod(position, source_frames);
                } else {
                    channel.active = false;
                    break;
                }
            }
            const first: usize = @intFromFloat(position);
            var second = first + 1;
            if (@as(f64, @floatFromInt(second)) >= source_frames) {
                second = if (channel.loop) 0 else first;
            }
            const fraction: f32 = @floatCast(position - @floor(position));
            var left: f32 = 0;
            var right: f32 = 0;
            if (sound.channels == 1) {
                const a: f32 = @floatFromInt(sound.pcm[first]);
                const b: f32 = @floatFromInt(sound.pcm[second]);
                left = (a + (b - a) * fraction) * gain;
                right = left;
            } else {
                const a_left: f32 = @floatFromInt(sound.pcm[first * 2]);
                const a_right: f32 = @floatFromInt(sound.pcm[first * 2 + 1]);
                const b_left: f32 = @floatFromInt(sound.pcm[second * 2]);
                const b_right: f32 = @floatFromInt(sound.pcm[second * 2 + 1]);
                left = (a_left + (b_left - a_left) * fraction) * gain;
                right = (a_right + (b_right - a_right) * fraction) * gain;
            }
            const left_index = frame * 2;
            output[left_index] = addClamped(output[left_index], left);
            output[left_index + 1] = addClamped(output[left_index + 1], right);
            position += source_step;
        }
        channel.position = position;
    }
}

fn addClamped(existing: i16, addition: f32) i16 {
    const value: f32 = @as(f32, @floatFromInt(existing)) + addition;
    return @intFromFloat(std.math.clamp(value, -32768.0, 32767.0));
}

fn startChannelLocked(handle: u32, volume: f32, loop: bool) u32 {
    if (handle == 0 or handle >= sounds.len) return 0;
    const sound = sounds[handle] orelse return 0;
    const source_frames = sound.pcm.len / @as(usize, @intCast(sound.channels));
    if (source_frames == 0) return 0;
    for (&channels, 0..) |*slot, index| {
        if (slot.active) continue;
        slot.* = .{
            .active = true,
            .handle = handle,
            .volume = clampVolume(volume),
            .loop = loop,
            .position = 0.0,
        };
        _ = ensureStreamLocked();
        return @intCast(index + 1);
    }
    return 0;
}

export fn loomis_audio_upload(sample_rate_in: u32, channel_count: u32, pcm: [*]const i16, frame_count: u32) u32 {
    if (sample_rate_in == 0 or sample_rate_in > 384000 or channel_count == 0 or channel_count > 2 or frame_count == 0) return 0;
    const sample_count = std.math.mul(usize, frame_count, channel_count) catch return 0;
    const copy = std.heap.c_allocator.alloc(i16, sample_count) catch return 0;
    @memcpy(copy, pcm[0..sample_count]);
    mutex.lock();
    defer mutex.unlock();
    for (&sounds, 0..) |*slot, index| {
        if (index == 0 or slot.* != null) continue;
        slot.* = .{
            .pcm = copy,
            .sample_rate = @intCast(sample_rate_in),
            .channels = @intCast(channel_count),
        };
        return @intCast(index);
    }
    std.heap.c_allocator.free(copy);
    return 0;
}

export fn loomis_audio_play(handle: u32, volume: f32, loop: u32) void {
    mutex.lock();
    defer mutex.unlock();
    _ = startChannelLocked(handle, volume, loop != 0);
}

export fn loomis_audio_play_channel(handle: u32, volume: f32, loop: u32) u32 {
    mutex.lock();
    defer mutex.unlock();
    return startChannelLocked(handle, volume, loop != 0);
}

export fn loomis_audio_stop(channel: u32) void {
    if (channel == 0 or channel > channels.len) return;
    mutex.lock();
    defer mutex.unlock();
    channels[channel - 1].active = false;
}

export fn loomis_audio_set_volume(channel: u32, volume: f32) void {
    if (channel == 0 or channel > channels.len) return;
    mutex.lock();
    defer mutex.unlock();
    channels[channel - 1].volume = clampVolume(volume);
}
