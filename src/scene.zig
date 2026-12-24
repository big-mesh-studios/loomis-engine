//! Reconciling resolved model scenes into the runtime ECS.
//!
//! Resolved nodes carry persistent IDs derived from instance ID plus semantic path. The
//! reconciler keeps the mapping from those IDs to runtime entities, creates new entities,
//! updates only components whose values actually changed (so ECS change ticks stay useful),
//! and despawns entities that disappeared or became removed.

const std = @import("std");
const Id = @import("core/id.zig").Id;
const Entity = @import("ecs/entity.zig").Entity;
const component_mod = @import("ecs/component.zig");
const ComponentId = component_mod.ComponentId;
const world_mod = @import("ecs/world.zig");
const World = world_mod.World;
const model = @import("model.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

/// Stable authored identity attached to a runtime entity. Includes the owning instance.
pub const NodeIdentity = struct {
    id: Id,
    instance_id: Id,
};

/// Human-readable leaf name attached by the scene bridge. Animation tracks and editor debug
/// helpers use it to address entities by authored/prefab node name.
pub const SceneName = struct {
    bytes: [64]u8 = @splat(0),

    pub fn fromSlice(name: []const u8) SceneName {
        var result: SceneName = .{};
        const length = @min(name.len, result.bytes.len);
        @memcpy(result.bytes[0..length], name[0..length]);
        return result;
    }

    pub fn asSlice(self: *const SceneName) []const u8 {
        return std.mem.sliceTo(&self.bytes, 0);
    }
};

/// Runtime transform data. The model layer uses the same layout for now; conversion to the
/// engine's final math types happens when those types exist.
pub const LocalTransform = struct {
    position: [3]f32,
    rotation_degrees: [3]f32,
    scale: [3]f32,

    pub fn fromModel(transform: model.Transform) LocalTransform {
        return .{
            .position = transform.position,
            .rotation_degrees = transform.rotation_degrees,
            .scale = transform.scale,
        };
    }
};

/// Inline material reference for the first slice. A later asset layer replaces the name with
/// a typed material handle and table.
pub const MaterialName = struct {
    bytes: [32]u8 = @splat(0),

    pub fn fromSlice(name: []const u8) MaterialName {
        var result: MaterialName = .{};
        const length = @min(name.len, result.bytes.len);
        @memcpy(result.bytes[0..length], name[0..length]);
        return result;
    }

    pub fn asSlice(self: *const MaterialName) []const u8 {
        return std.mem.sliceTo(&self.bytes, 0);
    }
};

pub const Parent = struct {
    entity: Entity,
};

pub const ReconcileStats = struct {
    spawned: usize = 0,
    updated: usize = 0,
    unchanged: usize = 0,
    despawned: usize = 0,
};

pub const Reconciler = struct {
    allocator: Allocator,
    world: *World,
    identity_component: ComponentId,
    transform_component: ComponentId,
    material_component: ComponentId,
    parent_component: ComponentId,
    mapping: std.AutoHashMapUnmanaged([16]u8, Entity) = .empty,
    seen: std.AutoHashMapUnmanaged([16]u8, void) = .empty,
    stale: ArrayList([16]u8) = .empty,

    pub fn init(allocator: Allocator, world: *World) !Reconciler {
        return .{
            .allocator = allocator,
            .world = world,
            .identity_component = try world.registerComponent(NodeIdentity, "loomis.scene.NodeIdentity"),
            .transform_component = try world.registerComponent(LocalTransform, "loomis.scene.LocalTransform"),
            .material_component = try world.registerComponent(MaterialName, "loomis.scene.MaterialName"),
            .parent_component = try world.registerComponent(Parent, "loomis.scene.Parent"),
        };
    }

    pub fn deinit(self: *Reconciler) void {
        self.mapping.deinit(self.allocator);
        self.seen.deinit(self.allocator);
        self.stale.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn entityFor(self: *const Reconciler, node_id: Id) ?Entity {
        const entity = self.mapping.get(node_id.bytes) orelse return null;
        if (!self.world.isAlive(entity)) return null;
        return entity;
    }

    /// Reconcile a resolved scene. Nodes are emitted parent-first by expansion.
    pub fn reconcile(self: *Reconciler, scene: *const model.ResolvedScene) !ReconcileStats {
        var stats: ReconcileStats = .{};
        self.seen.clearRetainingCapacity();

        for (scene.nodes) |*node| {
            if (node.removed) {
                if (self.despawnMapped(node.id, &stats)) {}
                continue;
            }

            try self.seen.put(self.allocator, node.id.bytes, {});

            var parent_entity: ?Entity = null;
            if (node.parent) |parent_id| {
                const parent = self.entityFor(parent_id) orelse return error.MissingParentEntity;
                parent_entity = parent;
            }

            var entity: Entity = undefined;
            var created = false;
            if (self.entityFor(node.id)) |existing| {
                entity = existing;
            } else {
                entity = try self.world.spawn();
                created = true;
            }

            var changed = created;
            changed = (try self.writeComponent(
                entity,
                self.identity_component,
                NodeIdentity{ .id = node.id, .instance_id = node.instance_id },
                created,
            )) or changed;
            changed = (try self.writeComponent(
                entity,
                self.transform_component,
                LocalTransform.fromModel(node.local),
                created,
            )) or changed;
            changed = (try self.writeComponent(
                entity,
                self.material_component,
                MaterialName.fromSlice(node.material),
                created,
            )) or changed;

            changed = (try self.writeModelComponents(entity, node, created)) or changed;

            if (parent_entity) |parent| {
                changed = (try self.writeComponent(
                    entity,
                    self.parent_component,
                    Parent{ .entity = parent },
                    created,
                )) or changed;
            } else if (!created) {
                if (self.world.hasId(entity, self.parent_component)) {
                    _ = try self.world.removeWithId(entity, self.parent_component);
                    changed = true;
                }
            }

            if (created) {
                try self.mapping.put(self.allocator, node.id.bytes, entity);
                stats.spawned += 1;
            } else if (changed) {
                stats.updated += 1;
            } else {
                stats.unchanged += 1;
            }
        }

        // Entities whose persistent node IDs are no longer present in the resolved scene.
        self.stale.clearRetainingCapacity();
        var iterator = self.mapping.iterator();
        while (iterator.next()) |entry| {
            if (!self.seen.contains(entry.key_ptr.*)) {
                try self.stale.append(self.allocator, entry.key_ptr.*);
            }
        }
        for (self.stale.items) |key| {
            const entity = self.mapping.fetchRemove(key).?.value;
            if (self.world.isAlive(entity)) {
                try self.world.despawn(entity);
            }
            stats.despawned += 1;
        }

        return stats;
    }

    fn despawnMapped(self: *Reconciler, node_id: Id, stats: *ReconcileStats) bool {
        const removed = self.mapping.fetchRemove(node_id.bytes) orelse return false;
        if (self.world.isAlive(removed.value)) {
            // Reconcile is a safe point, so structural mutation is immediate here.
            self.world.despawn(removed.value) catch return false;
        }
        stats.despawned += 1;
        return true;
    }

    fn writeModelComponents(
        self: *Reconciler,
        entity: Entity,
        node: *const model.ResolvedNode,
        force_write: bool,
    ) !bool {
        var changed = false;
        for (node.components) |resolved_component| {
            const component_id = self.world.componentIdByName(resolved_component.name) orelse return error.UnknownModelComponent;
            const meta = self.world.componentMeta(component_id);
            const words = std.math.divCeil(usize, meta.size, @sizeOf(u128)) catch return error.InvalidModelComponent;
            const scratch = try self.allocator.alloc(u128, words);
            defer self.allocator.free(scratch);
            @memset(std.mem.sliceAsBytes(scratch), 0);
            const component_bytes: [*]u8 = @ptrCast(scratch.ptr);

            for (resolved_component.fields) |field| {
                const field_meta = component_mod.findField(meta.fields, field.name) orelse return error.UnknownModelField;
                component_mod.writeField(component_bytes, field_meta, field.value) catch return error.ModelFieldTypeMismatch;
            }

            var needs_write = force_write;
            if (!needs_write) {
                if (self.world.getWithId(entity, component_id)) |existing| {
                    const existing_bytes: [*]const u8 = @ptrCast(existing);
                    if (!std.mem.eql(u8, existing_bytes[0..meta.size], component_bytes[0..meta.size])) needs_write = true;
                } else {
                    needs_write = true;
                }
            }
            if (needs_write) {
                try self.world.setWithId(entity, component_id, component_bytes);
                changed = true;
            }
        }
        return changed;
    }

    fn writeComponent(
        self: *Reconciler,
        entity: Entity,
        component: ComponentId,
        value: anytype,
        force_write: bool,
    ) !bool {
        const T = @TypeOf(value);
        if (!force_write) {
            if (self.world.getWithId(entity, component)) |existing_ptr| {
                const existing: *const T = @ptrCast(@alignCast(existing_ptr));
                if (std.meta.eql(existing.*, value)) return false;
            }
        }
        try self.world.setWithId(entity, component, &value);
        return true;
    }
};

const testing = std.testing;

const ParamSpec = model.ParamSpec;
const specs = [_]ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 2.0 } },
    .{ .name = "door", .kind = .boolean, .default = .{ .boolean = true } },
};

fn boxGenerator(allocator: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    const width: f32 = @floatCast(params.float("width"));
    const body = model.GeneratedNode{
        .key = "body",
        .local = .{ .scale = .{ width, 1, 1 } },
        .material = "wood",
    };
    var front = model.GeneratedNode{
        .key = "front",
        .material = "panel",
    };
    if (params.boolean("door")) {
        const door = model.GeneratedNode{ .key = "door", .material = "oak" };
        front.children = try allocator.dupe(model.GeneratedNode, &.{door});
    }
    const children = try allocator.dupe(model.GeneratedNode, &.{ body, front });
    return .{ .key = "", .children = children };
}

const definition = model.Definition{
    .name = "box",
    .specs = &specs,
    .generate = boxGenerator,
};
const definitions = [_]model.Definition{definition};

test "reconciliation spawns resolved nodes, updates only changes, and removes stale entities" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    var reconciler = try Reconciler.init(testing.allocator, &world);
    defer reconciler.deinit();

    const box_id = Id.fromWords(1, 2);
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(box_id, &definition, &.{});

    var scene = try model.expand(testing.allocator, &document, &definitions);
    defer scene.deinit();
    const first = try reconciler.reconcile(&scene);
    try testing.expectEqual(@as(usize, 4), first.spawned);
    try testing.expectEqual(@as(usize, 4), world.entityCount());

    const body_node = scene.find(box_id, "body").?;
    const door_node = scene.find(box_id, "front/door").?;
    const body_entity = reconciler.entityFor(body_node.id).?;
    const door_entity = reconciler.entityFor(door_node.id).?;
    const front_node = scene.find(box_id, "front").?;
    const front_entity = reconciler.entityFor(front_node.id).?;
    try testing.expect(world.get(body_entity, LocalTransform).?.scale[0] == 2.0);
    try testing.expectEqualStrings("oak", world.get(door_entity, MaterialName).?.asSlice());
    try testing.expect(world.get(door_entity, Parent).?.entity.eql(front_entity));

    // Re-reconciling the identical scene writes nothing and increments no change ticks.
    const tick_before = world.tick;
    var same_scene = try model.expand(testing.allocator, &document, &definitions);
    defer same_scene.deinit();
    const same = try reconciler.reconcile(&same_scene);
    try testing.expectEqual(@as(usize, 4), same.unchanged);
    try testing.expectEqual(@as(usize, 0), same.updated);
    try testing.expectEqual(tick_before, world.tick);

    // Override one node: only that node's entity is updated.
    try document.setOverride(box_id, "front/door", .{ .material = "glass" });
    var override_scene = try model.expand(testing.allocator, &document, &definitions);
    defer override_scene.deinit();
    world.advanceTick();
    const overridden = try reconciler.reconcile(&override_scene);
    try testing.expectEqual(@as(usize, 1), overridden.updated);
    try testing.expectEqual(@as(usize, 3), overridden.unchanged);
    try testing.expectEqual(@as(usize, 0), overridden.spawned);
    const door_after = reconciler.entityFor(override_scene.find(box_id, "front/door").?.id).?;
    try testing.expect(door_after.eql(door_entity));
    try testing.expectEqualStrings("glass", world.get(door_after, MaterialName).?.asSlice());

    // Removing the door via a parameter despawns exactly that entity.
    try document.setParam(box_id, &definition, "door", .{ .boolean = false });
    var no_door_scene = try model.expand(testing.allocator, &document, &definitions);
    defer no_door_scene.deinit();
    const removed = try reconciler.reconcile(&no_door_scene);
    try testing.expectEqual(@as(usize, 1), removed.despawned);
    try testing.expectEqual(@as(usize, 3), world.entityCount());
    try testing.expect(!world.isAlive(door_entity));

    // The retained override becomes active again when the door parameter returns.
    try document.setParam(box_id, &definition, "door", .{ .boolean = true });
    var returned_scene = try model.expand(testing.allocator, &document, &definitions);
    defer returned_scene.deinit();
    const returned = try reconciler.reconcile(&returned_scene);
    try testing.expectEqual(@as(usize, 1), returned.spawned);
    const returned_entity = reconciler.entityFor(returned_scene.find(box_id, "front/door").?.id).?;
    try testing.expect(!returned_entity.eql(door_entity));
    try testing.expectEqualStrings("glass", world.get(returned_entity, MaterialName).?.asSlice());

    // Override removal suppresses descendants and cleans up their entities.
    try document.setParam(box_id, &definition, "door", .{ .boolean = false });
    try document.setOverride(box_id, "front", .{ .removed = true });
    var cut_scene = try model.expand(testing.allocator, &document, &definitions);
    defer cut_scene.deinit();
    const cut = try reconciler.reconcile(&cut_scene);
    try testing.expectEqual(@as(usize, 2), cut.despawned);
    try testing.expectEqual(@as(usize, 2), world.entityCount());
    try testing.expect(reconciler.entityFor(cut_scene.find(box_id, "front").?.id) == null);
}

test "cold reconciliation produces the same component data as incremental" {
    const box_id = Id.fromWords(3, 4);
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(box_id, &definition, &.{});
    try document.setParam(box_id, &definition, "width", .{ .float = 7.5 });
    try document.setOverride(box_id, "front/door", .{ .material = "steel" });

    var warm_world = World.init(testing.allocator);
    defer warm_world.deinit();
    var warm = try Reconciler.init(testing.allocator, &warm_world);
    defer warm.deinit();
    var warm_scene = try model.expand(testing.allocator, &document, &definitions);
    defer warm_scene.deinit();
    _ = try warm.reconcile(&warm_scene);
    _ = try warm.reconcile(&warm_scene);

    var cold_world = World.init(testing.allocator);
    defer cold_world.deinit();
    var cold = try Reconciler.init(testing.allocator, &cold_world);
    defer cold.deinit();
    _ = try cold.reconcile(&warm_scene);

    try testing.expectEqual(warm_world.entityCount(), cold_world.entityCount());
    for (warm_scene.nodes) |*node| {
        const warm_entity = warm.entityFor(node.id).?;
        const cold_entity = cold.entityFor(node.id).?;
        try testing.expect(std.meta.eql(
            warm_world.get(warm_entity, NodeIdentity).?.*,
            cold_world.get(cold_entity, NodeIdentity).?.*,
        ));
        try testing.expect(std.meta.eql(
            warm_world.get(warm_entity, LocalTransform).?.*,
            cold_world.get(cold_entity, LocalTransform).?.*,
        ));
        try testing.expect(std.meta.eql(
            warm_world.get(warm_entity, MaterialName).?.*,
            cold_world.get(cold_entity, MaterialName).?.*,
        ));
    }
}

const SwitchState = struct {
    on: bool,
    level: u32,
};

const field_specs = [_]model.ParamSpec{
    .{ .name = "name", .kind = .int, .default = .{ .int = 1 } },
};

fn switchGenerator(allocator: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    const name: u32 = @intCast(params.int("name"));
    const fields = try allocator.dupe(model.FieldValue, &.{
        .{ .name = "on", .value = .{ .boolean = true } },
        .{ .name = "level", .value = .{ .u64 = name } },
    });
    const components = try allocator.dupe(model.GeneratedComponent, &.{
        .{ .name = "test.SwitchState", .fields = fields },
    });
    const child = model.GeneratedNode{
        .key = "switch",
        .components = components,
    };
    const children = try allocator.dupe(model.GeneratedNode, &.{child});
    return .{ .key = "", .children = children };
}

const switch_definition = model.Definition{
    .name = "switch",
    .specs = &field_specs,
    .generate = switchGenerator,
};
const switch_definitions = [_]model.Definition{switch_definition};

test "reflected component fields are reconciled and partially overridden" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(SwitchState, "test.SwitchState");
    var reconciler = try Reconciler.init(testing.allocator, &world);
    defer reconciler.deinit();

    const switch_id = Id.fromWords(11, 22);
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(switch_id, &switch_definition, &.{});
    try document.setFieldOverride(switch_id, "switch", "test.SwitchState", "level", .{ .u64 = 9 });

    var scene = try model.expand(testing.allocator, &document, &switch_definitions);
    defer scene.deinit();
    const switch_node = scene.find(switch_id, "switch").?;
    try testing.expect(switch_node.overridden.component_fields);
    try testing.expectEqual(@as(usize, 1), switch_node.components.len);
    try testing.expectEqual(@as(usize, 2), switch_node.components[0].fields.len);

    _ = try reconciler.reconcile(&scene);
    const entity = reconciler.entityFor(switch_node.id).?;
    try testing.expect(world.get(entity, SwitchState).?.on);
    try testing.expectEqual(@as(u32, 9), world.get(entity, SwitchState).?.level);

    // Changing only the override updates only the switch entity.
    try document.setFieldOverride(switch_id, "switch", "test.SwitchState", "level", .{ .u64 = 12 });
    var second = try model.expand(testing.allocator, &document, &switch_definitions);
    defer second.deinit();
    const stats = try reconciler.reconcile(&second);
    try testing.expectEqual(@as(usize, 1), stats.updated);
    try testing.expectEqual(@as(usize, 1), stats.unchanged);
    try testing.expectEqual(@as(u32, 12), world.get(entity, SwitchState).?.level);

    // A generator parameter change that does not affect the overridden field leaves the
    // entity's component equal; the generator's other field (on) stays true.
    try document.setParam(switch_id, &switch_definition, "name", .{ .int = 2 });
    var third = try model.expand(testing.allocator, &document, &switch_definitions);
    defer third.deinit();
    const third_stats = try reconciler.reconcile(&third);
    try testing.expectEqual(@as(usize, 0), third_stats.updated);
    try testing.expectEqual(@as(usize, 2), third_stats.unchanged);
    try testing.expect(world.get(entity, SwitchState).?.on);
    try testing.expectEqual(@as(u32, 12), world.get(entity, SwitchState).?.level);

    // Without the override the generated field value is used.
    try document.setOverride(switch_id, "switch", .{ .fields = &.{} });
    var fourth = try model.expand(testing.allocator, &document, &switch_definitions);
    defer fourth.deinit();
    _ = try reconciler.reconcile(&fourth);
    try testing.expectEqual(@as(u32, 2), world.get(entity, SwitchState).?.level);
}
