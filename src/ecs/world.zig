//! Dynamic, schema-backed ECS storage.
//!
//! Storage is a sparse set per component, addressed by runtime component IDs. This is the
//! first implementation rather than a permanent archetype commitment: the typed API, change
//! ticks, and commands are the contract. Components are plain data and are copied into
//! column storage; they never own allocations.
//!
//! Mutation model:
//! - `set` records an add/change at the world's current tick.
//! - `get` returns an immutable pointer.
//! - `getMut` marks the component changed before returning a mutable pointer.
//! - Structural changes invalidate live queries, so systems collect them as deferred commands
//!   instead of spawning/despawning while iterating.

const std = @import("std");
const Entity = @import("entity.zig").Entity;
const component = @import("component.zig");
const resource = @import("resource.zig");
const hierarchy_mod = @import("hierarchy.zig");
const Hierarchy = hierarchy_mod.Hierarchy;
const ComponentId = component.ComponentId;
const ComponentMeta = component.ComponentMeta;
const FieldMeta = component.FieldMeta;
const Value = component.Value;
const ResourceId = resource.ResourceId;
const Resources = resource.Resources;
const isPlainData = component.isPlainData;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

/// Column storage uses 16-byte words, so registered components may have alignment up to 16.
/// Every ordinary engine value (vectors, matrices, colours, handles, IDs) fits that limit.
pub const max_component_alignment = 16;

pub const Error = error{
    OutOfMemory,
    EntityDead,
    EntityNotReserved,
    ComponentNotRegistered,
    ComponentNotPresent,
    FieldNotFound,
    FieldTypeMismatch,
    HierarchyCycle,
    WorldNotEmpty,
    ComponentNameInUse,
    TypeAlreadyRegistered,
    UnsupportedComponent,
    TooManyEntities,
    InvalidQuery,
    ResourceNotRegistered,
    ResourceNameInUse,
    ResourceTypeAlreadyRegistered,
    UnsupportedResource,
};

const EntitySlot = struct {
    generation: u32 = 1,
    alive: bool = false,
    /// Reserved by a command buffer: the handle is valid for queued commands but the entity
    /// is not visible to queries until the spawn command is applied.
    reserved: bool = false,
};

/// A single component's sparse-set storage. `sparse[entity]` is a one-based index into
/// `dense`, or zero when the entity does not have the component.
pub const Column = struct {
    component: ComponentId,
    size: usize,
    alignment: usize,
    word_count: usize,
    data: []u128 = &.{},
    dense: ArrayList(u32) = .empty,
    sparse: ArrayList(u32) = .empty,
    changed_at: ArrayList(u64) = .empty,
    added_at: ArrayList(u64) = .empty,

    pub fn len(self: *const Column) usize {
        return self.dense.items.len;
    }

    pub fn entityAt(self: *const Column, dense_index: usize) Entity {
        return .{ .index = self.dense.items[dense_index], .generation = 0 };
    }

    pub fn entityIndexAt(self: *const Column, dense_index: usize) u32 {
        return self.dense.items[dense_index];
    }

    pub fn denseIndexOf(self: *const Column, entity_index: u32) ?usize {
        if (entity_index >= self.sparse.items.len) return null;
        const stored = self.sparse.items[entity_index];
        if (stored == 0) return null;
        return stored - 1;
    }

    pub fn changedAt(self: *const Column, dense_index: usize) u64 {
        return self.changed_at.items[dense_index];
    }

    pub fn addedAt(self: *const Column, dense_index: usize) u64 {
        return self.added_at.items[dense_index];
    }

    pub fn valuePtrConst(self: *const Column, dense_index: usize) *const anyopaque {
        const words = self.data[dense_index * self.word_count ..];
        return @ptrCast(words.ptr);
    }

    pub fn valuePtr(self: *Column, dense_index: usize) *anyopaque {
        const words = self.data[dense_index * self.word_count ..];
        return @ptrCast(words.ptr);
    }

    fn deinit(self: *Column, allocator: Allocator) void {
        if (self.data.len != 0) allocator.free(self.data);
        self.dense.deinit(allocator);
        self.sparse.deinit(allocator);
        self.changed_at.deinit(allocator);
        self.added_at.deinit(allocator);
        self.* = undefined;
    }

    fn ensureSparseLen(self: *Column, allocator: Allocator, entity_count: usize) Error!void {
        if (self.sparse.items.len >= entity_count) return;
        const old_len = self.sparse.items.len;
        try self.sparse.resize(allocator, entity_count);
        @memset(self.sparse.items[old_len..entity_count], 0);
    }

    fn ensureDataCapacity(self: *Column, allocator: Allocator, records: usize) Error!void {
        const records_capacity = self.data.len / self.word_count;
        if (records_capacity >= records) return;

        var new_capacity: usize = if (records_capacity == 0) 4 else records_capacity;
        while (new_capacity < records) {
            new_capacity = std.math.mul(usize, new_capacity, 2) catch return error.OutOfMemory;
        }
        const new_words = std.math.mul(usize, new_capacity, self.word_count) catch return error.OutOfMemory;
        const new_data = try allocator.alloc(u128, new_words);
        if (self.data.len != 0) {
            @memcpy(new_data[0..self.data.len], self.data);
            allocator.free(self.data);
        }
        self.data = new_data;
    }

    fn put(
        self: *Column,
        allocator: Allocator,
        entity: Entity,
        value: *const anyopaque,
        tick: u64,
    ) Error!void {
        try self.ensureSparseLen(allocator, @as(usize, entity.index) + 1);
        const existing = self.sparse.items[entity.index];

        if (existing != 0) {
            const dense_index: usize = existing - 1;
            self.writeValue(dense_index, value);
            self.changed_at.items[dense_index] = tick;
            return;
        }

        const new_len = self.dense.items.len + 1;
        try self.ensureDataCapacity(allocator, new_len);
        try self.dense.ensureTotalCapacity(allocator, new_len);
        try self.changed_at.ensureTotalCapacity(allocator, new_len);
        try self.added_at.ensureTotalCapacity(allocator, new_len);

        const dense_index = self.dense.items.len;
        self.dense.appendAssumeCapacity(entity.index);
        self.changed_at.appendAssumeCapacity(tick);
        self.added_at.appendAssumeCapacity(tick);
        self.sparse.items[entity.index] = @intCast(dense_index + 1);
        self.writeValue(dense_index, value);
    }

    fn writeValue(self: *Column, dense_index: usize, value: *const anyopaque) void {
        const dst: [*]u8 = @ptrCast(self.data[dense_index * self.word_count ..].ptr);
        const src: [*]const u8 = @ptrCast(value);
        @memcpy(dst[0..self.size], src[0..self.size]);
    }

    fn readValue(self: *const Column, dense_index: usize, dst: *anyopaque) void {
        const src: [*]const u8 = @ptrCast(self.data[dense_index * self.word_count ..].ptr);
        const out: [*]u8 = @ptrCast(dst);
        @memcpy(out[0..self.size], src[0..self.size]);
    }

    fn remove(self: *Column, entity_index: u32, removed_out: ?*anyopaque) bool {
        if (entity_index >= self.sparse.items.len) return false;
        const stored = self.sparse.items[entity_index];
        if (stored == 0) return false;

        const dense_index: usize = stored - 1;
        const last_index = self.dense.items.len - 1;

        if (removed_out) |out| self.readValue(dense_index, out);

        if (dense_index != last_index) {
            const moved_entity = self.dense.items[last_index];
            const src = self.data[last_index * self.word_count ..][0..self.word_count];
            const dst = self.data[dense_index * self.word_count ..][0..self.word_count];
            @memcpy(dst, src);

            self.dense.items[dense_index] = moved_entity;
            self.changed_at.items[dense_index] = self.changed_at.items[last_index];
            self.added_at.items[dense_index] = self.added_at.items[last_index];
            self.sparse.items[moved_entity] = @intCast(dense_index + 1);
        }

        self.sparse.items[entity_index] = 0;
        self.dense.items.len = last_index;
        self.changed_at.items.len = last_index;
        self.added_at.items.len = last_index;
        return true;
    }
};

pub const QueryOptions = struct {
    /// If set, components selected in `changed_mask` must have changed after this tick.
    since_tick: ?u64 = null,
    /// Bit N selects column N of the query's component list. Filtering on any listed
    /// component is intentional: Tiers such as transform propagation can watch only the
    /// inputs they care about.
    changed_mask: u32 = 0,
};

pub const World = struct {
    allocator: Allocator,
    tick: u64 = 1,
    components: ArrayList(ComponentMeta) = .empty,
    columns: ArrayList(Column) = .empty,
    component_by_name: std.StringHashMapUnmanaged(ComponentId) = .empty,
    component_by_type: std.StringHashMapUnmanaged(ComponentId) = .empty,
    entity_slots: ArrayList(EntitySlot) = .empty,
    free_indices: ArrayList(u32) = .empty,
    resources: Resources,
    hierarchy: Hierarchy = .{},

    pub fn init(allocator: Allocator) World {
        return .{
            .allocator = allocator,
            .resources = Resources.init(allocator),
        };
    }

    pub fn deinit(self: *World) void {
        for (self.columns.items) |*col| col.deinit(self.allocator);
        self.columns.deinit(self.allocator);
        self.components.deinit(self.allocator);
        self.component_by_name.deinit(self.allocator);
        self.component_by_type.deinit(self.allocator);
        self.entity_slots.deinit(self.allocator);
        self.free_indices.deinit(self.allocator);
        self.resources.deinit();
        self.hierarchy.deinit(self.allocator);
        self.* = undefined;
    }

    /// Register a plain-data component under a stable serialization name. Re-registering the
    /// same type with the same name returns its existing ID.
    pub fn registerComponent(self: *World, comptime T: type, name: []const u8) Error!ComponentId {
        return self.registerComponentImpl(T, name, false);
    }

    /// Register a derived component that is excluded from snapshots and must be rebuilt from
    /// authoritative state after restore/fork (for example resolved UI layout bounds).
    pub fn registerRuntimeComponent(self: *World, comptime T: type, name: []const u8) Error!ComponentId {
        return self.registerComponentImpl(T, name, true);
    }

    fn registerComponentImpl(self: *World, comptime T: type, name: []const u8, runtime_only: bool) Error!ComponentId {
        comptime if (!isPlainData(T)) {
            @compileError("ECS components must be plain data; use assets, resources, or handles for owned allocations: " ++ @typeName(T));
        };
        if (@sizeOf(T) == 0) return error.UnsupportedComponent;
        if (@alignOf(T) > max_component_alignment) return error.UnsupportedComponent;

        const type_name = @typeName(T);
        if (self.component_by_type.get(type_name)) |existing| {
            const existing_meta = self.components.items[@backingInt(existing)];
            if (std.mem.eql(u8, existing_meta.name, name) and existing_meta.runtime_only == runtime_only) {
                return existing;
            }
            return error.TypeAlreadyRegistered;
        }
        if (self.component_by_name.contains(name)) return error.ComponentNameInUse;
        if (self.components.items.len >= std.math.maxInt(u32)) return error.UnsupportedComponent;

        const id: ComponentId = @fromBackingInt(@intCast(self.components.items.len));
        try self.component_by_type.put(self.allocator, type_name, id);
        errdefer _ = self.component_by_type.remove(type_name);

        var name_inserted = false;
        if (!std.mem.eql(u8, name, type_name)) {
            try self.component_by_name.put(self.allocator, name, id);
            name_inserted = true;
        }
        errdefer if (name_inserted) {
            _ = self.component_by_name.remove(name);
        };

        try self.components.append(self.allocator, .{
            .id = id,
            .name = name,
            .type_name = type_name,
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .fields = component.fieldMetas(T),
            .runtime_only = runtime_only,
        });
        errdefer _ = self.components.pop();

        const word_count = std.math.divCeil(usize, @sizeOf(T), @sizeOf(u128)) catch unreachable;
        try self.columns.append(self.allocator, .{
            .component = id,
            .size = @sizeOf(T),
            .alignment = @alignOf(T),
            .word_count = word_count,
        });
        return id;
    }

    pub fn componentId(self: *const World, comptime T: type) Error!ComponentId {
        return self.component_by_type.get(@typeName(T)) orelse error.ComponentNotRegistered;
    }

    pub fn componentIdByName(self: *const World, name: []const u8) ?ComponentId {
        return self.component_by_name.get(name) orelse self.component_by_type.get(name);
    }

    pub fn componentMeta(self: *const World, id: ComponentId) *const ComponentMeta {
        return &self.components.items[@backingInt(id)];
    }

    pub fn column(self: *const World, id: ComponentId) *const Column {
        return &self.columns.items[@backingInt(id)];
    }

    pub fn columnMut(self: *World, id: ComponentId) *Column {
        return &self.columns.items[@backingInt(id)];
    }

    /// Advance the logical frame/step boundary used by change detection and systems.
    pub fn advanceTick(self: *World) void {
        self.tick +%= 1;
        if (self.tick == 0) self.tick = 1;
    }

    /// Reserve an entity handle without making it visible to queries. Command buffers use
    /// this so a system can target a newly spawned entity in later queued commands. The
    /// reservation must be activated or cancelled exactly once.
    pub fn reserveEntity(self: *World) Error!Entity {
        // Reserve free-list capacity now so cancelling a reservation cannot fail later.
        try self.free_indices.ensureUnusedCapacity(self.allocator, 1);
        if (self.free_indices.pop()) |index| {
            const slot = &self.entity_slots.items[index];
            slot.reserved = true;
            slot.alive = false;
            return .{ .index = index, .generation = slot.generation };
        }
        if (self.entity_slots.items.len >= std.math.maxInt(u32)) return error.TooManyEntities;
        const index: u32 = @intCast(self.entity_slots.items.len);
        try self.entity_slots.append(self.allocator, .{
            .generation = 1,
            .alive = false,
            .reserved = true,
        });
        return .{ .index = index, .generation = 1 };
    }

    /// Make a reserved entity visible to queries and systems.
    pub fn activateReserved(self: *World, entity: Entity) Error!void {
        if (!self.isReserved(entity)) return error.EntityNotReserved;
        const slot = &self.entity_slots.items[entity.index];
        slot.reserved = false;
        slot.alive = true;
    }

    /// Release a reservation that will never become an entity. The handle is invalidated.
    pub fn cancelReserved(self: *World, entity: Entity) Error!void {
        if (!self.isReserved(entity)) return error.EntityNotReserved;
        const slot = &self.entity_slots.items[entity.index];
        slot.reserved = false;
        slot.generation +%= 1;
        if (slot.generation == 0) slot.generation = 1;
        // `reserveEntity` reserved one free-list entry for every live reservation.
        self.free_indices.appendAssumeCapacity(entity.index);
    }

    pub fn spawn(self: *World) Error!Entity {
        const entity = try self.reserveEntity();
        try self.activateReserved(entity);
        return entity;
    }

    pub fn despawn(self: *World, entity: Entity) Error!void {
        if (!self.isAlive(entity)) return error.EntityDead;
        // Allocate before touching state so an OOM cannot leave a half-despawned entity.
        try self.free_indices.ensureUnusedCapacity(self.allocator, 1);
        self.hierarchy.onDespawn(self.allocator, entity);

        for (self.columns.items) |*col| {
            _ = col.remove(entity.index, null);
        }

        const slot = &self.entity_slots.items[entity.index];
        slot.alive = false;
        slot.generation +%= 1;
        if (slot.generation == 0) slot.generation = 1;
        self.free_indices.appendAssumeCapacity(entity.index);
    }

    pub const EntitySlotState = struct {
        generation: u32,
        alive: bool,
        reserved: bool,
    };

    pub fn slotCount(self: *const World) usize {
        return self.entity_slots.items.len;
    }

    pub fn slotState(self: *const World, index: usize) EntitySlotState {
        const slot = self.entity_slots.items[index];
        return .{ .generation = slot.generation, .alive = slot.alive, .reserved = slot.reserved };
    }

    /// Entity handle currently occupying a slot index, including dead/reserved slots.
    pub fn entityAtSlot(self: *const World, index: usize) Entity {
        return .{ .index = @intCast(index), .generation = self.entity_slots.items[index].generation };
    }

    pub fn childIndexAt(self: *const Column, dense_index: usize) u32 {
        return self.dense.items[dense_index];
    }

    /// Replace an empty world's entity-slot allocator state from a snapshot. Only valid before
    /// any entities have been created directly.
    pub fn restoreEntitySlots(self: *World, states: []const EntitySlotState) Error!void {
        if (self.entity_slots.items.len != 0 or self.free_indices.items.len != 0) return error.WorldNotEmpty;
        try self.entity_slots.ensureTotalCapacity(self.allocator, states.len);
        for (states, 0..) |state, index| {
            self.entity_slots.appendAssumeCapacity(.{
                .generation = state.generation,
                .alive = state.alive,
                .reserved = state.reserved,
            });
            if (!state.alive and !state.reserved) self.free_indices.append(self.allocator, @intCast(index)) catch |err| {
                self.entity_slots.items.len = 0;
                self.free_indices.clearRetainingCapacity();
                return err;
            };
        }
    }

    pub fn isAlive(self: *const World, entity: Entity) bool {
        if (entity.index >= self.entity_slots.items.len) return false;
        const slot = self.entity_slots.items[entity.index];
        return slot.alive and slot.generation == entity.generation;
    }

    pub fn isReserved(self: *const World, entity: Entity) bool {
        if (entity.index >= self.entity_slots.items.len) return false;
        const slot = self.entity_slots.items[entity.index];
        return slot.reserved and slot.generation == entity.generation;
    }

    pub fn entityCount(self: *const World) usize {
        var count: usize = 0;
        for (self.entity_slots.items) |slot| {
            if (slot.alive) count += 1;
        }
        return count;
    }

    /// Parent `child` under `parent`. Reparenting detaches from the old parent. Cycles are
    /// rejected, including attaching an entity to itself or to one of its descendants.
    pub fn setParent(self: *World, child: Entity, parent: Entity) Error!void {
        if (!self.isAlive(child) or !self.isAlive(parent)) return error.EntityDead;
        if (child.eql(parent) or self.hierarchy.isInSubtree(parent, child)) {
            return error.HierarchyCycle;
        }
        try self.hierarchy.attach(self.allocator, child, parent);
    }

    pub fn clearParent(self: *World, child: Entity) Error!void {
        if (!self.isAlive(child)) return error.EntityDead;
        self.hierarchy.detach(self.allocator, child);
    }

    pub fn parentOf(self: *const World, child: Entity) ?Entity {
        if (!self.isAlive(child)) return null;
        const parent = self.hierarchy.parentOf(child) orelse return null;
        if (!self.isAlive(parent)) return null;
        return parent;
    }

    /// Borrowed child slice. Do not hold it across hierarchy or entity mutations.
    pub fn childrenOf(self: *const World, parent: Entity) []const Entity {
        if (!self.isAlive(parent)) return &.{};
        return self.hierarchy.childrenOf(parent);
    }

    /// Despawn an entity and every descendant. Children are removed before their parents so
    /// each entity's hierarchy state is valid while it is despawned.
    pub fn despawnRecursive(self: *World, root: Entity) Error!void {
        if (!self.isAlive(root)) return error.EntityDead;
        var order: ArrayList(Entity) = .empty;
        defer order.deinit(self.allocator);

        try order.append(self.allocator, root);
        var cursor: usize = 0;
        while (cursor < order.items.len) : (cursor += 1) {
            for (self.hierarchy.childrenOf(order.items[cursor])) |child| {
                if (self.isAlive(child)) try order.append(self.allocator, child);
            }
        }

        var index = order.items.len;
        while (index > 0) {
            index -= 1;
            const entity = order.items[index];
            if (self.isAlive(entity)) try self.despawn(entity);
        }
    }

    /// Replace or add a component from raw storage. Typed callers normally use `set`.
    pub fn setWithId(
        self: *World,
        entity: Entity,
        id: ComponentId,
        value: *const anyopaque,
    ) Error!void {
        if (@backingInt(id) >= self.columns.items.len) return error.ComponentNotRegistered;
        if (!self.isAlive(entity)) return error.EntityDead;
        try self.columns.items[@backingInt(id)].put(self.allocator, entity, value, self.tick);
    }

    pub fn set(self: *World, entity: Entity, value: anytype) Error!void {
        const T = @TypeOf(value);
        const id = try self.componentId(T);
        try self.setWithId(entity, id, &value);
    }

    pub fn getWithId(self: *const World, entity: Entity, id: ComponentId) ?*const anyopaque {
        if (@backingInt(id) >= self.columns.items.len) return null;
        if (!self.isAlive(entity)) return null;
        const col = &self.columns.items[@backingInt(id)];
        const dense_index = col.denseIndexOf(entity.index) orelse return null;
        return col.valuePtrConst(dense_index);
    }

    pub fn get(self: *const World, entity: Entity, comptime T: type) ?*const T {
        const id = self.componentId(T) catch return null;
        const ptr = self.getWithId(entity, id) orelse return null;
        return @ptrCast(@alignCast(ptr));
    }

    /// Get a mutable component pointer and record a change at the current tick. Use
    /// `get` unless a mutation is intended; reading through this method produces spurious
    /// change notifications.
    pub fn getMut(self: *World, entity: Entity, comptime T: type) Error!?*T {
        const id = try self.componentId(T);
        return self.getMutWithId(entity, id, T);
    }

    pub fn getMutWithId(self: *World, entity: Entity, id: ComponentId, comptime T: type) Error!?*T {
        if (!self.isAlive(entity)) return null;
        const col = &self.columns.items[@backingInt(id)];
        const dense_index = col.denseIndexOf(entity.index) orelse return null;
        col.changed_at.items[dense_index] = self.tick;
        const ptr = col.valuePtr(dense_index);
        return @ptrCast(@alignCast(ptr));
    }

    /// Find a registered field descriptor for a component.
    pub fn findFieldMeta(self: *const World, id: ComponentId, field_name: []const u8) Error!?*const FieldMeta {
        if (@backingInt(id) >= self.components.items.len) return error.ComponentNotRegistered;
        return component.findField(self.components.items[@backingInt(id)].fields, field_name);
    }

    /// Read a reflected component field. Scalar fields are returned by value; composite
    /// fields borrow component storage and remain valid until that component is mutated.
    pub fn getField(
        self: *const World,
        entity: Entity,
        id: ComponentId,
        field_name: []const u8,
    ) Error!?Value {
        if (@backingInt(id) >= self.components.items.len) return error.ComponentNotRegistered;
        const meta = &self.components.items[@backingInt(id)];
        const field = component.findField(meta.fields, field_name) orelse return error.FieldNotFound;
        const pointer = self.getWithId(entity, id) orelse return null;
        return component.readField(pointer, field);
    }

    /// Write a reflected scalar or byte field and mark the component changed. Entity and
    /// component liveness are checked before storage is touched.
    pub fn setField(
        self: *World,
        entity: Entity,
        id: ComponentId,
        field_name: []const u8,
        value: Value,
    ) Error!void {
        if (@backingInt(id) >= self.components.items.len) return error.ComponentNotRegistered;
        if (!self.isAlive(entity)) return error.EntityDead;
        const meta = &self.components.items[@backingInt(id)];
        const field = component.findField(meta.fields, field_name) orelse return error.FieldNotFound;
        const col = &self.columns.items[@backingInt(id)];
        const dense_index = col.denseIndexOf(entity.index) orelse return error.ComponentNotPresent;
        component.writeField(col.valuePtr(dense_index), field, value) catch return error.FieldTypeMismatch;
        col.changed_at.items[dense_index] = self.tick;
    }

    pub fn hasId(self: *const World, entity: Entity, id: ComponentId) bool {
        if (!self.isAlive(entity)) return false;
        return self.columns.items[@backingInt(id)].denseIndexOf(entity.index) != null;
    }

    pub fn has(self: *const World, entity: Entity, comptime T: type) bool {
        const id = self.componentId(T) catch return false;
        return self.hasId(entity, id);
    }

    pub fn remove(self: *World, entity: Entity, comptime T: type) Error!bool {
        const id = try self.componentId(T);
        return self.removeWithId(entity, id);
    }

    pub fn removeWithId(self: *World, entity: Entity, id: ComponentId) Error!bool {
        if (@backingInt(id) >= self.columns.items.len) return error.ComponentNotRegistered;
        if (!self.isAlive(entity)) return false;
        return self.columns.items[@backingInt(id)].remove(entity.index, null);
    }

    pub fn getRemoved(self: *World, entity: Entity, comptime T: type, out: *T) Error!bool {
        const id = try self.componentId(T);
        if (!self.isAlive(entity)) return false;
        return self.columns.items[@backingInt(id)].remove(entity.index, @ptrCast(out));
    }

    pub fn registerResource(self: *World, comptime T: type, name: []const u8) Error!ResourceId {
        return self.resources.register(T, name);
    }

    /// Insert or overwrite a resource, marking it changed at the current world tick.
    pub fn insertResource(self: *World, value: anytype) Error!void {
        return self.resources.insert(value, self.tick);
    }

    pub fn resource(self: *const World, comptime T: type) ?*const T {
        return self.resources.get(T);
    }

    /// Get a mutable resource pointer and mark it changed at the current world tick.
    pub fn resourceMut(self: *World, comptime T: type) Error!?*T {
        return self.resources.getMut(T, self.tick);
    }

    pub fn removeResource(self: *World, comptime T: type) bool {
        return self.resources.remove(T);
    }

    /// Build a read-only query. Selecting the smallest column as the driver keeps sparse
    /// queries proportional to the rarest required component, not the whole entity store.
    pub fn query(
        self: *const World,
        comptime types: anytype,
        options: QueryOptions,
    ) Error!Query(types) {
        const fields = types.len;
        if (fields == 0 or fields > 32) return error.InvalidQuery;
        if (options.since_tick == null and options.changed_mask != 0) return error.InvalidQuery;
        if (fields < 32 and (options.changed_mask >> @intCast(fields)) != 0) return error.InvalidQuery;

        var ids: [fields]ComponentId = undefined;
        var driver: usize = 0;
        var smallest: usize = std.math.maxInt(usize);
        inline for (0..fields) |i| {
            ids[i] = try self.componentId(types[i]);
            const len = self.columns.items[@backingInt(ids[i])].dense.items.len;
            if (len < smallest) {
                smallest = len;
                driver = i;
            }
        }

        return .{
            .world = self,
            .ids = ids,
            .driver = driver,
            .cursor = 0,
            .since_tick = options.since_tick,
            .changed_mask = options.changed_mask,
        };
    }
};

/// Typed read-only query over a compile-time tuple of component types.
///
/// Example:
///   var q = try world.query(.{ Position, Velocity }, .{ .since_tick = last_tick, .changed_mask = 0b10 });
///   while (q.next()) |item| { item.values[1].x += ...; }
///
/// Mutating the world's structure while a query is live is invalid. Collect structural
/// mutations in a command buffer and apply them after iteration.
pub fn Query(comptime types: anytype) type {
    const fields = types.len;
    const pointer_types = comptime blk: {
        var result: [fields]type = undefined;
        for (0..fields) |i| result[i] = *const types[i];
        break :blk result;
    };

    return struct {
        const Self = @This();

        pub const Values = @Tuple(&pointer_types);
        pub const Item = struct {
            entity: Entity,
            values: Values,
        };

        world: *const World,
        ids: [fields]ComponentId,
        driver: usize,
        cursor: usize,
        since_tick: ?u64,
        changed_mask: u32,

        pub fn next(self: *Self) ?Item {
            const driver_column = self.world.column(self.ids[self.driver]);

            while (self.cursor < driver_column.dense.items.len) {
                const dense_index = self.cursor;
                self.cursor += 1;

                const entity_index = driver_column.dense.items[dense_index];
                if (entity_index >= self.world.entity_slots.items.len) continue;
                const slot = self.world.entity_slots.items[entity_index];
                if (!slot.alive) continue;

                var values: Values = undefined;
                var valid = true;

                inline for (0..fields) |i| {
                    const col = self.world.column(self.ids[i]);
                    if (col.denseIndexOf(entity_index)) |component_dense| {
                        const ptr = col.valuePtrConst(component_dense);
                        values[i] = @ptrCast(@alignCast(ptr));

                        if ((self.changed_mask & (@as(u32, 1) << @intCast(i))) != 0) {
                            if (self.since_tick) |since| {
                                if (col.changed_at.items[component_dense] <= since) valid = false;
                            }
                        }
                    } else {
                        valid = false;
                    }
                }

                if (!valid) continue;

                return .{
                    .entity = .{ .index = entity_index, .generation = slot.generation },
                    .values = values,
                };
            }
            return null;
        }
    };
}

const testing = std.testing;

const Position = struct { x: f32, y: f32 };
const Velocity = struct { x: f32, y: f32 };
const Label = struct { value: u32, active: bool };
const Tag = struct {};

test "spawn, set, get, and despawn with generation checks" {
    var world = World.init(testing.allocator);
    defer world.deinit();

    const pos_id = try world.registerComponent(Position, "test.Position");
    _ = try world.registerComponent(Velocity, "test.Velocity");
    try testing.expectEqual(pos_id, try world.registerComponent(Position, "test.Position"));

    const entity = try world.spawn();
    try testing.expect(world.isAlive(entity));
    try world.set(entity, Position{ .x = 1, .y = 2 });

    const pos = world.get(entity, Position).?;
    try testing.expectEqual(@as(f32, 1), pos.x);
    try testing.expectEqual(@as(f32, 2), pos.y);

    try world.despawn(entity);
    try testing.expect(!world.isAlive(entity));
    try testing.expect(world.get(entity, Position) == null);

    const reused = try world.spawn();
    try testing.expectEqual(entity.index, reused.index);
    try testing.expect(reused.generation != entity.generation);
    try testing.expect(!world.isAlive(entity));
    try testing.expect(world.get(reused, Position) == null);
    try testing.expect(world.get(entity, Position) == null);
    try testing.expectError(error.EntityDead, world.set(entity, Position{ .x = 3, .y = 4 }));
}

test "component removal uses swap removal and preserves the moved value" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Label, "test.Label");

    const a = try world.spawn();
    const b = try world.spawn();
    const c = try world.spawn();
    try world.set(a, Label{ .value = 10, .active = true });
    try world.set(b, Label{ .value = 20, .active = false });
    try world.set(c, Label{ .value = 30, .active = true });

    try testing.expect(try world.remove(b, Label));
    try testing.expect(!world.has(b, Label));
    try testing.expect(!try world.remove(b, Label));
    try testing.expectEqual(@as(u32, 10), world.get(a, Label).?.value);
    try testing.expectEqual(@as(u32, 30), world.get(c, Label).?.value);

    var removed: Label = undefined;
    try testing.expect(try world.getRemoved(c, Label, &removed));
    try testing.expectEqual(@as(u32, 30), removed.value);
    try testing.expect(!world.has(c, Label));
    try testing.expectEqual(@as(u32, 1), world.column(world.componentId(Label) catch unreachable).len());
}

test "despawn removes every component and reuses storage" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    _ = try world.registerComponent(Velocity, "test.Velocity");

    const entity = try world.spawn();
    try world.set(entity, Position{ .x = 1, .y = 2 });
    try world.set(entity, Velocity{ .x = 3, .y = 4 });
    try world.despawn(entity);

    try testing.expectEqual(@as(usize, 0), world.column(try world.componentId(Position)).len());
    try testing.expectEqual(@as(usize, 0), world.column(try world.componentId(Velocity)).len());
    try testing.expectEqual(@as(usize, 0), world.entityCount());
}

test "change ticks distinguish newly changed components from unchanged ones" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    _ = try world.registerComponent(Velocity, "test.Velocity");

    const entity = try world.spawn();
    try world.set(entity, Position{ .x = 0, .y = 0 });
    try world.set(entity, Velocity{ .x = 1, .y = 0 });
    const first_tick = world.tick;

    world.advanceTick();
    // Read-only access does not mark anything changed.
    _ = world.get(entity, Position).?;
    // Mutable access marks only the accessed component.
    const velocity = (try world.getMut(entity, Velocity)).?;
    velocity.x = 2;

    var changed = try world.query(.{ Position, Velocity }, .{
        .since_tick = first_tick,
        .changed_mask = 0b10,
    });
    const item = changed.next().?;
    try testing.expect(item.entity.eql(entity));
    try testing.expectEqual(@as(f32, 2), item.values[1].x);
    try testing.expect(changed.next() == null);

    var position_only = try world.query(.{ Position, Velocity }, .{
        .since_tick = first_tick,
        .changed_mask = 0b01,
    });
    try testing.expect(position_only.next() == null);

    // Setting the same value is still a write and legitimately marks a change.
    world.advanceTick();
    try world.set(entity, Position{ .x = 0, .y = 0 });
    var rewritten = try world.query(.{Position}, .{
        .since_tick = world.tick - 1,
        .changed_mask = 0b1,
    });
    try testing.expect(rewritten.next() != null);
}

test "query requires all components and selects the smallest driver" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    _ = try world.registerComponent(Velocity, "test.Velocity");

    const a = try world.spawn();
    const b = try world.spawn();
    const c = try world.spawn();
    try world.set(a, Position{ .x = 1, .y = 1 });
    try world.set(b, Position{ .x = 2, .y = 2 });
    try world.set(a, Velocity{ .x = 9, .y = 9 });
    try world.set(b, Velocity{ .x = 8, .y = 8 });
    try world.set(c, Velocity{ .x = 7, .y = 7 });

    var query = try world.query(.{ Position, Velocity }, .{});
    var seen: usize = 0;
    while (query.next()) |item| {
        seen += 1;
        try testing.expect(item.entity.eql(a) or item.entity.eql(b));
    }
    try testing.expectEqual(@as(usize, 2), seen);
}

test "registration rejects conflicting names and component types with pointers" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    try testing.expectError(error.ComponentNameInUse, world.registerComponent(Velocity, "test.Position"));
    try testing.expectError(error.TypeAlreadyRegistered, world.registerComponent(Position, "test.OtherPosition"));
    try testing.expectError(error.UnsupportedComponent, world.registerComponent(Tag, "test.Tag"));

    const pointer_safe = comptime isPlainData(Position);
    try testing.expect(pointer_safe);
    try testing.expect(!comptime isPlainData([]const u8));
    try testing.expect(!comptime isPlainData(*Position));
    try testing.expect(comptime isPlainData(?u32));
    try testing.expect(comptime isPlainData([3]u16));
}

test "invalid query options are rejected" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    try testing.expectError(error.InvalidQuery, world.query(.{}, .{}));
    try testing.expectError(error.InvalidQuery, world.query(.{Position}, .{ .changed_mask = 1 }));
    try testing.expectError(error.InvalidQuery, world.query(.{Position}, .{ .since_tick = 1, .changed_mask = 2 }));
}

const Stats = struct {
    health: u32,
    ratio: f32,
    alive: bool,
    tag: [4]u8,
};

test "reflected fields expose scalar and composite values and mark changes" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    const stats_id = try world.registerComponent(Stats, "test.Stats");
    const meta = world.componentMeta(stats_id);
    try testing.expectEqual(@as(usize, 4), meta.fields.len);
    try testing.expectEqual(Component.FieldKind.u64, component.findField(meta.fields, "health").?.kind);
    try testing.expectEqual(Component.FieldKind.f32, component.findField(meta.fields, "ratio").?.kind);
    try testing.expectEqual(Component.FieldKind.boolean, component.findField(meta.fields, "alive").?.kind);
    try testing.expectEqual(Component.FieldKind.bytes, component.findField(meta.fields, "tag").?.kind);

    const entity = try world.spawn();
    try world.set(entity, Stats{ .health = 50, .ratio = 0.5, .alive = true, .tag = "hero".* });

    try testing.expectEqual(@as(u64, 50), (try world.getField(entity, stats_id, "health")).?.u64);
    try testing.expectEqual(@as(f32, 0.5), (try world.getField(entity, stats_id, "ratio")).?.f32);
    try testing.expectEqual(true, (try world.getField(entity, stats_id, "alive")).?.boolean);
    try testing.expectEqualStrings("hero", (try world.getField(entity, stats_id, "tag")).?.bytes);

    world.advanceTick();
    const tick_before = world.tick - 1;
    try world.setField(entity, stats_id, "health", .{ .u64 = 75 });
    try testing.expectEqual(@as(u64, 75), (try world.getField(entity, stats_id, "health")).?.u64);
    try testing.expectEqual(@as(u32, 75), world.get(entity, Stats).?.health);
    var changed = try world.query(.{Stats}, .{ .since_tick = tick_before, .changed_mask = 1 });
    try testing.expect(changed.next() != null);

    world.advanceTick();
    try world.setField(entity, stats_id, "tag", .{ .bytes = "boss".*[0..] });
    try testing.expectEqualStrings("boss", (try world.getField(entity, stats_id, "tag")).?.bytes);

    try testing.expectError(error.FieldNotFound, world.getField(entity, stats_id, "missing"));
    try testing.expectError(error.FieldTypeMismatch, world.setField(entity, stats_id, "health", .{ .f32 = 1.0 }));
    try testing.expectError(error.FieldTypeMismatch, world.setField(entity, stats_id, "tag", .{ .bytes = "x" }));
    try testing.expect((try world.getField(entity, stats_id, "health")).?.u64 == 75);
    const empty = try world.spawn();
    try testing.expectError(error.ComponentNotPresent, world.setField(empty, stats_id, "health", .{ .u64 = 1 }));
    try world.despawn(empty);
    try world.despawn(entity);
    try testing.expect((try world.getField(entity, stats_id, "health")) == null);
}

const Component = component;

test "hierarchy reparents, detects cycles, and detaches on despawn" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    const root = try world.spawn();
    const a = try world.spawn();
    const b = try world.spawn();
    const c = try world.spawn();

    try world.setParent(a, root);
    try world.setParent(b, a);
    try testing.expect(world.parentOf(a).?.eql(root));
    try testing.expectEqual(@as(usize, 1), world.childrenOf(root).len);
    try testing.expectEqual(@as(usize, 1), world.childrenOf(a).len);

    try testing.expectError(error.HierarchyCycle, world.setParent(root, b));
    try testing.expectError(error.HierarchyCycle, world.setParent(a, a));
    try world.setParent(c, a);
    try testing.expectEqual(@as(usize, 2), world.childrenOf(a).len);

    // Reparenting removes the old link.
    try world.setParent(c, root);
    try testing.expectEqual(@as(usize, 1), world.childrenOf(a).len);
    try testing.expectEqual(@as(usize, 2), world.childrenOf(root).len);
    try testing.expect(world.parentOf(c).?.eql(root));

    // Despawning a middle node makes its children roots and removes it from its parent.
    try world.despawn(a);
    try testing.expect(world.parentOf(b) == null);
    try testing.expect(world.parentOf(a) == null);
    try testing.expectEqual(@as(usize, 1), world.childrenOf(root).len);

    try world.clearParent(c);
    try testing.expect(world.parentOf(c) == null);
    try testing.expectEqual(@as(usize, 0), world.childrenOf(root).len);
}

test "recursive despawn removes descendants before their parents" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    const root = try world.spawn();
    const child = try world.spawn();
    const grandchild = try world.spawn();
    const other = try world.spawn();
    try world.setParent(child, root);
    try world.setParent(grandchild, child);
    try world.setParent(other, root);

    try world.despawnRecursive(child);
    try testing.expect(world.isAlive(root));
    try testing.expect(world.isAlive(other));
    try testing.expect(!world.isAlive(child));
    try testing.expect(!world.isAlive(grandchild));
    try testing.expectEqual(@as(usize, 1), world.childrenOf(root).len);

    try world.setParent(other, root);
    try world.despawnRecursive(root);
    try testing.expectEqual(@as(usize, 0), world.entityCount());
}

test "component column growth preserves values beyond the initial capacity" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Position, "test.Position");
    var entities: [12]Entity = undefined;
    for (&entities, 0..) |*entity, index| {
        entity.* = try world.spawn();
        try world.set(entity.*, Position{ .x = @floatFromInt(index), .y = @floatFromInt(index * 2) });
    }
    for (entities, 0..) |entity, index| {
        const position = world.get(entity, Position).?;
        try testing.expectEqual(@as(f32, @floatFromInt(index)), position.x);
        try testing.expectEqual(@as(f32, @floatFromInt(index * 2)), position.y);
    }
    // Remove an early element after multiple growths and ensure swap-removal keeps all others.
    try testing.expect(try world.remove(entities[1], Position));
    for (entities, 0..) |entity, index| {
        if (index == 1) {
            try testing.expect(world.get(entity, Position) == null);
        } else {
            try testing.expectEqual(@as(f32, @floatFromInt(index)), world.get(entity, Position).?.x);
        }
    }
}

test "hierarchy preserves sibling order across detach and reattach" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    const root = try world.spawn();
    const a = try world.spawn();
    const b = try world.spawn();
    const c = try world.spawn();
    const d = try world.spawn();
    for ([_]Entity{ a, b, c, d }) |child| try world.setParent(child, root);

    var children = world.childrenOf(root);
    try testing.expectEqual(@as(usize, 4), children.len);
    try testing.expect(children[0].eql(a) and children[1].eql(b) and children[2].eql(c) and children[3].eql(d));

    try world.clearParent(b);
    children = world.childrenOf(root);
    try testing.expectEqual(@as(usize, 3), children.len);
    try testing.expect(children[0].eql(a) and children[1].eql(c) and children[2].eql(d));

    try world.setParent(b, root);
    children = world.childrenOf(root);
    try testing.expectEqual(@as(usize, 4), children.len);
    try testing.expect(children[0].eql(a) and children[1].eql(c) and children[2].eql(d) and children[3].eql(b));

    try world.despawn(c);
    children = world.childrenOf(root);
    try testing.expectEqual(@as(usize, 3), children.len);
    try testing.expect(children[0].eql(a) and children[1].eql(d) and children[2].eql(b));
}
