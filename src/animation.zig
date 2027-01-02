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

pub const Kind = enum {
    transform,
    sprite,

    pub fn label(self: Kind) []const u8 {
        return switch (self) {
            .transform => "transform",
            .sprite => "sprite",
        };
    }

    pub fn parse(text: []const u8) ?Kind {
        if (std.ascii.eqlIgnoreCase(text, "transform")) return .transform;
        if (std.ascii.eqlIgnoreCase(text, "sprite")) return .sprite;
        return null;
    }
};

pub const Frame = struct {
    cell: u32,
    hold: f32,
};

pub const SpriteSample = struct {
    cell: u32,
    frame_index: usize,
    uv: [4]f32,
};

pub const TextureSize = struct {
    width: u32,
    height: u32,
};

/// Non-uniform spritesheet layout in source-image pixels (top-left origin).
pub const CellLayout = struct {
    origin_x: u32 = 0,
    origin_y: u32 = 0,
    cell_width: u32,
    cell_height: u32,
    /// Gap between adjacent cells (grid lines). Not sampled.
    gap: u32 = 0,
};

pub const SpriteSampleError = error{
    InvalidTextureSize,
    CellOutOfBounds,
};

/// Runtime texture dimensions looked up by the sprite's stable `texture_asset` ID.
pub const TextureSizeLookup = struct {
    context: *const anyopaque,
    sizeOf: *const fn (context: *const anyopaque, texture_asset: u32) ?TextureSize,

    pub fn get(self: TextureSizeLookup, texture_asset: u32) ?TextureSize {
        return self.sizeOf(self.context, texture_asset);
    }
};

pub const Clip = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8 = "",
    duration: f32 = 0,
    tracks: []const Track = &.{},
    kind: Kind = .transform,
    /// Sprite flipbook frames (cell index into the sheet grid + hold seconds).
    frames: []const Frame = &.{},
    sheet_columns: u32 = 1,
    sheet_rows: u32 = 1,
    /// Optional pixel-based slice layout. When null, cells divide the whole image evenly.
    cell_layout: ?CellLayout = null,
    /// Default loop mode used when `play_animation` omits an explicit loop argument.
    loop: bool = true,
    /// Target scene entity name for sprite clips (`@self` = animator entity).
    target: []const u8 = "@self",
    /// Optional texture asset name for editor timeline previews.
    texture: []const u8 = "",

    pub fn deinit(self: *Clip) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn encode(self: *const Clip, allocator: Allocator) ![]u8 {
        if (self.kind == .sprite) {
            return encodeSpriteClipFields(
                allocator,
                self.name,
                self.sheet_columns,
                self.sheet_rows,
                self.cell_layout,
                self.loop,
                self.target,
                self.texture,
                self.frames,
            );
        }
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

    fn spriteFrameIndexAt(self: *const Clip, time: f32) ?usize {
        if (self.frames.len == 0) return null;
        var t = if (std.math.isFinite(time)) time else 0;
        if (self.duration > 0) {
            if (self.loop) {
                t = @mod(t, self.duration);
                if (t < 0) t += self.duration;
            } else {
                t = std.math.clamp(t, 0, self.duration);
            }
        }
        var cursor: f32 = 0;
        var frame_index: usize = self.frames.len - 1;
        for (self.frames, 0..) |frame, index| {
            const end = cursor + frame.hold;
            if (t < end or index == self.frames.len - 1) {
                frame_index = index;
                break;
            }
            cursor = end;
        }
        return frame_index;
    }

    /// Sample a legacy uniform-grid sprite clip. Explicit pixel layouts require the loaded
    /// texture size and must use `sampleSpriteWithSize`.
    pub fn sampleSprite(self: *const Clip, time: f32) ?SpriteSample {
        if (self.cell_layout != null) return null;
        const frame_index = self.spriteFrameIndexAt(time) orelse return null;
        return self.sampleLegacySprite(frame_index);
    }

    /// Sample either a legacy grid or an explicit pixel layout against the loaded image size.
    pub fn sampleSpriteWithSize(self: *const Clip, time: f32, size: TextureSize) SpriteSampleError!?SpriteSample {
        const frame_index = self.spriteFrameIndexAt(time) orelse return null;
        const layout = self.cell_layout orelse return self.sampleLegacySprite(frame_index);
        const cell = self.frames[frame_index].cell;
        const rect = try cellRect(layout, @max(self.sheet_columns, 1), cell, size);
        const width_f: f32 = @floatFromInt(size.width);
        const height_f: f32 = @floatFromInt(size.height);
        return .{
            .cell = cell,
            .frame_index = frame_index,
            .uv = .{
                @as(f32, @floatFromInt(rect.x0)) / width_f,
                @as(f32, @floatFromInt(rect.y0)) / height_f,
                @as(f32, @floatFromInt(rect.x1)) / width_f,
                @as(f32, @floatFromInt(rect.y1)) / height_f,
            },
        };
    }

    /// Check that every referenced frame fits inside `size`. Legacy uniform grids always fit.
    pub fn validateSpriteLayout(self: *const Clip, size: TextureSize) SpriteSampleError!void {
        return validateCellLayoutFrames(self.cell_layout, self.sheet_columns, size, self.frames);
    }

    fn sampleLegacySprite(self: *const Clip, frame_index: usize) SpriteSample {
        const cols = @max(self.sheet_columns, 1);
        const rows = @max(self.sheet_rows, 1);
        const cell = self.frames[frame_index].cell;
        const col = cell % cols;
        const row = cell / cols;
        const cw = 1.0 / @as(f32, @floatFromInt(cols));
        const ch = 1.0 / @as(f32, @floatFromInt(rows));
        return .{
            .cell = cell,
            .frame_index = frame_index,
            .uv = .{
                @as(f32, @floatFromInt(col)) * cw,
                @as(f32, @floatFromInt(row)) * ch,
                @as(f32, @floatFromInt(col + 1)) * cw,
                @as(f32, @floatFromInt(row + 1)) * ch,
            },
        };
    }
};

const PixelRect = struct { x0: u32, y0: u32, x1: u32, y1: u32 };

fn cellRect(layout: CellLayout, columns: u32, cell: u32, size: TextureSize) SpriteSampleError!PixelRect {
    if (layout.cell_width == 0 or layout.cell_height == 0) return error.CellOutOfBounds;
    if (size.width == 0 or size.height == 0) return error.InvalidTextureSize;
    const col: u64 = cell % columns;
    const row: u64 = cell / columns;
    const stride_x: u64 = @as(u64, layout.cell_width) + layout.gap;
    const stride_y: u64 = @as(u64, layout.cell_height) + layout.gap;
    const x0 = @as(u64, layout.origin_x) + col * stride_x;
    const y0 = @as(u64, layout.origin_y) + row * stride_y;
    const x1 = x0 + layout.cell_width;
    const y1 = y0 + layout.cell_height;
    if (x1 > size.width or y1 > size.height) return error.CellOutOfBounds;
    return .{
        .x0 = @intCast(x0),
        .y0 = @intCast(y0),
        .x1 = @intCast(x1),
        .y1 = @intCast(y1),
    };
}

/// Validate every referenced frame of an explicit layout against live texture dimensions.
/// A null layout is a legacy uniform grid and always passes.
pub fn validateCellLayoutFrames(
    layout: ?CellLayout,
    columns: u32,
    size: TextureSize,
    frames: []const Frame,
) SpriteSampleError!void {
    const cells = layout orelse return;
    if (size.width == 0 or size.height == 0) return error.InvalidTextureSize;
    for (frames) |frame| {
        _ = try cellRect(cells, @max(columns, 1), frame.cell, size);
    }
}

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

/// Encode a version-2 uniform-grid sprite flipbook clip source from frame metadata.
pub fn encodeSpriteClip(
    allocator: Allocator,
    name: []const u8,
    columns: u32,
    rows: u32,
    loop: bool,
    target: []const u8,
    texture: []const u8,
    frames: []const Frame,
) ![]u8 {
    return encodeSpriteClipFields(allocator, name, columns, rows, null, loop, target, texture, frames);
}

/// Encode a sprite clip, emitting version 3 when an explicit pixel cell layout is present.
pub fn encodeSpriteClipWithLayout(
    allocator: Allocator,
    name: []const u8,
    columns: u32,
    rows: u32,
    layout: ?CellLayout,
    loop: bool,
    target: []const u8,
    texture: []const u8,
    frames: []const Frame,
) ![]u8 {
    return encodeSpriteClipFields(allocator, name, columns, rows, layout, loop, target, texture, frames);
}

fn encodeSpriteClipFields(
    allocator: Allocator,
    name: []const u8,
    columns: u32,
    rows: u32,
    layout: ?CellLayout,
    loop: bool,
    target: []const u8,
    texture: []const u8,
    frames: []const Frame,
) ![]u8 {
    var output: ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    try output.print(allocator, "loomis_animation = {d}\nname = {s}\nkind = sprite\nsheet = {d}, {d}\n", .{
        if (layout != null) @as(u32, 3) else @as(u32, 2),
        name,
        @max(columns, 1),
        @max(rows, 1),
    });
    if (layout) |cells| {
        try output.print(allocator, "sheet_origin = {d}, {d}\ncell_size = {d}, {d}\ncell_gap = {d}\n", .{
            cells.origin_x,
            cells.origin_y,
            cells.cell_width,
            cells.cell_height,
            cells.gap,
        });
    }
    try output.print(allocator, "loop = {s}\n", .{if (loop) "true" else "false"});
    if (target.len != 0 and !std.mem.eql(u8, target, "@self")) {
        try output.print(allocator, "target = {s}\n", .{target});
    }
    if (texture.len != 0) try output.print(allocator, "texture = {s}\n", .{texture});
    for (frames) |frame| {
        try output.print(allocator, "frame = {d} | {d}\n", .{ frame.cell, frame.hold });
    }
    return output.toOwnedSlice(allocator);
}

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
    InvalidAnimationKind,
    InvalidAnimationSheet,
    InvalidAnimationFps,
    InvalidAnimationFrame,
    MissingAnimationFrames,
    InvalidAnimationLoop,
    InvalidAnimationTexture,
    InvalidAnimationCellLayout,
};

fn parseBool(text: []const u8) ?bool {
    if (std.ascii.eqlIgnoreCase(text, "true") or std.mem.eql(u8, text, "1")) return true;
    if (std.ascii.eqlIgnoreCase(text, "false") or std.mem.eql(u8, text, "0")) return false;
    return null;
}

fn parseSheet(raw: []const u8) !struct { columns: u32, rows: u32 } {
    var tokens = std.mem.tokenizeAny(u8, raw, ", x\t\r");
    const first = tokens.next() orelse return error.InvalidAnimationSheet;
    const second = tokens.next() orelse return error.InvalidAnimationSheet;
    if (tokens.next() != null) return error.InvalidAnimationSheet;
    const columns = std.fmt.parseInt(u32, first, 10) catch return error.InvalidAnimationSheet;
    const rows = std.fmt.parseInt(u32, second, 10) catch return error.InvalidAnimationSheet;
    if (columns == 0 or rows == 0) return error.InvalidAnimationSheet;
    return .{ .columns = columns, .rows = rows };
}

fn parsePixelPair(raw: []const u8) error{InvalidAnimationCellLayout}!struct { a: u32, b: u32 } {
    var tokens = std.mem.tokenizeAny(u8, raw, ", x\t\r");
    const first = tokens.next() orelse return error.InvalidAnimationCellLayout;
    const second = tokens.next() orelse return error.InvalidAnimationCellLayout;
    if (tokens.next() != null) return error.InvalidAnimationCellLayout;
    const a = std.fmt.parseInt(u32, first, 10) catch return error.InvalidAnimationCellLayout;
    const b = std.fmt.parseInt(u32, second, 10) catch return error.InvalidAnimationCellLayout;
    return .{ .a = a, .b = b };
}

fn parseArena(arena: Allocator, source: []const u8) !Clip {
    var saw_header = false;
    var version: u32 = 0;
    var name: []const u8 = "";
    var duration: f32 = 0;
    var saw_duration = false;
    var kind: Kind = .transform;
    var saw_kind = false;
    var tracks: ArrayList(Track) = .empty;
    var current: ?Track = null;
    var current_keys: ArrayList(Keyframe) = .empty;
    var frames: ArrayList(Frame) = .empty;
    var sheet_columns: u32 = 1;
    var sheet_rows: u32 = 1;
    var origin_x: u32 = 0;
    var origin_y: u32 = 0;
    var cell_width: u32 = 0;
    var cell_height: u32 = 0;
    var cell_gap: u32 = 0;
    var saw_origin = false;
    var saw_cell_size = false;
    var saw_cell_gap = false;
    var fps: f32 = 12.0;
    var loop: bool = true;
    var target: []const u8 = "@self";
    var texture: []const u8 = "";

    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |raw_line| {
        const line = trim(raw_line);
        if (line.len == 0 or line[0] == '#') continue;
        if (!saw_header) {
            const header_version = versioning.parseHeaderLine(line, header_key) orelse return error.InvalidAnimationHeader;
            if (!versioning.isSupported(.animation_clip, header_version)) return error.UnsupportedAnimationVersion;
            version = header_version;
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
        } else if (std.mem.eql(u8, key, "kind")) {
            if (version < 2) return error.InvalidAnimationLine;
            kind = Kind.parse(value) orelse return error.InvalidAnimationKind;
            saw_kind = true;
        } else if (std.mem.eql(u8, key, "fps")) {
            if (version < 2) return error.InvalidAnimationLine;
            const parsed = std.fmt.parseFloat(f32, value) catch return error.InvalidAnimationFps;
            if (!std.math.isFinite(parsed) or parsed <= 0) return error.InvalidAnimationFps;
            fps = parsed;
        } else if (std.mem.eql(u8, key, "loop")) {
            if (version < 2) return error.InvalidAnimationLine;
            loop = parseBool(value) orelse return error.InvalidAnimationLoop;
        } else if (std.mem.eql(u8, key, "sheet")) {
            if (version < 2) return error.InvalidAnimationLine;
            const parsed = try parseSheet(value);
            sheet_columns = parsed.columns;
            sheet_rows = parsed.rows;
        } else if (std.mem.eql(u8, key, "sheet_origin")) {
            if (version < 3) return error.InvalidAnimationLine;
            const parsed = try parsePixelPair(value);
            origin_x = parsed.a;
            origin_y = parsed.b;
            saw_origin = true;
        } else if (std.mem.eql(u8, key, "cell_size")) {
            if (version < 3) return error.InvalidAnimationLine;
            const parsed = try parsePixelPair(value);
            if (parsed.a == 0 or parsed.b == 0) return error.InvalidAnimationCellLayout;
            cell_width = parsed.a;
            cell_height = parsed.b;
            saw_cell_size = true;
        } else if (std.mem.eql(u8, key, "cell_gap")) {
            if (version < 3) return error.InvalidAnimationLine;
            var tokens = std.mem.tokenizeAny(u8, value, " \t\r");
            const token = tokens.next() orelse return error.InvalidAnimationCellLayout;
            if (tokens.next() != null) return error.InvalidAnimationCellLayout;
            cell_gap = std.fmt.parseInt(u32, token, 10) catch return error.InvalidAnimationCellLayout;
            saw_cell_gap = true;
        } else if (std.mem.eql(u8, key, "target")) {
            if (version < 2) return error.InvalidAnimationLine;
            if (value.len == 0) return error.InvalidAnimationLine;
            target = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "texture")) {
            if (version < 2) return error.InvalidAnimationLine;
            if (value.len == 0) return error.InvalidAnimationTexture;
            texture = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "frame")) {
            if (version < 2) return error.InvalidAnimationLine;
            const parts = try splitParts(arena, value);
            if (parts.len < 1 or parts.len > 2 or parts[0].len == 0) return error.InvalidAnimationFrame;
            const cell = std.fmt.parseInt(u32, parts[0], 10) catch return error.InvalidAnimationFrame;
            var hold: f32 = 0;
            if (parts.len == 2) {
                hold = std.fmt.parseFloat(f32, parts[1]) catch return error.InvalidAnimationFrame;
                if (!std.math.isFinite(hold) or hold <= 0) return error.InvalidAnimationFrame;
            }
            try frames.append(arena, .{ .cell = cell, .hold = hold });
        } else if (std.mem.eql(u8, key, "track")) {
            if (version >= 2 and kind == .sprite) return error.InvalidAnimationLine;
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
    if (saw_origin != saw_cell_size or (saw_cell_gap and !saw_origin)) return error.InvalidAnimationCellLayout;
    const cell_layout: ?CellLayout = if (saw_origin and saw_cell_size)
        .{ .origin_x = origin_x, .origin_y = origin_y, .cell_width = cell_width, .cell_height = cell_height, .gap = cell_gap }
    else
        null;
    if (version >= 2 and kind == .sprite) {
        if (!saw_kind) return error.InvalidAnimationKind;
        if (frames.items.len == 0) return error.MissingAnimationFrames;
        const grid_cells = @as(u64, sheet_columns) * @as(u64, sheet_rows);
        for (frames.items) |*frame| {
            if (frame.cell >= grid_cells) return error.InvalidAnimationFrame;
            if (frame.hold == 0) frame.hold = 1.0 / fps;
        }
        var total: f32 = 0;
        for (frames.items) |frame| total += frame.hold;
        if (total <= 0) return error.InvalidAnimationDuration;
        if (saw_duration and @abs(duration - total) > 0.001) return error.InvalidAnimationDuration;
        return .{
            .arena = undefined,
            .name = name,
            .duration = total,
            .kind = .sprite,
            .frames = try frames.toOwnedSlice(arena),
            .sheet_columns = sheet_columns,
            .sheet_rows = sheet_rows,
            .cell_layout = cell_layout,
            .loop = loop,
            .target = target,
            .texture = texture,
        };
    }
    if (cell_layout != null) return error.InvalidAnimationCellLayout;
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
        .kind = kind,
        .loop = loop,
        .target = target,
        .texture = texture,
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
        error.InvalidAnimationKind => "kind must be transform or sprite",
        error.InvalidAnimationSheet => "sheet must be columns, rows with positive integers",
        error.InvalidAnimationFps => "fps must be a positive finite number",
        error.InvalidAnimationFrame => "frame must be cell or cell | hold_seconds within the sheet",
        error.MissingAnimationFrames => "sprite animation clip has no frames",
        error.InvalidAnimationLoop => "loop must be true or false",
        error.InvalidAnimationTexture => "texture asset name is empty",
        error.InvalidAnimationCellLayout => "sheet_origin and cell_size must appear together with positive cell dimensions and a non-negative gap",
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
    return stepWorldWithTextureSizes(world, clips, dt, null);
}

/// Advance animators, resolving explicit pixel cell layouts against the target texture's
/// currently loaded dimensions. Legacy uniform-grid clips do not need a lookup.
pub fn stepWorldWithTextureSizes(
    world: *World,
    clips: []const ClipAsset,
    dt: f32,
    texture_sizes: ?TextureSizeLookup,
) !u32 {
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

        if (clip.kind == .sprite) {
            const target = resolveTarget(world, entity, clip.target) orelse entity;
            if (world.getMut(target, render_components.Sprite) catch null) |sprite| {
                const maybe_sample: ?SpriteSample = if (clip.cell_layout != null) blk: {
                    const lookup = texture_sizes orelse break :blk null;
                    const size = lookup.get(sprite.texture_asset) orelse break :blk null;
                    break :blk clip.sampleSpriteWithSize(time, size) catch null;
                } else clip.sampleSprite(time);
                if (maybe_sample) |sample| sprite.uv = sample.uv;
            }
        } else {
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
        \\loomis_animation = 4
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

const sprite_clip_source =
    \\loomis_animation = 2
    \\name = hero_run
    \\kind = sprite
    \\sheet = 4, 2
    \\loop = true
    \\target = Hero
    \\texture = hero_base
    \\frame = 0 | 0.1
    \\frame = 1 | 0.1
    \\frame = 2 | 0.1
    \\frame = 3 | 0.1
;

test "sprite animation clip parses, samples cells, and round-trips" {
    var clip = try parse(testing.allocator, sprite_clip_source);
    defer clip.deinit();
    try testing.expectEqual(Kind.sprite, clip.kind);
    try testing.expectEqual(@as(u32, 4), clip.sheet_columns);
    try testing.expectEqual(@as(u32, 2), clip.sheet_rows);
    try testing.expectEqual(@as(usize, 4), clip.frames.len);
    try testing.expect(clip.loop);
    try testing.expectEqualStrings("Hero", clip.target);
    try testing.expectEqualStrings("hero_base", clip.texture);
    try testing.expectApproxEqAbs(@as(f32, 0.4), clip.duration, 0.0001);
    const frame = clip.sampleSprite(0.15).?;
    try testing.expectEqual(@as(u32, 1), frame.cell);
    try testing.expectEqual(@as(usize, 1), frame.frame_index);
    try testing.expectApproxEqAbs(@as(f32, 0.25), frame.uv[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), frame.uv[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), frame.uv[2], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), frame.uv[3], 0.0001);
    const last = clip.sampleSprite(0.35).?;
    try testing.expectEqual(@as(u32, 3), last.cell);
    const encoded = try clip.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.startsWith(u8, encoded, "loomis_animation = 2\n"));
    var reparsed = try parse(testing.allocator, encoded);
    defer reparsed.deinit();
    try testing.expectEqual(Kind.sprite, reparsed.kind);
    try testing.expectEqual(@as(usize, 4), reparsed.frames.len);
    try testing.expectEqualStrings("Hero", reparsed.target);
    try testing.expectEqualStrings("hero_base", reparsed.texture);
    // fps shorthand fills default frame holds.
    var fps_clip = try parse(testing.allocator,
        \\loomis_animation = 2
        \\name = run
        \\kind = sprite
        \\sheet = 2, 1
        \\fps = 8
        \\frame = 0
        \\frame = 1
    );
    defer fps_clip.deinit();
    try testing.expectApproxEqAbs(@as(f32, 0.25), fps_clip.duration, 0.0001);
    try testing.expectError(error.InvalidAnimationFrame, parse(testing.allocator,
        \\loomis_animation = 2
        \\name = bad
        \\kind = sprite
        \\sheet = 2, 1
        \\frame = 2
    ));
}

const explicit_sprite_source =
    \\loomis_animation = 3
    \\name = hero_walk
    \\kind = sprite
    \\sheet = 4, 2
    \\sheet_origin = 3, 5
    \\cell_size = 10, 12
    \\cell_gap = 2
    \\loop = true
    \\frame = 0 | 0.1
    \\frame = 1 | 0.1
    \\frame = 4 | 0.1
;

test "pixel cell layout parses, samples against loaded dimensions, and round-trips" {
    var clip = try parse(testing.allocator, explicit_sprite_source);
    defer clip.deinit();
    const layout = clip.cell_layout orelse return error.TestExpectedEqual;
    try testing.expectEqual(@as(u32, 3), layout.origin_x);
    try testing.expectEqual(@as(u32, 5), layout.origin_y);
    try testing.expectEqual(@as(u32, 10), layout.cell_width);
    try testing.expectEqual(@as(u32, 12), layout.cell_height);
    try testing.expectEqual(@as(u32, 2), layout.gap);

    // Explicit layouts cannot be sampled without texture dimensions.
    try testing.expect(clip.sampleSprite(0.05) == null);
    const size_64 = TextureSize{ .width = 64, .height = 64 };
    const first = (try clip.sampleSpriteWithSize(0.05, size_64)).?;
    try testing.expectApproxEqAbs(@as(f32, 3.0 / 64.0), first.uv[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 5.0 / 64.0), first.uv[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 13.0 / 64.0), first.uv[2], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 17.0 / 64.0), first.uv[3], 0.0001);

    // Cell 1 starts after the first cell plus gap.
    const second = (try clip.sampleSpriteWithSize(0.15, size_64)).?;
    try testing.expectApproxEqAbs(@as(f32, 15.0 / 64.0), second.uv[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 25.0 / 64.0), second.uv[2], 0.0001);

    // Cell 4 wraps to row 1, column 0.
    const row_two = (try clip.sampleSpriteWithSize(0.25, size_64)).?;
    try testing.expectApproxEqAbs(@as(f32, 3.0 / 64.0), row_two.uv[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 19.0 / 64.0), row_two.uv[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 31.0 / 64.0), row_two.uv[3], 0.0001);

    // The same clip adapts to another loaded image size without being rewritten.
    const size_128 = TextureSize{ .width = 128, .height = 128 };
    const half = (try clip.sampleSpriteWithSize(0.15, size_128)).?;
    try testing.expectApproxEqAbs(@as(f32, 15.0 / 128.0), half.uv[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 25.0 / 128.0), half.uv[2], 0.0001);

    try clip.validateSpriteLayout(size_64);
    try testing.expectError(error.InvalidTextureSize, clip.sampleSpriteWithSize(0.05, .{ .width = 0, .height = 64 }));
    try testing.expectError(error.CellOutOfBounds, clip.sampleSpriteWithSize(0.05, .{ .width = 12, .height = 16 }));
    try testing.expectError(error.InvalidTextureSize, clip.validateSpriteLayout(.{ .width = 64, .height = 0 }));

    const encoded = try clip.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.startsWith(u8, encoded, "loomis_animation = 3\n"));
    var reparsed = try parse(testing.allocator, encoded);
    defer reparsed.deinit();
    const reparsed_layout = reparsed.cell_layout orelse return error.TestExpectedEqual;
    try testing.expectEqual(layout, reparsed_layout);
    try testing.expectEqual(@as(usize, 3), reparsed.frames.len);
}

test "pixel cell layout validation rejects incomplete, malformed, and version-mismatched fields" {
    try testing.expectError(error.InvalidAnimationLine, parse(testing.allocator,
        \\loomis_animation = 2
        \\name = old
        \\kind = sprite
        \\sheet = 2, 1
        \\cell_size = 8, 8
        \\frame = 0
    ));
    try testing.expectError(error.InvalidAnimationCellLayout, parse(testing.allocator,
        \\loomis_animation = 3
        \\name = partial
        \\kind = sprite
        \\sheet = 2, 1
        \\sheet_origin = 1, 1
        \\frame = 0
    ));
    try testing.expectError(error.InvalidAnimationCellLayout, parse(testing.allocator,
        \\loomis_animation = 3
        \\name = zero_cell
        \\kind = sprite
        \\sheet = 2, 1
        \\sheet_origin = 0, 0
        \\cell_size = 0, 8
        \\frame = 0
    ));
    try testing.expectError(error.InvalidAnimationCellLayout, parse(testing.allocator,
        \\loomis_animation = 3
        \\name = orphan_gap
        \\kind = sprite
        \\sheet = 2, 1
        \\cell_gap = 1
        \\frame = 0
    ));
    try testing.expectError(error.InvalidAnimationCellLayout, parse(testing.allocator,
        \\loomis_animation = 3
        \\name = transform_cells
        \\duration = 1
        \\track = position | @self | linear
        \\key = 0 | 0, 0, 0
        \\sheet_origin = 0, 0
        \\cell_size = 8, 8
    ));

    // Gap may be omitted and defaults to zero.
    var no_gap = try parse(testing.allocator,
        \\loomis_animation = 3
        \\name = no_gap
        \\kind = sprite
        \\sheet = 2, 1
        \\sheet_origin = 0, 0
        \\cell_size = 8, 8
        \\frame = 0
    );
    defer no_gap.deinit();
    try testing.expectEqual(@as(u32, 0), no_gap.cell_layout.?.gap);
    const encoded = try no_gap.encode(testing.allocator);
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.indexOf(u8, encoded, "cell_gap = 0\n") != null);

    // A v3 clip without geometry is still a uniform grid and normalizes to v2 on encode.
    var v3_legacy = try parse(testing.allocator,
        \\loomis_animation = 3
        \\name = v3_legacy
        \\kind = sprite
        \\sheet = 2, 1
        \\frame = 1
    );
    defer v3_legacy.deinit();
    try testing.expect(v3_legacy.cell_layout == null);
    const v3_legacy_bytes = try v3_legacy.encode(testing.allocator);
    defer testing.allocator.free(v3_legacy_bytes);
    try testing.expect(std.mem.startsWith(u8, v3_legacy_bytes, "loomis_animation = 2\n"));

    // Unused cells may lie outside the image; only referenced frames are validated.
    var ragged = try parse(testing.allocator,
        \\loomis_animation = 3
        \\name = ragged
        \\kind = sprite
        \\sheet = 4, 1
        \\sheet_origin = 0, 0
        \\cell_size = 8, 8
        \\frame = 0
    );
    defer ragged.deinit();
    try ragged.validateSpriteLayout(.{ .width = 10, .height = 8 });
}

const TestTextureSizes = struct {
    id: u32,
    size: TextureSize,
    missing: bool = false,

    fn lookup(context: *const anyopaque, texture_asset: u32) ?TextureSize {
        const self: *const TestTextureSizes = @ptrCast(@alignCast(context));
        if (self.missing or texture_asset != self.id) return null;
        return self.size;
    }
};

test "animation step resolves explicit layouts from the target sprite's texture dimensions" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Animator, "animation.Animator");
    _ = try world.registerComponent(render_components.Sprite, "render.Sprite");

    var asset = try ClipAsset.init(testing.allocator, "hero_walk", "animations/hero_walk.lanim", explicit_sprite_source);
    defer asset.deinit();
    const clips = @as([*]const ClipAsset, @ptrCast(&asset))[0..1];

    const entity = try world.spawn();
    var animator = Animator{};
    animator.setClip("hero_walk");
    try world.set(entity, animator);
    const initial_uv = [4]f32{ 0, 0, 1, 1 };
    try world.set(entity, render_components.Sprite{ .uv = initial_uv, .texture_asset = 77 });

    // Without dimensions the explicit layout must not overwrite the sprite UV.
    _ = try stepWorld(&world, clips, 0);
    try testing.expectEqualSlices(f32, &initial_uv, &world.get(entity, render_components.Sprite).?.uv);

    const wrong_texture = TestTextureSizes{ .id = 78, .size = .{ .width = 64, .height = 64 } };
    _ = try stepWorldWithTextureSizes(&world, clips, 0, .{ .context = &wrong_texture, .sizeOf = TestTextureSizes.lookup });
    try testing.expectEqualSlices(f32, &initial_uv, &world.get(entity, render_components.Sprite).?.uv);

    var sizes = TestTextureSizes{ .id = 77, .size = .{ .width = 64, .height = 64 } };
    _ = try stepWorldWithTextureSizes(&world, clips, 0, .{ .context = &sizes, .sizeOf = TestTextureSizes.lookup });
    const sampled = world.get(entity, render_components.Sprite).?.uv;
    try testing.expectApproxEqAbs(@as(f32, 3.0 / 64.0), sampled[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 17.0 / 64.0), sampled[3], 0.0001);

    // Reloading the texture at a larger size changes sampling without touching the clip.
    sizes.size = .{ .width = 128, .height = 128 };
    _ = try stepWorldWithTextureSizes(&world, clips, 0.15, .{ .context = &sizes, .sizeOf = TestTextureSizes.lookup });
    const resized = world.get(entity, render_components.Sprite).?.uv;
    try testing.expectApproxEqAbs(@as(f32, 15.0 / 128.0), resized[0], 0.0001);

    // An out-of-bounds cell leaves the last valid UV in place.
    sizes.size = .{ .width = 10, .height = 8 };
    _ = try stepWorldWithTextureSizes(&world, clips, 0.15, .{ .context = &sizes, .sizeOf = TestTextureSizes.lookup });
    try testing.expectEqualSlices(f32, &resized, &world.get(entity, render_components.Sprite).?.uv);
}
