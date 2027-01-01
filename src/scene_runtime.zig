//! Reconcile an authored `SceneDocument` into runtime ECS entities.
//!
//! This is the bridge between authored scene nodes/model instances and gameplay/rendering
//! components. It is deterministic and incrementally updates only changed components:
//!
//! - Authoring Euler transforms become runtime `Transform3D` quaternions (with optional
//!   `Scale3D`/`Shear3D`) or `Transform2D` for 2D node kinds.
//! - Plain scene nodes map one-to-one to entities with stable `NodeIdentity` IDs.
//! - `model_instance` nodes expand their embedded parametric model; the root shares the scene
//!   node ID, children get deterministic derived IDs, and model component overrides are written.
//! - Authored component fields are applied through ECS reflection.
//! - `reference_image` nodes are editor-only chrome and are not spawned.
//! - Script attachment is delegated to a host-provided `ScriptBinder` so the bridge remains
//!   independent of any app/runtime script component layout.

const std = @import("std");
const Id = @import("core/id.zig").Id;
const component_mod = @import("ecs/component.zig");
const world_mod = @import("ecs/world.zig");
const render = @import("render/components.zig");
const math = @import("render/math.zig");
const scene = @import("scene.zig");
const scene_document = @import("scene_document.zig");
const model = @import("model.zig");
const prefab = @import("prefab.zig");
const ui_components = @import("ui/components.zig");
const collision_mod = @import("collision.zig");
const animation_mod = @import("animation.zig");
const marker_mod = @import("marker.zig");
const gameplay2d = @import("gameplay2d.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Entity = @import("ecs/entity.zig").Entity;
const World = world_mod.World;
const ComponentId = component_mod.ComponentId;
const Value = component_mod.Value;

pub const Stats = struct {
    spawned: usize = 0,
    updated: usize = 0,
    unchanged: usize = 0,
    despawned: usize = 0,
};

/// One authored behavior attachment for a reconciled entity. The slices borrow the scene
/// document and are valid only for the duration of the binder callback.
pub const BehaviorBinding = struct {
    entity: Entity,
    name: []const u8,
    params: []const scene_document.BehaviorParam = &.{},
    data: []const scene_document.BehaviorParam = &.{},
};

/// Host callback used to attach project scripts to reconciled entities. The engine does not
/// dictate the script component layout (app runtimes map script names to their loaded pack
/// and script IDs). Behavior attachments are delivered as a complete per-sync snapshot so
/// the host can resolve names against loaded declarations and report unresolved ones without
/// disturbing the authored document.
pub const ScriptBinder = struct {
    userdata: ?*anyopaque = null,
    attach: ?*const fn (?*anyopaque, *World, Entity, []const u8) anyerror!void = null,
    detach: ?*const fn (?*anyopaque, *World, Entity) anyerror!void = null,
    sync_behaviors: ?*const fn (?*anyopaque, *World, []const BehaviorBinding) anyerror!void = null,
    /// Append behavior bindings for dynamically spawned prefab entities without replacing the
    /// authored scene's bindings.
    add_behaviors: ?*const fn (?*anyopaque, *World, []const BehaviorBinding) anyerror!void = null,
};

pub const Visibility = struct {
    visible: bool = true,
};

pub const SceneName = scene.SceneName;

const Entry = struct {
    entity: Entity,
    component_ids: ArrayList(ComponentId) = .empty,
    script: []u8 = &.{},
    has_script: bool = false,
};

const RuntimeField = struct {
    name: []const u8,
    value: Value,
};

const RuntimeComponent = struct {
    name: []const u8,
    fields: []const RuntimeField = &.{},
};

const RuntimeNodeSpec = struct {
    id: Id,
    instance_id: Id = Id.zero,
    parent: ?Id = null,
    name: []const u8,
    kind: scene_document.NodeKind = .group,
    apply_kind_defaults: bool = true,
    is_2d: bool = false,
    transform3d: ?render.Transform3D = null,
    transform2d: ?render.Transform2D = null,
    scale: [3]f32 = .{ 1, 1, 1 },
    has_scale: bool = false,
    visible: bool = true,
    script: ?[]const u8 = null,
    material: ?[]const u8 = null,
    components: []const RuntimeComponent = &.{},
    spawned: bool = false,
    changed: bool = false,
};

const ComponentIds = struct {
    transform3d: ComponentId,
    transform2d: ComponentId,
    scale3d: ComponentId,
    local_transform3d: ComponentId,
    shear3d: ComponentId,
    camera3d: ComponentId,
    camera2d: ComponentId,
    mesh: ComponentId,
    sprite: ComponentId,
    tilemap: ComponentId,
    terrain: ComponentId,
    sdf: ComponentId,
    voxel: ComponentId,
    material3d: ComponentId,
    light3d: ComponentId,
    identity: ComponentId,
    material: ComponentId,
    visibility: ComponentId,
    name: ComponentId,
    ui_root: ComponentId,
    ui_root3d: ComponentId,
    ui_layout: ComponentId,
    ui_style: ComponentId,
    ui_text: ComponentId,
    ui_image: ComponentId,
    ui_button: ComponentId,
    ui_toggle: ComponentId,
    ui_range: ComponentId,
    ui_text_input: ComponentId,
    ui_scroll: ComponentId,
    ui_splitter: ComponentId,
    ui_joystick: ComponentId,
    ui_bounds: ComponentId,
    ui_bounds3d: ComponentId,
    collision_box3d: ComponentId,
    collision_sphere3d: ComponentId,
    collision_box2d: ComponentId,
    collision_character3d: ComponentId,
    animation_animator: ComponentId,
    speed_modifier: ComponentId,
};

pub const SceneRuntime = struct {
    allocator: Allocator,
    world: *World,
    definitions: []const model.Definition,
    prefabs: []const prefab.Source = &.{},
    binder: ScriptBinder = .{},
    mapping: std.AutoHashMapUnmanaged([16]u8, Entry) = .empty,
    seen: std.AutoHashMapUnmanaged([16]u8, void) = .empty,
    stale_keys: ArrayList([16]u8) = .empty,
    ids: ComponentIds,
    dynamic_serial: u64 = 1,

    pub fn init(
        allocator: Allocator,
        world: *World,
        definitions: []const model.Definition,
        binder: ScriptBinder,
    ) !SceneRuntime {
        const ids: ComponentIds = .{
            .transform3d = try world.registerComponent(render.Transform3D, "render.Transform3D"),
            .transform2d = try world.registerComponent(render.Transform2D, "render.Transform2D"),
            .scale3d = try world.registerComponent(render.Scale3D, "render.Scale3D"),
            .local_transform3d = try world.registerComponent(render.LocalTransform3D, "render.LocalTransform3D"),
            .shear3d = try world.registerComponent(render.Shear3D, "render.Shear3D"),
            .camera3d = try world.registerComponent(render.Camera3D, "render.Camera3D"),
            .camera2d = try world.registerComponent(render.Camera2D, "render.Camera2D"),
            .mesh = try world.registerComponent(render.MeshInstance3D, "render.MeshInstance3D"),
            .sprite = try world.registerComponent(render.Sprite, "render.Sprite"),
            .tilemap = try world.registerComponent(render.TilemapRenderer, "render.TilemapRenderer"),
            .terrain = try world.registerComponent(render.Terrain3D, "render.Terrain3D"),
            .sdf = try world.registerComponent(render.Sdf3D, "render.Sdf3D"),
            .voxel = try world.registerComponent(render.Voxel3D, "render.Voxel3D"),
            .material3d = try world.registerComponent(render.Material3D, "render.Material3D"),
            .light3d = try world.registerComponent(render.Light3D, "render.Light3D"),
            .identity = try world.registerComponent(scene.NodeIdentity, "loomis.scene.NodeIdentity"),
            .material = try world.registerComponent(scene.MaterialName, "loomis.scene.MaterialName"),
            .visibility = try world.registerComponent(Visibility, "loomis.scene.Visibility"),
            .name = try world.registerComponent(SceneName, "loomis.scene.SceneName"),
            .ui_root = try world.registerComponent(ui_components.Root, "ui.Root"),
            .ui_root3d = try world.registerComponent(ui_components.Root3D, "ui.Root3D"),
            .ui_layout = try world.registerComponent(ui_components.Layout, "ui.Layout"),
            .ui_style = try world.registerComponent(ui_components.Style, "ui.Style"),
            .ui_text = try world.registerComponent(ui_components.Text, "ui.Text"),
            .ui_image = try world.registerComponent(ui_components.Image, "ui.Image"),
            .ui_button = try world.registerComponent(ui_components.Button, "ui.Button"),
            .ui_toggle = try world.registerComponent(ui_components.Toggle, "ui.Toggle"),
            .ui_range = try world.registerComponent(ui_components.Range, "ui.Range"),
            .ui_text_input = try world.registerComponent(ui_components.TextInput, "ui.TextInput"),
            .ui_scroll = try world.registerComponent(ui_components.Scroll, "ui.Scroll"),
            .ui_splitter = try world.registerComponent(ui_components.Splitter, "ui.Splitter"),
            .ui_joystick = try world.registerComponent(ui_components.Joystick, "ui.Joystick"),
            .ui_bounds = try world.registerRuntimeComponent(ui_components.Bounds, "ui.Bounds"),
            .ui_bounds3d = try world.registerRuntimeComponent(ui_components.Bounds3D, "ui.Bounds3D"),
            .collision_box3d = try world.registerComponent(collision_mod.BoxCollider3D, "collision.Box3D"),
            .collision_sphere3d = try world.registerComponent(collision_mod.SphereCollider3D, "collision.Sphere3D"),
            .collision_box2d = try world.registerComponent(collision_mod.BoxCollider2D, "collision.Box2D"),
            .collision_character3d = try world.registerComponent(collision_mod.CharacterController3D, "collision.Character3D"),
            .animation_animator = try world.registerComponent(animation_mod.Animator, "animation.Animator"),
            .speed_modifier = try world.registerComponent(@import("first_person.zig").SpeedModifier, "first_person.SpeedModifier"),
        };
        _ = try world.registerComponent(render.DataRecordRef, "data.RecordRef");
        _ = try world.registerComponent(marker_mod.Marker, "gameplay.Marker");
        _ = try world.registerComponent(gameplay2d.Character2D, "gameplay.Character2D");
        _ = try world.registerComponent(gameplay2d.Health, "gameplay.Health");
        _ = try world.registerComponent(gameplay2d.Hitbox2D, "gameplay.Hitbox2D");
        _ = try world.registerComponent(gameplay2d.Hurtbox2D, "gameplay.Hurtbox2D");
        _ = try world.registerComponent(gameplay2d.Hazard, "gameplay.Hazard");
        _ = try world.registerComponent(gameplay2d.Pickup, "gameplay.Pickup");
        _ = try world.registerComponent(gameplay2d.Trigger, "gameplay.Trigger");
        _ = try world.registerComponent(gameplay2d.Door, "gameplay.Door");
        _ = try world.registerComponent(gameplay2d.CameraFollow2D, "gameplay.CameraFollow2D");
        return .{
            .allocator = allocator,
            .world = world,
            .definitions = definitions,
            .binder = binder,
            .ids = ids,
        };
    }

    pub fn deinit(self: *SceneRuntime) void {
        var iterator = self.mapping.valueIterator();
        while (iterator.next()) |entry| {
            self.destroyEntry(entry);
        }
        self.mapping.deinit(self.allocator);
        self.seen.deinit(self.allocator);
        self.stale_keys.deinit(self.allocator);
        self.* = undefined;
    }

    fn destroyEntry(self: *SceneRuntime, entry: *Entry) void {
        entry.component_ids.deinit(self.allocator);
        if (entry.has_script) self.allocator.free(entry.script);
        entry.* = undefined;
    }

    /// Spawn an authored prefab into the live world with fresh runtime IDs. Returns the root
    /// entity. Dynamic instances are room-scoped: the next base/overlay scene sync despawns
    /// them through the normal stale-mapping cleanup.
    pub fn spawnPrefab(self: *SceneRuntime, asset_name: []const u8, position: [3]f32) !Entity {
        if (asset_name.len == 0) return error.PrefabMissing;
        const source = prefab.findSource(self.prefabs, asset_name) orelse return error.PrefabMissing;
        if (source.status != .ok) return error.PrefabUnavailable;

        var temp_arena = std.heap.ArenaAllocator.init(self.allocator);
        defer temp_arena.deinit();
        const temp = temp_arena.allocator();

        const root_id = Id.fromWords(0xD1A70000, self.dynamic_serial);
        self.dynamic_serial +%= 1;
        if (self.mapping.contains(root_id.bytes)) return error.DuplicateNodeId;

        var placement_doc = scene_document.SceneDocument.init(self.allocator);
        defer placement_doc.deinit();
        try placement_doc.setName("__spawn_prefab");
        try placement_doc.addNode(.{
            .id = root_id,
            .name = asset_name,
            .kind = .prefab_instance,
            .prefab_asset = asset_name,
            .transform = .{ .position = position },
        });

        var expanded = try prefab.expand(self.allocator, &placement_doc, self.prefabs, self.definitions);
        defer expanded.deinit();
        var resolved = try model.expand(self.allocator, &expanded.document.models, self.definitions);
        defer resolved.deinit();

        var specs: ArrayList(RuntimeNodeSpec) = .empty;
        defer specs.deinit(self.allocator);
        try self.buildSpecs(&expanded.document, &resolved, temp, &specs);
        if (specs.items.len == 0) return error.PrefabUnavailable;

        var spawned_ids: ArrayList([16]u8) = .empty;
        defer spawned_ids.deinit(self.allocator);
        errdefer {
            for (spawned_ids.items) |key_bytes| {
                if (self.mapping.fetchRemove(key_bytes)) |removed| {
                    if (removed.value.has_script) {
                        if (self.binder.detach) |detach| detach(self.binder.userdata, self.world, removed.value.entity) catch {};
                    }
                    if (self.world.isAlive(removed.value.entity)) self.world.despawnRecursive(removed.value.entity) catch {};
                    var value = removed.value;
                    self.destroyEntry(&value);
                }
            }
        }

        for (specs.items) |*spec| {
            const entity = try self.world.spawn();
            var desired_ids: ArrayList(ComponentId) = .empty;
            defer desired_ids.deinit(self.allocator);
            try self.collectDesiredComponents(spec, &desired_ids);
            for (desired_ids.items) |component_id| {
                _ = try self.writeDesiredComponent(entity, component_id, spec);
            }
            if (spec.script) |script_name| {
                const attach = self.binder.attach orelse return error.MissingScriptBinder;
                attach(self.binder.userdata, self.world, entity, script_name) catch |err| {
                    self.world.despawn(entity) catch {};
                    return err;
                };
            }
            var entry = Entry{ .entity = entity };
            errdefer self.destroyEntry(&entry);
            try entry.component_ids.appendSlice(self.allocator, desired_ids.items);
            if (spec.script) |script_name| {
                entry.script = try self.allocator.dupe(u8, script_name);
                entry.has_script = true;
            }
            try self.mapping.put(self.allocator, spec.id.bytes, entry);
            try spawned_ids.append(self.allocator, spec.id.bytes);
        }

        for (specs.items) |*spec| {
            const entry = self.mapping.getPtr(spec.id.bytes) orelse continue;
            if (spec.parent) |parent_id| {
                const parent_entry = self.mapping.get(parent_id.bytes) orelse return error.MissingParentEntity;
                try self.world.setParent(entry.entity, parent_entry.entity);
            }
        }

        if (self.binder.add_behaviors) |add_behaviors| {
            var bindings: ArrayList(BehaviorBinding) = .empty;
            try self.collectBehaviorBindings(&expanded.document, temp, &bindings);
            if (bindings.items.len != 0) try add_behaviors(self.binder.userdata, self.world, bindings.items);
        }

        const root_entry = self.mapping.get(root_id.bytes) orelse return error.PrefabUnavailable;
        return root_entry.entity;
    }

    pub fn entityFor(self: *const SceneRuntime, id: Id) ?Entity {
        const entry = self.mapping.get(id.bytes) orelse return null;
        if (!self.world.isAlive(entry.entity)) return null;
        return entry.entity;
    }

    /// Reconcile the authored scene document into the bound ECS world. Entities whose stable
    /// IDs disappeared are despawned recursively; `reference_image` nodes are skipped.
    pub fn sync(self: *SceneRuntime, document: *const scene_document.SceneDocument) !Stats {
        return self.syncDocuments(document, null);
    }

    /// Reconcile a base/persistent document plus an optional overlay document (for example a
    /// loaded room) into one world. Node IDs must be unique across both documents. Entities
    /// from an overlay that is no longer present (or when `overlay_document` is null) are
    /// detached and despawned by the normal stale-entry path.
    pub fn syncDocuments(
        self: *SceneRuntime,
        base_document: *const scene_document.SceneDocument,
        overlay_document: ?*const scene_document.SceneDocument,
    ) !Stats {
        return self.syncDocumentsInternal(base_document, overlay_document, true);
    }

    /// Reconcile only the overlay room while leaving existing base/persistent entities and
    /// their runtime-mutated components (player position, HUD state, script fields) untouched.
    pub fn syncOverlay(
        self: *SceneRuntime,
        base_document: *const scene_document.SceneDocument,
        overlay_document: ?*const scene_document.SceneDocument,
    ) !Stats {
        return self.syncDocumentsInternal(base_document, overlay_document, false);
    }

    fn syncDocumentsInternal(
        self: *SceneRuntime,
        base_document: *const scene_document.SceneDocument,
        overlay_document: ?*const scene_document.SceneDocument,
        resync_base: bool,
    ) !Stats {
        var temp_arena = std.heap.ArenaAllocator.init(self.allocator);
        defer temp_arena.deinit();
        const temp = temp_arena.allocator();

        var base_expanded: ?prefab.Expanded = null;
        defer if (base_expanded) |*expanded| expanded.deinit();
        const base_effective: *const scene_document.SceneDocument = if (prefab.hasPrefabInstances(base_document)) blk: {
            base_expanded = try prefab.expand(self.allocator, base_document, self.prefabs, self.definitions);
            break :blk &base_expanded.?.document;
        } else base_document;

        var overlay_expanded: ?prefab.Expanded = null;
        defer if (overlay_expanded) |*expanded| expanded.deinit();
        var overlay_effective: ?*const scene_document.SceneDocument = null;
        if (overlay_document) |overlay| {
            overlay_effective = if (prefab.hasPrefabInstances(overlay)) blk: {
                overlay_expanded = try prefab.expand(self.allocator, overlay, self.prefabs, self.definitions);
                break :blk &overlay_expanded.?.document;
            } else overlay;
        }

        var base_resolved = try model.expand(self.allocator, &base_effective.models, self.definitions);
        defer base_resolved.deinit();
        var overlay_resolved: ?model.ResolvedScene = null;
        defer if (overlay_resolved) |*resolved| resolved.deinit();

        var specs: ArrayList(RuntimeNodeSpec) = .empty;
        defer specs.deinit(self.allocator);
        try self.buildSpecs(base_effective, &base_resolved, temp, &specs);
        const base_spec_count = specs.items.len;
        if (overlay_effective) |overlay_doc| {
            overlay_resolved = try model.expand(self.allocator, &overlay_doc.models, self.definitions);
            try self.buildSpecs(overlay_doc, &overlay_resolved.?, temp, &specs);
        }

        // Reject duplicate node IDs before touching the world so a bad overlay cannot leave a
        // half-reconciled scene.
        var unique_ids: std.AutoHashMapUnmanaged([16]u8, void) = .empty;
        defer unique_ids.deinit(temp);
        for (specs.items) |spec| {
            if (unique_ids.contains(spec.id.bytes)) return error.DuplicateNodeId;
            try unique_ids.put(temp, spec.id.bytes, {});
        }

        self.seen.clearRetainingCapacity();
        if (!resync_base) {
            // Keep every base/persistent entity alive without rewriting its runtime-mutated
            // components; only the overlay specs below are reconciled.
            for (specs.items[0..base_spec_count]) |spec| {
                try self.seen.put(self.allocator, spec.id.bytes, {});
            }
        }
        const reconcile_start: usize = if (resync_base) 0 else base_spec_count;
        for (specs.items[reconcile_start..]) |*spec| {
            try self.seen.put(self.allocator, spec.id.bytes, {});

            // Drop a mapping whose entity was despawned by gameplay before reusing the ID.
            if (self.mapping.getPtr(spec.id.bytes)) |entry| {
                if (!self.world.isAlive(entry.entity)) {
                    var removed = self.mapping.fetchRemove(spec.id.bytes).?;
                    self.destroyEntry(&removed.value);
                }
            }

            var existing_entry = self.mapping.getPtr(spec.id.bytes);
            var entity: Entity = undefined;
            if (existing_entry) |entry| {
                entity = entry.entity;
            } else {
                entity = try self.world.spawn();
                spec.spawned = true;
                spec.changed = true;
            }

            var desired_ids: ArrayList(ComponentId) = .empty;
            defer desired_ids.deinit(self.allocator);
            try self.collectDesiredComponents(spec, &desired_ids);

            for (desired_ids.items) |component_id| {
                if (try self.writeDesiredComponent(entity, component_id, spec)) {
                    spec.changed = true;
                }
            }

            if (existing_entry) |entry| {
                // Remove components this bridge previously wrote that are no longer authored.
                for (entry.component_ids.items) |old_id| {
                    if (containsComponentId(desired_ids.items, old_id)) continue;
                    if (self.world.hasId(entity, old_id)) {
                        _ = self.world.removeWithId(entity, old_id) catch {};
                        spec.changed = true;
                    }
                }
                entry.component_ids.clearRetainingCapacity();
                try entry.component_ids.appendSlice(self.allocator, desired_ids.items);

                const new_has_script = spec.script != null;
                const script_changed = (entry.has_script != new_has_script) or
                    (new_has_script and !std.mem.eql(u8, entry.script, spec.script.?));
                if (script_changed) {
                    if (new_has_script) {
                        const attach = self.binder.attach orelse return error.MissingScriptBinder;
                        try attach(self.binder.userdata, self.world, entity, spec.script.?);
                    } else if (self.binder.detach) |detach| {
                        try detach(self.binder.userdata, self.world, entity);
                    }
                    if (entry.has_script) self.allocator.free(entry.script);
                    if (new_has_script) {
                        entry.script = try self.allocator.dupe(u8, spec.script.?);
                    } else {
                        entry.script = &.{};
                    }
                    entry.has_script = new_has_script;
                    spec.changed = true;
                }
            } else {
                if (spec.script) |script_name| {
                    const attach = self.binder.attach orelse return error.MissingScriptBinder;
                    attach(self.binder.userdata, self.world, entity, script_name) catch |err| {
                        self.world.despawn(entity) catch {};
                        return err;
                    };
                }
                var entry = Entry{ .entity = entity };
                errdefer self.destroyEntry(&entry);
                try entry.component_ids.appendSlice(self.allocator, desired_ids.items);
                if (spec.script) |script_name| {
                    entry.script = try self.allocator.dupe(u8, script_name);
                    entry.has_script = true;
                }
                try self.mapping.put(self.allocator, spec.id.bytes, entry);
                existing_entry = null;
            }
        }

        // Establish world hierarchy only after every entity in the batch exists.
        for (specs.items) |*spec| {
            const entry = self.mapping.getPtr(spec.id.bytes) orelse continue;
            const entity = entry.entity;
            if (spec.parent) |parent_id| {
                const parent_entry = self.mapping.get(parent_id.bytes) orelse return error.MissingParentEntity;
                if (!self.world.isAlive(parent_entry.entity)) return error.MissingParentEntity;
                const current_parent = self.world.parentOf(entity);
                if (current_parent == null or !current_parent.?.eql(parent_entry.entity)) {
                    try self.world.setParent(entity, parent_entry.entity);
                    spec.changed = true;
                }
            } else if (self.world.parentOf(entity) != null) {
                try self.world.clearParent(entity);
                spec.changed = true;
            }
        }

        var stats: Stats = .{};
        for (specs.items) |spec| {
            if (spec.spawned) {
                stats.spawned += 1;
            } else if (spec.changed) {
                stats.updated += 1;
            } else {
                stats.unchanged += 1;
            }
        }

        // Remove mapped entities that are no longer present in the authored scene.
        self.stale_keys.clearRetainingCapacity();
        var iterator = self.mapping.keyIterator();
        while (iterator.next()) |key| {
            if (!self.seen.contains(key.*)) try self.stale_keys.append(self.allocator, key.*);
        }
        for (self.stale_keys.items) |key| {
            var removed = self.mapping.fetchRemove(key).?;
            if (self.world.isAlive(removed.value.entity)) {
                if (removed.value.has_script) {
                    if (self.binder.detach) |detach| try detach(self.binder.userdata, self.world, removed.value.entity);
                }
                self.world.despawnRecursive(removed.value.entity) catch {};
            }
            self.destroyEntry(&removed.value);
            stats.despawned += 1;
        }

        try self.syncBehaviors(base_effective, overlay_effective);
        return stats;
    }

    fn collectBehaviorBindings(
        self: *SceneRuntime,
        document: *const scene_document.SceneDocument,
        temp: Allocator,
        bindings: *ArrayList(BehaviorBinding),
    ) !void {
        for (document.nodes.items) |node| {
            if (node.kind == .reference_image) continue;
            if (node.behaviors.len == 0) continue;
            const entry = self.mapping.getPtr(node.id.bytes) orelse continue;
            if (!self.world.isAlive(entry.entity)) continue;
            for (node.behaviors) |behavior| {
                try bindings.append(temp, .{
                    .entity = entry.entity,
                    .name = behavior.name,
                    .params = behavior.params,
                    .data = behavior.data,
                });
            }
        }
    }

    fn syncBehaviors(
        self: *SceneRuntime,
        base_document: *const scene_document.SceneDocument,
        overlay_document: ?*const scene_document.SceneDocument,
    ) !void {
        const callback = self.binder.sync_behaviors orelse return;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const temp = arena.allocator();
        var bindings: ArrayList(BehaviorBinding) = .empty;
        try self.collectBehaviorBindings(base_document, temp, &bindings);
        if (overlay_document) |overlay| try self.collectBehaviorBindings(overlay, temp, &bindings);
        try callback(self.binder.userdata, self.world, bindings.items);
    }

    fn buildSpecs(
        self: *SceneRuntime,
        document: *const scene_document.SceneDocument,
        resolved: *const model.ResolvedScene,
        temp: Allocator,
        specs: *ArrayList(RuntimeNodeSpec),
    ) !void {
        for (document.nodes.items) |node| {
            if (node.kind == .reference_image) continue;

            if (node.kind == .model_instance) {
                const instance_id = node.model_instance orelse return error.InvalidNode;
                var instance_found = false;
                for (document.models.instances.items) |instance| {
                    if (instance.id.eql(instance_id)) {
                        instance_found = true;
                        break;
                    }
                }
                if (!instance_found) return error.UnknownModelInstance;

                var resolved_ids: std.AutoHashMapUnmanaged([16]u8, Id) = .empty;
                defer resolved_ids.deinit(temp);
                var node_count: usize = 0;
                for (resolved.nodes) |*resolved_node| {
                    if (!resolved_node.instance_id.eql(instance_id)) continue;
                    const runtime_id = if (resolved_node.path.len == 0)
                        node.id
                    else
                        Id.derive(node.id, resolved_node.path);
                    try resolved_ids.put(temp, resolved_node.id.bytes, runtime_id);
                    node_count += 1;
                }
                if (node_count == 0) return error.UnresolvedModelInstance;

                for (resolved.nodes) |*resolved_node| {
                    if (!resolved_node.instance_id.eql(instance_id)) continue;
                    if (resolved_node.removed) continue;
                    const is_root = resolved_node.path.len == 0;
                    const runtime_id = if (is_root) node.id else Id.derive(node.id, resolved_node.path);
                    const parent_runtime: ?Id = if (resolved_node.parent) |parent_resolved_id|
                        resolved_ids.get(parent_resolved_id.bytes) orelse return error.MissingParentEntity
                    else
                        node.parent;

                    var spec = RuntimeNodeSpec{
                        .id = runtime_id,
                        .instance_id = instance_id,
                        .parent = parent_runtime,
                        .name = if (is_root) node.name else leafPath(resolved_node.path),
                        .kind = node.kind,
                        .apply_kind_defaults = false,
                        .visible = node.visible and resolved_node.visible,
                        .script = if (is_root) node.script else null,
                        .material = resolved_node.material,
                        .components = try normalizeResolvedComponents(temp, resolved_node.components),
                    };
                    if (is_root) {
                        combineTransforms(&spec, node.transform, resolved_node.local);
                    } else {
                        setTransform3D(&spec, resolved_node.local);
                    }
                    try specs.append(self.allocator, spec);
                }
                continue;
            }

            var spec = RuntimeNodeSpec{
                .id = node.id,
                .parent = node.parent,
                .name = node.name,
                .kind = node.kind,
                .apply_kind_defaults = true,
                .is_2d = is2DKind(node.kind),
                .visible = node.visible,
                .script = node.script,
                .components = try normalizeGeneratedComponents(temp, node.components),
            };
            if (spec.is_2d) {
                setTransform2D(&spec, node.transform);
            } else {
                setTransform3D(&spec, node.transform);
            }
            try specs.append(self.allocator, spec);
        }
    }

    fn collectDesiredComponents(self: *SceneRuntime, spec: *const RuntimeNodeSpec, desired: *ArrayList(ComponentId)) !void {
        try appendUnique(desired, self.allocator, self.ids.identity);
        try appendUnique(desired, self.allocator, self.ids.visibility);
        try appendUnique(desired, self.allocator, self.ids.name);
        if (spec.transform3d != null) try appendUnique(desired, self.allocator, self.ids.transform3d);
        if (spec.transform2d != null) try appendUnique(desired, self.allocator, self.ids.transform2d);
        if (!spec.is_2d and (spec.has_scale or hasAuthoredComponent(spec, "render.Scale3D"))) {
            try appendUnique(desired, self.allocator, self.ids.scale3d);
        }
        if (spec.material != null) try appendUnique(desired, self.allocator, self.ids.material);
        if (spec.apply_kind_defaults) {
            switch (spec.kind) {
                .mesh, .prop, .level => try appendUnique(desired, self.allocator, self.ids.mesh),
                .camera3d => try appendUnique(desired, self.allocator, self.ids.camera3d),
                .camera2d => try appendUnique(desired, self.allocator, self.ids.camera2d),
                .sprite => try appendUnique(desired, self.allocator, self.ids.sprite),
                .tilemap => try appendUnique(desired, self.allocator, self.ids.tilemap),
                else => {},
            }
        }
        for (spec.components) |comp| {
            const component_id = self.world.componentIdByName(comp.name) orelse return error.UnknownSceneComponent;
            try appendUnique(desired, self.allocator, component_id);
        }
    }

    fn writeDesiredComponent(
        self: *SceneRuntime,
        entity: Entity,
        component_id: ComponentId,
        spec: *const RuntimeNodeSpec,
    ) !bool {
        const meta = self.world.componentMeta(component_id);
        const scratch = try self.allocator.alloc(u8, meta.size);
        defer self.allocator.free(scratch);
        @memset(scratch, 0);

        self.fillComponentBase(component_id, spec, scratch);

        for (spec.components) |comp| {
            if (!std.mem.eql(u8, comp.name, meta.name)) continue;
            for (comp.fields) |field| {
                const field_meta = component_mod.findField(meta.fields, field.name) orelse return error.UnknownSceneField;
                component_mod.writeField(scratch.ptr, field_meta, field.value) catch return error.SceneFieldTypeMismatch;
            }
        }

        if (self.world.getWithId(entity, component_id)) |existing| {
            const existing_bytes: [*]const u8 = @ptrCast(existing);
            if (std.mem.eql(u8, existing_bytes[0..meta.size], scratch)) return false;
        }
        try self.world.setWithId(entity, component_id, scratch.ptr);
        return true;
    }

    fn fillComponentBase(self: *SceneRuntime, component_id: ComponentId, spec: *const RuntimeNodeSpec, scratch: []u8) void {
        if (component_id == self.ids.transform3d) {
            if (spec.transform3d) |transform| writeStructBytes(scratch, transform);
        } else if (component_id == self.ids.transform2d) {
            if (spec.transform2d) |transform| writeStructBytes(scratch, transform);
        } else if (component_id == self.ids.identity) {
            writeStructBytes(scratch, scene.NodeIdentity{ .id = spec.id, .instance_id = spec.instance_id });
        } else if (component_id == self.ids.visibility) {
            writeStructBytes(scratch, Visibility{ .visible = spec.visible });
        } else if (component_id == self.ids.name) {
            writeStructBytes(scratch, SceneName.fromSlice(spec.name));
        } else if (component_id == self.ids.scale3d) {
            writeStructBytes(scratch, render.Scale3D{ .scale = spec.scale });
        } else if (component_id == self.ids.local_transform3d) {
            writeStructBytes(scratch, render.LocalTransform3D{});
        } else if (component_id == self.ids.material) {
            if (spec.material) |material| writeStructBytes(scratch, scene.MaterialName.fromSlice(material));
        } else if (component_id == self.ids.camera3d) {
            writeStructBytes(scratch, render.Camera3D{});
        } else if (component_id == self.ids.camera2d) {
            writeStructBytes(scratch, render.Camera2D{});
        } else if (component_id == self.ids.mesh) {
            writeStructBytes(scratch, render.MeshInstance3D{});
        } else if (component_id == self.ids.sprite) {
            writeStructBytes(scratch, render.Sprite{});
        } else if (component_id == self.ids.tilemap) {
            writeStructBytes(scratch, render.TilemapRenderer{ .tilemap = 0, .texture = .{} });
        } else if (component_id == self.ids.terrain) {
            writeStructBytes(scratch, render.Terrain3D{});
        } else if (component_id == self.ids.sdf) {
            writeStructBytes(scratch, render.Sdf3D{});
        } else if (component_id == self.ids.voxel) {
            writeStructBytes(scratch, render.Voxel3D{});
        } else if (component_id == self.ids.material3d) {
            writeStructBytes(scratch, render.Material3D{});
        } else if (component_id == self.ids.light3d) {
            writeStructBytes(scratch, render.Light3D{});
        } else if (component_id == self.ids.ui_root) {
            writeStructBytes(scratch, ui_components.Root{});
        } else if (component_id == self.ids.ui_root3d) {
            writeStructBytes(scratch, ui_components.Root3D{});
        } else if (component_id == self.ids.ui_layout) {
            writeStructBytes(scratch, ui_components.Layout{});
        } else if (component_id == self.ids.ui_style) {
            writeStructBytes(scratch, ui_components.Style{});
        } else if (component_id == self.ids.ui_text) {
            writeStructBytes(scratch, ui_components.Text{});
        } else if (component_id == self.ids.ui_image) {
            writeStructBytes(scratch, ui_components.Image{});
        } else if (component_id == self.ids.ui_button) {
            writeStructBytes(scratch, ui_components.Button{});
        } else if (component_id == self.ids.ui_toggle) {
            writeStructBytes(scratch, ui_components.Toggle{});
        } else if (component_id == self.ids.ui_range) {
            writeStructBytes(scratch, ui_components.Range{});
        } else if (component_id == self.ids.ui_text_input) {
            writeStructBytes(scratch, ui_components.TextInput{});
        } else if (component_id == self.ids.ui_scroll) {
            writeStructBytes(scratch, ui_components.Scroll{});
        } else if (component_id == self.ids.ui_splitter) {
            writeStructBytes(scratch, ui_components.Splitter{});
        } else if (component_id == self.ids.ui_joystick) {
            writeStructBytes(scratch, ui_components.Joystick{});
        } else if (component_id == self.ids.collision_box3d) {
            writeStructBytes(scratch, collision_mod.BoxCollider3D{});
        } else if (component_id == self.ids.collision_sphere3d) {
            writeStructBytes(scratch, collision_mod.SphereCollider3D{});
        } else if (component_id == self.ids.collision_box2d) {
            writeStructBytes(scratch, collision_mod.BoxCollider2D{});
        } else if (component_id == self.ids.collision_character3d) {
            writeStructBytes(scratch, collision_mod.CharacterController3D{});
        } else if (component_id == self.ids.animation_animator) {
            writeStructBytes(scratch, animation_mod.Animator{});
        }
    }
};

fn appendUnique(list: *ArrayList(ComponentId), allocator: Allocator, id: ComponentId) !void {
    for (list.items) |existing| {
        if (existing == id) return;
    }
    try list.append(allocator, id);
}

fn containsComponentId(items: []const ComponentId, id: ComponentId) bool {
    for (items) |existing| {
        if (existing == id) return true;
    }
    return false;
}

fn hasAuthoredComponent(spec: *const RuntimeNodeSpec, name: []const u8) bool {
    for (spec.components) |comp| {
        if (std.mem.eql(u8, comp.name, name)) return true;
    }
    return false;
}

fn is2DKind(kind: scene_document.NodeKind) bool {
    return kind == .camera2d or kind == .sprite or kind == .tilemap;
}

fn leafPath(path: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, path, '/')) |index| return path[index + 1 ..];
    return path;
}

fn writeStructBytes(scratch: []u8, value: anytype) void {
    @memset(scratch, 0);
    const T = @TypeOf(value);
    if (scratch.len < @sizeOf(T)) return;
    const src: [*]const u8 = @ptrCast(&value);
    @memcpy(scratch[0..@sizeOf(T)], src[0..@sizeOf(T)]);
}

fn setTransform3D(spec: *RuntimeNodeSpec, transform: model.Transform) void {
    spec.transform3d = .{
        .position = transform.position,
        .rotation = math.Quat.fromEulerDegrees(transform.rotation_degrees),
    };
    spec.transform2d = null;
    spec.scale = transform.scale;
    spec.has_scale = !isUnitScale(transform.scale);
    spec.is_2d = false;
}

fn setTransform2D(spec: *RuntimeNodeSpec, transform: model.Transform) void {
    spec.transform2d = .{
        .position = .{ transform.position[0], transform.position[1] },
        .rotation_radians = transform.rotation_degrees[2] * std.math.pi / 180.0,
        .scale = .{ transform.scale[0], transform.scale[1] },
    };
    spec.transform3d = null;
    spec.is_2d = true;
}

fn combineTransforms(spec: *RuntimeNodeSpec, placement: model.Transform, local: model.Transform) void {
    const placement_rotation = math.Quat.fromEulerDegrees(placement.rotation_degrees);
    const local_rotation = math.Quat.fromEulerDegrees(local.rotation_degrees);
    const scaled_local = [3]f32{
        local.position[0] * placement.scale[0],
        local.position[1] * placement.scale[1],
        local.position[2] * placement.scale[2],
    };
    const rotated = placement_rotation.rotate(scaled_local);
    spec.transform3d = .{
        .position = .{
            placement.position[0] + rotated[0],
            placement.position[1] + rotated[1],
            placement.position[2] + rotated[2],
        },
        .rotation = placement_rotation.multiply(local_rotation).normalized(),
    };
    spec.transform2d = null;
    spec.scale = .{
        placement.scale[0] * local.scale[0],
        placement.scale[1] * local.scale[1],
        placement.scale[2] * local.scale[2],
    };
    spec.has_scale = !isUnitScale(spec.scale);
    spec.is_2d = false;
}

fn isUnitScale(scale: [3]f32) bool {
    return scale[0] == 1 and scale[1] == 1 and scale[2] == 1;
}

fn normalizeGeneratedComponents(temp: Allocator, source: []const model.GeneratedComponent) ![]const RuntimeComponent {
    if (source.len == 0) return &.{};
    const result = try temp.alloc(RuntimeComponent, source.len);
    for (source, 0..) |comp, index| {
        const fields = try temp.alloc(RuntimeField, comp.fields.len);
        for (comp.fields, 0..) |field, field_index| {
            fields[field_index] = .{ .name = field.name, .value = field.value };
        }
        result[index] = .{ .name = comp.name, .fields = fields };
    }
    return result;
}

fn normalizeResolvedComponents(temp: Allocator, source: []const model.ResolvedComponent) ![]const RuntimeComponent {
    if (source.len == 0) return &.{};
    const result = try temp.alloc(RuntimeComponent, source.len);
    for (source, 0..) |comp, index| {
        const fields = try temp.alloc(RuntimeField, comp.fields.len);
        for (comp.fields, 0..) |field, field_index| {
            fields[field_index] = .{ .name = field.name, .value = field.value };
        }
        result[index] = .{ .name = comp.name, .fields = fields };
    }
    return result;
}

const testing = std.testing;

const box_specs = [_]model.ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 2.0 } },
};
fn boxGenerator(allocator: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    const width: f32 = @floatCast(params.float("width"));
    const child_fields = try allocator.dupe(model.FieldValue, &.{
        .{ .name = "on", .value = .{ .boolean = true } },
        .{ .name = "level", .value = .{ .u64 = 4 } },
    });
    const child_components = try allocator.dupe(model.GeneratedComponent, &.{
        .{ .name = "test.Switch", .fields = child_fields },
    });
    const children = try allocator.dupe(model.GeneratedNode, &.{
        .{ .key = "body", .local = .{ .scale = .{ width, 1, 1 } }, .material = "wood" },
        .{ .key = "switch", .components = child_components },
    });
    return .{ .key = "", .children = children };
}
const box_definition = model.Definition{ .name = "bridge-box", .specs = &box_specs, .generate = boxGenerator };
const bridge_definitions = [_]model.Definition{box_definition};

const Switch = struct { on: bool, level: u32 };
const ScriptMarker = struct { name: [16]u8 = @splat(0) };

const TestBinder = struct {
    attached: usize = 0,
    detached: usize = 0,
};

fn testAttach(userdata: ?*anyopaque, world: *World, entity: Entity, name: []const u8) anyerror!void {
    const state: *TestBinder = @ptrCast(@alignCast(userdata.?));
    state.attached += 1;
    var marker = ScriptMarker{};
    const length = @min(name.len, marker.name.len);
    @memcpy(marker.name[0..length], name[0..length]);
    try world.set(entity, marker);
}

fn testDetach(userdata: ?*anyopaque, _: *World, _: Entity) anyerror!void {
    const state: *TestBinder = @ptrCast(@alignCast(userdata.?));
    state.detached += 1;
}

test "scene bridge reconciles plain nodes, transforms, components, hierarchy, and scripts" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Switch, "test.Switch");
    _ = try world.registerComponent(ScriptMarker, "test.ScriptMarker");
    var binder_state = TestBinder{};
    var scene_runtime = try SceneRuntime.init(testing.allocator, &world, &bridge_definitions, .{
        .userdata = &binder_state,
        .attach = testAttach,
        .detach = testDetach,
    });
    defer scene_runtime.deinit();

    var document = scene_document.SceneDocument.init(testing.allocator);
    defer document.deinit();
    const root_id = Id.fromWords(30, 1);
    const camera_id = Id.fromWords(30, 2);
    const mesh_id = Id.fromWords(30, 3);
    const ref_id = Id.fromWords(30, 4);
    try document.addNode(.{ .id = root_id, .name = "Root", .kind = .group });
    try document.addNode(.{
        .id = camera_id,
        .parent = root_id,
        .name = "Camera",
        .kind = .camera3d,
        .transform = .{ .position = .{ 1, 2, 3 }, .rotation_degrees = .{ 0, 90, 0 } },
        .script = "camera_script",
        .components = &.{.{
            .name = "render.Camera3D",
            .fields = &.{.{ .name = "fov_degrees", .value = .{ .f32 = 62 } }},
        }},
    });
    try document.addNode(.{
        .id = mesh_id,
        .parent = root_id,
        .name = "Crate",
        .kind = .mesh,
        .transform = .{ .position = .{ -2, 0.5, 1 }, .scale = .{ 2, 3, 4 } },
        .visible = false,
        .components = &.{
            .{
                .name = "render.MeshInstance3D",
                .fields = &.{.{ .name = "layer_mask", .value = .{ .u64 = 2 } }},
            },
            .{
                .name = "render.Shear3D",
                .fields = &.{.{ .name = "shear", .value = .{ .bytes = std.mem.sliceAsBytes(&[_]f32{ 0.25, 0, 0, 0, 0, 0 }) } }},
            },
        },
    });
    try document.addNode(.{ .id = ref_id, .name = "Reference", .kind = .reference_image });

    const first = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 3), first.spawned);
    try testing.expectEqual(@as(usize, 3), world.entityCount());
    try testing.expectEqual(@as(usize, 1), binder_state.attached);

    const root_entity = scene_runtime.entityFor(root_id).?;
    const camera_entity = scene_runtime.entityFor(camera_id).?;
    const mesh_entity = scene_runtime.entityFor(mesh_id).?;
    try testing.expect(scene_runtime.entityFor(ref_id) == null);
    try testing.expect(world.parentOf(camera_entity).?.eql(root_entity));
    try testing.expect(world.parentOf(mesh_entity).?.eql(root_entity));

    const camera_transform = world.get(camera_entity, render.Transform3D).?;
    try testing.expect(camera_transform.position[0] == 1);
    const turned = camera_transform.rotation.rotate(.{ 1, 0, 0 });
    try testing.expectApproxEqAbs(@as(f32, 0), turned[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0), turned[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -1), turned[2], 0.0001);
    try testing.expectEqual(@as(f32, 62), world.get(camera_entity, render.Camera3D).?.fov_degrees);

    const mesh_scale = world.get(mesh_entity, render.Scale3D).?.scale;
    try testing.expectEqual(@as(f32, 2), mesh_scale[0]);
    try testing.expectEqual(@as(f32, 3), mesh_scale[1]);
    try testing.expectEqual(@as(f32, 4), mesh_scale[2]);
    try testing.expectEqual(@as(f32, 0.25), world.get(mesh_entity, render.Shear3D).?.shear[0]);
    try testing.expect(!world.get(mesh_entity, Visibility).?.visible);

    const camera_marker = world.get(camera_entity, ScriptMarker).?;
    try testing.expectEqualStrings("camera_script", std.mem.sliceTo(&camera_marker.name, 0));

    const second = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 0), second.spawned);
    try testing.expectEqual(@as(usize, 0), second.updated);
    try testing.expectEqual(@as(usize, 3), second.unchanged);
}

test "scene bridge syncDocuments overlays a room and releases it without touching root entities" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(ScriptMarker, "test.ScriptMarker");
    var binder_state = TestBinder{};
    var scene_runtime = try SceneRuntime.init(testing.allocator, &world, &bridge_definitions, .{
        .userdata = &binder_state,
        .attach = testAttach,
        .detach = testDetach,
    });
    defer scene_runtime.deinit();

    var root_doc = scene_document.SceneDocument.init(testing.allocator);
    defer root_doc.deinit();
    const root_id = Id.fromWords(70, 1);
    try root_doc.addNode(.{ .id = root_id, .name = "Persistent", .kind = .group });

    var room_a = scene_document.SceneDocument.init(testing.allocator);
    defer room_a.deinit();
    const room_a_id = Id.fromWords(70, 2);
    try room_a.addNode(.{ .id = room_a_id, .name = "Room A", .kind = .group, .script = "probe_a" });

    var room_b = scene_document.SceneDocument.init(testing.allocator);
    defer room_b.deinit();
    const room_b_id = Id.fromWords(70, 3);
    try room_b.addNode(.{ .id = room_b_id, .name = "Room B", .kind = .group, .script = "probe_b" });

    _ = try scene_runtime.syncDocuments(&root_doc, null);
    try testing.expectEqual(@as(usize, 1), world.entityCount());
    const root_entity = scene_runtime.entityFor(root_id).?;

    _ = try scene_runtime.syncDocuments(&root_doc, &room_a);
    try testing.expectEqual(@as(usize, 2), world.entityCount());
    try testing.expect(world.isAlive(root_entity));
    const room_a_entity = scene_runtime.entityFor(room_a_id).?;
    try testing.expect(world.isAlive(room_a_entity));
    try testing.expectEqual(@as(usize, 1), binder_state.attached);

    _ = try scene_runtime.syncDocuments(&root_doc, &room_b);
    try testing.expectEqual(@as(usize, 2), world.entityCount());
    try testing.expect(world.isAlive(root_entity));
    try testing.expect(!world.isAlive(room_a_entity));
    const room_b_entity = scene_runtime.entityFor(room_b_id).?;
    try testing.expect(world.isAlive(room_b_entity));
    try testing.expectEqual(@as(usize, 2), binder_state.attached);
    try testing.expectEqual(@as(usize, 1), binder_state.detached);

    _ = try scene_runtime.syncDocuments(&root_doc, null);
    try testing.expectEqual(@as(usize, 1), world.entityCount());
    try testing.expect(world.isAlive(root_entity));
    try testing.expect(!world.isAlive(room_b_entity));
    try testing.expectEqual(@as(usize, 2), binder_state.detached);

    var duplicate_doc = scene_document.SceneDocument.init(testing.allocator);
    defer duplicate_doc.deinit();
    try duplicate_doc.addNode(.{ .id = root_id, .name = "Colliding Room", .kind = .group });
    try testing.expectError(error.DuplicateNodeId, scene_runtime.syncDocuments(&root_doc, &duplicate_doc));
    try testing.expectEqual(@as(usize, 1), world.entityCount());
    try testing.expect(world.isAlive(root_entity));
}

test "scene bridge expands model instances, applies overrides, and updates incrementally" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Switch, "test.Switch");
    var scene_runtime = try SceneRuntime.init(testing.allocator, &world, &bridge_definitions, .{});
    defer scene_runtime.deinit();

    var document = scene_document.SceneDocument.init(testing.allocator);
    defer document.deinit();
    const root_id = Id.fromWords(40, 1);
    const model_node_id = Id.fromWords(40, 2);
    const instance_id = Id.fromWords(40, 3);
    try document.addNode(.{ .id = root_id, .name = "World", .kind = .group });
    try document.addModelInstance(instance_id, &box_definition, &.{
        .{ .name = "width", .value = .{ .float = 3.5 } },
    });
    try document.models.setFieldOverride(instance_id, "switch", "test.Switch", "level", .{ .u64 = 9 });
    try document.addNode(.{
        .id = model_node_id,
        .parent = root_id,
        .name = "Bridge Box",
        .kind = .model_instance,
        .model_instance = instance_id,
        .transform = .{
            .position = .{ 10, 0, 0 },
            .rotation_degrees = .{ 0, 90, 0 },
        },
    });

    const first = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 4), first.spawned);
    try testing.expectEqual(@as(usize, 4), world.entityCount());

    const root_entity = scene_runtime.entityFor(root_id).?;
    const model_root = scene_runtime.entityFor(model_node_id).?;
    const body_id = Id.derive(model_node_id, "body");
    const switch_id = Id.derive(model_node_id, "switch");
    const body_entity = scene_runtime.entityFor(body_id).?;
    const switch_entity = scene_runtime.entityFor(switch_id).?;

    try testing.expect(world.parentOf(model_root).?.eql(root_entity));
    try testing.expect(world.parentOf(body_entity).?.eql(model_root));
    try testing.expect(world.parentOf(switch_entity).?.eql(model_root));
    try testing.expectEqual(@as(f32, 10), world.get(model_root, render.Transform3D).?.position[0]);
    try testing.expectEqual(@as(f32, 3.5), world.get(body_entity, render.Scale3D).?.scale[0]);
    try testing.expectEqualStrings("wood", world.get(body_entity, scene.MaterialName).?.asSlice());
    try testing.expectEqual(@as(u32, 9), world.get(switch_entity, Switch).?.level);
    try testing.expectEqualStrings("Bridge Box", world.get(model_root, SceneName).?.asSlice());

    const same = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 0), same.spawned);
    try testing.expectEqual(@as(usize, 0), same.updated);
    try testing.expectEqual(@as(usize, 4), same.unchanged);

    try document.models.setFieldOverride(instance_id, "switch", "test.Switch", "level", .{ .u64 = 12 });
    const updated = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 1), updated.updated);
    try testing.expectEqual(@as(usize, 3), updated.unchanged);
    try testing.expectEqual(@as(u32, 12), world.get(switch_entity, Switch).?.level);

    try document.setNodeTransform(model_node_id, .{ .position = .{ 20, 1, 0 } });
    const moved = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 1), moved.updated);
    try testing.expectEqual(@as(f32, 20), world.get(model_root, render.Transform3D).?.position[0]);
    try testing.expectEqual(@as(f32, 1), world.get(model_root, render.Transform3D).?.position[1]);

    // Removing the model instance node despawns its expanded entity subtree.
    try testing.expectEqual(@as(usize, 1), document.removeNode(model_node_id));
    const removed = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 3), removed.despawned);
    try testing.expectEqual(@as(usize, 1), world.entityCount());
    try testing.expect(scene_runtime.entityFor(body_id) == null);
}

test "scene bridge handles 2D transforms, component removal, script detach, and missing binder" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(ScriptMarker, "test.ScriptMarker");
    var binder_state = TestBinder{};
    var scene_runtime = try SceneRuntime.init(testing.allocator, &world, &bridge_definitions, .{
        .userdata = &binder_state,
        .attach = testAttach,
        .detach = testDetach,
    });
    defer scene_runtime.deinit();

    var document = scene_document.SceneDocument.init(testing.allocator);
    defer document.deinit();
    const camera_id = Id.fromWords(50, 1);
    const mesh_id = Id.fromWords(50, 2);
    try document.addNode(.{
        .id = camera_id,
        .name = "2D Camera",
        .kind = .camera2d,
        .transform = .{
            .position = .{ 2, 3, 0 },
            .rotation_degrees = .{ 0, 0, 90 },
            .scale = .{ 2, 1, 1 },
        },
        .components = &.{.{
            .name = "render.Camera2D",
            .fields = &.{.{ .name = "half_height", .value = .{ .f32 = 8 } }},
        }},
    });
    try document.addNode(.{
        .id = mesh_id,
        .name = "Shear Cube",
        .kind = .mesh,
        .components = &.{.{
            .name = "render.Shear3D",
            .fields = &.{.{ .name = "shear", .value = .{ .bytes = std.mem.sliceAsBytes(&[_]f32{ 0.1, 0, 0, 0, 0, 0 }) } }},
        }},
    });
    try document.setNodeScript(mesh_id, "jelly_script");

    const first = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 2), first.spawned);
    try testing.expectEqual(@as(usize, 1), binder_state.attached);

    const camera_entity = scene_runtime.entityFor(camera_id).?;
    const camera_transform = world.get(camera_entity, render.Transform2D).?;
    try testing.expectEqual(@as(f32, 2), camera_transform.position[0]);
    try testing.expectEqual(@as(f32, 3), camera_transform.position[1]);
    try testing.expectApproxEqAbs(std.math.pi * 0.5, camera_transform.rotation_radians, 0.0001);
    try testing.expectEqual(@as(f32, 2), camera_transform.scale[0]);
    try testing.expect(world.get(camera_entity, render.Transform3D) == null);
    try testing.expectEqual(@as(f32, 8), world.get(camera_entity, render.Camera2D).?.half_height);

    const mesh_entity = scene_runtime.entityFor(mesh_id).?;
    try testing.expectEqual(@as(f32, 0.1), world.get(mesh_entity, render.Shear3D).?.shear[0]);
    try testing.expect(world.get(mesh_entity, ScriptMarker) != null);

    // Remove the authored shear component and script: runtime components/script follow.
    try testing.expect(try document.clearNodeField(mesh_id, "render.Shear3D", "shear"));
    try document.setNodeScript(mesh_id, null);
    const second = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 1), second.updated);
    try testing.expect(world.get(mesh_entity, render.Shear3D) == null);
    try testing.expectEqual(@as(usize, 1), binder_state.detached);
    try testing.expect(world.has(mesh_entity, ScriptMarker));

    // A portrait window switch to 2D transforms and back is handled by stale component removal.
    try document.setNodeTransform(camera_id, .{ .position = .{ 5, 6, 0 } });
    _ = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(f32, 5), world.get(camera_entity, render.Transform2D).?.position[0]);

    try document.setNodeVisible(camera_id, false);
    _ = try scene_runtime.sync(&document);
    try testing.expect(!world.get(camera_entity, Visibility).?.visible);

    // A script node without a binder is rejected before partial scene changes leak.
    var document_b = scene_document.SceneDocument.init(testing.allocator);
    defer document_b.deinit();
    try document_b.addNode(.{ .id = Id.fromWords(51, 1), .name = "Scripted", .kind = .script, .script = "needs_binder" });
    var world_b = World.init(testing.allocator);
    defer world_b.deinit();
    var runtime_b = try SceneRuntime.init(testing.allocator, &world_b, &bridge_definitions, .{});
    defer runtime_b.deinit();
    try testing.expectError(error.MissingScriptBinder, runtime_b.sync(&document_b));
}

fn demoScriptAttach(_: ?*anyopaque, _: *World, _: Entity, _: []const u8) anyerror!void {}
fn demoScriptDetach(_: ?*anyopaque, _: *World, _: Entity) anyerror!void {}

test "ui demo scene syncs through the scene runtime bridge" {
    const path = "apps/editor/project/scenes/ui_demo.scene";
    const max_file_bytes: usize = 32 * 1024 * 1024;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(max_file_bytes));
    defer testing.allocator.free(bytes);
    var document = try scene_document.decode(testing.allocator, bytes, &.{});
    defer document.deinit();

    var world = World.init(testing.allocator);
    defer world.deinit();
    var scene_runtime = try SceneRuntime.init(testing.allocator, &world, &.{}, .{
        .attach = demoScriptAttach,
        .detach = demoScriptDetach,
    });
    defer scene_runtime.deinit();

    const stats = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 21), stats.spawned);
    try testing.expectEqual(@as(usize, 21), world.entityCount());

    // "HUD Panel" must be parented under "UI Root", and the runtime must resolve
    // ui.Bounds (runtime-only) on the HUD Panel entity.
    var root_id: ?Id = null;
    var panel_id: ?Id = null;
    var label_id: ?Id = null;
    var icon_id: ?Id = null;
    var button_id: ?Id = null;
    var toggle_id: ?Id = null;
    var range_id: ?Id = null;
    var input_id: ?Id = null;
    var scroll_id: ?Id = null;
    var splitter_id: ?Id = null;
    for (document.nodes.items) |node| {
        if (std.mem.eql(u8, node.name, "UI Root")) root_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Panel")) panel_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Label")) label_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Icon")) icon_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Button")) button_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Toggle")) toggle_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Range")) range_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Input")) input_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Scroll")) scroll_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Splitter")) splitter_id = node.id;
    }
    try testing.expect(root_id != null);
    try testing.expect(panel_id != null);
    try testing.expect(label_id != null);
    try testing.expect(icon_id != null);
    try testing.expect(button_id != null);
    try testing.expect(toggle_id != null);
    try testing.expect(range_id != null);
    try testing.expect(input_id != null);
    try testing.expect(scroll_id != null);
    try testing.expect(splitter_id != null);
    const root_entity = scene_runtime.entityFor(root_id.?) orelse return error.MissingRootEntity;
    const panel_entity = scene_runtime.entityFor(panel_id.?) orelse return error.MissingPanelEntity;
    const label_entity = scene_runtime.entityFor(label_id.?) orelse return error.MissingLabelEntity;
    const icon_entity = scene_runtime.entityFor(icon_id.?) orelse return error.MissingIconEntity;
    const button_entity = scene_runtime.entityFor(button_id.?) orelse return error.MissingButtonEntity;
    const toggle_entity = scene_runtime.entityFor(toggle_id.?) orelse return error.MissingToggleEntity;
    const range_entity = scene_runtime.entityFor(range_id.?) orelse return error.MissingRangeEntity;
    const input_entity = scene_runtime.entityFor(input_id.?) orelse return error.MissingInputEntity;
    const scroll_entity = scene_runtime.entityFor(scroll_id.?) orelse return error.MissingScrollEntity;
    const splitter_entity = scene_runtime.entityFor(splitter_id.?) orelse return error.MissingSplitterEntity;
    try testing.expect(world.has(button_entity, ui_components.Button));
    try testing.expect(world.has(toggle_entity, ui_components.Toggle));
    try testing.expect(world.has(range_entity, ui_components.Range));
    try testing.expect(world.has(input_entity, ui_components.TextInput));
    try testing.expect(world.has(scroll_entity, ui_components.Scroll));
    try testing.expect(world.has(splitter_entity, ui_components.Splitter));
    const parent = world.parentOf(panel_entity) orelse return error.MissingPanelParent;
    try testing.expect(parent.eql(root_entity));
    try testing.expect(world.parentOf(label_entity).?.eql(panel_entity));
    try testing.expect(world.parentOf(icon_entity).?.eql(panel_entity));
    const bounds_id = world.componentIdByName("ui.Bounds") orelse return error.MissingBoundsId;
    try testing.expect(world.getWithId(panel_entity, bounds_id) != null);

    // Engine-level HUD smoke (runs in `zig build test`, no SDL/UI-toolkit dependency): layout
    // measures text and images, reflows absolute children, and produces the shared draw list.
    const font_path = "apps/editor/assets/LatoLatin-Regular.ttf";
    const font_bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, font_path, testing.allocator, .limited(8 * 1024 * 1024));
    defer testing.allocator.free(font_bytes);
    var fonts = try @import("ui/text.zig").FontProvider.init(testing.allocator, font_bytes);
    defer fonts.deinit();
    var textures = @import("ui/texture.zig").TextureProvider.init(testing.allocator);
    defer textures.deinit();
    try textures.register(@import("ui/texture.zig").idFromName("reference"), 64, 64, .{ .id = 9 });
    const ui_world = @import("ui/world.zig");
    _ = try ui_world.updateWithProviders(testing.allocator, &world, .{ .width = 640, .height = 360 }, .{
        .fonts = &fonts,
        .textures = &textures,
    });
    const root_bounds = world.get(root_entity, ui_components.Bounds).?;
    const panel_bounds = world.get(panel_entity, ui_components.Bounds).?;
    const label_bounds = world.get(label_entity, ui_components.Bounds).?;
    const icon_bounds = world.get(icon_entity, ui_components.Bounds).?;
    try testing.expect(root_bounds.laid_out and root_bounds.visible);
    try testing.expectApproxEqAbs(@as(f32, 640), root_bounds.rect.width, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 420), panel_bounds.rect.width, 0.01);
    try testing.expect(label_bounds.rect.width > 0 and label_bounds.rect.height > 0);
    try testing.expectApproxEqAbs(panel_bounds.rect.right() - 12 - 48, icon_bounds.rect.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 12), icon_bounds.rect.y, 0.01);
    try testing.expect(world.get(button_entity, ui_components.Bounds).?.rect.width > 0);
    try testing.expect(world.get(input_entity, ui_components.Bounds).?.rect.height > 0);

    var ui_input = @import("ui/input.zig").InputState.init(testing.allocator);
    defer ui_input.deinit();
    var draw_list = try @import("ui/renderer.zig").buildDrawList(testing.allocator, &world, .{
        .dp_ratio = 1,
        .fonts = &fonts,
        .textures = &textures,
        .input = &ui_input,
    });
    defer draw_list.deinit();
    try testing.expect(draw_list.shapeCount() >= 8);
    try testing.expectEqual(@as(usize, 1), draw_list.imageCount());
    try testing.expect(draw_list.textCount() >= 8);
    try testing.expect(draw_list.glyphs.items.len >= 40);

    // Snapshot restore rebuilds identical bounds/draw output from authoritative components;
    // ui.Bounds never enters the snapshot.
    const snapshot = @import("ecs/snapshot.zig");
    const snapshot_bytes = try snapshot.encode(testing.allocator, &world);
    defer testing.allocator.free(snapshot_bytes);
    var restored = World.init(testing.allocator);
    defer restored.deinit();
    var restored_runtime = try SceneRuntime.init(testing.allocator, &restored, &.{}, .{});
    defer restored_runtime.deinit();
    try snapshot.decode(testing.allocator, &restored, snapshot_bytes);
    try testing.expect(restored.get(root_entity, ui_components.Bounds) == null);
    try testing.expect(restored.get(label_entity, ui_components.Text) != null);
    try testing.expect(restored.get(icon_entity, ui_components.Image) != null);
    _ = try ui_world.updateWithProviders(testing.allocator, &restored, .{ .width = 640, .height = 360 }, .{
        .fonts = &fonts,
        .textures = &textures,
    });
    const restored_label = restored.get(label_entity, ui_components.Bounds).?;
    try testing.expectEqual(label_bounds.rect, restored_label.rect);
    try testing.expectEqual(icon_bounds.rect, restored.get(icon_entity, ui_components.Bounds).?.rect);
}

test "scene bridge expands prefab instances with overrides and hides prefab bookkeeping" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(Switch, "test.Switch");

    var source = try prefab.Source.init(testing.allocator, "box", "prefabs/box.lprefab");
    const src_root = Id.fromWords(0xB001, 1);
    const src_child = Id.fromWords(0xB001, 2);
    const src_added = Id.fromWords(0xB001, 3);
    try source.document.setName("box");
    try source.document.addNode(.{ .id = src_root, .name = "Box Root", .kind = .group });
    var child_fields = [_]model.FieldValue{
        .{ .name = "level", .value = .{ .u64 = 4 } },
    };
    var child_components = [_]model.GeneratedComponent{
        .{ .name = "test.Switch", .fields = &child_fields },
    };
    try source.document.addNode(.{
        .id = src_child,
        .parent = src_root,
        .name = "Box Child",
        .kind = .mesh,
        .transform = .{ .position = .{ 1, 0, 0 } },
        .components = &child_components,
    });
    const sources = [_]prefab.Source{source};
    defer source.deinit(testing.allocator);

    var document = scene_document.SceneDocument.init(testing.allocator);
    defer document.deinit();
    const scene_root = Id.fromWords(0xB001, 10);
    const instance_id = Id.fromWords(0xB001, 11);
    try document.addNode(.{ .id = scene_root, .name = "World", .kind = .group });
    try document.addNode(.{
        .id = instance_id,
        .parent = scene_root,
        .name = "Box Instance",
        .kind = .prefab_instance,
        .prefab_asset = "box",
        .transform = .{ .position = .{ 10, 2, 0 } },
    });
    try document.prefabs.setAssetName(instance_id, "box");
    try document.prefabs.setTransformOverride(instance_id, src_child, .{ .position = .{ 2, 0, 0 } });
    try document.prefabs.setComponentFieldOverride(instance_id, src_child, "test.Switch", "level", .{ .u64 = 9 });
    const added_node = scene_document.SceneNode{
        .id = src_added,
        .parent = src_root,
        .name = "Box Added",
        .kind = .group,
        .transform = .{ .position = .{ 3, 0, 0 } },
    };
    try document.prefabs.addChild(instance_id, "box", added_node);

    var scene_runtime = try SceneRuntime.init(testing.allocator, &world, &bridge_definitions, .{});
    defer scene_runtime.deinit();
    scene_runtime.prefabs = &sources;

    const first = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 4), first.spawned);
    try testing.expectEqual(@as(usize, 4), world.entityCount());
    const world_entity = scene_runtime.entityFor(scene_root).?;
    const root_entity = scene_runtime.entityFor(instance_id).?;
    const child_runtime = Id.derive(instance_id, &src_child.toHex());
    const added_runtime = Id.derive(instance_id, &src_added.toHex());
    const child_entity = scene_runtime.entityFor(child_runtime).?;
    const added_entity = scene_runtime.entityFor(added_runtime).?;
    try testing.expect(world.parentOf(root_entity).?.eql(world_entity));
    try testing.expect(world.parentOf(child_entity).?.eql(root_entity));
    try testing.expect(world.parentOf(added_entity).?.eql(root_entity));
    try testing.expectApproxEqAbs(@as(f32, 10), world.get(root_entity, render.Transform3D).?.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 12), world.get(child_entity, render.Transform3D).?.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 13), world.get(added_entity, render.Transform3D).?.position[0], 0.001);
    try testing.expectEqual(@as(u32, 9), world.get(child_entity, Switch).?.level);
    try testing.expect(world.componentIdByName("prefab.override") == null);
    try testing.expect(world.componentIdByName("loomis.prefab.Override") == null);

    const second = try scene_runtime.sync(&document);
    try testing.expectEqual(@as(usize, 0), second.spawned);
    try testing.expectEqual(@as(usize, 0), second.updated);
    try testing.expectEqual(@as(usize, 4), second.unchanged);
}

test "scene bridge spawns prefabs at runtime and clears them on overlay sync" {
    var world = World.init(testing.allocator);
    defer world.deinit();

    var source = try prefab.Source.init(testing.allocator, "spark", "prefabs/spark.lprefab");
    const src_root = Id.fromWords(0xB002, 1);
    const src_child = Id.fromWords(0xB002, 2);
    try source.document.setName("spark");
    try source.document.addNode(.{ .id = src_root, .name = "Spark Root", .kind = .group });
    try source.document.addNode(.{
        .id = src_child,
        .parent = src_root,
        .name = "Spark Child",
        .kind = .group,
        .transform = .{ .position = .{ 1, 0, 0 } },
    });
    const sources = [_]prefab.Source{source};
    defer source.deinit(testing.allocator);

    var empty_doc = scene_document.SceneDocument.init(testing.allocator);
    defer empty_doc.deinit();
    try empty_doc.setName("empty");

    var scene_runtime = try SceneRuntime.init(testing.allocator, &world, &bridge_definitions, .{});
    defer scene_runtime.deinit();
    scene_runtime.prefabs = &sources;

    _ = try scene_runtime.sync(&empty_doc);
    const first = try scene_runtime.spawnPrefab("spark", .{ 10, 2, 0 });
    try testing.expectEqual(@as(usize, 2), world.entityCount());
    try testing.expectApproxEqAbs(@as(f32, 10), world.get(first, render.Transform3D).?.position[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 2), world.get(first, render.Transform3D).?.position[1], 0.001);
    const first_child = world.parentOf(scene_runtime.entityFor(Id.derive(Id.fromWords(0xD1A70000, 1), &src_child.toHex())) orelse return error.MissingChildEntity).?;
    try testing.expect(first_child.eql(first));
    try testing.expectApproxEqAbs(@as(f32, 11), world.get(scene_runtime.entityFor(Id.derive(Id.fromWords(0xD1A70000, 1), &src_child.toHex())).?, render.Transform3D).?.position[0], 0.001);

    const second = try scene_runtime.spawnPrefab("spark", .{ 20, 3, 0 });
    try testing.expectEqual(@as(usize, 4), world.entityCount());
    try testing.expect(!second.eql(first));
    try testing.expectApproxEqAbs(@as(f32, 20), world.get(second, render.Transform3D).?.position[0], 0.001);

    // Room overlay sync owns runtime-spawned prefabs and removes them as stale mappings.
    _ = try scene_runtime.sync(&empty_doc);
    try testing.expectEqual(@as(usize, 0), world.entityCount());
    try testing.expect(!world.isAlive(first));
    try testing.expect(!world.isAlive(second));
    try testing.expectError(error.PrefabMissing, scene_runtime.spawnPrefab("missing", .{ 0, 0, 0 }));
}
