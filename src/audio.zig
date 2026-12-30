//! Runtime audio API: PCM upload plus named/channel playback with volume fades.
//!
//! Sounds are uploaded as signed 16-bit PCM (decoded at cook time or by project loaders).
//! Host backends implement channel playback: WebAudio on the browser and SDL3 on native.
//! `Mixer` is a small engine-side channel/fade manager that hosts/runtimes can reuse for
//! named music/SFX channels.

extern fn loomis_audio_upload(
    sample_rate: u32,
    channels: u32,
    pcm: [*]const i16,
    frame_count: u32,
) u32;
extern fn loomis_audio_play(handle: u32, volume: f32, loop: u32) void;
extern fn loomis_audio_play_channel(handle: u32, volume: f32, loop: u32) u32;
extern fn loomis_audio_stop(channel: u32) void;
extern fn loomis_audio_set_volume(channel: u32, volume: f32) void;

/// Upload interleaved i16 PCM. Returns a zero handle on invalid input or backend failure.
pub fn isValidUpload(pcm_length: usize, sample_rate: u32, channels: u32) bool {
    if (channels == 0 or channels > 2 or sample_rate == 0 or pcm_length == 0 or pcm_length % channels != 0) return false;
    return pcm_length / channels <= std.math.maxInt(u32);
}

pub fn upload(pcm: []const i16, sample_rate: u32, channels: u32) u32 {
    if (!isValidUpload(pcm.len, sample_rate, channels)) return 0;
    return loomis_audio_upload(sample_rate, channels, pcm.ptr, @intCast(pcm.len / channels));
}

/// Legacy one-shot/loop playback (fire and forget; host picks a channel).
pub fn play(handle: u32, volume: f32, loop: bool) void {
    if (handle == 0) return;
    loomis_audio_play(handle, volume, @intFromBool(loop));
}

/// Channel-returning playback used by `Mixer`; returns 0 when the backend rejects the sound.
pub fn playChannel(handle: u32, volume: f32, loop: bool) u32 {
    if (handle == 0) return 0;
    return loomis_audio_play_channel(handle, volume, @intFromBool(loop));
}

pub fn stopBackend(channel: u32) void {
    if (channel != 0) loomis_audio_stop(channel);
}

pub fn setBackendVolume(channel: u32, volume: f32) void {
    if (channel != 0) loomis_audio_set_volume(channel, std.math.clamp(volume, 0.0, 8.0));
}

/// Fixed-capacity channel mixer with linear volume fades. Channel handles returned by
/// `play`/`channelCount` are 1-based indices into this mixer (`0` = invalid).
pub const Mixer = struct {
    pub const max_channels = 32;

    const Slot = struct {
        backend: u32 = 0,
        volume: f32 = 0.0,
        target: f32 = 0.0,
        rate: f32 = 0.0,
        active: bool = false,
        stopping: bool = false,
    };

    slots: [max_channels]Slot = @splat(.{}),

    pub fn clear(self: *Mixer) void {
        for (&self.slots) |*slot| {
            if (slot.active) stopBackend(slot.backend);
            slot.* = .{};
        }
    }

    pub fn play(self: *Mixer, handle: u32, volume: f32, loop: bool) u32 {
        if (handle == 0) return 0;
        const clean_volume = if (std.math.isFinite(volume)) std.math.clamp(volume, 0.0, 8.0) else 0.5;
        var free_index: ?usize = null;
        for (&self.slots, 0..) |slot, index| {
            if (!slot.active) {
                free_index = index;
                break;
            }
        }
        const index = free_index orelse return 0;
        const backend = playChannel(handle, clean_volume, loop);
        if (backend == 0) return 0;
        self.slots[index] = .{
            .backend = backend,
            .volume = clean_volume,
            .target = clean_volume,
            .rate = 0.0,
            .active = true,
        };
        return @intCast(index + 1);
    }

    fn slotFor(self: *Mixer, channel: u32) ?*Slot {
        if (channel == 0 or channel > max_channels) return null;
        const slot = &self.slots[channel - 1];
        if (!slot.active) return null;
        return slot;
    }

    /// Stop a mixer channel immediately (fade_seconds <= 0) or fade it out first.
    pub fn stop(self: *Mixer, channel: u32, fade_seconds: f32) void {
        const slot = self.slotFor(channel) orelse return;
        if (!(fade_seconds > 0.0) or !std.math.isFinite(fade_seconds)) {
            stopBackend(slot.backend);
            slot.* = .{};
            return;
        }
        slot.target = 0.0;
        slot.rate = slot.volume / fade_seconds;
        slot.stopping = true;
        if (slot.rate <= 0.0001) {
            stopBackend(slot.backend);
            slot.* = .{};
        }
    }

    /// Fade (or immediately set) a channel's target volume.
    pub fn setVolume(self: *Mixer, channel: u32, volume: f32, fade_seconds: f32) void {
        const slot = self.slotFor(channel) orelse return;
        const target = if (std.math.isFinite(volume)) std.math.clamp(volume, 0.0, 8.0) else 0.5;
        if (!(fade_seconds > 0.0) or !std.math.isFinite(fade_seconds)) {
            slot.volume = target;
            slot.target = target;
            slot.rate = 0.0;
            slot.stopping = false;
            setBackendVolume(slot.backend, target);
            return;
        }
        slot.target = target;
        slot.rate = @abs(target - slot.volume) / fade_seconds;
        slot.stopping = target <= 0.0;
    }

    /// Advance one fade step without touching the backend (pure math helper).
    pub fn stepVolume(volume: f32, target: f32, rate: f32, dt: f32) f32 {
        if (!(dt > 0.0) or !std.math.isFinite(dt) or rate <= 0.0) return volume;
        const delta = rate * dt;
        if (volume < target) return @min(volume + delta, target);
        return @max(volume - delta, target);
    }

    /// Advance active fades by `dt` seconds. Call once per runtime frame.
    pub fn update(self: *Mixer, dt: f32) void {
        if (!(dt > 0.0) or !std.math.isFinite(dt)) return;
        for (&self.slots) |*slot| {
            if (!slot.active) continue;
            if (slot.rate <= 0.0 or slot.volume == slot.target) continue;
            slot.volume = stepVolume(slot.volume, slot.target, slot.rate, dt);
            setBackendVolume(slot.backend, slot.volume);
            if (slot.volume == slot.target and slot.stopping and slot.target <= 0.0) {
                stopBackend(slot.backend);
                slot.* = .{};
            }
        }
    }

    pub fn activeCount(self: *const Mixer) usize {
        var count: usize = 0;
        for (self.slots) |slot| if (slot.active) {
            count += 1;
        };
        return count;
    }
};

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

test "mixer fade math clamps target volumes and reaches zero" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), Mixer.stepVolume(1.0, 0.5, 1.0, 0.25), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), Mixer.stepVolume(0.75, 0.5, 1.0, 1.0), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0), Mixer.stepVolume(0.2, 0.0, 4.0, 0.1), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), Mixer.stepVolume(1.0, 2.0, 0.0, 0.1), 0.0001);
}
