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

/// Marker component for the root of a screen-space UI tree. The payload exists because ECS
/// component registration rejects zero-sized types; `enabled` lets a root be ignored without
/// despawn/removing the component.
pub const Root = struct {
    enabled: bool = true,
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
    var label: Text = .{};
    label.set("Hello HUD");
    try testing.expectEqualStrings("Hello HUD", label.asSlice());
    var long: [200]u8 = @splat('x');
    label.set(&long);
    try testing.expectEqual(text_capacity - 1, label.asSlice().len);
    try testing.expectEqual(@as(u8, 0), label.text[text_capacity - 1]);
}
