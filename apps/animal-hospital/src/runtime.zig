//! Thin standalone host for the Animal Hospital editor project.
//!
//! The editor project (`apps/animal-hospital/project`) is authoritative: this runtime loads the
//! same cooked asset pack, authored scene document, structural `.llevel`, player controller,
//! UI HUD entities, and Luau scripts the editor uses for preview and Play. Native and web hosts
//! only provide windowing, GL, input, hot-reload file polling, and wasm-Luau bridge callbacks.

const std = @import("std");
const builtin = @import("builtin");
const loomis = @import("loomis");
const ecs = loomis.ecs;
const render = loomis.render;
const math = render.math;
const comp = render.components;
const rhi = render.rhi;
const scene_renderer = render.scene_renderer;
const scene = render.scene_renderer;
const types = render.types;
const scene_document = loomis.scene_document;
const scene_runtime = loomis.scene_runtime;
const project_session = loomis.project.session;
const script_runtime_mod = loomis.editor.script_runtime;
const level_geometry = loomis.level_geometry;
const first_person = loomis.first_person;
const collision_mod = loomis.collision;

const Entity = ecs.Entity;
const ComponentId = ecs.ComponentId;
const World = ecs.World;
const Color = types.Color;

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    width: i32 = 960,
    height: i32 = 640,
    dp_ratio: f32 = 1.0,
    renderer: rhi.Renderer = .{},
    assets: scene_renderer.RenderAssets,
    scene_renderer: scene_renderer.SceneRenderer = undefined,
    document: scene_document.SceneDocument = undefined,
    play: project_session.PlaySession,
    scripts: script_runtime_mod.ScriptRuntime,
    level_asset: level_geometry.Level = undefined,
    level_mesh: level_geometry.MeshBuild = undefined,
    controller: first_person.Controller = .{},
    camera_entity: ?Entity = null,
    font_bytes: []u8 = &.{},
    ui_fonts: loomis.ui.text.FontProvider = undefined,
    ui_textures: loomis.ui.texture.TextureProvider = undefined,
    ui_input: loomis.ui.input.InputState = undefined,
    spatial_ui: loomis.ui.spatial.Manager = undefined,
    sound_handles: [8]u32 = @splat(0),
    initialized: bool = false,
    has_document: bool = false,
    has_level: bool = false,
    last_error_code: u32 = 0,
    frame_count: u32 = 0,

    pub fn init(
        self: *Runtime,
        width: i32,
        height: i32,
        pack_bytes: []const u8,
        scene_bytes: []const u8,
        level_bytes: []const u8,
        font_bytes: []const u8,
    ) !void {
        const allocator = std.heap.page_allocator;
        self.* = .{
            .allocator = allocator,
            .width = @max(width, 1),
            .height = @max(height, 1),
            .assets = scene_renderer.RenderAssets.init(allocator),
            .play = project_session.PlaySession.init(allocator),
            .scripts = script_runtime_mod.ScriptRuntime.init(allocator),
            .spatial_ui = loomis.ui.spatial.Manager.init(allocator),
        };
        errdefer self.deinit();

        self.font_bytes = try allocator.dupe(u8, font_bytes);
        self.ui_fonts = try loomis.ui.text.FontProvider.init(allocator, self.font_bytes);
        self.ui_textures = loomis.ui.texture.TextureProvider.init(allocator);
        self.ui_input = loomis.ui.input.InputState.init(allocator);
        self.ui_input.fonts = &self.ui_fonts;

        self.document = try scene_document.decode(allocator, scene_bytes, &.{});
        self.has_document = true;
        self.level_asset = try level_geometry.decode(allocator, level_bytes);
        self.has_level = true;

        try self.renderer.init();
        self.scene_renderer = scene_renderer.SceneRenderer.init(allocator, &self.renderer, &self.assets);

        var loaded_pack = try loomis.assets.AssetPack.decode(allocator, pack_bytes);
        defer loaded_pack.deinit();

        // Match the editor's mesh handle assignment: built-in cube=1, plane=2, then manifest
        // meshes in declaration order. Authored scene MeshInstance3D handles assume this table.
        _ = try self.assets.addMesh(&self.renderer, render.mesh.cube());
        _ = try self.assets.addMesh(&self.renderer, render.mesh.plane());
        for (loaded_pack.meshes.items) |mesh_asset| {
            const handle = try self.assets.addMesh(&self.renderer, .{
                .vertices = mesh_asset.vertices,
                .indices = mesh_asset.indices,
            });
            try self.scripts.addMeshName(mesh_asset.name, handle);
        }

        for (loaded_pack.scripts.items) |script_asset| {
            var path_buffer: [160]u8 = undefined;
            const path = std.fmt.bufPrint(&path_buffer, "scripts/{s}.luau", .{script_asset.name}) catch "scripts/script.luau";
            self.scripts.addDefinition(script_asset.name, path, script_asset.source) catch {};
        }
        // Validation is deferred until every script is registered so `require` can resolve
        // modules declared later in the manifest.
        self.scripts.validateAllDefinitions();
        const sound_names = [_][]const u8{
            "blip",
            "ouch",
            "hospital-chime",
            "reception-beep",
            "computer-beep",
            "dna-beep",
            "dna-complete",
            "camera-flash",
        };
        for (sound_names, 0..) |sound_name, index| {
            if (loaded_pack.findAudio(sound_name)) |audio| {
                self.sound_handles[index] = loomis.audio.upload(audio.pcm, audio.sample_rate, audio.channels);
            }
        }

        self.level_mesh = try level_geometry.buildMesh(allocator, &self.level_asset);
        if (self.level_mesh.vertices.len > 0) {
            _ = try self.assets.addMesh(&self.renderer, self.level_mesh.meshData());
        }

        self.scripts.setCollisionMeshProvider(self, scriptMeshBounds);
        self.scripts.setCollisionMeshRayProvider(self, scriptMeshRay);
        self.scripts.beginPlay();
        try self.play.start(&self.document, &.{}, &.{}, self.scripts.binder());
        if (self.play.world()) |world| {
            self.applySceneWorld(world);
            try self.scripts.bindWorld(world);
        }
        if (self.play.sceneRuntime()) |scene_rt| {
            self.controller = first_person.Controller.bind(&self.document, scene_rt);
            self.camera_entity = if (self.controller.camera_id) |id| scene_rt.entityFor(id) else null;
            if (self.camera_entity == null) {
                if (self.play.world()) |world| {
                    var camera_query = world.query(.{comp.Camera3D}, .{}) catch null;
                    if (camera_query) |*query| {
                        if (query.next()) |item| self.camera_entity = item.entity;
                    }
                }
            }
        }
        self.initialized = true;
    }

    fn applySceneWorld(self: *Runtime, world: *World) void {
        if (self.play.sceneRuntime()) |scene_rt| {
            for (self.document.nodes.items) |node| {
                if (node.kind != .level) continue;
                const entity = scene_rt.entityFor(node.id) orelse continue;
                if (world.getMut(entity, comp.MeshInstance3D) catch null) |mesh_comp| {
                    if (self.level_mesh.vertices.len > 0) {
                        mesh_comp.mesh = @intCast(self.assets.meshes.items.len);
                        mesh_comp.layer_mask = 2;
                        mesh_comp.tint = Color{ .r = 1, .g = 1, .b = 1, .a = 1 };
                    }
                }
                const node_rotation = math.Quat.fromEulerDegrees(node.transform.rotation_degrees);
                const node_scale = node.transform.scale;
                for (self.level_mesh.colliders) |collider| {
                    if (collider.half_extents[0] <= 0 or collider.half_extents[1] <= 0 or collider.half_extents[2] <= 0) continue;
                    const scaled_center = [3]f32{
                        collider.center[0] * node_scale[0],
                        collider.center[1] * node_scale[1],
                        collider.center[2] * node_scale[2],
                    };
                    const rotated_center = node_rotation.rotate(scaled_center);
                    const world_center = [3]f32{
                        node.transform.position[0] + rotated_center[0],
                        node.transform.position[1] + rotated_center[1],
                        node.transform.position[2] + rotated_center[2],
                    };
                    const collider_entity = world.spawn() catch continue;
                    world.set(collider_entity, comp.Transform3D{
                        .position = world_center,
                        .rotation = node_rotation.multiply(math.Quat.fromAxisAngle(.{ 0, 1, 0 }, collider.yaw)).normalized(),
                    }) catch continue;
                    world.set(collider_entity, collision_mod.BoxCollider3D{
                        .half_extents = .{
                            @abs(collider.half_extents[0] * node_scale[0]),
                            @abs(collider.half_extents[1] * node_scale[1]),
                            @abs(collider.half_extents[2] * node_scale[2]),
                        },
                        .layer_mask = 1,
                        .enabled = 1,
                    }) catch continue;
                }
            }
        }
    }

    fn scriptMeshBounds(userdata: ?*anyopaque, handle: u32) ?collision_mod.Aabb {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return null));
        const mesh = self.assets.getMesh(handle) orelse return null;
        return .{ .min = mesh.bounds_min, .max = mesh.bounds_max };
    }

    fn scriptMeshRay(userdata: ?*anyopaque, handle: u32, origin: [3]f32, direction: [3]f32, max_distance: f32) ?collision_mod.RayHitData {
        const self: *Runtime = @ptrCast(@alignCast(userdata orelse return null));
        const hit = self.assets.raycastMesh(handle, origin, direction, max_distance) orelse return null;
        return .{ .distance = hit.distance, .point = hit.point, .normal = hit.normal };
    }

    pub fn deinit(self: *Runtime) void {
        if (!self.initialized and self.document.models.instances.items.len == 0 and self.font_bytes.len == 0) return;
        self.reloadCleanup();
        self.initialized = false;
    }

    fn reloadCleanup(self: *Runtime) void {
        self.scripts.stop();
        self.scripts.deinit();
        self.play.stop();
        self.play.deinit();
        if (self.has_level) {
            self.level_mesh.deinit();
            self.level_asset.deinit();
            self.has_level = false;
        }
        if (self.has_document) {
            self.document.deinit();
            self.has_document = false;
        }
        if (self.renderer.initialized) self.spatial_ui.deinit(&self.renderer);
        self.ui_input.deinit();
        self.ui_textures.deinit();
        self.ui_fonts.deinit();
        self.assets.deinit();
        if (self.font_bytes.len != 0) self.allocator.free(self.font_bytes);
        self.font_bytes = &.{};
    }

    pub fn debugInfo(self: *Runtime, out: [*]f64) void {
        out[0] = @floatFromInt(self.frame_count);
        out[1] = if (self.camera_entity != null) 1 else 0;
        out[2] = @floatFromInt(self.last_error_code);
        out[3] = @floatFromInt(self.assets.meshes.items.len);
        out[4] = @floatFromInt(self.play.world().?.entityCount());
        out[5] = if (self.play.isPlaying()) 1 else 0;
        out[6] = @floatFromInt(self.document.nodes.items.len);
        out[7] = if (self.controller.entity != null) 1 else 0;
    }

    pub fn pointerLook(self: *Runtime, dx: f32, dy: f32) void {
        if (!self.initialized) return;
        self.controller.look(dx, dy);
    }

    pub fn pointerLockActive(self: *const Runtime) bool {
        return self.initialized and self.controller.entity != null;
    }

    pub fn resize(self: *Runtime, width: i32, height: i32) void {
        if (!self.initialized) return;
        self.width = @max(width, 1);
        self.height = @max(height, 1);
    }

    pub fn setDpRatio(self: *Runtime, ratio: f32) void {
        if (!(ratio > 0) or !std.math.isFinite(ratio)) return;
        self.dp_ratio = std.math.clamp(ratio, 0.5, 4.0);
    }

    pub fn keyEvent(self: *Runtime, code: u32, down: bool) void {
        if (!self.initialized) return;
        switch (code) {
            87, 119, 38 => self.scripts.keyEvent('W', down),
            83, 115, 40 => self.scripts.keyEvent('S', down),
            65, 97, 37 => self.scripts.keyEvent('A', down),
            68, 100, 39 => self.scripts.keyEvent('D', down),
            70, 102, 69, 101 => self.scripts.keyEvent('F', down),
            9 => self.scripts.keyEvent(9, down),
            49, 50, 51 => self.scripts.keyEvent(code, down),
            else => {},
        }
    }

    pub fn charInput(self: *Runtime, code_point: u32) void {
        if (!self.initialized) return;
        if (code_point == ' ') self.scripts.requestJump();
    }

    pub fn confirm(self: *Runtime) void {
        if (!self.initialized) return;
        _ = self.scripts.emitEvent("ui.confirm", 0, 0, false, "");
    }

    pub fn pointerDown(self: *Runtime) void {
        _ = self.pointerDownAt(0, 0);
    }

    /// Route a pointer press into the HUD UI input first. Returns true when a HUD widget
    /// consumed the press; otherwise it acts as the game's Use input.
    pub fn pointerDownAt(self: *Runtime, x: f32, y: f32) bool {
        return self.pointerDownAtId(x, y, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerDownAtId(self: *Runtime, x: f32, y: f32, pointer_id: c_int) bool {
        return self.pointerDownInternal(x, y, false, pointer_id);
    }

    /// Touch presses over the viewport drive look drags instead of a synthetic Use click.
    /// HUD widgets still consume the press through the normal pointer path.
    pub fn pointerDownTouchAt(self: *Runtime, x: f32, y: f32) bool {
        return self.pointerDownTouchAtId(x, y, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerDownTouchAtId(self: *Runtime, x: f32, y: f32, pointer_id: c_int) bool {
        return self.pointerDownInternal(x, y, true, pointer_id);
    }

    pub fn setPointerEventTime(self: *Runtime, seconds: f64) void {
        self.ui_input.setEventTime(seconds);
    }

    pub fn cancelPointerId(self: *Runtime, pointer_id: c_int) void {
        if (!self.initialized) return;
        self.ui_input.cancelPointerId(pointer_id);
    }

    fn pointerDownInternal(self: *Runtime, x: f32, y: f32, touch: bool, pointer_id: c_int) bool {
        if (!self.initialized) return false;
        const logical_x = x / @max(self.dp_ratio, 0.001);
        const logical_y = y / @max(self.dp_ratio, 0.001);
        if (self.play.world()) |world| {
            const consumed = if (touch)
                self.ui_input.pointerDownTouchId(world, logical_x, logical_y, 0, pointer_id)
            else
                self.ui_input.pointerDownId(world, logical_x, logical_y, 0, pointer_id);
            if (consumed) return true;
        }
        if (!touch) self.scripts.pulseUse();
        return false;
    }

    pub fn pointerMoveAt(self: *Runtime, x: f32, y: f32) void {
        self.pointerMoveAtId(x, y, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerMoveAtId(self: *Runtime, x: f32, y: f32, pointer_id: c_int) void {
        if (!self.initialized) return;
        const world = self.play.world() orelse return;
        _ = self.ui_input.pointerMoveId(world, x / @max(self.dp_ratio, 0.001), y / @max(self.dp_ratio, 0.001), pointer_id);
    }

    pub fn pointerUpAt(self: *Runtime, x: f32, y: f32) void {
        self.pointerUpAtId(x, y, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerUpAtId(self: *Runtime, x: f32, y: f32, pointer_id: c_int) void {
        if (!self.initialized) return;
        const world = self.play.world() orelse return;
        _ = self.ui_input.pointerUpId(world, x / @max(self.dp_ratio, 0.001), y / @max(self.dp_ratio, 0.001), 0, pointer_id);
    }

    pub fn pointerUp(self: *Runtime) void {
        self.pointerUpAt(0, 0);
    }

    pub fn clearKeys(self: *Runtime) void {
        if (!self.initialized) return;
        self.scripts.clearInput();
        self.ui_input.cancelPointer();
    }

    pub fn scriptCount(self: *const Runtime) u32 {
        return @intCast(self.scripts.definitionCount());
    }

    pub fn scriptName(self: *const Runtime, index: u32) ?[]const u8 {
        const definition = self.scripts.definitionAt(index) orelse return null;
        return definition.name;
    }

    pub fn scriptSource(self: *const Runtime, name: []const u8) ?[]const u8 {
        return self.scripts.scriptSource(name);
    }

    pub fn reloadScript(self: *Runtime, name: []const u8, source: []const u8) bool {
        if (source.len == 0) return false;
        return self.scripts.reloadScript(name, source);
    }

    pub fn frame(self: *Runtime, delta_seconds: f32) void {
        if (!self.initialized) return;
        self.frame_count +%= 1;
        const dt = std.math.clamp(delta_seconds, 0.0, 0.05);
        const world = self.play.world() orelse return;
        _ = self.ui_input.update(world, dt);
        const logical = loomis.ui.layout.Size{
            .width = @as(f32, @floatFromInt(@max(self.width, 1))) / @max(self.dp_ratio, 0.001),
            .height = @as(f32, @floatFromInt(@max(self.height, 1))) / @max(self.dp_ratio, 0.001),
        };
        _ = loomis.ui.world.updateWithProviders(self.allocator, world, logical, .{
            .fonts = &self.ui_fonts,
            .textures = &self.ui_textures,
            .scroll = self.ui_input.scrollResolver(),
        }) catch {};
        self.dispatchUiEvents(world);
        if (self.play.isPlaying() and !self.play.isPaused() and dt > 0) {
            if (self.camera_entity == null) {
                if (self.play.sceneRuntime()) |scene_rt| {
                    if (self.controller.camera_id) |id| self.camera_entity = scene_rt.entityFor(id);
                }
            }
            self.controller.update(
                world,
                @floatCast(self.scripts.inputAxis(1)),
                @floatCast(self.scripts.inputAxis(0)),
                self.scripts.takeJump(),
                self.camera_entity,
                dt,
            );
            self.play.advance(dt);
            self.scripts.frame(dt);
        }
        _ = loomis.render.local_transform.updateWorld(self.allocator, world) catch {};
        self.spatial_ui.prepare(&self.renderer, self.allocator, world, .{
            .fonts = &self.ui_fonts,
            .textures = &self.ui_textures,
        }) catch |err| {
            self.last_error_code = @intFromError(err);
            return;
        };
        self.scene_renderer.setUiSurfaces(self.spatial_ui.surfaceSlice());
        if (self.camera_entity) |camera_entity| {
            self.scene_renderer.renderCamera(world, camera_entity, self.width, self.height) catch |err| {
                self.last_error_code = @intFromError(err);
                return;
            };
        }
        const viewport = loomis.ui.renderer.Viewport{
            .x = 0,
            .y = 0,
            .width = @max(self.width, 1),
            .height = @max(self.height, 1),
            .frame_width = self.width,
            .frame_height = self.height,
            .dp_ratio = self.dp_ratio,
        };
        loomis.ui.renderer.draw(self.allocator, &self.renderer, world, viewport, &self.ui_fonts, &self.ui_textures, &self.ui_input) catch return;
    }

    fn dispatchUiEvents(self: *Runtime, world: *ecs.World) void {
        if (self.ui_input.events.items.len == 0) return;
        for (self.ui_input.events.items) |event| {
            const mapped = loomis.ui.play.mapScriptEvent(world, event);
            _ = self.scripts.emitEvent(
                mapped.name,
                @backingInt(mapped.kind),
                mapped.number,
                mapped.boolean,
                mapped.textSlice(),
            );
        }
        self.ui_input.clearEvents();
    }

    pub fn pointerLockAllowed(self: *Runtime, x: f32, y: f32) bool {
        if (!self.pointerLockActive()) return false;
        const world = self.play.world() orelse return false;
        const lx = x / @max(self.dp_ratio, 0.001);
        const ly = y / @max(self.dp_ratio, 0.001);
        return !self.ui_input.isOverWidget(world, lx, ly);
    }

    // Host callback surface used by main_web.zig's Luau bridge exports and shared script API.
    pub fn scriptInputAxis(self: *Runtime, axis: i32) f64 {
        return self.scripts.inputAxis(axis);
    }

    pub fn scriptFind(self: *Runtime, name: []const u8) f64 {
        return self.scripts.findEntity(name);
    }

    pub fn scriptGet3D(self: *Runtime, bits: f64, out_x: *f64, out_y: *f64, out_z: *f64) bool {
        return self.scripts.getPosition3D(bits, out_x, out_y, out_z);
    }

    pub fn scriptGet3DX(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGet3D(bits, &x, &y, &z)) x else std.math.nan(f64);
    }

    pub fn scriptGet3DY(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGet3D(bits, &x, &y, &z)) y else std.math.nan(f64);
    }

    pub fn scriptGet3DZ(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGet3D(bits, &x, &y, &z)) z else std.math.nan(f64);
    }

    pub fn scriptSet3D(self: *Runtime, bits: f64, x: f64, y: f64, z: f64) bool {
        return self.scripts.setPosition3D(bits, x, y, z);
    }

    pub fn scriptPlaySound(self: *Runtime, sound: i32, volume: f64, loop: bool) void {
        if (sound < 0) return;
        const index: usize = @intCast(sound);
        if (index >= self.sound_handles.len) return;
        const handle = self.sound_handles[index];
        if (handle == 0) return;
        const clamped = @max(0.0, @min(volume, 1.0));
        loomis.audio.play(handle, @floatCast(clamped), loop);
    }

    pub fn scriptGetField(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, out_number: *f64, out_boolean: *c_int) i32 {
        return self.scripts.getField(bits, component_name, field_name, out_number, out_boolean);
    }

    pub fn scriptSetField(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, is_boolean: c_int, number: f64, boolean: c_int) bool {
        return self.scripts.setField(bits, component_name, field_name, is_boolean, number, boolean);
    }

    pub fn scriptQueryCount(self: *Runtime, c1: ?[]const u8, c2: ?[]const u8, c3: ?[]const u8) i32 {
        return self.scripts.queryCount(c1, c2, c3);
    }

    pub fn scriptQueryEntity(self: *Runtime, c1: ?[]const u8, c2: ?[]const u8, c3: ?[]const u8, index: i32) f64 {
        return self.scripts.queryEntity(c1, c2, c3, index);
    }

    pub fn scriptIsAlive(self: *Runtime, bits: f64) bool {
        return self.scripts.isAlive(bits);
    }

    pub fn scriptDespawn(self: *Runtime, bits: f64) bool {
        return self.scripts.despawn(bits);
    }

    pub fn scriptGetVector(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, out_values: [*]f64, max_values: i32) i32 {
        return self.scripts.getVector(bits, component_name, field_name, out_values, max_values);
    }

    pub fn scriptSetVector(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, values: [*]const f64, count: i32) bool {
        return self.scripts.setVector(bits, component_name, field_name, values, count);
    }

    pub fn scriptGetScale3D(self: *Runtime, bits: f64, out_x: *f64, out_y: *f64, out_z: *f64) bool {
        return self.scripts.getScale3D(bits, out_x, out_y, out_z);
    }

    pub fn scriptGetScale3DX(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGetScale3D(bits, &x, &y, &z)) x else std.math.nan(f64);
    }

    pub fn scriptGetScale3DY(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGetScale3D(bits, &x, &y, &z)) y else std.math.nan(f64);
    }

    pub fn scriptGetScale3DZ(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        var z: f64 = 0;
        return if (self.scriptGetScale3D(bits, &x, &y, &z)) z else std.math.nan(f64);
    }

    pub fn scriptSetScale3D(self: *Runtime, bits: f64, x: f64, y: f64, z: f64) bool {
        return self.scripts.setScale3D(bits, x, y, z);
    }

    pub fn scriptSpawn(self: *Runtime) f64 {
        return self.scripts.spawn();
    }

    pub fn scriptInsert(self: *Runtime, bits: f64, component_name: []const u8) bool {
        return self.scripts.insert(bits, component_name);
    }

    pub fn scriptRemove(self: *Runtime, bits: f64, component_name: []const u8) bool {
        return self.scripts.remove(bits, component_name);
    }

    pub fn scriptMeshHandle(self: *Runtime, name: []const u8) f64 {
        return self.scripts.meshHandle(name);
    }

    pub fn scriptSetHud(self: *Runtime, slot: i32, text: []const u8) bool {
        _ = self;
        _ = slot;
        _ = text;
        return true;
    }

    pub fn scriptSetHudPanel(self: *Runtime, label: []const u8, value: f64, max: f64) bool {
        _ = self;
        _ = label;
        _ = value;
        _ = max;
        return true;
    }

    pub fn scriptSetText(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, text: []const u8) bool {
        return self.scripts.setText(bits, component_name, field_name, text);
    }

    pub fn scriptSetParent(self: *Runtime, child: f64, parent: f64) bool {
        return self.scripts.setParent(child, parent);
    }

    pub fn scriptGetText(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, out: [*]u8, capacity: c_int) c_int {
        return self.scripts.getText(bits, component_name, field_name, out, capacity);
    }

    pub fn scriptRaycast3D(self: *Runtime, ox: f64, oy: f64, oz: f64, dx: f64, dy: f64, dz: f64, max_distance: f64, layer_mask: u32, out_values: [*]f64, max_values: c_int) f64 {
        if (max_values < 8) return 0;
        const hit = self.scripts.raycast3D(
            .{ @floatCast(ox), @floatCast(oy), @floatCast(oz) },
            .{ @floatCast(dx), @floatCast(dy), @floatCast(dz) },
            @floatCast(max_distance),
            layer_mask,
        ) orelse return 0;
        out_values[0] = hit.distance;
        out_values[1] = hit.point[0];
        out_values[2] = hit.point[1];
        out_values[3] = hit.point[2];
        out_values[4] = hit.normal[0];
        out_values[5] = hit.normal[1];
        out_values[6] = hit.normal[2];
        out_values[7] = @floatFromInt(@backingInt(hit.kind));
        return if (hit.entity) |entity| @floatFromInt(entity.toBits()) else 0;
    }

    pub fn scriptOverlapSphere3D(self: *Runtime, x: f64, y: f64, z: f64, radius: f64, layer_mask: u32, out_entities: [*]f64, max_count: c_int) c_int {
        return self.scripts.overlapSphere3D(
            .{ @floatCast(x), @floatCast(y), @floatCast(z) },
            @floatCast(radius),
            layer_mask,
            out_entities,
            max_count,
        );
    }

    pub fn scriptMoveAndSlide3D(self: *Runtime, bits: f64, dx: f64, dy: f64, dz: f64, out_values: [*]f64, max_values: c_int) c_int {
        return self.scripts.moveAndSlide3D(bits, @floatCast(dx), @floatCast(dy), @floatCast(dz), out_values, max_values);
    }

    pub fn scriptSetMoveInput(self: *Runtime, x: f64, y: f64) void {
        self.scripts.setMoveInput(x, y);
    }

    pub fn scriptJump(self: *Runtime) void {
        self.scripts.requestJump();
    }
};
