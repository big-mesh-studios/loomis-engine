//! Plain-data ECS components for the shared UI system.
//!
//! `ui.Layout` describes layout input for an entity, `ui.Style` holds paint parameters, and
//! `ui.Root` marks an entity whose subtree is anchored to the screen viewport. `ui.Bounds`
//! is derived runtime output produced by the layout adapter and is never snapshotted.

const layout = @import("layout.zig");
const types = @import("../render/types.zig");

/// Marker component for the root of a screen-space UI tree. The payload exists because ECS
/// component registration rejects zero-sized types; `enabled` lets a root be ignored without
/// despawn/removing the component.
pub const Root = struct {
    enabled: bool = true,
};

/// Layout input for a UI node.
pub const Layout = layout.Layout;

/// Paint style for a UI node. Transparent by default so untinted layout containers do not
/// draw.
pub const Style = struct {
    background: types.Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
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
