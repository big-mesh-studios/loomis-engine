//! Pure, deterministic UI layout engine.
//!
//! The engine knows nothing about ECS, rendering, or platform input. Callers build a `Tree`
//! of nodes with explicit child slices (sibling order follows slice order), a logical
//! viewport size, and an optional leaf-content measurement callback. `compute` returns
//! resolved logical-pixel rectangles and clip rectangles for the same node indices.
//!
//! Coordinates are top-left origin logical pixels relative to the viewport. `width` and
//! `height` size a node's border box (including padding), matching a border-box mental model
//! without CSS cascade or selectors. Sizing supports `auto`, `px`, `%`, `vw`, and `vh`.
//! Absolute nodes can use edge insets or normalized anchors plus a logical-pixel offset.

const std = @import("std");

const Allocator = std.mem.Allocator;
pub const NodeIndex = u32;

pub const Size = struct {
    width: f32 = 0,
    height: f32 = 0,
};

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    width: f32 = 0,
    height: f32 = 0,

    pub fn right(self: Rect) f32 {
        return self.x + self.width;
    }

    pub fn bottom(self: Rect) f32 {
        return self.y + self.height;
    }

    pub fn contains(self: Rect, point_x: f32, point_y: f32) bool {
        return point_x >= self.x and point_y >= self.y and point_x < self.right() and point_y < self.bottom();
    }

    pub fn intersect(a: Rect, b: Rect) Rect {
        const x0 = @max(a.x, b.x);
        const y0 = @max(a.y, b.y);
        const x1 = @min(a.right(), b.right());
        const y1 = @min(a.bottom(), b.bottom());
        if (x1 <= x0 or y1 <= y0) return .{ .x = x0, .y = y0 };
        return .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0 };
    }
};

pub const Length = union(enum) {
    auto,
    px: f32,
    percent: f32,
    vw: f32,
    vh: f32,
};

pub const Edges = struct {
    left: Length = .{ .px = 0 },
    right: Length = .{ .px = 0 },
    top: Length = .{ .px = 0 },
    bottom: Length = .{ .px = 0 },
};

pub const FlexDirection = enum { row, column };
pub const JustifyContent = enum { flex_start, flex_end, center, space_between, space_around, space_evenly };
pub const Align = enum { stretch, flex_start, flex_end, center };
pub const AlignSelf = enum { auto, stretch, flex_start, flex_end, center };
pub const Position = enum { relative, absolute };
pub const Overflow = enum { visible, hidden };

pub const Layout = struct {
    position: Position = .relative,
    width: Length = .auto,
    height: Length = .auto,
    min_width: Length = .auto,
    max_width: Length = .auto,
    min_height: Length = .auto,
    max_height: Length = .auto,
    flex_direction: FlexDirection = .row,
    justify_content: JustifyContent = .flex_start,
    align_items: Align = .stretch,
    align_self: AlignSelf = .auto,
    flex_grow: f32 = 0,
    flex_shrink: f32 = 1,
    flex_basis: Length = .auto,
    padding: Edges = .{},
    margin: Edges = .{},
    /// Main-axis gap in logical pixels.
    gap: f32 = 0,
    left: Length = .auto,
    right: Length = .auto,
    top: Length = .auto,
    bottom: Length = .auto,
    /// Normalized placement when neither start nor end inset is set on an axis.
    anchor: [2]f32 = .{ 0, 0 },
    /// Logical-pixel offset added to anchor placement.
    offset: [2]f32 = .{ 0, 0 },
    overflow: Overflow = .visible,
    visible: bool = true,
};

pub const Node = struct {
    layout: Layout = .{},
    /// Transient scroll offset supplied by the UI host; shifts child placement without
    /// changing this node's own border box or clip rectangle.
    scroll: [2]f32 = .{ 0, 0 },
    children: []const NodeIndex = &.{},
};

pub const Constraints = struct {
    max_width: f32 = std.math.inf(f32),
    max_height: f32 = std.math.inf(f32),
};

pub const MeasureFn = *const fn (context: ?*anyopaque, node: NodeIndex, constraints: Constraints) Size;

pub const Measure = struct {
    context: ?*anyopaque = null,
    callback: MeasureFn,
};

pub const Tree = struct {
    nodes: []const Node,
    roots: []const NodeIndex,
    measure: ?Measure = null,
};

pub const NodeResult = struct {
    rect: Rect = .{},
    content_rect: Rect = .{},
    clip: Rect = .{},
    laid_out: bool = false,
    visible: bool = false,
};

pub const Results = struct {
    allocator: Allocator,
    viewport: Size,
    nodes: []NodeResult,

    pub fn deinit(self: *Results) void {
        self.allocator.free(self.nodes);
        self.* = undefined;
    }

    pub fn isLaidOut(self: *const Results, index: NodeIndex) bool {
        const i: usize = @intCast(index);
        if (i >= self.nodes.len) return false;
        return self.nodes[i].laid_out;
    }

    pub fn rectOf(self: *const Results, index: NodeIndex) Rect {
        const i: usize = @intCast(index);
        if (i >= self.nodes.len or !self.nodes[i].laid_out) return .{};
        return self.nodes[i].rect;
    }

    pub fn contentRectOf(self: *const Results, index: NodeIndex) Rect {
        const i: usize = @intCast(index);
        if (i >= self.nodes.len or !self.nodes[i].laid_out) return .{};
        return self.nodes[i].content_rect;
    }

    pub fn clipOf(self: *const Results, index: NodeIndex) Rect {
        const i: usize = @intCast(index);
        if (i >= self.nodes.len or !self.nodes[i].laid_out) return .{};
        return self.nodes[i].clip;
    }
};

const Insets = struct {
    left: f32 = 0,
    right: f32 = 0,
    top: f32 = 0,
    bottom: f32 = 0,
};

const Engine = struct {
    allocator: Allocator,
    tree: Tree,
    viewport: Size,
    results: []NodeResult,

    fn node(self: *const Engine, index: NodeIndex) *const Node {
        return &self.tree.nodes[@intCast(index)];
    }

    fn finiteOrZero(value: f32) f32 {
        return if (std.math.isFinite(value)) value else 0;
    }

    fn nonNegative(value: f32) f32 {
        return @max(finiteOrZero(value), 0);
    }

    fn isAuto(length: Length) bool {
        return switch (length) {
            .auto => true,
            else => false,
        };
    }

    fn resolve(self: *const Engine, length: Length, parent_size: f32) ?f32 {
        return switch (length) {
            .auto => null,
            .px => |value| finiteOrZero(value),
            .percent => |value| finiteOrZero(parent_size * value / 100.0),
            .vw => |value| finiteOrZero(self.viewport.width * value / 100.0),
            .vh => |value| finiteOrZero(self.viewport.height * value / 100.0),
        };
    }

    fn resolveEdges(self: *const Engine, edges: Edges, parent: Size) Insets {
        return .{
            .left = self.resolve(edges.left, parent.width) orelse 0,
            .right = self.resolve(edges.right, parent.width) orelse 0,
            .top = self.resolve(edges.top, parent.height) orelse 0,
            .bottom = self.resolve(edges.bottom, parent.height) orelse 0,
        };
    }

    fn resolvePadding(self: *const Engine, edges: Edges, parent: Size) Insets {
        const raw = self.resolveEdges(edges, parent);
        return .{
            .left = @max(raw.left, 0),
            .right = @max(raw.right, 0),
            .top = @max(raw.top, 0),
            .bottom = @max(raw.bottom, 0),
        };
    }

    fn clampAxis(
        self: *const Engine,
        value: f32,
        min_length: Length,
        max_length: Length,
        parent_size: f32,
    ) f32 {
        const v = finiteOrZero(value);
        const min_value = @max(self.resolve(min_length, parent_size) orelse 0, 0);
        const max_value = if (self.resolve(max_length, parent_size)) |raw| @max(raw, 0) else std.math.inf(f32);
        if (max_value < min_value) return min_value;
        return std.math.clamp(v, min_value, max_value);
    }

    fn gapOf(layout: *const Layout) f32 {
        return nonNegative(layout.gap);
    }

    fn measureNode(self: *const Engine, index: NodeIndex, containing: Size) Size {
        const layout = &self.node(index).layout;
        if (!layout.visible) return .{};

        const padding = self.resolvePadding(layout.padding, containing);
        const explicit_w = self.resolve(layout.width, containing.width);
        const explicit_h = self.resolve(layout.height, containing.height);
        const inner_avail_w = @max(0, (explicit_w orelse containing.width) - padding.left - padding.right);
        const inner_avail_h = @max(0, (explicit_h orelse containing.height) - padding.top - padding.bottom);
        const content_avail = Size{ .width = inner_avail_w, .height = inner_avail_h };

        var flow_count: usize = 0;
        var sum_main: f32 = 0;
        var max_cross: f32 = 0;
        const row = layout.flex_direction == .row;
        const main_parent = if (row) content_avail.width else content_avail.height;

        for (self.node(index).children) |child_index| {
            const child = self.node(child_index);
            if (!child.layout.visible or child.layout.position == .absolute) continue;
            flow_count += 1;

            const measured = self.measureNode(child_index, content_avail);
            const margins = self.resolveEdges(child.layout.margin, content_avail);
            const base_main = if (isAuto(child.layout.flex_basis))
                (if (row) measured.width else measured.height)
            else blk: {
                const raw = self.resolve(child.layout.flex_basis, main_parent) orelse 0;
                const min_len = if (row) child.layout.min_width else child.layout.min_height;
                const max_len = if (row) child.layout.max_width else child.layout.max_height;
                break :blk self.clampAxis(raw, min_len, max_len, main_parent);
            };
            const main_margins = if (row) margins.left + margins.right else margins.top + margins.bottom;
            const cross_margins = if (row) margins.top + margins.bottom else margins.left + margins.right;
            const cross_size = if (row) measured.height else measured.width;
            sum_main += base_main + main_margins;
            max_cross = @max(max_cross, cross_size + cross_margins);
        }

        var content_w: f32 = 0;
        var content_h: f32 = 0;
        if (flow_count == 0) {
            if (self.tree.measure) |measure| {
                const measured = measure.callback(measure.context, index, .{
                    .max_width = inner_avail_w,
                    .max_height = inner_avail_h,
                });
                content_w = nonNegative(measured.width);
                content_h = nonNegative(measured.height);
            }
        } else {
            const gaps = gapOf(layout) * @as(f32, @floatFromInt(flow_count - 1));
            const main = sum_main + gaps;
            if (row) {
                content_w = main;
                content_h = max_cross;
            } else {
                content_w = max_cross;
                content_h = main;
            }
        }

        const desired_w = explicit_w orelse (content_w + padding.left + padding.right);
        const desired_h = explicit_h orelse (content_h + padding.top + padding.bottom);
        return .{
            .width = self.clampAxis(desired_w, layout.min_width, layout.max_width, containing.width),
            .height = self.clampAxis(desired_h, layout.min_height, layout.max_height, containing.height),
        };
    }
};

pub fn compute(allocator: Allocator, tree: Tree, viewport: Size) !Results {
    const vp = Size{
        .width = Engine.nonNegative(viewport.width),
        .height = Engine.nonNegative(viewport.height),
    };
    try validateTree(allocator, tree);

    const results = try allocator.alloc(NodeResult, tree.nodes.len);
    errdefer allocator.free(results);
    for (results) |*result| result.* = .{};

    var engine = Engine{
        .allocator = allocator,
        .tree = tree,
        .viewport = vp,
        .results = results,
    };
    for (tree.roots) |root| try layoutRoot(&engine, root);
    return .{ .allocator = allocator, .viewport = vp, .nodes = results };
}

fn validateTree(allocator: Allocator, tree: Tree) !void {
    if (tree.nodes.len == 0) {
        if (tree.roots.len != 0) return error.InvalidTree;
        return;
    }
    const states = try allocator.alloc(u8, tree.nodes.len);
    defer allocator.free(states);
    @memset(states, 0);
    for (tree.roots) |root| try validateVisit(tree, states, root);
}

fn validateVisit(tree: Tree, states: []u8, index: NodeIndex) !void {
    const i: usize = @intCast(index);
    if (i >= tree.nodes.len) return error.InvalidTree;
    if (states[i] == 1 or states[i] == 2) return error.InvalidTree;
    states[i] = 1;
    for (tree.nodes[i].children) |child| try validateVisit(tree, states, child);
    states[i] = 2;
}

fn clampLimits(value: f32, min_value: f32, max_value: f32) f32 {
    const v = Engine.finiteOrZero(value);
    if (max_value < min_value) return min_value;
    return std.math.clamp(v, min_value, max_value);
}

fn effectiveAlign(child: *const Node, parent_align: Align) Align {
    return switch (child.layout.align_self) {
        .auto => parent_align,
        .stretch => .stretch,
        .flex_start => .flex_start,
        .flex_end => .flex_end,
        .center => .center,
    };
}

fn applyRelativeOffset(
    engine: *const Engine,
    layout: *const Layout,
    rect: *Rect,
    parent: Size,
) void {
    if (layout.position != .relative) return;
    const left = engine.resolve(layout.left, parent.width);
    const right = engine.resolve(layout.right, parent.width);
    const top = engine.resolve(layout.top, parent.height);
    const bottom = engine.resolve(layout.bottom, parent.height);
    if (left) |value| {
        rect.x += value;
    } else if (right) |value| {
        rect.x -= value;
    }
    if (top) |value| {
        rect.y += value;
    } else if (bottom) |value| {
        rect.y -= value;
    }
}

fn absoluteRect(engine: *const Engine, index: NodeIndex, cb: Rect, cb_size: Size) Rect {
    const layout = &engine.node(index).layout;
    const margins = engine.resolveEdges(layout.margin, cb_size);
    const left = engine.resolve(layout.left, cb.width);
    const right = engine.resolve(layout.right, cb.width);
    const top = engine.resolve(layout.top, cb.height);
    const bottom = engine.resolve(layout.bottom, cb.height);

    const measured = engine.measureNode(index, cb_size);
    var width = measured.width;
    if (Engine.isAuto(layout.width) and left != null and right != null) {
        const stretch = @max(0, cb.width - left.? - right.? - margins.left - margins.right);
        width = engine.clampAxis(
            stretch,
            layout.min_width,
            layout.max_width,
            cb.width,
        );
    }
    var height = measured.height;
    if (Engine.isAuto(layout.height) and top != null and bottom != null) {
        const stretch = @max(0, cb.height - top.? - bottom.? - margins.top - margins.bottom);
        height = engine.clampAxis(
            stretch,
            layout.min_height,
            layout.max_height,
            cb.height,
        );
    }

    const x = if (left) |value|
        cb.x + value + margins.left
    else if (right) |value|
        cb.right() - value - width - margins.right
    else blk: {
        const free_width = cb.width - margins.left - margins.right - width;
        break :blk cb.x + margins.left + layout.anchor[0] * free_width + layout.offset[0];
    };

    const y = if (top) |value|
        cb.y + value + margins.top
    else if (bottom) |value|
        cb.bottom() - value - height - margins.bottom
    else blk: {
        const free_height = cb.height - margins.top - margins.bottom - height;
        break :blk cb.y + margins.top + layout.anchor[1] * free_height + layout.offset[1];
    };

    return .{ .x = x, .y = y, .width = width, .height = height };
}

const FlowItem = struct {
    index: NodeIndex,
    margin_main_start: f32,
    margin_main_end: f32,
    margin_cross_start: f32,
    margin_cross_end: f32,
    size_main: f32,
    base_main: f32,
    min_main: f32,
    max_main: f32,
    min_cross: f32,
    max_cross: f32,
    size_cross: f32,
    grow: f32,
    shrink: f32,
    stretch_cross: bool,
    cross_align: Align,
};

fn distributeFlex(items: []FlowItem, container_main: f32, gap_total: f32) void {
    const eps: f32 = 0.0001;
    var used: f32 = gap_total;
    for (items) |item| {
        used += item.margin_main_start + item.margin_main_end + item.size_main;
    }
    const free = container_main - used;
    if (free > eps) {
        var remaining = free;
        var iteration: usize = 0;
        while (remaining > eps and iteration <= items.len) : (iteration += 1) {
            var total_weight: f32 = 0;
            for (items) |item| {
                if (item.grow > 0 and item.size_main < item.max_main - eps) {
                    total_weight += item.grow;
                }
            }
            if (total_weight <= eps) break;
            var consumed: f32 = 0;
            for (items) |*item| {
                if (!(item.grow > 0 and item.size_main < item.max_main - eps)) continue;
                const share = remaining * (item.grow / total_weight);
                const target = @min(item.size_main + share, item.max_main);
                const delta = target - item.size_main;
                if (delta > 0) {
                    item.size_main = target;
                    consumed += delta;
                }
            }
            if (consumed <= eps) break;
            remaining -= consumed;
        }
    } else if (free < -eps) {
        var remaining = -free;
        var iteration: usize = 0;
        while (remaining > eps and iteration <= items.len) : (iteration += 1) {
            var total_weight: f32 = 0;
            for (items) |item| {
                const weight = item.shrink * item.base_main;
                if (weight > eps and item.size_main > item.min_main + eps) {
                    total_weight += weight;
                }
            }
            if (total_weight <= eps) break;
            var consumed: f32 = 0;
            for (items) |*item| {
                const weight = item.shrink * item.base_main;
                if (!(weight > eps and item.size_main > item.min_main + eps)) continue;
                const share = remaining * (weight / total_weight);
                const target = @max(item.size_main - share, item.min_main);
                const delta = item.size_main - target;
                if (delta > 0) {
                    item.size_main = target;
                    consumed += delta;
                }
            }
            if (consumed <= eps) break;
            remaining -= consumed;
        }
    }
}

fn layoutRoot(engine: *Engine, root: NodeIndex) !void {
    const layout = &engine.node(root).layout;
    if (!layout.visible) return;
    const viewport_size = engine.viewport;
    const viewport_rect = Rect{
        .width = viewport_size.width,
        .height = viewport_size.height,
    };

    if (layout.position == .absolute) {
        const rect = absoluteRect(engine, root, viewport_rect, viewport_size);
        try arrangeNode(engine, root, rect, viewport_rect, viewport_size);
        return;
    }

    const margins = engine.resolveEdges(layout.margin, viewport_size);
    const measured = engine.measureNode(root, viewport_size);
    var rect = Rect{
        .x = margins.left,
        .y = margins.top,
        .width = measured.width,
        .height = measured.height,
    };
    applyRelativeOffset(engine, layout, &rect, viewport_size);
    try arrangeNode(engine, root, rect, viewport_rect, viewport_size);
}

fn arrangeNode(
    engine: *Engine,
    index: NodeIndex,
    rect: Rect,
    parent_clip: Rect,
    containing: Size,
) !void {
    const layout = &engine.node(index).layout;
    if (!layout.visible) return;

    const result = &engine.results[@intCast(index)];
    result.laid_out = true;
    result.visible = true;
    result.rect = rect;
    result.clip = parent_clip;

    const padding = engine.resolvePadding(layout.padding, containing);
    const content = Rect{
        .x = rect.x + padding.left,
        .y = rect.y + padding.top,
        .width = @max(0, rect.width - padding.left - padding.right),
        .height = @max(0, rect.height - padding.top - padding.bottom),
    };
    result.content_rect = content;

    const child_clip = if (layout.overflow == .hidden)
        Rect.intersect(parent_clip, rect)
    else
        parent_clip;
    const content_size = Size{ .width = content.width, .height = content.height };
    const row = layout.flex_direction == .row;
    const parent_main = if (row) content.width else content.height;
    const parent_cross = if (row) content.height else content.width;

    var flow_count: usize = 0;
    for (engine.node(index).children) |child_index| {
        const child = engine.node(child_index);
        if (!child.layout.visible or child.layout.position == .absolute) continue;
        flow_count += 1;
    }

    if (flow_count > 0) {
        const items = try engine.allocator.alloc(FlowItem, flow_count);
        defer engine.allocator.free(items);
        var item_cursor: usize = 0;
        for (engine.node(index).children) |child_index| {
            const child = engine.node(child_index);
            if (!child.layout.visible or child.layout.position == .absolute) continue;

            const measured = engine.measureNode(child_index, content_size);
            const margins = engine.resolveEdges(child.layout.margin, content_size);
            const min_main_len = if (row) child.layout.min_width else child.layout.min_height;
            const max_main_len = if (row) child.layout.max_width else child.layout.max_height;
            const min_cross_len = if (row) child.layout.min_height else child.layout.min_width;
            const max_cross_len = if (row) child.layout.max_height else child.layout.max_width;
            const min_main = @max(engine.resolve(min_main_len, parent_main) orelse 0, 0);
            const max_main = if (engine.resolve(max_main_len, parent_main)) |value| @max(value, 0) else std.math.inf(f32);
            const min_cross = @max(engine.resolve(min_cross_len, parent_cross) orelse 0, 0);
            const max_cross = if (engine.resolve(max_cross_len, parent_cross)) |value| @max(value, 0) else std.math.inf(f32);

            var size_main = if (row) measured.width else measured.height;
            if (!Engine.isAuto(child.layout.flex_basis)) {
                const basis = engine.resolve(child.layout.flex_basis, parent_main) orelse size_main;
                size_main = clampLimits(basis, min_main, max_main);
            } else {
                size_main = clampLimits(size_main, min_main, max_main);
            }
            var size_cross = if (row) measured.height else measured.width;
            size_cross = clampLimits(size_cross, min_cross, max_cross);

            items[item_cursor] = .{
                .index = child_index,
                .margin_main_start = if (row) margins.left else margins.top,
                .margin_main_end = if (row) margins.right else margins.bottom,
                .margin_cross_start = if (row) margins.top else margins.left,
                .margin_cross_end = if (row) margins.bottom else margins.right,
                .size_main = size_main,
                .base_main = size_main,
                .min_main = min_main,
                .max_main = max_main,
                .min_cross = min_cross,
                .max_cross = max_cross,
                .size_cross = size_cross,
                .grow = @max(Engine.finiteOrZero(child.layout.flex_grow), 0),
                .shrink = @max(Engine.finiteOrZero(child.layout.flex_shrink), 0),
                .stretch_cross = Engine.isAuto(if (row) child.layout.height else child.layout.width),
                .cross_align = effectiveAlign(child, layout.align_items),
            };
            item_cursor += 1;
        }

        const base_gap = Engine.gapOf(layout);
        const gap_total = base_gap * @as(f32, @floatFromInt(flow_count - 1));
        distributeFlex(items, parent_main, gap_total);

        var used_main = gap_total;
        for (items) |item| {
            used_main += item.margin_main_start + item.margin_main_end + item.size_main;
        }
        const free_main = parent_main - used_main;
        var leading: f32 = 0;
        var extra_gap: f32 = 0;
        switch (layout.justify_content) {
            .flex_start => {},
            .flex_end => leading = free_main,
            .center => leading = free_main * 0.5,
            .space_between => {
                if (flow_count > 1 and free_main > 0) {
                    extra_gap = free_main / @as(f32, @floatFromInt(flow_count - 1));
                }
            },
            .space_around => {
                if (free_main > 0) {
                    const extra = free_main / @as(f32, @floatFromInt(flow_count));
                    leading = extra * 0.5;
                    extra_gap = extra;
                }
            },
            .space_evenly => {
                if (free_main > 0) {
                    const extra = free_main / @as(f32, @floatFromInt(flow_count + 1));
                    leading = extra;
                    extra_gap = extra;
                }
            },
        }

        const main_start = if (row) content.x else content.y;
        const cross_start = if (row) content.y else content.x;
        var main_cursor = main_start + leading;
        for (items) |item| {
            main_cursor += item.margin_main_start;
            const child_main = main_cursor;
            main_cursor += item.size_main + item.margin_main_end + base_gap + extra_gap;

            var cross_size = item.size_cross;
            if (item.cross_align == .stretch and item.stretch_cross) {
                const available_cross = @max(0, parent_cross - item.margin_cross_start - item.margin_cross_end);
                cross_size = clampLimits(available_cross, item.min_cross, item.max_cross);
            }
            const cross_pos = switch (item.cross_align) {
                .flex_start, .stretch => cross_start + item.margin_cross_start,
                .flex_end => cross_start + parent_cross - item.margin_cross_end - cross_size,
                .center => cross_start + item.margin_cross_start +
                    (parent_cross - item.margin_cross_start - item.margin_cross_end - cross_size) * 0.5,
            };
            var child_rect = if (row)
                Rect{ .x = child_main, .y = cross_pos, .width = item.size_main, .height = cross_size }
            else
                Rect{ .x = cross_pos, .y = child_main, .width = cross_size, .height = item.size_main };

            applyRelativeOffset(engine, &engine.node(item.index).layout, &child_rect, content_size);
            child_rect.x -= engine.node(index).scroll[0];
            child_rect.y -= engine.node(index).scroll[1];
            try arrangeNode(engine, item.index, child_rect, child_clip, content_size);
        }
    }

    const scroll = engine.node(index).scroll;
    for (engine.node(index).children) |child_index| {
        const child = engine.node(child_index);
        if (!child.layout.visible or child.layout.position != .absolute) continue;
        const cb_size = Size{ .width = rect.width, .height = rect.height };
        var child_rect = absoluteRect(engine, child_index, rect, cb_size);
        child_rect.x -= scroll[0];
        child_rect.y -= scroll[1];
        try arrangeNode(engine, child_index, child_rect, child_clip, cb_size);
    }
}

const testing = std.testing;

fn expectRectClose(expected: Rect, actual: Rect) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 0.001);
    try testing.expectApproxEqAbs(expected.y, actual.y, 0.001);
    try testing.expectApproxEqAbs(expected.width, actual.width, 0.001);
    try testing.expectApproxEqAbs(expected.height, actual.height, 0.001);
}

test "layout: viewport root, padding, gap, and row alignment" {
    const nodes = [_]Node{
        .{
            .layout = .{
                .width = .{ .percent = 100 },
                .height = .{ .percent = 100 },
                .flex_direction = .row,
                .padding = .{
                    .left = .{ .px = 10 },
                    .right = .{ .px = 10 },
                    .top = .{ .px = 20 },
                    .bottom = .{ .px = 20 },
                },
                .gap = 5,
                .align_items = .center,
            },
            .children = &.{ 1, 2 },
        },
        .{ .layout = .{ .width = .{ .px = 100 }, .height = .{ .px = 40 } } },
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 20 } } },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 0, .y = 0, .width = 400, .height = 200 }, results.rectOf(0));
    try expectRectClose(.{ .x = 10, .y = 20, .width = 380, .height = 160 }, results.contentRectOf(0));
    try expectRectClose(.{ .x = 10, .y = 80, .width = 100, .height = 40 }, results.rectOf(1));
    try expectRectClose(.{ .x = 115, .y = 90, .width = 50, .height = 20 }, results.rectOf(2));
    try expectRectClose(.{ .x = 0, .y = 0, .width = 400, .height = 200 }, results.clipOf(2));
}

test "layout: flex grow stops at max width" {
    const nodes = [_]Node{
        .{
            .layout = .{ .width = .{ .px = 300 }, .height = .{ .px = 100 }, .gap = 10 },
            .children = &.{ 1, 2, 3 },
        },
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 20 }, .flex_grow = 1, .max_width = .{ .px = 80 } } },
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 20 }, .flex_grow = 2 } },
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 20 } } },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 0, .y = 0, .width = 80, .height = 20 }, results.rectOf(1));
    try expectRectClose(.{ .x = 90, .y = 0, .width = 150, .height = 20 }, results.rectOf(2));
    try expectRectClose(.{ .x = 250, .y = 0, .width = 50, .height = 20 }, results.rectOf(3));
}

test "layout: flex shrink respects min width" {
    const nodes = [_]Node{
        .{
            .layout = .{ .width = .{ .px = 150 }, .height = .{ .px = 50 } },
            .children = &.{ 1, 2 },
        },
        .{ .layout = .{ .width = .{ .px = 100 }, .height = .{ .px = 10 }, .min_width = .{ .px = 90 } } },
        .{ .layout = .{ .width = .{ .px = 100 }, .height = .{ .px = 10 } } },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 0, .y = 0, .width = 90, .height = 10 }, results.rectOf(1));
    try expectRectClose(.{ .x = 90, .y = 0, .width = 60, .height = 10 }, results.rectOf(2));
}

test "layout: column justify space-between and cross-end alignment" {
    const nodes = [_]Node{
        .{
            .layout = .{
                .width = .{ .px = 200 },
                .height = .{ .px = 100 },
                .flex_direction = .column,
                .justify_content = .space_between,
                .align_items = .flex_end,
                .padding = .{
                    .left = .{ .px = 10 },
                    .right = .{ .px = 10 },
                    .top = .{ .px = 10 },
                    .bottom = .{ .px = 10 },
                },
            },
            .children = &.{ 1, 2 },
        },
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 20 } } },
        .{ .layout = .{ .width = .{ .px = 30 }, .height = .{ .px = 30 } } },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 140, .y = 10, .width = 50, .height = 20 }, results.rectOf(1));
    try expectRectClose(.{ .x = 160, .y = 60, .width = 30, .height = 30 }, results.rectOf(2));
}

test "layout: absolute right/bottom reflows with viewport size" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } }, .children = &.{1} },
        .{ .layout = .{ .position = .absolute, .width = .{ .px = 80 }, .height = .{ .px = 40 }, .right = .{ .px = 10 }, .bottom = .{ .px = 20 } } },
    };
    const roots = [_]NodeIndex{0};

    var small = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 320, .height = 240 });
    defer small.deinit();
    try expectRectClose(.{ .x = 230, .y = 180, .width = 80, .height = 40 }, small.rectOf(1));

    var large = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 640, .height = 480 });
    defer large.deinit();
    try expectRectClose(.{ .x = 550, .y = 420, .width = 80, .height = 40 }, large.rectOf(1));
}

test "layout: normalized anchor plus offset reflows with viewport size" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } }, .children = &.{1} },
        .{
            .layout = .{
                .position = .absolute,
                .width = .{ .px = 100 },
                .height = .{ .px = 50 },
                .anchor = .{ 1, 1 },
                .offset = .{ -10, -10 },
            },
        },
    };
    const roots = [_]NodeIndex{0};

    var small = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 400, .height = 300 });
    defer small.deinit();
    try expectRectClose(.{ .x = 290, .y = 240, .width = 100, .height = 50 }, small.rectOf(1));

    var large = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 800, .height = 600 });
    defer large.deinit();
    try expectRectClose(.{ .x = 690, .y = 540, .width = 100, .height = 50 }, large.rectOf(1));
}

test "layout: absolute edge insets stretch auto size and win over anchors" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .px = 300 }, .height = .{ .px = 200 } }, .children = &.{ 1, 2 } },
        .{
            .layout = .{
                .position = .absolute,
                .left = .{ .px = 10 },
                .right = .{ .px = 20 },
                .top = .{ .px = 5 },
                .bottom = .{ .px = 15 },
            },
        },
        .{
            .layout = .{
                .position = .absolute,
                .left = .{ .px = 10 },
                .right = .{ .px = 20 },
                .top = .{ .px = 5 },
                .bottom = .{ .px = 15 },
                .width = .{ .px = 100 },
                .height = .{ .px = 50 },
            },
        },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 10, .y = 5, .width = 270, .height = 180 }, results.rectOf(1));
    try expectRectClose(.{ .x = 10, .y = 5, .width = 100, .height = 50 }, results.rectOf(2));
}

const TestMeasureContext = struct {
    sizes: []const Size,
    calls: usize = 0,
    last_constraints: Constraints = .{},
};

fn testMeasure(context: ?*anyopaque, node: NodeIndex, constraints: Constraints) Size {
    const ctx: *TestMeasureContext = @ptrCast(@alignCast(context.?));
    ctx.calls += 1;
    ctx.last_constraints = constraints;
    const index: usize = @intCast(node);
    if (index >= ctx.sizes.len) return .{};
    return ctx.sizes[index];
}

test "layout: auto container sizes from measured leaf children" {
    const nodes = [_]Node{
        .{
            .layout = .{
                .flex_direction = .row,
                .padding = .{
                    .left = .{ .px = 5 },
                    .right = .{ .px = 5 },
                    .top = .{ .px = 5 },
                    .bottom = .{ .px = 5 },
                },
                .gap = 10,
                .align_items = .flex_start,
            },
            .children = &.{ 1, 2 },
        },
        .{},
        .{},
    };
    const sizes = [_]Size{ .{}, .{ .width = 40, .height = 20 }, .{ .width = 30, .height = 25 } };
    var measure_ctx = TestMeasureContext{ .sizes = sizes[0..] };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{
        .nodes = nodes[0..],
        .roots = roots[0..],
        .measure = .{ .context = &measure_ctx, .callback = testMeasure },
    }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 0, .y = 0, .width = 90, .height = 35 }, results.rectOf(0));
    try expectRectClose(.{ .x = 5, .y = 5, .width = 80, .height = 25 }, results.contentRectOf(0));
    try expectRectClose(.{ .x = 5, .y = 5, .width = 40, .height = 20 }, results.rectOf(1));
    try expectRectClose(.{ .x = 55, .y = 5, .width = 30, .height = 25 }, results.rectOf(2));
    try testing.expect(measure_ctx.calls > 0);
    try testing.expectApproxEqAbs(@as(f32, 80), measure_ctx.last_constraints.max_width, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 25), measure_ctx.last_constraints.max_height, 0.001);
}

test "layout: stretch alignment resizes auto cross axis child" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .px = 200 }, .height = .{ .px = 100 } }, .children = &.{1} },
        .{},
    };
    const sizes = [_]Size{ .{}, .{ .width = 40, .height = 20 } };
    var measure_ctx = TestMeasureContext{ .sizes = sizes[0..] };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{
        .nodes = nodes[0..],
        .roots = roots[0..],
        .measure = .{ .context = &measure_ctx, .callback = testMeasure },
    }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 0, .y = 0, .width = 40, .height = 100 }, results.rectOf(1));
}

test "layout: leaf root uses measure callback" {
    const nodes = [_]Node{.{}};
    const sizes = [_]Size{.{ .width = 120, .height = 30 }};
    var measure_ctx = TestMeasureContext{ .sizes = sizes[0..] };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{
        .nodes = nodes[0..],
        .roots = roots[0..],
        .measure = .{ .context = &measure_ctx, .callback = testMeasure },
    }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 0, .y = 0, .width = 120, .height = 30 }, results.rectOf(0));
    try testing.expect(measure_ctx.calls > 0);
}

test "layout: relative offsets shift without moving siblings" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .px = 300 }, .height = .{ .px = 100 } }, .children = &.{ 1, 2 } },
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 20 }, .left = .{ .px = 10 }, .top = .{ .px = 5 } } },
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 20 } } },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 10, .y = 5, .width = 50, .height = 20 }, results.rectOf(1));
    try expectRectClose(.{ .x = 50, .y = 0, .width = 50, .height = 20 }, results.rectOf(2));
}

test "layout: overflow hidden clips descendants to the node rect" {
    const nodes = [_]Node{
        .{
            .layout = .{
                .width = .{ .px = 120 },
                .height = .{ .px = 80 },
                .margin = .{
                    .left = .{ .px = 10 },
                    .top = .{ .px = 10 },
                },
                .overflow = .hidden,
            },
            .children = &.{1},
        },
        .{ .layout = .{ .position = .absolute, .left = .{ .px = 100 }, .top = .{ .px = 50 }, .width = .{ .px = 100 }, .height = .{ .px = 100 } } },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 200, .height = 100 });
    defer results.deinit();

    try expectRectClose(.{ .x = 10, .y = 10, .width = 120, .height = 80 }, results.rectOf(0));
    try expectRectClose(.{ .x = 0, .y = 0, .width = 200, .height = 100 }, results.clipOf(0));
    try expectRectClose(.{ .x = 110, .y = 60, .width = 100, .height = 100 }, results.rectOf(1));
    try expectRectClose(.{ .x = 10, .y = 10, .width = 120, .height = 80 }, results.clipOf(1));
}

test "layout: visible overflow keeps viewport clip only" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .px = 120 }, .height = .{ .px = 80 } }, .children = &.{1} },
        .{ .layout = .{ .position = .absolute, .left = .{ .px = 100 }, .top = .{ .px = 50 }, .width = .{ .px = 100 }, .height = .{ .px = 100 } } },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 200, .height = 100 });
    defer results.deinit();

    try expectRectClose(.{ .x = 100, .y = 50, .width = 100, .height = 100 }, results.rectOf(1));
    try expectRectClose(.{ .x = 0, .y = 0, .width = 200, .height = 100 }, results.clipOf(1));
}

test "layout: hidden nodes are excluded from flow and results" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .px = 100 }, .height = .{ .px = 100 } }, .children = &.{ 1, 2 } },
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 20 }, .visible = false } },
        .{ .layout = .{ .width = .{ .px = 30 }, .height = .{ .px = 20 } } },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 100, .height = 100 });
    defer results.deinit();

    try testing.expect(!results.isLaidOut(1));
    try expectRectClose(.{}, results.rectOf(1));
    try expectRectClose(.{ .x = 0, .y = 0, .width = 30, .height = 20 }, results.rectOf(2));
}

test "layout: viewport units, percentages, and min/max clamps" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .vw = 50 }, .height = .{ .vh = 25 } }, .children = &.{1} },
        .{
            .layout = .{
                .position = .absolute,
                .width = .{ .percent = 50 },
                .height = .{ .px = 10 },
                .max_width = .{ .px = 80 },
                .min_height = .{ .px = 20 },
            },
        },
    };
    const roots = [_]NodeIndex{0};
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 400, .height = 200 });
    defer results.deinit();

    try expectRectClose(.{ .x = 0, .y = 0, .width = 200, .height = 50 }, results.rectOf(0));
    try expectRectClose(.{ .x = 0, .y = 0, .width = 80, .height = 20 }, results.rectOf(1));
}

test "layout: independent roots and absolute root against viewport" {
    const nodes = [_]Node{
        .{ .layout = .{ .width = .{ .px = 50 }, .height = .{ .px = 40 } } },
        .{ .layout = .{ .position = .absolute, .width = .{ .px = 20 }, .height = .{ .px = 10 }, .right = .{ .px = 5 }, .bottom = .{ .px = 5 } } },
    };
    const roots = [_]NodeIndex{ 0, 1 };
    var results = try compute(testing.allocator, .{ .nodes = nodes[0..], .roots = roots[0..] }, .{ .width = 200, .height = 100 });
    defer results.deinit();

    try expectRectClose(.{ .x = 0, .y = 0, .width = 50, .height = 40 }, results.rectOf(0));
    try expectRectClose(.{ .x = 175, .y = 85, .width = 20, .height = 10 }, results.rectOf(1));
}

test "layout: invalid trees are rejected" {
    const roots = [_]NodeIndex{0};

    const out_of_range = [_]Node{.{ .children = &.{9} }};
    try testing.expectError(error.InvalidTree, compute(testing.allocator, .{ .nodes = out_of_range[0..], .roots = roots[0..] }, .{ .width = 100, .height = 100 }));

    const cycle = [_]Node{ .{ .children = &.{1} }, .{ .children = &.{0} } };
    try testing.expectError(error.InvalidTree, compute(testing.allocator, .{ .nodes = cycle[0..], .roots = roots[0..] }, .{ .width = 100, .height = 100 }));

    const single = [_]Node{.{}};
    const duplicate_root = [_]NodeIndex{ 0, 0 };
    try testing.expectError(error.InvalidTree, compute(testing.allocator, .{ .nodes = single[0..], .roots = duplicate_root[0..] }, .{ .width = 100, .height = 100 }));

    const duplicate_child = [_]Node{ .{ .children = &.{ 1, 1 } }, .{} };
    try testing.expectError(error.InvalidTree, compute(testing.allocator, .{ .nodes = duplicate_child[0..], .roots = roots[0..] }, .{ .width = 100, .height = 100 }));

    var empty = try compute(testing.allocator, .{ .nodes = &.{}, .roots = &.{} }, .{ .width = 100, .height = 100 });
    defer empty.deinit();
    try testing.expectEqual(@as(usize, 0), empty.nodes.len);
}
