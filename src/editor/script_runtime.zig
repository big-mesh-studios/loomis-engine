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
const behavior_schema = @import("../behavior_schema.zig");
const scene_document = @import("../scene_document.zig");
const data_assets = @import("../data_assets.zig");
const collision_mod = @import("../collision.zig");
const gameplay2d = @import("../gameplay2d.zig");
const animation_mod = @import("../animation.zig");
const input_actions_mod = @import("../input_actions.zig");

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
    jump_pulse: bool = false,
    slot_select_pulse: u8 = 0,
    slot_next_pulse: bool = false,
    interact_held: bool = false,
    interact_pulse: bool = false,
    item_pulse: bool = false,
    pause_pulse: bool = false,
    script_move_x: f32 = 0,
    script_move_y: f32 = 0,
};

/// Host hook for script-requested room/scene transfers. The host loads the named room into
/// the live play world (keeping persistent entities and script VMs alive) and returns true
/// when the transfer succeeded. ScriptRuntime dispatches `room.entered` / `room.failed`
/// events after the callback so project scripts can place the player at an entry marker.
pub const RoomHost = struct {
    userdata: ?*anyopaque = null,
    enter_room: ?*const fn (?*anyopaque, room: []const u8, entry: []const u8) bool = null,
};

/// Host hook for durable save-slot storage accessible to Luau (`loomis.storage_*`).
/// `read` returns the byte length when `out` is empty (capacity query), or the number of
/// bytes copied; negative means missing/failed.
pub const StorageHost = struct {
    userdata: ?*anyopaque = null,
    write: ?*const fn (?*anyopaque, key: []const u8, data: []const u8) bool = null,
    read: ?*const fn (?*anyopaque, key: []const u8, out: []u8) i64 = null,
    clear: ?*const fn (?*anyopaque, key: []const u8) bool = null,
};

/// Host hook for asset-backed named audio channels (`loomis.audio_play/stop/volume`).
/// `asset` is a manifest sound name, `channel` is a logical channel such as "music" or
/// "sfx"; volume fades are expressed in seconds.
pub const SoundHost = struct {
    userdata: ?*anyopaque = null,
    play: ?*const fn (?*anyopaque, asset: []const u8, channel: []const u8, volume: f32, loop: bool, fade: f32) bool = null,
    stop: ?*const fn (?*anyopaque, channel: []const u8, fade: f32) void = null,
    volume: ?*const fn (?*anyopaque, channel: []const u8, volume: f32, fade: f32) void = null,
};

/// Host hook for authored tilemap inspection (`loomis.tilemap_*`). `out` buffers use the
/// query-then-fill convention: pass an empty slice to get the needed length/point count,
/// negative means missing/failed. Layer tile buffers are filled top-down row-major.
/// Host hook for runtime prefab spawning (`loomis.spawn_prefab`).
pub const PrefabHost = struct {
    userdata: ?*anyopaque = null,
    spawn: ?*const fn (?*anyopaque, name: []const u8, x: f32, y: f32, z: f32) f64 = null,
};

/// Project-defined named input action passed to the script runtime.
pub const ActionDefinition = struct {
    name: []const u8,
    keys: []const []const u8 = &.{},
};

const ActionBinding = struct {
    name: []u8,
    mask: u64,
};

/// Host hook for clip metadata used by `loomis.play_animation`.
pub const AnimationHost = struct {
    userdata: ?*anyopaque = null,
    /// Return 1 (loop), 0 (once), or -1 when the clip is unknown.
    default_loop: ?*const fn (?*anyopaque, clip: [*:0]const u8) callconv(.c) c_int = null,
};

/// Host hook for texture asset-ID lookup (`loomis.texture`). Returns the stable texture
/// asset ID (matching `render.Sprite.texture_asset`), or 0 when the asset is missing.
pub const TextureHost = struct {
    userdata: ?*anyopaque = null,
    resolve: ?*const fn (?*anyopaque, name: []const u8) u32 = null,
};

pub const TilemapHost = struct {
    userdata: ?*anyopaque = null,
    info: ?*const fn (?*anyopaque, map: []const u8, width: *u32, height: *u32, layer_count: *u32) bool = null,
    tileset: ?*const fn (?*anyopaque, map: []const u8, out: []u8) i64 = null,
    layer_name: ?*const fn (?*anyopaque, map: []const u8, layer_index: u32, out: []u8) i64 = null,
    layer_tiles: ?*const fn (?*anyopaque, map: []const u8, layer_index: u32, out: []u32) i64 = null,
    collision: ?*const fn (?*anyopaque, map: []const u8, out: []u8) i64 = null,
};

const PendingRoomRequest = struct {
    room: []u8,
    entry: []u8,
};

const OwnedDeclaration = struct {
    arena: std.heap.ArenaAllocator,
    decl: behavior_schema.Declaration,

    fn destroy(self: *OwnedDeclaration, allocator: Allocator) void {
        self.arena.deinit();
        allocator.destroy(self);
    }
};

pub const ScriptDefinition = struct {
    name: []u8 = &.{},
    path: []u8 = &.{},
    source: []u8 = &.{},
    valid: bool = true,
    diagnostic: []u8 = &.{},
    declaration: ?*OwnedDeclaration = null,

    fn deinit(self: *ScriptDefinition, allocator: Allocator) void {
        if (self.name.len != 0) allocator.free(self.name);
        if (self.path.len != 0) allocator.free(self.path);
        if (self.source.len != 0) allocator.free(self.source);
        if (self.diagnostic.len != 0) allocator.free(self.diagnostic);
        if (self.declaration) |declaration| declaration.destroy(allocator);
        self.* = undefined;
    }
};

pub const OwnedBehaviorParam = struct {
    name: []u8,
    value: ecs.Value,
};

pub const LogEntryKind = enum {
    log,
    error_event,
};

/// One play-mode script log or runtime error with enough attribution for the editor's
/// node-filtered debug inspector.
pub const LogEntry = struct {
    script_name: []u8,
    entity_bits: u64 = 0,
    kind: LogEntryKind = .log,
    message: []u8,

    fn deinit(self: *LogEntry, allocator: Allocator) void {
        allocator.free(self.script_name);
        allocator.free(self.message);
        self.* = undefined;
    }
};

pub const BehaviorBinding = struct {
    entity: Entity,
    name: []u8,
    params: []OwnedBehaviorParam = &.{},
    data: []OwnedBehaviorParam = &.{},

    fn deinit(self: *BehaviorBinding, allocator: Allocator) void {
        allocator.free(self.name);
        for (self.params) |param| {
            allocator.free(param.name);
            freeValue(allocator, param.value);
        }
        if (self.params.len != 0) allocator.free(self.params);
        for (self.data) |entry| {
            allocator.free(entry.name);
            freeValue(allocator, entry.value);
        }
        if (self.data.len != 0) allocator.free(self.data);
        self.* = undefined;
    }
};

const BehaviorInstance = struct {
    entity: Entity,
    definition_index: usize,
    behavior_name: []u8,
    context: *luau.Context,
    started: bool = false,

    fn deinit(self: *BehaviorInstance, allocator: Allocator) void {
        allocator.free(self.behavior_name);
        self.* = undefined;
    }
};

fn sliceOf(ptr: ?[*]const u8, length: usize) []const u8 {
    if (ptr) |pointer| return pointer[0..length];
    return "";
}

fn freeValue(allocator: Allocator, value: ecs.Value) void {
    if (value == .bytes) allocator.free(value.bytes);
}

fn dupeValue(allocator: Allocator, value: ecs.Value) !ecs.Value {
    return switch (value) {
        .bytes => |bytes| .{ .bytes = try allocator.dupe(u8, bytes) },
        else => value,
    };
}

const CaptureOutcome = union(enum) {
    none,
    invalid: []u8,
    declaration: *OwnedDeclaration,
};

fn captureDeclaration(allocator: Allocator, context: *luau.Context) !CaptureOutcome {
    const meta = luau.behaviorDeclaration(context) orelse return .none;
    if (meta.error_length > 0) {
        return .{ .invalid = try allocator.dupe(u8, sliceOf(meta.error_text, meta.error_length)) };
    }
    const owned = try allocator.create(OwnedDeclaration);
    errdefer allocator.destroy(owned);
    owned.arena = std.heap.ArenaAllocator.init(allocator);
    errdefer owned.arena.deinit();
    const a = owned.arena.allocator();
    var decl = behavior_schema.Declaration{
        .name = try a.dupe(u8, sliceOf(meta.name, meta.name_length)),
        .label = try a.dupe(u8, sliceOf(meta.label, meta.label_length)),
    };
    var invalid: ?[]u8 = null;
    if (meta.param_count == 0) {
        decl.params = &.{};
    } else {
        const metas = meta.params orelse {
            owned.arena.deinit();
            allocator.destroy(owned);
            return .{ .invalid = try allocator.dupe(u8, "behavior declaration metadata is corrupt") };
        };
        const params = try a.alloc(behavior_schema.ParamDecl, meta.param_count);
        var parsed_count: usize = 0;
        for (metas[0..meta.param_count]) |pm| {
            const param_name = sliceOf(pm.name, pm.name_length);
            const kind = std.enums.fromInt(behavior_schema.ParamKind, pm.kind) orelse {
                invalid = try std.fmt.allocPrint(allocator, "unknown behavior parameter type for '{s}' in behavior {s}", .{ param_name, decl.name });
                break;
            };
            var param = behavior_schema.ParamDecl{
                .name = try a.dupe(u8, param_name),
                .label = try a.dupe(u8, sliceOf(pm.label, pm.label_length)),
                .kind = kind,
                .default = undefined,
                .schema = try a.dupe(u8, sliceOf(pm.schema, pm.schema_length)),
                .min = if (pm.has_min != 0) pm.min_value else null,
                .max = if (pm.has_max != 0) pm.max_value else null,
                .step = if (pm.has_step != 0) pm.step_value else null,
            };
            if (pm.option_count != 0) {
                const option_ptrs = pm.options orelse {
                    invalid = try std.fmt.allocPrint(allocator, "enum parameter '{s}' in behavior {s} has missing options", .{ param_name, decl.name });
                    break;
                };
                const option_lengths = pm.option_lengths orelse {
                    invalid = try std.fmt.allocPrint(allocator, "enum parameter '{s}' in behavior {s} has missing options", .{ param_name, decl.name });
                    break;
                };
                const options = try a.alloc([]const u8, pm.option_count);
                for (0..pm.option_count) |option_index| {
                    const pointer = option_ptrs[option_index];
                    options[option_index] = try a.dupe(u8, pointer[0..option_lengths[option_index]]);
                }
                param.options = options;
            }
            if (pm.has_default != 0) {
                switch (pm.default_kind) {
                    1 => param.default = .{ .f64 = pm.default_number },
                    2 => param.default = .{ .boolean = pm.default_boolean != 0 },
                    3 => param.default = .{ .bytes = try a.dupe(u8, sliceOf(pm.default_text, pm.default_text_length)) },
                    else => {
                        invalid = try std.fmt.allocPrint(allocator, "parameter default has the wrong type for '{s}' in behavior {s}", .{ param_name, decl.name });
                        break;
                    },
                }
            } else {
                param.default = switch (kind) {
                    .number => .{ .f64 = 0 },
                    .boolean => .{ .boolean = false },
                    .enumeration => .{ .bytes = if (param.options.len != 0) param.options[0] else "" },
                    else => .{ .bytes = "" },
                };
            }
            params[parsed_count] = param;
            parsed_count += 1;
        }
        if (invalid == null) {
            decl.params = params[0..parsed_count];
        }
    }
    if (invalid) |message| {
        owned.arena.deinit();
        allocator.destroy(owned);
        return .{ .invalid = message };
    }
    owned.decl = decl;
    const validation = behavior_schema.validateDeclaration(&owned.decl);
    if (validation == .invalid) {
        const message = try behavior_schema.formatIssue(allocator, &owned.decl, validation.invalid);
        owned.arena.deinit();
        allocator.destroy(owned);
        return .{ .invalid = message };
    }
    return .{ .declaration = owned };
}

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

pub const script_text_capacity: usize = 128;

const ScriptCommand = union(enum) {
    spawn: u64,
    despawn: u64,
    insert: struct { entity: u64, component: ComponentId },
    remove: struct { entity: u64, component: ComponentId },
    set_field: struct { entity: u64, component: ComponentId, field: []const u8, value: ecs.Value },
    set_vector: struct { entity: u64, component: ComponentId, field: []const u8, values: [16]f32, count: u8 },
    set_text: struct { entity: u64, component: ComponentId, field: []const u8, bytes: [script_text_capacity]u8 },
    set_scale3d: struct { entity: u64, x: f32, y: f32, z: f32 },
    set_position2d: struct { entity: u64, x: f32, y: f32 },
    set_position3d: struct { entity: u64, x: f32, y: f32, z: f32 },
    set_parent: struct { child: u64, parent: u64 },
    play_animation: struct { entity: u64, clip: [animation_mod.clip_capacity]u8, clip_len: u16, loop: u8 },
};

pub const ScriptEventLogEntry = struct {
    name: []u8,
    kind: script_events.Kind,
    number: f64,
    boolean: bool,
    text: []u8,

    fn deinit(self: *ScriptEventLogEntry, allocator: Allocator) void {
        allocator.free(self.name);
        allocator.free(self.text);
        self.* = undefined;
    }
};

pub const ScriptRuntime = struct {
    allocator: Allocator,
    definitions: ArrayList(ScriptDefinition) = .empty,
    bindings: ArrayList(Binding) = .empty,
    instances: ArrayList(Instance) = .empty,
    behavior_bindings: ArrayList(BehaviorBinding) = .empty,
    behavior_instances: ArrayList(BehaviorInstance) = .empty,
    behavior_value_arena: std.heap.ArenaAllocator,
    data_store: ?*const data_assets.Store = null,
    collision_mesh_context: ?*anyopaque = null,
    collision_mesh_bounds: ?collision_mod.MeshBoundsFn = null,
    collision_mesh_ray: ?collision_mod.MeshRayFn = null,
    record_events: bool = false,
    event_log: ArrayList(ScriptEventLogEntry) = .empty,
    commands: ArrayList(ScriptCommand) = .empty,
    mesh_names: ArrayList(MeshName) = .empty,
    room_host: RoomHost = .{},
    storage_host: StorageHost = .{},
    sound_host: SoundHost = .{},
    tilemap_host: TilemapHost = .{},
    gameplay_tilemap_mask: ArrayList(u8) = .empty,
    prefab_host: PrefabHost = .{},
    texture_host: TextureHost = .{},
    animation_host: AnimationHost = .{},
    input_actions: ArrayList(ActionBinding) = .empty,
    action_keys_down: u64 = 0,
    action_keys_pressed: u64 = 0,
    action_keys_released: u64 = 0,
    pending_room: ?PendingRoomRequest = null,
    world: ?*World = null,
    world_ready: bool = false,
    script_check_budget: i32 = 100_000,
    script_time_budget_seconds: f64 = 0.1,
    script_memory_budget_bytes: f64 = 16 * 1024 * 1024,
    last_log: [256]u8 = @splat(0),
    last_log_len: usize = 0,
    error_buffer: [512]u8 = @splat(0),
    logs: ArrayList(LogEntry) = .empty,
    error_total: u64 = 0,
    log_context_script: ?[]const u8 = null,
    log_context_entity: u64 = 0,

    pub const max_log_entries: usize = 128;

    pub fn init(allocator: Allocator) ScriptRuntime {
        return .{
            .allocator = allocator,
            .behavior_value_arena = std.heap.ArenaAllocator.init(allocator),
        };
    }

    pub fn deinit(self: *ScriptRuntime) void {
        self.stop();
        self.clearPendingRoom();
        self.logs.deinit(self.allocator);
        self.behavior_value_arena.deinit();
        self.event_log.deinit(self.allocator);
        for (self.behavior_instances.items) |*instance| instance.deinit(self.allocator);
        self.behavior_instances.deinit(self.allocator);
        for (self.behavior_bindings.items) |*binding| binding.deinit(self.allocator);
        self.behavior_bindings.deinit(self.allocator);
        for (self.definitions.items) |*definition| definition.deinit(self.allocator);
        self.definitions.deinit(self.allocator);
        self.bindings.deinit(self.allocator);
        self.instances.deinit(self.allocator);
        self.commands.deinit(self.allocator);
        self.gameplay_tilemap_mask.deinit(self.allocator);
        for (self.input_actions.items) |*binding| self.allocator.free(binding.name);
        self.input_actions.deinit(self.allocator);
        for (self.mesh_names.items) |entry| self.allocator.free(entry.name);
        self.mesh_names.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn setCollisionMeshProvider(self: *ScriptRuntime, context: ?*anyopaque, bounds: ?collision_mod.MeshBoundsFn) void {
        self.collision_mesh_context = context;
        self.collision_mesh_bounds = bounds;
    }

    pub fn setRoomHost(self: *ScriptRuntime, host: RoomHost) void {
        self.room_host = host;
    }

    pub fn setStorageHost(self: *ScriptRuntime, host: StorageHost) void {
        self.storage_host = host;
    }

    pub fn setSoundHost(self: *ScriptRuntime, host: SoundHost) void {
        self.sound_host = host;
    }

    pub fn setTilemapHost(self: *ScriptRuntime, host: TilemapHost) void {
        self.tilemap_host = host;
    }

    pub fn setPrefabHost(self: *ScriptRuntime, host: PrefabHost) void {
        self.prefab_host = host;
    }

    pub fn setTextureHost(self: *ScriptRuntime, host: TextureHost) void {
        self.texture_host = host;
    }

    pub fn setAnimationHost(self: *ScriptRuntime, host: AnimationHost) void {
        self.animation_host = host;
    }

    pub fn setInputActions(self: *ScriptRuntime, definitions: []const ActionDefinition) void {
        for (self.input_actions.items) |*binding| self.allocator.free(binding.name);
        self.input_actions.clearRetainingCapacity();
        for (definitions) |definition| {
            if (definition.name.len == 0) continue;
            const name_copy = self.allocator.dupe(u8, definition.name) catch continue;
            self.input_actions.append(self.allocator, .{
                .name = name_copy,
                .mask = input_actions_mod.maskFromKeys(definition.keys),
            }) catch {
                self.allocator.free(name_copy);
            };
        }
        self.action_keys_down = 0;
        self.action_keys_pressed = 0;
        self.action_keys_released = 0;
    }

    pub fn actionKeyEventCode(self: *ScriptRuntime, code: c_int, down: bool) void {
        const bit = input_actions_mod.keyBitFromCode(code) orelse return;
        const mask = @as(u64, 1) << bit;
        if (down) {
            if ((self.action_keys_down & mask) == 0) self.action_keys_pressed |= mask;
            self.action_keys_down |= mask;
        } else {
            if ((self.action_keys_down & mask) != 0) self.action_keys_released |= mask;
            self.action_keys_down &= ~mask;
        }
    }

    fn actionMask(self: *const ScriptRuntime, name: []const u8) ?u64 {
        for (self.input_actions.items) |binding| {
            if (std.mem.eql(u8, binding.name, name)) return binding.mask;
        }
        return null;
    }

    pub fn actionState(self: *ScriptRuntime, name: []const u8, mode: c_int) f64 {
        const mask = self.actionMask(name) orelse return 0;
        const active = switch (mode) {
            0 => (self.action_keys_down & mask) != 0,
            1 => (self.action_keys_pressed & mask) != 0,
            2 => (self.action_keys_released & mask) != 0,
            else => false,
        };
        return if (active) 1 else 0;
    }

    pub fn playAnimation(self: *ScriptRuntime, bits: f64, clip: []const u8, loop_override: i32) bool {
        const world = self.world orelse return false;
        const entity = self.entityForCommand(bits) orelse return false;
        if (clip.len == 0 or clip.len >= animation_mod.clip_capacity) return false;
        if (world.componentIdByName("animation.Animator") == null) return false;
        var enabled_loop = true;
        if (self.animation_host.default_loop) |callback| {
            var buffer: [animation_mod.clip_capacity]u8 = @splat(0);
            @memcpy(buffer[0..clip.len], clip);
            buffer[clip.len] = 0;
            const result = callback(self.animation_host.userdata, @ptrCast(&buffer));
            if (result < 0) return false;
            enabled_loop = result != 0;
        }
        if (loop_override >= 0) enabled_loop = loop_override != 0;
        var command: ScriptCommand = .{ .play_animation = .{
            .entity = entity.toBits(),
            .clip = @splat(0),
            .clip_len = @intCast(clip.len),
            .loop = if (enabled_loop) 1 else 0,
        } };
        @memcpy(command.play_animation.clip[0..clip.len], clip);
        return self.queueCommand(command);
    }

    pub fn spawnPrefab(self: *ScriptRuntime, name: []const u8, x: f64, y: f64, z: f64) f64 {
        const host = self.prefab_host;
        const callback = host.spawn orelse return 0;
        if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(z)) return 0;
        return callback(host.userdata, name, @floatCast(x), @floatCast(y), @floatCast(z));
    }

    pub fn textureId(self: *ScriptRuntime, name: []const u8) u32 {
        const host = self.texture_host;
        const callback = host.resolve orelse return 0;
        return callback(host.userdata, name);
    }

    pub fn tilemapInfo(self: *ScriptRuntime, map: []const u8) ?struct { width: u32, height: u32, layer_count: u32 } {
        const host = self.tilemap_host;
        const callback = host.info orelse return null;
        var width: u32 = 0;
        var height: u32 = 0;
        var layer_count: u32 = 0;
        if (!callback(host.userdata, map, &width, &height, &layer_count)) return null;
        return .{ .width = width, .height = height, .layer_count = layer_count };
    }

    pub fn tilemapTileset(self: *ScriptRuntime, map: []const u8, out: []u8) i64 {
        const host = self.tilemap_host;
        const callback = host.tileset orelse return -1;
        return callback(host.userdata, map, out);
    }

    pub fn tilemapLayerName(self: *ScriptRuntime, map: []const u8, layer_index: u32, out: []u8) i64 {
        const host = self.tilemap_host;
        const callback = host.layer_name orelse return -1;
        return callback(host.userdata, map, layer_index, out);
    }

    pub fn tilemapLayerTiles(self: *ScriptRuntime, map: []const u8, layer_index: u32, out: []u32) i64 {
        const host = self.tilemap_host;
        const callback = host.layer_tiles orelse return -1;
        return callback(host.userdata, map, layer_index, out);
    }

    fn gameplayTilemapGrid(self: *ScriptRuntime, map: []const u8, out: *gameplay2d.TilemapGrid) bool {
        const info = self.tilemapInfo(map) orelse return false;
        const length_i = self.tilemapCollision(map, &.{});
        if (length_i <= 0 or length_i > std.math.maxInt(usize)) return false;
        const length: usize = @intCast(length_i);
        self.gameplay_tilemap_mask.resize(self.allocator, length) catch return false;
        const copied = self.tilemapCollision(map, self.gameplay_tilemap_mask.items);
        if (copied != length_i) return false;
        out.* = .{
            .width = info.width,
            .height = info.height,
            .cells = self.gameplay_tilemap_mask.items,
        };
        return true;
    }

    pub fn stepGameplay2D(self: *ScriptRuntime, dt: f32) void {
        const world = self.world orelse return;
        gameplay2d.step(world, dt, .{
            .tilemaps = .{ .userdata = self, .grid = cbGameplayTilemapGrid },
            .events = .{ .userdata = self, .emit = cbGameplayEvent },
            .rooms = .{ .userdata = self, .enter = cbGameplayEnterRoom },
        });
    }

    pub fn tilemapCollision(self: *ScriptRuntime, map: []const u8, out: []u8) i64 {
        const host = self.tilemap_host;
        const callback = host.collision orelse return -1;
        return callback(host.userdata, map, out);
    }

    pub fn audioPlay(self: *ScriptRuntime, asset: []const u8, channel: []const u8, volume: f32, loop: bool, fade: f32) bool {
        const host = self.sound_host;
        const callback = host.play orelse return false;
        return callback(host.userdata, asset, channel, volume, loop, fade);
    }

    pub fn audioStop(self: *ScriptRuntime, channel: []const u8, fade: f32) bool {
        const host = self.sound_host;
        const callback = host.stop orelse return false;
        callback(host.userdata, channel, fade);
        return true;
    }

    pub fn audioVolume(self: *ScriptRuntime, channel: []const u8, volume: f32, fade: f32) bool {
        const host = self.sound_host;
        const callback = host.volume orelse return false;
        callback(host.userdata, channel, volume, fade);
        return true;
    }

    fn clearPendingRoom(self: *ScriptRuntime) void {
        if (self.pending_room) |request| {
            self.allocator.free(request.room);
            self.allocator.free(request.entry);
            self.pending_room = null;
        }
    }

    /// Queue a room transfer requested from Luau (`loomis.enter_room`). The request is
    /// processed at the end of the current script frame after queued ECS commands flush.
    pub fn enterRoom(self: *ScriptRuntime, room: []const u8, entry: []const u8) bool {
        if (self.room_host.enter_room == null) return false;
        if (room.len == 0 or room.len > 120 or entry.len > 120) return false;
        if (self.pending_room != null) return false;
        const room_copy = self.allocator.dupe(u8, room) catch return false;
        const entry_copy = self.allocator.dupe(u8, entry) catch {
            self.allocator.free(room_copy);
            return false;
        };
        self.pending_room = .{ .room = room_copy, .entry = entry_copy };
        return true;
    }

    fn processRoomRequest(self: *ScriptRuntime, world: *World) void {
        const request = self.pending_room orelse return;
        self.pending_room = null;
        defer {
            self.allocator.free(request.room);
            self.allocator.free(request.entry);
        }
        const room_host = self.room_host;
        const callback = room_host.enter_room orelse return;
        const ok = callback(room_host.userdata, request.room, request.entry);
        if (ok) {
            _ = self.emitEvent("room.entered", 3, 0, false, request.entry);
        } else {
            _ = self.emitEvent("room.failed", 3, 0, false, request.room);
        }
        _ = world;
    }

    pub fn setCollisionMeshRayProvider(self: *ScriptRuntime, context: ?*anyopaque, ray: ?collision_mod.MeshRayFn) void {
        self.collision_mesh_context = context;
        self.collision_mesh_ray = ray;
    }

    fn collisionQueryOptions(self: *const ScriptRuntime) collision_mod.QueryOptions {
        return .{
            .mesh_bounds = self.collision_mesh_bounds,
            .mesh_ray = self.collision_mesh_ray,
            .mesh_context = self.collision_mesh_context,
        };
    }

    fn collisionMoveOptions(self: *const ScriptRuntime, layer_mask: u32) collision_mod.CharacterMoveOptions {
        return .{
            .layer_mask = layer_mask,
            .mesh_bounds = self.collision_mesh_bounds,
            .mesh_context = self.collision_mesh_context,
        };
    }

    pub fn raycast3D(self: *ScriptRuntime, origin: [3]f32, direction: [3]f32, max_distance: f32, layer_mask: u32) ?collision_mod.RayHit {
        const world = self.world orelse return null;
        return collision_mod.raycast3D(world, origin, direction, max_distance, layer_mask, self.collisionQueryOptions());
    }

    pub fn overlapSphere3D(self: *ScriptRuntime, center: [3]f32, radius: f32, layer_mask: u32, out_entities: [*]f64, max_count: c_int) c_int {
        const world = self.world orelse return 0;
        if (max_count <= 0) return 0;
        var entities: [128]Entity = undefined;
        const count = collision_mod.overlapSphere3D(world, center, radius, layer_mask, self.collisionQueryOptions(), &entities);
        const limit = @min(@as(usize, @intCast(max_count)), @min(count, entities.len));
        for (entities[0..limit], 0..) |entity, index| {
            out_entities[index] = @floatFromInt(entity.toBits());
        }
        return @intCast(limit);
    }

    pub fn moveAndSlide3D(self: *ScriptRuntime, bits: f64, dx: f32, dy: f32, dz: f32, out_values: [*]f64, max_values: c_int) c_int {
        const world = self.world orelse return 0;
        if (max_values < 6) return 0;
        const entity = self.entityForCommand(bits) orelse return 0;
        if (!world.isAlive(entity)) return 0;
        const transform = world.get(entity, comp.Transform3D) orelse return 0;
        var half_extents = [3]f32{ 0.4, 0.9, 0.4 };
        var layer_mask: u32 = 0xffffffff;
        const controller = world.get(entity, collision_mod.CharacterController3D);
        if (controller) |value| {
            if (value.enabled == 0) return 0;
            half_extents = value.half_extents;
            layer_mask = value.collision_mask;
        }
        const result = collision_mod.moveCharacter3D(world, entity, half_extents, transform.position, .{ dx, dy, dz }, self.collisionMoveOptions(layer_mask));
        if (!self.queueCommand(.{ .set_position3d = .{
            .entity = entity.toBits(),
            .x = result.position[0],
            .y = result.position[1],
            .z = result.position[2],
        } })) return 0;
        if (controller != null) {
            if (world.componentIdByName("collision.Character3D")) |component_id| {
                _ = self.queueCommand(.{ .set_field = .{
                    .entity = entity.toBits(),
                    .component = component_id,
                    .field = "grounded",
                    .value = .{ .u64 = if (result.grounded) 1 else 0 },
                } });
            }
        }
        out_values[0] = result.position[0];
        out_values[1] = result.position[1];
        out_values[2] = result.position[2];
        out_values[3] = if (result.grounded) 1 else 0;
        out_values[4] = if (result.collided) 1 else 0;
        out_values[5] = @floatFromInt(result.hits);
        return 1;
    }

    pub fn setDataStore(self: *ScriptRuntime, store: ?*const data_assets.Store) void {
        self.data_store = store;
    }

    pub fn setRecordEvents(self: *ScriptRuntime, enabled: bool) void {
        self.record_events = enabled;
    }

    pub fn clearEventLog(self: *ScriptRuntime) void {
        for (self.event_log.items) |*entry| entry.deinit(self.allocator);
        self.event_log.clearRetainingCapacity();
    }

    pub fn eventLogCount(self: *const ScriptRuntime) usize {
        return self.event_log.items.len;
    }

    pub fn eventLogAt(self: *const ScriptRuntime, index: usize) ?*const ScriptEventLogEntry {
        if (index >= self.event_log.items.len) return null;
        return &self.event_log.items[index];
    }

    fn recordEventLog(self: *ScriptRuntime, event: script_events.Event) void {
        const name_copy = self.allocator.dupe(u8, event.nameSlice()) catch return;
        const text_copy = self.allocator.dupe(u8, event.textSlice()) catch {
            self.allocator.free(name_copy);
            return;
        };
        self.event_log.append(self.allocator, .{
            .name = name_copy,
            .kind = event.kind,
            .number = event.number,
            .boolean = event.boolean,
            .text = text_copy,
        }) catch {
            self.allocator.free(name_copy);
            self.allocator.free(text_copy);
        };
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

    fn behaviorOwnerIndexExcluding(self: *const ScriptRuntime, behavior_name: []const u8, exclude_index: ?usize) ?usize {
        for (self.definitions.items, 0..) |definition, index| {
            if (exclude_index != null and exclude_index.? == index) continue;
            if (!definition.valid) continue;
            const owned = definition.declaration orelse continue;
            if (std.mem.eql(u8, owned.decl.name, behavior_name)) return index;
        }
        return null;
    }

    const ProbeResult = union(enum) {
        ok: ?*OwnedDeclaration,
        failed: []u8,
    };

    fn probeSource(
        self: *ScriptRuntime,
        name: []const u8,
        source: []const u8,
        exclude_index: ?usize,
    ) !ProbeResult {
        var probe_error: [512]u8 = @splat(0);
        const probe_host = luau.Host{
            .userdata = self,
            .load_module = cbLoadModule,
        };
        const context = luau.create(&probe_host, name, source, &probe_error) orelse {
            const message = std.mem.sliceTo(&probe_error, 0);
            return .{ .failed = try self.allocator.dupe(u8, if (message.len != 0) message else "script compile or load failed") };
        };
        defer luau.destroy(context);
        switch (try captureDeclaration(self.allocator, context)) {
            .none => return .{ .ok = null },
            .invalid => |message| return .{ .failed = message },
            .declaration => |declaration| {
                if (self.behaviorOwnerIndexExcluding(declaration.decl.name, exclude_index)) |owner| {
                    const owner_name = self.definitions.items[owner].name;
                    const message = try std.fmt.allocPrint(self.allocator, "duplicate behavior '{s}': already declared by script {s}", .{
                        declaration.decl.name, owner_name,
                    });
                    declaration.destroy(self.allocator);
                    return .{ .failed = message };
                }
                return .{ .ok = declaration };
            },
        }
    }

    fn validateDefinition(self: *ScriptRuntime, definition: *ScriptDefinition, exclude_index: ?usize) bool {
        const probe = self.probeSource(definition.name, definition.source, exclude_index) catch {
            self.setDiagnostic(definition, "script validation out of memory");
            definition.valid = false;
            return false;
        };
        switch (probe) {
            .failed => |message| {
                self.setDiagnostic(definition, message);
                self.allocator.free(message);
                definition.valid = false;
                return false;
            },
            .ok => |maybe_declaration| {
                if (definition.declaration) |old| old.destroy(self.allocator);
                definition.declaration = maybe_declaration;
                self.clearDiagnostic(definition);
                definition.valid = true;
                return true;
            },
        }
    }

    /// Register a script definition. Validation is deferred until all project scripts have
    /// been added (`validateAllDefinitions`) so `require` can resolve modules declared later in
    /// the manifest regardless of manifest order.
    pub fn addDefinition(self: *ScriptRuntime, name: []const u8, path: []const u8, source: []const u8) !void {
        if (self.definitionIndex(name) != null) return error.DuplicateScriptName;
        var definition = ScriptDefinition{
            .valid = false,
            .name = try self.allocator.dupe(u8, name),
            .path = try self.allocator.dupe(u8, path),
            .source = try self.allocator.dupe(u8, source),
        };
        errdefer definition.deinit(self.allocator);
        try self.definitions.append(self.allocator, definition);
    }

    pub fn validateAllDefinitions(self: *ScriptRuntime) void {
        for (self.definitions.items, 0..) |*definition, index| {
            _ = self.validateDefinition(definition, index);
        }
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

    pub fn logCount(self: *const ScriptRuntime) usize {
        return self.logs.items.len;
    }

    pub fn logAt(self: *const ScriptRuntime, index: usize) ?*const LogEntry {
        if (index >= self.logs.items.len) return null;
        return &self.logs.items[index];
    }

    pub fn errorCount(self: *const ScriptRuntime) u64 {
        return self.error_total;
    }

    pub fn lastErrorEntry(self: *const ScriptRuntime) ?*const LogEntry {
        var index = self.logs.items.len;
        while (index > 0) {
            index -= 1;
            if (self.logs.items[index].kind == .error_event) return &self.logs.items[index];
        }
        return null;
    }

    fn clearLogs(self: *ScriptRuntime) void {
        for (self.logs.items) |*entry| entry.deinit(self.allocator);
        self.logs.clearRetainingCapacity();
        self.error_total = 0;
        self.last_log_len = 0;
    }

    fn storeLog(self: *ScriptRuntime, message: []const u8) void {
        const length = @min(message.len, self.last_log.len);
        @memcpy(self.last_log[0..length], message[0..length]);
        self.last_log_len = length;
        const script_name = self.log_context_script orelse "";
        const is_error = std.mem.startsWith(u8, message, "Luau ") and
            (std.mem.indexOf(u8, message, "failed") != null or
                std.mem.indexOf(u8, message, "exceeded") != null or
                std.mem.indexOf(u8, message, "cancelled") != null);
        const owned_message = self.allocator.dupe(u8, message) catch return;
        const owned_script = self.allocator.dupe(u8, script_name) catch {
            self.allocator.free(owned_message);
            return;
        };
        if (self.logs.items.len >= max_log_entries) {
            var oldest = self.logs.orderedRemove(0);
            oldest.deinit(self.allocator);
        }
        self.logs.append(self.allocator, .{
            .script_name = owned_script,
            .entity_bits = self.log_context_entity,
            .kind = if (is_error) .error_event else .log,
            .message = owned_message,
        }) catch {
            self.allocator.free(owned_script);
            self.allocator.free(owned_message);
            return;
        };
        if (is_error) self.error_total +%= 1;
    }

    const LogScope = struct {
        script: ?[]const u8,
        entity: u64,
    };

    fn enterLogScope(self: *ScriptRuntime, script_name: []const u8, entity_bits: u64) LogScope {
        const previous = LogScope{ .script = self.log_context_script, .entity = self.log_context_entity };
        self.log_context_script = script_name;
        self.log_context_entity = entity_bits;
        return previous;
    }

    fn leaveLogScope(self: *ScriptRuntime, previous: LogScope) void {
        self.log_context_script = previous.script;
        self.log_context_entity = previous.entity;
    }

    pub fn binder(self: *ScriptRuntime) scene_runtime.ScriptBinder {
        return .{
            .userdata = self,
            .attach = cbAttach,
            .detach = cbDetach,
            .sync_behaviors = cbSyncBehaviors,
            .add_behaviors = cbAddBehaviors,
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
        self.clearPendingRoom();
        while (self.behavior_instances.items.len != 0) {
            self.destroyBehaviorInstanceAt(self.behavior_instances.items.len - 1);
        }
        for (self.instances.items) |instance| luau.destroy(instance.context);
        self.instances.clearRetainingCapacity();
        self.bindings.clearRetainingCapacity();
        for (self.behavior_bindings.items) |*binding| binding.deinit(self.allocator);
        self.behavior_bindings.clearRetainingCapacity();
        self.commands.clearRetainingCapacity();
        self.action_keys_down = 0;
        self.action_keys_pressed = 0;
        self.action_keys_released = 0;
        self.world = null;
        self.world_ready = false;
        self.log_context_script = null;
        self.log_context_entity = 0;
        self.clearLogs();
        self.clearEventLog();
        _ = self.behavior_value_arena.reset(.retain_capacity);
    }

    /// Find the script definition attached to a runtime entity, either directly or through one
    /// of its declared behaviors.
    pub fn scriptForEntity(self: *const ScriptRuntime, entity: Entity) ?usize {
        for (self.bindings.items) |binding| {
            if (binding.entity.eql(entity)) return binding.definition_index;
        }
        for (self.behavior_bindings.items) |binding| {
            if (!binding.entity.eql(entity)) continue;
            if (self.behaviorOwnerIndex(binding.name)) |owner| return owner;
        }
        return null;
    }

    /// Update one live behavior parameter override for the running world. Subsequent behavior
    /// hooks resolve values from this binding without reloading or restarting the VM.
    pub fn setBehaviorParamOverride(
        self: *ScriptRuntime,
        entity: Entity,
        behavior_name: []const u8,
        param_name: []const u8,
        value: ecs.Value,
    ) bool {
        for (self.behavior_bindings.items) |*binding| {
            if (!binding.entity.eql(entity) or !std.mem.eql(u8, binding.name, behavior_name)) continue;
            const owned = dupeValue(self.allocator, value) catch return false;
            for (binding.params) |*param| {
                if (!std.mem.eql(u8, param.name, param_name)) continue;
                freeValue(self.allocator, param.value);
                param.value = owned;
                return true;
            }
            const name_copy = self.allocator.dupe(u8, param_name) catch {
                freeValue(self.allocator, owned);
                return false;
            };
            if (binding.params.len == 0) {
                const allocated = self.allocator.alloc(OwnedBehaviorParam, 1) catch {
                    self.allocator.free(name_copy);
                    freeValue(self.allocator, owned);
                    return false;
                };
                binding.params = allocated;
            } else {
                binding.params = self.allocator.realloc(binding.params, binding.params.len + 1) catch {
                    self.allocator.free(name_copy);
                    freeValue(self.allocator, owned);
                    return false;
                };
            }
            binding.params[binding.params.len - 1] = .{ .name = name_copy, .value = owned };
            return true;
        }
        return false;
    }

    pub fn behaviorBindingAt(self: *ScriptRuntime, entity: Entity, ordinal: usize) ?*BehaviorBinding {
        var index: usize = 0;
        for (self.behavior_bindings.items) |*binding| {
            if (!binding.entity.eql(entity)) continue;
            if (index == ordinal) return binding;
            index += 1;
        }
        return null;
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

    fn createContext(self: *ScriptRuntime, definition: *const ScriptDefinition, entity_bits: u64) ?*luau.Context {
        var error_buffer: [512]u8 = @splat(0);
        const host = scriptHost(self);
        const previous_scope = self.enterLogScope(definition.name, entity_bits);
        defer self.leaveLogScope(previous_scope);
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

    pub fn behaviorDeclaration(self: *const ScriptRuntime, behavior_name: []const u8) ?*const behavior_schema.Declaration {
        for (self.definitions.items) |definition| {
            if (!definition.valid) continue;
            const owned = definition.declaration orelse continue;
            if (std.mem.eql(u8, owned.decl.name, behavior_name)) return &owned.decl;
        }
        return null;
    }

    pub fn behaviorOwnerIndex(self: *const ScriptRuntime, behavior_name: []const u8) ?usize {
        for (self.definitions.items, 0..) |definition, index| {
            if (!definition.valid) continue;
            const owned = definition.declaration orelse continue;
            if (std.mem.eql(u8, owned.decl.name, behavior_name)) return index;
        }
        return null;
    }

    fn bindingForBehavior(self: *ScriptRuntime, entity: Entity, behavior_name: []const u8) ?*BehaviorBinding {
        for (self.behavior_bindings.items) |*binding| {
            if (binding.entity.eql(entity) and std.mem.eql(u8, binding.name, behavior_name)) return binding;
        }
        return null;
    }

    fn behaviorInstanceIndex(self: *const ScriptRuntime, entity: Entity, behavior_name: []const u8) ?usize {
        for (self.behavior_instances.items, 0..) |instance, index| {
            if (instance.entity.eql(entity) and std.mem.eql(u8, instance.behavior_name, behavior_name)) return index;
        }
        return null;
    }

    fn appendDataValueFields(
        self: *ScriptRuntime,
        arena: Allocator,
        param: *const behavior_schema.ParamDecl,
        record_id: []const u8,
    ) ?struct { ptr: [*]const luau.BehaviorValueField, count: usize } {
        const store = self.data_store orelse return null;
        const resolved_opt = store.resolveRecord(arena, param.schema, record_id) catch null;
        if (resolved_opt) |resolved| {
            const count = 1 + resolved.fields.len;
            const fields = arena.alloc(luau.BehaviorValueField, count) catch return null;
            const id_name: []const u8 = "id";
            fields[0] = .{
                .name = id_name.ptr,
                .name_length = id_name.len,
                .kind = 2,
                .number = 0,
                .boolean = 0,
                .text = resolved.id.ptr,
                .text_length = resolved.id.len,
            };
            for (resolved.fields, 0..) |field, index| {
                var meta = luau.BehaviorValueField{
                    .name = field.name.ptr,
                    .name_length = field.name.len,
                    .kind = 2,
                    .number = 0,
                    .boolean = 0,
                    .text = null,
                    .text_length = 0,
                };
                switch (field.value) {
                    .number => |number| {
                        meta.kind = 0;
                        meta.number = number;
                    },
                    .integer => |integer| {
                        meta.kind = 0;
                        meta.number = @floatFromInt(integer);
                    },
                    .boolean => |flag| {
                        meta.kind = 1;
                        meta.boolean = if (flag) 1 else 0;
                    },
                    .string => |text| {
                        meta.kind = 2;
                        meta.text = text.ptr;
                        meta.text_length = text.len;
                    },
                }
                fields[index + 1] = meta;
            }
            return .{ .ptr = fields.ptr, .count = count };
        }
        if (record_id.len == 0) return null;
        const fields = arena.alloc(luau.BehaviorValueField, 1) catch return null;
        const id_name: []const u8 = "id";
        fields[0] = .{
            .name = id_name.ptr,
            .name_length = id_name.len,
            .kind = 2,
            .number = 0,
            .boolean = 0,
            .text = record_id.ptr,
            .text_length = record_id.len,
        };
        return .{ .ptr = fields.ptr, .count = 1 };
    }

    fn buildBehaviorValues(
        self: *ScriptRuntime,
        binding: ?*const BehaviorBinding,
        declaration: *const behavior_schema.Declaration,
    ) []luau.BehaviorParamValue {
        _ = self.behavior_value_arena.reset(.retain_capacity);
        const arena = self.behavior_value_arena.allocator();
        const values = arena.alloc(luau.BehaviorParamValue, declaration.params.len) catch return &.{};
        for (declaration.params, 0..) |*param, param_index| {
            var override: ?ecs.Value = null;
            if (binding) |b| {
                for (b.params) |stored| {
                    if (std.mem.eql(u8, stored.name, param.name)) {
                        override = stored.value;
                        break;
                    }
                }
            }
            const resolved = behavior_schema.resolveValue(param, override);
            var meta = luau.BehaviorParamValue{
                .name = param.name.ptr,
                .name_length = param.name.len,
                .kind = @backingInt(param.kind),
                .number = 0,
                .boolean = 0,
                .text = null,
                .text_length = 0,
                .fields = null,
                .field_count = 0,
            };
            switch (param.kind) {
                .number => meta.number = switch (resolved) {
                    .f64 => |value| value,
                    .f32 => |value| value,
                    .i64 => |value| @floatFromInt(value),
                    .u64 => |value| @floatFromInt(value),
                    else => 0,
                },
                .boolean => meta.boolean = if (resolved == .boolean and resolved.boolean) 1 else 0,
                .data => {
                    if (resolved == .bytes) {
                        meta.text = resolved.bytes.ptr;
                        meta.text_length = resolved.bytes.len;
                        if (self.appendDataValueFields(arena, param, resolved.bytes)) |fields| {
                            meta.fields = fields.ptr;
                            meta.field_count = fields.count;
                        }
                    }
                },
                else => {
                    if (resolved == .bytes) {
                        meta.text = resolved.bytes.ptr;
                        meta.text_length = resolved.bytes.len;
                    }
                },
            }
            values[param_index] = meta;
        }
        return values;
    }

    fn invokeBehaviorHook(
        self: *ScriptRuntime,
        context: *luau.Context,
        entity: Entity,
        hook: c_int,
        dt: f64,
        binding: ?*const BehaviorBinding,
        declaration: *const behavior_schema.Declaration,
        script_name: []const u8,
    ) bool {
        const values = self.buildBehaviorValues(binding, declaration);
        var error_buffer: [512]u8 = @splat(0);
        const previous_scope = self.enterLogScope(script_name, entity.toBits());
        defer self.leaveLogScope(previous_scope);
        const result = luau.invokeBehavior(context, entity.toBits(), hook, dt, values, &error_buffer);
        return result == 0;
    }

    fn destroyBehaviorInstanceAt(self: *ScriptRuntime, index: usize) void {
        if (index >= self.behavior_instances.items.len) return;
        const instance = self.behavior_instances.items[index];
        if (instance.definition_index < self.definitions.items.len) {
            const definition = &self.definitions.items[instance.definition_index];
            if (definition.valid) {
                if (definition.declaration) |owned| {
                    const binding = self.bindingForBehavior(instance.entity, instance.behavior_name);
                    _ = self.invokeBehaviorHook(
                        instance.context,
                        instance.entity,
                        2,
                        0,
                        binding,
                        &owned.decl,
                        definition.name,
                    );
                }
            }
        }
        luau.destroy(instance.context);
        self.allocator.free(instance.behavior_name);
        _ = self.behavior_instances.orderedRemove(index);
    }

    fn syncBehaviorInstances(self: *ScriptRuntime) void {
        const world = self.world orelse return;
        var b: usize = 0;
        while (b < self.behavior_bindings.items.len) {
            if (!world.isAlive(self.behavior_bindings.items[b].entity)) {
                var removed = self.behavior_bindings.orderedRemove(b);
                removed.deinit(self.allocator);
            } else {
                b += 1;
            }
        }
        var i: usize = 0;
        while (i < self.behavior_instances.items.len) {
            const instance = &self.behavior_instances.items[i];
            const binding = self.bindingForBehavior(instance.entity, instance.behavior_name);
            const owner = self.behaviorOwnerIndex(instance.behavior_name);
            const valid_owner = owner != null and owner.? == instance.definition_index;
            if (!world.isAlive(instance.entity) or binding == null or !valid_owner) {
                self.destroyBehaviorInstanceAt(i);
            } else {
                i += 1;
            }
        }
        // Index loop with a copied binding because a behavior on_start may spawn a prefab
        // and append behavior bindings (reallocating the backing array).
        var behavior_binding_index: usize = 0;
        while (behavior_binding_index < self.behavior_bindings.items.len) : (behavior_binding_index += 1) {
            const binding = self.behavior_bindings.items[behavior_binding_index];
            if (!world.isAlive(binding.entity)) continue;
            if (self.behaviorInstanceIndex(binding.entity, binding.name) != null) continue;
            const owner = self.behaviorOwnerIndex(binding.name) orelse continue;
            const definition = &self.definitions.items[owner];
            const owned = definition.declaration orelse continue;
            const context = self.createContext(definition, binding.entity.toBits()) orelse continue;
            self.configureContext(context);
            const name_copy = self.allocator.dupe(u8, binding.name) catch {
                luau.destroy(context);
                continue;
            };
            self.behavior_instances.append(self.allocator, .{
                .entity = binding.entity,
                .definition_index = owner,
                .behavior_name = name_copy,
                .context = context,
                .started = false,
            }) catch {
                self.allocator.free(name_copy);
                luau.destroy(context);
                continue;
            };
            const index = self.behavior_instances.items.len - 1;
            const instance = &self.behavior_instances.items[index];
            instance.started = true;
            _ = self.invokeBehaviorHook(context, instance.entity, 0, 0, &binding, &owned.decl, definition.name);
        }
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
        // Index loop because a script on_start may spawn a prefab and append script bindings.
        var binding_index: usize = 0;
        while (binding_index < self.bindings.items.len) : (binding_index += 1) {
            const binding = self.bindings.items[binding_index];
            if (!world.isAlive(binding.entity)) continue;
            if (self.instanceIndexForEntity(binding.entity) != null) continue;
            const definition = &self.definitions.items[binding.definition_index];
            if (!definition.valid) continue;
            const context = self.createContext(definition, binding.entity.toBits()) orelse {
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
            const previous_scope = self.enterLogScope(definition.name, binding.entity.toBits());
            _ = luau.start(context, binding.entity.toBits());
            self.leaveLogScope(previous_scope);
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
        self.syncBehaviorInstances();
        for (self.instances.items) |instance| {
            if (instance.definition_index >= self.definitions.items.len) continue;
            const definition = &self.definitions.items[instance.definition_index];
            const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
            _ = luau.frame(instance.context, dt);
            _ = luau.update(instance.context, instance.entity.toBits(), dt);
            self.leaveLogScope(previous_scope);
        }
        for (self.behavior_instances.items) |*instance| {
            const binding = self.bindingForBehavior(instance.entity, instance.behavior_name);
            const owner = self.behaviorOwnerIndex(instance.behavior_name) orelse continue;
            if (owner != instance.definition_index) continue;
            const definition = &self.definitions.items[owner];
            const owned = definition.declaration orelse continue;
            const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
            _ = luau.frame(instance.context, dt);
            self.leaveLogScope(previous_scope);
            _ = self.invokeBehaviorHook(instance.context, instance.entity, 1, dt, binding, &owned.decl, definition.name);
        }
        for (self.instances.items) |instance| {
            if (instance.definition_index >= self.definitions.items.len) continue;
            const definition = &self.definitions.items[instance.definition_index];
            const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
            _ = luau.advance(instance.context, dt);
            self.leaveLogScope(previous_scope);
        }
        for (self.behavior_instances.items) |instance| {
            if (instance.definition_index >= self.definitions.items.len) continue;
            const definition = &self.definitions.items[instance.definition_index];
            const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
            _ = luau.advance(instance.context, dt);
            self.leaveLogScope(previous_scope);
        }
        self.flushEvents(world);
        self.applyCommands(world);
        self.stepGameplay2D(dt);
        self.processRoomRequest(world);
        if (world.resourceMut(ScriptInput) catch null) |input| {
            input.use_pulse = false;
            input.interact_pulse = false;
        }
        self.action_keys_pressed = 0;
        self.action_keys_released = 0;
    }

    pub fn keyEvent(self: *ScriptRuntime, code: u32, down: bool) void {
        const world = self.world orelse return;
        const input = (world.resourceMut(ScriptInput) catch return) orelse return;
        switch (code) {
            'W', 'w' => input.forward = down,
            'S', 's' => input.back = down,
            'A', 'a' => input.left = down,
            'D', 'd' => input.right = down,
            'Q', 'q', 'K', 'k' => {
                if (code == 'Q' or code == 'q') input.turn_left = down;
                if (down) input.item_pulse = true;
            },
            'E', 'e' => {
                input.turn_right = down;
                input.interact_held = down;
                if (down) input.interact_pulse = true;
            },
            'F', 'f', 'J', 'j' => input.use_held = down,
            'P', 'p' => if (down) {
                input.pause_pulse = true;
            },
            '1'...'3' => if (down) {
                input.slot_select_pulse = @intCast(code - '0');
            },
            9 => if (down) {
                input.slot_next_pulse = true;
            },
            else => {},
        }
    }

    pub fn pulseUse(self: *ScriptRuntime) void {
        const world = self.world orelse return;
        if (world.resourceMut(ScriptInput) catch null) |input| input.use_pulse = true;
    }

    pub fn requestJump(self: *ScriptRuntime) void {
        const world = self.world orelse return;
        if (world.resourceMut(ScriptInput) catch null) |input| input.jump_pulse = true;
    }

    pub fn takeJump(self: *ScriptRuntime) bool {
        const world = self.world orelse return false;
        const input = (world.resourceMut(ScriptInput) catch return false) orelse return false;
        const requested = input.jump_pulse;
        input.jump_pulse = false;
        return requested;
    }

    pub fn setMoveInput(self: *ScriptRuntime, x: f64, y: f64) void {
        const world = self.world orelse return;
        if (world.resourceMut(ScriptInput) catch null) |input| {
            input.script_move_x = if (std.math.isFinite(x)) @floatCast(std.math.clamp(x, -1.0, 1.0)) else 0;
            input.script_move_y = if (std.math.isFinite(y)) @floatCast(std.math.clamp(y, -1.0, 1.0)) else 0;
        }
    }

    pub fn clearInput(self: *ScriptRuntime) void {
        self.action_keys_down = 0;
        self.action_keys_pressed = 0;
        self.action_keys_released = 0;
        const world = self.world orelse return;
        if (world.resourceMut(ScriptInput) catch null) |input| input.* = .{};
    }

    fn flushEvents(self: *ScriptRuntime, world: *World) void {
        var remaining = if (world.resource(script_events.Queue)) |queue| queue.count else 0;
        while (remaining > 0) : (remaining -= 1) {
            const event = if (world.resourceMut(script_events.Queue) catch null) |queue| queue.pop() else break;
            const current = event orelse break;
            for (self.instances.items) |instance| {
                if (instance.definition_index >= self.definitions.items.len) continue;
                const definition = &self.definitions.items[instance.definition_index];
                const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
                _ = luau.dispatchEvent(
                    instance.context,
                    current.nameSlice(),
                    @backingInt(current.kind),
                    current.number,
                    current.boolean,
                    current.textSlice(),
                );
                self.leaveLogScope(previous_scope);
            }
            for (self.behavior_instances.items) |instance| {
                if (instance.definition_index >= self.definitions.items.len) continue;
                const definition = &self.definitions.items[instance.definition_index];
                const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
                _ = luau.dispatchEvent(
                    instance.context,
                    current.nameSlice(),
                    @backingInt(current.kind),
                    current.number,
                    current.boolean,
                    current.textSlice(),
                );
                self.leaveLogScope(previous_scope);
            }
        }
    }

    /// Validate and hot-reload a script definition. Invalid source or declarations are
    /// rejected while keeping the previous active source/VM and last working declaration.
    pub fn reloadScript(self: *ScriptRuntime, name: []const u8, source: []const u8) bool {
        const definition_index = self.definitionIndex(name) orelse return false;
        const definition = &self.definitions.items[definition_index];
        const probe = self.probeSource(definition.name, source, definition_index) catch return false;
        var new_declaration: ?*OwnedDeclaration = null;
        switch (probe) {
            .failed => |message| {
                self.setDiagnostic(definition, message);
                self.allocator.free(message);
                return false;
            },
            .ok => |maybe_declaration| new_declaration = maybe_declaration,
        }
        const new_source = self.allocator.dupe(u8, source) catch {
            if (new_declaration) |declaration| declaration.destroy(self.allocator);
            return false;
        };
        const old_source = definition.source;
        const old_declaration = definition.declaration;
        const old_valid = definition.valid;
        definition.source = new_source;
        definition.declaration = new_declaration;
        definition.valid = true;
        self.clearDiagnostic(definition);

        var failed = false;
        var failure_buffer: [512]u8 = @splat(0);
        var failure_len: usize = 0;
        const recordFailure = struct {
            fn record(buffer: *[512]u8, length: *usize, message: []const u8) void {
                if (message.len == 0) return;
                const count = @min(message.len, buffer.len);
                @memcpy(buffer[0..count], message[0..count]);
                length.* = count;
            }
        }.record;

        for (self.instances.items) |instance| {
            if (instance.definition_index != definition_index) continue;
            var error_buffer: [512]u8 = @splat(0);
            const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
            const result = luau.reload(
                instance.context,
                definition.name,
                definition.source,
                instance.entity.toBits(),
                &error_buffer,
            );
            if (result < 0) {
                failed = true;
                recordFailure(&failure_buffer, &failure_len, std.mem.sliceTo(&error_buffer, 0));
            } else if (result == 0) {
                _ = luau.start(instance.context, instance.entity.toBits());
            }
            self.leaveLogScope(previous_scope);
        }
        for (self.behavior_instances.items) |instance| {
            if (instance.definition_index != definition_index) continue;
            var error_buffer: [512]u8 = @splat(0);
            const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
            const result = luau.reload(
                instance.context,
                definition.name,
                definition.source,
                instance.entity.toBits(),
                &error_buffer,
            );
            if (result < 0) {
                failed = true;
                recordFailure(&failure_buffer, &failure_len, std.mem.sliceTo(&error_buffer, 0));
            }
            self.leaveLogScope(previous_scope);
        }
        if (!failed) {
            for (self.behavior_instances.items) |*instance| {
                if (instance.definition_index != definition_index) continue;
                const owned = definition.declaration orelse continue;
                const binding = self.bindingForBehavior(instance.entity, instance.behavior_name);
                _ = self.invokeBehaviorHook(instance.context, instance.entity, 0, 0, binding, &owned.decl, definition.name);
                instance.started = true;
            }
        }
        if (failed) {
            definition.source = old_source;
            definition.declaration = old_declaration;
            definition.valid = old_valid;
            if (new_declaration) |declaration| declaration.destroy(self.allocator);
            self.allocator.free(new_source);
            // Restore every live VM that may have accepted the rejected source.
            var rollback_error: [512]u8 = @splat(0);
            for (self.instances.items) |instance| {
                if (instance.definition_index != definition_index) continue;
                const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
                const result = luau.reload(
                    instance.context,
                    definition.name,
                    definition.source,
                    instance.entity.toBits(),
                    &rollback_error,
                );
                if (result == 0) _ = luau.start(instance.context, instance.entity.toBits());
                self.leaveLogScope(previous_scope);
            }
            for (self.behavior_instances.items) |*instance| {
                if (instance.definition_index != definition_index) continue;
                const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
                const reload_result = luau.reload(
                    instance.context,
                    definition.name,
                    definition.source,
                    instance.entity.toBits(),
                    &rollback_error,
                );
                if (reload_result >= 0) {
                    if (old_declaration) |owned| {
                        const binding = self.bindingForBehavior(instance.entity, instance.behavior_name);
                        _ = self.invokeBehaviorHook(instance.context, instance.entity, 0, 0, binding, &owned.decl, definition.name);
                    }
                }
                self.leaveLogScope(previous_scope);
            }
            self.setDiagnostic(definition, if (failure_len != 0) failure_buffer[0..failure_len] else "reload failed");
            return false;
        }
        self.allocator.free(old_source);
        if (old_declaration) |declaration| declaration.destroy(self.allocator);
        if (self.world) |world| self.applyCommands(world);
        self.syncBehaviorInstances();
        return true;
    }

    pub fn reloadExistingInstances(self: *ScriptRuntime) void {
        for (self.instances.items) |instance| {
            if (instance.definition_index >= self.definitions.items.len) continue;
            const definition = &self.definitions.items[instance.definition_index];
            if (!definition.valid) continue;
            var error_buffer: [512]u8 = @splat(0);
            const previous_scope = self.enterLogScope(definition.name, instance.entity.toBits());
            const result = luau.reload(
                instance.context,
                definition.name,
                definition.source,
                instance.entity.toBits(),
                &error_buffer,
            );
            if (result == 0) _ = luau.start(instance.context, instance.entity.toBits());
            self.leaveLogScope(previous_scope);
        }
    }

    pub fn inputAxis(self: *ScriptRuntime, axis: i32) f64 {
        const world = self.world orelse return 0;
        const input = (world.resourceMut(ScriptInput) catch return 0) orelse return 0;
        return switch (axis) {
            0 => std.math.clamp(@as(f64, @floatFromInt(@intFromBool(input.right))) - @as(f64, @floatFromInt(@intFromBool(input.left))) + input.script_move_x, -1.0, 1.0),
            1 => std.math.clamp(@as(f64, @floatFromInt(@intFromBool(input.forward))) - @as(f64, @floatFromInt(@intFromBool(input.back))) + input.script_move_y, -1.0, 1.0),
            2 => @as(f64, @floatFromInt(@intFromBool(input.turn_right))) - @as(f64, @floatFromInt(@intFromBool(input.turn_left))),
            3 => 0,
            4 => if (input.use_held or input.use_pulse) 1 else 0,
            5 => blk: {
                const selected = input.slot_select_pulse;
                input.slot_select_pulse = 0;
                break :blk @floatFromInt(selected);
            },
            6 => blk: {
                const next = input.slot_next_pulse;
                input.slot_next_pulse = false;
                break :blk if (next) 1 else 0;
            },
            7 => if (input.interact_held or input.interact_pulse) 1 else 0,
            8 => blk: {
                const item = input.item_pulse;
                input.item_pulse = false;
                break :blk if (item) 1 else 0;
            },
            9 => blk: {
                const pause = input.pause_pulse;
                input.pause_pulse = false;
                break :blk if (pause) 1 else 0;
            },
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
                .set_text => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    const field_meta = (world.findFieldMeta(op.component, op.field) catch continue) orelse continue;
                    if (field_meta.kind != .bytes or field_meta.size > op.bytes.len) continue;
                    world.setField(entity, op.component, op.field, .{ .bytes = op.bytes[0..field_meta.size] }) catch {};
                },
                .play_animation => |op| {
                    const entity = Entity.fromBits(op.entity);
                    if (!world.isAlive(entity)) continue;
                    const component_id = world.componentIdByName("animation.Animator") orelse continue;
                    if ((world.getMutWithId(entity, component_id, animation_mod.Animator) catch null) == null) {
                        var fresh = animation_mod.Animator{};
                        world.setWithId(entity, component_id, &fresh) catch continue;
                    }
                    if (world.getMutWithId(entity, component_id, animation_mod.Animator) catch null) |animator| {
                        animator.* = .{};
                        const length = @min(@as(usize, op.clip_len), animation_mod.clip_capacity);
                        animator.setClip(op.clip[0..length]);
                        animator.time = 0;
                        animator.speed = 1;
                        animator.playing = 1;
                        animator.loop = if (op.loop != 0) 1 else 0;
                    }
                },
                .set_parent => |op| {
                    const child = Entity.fromBits(op.child);
                    const parent = Entity.fromBits(op.parent);
                    if (!world.isAlive(child) or !world.isAlive(parent)) continue;
                    world.setParent(child, parent) catch {};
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

    pub fn getText(self: *ScriptRuntime, bits: f64, component_name: []const u8, field_name: []const u8, out: [*]u8, capacity: c_int) c_int {
        const world = self.world orelse return -1;
        const entity = self.entityFromScript(bits) orelse return -1;
        const component_id = world.componentIdByName(component_name) orelse return -1;
        const field_meta = (world.findFieldMeta(component_id, field_name) catch return -1) orelse return -1;
        if (field_meta.kind != .bytes or capacity <= 0) return -1;
        const value = (world.getField(entity, component_id, field_name) catch return -1) orelse return -1;
        const bytes = switch (value) {
            .bytes => |data| data,
            else => return -1,
        };
        const text = std.mem.sliceTo(bytes, 0);
        const length = @min(text.len, @as(usize, @intCast(capacity)));
        if (length > 0) {
            @memcpy(out[0..length], text[0..length]);
        }
        return @intCast(length);
    }

    pub fn setText(self: *ScriptRuntime, bits: f64, component_name: []const u8, field_name: []const u8, text: []const u8) bool {
        const world = self.world orelse return false;
        const entity = self.entityForCommand(bits) orelse return false;
        const component_id = world.componentIdByName(component_name) orelse return false;
        if (world.isAlive(entity) and !world.hasId(entity, component_id)) return false;
        const field_meta = (world.findFieldMeta(component_id, field_name) catch return false) orelse return false;
        if (field_meta.kind != .bytes or field_meta.size == 0 or field_meta.size > script_text_capacity) return false;
        if (text.len >= field_meta.size) return false;
        var stored: [script_text_capacity]u8 = @splat(0);
        @memcpy(stored[0..text.len], text);
        return self.queueCommand(.{ .set_text = .{
            .entity = entity.toBits(),
            .component = component_id,
            .field = field_meta.name,
            .bytes = stored,
        } });
    }

    /// Reparent one script-visible entity under another through the command queue. This is
    /// how scripts build runtime UI trees for `ui.Root3D` and attach them to moving objects.
    pub fn setParent(self: *ScriptRuntime, child_bits: f64, parent_bits: f64) bool {
        const child = self.entityForCommand(child_bits) orelse return false;
        const parent = self.entityForCommand(parent_bits) orelse return false;
        if (child.eql(parent)) return false;
        return self.queueCommand(.{ .set_parent = .{ .child = child.toBits(), .parent = parent.toBits() } });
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
        if (!queue.push(event)) return false;
        if (self.record_events) self.recordEventLog(event);
        return true;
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

fn copyBehaviorBinding(allocator: Allocator, source: scene_runtime.BehaviorBinding) !BehaviorBinding {
    const name = try allocator.dupe(u8, source.name);
    var binding = BehaviorBinding{ .entity = source.entity, .name = name };
    errdefer binding.deinit(allocator);
    if (source.params.len != 0) {
        binding.params = try allocator.alloc(OwnedBehaviorParam, source.params.len);
        @memset(binding.params, .{ .name = &.{}, .value = .{ .f64 = 0 } });
        var allocated: usize = 0;
        errdefer for (binding.params[0..allocated]) |param| {
            allocator.free(param.name);
            freeValue(allocator, param.value);
        };
        for (source.params, 0..) |param, index| {
            const param_name = try allocator.dupe(u8, param.name);
            errdefer allocator.free(param_name);
            const param_value = try dupeValue(allocator, param.value);
            binding.params[index] = .{ .name = param_name, .value = param_value };
            allocated += 1;
        }
    }
    if (source.data.len != 0) {
        binding.data = try allocator.alloc(OwnedBehaviorParam, source.data.len);
        @memset(binding.data, .{ .name = &.{}, .value = .{ .f64 = 0 } });
        var allocated: usize = 0;
        errdefer for (binding.data[0..allocated]) |entry| {
            allocator.free(entry.name);
            freeValue(allocator, entry.value);
        };
        for (source.data, 0..) |entry, index| {
            const entry_name = try allocator.dupe(u8, entry.name);
            errdefer allocator.free(entry_name);
            const entry_value = try dupeValue(allocator, entry.value);
            binding.data[index] = .{ .name = entry_name, .value = entry_value };
            allocated += 1;
        }
    }
    return binding;
}

fn cbAddBehaviors(userdata: ?*anyopaque, _: *World, bindings: []const scene_runtime.BehaviorBinding) anyerror!void {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return));
    const allocator = self.allocator;
    for (bindings) |source| {
        var exists = false;
        for (self.behavior_bindings.items) |existing| {
            if (existing.entity.eql(source.entity) and std.mem.eql(u8, existing.name, source.name)) {
                exists = true;
                break;
            }
        }
        if (exists) continue;
        var binding = try copyBehaviorBinding(allocator, source);
        errdefer binding.deinit(allocator);
        try self.behavior_bindings.append(allocator, binding);
    }
}

fn cbSyncBehaviors(userdata: ?*anyopaque, _: *World, bindings: []const scene_runtime.BehaviorBinding) anyerror!void {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return));
    const allocator = self.allocator;
    for (self.behavior_bindings.items) |*binding| binding.deinit(allocator);
    self.behavior_bindings.clearRetainingCapacity();
    for (bindings) |source| {
        var binding = try copyBehaviorBinding(allocator, source);
        errdefer binding.deinit(allocator);
        try self.behavior_bindings.append(allocator, binding);
    }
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

fn cbRaycast3D(
    userdata: ?*anyopaque,
    ox: f64,
    oy: f64,
    oz: f64,
    dx: f64,
    dy: f64,
    dz: f64,
    max_distance: f64,
    layer_mask: c_uint,
    out_values: [*]f64,
    max_values: c_int,
) callconv(.c) f64 {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    if (max_values < 8) return 0;
    const hit = self.raycast3D(
        .{ @floatCast(ox), @floatCast(oy), @floatCast(oz) },
        .{ @floatCast(dx), @floatCast(dy), @floatCast(dz) },
        @floatCast(max_distance),
        @intCast(layer_mask),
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

fn cbOverlapSphere3D(
    userdata: ?*anyopaque,
    x: f64,
    y: f64,
    z: f64,
    radius: f64,
    layer_mask: c_uint,
    out_entities: [*]f64,
    max_count: c_int,
) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.overlapSphere3D(
        .{ @floatCast(x), @floatCast(y), @floatCast(z) },
        @floatCast(radius),
        @intCast(layer_mask),
        out_entities,
        max_count,
    );
}

fn cbMoveAndSlide3D(
    userdata: ?*anyopaque,
    entity: f64,
    dx: f64,
    dy: f64,
    dz: f64,
    out_values: [*]f64,
    max_values: c_int,
) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.moveAndSlide3D(entity, @floatCast(dx), @floatCast(dy), @floatCast(dz), out_values, max_values);
}

fn cbSetMoveInput(userdata: ?*anyopaque, x: f64, y: f64) callconv(.c) void {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return));
    self.setMoveInput(x, y);
}

fn cbRequestJump(userdata: ?*anyopaque) callconv(.c) void {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return));
    self.requestJump();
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
        .get_text = cbGetText,
        .set_text = cbSetText,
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
        .raycast3d = cbRaycast3D,
        .overlap_sphere3d = cbOverlapSphere3D,
        .move_and_slide3d = cbMoveAndSlide3D,
        .set_move_input = cbSetMoveInput,
        .request_jump = cbRequestJump,
        .set_parent = cbSetParent,
        .enter_room = cbEnterRoom,
        .storage_write = cbStorageWrite,
        .storage_read = cbStorageRead,
        .storage_clear = cbStorageClear,
        .audio_play = cbAudioPlay,
        .audio_stop = cbAudioStop,
        .audio_volume = cbAudioVolume,
        .tilemap_info = cbTilemapInfo,
        .tilemap_tileset = cbTilemapTileset,
        .tilemap_layer_name = cbTilemapLayerName,
        .tilemap_layer_tiles = cbTilemapLayerTiles,
        .tilemap_collision = cbTilemapCollision,
        .spawn_prefab = cbSpawnPrefab,
        .texture_id = cbTextureId,
        .action = cbAction,
        .play_animation = cbPlayAnimation,
    };
}

fn cbSpawnPrefab(userdata: ?*anyopaque, name: [*:0]const u8, x: f64, y: f64, z: f64) callconv(.c) f64 {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.spawnPrefab(std.mem.sliceTo(name, 0), x, y, z);
}

fn cbTextureId(userdata: ?*anyopaque, name: [*:0]const u8) callconv(.c) c_uint {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intCast(self.textureId(std.mem.sliceTo(name, 0)));
}

fn cbAction(userdata: ?*anyopaque, name: [*:0]const u8, mode: c_int) callconv(.c) f64 {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return self.actionState(std.mem.sliceTo(name, 0), mode);
}

fn cbPlayAnimation(userdata: ?*anyopaque, entity: f64, clip: [*:0]const u8, loop: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.playAnimation(entity, std.mem.sliceTo(clip, 0), loop));
}

fn cbGameplayTilemapGrid(userdata: ?*anyopaque, map: []const u8, out: *gameplay2d.TilemapGrid) bool {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return false));
    return self.gameplayTilemapGrid(map, out);
}

fn cbGameplayEvent(userdata: ?*anyopaque, name: []const u8, kind: c_int, number: f64, boolean: bool, text: []const u8) void {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return));
    _ = self.emitEvent(name, kind, number, boolean, text);
}

fn cbGameplayEnterRoom(userdata: ?*anyopaque, room: []const u8, entry: []const u8) bool {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return false));
    return self.enterRoom(room, entry);
}

fn cbTilemapInfo(userdata: ?*anyopaque, map: [*:0]const u8, width: *u32, height: *u32, layer_count: *u32) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    const host = self.tilemap_host;
    const callback = host.info orelse return 0;
    var w: u32 = 0;
    var h: u32 = 0;
    var layers: u32 = 0;
    if (!callback(host.userdata, std.mem.sliceTo(map, 0), &w, &h, &layers)) return 0;
    width.* = w;
    height.* = h;
    layer_count.* = layers;
    return 1;
}

fn cbTilemapTileset(userdata: ?*anyopaque, map: [*:0]const u8, out: ?[*]u8, capacity: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return -1));
    const host = self.tilemap_host;
    const callback = host.tileset orelse return -1;
    const map_slice = std.mem.sliceTo(map, 0);
    if (capacity <= 0 or out == null) {
        const needed = callback(host.userdata, map_slice, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const cap: usize = @intCast(capacity);
    const copied = callback(host.userdata, map_slice, out.?[0..cap]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

fn cbTilemapLayerName(userdata: ?*anyopaque, map: [*:0]const u8, layer_index: c_int, out: ?[*]u8, capacity: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return -1));
    if (layer_index < 0) return -1;
    const host = self.tilemap_host;
    const callback = host.layer_name orelse return -1;
    const map_slice = std.mem.sliceTo(map, 0);
    const index: u32 = @intCast(layer_index);
    if (capacity <= 0 or out == null) {
        const needed = callback(host.userdata, map_slice, index, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const cap: usize = @intCast(capacity);
    const copied = callback(host.userdata, map_slice, index, out.?[0..cap]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

fn cbTilemapLayerTiles(userdata: ?*anyopaque, map: [*:0]const u8, layer_index: c_int, out: ?[*]u32, capacity: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return -1));
    if (layer_index < 0) return -1;
    const host = self.tilemap_host;
    const callback = host.layer_tiles orelse return -1;
    const map_slice = std.mem.sliceTo(map, 0);
    const index: u32 = @intCast(layer_index);
    if (capacity <= 0 or out == null) {
        const needed = callback(host.userdata, map_slice, index, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const cap: usize = @intCast(capacity);
    const copied = callback(host.userdata, map_slice, index, out.?[0..cap]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

fn cbTilemapCollision(userdata: ?*anyopaque, map: [*:0]const u8, out: ?[*]u8, capacity: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return -1));
    const host = self.tilemap_host;
    const callback = host.collision orelse return -1;
    const map_slice = std.mem.sliceTo(map, 0);
    if (capacity <= 0 or out == null) {
        const needed = callback(host.userdata, map_slice, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const cap: usize = @intCast(capacity);
    const copied = callback(host.userdata, map_slice, out.?[0..cap]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

fn cbAudioPlay(userdata: ?*anyopaque, asset: [*:0]const u8, channel: [*:0]const u8, volume: f64, loop: c_int, fade: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    const vol: f32 = if (std.math.isFinite(volume)) @floatCast(volume) else 0.5;
    const fade_seconds: f32 = if (std.math.isFinite(fade) and fade > 0) @floatCast(fade) else 0.0;
    return @intFromBool(self.audioPlay(std.mem.sliceTo(asset, 0), std.mem.sliceTo(channel, 0), vol, loop != 0, fade_seconds));
}

fn cbAudioStop(userdata: ?*anyopaque, channel: [*:0]const u8, fade: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    const fade_seconds: f32 = if (std.math.isFinite(fade) and fade > 0) @floatCast(fade) else 0.0;
    return @intFromBool(self.audioStop(std.mem.sliceTo(channel, 0), fade_seconds));
}

fn cbAudioVolume(userdata: ?*anyopaque, channel: [*:0]const u8, volume: f64, fade: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    const vol: f32 = if (std.math.isFinite(volume)) @floatCast(volume) else 0.5;
    const fade_seconds: f32 = if (std.math.isFinite(fade) and fade > 0) @floatCast(fade) else 0.0;
    return @intFromBool(self.audioVolume(std.mem.sliceTo(channel, 0), vol, fade_seconds));
}

fn cbEnterRoom(userdata: ?*anyopaque, room: [*:0]const u8, entry: [*:0]const u8) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.enterRoom(std.mem.sliceTo(room, 0), std.mem.sliceTo(entry, 0)));
}

fn cbStorageWrite(userdata: ?*anyopaque, key: [*:0]const u8, data: [*:0]const u8) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    const host = self.storage_host;
    const callback = host.write orelse return 0;
    return @intFromBool(callback(host.userdata, std.mem.sliceTo(key, 0), std.mem.sliceTo(data, 0)));
}

fn cbStorageRead(userdata: ?*anyopaque, key: [*:0]const u8, out: ?[*]u8, capacity: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return -1));
    const host = self.storage_host;
    const callback = host.read orelse return -1;
    const key_slice = std.mem.sliceTo(key, 0);
    if (capacity <= 0 or out == null) {
        const needed = callback(host.userdata, key_slice, &.{});
        if (needed < 0 or needed > std.math.maxInt(c_int)) return -1;
        return @intCast(needed);
    }
    const cap: usize = @intCast(capacity);
    const copied = callback(host.userdata, key_slice, out.?[0..cap]);
    if (copied < 0 or copied > capacity) return -1;
    return @intCast(copied);
}

fn cbStorageClear(userdata: ?*anyopaque, key: [*:0]const u8) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    const host = self.storage_host;
    const callback = host.clear orelse return 0;
    return @intFromBool(callback(host.userdata, std.mem.sliceTo(key, 0)));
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

fn cbSetParent(userdata: ?*anyopaque, child: f64, parent: f64) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    return @intFromBool(self.setParent(child, parent));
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

fn cbGetText(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, out: [*]u8, capacity: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return -1));
    return self.getText(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), out, capacity);
}

fn cbSetText(userdata: ?*anyopaque, entity: f64, component: [*:0]const u8, field: [*:0]const u8, text: [*]const u8, length: c_int) callconv(.c) c_int {
    const self: *ScriptRuntime = @ptrCast(@alignCast(userdata orelse return 0));
    if (length < 0) return 0;
    return @intFromBool(self.setText(entity, std.mem.sliceTo(component, 0), std.mem.sliceTo(field, 0), text[0..@intCast(length)]));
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
