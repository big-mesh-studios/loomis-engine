//! Shared Loomis editor runtime: owns ProjectSession, EditorState, preview/play worlds,
//! the real RHI viewport, and the retained RmlUi facade bridge.

const std = @import("std");
const builtin = @import("builtin");
const loomis = @import("loomis");
const project = loomis.project;
const model = loomis.model;
const scene_document = loomis.scene_document;
const scene_runtime = loomis.scene_runtime;
const editor = loomis.editor;
const ecs = loomis.ecs;
const render = loomis.render;
const comp = render.components;
const rhi = render.rhi;
const scene_renderer = render.scene_renderer;
const mesh_data = render.mesh;
const types = render.types;
const math = render.math;

const Allocator = std.mem.Allocator;
const Id = loomis.Id;

const definitions_storage = [_]model.Definition{};
const script_binder = scene_runtime.ScriptBinder{
    .userdata = null,
    .attach = stubAttach,
    .detach = stubDetach,
};

fn stubAttach(_: ?*anyopaque, _: *ecs.World, _: ecs.Entity, _: []const u8) anyerror!void {}
fn stubDetach(_: ?*anyopaque, _: *ecs.World, _: ecs.Entity) anyerror!void {}

extern fn loomis_ui_init_memory(width: i32, height: i32, font_data: ?[*]const u8, font_length: c_int) c_int;
extern fn loomis_ui_shutdown() void;
extern fn loomis_ui_resize(width: i32, height: i32) void;
extern fn loomis_ui_is_dirty() c_int;
extern fn loomis_ui_invalidate() void;
extern fn loomis_ui_frame() c_int;
extern fn loomis_ui_pointer_move(x: f64, y: f64) void;
extern fn loomis_ui_pointer_down(x: f64, y: f64, button: c_int) void;
extern fn loomis_ui_pointer_up(x: f64, y: f64, button: c_int) void;
extern fn loomis_ui_pointer_leave() void;
extern fn loomis_ui_wheel(dx: f64, dy: f64) void;
extern fn loomis_ui_key_down(key: c_int, modifiers: c_int) void;
extern fn loomis_ui_key_up(key: c_int, modifiers: c_int) void;
extern fn loomis_ui_text_input_codepoint(codepoint: u32) void;
extern fn loomis_ui_set_header(
    project_name: [*]const u8,
    project_len: c_int,
    scene_path: [*]const u8,
    scene_len: c_int,
    playing: c_int,
    dirty: c_int,
    can_undo: c_int,
    can_redo: c_int,
) void;
extern fn loomis_ui_set_status(text: [*]const u8, length: c_int) void;
extern fn loomis_ui_set_layout(tool: c_int, gizmo: c_int, panel: c_int, mobile_panel: c_int, drawer_open: c_int, mobile: c_int) void;
extern fn loomis_ui_clear_nodes() void;
extern fn loomis_ui_add_node(name: [*]const u8, name_len: c_int, kind: c_int, depth: c_int, selected: c_int) void;
extern fn loomis_ui_commit_nodes() void;
extern fn loomis_ui_set_selection(
    name: [*]const u8,
    name_len: c_int,
    x: f64,
    y: f64,
    z: f64,
    yaw: f64,
    sx: f64,
    sy: f64,
    sz: f64,
    visible: c_int,
    script: [*]const u8,
    script_len: c_int,
) void;
extern fn loomis_ui_set_reference(path: [*]const u8, path_len: c_int, opacity: f64, visible: c_int) void;
extern fn loomis_ui_viewport_rect(x: *i32, y: *i32, width: *i32, height: *i32) void;
extern fn loomis_ui_poll_command() c_int;
extern fn loomis_ui_command_index() c_int;
extern fn loomis_ui_command_flag() c_int;
extern fn loomis_ui_command_value(index: c_int) f64;
extern fn loomis_ui_command_text_copy(out: [*]u8, capacity: c_int) c_int;

const CommandKind = enum(c_int) {
    none = 0,
    select_node = 1,
    rename_node = 2,
    set_transform = 3,
    set_script = 4,
    set_visible = 5,
    set_tool = 6,
    set_gizmo = 7,
    set_panel = 8,
    set_mobile_panel = 9,
    toggle_drawer = 10,
    toggle_play = 11,
    save = 12,
    undo = 13,
    redo = 14,
    add_node = 15,
    remove_node = 16,
    set_reference_visible = 17,
    set_reference_opacity = 18,
    choose_reference = 19,
    clear_reference = 20,
    reset_transform = 21,
    _,
};

pub const Runtime = struct {
    allocator: Allocator,
    io: ?std.Io = null,
    project: project.session.ProjectSession,
    state: editor.state.EditorState,
    preview: project.session.PlaySession,
    play: project.session.PlaySession,
    renderer: rhi.Renderer = .{},
    assets: scene_renderer.RenderAssets,
    scene_renderer: scene_renderer.SceneRenderer = undefined,
    preview_camera: ?ecs.Entity = null,
    play_camera: ?ecs.Entity = null,
    width: i32 = 1100,
    height: i32 = 700,
    initialized: bool = false,
    redraw_requested: bool = true,
    ui_model_dirty: bool = true,
    preview_dirty: bool = false,
    next_node_id: u64 = 1,
    status_buffer: [256]u8 = @splat(0),
    status_len: usize = 0,

    pub fn init(
        self: *Runtime,
        width: i32,
        height: i32,
        io: ?std.Io,
        project_dir: ?[]const u8,
        manifest_bytes: []const u8,
        scene_path: []const u8,
        scene_bytes: []const u8,
        font_data: []const u8,
    ) !void {
        const allocator = std.heap.page_allocator;
        self.* = .{
            .allocator = allocator,
            .io = io,
            .project = undefined,
            .state = undefined,
            .preview = project.session.PlaySession.init(allocator),
            .play = project.session.PlaySession.init(allocator),
            .assets = scene_renderer.RenderAssets.init(allocator),
            .width = @max(width, 1),
            .height = @max(height, 1),
        };

        const manifest = try project.Project.parse(allocator, manifest_bytes);
        var session = project.session.ProjectSession.init(allocator, manifest, &definitions_storage);
        errdefer session.deinit();
        if (project_dir) |dir| try session.setProjectDirectory(dir);
        _ = try session.loadSceneBytes(scene_path, scene_bytes);
        self.project = session;

        self.state = editor.state.EditorState.init(allocator);
        const initial_bytes = try self.project.encodeScene(0);
        defer allocator.free(initial_bytes);
        try self.state.loadBytes(initial_bytes, &definitions_storage);
        self.state.setViewportSize(self.width, self.height);

        try self.renderer.init();
        self.scene_renderer = scene_renderer.SceneRenderer.init(allocator, &self.renderer, &self.assets);
        _ = try self.assets.addMesh(&self.renderer, mesh_data.cube());
        _ = try self.assets.addMesh(&self.renderer, mesh_data.plane());

        try self.preview.start(&self.state.document, &definitions_storage, script_binder);

        const font_ptr: ?[*]const u8 = if (font_data.len > 0) font_data.ptr else null;
        if (loomis_ui_init_memory(self.width, self.height, font_ptr, @intCast(font_data.len)) == 0) {
            return error.UiInitFailed;
        }
        self.initialized = true;
        self.setStatus("Editor ready");
        self.syncUi();
        self.redraw_requested = true;
    }

    pub fn deinit(self: *Runtime) void {
        if (self.initialized) {
            loomis_ui_shutdown();
            self.play.deinit();
            self.preview.deinit();
            self.state.deinit();
            self.project.deinit();
            self.initialized = false;
        }
    }

    pub fn resize(self: *Runtime, width: i32, height: i32) void {
        self.width = @max(width, 1);
        self.height = @max(height, 1);
        if (!self.initialized) return;
        self.state.setViewportSize(self.width, self.height);
        loomis_ui_resize(self.width, self.height);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    pub fn setCoarsePointer(self: *Runtime, coarse: bool) void {
        if (!self.initialized) return;
        self.state.setCoarsePointer(coarse);
        self.ui_model_dirty = true;
        self.redraw_requested = true;
    }

    fn markInput(self: *Runtime) void {
        self.redraw_requested = true;
    }

    pub fn pointerMove(self: *Runtime, x: f32, y: f32) void {
        if (!self.initialized) return;
        self.markInput();
        loomis_ui_pointer_move(x, y);
    }

    pub fn pointerDown(self: *Runtime, x: f32, y: f32, button: c_int) void {
        if (!self.initialized) return;
        self.markInput();
        loomis_ui_pointer_down(x, y, button);
    }

    pub fn pointerUp(self: *Runtime, x: f32, y: f32, button: c_int) void {
        if (!self.initialized) return;
        self.markInput();
        loomis_ui_pointer_up(x, y, button);
    }

    pub fn pointerLeave(self: *Runtime) void {
        if (!self.initialized) return;
        self.markInput();
        loomis_ui_pointer_leave();
    }

    pub fn wheel(self: *Runtime, dx: f32, dy: f32) void {
        if (!self.initialized) return;
        self.markInput();
        loomis_ui_wheel(dx, dy);
    }

    pub fn keyDown(self: *Runtime, key: c_int, modifiers: c_int) void {
        if (!self.initialized) return;
        self.markInput();
        loomis_ui_key_down(key, modifiers);
    }

    pub fn keyUp(self: *Runtime, key: c_int, modifiers: c_int) void {
        if (!self.initialized) return;
        self.markInput();
        loomis_ui_key_up(key, modifiers);
    }

    pub fn textInputCodepoint(self: *Runtime, codepoint: u32) void {
        if (!self.initialized) return;
        self.markInput();
        loomis_ui_text_input_codepoint(codepoint);
    }

    pub fn textInputUtf8(self: *Runtime, text: []const u8) void {
        var index: usize = 0;
        while (index < text.len) {
            const first = text[index];
            var length: usize = 1;
            var codepoint: u32 = first;
            if (first >= 0xF0) {
                length = 4;
                codepoint = first & 0x07;
            } else if (first >= 0xE0) {
                length = 3;
                codepoint = first & 0x0F;
            } else if (first >= 0xC0) {
                length = 2;
                codepoint = first & 0x1F;
            }
            if (index + length > text.len) break;
            var offset: usize = 1;
            var valid = true;
            while (offset < length) : (offset += 1) {
                const continuation = text[index + offset];
                if ((continuation & 0xC0) != 0x80) {
                    valid = false;
                    break;
                }
                codepoint = (codepoint << 6) | (continuation & 0x3F);
            }
            if (valid) self.textInputCodepoint(codepoint);
            index += length;
        }
    }

    fn setStatus(self: *Runtime, message: []const u8) void {
        const length = @min(message.len, self.status_buffer.len);
        @memcpy(self.status_buffer[0..length], message[0..length]);
        self.status_len = length;
        self.ui_model_dirty = true;
    }

    fn setStatusFmt(self: *Runtime, comptime fmt: []const u8, args: anytype) void {
        const message = std.fmt.bufPrint(&self.status_buffer, fmt, args) catch |err| switch (err) {
            error.NoSpaceLeft => self.status_buffer[0..],
        };
        self.status_len = message.len;
        self.ui_model_dirty = true;
    }

    fn statusSlice(self: *const Runtime) []const u8 {
        return self.status_buffer[0..self.status_len];
    }

    pub fn needsRedraw(self: *const Runtime) bool {
        if (!self.initialized) return false;
        return self.redraw_requested or self.state.playing or self.ui_model_dirty or self.preview_dirty or loomis_ui_is_dirty() != 0;
    }

    pub fn frame(self: *Runtime, dt: f32) bool {
        _ = dt;
        if (!self.initialized) return false;
        self.processUiCommands();
        if (self.preview_dirty) {
            _ = self.preview.sync(&self.state.document) catch |err| {
                self.setStatusFmt("preview sync failed: {s}", .{@errorName(err)});
            };
            self.preview_dirty = false;
        }
        if (self.ui_model_dirty) {
            self.syncUi();
            self.ui_model_dirty = false;
        }
        self.renderViewport();
        loomis_ui_invalidate();
        _ = loomis_ui_frame();
        self.redraw_requested = false;
        return self.state.playing;
    }

    fn processUiCommands(self: *Runtime) void {
        var text_buffer: [128]u8 = undefined;
        while (true) {
            const raw_kind = loomis_ui_poll_command();
            if (raw_kind == 0) break;
            const kind: CommandKind = @fromBackingInt(@intCast(raw_kind));
            const index = loomis_ui_command_index();
            const flag = loomis_ui_command_flag();
            var values: [8]f64 = @splat(0);
            for (&values, 0..) |*value, i| value.* = loomis_ui_command_value(@intCast(i));
            const text_length_raw = loomis_ui_command_text_copy(&text_buffer, text_buffer.len);
            const text_length: usize = @intCast(@max(0, @min(text_length_raw, @as(c_int, text_buffer.len))));
            const text = text_buffer[0..text_length];
            self.applyCommand(kind, index, flag, values, text);
            self.ui_model_dirty = true;
            self.redraw_requested = true;
        }
    }

    fn selectedNode(self: *Runtime) ?*scene_document.SceneNode {
        return self.state.selectedNodeMut();
    }

    fn applyCommand(self: *Runtime, kind: CommandKind, index: i32, flag: i32, values: [8]f64, text: []const u8) void {
        switch (kind) {
            .select_node => {
                if (index >= 0 and index < @as(i32, @intCast(self.state.document.nodes.items.len))) {
                    const node = self.state.document.nodes.items[@intCast(index)];
                    _ = self.state.selectNode(node.id);
                    self.setStatusFmt("Selected {s}", .{node.name});
                }
            },
            .rename_node => {
                if (self.state.selection == null) return;
                if (self.state.renameSelected(text) catch |err| {
                    self.setStatusFmt("rename failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatusFmt("Renamed node to {s}", .{text});
                }
            },
            .set_transform => {
                const node = self.selectedNode() orelse return;
                var next = node.transform;
                next.position = .{ @floatCast(values[0]), @floatCast(values[1]), @floatCast(values[2]) };
                next.rotation_degrees[1] = @floatCast(values[3]);
                next.scale = .{ @floatCast(values[4]), @floatCast(values[5]), @floatCast(values[6]) };
                if (self.state.setSelectedTransform(next) catch |err| {
                    self.setStatusFmt("transform failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatusFmt("Applied transform to {s}", .{node.name});
                }
            },
            .set_script => {
                const id = self.state.selection orelse return;
                const script_name: ?[]const u8 = if (text.len == 0) null else text;
                if (self.state.setNodeScript(id, script_name) catch |err| {
                    self.setStatusFmt("script edit failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatus(if (text.len == 0) "Cleared script attachment" else "Updated script attachment");
                }
            },
            .set_visible => {
                if (self.state.setSelectedVisible(flag != 0) catch |err| {
                    self.setStatusFmt("visibility failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatus(if (flag != 0) "Node visible" else "Node hidden");
                }
            },
            .set_tool => {
                const tool_index: usize = @intCast(@max(0, @min(index, 3)));
                self.state.setTool(@fromBackingInt(@intCast(tool_index)));
                self.setStatusFmt("Tool: {s}", .{@tagName(self.state.tool)});
            },
            .set_gizmo => {
                const gizmo_index: usize = @intCast(@max(0, @min(index, 3)));
                self.state.setGizmo(@fromBackingInt(@intCast(gizmo_index)));
                self.setStatusFmt("Gizmo: {s}", .{@tagName(self.state.gizmo)});
            },
            .set_panel => {
                const panel_index: usize = @intCast(@max(0, @min(index, 4)));
                self.state.setPanel(@fromBackingInt(@intCast(panel_index)));
                self.setStatusFmt("Panel: {s}", .{@tagName(self.state.active_panel)});
            },
            .set_mobile_panel => {
                const panel_index: usize = @intCast(@max(0, @min(index, 4)));
                self.state.setMobilePanel(@fromBackingInt(@intCast(panel_index)));
                self.setStatusFmt("Panel: {s}", .{@tagName(self.state.mobile_panel)});
            },
            .toggle_drawer => {
                _ = self.state.toggleDrawer();
                self.setStatus(if (self.state.drawer_open) "Panel drawer opened" else "Panel drawer closed");
            },
            .toggle_play => self.togglePlay(),
            .save => self.saveProject(),
            .undo => {
                if (self.state.canUndo()) {
                    self.state.undo() catch |err| {
                        self.setStatusFmt("undo failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.preview_dirty = true;
                    self.setStatus("Undo");
                }
            },
            .redo => {
                if (self.state.canRedo()) {
                    self.state.redo() catch |err| {
                        self.setStatusFmt("redo failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.preview_dirty = true;
                    self.setStatus("Redo");
                }
            },
            .add_node => self.addCube(),
            .remove_node => self.removeSelected(),
            .reset_transform => {
                const node = self.selectedNode() orelse return;
                if (self.state.setSelectedTransform(.{}) catch |err| {
                    self.setStatusFmt("reset failed: {s}", .{@errorName(err)});
                    return;
                }) {
                    self.preview_dirty = true;
                    self.setStatusFmt("Reset transform: {s}", .{node.name});
                }
            },
            .set_reference_visible => {
                _ = self.state.setReferenceVisible(flag != 0) catch |err| {
                    self.setStatusFmt("reference failed: {s}", .{@errorName(err)});
                    return;
                };
                self.setStatus(if (flag != 0) "Reference image shown" else "Reference image hidden");
            },
            .set_reference_opacity => {
                _ = self.state.setReferenceOpacity(@floatCast(values[0])) catch |err| {
                    self.setStatusFmt("reference failed: {s}", .{@errorName(err)});
                    return;
                };
                self.setStatusFmt("Reference opacity {d:.2}", .{values[0]});
            },
            .choose_reference => {
                const opacity = if (self.state.document.reference) |ref| ref.opacity else 0.5;
                _ = self.state.setReference(.{
                    .asset_path = "assets/reference.png",
                    .opacity = opacity,
                    .visible = true,
                }) catch |err| {
                    self.setStatusFmt("reference failed: {s}", .{@errorName(err)});
                    return;
                };
                self.setStatus("Reference image chosen: assets/reference.png");
            },
            .clear_reference => {
                _ = self.state.setReference(null) catch |err| {
                    self.setStatusFmt("reference failed: {s}", .{@errorName(err)});
                    return;
                };
                self.setStatus("Reference image cleared");
            },
            else => {},
        }
    }

    fn togglePlay(self: *Runtime) void {
        if (self.state.playing) {
            self.play.stop();
            self.state.setPlaying(false);
            self.preview_dirty = true;
            self.setStatus("Stopped play mode");
            return;
        }
        self.play.stop();
        self.play.start(&self.state.document, &definitions_storage, script_binder) catch |err| {
            self.setStatusFmt("play start failed: {s}", .{@errorName(err)});
            return;
        };
        self.state.setPlaying(true);
        self.setStatus("Play mode: fresh forked runtime world");
    }

    fn saveProject(self: *Runtime) void {
        const bytes = self.state.encode(&definitions_storage) catch |err| {
            self.setStatusFmt("save encode failed: {s}", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(bytes);
        self.project.replaceSceneBytes(0, bytes) catch |err| {
            self.setStatusFmt("save scene failed: {s}", .{@errorName(err)});
            return;
        };
        self.project.markSceneClean(0) catch {};
        if (builtin.target.os.tag != .freestanding) {
            if (self.io) |io| {
                if (self.project.project_dir != null) {
                    self.project.saveScene(io, 0) catch |err| {
                        self.setStatusFmt("save disk failed: {s}", .{@errorName(err)});
                        return;
                    };
                    self.state.markSaved();
                    self.setStatus("Saved scene to project folder");
                    return;
                }
            }
        }
        self.state.markSaved();
        self.setStatus("Saved scene in memory");
    }

    fn addCube(self: *Runtime) void {
        var id = Id.fromWords(0xED170001, self.next_node_id);
        while (self.state.document.findNodeConst(id) != null) {
            self.next_node_id += 1;
            id = Id.fromWords(0xED170001, self.next_node_id);
        }
        self.next_node_id += 1;

        const tint = [4]f32{ 0.9, 0.72, 0.32, 1.0 };
        const tint_bytes = std.mem.sliceAsBytes(&tint);
        var fields = [_]model.FieldValue{
            .{ .name = "mesh", .value = .{ .u64 = 1 } },
            .{ .name = "tint", .value = .{ .bytes = tint_bytes } },
            .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
        };
        var components = [_]model.GeneratedComponent{
            .{ .name = "render.MeshInstance3D", .fields = &fields },
        };
        const parent_id: ?Id = blk: {
            for (self.state.document.nodes.items) |node| {
                if (node.parent == null) break :blk node.id;
            }
            break :blk null;
        };
        const name = std.fmt.allocPrint(self.allocator, "Cube {d}", .{self.next_node_id}) catch return;
        defer self.allocator.free(name);
        const node = scene_document.SceneNode{
            .id = id,
            .parent = parent_id,
            .name = name,
            .kind = .mesh,
            .transform = .{ .position = .{ 0, 0.5, 0 }, .scale = .{ 0.5, 0.5, 0.5 } },
            .components = &components,
        };
        self.state.addNode(self.state.document.nodes.items.len, node) catch |err| {
            self.setStatusFmt("add node failed: {s}", .{@errorName(err)});
            return;
        };
        self.preview_dirty = true;
        self.setStatusFmt("Added {s}", .{name});
    }

    fn removeSelected(self: *Runtime) void {
        const id = self.state.selection orelse {
            self.setStatus("No node selected");
            return;
        };
        const removed = self.state.removeNode(id) catch |err| {
            self.setStatusFmt("remove failed: {s}", .{@errorName(err)});
            return;
        };
        if (removed > 0) {
            self.preview_dirty = true;
            self.setStatusFmt("Removed {d} node(s)", .{removed});
        }
    }

    fn depthOf(document: *const scene_document.SceneDocument, node: scene_document.SceneNode) usize {
        var depth: usize = 0;
        var current = node.parent;
        var guard: usize = 0;
        while (current) |parent_id| {
            const parent = document.findNodeConst(parent_id) orelse break;
            current = parent.parent;
            depth += 1;
            guard += 1;
            if (guard > document.nodes.items.len + 1) break;
        }
        return @min(depth, 5);
    }

    fn syncUi(self: *Runtime) void {
        const project_name = self.project.manifest.name;
        const scene_path = if (self.project.activeEntry()) |entry| entry.path else "";
        loomis_ui_set_header(
            project_name.ptr,
            @intCast(project_name.len),
            scene_path.ptr,
            @intCast(scene_path.len),
            @intFromBool(self.state.playing),
            @intFromBool(self.state.isDirty()),
            @intFromBool(self.state.canUndo()),
            @intFromBool(self.state.canRedo()),
        );
        const status = self.statusSlice();
        loomis_ui_set_status(status.ptr, @intCast(status.len));
        loomis_ui_set_layout(
            @backingInt(self.state.tool),
            @backingInt(self.state.gizmo),
            @backingInt(self.state.active_panel),
            @backingInt(self.state.mobile_panel),
            @intFromBool(self.state.drawer_open),
            @intFromBool(self.state.layout == .mobile),
        );

        loomis_ui_clear_nodes();
        for (self.state.document.nodes.items) |node| {
            const selected = if (self.state.selection) |selected_id| selected_id.eql(node.id) else false;
            loomis_ui_add_node(
                node.name.ptr,
                @intCast(node.name.len),
                @backingInt(node.kind),
                @intCast(depthOf(&self.state.document, node)),
                @intFromBool(selected),
            );
        }
        loomis_ui_commit_nodes();

        if (self.state.selectedNode()) |node| {
            const script = node.script orelse "";
            loomis_ui_set_selection(
                node.name.ptr,
                @intCast(node.name.len),
                node.transform.position[0],
                node.transform.position[1],
                node.transform.position[2],
                node.transform.rotation_degrees[1],
                node.transform.scale[0],
                node.transform.scale[1],
                node.transform.scale[2],
                @intFromBool(node.visible),
                script.ptr,
                @intCast(script.len),
            );
        } else {
            const empty = "";
            loomis_ui_set_selection(empty.ptr, 0, 0, 0, 0, 0, 1, 1, 1, 1, empty.ptr, 0);
        }

        if (self.state.document.reference) |reference| {
            loomis_ui_set_reference(
                reference.asset_path.ptr,
                @intCast(reference.asset_path.len),
                reference.opacity,
                @intFromBool(reference.visible),
            );
        } else {
            const empty = "";
            loomis_ui_set_reference(empty.ptr, 0, 0.5, 0);
        }
    }

    fn findOrCreateCamera(world: *ecs.World, fallback: *?ecs.Entity) !ecs.Entity {
        var query3d = try world.query(.{comp.Camera3D}, .{});
        if (query3d.next()) |item| return item.entity;
        var query2d = try world.query(.{comp.Camera2D}, .{});
        if (query2d.next()) |item| return item.entity;
        if (fallback.*) |entity| {
            if (world.isAlive(entity)) return entity;
        }
        const entity = try world.spawn();
        try world.set(entity, comp.Camera3D{
            .eye = .{ 6.0, 4.2, 8.0 },
            .target = .{ 0.0, 0.8, 0.0 },
            .fov_degrees = 48.0,
            .near = 0.05,
            .far = 200.0,
            .layer_mask = 2,
            .background = .{ .r = 0.045, .g = 0.07, .b = 0.11, .a = 1 },
        });
        fallback.* = entity;
        return entity;
    }

    fn renderViewport(self: *Runtime) void {
        var world: *ecs.World = undefined;
        if (self.state.playing and self.play.world() != null) {
            world = self.play.world().?;
        } else if (self.preview.world()) |preview_world| {
            world = preview_world;
        } else return;

        const camera_entity = if (self.state.playing)
            findOrCreateCamera(world, &self.play_camera) catch return
        else
            findOrCreateCamera(world, &self.preview_camera) catch return;

        var rx: i32 = 0;
        var ry: i32 = 0;
        var rw: i32 = 0;
        var rh: i32 = 0;
        loomis_ui_viewport_rect(&rx, &ry, &rw, &rh);
        rx = std.math.clamp(rx, 0, self.width - 1);
        ry = std.math.clamp(ry, 0, self.height - 1);
        rw = std.math.clamp(rw, 1, self.width - rx);
        rh = std.math.clamp(rh, 1, self.height - ry);
        self.scene_renderer.renderCameraRegion(world, camera_entity, self.width, self.height, rx, ry, rw, rh, null) catch return;
        _ = math;
    }

    // ---- Debug/test inspection (used by host smoke tests) ----

    pub fn debugNodeCount(self: *const Runtime) i32 {
        return @intCast(self.state.document.nodes.items.len);
    }

    pub fn debugSelectedIndex(self: *const Runtime) i32 {
        const id = self.state.selection orelse return -1;
        for (self.state.document.nodes.items, 0..) |node, index| {
            if (node.id.eql(id)) return @intCast(index);
        }
        return -1;
    }

    pub fn debugSelectedName(self: *const Runtime) []const u8 {
        if (self.state.selectedNode()) |node| return node.name;
        return "";
    }

    pub fn debugGizmo(self: *const Runtime) i32 {
        return @backingInt(self.state.gizmo);
    }

    pub fn debugPlaying(self: *const Runtime) bool {
        return self.state.playing;
    }

    pub fn debugDirty(self: *const Runtime) bool {
        return self.state.isDirty();
    }

    pub fn debugMobile(self: *const Runtime) bool {
        return self.state.layout == .mobile;
    }

    pub fn debugDrawerOpen(self: *const Runtime) bool {
        return self.state.drawer_open;
    }

    pub fn debugStatus(self: *const Runtime) []const u8 {
        return self.statusSlice();
    }

    pub fn debugSelectedX(self: *const Runtime) f64 {
        if (self.state.selectedNode()) |node| return node.transform.position[0];
        return 0;
    }

    pub fn debugCanUndo(self: *const Runtime) bool {
        return self.state.canUndo();
    }

    pub fn debugMeshesDrawn(self: *const Runtime) i32 {
        return @intCast(self.scene_renderer.stats.meshes_drawn);
    }

    pub fn playing(self: *const Runtime) bool {
        return self.state.playing;
    }
};

test "editor runtime module compiles" {
    _ = Runtime;
    _ = math;
}
