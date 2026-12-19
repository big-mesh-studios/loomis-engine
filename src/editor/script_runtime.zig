//! Generic editor play-mode script runtime.
//!
//! Owns project script definitions (name/path/source + diagnostics) and their Luau VMs for
//! entities in a forked play world. Attachments come from `scene_runtime.ScriptBinder`; host
//! callbacks expose the direct typed `loomis.*` API over the play ECS world. Gameplay
//! mutations stay inside the forked world and are discarded with the play session.

const std = @import("std");
const builtin = @import("builtin");
const Entity = @import("../ecs/entity.zig").Entity;
const ComponentId = @import("../ecs/component.zig").ComponentId;
const ecs = struct {
    pub const Value = @import("../ecs/component.zig").Value;
    pub const ComponentId = @import("../ecs/component.zig").ComponentId;
};
const world_mod = @import("../ecs/world.zig");
const World = world_mod.World;
const render = @import("../render/components.zig");
const scene_mod = @import("../scene.zig");
const scene_runtime = @import("../scene_runtime.zig");
const luau = @import("../scripting/luau.zig");
const script_events = @import("../scripting/events.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const comp = render;

pub const ScriptInput = struct {
    forward: bool = false,
    back: bool = false,
    left: bool = false,
    right: bool = false,
    turn_left: bool = false,
    turn_right: bool = false,
    use_held: bool = false,
    use_pulse: bool = false,
};

pub const ScriptDefinition = struct {
    name: []u8 = &.{},
    path: []u8 = &.{},
    source: []u8 = &.{},
    valid: bool = true,
    diagnostic: []u8 = &.{},

    fn deinit(self: *ScriptDefinition, allocator: Allocator) void {
        if (self.name.len != 0) allocator.free(self.name);
        if (self.path.len != 0) allocator.free(self.path);
        if (self.source.len != 0) allocator.free(self.source);
        if (self.diagnostic.len != 0) allocator.free(self.diagnostic);
        self.* = undefined;
    }
};

pub const MeshName = struct {
    name: []u8,
    handle: u32,
};

const Binding = struct {
    entity: Entity,
    definition_index: usize,
};

const Instance = struct {
    entity: Entity,
    definition_index: usize,
    context: *luau.Context,
};

const ScriptCommand = union(enum) {
    spawn: u64,
    despawn: u64,
    insert: struct { entity: u64, component: ComponentId },
    remove: struct { entity: u64, component: ComponentId },
    set_field: struct { entity: u64, component: ComponentId, field: []const u8, value: ecs.Value },
    set_vector: struct { entity: u64, component: ComponentId, field: []const u8, values: [16]f32, count: u8 },
    set_scale3d: struct { entity: u64, x: f32, y: f32, z: f32 },
    set_position2d: struct { entity: u64, x: f32, y: f32 },
    set_position3d: struct { entity: u64, x: f32, y: f32, z: f32 },
};

pub const ScriptRuntime = struct {
    allocator: Allocator,
    definitions: ArrayList(ScriptDefinition) = .empty,
    bindings: ArrayList(Binding) = .empty,
    instances: ArrayList(Instance) = .empty,
    commands: ArrayList(ScriptCommand) = .empty,
    mesh_names: ArrayList(MeshName) = .empty,
    world: ?*World = null,
    world_ready: bool = false,
    script_check_budget: i32 = 100_000,
    script_time_budget_seconds: f64 = 0.1,
    script_memory_budget_bytes: f64 = 16 * 1024 * 1024,
    last_log: [256]u8 = @splat(0),
    last_log_len: usize = 0,
    error_buffer: [512]u8 = @splat(0),

    pub fn init(allocator: Allocator) ScriptRuntime {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *ScriptRuntime) void {
        self.stop();
        for (self.definitions.items) |*definition| definition.deinit(self.allocator);
        self.definitions.deinit(self.allocator);
        self.bindings.deinit(self.allocator);
        self.instances.deinit(self.allocator);
        self.commands.deinit(self.allocator);
        for (self.mesh_names.items) |entry| self.allocator.free(entry.name);
        self.mesh_names.deinit(self.allocator);
        self.* = undefined;
    }

    fn clearDiagnostic(self: *ScriptRuntime, definition: *ScriptDefinition) void {
        if (definition.diagnostic.len != 0) {
            self.allocator.free(definition.diagnostic);
            definition.diagnostic = &.{};
        }
    }

    fn setDiagnostic(self: *ScriptRuntime, definition: *ScriptDefinition, text: []const u8) void {
        self.clearDiagnostic(definition);
        definition.diagnostic = self.allocator.dupe(u8, text) catch &.{};
    }

    fn validateDefinition(self: *ScriptRuntime, definition: *ScriptDefinition) bool {
        @memset(&self.error_buffer, 0);
        if (luau.validateSource(definition.name, definition.source, &self.error_buffer)) {
            self.clearDiagnostic(definition);
            definition.valid = true;
            return true;
        }
        const message = std.mem.sliceTo(&self.error_buffer, 0);
        self.setDiagnostic(definition, if (message.len != 0) message else "script compile failed");
        definition.valid = false;
        return false;
    }

    pub fn addDefinition(self: *ScriptRuntime, name: []const u8, path: []const u8, source: []const u8) !void {
        if (self.definitionIndex(name) != null) return error.DuplicateScriptName;
        var definition = ScriptDefinition{
            .name = try self.allocator.dupe(u8, name),
            .path = try self.allocator.dupe(u8, path),
            .source = try self.allocator.dupe(u8, source),
        };
        errdefer definition.deinit(self.allocator);
        _ = self.validateDefinition(&definition);
        try self.definitions.append(self.allocator, definition);
    }

    pub fn addMeshName(self: *ScriptRuntime, name: []const u8, handle: u32) !void {
        for (self.mesh_names.items, 0..) |entry, index| {
            if (std.mem.eql(u8, entry.name, name)) {
                self.allocator.free(entry.name);
                self.mesh_names.items[index].name = try self.allocator.dupe(u8, name);
                self.mesh_names.items[index].handle = handle;
                return;
            }
        }
        try self.mesh_names.append(self.allocator, .{ .name = try self.allocator.dupe(u8, name), .handle = handle });
    }

    pub fn definitionCount(self: *const ScriptRuntime) usize {
        return self.definitions.items.len;
    }

    pub fn definitionAt(self: *const ScriptRuntime, index: usize) ?*const ScriptDefinition {
        if (index >= self.definitions.items.len) return null;
        return &self.definitions.items[index];
    }

    pub fn definitionIndex(self: *const ScriptRuntime, name: []const u8) ?usize {
        for (self.definitions.items, 0..) |definition, index| {
            if (std.mem.eql(u8, definition.name, name)) return index;
        }
        return null;
    }

    pub fn scriptSource(self: *const ScriptRuntime, name: []const u8) ?[]const u8 {
        const index = self.definitionIndex(name) orelse return null;
        return self.definitions.items[index].source;
    }

    pub fn lastLog(self: *const ScriptRuntime) []const u8 {
        return self.last_log[0..self.last_log_len];
    }

    fn storeLog(self: *ScriptRuntime, message: []const u8) void {
        const length = @min(message.len, self.last_log.len);
        @memcpy(self.last_log[0..length], message[0..length]);
        self.last_log_len = length;
    }

    pub fn binder(self: *ScriptRuntime) scene_runtime.ScriptBinder {
        return .{
            .userdata = self,
            .attach = cbAttach,
            .detach = cbDetach,
        };
    }

    fn prepareWorld(self: *ScriptRuntime, world: *World) !void {
        if (self.world != world) {
            self.world = world;
            self.world_ready = false;
        }
        if (self.world_ready) return;
        _ = try world.registerResource(ScriptInput, "editor.ScriptInput");
        _ = try world.registerResource(script_events.Queue, "script.Events");
        try world.insertResource(ScriptInput{});
        try world.insertResource(script_events.Queue{});
        self.world_ready = true;
    }

    pub fn beginPlay(self: *ScriptRuntime) void {
        self.stop();
    }

    pub fn bindWorld(self: *ScriptRuntime, world: *World) !void {
        try self.prepareWorld(world);
    }

    fn destroyInstanceAt(self: *ScriptRuntime, index: usize) void {
        if (index >= self.instances.items.len) return;
        luau.destroy(self.instances.items[index].context);
        _ = self.instances.orderedRemove(index);
    }

    fn destroyInstanceForEntity(self: *ScriptRuntime, entity: Entity) void {
        var index: usize = 0;
        while (index < self.instances.items.len) {
            if (self.instances.items[index].entity.eql(entity)) {
                self.destroyInstanceAt(index);
            } else {
                index += 1;
            }
        }
    }

    pub fn stop(self: *ScriptRuntime) void {
        for (self.instances.items) |instance| luau.destroy(instance.context);
        self.instances.clearRetainingCapacity();
        self.bindings.clearRetainingCapacity();
        self.commands.clearRetainingCapacity();
        self.world = null;
        self.world_ready = false;
        self.last_log_len = 0;
    }

    fn attachEntity(self: *ScriptRuntime, world: *World, entity: Entity, name: []const u8) !void {
        try self.prepareWorld(world);
        const definition_index = self.definitionIndex(name) orelse return error.UnknownScript;
        for (self.bindings.items) |*binding| {
            if (binding.entity.eql(entity)) {
                binding.definition_index = definition_index;
                self.destroyInstanceForEntity(entity);
                return;
            }
        }
        try self.bindings.append(self.allocator, .{ .entity = entity, .definition_index = definition_index });
    }

    fn detachEntity(self: *ScriptRuntime, _: *World, entity: Entity) void {
        for (self.bindings.items, 0..) |binding, index| {
            if (binding.entity.eql(entity)) {
                _ = self.bindings.orderedRemove(index);
                break;
            }
        }
        self.destroyInstanceForEntity(entity);
    }

    fn configureContext(self: *ScriptRuntime, context: *luau.Context) void {
        luau.setBudget(context, self.script_check_budget, self.script_time_budget_seconds);
        luau.setMemoryBudget(context, self.script_memory_budget_bytes);
    }

    fn createContext(self: *ScriptRuntime, definition: *const ScriptDefinition) ?*luau.Context {
        var error_buffer: [512]u8 = @splat(0);
        const host = scriptHost(self);
        const context = luau.create(&host, definition.name, definition.source, &error_buffer) orelse {
            const message = std.mem.sliceTo(&error_buffer, 0);
            if (message.len != 0) self.storeLog(message);
            return null;
        };
        self.configureContext(context);
        return context;
    }

    fn instanceIndexForEntity(self: *const ScriptRuntime, entity: Entity) ?usize {
        for (self.instances.items, 0..) |instance, index| {
            if (instance.entity.eql(entity)) return index;
        }
        return null;
    }

    fn syncInstances(self: *ScriptRuntime) void {
        const world = self.world orelse return;
        // Prune dead bindings and orphaned VMs.
        var b: usize = 0;
        while (b < self.bindings.items.len) {
            if (!world.isAlive(self.bindings.items[b].entity)) {
                _ = self.bindings.orderedRemove(b);
            } else {
                b += 1;
            }
        }
        var i: usize = 0;
        while (i < self.instances.items.len) {
            const entity = self.instances.items[i].entity;
            if (!world.isAlive(entity)) {
                self.destroyInstanceAt(i);
            } else if (self.definitionIndexForEntity(entity) == null) {
                self.destroyInstanceAt(i);
            } else {
                i += 1;
            }
        }
        for (self.bindings.items) |binding| {
            if (!world.isAlive(binding.entity)) continue;
            if (self.instanceIndexForEntity(binding.entity) != null) continue;
            const definition = &self.definitions.items[binding.definition_index];
            if (!definition.valid) continue;
            const context = self.createContext(definition) orelse {
                self.setDiagnostic(definition, if (self.last_log_len != 0) self.lastLog() else "script context creation failed");
                continue;
            };
            self.instances.append(self.allocator, .{
                .entity = binding.entity,
                .definition_index = binding.definition_index,
                .context = context,
            }) catch {
                luau.destroy(context);
                continue;
            };
            _ = luau.start(context, binding.entity.toBits());
        }
    }

    fn definitionIndexForEntity(self: *const ScriptRuntime, entity: Entity) ?usize {
        for (self.bindings.items) |binding| {
            if (binding.entity.eql(entity)) return binding.definition_index;
        }
        return null;
    }

    pub fn frame(self: *ScriptRuntime, dt: f32) void {
        const world = self.world orelse return;
        self.syncInstances();
        for (self.instances.items) |instance| {
            _ = luau.frame(instance.context, dt);
            _ = luau.update(instance.context, instance.entity.toBits(), dt);
        }
        for (self.instances.items) |instance| {
            _ = luau.advance(instance.context, dt);
        }
        self.flushEvents(world);
        self.applyCommands(world);
        if (world.resourceMut(ScriptInput) catch null) |input| input.use_pulse = false;
    }

    pub fn keyEvent(self: *ScriptRuntime, code: u32, down: bool) void {
        const world = self.world orelse return;
        const input = (world.resourceMut(ScriptInput) catch return) orelse return;
        switch (code) {
            'W', 'w' => input.forward = down,
            'S', 's' => input.back = down,
            'A', 'a' => input.left = down,
            'D', 'd' => input.right = down,
            'Q', 'q' => input.turn_left = down,
            'E', 'e' => input.turn_right = down,
            'F', 'f' => input.use_held = down,
            else => {},
        }
    }

    pub fn clearInput(self: *ScriptRuntime) void {
        const world = self.world orelse return;
        if (world.resourceMut(ScriptInput) catch null) |input| input.* = .{};
    }

    fn flushEvents(self: *ScriptRuntime, world: *World) void {
        var remaining = if (world.resource(script_events.Queue)) |queue| queue.count else 0;
        while (remaining > 0) : (remaining -= 1) {
            const event = if (world.resourceMut(script_events.Queue) catch null) |queue| queue.pop() else break;
            const current = event orelse break;
            for (self.instances.items) |instance| {
                _ = luau.dispatchEvent(
                    instance.context,
                    current.nameSlice(),
                    @backingInt(current.kind),
                    current.number,
                    current.boolean,
                    current.textSlice(),
                );
            }
        }
    }

    /// Validate and hot-reload a script definition. Invalid source is rejected while keeping
    /// the previous active source/VM; diagnostics remain available for the editor UI.
    pub fn reloadScript(self: *ScriptRuntime, name: []const u8, source: []const u8) bool {
        const definition_index = self.definitionIndex(name) orelse return false;
        const definition = &self.definitions.items[definition_index];
        @memset(&self.error_buffer, 0);
        if (!luau.validateSource(definition.name, source, &self.error_buffer)) {
            const message = std.mem.sliceTo(&self.error_buffer, 0);
            self.setDiagnostic(definition, if (message.len != 0) message else "script compile failed");
            return false;
        }
        const new_source = self.allocator.dupe(u8, source) catch return false;
        const old_source = definition.source;
        definition.source = new_source;
        definition.valid = true;
        self.clearDiagnostic(definition);

        var failed = false;
        var failure_message: []const u8 = "";
        for (self.instances.items) |instance| {
            const instance_definition = &self.definitions.items[instance.definition_index];
            var error_buffer: [512]u8 = @splat(0);
            const result = luau.reload(
                instance.context,
                instance_definition.name,
                instance_definition.source,
                instance.entity.toBits(),
                &error_buffer,
            );
            if (result < 0) {
                failed = true;
                const message = std.mem.sliceTo(&error_buffer, 0);
                if (instance.definition_index == definition_index and message.len != 0) failure_message = message;
            } else if (result == 0) {
                _ = luau.start(instance.context, instance.entity.toBits());
            }
        }
        if (failed and failure_message.len != 0) {
            definition.source = old_source;
            self.allocator.free(new_source);
            self.setDiagnostic(definition, failure_message);
            return false;
        }
        self.allocator.free(old_source);
        if (self.world) |world| self.applyCommands(world);
        return true;
    }

    pub fn reloadExistingInstances(self: *ScriptRuntime) void {
        for (self.instances.items) |instance| {
            if (instance.definition_index >= self.definitions.items.len) continue;
            const definition = &self.definitions.items[instance.definition_index];
            if (!definition.valid) continue;
            var error_buffer: [512]u8 = @splat(0);
            const result = luau.reload(
                instance.context,
                definition.name,
                definition.source,
                instance.entity.toBits(),
                &error_buffer,
            );
            if (result == 0) _ = luau.start(instance.context, instance.entity.toBits());
        }
    }

    pub fn inputAxis(self: *ScriptRuntime, axis: i32) f64 {
        const world = self.world orelse return 0;
        const input = world.resource(ScriptInput) orelse return 0;
        return switch (axis) {
            0 => @as(f64, @floatFromInt(@intFromBool(input.right))) - @as(f64, @floatFromInt(@intFromBool(input.left))),
            1 => @as(f64, @floatFromInt(@intFromBool(input.forward))) - @as(f64, @floatFromInt(@intFromBool(input.back))),
            2 => @as(f64, @floatFromInt(@intFromBool(input.turn_right))) - @as(f64, @floatFromInt(@intFromBool(input.turn_left))),
            3 => 0,
            4 => if (input.use_held or input.use_pulse) 1 else 0,
            else => 0,
        };
    }

    fn entityFromScript(self: *ScriptRuntime, bits: f64) ?Entity {
        const world = self.world orelse return null;
        if (!(bits > 0) or bits > @as(f64, @floatFromInt(std.math.maxInt(u64)))) return null;
        const entity = Entity.fromBits(@intFromFloat(bits));
        if (!world.isAlive(entity)) return null;
        return entity;
    }

    fn entityForCommand(self: *ScriptRuntime, bits: f64) ?Entity {
        const world = self.world orelse return null;
        if (!(bits > 0) or bits > @as(f64, @floatFromInt(std.math.maxInt(u64)))) return null;
        const entity = Entity.fromBits(@intFromFloat(bits));
        if (world.isAlive(entity) or world.isReserved(entity)) return entity;
        return null;
    }

    fn queueCommand(self: *ScriptRuntime, command: ScriptCommand) bool {
        self.commands.append(self.allocator, command) catch return false;
        return true;
    }

    fn applyCommands(self: *ScriptRuntime, world: *World) void {
        var scratch: [1024]u8 align(16) = undefined;
        for (self.commands.items) |command| {
            switch (command) {
                .spawn => |bits| {
                    const entity = Entity.fromBits(bits);
                    if (world.isReserved(entity)) world.activateReserved(entity) catch {};
                },
                .despawn => |bits| {
                    const entity = Entity.fromBits(bits);
                    if (world.isAlive(entity)) {
                        self.destroyInstanceForEntity(entity);
                        world.despawn(entity) catch {};
                    } else if (world.isReserved(entity)) {
                        world.cancelReserved(entity) catch {};
                    }
                },
                .insert => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    const meta = world.componentMeta(op.component);
                    if (meta.size > scratch.len) continue;
                    @memset(scratch[0..meta.size], 0);
                    world.setWithId(entity, op.component, &scratch) catch {};
                },
                .remove => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    _ = world.removeWithId(entity, op.component) catch {};
                },
                .set_field => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    world.setField(entity, op.component, op.field, op.value) catch {};
                },
                .set_vector => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    const bytes = std.mem.sliceAsBytes(op.values[0..op.count]);
                    world.setField(entity, op.component, op.field, .{ .bytes = bytes }) catch {};
                },
                .set_scale3d => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    const value = [3]f32{ op.x, op.y, op.z };
                    if (world.getMut(entity, comp.Scale3D) catch null) |scale| {
                        scale.scale = value;
                    } else {
                        world.set(entity, comp.Scale3D{ .scale = value }) catch {};
                    }
                },
                .set_position2d => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    const transform = (world.getMut(entity, comp.Transform2D) catch null) orelse continue;
                    transform.position = .{ op.x, op.y };
                },
                .set_position3d => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    const transform = (world.getMut(entity, comp.Transform3D) catch null) orelse continue;
                    transform.position = .{ op.x, op.y, op.z };
                },
            }
        }
        self.commands.clearRetainingCapacity();
    }

    pub fn findEntity(self: *ScriptRuntime, name: []const u8) f64 {
        const world = self.world orelse return 0;
        var query = world.query(.{scene_runtime.SceneName}, .{}) catch return 0;
        while (query.next()) |item| {
            if (std.mem.eql(u8, item.values[0].asSlice(), name)) return @floatFromInt(item.entity.toBits());
        }
        return 0;
    }

    pub fn meshHandle(self: *ScriptRuntime, name: []const u8) f64 {
        for (self.mesh_names.items) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return @floatFromInt(entry.handle);
        }
        return 0;
    }

    pub fn getPosition2D(self: *ScriptRuntime, bits: f64, x: *f64, y: *f64) bool {
        const world = self.world orelse return false;
        const entity = self.entityFromScript(bits) orelse return false;
        const transform = world.get(entity, comp.Transform2D) orelse return false;
        x.* = transform.position[0];
        y.* = transform.position[1];
        return true;
    }

    pub fn getPosition3D(self: *ScriptRuntime, bits: f64, x: *f64, y: *f64, z: *f64) bool {
        const world = self.world orelse return false;
        const entity = self.entityFromScript(bits) orelse return false;
        const transform = world.get(entity, comp.Transform3D) orelse return false;
        x.* = transform.position[0];
        y.* = transform.position[1];
        z.* = transform.position[2];
        return true;
    }

    pub fn setPosition3D(self: *ScriptRuntime, bits: f64, x: f64, y: f64, z: f64) bool {
        const world = self.world orelse return false;
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) return false;
        const entity = self.entityForCommand(bits) orelse return false;
        if (world.isAlive(entity) and !world.has(entity, comp.Transform3D)) return false;
        return self.queueCommand(.{ .set_position3d = .{ .entity = entity.toBits(), .x = @floatCast(x), .y = @floatCast(y), .z = @floatCast(z) } });
    }

    pub fn setPosition2D(self: *ScriptRuntime, bits: f64, x: f64, y: f64) bool {
        const world = self.world orelse return false;
        if (!std.math.isFinite(x) or !std.math.isFinite(y)) return false;
        const entity = self.entityForCommand(bits) orelse return false;
        if (world.isAlive(entity) and !world.has(entity, comp.Transform2D)) return false;
        return self.queueCommand(.{ .set_position2d = .{ .entity = entity.toBits(), .x = @floatCast(x), .y = @floatCast(y) } });
    }

    pub fn getScale3D(self: *ScriptRuntime, bits: f64, x: *f64, y: *f64, z: *f64) bool {
        const world = self.world orelse return false;
        const entity = self.entityFromScript(bits) orelse return false;
        const scale = world.get(entity, comp.Scale3D) orelse return false;
        x.* = scale.scale[0];
        y.* = scale.scale[1];
        z.* = scale.scale[2];
        return true;
    }

    pub fn setScale3D(self: *ScriptRuntime, bits: f64, x: f64, y: f64, z: f64) bool {
        const world = self.world orelse return false;
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) return false;
        const entity = self.entityForCommand(bits) orelse return false;
        if (world.isAlive(entity) and !world.has(entity, comp.Scale3D)) return false;
        return self.queueCommand(.{ .set_scale3d = .{ .entity = entity.toBits(), .x = @floatCast(x), .y = @floatCast(y), .z = @floatCast(z) } });
    }

    pub fn getVector(self: *ScriptRuntime, bits: f64, component_name: []const u8, field_name: []const u8, out_values: [*]f64, max_values: i32) i32 {
        const world = self.world orelse return 0;
        const entity = self.entityFromScript(bits) orelse return 0;
        const component_id = world.componentIdByName(component_name) orelse return 0;
        const field_meta = (world.findFieldMeta(component_id, field_name) catch return 0) orelse return 0;
        if (field_meta.kind != .bytes or field_meta.size == 0 or field_meta.size % 4 != 0) return 0;
        const count: usize = field_meta.size / 4;
        if (count > 16 or count > @as(usize, @intCast(@max(max_values, 0)))) return 0;
        const value = (world.getField(entity, component_id, field_name) catch return 0) orelse return 0;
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

    pub fn setVector(self: *ScriptRuntime, bits: f64, component_name: []const u8, field_name: []const u8, values: [*]const f64, count: i32) bool {
        const world = self.world orelse return false;
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = world.componentIdByName(component_name) orelse return false;
        if (world.isAlive(entity) and !world.hasId(entity, component_id)) return false;
        const field_meta = (world.findFieldMeta(component_id, field_name) catch return false) orelse return false;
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

    pub fn getField(self: *ScriptRuntime, bits: f64, component_name: []const u8, field_name: []const u8, out_number: *f64, out_boolean: *c_int) i32 {
        const world = self.world orelse return 0;
        const entity = self.entityFromScript(bits) orelse return 0;
        const component_id = world.componentIdByName(component_name) orelse return 0;
        const value = (world.getField(entity, component_id, field_name) catch return 0) orelse return 0;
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

    pub fn setField(self: *ScriptRuntime, bits: f64, component_name: []const u8, field_name: []const u8, is_boolean: c_int, number: f64, boolean: c_int) bool {
        const world = self.world orelse return false;
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = world.componentIdByName(component_name) orelse return false;
        if (world.isAlive(entity) and !world.hasId(entity, component_id)) return false;
        const field_meta = (world.findFieldMeta(component_id, field_name) catch return false) orelse return false;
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
        return self.queueCommand(.{ .set_field = .{ .entity = entity.toBits(), .component = component_id, .field = field_meta.name, .value = value } });
    }

    pub fn isAlive(self: *ScriptRuntime, bits: f64) bool {
        return self.entityFromScript(bits) != null;
    }

    pub fn spawn(self: *ScriptRuntime) f64 {
        const world = self.world orelse return 0;
        const entity = world.reserveEntity() catch return 0;
        if (!self.queueCommand(.{ .spawn = entity.toBits() })) {
            world.cancelReserved(entity) catch {};
            return 0;
        }
        return @floatFromInt(entity.toBits());
    }

    pub fn insert(self: *ScriptRuntime, bits: f64, component_name: []const u8) bool {
        const world = self.world orelse return false;
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = world.componentIdByName(component_name) orelse return false;
        return self.queueCommand(.{ .insert = .{ .entity = entity.toBits(), .component = component_id } });
    }

    pub fn remove(self: *ScriptRuntime, bits: f64, component_name: []const u8) bool {
        const world = self.world orelse return false;
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = world.componentIdByName(component_name) orelse return false;
        if (world.isAlive(entity) and !world.hasId(entity, component_id)) return false;
        return self.queueCommand(.{ .remove = .{ .entity = entity.toBits(), .component = component_id } });
    }

    pub fn despawn(self: *ScriptRuntime, bits: f64) bool {
        const entity = self.entityForCommand(bits) orelse return false;
        return self.queueCommand(.{ .despawn = entity.toBits() });
    }

    pub fn emitEvent(self: *ScriptRuntime, name: []const u8, kind: c_int, number: f64, boolean: bool, text: []const u8) bool {
        const world = self.world orelse return false;
        const event_kind: script_events.Kind = switch (kind) {
            1 => .number,
            2 => .boolean,
            3 => .string,
            else => .none,
        };
        const event = script_events.Event.make(name, event_kind, .{ .number = number, .boolean = boolean, .text = text }) orelse return false;
        const queue = (world.resourceMut(script_events.Queue) catch return false) orelse return false;
        return queue.push(event);
    }

    fn queryIds(self: *ScriptRuntime, names: [3]?[]const u8, ids: *[3]ComponentId) ?usize {
        const world = self.world orelse return null;
        var count: usize = 0;
        for (names) |maybe_name| {
            const name = maybe_name orelse continue;
            if (name.len == 0) continue;
            ids[count] = world.componentIdByName(name) orelse return null;
            count += 1;
        }
        if (count == 0) return null;
        return count;
    }

    fn queryNth(self: *ScriptRuntime, names: [3]?[]const u8, wanted_index: i32, count_only: bool) struct { count: i32, entity: Entity } {
        const world = self.world orelse return .{ .count = 0, .entity = Entity.null_entity };
        var ids: [3]ComponentId = undefined;
        const component_count = self.queryIds(names, &ids) orelse return .{ .count = 0, .entity = Entity.null_entity };
        var driver: usize = 0;
        var smallest: usize = std.math.maxInt(usize);
        for (ids[0..component_count], 0..) |id, index| {
            const len = world.column(id).len();
            if (len < smallest) {
                smallest = len;
                driver = index;
            }
        }
        const driver_column = world.column(ids[driver]);
        var total: i32 = 0;
        for (0..driver_column.len()) |dense_index| {
            const entity_index = driver_column.entityIndexAt(dense_index);
            const entity = world.entityAtSlot(entity_index);
            if (!world.isAlive(entity)) continue;
            var matches = true;
            for (ids[0..component_count]) |id| {
                if (!world.hasId(entity, id)) {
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

    pub fn queryCount(self: *ScriptRuntime, c1: ?[]const u8, c2: ?[]const u8, c3: ?[]const u8) i32 {
        return self.queryNth(.{ c1, c2, c3 }, 0, true).count;
    }

    pub fn queryEntity(self: *ScriptRuntime, c1: ?[]const u8, c2: ?[]const u8, c3: ?[]const u8, index: i32) f64 {
        const result = self.queryNth(.{ c1, c2, c3 }, index, false);
        if (result.entity.isNull()) return 0;
        return @floatFromInt(result.entity.toBits());
    }
};

fn cbLog(userdata: ?*anyopaque, message: [*:0]const u8) callconv(.c) void {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return));
    const text = std.mem.sliceTo(message, 0);
    self.storeLog(text);
    if (comptime builtin.target.os.tag != .freestanding) {
        std.debug.print("[loomis luau] {s}\n", .{text});
    }
}

fn cbAttach(userdata: ?*anyopaque, world: *World, entity: Entity, name: []const u8) anyerror!void {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return error.MissingScriptRuntime));
    try self.attachEntity(world, entity, name);
}

fn cbDetach(userdata: ?*anyopaque, world: *World, entity: Entity) anyerror!void {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return));
    self.detachEntity(world, entity);
}

fn cbLoadModule(userdata: ?*anyopaque, name: [*:0]const u8, buffer: ?[*]u8, capacity: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return -1));
    const source = self.scriptSource(std.mem.sliceTo(name, 0)) orelse return -1;
    if (source.len > std.math.maxInt(c_int)) return -1;
    if (capacity <= 0 or buffer == null) return @intCast(source.len);
    if (capacity < source.len) return -1;
    @memcpy(buffer.?[0..source.len], source);
    return @intCast(source.len);
}

fn scriptHost(self: *ScriptRuntime) luau.Host {
    return .{
        .userdata = self,
        .log_message = cbLog,
        .input_axis = cbInputAxis,
        .find_entity = cbFindEntity,
        .get_position2d = cbGetPosition2D,
        .set_position2d = cbSetPosition2D,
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
        .emit_event = cbEmitEvent,
        .mesh_handle = cbMeshHandle,
        .set_hud = cbSetHud,
        .set_hud_panel = cbSetHudPanel,
        .load_module = cbLoadModule,
    };
}

fn cbInputAxis(userdata: ?*anyopaque, axis: i32) callconv(.c) f64 {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.inputAxis(axis);
}

fn cbFindEntity(userdata: ?*anyopaque, name: [*:0]const u8) callconv(.c) f64 {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.findEntity(std.mem.sliceTo(name, 0));
}

fn cbGetPosition2D(userdata: ?*anyopaque, entity: f64, x: *f64, y: *f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.getPosition2D(entity, x, y));
}

fn cbSetPosition2D(userdata: ?*anyopaque, entity: f64, x: f64, y: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.setPosition2D(entity, x, y));
}

fn cbGetPosition3D(userdata: ?*anyopaque, entity: f64, x: *f64, y: *f64, z: *f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.getPosition3D(entity, x, y, z));
}

fn cbSetPosition3D(userdata: ?*anyopaque, entity: f64, x: f64, y: f64, z: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.setPosition3D(entity, x, y, z));
}

fn cbGetField(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, number: *f64, boolean: *c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.getField(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), number, boolean);
}

fn cbSetField(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, is_boolean: c_int, number: f64, boolean: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.setField(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), is_boolean, number, boolean));
}

fn optionalCName(pointer: ?[*:0]const u8) ?[]const u8 {
    const valid = pointer orelse return null;
    return std.mem.sliceTo(valid, 0);
}

fn cbQueryCount(userdata: ?*anyopaque, c1: ?[*:0]const u8, c2: ?[*:0]const u8, c3: ?[*:0]const u8) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.queryCount(optionalCName(c1), optionalCName(c2), optionalCName(c3));
}

fn cbQueryEntity(userdata: ?*anyopaque, c1: ?[*:0]const u8, c2: ?[*:0]const u8, c3: ?[*:0]const u8, index: c_int) callconv(.c) f64 {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.queryEntity(optionalCName(c1), optionalCName(c2), optionalCName(c3), index);
}

fn cbDespawn(userdata: ?*anyopaque, entity: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.despawn(entity));
}

fn cbIsAlive(userdata: ?*anyopaque, entity: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.isAlive(entity));
}

fn cbSpawn(userdata: ?*anyopaque) callconv(.c) f64 {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.spawn();
}

fn cbInsert(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.insert(entity, std.mem.sliceTo(component, 0)));
}

fn cbRemove(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.remove(entity, std.mem.sliceTo(component, 0)));
}

fn cbGetVector(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, values: [*]f64, max_values: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.getVector(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), values, max_values);
}

fn cbSetVector(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, values: [*]const f64, count: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.setVector(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), values, count));
}

fn cbGetScale3D(userdata: ?*anyopaque, entity: f64, x: *f64, y: *f64, z: *f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.getScale3D(entity, x, y, z));
}

fn cbSetScale3D(userdata: ?*anyopaque, entity: f64, x: f64, y: f64, z: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.setScale3D(entity, x, y, z));
}

fn cbEmitEvent(userdata: ?*anyopaque, name: [*:0]const u8, kind: c_int, number: f64, boolean: c_int, text: ?[*:0]const u8) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    const text_slice: []const u8 = if (text) |pointer| std.mem.sliceTo(pointer, 0) else "";
    return @intFromBool(self.emitEvent(std.mem.sliceTo(name, 0), kind, number, boolean != 0, text_slice));
}

fn cbMeshHandle(userdata: ?*anyopaque, name: [*:0]const u8) callconv(.c) f64 {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.meshHandle(std.mem.sliceTo(name, 0));
}

fn cbSetHud(_: ?*anyopaque, _: c_int, _: [*:0]const u8) callconv(.c) void {}

fn cbSetHudPanel(_: ?*anyopaque, _: [*:0]const u8, _: f64, _: f64) callconv(.c) void {}

fn cbPlaySound(_: ?*anyopaque, _: c_int, _: f64, _: c_int) callconv(.c) void {}
