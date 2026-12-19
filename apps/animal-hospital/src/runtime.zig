//! Animal Hospital proof slice: a script-driven 3D first-person ECS world.
//!
//! The level shell, furniture, props, patient, and gameplay live in `scripts/main.luau`
//! (hot-reloadable). This runtime supplies the first-person player, AABB collision, mesh-name
//! lookup, HUD text/panels, and the direct Luau host callbacks.

const std = @import("std");
const builtin = @import("builtin");
const loomis = @import("loomis");
const ecs = loomis.ecs;
const render = loomis.render;
const math = render.math;
const comp = render.components;
const rhi = render.rhi;
const scene = render.scene_renderer;
const types = render.types;
const luau = loomis.scripting.luau;

const Entity = ecs.Entity;
const ComponentId = ecs.ComponentId;
const World = ecs.World;
const Color = types.Color;
const TextureHandle = types.TextureHandle;

const script_command_capacity = 4096;
const script_owned_capacity = 1024;
const script_slot_limit = 8;
const script_instance_limit = 64;
const mesh_slot_limit = 32;
const mesh_name_capacity = 40;

const player_start_x: f32 = 2.307;
const player_start_z: f32 = 10.362;
const player_start_yaw: f32 = std.math.pi;

const TimeState = struct {
    elapsed_seconds: f32 = 0,
    delta_seconds: f32 = 0,
};

const ViewState = struct {
    width: i32 = 960,
    height: i32 = 640,
};

const InputState = struct {
    forward: bool = false,
    back: bool = false,
    left: bool = false,
    right: bool = false,
    turn_left: bool = false,
    turn_right: bool = false,
    use_held: bool = false,
    use_pulse: bool = false,
};

const HudState = struct {
    prompt: [256]u8 = @splat(0),
    narration: [512]u8 = @splat(0),
    toast: [256]u8 = @splat(0),
    toast_timer: f32 = 0,
    panel_label: [160]u8 = @splat(0),
    panel_value: f32 = 0,
    panel_max: f32 = 0,
    photo_label: [160]u8 = @splat(0),
};

const ScriptId = struct {
    bytes: [24]u8 = @splat(0),
};

fn makeScriptId(name: []const u8) ScriptId {
    var id: ScriptId = .{};
    const length = @min(name.len, id.bytes.len);
    @memcpy(id.bytes[0..length], name[0..length]);
    return id;
}

pub const Player3D = struct {
    yaw: f32 = player_start_yaw,
    speed: f32 = 4.6,
    turn_speed: f32 = 2.4,
    eye_height: f32 = 1.6,
    radius: f32 = 0.32,
};

pub const Collider3D = struct {
    half_extents: [3]f32 = .{ 0.5, 0.5, 0.5 },
};

pub const ScriptComponent = struct {
    script_id: u32 = 0,
};

const ScriptCommand = union(enum) {
    spawn: u64,
    despawn: u64,
    insert: struct { entity: u64, component: ComponentId },
    remove: struct { entity: u64, component: ComponentId },
    set_field: struct { entity: u64, component: ComponentId, field: []const u8, value: ecs.Value },
    set_vector: struct { entity: u64, component: ComponentId, field: []const u8, values: [16]f32, count: u8 },
    set_scale3d: struct { entity: u64, x: f32, y: f32, z: f32 },
    set_position3d: struct { entity: u64, x: f32, y: f32, z: f32 },
};

const ScriptSlot = struct {
    name: [32]u8 = @splat(0),
    source: []u8 = &.{},
};

const ScriptInstance = struct {
    entity: Entity,
    script_id: u32,
    context: *luau.Context,
};

const MeshSlot = struct {
    name: [mesh_name_capacity]u8 = @splat(0),
    handle: u32 = 0,
};

fn systemPlayer(world: *World) anyerror!void {
    const time = world.resource(TimeState) orelse return;
    const input = world.resource(InputState) orelse return;
    var player_query = try world.query(.{ Player3D, comp.Transform3D }, .{});
    const player_item = player_query.next() orelse return;
    const player = (try world.getMut(player_item.entity, Player3D)).?;
    const transform = (try world.getMut(player_item.entity, comp.Transform3D)).?;

    const turn: f32 = @as(f32, @floatFromInt(@intFromBool(input.turn_right))) -
        @as(f32, @floatFromInt(@intFromBool(input.turn_left)));
    player.yaw += turn * player.turn_speed * time.delta_seconds;

    const forward_axis: f32 = @as(f32, @floatFromInt(@intFromBool(input.forward))) -
        @as(f32, @floatFromInt(@intFromBool(input.back)));
    const strafe_axis: f32 = @as(f32, @floatFromInt(@intFromBool(input.right))) -
        @as(f32, @floatFromInt(@intFromBool(input.left)));
    if (forward_axis != 0 or strafe_axis != 0) {
        const sin_yaw = @sin(player.yaw);
        const cos_yaw = @cos(player.yaw);
        var dx = sin_yaw * forward_axis - cos_yaw * strafe_axis;
        var dz = cos_yaw * forward_axis + sin_yaw * strafe_axis;
        const length = @sqrt(dx * dx + dz * dz);
        if (length > 0) {
            dx /= length;
            dz /= length;
        }
        const step = player.speed * time.delta_seconds;
        const next_x = transform.position[0] + dx * step;
        if (!playerCollides(world, next_x, transform.position[2], player.radius)) {
            transform.position[0] = next_x;
        }
        const next_z = transform.position[2] + dz * step;
        if (!playerCollides(world, transform.position[0], next_z, player.radius)) {
            transform.position[2] = next_z;
        }
    }
    transform.position[1] = 0;
}

fn playerCollides(world: *World, x: f32, z: f32, radius: f32) bool {
    var query = world.query(.{ Collider3D, comp.Transform3D }, .{}) catch return false;
    while (query.next()) |item| {
        const collider = item.values[0];
        const transform = item.values[1];
        if (@abs(x - transform.position[0]) < collider.half_extents[0] + radius and
            @abs(z - transform.position[2]) < collider.half_extents[2] + radius)
        {
            return true;
        }
    }
    return false;
}

fn updateCamera(world: *World, camera_entity: Entity) void {
    var player_query = world.query(.{ Player3D, comp.Transform3D }, .{}) catch return;
    const item = player_query.next() orelse return;
    const player = item.values[0];
    const transform = item.values[1];
    const camera = (world.getMut(camera_entity, comp.Camera3D) catch null) orelse return;
    const eye = [3]f32{
        transform.position[0],
        transform.position[1] + player.eye_height,
        transform.position[2],
    };
    const forward = [3]f32{ @sin(player.yaw), 0, @cos(player.yaw) };
    camera.eye = eye;
    camera.target = .{ eye[0] + forward[0], eye[1] + forward[1], eye[2] + forward[2] };
    camera.fov_degrees = 66.0;
    camera.near = 0.05;
    camera.far = 140.0;
    camera.background = .{ .r = 0.035, .g = 0.05, .b = 0.08, .a = 1 };
}

pub const Runtime = struct {
    world: World,
    renderer: rhi.Renderer = .{},
    assets: scene.RenderAssets,
    scene_renderer: scene.SceneRenderer = undefined,
    schedule: ecs.Schedule,
    camera_entity: Entity = Entity.null_entity,
    player_entity: Entity = Entity.null_entity,
    font_texture: TextureHandle = .{},
    blip_sound: u32 = 0,
    scripts: [script_slot_limit]ScriptSlot = undefined,
    script_count: usize = 0,
    script_instances: [script_instance_limit]ScriptInstance = undefined,
    script_instance_count: usize = 0,
    meshes: [mesh_slot_limit]MeshSlot = undefined,
    mesh_count: usize = 0,
    script_commands: [script_command_capacity]ScriptCommand = undefined,
    script_command_count: usize = 0,
    script_owned: [script_owned_capacity]Entity = undefined,
    script_owned_count: usize = 0,
    script_check_budget: i32 = 100_000,
    script_time_budget_seconds: f64 = 0.1,
    script_memory_budget_bytes: f64 = 16 * 1024 * 1024,
    ui: render.ui.UiRenderer = undefined,
    initialized: bool = false,

    pub fn init(self: *Runtime, width: i32, height: i32, pack_bytes: []const u8) !void {
        const allocator = std.heap.page_allocator;
        self.* = .{
            .world = World.init(allocator),
            .assets = scene.RenderAssets.init(allocator),
            .schedule = undefined,
        };
        _ = try self.world.registerComponent(comp.Transform2D, "render.Transform2D");
        _ = try self.world.registerComponent(comp.Transform3D, "render.Transform3D");
        _ = try self.world.registerComponent(comp.Scale3D, "render.Scale3D");
        _ = try self.world.registerComponent(comp.MeshInstance3D, "render.MeshInstance3D");
        _ = try self.world.registerComponent(comp.Camera3D, "render.Camera3D");
        _ = try self.world.registerComponent(Player3D, "game.Player3D");
        _ = try self.world.registerComponent(Collider3D, "game.Collider3D");
        _ = try self.world.registerComponent(ScriptId, "sandbox.ScriptId");
        _ = try self.world.registerComponent(ScriptComponent, "sandbox.ScriptComponent");
        _ = try self.world.registerResource(TimeState, "sandbox.Time");
        _ = try self.world.registerResource(ViewState, "sandbox.View");
        _ = try self.world.registerResource(InputState, "sandbox.Input");
        _ = try self.world.registerResource(HudState, "game.Hud");

        try self.renderer.init();
        self.scene_renderer = scene.SceneRenderer.init(allocator, &self.renderer, &self.assets);

        var loaded_pack = try loomis.assets.AssetPack.decode(allocator, pack_bytes);
        defer loaded_pack.deinit();

        for (loaded_pack.scripts.items) |script_asset| {
            if (self.script_count >= self.scripts.len) break;
            const source = allocator.dupe(u8, script_asset.source) catch continue;
            var slot = ScriptSlot{ .source = source };
            const name_length = @min(script_asset.name.len, slot.name.len);
            @memcpy(slot.name[0..name_length], script_asset.name[0..name_length]);
            self.scripts[self.script_count] = slot;
            self.script_count += 1;
        }

        const font_asset = loaded_pack.findTexture("font").?;
        self.font_texture = try self.renderer.createTextureRgba(font_asset.width, font_asset.height, font_asset.rgba);
        self.ui = render.ui.UiRenderer.init(allocator, &self.renderer, self.font_texture);

        for (loaded_pack.meshes.items) |mesh_asset| {
            if (self.mesh_count >= self.meshes.len) break;
            const handle = try self.assets.addMesh(&self.renderer, .{ .vertices = mesh_asset.vertices, .indices = mesh_asset.indices });
            var slot = MeshSlot{ .handle = handle };
            const length = @min(mesh_asset.name.len, slot.name.len - 1);
            @memcpy(slot.name[0..length], mesh_asset.name[0..length]);
            self.meshes[self.mesh_count] = slot;
            self.mesh_count += 1;
        }
        if (loaded_pack.findAudio("blip")) |audio| {
            self.blip_sound = loomis.audio.upload(audio.pcm, audio.sample_rate, audio.channels);
        }

        self.player_entity = try self.world.spawn();
        try self.world.set(self.player_entity, comp.Transform3D{
            .position = .{ player_start_x, 0, player_start_z },
        });
        try self.world.set(self.player_entity, Player3D{});
        try self.world.set(self.player_entity, makeScriptId("player"));
        self.attachScript(self.player_entity, "main");

        self.camera_entity = try self.world.spawn();
        try self.world.set(self.camera_entity, comp.Camera3D{});
        updateCamera(&self.world, self.camera_entity);

        try self.world.insertResource(TimeState{});
        try self.world.insertResource(ViewState{ .width = width, .height = height });
        try self.world.insertResource(InputState{});
        try self.world.insertResource(HudState{});

        self.schedule = ecs.Schedule.init(allocator, &self.world);
        try self.schedule.add("player_3d", systemPlayer, .{});

        self.syncScripts();
        self.applyScriptCommands();
        self.initialized = true;
    }

    pub fn resize(self: *Runtime, width: i32, height: i32) void {
        if (!self.initialized) return;
        if (self.world.resourceMut(ViewState) catch null) |view| {
            view.width = @max(width, 1);
            view.height = @max(height, 1);
        }
    }

    pub fn keyEvent(self: *Runtime, code: u32, down: bool) void {
        if (!self.initialized) return;
        const input = self.world.resourceMut(InputState) catch return orelse return;
        switch (code) {
            'W', 'w' => input.forward = down,
            'S', 's' => input.back = down,
            'A', 'a' => input.left = down,
            'D', 'd' => input.right = down,
            37 => input.turn_left = down,
            39 => input.turn_right = down,
            69 => {
                input.use_held = down;
                if (down) input.use_pulse = true;
            },
            else => {},
        }
    }

    pub fn charInput(self: *Runtime, code_point: u32) void {
        if (!self.initialized) return;
        if (code_point == ' ' or code_point == '\r' or code_point == '\n') self.pointerDown();
    }

    pub fn pointerDown(self: *Runtime) void {
        if (!self.initialized) return;
        if (self.world.resourceMut(InputState) catch null) |input| input.use_pulse = true;
    }

    pub fn clearKeys(self: *Runtime) void {
        if (!self.initialized) return;
        if (self.world.resourceMut(InputState) catch null) |input| input.* = .{};
    }

    fn scriptSlotIndex(self: *Runtime, name: []const u8) ?usize {
        for (self.scripts[0..self.script_count], 0..) |slot, index| {
            if (std.mem.eql(u8, std.mem.sliceTo(&slot.name, 0), name)) return index;
        }
        return null;
    }

    fn configureContext(self: *Runtime, context: *luau.Context) void {
        luau.setBudget(context, self.script_check_budget, self.script_time_budget_seconds);
        luau.setMemoryBudget(context, self.script_memory_budget_bytes);
    }

    fn createScriptContext(self: *Runtime, name: []const u8, source: []const u8) ?*luau.Context {
        const host = scriptHost(self);
        var error_buffer: [512]u8 = @splat(0);
        const context = luau.create(&host, name, source, &error_buffer) orelse return null;
        self.configureContext(context);
        return context;
    }

    fn attachScript(self: *Runtime, entity: Entity, name: []const u8) void {
        const index = self.scriptSlotIndex(name) orelse return;
        self.world.set(entity, ScriptComponent{ .script_id = @intCast(index + 1) }) catch {};
    }

    fn instanceIndexForEntity(self: *Runtime, entity: Entity) ?usize {
        for (self.script_instances[0..self.script_instance_count], 0..) |instance, index| {
            if (instance.entity.eql(entity)) return index;
        }
        return null;
    }

    fn contextForEntity(self: *Runtime, entity: Entity) ?*luau.Context {
        const index = self.instanceIndexForEntity(entity) orelse return null;
        return self.script_instances[index].context;
    }

    fn removeInstanceAt(self: *Runtime, index: usize) void {
        if (index >= self.script_instance_count) return;
        luau.destroy(self.script_instances[index].context);
        self.script_instances[index] = self.script_instances[self.script_instance_count - 1];
        self.script_instance_count -= 1;
    }

    fn removeInstanceForEntity(self: *Runtime, entity: Entity) void {
        if (self.instanceIndexForEntity(entity)) |index| self.removeInstanceAt(index);
    }

    fn syncScripts(self: *Runtime) void {
        var index: usize = 0;
        while (index < self.script_instance_count) {
            if (!self.world.isAlive(self.script_instances[index].entity)) {
                self.removeInstanceAt(index);
            } else {
                index += 1;
            }
        }
        var query = self.world.query(.{ScriptComponent}, .{}) catch return;
        while (query.next()) |item| {
            const component = item.values[0];
            if (component.script_id == 0 or component.script_id > self.script_count) continue;
            if (self.instanceIndexForEntity(item.entity) != null) continue;
            if (self.script_instance_count >= self.script_instances.len) break;
            const definition = &self.scripts[component.script_id - 1];
            const context = self.createScriptContext(
                std.mem.sliceTo(&definition.name, 0),
                definition.source,
            ) orelse continue;
            self.script_instances[self.script_instance_count] = .{
                .entity = item.entity,
                .script_id = component.script_id,
                .context = context,
            };
            self.script_instance_count += 1;
            _ = luau.start(context, item.entity.toBits());
        }
    }

    fn updateScripts(self: *Runtime, dt: f32) void {
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            _ = luau.frame(instance.context, dt);
            _ = luau.update(instance.context, instance.entity.toBits(), dt);
        }
    }

    fn advanceScripts(self: *Runtime, dt: f32) void {
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            _ = luau.advance(instance.context, dt);
        }
    }

    /// Validate and swap the named script for every attached entity, preserving entity handles.
    pub fn reloadScript(self: *Runtime, name: []const u8, source: []const u8) bool {
        if (source.len == 0) return false;
        const definition_index = self.scriptSlotIndex(name) orelse return false;
        const script_id: u32 = @intCast(definition_index + 1);

        var target_entities: [script_instance_limit]Entity = undefined;
        var target_count: usize = 0;
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            if (instance.script_id == script_id and target_count < target_entities.len) {
                target_entities[target_count] = instance.entity;
                target_count += 1;
            }
        }
        var new_contexts: [script_instance_limit]*luau.Context = undefined;
        var new_context_count: usize = 0;
        if (target_count == 0) {
            const probe = self.createScriptContext(name, source) orelse return false;
            luau.destroy(probe);
        } else {
            for (target_entities[0..target_count]) |_| {
                const context = self.createScriptContext(name, source) orelse {
                    for (new_contexts[0..new_context_count]) |created| luau.destroy(created);
                    return false;
                };
                new_contexts[new_context_count] = context;
                new_context_count += 1;
            }
        }
        const new_definition_source = std.heap.page_allocator.dupe(u8, source) catch {
            for (new_contexts[0..new_context_count]) |created| luau.destroy(created);
            return false;
        };

        self.script_command_count = 0;
        for (self.script_owned[0..self.script_owned_count]) |entity| {
            if (self.world.isAlive(entity)) {
                self.removeInstanceForEntity(entity);
                self.world.despawn(entity) catch {};
            }
        }
        self.script_owned_count = 0;
        self.resetHud();

        for (target_entities[0..target_count], 0..) |entity, index| {
            if (self.instanceIndexForEntity(entity)) |instance_index| {
                luau.destroy(self.script_instances[instance_index].context);
                self.script_instances[instance_index].context = new_contexts[index];
                _ = luau.start(new_contexts[index], entity.toBits());
            } else {
                luau.destroy(new_contexts[index]);
            }
        }
        if (self.scripts[definition_index].source.len > 0) {
            std.heap.page_allocator.free(self.scripts[definition_index].source);
        }
        self.scripts[definition_index].source = new_definition_source;
        self.applyScriptCommands();
        return true;
    }

    /// Configure per-entry runaway-loop guards for all script instances and future contexts.
    pub fn setScriptBudget(self: *Runtime, check_budget: i32, time_budget_seconds: f64) void {
        self.script_check_budget = @max(check_budget, 0);
        self.script_time_budget_seconds = if (std.math.isFinite(time_budget_seconds) and time_budget_seconds > 0)
            time_budget_seconds
        else
            0;
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            luau.setBudget(instance.context, self.script_check_budget, self.script_time_budget_seconds);
        }
    }

    /// Configure the per-VM memory limit in bytes for all instances and future contexts.
    pub fn setScriptMemoryBudget(self: *Runtime, budget_bytes: f64) void {
        self.script_memory_budget_bytes = if (std.math.isFinite(budget_bytes) and budget_bytes > 0)
            budget_bytes
        else
            0;
        for (self.script_instances[0..self.script_instance_count]) |instance| {
            luau.setMemoryBudget(instance.context, self.script_memory_budget_bytes);
        }
    }

    fn resetHud(self: *Runtime) void {
        if (self.world.resourceMut(HudState) catch null) |hud| hud.* = .{};
    }

    pub fn scriptCount(self: *const Runtime) u32 {
        return @intCast(self.script_count);
    }

    pub fn scriptName(self: *const Runtime, index: u32) ?[]const u8 {
        if (index >= self.script_count) return null;
        return std.mem.sliceTo(&self.scripts[index].name, 0);
    }

    fn entityFromScript(self: *Runtime, bits: f64) ?Entity {
        if (!(bits > 0) or bits > @as(f64, @floatFromInt(std.math.maxInt(u64)))) return null;
        const entity = Entity.fromBits(@intFromFloat(bits));
        if (!self.world.isAlive(entity)) return null;
        return entity;
    }

    fn entityForCommand(self: *Runtime, bits: f64) ?Entity {
        if (!(bits > 0) or bits > @as(f64, @floatFromInt(std.math.maxInt(u64)))) return null;
        const entity = Entity.fromBits(@intFromFloat(bits));
        if (self.world.isAlive(entity) or self.world.isReserved(entity)) return entity;
        return null;
    }

    fn queueCommand(self: *Runtime, command: ScriptCommand) bool {
        if (self.script_command_count >= self.script_commands.len) return false;
        self.script_commands[self.script_command_count] = command;
        self.script_command_count += 1;
        return true;
    }

    fn applyScriptCommands(self: *Runtime) void {
        var scratch: [256]u8 align(16) = undefined;
        for (self.script_commands[0..self.script_command_count]) |command| {
            switch (command) {
                .spawn => |bits| {
                    const entity = Entity.fromBits(bits);
                    if (self.world.isReserved(entity)) {
                        self.world.activateReserved(entity) catch {};
                        if (self.script_owned_count < self.script_owned.len) {
                            self.script_owned[self.script_owned_count] = entity;
                            self.script_owned_count += 1;
                        }
                    }
                },
                .despawn => |bits| {
                    const entity = Entity.fromBits(bits);
                    if (self.world.isAlive(entity)) {
                        if (self.contextForEntity(entity)) |context| _ = luau.destroyEntity(context, entity.toBits());
                        self.removeInstanceForEntity(entity);
                        self.world.despawn(entity) catch {};
                    } else if (self.world.isReserved(entity)) {
                        self.world.cancelReserved(entity) catch {};
                    }
                },
                .insert => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const meta = self.world.componentMeta(op.component);
                    if (meta.size > scratch.len) continue;
                    @memset(scratch[0..meta.size], 0);
                    self.world.setWithId(entity, op.component, &scratch) catch {};
                },
                .remove => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    _ = self.world.removeWithId(entity, op.component) catch {};
                },
                .set_field => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    self.world.setField(entity, op.component, op.field, op.value) catch {};
                },
                .set_vector => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const bytes = std.mem.sliceAsBytes(op.values[0..op.count]);
                    self.world.setField(entity, op.component, op.field, .{ .bytes = bytes }) catch {};
                },
                .set_scale3d => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const value = [3]f32{ op.x, op.y, op.z };
                    if (self.world.getMut(entity, comp.Scale3D) catch null) |scale| {
                        scale.scale = value;
                    } else {
                        self.world.set(entity, comp.Scale3D{ .scale = value }) catch {};
                    }
                },
                .set_position3d => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!self.world.isAlive(entity)) continue;
                    const transform = (self.world.getMut(entity, comp.Transform3D) catch null) orelse continue;
                    transform.position = .{ op.x, op.y, op.z };
                },
            }
        }
        self.script_command_count = 0;
    }

    pub fn scriptInputAxis(self: *Runtime, axis: i32) f64 {
        const input = self.world.resource(InputState) orelse return 0;
        return switch (axis) {
            0 => @as(f64, @floatFromInt(@intFromBool(input.forward))) - @as(f64, @floatFromInt(@intFromBool(input.back))),
            1 => @as(f64, @floatFromInt(@intFromBool(input.right))) - @as(f64, @floatFromInt(@intFromBool(input.left))),
            2 => @as(f64, @floatFromInt(@intFromBool(input.turn_right))) - @as(f64, @floatFromInt(@intFromBool(input.turn_left))),
            4 => if (input.use_held or input.use_pulse) 1 else 0,
            else => 0,
        };
    }

    pub fn scriptFind(self: *Runtime, name: []const u8) f64 {
        var query = self.world.query(.{ScriptId}, .{}) catch return 0;
        while (query.next()) |item| {
            const id = item.values[0];
            if (std.mem.eql(u8, std.mem.sliceTo(&id.bytes, 0), name)) return @floatFromInt(item.entity.toBits());
        }
        return 0;
    }

    pub fn scriptMeshHandle(self: *Runtime, name: []const u8) f64 {
        for (self.meshes[0..self.mesh_count]) |mesh| {
            if (std.mem.eql(u8, std.mem.sliceTo(&mesh.name, 0), name)) return @floatFromInt(mesh.handle);
        }
        return 0;
    }

    pub fn scriptSetHud(self: *Runtime, slot: i32, text: []const u8) bool {
        const hud = (self.world.resourceMut(HudState) catch return false) orelse return false;
        const destination: []u8 = switch (slot) {
            0 => &hud.prompt,
            1 => &hud.narration,
            2 => blk: {
                hud.toast_timer = 3.0;
                break :blk &hud.toast;
            },
            3 => &hud.photo_label,
            else => return false,
        };
        copyString(destination, text);
        return true;
    }

    pub fn scriptSetHudPanel(self: *Runtime, label: []const u8, value: f64, max: f64) bool {
        const hud = (self.world.resourceMut(HudState) catch return false) orelse return false;
        copyString(&hud.panel_label, label);
        if (label.len == 0 or !(max > 0) or !std.math.isFinite(value) or !std.math.isFinite(max)) {
            hud.panel_max = 0;
            hud.panel_value = 0;
        } else {
            hud.panel_value = @floatCast(@max(0, @min(value, max)));
            hud.panel_max = @floatCast(max);
        }
        return true;
    }

    pub fn scriptGet3D(self: *Runtime, bits: f64, out_x: *f64, out_y: *f64, out_z: *f64) bool {
        const entity = self.entityFromScript(bits) orelse return false;
        const transform = self.world.get(entity, comp.Transform3D) orelse return false;
        out_x.* = transform.position[0];
        out_y.* = transform.position[1];
        out_z.* = transform.position[2];
        return true;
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
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) return false;
        const entity = self.entityForCommand(bits) orelse return false;
        if (self.world.isAlive(entity) and !self.world.has(entity, comp.Transform3D)) return false;
        return self.queueCommand(.{ .set_position3d = .{
            .entity = entity.toBits(),
            .x = @floatCast(x),
            .y = @floatCast(y),
            .z = @floatCast(z),
        } });
    }

    pub fn scriptGetScale3D(self: *Runtime, bits: f64, out_x: *f64, out_y: *f64, out_z: *f64) bool {
        const entity = self.entityFromScript(bits) orelse return false;
        const scale = self.world.get(entity, comp.Scale3D) orelse return false;
        out_x.* = scale.scale[0];
        out_y.* = scale.scale[1];
        out_z.* = scale.scale[2];
        return true;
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
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) return false;
        const entity = self.entityForCommand(bits) orelse return false;
        return self.queueCommand(.{ .set_scale3d = .{
            .entity = entity.toBits(),
            .x = @floatCast(x),
            .y = @floatCast(y),
            .z = @floatCast(z),
        } });
    }

    pub fn scriptGetVector(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, out_values: [*]f64, max_values: i32) i32 {
        const entity = self.entityFromScript(bits) orelse return 0;
        const component_id = self.world.componentIdByName(component_name) orelse return 0;
        const field_meta = (self.world.findFieldMeta(component_id, field_name) catch return 0) orelse return 0;
        if (field_meta.kind != .bytes or field_meta.size == 0 or field_meta.size % 4 != 0) return 0;
        const count: usize = field_meta.size / 4;
        if (count > 16 or count > @as(usize, @intCast(@max(max_values, 0)))) return 0;
        const value = (self.world.getField(entity, component_id, field_name) catch return 0) orelse return 0;
        const bytes = switch (value) {
            .bytes => |data| data,
            else => return 0,
        };
        for (0..count) |index| {
            const scalar: *align(1) const f32 = @ptrCast(bytes.ptr + index * 4);
            out_values[index] = scalar.*;
        }
        return @intCast(count);
    }

    pub fn scriptSetVector(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, values: [*]const f64, count: i32) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = self.world.componentIdByName(component_name) orelse return false;
        if (self.world.isAlive(entity) and !self.world.hasId(entity, component_id)) return false;
        const field_meta = (self.world.findFieldMeta(component_id, field_name) catch return false) orelse return false;
        if (field_meta.kind != .bytes or field_meta.size == 0 or field_meta.size % 4 != 0) return false;
        const expected: i32 = @intCast(field_meta.size / 4);
        if (count != expected or count <= 0 or count > 16) return false;
        var stored: [16]f32 = undefined;
        for (0..@intCast(count)) |index| stored[index] = @floatCast(values[index]);
        return self.queueCommand(.{ .set_vector = .{
            .entity = entity.toBits(),
            .component = component_id,
            .field = field_meta.name,
            .values = stored,
            .count = @intCast(count),
        } });
    }

    pub fn scriptGetField(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, out_number: *f64, out_boolean: *c_int) i32 {
        const entity = self.entityFromScript(bits) orelse return 0;
        const component_id = self.world.componentIdByName(component_name) orelse return 0;
        const value = (self.world.getField(entity, component_id, field_name) catch return 0) orelse return 0;
        return switch (value) {
            .f32 => |number| blk: {
                out_number.* = number;
                break :blk 1;
            },
            .f64 => |number| blk: {
                out_number.* = number;
                break :blk 1;
            },
            .i64 => |number| blk: {
                out_number.* = @floatFromInt(number);
                break :blk 1;
            },
            .u64 => |number| blk: {
                out_number.* = @floatFromInt(number);
                break :blk 1;
            },
            .boolean => |flag| blk: {
                out_boolean.* = @intFromBool(flag);
                break :blk 2;
            },
            .bytes => 0,
        };
    }

    pub fn scriptSetField(self: *Runtime, bits: f64, component_name: []const u8, field_name: []const u8, is_boolean: c_int, number: f64, boolean: c_int) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = self.world.componentIdByName(component_name) orelse return false;
        if (self.world.isAlive(entity) and !self.world.hasId(entity, component_id)) return false;
        const field_meta = (self.world.findFieldMeta(component_id, field_name) catch return false) orelse return false;
        const value: ecs.Value = switch (field_meta.kind) {
            .f32 => .{ .f32 = @floatCast(number) },
            .f64 => .{ .f64 = number },
            .i64 => blk: {
                if (!std.math.isFinite(number) or number < -9.2e18 or number > 9.2e18) return false;
                break :blk .{ .i64 = @intFromFloat(number) };
            },
            .u64 => blk: {
                if (!std.math.isFinite(number) or number < 0 or number > 1.8e19) return false;
                break :blk .{ .u64 = @intFromFloat(number) };
            },
            .boolean => .{ .boolean = if (is_boolean != 0) boolean != 0 else number != 0 },
            .bytes => return false,
        };
        return self.queueCommand(.{ .set_field = .{
            .entity = entity.toBits(),
            .component = component_id,
            .field = field_meta.name,
            .value = value,
        } });
    }

    fn queryIds(self: *const Runtime, names: [3]?[]const u8, ids: *[3]ComponentId) ?usize {
        var count: usize = 0;
        for (names) |maybe_name| {
            const name = maybe_name orelse continue;
            if (name.len == 0) continue;
            ids[count] = self.world.componentIdByName(name) orelse return null;
            count += 1;
        }
        if (count == 0) return null;
        return count;
    }

    fn queryNth(self: *Runtime, names: [3]?[]const u8, wanted_index: i32, count_only: bool) struct { count: i32, entity: Entity } {
        var ids: [3]ComponentId = undefined;
        const component_count = self.queryIds(names, &ids) orelse return .{ .count = 0, .entity = Entity.null_entity };
        var driver: usize = 0;
        var smallest: usize = std.math.maxInt(usize);
        for (ids[0..component_count], 0..) |id, index| {
            const len = self.world.column(id).len();
            if (len < smallest) {
                smallest = len;
                driver = index;
            }
        }
        const driver_column = self.world.column(ids[driver]);
        var total: i32 = 0;
        for (0..driver_column.len()) |dense_index| {
            const entity_index = driver_column.entityIndexAt(dense_index);
            const entity = self.world.entityAtSlot(entity_index);
            if (!self.world.isAlive(entity)) continue;
            var matches = true;
            for (ids[0..component_count]) |id| {
                if (!self.world.hasId(entity, id)) {
                    matches = false;
                    break;
                }
            }
            if (!matches) continue;
            if (!count_only and total == wanted_index) return .{ .count = total + 1, .entity = entity };
            total += 1;
        }
        return .{ .count = total, .entity = Entity.null_entity };
    }

    pub fn scriptQueryCount(self: *Runtime, c1: ?[]const u8, c2: ?[]const u8, c3: ?[]const u8) i32 {
        return self.queryNth(.{ c1, c2, c3 }, 0, true).count;
    }

    pub fn scriptQueryEntity(self: *Runtime, c1: ?[]const u8, c2: ?[]const u8, c3: ?[]const u8, index: i32) f64 {
        const result = self.queryNth(.{ c1, c2, c3 }, index, false);
        if (result.entity.isNull()) return 0;
        return @floatFromInt(result.entity.toBits());
    }

    pub fn scriptIsAlive(self: *Runtime, bits: f64) bool {
        return self.entityFromScript(bits) != null;
    }

    pub fn scriptSpawn(self: *Runtime) f64 {
        const entity = self.world.reserveEntity() catch return 0;
        if (!self.queueCommand(.{ .spawn = entity.toBits() })) {
            self.world.cancelReserved(entity) catch {};
            return 0;
        }
        return @floatFromInt(entity.toBits());
    }

    pub fn scriptInsert(self: *Runtime, bits: f64, component_name: []const u8) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = self.world.componentIdByName(component_name) orelse return false;
        return self.queueCommand(.{ .insert = .{ .entity = entity.toBits(), .component = component_id } });
    }

    pub fn scriptRemove(self: *Runtime, bits: f64, component_name: []const u8) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = self.world.componentIdByName(component_name) orelse return false;
        if (self.world.isAlive(entity) and !self.world.hasId(entity, component_id)) return false;
        return self.queueCommand(.{ .remove = .{ .entity = entity.toBits(), .component = component_id } });
    }

    pub fn scriptDespawn(self: *Runtime, bits: f64) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        return self.queueCommand(.{ .despawn = entity.toBits() });
    }

    pub fn scriptPlaySound(self: *Runtime, sound: c_int, volume: f64, loop: bool) void {
        if (sound != 0 or self.blip_sound == 0) return;
        const clamped = @max(0.0, @min(volume, 1.0));
        loomis.audio.play(self.blip_sound, @floatCast(clamped), loop);
    }

    pub fn frame(self: *Runtime, delta_seconds: f32) void {
        if (!self.initialized) return;
        const dt = std.math.clamp(delta_seconds, 0.0, 0.05);
        if (self.world.resourceMut(TimeState) catch null) |time| {
            time.delta_seconds = dt;
            time.elapsed_seconds += dt;
        }
        self.syncScripts();
        self.advanceScripts(dt);
        self.schedule.run() catch return;
        updateCamera(&self.world, self.camera_entity);
        self.updateScripts(dt);
        self.applyScriptCommands();
        if (self.world.resourceMut(InputState) catch null) |input| input.use_pulse = false;
        if (self.world.resourceMut(HudState) catch null) |hud| {
            if (hud.toast_timer > 0) {
                hud.toast_timer -= dt;
                if (hud.toast_timer <= 0) {
                    hud.toast_timer = 0;
                    @memset(&hud.toast, 0);
                }
            }
        }
        const view = self.world.resource(ViewState) orelse return;
        self.scene_renderer.renderCamera(&self.world, self.camera_entity, view.width, view.height) catch return;
        self.drawHud(view.width, view.height);
    }

    fn drawHud(self: *Runtime, width: i32, height: i32) void {
        const w: f32 = @floatFromInt(@max(width, 1));
        const h: f32 = @floatFromInt(@max(height, 1));
        const white = Color{ .r = 0.93, .g = 0.96, .b = 1.0, .a = 1.0 };
        const muted = Color{ .r = 0.62, .g = 0.72, .b = 0.84, .a = 1.0 };
        const dark = Color{ .r = 0.015, .g = 0.025, .b = 0.045, .a = 0.72 };
        // Title/controls panel.
        self.ui.drawRect(width, height, 16, 14, 560, 74, dark);
        self.ui.drawText(width, height, 28, 22, 2.0, "LOOMIS ANIMAL HOSPITAL", white);
        self.ui.drawText(width, height, 28, 50, 1.5, "WASD MOVE   ARROWS TURN   E / CLICK USE", muted);

        // Crosshair.
        self.ui.drawRect(width, height, w * 0.5 - 1, h * 0.5 - 7, 2, 14, white);
        self.ui.drawRect(width, height, w * 0.5 - 7, h * 0.5 - 1, 14, 2, white);

        const hud = self.world.resource(HudState) orelse return;

        const prompt = std.mem.sliceTo(&hud.prompt, 0);
        if (prompt.len > 0) {
            const scale: f32 = 1.5;
            const text_width = @as(f32, @floatFromInt(prompt.len)) * 6.0 * scale;
            const box_width = @min(w - 40, @max(280, text_width + 40));
            const box_x = (w - box_width) * 0.5;
            const box_y = h - 58;
            self.ui.drawRect(width, height, box_x, box_y, box_width, 38, dark);
            self.ui.drawText(width, height, box_x + 20, box_y + 11, scale, prompt, white);
        }

        const narration = std.mem.sliceTo(&hud.narration, 0);
        if (narration.len > 0) {
            const scale: f32 = 1.5;
            const max_text_width = @max(240, w - 120);
            const lines = wrapLines(narration, max_text_width, scale);
            const box_height = @as(f32, @floatFromInt(lines.count)) * 18.0 + 20.0;
            const box_x = 60;
            const box_y = h - 78 - box_height;
            self.ui.drawRect(width, height, box_x, box_y, w - 120, box_height, dark);
            for (lines.items[0..lines.count], 0..) |line, index| {
                const y = box_y + 12 + @as(f32, @floatFromInt(index)) * 18.0;
                self.ui.drawText(width, height, box_x + 18, y, scale, line, Color{ .r = 0.98, .g = 0.90, .b = 0.58, .a = 1.0 });
            }
        }

        if (hud.toast_timer > 0) {
            const toast = std.mem.sliceTo(&hud.toast, 0);
            if (toast.len > 0) {
                const scale: f32 = 2.0;
                const text_width = @as(f32, @floatFromInt(toast.len)) * 6.0 * scale;
                const box_width = @min(w - 40, @max(260, text_width + 44));
                const box_x = (w - box_width) * 0.5;
                self.ui.drawRect(width, height, box_x, 18, box_width, 42, dark);
                self.ui.drawText(width, height, box_x + 22, 30, scale, toast, Color{ .r = 0.55, .g = 0.95, .b = 0.72, .a = 1.0 });
            }
        }

        if (hud.panel_max > 0) {
            const label = std.mem.sliceTo(&hud.panel_label, 0);
            if (label.len > 0) {
                const panel_x = 16;
                const panel_y = 96;
                const panel_w = 380;
                const panel_h = 62;
                self.ui.drawRect(width, height, panel_x, panel_y, panel_w, panel_h, dark);
                self.ui.drawText(width, height, panel_x + 14, panel_y + 10, 1.5, label, white);
                self.ui.drawRect(width, height, panel_x + 14, panel_y + 34, panel_w - 28, 12, Color{ .r = 0.2, .g = 0.25, .b = 0.32, .a = 1.0 });
                const fraction = @max(0, @min(hud.panel_value / hud.panel_max, 1));
                self.ui.drawRect(width, height, panel_x + 16, panel_y + 36, (panel_w - 32) * fraction, 8, Color{ .r = 0.45, .g = 0.85, .b = 0.95, .a = 1.0 });
            }
        }

        const photo = std.mem.sliceTo(&hud.photo_label, 0);
        if (photo.len > 0) {
            const photo_w: f32 = 260;
            const photo_h: f32 = 160;
            const photo_x = w - photo_w - 18;
            const photo_y: f32 = 18;
            self.ui.drawRect(width, height, photo_x - 2, photo_y - 2, photo_w + 4, photo_h + 4, Color{ .r = 0.85, .g = 0.88, .b = 0.92, .a = 1.0 });
            self.ui.drawRect(width, height, photo_x + 2, photo_y + 2, photo_w - 4, photo_h - 4, Color{ .r = 0.16, .g = 0.20, .b = 0.27, .a = 1.0 });
            self.ui.drawRect(width, height, photo_x + 18, photo_y + 18, photo_w - 36, photo_h - 36, Color{ .r = 0.35, .g = 0.42, .b = 0.50, .a = 1.0 });
            self.ui.drawText(width, height, photo_x + 20, photo_y + 58, 1.5, photo, white);
            self.ui.drawText(width, height, photo_x + 20, photo_y + 96, 1.5, "CAMERA VIEW SAVED", muted);
        }
    }
};

const WrappedLines = struct {
    items: [8][]const u8 = undefined,
    count: usize = 0,
};

fn wrapLines(text: []const u8, max_width: f32, scale: f32) WrappedLines {
    var result = WrappedLines{};
    const char_width = 6.0 * scale;
    const max_chars: usize = @intFromFloat(@max(8, @floor(max_width / char_width)));
    var start: usize = 0;
    while (start < text.len and result.count < result.items.len) {
        while (start < text.len and text[start] == ' ') start += 1;
        if (start >= text.len) break;
        var end = @min(text.len, start + max_chars);
        if (end < text.len) {
            var back = end;
            while (back > start and text[back] != ' ') back -= 1;
            if (back > start) end = back;
        }
        var trimmed_end = end;
        while (trimmed_end > start and text[trimmed_end - 1] == ' ') trimmed_end -= 1;
        result.items[result.count] = text[start..trimmed_end];
        result.count += 1;
        start = end;
    }
    return result;
}

fn copyString(destination: []u8, source: []const u8) void {
    const count = @min(source.len, destination.len - 1);
    @memcpy(destination[0..count], source[0..count]);
    @memset(destination[count..], 0);
}

fn cbLog(userdata: ?*anyopaque, message: [*:0]const u8) callconv(.c) void {
    _ = userdata;
    if (comptime builtin.target.os.tag != .freestanding) {
        std.debug.print("[loomis luau] {s}\n", .{std.mem.sliceTo(message, 0)});
    }
}

fn scriptHost(self: *Runtime) luau.Host {
    return .{
        .userdata = self,
        .log_message = cbLog,
        .input_axis = cbInputAxis,
        .find_entity = cbFindEntity,
        .get_position3d = cbGetPosition3D,
        .set_position3d = cbSetPosition3D,
        .play_sound = cbPlaySound,
        .get_field = cbGetField,
        .set_field = cbSetField,
        .query_count = cbQueryCount,
        .query_entity = cbQueryEntity,
        .despawn = cbDespawn,
        .is_alive = cbIsAlive,
        .spawn = cbSpawn,
        .insert = cbInsert,
        .remove = cbRemove,
        .get_vector = cbGetVector,
        .set_vector = cbSetVector,
        .get_scale3d = cbGetScale3D,
        .set_scale3d = cbSetScale3D,
        .mesh_handle = cbMeshHandle,
        .set_hud = cbSetHud,
        .set_hud_panel = cbSetHudPanel,
    };
}

fn cbInputAxis(userdata: ?*anyopaque, axis: i32) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptInputAxis(axis);
}

fn cbFindEntity(userdata: ?*anyopaque, name: [*:0]const u8) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptFind(std.mem.sliceTo(name, 0));
}

fn cbGetPosition3D(userdata: ?*anyopaque, entity: f64, x: *f64, y: *f64, z: *f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptGet3D(entity, x, y, z));
}

fn cbSetPosition3D(userdata: ?*anyopaque, entity: f64, x: f64, y: f64, z: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSet3D(entity, x, y, z));
}

fn cbPlaySound(userdata: ?*anyopaque, sound: c_int, volume: f64, loop: c_int) callconv(.c) void {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
    self.scriptPlaySound(sound, volume, loop != 0);
}

fn cbGetField(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, number: *f64, boolean: *c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptGetField(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), number, boolean);
}

fn cbSetField(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, is_boolean: c_int, number: f64, boolean: c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSetField(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), is_boolean, number, boolean));
}

fn optionalCName(pointer: ?[*:0]const u8) ?[]const u8 {
    const valid = pointer orelse return null;
    return std.mem.sliceTo(valid, 0);
}

fn cbQueryCount(userdata: ?*anyopaque, c1: ?[*:0]const u8, c2: ?[*:0]const u8, c3: ?[*:0]const u8) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptQueryCount(optionalCName(c1), optionalCName(c2), optionalCName(c3));
}

fn cbQueryEntity(userdata: ?*anyopaque, c1: ?[*:0]const u8, c2: ?[*:0]const u8, c3: ?[*:0]const u8, index: c_int) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptQueryEntity(optionalCName(c1), optionalCName(c2), optionalCName(c3), index);
}

fn cbDespawn(userdata: ?*anyopaque, entity: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptDespawn(entity));
}

fn cbIsAlive(userdata: ?*anyopaque, entity: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptIsAlive(entity));
}

fn cbSpawn(userdata: ?*anyopaque) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptSpawn();
}

fn cbInsert(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptInsert(entity, std.mem.sliceTo(component, 0)));
}

fn cbRemove(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptRemove(entity, std.mem.sliceTo(component, 0)));
}

fn cbGetVector(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, values: [*]f64, max_values: c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptGetVector(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), values, max_values);
}

fn cbSetVector(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, values: [*]const f64, count: c_int) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSetVector(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), values, count));
}

fn cbGetScale3D(userdata: ?*anyopaque, entity: f64, x: *f64, y: *f64, z: *f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptGetScale3D(entity, x, y, z));
}

fn cbSetScale3D(userdata: ?*anyopaque, entity: f64, x: f64, y: f64, z: f64) callconv(.c) c_int {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.scriptSetScale3D(entity, x, y, z));
}

fn cbMeshHandle(userdata: ?*anyopaque, name: [*:0]const u8) callconv(.c) f64 {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.scriptMeshHandle(std.mem.sliceTo(name, 0));
}

fn cbSetHud(userdata: ?*anyopaque, slot: c_int, text: [*:0]const u8) callconv(.c) void {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
    _ = self.scriptSetHud(slot, std.mem.sliceTo(text, 0));
}

fn cbSetHudPanel(userdata: ?*anyopaque, label: [*:0]const u8, value: f64, max: f64) callconv(.c) void {
    const self: *Runtime = @ptrCast(@alignCast(userdata orelse return));
    _ = self.scriptSetHudPanel(std.mem.sliceTo(label, 0), value, max);
}
