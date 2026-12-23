//! Retained-mode HUD renderer for `ui.Bounds` + `ui.Style` components.
//!
//! The first slice draws solid background rectangles in hierarchy pre-order. Logical layout
//! pixels are converted to physical pixels at this render boundary and CPU-clipped to both
//! the node's layout clip and the viewport region. No backend scissor state is required.

const std = @import("std");
const layout = @import("layout.zig");
const components = @import("components.zig");
const ecs_world = @import("../ecs/world.zig");
const Entity = @import("../ecs/entity.zig").Entity;
const rhi = @import("../render/rhi.zig");
const math = @import("../render/math.zig");
const types = @import("../render/types.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const World = ecs_world.World;
const Vertex = types.Vertex;

pub const Viewport = struct {
    /// Physical-pixel top-left origin and size of the game viewport inside the frame.
    x: i32 = 0,
    y: i32 = 0,
    width: i32,
    height: i32,
    /// Physical-pixel frame size used for overlay projection and GL viewport reset.
    frame_width: i32,
    frame_height: i32,
    /// Physical pixels per logical UI pixel.
    dp_ratio: f32 = 1,
};

fn appendQuad(out: *ArrayList(Vertex), allocator: Allocator, x0: f32, y0: f32, x1: f32, y1: f32, color: types.Color) !void {
    const corners = [4][2]f32{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } };
    const order = [6]usize{ 0, 1, 2, 0, 2, 3 };
    for (order) |index| {
        try out.append(allocator, .{
            .position = .{ corners[index][0], corners[index][1], 0 },
            .normal = .{ 0, 0, 1 },
            .uv = .{ 0.5, 0.5 },
            .color = color,
        });
    }
}

fn emitNode(allocator: Allocator, world: *const World, entity: Entity, viewport: Viewport, out: *ArrayList(Vertex)) !void {
    const bounds = world.get(entity, components.Bounds) orelse return;
    if (!bounds.laid_out or !bounds.visible) return;

    const raw_scale = viewport.dp_ratio;
    const scale = if (std.math.isFinite(raw_scale) and raw_scale > 0) raw_scale else 1.0;
    const vx: f32 = @floatFromInt(viewport.x);
    const vy: f32 = @floatFromInt(viewport.y);
    const vw: f32 = @floatFromInt(@max(viewport.width, 0));
    const vh: f32 = @floatFromInt(@max(viewport.height, 0));

    if (world.get(entity, components.Style)) |style| {
        const color = style.background;
        if (color.a > 0.0001) {
            const clip_x0 = @max(vx, vx + bounds.clip.x * scale);
            const clip_y0 = @max(vy, vy + bounds.clip.y * scale);
            const clip_x1 = @min(vx + vw, vx + (bounds.clip.x + bounds.clip.width) * scale);
            const clip_y1 = @min(vy + vh, vy + (bounds.clip.y + bounds.clip.height) * scale);
            const x0 = @max(clip_x0, vx + bounds.rect.x * scale);
            const y0 = @max(clip_y0, vy + bounds.rect.y * scale);
            const x1 = @min(clip_x1, vx + (bounds.rect.x + bounds.rect.width) * scale);
            const y1 = @min(clip_y1, vy + (bounds.rect.y + bounds.rect.height) * scale);
            if (x1 > x0 and y1 > y0) {
                try appendQuad(out, allocator, x0, y0, x1, y1, color);
            }
        }
    }

    for (world.childrenOf(entity)) |child| {
        if (!world.has(child, components.Layout)) continue;
        try emitNode(allocator, world, child, viewport, out);
    }
}

/// Append clipped solid-background quads for all laid-out UI nodes, back-to-front.
pub fn buildVertices(allocator: Allocator, world: *const World, viewport: Viewport, out: *ArrayList(Vertex)) !void {
    var roots: ArrayList(Entity) = .empty;
    defer roots.deinit(allocator);

    var root_query = try world.query(.{ components.Root, components.Layout }, .{});
    while (root_query.next()) |item| {
        if (!item.values[0].enabled) continue;
        if (world.parentOf(item.entity)) |parent| {
            if (world.has(parent, components.Layout)) continue;
        }
        try roots.append(allocator, item.entity);
    }
    std.mem.sort(Entity, roots.items, {}, struct {
        fn lessThan(_: void, a: Entity, b: Entity) bool {
            return a.index < b.index;
        }
    }.lessThan);

    for (roots.items) |root| {
        try emitNode(allocator, world, root, viewport, out);
    }
}

/// Build and submit the HUD overlay batch through the shared RHI.
pub fn draw(allocator: Allocator, renderer: *rhi.Renderer, world: *const World, viewport: Viewport) !void {
    var vertices: ArrayList(Vertex) = .empty;
    defer vertices.deinit(allocator);
    try buildVertices(allocator, world, viewport, &vertices);
    if (vertices.items.len == 0) return;

    renderer.beginOverlay(viewport.frame_width, viewport.frame_height);
    const projection = math.ortho(
        0,
        @floatFromInt(@max(viewport.frame_width, 1)),
        @floatFromInt(@max(viewport.frame_height, 1)),
        0,
        -1,
        1,
    );
    renderer.drawBatch(vertices.items, renderer.solidTexture(), projection, false);
}

const testing = std.testing;

fn registerUiComponents(world: *World) !void {
    _ = try world.registerComponent(components.Root, "ui.Root");
    _ = try world.registerComponent(components.Layout, "ui.Layout");
    _ = try world.registerComponent(components.Style, "ui.Style");
    _ = try world.registerRuntimeComponent(components.Bounds, "ui.Bounds");
}

test "ui renderer: anchored HUD quad converts DPR and clips to hidden-overflow container" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);

    const root = try world.spawn();
    const panel = try world.spawn();
    const badge = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{
        .width = .{ .percent = 100 },
        .height = .{ .percent = 100 },
    });
    try world.set(panel, components.Layout{
        .position = .absolute,
        .left = .{ .px = 10 },
        .top = .{ .px = 10 },
        .width = .{ .px = 100 },
        .height = .{ .px = 50 },
        .overflow = .hidden,
    });
    try world.set(panel, components.Style{ .background = .{ .r = 1, .g = 0, .b = 0, .a = 1 } });
    try world.set(badge, components.Layout{
        .position = .absolute,
        .left = .{ .px = 80 },
        .top = .{ .px = 30 },
        .width = .{ .px = 60 },
        .height = .{ .px = 40 },
    });
    try world.set(badge, components.Style{ .background = .{ .r = 0, .g = 1, .b = 0, .a = 1 } });
    try world.setParent(panel, root);
    try world.setParent(badge, panel);

    // Run the ECS layout adapter through public module import to avoid duplicating its work.
    const ui_world = @import("world.zig");
    _ = try ui_world.update(testing.allocator, &world, .{ .width = 200, .height = 100 });

    var vertices: ArrayList(Vertex) = .empty;
    defer vertices.deinit(testing.allocator);
    const viewport = Viewport{
        .x = 20,
        .y = 30,
        .width = 400,
        .height = 200,
        .frame_width = 800,
        .frame_height = 600,
        .dp_ratio = 2,
    };
    try buildVertices(testing.allocator, &world, viewport, &vertices);

    // Two solid quads = 12 vertices: panel then clipped badge.
    try testing.expectEqual(@as(usize, 12), vertices.items.len);

    // Panel: physical rect (40, 50) to (240, 150) relative to viewport offset (20, 30).
    const panel_v = vertices.items[0];
    try testing.expectApproxEqAbs(@as(f32, 40), panel_v.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 50), panel_v.position[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1), panel_v.color.r, 0.001);

    // Badge logical rect (90, 40, 60, 40) is clipped by panel to logical (90, 40)-(110, 60)
    // => physical (200, 110)-(240, 150).
    const badge_v = vertices.items[6];
    var min_x: f32 = std.math.inf(f32);
    var min_y: f32 = std.math.inf(f32);
    var max_x: f32 = -std.math.inf(f32);
    var max_y: f32 = -std.math.inf(f32);
    for (vertices.items[6..12]) |vertex| {
        min_x = @min(min_x, vertex.position[0]);
        min_y = @min(min_y, vertex.position[1]);
        max_x = @max(max_x, vertex.position[0]);
        max_y = @max(max_y, vertex.position[1]);
    }
    try testing.expectApproxEqAbs(@as(f32, 200), min_x, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 110), min_y, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 240), max_x, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 150), max_y, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1), badge_v.color.g, 0.001);
}
