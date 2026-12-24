//! ECS adapter for the pure UI layout engine.
//!
//! Builds a layout forest from `ui.Root` / `ui.Layout` entities using the ECS hierarchy's
//! ordered child slices, runs `ui.layout.compute`, and writes derived `ui.Bounds` components.
//! Bounds for hidden or removed UI nodes are removed so stale output can never paint.

const std = @import("std");
const layout = @import("layout.zig");
const components = @import("components.zig");
const text_mod = @import("text.zig");
const texture_mod = @import("texture.zig");
const ecs_world = @import("../ecs/world.zig");
const Entity = @import("../ecs/entity.zig").Entity;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const World = ecs_world.World;

pub const UpdateStats = struct {
    roots: usize = 0,
    nodes: usize = 0,
    updated: usize = 0,
    removed: usize = 0,
};

const Builder = struct {
    world: *const World,
    arena: Allocator,
    nodes: *ArrayList(layout.Node),
    entities: *ArrayList(Entity),
    entity_nodes: *std.AutoHashMapUnmanaged(u64, layout.NodeIndex),
    roots: *ArrayList(layout.NodeIndex),
    scroll: ?ScrollResolver = null,

    fn addNode(self: *Builder, entity: Entity, is_root: bool) !?layout.NodeIndex {
        if (self.entity_nodes.get(entity.toBits())) |existing| return existing;
        const node_layout = self.world.get(entity, components.Layout) orelse return null;
        const index: layout.NodeIndex = @intCast(self.nodes.items.len);
        try self.entity_nodes.put(self.arena, entity.toBits(), index);
        const scroll = if (self.scroll) |resolver|
            if (resolver.resolve) |callback| callback(resolver.context, entity) else .{ 0, 0 }
        else
            .{ 0, 0 };
        try self.nodes.append(self.arena, .{ .layout = node_layout.*, .scroll = scroll });
        try self.entities.append(self.arena, entity);
        if (is_root) try self.roots.append(self.arena, index);

        var children: ArrayList(layout.NodeIndex) = .empty;
        for (self.world.childrenOf(entity)) |child| {
            if (!self.world.has(child, components.Layout)) continue;
            if (try self.addNode(child, false)) |child_index| {
                try children.append(self.arena, child_index);
            }
        }
        self.nodes.items[index].children = children.items;
        return index;
    }
};

fn boundsEqual(a: components.Bounds, b: components.Bounds) bool {
    return a.laid_out == b.laid_out and
        a.visible == b.visible and
        a.rect.x == b.rect.x and a.rect.y == b.rect.y and
        a.rect.width == b.rect.width and a.rect.height == b.rect.height and
        a.content_rect.x == b.content_rect.x and a.content_rect.y == b.content_rect.y and
        a.content_rect.width == b.content_rect.width and a.content_rect.height == b.content_rect.height and
        a.clip.x == b.clip.x and a.clip.y == b.clip.y and
        a.clip.width == b.clip.width and a.clip.height == b.clip.height;
}

pub const ScrollResolver = struct {
    context: ?*const anyopaque = null,
    resolve: ?*const fn (?*const anyopaque, Entity) [2]f32 = null,
};

pub const Providers = struct {
    fonts: ?*text_mod.FontProvider = null,
    textures: ?*const texture_mod.TextureProvider = null,
    scroll: ?ScrollResolver = null,
};

const MeasureContext = struct {
    allocator: Allocator,
    world: *const World,
    entities: []const Entity,
    providers: Providers,
};

fn measureCallback(context: ?*anyopaque, node: layout.NodeIndex, constraints: layout.Constraints) layout.Size {
    const ctx: *const MeasureContext = @ptrCast(@alignCast(context orelse return .{}));
    const index: usize = @intCast(node);
    if (index >= ctx.entities.len) return .{};
    const entity = ctx.entities[index];

    if (ctx.world.get(entity, components.Text)) |label| {
        if (ctx.providers.fonts) |fonts| {
            const metrics = fonts.measure(
                ctx.allocator,
                label.asSlice(),
                label.font,
                label.pixel_size,
                label.line_height,
                label.wrap,
                label.overflow,
                constraints.max_width,
            ) catch return .{};
            return .{ .width = metrics.width, .height = metrics.height };
        }
        var fallback = text_mod.FontProvider{ .allocator = ctx.allocator };
        const metrics = fallback.measure(
            ctx.allocator,
            label.asSlice(),
            label.font,
            label.pixel_size,
            label.line_height,
            label.wrap,
            label.overflow,
            constraints.max_width,
        ) catch return .{};
        return .{ .width = metrics.width, .height = metrics.height };
    }

    if (ctx.world.get(entity, components.Image)) |image| {
        if (ctx.providers.textures) |textures| {
            if (textures.sizeOf(image.texture)) |size| {
                return .{ .width = @floatFromInt(size.width), .height = @floatFromInt(size.height) };
            }
        }
    }
    return .{};
}

/// Recompute all UI layout bounds for `world` at the logical `viewport` size.
/// Callers must have registered `ui.Root`, `ui.Layout`, `ui.Style`, and `ui.Bounds`.
pub fn update(allocator: Allocator, world: *World, viewport: layout.Size) !UpdateStats {
    return updateWithProviders(allocator, world, viewport, .{});
}

/// Layout variant with font/image measurement providers for `ui.Text` and `ui.Image` leaves.
pub fn updateWithProviders(
    allocator: Allocator,
    world: *World,
    viewport: layout.Size,
    providers: Providers,
) !UpdateStats {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var nodes: ArrayList(layout.Node) = .empty;
    var entities: ArrayList(Entity) = .empty;
    var roots: ArrayList(layout.NodeIndex) = .empty;
    var entity_nodes: std.AutoHashMapUnmanaged(u64, layout.NodeIndex) = .empty;
    var root_candidates: ArrayList(Entity) = .empty;

    var root_query = try world.query(.{ components.Root, components.Layout }, .{});
    while (root_query.next()) |item| {
        if (!item.values[0].enabled) continue;
        // A root nested inside another UI parent is part of that tree, not a separate root.
        if (world.parentOf(item.entity)) |parent| {
            if (world.has(parent, components.Layout)) continue;
        }
        try root_candidates.append(arena, item.entity);
    }
    std.mem.sort(Entity, root_candidates.items, {}, struct {
        fn lessThan(_: void, a: Entity, b: Entity) bool {
            return a.index < b.index;
        }
    }.lessThan);

    var builder = Builder{
        .world = world,
        .arena = arena,
        .nodes = &nodes,
        .entities = &entities,
        .entity_nodes = &entity_nodes,
        .roots = &roots,
        .scroll = providers.scroll,
    };
    for (root_candidates.items) |root_entity| {
        _ = try builder.addNode(root_entity, true);
    }

    var measure_context = MeasureContext{
        .allocator = arena,
        .world = world,
        .entities = entities.items,
        .providers = providers,
    };
    const results = try layout.compute(arena, .{
        .nodes = nodes.items,
        .roots = roots.items,
        .measure = .{
            .context = @ptrCast(&measure_context),
            .callback = measureCallback,
        },
    }, viewport);

    var stale: ArrayList(Entity) = .empty;
    var bounds_query = try world.query(.{components.Bounds}, .{});
    while (bounds_query.next()) |item| try stale.append(arena, item.entity);

    var stats = UpdateStats{ .roots = roots.items.len, .nodes = nodes.items.len };
    for (entities.items, 0..) |entity, index| {
        const result = results.nodes[index];
        if (result.laid_out) {
            const next = components.Bounds{
                .rect = result.rect,
                .content_rect = result.content_rect,
                .clip = result.clip,
                .laid_out = true,
                .visible = result.visible,
            };
            if (world.get(entity, components.Bounds)) |existing| {
                if (boundsEqual(existing.*, next)) continue;
            }
            try world.set(entity, next);
            stats.updated += 1;
        } else if (try world.remove(entity, components.Bounds)) {
            stats.removed += 1;
        }
    }

    // Entities that used to be UI nodes but are no longer reachable from an enabled root.
    for (stale.items) |entity| {
        if (entity_nodes.contains(entity.toBits())) continue;
        if (try world.remove(entity, components.Bounds)) stats.removed += 1;
    }

    return stats;
}

const testing = std.testing;

fn registerUiComponents(world: *World) !void {
    _ = try world.registerComponent(components.Root, "ui.Root");
    _ = try world.registerComponent(components.Layout, "ui.Layout");
    _ = try world.registerComponent(components.Style, "ui.Style");
    _ = try world.registerComponent(components.Text, "ui.Text");
    _ = try world.registerComponent(components.Image, "ui.Image");
    _ = try world.registerRuntimeComponent(components.Bounds, "ui.Bounds");
}

test "ui world: builds anchored HUD tree in child order and reflows with viewport" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);

    const root = try world.spawn();
    const badge = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{
        .width = .{ .percent = 100 },
        .height = .{ .percent = 100 },
        .flex_direction = .column,
    });
    try world.set(badge, components.Layout{
        .position = .absolute,
        .width = .{ .px = 100 },
        .height = .{ .px = 50 },
        .anchor = .{ 1, 1 },
        .offset = .{ -10, -10 },
    });
    try world.setParent(badge, root);

    var stats = try update(testing.allocator, &world, .{ .width = 400, .height = 300 });
    try testing.expectEqual(@as(usize, 1), stats.roots);
    try testing.expectEqual(@as(usize, 2), stats.nodes);
    try testing.expectEqual(@as(usize, 2), stats.updated);
    const small = world.get(badge, components.Bounds).?;
    try testing.expect(small.laid_out and small.visible);
    try testing.expectEqual(@as(f32, 290), small.rect.x);
    try testing.expectEqual(@as(f32, 240), small.rect.y);
    try testing.expectEqual(@as(f32, 100), small.rect.width);
    try testing.expectEqual(@as(f32, 50), small.rect.height);

    // Unchanged inputs leave derived bounds untouched (no churn).
    stats = try update(testing.allocator, &world, .{ .width = 400, .height = 300 });
    try testing.expectEqual(@as(usize, 0), stats.updated);
    try testing.expectEqual(@as(usize, 0), stats.removed);

    stats = try update(testing.allocator, &world, .{ .width = 800, .height = 600 });
    try testing.expectEqual(@as(usize, 2), stats.updated);
    const large = world.get(badge, components.Bounds).?;
    try testing.expectEqual(@as(f32, 690), large.rect.x);
    try testing.expectEqual(@as(f32, 540), large.rect.y);
}

test "ui world: sibling order follows hierarchy child list and preserves order on detach" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);

    const root = try world.spawn();
    const a = try world.spawn();
    const b = try world.spawn();
    const c = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{
        .width = .{ .px = 300 },
        .height = .{ .px = 100 },
    });
    inline for (.{ a, b, c }) |child| {
        try world.set(child, components.Layout{
            .width = .{ .px = 50 },
            .height = .{ .px = 20 },
        });
        try world.setParent(child, root);
    }

    _ = try update(testing.allocator, &world, .{ .width = 300, .height = 100 });
    try testing.expectEqual(@as(f32, 0), world.get(a, components.Bounds).?.rect.x);
    try testing.expectEqual(@as(f32, 50), world.get(b, components.Bounds).?.rect.x);
    try testing.expectEqual(@as(f32, 100), world.get(c, components.Bounds).?.rect.x);

    try world.clearParent(b);
    _ = try update(testing.allocator, &world, .{ .width = 300, .height = 100 });
    try testing.expectEqual(@as(f32, 0), world.get(a, components.Bounds).?.rect.x);
    try testing.expectEqual(@as(f32, 50), world.get(c, components.Bounds).?.rect.x);
    try testing.expect(world.get(b, components.Bounds) == null);
}

test "ui world: disabled root, hidden node, and removed node clear stale bounds" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);

    const root = try world.spawn();
    const container = try world.spawn();
    const child = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{
        .width = .{ .percent = 100 },
        .height = .{ .percent = 100 },
        .overflow = .hidden,
    });
    try world.set(container, components.Layout{
        .position = .absolute,
        .left = .{ .px = 20 },
        .top = .{ .px = 20 },
        .width = .{ .px = 100 },
        .height = .{ .px = 80 },
        .overflow = .hidden,
    });
    try world.set(child, components.Layout{
        .position = .absolute,
        .left = .{ .px = 50 },
        .top = .{ .px = 50 },
        .width = .{ .px = 100 },
        .height = .{ .px = 100 },
    });
    try world.setParent(container, root);
    try world.setParent(child, container);

    _ = try update(testing.allocator, &world, .{ .width = 200, .height = 150 });
    const clipped = world.get(child, components.Bounds).?;
    try testing.expectEqual(@as(f32, 20), clipped.clip.x);
    try testing.expectEqual(@as(f32, 20), clipped.clip.y);
    try testing.expectEqual(@as(f32, 100), clipped.clip.width);
    try testing.expectEqual(@as(f32, 80), clipped.clip.height);

    // Hiding a node removes its bounds and descendants' bounds.
    var hidden_layout = world.get(container, components.Layout).?.*;
    hidden_layout.visible = false;
    try world.set(container, hidden_layout);
    var stats = try update(testing.allocator, &world, .{ .width = 200, .height = 150 });
    try testing.expectEqual(@as(usize, 2), stats.removed);
    try testing.expect(world.get(container, components.Bounds) == null);
    try testing.expect(world.get(child, components.Bounds) == null);

    // Restoring visibility rebuilds bounds.
    hidden_layout.visible = true;
    try world.set(container, hidden_layout);
    _ = try update(testing.allocator, &world, .{ .width = 200, .height = 150 });
    try testing.expect(world.get(child, components.Bounds) != null);

    // Disabling the root retires the whole tree.
    try world.set(root, components.Root{ .enabled = false });
    stats = try update(testing.allocator, &world, .{ .width = 200, .height = 150 });
    try testing.expectEqual(@as(usize, 3), stats.removed);
    try testing.expect(world.get(root, components.Bounds) == null);
    try testing.expect(world.get(container, components.Bounds) == null);
    try testing.expect(world.get(child, components.Bounds) == null);
}

test "ui bounds are runtime-only snapshot state and rebuild deterministically" {
    const snapshot = @import("../ecs/snapshot.zig");
    var source = World.init(testing.allocator);
    defer source.deinit();
    try registerUiComponents(&source);

    const root = try source.spawn();
    const badge = try source.spawn();
    try source.set(root, components.Root{});
    try source.set(root, components.Layout{
        .width = .{ .percent = 100 },
        .height = .{ .percent = 100 },
    });
    try source.set(badge, components.Layout{
        .position = .absolute,
        .width = .{ .px = 80 },
        .height = .{ .px = 40 },
        .anchor = .{ 1, 1 },
        .offset = .{ -6, -8 },
    });
    try source.set(badge, components.Style{ .background = .{ .r = 0.2, .g = 0.4, .b = 0.8, .a = 1 } });
    try source.setParent(badge, root);
    _ = try update(testing.allocator, &source, .{ .width = 320, .height = 180 });

    const bytes = try snapshot.encode(testing.allocator, &source);
    defer testing.allocator.free(bytes);

    var restored = World.init(testing.allocator);
    defer restored.deinit();
    try registerUiComponents(&restored);
    try snapshot.decode(testing.allocator, &restored, bytes);
    try testing.expect(restored.get(root, components.Root) != null);
    try testing.expect(restored.get(badge, components.Layout) != null);
    try testing.expect(restored.get(badge, components.Style) != null);
    try testing.expect(restored.get(root, components.Bounds) == null);
    try testing.expect(restored.get(badge, components.Bounds) == null);

    const stats = try update(testing.allocator, &restored, .{ .width = 320, .height = 180 });
    try testing.expectEqual(@as(usize, 2), stats.updated);
    const before = source.get(badge, components.Bounds).?;
    const after = restored.get(badge, components.Bounds).?;
    try testing.expectEqual(before.rect, after.rect);
    try testing.expectEqual(before.content_rect, after.content_rect);
    try testing.expectEqual(before.clip, after.clip);
    try testing.expectEqual(@as(f32, 234), after.rect.x);
    try testing.expectEqual(@as(f32, 132), after.rect.y);
}
