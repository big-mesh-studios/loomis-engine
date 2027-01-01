//! Platform-neutral UI input controller and widget state machine.
//!
//! Coordinates are logical UI pixels relative to the layout viewport. The controller owns
//! transient hover/active/focus/capture state, pointer drags (range, scroll, splitter, text
//! selection), text edit buffers with caret/selection/clipboard/IME preedit, and scroll
//! offsets. Widget actions never mutate authoritative ECS components directly; they enqueue
//! `UiEvent` values for the host/script/editor action path at a defined boundary. Scroll
//! offsets are exposed through a resolver so layout can apply them without storing derived
//! state in components or snapshots.

const std = @import("std");
const layout = @import("layout.zig");
const components = @import("components.zig");
const text_mod = @import("text.zig");
const ui_world = @import("world.zig");
const ecs_world = @import("../ecs/world.zig");
const Entity = @import("../ecs/entity.zig").Entity;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const World = ecs_world.World;

const input_keys = @import("../input_actions.zig");
pub const key_backspace: c_int = input_keys.key_backspace;
pub const key_tab: c_int = input_keys.key_tab;
pub const key_enter: c_int = input_keys.key_enter;
pub const key_escape: c_int = input_keys.key_escape;
pub const key_left: c_int = input_keys.key_left;
pub const key_right: c_int = input_keys.key_right;
pub const key_up: c_int = input_keys.key_up;
pub const key_down: c_int = input_keys.key_down;
pub const key_home: c_int = input_keys.key_home;
pub const key_end: c_int = input_keys.key_end;
pub const key_delete: c_int = input_keys.key_delete;
pub const key_space: c_int = input_keys.key_space;
pub const key_letter_base: c_int = input_keys.key_letter_base;

pub const modifier_ctrl: c_int = 1;
pub const modifier_shift: c_int = 2;
pub const modifier_alt: c_int = 4;
pub const modifier_gui: c_int = 8;

/// Pointer id used by legacy single-pointer callers and host pointers without a stable id.
pub const default_pointer_id: c_int = 0;

pub const clipboard_capacity: usize = 1024;
const preedit_capacity: usize = 64;

// Touch fling physics follows the ballistic model used by Android's OverScroller and
// Flutter's ClampingScrollSimulation: the same friction/deceleration constants produce the
// same total travel distance, while the curve depends only on current velocity.
const fling_velocity_window_seconds: f64 = 0.1;
const fling_velocity_samples: usize = 8;
const scroll_deceleration_rate: f32 = 2.3582018; // ln(0.78) / ln(0.9)
const scroll_friction: f32 = 0.015;
const scroll_physical_coefficient: f32 = 9.80665 * 39.37 * 160.0 * 0.84;
const scroll_inflexion: f32 = 0.35;
const scroll_min_velocity: f32 = 50.0;
const scroll_max_velocity: f32 = 8000.0;

pub const Action = enum {
    press,
    release,
    click,
    change,
    commit,
    cancel,
    focus,
    blur,
    drag_start,
    drag,
    drag_end,
    scroll,
};

pub const UiEvent = struct {
    entity: Entity,
    action: Action,
    value: f32 = 0,
    value_y: f32 = 0,
    checked: bool = false,
    text: [components.text_capacity]u8 = @splat(0),
    text_len: u16 = 0,

    pub fn textSlice(self: *const UiEvent) []const u8 {
        return self.text[0..self.text_len];
    }
};

pub const EditState = struct {
    entity: Entity,
    buffer: [components.text_capacity]u8 = @splat(0),
    len: usize = 0,
    caret: usize = 0,
    anchor: ?usize = null,
    preedit: [preedit_capacity]u8 = @splat(0),
    preedit_len: usize = 0,
    composing: bool = false,
    dirty: bool = false,

    pub fn bufferSlice(self: *const EditState) []const u8 {
        return self.buffer[0..self.len];
    }

    pub fn preeditSlice(self: *const EditState) []const u8 {
        return self.preedit[0..self.preedit_len];
    }

    pub fn selection(self: *const EditState) struct { start: usize, end: usize } {
        if (self.anchor) |anchor| {
            const a = @min(anchor, self.len);
            const c = @min(self.caret, self.len);
            return .{ .start = @min(a, c), .end = @max(a, c) };
        }
        return .{ .start = self.caret, .end = self.caret };
    }
};

pub const DragKind = enum {
    press,
    range,
    text_select,
    scroll,
    splitter,
    joystick,
};

pub const VelocitySample = struct {
    time: f64 = 0,
    x: f32 = 0,
    y: f32 = 0,
};

/// Rolling pointer-sample tracker used to estimate release velocity for scroll fling. The
/// estimate is negated so dragging the pointer up/left yields positive scroll velocity.
pub const ScrollVelocityTracker = struct {
    samples: [fling_velocity_samples]VelocitySample = @splat(.{}),
    count: usize = 0,

    pub fn clear(self: *ScrollVelocityTracker) void {
        self.count = 0;
    }

    pub fn record(self: *ScrollVelocityTracker, time: f64, x: f32, y: f32) void {
        if (self.count > 0) {
            const last = &self.samples[self.count - 1];
            if (time < last.time) return;
            if (time == last.time) {
                last.x = x;
                last.y = y;
                return;
            }
        }
        if (self.count == self.samples.len) {
            std.mem.copyForwards(
                VelocitySample,
                self.samples[0 .. self.samples.len - 1],
                self.samples[1..self.samples.len],
            );
            self.count -= 1;
        }
        self.samples[self.count] = .{ .time = time, .x = x, .y = y };
        self.count += 1;
    }

    pub fn estimateScrollVelocity(self: *ScrollVelocityTracker, time: f64, x: f32, y: f32) [2]f32 {
        self.record(time, x, y);
        var count: f64 = 0;
        var sum_t: f64 = 0;
        var sum_t2: f64 = 0;
        var sum_x: f64 = 0;
        var sum_y: f64 = 0;
        var sum_tx: f64 = 0;
        var sum_ty: f64 = 0;
        for (self.samples[0..self.count]) |sample| {
            const age = time - sample.time;
            if (age < 0 or age > fling_velocity_window_seconds) continue;
            const t = sample.time - time;
            count += 1;
            sum_t += t;
            sum_t2 += t * t;
            sum_x += @as(f64, sample.x);
            sum_y += @as(f64, sample.y);
            sum_tx += t * @as(f64, sample.x);
            sum_ty += t * @as(f64, sample.y);
        }
        if (count < 2) return .{ 0, 0 };
        const denominator = count * sum_t2 - sum_t * sum_t;
        if (denominator <= 1e-12) return .{ 0, 0 };
        const vx = (count * sum_tx - sum_t * sum_x) / denominator;
        const vy = (count * sum_ty - sum_t * sum_y) / denominator;
        if (!std.math.isFinite(vx) or !std.math.isFinite(vy)) return .{ 0, 0 };
        return .{ @floatCast(-vx), @floatCast(-vy) };
    }
};

const DragState = struct {
    kind: DragKind,
    entity: Entity,
    last_value: f32 = 0,
    last_value_y: f32 = 0,
    start_offset: [2]f32 = .{ 0, 0 },
    /// Joystick base centre captured on pointer down (layout centre or pointer position).
    start_center: [2]f32 = .{ 0, 0 },
    last_pointer: [2]f32 = .{ 0, 0 },
    velocity: ScrollVelocityTracker = .{},

    fn recordVelocitySample(self: *DragState, time: f64, x: f32, y: f32) void {
        self.velocity.record(time, x, y);
    }
};

pub const AxisFling = struct {
    distance: f32 = 0,
    duration: f32 = 0,
    elapsed: f32 = 0,
    active: bool = false,

    pub fn launch(velocity: f32) AxisFling {
        if (!std.math.isFinite(velocity)) return .{};
        const speed = @min(@abs(velocity), scroll_max_velocity);
        if (speed < scroll_min_velocity) return .{};
        const signed_speed = if (velocity < 0) -speed else speed;
        const reference_velocity = scroll_friction * scroll_physical_coefficient / scroll_inflexion;
        const android_duration = @exp(@log(speed / reference_velocity) / (scroll_deceleration_rate - 1.0));
        const duration = scroll_deceleration_rate * scroll_inflexion * android_duration;
        if (!(duration > 0) or !std.math.isFinite(duration)) return .{};
        return .{
            .distance = signed_speed * duration / scroll_deceleration_rate,
            .duration = duration,
            .active = true,
        };
    }

    fn progress(self: *const AxisFling, time: f32) f32 {
        if (!(self.duration > 0) or time <= 0) return 0;
        if (time >= self.duration) return 1;
        const normalized = time / self.duration;
        return 1.0 - @exp(scroll_deceleration_rate * @log(1.0 - normalized));
    }

    pub fn isActive(self: *const AxisFling) bool {
        return self.active;
    }

    pub fn step(self: *AxisFling, dt: f32, position: *f32, extent: f32) void {
        if (!self.active) return;
        if (!(extent > 0)) {
            position.* = 0;
            self.active = false;
            return;
        }
        const next_elapsed = @min(self.elapsed + dt, self.duration);
        const delta = self.distance * (self.progress(next_elapsed) - self.progress(self.elapsed));
        const candidate = position.* + delta;
        const clamped = std.math.clamp(candidate, 0, extent);
        if (clamped != candidate) {
            position.* = clamped;
            self.active = false;
            self.elapsed = self.duration;
            return;
        }
        position.* = clamped;
        self.elapsed = next_elapsed;
        if (self.elapsed >= self.duration) self.active = false;
    }
};

const ScrollMomentum = struct {
    entity: Entity,
    x: AxisFling = .{},
    y: AxisFling = .{},

    fn active(self: *const ScrollMomentum) bool {
        return self.x.active or self.y.active;
    }
};

const PointerDownState = struct {
    pointer_id: c_int,
    pointer_x: f32,
    pointer_y: f32,
    start_x: f32,
    start_y: f32,
    start_time: f64 = 0,
    touch: bool = false,
    scroll_ancestor: ?Entity = null,
    scroll_rejected: bool = false,
    active: ?Entity = null,
    capture: ?Entity = null,
    drag: ?DragState = null,
};

pub const InputState = struct {
    allocator: Allocator,
    events: ArrayList(UiEvent) = .empty,
    hover: ?Entity = null,
    active: ?Entity = null,
    focus: ?Entity = null,
    capture: ?Entity = null,
    edit: ?EditState = null,
    drag: ?DragState = null,
    pointer_x: f32 = 0,
    pointer_y: f32 = 0,
    pointer_down: bool = false,
    pointers_down: ArrayList(PointerDownState) = .empty,
    scroll_offsets: std.AutoHashMapUnmanaged(u64, [2]f32) = .empty,
    scroll_momentums: ArrayList(ScrollMomentum) = .empty,
    clock: f64 = 0,
    event_time: ?f64 = null,
    clipboard: [clipboard_capacity]u8 = @splat(0),
    clipboard_len: usize = 0,
    clipboard_context: ?*anyopaque = null,
    clipboard_write: ?*const fn (?*anyopaque, []const u8) void = null,
    clipboard_read: ?*const fn (?*anyopaque, []u8) usize = null,
    fonts: ?*const text_mod.FontProvider = null,

    pub fn init(allocator: Allocator) InputState {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *InputState) void {
        self.events.deinit(self.allocator);
        self.scroll_offsets.deinit(self.allocator);
        self.scroll_momentums.deinit(self.allocator);
        self.pointers_down.deinit(self.allocator);
        self.* = undefined;
    }

    /// Supply a host event timestamp in seconds before dispatching pointer events. When unset,
    /// pointer velocity tracking uses the frame clock advanced by `update`.
    pub fn setEventTime(self: *InputState, seconds: f64) void {
        if (!std.math.isFinite(seconds) or seconds < 0) return;
        self.event_time = seconds;
    }

    fn currentEventTime(self: *const InputState) f64 {
        return self.event_time orelse self.clock;
    }

    pub fn clearEvents(self: *InputState) void {
        self.events.clearRetainingCapacity();
    }

    fn pointerIndex(self: *const InputState, pointer_id: c_int) ?usize {
        for (self.pointers_down.items, 0..) |pointer, index| {
            if (pointer.pointer_id == pointer_id) return index;
        }
        return null;
    }

    fn pointerById(self: *InputState, pointer_id: c_int) ?*PointerDownState {
        const index = self.pointerIndex(pointer_id) orelse return null;
        return &self.pointers_down.items[index];
    }

    /// True when a specific active pointer currently owns a widget press, capture, or drag.
    /// Unlike the legacy single-pointer `capture` mirror, this allows other pointers to keep
    /// driving independent host gestures (for example touch look beside a held joystick).
    pub fn pointerCaptured(self: *const InputState, pointer_id: c_int) bool {
        const index = self.pointerIndex(pointer_id) orelse return false;
        const pointer = self.pointers_down.items[index];
        return pointer.active != null or pointer.capture != null or pointer.drag != null;
    }

    /// Mirror one active pointer interaction onto the legacy single-pointer fields used by
    /// renderers and callers that only need to know whether any pointer currently captures UI.
    fn syncPointerState(self: *InputState) void {
        self.pointer_down = self.pointers_down.items.len > 0;
        self.active = null;
        self.capture = null;
        self.drag = null;
        for (self.pointers_down.items) |pointer| {
            if (pointer.drag == null) continue;
            self.active = pointer.active;
            self.capture = pointer.capture;
            self.drag = pointer.drag;
            return;
        }
        for (self.pointers_down.items) |pointer| {
            if (pointer.active == null and pointer.capture == null) continue;
            self.active = pointer.active;
            self.capture = pointer.capture;
            return;
        }
    }

    /// Cancel an active pointer press/drag without emitting a click or change event.
    pub fn cancelPointer(self: *InputState) void {
        self.pointers_down.clearRetainingCapacity();
        self.scroll_momentums.clearRetainingCapacity();
        self.pointer_down = false;
        self.active = null;
        self.capture = null;
        self.drag = null;
    }

    /// Cancel one pointer without committing a click or launching fling momentum.
    pub fn cancelPointerId(self: *InputState, pointer_id: c_int) void {
        if (self.pointerIndex(pointer_id)) |index| {
            const pointer = self.pointers_down.orderedRemove(index);
            if (pointer.drag) |drag| {
                if (drag.kind == .scroll) self.stopScrollMomentumFor(drag.entity);
            }
        }
        self.syncPointerState();
    }

    /// Cancel any in-flight touch fling without changing scroll offsets.
    pub fn stopScrollMomentum(self: *InputState) void {
        self.scroll_momentums.clearRetainingCapacity();
    }

    pub fn scrollAnimating(self: *const InputState) bool {
        for (self.scroll_momentums.items) |momentum| {
            if (momentum.active()) return true;
        }
        return false;
    }

    fn stopScrollMomentumFor(self: *InputState, entity: Entity) void {
        var index: usize = 0;
        while (index < self.scroll_momentums.items.len) {
            if (self.scroll_momentums.items[index].entity.eql(entity)) {
                _ = self.scroll_momentums.swapRemove(index);
            } else {
                index += 1;
            }
        }
    }

    /// Drop the focused text edit without committing its buffer.
    pub fn cancelEdit(self: *InputState) void {
        self.edit = null;
        self.focus = null;
        self.pointers_down.clearRetainingCapacity();
        self.scroll_momentums.clearRetainingCapacity();
        self.active = null;
        self.capture = null;
        self.drag = null;
        self.pointer_down = false;
    }

    pub fn reset(self: *InputState) void {
        self.events.clearRetainingCapacity();
        self.scroll_offsets.clearRetainingCapacity();
        self.scroll_momentums.clearRetainingCapacity();
        self.pointers_down.clearRetainingCapacity();
        self.hover = null;
        self.active = null;
        self.focus = null;
        self.capture = null;
        self.edit = null;
        self.drag = null;
        self.pointer_down = false;
        self.clock = 0;
        self.event_time = null;
        self.clipboard_len = 0;
    }

    fn storeClipboard(self: *InputState, text: []const u8) void {
        const length = @min(text.len, self.clipboard.len - 1);
        @memset(&self.clipboard, 0);
        @memcpy(self.clipboard[0..length], text[0..length]);
        self.clipboard_len = length;
    }

    pub fn setClipboard(self: *InputState, text: []const u8) void {
        self.storeClipboard(text);
        if (self.clipboard_write) |write| {
            write(self.clipboard_context, self.clipboard[0..self.clipboard_len]);
        }
    }

    pub fn clipboardSlice(self: *const InputState) []const u8 {
        return self.clipboard[0..self.clipboard_len];
    }

    pub fn isFocused(self: *const InputState, entity: Entity) bool {
        return self.focus != null and self.focus.?.eql(entity);
    }

    pub fn isHovered(self: *const InputState, entity: Entity) bool {
        return self.hover != null and self.hover.?.eql(entity);
    }

    pub fn isActive(self: *const InputState, entity: Entity) bool {
        for (self.pointers_down.items) |pointer| {
            if (pointer.active != null and pointer.active.?.eql(entity)) return true;
        }
        return false;
    }

    pub fn isCaptured(self: *const InputState, entity: Entity) bool {
        for (self.pointers_down.items) |pointer| {
            if (pointer.capture != null and pointer.capture.?.eql(entity)) return true;
        }
        return false;
    }

    pub fn editState(self: *const InputState, entity: Entity) ?*const EditState {
        const edit = if (self.edit) |*e| e else return null;
        if (!edit.entity.eql(entity)) return null;
        return edit;
    }

    pub fn scrollOffset(self: *const InputState, entity: Entity) [2]f32 {
        return self.scroll_offsets.get(entity.toBits()) orelse .{ 0, 0 };
    }

    /// Base centre of a joystick that is currently being dragged. Jumping joysticks report
    /// the pointer-down location; fixed sticks report their layout centre. Null when idle.
    pub fn activeJoystickCenter(self: *const InputState, entity: Entity) ?[2]f32 {
        for (self.pointers_down.items) |pointer| {
            const drag = pointer.drag orelse continue;
            if (drag.kind != .joystick or !drag.entity.eql(entity)) continue;
            return drag.start_center;
        }
        return null;
    }

    pub fn scrollResolver(self: *const InputState) ui_world.ScrollResolver {
        return .{ .context = @ptrCast(self), .resolve = resolveScroll };
    }

    fn resolveScroll(context: ?*const anyopaque, entity: Entity) [2]f32 {
        const state: *const InputState = @ptrCast(@alignCast(context orelse return .{ 0, 0 }));
        return state.scrollOffset(entity);
    }

    fn pushEvent(self: *InputState, event: UiEvent) !void {
        try self.events.append(self.allocator, event);
    }

    fn pushTextEvent(self: *InputState, entity: Entity, action: Action, text: []const u8) !void {
        var event = UiEvent{ .entity = entity, .action = action };
        setEventText(&event, text);
        try self.pushEvent(event);
    }

    fn pushValueEvent(self: *InputState, entity: Entity, action: Action, value: f32, value_y: f32) !void {
        try self.pushEvent(.{
            .entity = entity,
            .action = action,
            .value = value,
            .value_y = value_y,
        });
    }

    fn setEventText(event: *UiEvent, text: []const u8) void {
        const length = @min(text.len, event.text.len - 1);
        @memset(&event.text, 0);
        @memcpy(event.text[0..length], text[0..length]);
        event.text_len = @intCast(length);
    }

    fn isWidget(world: *const World, entity: Entity) bool {
        return world.has(entity, components.Button) or
            world.has(entity, components.Toggle) or
            world.has(entity, components.Range) or
            world.has(entity, components.Joystick) or
            world.has(entity, components.TextInput) or
            world.has(entity, components.Scroll) or
            world.has(entity, components.Splitter);
    }

    fn isScrollable(world: *const World, entity: Entity) bool {
        return world.has(entity, components.Scroll);
    }

    fn isDisabled(world: *const World, entity: Entity) bool {
        if (world.get(entity, components.Button)) |button| return button.disabled;
        if (world.get(entity, components.Toggle)) |toggle| return toggle.disabled;
        if (world.get(entity, components.Range)) |range| return range.disabled;
        if (world.get(entity, components.Joystick)) |joystick| return joystick.disabled;
        if (world.get(entity, components.TextInput)) |input| return input.disabled;
        if (world.get(entity, components.Splitter)) |splitter| return splitter.disabled;
        return false;
    }

    fn isFocusable(world: *const World, entity: Entity) bool {
        if (isDisabled(world, entity)) return false;
        return world.has(entity, components.Button) or
            world.has(entity, components.Toggle) or
            world.has(entity, components.Range) or
            world.has(entity, components.TextInput);
    }

    fn collectNodes(world: *const World, allocator: Allocator, out: *ArrayList(Entity)) !void {
        var roots: ArrayList(Entity) = .empty;
        defer roots.deinit(allocator);
        var query = try world.query(.{ components.Root, components.Layout }, .{});
        while (query.next()) |item| {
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
        for (roots.items) |root| try appendSubtree(world, allocator, root, out);
    }

    fn appendSubtree(world: *const World, allocator: Allocator, entity: Entity, out: *ArrayList(Entity)) !void {
        if (!world.has(entity, components.Layout)) return;
        try out.append(allocator, entity);
        for (world.childrenOf(entity)) |child| {
            if (!world.has(child, components.Layout)) continue;
            try appendSubtree(world, allocator, child, out);
        }
    }

    fn pointInside(entity_bounds: *const components.Bounds, x: f32, y: f32) bool {
        if (!entity_bounds.laid_out or !entity_bounds.visible) return false;
        return entity_bounds.rect.contains(x, y) and entity_bounds.clip.contains(x, y);
    }

    fn deepestEntityAt(self: *const InputState, world: *const World, x: f32, y: f32) ?Entity {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var nodes: ArrayList(Entity) = .empty;
        collectNodes(world, arena, &nodes) catch return null;
        var index = nodes.items.len;
        while (index > 0) {
            index -= 1;
            const entity = nodes.items[index];
            const bounds = world.get(entity, components.Bounds) orelse continue;
            if (pointInside(bounds, x, y)) return entity;
        }
        return null;
    }

    fn resolveAncestor(
        self: *const InputState,
        world: *const World,
        start: Entity,
        comptime filter: fn (*const World, Entity) bool,
    ) ?Entity {
        _ = self;
        var current: ?Entity = start;
        while (current) |entity| {
            if (filter(world, entity)) return entity;
            const parent = world.parentOf(entity) orelse break;
            if (!world.has(parent, components.Layout)) break;
            current = parent;
        }
        return null;
    }

    pub fn hitWidget(self: *const InputState, world: *const World, x: f32, y: f32) ?Entity {
        const deepest = self.deepestEntityAt(world, x, y) orelse return null;
        return self.resolveAncestor(world, deepest, isWidget);
    }

    fn hitScrollable(self: *const InputState, world: *const World, x: f32, y: f32) ?Entity {
        const deepest = self.deepestEntityAt(world, x, y) orelse return null;
        return self.resolveAncestor(world, deepest, isScrollable);
    }

    fn focusableList(self: *const InputState, world: *const World, allocator: Allocator, out: *ArrayList(Entity)) !void {
        _ = self;
        var nodes: ArrayList(Entity) = .empty;
        defer nodes.deinit(allocator);
        try collectNodes(world, allocator, &nodes);
        for (nodes.items) |entity| {
            if (isFocusable(world, entity)) try out.append(allocator, entity);
        }
    }

    /// Move keyboard focus, committing/blurring the previous text input first.
    pub fn setFocus(self: *InputState, world: *const World, target: ?Entity) void {
        if (target) |next| {
            if (self.focus) |current| {
                if (current.eql(next)) return;
            }
        } else if (self.focus == null) return;

        if (self.focus) |old| {
            if (self.edit) |edit| {
                if (edit.entity.eql(old) and self.edit.?.dirty) {
                    self.pushTextEvent(old, .commit, edit.bufferSlice()) catch {};
                }
            }
            self.edit = null;
            self.pushEvent(.{ .entity = old, .action = .blur }) catch {};
        }
        self.focus = target;
        if (target) |next| {
            self.pushEvent(.{ .entity = next, .action = .focus }) catch {};
            if (world.get(next, components.TextInput)) |input| {
                if (!input.disabled) {
                    var edit = EditState{ .entity = next };
                    const text = input.valueSlice();
                    const length = @min(text.len, edit.buffer.len - 1);
                    @memcpy(edit.buffer[0..length], text[0..length]);
                    edit.len = length;
                    edit.caret = length;
                    self.edit = edit;
                } else {
                    self.focus = null;
                }
            }
        }
    }

    pub fn blur(self: *InputState, world: *const World) void {
        self.setFocus(world, null);
    }

    pub fn focusNext(self: *InputState, world: *const World, reverse: bool) bool {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var focusable: ArrayList(Entity) = .empty;
        self.focusableList(world, arena, &focusable) catch return false;
        if (focusable.items.len == 0) {
            self.setFocus(world, null);
            return false;
        }
        var next_index: usize = if (reverse) focusable.items.len - 1 else 0;
        if (self.focus) |current| {
            for (focusable.items, 0..) |candidate, index| {
                if (!candidate.eql(current)) continue;
                next_index = if (reverse)
                    (index + focusable.items.len - 1) % focusable.items.len
                else
                    (index + 1) % focusable.items.len;
                break;
            }
        }
        self.setFocus(world, focusable.items[next_index]);
        return true;
    }

    fn makeScrollDrag(entity: Entity, start_offset: [2]f32, last_pointer: [2]f32) DragState {
        return .{
            .kind = .scroll,
            .entity = entity,
            .start_offset = start_offset,
            .last_pointer = last_pointer,
        };
    }

    fn estimateScrollVelocity(drag: *DragState, time: f64, x: f32, y: f32) [2]f32 {
        return drag.velocity.estimateScrollVelocity(time, x, y);
    }

    fn launchScrollMomentum(self: *InputState, world: *const World, drag: *DragState, x: f32, y: f32, time: f64) void {
        const scroll = world.get(drag.entity, components.Scroll) orelse return;
        var velocity = estimateScrollVelocity(drag, time, x, y);
        if (!scroll.horizontal) velocity[0] = 0;
        if (!scroll.vertical) velocity[1] = 0;
        const speed = @sqrt(velocity[0] * velocity[0] + velocity[1] * velocity[1]);
        if (!std.math.isFinite(speed) or speed < scroll_min_velocity) return;
        const extents = self.scrollExtents(world, drag.entity);
        const offset = self.scrollOffset(drag.entity);
        if (!(extents[0] > 0.001) or (velocity[0] > 0 and offset[0] >= extents[0] - 0.001) or (velocity[0] < 0 and offset[0] <= 0.001)) {
            velocity[0] = 0;
        }
        if (!(extents[1] > 0.001) or (velocity[1] > 0 and offset[1] >= extents[1] - 0.001) or (velocity[1] < 0 and offset[1] <= 0.001)) {
            velocity[1] = 0;
        }
        const momentum = ScrollMomentum{
            .entity = drag.entity,
            .x = AxisFling.launch(velocity[0]),
            .y = AxisFling.launch(velocity[1]),
        };
        if (!momentum.active()) return;
        self.stopScrollMomentumFor(drag.entity);
        self.scroll_momentums.append(self.allocator, momentum) catch {};
    }

    fn processDragMove(self: *InputState, world: *const World, drag: *DragState, x: f32, y: f32, time: f64) void {
        switch (drag.kind) {
            .press, .text_select => {
                if (self.edit) |*edit| {
                    if (drag.kind == .text_select and edit.entity.eql(drag.entity)) {
                        edit.caret = self.caretAtX(world, drag.entity, x);
                    }
                }
            },
            .range => {
                if (self.rangeValueAt(world, drag.entity, x)) |value| {
                    if (value != drag.last_value) {
                        drag.last_value = value;
                        self.pushValueEvent(drag.entity, .change, value, 0) catch {};
                    }
                }
            },
            .scroll => {
                const dx = x - drag.last_pointer[0];
                const dy = y - drag.last_pointer[1];
                drag.last_pointer = .{ x, y };
                drag.recordVelocitySample(time, x, y);
                if (self.scrollBy(world, drag.entity, -dx, -dy)) |offset| {
                    self.pushValueEvent(drag.entity, .scroll, offset[0], offset[1]) catch {};
                }
            },
            .splitter => {
                const dx = x - drag.last_pointer[0];
                const dy = y - drag.last_pointer[1];
                drag.last_pointer = .{ x, y };
                const delta: f32 = if (world.get(drag.entity, components.Splitter)) |splitter|
                    switch (splitter.axis) {
                        .horizontal => dx,
                        .vertical => dy,
                    }
                else
                    dx;
                if (delta != 0) self.pushValueEvent(drag.entity, .drag, delta, 0) catch {};
            },
            .joystick => {
                if (self.joystickValueAt(world, drag.entity, drag.start_center, x, y)) |value| {
                    if (value[0] != drag.last_value or value[1] != drag.last_value_y) {
                        drag.last_value = value[0];
                        drag.last_value_y = value[1];
                        self.pushValueEvent(drag.entity, .change, value[0], value[1]) catch {};
                    }
                }
            },
        }
    }

    pub fn pointerMove(self: *InputState, world: *const World, x: f32, y: f32) bool {
        return self.pointerMoveId(world, x, y, default_pointer_id);
    }

    fn tryStartTouchScroll(self: *InputState, world: *const World, pointer: *PointerDownState, x: f32, y: f32, time: f64) bool {
        if (!pointer.touch or pointer.scroll_rejected) return false;
        const scroll_entity = pointer.scroll_ancestor orelse return false;
        const scroll = world.get(scroll_entity, components.Scroll) orelse return false;
        if (pointer.drag) |drag| {
            switch (drag.kind) {
                .press, .text_select, .range => {},
                .scroll, .splitter, .joystick => return false,
            }
        }
        const dx = x - pointer.start_x;
        const dy = y - pointer.start_y;
        const abs_x = @abs(dx);
        const abs_y = @abs(dy);
        const threshold: f32 = 6.0;
        if (abs_x < threshold and abs_y < threshold) return false;
        const horizontal_dominant = abs_x > abs_y;
        if (pointer.drag) |drag| {
            if (drag.kind == .text_select or drag.kind == .range) {
                // Preserve horizontal text selection and range dragging; only vertical
                // movement may hand the gesture over to a scroll ancestor.
                if (horizontal_dominant or !scroll.vertical) {
                    pointer.scroll_rejected = true;
                    return false;
                }
            } else if (horizontal_dominant) {
                if (!scroll.horizontal) {
                    pointer.scroll_rejected = true;
                    return false;
                }
            } else if (!scroll.vertical) {
                pointer.scroll_rejected = true;
                return false;
            }
        } else if (horizontal_dominant) {
            if (!scroll.horizontal) {
                pointer.scroll_rejected = true;
                return false;
            }
        } else if (!scroll.vertical) {
            pointer.scroll_rejected = true;
            return false;
        }
        if (pointer.drag) |drag| {
            if (drag.kind == .press) {
                self.pushEvent(.{ .entity = drag.entity, .action = .release }) catch {};
            }
        }
        var drag = makeScrollDrag(scroll_entity, self.scrollOffset(scroll_entity), .{ pointer.start_x, pointer.start_y });
        drag.recordVelocitySample(pointer.start_time, pointer.start_x, pointer.start_y);
        drag.recordVelocitySample(time, x, y);
        self.stopScrollMomentumFor(scroll_entity);
        pointer.active = scroll_entity;
        pointer.capture = scroll_entity;
        pointer.drag = drag;
        return true;
    }

    pub fn pointerMoveId(self: *InputState, world: *const World, x: f32, y: f32, pointer_id: c_int) bool {
        self.pointer_x = x;
        self.pointer_y = y;
        const time = self.currentEventTime();
        if (self.pointerById(pointer_id)) |pointer| {
            pointer.pointer_x = x;
            pointer.pointer_y = y;
            if (self.tryStartTouchScroll(world, pointer, x, y, time)) {
                self.syncPointerState();
                // Re-read after the takeover so the first scroll move uses the new drag.
                if (self.pointerById(pointer_id)) |converted| {
                    if (converted.drag) |*drag| {
                        self.processDragMove(world, drag, x, y, time);
                        return true;
                    }
                }
            }
            if (pointer.drag) |*drag| {
                self.processDragMove(world, drag, x, y, time);
                return true;
            }
        }
        if (self.drag != null) return true;
        self.hover = self.hitWidget(world, x, y);
        return self.hover != null;
    }

    fn rangeValueAt(self: *const InputState, world: *const World, entity: Entity, x: f32) ?f32 {
        _ = self;
        const bounds = world.get(entity, components.Bounds) orelse return null;
        const range = world.get(entity, components.Range) orelse return null;
        const rect = bounds.content_rect;
        if (rect.width <= 0) return null;
        const t = std.math.clamp((x - rect.x) / rect.width, 0, 1);
        return range.clampValue(range.min + t * (range.max - range.min));
    }

    fn joystickRect(world: *const World, entity: Entity) ?layout.Rect {
        const bounds = world.get(entity, components.Bounds) orelse return null;
        const rect = if (bounds.content_rect.width > 0 and bounds.content_rect.height > 0) bounds.content_rect else bounds.rect;
        if (!(rect.width > 0) or !(rect.height > 0)) return null;
        return rect;
    }

    fn joystickValueAt(self: *const InputState, world: *const World, entity: Entity, center: [2]f32, x: f32, y: f32) ?[2]f32 {
        _ = self;
        const rect = joystickRect(world, entity) orelse return null;
        const joystick = world.get(entity, components.Joystick) orelse return null;
        const radius = @min(rect.width, rect.height) * 0.5;
        if (!(radius > 0)) return null;
        const raw_x = (x - center[0]) / radius;
        const raw_y = -(y - center[1]) / radius;
        return joystick.filter(raw_x, raw_y);
    }

    fn textStyleAt(self: *const InputState, world: *const World, entity: Entity) struct { font: u32, pixel_size: f32 } {
        _ = self;
        for (world.childrenOf(entity)) |child| {
            if (world.get(child, components.Text)) |label| {
                return .{ .font = label.font, .pixel_size = label.pixel_size };
            }
        }
        return .{ .font = 0, .pixel_size = 14 };
    }

    fn textAdvance(self: *const InputState, font: u32, pixel_size: f32, codepoint: u21) f32 {
        if (self.fonts) |fonts| return fonts.glyphAdvance(font, pixel_size, codepoint);
        if (codepoint == ' ') return pixel_size * 0.33;
        return pixel_size * 0.6;
    }

    fn caretAtX(self: *const InputState, world: *const World, entity: Entity, x: f32) usize {
        const edit = if (self.edit) |*e| e else return 0;
        if (!edit.entity.eql(entity)) return 0;
        const bounds = world.get(entity, components.Bounds) orelse return edit.len;
        const content = bounds.content_rect;
        const local_x = @max(x - content.x, 0);
        const style = self.textStyleAt(world, entity);
        var cursor: f32 = 0;
        var index: usize = 0;
        while (index < edit.len) {
            const decoded = text_mod.decodeNext(edit.buffer[0..edit.len], index);
            const advance = self.textAdvance(style.font, style.pixel_size, decoded.codepoint);
            if (local_x < cursor + advance * 0.5) return index;
            cursor += advance;
            index += decoded.length;
        }
        return edit.len;
    }

    pub fn isOverWidget(self: *const InputState, world: *const World, x: f32, y: f32) bool {
        return self.hitWidget(world, x, y) != null;
    }

    pub fn pointerDown(self: *InputState, world: *const World, x: f32, y: f32, button: c_int) bool {
        return self.pointerDownId(world, x, y, button, default_pointer_id);
    }

    pub fn pointerDownId(self: *InputState, world: *const World, x: f32, y: f32, button: c_int, pointer_id: c_int) bool {
        return self.pointerDownInternal(world, x, y, button, pointer_id, false);
    }

    pub fn pointerDownTouchId(self: *InputState, world: *const World, x: f32, y: f32, button: c_int, pointer_id: c_int) bool {
        return self.pointerDownInternal(world, x, y, button, pointer_id, true);
    }

    fn pointerDownInternal(self: *InputState, world: *const World, x: f32, y: f32, button: c_int, pointer_id: c_int, touch: bool) bool {
        self.pointer_x = x;
        self.pointer_y = y;
        if (button != 0) return false;
        const time = self.currentEventTime();
        if (self.pointerIndex(pointer_id)) |index| {
            _ = self.pointers_down.orderedRemove(index);
        }
        self.pointers_down.append(self.allocator, .{
            .pointer_id = pointer_id,
            .pointer_x = x,
            .pointer_y = y,
            .start_x = x,
            .start_y = y,
            .start_time = time,
            .touch = touch,
        }) catch {
            self.syncPointerState();
            return false;
        };
        defer self.syncPointerState();
        const pointer = &self.pointers_down.items[self.pointers_down.items.len - 1];

        const target = self.hitWidget(world, x, y) orelse {
            self.setFocus(world, null);
            return false;
        };
        const scroll_entity = self.resolveAncestor(world, target, isScrollable);
        if (scroll_entity) |entity| self.stopScrollMomentumFor(entity);
        if (touch) pointer.scroll_ancestor = scroll_entity;
        self.hover = target;
        if (isDisabled(world, target)) return true;

        if (isFocusable(world, target)) {
            self.setFocus(world, target);
        } else if (!world.has(target, components.TextInput)) {
            self.setFocus(world, null);
        }

        if (world.has(target, components.Button) or world.has(target, components.Toggle) or world.has(target, components.TextInput)) {
            pointer.active = target;
            pointer.capture = target;
            pointer.drag = .{ .kind = if (world.has(target, components.TextInput)) .text_select else .press, .entity = target, .last_pointer = .{ x, y } };
            if (!world.has(target, components.TextInput)) {
                self.pushEvent(.{ .entity = target, .action = .press }) catch {};
            }
            if (world.get(target, components.TextInput) != null) {
                if (self.edit) |*edit| {
                    if (edit.entity.eql(target)) {
                        edit.caret = self.caretAtX(world, target, x);
                        // A plain click places a caret; dragging extends a fresh selection
                        // from that click position instead of from the previous caret.
                        edit.anchor = edit.caret;
                    }
                }
            }
        } else if (world.get(target, components.Range)) |range| {
            pointer.active = target;
            pointer.capture = target;
            const value = self.rangeValueAt(world, target, x) orelse range.value;
            pointer.drag = .{ .kind = .range, .entity = target, .last_value = value, .last_pointer = .{ x, y } };
            self.pushValueEvent(target, .change, value, 0) catch {};
        } else if (world.get(target, components.Joystick)) |joystick| {
            pointer.active = target;
            pointer.capture = target;
            const rect = joystickRect(world, target);
            const layout_center = if (rect) |r|
                [2]f32{ r.x + r.width * 0.5, r.y + r.height * 0.5 }
            else
                [2]f32{ x, y };
            const center = if (joystick.jump) [2]f32{ x, y } else layout_center;
            const value = self.joystickValueAt(world, target, center, x, y) orelse joystick.axis();
            pointer.drag = .{
                .kind = .joystick,
                .entity = target,
                .last_value = value[0],
                .last_value_y = value[1],
                .start_center = center,
                .last_pointer = .{ x, y },
            };
            self.pushEvent(.{ .entity = target, .action = .press }) catch {};
            self.pushValueEvent(target, .change, value[0], value[1]) catch {};
        } else if (world.has(target, components.Scroll)) {
            pointer.active = target;
            pointer.capture = target;
            var drag = makeScrollDrag(target, self.scrollOffset(target), .{ x, y });
            drag.recordVelocitySample(time, x, y);
            pointer.drag = drag;
        } else if (world.has(target, components.Splitter)) {
            pointer.active = target;
            pointer.capture = target;
            pointer.drag = .{ .kind = .splitter, .entity = target, .last_pointer = .{ x, y } };
            self.pushValueEvent(target, .drag_start, 0, 0) catch {};
        }
        return true;
    }

    pub fn pointerUp(self: *InputState, world: *const World, x: f32, y: f32, button: c_int) bool {
        return self.pointerUpId(world, x, y, button, default_pointer_id);
    }

    pub fn pointerUpId(self: *InputState, world: *const World, x: f32, y: f32, button: c_int, pointer_id: c_int) bool {
        self.pointer_x = x;
        self.pointer_y = y;
        if (button != 0) return false;
        const time = self.currentEventTime();
        const index = self.pointerIndex(pointer_id) orelse {
            self.hover = self.hitWidget(world, x, y);
            return self.hover != null or self.drag != null;
        };
        const pointer = self.pointers_down.orderedRemove(index);
        defer self.syncPointerState();
        self.hover = self.hitWidget(world, x, y);

        var drag = pointer.drag orelse return self.hover != null;
        switch (drag.kind) {
            .press => {
                if (world.get(drag.entity, components.Bounds)) |bounds| {
                    if (pointInside(bounds, x, y)) {
                        if (world.get(drag.entity, components.Button)) |button_comp| {
                            self.pushEvent(.{
                                .entity = drag.entity,
                                .action = .click,
                                .checked = if (button_comp.toggle or button_comp.kind == .tab) !button_comp.selected else button_comp.selected,
                            }) catch {};
                        } else if (world.get(drag.entity, components.Toggle)) |toggle| {
                            self.pushEvent(.{
                                .entity = drag.entity,
                                .action = .change,
                                .checked = !toggle.checked,
                            }) catch {};
                        }
                    }
                }
                self.pushEvent(.{ .entity = drag.entity, .action = .release }) catch {};
            },
            .joystick => {
                self.pushValueEvent(drag.entity, .change, 0, 0) catch {};
                self.pushEvent(.{ .entity = drag.entity, .action = .release }) catch {};
            },
            .text_select, .range, .scroll, .splitter => {
                if (drag.kind == .scroll and pointer.touch) {
                    self.launchScrollMomentum(world, &drag, x, y, time);
                }
                if (drag.kind == .splitter) {
                    self.pushValueEvent(drag.entity, .drag_end, 0, 0) catch {};
                }
            },
        }
        return true;
    }

    pub fn pointerLeave(self: *InputState, world: *const World) void {
        _ = world;
        self.hover = null;
    }

    fn descendantBounds(world: *const World, entity: Entity, rect: *layout.Rect, any: *bool) void {
        for (world.childrenOf(entity)) |child| {
            if (!world.has(child, components.Layout)) continue;
            if (world.get(child, components.Bounds)) |bounds| {
                if (bounds.laid_out and bounds.visible) {
                    if (!any.*) {
                        rect.* = bounds.rect;
                        any.* = true;
                    } else {
                        const x0 = @min(rect.x, bounds.rect.x);
                        const y0 = @min(rect.y, bounds.rect.y);
                        const x1 = @max(rect.right(), bounds.rect.right());
                        const y1 = @max(rect.bottom(), bounds.rect.bottom());
                        rect.* = .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0 };
                    }
                }
            }
            // A nested scroll viewport contributes its own rect, not its clipped
            // overflow content, so scrolling the outer list isn't inflated by it.
            if (!world.has(child, components.Scroll)) {
                descendantBounds(world, child, rect, any);
            }
        }
    }

    pub fn scrollExtents(self: *const InputState, world: *const World, entity: Entity) [2]f32 {
        const bounds = world.get(entity, components.Bounds) orelse return .{ 0, 0 };
        const scroll = world.get(entity, components.Scroll) orelse return .{ 0, 0 };
        var content_bounds: layout.Rect = .{};
        var any = false;
        descendantBounds(world, entity, &content_bounds, &any);
        if (!any) return .{ 0, 0 };
        // Descendant rects are already shifted by the current transient offset; undo that
        // shift so extents stay stable while scrolling.
        const current = self.scrollOffset(entity);
        content_bounds.x += current[0];
        content_bounds.y += current[1];
        const viewport = bounds.content_rect;
        var max_x: f32 = if (scroll.horizontal) @max(content_bounds.right() - viewport.x - viewport.width, 0) else 0;
        var max_y: f32 = if (scroll.vertical) @max(content_bounds.bottom() - viewport.y - viewport.height, 0) else 0;
        if (!scroll.horizontal) max_x = 0;
        if (!scroll.vertical) max_y = 0;
        return .{ max_x, max_y };
    }

    fn setScrollOffset(self: *InputState, world: *const World, entity: Entity, offset: [2]f32) ?[2]f32 {
        const extents = self.scrollExtents(world, entity);
        const clamped = [2]f32{
            std.math.clamp(offset[0], 0, extents[0]),
            std.math.clamp(offset[1], 0, extents[1]),
        };
        const previous = self.scrollOffset(entity);
        if (previous[0] == clamped[0] and previous[1] == clamped[1]) return null;
        self.scroll_offsets.put(self.allocator, entity.toBits(), clamped) catch return null;
        return clamped;
    }

    fn scrollBy(self: *InputState, world: *const World, entity: Entity, dx: f32, dy: f32) ?[2]f32 {
        const current = self.scrollOffset(entity);
        return self.setScrollOffset(world, entity, .{ current[0] + dx, current[1] + dy });
    }

    /// Advance the internal event clock and integrate any active touch fling momentum.
    /// Returns true when scroll offsets changed. Hosts should call this every frame and
    /// only request further frames while `scrollAnimating()` is true.
    pub fn update(self: *InputState, world: *const World, dt: f32) bool {
        if (!std.math.isFinite(dt) or dt <= 0) return false;
        self.clock += dt;
        var changed = false;
        var index: usize = 0;
        while (index < self.scroll_momentums.items.len) {
            const momentum = &self.scroll_momentums.items[index];
            const scroll = world.get(momentum.entity, components.Scroll) orelse {
                _ = self.scroll_momentums.swapRemove(index);
                continue;
            };
            const extents = self.scrollExtents(world, momentum.entity);
            const offset = self.scrollOffset(momentum.entity);
            var next = offset;
            if (momentum.x.active) {
                if (scroll.horizontal) {
                    momentum.x.step(dt, &next[0], extents[0]);
                } else {
                    momentum.x.active = false;
                }
            }
            if (momentum.y.active) {
                if (scroll.vertical) {
                    momentum.y.step(dt, &next[1], extents[1]);
                } else {
                    momentum.y.active = false;
                }
            }
            if (next[0] != offset[0] or next[1] != offset[1]) {
                if (self.setScrollOffset(world, momentum.entity, next)) |applied| {
                    self.pushValueEvent(momentum.entity, .scroll, applied[0], applied[1]) catch {};
                    changed = true;
                }
            }
            if (!momentum.active()) {
                _ = self.scroll_momentums.swapRemove(index);
            } else {
                index += 1;
            }
        }
        return changed;
    }

    pub fn wheel(self: *InputState, world: *const World, x: f32, y: f32, dx: f32, dy: f32) bool {
        self.pointer_x = x;
        self.pointer_y = y;
        const target = self.hitScrollable(world, x, y) orelse return false;
        self.stopScrollMomentumFor(target);
        const offset = self.scrollBy(world, target, dx, dy) orelse return true;
        self.pushValueEvent(target, .scroll, offset[0], offset[1]) catch {};
        return true;
    }

    fn clearSelection(edit: *EditState) void {
        edit.anchor = null;
    }

    fn deleteSelection(edit: *EditState) bool {
        const sel = edit.selection();
        if (sel.start == sel.end) return false;
        const tail = edit.len - sel.end;
        if (tail > edit.len or sel.start > edit.len or sel.end > edit.len) return false;
        std.mem.copyForwards(u8, edit.buffer[sel.start .. sel.start + tail], edit.buffer[sel.end..edit.len]);
        edit.len -= sel.end - sel.start;
        @memset(edit.buffer[edit.len..], 0);
        edit.caret = sel.start;
        edit.anchor = null;
        edit.dirty = true;
        return true;
    }

    fn insertText(self: *InputState, world: *const World, text: []const u8) bool {
        const edit = if (self.edit) |*e| e else return false;
        const input = world.get(edit.entity, components.TextInput) orelse return false;
        if (input.disabled or input.read_only) return false;
        var numeric_filter: [components.text_capacity]u8 = undefined;
        const filtered = if (input.kind == .numeric) blk: {
            var length: usize = 0;
            for (text) |byte| {
                if (length >= numeric_filter.len) break;
                if ((byte >= '0' and byte <= '9') or byte == '.' or byte == '-' or byte == '+') {
                    numeric_filter[length] = byte;
                    length += 1;
                }
            }
            break :blk numeric_filter[0..length];
        } else text;
        if (filtered.len == 0) return true;
        _ = deleteSelection(edit);
        const available = edit.buffer.len - 1 - edit.len;
        var copy_length = @min(filtered.len, available);
        // Avoid leaving a partial UTF-8 codepoint at the capacity boundary.
        while (copy_length > 0 and copy_length < filtered.len and (filtered[copy_length] & 0xC0) == 0x80) {
            copy_length -= 1;
        }
        if (copy_length == 0) return true;
        std.mem.copyBackwards(u8, edit.buffer[edit.caret + copy_length .. edit.len + copy_length], edit.buffer[edit.caret..edit.len]);
        @memcpy(edit.buffer[edit.caret .. edit.caret + copy_length], filtered[0..copy_length]);
        edit.caret += copy_length;
        edit.len += copy_length;
        edit.anchor = null;
        edit.dirty = true;
        return true;
    }

    fn prevBoundary(buffer: []const u8, index: usize) usize {
        if (index == 0) return 0;
        var result = index - 1;
        while (result > 0 and (buffer[result] & 0xC0) == 0x80) result -= 1;
        return result;
    }

    fn nextBoundary(buffer: []const u8, index: usize) usize {
        if (index >= buffer.len) return buffer.len;
        var result = index + 1;
        while (result < buffer.len and (buffer[result] & 0xC0) == 0x80) result += 1;
        return result;
    }

    fn moveCaret(edit: *EditState, direction: i32, extend_selection: bool) void {
        const sel = edit.selection();
        if (!extend_selection and sel.start != sel.end) {
            edit.caret = if (direction < 0) sel.start else sel.end;
            edit.anchor = null;
            return;
        }
        if (extend_selection and edit.anchor == null) edit.anchor = edit.caret;
        const buffer = edit.buffer[0..edit.len];
        edit.caret = if (direction < 0)
            prevBoundary(buffer, edit.caret)
        else
            nextBoundary(buffer, edit.caret);
        if (!extend_selection) edit.anchor = null;
    }

    fn copySelection(self: *InputState) void {
        const edit = if (self.edit) |*e| e else return;
        const sel = edit.selection();
        if (sel.start == sel.end) return;
        self.setClipboard(edit.buffer[sel.start..sel.end]);
    }

    fn cutSelection(self: *InputState) void {
        const edit = if (self.edit) |*e| e else return;
        const sel = edit.selection();
        if (sel.start == sel.end) return;
        self.setClipboard(edit.buffer[sel.start..sel.end]);
        _ = deleteSelection(edit);
    }

    fn paste(self: *InputState, world: *const World) void {
        if (self.clipboard_read) |read| {
            var host_buffer: [clipboard_capacity]u8 = undefined;
            const length = @min(read(self.clipboard_context, &host_buffer), host_buffer.len);
            if (length > 0) self.storeClipboard(host_buffer[0..length]);
        }
        if (self.clipboard_len == 0) return;
        const text = self.clipboard[0..self.clipboard_len];
        _ = self.insertText(world, text);
    }

    fn handleTextKey(self: *InputState, world: *const World, key: c_int, modifiers: c_int) bool {
        const edit = if (self.edit) |*e| e else return false;
        const ctrl = (modifiers & modifier_ctrl) != 0;
        const shift = (modifiers & modifier_shift) != 0;
        if (ctrl) {
            if (key >= key_letter_base and key < key_letter_base + 26) {
                const letter: u8 = @intCast('A' + (key - key_letter_base));
                switch (letter) {
                    'A' => {
                        edit.anchor = 0;
                        edit.caret = edit.len;
                    },
                    'C' => self.copySelection(),
                    'X' => self.cutSelection(),
                    'V' => self.paste(world),
                    else => return true,
                }
                return true;
            }
        }
        switch (key) {
            key_backspace => {
                if (deleteSelection(edit)) return true;
                if (edit.caret > 0) {
                    const buffer = edit.buffer[0..edit.len];
                    const start = prevBoundary(buffer, edit.caret);
                    const tail = edit.len - edit.caret;
                    std.mem.copyForwards(u8, edit.buffer[start .. start + tail], edit.buffer[edit.caret..edit.len]);
                    edit.len -= edit.caret - start;
                    edit.caret = start;
                    @memset(edit.buffer[edit.len..], 0);
                    edit.dirty = true;
                }
                edit.anchor = null;
                return true;
            },
            key_delete => {
                if (deleteSelection(edit)) return true;
                if (edit.caret < edit.len) {
                    const buffer = edit.buffer[0..edit.len];
                    const end = nextBoundary(buffer, edit.caret);
                    const tail = edit.len - end;
                    std.mem.copyForwards(u8, edit.buffer[edit.caret .. edit.caret + tail], edit.buffer[end..edit.len]);
                    edit.len -= end - edit.caret;
                    @memset(edit.buffer[edit.len..], 0);
                    edit.dirty = true;
                }
                edit.anchor = null;
                return true;
            },
            key_left => {
                moveCaret(edit, -1, shift);
                return true;
            },
            key_right => {
                moveCaret(edit, 1, shift);
                return true;
            },
            key_home => {
                if (shift and edit.anchor == null) edit.anchor = edit.caret;
                edit.caret = 0;
                if (!shift) edit.anchor = null;
                return true;
            },
            key_end => {
                if (shift and edit.anchor == null) edit.anchor = edit.caret;
                edit.caret = edit.len;
                if (!shift) edit.anchor = null;
                return true;
            },
            key_enter => {
                self.pushTextEvent(edit.entity, .commit, edit.bufferSlice()) catch {};
                edit.dirty = false;
                edit.composing = false;
                edit.preedit_len = 0;
                edit.anchor = null;
                return true;
            },
            key_escape => {
                const entity = edit.entity;
                if (world.get(entity, components.TextInput)) |input| {
                    const value = input.valueSlice();
                    @memset(&edit.buffer, 0);
                    @memcpy(edit.buffer[0..value.len], value);
                    edit.len = value.len;
                    edit.caret = value.len;
                    edit.anchor = null;
                }
                edit.dirty = false;
                edit.composing = false;
                edit.preedit_len = 0;
                self.pushEvent(.{ .entity = entity, .action = .cancel }) catch {};
                return true;
            },
            else => return false,
        }
    }

    pub fn keyDown(self: *InputState, world: *const World, key: c_int, modifiers: c_int) bool {
        if (key == key_tab) {
            const reverse = (modifiers & modifier_shift) != 0;
            return self.focusNext(world, reverse);
        }
        if (self.edit != null) {
            if (self.handleTextKey(world, key, modifiers)) return true;
        }
        const focused = self.focus orelse return false;
        if (world.get(focused, components.Button)) |button| {
            if (key == key_enter and !button.disabled) {
                self.pushEvent(.{
                    .entity = focused,
                    .action = .click,
                    .checked = if (button.toggle or button.kind == .tab) !button.selected else button.selected,
                }) catch {};
                return true;
            }
        }
        if (world.get(focused, components.Toggle)) |toggle| {
            if (key == key_enter and !toggle.disabled) {
                self.pushEvent(.{ .entity = focused, .action = .change, .checked = !toggle.checked }) catch {};
                return true;
            }
        }
        if (world.get(focused, components.Range)) |range| {
            if (range.disabled) return false;
            const span = @abs(range.max - range.min);
            const step = if (range.step > 0) range.step else @max(span / 10.0, 0.0001);
            var next: ?f32 = null;
            switch (key) {
                key_left, key_down => next = range.clampValue(range.value - step),
                key_right, key_up => next = range.clampValue(range.value + step),
                key_home => next = range.clampValue(@min(range.min, range.max)),
                key_end => next = range.clampValue(@max(range.min, range.max)),
                else => {},
            }
            if (next) |value| {
                if (value != range.value) self.pushValueEvent(focused, .change, value, 0) catch {};
                return true;
            }
        }
        return false;
    }

    pub fn keyUp(self: *InputState, world: *const World, key: c_int, modifiers: c_int) bool {
        _ = self;
        _ = world;
        _ = key;
        _ = modifiers;
        return false;
    }

    pub fn textInputUtf8(self: *InputState, world: *const World, text: []const u8) bool {
        return self.insertText(world, text);
    }

    pub fn textInputCodepoint(self: *InputState, world: *const World, codepoint: u21) bool {
        var buffer: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &buffer) catch return false;
        return self.textInputUtf8(world, buffer[0..length]);
    }

    pub fn imeBegin(self: *InputState) void {
        if (self.edit) |*edit| {
            edit.composing = true;
            edit.preedit_len = 0;
        }
    }

    pub fn imeUpdate(self: *InputState, text: []const u8) void {
        const edit = if (self.edit) |*e| e else return;
        const length = @min(text.len, edit.preedit.len);
        @memset(&edit.preedit, 0);
        @memcpy(edit.preedit[0..length], text[0..length]);
        edit.preedit_len = length;
        edit.composing = true;
    }

    pub fn imeCommit(self: *InputState, world: *const World, text: []const u8) void {
        if (self.edit == null) return;
        self.edit.?.composing = false;
        self.edit.?.preedit_len = 0;
        _ = self.insertText(world, text);
    }

    pub fn imeCancel(self: *InputState) void {
        const edit = if (self.edit) |*e| e else return;
        edit.composing = false;
        edit.preedit_len = 0;
        @memset(&edit.preedit, 0);
    }
};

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

fn layoutWorld(world: *World, input: *const InputState, width: f32, height: f32) !void {
    _ = try ui_world.updateWithProviders(testing.allocator, world, .{ .width = width, .height = height }, .{
        .scroll = input.scrollResolver(),
    });
}

test "ui input: buttons and toggles track hover/active/focus and emit click/change events" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const button = try world.spawn();
    const toggle = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(button, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 10 }, .width = .{ .px = 80 }, .height = .{ .px = 30 } });
    try world.set(button, components.Button{});
    try world.set(toggle, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 50 }, .width = .{ .px = 30 }, .height = .{ .px = 30 } });
    try world.set(toggle, components.Toggle{});
    try world.setParent(button, root);
    try world.setParent(toggle, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);
    try testing.expect(input.pointerMove(&world, 20, 20));
    try testing.expect(input.isHovered(button));
    try testing.expect(input.pointerDown(&world, 20, 20, 0));
    try testing.expect(input.isActive(button) and input.isFocused(button) and input.isCaptured(button));
    try testing.expect(input.pointerUp(&world, 20, 20, 0));
    try testing.expect(!input.isActive(button) and !input.isCaptured(button));
    try testing.expectEqual(@as(usize, 4), input.events.items.len);
    try testing.expectEqual(Action.focus, input.events.items[0].action);
    try testing.expectEqual(Action.press, input.events.items[1].action);
    try testing.expectEqual(Action.click, input.events.items[2].action);
    try testing.expectEqual(Action.release, input.events.items[3].action);
    try testing.expect(input.events.items[2].entity.eql(button));

    input.clearEvents();
    try testing.expect(input.pointerDown(&world, 20, 60, 0));
    try testing.expect(input.pointerUp(&world, 20, 60, 0));
    try testing.expectEqual(@as(usize, 5), input.events.items.len);
    try testing.expectEqual(Action.blur, input.events.items[0].action);
    try testing.expectEqual(Action.focus, input.events.items[1].action);
    try testing.expectEqual(Action.press, input.events.items[2].action);
    try testing.expectEqual(Action.change, input.events.items[3].action);
    try testing.expect(input.events.items[3].checked);
    try testing.expectEqual(Action.release, input.events.items[4].action);
    try testing.expect(input.pointerDown(&world, 20, 60, 0));
    try testing.expect(input.pointerUp(&world, 20, 60, 0));
    const toggle_change = input.events.items[input.events.items.len - 2];
    try testing.expect(toggle_change.action == .change);
    try testing.expect(toggle_change.checked);
    try testing.expectEqual(Action.release, input.events.items[input.events.items.len - 1].action);

    // Disabled buttons ignore activation and are skipped by focus traversal.
    try world.set(toggle, components.Toggle{ .disabled = true });
    input.clearEvents();
    try testing.expect(input.pointerDown(&world, 20, 60, 0));
    try testing.expect(input.pointerUp(&world, 20, 60, 0));
    try testing.expectEqual(@as(usize, 0), input.events.items.len);
    try testing.expect(input.focusNext(&world, false));
    try testing.expect(input.isFocused(button));
}

test "ui input: joystick reports a clamped analog axis and resets on release" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const stick = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(stick, components.Layout{ .position = .absolute, .left = .{ .px = 20 }, .top = .{ .px = 20 }, .width = .{ .px = 100 }, .height = .{ .px = 100 } });
    try world.set(stick, components.Joystick{ .dead_zone = 0.2 });
    try world.setParent(stick, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 140);
    try testing.expect(input.pointerDown(&world, 70, 70, 0));
    try testing.expectEqual(Action.press, input.events.items[0].action);
    try testing.expectEqual(@as(f32, 0), input.events.items[1].value);
    try testing.expect(input.pointerMove(&world, 110, 30));
    const moved = input.events.items[input.events.items.len - 1];
    try testing.expectEqual(Action.change, moved.action);
    try testing.expect(moved.value > 0.7 and moved.value_y > 0.7);
    try testing.expect(input.pointerMove(&world, 160, -20));
    const clamped = input.events.items[input.events.items.len - 1];
    try testing.expect(@abs(clamped.value) <= 1.0 and @abs(clamped.value_y) <= 1.0);
    try testing.expect(input.pointerUp(&world, 160, -20, 0));
    const reset = input.events.items[input.events.items.len - 2];
    try testing.expectEqual(Action.change, reset.action);
    try testing.expectEqual(@as(f32, 0), reset.value);
    try testing.expectEqual(@as(f32, 0), reset.value_y);
    try testing.expectEqual(Action.release, input.events.items[input.events.items.len - 1].action);
}

test "ui input: jumping joystick re-centres under pointer down and measures drag from there" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const stick = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(stick, components.Layout{ .position = .absolute, .left = .{ .px = 20 }, .top = .{ .px = 20 }, .width = .{ .px = 100 }, .height = .{ .px = 100 } });
    try world.set(stick, components.Joystick{ .dead_zone = 0.2, .jump = true });
    try world.setParent(stick, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 140);

    // Press well away from the layout centre: the base jumps under the pointer and reports
    // zero offset until the drag actually moves.
    try testing.expect(input.pointerDown(&world, 35, 45, 0));
    try testing.expectEqual(Action.press, input.events.items[0].action);
    try testing.expectEqual(Action.change, input.events.items[1].action);
    try testing.expectEqual(@as(f32, 0), input.events.items[1].value);
    try testing.expectEqual(@as(f32, 0), input.events.items[1].value_y);
    try testing.expect(input.activeJoystickCenter(stick).?[0] == 35 and input.activeJoystickCenter(stick).?[1] == 45);

    input.clearEvents();
    try testing.expect(input.pointerMove(&world, 85, 45));
    const right = input.events.items[input.events.items.len - 1];
    try testing.expectEqual(Action.change, right.action);
    try testing.expectApproxEqAbs(@as(f32, 1), right.value, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0), right.value_y, 0.0001);

    input.clearEvents();
    try testing.expect(input.pointerMove(&world, 35, 20));
    const up = input.events.items[input.events.items.len - 1];
    try testing.expectApproxEqAbs(@as(f32, 0), up.value, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), up.value_y, 0.0001);

    input.clearEvents();
    try testing.expect(input.pointerMove(&world, 35, 50));
    const dead = input.events.items[input.events.items.len - 1];
    try testing.expectEqual(Action.change, dead.action);
    try testing.expectEqual(@as(f32, 0), dead.value);
    try testing.expectEqual(@as(f32, 0), dead.value_y);

    input.clearEvents();
    try testing.expect(input.pointerUp(&world, 35, 50, 0));
    try testing.expectEqual(Action.change, input.events.items[0].action);
    try testing.expectEqual(@as(f32, 0), input.events.items[0].value);
    try testing.expectEqual(@as(f32, 0), input.events.items[0].value_y);
    try testing.expectEqual(Action.release, input.events.items[1].action);
    try testing.expect(input.activeJoystickCenter(stick) == null);
}

test "ui input: multi-pointer keeps joystick drag alive when another pointer releases a button" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const stick = try world.spawn();
    const button = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(stick, components.Layout{ .position = .absolute, .left = .{ .px = 20 }, .top = .{ .px = 20 }, .width = .{ .px = 100 }, .height = .{ .px = 100 } });
    try world.set(stick, components.Joystick{ .dead_zone = 0.2, .jump = false });
    try world.set(button, components.Layout{ .position = .absolute, .left = .{ .px = 140 }, .top = .{ .px = 20 }, .width = .{ .px = 50 }, .height = .{ .px = 40 } });
    try world.set(button, components.Button{});
    try world.setParent(stick, root);
    try world.setParent(button, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 240, 140);

    const joystick_pointer: c_int = 11;
    const button_pointer: c_int = 22;

    try testing.expect(input.pointerDownId(&world, 70, 70, 0, joystick_pointer));
    try testing.expect(input.pointerMoveId(&world, 110, 70, joystick_pointer));
    try testing.expect(input.events.items[input.events.items.len - 1].entity.eql(stick));
    try testing.expectApproxEqAbs(@as(f32, 0.8), input.events.items[input.events.items.len - 1].value, 0.0001);

    input.clearEvents();
    try testing.expect(input.pointerDownId(&world, 160, 40, 0, button_pointer));
    try testing.expect(input.isActive(stick) and input.isActive(button));
    try testing.expect(input.isCaptured(stick) and input.isCaptured(button));
    try testing.expect(input.activeJoystickCenter(stick) != null);
    try testing.expectEqual(@as(u32, 2), @as(u32, @intCast(input.pointers_down.items.len)));

    // An unknown pointer lifting must not cancel either active drag.
    try testing.expect(input.pointerUpId(&world, 0, 0, 0, 99));
    try testing.expectEqual(@as(u32, 2), @as(u32, @intCast(input.pointers_down.items.len)));
    try testing.expect(input.isActive(stick) and input.isCaptured(stick));
    try testing.expect(input.isActive(button) and input.isCaptured(button));
    try testing.expect(input.activeJoystickCenter(stick) != null);

    input.clearEvents();
    try testing.expect(input.pointerUpId(&world, 160, 40, 0, button_pointer));
    try testing.expect(!input.isActive(button) and !input.isCaptured(button));
    try testing.expect(input.isActive(stick) and input.isCaptured(stick));
    try testing.expect(input.activeJoystickCenter(stick) != null);
    try testing.expectEqual(@as(u32, 1), @as(u32, @intCast(input.pointers_down.items.len)));
    for (input.events.items) |event| {
        try testing.expect(!event.entity.eql(stick));
        try testing.expect(event.entity.eql(button));
    }
    try testing.expect(input.events.items.len >= 2);
    try testing.expectEqual(Action.click, input.events.items[input.events.items.len - 2].action);
    try testing.expectEqual(Action.release, input.events.items[input.events.items.len - 1].action);

    // The retained joystick pointer still drives the stick until its own release.
    input.clearEvents();
    try testing.expect(input.pointerMoveId(&world, 70, 90, joystick_pointer));
    const moved = input.events.items[input.events.items.len - 1];
    try testing.expectEqual(Action.change, moved.action);
    try testing.expect(moved.entity.eql(stick));
    try testing.expectApproxEqAbs(@as(f32, 0), moved.value, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -0.4), moved.value_y, 0.0001);

    input.clearEvents();
    try testing.expect(input.pointerUpId(&world, 70, 90, 0, joystick_pointer));
    try testing.expect(!input.isActive(stick) and !input.isCaptured(stick));
    try testing.expect(input.activeJoystickCenter(stick) == null);
    try testing.expectEqual(Action.change, input.events.items[0].action);
    try testing.expectEqual(@as(f32, 0), input.events.items[0].value);
    try testing.expectEqual(@as(f32, 0), input.events.items[0].value_y);
    try testing.expectEqual(Action.release, input.events.items[1].action);
    try testing.expect(input.events.items[1].entity.eql(stick));
}

test "ui input: range pointer and keyboard change and snap to step" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const slider = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(slider, components.Layout{ .position = .absolute, .left = .{ .px = 0 }, .top = .{ .px = 0 }, .width = .{ .px = 100 }, .height = .{ .px = 20 } });
    try world.set(slider, components.Range{ .value = 0, .min = 0, .max = 10, .step = 1 });
    try world.setParent(slider, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);
    input.clearEvents();
    try testing.expect(input.pointerDown(&world, 54, 10, 0));
    try testing.expectEqual(Action.change, input.events.items[1].action);
    try testing.expectEqual(@as(f32, 5), input.events.items[1].value);
    // A host/script applies the proposed value; simulate that boundary.
    try world.set(slider, components.Range{ .value = 5, .min = 0, .max = 10, .step = 1 });
    try testing.expect(input.pointerMove(&world, 97, 10));
    try testing.expectEqual(@as(f32, 10), input.events.items[input.events.items.len - 1].value);
    try world.set(slider, components.Range{ .value = 10, .min = 0, .max = 10, .step = 1 });
    try testing.expect(input.pointerUp(&world, 97, 10, 0));

    input.clearEvents();
    _ = input.keyDown(&world, key_left, 0);
    const event = input.events.items[input.events.items.len - 1];
    try testing.expectEqual(Action.change, event.action);
    try testing.expectEqual(@as(f32, 9), event.value);
    _ = input.keyDown(&world, key_home, 0);
    try testing.expectEqual(@as(f32, 0), input.events.items[input.events.items.len - 1].value);
}

test "ui input: focus traversal and text editing commit, clipboard, selection, and IME" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const field = try world.spawn();
    const field2 = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(field, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 10 }, .width = .{ .px = 120 }, .height = .{ .px = 24 } });
    var text_input = components.TextInput{};
    text_input.setValue("abc");
    try world.set(field, text_input);
    try world.set(field2, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 50 }, .width = .{ .px = 120 }, .height = .{ .px = 24 } });
    try world.set(field2, components.TextInput{});
    try world.setParent(field, root);
    try world.setParent(field2, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);
    input.clearEvents();
    try testing.expect(input.pointerDown(&world, 20, 20, 0));
    try testing.expect(input.pointerUp(&world, 20, 20, 0));
    try testing.expect(input.isFocused(field));
    try testing.expect(input.editState(field) != null);
    _ = input.keyDown(&world, key_end, 0);
    // Editing is local and doesn't mutate the component until commit.
    _ = input.textInputUtf8(&world, "de");
    try testing.expectEqualStrings("abcde", input.editState(field).?.bufferSlice());
    try testing.expectEqualStrings("abc", world.get(field, components.TextInput).?.valueSlice());

    // Select all and paste over.
    _ = input.keyDown(&world, key_letter_base + 0, modifier_ctrl);
    _ = input.keyDown(&world, key_letter_base + 2, modifier_ctrl); // copy
    try testing.expectEqualStrings("abcde", input.clipboardSlice());
    _ = input.keyDown(&world, key_letter_base + 21, modifier_ctrl); // paste replaces selection
    try testing.expectEqualStrings("abcde", input.editState(field).?.bufferSlice());
    _ = input.keyDown(&world, key_backspace, 0);
    try testing.expectEqualStrings("abcd", input.editState(field).?.bufferSlice());
    _ = input.keyDown(&world, key_home, 0);
    _ = input.keyDown(&world, key_delete, 0);
    try testing.expectEqualStrings("bcd", input.editState(field).?.bufferSlice());
    _ = input.keyDown(&world, key_end, 0);

    // IME preedit stays transient; commit inserts UTF-8.
    input.imeBegin();
    input.imeUpdate("nih");
    try testing.expectEqualStrings("nih", input.editState(field).?.preeditSlice());
    input.imeCancel();
    try testing.expectEqual(@as(usize, 0), input.editState(field).?.preedit_len);
    input.imeBegin();
    input.imeUpdate("ni");
    input.imeCommit(&world, "\u{4F60}");
    try testing.expectEqualStrings("bcd\u{4F60}", input.editState(field).?.bufferSlice());

    // Enter emits commit; blur emits commit for dirty text then blur.
    input.clearEvents();
    _ = input.keyDown(&world, key_enter, 0);
    try testing.expectEqual(Action.commit, input.events.items[0].action);
    try testing.expectEqualStrings("bcd\u{4F60}", input.events.items[0].textSlice());
    _ = input.textInputUtf8(&world, "!");
    input.clearEvents();
    _ = input.keyDown(&world, key_tab, 0);
    try testing.expectEqual(Action.commit, input.events.items[0].action);
    try testing.expectEqual(Action.blur, input.events.items[1].action);
    try testing.expectEqual(Action.focus, input.events.items[2].action);
    try testing.expect(input.isFocused(field2));

    // Numeric input filters non-numeric characters.
    try world.set(field2, components.TextInput{ .kind = .numeric });
    input.setFocus(&world, field2);
    _ = input.textInputUtf8(&world, "12ab.5");
    try testing.expectEqualStrings("12.5", input.editState(field2).?.bufferSlice());
    input.setFocus(&world, null);
}

test "ui input: click, backspace, and insert keeps selection bounds valid" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const field = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(field, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 10 }, .width = .{ .px = 120 }, .height = .{ .px = 24 } });
    var text_input = components.TextInput{};
    text_input.setValue("abc");
    try world.set(field, text_input);
    try world.setParent(field, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);
    _ = input.pointerMove(&world, 100, 20);
    try testing.expect(input.pointerDown(&world, 100, 20, 0));
    try testing.expect(input.pointerUp(&world, 100, 20, 0));
    try testing.expect(input.editState(field) != null);
    _ = input.keyDown(&world, key_backspace, 0);
    try testing.expectEqualStrings("ab", input.editState(field).?.bufferSlice());
    _ = input.textInputUtf8(&world, "d!");
    try testing.expectEqualStrings("abd!", input.editState(field).?.bufferSlice());
    _ = input.keyDown(&world, key_home, 0);
    _ = input.keyDown(&world, key_delete, 0);
    try testing.expectEqualStrings("bd!", input.editState(field).?.bufferSlice());
}

const FakeClipboard = struct {
    buffer: [clipboard_capacity]u8 = @splat(0),
    len: usize = 0,

    fn write(context: ?*anyopaque, text: []const u8) void {
        const self: *FakeClipboard = @ptrCast(@alignCast(context.?));
        const length = @min(text.len, self.buffer.len);
        @memcpy(self.buffer[0..length], text[0..length]);
        self.len = length;
    }

    fn read(context: ?*anyopaque, out: []u8) usize {
        const self: *FakeClipboard = @ptrCast(@alignCast(context.?));
        const length = @min(self.len, out.len);
        @memcpy(out[0..length], self.buffer[0..length]);
        return length;
    }
};

test "ui input: text editing syncs clipboard copy/paste with host hooks" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const field = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(field, components.Layout{ .position = .absolute, .left = .{ .px = 0 }, .top = .{ .px = 0 }, .width = .{ .px = 120 }, .height = .{ .px = 24 } });
    var text_input = components.TextInput{};
    text_input.setValue("hello");
    try world.set(field, text_input);
    try world.setParent(field, root);

    var host = FakeClipboard{};
    var input = InputState.init(testing.allocator);
    defer input.deinit();
    input.clipboard_context = &host;
    input.clipboard_write = FakeClipboard.write;
    input.clipboard_read = FakeClipboard.read;
    try layoutWorld(&world, &input, 200, 100);
    input.setFocus(&world, field);
    _ = input.keyDown(&world, key_letter_base + 0, modifier_ctrl);
    _ = input.keyDown(&world, key_letter_base + 2, modifier_ctrl);
    try testing.expectEqualStrings("hello", host.buffer[0..host.len]);

    // A copy from another app/host source is picked up on paste.
    const external = "external";
    @memcpy(host.buffer[0..external.len], external);
    host.len = external.len;
    _ = input.keyDown(&world, key_letter_base + 21, modifier_ctrl);
    try testing.expectEqualStrings("external", input.editState(field).?.bufferSlice());
    input.setFocus(&world, null);
}

test "ui input: scroll offsets clamp to content extents, apply during layout, and emit events" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const scroll = try world.spawn();
    const content = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(scroll, components.Layout{
        .position = .absolute,
        .left = .{ .px = 10 },
        .top = .{ .px = 10 },
        .width = .{ .px = 100 },
        .height = .{ .px = 80 },
        .overflow = .hidden,
    });
    try world.set(scroll, components.Scroll{ .vertical = true });
    try world.set(content, components.Layout{ .width = .{ .px = 100 }, .height = .{ .px = 300 } });
    try world.setParent(scroll, root);
    try world.setParent(content, scroll);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);
    try testing.expectEqual(@as(f32, 10), world.get(content, components.Bounds).?.rect.y);
    input.clearEvents();
    try testing.expect(input.wheel(&world, 40, 40, 0, 40));
    try testing.expectEqual(@as(f32, 40), input.scrollOffset(scroll)[1]);
    try testing.expectEqual(Action.scroll, input.events.items[0].action);
    try testing.expectEqual(@as(f32, 40), input.events.items[0].value_y);
    try layoutWorld(&world, &input, 200, 100);
    try testing.expectEqual(@as(f32, -30), world.get(content, components.Bounds).?.rect.y);
    // Clamp to content height minus viewport height.
    try testing.expect(input.wheel(&world, 40, 40, 0, 10000));
    try testing.expectEqual(@as(f32, 220), input.scrollOffset(scroll)[1]);
    try testing.expect(input.wheel(&world, 40, 40, 0, -100));
    try testing.expectEqual(@as(f32, 120), input.scrollOffset(scroll)[1]);

    // Touch/pointer drag scrolls the content and keeps capture until pointer up.
    input.clearEvents();
    try testing.expect(input.pointerDown(&world, 40, 60, 0));
    try testing.expect(input.isCaptured(scroll));
    try testing.expect(input.pointerMove(&world, 40, 20));
    try testing.expectEqual(@as(f32, 160), input.scrollOffset(scroll)[1]);
    try testing.expect(input.pointerUp(&world, 40, 20, 0));
    try testing.expect(!input.isCaptured(scroll));
}

test "ui input: touch scroll takes over a nested button press but taps still click" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const scroll = try world.spawn();
    const content = try world.spawn();
    const button = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(scroll, components.Layout{
        .position = .absolute,
        .left = .{ .px = 10 },
        .top = .{ .px = 10 },
        .width = .{ .px = 100 },
        .height = .{ .px = 80 },
        .overflow = .hidden,
    });
    try world.set(scroll, components.Scroll{ .vertical = true });
    try world.set(content, components.Layout{ .width = .{ .px = 100 }, .height = .{ .px = 300 } });
    try world.set(button, components.Layout{ .position = .absolute, .left = .{ .px = 0 }, .top = .{ .px = 0 }, .width = .{ .px = 100 }, .height = .{ .px = 40 } });
    try world.set(button, components.Button{});
    try world.setParent(scroll, root);
    try world.setParent(content, scroll);
    try world.setParent(button, content);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);

    // A touch tap on the button still emits press + click.
    input.clearEvents();
    try testing.expect(input.pointerDownTouchId(&world, 40, 30, 0, 1));
    try testing.expect(input.isActive(button) and input.isCaptured(button));
    try testing.expect(input.pointerUpId(&world, 40, 30, 0, 1));
    try testing.expectEqual(Action.focus, input.events.items[0].action);
    try testing.expectEqual(Action.press, input.events.items[1].action);
    try testing.expectEqual(Action.click, input.events.items[2].action);
    try testing.expectEqual(Action.release, input.events.items[3].action);

    // A touch drag starting on the button body scrolls its ancestor after the threshold.
    input.clearEvents();
    try testing.expect(input.pointerDownTouchId(&world, 40, 30, 0, 2));
    try testing.expect(input.isCaptured(button));
    try testing.expect(input.pointerMoveId(&world, 40, 12, 2));
    try testing.expectEqual(@as(f32, 18), input.scrollOffset(scroll)[1]);
    try testing.expect(!input.isActive(button) and !input.isCaptured(button));
    try testing.expect(input.isCaptured(scroll));
    try testing.expectEqual(Action.press, input.events.items[0].action);
    try testing.expectEqual(Action.release, input.events.items[1].action);
    try testing.expectEqual(Action.scroll, input.events.items[2].action);
    try testing.expectEqual(@as(f32, 18), input.events.items[2].value_y);
    input.clearEvents();
    try testing.expect(input.pointerUpId(&world, 40, 12, 0, 2));
    try testing.expectEqual(@as(usize, 0), input.events.items.len);
    try testing.expect(!input.isCaptured(scroll));

    // Non-touch mouse drags over the same button keep the widget gesture and do not scroll.
    input.reset();
    try layoutWorld(&world, &input, 200, 100);
    input.clearEvents();
    try testing.expect(input.pointerDown(&world, 40, 30, 0));
    try testing.expect(input.pointerMove(&world, 40, 12));
    try testing.expectEqual(@as(f32, 0), input.scrollOffset(scroll)[1]);
    try testing.expect(input.isCaptured(button));
    try testing.expect(input.pointerUp(&world, 40, 30, 0));

    // Disabled nested widgets still record the scroll candidate so touch can scroll over them.
    try world.set(button, components.Button{ .disabled = true });
    input.reset();
    try layoutWorld(&world, &input, 200, 100);
    input.clearEvents();
    try testing.expect(input.pointerDownTouchId(&world, 40, 30, 0, 3));
    try testing.expect(!input.isActive(button) and input.drag == null);
    try testing.expect(input.pointerMoveId(&world, 40, 10, 3));
    try testing.expectEqual(@as(f32, 20), input.scrollOffset(scroll)[1]);
    try testing.expect(input.isCaptured(scroll));
    try testing.expect(input.pointerUpId(&world, 40, 10, 0, 3));
}

test "ui input: touch scroll over text inputs preserves horizontal selection and allows vertical scroll" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const scroll = try world.spawn();
    const content = try world.spawn();
    const field = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(scroll, components.Layout{
        .position = .absolute,
        .left = .{ .px = 10 },
        .top = .{ .px = 10 },
        .width = .{ .px = 100 },
        .height = .{ .px = 80 },
        .overflow = .hidden,
    });
    try world.set(scroll, components.Scroll{ .vertical = true });
    try world.set(content, components.Layout{ .width = .{ .px = 100 }, .height = .{ .px = 300 } });
    try world.set(field, components.Layout{ .position = .absolute, .left = .{ .px = 0 }, .top = .{ .px = 20 }, .width = .{ .px = 100 }, .height = .{ .px = 20 } });
    var text_input = components.TextInput{};
    text_input.setValue("hello world");
    try world.set(field, text_input);
    try world.setParent(scroll, root);
    try world.setParent(content, scroll);
    try world.setParent(field, content);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);

    // Horizontal movement selects text instead of scrolling, and locks out takeover for this gesture.
    input.clearEvents();
    try testing.expect(input.pointerDownTouchId(&world, 15, 40, 0, 1));
    try testing.expect(input.isFocused(field));
    try testing.expect(input.pointerMoveId(&world, 80, 40, 1));
    const selected = input.editState(field).?.selection();
    try testing.expect(selected.end > selected.start);
    try testing.expectEqual(@as(f32, 0), input.scrollOffset(scroll)[1]);
    try testing.expect(input.pointerMoveId(&world, 80, 75, 1));
    try testing.expectEqual(@as(f32, 0), input.scrollOffset(scroll)[1]);
    try testing.expect(input.pointerUpId(&world, 80, 75, 0, 1));

    // A fresh vertical drag over the text input hands off to the scroll container.
    input.clearEvents();
    try testing.expect(input.pointerDownTouchId(&world, 20, 40, 0, 2));
    try testing.expect(input.pointerMoveId(&world, 20, 15, 2));
    try testing.expectEqual(@as(f32, 25), input.scrollOffset(scroll)[1]);
    try testing.expect(input.isFocused(field) and input.edit != null);
    try testing.expect(input.isCaptured(scroll));
    try testing.expect(input.pointerUpId(&world, 20, 15, 0, 2));
}

test "ui input: touch scroll preserves horizontal range drags" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const scroll = try world.spawn();
    const content = try world.spawn();
    const range_entity = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(scroll, components.Layout{
        .position = .absolute,
        .left = .{ .px = 10 },
        .top = .{ .px = 10 },
        .width = .{ .px = 100 },
        .height = .{ .px = 80 },
        .overflow = .hidden,
    });
    try world.set(scroll, components.Scroll{ .vertical = true });
    try world.set(content, components.Layout{ .width = .{ .px = 100 }, .height = .{ .px = 300 } });
    try world.set(range_entity, components.Layout{ .position = .absolute, .left = .{ .px = 0 }, .top = .{ .px = 20 }, .width = .{ .px = 100 }, .height = .{ .px = 20 } });
    try world.set(range_entity, components.Range{ .value = 0.5 });
    try world.setParent(scroll, root);
    try world.setParent(content, scroll);
    try world.setParent(range_entity, content);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);

    input.clearEvents();
    try testing.expect(input.pointerDownTouchId(&world, 25, 40, 0, 1));
    try testing.expect(input.pointerMoveId(&world, 80, 40, 1));
    try testing.expect(input.events.items.len >= 2);
    try testing.expect(input.events.items[input.events.items.len - 1].value > 0.5);
    try testing.expectEqual(@as(f32, 0), input.scrollOffset(scroll)[1]);
    // Once horizontal dragging wins, vertical motion stays a range drag.
    try testing.expect(input.pointerMoveId(&world, 80, 75, 1));
    try testing.expectEqual(@as(f32, 0), input.scrollOffset(scroll)[1]);
    try testing.expect(input.pointerUpId(&world, 80, 75, 0, 1));
}

test "ui input: touch fling carries release velocity, decelerates, and stops at rest" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const scroll = try world.spawn();
    const content = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(scroll, components.Layout{
        .position = .absolute,
        .left = .{ .px = 10 },
        .top = .{ .px = 10 },
        .width = .{ .px = 100 },
        .height = .{ .px = 80 },
        .overflow = .hidden,
    });
    try world.set(scroll, components.Scroll{ .vertical = true });
    try world.set(content, components.Layout{ .width = .{ .px = 100 }, .height = .{ .px = 600 } });
    try world.setParent(scroll, root);
    try world.setParent(content, scroll);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);
    input.clearEvents();

    input.setEventTime(0.00);
    try testing.expect(input.pointerDownTouchId(&world, 40, 70, 0, 1));
    input.setEventTime(0.02);
    try testing.expect(input.pointerMoveId(&world, 40, 62, 1));
    input.setEventTime(0.04);
    try testing.expect(input.pointerMoveId(&world, 40, 54, 1));
    input.setEventTime(0.06);
    try testing.expect(input.pointerMoveId(&world, 40, 46, 1));
    input.setEventTime(0.08);
    try testing.expect(input.pointerMoveId(&world, 40, 38, 1));
    const released_offset = input.scrollOffset(scroll)[1];
    try testing.expect(released_offset > 0);
    input.setEventTime(0.10);
    try testing.expect(input.pointerUpId(&world, 40, 38, 0, 1));
    try testing.expect(!input.isCaptured(scroll));
    try testing.expect(input.scrollAnimating());

    // Momentum keeps moving after release, decelerates, and eventually settles within extents.
    var previous = released_offset;
    var previous_delta: f32 = std.math.inf(f32);
    var frames: usize = 0;
    var scroll_events: usize = 0;
    while (input.scrollAnimating() and frames < 240) : (frames += 1) {
        const before = input.scrollOffset(scroll)[1];
        input.clearEvents();
        const changed = input.update(&world, 1.0 / 60.0);
        const after = input.scrollOffset(scroll)[1];
        if (changed) {
            const delta = after - before;
            try testing.expect(delta >= 0);
            try testing.expect(delta <= previous_delta + 0.001);
            previous_delta = delta;
            previous = after;
            for (input.events.items) |event| {
                if (event.action == Action.scroll) scroll_events += 1;
            }
        }
    }
    try testing.expect(!input.scrollAnimating());
    try testing.expect(frames > 2 and frames < 240);
    try testing.expect(previous > released_offset + 10);
    try testing.expect(previous <= input.scrollExtents(&world, scroll)[1]);
    try testing.expect(scroll_events > 0);

    // Further frames do no work and emit nothing once settled.
    input.clearEvents();
    try testing.expect(!input.update(&world, 1.0 / 60.0));
    try testing.expectEqual(@as(usize, 0), input.events.items.len);
    try testing.expectEqual(previous, input.scrollOffset(scroll)[1]);
}

test "ui input: paused touch release does not fling, mouse drags do not fling, and new input stops momentum" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const scroll = try world.spawn();
    const content = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(scroll, components.Layout{
        .position = .absolute,
        .left = .{ .px = 10 },
        .top = .{ .px = 10 },
        .width = .{ .px = 100 },
        .height = .{ .px = 80 },
        .overflow = .hidden,
    });
    try world.set(scroll, components.Scroll{ .vertical = true });
    try world.set(content, components.Layout{ .width = .{ .px = 100 }, .height = .{ .px = 600 } });
    try world.setParent(scroll, root);
    try world.setParent(content, scroll);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 200, 100);

    // Finger paused before release: only the release sample is inside the velocity window.
    input.setEventTime(0.00);
    try testing.expect(input.pointerDownTouchId(&world, 40, 60, 0, 1));
    input.setEventTime(0.02);
    try testing.expect(input.pointerMoveId(&world, 40, 40, 1));
    input.setEventTime(0.30);
    try testing.expect(input.pointerUpId(&world, 40, 40, 0, 1));
    try testing.expect(!input.scrollAnimating());
    const paused_offset = input.scrollOffset(scroll)[1];
    try testing.expect(!input.update(&world, 0.1));
    try testing.expectEqual(paused_offset, input.scrollOffset(scroll)[1]);

    // Mouse drags may scroll but never launch touch fling momentum.
    input.setEventTime(0.40);
    try testing.expect(input.pointerDownId(&world, 40, 60, 0, 2));
    input.setEventTime(0.42);
    try testing.expect(input.pointerMoveId(&world, 40, 40, 2));
    input.setEventTime(0.44);
    try testing.expect(input.pointerMoveId(&world, 40, 20, 2));
    input.setEventTime(0.46);
    try testing.expect(input.pointerUpId(&world, 40, 20, 0, 2));
    try testing.expect(!input.scrollAnimating());
    const mouse_offset = input.scrollOffset(scroll)[1];
    try testing.expect(!input.update(&world, 0.1));
    try testing.expectEqual(mouse_offset, input.scrollOffset(scroll)[1]);

    // A fresh touch fling is cancelled by pointer down in the scroll ancestor or wheel.
    input.setEventTime(1.00);
    try testing.expect(input.pointerDownTouchId(&world, 40, 70, 0, 3));
    input.setEventTime(1.02);
    try testing.expect(input.pointerMoveId(&world, 40, 60, 3));
    input.setEventTime(1.04);
    try testing.expect(input.pointerMoveId(&world, 40, 50, 3));
    input.setEventTime(1.06);
    try testing.expect(input.pointerUpId(&world, 40, 50, 0, 3));
    try testing.expect(input.scrollAnimating());
    input.setEventTime(1.10);
    try testing.expect(input.pointerDownTouchId(&world, 40, 40, 0, 4));
    try testing.expect(!input.scrollAnimating());
    const stopped_offset = input.scrollOffset(scroll)[1];
    try testing.expect(!input.update(&world, 0.1));
    try testing.expectEqual(stopped_offset, input.scrollOffset(scroll)[1]);
    try testing.expect(input.pointerUpId(&world, 40, 40, 0, 4));

    input.setEventTime(2.00);
    try testing.expect(input.pointerDownTouchId(&world, 40, 70, 0, 5));
    input.setEventTime(2.02);
    try testing.expect(input.pointerMoveId(&world, 40, 60, 5));
    input.setEventTime(2.04);
    try testing.expect(input.pointerMoveId(&world, 40, 50, 5));
    input.setEventTime(2.06);
    try testing.expect(input.pointerUpId(&world, 40, 50, 0, 5));
    try testing.expect(input.scrollAnimating());
    try testing.expect(input.wheel(&world, 40, 40, 0, 1));
    try testing.expect(!input.scrollAnimating());

    input.setEventTime(3.00);
    try testing.expect(input.pointerDownTouchId(&world, 40, 70, 0, 6));
    input.setEventTime(3.02);
    try testing.expect(input.pointerMoveId(&world, 40, 60, 6));
    input.setEventTime(3.04);
    try testing.expect(input.pointerMoveId(&world, 40, 50, 6));
    input.setEventTime(3.06);
    try testing.expect(input.pointerUpId(&world, 40, 50, 0, 6));
    try testing.expect(input.scrollAnimating());
    input.cancelPointer();
    try testing.expect(!input.scrollAnimating());

    // Cancelling one pointer abandons its scroll drag without launching a fling.
    input.setEventTime(4.00);
    try testing.expect(input.pointerDownTouchId(&world, 40, 70, 0, 7));
    input.setEventTime(4.02);
    try testing.expect(input.pointerMoveId(&world, 40, 60, 7));
    input.setEventTime(4.04);
    try testing.expect(input.pointerMoveId(&world, 40, 50, 7));
    const before_cancel = input.scrollOffset(scroll)[1];
    input.cancelPointerId(7);
    try testing.expect(!input.pointerCaptured(7));
    try testing.expect(!input.scrollAnimating());
    try testing.expect(!input.update(&world, 0.1));
    try testing.expectEqual(before_cancel, input.scrollOffset(scroll)[1]);
}

test "ui input: splitter drag emits ordered drag_start/drag/drag_end deltas" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const splitter = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(splitter, components.Layout{ .position = .absolute, .left = .{ .px = 100 }, .top = .{ .px = 0 }, .width = .{ .px = 8 }, .height = .{ .px = 100 } });
    try world.set(splitter, components.Splitter{ .axis = .horizontal });
    try world.setParent(splitter, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 300, 100);
    input.clearEvents();
    try testing.expect(input.pointerDown(&world, 104, 50, 0));
    try testing.expectEqual(Action.drag_start, input.events.items[0].action);
    try testing.expect(input.pointerMove(&world, 114, 50));
    try testing.expect(input.pointerMove(&world, 119, 50));
    try testing.expect(input.pointerUp(&world, 119, 50, 0));
    try testing.expectEqual(@as(usize, 4), input.events.items.len);
    try testing.expectEqual(Action.drag, input.events.items[1].action);
    try testing.expectEqual(@as(f32, 10), input.events.items[1].value);
    try testing.expectEqual(@as(f32, 5), input.events.items[2].value);
    try testing.expectEqual(Action.drag_end, input.events.items[3].action);
}

test "ui input: per-pointer capture allows a second pointer beside a held joystick" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    try registerUiComponents(&world);
    const root = try world.spawn();
    const joystick = try world.spawn();
    try world.set(root, components.Root{});
    try world.set(root, components.Layout{ .width = .{ .percent = 100 }, .height = .{ .percent = 100 } });
    try world.set(joystick, components.Layout{ .position = .absolute, .left = .{ .px = 10 }, .top = .{ .px = 10 }, .width = .{ .px = 60 }, .height = .{ .px = 60 } });
    try world.set(joystick, components.Joystick{ .jump = false });
    try world.setParent(joystick, root);

    var input = InputState.init(testing.allocator);
    defer input.deinit();
    try layoutWorld(&world, &input, 220, 120);
    input.clearEvents();
    try testing.expect(input.pointerDownTouchId(&world, 40, 40, 0, 1));
    try testing.expect(input.pointerCaptured(1));
    try testing.expectEqual(joystick, input.capture.?);

    // An otherwise empty viewport press belongs to its own pointer even while the joystick
    // holds the legacy single-pointer capture mirror.
    try testing.expect(!input.pointerDownTouchId(&world, 180, 90, 0, 2));
    try testing.expect(input.pointerCaptured(1));
    try testing.expect(!input.pointerCaptured(2));
    try testing.expect(input.isOverWidget(&world, 40, 40));
    try testing.expect(!input.isOverWidget(&world, 180, 90));

    _ = input.pointerUpId(&world, 180, 90, 0, 2);
    try testing.expect(input.pointerCaptured(1));
    try testing.expect(input.pointerUpId(&world, 40, 40, 0, 1));
    try testing.expect(!input.pointerCaptured(1));
}
