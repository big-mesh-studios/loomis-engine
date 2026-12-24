//! Shared ECS UI draw-list extraction and RHI batching.
//!
//! `buildDrawList` is headless and deterministic: it walks laid-out UI trees in hierarchy
//! pre-order and emits logical-coordinate shape/image/text commands plus positioned glyphs.
//! `draw` consumes that list through the shared RHI: physical-pixel conversion at DPR,
//! scissor-clipped batches, the UI shape SDF shader for rounded/bordered panels, and
//! texture batches for images and glyph atlas pages. No toolkit-owned GL backend is involved.

const std = @import("std");
const layout = @import("layout.zig");
const components = @import("components.zig");
const text_mod = @import("text.zig");
const texture_mod = @import("texture.zig");
const ecs_world = @import("../ecs/world.zig");
const Entity = @import("../ecs/entity.zig").Entity;
const rhi = @import("../render/rhi.zig");
const math = @import("../render/math.zig");
const types = @import("../render/types.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const World = ecs_world.World;
const Rect = layout.Rect;
const Vertex = types.Vertex;
const ShapeVertex = types.UiShapeVertex;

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

pub const BuildOptions = struct {
    dp_ratio: f32 = 1,
    fonts: ?*text_mod.FontProvider = null,
    textures: ?*const texture_mod.TextureProvider = null,
};

pub const ShapeCommand = struct {
    rect: Rect,
    clip: Rect,
    color: types.Color,
    border_color: types.Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    border_width: f32 = 0,
    corner_radius: f32 = 0,
};

pub const ImageCommand = struct {
    rect: Rect,
    clip: Rect,
    texture: u32,
    tint: types.Color,
    uv: [4]f32,
};

pub const GlyphDraw = struct {
    rect: Rect,
    uv: [4]f32,
    color: types.Color,
    page: u16,
};

pub const TextCommand = struct {
    clip: Rect,
    glyph_start: u32,
    glyph_count: u32,
};

pub const Command = union(enum) {
    shape: ShapeCommand,
    image: ImageCommand,
    text: TextCommand,
};

pub const DrawList = struct {
    allocator: Allocator,
    commands: ArrayList(Command) = .empty,
    glyphs: ArrayList(GlyphDraw) = .empty,

    pub fn deinit(self: *DrawList) void {
        self.commands.deinit(self.allocator);
        self.glyphs.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn shapeCount(self: *const DrawList) usize {
        var count: usize = 0;
        for (self.commands.items) |command| {
            if (command == .shape) count += 1;
        }
        return count;
    }

    pub fn imageCount(self: *const DrawList) usize {
        var count: usize = 0;
        for (self.commands.items) |command| {
            if (command == .image) count += 1;
        }
        return count;
    }

    pub fn textCount(self: *const DrawList) usize {
        var count: usize = 0;
        for (self.commands.items) |command| {
            if (command == .text) count += 1;
        }
        return count;
    }
};

fn fitRect(content: Rect, texture_size: ?texture_mod.Size, uv: [4]f32, fit: components.ImageFit) Rect {
    if (fit == .stretch) return content;
    const size = texture_size orelse return content;
    const uv_w = @abs(uv[2] - uv[0]);
    const uv_h = @abs(uv[3] - uv[1]);
    const source_w = @as(f32, @floatFromInt(size.width)) * uv_w;
    const source_h = @as(f32, @floatFromInt(size.height)) * uv_h;
    if (!(source_w > 0) or !(source_h > 0) or !(content.width > 0) or !(content.height > 0)) return content;
    const scale_x = content.width / source_w;
    const scale_y = content.height / source_h;
    const scale = switch (fit) {
        .stretch => return content,
        .contain => @min(scale_x, scale_y),
        .cover => @max(scale_x, scale_y),
    };
    const width = source_w * scale;
    const height = source_h * scale;
    return .{
        .x = content.x + (content.width - width) * 0.5,
        .y = content.y + (content.height - height) * 0.5,
        .width = width,
        .height = height,
    };
}

fn appendTextGlyphs(
    list: *DrawList,
    fonts: *text_mod.FontProvider,
    label: *const components.Text,
    content: Rect,
    clip: Rect,
    dp_ratio: f32,
) !void {
    if (content.width <= 0 or content.height <= 0) return;
    const text = label.asSlice();
    var lines: ArrayList(text_mod.Line) = .empty;
    defer lines.deinit(list.allocator);
    const max_width = if (label.wrap or label.overflow == .ellipsis) content.width else std.math.inf(f32);
    try fonts.layoutLines(
        list.allocator,
        text,
        label.font,
        label.pixel_size,
        label.wrap,
        label.overflow,
        max_width,
        &lines,
    );
    if (lines.items.len == 0) return;

    const metrics = fonts.verticalMetrics(label.font, label.pixel_size);
    const line_height = if (label.line_height > 0) label.line_height else metrics.line_height;
    const font_height = metrics.ascent - metrics.descent;
    const leading = @max(line_height - font_height, 0);
    const ratio = if (std.math.isFinite(dp_ratio) and dp_ratio > 0) dp_ratio else 1.0;
    const glyph_start: u32 = @intCast(list.glyphs.items.len);

    for (lines.items, 0..) |line, line_index| {
        const line_x = switch (label.alignment) {
            .left => content.x,
            .center => content.x + (content.width - line.width) * 0.5,
            .right => content.x + content.width - line.width,
        };
        const baseline = content.y + leading * 0.5 + metrics.ascent +
            line_height * @as(f32, @floatFromInt(line_index));
        try appendLineGlyphs(list, fonts, label, text[line.start..line.end], line_x, baseline, ratio);
        if (line.truncated) {
            const ellipsis = "...";
            const pen = line_x + line.width - fonts.rangeWidth(label.font, label.pixel_size, ellipsis);
            try appendLineGlyphs(list, fonts, label, ellipsis, pen, baseline, ratio);
        }
    }

    const glyph_count: u32 = @intCast(list.glyphs.items.len - glyph_start);
    if (glyph_count == 0) return;
    try list.commands.append(list.allocator, .{ .text = .{
        .clip = clip,
        .glyph_start = glyph_start,
        .glyph_count = glyph_count,
    } });
}

fn appendLineGlyphs(
    list: *DrawList,
    fonts: *text_mod.FontProvider,
    label: *const components.Text,
    slice: []const u8,
    start_x: f32,
    baseline: f32,
    dp_ratio: f32,
) !void {
    var pen = start_x;
    var previous: ?u21 = null;
    var index: usize = 0;
    while (index < slice.len) {
        const decoded = text_mod.decodeNext(slice, index);
        const advance = fonts.codepointAdvance(label.font, label.pixel_size, previous, decoded.codepoint);
        const glyph = try fonts.ensureGlyph(label.font, label.pixel_size, dp_ratio, decoded.codepoint);
        if (glyph.width_px > 0 and glyph.height_px > 0) {
            try list.glyphs.append(list.allocator, .{
                .rect = .{
                    .x = pen + glyph.xoff_px / dp_ratio,
                    .y = baseline + glyph.yoff_px / dp_ratio,
                    .width = glyph.width_px / dp_ratio,
                    .height = glyph.height_px / dp_ratio,
                },
                .uv = .{ glyph.u0, glyph.v0, glyph.u1, glyph.v1 },
                .color = label.color,
                .page = glyph.page,
            });
        }
        pen += advance;
        previous = decoded.codepoint;
        index += decoded.length;
    }
}

fn emitNode(
    allocator: Allocator,
    world: *const World,
    entity: Entity,
    options: BuildOptions,
    list: *DrawList,
) !void {
    const bounds = world.get(entity, components.Bounds) orelse return;
    if (!bounds.laid_out or !bounds.visible) return;
    const clip = Rect.intersect(bounds.clip, bounds.rect);

    if (world.get(entity, components.Style)) |style| {
        const has_fill = style.background.a > 0.0001;
        const has_border = style.border_width > 0 and style.border.a > 0.0001;
        if (has_fill or has_border) {
            try list.commands.append(allocator, .{ .shape = .{
                .rect = bounds.rect,
                .clip = clip,
                .color = style.background,
                .border_color = style.border,
                .border_width = @max(style.border_width, 0),
                .corner_radius = @max(style.corner_radius, 0),
            } });
        }
    }

    if (world.get(entity, components.Image)) |image| {
        if (image.texture != 0 and bounds.content_rect.width > 0 and bounds.content_rect.height > 0) {
            const texture_size = if (options.textures) |textures| textures.sizeOf(image.texture) else null;
            const image_rect = fitRect(bounds.content_rect, texture_size, image.uv, image.fit);
            const image_clip = Rect.intersect(bounds.clip, bounds.content_rect);
            try list.commands.append(allocator, .{ .image = .{
                .rect = image_rect,
                .clip = image_clip,
                .texture = image.texture,
                .tint = image.tint,
                .uv = image.uv,
            } });
        }
    }

    if (world.get(entity, components.Text)) |label| {
        if (options.fonts) |fonts| {
            try appendTextGlyphs(list, fonts, label, bounds.content_rect, bounds.clip, options.dp_ratio);
        }
    }

    for (world.childrenOf(entity)) |child| {
        if (!world.has(child, components.Layout)) continue;
        try emitNode(allocator, world, child, options, list);
    }
}

/// Extract a headless draw list from laid-out `ui.Bounds` components in hierarchy pre-order.
pub fn buildDrawList(allocator: Allocator, world: *const World, options: BuildOptions) !DrawList {
    var list = DrawList{ .allocator = allocator };
    errdefer list.deinit();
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
        try emitNode(allocator, world, root, options, &list);
    }
    return list;
}

const PhysicalClip = struct { x: i32, y: i32, width: i32, height: i32 };

fn physicalClip(viewport: Viewport, clip: Rect) ?PhysicalClip {
    const scale = if (std.math.isFinite(viewport.dp_ratio) and viewport.dp_ratio > 0) viewport.dp_ratio else 1.0;
    const vx: f32 = @floatFromInt(viewport.x);
    const vy: f32 = @floatFromInt(viewport.y);
    const vw: f32 = @floatFromInt(@max(viewport.width, 0));
    const vh: f32 = @floatFromInt(@max(viewport.height, 0));
    const frame_w: f32 = @floatFromInt(@max(viewport.frame_width, 0));
    const frame_h: f32 = @floatFromInt(@max(viewport.frame_height, 0));
    const x0 = @max(@max(vx, 0), vx + clip.x * scale);
    const y0 = @max(@max(vy, 0), vy + clip.y * scale);
    const x1 = @min(@min(vx + vw, frame_w), vx + (clip.x + clip.width) * scale);
    const y1 = @min(@min(vy + vh, frame_h), vy + (clip.y + clip.height) * scale);
    if (x1 <= x0 or y1 <= y0) return null;
    const px0: i32 = @intFromFloat(@floor(x0));
    const py0: i32 = @intFromFloat(@floor(y0));
    const px1: i32 = @intFromFloat(@ceil(x1));
    const py1: i32 = @intFromFloat(@ceil(y1));
    if (px1 <= px0 or py1 <= py0) return null;
    return .{ .x = px0, .y = py0, .width = px1 - px0, .height = py1 - py0 };
}

fn appendQuad(out: *ArrayList(Vertex), allocator: Allocator, x0: f32, y0: f32, x1: f32, y1: f32, uv: [4]f32, color: types.Color) !void {
    const corners = [4][2]f32{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } };
    const uvs = [4][2]f32{ .{ uv[0], uv[1] }, .{ uv[2], uv[1] }, .{ uv[2], uv[3] }, .{ uv[0], uv[3] } };
    const order = [6]usize{ 0, 1, 2, 0, 2, 3 };
    for (order) |index| {
        try out.append(allocator, .{
            .position = .{ corners[index][0], corners[index][1], 0 },
            .normal = .{ 0, 0, 1 },
            .uv = uvs[index],
            .color = color,
        });
    }
}

fn appendShape(out: *ArrayList(ShapeVertex), allocator: Allocator, x0: f32, y0: f32, x1: f32, y1: f32, shape: ShapeCommand, scale: f32) !void {
    const width = x1 - x0;
    const height = y1 - y0;
    const corners = [4][2]f32{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } };
    const locals = [4][2]f32{ .{ 0, 0 }, .{ width, 0 }, .{ width, height }, .{ 0, height } };
    const order = [6]usize{ 0, 1, 2, 0, 2, 3 };
    for (order) |index| {
        try out.append(allocator, .{
            .position = .{ corners[index][0], corners[index][1], 0 },
            .local = locals[index],
            .size = .{ width, height },
            .color = shape.color,
            .border_color = shape.border_color,
            .radius = shape.corner_radius * scale,
            .border_width = shape.border_width * scale,
        });
    }
}

fn flushQuads(
    allocator: Allocator,
    renderer: *rhi.Renderer,
    quads: *ArrayList(Vertex),
    texture: types.TextureHandle,
    projection: math.Mat4,
) void {
    if (quads.items.len == 0) return;
    renderer.drawBatch(quads.items, texture, projection, false);
    quads.clearRetainingCapacity();
    _ = allocator;
}

/// Build and submit the HUD draw list through the shared RHI.
pub fn draw(
    allocator: Allocator,
    renderer: *rhi.Renderer,
    world: *const World,
    viewport: Viewport,
    fonts: ?*text_mod.FontProvider,
    textures: ?*texture_mod.TextureProvider,
) !void {
    var list = try buildDrawList(allocator, world, .{
        .dp_ratio = viewport.dp_ratio,
        .fonts = fonts,
        .textures = if (textures) |provider| provider else null,
    });
    defer list.deinit();
    if (list.commands.items.len == 0) return;

    // Draw-list extraction creates any missing glyphs/atlas entries, so upload pages after
    // extraction and before submission. This keeps first-frame text visible.
    if (fonts) |font_provider| try font_provider.uploadPages(renderer);
    if (textures) |texture_provider| try texture_provider.prepareRenderer(renderer);

    const scale = if (std.math.isFinite(viewport.dp_ratio) and viewport.dp_ratio > 0) viewport.dp_ratio else 1.0;
    const vx: f32 = @floatFromInt(viewport.x);
    const vy: f32 = @floatFromInt(viewport.y);
    renderer.beginOverlay(viewport.frame_width, viewport.frame_height);
    const projection = math.ortho(
        0,
        @floatFromInt(@max(viewport.frame_width, 1)),
        @floatFromInt(@max(viewport.frame_height, 1)),
        0,
        -1,
        1,
    );

    var shape_vertices: ArrayList(ShapeVertex) = .empty;
    defer shape_vertices.deinit(allocator);
    var quad_vertices: ArrayList(Vertex) = .empty;
    defer quad_vertices.deinit(allocator);

    var active_clip: ?PhysicalClip = null;
    var active_texture: types.TextureHandle = .{};
    var have_texture = false;

    for (list.commands.items) |command| {
        const clip = switch (command) {
            .shape => |shape| shape.clip,
            .image => |image| image.clip,
            .text => |text| text.clip,
        };
        const physical = physicalClip(viewport, clip) orelse continue;
        const clip_changed = active_clip == null or active_clip.?.x != physical.x or active_clip.?.y != physical.y or
            active_clip.?.width != physical.width or active_clip.?.height != physical.height;
        if (clip_changed) {
            flushQuads(allocator, renderer, &quad_vertices, active_texture, projection);
            have_texture = false;
            renderer.setScissor(physical.x, physical.y, physical.width, physical.height);
            active_clip = physical;
        }

        switch (command) {
            .shape => |shape| {
                flushQuads(allocator, renderer, &quad_vertices, active_texture, projection);
                have_texture = false;
                const x0 = vx + shape.rect.x * scale;
                const y0 = vy + shape.rect.y * scale;
                const x1 = vx + (shape.rect.x + shape.rect.width) * scale;
                const y1 = vy + (shape.rect.y + shape.rect.height) * scale;
                if (x1 <= x0 or y1 <= y0) continue;
                shape_vertices.clearRetainingCapacity();
                try appendShape(&shape_vertices, allocator, x0, y0, x1, y1, shape, scale);
                renderer.drawUiShapes(shape_vertices.items, projection);
            },
            .image => |image| {
                const handle = if (textures) |provider| provider.handle(image.texture) else types.TextureHandle{};
                if (handle.id == 0) continue;
                if (!have_texture or active_texture.id != handle.id) {
                    flushQuads(allocator, renderer, &quad_vertices, active_texture, projection);
                    active_texture = handle;
                    have_texture = true;
                }
                const x0 = vx + image.rect.x * scale;
                const y0 = vy + image.rect.y * scale;
                const x1 = vx + (image.rect.x + image.rect.width) * scale;
                const y1 = vy + (image.rect.y + image.rect.height) * scale;
                if (x1 <= x0 or y1 <= y0) continue;
                try appendQuad(&quad_vertices, allocator, x0, y0, x1, y1, image.uv, image.tint);
            },
            .text => |text| {
                const font_provider = fonts orelse continue;
                const slice = list.glyphs.items[text.glyph_start .. text.glyph_start + text.glyph_count];
                for (slice) |glyph| {
                    const handle = font_provider.pageTexture(glyph.page);
                    if (handle.id == 0) continue;
                    if (!have_texture or active_texture.id != handle.id) {
                        flushQuads(allocator, renderer, &quad_vertices, active_texture, projection);
                        active_texture = handle;
                        have_texture = true;
                    }
                    const x0 = vx + glyph.rect.x * scale;
                    const y0 = vy + glyph.rect.y * scale;
                    const x1 = vx + (glyph.rect.x + glyph.rect.width) * scale;
                    const y1 = vy + (glyph.rect.y + glyph.rect.height) * scale;
                    if (x1 <= x0 or y1 <= y0) continue;
                    try appendQuad(&quad_vertices, allocator, x0, y0, x1, y1, glyph.uv, glyph.color);
                }
            },
        }
    }
    flushQuads(allocator, renderer, &quad_vertices, active_texture, projection);
    renderer.clearScissor();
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

test "ui renderer: draw list includes clipped shapes, images, and nested text glyphs" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);

    const root = try world.spawn();
    const panel = try world.spawn();
    const title = try world.spawn();
    const icon = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{
        .width = .{ .percent = 100 },
        .height = .{ .percent = 100 },
    });
    try world.set(panel, components.Layout{
        .position = .absolute,
        .left = .{ .px = 10 },
        .top = .{ .px = 10 },
        .width = .{ .px = 140 },
        .height = .{ .px = 50 },
        .padding = .{ .left = .{ .px = 8 }, .right = .{ .px = 8 }, .top = .{ .px = 4 }, .bottom = .{ .px = 4 } },
    });
    try world.set(panel, components.Style{
        .background = .{ .r = 1, .g = 0, .b = 0, .a = 1 },
        .border = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
        .border_width = 2,
        .corner_radius = 8,
    });
    var label = components.Text{};
    label.set("HUD");
    try world.set(title, label);
    try world.set(title, components.Layout{ .width = .auto, .height = .auto });
    try world.set(icon, components.Image{ .texture = 42 });
    try world.set(icon, components.Layout{ .width = .{ .px = 16 }, .height = .{ .px = 16 }, .position = .absolute, .right = .{ .px = 4 }, .top = .{ .px = 4 } });
    try world.setParent(panel, root);
    try world.setParent(title, panel);
    try world.setParent(icon, panel);

    const font_path = "apps/editor/assets/LatoLatin-Regular.ttf";
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, font_path, testing.allocator, .limited(8 * 1024 * 1024));
    defer testing.allocator.free(bytes);
    var fonts = try text_mod.FontProvider.init(testing.allocator, bytes);
    defer fonts.deinit();
    var textures = texture_mod.TextureProvider.init(testing.allocator);
    defer textures.deinit();
    try textures.register(42, 32, 32, .{ .id = 1 });

    const ui_world = @import("world.zig");
    _ = try ui_world.updateWithProviders(testing.allocator, &world, .{ .width = 200, .height = 100 }, .{
        .fonts = &fonts,
        .textures = &textures,
    });
    try testing.expect(world.get(title, components.Bounds).?.rect.width > 0);
    try testing.expect(world.get(title, components.Bounds).?.rect.height > 0);

    const viewport = Viewport{
        .x = 20,
        .y = 30,
        .width = 400,
        .height = 200,
        .frame_width = 800,
        .frame_height = 600,
        .dp_ratio = 2,
    };
    var list = try buildDrawList(testing.allocator, &world, .{
        .dp_ratio = viewport.dp_ratio,
        .fonts = &fonts,
        .textures = &textures,
    });
    defer list.deinit();
    try testing.expectEqual(@as(usize, 1), list.shapeCount());
    try testing.expectEqual(@as(usize, 1), list.imageCount());
    try testing.expectEqual(@as(usize, 1), list.textCount());
    try testing.expect(list.glyphs.items.len >= 3);
    const shape = list.commands.items[0].shape;
    try testing.expectEqual(@as(f32, 8), shape.corner_radius);
    try testing.expectEqual(@as(f32, 2), shape.border_width);
    try testing.expectApproxEqAbs(@as(f32, 10), shape.clip.x, 0.001);
    // The panel clips its child badge to the panel rectangle.
    try testing.expectApproxEqAbs(@as(f32, 140), shape.clip.width, 0.001);
}

test "ui renderer: glyph rects are physical-rasterised and scaled back to logical coordinates" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const label_entity = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    var label = components.Text{ .pixel_size = 16 };
    label.set("Ag");
    try world.set(label_entity, label);
    try world.set(label_entity, components.Layout{ .width = .{ .px = 120 }, .height = .{ .px = 40 }, .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 10 } });
    try world.setParent(label_entity, root);

    const font_path = "apps/editor/assets/LatoLatin-Regular.ttf";
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, font_path, testing.allocator, .limited(8 * 1024 * 1024));
    defer testing.allocator.free(bytes);
    var fonts = try text_mod.FontProvider.init(testing.allocator, bytes);
    defer fonts.deinit();

    const ui_world = @import("world.zig");
    _ = try ui_world.updateWithProviders(testing.allocator, &world, .{ .width = 200, .height = 100 }, .{ .fonts = &fonts });
    var low = try buildDrawList(testing.allocator, &world, .{ .dp_ratio = 1, .fonts = &fonts });
    defer low.deinit();
    var high = try buildDrawList(testing.allocator, &world, .{ .dp_ratio = 2, .fonts = &fonts });
    defer high.deinit();
    try testing.expect(low.glyphs.items.len == high.glyphs.items.len);
    // DPR 2 selects a larger physical raster atlas entry; when converted back to logical
    // coordinates the physical glyph is substantially larger and occupies a distinct atlas rect.
    try testing.expect(high.glyphs.items[0].rect.width * 2 > low.glyphs.items[0].rect.width * 1.5);
    try testing.expect(high.glyphs.items[0].uv[2] != low.glyphs.items[0].uv[2]);
    try testing.expectApproxEqAbs(low.glyphs.items[0].rect.x, high.glyphs.items[0].rect.x, 0.6);
}
