//! Basic deterministic keyframe animation for 3D entities.
//!
//! Animation clips are small line-oriented project assets (`.lanim`) with a versioned header,
//! duration, tracks for transform properties (`position`, `rotation`, `scale`), and keyframes
//! using linear, stepped, or smooth interpolation. Runtime playback is driven by the authored
//! `animation.Animator` ECS component and evaluated in fixed-step play mode before scripts run.
//! See `docs/adr/0009-basic-keyframe-animation.md` for the asset and runtime contract.

const std = @import("std");
const versioning = @import("versioning.zig");
const scene = @import("scene.zig");
const math = @import("render/math.zig");
const render_components = @import("render/components.zig");
const World = @import("ecs/world.zig").World;
const Entity = @import("ecs/entity.zig").Entity;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const header_key = "loomis_animation";
pub const header = "loomis_animation = 1";
pub const clip_capacity: usize = 128;

pub const Property = enum {
    position,
    rotation,
    scale,

    pub fn label(self: Property) []const u8 {
        return switch (self) {
            .position => "position",
            .rotation => "rotation",
            .scale => "scale",
        };
    }

    pub fn parse(text: []const u8) ?Property {
        if (std.ascii.eqlIgnoreCase(text, "position")) return .position;
        if (std.ascii.eqlIgnoreCase(text, "rotation")) return .rotation;
        if (std.ascii.eqlIgnoreCase(text, "scale")) return .scale;
        return null;
    }
};

pub const Interpolation = enum {
    linear,
    step,
    smooth,

    pub fn label(self: Interpolation) []const u8 {
        return switch (self) {
            .linear => "linear",
            .step => "step",
            .smooth => "smooth",
        };
    }

    pub fn parse(text: []const u8) ?Interpolation {
        if (text.len == 0 or std.ascii.eqlIgnoreCase(text, "linear")) return .linear;
        if (std.ascii.eqlIgnoreCase(text, "step")) return .step;
        if (std.ascii.eqlIgnoreCase(text, "smooth")) return .smooth;
        return null;
    }
};

pub const Keyframe = struct {
    time: f32,
    value: [3]f32,
};

pub const Track = struct {
    property: Property,
    /// Node name (`SceneName`) or `@self` for the animator entity itself.
    target: []const u8,
    interpolation: Interpolation = .linear,
    keys: []const Keyframe = &.{},
};

pub const Clip = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8 = "",
    duration: f32 = 0,
    tracks: []const Track = &.{},

    pub fn deinit(self: *Clip) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn encode(self: *const Clip, allocator: Allocator) ![]u8 {
        var output: ArrayList(u8) = .empty;
        errdefer output.deinit(allocator);
        try output.print(allocator, "{s}\n", .{header});
        try output.print(allocator, "name = {s}\n", .{self.name});
        try output.print(allocator, "duration = {d}\n", .{self.duration});
        for (self.tracks) |track| {
            try output.print(allocator, "track = {s} | {s} | {s}\n", .{
                track.property.label(),
                track.target,
                track.interpolation.label(),
            });
            for (track.keys) |key| {
                try output.print(allocator, "key = {d} | {d}, {d}, {d}\n", .{
                    key.time,
                    key.value[0],
                    key.value[1],
                    key.value[2],
                });
            }
        }
        return output.toOwnedSlice(allocator);
    }

    pub fn sampleTrack(self: *const Clip, track: Track, time: f32) [3]f32 {
        _ = self;
        return sampleTrackValues(track, time);
    }
};

pub fn sampleTrackValues(track: Track, time: f32) [3]f32 {
    if (track.keys.len == 0) return .{ 0, 0, 0 };
    const first = track.keys[0];
    if (track.keys.len == 1 or time <= first.time) return first.value;
    const last = track.keys[track.keys.len - 1];
    if (time >= last.time) return last.value;
    for (track.keys[0 .. track.keys.len - 1], 1..) |a, index| {
        const b = track.keys[index];
        if (time < a.time or time > b.time) continue;
        const span = b.time - a.time;
        if (span <= 0.000001) return b.value;
        var t = std.math.clamp((time - a.time) / span, 0.0, 1.0);
        if (track.interpolation == .step) return a.value;
        if (track.interpolation == .smooth) t = t * t * (3.0 - 2.0 * t);
        return .{
            a.value[0] + (b.value[0] - a.value[0]) * t,
            a.value[1] + (b.value[1] - a.value[1]) * t,
            a.value[2] + (b.value[2] - a.value[2]) * t,
        };
    }
    return last.value;
}

pub const Animator = struct {
    clip: [clip_capacity]u8 = @splat(0),
    time: f32 = 0,
    speed: f32 = 1,
    /// 1 wraps at clip duration; 0 stops at duration and clears `playing`.
    loop: u32 = 1,
    playing: u32 = 1,

    pub fn setClip(self: *Animator, name: []const u8) void {
        self.clip = @splat(0);
        const length = @min(name.len, self.clip.len - 1);
        @memcpy(self.clip[0..length], name[0..length]);
    }

    pub fn clipSlice(self: *const Animator) []const u8 {
        return std.mem.sliceTo(&self.clip, 0);
    }
};

pub const AssetStatus = enum { ok, missing, invalid };

pub const ClipAsset = struct {
    allocator: Allocator,
    name: []u8,
    path: []u8,
    source: []u8,
    status: AssetStatus = .ok,
    diagnostic: []u8 = &.{},
    clip: ?Clip = null,
    dirty: bool = false,

    pub fn init(allocator: Allocator, name: []const u8, path: []const u8, bytes: []const u8) !ClipAsset {
        const name_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(name_copy);
        const path_copy = try allocator.dupe(u8, path);
        errdefer allocator.free(path_copy);
        const source_copy = try allocator.dupe(u8, bytes);
        errdefer allocator.free(source_copy);
        var asset = ClipAsset{
            .allocator = allocator,
            .name = name_copy,
            .path = path_copy,
            .source = source_copy,
        };
        asset.reparse();
        return asset;
    }

    pub fn deinit(self: *ClipAsset) void {
        self.clearDiagnostic();
        if (self.clip) |*clip| clip.deinit();
        self.clip = null;
        self.allocator.free(self.name);
        self.allocator.free(self.path);
        self.allocator.free(self.source);
        self.* = undefined;
    }

    fn clearDiagnostic(self: *ClipAsset) void {
        if (self.diagnostic.len != 0) self.allocator.free(self.diagnostic);
        self.diagnostic = &.{};
    }

    fn setDiagnostic(self: *ClipAsset, message: []const u8) void {
        self.clearDiagnostic();
        self.diagnostic = self.allocator.dupe(u8, message) catch &.{};
    }

    pub fn reparse(self: *ClipAsset) void {
        self.clearDiagnostic();
        if (self.clip) |*clip| clip.deinit();
        self.clip = null;
        if (self.source.len == 0) {
            self.status = .missing;
            self.setDiagnostic("animation clip file missing or empty");
            return;
        }
        var parsed = parse(self.allocator, self.source) catch |err| {
            self.status = .invalid;
            var buffer: [256]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, "animation clip malformed: {s}", .{describeError(err)}) catch "animation clip malformed";
            self.setDiagnostic(message);
            return;
        };
        if (!std.mem.eql(u8, parsed.name, self.name)) {
            self.status = .invalid;
            var buffer: [384]u8 = undefined;
            const message = std.fmt.bufPrint(&buffer, "animation clip name '{s}' does not match manifest name '{s}'", .{ parsed.name, self.name }) catch "animation clip name mismatch";
            self.setDiagnostic(message);
            parsed.deinit();
            return;
        }
        self.clip = parsed;
        self.status = .ok;
    }

    pub fn replaceBytes(self: *ClipAsset, bytes: []const u8, mark_dirty: bool) !void {
        const source_copy = try self.allocator.dupe(u8, bytes);
        self.allocator.free(self.source);
        self.source = source_copy;
        self.dirty = mark_dirty;
        self.reparse();
    }

    pub fn encode(self: *const ClipAsset) ![]u8 {
        if (self.clip) |*clip| return clip.encode(self.allocator);
        return self.allocator.dupe(u8, self.source);
    }
};

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r");
}

fn splitParts(arena: Allocator, raw: []const u8) ![]const []const u8 {
    var parts: ArrayList([]const u8) = .empty;
    var start: usize = 0;
    var index: usize = 0;
    while (index <= raw.len) : (index += 1) {
        if (index == raw.len or raw[index] == '|') {
            try parts.append(arena, try arena.dupe(u8, trim(raw[start..index])));
            start = index + 1;
        }
    }
    return parts.toOwnedSlice(arena);
}

fn parseVec3(arena: Allocator, raw: []const u8) ![]const f32 {
    var values: ArrayList(f32) = .empty;
    var tokens = std.mem.tokenizeAny(u8, raw, " ,\t\r");
    while (tokens.next()) |token| {
        const value = std.fmt.parseFloat(f32, token) catch return error.InvalidAnimationKeyframe;
        if (!std.math.isFinite(value)) return error.InvalidAnimationKeyframe;
        try values.append(arena, value);
    }
    if (values.items.len != 3) return error.InvalidAnimationKeyframe;
    return values.toOwnedSlice(arena);
}

pub const ParseError = error{
    OutOfMemory,
    InvalidAnimationHeader,
    UnsupportedAnimationVersion,
    InvalidAnimationLine,
    MissingAnimationName,
    MissingAnimationDuration,
    InvalidAnimationDuration,
    InvalidAnimationTrack,
    InvalidAnimationKeyframe,
    InvalidAnimationKeyOrder,
    AnimationKeyOutOfRange,
    MissingAnimationTracks,
};

fn parseArena(arena: Allocator, source: []const u8) !Clip {
    var saw_header = false;
    var name: []const u8 = "";
    var duration: f32 = 0;
    var saw_duration = false;
    var tracks: ArrayList(Track) = .empty;
    var current: ?Track = null;
    var current_keys: ArrayList(Keyframe) = .empty;

    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw_line| {
        const line = trim(raw_line);
        if (line.len == 0 or line[0] == '#') continue;
        if (!saw_header) {
            const header_version = versioning.parseHeaderLine(line, header_key) orelse return error.InvalidAnimationHeader;
            if (!versioning.isSupported(.animation_clip, header_version)) return error.UnsupportedAnimationVersion;
            saw_header = true;
            continue;
        }
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidAnimationLine;
        const key = trim(line[0..equals]);
        const value = trim(line[equals + 1 ..]);
        if (std.mem.eql(u8, key, "name")) {
            if (value.len == 0) return error.MissingAnimationName;
            name = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "duration")) {
            const parsed = std.fmt.parseFloat(f32, value) catch return error.InvalidAnimationDuration;
            if (!std.math.isFinite(parsed) or parsed <= 0) return error.InvalidAnimationDuration;
            duration = parsed;
            saw_duration = true;
        } else if (std.mem.eql(u8, key, "track")) {
            if (current) |*track| {
                track.keys = try current_keys.toOwnedSlice(arena);
                if (track.keys.len == 0) return error.InvalidAnimationTrack;
                try tracks.append(arena, track.*);
            }
            const parts = try splitParts(arena, value);
            if (parts.len != 3 or parts[0].len == 0 or parts[1].len == 0) return error.InvalidAnimationTrack;
            const property = Property.parse(parts[0]) orelse return error.InvalidAnimationTrack;
            const interpolation = Interpolation.parse(parts[2]) orelse return error.InvalidAnimationTrack;
            current = .{
                .property = property,
                .target = parts[1],
                .interpolation = interpolation,
            };
            current_keys = .empty;
        } else if (std.mem.eql(u8, key, "key")) {
            if (current == null) return error.InvalidAnimationTrack;
            const parts = try splitParts(arena, value);
            if (parts.len != 2 or parts[0].len == 0 or parts[1].len == 0) return error.InvalidAnimationKeyframe;
            const time = std.fmt.parseFloat(f32, parts[0]) catch return error.InvalidAnimationKeyframe;
            if (!std.math.isFinite(time) or time < 0) return error.InvalidAnimationKeyframe;
            const vec = try parseVec3(arena, parts[1]);
            if (vec.len != 3) return error.InvalidAnimationKeyframe;
            if (current_keys.items.len > 0) {
                const previous = current_keys.items[current_keys.items.len - 1];
                if (time <= previous.time) return error.InvalidAnimationKeyOrder;
            }
            try current_keys.append(arena, .{
                .time = time,
                .value = .{ vec[0], vec[1], vec[2] },
            });
        } else {
            return error.InvalidAnimationLine;
        }
    }
    if (!saw_header) return error.InvalidAnimationHeader;
    if (name.len == 0) return error.MissingAnimationName;
    if (!saw_duration) return error.MissingAnimationDuration;
    if (current) |*track| {
        track.keys = try current_keys.toOwnedSlice(arena);
        if (track.keys.len == 0) return error.InvalidAnimationTrack;
        try tracks.append(arena, track.*);
    }
    if (tracks.items.len == 0) return error.MissingAnimationTracks;
    for (tracks.items) |track| {
        for (track.keys) |key| {
            if (key.time > duration + 0.0001) return error.AnimationKeyOutOfRange;
        }
    }
    return .{
        .arena = undefined,
        .name = name,
        .duration = duration,
        .tracks = try tracks.toOwnedSlice(arena),
    };
}

pub fn parse(backing_allocator: Allocator, source: []const u8) !Clip {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);
    errdefer arena.deinit();
    var clip = try parseArena(arena.allocator(), source);
    clip.arena = arena;
    return clip;
}

pub fn describeError(err: anyerror) []const u8 {
    return switch (err) {
        error.InvalidAnimationHeader => "missing or invalid loomis_animation header",
        error.UnsupportedAnimationVersion => "unsupported loomis_animation version",
        error.InvalidAnimationLine => "unknown animation directive or malformed line",
        error.MissingAnimationName => "animation clip is missing name",
        error.MissingAnimationDuration => "animation clip is missing duration",
        error.InvalidAnimationDuration => "duration must be a positive finite number",
        error.InvalidAnimationTrack => "track must be property | target | interpolation",
        error.InvalidAnimationKeyframe => "key must be time | x, y, z with finite numbers",
        error.InvalidAnimationKeyOrder => "key times must be strictly increasing",
        error.AnimationKeyOutOfRange => "key time exceeds clip duration",
        error.MissingAnimationTracks => "animation clip has no tracks",
        else => @errorName(err),
    };
}

fn findClip(clips: []const ClipAsset, name: []const u8) ?*const Clip {
    for (clips) |*asset| {
        if (asset.status != .ok) continue;
        if (!std.mem.eql(u8, asset.name, name)) continue;
        if (asset.clip) |*clip| return clip;
    }
    return null;
}

fn resolveTarget(world: *const World, self_entity: Entity, target_name: []const u8) ?Entity {
    if (target_name.len == 0 or std.mem.eql(u8, target_name, "@self")) return self_entity;
    var query = world.query(.{scene.SceneName}, .{}) catch return null;
    while (query.next()) |item| {
        if (std.mem.eql(u8, item.values[0].asSlice(), target_name)) return item.entity;
    }
    return null;
}

/// Advance all `animation.Animator` entities by `dt` and apply sampled clip tracks. Returns the
/// number of entities that sampled a valid clip (including a zero-dt initial pose pass).
pub fn stepWorld(world: *World, clips: []const ClipAsset, dt: f32) !u32 {
    var animated: u32 = 0;
    var query = try world.query(.{Animator}, .{});
    while (query.next()) |item| {
        const entity = item.entity;
        const animator_snapshot = item.values[0].*;
        if (animator_snapshot.playing == 0) continue;
        const clip_name = animator_snapshot.clipSlice();
        if (clip_name.len == 0) continue;
        const clip = findClip(clips, clip_name) orelse continue;

        const speed = if (std.math.isFinite(animator_snapshot.speed)) animator_snapshot.speed else 1.0;
        var time = animator_snapshot.time + dt * speed;
        var playing = animator_snapshot.playing;
        if (clip.duration > 0) {
            if (animator_snapshot.loop != 0) {
                if (time >= clip.duration or time < 0) {
                    time = @mod(time, clip.duration);
                    if (time < 0) time += clip.duration;
                }
            } else {
                if (time <= 0) time = 0;
                if (time >= clip.duration) {
                    time = clip.duration;
                    playing = 0;
                }
            }
        }
        if (world.getMut(entity, Animator) catch null) |animator| {
            animator.time = time;
            animator.playing = playing;
        }

        for (clip.tracks) |track| {
            const target = resolveTarget(world, entity, track.target) orelse continue;
            const value = sampleTrackValues(track, time);
            switch (track.property) {
                .position => {
                    if (world.getMut(target, render_components.Transform3D) catch null) |transform| {
                        transform.position = value;
                    }
                },
                .rotation => {
                    if (world.getMut(target, render_components.Transform3D) catch null) |transform| {
                        transform.rotation = math.Quat.fromEulerDegrees(value);
                    }
                },
                .scale => {
                    world.set(target, render_components.Scale3D{ .scale = value }) catch {};
                },
            }
        }
        animated += 1;
    }
    return animated;
}

pub fn describeAssetError(asset_status: AssetStatus, diagnostic: []const u8) []const u8 {
    if (diagnostic.len != 0) return diagnostic;
    return switch (asset_status) {
        .ok => "",
        .missing => "animation clip missing or empty",
        .invalid => "animation clip malformed",
    };
}

const testing = std.testing;

const sample_clip_source =
    \\loomis_animation = 1
    \\name = bob
    \\duration = 2
    \\track = position | @self | linear
    \\key = 0 | 0, 0, 0
    \\key = 1 | 0, 2, 0
    \\key = 2 | 0, 0, 0
    \\track = rotation | Spinner | step
    \\key = 0 | 0, 0, 0
    \\key = 1 | 0, 90, 0
    \\track = scale | Spinner | smooth
    \\key = 0 | 1, 1, 1
    \\key = 2 | 2, 2, 2
;

test "animation clip parse, sample, and deterministic encode round-trip" {
    var clip = try parse(testing.allocator, sample_clip_source);
    defer clip.deinit();
    try testing.expectEqualStrings("bob", clip.name);
    try testing.expectEqual(@as(f32, 2), clip.duration);
    try testing.expectEqual(@as(usize, 3), clip.tracks.len);
    try testing.expectEqual(Property.position, clip.tracks[0].property);
    try testing.expectEqualStrings("@self", clip.tracks[0].target);
    try testing.expectEqual(Interpolation.linear, clip.tracks[0].interpolation);

    const mid = sampleTrackValues(clip.tracks[0], 0.5);
    try testing.expectApproxEqAbs(@as(f32, 0), mid[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1), mid[1], 0.0001);
    const rotated = sampleTrackValues(clip.tracks[1], 0.75);
    try testing.expectApproxEqAbs(@as(f32, 0), rotated[1], 0.0001);
    const rotated_end = sampleTrackValues(clip.tracks[1], 1.0);
    try testing.expectApproxEqAbs(@as(f32, 90), rotated_end[1], 0.0001);
    const smooth = sampleTrackValues(clip.tracks[2], 1.0);
    // Smoothstep(0.5) = 0.5, so 1 -> 2 interpolates to 1.5.
    try testing.expectApproxEqAbs(@as(f32, 1.5), smooth[0], 0.0001);

    const encoded = try clip.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    var reparsed = try parse(testing.allocator, encoded);
    defer reparsed.deinit();
    const encoded_again = try reparsed.encode(testing.allocator);
    defer testing.allocator.free(encoded_again);
    try testing.expectEqualSlices(u8, encoded, encoded_again);
}

test "animation parser reports version, ordering, and range errors" {
    try testing.expectError(error.UnsupportedAnimationVersion, parse(testing.allocator,
        \\loomis_animation = 2
        \\name = future
        \\duration = 1
        \\track = position | @self | linear
        \\key = 0 | 0, 0, 0
    ));
    try testing.expectError(error.InvalidAnimationKeyOrder, parse(testing.allocator,
        \\loomis_animation = 1
        \\name = bad_order
        \\duration = 1
        \\track = position | @self | linear
        \\key = 1 | 0, 0, 0
        \\key = 1 | 0, 1, 0
    ));
    try testing.expectError(error.AnimationKeyOutOfRange, parse(testing.allocator,
        \\loomis_animation = 1
        \\name = bad_range
        \\duration = 1
        \\track = position | @self | linear
        \\key = 2 | 0, 0, 0
    ));
}

test "animation asset validates manifest names and preserves errors" {
    var asset = try ClipAsset.init(testing.allocator, "bob", "animations/bob.lanim", sample_clip_source);
    defer asset.deinit();
    try testing.expectEqual(AssetStatus.ok, asset.status);
    try testing.expect(asset.clip != null);
    const encoded = try asset.encode();
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.indexOf(u8, encoded, "loomis_animation = 1") != null);

    var mismatch = try ClipAsset.init(testing.allocator, "other", "animations/other.lanim", sample_clip_source);
    defer mismatch.deinit();
    try testing.expectEqual(AssetStatus.invalid, mismatch.status);
    try testing.expect(std.mem.indexOf(u8, mismatch.diagnostic, "does not match manifest name") != null);

    var missing = try ClipAsset.init(testing.allocator, "empty", "animations/empty.lanim", "");
    defer missing.deinit();
    try testing.expectEqual(AssetStatus.missing, missing.status);

    try asset.replaceBytes("bad header", true);
    try testing.expectEqual(AssetStatus.invalid, asset.status);
    try testing.expect(asset.dirty);
    try asset.replaceBytes(sample_clip_source, false);
    try testing.expectEqual(AssetStatus.ok, asset.status);
}

test "animation step advances, wraps, stops, and applies transform tracks" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Animator, "animation.Animator");
    _ = try world.registerComponent(render_components.Transform3D, "render.Transform3D");
    _ = try world.registerComponent(render_components.Scale3D, "render.Scale3D");
    _ = try world.registerComponent(scene.SceneName, "loomis.scene.SceneName");

    var asset = try ClipAsset.init(testing.allocator, "bob", "animations/bob.lanim", sample_clip_source);
    defer asset.deinit();
    const clips = @as([*]const ClipAsset, @ptrCast(&asset))[0..1];

    const spinner = try world.spawn();
    try world.set(spinner, scene.SceneName.fromSlice("Spinner"));
    try world.set(spinner, render_components.Transform3D{});
    try world.set(spinner, render_components.Scale3D{});
    const animator_entity = try world.spawn();
    try world.set(animator_entity, scene.SceneName.fromSlice("Animated"));
    var animator = Animator{};
    animator.setClip("bob");
    try world.set(animator_entity, animator);
    try world.set(animator_entity, render_components.Transform3D{ .position = .{ 9, 9, 9 } });

    try testing.expectEqual(@as(u32, 1), try stepWorld(&world, clips, 0));
    try testing.expectApproxEqAbs(@as(f32, 0), world.get(animator_entity, render_components.Transform3D).?.position[1], 0.0001);

    try testing.expectEqual(@as(u32, 1), try stepWorld(&world, clips, 0.5));
    try testing.expectApproxEqAbs(@as(f32, 1), world.get(animator_entity, render_components.Transform3D).?.position[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1.15625), world.get(spinner, render_components.Scale3D).?.scale[0], 0.0001);

    // Advance past the loop boundary: time wraps and the position returns toward zero.
    try testing.expectEqual(@as(u32, 1), try stepWorld(&world, clips, 1.75));
    try testing.expect(world.get(animator_entity, Animator).?.time < 0.3);
    try testing.expect(world.get(animator_entity, Animator).?.playing == 1);

    // A non-looping animator stops at the duration.
    var player = (try world.getMut(animator_entity, Animator)).?;
    player.loop = 0;
    player.time = 1.9;
    player.playing = 1;
    try testing.expectEqual(@as(u32, 1), try stepWorld(&world, clips, 0.5));
    const finished = world.get(animator_entity, Animator).?;
    try testing.expectApproxEqAbs(@as(f32, 2), finished.time, 0.0001);
    try testing.expectEqual(@as(u32, 0), finished.playing);
    try testing.expectEqual(@as(u32, 0), try stepWorld(&world, clips, 0.5));
}
