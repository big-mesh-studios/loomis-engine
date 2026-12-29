//! Plain-data ECS components for the shared UI system.
//!
//! `ui.Layout` describes layout input for an entity, `ui.Style` holds paint parameters,
//! `ui.Text` and `ui.Image` are leaf content components, and `ui.Root` marks an entity whose
//! subtree is anchored to the screen viewport. `ui.Bounds` is derived runtime output produced
//! by the layout adapter and is never snapshotted. The same vocabulary is intended for game
//! HUDs and the future Loomis editor chrome.

const layout = @import("layout.zig");
const types = @import("../render/types.zig");

pub const text_capacity: usize = 128;
pub const placeholder_capacity: usize = 64;

/// Marker component for the root of a screen-space UI tree. The payload exists because ECS
/// component registration rejects zero-sized types; `enabled` lets a root be ignored without
/// despawn/removing the component.
pub const Root = struct {
    enabled: bool = true,
};

/// Root of a UI tree rendered to an offscreen texture and displayed on a quad in 3D space.
/// `width` and `height` are world units along the owning entity's local X and Y axes; the
/// rectangle is centred on the entity origin and faces local +Z. `pixels_per_unit` selects
/// the texture resolution, clamped to the renderer's maximum texture size. Children are the
/// ordinary `ui.*` entities laid out against the resulting pixel canvas.
pub const Root3D = struct {
    enabled: bool = true,
    width: f32 = 1.0,
    height: f32 = 0.5,
    pixels_per_unit: f32 = 512,
};

/// Derived layout output for a `ui.Root3D` subtree, in target-texture pixels. Runtime-only.
pub const Bounds3D = struct {
    rect: layout.Rect = .{},
    content_rect: layout.Rect = .{},
    clip: layout.Rect = .{},
    laid_out: bool = false,
    visible: bool = false,
};

/// Layout input for a UI node.
pub const Layout = layout.Layout;

pub const TextAlign = enum(u32) {
    left = 0,
    center = 1,
    right = 2,
};

pub const TextOverflow = enum(u32) {
    clip = 0,
    ellipsis = 1,
};

/// Paint style for a UI node. Transparent by default so untinted layout containers do not
/// draw. Borders are drawn inward from the border box and corner radius is in logical pixels.
pub const Style = struct {
    background: types.Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    border: types.Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    border_width: f32 = 0,
    corner_radius: f32 = 0,
};

/// Single-line or wrapped UTF-8 text rendered as a laid-out leaf. The fixed-capacity inline
/// buffer keeps the component plain data and snapshot-safe; longer/localized strings can use
/// a future text asset reference.
pub const Text = struct {
    text: [text_capacity]u8 = @splat(0),
    font: u32 = 0,
    pixel_size: f32 = 14,
    /// Zero selects the font's natural line height at `pixel_size`.
    line_height: f32 = 0,
    color: types.Color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
    alignment: TextAlign = .left,
    wrap: bool = true,
    overflow: TextOverflow = .clip,

    pub fn set(self: *Text, value: []const u8) void {
        self.text = @splat(0);
        const length = @min(value.len, self.text.len - 1);
        @memcpy(self.text[0..length], value[0..length]);
    }

    pub fn asSlice(self: *const Text) []const u8 {
        return std.mem.sliceTo(&self.text, 0);
    }
};

pub const ImageFit = enum(u32) {
    stretch = 0,
    contain = 1,
    cover = 2,
};

/// Textured image leaf. `texture` is a stable application texture-asset ID resolved through
/// the UI texture provider (never a transient GPU handle inside a snapshot).
pub const Image = struct {
    texture: u32 = 0,
    tint: types.Color = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
    /// Source UV rectangle: u0, v0, u1, v1.
    uv: [4]f32 = .{ 0, 0, 1, 1 },
    fit: ImageFit = .stretch,
};

pub const ButtonKind = enum {
    button,
    tab,
};

/// Clickable button/tab marker. Content (label/icon) is composed through child entities.
/// Hover/active/focus state is transient input state, not an authored field.
pub const Button = struct {
    kind: ButtonKind = .button,
    disabled: bool = false,
    selected: bool = false,
    toggle: bool = false,
};

pub const Toggle = struct {
    checked: bool = false,
    disabled: bool = false,
};

pub const Range = struct {
    value: f32 = 0,
    min: f32 = 0,
    max: f32 = 1,
    /// Zero uses continuous input; otherwise values snap to this increment.
    step: f32 = 0,
    disabled: bool = false,

    pub fn clampValue(self: Range, raw: f32) f32 {
        const lo = @min(self.min, self.max);
        const hi = @max(self.min, self.max);
        var value = std.math.clamp(raw, lo, hi);
        if (self.step > 0) {
            value = lo + @round((value - lo) / self.step) * self.step;
            value = std.math.clamp(value, lo, hi);
        }
        return value;
    }

    pub fn normalized(self: Range) f32 {
        const span = self.max - self.min;
        if (@abs(span) <= 0.0001) return 0;
        return std.math.clamp((self.value - self.min) / span, 0, 1);
    }
};

pub const TextInputKind = enum {
    text,
    numeric,
};

/// Bounded UTF-8 text input. `value` is authoritative; uncommitted edit buffers, caret,
/// selection, and IME composition stay transient in the UI input controller until commit.
pub const TextInput = struct {
    value: [text_capacity]u8 = @splat(0),
    placeholder: [placeholder_capacity]u8 = @splat(0),
    kind: TextInputKind = .text,
    disabled: bool = false,
    read_only: bool = false,

    pub fn setValue(self: *TextInput, text: []const u8) void {
        self.value = @splat(0);
        const length = @min(text.len, self.value.len - 1);
        @memcpy(self.value[0..length], text[0..length]);
    }

    pub fn valueSlice(self: *const TextInput) []const u8 {
        return std.mem.sliceTo(&self.value, 0);
    }

    pub fn setPlaceholder(self: *TextInput, text: []const u8) void {
        self.placeholder = @splat(0);
        const length = @min(text.len, self.placeholder.len - 1);
        @memcpy(self.placeholder[0..length], text[0..length]);
    }

    pub fn placeholderSlice(self: *const TextInput) []const u8 {
        return std.mem.sliceTo(&self.placeholder, 0);
    }
};

/// Overflow scrolling configuration. Scroll offsets are transient presentation state owned
/// by the UI input controller; a game needing persistent scroll state stores its own data.
pub const Scroll = struct {
    horizontal: bool = false,
    vertical: bool = true,
};

pub const SplitAxis = enum {
    horizontal,
    vertical,
};

/// Draggable splitter marker. Pointer drags emit delta events along `axis`; layout/sizing is
/// owned by the host (editor panel widths or a game's own state).
pub const Splitter = struct {
    axis: SplitAxis = .horizontal,
    disabled: bool = false,
};

/// Two-axis analog input stick. `x` is +1 right and `y` is +1 up; pointer drags update the
/// authoritative fields through script events while the renderer draws a circular base and
/// knob from the current values. The dead zone zeroes small offsets near the centre.
/// When `jump` is set (the default), a pointer down relocates the base centre to the pointer
/// and drags are measured from there until release; otherwise drags are measured from the
/// fixed layout centre.
pub const Joystick = struct {
    x: f32 = 0,
    y: f32 = 0,
    dead_zone: f32 = 0.15,
    disabled: bool = false,
    jump: bool = true,

    pub fn axis(self: Joystick) [2]f32 {
        return .{ std.math.clamp(self.x, -1, 1), std.math.clamp(self.y, -1, 1) };
    }

    pub fn filter(self: Joystick, raw_x: f32, raw_y: f32) [2]f32 {
        if (self.disabled) return .{ 0, 0 };
        const length = @sqrt(raw_x * raw_x + raw_y * raw_y);
        if (!std.math.isFinite(length) or length <= 0) return .{ 0, 0 };
        const scale = if (length > 1) 1 / length else 1;
        const x = raw_x * scale;
        const y = raw_y * scale;
        const dead = std.math.clamp(if (std.math.isFinite(self.dead_zone)) self.dead_zone else 0, 0, 0.95);
        if (@sqrt(x * x + y * y) < dead) return .{ 0, 0 };
        return .{ x, y };
    }
};

/// Derived layout output. Runtime-only: snapshots omit this component and restore/fork
/// rebuilds it deterministically from `ui.Root`/`ui.Layout` and the hierarchy.
pub const Bounds = struct {
    rect: layout.Rect = .{},
    content_rect: layout.Rect = .{},
    clip: layout.Rect = .{},
    laid_out: bool = false,
    visible: bool = false,
};

const std = @import("std");

const testing = std.testing;

test "ui text is fixed-capacity plain data with bounded UTF-8 writes" {
    const ecs = @import("../ecs/component.zig");
    try testing.expect(comptime ecs.isPlainData(Text));
    try testing.expect(comptime ecs.isPlainData(Image));
    try testing.expect(comptime ecs.isPlainData(Style));
    try testing.expect(comptime ecs.isPlainData(Button));
    try testing.expect(comptime ecs.isPlainData(Toggle));
    try testing.expect(comptime ecs.isPlainData(Range));
    try testing.expect(comptime ecs.isPlainData(TextInput));
    try testing.expect(comptime ecs.isPlainData(Scroll));
    try testing.expect(comptime ecs.isPlainData(Splitter));
    try testing.expect(comptime ecs.isPlainData(Joystick));
    try testing.expect(comptime ecs.isPlainData(Root3D));
    var label: Text = .{};
    label.set("Hello HUD");
    try testing.expectEqualStrings("Hello HUD", label.asSlice());
    var long: [200]u8 = @splat('x');
    label.set(&long);
    try testing.expectEqual(text_capacity - 1, label.asSlice().len);
    try testing.expectEqual(@as(u8, 0), label.text[text_capacity - 1]);
}
