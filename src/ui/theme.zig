//! Built-in UI theme roles and state colors.
//!
//! Themes are plain data presets; there is no stylesheet or selector cascade. Widgets use
//! these roles when a node has no explicit `ui.Style`, and interactive states blend/select
//! state colors deterministically so headless draw-list tests can assert them.

const types = @import("../render/types.zig");

pub const Color = types.Color;

fn rgb(hex: u32, alpha: f32) Color {
    return .{
        .r = @as(f32, @floatFromInt((hex >> 16) & 0xFF)) / 255.0,
        .g = @as(f32, @floatFromInt((hex >> 8) & 0xFF)) / 255.0,
        .b = @as(f32, @floatFromInt(hex & 0xFF)) / 255.0,
        .a = alpha,
    };
}

pub fn mix(a: Color, b: Color, t: f32) Color {
    const amount = @max(@min(t, 1.0), 0.0);
    return .{
        .r = a.r + (b.r - a.r) * amount,
        .g = a.g + (b.g - a.g) * amount,
        .b = a.b + (b.b - a.b) * amount,
        .a = a.a + (b.a - a.a) * amount,
    };
}

pub fn withAlpha(color: Color, alpha: f32) Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = alpha };
}

pub const Theme = struct {
    surface: Color,
    border: Color,
    text: Color,
    muted_text: Color,
    accent: Color,
    accent_hover: Color,
    accent_active: Color,
    control: Color,
    control_hover: Color,
    control_active: Color,
    control_disabled: Color,
    control_border: Color,
    input_background: Color,
    input_border: Color,
    focus_ring: Color,
    selection: Color,
    caret: Color,
    range_track: Color,
    range_fill: Color,
    range_knob: Color,
    scroll_track: Color,
    scroll_thumb: Color,
    splitter: Color,
    splitter_hover: Color,
    radius: f32 = 6,
    radius_small: f32 = 4,
    border_width: f32 = 1,
};

/// Default dark theme shared by the game HUD and future editor chrome. The colors are close
/// to the current editor palette so the migration does not introduce a visual jump.
pub const default: Theme = .{
    .surface = rgb(0x121C2B, 0.94),
    .border = rgb(0x4B6386, 1.0),
    .text = rgb(0xF1F5FB, 1.0),
    .muted_text = rgb(0x9BAEC8, 1.0),
    .accent = rgb(0x3768A8, 1.0),
    .accent_hover = rgb(0x4A7EC4, 1.0),
    .accent_active = rgb(0x2A5288, 1.0),
    .control = rgb(0x1B2940, 1.0),
    .control_hover = rgb(0x263A59, 1.0),
    .control_active = rgb(0x141F31, 1.0),
    .control_disabled = rgb(0x182231, 0.55),
    .control_border = rgb(0x3C5272, 1.0),
    .input_background = rgb(0x0E1622, 1.0),
    .input_border = rgb(0x3B5070, 1.0),
    .focus_ring = rgb(0x7EB7FF, 1.0),
    .selection = rgb(0x3F73B8, 0.65),
    .caret = rgb(0xEAF2FF, 1.0),
    .range_track = rgb(0x22314A, 1.0),
    .range_fill = rgb(0x4D8CE0, 1.0),
    .range_knob = rgb(0xEAF2FF, 1.0),
    .scroll_track = rgb(0x0E1622, 0.55),
    .scroll_thumb = rgb(0x4B6386, 0.85),
    .splitter = rgb(0x263A59, 1.0),
    .splitter_hover = rgb(0x4D8CE0, 1.0),
};

const testing = @import("std").testing;

test "ui theme colors blend and preserve alpha" {
    const a = rgb(0x000000, 1.0);
    const b = rgb(0xFFFFFF, 1.0);
    const mid = mix(a, b, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), mid.r, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), mid.g, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), mid.b, 0.001);
    try testing.expectEqual(@as(f32, 0.25), withAlpha(b, 0.25).a);
    try testing.expect(default.accent.a > 0 and default.focus_ring.a > 0);
}
