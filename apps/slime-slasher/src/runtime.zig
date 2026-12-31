//! Thin standalone host runtime for the Slime Slasher 2D editor project.
//!
//! The project under `apps/slime-slasher/project` is authoritative: this runtime loads the
//! same cooked asset pack, authored scene document, tileset/tilemap assets, HUD entities, and
//! Luau scripts the editor uses for preview and Play. Native and web hosts only provide
//! windowing, GL, input, hot-reload polling, and wasm-Luau bridge callbacks.

const std = @import("std");
const builtin = @import("builtin");
const loomis = @import("loomis");
const ecs = loomis.ecs;
const render = loomis.render;
const comp = render.components;
const rhi = render.rhi;
const scene_renderer = render.scene_renderer;
const types = render.types;
const scene_document = loomis.scene_document;
const scene_runtime = loomis.scene_runtime;
const project_session = loomis.project.session;
const script_runtime_mod = loomis.editor.script_runtime;
const ui_texture = loomis.ui.texture;
const tile_assets = loomis.tile_assets;

const Entity = ecs.Entity;
const World = ecs.World;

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
    tileset_asset: tile_assets.Tileset = undefined,
    tilemap_asset: tile_assets.Tilemap = undefined,
    tilemap_handle: u32 = 0,
    camera_entity: ?Entity = null,
    font_bytes: []u8 = &.{},
    ui_fonts: loomis.ui.text.FontProvider = undefined,
    ui_textures: ui_texture.TextureProvider = undefined,
    ui_input: loomis.ui.input.InputState = undefined,
    initialized: bool = false,
    has_document: bool = false,
    has_tilemap: bool = false,
    last_error_code: u32 = 0,
    frame_count: u32 = 0,

    pub fn init(
        self: *Runtime,
        width: i32,
        height: i32,
        pack_bytes: []const u8,
        scene_bytes: []const u8,
        tileset_bytes: []const u8,
        tilemap_bytes: []const u8,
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
        };
        errdefer self.deinit();

        self.font_bytes = try allocator.dupe(u8, font_bytes);
        self.ui_fonts = try loomis.ui.text.FontProvider.init(allocator, self.font_bytes);
        self.ui_textures = ui_texture.TextureProvider.init(allocator);
        self.ui_input = loomis.ui.input.InputState.init(allocator);
        self.ui_input.fonts = &self.ui_fonts;

        self.document = try scene_document.decode(allocator, scene_bytes, &.{});
        self.has_document = true;
        self.tileset_asset = try tile_assets.decodeTileset(allocator, tileset_bytes);
        self.tilemap_asset = try tile_assets.decodeTilemap(allocator, tilemap_bytes);
        self.has_tilemap = true;
        try self.tilemap_asset.validateAgainstTileset(&self.tileset_asset);

        try self.renderer.init();
        self.scene_renderer = scene_renderer.SceneRenderer.init(allocator, &self.renderer, &self.assets);

        var loaded_pack = try loomis.assets.AssetPack.decode(allocator, pack_bytes);
        defer loaded_pack.deinit();

        for (loaded_pack.textures.items) |texture| {
            const handle = try self.renderer.createTextureRgba(texture.width, texture.height, texture.rgba);
            try self.ui_textures.registerOrUpdate(ui_texture.idFromName(texture.name), texture.width, texture.height, handle);
        }
        for (loaded_pack.scripts.items) |script_asset| {
            var path_buffer: [160]u8 = undefined;
            const path = std.fmt.bufPrint(&path_buffer, "scripts/{s}.luau", .{script_asset.name}) catch "scripts/script.luau";
            self.scripts.addDefinition(script_asset.name, path, script_asset.source) catch {};
        }
        // Validation is deferred until every script is registered so `require` can resolve
        // modules declared later in the manifest.
        self.scripts.validateAllDefinitions();

        try self.setupTilemap();

        self.scripts.beginPlay();
        try self.play.start(&self.document, &.{}, &.{}, self.scripts.binder());
        if (self.play.world()) |world| {
            try self.scripts.bindWorld(world);
            self.applyTilemapToWorld(world);
            if (self.play.sceneRuntime()) |scene_rt| {
                for (self.document.nodes.items) |node| {
                    if (node.kind == .camera2d) {
                        self.camera_entity = scene_rt.entityFor(node.id);
                        if (self.camera_entity != null) break;
                    }
                }
            }
            if (self.camera_entity == null) {
                var camera_query = world.query(.{comp.Camera2D}, .{}) catch null;
                if (camera_query) |*query| {
                    if (query.next()) |item| self.camera_entity = item.entity;
                }
            }
        }
        self.initialized = true;
    }

    fn setupTilemap(self: *Runtime) !void {
        const allocator = self.allocator;
        self.tilemap_handle = try self.assets.addTilemap(.{
            .width = self.tilemap_asset.width,
            .height = self.tilemap_asset.height,
        });
        const layers = try allocator.alloc(scene_renderer.AuthoredLayer, self.tilemap_asset.layers.items.len);
        defer allocator.free(layers);
        for (self.tilemap_asset.layers.items, 0..) |layer, index| {
            var authored = scene_renderer.AuthoredLayer{
                .kind = layer.kind,
                .visible = layer.visible,
            };
            switch (layer.kind) {
                .plain => authored.plain_tiles = layer.plain_tiles,
                .auto_tile => {
                    authored.samples = layer.samples;
                    if (self.tileset_asset.findAutoTileSetConst(layer.auto_set)) |set| {
                        authored.auto_tiles = set.tiles;
                    }
                },
            }
            layers[index] = authored;
        }
        try self.assets.setAuthoredTilemap(self.tilemap_handle, layers);
    }

    fn applyTilemapToWorld(self: *Runtime, world: *World) void {
        const scene_rt = self.play.sceneRuntime() orelse return;
        const texture_handle = self.ui_textures.handle(ui_texture.idFromName(self.tileset_asset.atlas_texture));
        const columns: u32 = @max(self.tileset_asset.columns(), 1);
        const rows: u32 = @max(self.tileset_asset.rows(), 1);
        for (self.document.nodes.items) |node| {
            if (node.kind != .tilemap) continue;
            const entity = scene_rt.entityFor(node.id) orelse continue;
            if (world.getMut(entity, comp.TilemapRenderer) catch null) |map_renderer| {
                map_renderer.tilemap = self.tilemap_handle;
                map_renderer.texture = texture_handle;
                map_renderer.layer_mask = 1;
                map_renderer.atlas_columns = columns;
                map_renderer.atlas_rows = rows;
                map_renderer.tile_size = self.tilemap_asset.tile_size;
                map_renderer.dual_grid = 0;
            }
        }
    }

    fn resolveSpriteTextures(self: *const Runtime, world: *World) void {
        var sprites = world.query(.{comp.Sprite}, .{}) catch return;
        while (sprites.next()) |item| {
            const sprite = (world.getMut(item.entity, comp.Sprite) catch null) orelse continue;
            if (sprite.texture_asset != 0) {
                sprite.texture = self.ui_textures.handle(sprite.texture_asset);
            }
        }
    }

    pub fn deinit(self: *Runtime) void {
        if (!self.initialized and self.document.nodes.items.len == 0 and self.font_bytes.len == 0) return;
        self.scripts.stop();
        self.scripts.deinit();
        self.play.stop();
        self.play.deinit();
        if (self.has_tilemap) {
            self.tilemap_asset.deinit();
            self.tileset_asset.deinit();
            self.has_tilemap = false;
        }
        if (self.has_document) {
            self.document.deinit();
            self.has_document = false;
        }
        self.ui_input.deinit();
        self.ui_textures.deinit();
        self.ui_fonts.deinit();
        self.assets.deinit();
        if (self.font_bytes.len != 0) self.allocator.free(self.font_bytes);
        self.font_bytes = &.{};
        self.initialized = false;
    }

    pub fn debugInfo(self: *Runtime, out: [*]f64) void {
        out[0] = @floatFromInt(self.frame_count);
        out[1] = if (self.camera_entity != null) 1 else 0;
        out[2] = @floatFromInt(self.last_error_code);
        out[3] = @floatFromInt(self.assets.meshes.items.len);
        out[4] = @floatFromInt(self.play.world().?.entityCount());
        out[5] = if (self.play.isPlaying()) 1 else 0;
        out[6] = @floatFromInt(self.document.nodes.items.len);
        out[7] = if (self.tilemap_handle != 0) 1 else 0;
    }

    pub fn pointerLook(_: *Runtime, _: f32, _: f32) void {}
    pub fn pointerLockActive(_: *const Runtime) bool {
        return false;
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
            else => {},
        }
    }

    pub fn charInput(self: *Runtime, code_point: u32) void {
        if (!self.initialized) return;
        switch (code_point) {
            ' ', 'f', 'F', 'j', 'J' => self.scripts.pulseUse(),
            else => {},
        }
    }

    pub fn specialKey(self: *Runtime, code: u32) void {
        if (code == 4) self.scripts.pulseUse();
    }

    pub fn pointerDown(self: *Runtime) void {
        _ = self.pointerDownAt(0, 0);
    }

    /// Route a pointer press into the HUD UI input first. Returns true when a HUD widget
    /// consumed the press; otherwise a desktop mouse click acts as the Slash input.
    pub fn pointerDownAt(self: *Runtime, x: f32, y: f32) bool {
        return self.pointerDownAtId(x, y, loomis.ui.input.default_pointer_id);
    }

    pub fn pointerDownAtId(self: *Runtime, x: f32, y: f32, pointer_id: c_int) bool {
        return self.pointerDownInternal(x, y, false, pointer_id);
    }

    /// Touch presses over the playfield do not synthesize a slash; the HUD Attack button does.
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

    pub fn pointerLockAllowed(_: *Runtime, _: f32, _: f32) bool {
        return false;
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
        self.dispatchUiEvents(world);
        if (self.play.isPlaying() and !self.play.isPaused() and dt > 0) {
            self.play.advance(dt);
            self.scripts.frame(dt);
        }
        self.resolveSpriteTextures(world);
        self.updateUiLayout(world);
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

    fn updateUiLayout(self: *Runtime, world: *World) void {
        const logical = loomis.ui.layout.Size{
            .width = @as(f32, @floatFromInt(@max(self.width, 1))) / @max(self.dp_ratio, 0.001),
            .height = @as(f32, @floatFromInt(@max(self.height, 1))) / @max(self.dp_ratio, 0.001),
        };
        _ = loomis.ui.world.updateWithProviders(self.allocator, world, logical, .{
            .fonts = &self.ui_fonts,
            .textures = &self.ui_textures,
            .scroll = self.ui_input.scrollResolver(),
        }) catch {};
    }

    fn dispatchUiEvents(self: *Runtime, world: *World) void {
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

    pub fn scriptInputAxis(self: *Runtime, axis: i32) f64 {
        return self.scripts.inputAxis(axis);
    }

    pub fn scriptFind(self: *Runtime, name: []const u8) f64 {
        return self.scripts.findEntity(name);
    }

    pub fn scriptGet2D(self: *Runtime, bits: f64, out_x: *f64, out_y: *f64) bool {
        return self.scripts.getPosition2D(bits, out_x, out_y);
    }

    pub fn scriptSet2D(self: *Runtime, bits: f64, x: f64, y: f64) bool {
        return self.scripts.setPosition2D(bits, x, y);
    }

    pub fn scriptGet2DX(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        return if (self.scriptGet2D(bits, &x, &y)) x else std.math.nan(f64);
    }

    pub fn scriptGet2DY(self: *Runtime, bits: f64) f64 {
        var x: f64 = 0;
        var y: f64 = 0;
        return if (self.scriptGet2D(bits, &x, &y)) y else std.math.nan(f64);
    }

    pub fn scriptGet3DX(_: *Runtime, _: f64) f64 {
        return std.math.nan(f64);
    }
    pub fn scriptGet3DY(_: *Runtime, _: f64) f64 {
        return std.math.nan(f64);
    }
    pub fn scriptGet3DZ(_: *Runtime, _: f64) f64 {
        return std.math.nan(f64);
    }
    pub fn scriptSet3D(_: *Runtime, _: f64, _: f64, _: f64, _: f64) bool {
        return false;
    }
    pub fn scriptPlaySound(_: *Runtime, _: i32, _: f64, _: bool) void {}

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

    pub fn scriptGetScale3D(_: *Runtime, _: f64, _: *f64, _: *f64, _: *f64) bool {
        return false;
    }
    pub fn scriptGetScale3DX(_: *Runtime, _: f64) f64 {
        return std.math.nan(f64);
    }
    pub fn scriptGetScale3DY(_: *Runtime, _: f64) f64 {
        return std.math.nan(f64);
    }
    pub fn scriptGetScale3DZ(_: *Runtime, _: f64) f64 {
        return std.math.nan(f64);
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

    pub fn scriptMeshHandle(_: *Runtime, _: []const u8) f64 {
        return 0;
    }

    pub fn scriptSetHud(_: *Runtime, _: i32, _: []const u8) bool {
        return true;
    }

    pub fn scriptSetHudPanel(_: *Runtime, _: []const u8, _: f64, _: f64) bool {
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

    pub fn scriptEmitEvent(self: *Runtime, name: []const u8, kind: c_int, number: f64, boolean: bool, text: []const u8) bool {
        return self.scripts.emitEvent(name, kind, number, boolean, text);
    }

    pub fn scriptRaycast3D(_: *Runtime, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: u32, _: [*]f64, _: c_int) f64 {
        return 0;
    }

    pub fn scriptOverlapSphere3D(_: *Runtime, _: f64, _: f64, _: f64, _: f64, _: u32, _: [*]f64, _: c_int) c_int {
        return 0;
    }

    pub fn scriptMoveAndSlide3D(_: *Runtime, _: f64, _: f64, _: f64, _: f64, _: [*]f64, _: c_int) c_int {
        return 0;
    }

    pub fn scriptSetMoveInput(self: *Runtime, x: f64, y: f64) void {
        self.scripts.setMoveInput(x, y);
    }

    pub fn scriptJump(self: *Runtime) void {
        self.scripts.requestJump();
    }
};
