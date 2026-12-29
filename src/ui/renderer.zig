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
const input_mod = @import("input.zig");
const theme_mod = @import("theme.zig");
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
    input: ?*const input_mod.InputState = null,
    theme: ?*const theme_mod.Theme = null,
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

const transparent: types.Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

fn appendShape(
    list: *DrawList,
    allocator: Allocator,
    rect: Rect,
    clip: Rect,
    color: types.Color,
    border_color: types.Color,
    border_width: f32,
    corner_radius: f32,
) !void {
    if (rect.width <= 0 or rect.height <= 0) return;
    const has_fill = color.a > 0.0001;
    const has_border = border_width > 0 and border_color.a > 0.0001;
    if (!has_fill and !has_border) return;
    try list.commands.append(allocator, .{ .shape = .{
        .rect = rect,
        .clip = clip,
        .color = color,
        .border_color = border_color,
        .border_width = @max(border_width, 0),
        .corner_radius = @max(corner_radius, 0),
    } });
}

fn widgetHovered(input: ?*const input_mod.InputState, entity: Entity) bool {
    const state = input orelse return false;
    return state.isHovered(entity);
}

fn widgetActive(input: ?*const input_mod.InputState, entity: Entity) bool {
    const state = input orelse return false;
    return state.isActive(entity);
}

fn widgetFocused(input: ?*const input_mod.InputState, entity: Entity) bool {
    const state = input orelse return false;
    return state.isFocused(entity);
}

fn stateColor(
    authored: ?*const components.Style,
    fallback: types.Color,
    palette: *const theme_mod.Theme,
    hovered: bool,
    active: bool,
    selected: bool,
    disabled: bool,
) types.Color {
    if (authored) |style| {
        if (style.background.a > 0.0001) {
            var color = style.background;
            if (selected) color = theme_mod.mix(color, palette.accent, 0.55);
            if (disabled) return theme_mod.mix(color, palette.control_disabled, 0.7);
            if (active) return theme_mod.mix(color, palette.control_active, 0.35);
            if (hovered) return theme_mod.mix(color, palette.control_hover, 0.3);
            return color;
        }
    }
    if (disabled) return palette.control_disabled;
    if (selected) {
        if (active) return palette.accent_active;
        if (hovered) return palette.accent_hover;
        return palette.accent;
    }
    if (active) return palette.control_active;
    if (hovered) return palette.control_hover;
    return fallback;
}

fn stateBorder(
    authored: ?*const components.Style,
    fallback: types.Color,
    palette: *const theme_mod.Theme,
    disabled: bool,
) types.Color {
    if (authored) |style| {
        if (style.border.a > 0.0001 and style.border_width > 0) {
            return if (disabled) theme_mod.mix(style.border, palette.control_border, 0.6) else style.border;
        }
    }
    if (disabled) return theme_mod.mix(fallback, palette.control_border, 0.6);
    return fallback;
}

fn textInputStartX(fonts: *text_mod.FontProvider, label: *const components.Text, text: []const u8, content: Rect) f32 {
    const width = fonts.rangeWidth(label.font, label.pixel_size, text);
    return switch (label.alignment) {
        .left => content.x,
        .center => content.x + (content.width - width) * 0.5,
        .right => content.x + content.width - width,
    };
}

fn textOffsetX(fonts: *text_mod.FontProvider, label: *const components.Text, text: []const u8, byte_offset: usize) f32 {
    var x: f32 = 0;
    var previous: ?u21 = null;
    var index: usize = 0;
    const limit = @min(byte_offset, text.len);
    while (index < limit) {
        const decoded = text_mod.decodeNext(text, index);
        x += fonts.codepointAdvance(label.font, label.pixel_size, previous, decoded.codepoint);
        previous = decoded.codepoint;
        index += decoded.length;
    }
    return x;
}

fn emitTextInputVisuals(
    comptime BoundsType: type,
    allocator: Allocator,
    world: *const World,
    entity: Entity,
    bounds: *const BoundsType,
    options: BuildOptions,
    palette: *const theme_mod.Theme,
    list: *DrawList,
) !void {
    const fonts = options.fonts orelse return;
    const input_comp = world.get(entity, components.TextInput) orelse return;
    const content = bounds.content_rect;
    if (content.width <= 0 or content.height <= 0) return;

    var label = components.Text{
        .font = 0,
        .pixel_size = 14,
        .color = palette.text,
        .alignment = .left,
        .wrap = false,
        .overflow = .clip,
    };
    for (world.childrenOf(entity)) |child| {
        if (world.get(child, components.Text)) |child_label| {
            label.font = child_label.font;
            label.pixel_size = child_label.pixel_size;
            label.line_height = child_label.line_height;
            label.alignment = child_label.alignment;
            label.color = child_label.color;
            break;
        }
    }

    const edit = if (options.input) |state| state.editState(entity) else null;
    const shown = if (edit) |editing| editing.bufferSlice() else input_comp.valueSlice();
    var display_text = shown;
    var text_color = label.color;
    if (display_text.len == 0 and edit == null and input_comp.placeholderSlice().len > 0) {
        display_text = input_comp.placeholderSlice();
        text_color = palette.muted_text;
    }

    var rendered_label = label;
    rendered_label.color = text_color;
    if (display_text.len > 0) rendered_label.set(display_text);

    const metrics = fonts.verticalMetrics(label.font, label.pixel_size);
    const line_height = if (label.line_height > 0) label.line_height else metrics.line_height;
    const font_height = metrics.ascent - metrics.descent;
    const line_top = content.y + @max(line_height - font_height, 0) * 0.5;
    const start_x = textInputStartX(fonts, &label, shown, content);

    if (edit) |editing| {
        const sel = editing.selection();
        if (sel.end > sel.start) {
            const x0 = start_x + textOffsetX(fonts, &label, shown, sel.start);
            const x1 = start_x + textOffsetX(fonts, &label, shown, sel.end);
            const selection_rect = Rect{ .x = x0, .y = line_top, .width = @max(x1 - x0, 1), .height = font_height };
            try appendShape(list, allocator, selection_rect, bounds.clip, palette.selection, transparent, 0, 2);
        }
    }

    if (display_text.len > 0) {
        try appendTextGlyphs(list, fonts, &rendered_label, content, bounds.clip, options.dp_ratio);
    }

    if (edit) |editing| {
        if (editing.preedit_len > 0) {
            var preedit_label = label;
            preedit_label.set(editing.preeditSlice());
            preedit_label.color = palette.text;
            var preedit_content = content;
            const pen_x = start_x + textOffsetX(fonts, &label, shown, editing.caret);
            preedit_content.x = pen_x;
            preedit_content.width = @max(content.right() - pen_x, 1);
            try appendTextGlyphs(list, fonts, &preedit_label, preedit_content, bounds.clip, options.dp_ratio);
        }
        const caret_x = start_x + textOffsetX(fonts, &label, shown, editing.caret);
        const caret_rect = Rect{ .x = caret_x, .y = line_top, .width = 1.5, .height = font_height };
        try appendShape(list, allocator, caret_rect, bounds.clip, palette.caret, transparent, 0, 0);
    }
}

fn emitRangeVisuals(
    comptime BoundsType: type,
    allocator: Allocator,
    world: *const World,
    entity: Entity,
    bounds: *const BoundsType,
    input: ?*const input_mod.InputState,
    palette: *const theme_mod.Theme,
    list: *DrawList,
) !void {
    const range = world.get(entity, components.Range) orelse return;
    const content = bounds.content_rect;
    if (content.width <= 0 or content.height <= 0) return;
    const clip = Rect.intersect(bounds.clip, bounds.rect);
    const disabled = range.disabled;
    const hovered = widgetHovered(input, entity);
    const active = widgetActive(input, entity);
    const track_height = @min(@max(content.height * 0.22, 4), 8);
    const track_y = content.y + (content.height - track_height) * 0.5;
    const track_color = if (disabled) theme_mod.mix(palette.range_track, palette.control_disabled, 0.75) else palette.range_track;
    try appendShape(
        list,
        allocator,
        .{ .x = content.x, .y = track_y, .width = content.width, .height = track_height },
        clip,
        track_color,
        transparent,
        0,
        track_height * 0.5,
    );
    const normalized = if (disabled) 0 else range.normalized();
    const fill_width = content.width * normalized;
    var fill_color = palette.range_fill;
    if (disabled) fill_color = theme_mod.mix(fill_color, palette.control_disabled, 0.75);
    if (active) fill_color = theme_mod.mix(fill_color, palette.accent_active, 0.3) else if (hovered) fill_color = theme_mod.mix(fill_color, palette.accent_hover, 0.3);
    if (fill_width > 0) {
        try appendShape(
            list,
            allocator,
            .{ .x = content.x, .y = track_y, .width = fill_width, .height = track_height },
            clip,
            fill_color,
            transparent,
            0,
            track_height * 0.5,
        );
    }
    const knob_radius = @min(@max(content.height * 0.35, 4), 8);
    const knob_x = content.x + fill_width - knob_radius;
    const knob_y = content.y + (content.height - knob_radius * 2) * 0.5;
    const knob_color = if (disabled) theme_mod.mix(palette.range_knob, palette.control_disabled, 0.7) else palette.range_knob;
    try appendShape(
        list,
        allocator,
        .{ .x = knob_x, .y = knob_y, .width = knob_radius * 2, .height = knob_radius * 2 },
        clip,
        knob_color,
        if (active) palette.focus_ring else transparent,
        if (active) 1.5 else 0,
        knob_radius,
    );
}

fn emitScrollVisuals(
    comptime BoundsType: type,
    allocator: Allocator,
    world: *const World,
    entity: Entity,
    bounds: *const BoundsType,
    input: ?*const input_mod.InputState,
    palette: *const theme_mod.Theme,
    list: *DrawList,
) !void {
    const scroll = world.get(entity, components.Scroll) orelse return;
    const state = input orelse return;
    const extents = state.scrollExtents(world, entity);
    const offset = state.scrollOffset(entity);
    const content = bounds.content_rect;
    if (content.width <= 0 or content.height <= 0) return;
    const clip = Rect.intersect(bounds.clip, bounds.rect);
    const thickness: f32 = 5;
    if (scroll.vertical and extents[1] > 0.001) {
        const track = Rect{
            .x = bounds.rect.right() - thickness - 2,
            .y = content.y,
            .width = thickness,
            .height = content.height,
        };
        try appendShape(list, allocator, track, clip, palette.scroll_track, transparent, 0, thickness * 0.5);
        const thumb_height = @max(@min(content.height * (content.height / (content.height + extents[1])), content.height - 2), 8);
        const travel = @max(content.height - thumb_height, 0);
        const thumb_y = content.y + travel * std.math.clamp(offset[1] / extents[1], 0, 1);
        try appendShape(
            list,
            allocator,
            .{ .x = track.x, .y = thumb_y, .width = thickness, .height = thumb_height },
            clip,
            palette.scroll_thumb,
            transparent,
            0,
            thickness * 0.5,
        );
    }
    if (scroll.horizontal and extents[0] > 0.001) {
        const track = Rect{
            .x = content.x,
            .y = bounds.rect.bottom() - thickness - 2,
            .width = content.width,
            .height = thickness,
        };
        try appendShape(list, allocator, track, clip, palette.scroll_track, transparent, 0, thickness * 0.5);
        const thumb_width = @max(@min(content.width * (content.width / (content.width + extents[0])), content.width - 2), 8);
        const travel = @max(content.width - thumb_width, 0);
        const thumb_x = content.x + travel * std.math.clamp(offset[0] / extents[0], 0, 1);
        try appendShape(
            list,
            allocator,
            .{ .x = thumb_x, .y = track.y, .width = thumb_width, .height = thickness },
            clip,
            palette.scroll_thumb,
            transparent,
            0,
            thickness * 0.5,
        );
    }
}

fn joystickDisplayRect(comptime BoundsType: type, bounds: *const BoundsType) Rect {
    return if (bounds.content_rect.width > 0 and bounds.content_rect.height > 0) bounds.content_rect else bounds.rect;
}

fn joystickBaseCenter(
    comptime BoundsType: type,
    entity: Entity,
    bounds: *const BoundsType,
    input: ?*const input_mod.InputState,
    jump: bool,
) [2]f32 {
    const rect = joystickDisplayRect(BoundsType, bounds);
    const default_center = [2]f32{ rect.x + rect.width * 0.5, rect.y + rect.height * 0.5 };
    if (!jump) return default_center;
    const state = input orelse return default_center;
    return state.activeJoystickCenter(entity) orelse default_center;
}

fn emitJoystickVisuals(
    comptime BoundsType: type,
    allocator: Allocator,
    world: *const World,
    entity: Entity,
    bounds: *const BoundsType,
    input: ?*const input_mod.InputState,
    palette: *const theme_mod.Theme,
    list: *DrawList,
) !void {
    const joystick = world.get(entity, components.Joystick) orelse return;
    const rect = joystickDisplayRect(BoundsType, bounds);
    if (rect.width <= 0 or rect.height <= 0) return;
    // A jumping stick can move outside its layout hit box while held, so clip to the
    // parent/viewport clip instead of the stick's own rect.
    const clip = bounds.clip;
    const radius = @min(rect.width, rect.height) * 0.5;
    const active = widgetActive(input, entity);
    const hovered = widgetHovered(input, entity);
    const axis = if (joystick.disabled) [2]f32{ 0, 0 } else joystick.axis();
    const knob_radius = radius * 0.38;
    const travel = @max(radius - knob_radius, 0);
    const center = joystickBaseCenter(BoundsType, entity, bounds, input, joystick.jump);
    var knob_color = palette.range_knob;
    if (active) knob_color = theme_mod.mix(knob_color, palette.accent_active, 0.25) else if (hovered) knob_color = theme_mod.mix(knob_color, palette.accent_hover, 0.25);
    if (joystick.disabled) knob_color = theme_mod.mix(knob_color, palette.control_disabled, 0.7);
    try appendShape(
        list,
        allocator,
        .{
            .x = center[0] + axis[0] * travel - knob_radius,
            .y = center[1] - axis[1] * travel - knob_radius,
            .width = knob_radius * 2,
            .height = knob_radius * 2,
        },
        clip,
        knob_color,
        if (active and !joystick.disabled) palette.focus_ring else transparent,
        if (active and !joystick.disabled) 1.5 else 0,
        knob_radius,
    );
}

fn emitNode(
    allocator: Allocator,
    world: *const World,
    entity: Entity,
    comptime BoundsType: type,
    options: BuildOptions,
    list: *DrawList,
) !void {
    const bounds = world.get(entity, BoundsType) orelse return;
    if (!bounds.laid_out or !bounds.visible) return;
    const palette = options.theme orelse &theme_mod.default;
    const clip = Rect.intersect(bounds.clip, bounds.rect);
    const hovered = widgetHovered(options.input, entity);
    const active = widgetActive(options.input, entity);
    const focused = widgetFocused(options.input, entity);
    const style = world.get(entity, components.Style);
    const button_comp = world.get(entity, components.Button);
    const toggle_comp = world.get(entity, components.Toggle);
    const range_comp = world.get(entity, components.Range);
    const text_input_comp = world.get(entity, components.TextInput);
    const splitter_comp = world.get(entity, components.Splitter);
    const joystick_comp = world.get(entity, components.Joystick);

    if (button_comp) |button| {
        const fallback: types.Color = if (button.selected)
            (if (active) palette.accent_active else if (hovered) palette.accent_hover else palette.accent)
        else if (active)
            palette.control_active
        else if (hovered)
            palette.control_hover
        else
            palette.control;
        const fill = stateColor(style, fallback, palette, hovered, active, button.selected or button.kind == .tab and button.selected, button.disabled);
        const radius = if (style) |s| (if (s.corner_radius > 0) s.corner_radius else palette.radius) else palette.radius;
        const border_color = if (button.selected) palette.accent_hover else stateBorder(style, palette.control_border, palette, button.disabled);
        const border_width = if (style) |s| (if (s.border_width > 0) s.border_width else palette.border_width) else palette.border_width;
        try appendShape(list, allocator, bounds.rect, clip, fill, border_color, border_width, radius);
        if (focused and !button.disabled) {
            try appendShape(list, allocator, bounds.rect, clip, transparent, palette.focus_ring, 2, radius);
        }
    } else if (toggle_comp) |toggle| {
        const fallback: types.Color = if (toggle.checked)
            (if (active) palette.accent_active else if (hovered) palette.accent_hover else palette.accent)
        else if (active)
            palette.control_active
        else if (hovered)
            palette.control_hover
        else
            palette.control;
        const fill = stateColor(style, fallback, palette, hovered, active, toggle.checked, toggle.disabled);
        const radius = if (style) |s| (if (s.corner_radius > 0) s.corner_radius else palette.radius_small) else palette.radius_small;
        const border_color = if (toggle.checked) palette.accent_hover else stateBorder(style, palette.control_border, palette, toggle.disabled);
        const border_width = if (style) |s| (if (s.border_width > 0) s.border_width else palette.border_width) else palette.border_width;
        try appendShape(list, allocator, bounds.rect, clip, fill, border_color, border_width, radius);
        if (toggle.checked) {
            const inset = @min(bounds.rect.width, bounds.rect.height) * 0.28;
            const marker = Rect{
                .x = bounds.rect.x + inset,
                .y = bounds.rect.y + inset,
                .width = @max(bounds.rect.width - inset * 2, 1),
                .height = @max(bounds.rect.height - inset * 2, 1),
            };
            const marker_color = if (toggle.disabled) theme_mod.mix(palette.range_knob, palette.control_disabled, 0.7) else palette.range_knob;
            try appendShape(list, allocator, marker, clip, marker_color, transparent, 0, @min(3, inset));
        }
        if (focused and !toggle.disabled) {
            try appendShape(list, allocator, bounds.rect, clip, transparent, palette.focus_ring, 2, radius);
        }
    } else if (text_input_comp) |text_input| {
        const fill = stateColor(
            style,
            palette.input_background,
            palette,
            hovered,
            active,
            false,
            text_input.disabled,
        );
        const radius = if (style) |s| (if (s.corner_radius > 0) s.corner_radius else palette.radius_small) else palette.radius_small;
        const border_color = if (focused and !text_input.disabled)
            palette.focus_ring
        else
            stateBorder(style, palette.input_border, palette, text_input.disabled);
        const border_width = if (style) |s| (if (s.border_width > 0) s.border_width else palette.border_width) else palette.border_width;
        try appendShape(list, allocator, bounds.rect, clip, fill, border_color, if (focused) 2 else border_width, radius);
    } else if (range_comp) |range| {
        if (style) |s| {
            const radius = if (s.corner_radius > 0) s.corner_radius else palette.radius_small;
            const fill = stateColor(style, transparent, palette, hovered, active, false, range.disabled);
            const border_color = stateBorder(style, palette.control_border, palette, range.disabled);
            const border_width = if (s.border_width > 0) s.border_width else palette.border_width;
            try appendShape(list, allocator, bounds.rect, clip, fill, border_color, border_width, radius);
        }
    } else if (splitter_comp) |splitter| {
        if (style) |s| {
            const radius = if (s.corner_radius > 0) s.corner_radius else palette.radius_small;
            const fill = stateColor(style, transparent, palette, hovered, active, false, splitter.disabled);
            const border_color = stateBorder(style, palette.control_border, palette, splitter.disabled);
            const border_width = if (s.border_width > 0) s.border_width else palette.border_width;
            try appendShape(list, allocator, bounds.rect, clip, fill, border_color, border_width, radius);
        }
    } else if (joystick_comp) |joystick| {
        const display = joystickDisplayRect(BoundsType, bounds);
        const default_center = [2]f32{ display.x + display.width * 0.5, display.y + display.height * 0.5 };
        const center = joystickBaseCenter(BoundsType, entity, bounds, options.input, joystick.jump);
        const base_rect = Rect{
            .x = bounds.rect.x + center[0] - default_center[0],
            .y = bounds.rect.y + center[1] - default_center[1],
            .width = bounds.rect.width,
            .height = bounds.rect.height,
        };
        const radius = @min(bounds.rect.width, bounds.rect.height) * 0.5;
        const fill = stateColor(style, palette.control, palette, hovered, active, false, joystick.disabled);
        const border_color = stateBorder(style, palette.control_border, palette, joystick.disabled);
        const border_width = if (style) |s| (if (s.border_width > 0) s.border_width else palette.border_width) else palette.border_width;
        try appendShape(list, allocator, base_rect, bounds.clip, fill, border_color, border_width, radius);
    } else if (world.get(entity, components.Scroll) != null) {
        if (style) |s| {
            const radius = if (s.corner_radius > 0) s.corner_radius else 0;
            try appendShape(list, allocator, bounds.rect, clip, s.background, s.border, s.border_width, radius);
        }
    } else if (style) |s| {
        try appendShape(list, allocator, bounds.rect, clip, s.background, s.border, s.border_width, s.corner_radius);
    }

    if (joystick_comp != null) {
        try emitJoystickVisuals(BoundsType, allocator, world, entity, bounds, options.input, palette, list);
    }
    if (range_comp) |range| {
        try emitRangeVisuals(BoundsType, allocator, world, entity, bounds, options.input, palette, list);
        if (focused and !range.disabled) {
            const radius = if (style) |s| (if (s.corner_radius > 0) s.corner_radius else palette.radius_small) else palette.radius_small;
            try appendShape(list, allocator, bounds.rect, clip, transparent, palette.focus_ring, 2, radius);
        }
    } else if (splitter_comp) |splitter| {
        const active_color = if (splitter.disabled) palette.control_disabled else if (hovered or active) palette.splitter_hover else palette.splitter;
        if (splitter.axis == .horizontal) {
            const thickness: f32 = 2;
            try appendShape(
                list,
                allocator,
                .{ .x = bounds.rect.x + (bounds.rect.width - thickness) * 0.5, .y = bounds.rect.y, .width = thickness, .height = bounds.rect.height },
                clip,
                active_color,
                transparent,
                0,
                1,
            );
        } else {
            const thickness: f32 = 2;
            try appendShape(
                list,
                allocator,
                .{ .x = bounds.rect.x, .y = bounds.rect.y + (bounds.rect.height - thickness) * 0.5, .width = bounds.rect.width, .height = thickness },
                clip,
                active_color,
                transparent,
                0,
                1,
            );
        }
    }

    if (text_input_comp != null) {
        try emitTextInputVisuals(BoundsType, allocator, world, entity, bounds, options, palette, list);
    }
    if (world.has(entity, components.Scroll)) {
        try emitScrollVisuals(BoundsType, allocator, world, entity, bounds, options.input, palette, list);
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
        try emitNode(allocator, world, child, BoundsType, options, list);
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
        try emitNode(allocator, world, root, components.Bounds, options, &list);
    }
    return list;
}

/// Extract a draw list for the child entities of a `ui.Root3D`. The root has no screen-space
/// bounds; its laid-out children carry target-local `ui.Bounds3D` output.
pub fn buildSpatialDrawList(
    allocator: Allocator,
    world: *const World,
    root: Entity,
    options: BuildOptions,
) !DrawList {
    var list = DrawList{ .allocator = allocator };
    errdefer list.deinit();
    for (world.childrenOf(root)) |child| {
        if (!world.has(child, components.Layout)) continue;
        try emitNode(allocator, world, child, components.Bounds3D, options, &list);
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

fn appendShapeVertices(out: *ArrayList(ShapeVertex), allocator: Allocator, x0: f32, y0: f32, x1: f32, y1: f32, shape: ShapeCommand, scale: f32) !void {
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
    blend: rhi.BlendMode,
) void {
    if (quads.items.len == 0) return;
    renderer.drawBatchWithBlend(quads.items, texture, projection, false, blend);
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
    input: ?*const input_mod.InputState,
) !void {
    var list = try buildDrawList(allocator, world, .{
        .dp_ratio = viewport.dp_ratio,
        .fonts = fonts,
        .textures = if (textures) |provider| provider else null,
        .input = input,
    });
    defer list.deinit();
    return drawList(allocator, renderer, &list, viewport, fonts, textures, .straight);
}

/// Submit an already-extracted draw list. `blend` is `.straight` for screen overlays and
/// `.premultiplied_source` when rendering into a transparent 3D UI target.
pub fn drawList(
    allocator: Allocator,
    renderer: *rhi.Renderer,
    list: *const DrawList,
    viewport: Viewport,
    fonts: ?*text_mod.FontProvider,
    textures: ?*texture_mod.TextureProvider,
    blend: rhi.BlendMode,
) !void {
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
            flushQuads(allocator, renderer, &quad_vertices, active_texture, projection, blend);
            have_texture = false;
            renderer.setScissor(physical.x, physical.y, physical.width, physical.height);
            active_clip = physical;
        }

        switch (command) {
            .shape => |shape| {
                flushQuads(allocator, renderer, &quad_vertices, active_texture, projection, blend);
                have_texture = false;
                const x0 = vx + shape.rect.x * scale;
                const y0 = vy + shape.rect.y * scale;
                const x1 = vx + (shape.rect.x + shape.rect.width) * scale;
                const y1 = vy + (shape.rect.y + shape.rect.height) * scale;
                if (x1 <= x0 or y1 <= y0) continue;
                shape_vertices.clearRetainingCapacity();
                try appendShapeVertices(&shape_vertices, allocator, x0, y0, x1, y1, shape, scale);
                renderer.drawUiShapesWithBlend(shape_vertices.items, projection, blend);
            },
            .image => |image| {
                const handle = if (textures) |provider| provider.handle(image.texture) else types.TextureHandle{};
                if (handle.id == 0) continue;
                if (!have_texture or active_texture.id != handle.id) {
                    flushQuads(allocator, renderer, &quad_vertices, active_texture, projection, blend);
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
                        flushQuads(allocator, renderer, &quad_vertices, active_texture, projection, blend);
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
    flushQuads(allocator, renderer, &quad_vertices, active_texture, projection, blend);
    renderer.clearScissor();
}

const testing = std.testing;

fn registerUiComponents(world: *World) !void {
    _ = try world.registerComponent(components.Root, "ui.Root");
    _ = try world.registerComponent(components.Layout, "ui.Layout");
    _ = try world.registerComponent(components.Style, "ui.Style");
    _ = try world.registerComponent(components.Text, "ui.Text");
    _ = try world.registerComponent(components.Image, "ui.Image");
    _ = try world.registerComponent(components.Button, "ui.Button");
    _ = try world.registerComponent(components.Toggle, "ui.Toggle");
    _ = try world.registerComponent(components.Range, "ui.Range");
    _ = try world.registerComponent(components.TextInput, "ui.TextInput");
    _ = try world.registerComponent(components.Scroll, "ui.Scroll");
    _ = try world.registerComponent(components.Splitter, "ui.Splitter");
    _ = try world.registerComponent(components.Joystick, "ui.Joystick");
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

fn hasShapeColor(list: *const DrawList, expected: types.Color) bool {
    for (list.commands.items) |command| {
        if (command != .shape) continue;
        const shape = command.shape;
        if (@abs(shape.color.r - expected.r) < 0.02 and
            @abs(shape.color.g - expected.g) < 0.02 and
            @abs(shape.color.b - expected.b) < 0.02 and
            @abs(shape.color.a - expected.a) < 0.02) return true;
        if (shape.border_width > 0 and
            @abs(shape.border_color.r - expected.r) < 0.02 and
            @abs(shape.border_color.g - expected.g) < 0.02 and
            @abs(shape.border_color.b - expected.b) < 0.02 and
            @abs(shape.border_color.a - expected.a) < 0.02) return true;
    }
    return false;
}

test "ui renderer: jumping joystick draws its base and knob at the pointer-down centre" {
    const ui_world = @import("world.zig");
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const stick = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(stick, components.Layout{ .position = .absolute, .left = .{ .px = 20 }, .top = .{ .px = 20 }, .width = .{ .px = 100 }, .height = .{ .px = 100 } });
    try world.set(stick, components.Joystick{ .jump = true });
    try world.setParent(stick, root);

    var input = input_mod.InputState.init(testing.allocator);
    defer input.deinit();
    _ = try ui_world.updateWithProviders(testing.allocator, &world, .{ .width = 200, .height = 140 }, .{
        .scroll = input.scrollResolver(),
    });
    _ = input.pointerDown(&world, 70, 40, 0);
    var list = try buildDrawList(testing.allocator, &world, .{ .dp_ratio = 1, .input = &input });
    defer list.deinit();
    try testing.expectEqual(@as(usize, 2), list.shapeCount());
    const base = list.commands.items[0].shape;
    const knob = list.commands.items[1].shape;
    try testing.expectApproxEqAbs(@as(f32, 20), base.rect.x, 0.001);
    try testing.expectApproxEqAbs(@as(f32, -10), base.rect.y, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 100), base.rect.width, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 100), base.rect.height, 0.001);
    // The jumped base is clipped by the viewport/parent clip rather than its own hit rect.
    try testing.expectApproxEqAbs(@as(f32, 0), base.clip.x, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0), base.clip.y, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 200), base.clip.width, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 140), base.clip.height, 0.001);
    // Knob radius is 38% of 50 = 19, centred under the pointer.
    try testing.expectApproxEqAbs(@as(f32, 51), knob.rect.x, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 21), knob.rect.y, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 38), knob.rect.width, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 38), knob.rect.height, 0.001);
}

test "ui renderer: theme draws widget states, range/scroll chrome, and text editing caret/selection/preedit" {
    const ui_world = @import("world.zig");
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const button = try world.spawn();
    const toggle = try world.spawn();
    const range = try world.spawn();
    const field = try world.spawn();
    const scroll = try world.spawn();
    const content = try world.spawn();
    const splitter = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(button, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 10 }, .width = .{ .px = 90 }, .height = .{ .px = 28 } });
    try world.set(button, components.Button{});
    try world.set(toggle, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 44 }, .width = .{ .px = 24 }, .height = .{ .px = 24 } });
    try world.set(toggle, components.Toggle{ .checked = true });
    try world.set(range, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 74 }, .width = .{ .px = 120 }, .height = .{ .px = 20 } });
    try world.set(range, components.Range{ .value = 5, .min = 0, .max = 10 });
    try world.set(field, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 102 }, .width = .{ .px = 140 }, .height = .{ .px = 24 } });
    var text_input = components.TextInput{};
    text_input.setValue("abc");
    try world.set(field, text_input);
    try world.set(scroll, components.Layout{ .position = .absolute, .left = .{ .px = 160 }, .top = .{ .px = 10 }, .width = .{ .px = 90 }, .height = .{ .px = 70 }, .overflow = .hidden });
    try world.set(scroll, components.Scroll{ .vertical = true });
    try world.set(content, components.Layout{ .width = .{ .px = 90 }, .height = .{ .px = 240 } });
    try world.set(splitter, components.Layout{ .position = .absolute, .left = .{ .px = 150 }, .top = .{ .px = 0 }, .width = .{ .px = 8 }, .height = .{ .px = 100 } });
    try world.set(splitter, components.Splitter{});
    try world.setParent(button, root);
    try world.setParent(toggle, root);
    try world.setParent(range, root);
    try world.setParent(field, root);
    try world.setParent(scroll, root);
    try world.setParent(content, scroll);
    try world.setParent(splitter, root);

    var input = input_mod.InputState.init(testing.allocator);
    defer input.deinit();
    _ = try ui_world.updateWithProviders(testing.allocator, &world, .{ .width = 320, .height = 180 }, .{
        .scroll = input.scrollResolver(),
    });
    _ = input.pointerMove(&world, 20, 20);
    _ = input.pointerDown(&world, 20, 20, 0);
    _ = input.pointerUp(&world, 20, 20, 0);
    _ = input.pointerDown(&world, 20, 110, 0);
    _ = input.pointerUp(&world, 20, 110, 0);
    _ = input.textInputUtf8(&world, "de");
    _ = input.keyDown(&world, input_mod.key_letter_base + 0, input_mod.modifier_ctrl);
    input.imeBegin();
    input.imeUpdate("ni");
    _ = input.wheel(&world, 180, 30, 0, 30);
    _ = try ui_world.updateWithProviders(testing.allocator, &world, .{ .width = 320, .height = 180 }, .{
        .scroll = input.scrollResolver(),
    });

    const font_path = "apps/editor/assets/LatoLatin-Regular.ttf";
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, font_path, testing.allocator, .limited(8 * 1024 * 1024));
    defer testing.allocator.free(bytes);
    var fonts = try text_mod.FontProvider.init(testing.allocator, bytes);
    defer fonts.deinit();

    var list = try buildDrawList(testing.allocator, &world, .{
        .dp_ratio = 1,
        .fonts = &fonts,
        .input = &input,
    });
    defer list.deinit();
    const palette = &theme_mod.default;
    try testing.expect(list.shapeCount() >= 12);
    try testing.expect(list.textCount() >= 1);
    try testing.expect(list.glyphs.items.len >= 5);
    try testing.expect(hasShapeColor(&list, palette.selection));
    try testing.expect(hasShapeColor(&list, palette.caret));
    try testing.expect(hasShapeColor(&list, palette.range_fill));
    try testing.expect(hasShapeColor(&list, palette.accent));
    try testing.expect(hasShapeColor(&list, palette.focus_ring));
    try testing.expect(hasShapeColor(&list, palette.scroll_thumb));
    try testing.expect(hasShapeColor(&list, palette.splitter));
}
