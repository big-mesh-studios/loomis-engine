//! World-space UI: lays out `ui.Root3D` subtrees against their own pixel canvases, renders
//! each subtree into an offscreen texture, and exposes the finished textures for the 3D
//! scene pass. Layout output is written to runtime-only `ui.Bounds3D` components so the
//! screen-space HUD layout pass and any number of 3D roots never share or clobber bounds.

const std = @import("std");
const layout = @import("layout.zig");
const components = @import("components.zig");
const text_mod = @import("text.zig");
const texture_mod = @import("texture.zig");
const renderer_mod = @import("renderer.zig");
const ecs_world = @import("../ecs/world.zig");
const Entity = @import("../ecs/entity.zig").Entity;
const rhi = @import("../render/rhi.zig");
const types = @import("../render/types.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const World = ecs_world.World;

pub const max_target_dimension: u32 = 4096;

pub const TargetSize = struct {
    width: u32 = 0,
    height: u32 = 0,
    /// Uniform scale applied when the desired resolution exceeded the texture limit.
    scale: f32 = 1,
};

/// Resolve the target texture dimensions for a 3D UI root. Invalid or non-positive physical
/// dimensions disable the target. Oversized resolutions shrink uniformly so aspect is kept.
pub fn targetSize(root: components.Root3D, max_texture_size: u32) TargetSize {
    const width = root.width;
    const height = root.height;
    const ppu = root.pixels_per_unit;
    if (!std.math.isFinite(width) or !std.math.isFinite(height) or !std.math.isFinite(ppu)) return .{};
    if (width <= 0 or height <= 0 or ppu <= 0) return .{};
    const desired_w = width * ppu;
    const desired_h = height * ppu;
    if (!std.math.isFinite(desired_w) or !std.math.isFinite(desired_h)) return .{};
    const limit: f32 = @floatFromInt(@max(@min(max_texture_size, max_target_dimension), 1));
    const longest = @max(desired_w, desired_h);
    const scale: f32 = if (longest > limit) limit / longest else 1;
    const pixel_w = @max(@as(f32, 1), @min(@ceil(desired_w * scale), limit));
    const pixel_h = @max(@as(f32, 1), @min(@ceil(desired_h * scale), limit));
    return .{
        .width = @intFromFloat(pixel_w),
        .height = @intFromFloat(pixel_h),
        .scale = scale,
    };
}

pub const Providers = struct {
    fonts: ?*text_mod.FontProvider = null,
    textures: ?*texture_mod.TextureProvider = null,
};

const Builder = struct {
    world: *const World,
    arena: Allocator,
    nodes: *ArrayList(layout.Node),
    entities: *ArrayList(?Entity),
    entity_nodes: *std.AutoHashMapUnmanaged(u64, layout.NodeIndex),

    fn addNode(self: *Builder, entity: Entity) !?layout.NodeIndex {
        if (self.entity_nodes.get(entity.toBits())) |existing| return existing;
        if (self.world.has(entity, components.Root) or self.world.has(entity, components.Root3D)) return null;
        const node_layout = self.world.get(entity, components.Layout) orelse return null;
        const index: layout.NodeIndex = @intCast(self.nodes.items.len);
        try self.entity_nodes.put(self.arena, entity.toBits(), index);
        try self.nodes.append(self.arena, .{ .layout = node_layout.* });
        try self.entities.append(self.arena, entity);

        var children: ArrayList(layout.NodeIndex) = .empty;
        for (self.world.childrenOf(entity)) |child| {
            if (try self.addNode(child)) |child_index| try children.append(self.arena, child_index);
        }
        self.nodes.items[index].children = children.items;
        return index;
    }
};

const MeasureContext = struct {
    allocator: Allocator,
    world: *const World,
    entities: []const ?Entity,
    providers: Providers,
};

fn measureCallback(context: ?*anyopaque, node: layout.NodeIndex, constraints: layout.Constraints) layout.Size {
    const ctx: *const MeasureContext = @ptrCast(@alignCast(context orelse return .{}));
    const index: usize = @intCast(node);
    if (index >= ctx.entities.len) return .{};
    const entity = ctx.entities[index] orelse return .{};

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

fn boundsEqual(a: components.Bounds3D, b: components.Bounds3D) bool {
    return a.laid_out == b.laid_out and
        a.visible == b.visible and
        a.rect.x == b.rect.x and a.rect.y == b.rect.y and
        a.rect.width == b.rect.width and a.rect.height == b.rect.height and
        a.content_rect.x == b.content_rect.x and a.content_rect.y == b.content_rect.y and
        a.content_rect.width == b.content_rect.width and a.content_rect.height == b.content_rect.height and
        a.clip.x == b.clip.x and a.clip.y == b.clip.y and
        a.clip.width == b.clip.width and a.clip.height == b.clip.height;
}

pub const LayoutStats = struct {
    nodes: usize = 0,
    updated: usize = 0,
};

/// Lay out the UI children of one `ui.Root3D` against a target-local pixel canvas and write
/// their runtime bounds. The root itself is a synthetic full-canvas column container.
pub fn updateLayout(
    allocator: Allocator,
    world: *World,
    root_entity: Entity,
    canvas: layout.Size,
    providers: Providers,
) !LayoutStats {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var nodes: ArrayList(layout.Node) = .empty;
    var entities: ArrayList(?Entity) = .empty;
    var entity_nodes: std.AutoHashMapUnmanaged(u64, layout.NodeIndex) = .empty;

    var root_children: ArrayList(layout.NodeIndex) = .empty;
    try nodes.append(arena, .{
        .layout = .{
            .width = .{ .px = canvas.width },
            .height = .{ .px = canvas.height },
            .flex_direction = .column,
            .align_items = .stretch,
            .overflow = .hidden,
        },
    });
    try entities.append(arena, null);

    var builder = Builder{
        .world = world,
        .arena = arena,
        .nodes = &nodes,
        .entities = &entities,
        .entity_nodes = &entity_nodes,
    };
    for (world.childrenOf(root_entity)) |child| {
        if (try builder.addNode(child)) |child_index| try root_children.append(arena, child_index);
    }
    nodes.items[0].children = root_children.items;

    var ctx = MeasureContext{
        .allocator = arena,
        .world = world,
        .entities = entities.items,
        .providers = providers,
    };
    const results = try layout.compute(arena, .{
        .nodes = nodes.items,
        .roots = &.{0},
        .measure = .{
            .context = @ptrCast(&ctx),
            .callback = measureCallback,
        },
    }, canvas);

    var stats = LayoutStats{ .nodes = nodes.items.len - 1 };
    for (entities.items, 0..) |maybe_entity, index| {
        const entity = maybe_entity orelse continue;
        const result = results.nodes[index];
        if (!result.laid_out) continue;
        const next = components.Bounds3D{
            .rect = result.rect,
            .content_rect = result.content_rect,
            .clip = result.clip,
            .laid_out = true,
            .visible = result.visible,
        };
        if (world.get(entity, components.Bounds3D)) |existing| {
            if (boundsEqual(existing.*, next)) continue;
        }
        try world.set(entity, next);
        stats.updated += 1;
    }
    return stats;
}

const Target = struct {
    root: Entity = Entity.null_entity,
    gpu: rhi.RenderTarget = .{},
    width: f32 = 0,
    height: f32 = 0,
    seen_frame: u64 = 0,
};

/// Owns the offscreen textures for all `ui.Root3D` entities in one runtime world.
pub const Manager = struct {
    allocator: Allocator,
    targets: ArrayList(Target) = .empty,
    surfaces: ArrayList(types.UiSurface) = .empty,
    frame: u64 = 0,

    pub fn init(allocator: Allocator) Manager {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Manager, renderer: *rhi.Renderer) void {
        for (self.targets.items) |*target| renderer.deleteRenderTarget(&target.gpu);
        self.targets.deinit(self.allocator);
        self.surfaces.deinit(self.allocator);
        self.* = undefined;
    }

    /// Release all GPU targets while keeping the manager usable, e.g. when switching worlds.
    pub fn clear(self: *Manager, renderer: *rhi.Renderer) void {
        for (self.targets.items) |*target| renderer.deleteRenderTarget(&target.gpu);
        self.targets.clearRetainingCapacity();
        self.surfaces.clearRetainingCapacity();
    }

    pub fn surfaceSlice(self: *const Manager) []const types.UiSurface {
        return self.surfaces.items;
    }

    fn findTarget(self: *Manager, root: Entity) ?usize {
        for (self.targets.items, 0..) |target, index| {
            if (target.root.toBits() == root.toBits()) return index;
        }
        return null;
    }

    fn removeTarget(self: *Manager, renderer: *rhi.Renderer, index: usize) void {
        var target = self.targets.swapRemove(index);
        renderer.deleteRenderTarget(&target.gpu);
    }

    /// Lay out and redraw every enabled 3D UI root. Must run before the scene pass so the
    /// resulting textures are ready to sample; the main framebuffer is left bound on return.
    pub fn prepare(
        self: *Manager,
        renderer: *rhi.Renderer,
        allocator: Allocator,
        world: *World,
        providers: Providers,
    ) !void {
        self.frame +%= 1;
        self.surfaces.clearRetainingCapacity();

        var roots: ArrayList(Entity) = .empty;
        defer roots.deinit(allocator);
        var query = try world.query(.{components.Root3D}, .{});
        while (query.next()) |item| {
            if (!item.values[0].enabled) continue;
            try roots.append(allocator, item.entity);
        }
        std.mem.sort(Entity, roots.items, {}, struct {
            fn lessThan(_: void, a: Entity, b: Entity) bool {
                return a.index < b.index;
            }
        }.lessThan);

        const max_texture: u32 = @intCast(@max(renderer.backend.max_texture_size, 1));
        for (roots.items) |root_entity| {
            const root = world.get(root_entity, components.Root3D).?;
            const size = targetSize(root.*, max_texture);
            if (size.width == 0 or size.height == 0) continue;

            var target_index = self.findTarget(root_entity);
            if (target_index) |index| {
                const existing = &self.targets.items[index];
                if (existing.gpu.width != size.width or existing.gpu.height != size.height) {
                    renderer.deleteRenderTarget(&existing.gpu);
                    existing.gpu = renderer.createRenderTarget(size.width, size.height) catch {
                        _ = self.targets.swapRemove(index);
                        continue;
                    };
                }
                existing.seen_frame = self.frame;
                existing.width = root.width;
                existing.height = root.height;
            } else {
                const gpu = renderer.createRenderTarget(size.width, size.height) catch continue;
                try self.targets.append(self.allocator, .{
                    .root = root_entity,
                    .gpu = gpu,
                    .width = root.width,
                    .height = root.height,
                    .seen_frame = self.frame,
                });
                target_index = self.targets.items.len - 1;
            }

            const canvas = layout.Size{
                .width = @floatFromInt(size.width),
                .height = @floatFromInt(size.height),
            };
            _ = try updateLayout(allocator, world, root_entity, canvas, providers);

            var list = try renderer_mod.buildSpatialDrawList(allocator, world, root_entity, .{
                .dp_ratio = 1,
                .fonts = providers.fonts,
                .textures = providers.textures,
            });
            defer list.deinit();

            const target = &self.targets.items[target_index.?];
            renderer.beginRenderTarget(target.gpu);
            const viewport = renderer_mod.Viewport{
                .x = 0,
                .y = 0,
                .width = @intCast(target.gpu.width),
                .height = @intCast(target.gpu.height),
                .frame_width = @intCast(target.gpu.width),
                .frame_height = @intCast(target.gpu.height),
                .dp_ratio = 1,
            };
            renderer_mod.drawList(allocator, renderer, &list, viewport, providers.fonts, providers.textures, .premultiplied_source) catch |err| {
                renderer.endRenderTarget(target.gpu);
                return err;
            };
            renderer.endRenderTarget(target.gpu);

            try self.surfaces.append(self.allocator, .{
                .entity = root_entity,
                .texture = target.gpu.texture,
                .width = root.width,
                .height = root.height,
            });
        }

        var index: usize = 0;
        while (index < self.targets.items.len) {
            if (self.targets.items[index].seen_frame == self.frame) {
                index += 1;
            } else {
                self.removeTarget(renderer, index);
            }
        }
    }
};

const testing = std.testing;

fn registerComponents(world: *World) !void {
    _ = try world.registerComponent(components.Root, "ui.Root");
    _ = try world.registerComponent(components.Root3D, "ui.Root3D");
    _ = try world.registerComponent(components.Layout, "ui.Layout");
    _ = try world.registerComponent(components.Style, "ui.Style");
    _ = try world.registerComponent(components.Text, "ui.Text");
    _ = try world.registerComponent(components.Bounds, "ui.Bounds");
    _ = try world.registerRuntimeComponent(components.Bounds3D, "ui.Bounds3D");
}

test "ui spatial: target size scales uniformly and rejects invalid dimensions" {
    const normal = targetSize(.{ .width = 1.2, .height = 0.6, .pixels_per_unit = 500 }, 4096);
    try testing.expectEqual(@as(u32, 600), normal.width);
    try testing.expectEqual(@as(u32, 300), normal.height);
    try testing.expectEqual(@as(f32, 1), normal.scale);

    const clamped = targetSize(.{ .width = 4, .height = 2, .pixels_per_unit = 1000 }, 1024);
    try testing.expectEqual(@as(u32, 1024), clamped.width);
    try testing.expectEqual(@as(u32, 512), clamped.height);
    try testing.expect(clamped.scale < 1);

    try testing.expectEqual(@as(u32, 0), targetSize(.{ .width = 0, .height = 1 }, 4096).width);
    try testing.expectEqual(@as(u32, 0), targetSize(.{ .width = 1, .height = -1 }, 4096).height);
    try testing.expectEqual(@as(u32, 0), targetSize(.{ .width = 1, .height = 1, .pixels_per_unit = std.math.inf(f32) }, 4096).width);
}

test "ui spatial: lays out child tree against its own canvas and clips to the target" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerComponents(&world);

    const root = try world.spawn();
    const panel = try world.spawn();
    const label = try world.spawn();
    try world.set(root, components.Root3D{ .width = 1, .height = 0.5, .pixels_per_unit = 400 });
    try world.set(panel, components.Layout{
        .width = .{ .percent = 100 },
        .height = .{ .px = 120 },
        .flex_direction = .column,
        .padding = .{ .left = .{ .px = 10 }, .top = .{ .px = 8 } },
        .overflow = .hidden,
    });
    try world.set(label, components.Layout{ .width = .{ .px = 300 }, .height = .{ .px = 30 } });
    try world.setParent(panel, root);
    try world.setParent(label, panel);

    const canvas = layout.Size{ .width = 400, .height = 200 };
    _ = try updateLayout(testing.allocator, &world, root, canvas, .{});
    try testing.expect(!world.has(root, components.Bounds3D));
    const panel_bounds = world.get(panel, components.Bounds3D).?;
    const label_bounds = world.get(label, components.Bounds3D).?;
    try testing.expectEqual(@as(f32, 0), panel_bounds.rect.x);
    try testing.expectEqual(@as(f32, 400), panel_bounds.rect.width);
    try testing.expectEqual(@as(f32, 120), panel_bounds.rect.height);
    try testing.expectEqual(@as(f32, 10), label_bounds.rect.x);
    try testing.expectEqual(@as(f32, 8), label_bounds.rect.y);
    try testing.expectEqual(@as(f32, 120), label_bounds.clip.height);
    try testing.expect(!world.has(panel, components.Bounds));

    // A second root uses the same child component vocabulary without affecting the first.
    const other = try world.spawn();
    const other_panel = try world.spawn();
    try world.set(other, components.Root3D{ .width = 0.5, .height = 0.5, .pixels_per_unit = 100 });
    try world.set(other_panel, components.Layout{
        .width = .{ .percent = 50 },
        .height = .{ .percent = 100 },
    });
    try world.setParent(other_panel, other);
    _ = try updateLayout(testing.allocator, &world, other, .{ .width = 50, .height = 50 }, .{});
    try testing.expectEqual(@as(f32, 400), world.get(panel, components.Bounds3D).?.rect.width);
    try testing.expectEqual(@as(f32, 25), world.get(other_panel, components.Bounds3D).?.rect.width);

    // Spatial draw-list extraction reads target-local bounds without involving screen HUD roots.
    try world.set(panel, components.Style{ .background = .{ .r = 0.2, .g = 0.3, .b = 0.4, .a = 1 } });
    var draw_list = try renderer_mod.buildSpatialDrawList(testing.allocator, &world, root, .{});
    defer draw_list.deinit();
    try testing.expectEqual(@as(usize, 1), draw_list.shapeCount());
    try testing.expectEqual(@as(f32, 400), draw_list.commands.items[0].shape.rect.width);
}
