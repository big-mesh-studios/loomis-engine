//! Zig editor shell built from the shared plain-data UI components.
//!
//! `Shell` owns a transient, non-snapshotted ECS UI world. `sync` patches stable keyed nodes
//! from a lightweight `View` snapshot of `EditorState`/session view data, `updateLayout` runs
//! the shared layout engine, and input is handled by the shared input controller. Widget
//! actions are queued as `Action` values for the editor runtime command path; this module
//! never mutates `EditorState` or authored documents directly.

const std = @import("std");
const loomis = @import("loomis");

const ui = loomis.ui;
const layout = ui.layout;
const components = ui.components;
const ecs = loomis.ecs;
const types = loomis.render.types;
const editor = loomis.editor;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Entity = ecs.Entity;
const World = ecs.World;
const Panel = editor.state.Panel;
const Tool = editor.state.Tool;
const GizmoMode = editor.state.GizmoMode;

pub const SideDock = enum { right, left };
pub const SplitPanel = enum { scene, side };

pub const View = struct {
    project_name: []const u8 = "",
    scene_path: []const u8 = "",
    status: []const u8 = "",
    profiler: []const u8 = "",
    selection_name: []const u8 = "",
    playing: bool = false,
    paused: bool = false,
    play_speed: f32 = 1,
    dirty: bool = false,
    can_undo: bool = false,
    can_redo: bool = false,
    active_panel: Panel = .inspector,
    mobile_panel: Panel = .scene,
    drawer_open: bool = false,
    mobile: bool = false,
    side_dock: SideDock = .right,
    left_panel_width: f32 = 240,
    right_panel_width: f32 = 340,
    tool: Tool = .select,
    gizmo: GizmoMode = .move,
    node_count: usize = 0,
    script_count: usize = 0,
};

pub const Action = union(enum) {
    undo,
    redo,
    save,
    save_all,
    toggle_play,
    play_here,
    toggle_pause,
    step_play,
    cycle_speed,
    restart_play,
    select_panel: Panel,
    select_mobile_panel: Panel,
    toggle_drawer,
    dock_side,
    reset_panels,
    resize_panel: struct { panel: SplitPanel, delta: f32 },
};

const tab_panels = [_]Panel{ .scene, .tools, .inspector, .reference, .file, .scripts };

const topbar_height: f32 = 44;
const status_height: f32 = 24;
const mobile_tabs_height: f32 = 40;
const splitter_width: f32 = 6;
const tab_height: f32 = 30;

pub const Shell = struct {
    allocator: Allocator,
    world: World,
    input: ui.input.InputState,
    keys: std.StringHashMapUnmanaged(Entity) = .empty,
    seen: std.AutoHashMapUnmanaged(u64, void) = .empty,
    button_actions: std.AutoHashMapUnmanaged(u64, Action) = .empty,
    splitter_panels: std.AutoHashMapUnmanaged(u64, SplitPanel) = .empty,
    actions: ArrayList(Action) = .empty,
    last_view: View = .{},
    last_viewport: layout.Size = .{ .width = 1100, .height = 700 },

    pub fn init(allocator: Allocator) !Shell {
        var world = World.init(allocator);
        errdefer world.deinit();
        try registerComponents(&world);
        return .{
            .allocator = allocator,
            .world = world,
            .input = ui.input.InputState.init(allocator),
        };
    }

    pub fn deinit(self: *Shell) void {
        var iterator = self.keys.iterator();
        while (iterator.next()) |entry| self.allocator.free(entry.key_ptr.*);
        self.keys.deinit(self.allocator);
        self.seen.deinit(self.allocator);
        self.button_actions.deinit(self.allocator);
        self.splitter_panels.deinit(self.allocator);
        self.actions.deinit(self.allocator);
        self.input.deinit();
        self.world.deinit();
        self.* = undefined;
    }

    fn ensureEntity(self: *Shell, key: []const u8) !Entity {
        if (self.keys.get(key)) |existing| {
            if (self.world.isAlive(existing)) {
                try self.seen.put(self.allocator, existing.toBits(), {});
                return existing;
            }
            if (self.keys.fetchRemove(key)) |removed| self.allocator.free(removed.key);
        }
        const entity = try self.world.spawn();
        const owned_key = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(owned_key);
        try self.keys.put(self.allocator, owned_key, entity);
        try self.seen.put(self.allocator, entity.toBits(), {});
        return entity;
    }

    fn setParentIfNeeded(world: *World, entity: Entity, parent: ?Entity) void {
        if (parent) |p| {
            if (world.parentOf(entity)) |existing| {
                if (existing.eql(p)) return;
            }
            world.setParent(entity, p) catch {};
        } else if (world.parentOf(entity) != null) {
            world.clearParent(entity) catch {};
        }
    }

    fn reorderChildren(world: *World, parent: Entity, desired: []const Entity) void {
        const current = world.childrenOf(parent);
        var same = current.len == desired.len;
        if (same) {
            for (current, desired) |a, b| {
                if (!a.eql(b)) {
                    same = false;
                    break;
                }
            }
        }
        if (same) return;
        for (current) |child| world.clearParent(child) catch {};
        for (desired) |child| world.setParent(child, parent) catch {};
    }

    fn container(self: *Shell, key: []const u8, parent: ?Entity, node_layout: layout.Layout, style: ?components.Style) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        try self.world.set(entity, node_layout);
        if (style) |value| {
            try self.world.set(entity, value);
        } else {
            _ = self.world.remove(entity, components.Style) catch false;
        }
        return entity;
    }

    fn text(
        self: *Shell,
        key: []const u8,
        parent: Entity,
        value: []const u8,
        pixel_size: f32,
        color: types.Color,
        node_layout: layout.Layout,
        node_style: ?components.Style,
    ) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        try self.world.set(entity, node_layout);
        if (node_style) |style| {
            try self.world.set(entity, style);
        } else {
            _ = self.world.remove(entity, components.Style) catch false;
        }
        var label = components.Text{
            .pixel_size = pixel_size,
            .color = color,
            .wrap = false,
            .overflow = .ellipsis,
        };
        label.set(value);
        try self.world.set(entity, label);
        return entity;
    }

    fn button(
        self: *Shell,
        key: []const u8,
        parent: Entity,
        label_text: []const u8,
        action: Action,
        selected: bool,
        disabled: bool,
        kind: components.ButtonKind,
        visible: bool,
    ) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        try self.world.set(entity, components.Layout{
            .height = .{ .px = 28 },
            .padding = .{
                .left = .{ .px = 6 },
                .right = .{ .px = 6 },
                .top = .{ .px = 0 },
                .bottom = .{ .px = 0 },
            },
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
            .visible = visible,
        });
        _ = self.world.remove(entity, components.Style) catch false;
        try self.world.set(entity, components.Button{
            .kind = kind,
            .disabled = disabled,
            .selected = selected,
            .toggle = kind == .tab,
        });
        try self.button_actions.put(self.allocator, entity.toBits(), action);

        var label_key: [96]u8 = undefined;
        const label_key_slice = std.fmt.bufPrint(&label_key, "{s}-label", .{key}) catch return entity;
        _ = try self.text(
            label_key_slice,
            entity,
            label_text,
            12.5,
            ui.theme.default.text,
            .{ .width = .auto, .height = .auto },
            null,
        );
        return entity;
    }

    fn splitter(self: *Shell, key: []const u8, parent: Entity, panel: SplitPanel, visible: bool) !Entity {
        const entity = try self.ensureEntity(key);
        setParentIfNeeded(&self.world, entity, parent);
        try self.world.set(entity, components.Layout{
            .width = .{ .px = splitter_width },
            .height = .{ .percent = 100 },
            .flex_shrink = 0,
            .visible = visible,
        });
        _ = self.world.remove(entity, components.Style) catch false;
        try self.world.set(entity, components.Splitter{ .axis = .horizontal });
        try self.splitter_panels.put(self.allocator, entity.toBits(), panel);
        return entity;
    }

    fn stylePanel(palette: *const ui.theme.Theme) components.Style {
        return .{
            .background = palette.surface,
            .border = palette.border,
            .border_width = 1,
            .corner_radius = 0,
        };
    }

    fn panelTitle(panel: Panel) []const u8 {
        return switch (panel) {
            .scene => "SCENE",
            .tools => "TOOLS",
            .inspector => "INSPECTOR",
            .reference => "REFERENCE",
            .file => "FILE",
            .scripts => "SCRIPTS",
        };
    }

    fn panelTabLabel(panel: Panel) []const u8 {
        return switch (panel) {
            .scene => "Scene",
            .tools => "Tools",
            .inspector => "Inspect",
            .reference => "Ref",
            .file => "File",
            .scripts => "Script",
        };
    }

    fn buildTopbar(self: *Shell, root: Entity, view: View) !void {
        const palette = &ui.theme.default;
        var bar_style = stylePanel(palette);
        bar_style.border_width = 1;
        const bar = try self.container("topbar", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = topbar_height },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{
                .left = .{ .px = 10 },
                .right = .{ .px = 10 },
                .top = .{ .px = 4 },
                .bottom = .{ .px = 4 },
            },
            .gap = 6,
            .flex_shrink = 0,
        }, bar_style);

        var title_buffer: [224]u8 = undefined;
        const title = if (view.scene_path.len > 0)
            std.fmt.bufPrint(&title_buffer, "{s} - {s}", .{ view.project_name, view.scene_path }) catch view.project_name
        else
            view.project_name;
        _ = try self.text("topbar-title", bar, if (title.len > 0) title else "Loomis Editor", 14, palette.text, .{
            .width = .auto,
            .height = .{ .px = 20 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_width = .{ .px = 60 },
        }, null);

        _ = try self.button("btn-play", bar, if (view.playing) "Stop" else "Play", .toggle_play, view.playing, false, .button, true);
        _ = try self.button("btn-play-here", bar, "Play Here", .play_here, false, view.playing, .button, true);
        _ = try self.button("btn-pause", bar, if (view.paused) "Resume" else "Pause", .toggle_pause, view.paused, !view.playing, .button, true);
        _ = try self.button("btn-step", bar, "Step", .step_play, false, !view.playing, .button, !view.mobile);
        var slow_buffer: [32]u8 = undefined;
        const slow_label = std.fmt.bufPrint(&slow_buffer, "Slow {d:.2}x", .{view.play_speed}) catch "Slow";
        _ = try self.button("btn-slow", bar, slow_label, .cycle_speed, view.play_speed != 1.0, !view.playing, .button, !view.mobile);
        _ = try self.button("btn-restart", bar, "Restart", .restart_play, false, !view.playing, .button, !view.mobile);
        _ = try self.button("btn-save", bar, if (view.dirty) "Save*" else "Save", .save, view.dirty, false, .button, true);
        _ = try self.button("btn-undo", bar, "Undo", .undo, false, !view.can_undo, .button, !view.mobile);
        _ = try self.button("btn-redo", bar, "Redo", .redo, false, !view.can_redo, .button, !view.mobile);
        _ = try self.button("btn-dock", bar, if (view.side_dock == .right) "Dock Left" else "Dock Right", .dock_side, view.side_dock == .left, false, .button, !view.mobile);
        _ = try self.button("btn-reset-panels", bar, "Reset Panels", .reset_panels, false, false, .button, !view.mobile);
        _ = try self.button("btn-drawer", bar, "Panels", .toggle_drawer, view.drawer_open, false, .button, view.mobile);
    }

    fn buildSidePanel(self: *Shell, body: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const mobile = view.mobile;
        const panel_visible = if (mobile) view.drawer_open else true;
        const panel_layout: layout.Layout = if (mobile)
            .{
                .position = .absolute,
                .left = .{ .px = 0 },
                .top = .{ .px = 0 },
                .width = .{ .percent = 88 },
                .height = .{ .percent = 100 },
                .flex_direction = .column,
                .padding = .{
                    .left = .{ .px = 8 },
                    .right = .{ .px = 8 },
                    .top = .{ .px = 8 },
                    .bottom = .{ .px = 8 },
                },
                .gap = 6,
                .visible = panel_visible,
            }
        else
            .{
                .width = .{ .px = view.right_panel_width },
                .height = .{ .percent = 100 },
                .flex_direction = .column,
                .padding = .{
                    .left = .{ .px = 8 },
                    .right = .{ .px = 8 },
                    .top = .{ .px = 8 },
                    .bottom = .{ .px = 8 },
                },
                .gap = 6,
                .flex_shrink = 0,
                .visible = panel_visible,
            };
        const panel = try self.container("side-panel", body, panel_layout, stylePanel(palette));

        const header = try self.container("side-header", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = 24 },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 6,
        }, null);
        _ = try self.text("side-heading", header, panelTitle(view.active_panel), 14, palette.text, .{
            .width = .auto,
            .flex_grow = 1,
        }, null);
        _ = try self.button("btn-drawer-close", header, "Close", .toggle_drawer, false, false, .button, mobile);

        const tabs = try self.container("panel-tabs", panel, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = tab_height },
            .flex_direction = .row,
            .align_items = .center,
            .gap = 4,
            .overflow = .hidden,
        }, null);
        for (tab_panels) |tab_panel| {
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "tab-{s}", .{@tagName(tab_panel)}) catch continue;
            const action: Action = if (mobile)
                .{ .select_mobile_panel = tab_panel }
            else
                .{ .select_panel = tab_panel };
            _ = try self.button(key, tabs, panelTabLabel(tab_panel), action, view.active_panel == tab_panel, false, .tab, true);
        }

        var info_buffer: [256]u8 = undefined;
        const info = switch (view.active_panel) {
            .scene => std.fmt.bufPrint(&info_buffer, "Scene nodes: {d}\nSelected: {s}", .{
                view.node_count,
                if (view.selection_name.len > 0) view.selection_name else "(none)",
            }) catch "",
            .tools => std.fmt.bufPrint(&info_buffer, "Tool: {s}\nGizmo: {s}", .{
                @tagName(view.tool),
                @tagName(view.gizmo),
            }) catch "",
            .inspector => std.fmt.bufPrint(&info_buffer, "Selected: {s}\nNodes: {d}", .{
                if (view.selection_name.len > 0) view.selection_name else "(none)",
                view.node_count,
            }) catch "",
            .reference => "Reference image overlay\nUse the viewport tools for opacity/visibility.",
            .file => std.fmt.bufPrint(&info_buffer, "Project: {s}\nScene: {s}", .{
                view.project_name,
                view.scene_path,
            }) catch "",
            .scripts => std.fmt.bufPrint(&info_buffer, "Project scripts: {d}", .{view.script_count}) catch "",
        };
        _ = try self.text("panel-info", panel, info, 12.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .min_height = .{ .px = 20 },
        }, null);
    }

    fn buildScenePanel(self: *Shell, body: Entity, view: View) !void {
        const palette = &ui.theme.default;
        const panel = try self.container("scene-panel", body, .{
            .width = .{ .px = view.left_panel_width },
            .height = .{ .percent = 100 },
            .flex_direction = .column,
            .padding = .{
                .left = .{ .px = 8 },
                .right = .{ .px = 8 },
                .top = .{ .px = 8 },
                .bottom = .{ .px = 8 },
            },
            .gap = 6,
            .flex_shrink = 0,
            .visible = !view.mobile,
        }, stylePanel(palette));
        _ = try self.text("scene-heading", panel, "SCENE", 14, palette.text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
        var info_buffer: [192]u8 = undefined;
        const info = std.fmt.bufPrint(&info_buffer, "Scene: {s}\nNodes: {d}", .{
            if (view.scene_path.len > 0) view.scene_path else "(unsaved)",
            view.node_count,
        }) catch "";
        _ = try self.text("scene-info", panel, info, 12.5, palette.muted_text, .{
            .width = .{ .percent = 100 },
            .height = .auto,
        }, null);
    }

    pub fn sync(self: *Shell, view: View) !void {
        self.last_view = view;
        self.seen.clearRetainingCapacity();
        self.button_actions.clearRetainingCapacity();
        self.splitter_panels.clearRetainingCapacity();
        const palette = &ui.theme.default;

        const root = try self.container("root", null, .{
            .width = .{ .percent = 100 },
            .height = .{ .percent = 100 },
            .flex_direction = .column,
            .overflow = .hidden,
        }, null);
        try self.world.set(root, components.Root{ .enabled = true });

        try self.buildTopbar(root, view);

        const body = try self.container("body", root, .{
            .width = .{ .percent = 100 },
            .height = .auto,
            .flex_direction = .row,
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .min_height = .{ .px = 80 },
            .overflow = .hidden,
        }, null);

        try self.buildScenePanel(body, view);
        const scene_split = try self.splitter("split-scene", body, .scene, !view.mobile);

        const viewport = try self.container("viewport", body, .{
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
            .height = .{ .percent = 100 },
            .min_width = .{ .px = 120 },
        }, null);

        const side_split = try self.splitter("split-side", body, .side, !view.mobile);
        try self.buildSidePanel(body, view);

        const scene_panel = self.keys.get("scene-panel").?;
        const side_panel = self.keys.get("side-panel").?;
        const body_order: []const Entity = if (view.mobile)
            &.{ viewport, scene_panel, scene_split, side_split, side_panel }
        else if (view.side_dock == .left)
            &.{ scene_panel, scene_split, side_panel, side_split, viewport }
        else
            &.{ scene_panel, scene_split, viewport, side_split, side_panel };
        reorderChildren(&self.world, body, body_order);

        const mobile_tabs = try self.container("mobile-tabs", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = mobile_tabs_height },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{
                .left = .{ .px = 6 },
                .right = .{ .px = 6 },
                .top = .{ .px = 4 },
                .bottom = .{ .px = 4 },
            },
            .gap = 4,
            .flex_shrink = 0,
            .visible = view.mobile,
        }, stylePanel(palette));
        for (tab_panels) |tab_panel| {
            var key_buffer: [48]u8 = undefined;
            const key = std.fmt.bufPrint(&key_buffer, "mtab-{s}", .{@tagName(tab_panel)}) catch continue;
            _ = try self.button(key, mobile_tabs, panelTabLabel(tab_panel), .{ .select_mobile_panel = tab_panel }, view.mobile_panel == tab_panel, false, .tab, view.mobile);
        }

        const statusbar = try self.container("statusbar", root, .{
            .width = .{ .percent = 100 },
            .height = .{ .px = status_height },
            .flex_direction = .row,
            .align_items = .center,
            .padding = .{
                .left = .{ .px = 8 },
                .right = .{ .px = 8 },
                .top = .{ .px = 2 },
                .bottom = .{ .px = 2 },
            },
            .gap = 8,
            .flex_shrink = 0,
        }, stylePanel(palette));
        _ = try self.text("status-text", statusbar, view.status, 12, palette.text, .{
            .width = .auto,
            .height = .{ .px = 18 },
            .flex_grow = 1,
            .flex_basis = .{ .px = 0 },
        }, null);
        _ = try self.text("profiler-text", statusbar, view.profiler, 11, palette.muted_text, .{
            .width = .{ .percent = 48 },
            .height = .{ .px = 18 },
        }, null);

        reorderChildren(&self.world, root, &.{ self.keys.get("topbar").?, body, mobile_tabs, statusbar });

        // Drop keyed nodes that were not part of this build (future slices may have conditional
        // controls). They are removed after building so parent references stay valid.
        var stale_keys: ArrayList([]const u8) = .empty;
        defer stale_keys.deinit(self.allocator);
        var stale_entities: ArrayList(Entity) = .empty;
        defer stale_entities.deinit(self.allocator);
        var iterator = self.keys.iterator();
        while (iterator.next()) |entry| {
            if (!self.seen.contains(entry.value_ptr.toBits())) {
                stale_keys.append(self.allocator, entry.key_ptr.*) catch {};
                stale_entities.append(self.allocator, entry.value_ptr.*) catch {};
            }
        }
        for (stale_entities.items, stale_keys.items) |stale_entity, stale_key| {
            _ = self.keys.remove(stale_key);
            self.allocator.free(stale_key);
            if (self.world.isAlive(stale_entity)) self.world.despawn(stale_entity) catch {};
        }
    }

    pub fn updateLayout(
        self: *Shell,
        viewport: layout.Size,
        fonts: ?*ui.text.FontProvider,
        textures: ?*const ui.texture.TextureProvider,
    ) void {
        self.last_viewport = viewport;
        _ = ui.world.updateWithProviders(self.allocator, &self.world, viewport, .{
            .fonts = fonts,
            .textures = textures,
            .scroll = self.input.scrollResolver(),
        }) catch {};
    }

    pub fn debugRect(self: *const Shell, key: []const u8) ?layout.Rect {
        const entity = self.keys.get(key) orelse return null;
        const bounds = self.world.get(entity, components.Bounds) orelse return null;
        if (!bounds.laid_out or !bounds.visible) return null;
        return bounds.rect;
    }

    pub fn viewportRect(self: *const Shell) layout.Rect {
        return self.debugRect("viewport") orelse .{};
    }

    fn collectActionEvents(self: *Shell) void {
        for (self.input.events.items) |event| {
            switch (event.action) {
                .click => {
                    if (self.button_actions.get(event.entity.toBits())) |action| {
                        self.actions.append(self.allocator, action) catch {};
                    }
                },
                .drag => {
                    if (self.splitter_panels.get(event.entity.toBits())) |panel| {
                        self.actions.append(self.allocator, .{ .resize_panel = .{ .panel = panel, .delta = event.value } }) catch {};
                    }
                },
                else => {},
            }
        }
        self.input.clearEvents();
    }

    pub fn pointerMove(self: *Shell, x: f32, y: f32) bool {
        const consumed = self.input.pointerMove(&self.world, x, y);
        self.collectActionEvents();
        return consumed;
    }

    pub fn pointerDown(self: *Shell, x: f32, y: f32, pointer_button: c_int) bool {
        const consumed = self.input.pointerDown(&self.world, x, y, pointer_button);
        self.collectActionEvents();
        return consumed;
    }

    pub fn pointerUp(self: *Shell, x: f32, y: f32, pointer_button: c_int) bool {
        const consumed = self.input.pointerUp(&self.world, x, y, pointer_button);
        self.collectActionEvents();
        return consumed;
    }

    pub fn pointerLeave(self: *Shell) void {
        self.input.pointerLeave(&self.world);
        self.collectActionEvents();
    }

    pub fn wheel(self: *Shell, x: f32, y: f32, dx: f32, dy: f32) bool {
        const consumed = self.input.wheel(&self.world, x, y, dx, dy);
        self.collectActionEvents();
        return consumed;
    }

    pub fn keyDown(self: *Shell, key: c_int, modifiers: c_int) bool {
        const consumed = self.input.keyDown(&self.world, key, modifiers);
        self.collectActionEvents();
        return consumed;
    }

    pub fn keyUp(self: *Shell, key: c_int, modifiers: c_int) bool {
        return self.input.keyUp(&self.world, key, modifiers);
    }

    pub fn clearActions(self: *Shell) void {
        self.actions.clearRetainingCapacity();
    }
};

fn registerComponents(world: *World) !void {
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
    _ = try world.registerRuntimeComponent(components.Bounds, "ui.Bounds");
}

const testing = std.testing;

fn expectLayout(shell: *Shell, size: layout.Size) void {
    shell.updateLayout(size, null, null);
}

test "editor shell 6a builds desktop chrome, actions, and stable keyed nodes" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var view = View{
        .project_name = "Demo",
        .scene_path = "scenes/main.scene",
        .status = "Editor ready",
        .profiler = "frame 1.0ms",
        .can_undo = true,
        .active_panel = .inspector,
        .node_count = 8,
        .script_count = 2,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });

    const root = shell.debugRect("root").?;
    try testing.expectApproxEqAbs(@as(f32, 1100), root.width, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 700), root.height, 0.01);
    const topbar = shell.debugRect("topbar").?;
    try testing.expectApproxEqAbs(@as(f32, 44), topbar.height, 0.01);
    const statusbar = shell.debugRect("statusbar").?;
    try testing.expectApproxEqAbs(@as(f32, 24), statusbar.height, 0.01);
    const viewport = shell.viewportRect();
    try testing.expect(viewport.width > 300 and viewport.height > 500);
    const scene_panel = shell.debugRect("scene-panel").?;
    try testing.expectApproxEqAbs(@as(f32, 240), scene_panel.width, 0.01);
    const side_panel = shell.debugRect("side-panel").?;
    try testing.expectApproxEqAbs(@as(f32, 340), side_panel.width, 0.01);
    try testing.expect(shell.debugRect("mobile-tabs") == null);
    try testing.expect(shell.debugRect("btn-step") != null);

    // Stable keyed node survives a sync and a model change.
    const play_before = shell.keys.get("btn-play").?;
    view.playing = true;
    view.paused = true;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 1100, .height = 700 });
    try testing.expect(shell.keys.get("btn-play").?.eql(play_before));

    // Clicking the Play/Stop button queues the matching runtime action.
    shell.clearActions();
    const play_rect = shell.debugRect("btn-play").?;
    const px = play_rect.x + play_rect.width * 0.5;
    const py = play_rect.y + play_rect.height * 0.5;
    try testing.expect(shell.pointerDown(px, py, 0));
    try testing.expect(shell.pointerUp(px, py, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .toggle_play => {},
        else => return error.ExpectedPlayAction,
    }

    // Tab click selects a panel.
    shell.clearActions();
    const scripts_rect = shell.debugRect("tab-scripts").?;
    const tx = scripts_rect.x + scripts_rect.width * 0.5;
    const ty = scripts_rect.y + scripts_rect.height * 0.5;
    try testing.expect(shell.pointerDown(tx, ty, 0));
    try testing.expect(shell.pointerUp(tx, ty, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .select_panel => |selected| try testing.expectEqual(Panel.scripts, selected),
        else => return error.ExpectedPanelAction,
    }

    // Splitter drag emits resize deltas.
    shell.clearActions();
    const splitter_rect = shell.debugRect("split-scene").?;
    const sx = splitter_rect.x + splitter_rect.width * 0.5;
    const sy = splitter_rect.y + splitter_rect.height * 0.5;
    try testing.expect(shell.pointerDown(sx, sy, 0));
    try testing.expect(shell.pointerMove(sx + 12, sy));
    try testing.expect(shell.pointerUp(sx + 12, sy, 0));
    var saw_delta = false;
    for (shell.actions.items) |action| {
        switch (action) {
            .resize_panel => |resize| {
                if (resize.panel == .scene and @abs(resize.delta - 12) < 0.01) saw_delta = true;
            },
            else => {},
        }
    }
    try testing.expect(saw_delta);
}

test "editor shell 6a mobile layout uses viewport-first tabs and drawer" {
    var shell = try Shell.init(testing.allocator);
    defer shell.deinit();
    var view = View{
        .project_name = "Mobile Demo",
        .scene_path = "scenes/main.scene",
        .status = "Ready",
        .mobile = true,
        .mobile_panel = .scene,
        .active_panel = .scene,
        .drawer_open = false,
    };
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 420, .height = 760 });
    try testing.expect(shell.debugRect("scene-panel") == null);
    try testing.expect(shell.debugRect("side-panel") == null);
    try testing.expect(shell.debugRect("mobile-tabs") != null);
    try testing.expect(shell.debugRect("btn-dock") == null);
    const viewport = shell.viewportRect();
    try testing.expect(viewport.width > 400);
    try testing.expect(viewport.height > 550);

    view.drawer_open = true;
    try shell.sync(view);
    expectLayout(&shell, .{ .width = 420, .height = 760 });
    const drawer = shell.debugRect("side-panel").?;
    try testing.expect(drawer.width > 300);
    try testing.expect(drawer.height > 500);
    try testing.expect(drawer.x < 1);

    // Mobile tab action uses the mobile panel command.
    shell.clearActions();
    const tools_rect = shell.debugRect("mtab-tools").?;
    const tx = tools_rect.x + tools_rect.width * 0.5;
    const ty = tools_rect.y + tools_rect.height * 0.5;
    try testing.expect(shell.pointerDown(tx, ty, 0));
    try testing.expect(shell.pointerUp(tx, ty, 0));
    try testing.expect(shell.actions.items.len >= 1);
    switch (shell.actions.items[shell.actions.items.len - 1]) {
        .select_mobile_panel => |selected| try testing.expectEqual(Panel.tools, selected),
        else => return error.ExpectedMobilePanelAction,
    }
}
