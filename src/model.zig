//! Parametric model documents and expansion.
//!
//! The document is authored state. Expanding an instance calls its generator with parameter
//! values and then replays stored overrides over the generated tree. Overrides target stable
//! semantic paths and are retained when their target disappears, so a later parameter change
//! that brings the target back also brings the user's customization back.
//!
//! This first slice handles generated nodes, typed scalar parameters, absolute field
//! overrides, removal, visibility, and orphan diagnostics. Nested instances, added children,
//! partial component reflection, and reconciliation into ECS build on this contract.

const std = @import("std");
const Id = @import("core/id.zig").Id;
const component = @import("ecs/component.zig");
pub const Value = component.Value;
const edits_mod = @import("edits.zig");
const DomainEdit = edits_mod.DomainEdit;
const EditLayer = edits_mod.EditLayer;

const Allocator = std.mem.Allocator;

pub const ParamValue = union(enum) {
    float: f64,
    int: i64,
    boolean: bool,

    pub fn asFloat(self: ParamValue) f64 {
        return switch (self) {
            .float => |value| value,
            .int => |value| @floatFromInt(value),
            .boolean => |value| if (value) 1.0 else 0.0,
        };
    }

    pub fn eql(self: ParamValue, other: ParamValue) bool {
        return switch (self) {
            .float => |value| other == .float and other.float == value,
            .int => |value| other == .int and other.int == value,
            .boolean => |value| other == .boolean and other.boolean == value,
        };
    }
};

pub const ParamKind = enum {
    float,
    int,
    boolean,
};

pub const ParamSpec = struct {
    name: []const u8,
    kind: ParamKind,
    default: ParamValue,
};

pub const ParamAssignment = struct {
    name: []const u8,
    value: ParamValue,
};

pub const Params = struct {
    specs: []const ParamSpec,
    values: []const ParamValue,
    /// Sparse domain edits stored on the owning instance, grouped into named layers in
    /// document order. Generators apply these over their procedural base values.
    edit_layers: []const EditLayer = &.{},

    pub fn domainEdits(self: Params, layer_name: []const u8) []const DomainEdit {
        for (self.edit_layers) |layer| {
            if (std.mem.eql(u8, layer.name, layer_name)) return layer.edits.items;
        }
        return &.{};
    }

    pub fn get(self: Params, name: []const u8) ?ParamValue {
        for (self.specs, 0..) |spec, index| {
            if (std.mem.eql(u8, spec.name, name)) return self.values[index];
        }
        return null;
    }

    pub fn float(self: Params, name: []const u8) f64 {
        return (self.get(name) orelse return 0.0).asFloat();
    }

    pub fn int(self: Params, name: []const u8) i64 {
        const value = self.get(name) orelse return 0;
        return switch (value) {
            .int => |number| number,
            .float => |number| @intFromFloat(number),
            .boolean => |flag| if (flag) 1 else 0,
        };
    }

    pub fn boolean(self: Params, name: []const u8) bool {
        const value = self.get(name) orelse return false;
        return switch (value) {
            .boolean => |flag| flag,
            .int => |number| number != 0,
            .float => |number| number != 0,
        };
    }
};

pub const Transform = struct {
    position: [3]f32 = .{ 0, 0, 0 },
    rotation_degrees: [3]f32 = .{ 0, 0, 0 },
    scale: [3]f32 = .{ 1, 1, 1 },

    pub fn eql(self: Transform, other: Transform) bool {
        return std.mem.eql(f32, &self.position, &other.position) and
            std.mem.eql(f32, &self.rotation_degrees, &other.rotation_degrees) and
            std.mem.eql(f32, &self.scale, &other.scale);
    }
};

/// A node returned by a generator. `key` is a semantic segment ("door", "walls/front" is
/// represented as nested keys "walls" then "front"), never an array position. The root node
/// uses an empty key.
/// One named field value supplied by a generator or override. The component schema supplies
/// offsets, types, and defaults at reconciliation time.
pub const FieldValue = struct {
    name: []const u8,
    value: Value,
};

pub const GeneratedComponent = struct {
    name: []const u8,
    fields: []const FieldValue = &.{},
};

pub const NestedInstance = struct {
    definition_name: []const u8,
    assignments: []const ParamAssignment = &.{},
};

pub const GeneratedNode = struct {
    key: []const u8,
    local: Transform = .{},
    material: []const u8 = "default",
    visible: bool = true,
    children: []const GeneratedNode = &.{},
    /// Reflected components emitted by the generator. Fields not present are zero-initialised
    /// in ECS component storage; generators normally provide the base fields they care about.
    components: []const GeneratedComponent = &.{},
    /// When present, this node is also an instance of another definition. The nested
    /// generator's root is treated as the instance node itself (its children and transforms
    /// are generated under this path); its children are expanded under this node's path.
    instance: ?NestedInstance = null,
};

pub const GenerateFn = *const fn (Allocator, Params) anyerror!GeneratedNode;
pub const GenerateContextFn = *const fn (Allocator, Params, ?*const anyopaque) anyerror!GeneratedNode;

pub const Definition = struct {
    name: []const u8,
    specs: []const ParamSpec,
    generate: GenerateFn,
    /// Optional data-driven generator with an opaque context pointer. When set it takes
    /// precedence over `generate`, allowing definitions parsed from project files to keep
    /// their own parsed node templates without global mutable state.
    contextual_generate: ?GenerateContextFn = null,
    context: ?*const anyopaque = null,
    /// Bump when generator output semantics change for otherwise identical inputs, so
    /// expansion caches do not reuse output produced by the previous implementation.
    version: u32 = 1,
};

fn generateNode(definition: *const Definition, allocator: Allocator, params: Params) !GeneratedNode {
    if (definition.contextual_generate) |generate| {
        return generate(allocator, params, definition.context);
    }
    return definition.generate(allocator, params);
}

pub fn findDefinition(definitions: []const Definition, name: []const u8) ?*const Definition {
    for (definitions) |*definition| {
        if (std.mem.eql(u8, definition.name, name)) return definition;
    }
    return null;
}

/// Absolute overrides for one stable node path. Missing fields keep their generated values.
/// `removed` suppresses the node and its descendants; the override stays stored.
pub const ComponentFieldOverride = struct {
    component: []const u8,
    field: []const u8,
    value: Value,
};

pub const NodeOverride = struct {
    local: ?Transform = null,
    material: ?[]const u8 = null,
    visible: ?bool = null,
    removed: bool = false,
    /// Partial component-field overrides applied after generator components are built.
    fields: []const ComponentFieldOverride = &.{},
};

pub const AddedChild = struct {
    /// Filled by the document from `addChild`'s parent_path argument.
    parent_path: []const u8 = "",
    key: []const u8,
    local: Transform = .{},
    material: []const u8 = "default",
    visible: bool = true,
    components: []const GeneratedComponent = &.{},
};

pub const Instance = struct {
    id: Id,
    definition_name: []const u8,
    values: []ParamValue,
    overrides: std.StringHashMapUnmanaged(NodeOverride) = .empty,
    additions: std.ArrayListUnmanaged(AddedChild) = .empty,
    edit_layers: std.ArrayListUnmanaged(EditLayer) = .empty,
};

pub const DocumentError = error{
    OutOfMemory,
    InstanceAlreadyExists,
    InstanceNotFound,
    UnknownParameter,
    InvalidParameterType,
    InvalidOverride,
    AddedChildExists,
    AddedChildNotFound,
};

/// Authored project data. It owns all values, override keys, and copied strings in an arena.
/// Expansion never mutates the document.
pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    instances: std.ArrayListUnmanaged(Instance) = .empty,

    pub fn init(backing_allocator: Allocator) Document {
        return .{ .arena = std.heap.ArenaAllocator.init(backing_allocator) };
    }

    pub fn deinit(self: *Document) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn addInstance(
        self: *Document,
        id: Id,
        definition: *const Definition,
        assignments: []const ParamAssignment,
    ) DocumentError!void {
        const allocator = self.arena.allocator();
        if (self.findInstanceMut(id) != null) return error.InstanceAlreadyExists;

        const values = try allocator.alloc(ParamValue, definition.specs.len);
        for (definition.specs, 0..) |spec, index| values[index] = spec.default;
        for (assignments) |assignment| {
            const index = findSpec(definition.specs, assignment.name) orelse return error.UnknownParameter;
            if (!valueMatchesKind(definition.specs[index].kind, assignment.value)) return error.InvalidParameterType;
            values[index] = assignment.value;
        }

        try self.instances.append(allocator, .{
            .id = id,
            // Own the definition name so project-definition hot reload can replace the
            // parsed definition arena without invalidating existing scene documents.
            .definition_name = try allocator.dupe(u8, definition.name),
            .values = values,
        });
    }

    pub fn setParam(
        self: *Document,
        instance_id: Id,
        definition: *const Definition,
        name: []const u8,
        value: ParamValue,
    ) DocumentError!void {
        const instance = self.findInstanceMut(instance_id) orelse return error.InstanceNotFound;
        const index = findSpec(definition.specs, name) orelse return error.UnknownParameter;
        if (!valueMatchesKind(definition.specs[index].kind, value)) return error.InvalidParameterType;
        instance.values[index] = value;
    }

    /// Store or replace an absolute override. Strings are copied into the document.
    pub fn setOverride(
        self: *Document,
        instance_id: Id,
        path: []const u8,
        override: NodeOverride,
    ) DocumentError!void {
        const allocator = self.arena.allocator();
        const instance = self.findInstanceMut(instance_id) orelse return error.InstanceNotFound;
        if (path.len != 0 and (path[0] == '/' or path[path.len - 1] == '/' or std.mem.indexOf(u8, path, "//") != null)) {
            return error.InvalidOverride;
        }

        var copied = override;
        if (override.material) |material| copied.material = try allocator.dupe(u8, material);
        if (override.fields.len != 0) {
            const fields = try allocator.alloc(ComponentFieldOverride, override.fields.len);
            for (override.fields, 0..) |field, index| {
                if (field.component.len == 0 or field.field.len == 0) return error.InvalidOverride;
                fields[index] = .{
                    .component = try allocator.dupe(u8, field.component),
                    .field = try allocator.dupe(u8, field.field),
                    .value = try copyValue(allocator, field.value),
                };
            }
            copied.fields = fields;
        }

        if (instance.overrides.getPtr(path)) |existing| {
            existing.* = copied;
            return;
        }
        const key = try allocator.dupe(u8, path);
        try instance.overrides.put(allocator, key, copied);
    }

    pub fn clearOverride(self: *Document, instance_id: Id, path: []const u8) DocumentError!bool {
        const instance = self.findInstanceMut(instance_id) orelse return error.InstanceNotFound;
        return instance.overrides.remove(path);
    }

    /// Deep-copy an authored model instance (parameters, overrides, added children, domain
    /// edits) from another document under a new stable ID. Used when prefab expansion embeds a
    /// prefab source's model instances into the resolved scene.
    pub fn cloneInstanceFrom(
        self: *Document,
        source: *const Document,
        source_id: Id,
        new_id: Id,
    ) DocumentError!void {
        if (self.findInstanceMut(new_id) != null) return error.InstanceAlreadyExists;
        const original = source.findInstanceConst(source_id) orelse return error.InstanceNotFound;
        const allocator = self.arena.allocator();
        const values = try allocator.alloc(ParamValue, original.values.len);
        @memcpy(values, original.values);
        try self.instances.append(allocator, .{
            .id = new_id,
            .definition_name = try allocator.dupe(u8, original.definition_name),
            .values = values,
        });
        var iterator = original.overrides.iterator();
        while (iterator.next()) |entry| {
            try self.setOverride(new_id, entry.key_ptr.*, entry.value_ptr.*);
        }
        for (original.additions.items) |added| {
            try self.addChild(new_id, added.parent_path, added);
        }
        for (original.edit_layers.items) |layer| {
            for (layer.edits.items) |edit| {
                try self.addDomainEdit(new_id, layer.name, edit);
            }
        }
    }

    /// Attach an authored child to a generated or previously added node. The child is stored
    /// outside the generator output, so regenerating the parent does not remove it.
    pub fn addChild(
        self: *Document,
        instance_id: Id,
        parent_path: []const u8,
        child: AddedChild,
    ) DocumentError!void {
        const allocator = self.arena.allocator();
        const instance = self.findInstanceMut(instance_id) orelse return error.InstanceNotFound;
        if (child.key.len == 0 or std.mem.indexOfScalar(u8, child.key, '/') != null) return error.InvalidOverride;
        if (parent_path.len != 0 and (parent_path[0] == '/' or parent_path[parent_path.len - 1] == '/' or std.mem.indexOf(u8, parent_path, "//") != null)) {
            return error.InvalidOverride;
        }
        for (instance.additions.items) |existing| {
            if (std.mem.eql(u8, existing.parent_path, parent_path) and std.mem.eql(u8, existing.key, child.key)) {
                return error.AddedChildExists;
            }
        }
        var copied = child;
        copied.parent_path = try allocator.dupe(u8, parent_path);
        copied.key = try allocator.dupe(u8, child.key);
        copied.material = try allocator.dupe(u8, child.material);
        copied.components = try copyGeneratedComponents(allocator, child.components);
        try instance.additions.append(allocator, copied);
    }

    pub fn removeChild(self: *Document, instance_id: Id, parent_path: []const u8, key: []const u8) DocumentError!bool {
        const instance = self.findInstanceMut(instance_id) orelse return error.InstanceNotFound;
        for (instance.additions.items, 0..) |existing, index| {
            if (std.mem.eql(u8, existing.parent_path, parent_path) and std.mem.eql(u8, existing.key, key)) {
                _ = instance.additions.orderedRemove(index);
                return true;
            }
        }
        return false;
    }

    pub fn addedChildCount(self: *const Document, instance_id: Id) usize {
        const instance = self.findInstanceConst(instance_id) orelse return 0;
        return instance.additions.items.len;
    }

    /// Append a sparse domain edit to a named layer, creating the layer on first use. Edits
    /// are generator inputs and are never rewritten into resolved nodes.
    pub fn addDomainEdit(
        self: *Document,
        instance_id: Id,
        layer_name: []const u8,
        edit: DomainEdit,
    ) DocumentError!void {
        const allocator = self.arena.allocator();
        const instance = self.findInstanceMut(instance_id) orelse return error.InstanceNotFound;
        for (instance.edit_layers.items) |*layer| {
            if (std.mem.eql(u8, layer.name, layer_name)) {
                try layer.edits.append(allocator, edit);
                return;
            }
        }
        var new_layer = EditLayer{ .name = try allocator.dupe(u8, layer_name) };
        try new_layer.edits.append(allocator, edit);
        try instance.edit_layers.append(allocator, new_layer);
    }

    pub fn domainEdits(self: *const Document, instance_id: Id, layer_name: []const u8) []const DomainEdit {
        const instance = self.findInstanceConst(instance_id) orelse return &.{};
        for (instance.edit_layers.items) |layer| {
            if (std.mem.eql(u8, layer.name, layer_name)) return layer.edits.items;
        }
        return &.{};
    }

    pub fn clearDomainLayer(self: *Document, instance_id: Id, layer_name: []const u8) DocumentError!bool {
        const instance = self.findInstanceMut(instance_id) orelse return error.InstanceNotFound;
        for (instance.edit_layers.items, 0..) |layer, index| {
            if (std.mem.eql(u8, layer.name, layer_name)) {
                _ = instance.edit_layers.orderedRemove(index);
                return true;
            }
        }
        return false;
    }

    /// Overlay one reflected field while preserving other fields and built-in override values.
    pub fn setFieldOverride(
        self: *Document,
        instance_id: Id,
        path: []const u8,
        component_name: []const u8,
        field_name: []const u8,
        value: Value,
    ) DocumentError!void {
        const allocator = self.arena.allocator();
        const existing = self.getOverride(instance_id, path) orelse NodeOverride{};
        var replaced = false;
        for (existing.fields) |field| {
            if (std.mem.eql(u8, field.component, component_name) and std.mem.eql(u8, field.field, field_name)) {
                replaced = true;
                break;
            }
        }
        const new_len = existing.fields.len + @intFromBool(!replaced);
        const fields = try allocator.alloc(ComponentFieldOverride, new_len);
        var write_index: usize = 0;
        for (existing.fields) |field| {
            fields[write_index] = field;
            if (std.mem.eql(u8, field.component, component_name) and std.mem.eql(u8, field.field, field_name)) {
                fields[write_index] = .{ .component = component_name, .field = field_name, .value = value };
            }
            write_index += 1;
        }
        if (!replaced) {
            fields[write_index] = .{ .component = component_name, .field = field_name, .value = value };
        }
        var updated = existing;
        updated.fields = fields;
        try self.setOverride(instance_id, path, updated);
    }

    pub fn getOverride(self: *const Document, instance_id: Id, path: []const u8) ?NodeOverride {
        const instance = self.findInstanceConst(instance_id) orelse return null;
        return instance.overrides.get(path);
    }

    pub fn param(self: *const Document, instance_id: Id, definition: *const Definition, name: []const u8) ?ParamValue {
        const instance = self.findInstanceConst(instance_id) orelse return null;
        const index = findSpec(definition.specs, name) orelse return null;
        return instance.values[index];
    }

    fn findInstanceMut(self: *Document, id: Id) ?*Instance {
        for (self.instances.items) |*entry| {
            if (entry.id.eql(id)) return entry;
        }
        return null;
    }

    pub fn findInstanceConst(self: *const Document, id: Id) ?*const Instance {
        for (self.instances.items) |*entry| {
            if (entry.id.eql(id)) return entry;
        }
        return null;
    }
};

pub const CacheStats = struct {
    generated_hits: usize = 0,
    generated_misses: usize = 0,
};

/// Caches generated base trees per document instance. Cache identity covers the definition
/// name/version, all parameter values, and all domain edit layers. Overrides, visibility,
/// removals, and authored added children are applied during resolution and therefore do not
/// invalidate generation.
pub const ExpansionCache = struct {
    const Entry = struct {
        fingerprint: [16]u8 = @splat(0),
        arena: std.heap.ArenaAllocator = undefined,
        generated: GeneratedNode = undefined,
        initialized: bool = false,
    };

    allocator: Allocator,
    entries: std.AutoHashMapUnmanaged([16]u8, *Entry) = .empty,
    stats: CacheStats = .{},

    pub fn init(allocator: Allocator) ExpansionCache {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *ExpansionCache) void {
        var iterator = self.entries.valueIterator();
        while (iterator.next()) |entry_ptr| {
            const entry = entry_ptr.*;
            entry.arena.deinit();
            self.allocator.destroy(entry);
        }
        self.entries.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn resetStats(self: *ExpansionCache) void {
        self.stats = .{};
    }

    pub fn expand(
        self: *ExpansionCache,
        backing_allocator: Allocator,
        document: *const Document,
        definitions: []const Definition,
    ) !ResolvedScene {
        return expandInternal(backing_allocator, document, definitions, self);
    }

    fn generatedRoot(
        self: *ExpansionCache,
        instance: *const Instance,
        definition: *const Definition,
    ) !*const GeneratedNode {
        const fingerprint = fingerprintInstance(instance, definition);
        const existing = self.entries.get(instance.id.bytes);
        if (existing) |entry| {
            if (entry.initialized) {
                if (std.mem.eql(u8, &entry.fingerprint, &fingerprint)) {
                    self.stats.generated_hits += 1;
                    return &entry.generated;
                }
            }
        }

        var entry: *Entry = undefined;
        if (existing) |found| {
            entry = found;
            if (entry.initialized) _ = entry.arena.reset(.retain_capacity);
            entry.initialized = false;
        } else {
            entry = try self.allocator.create(Entry);
            entry.* = .{ .arena = std.heap.ArenaAllocator.init(self.allocator) };
            errdefer {
                entry.arena.deinit();
                self.allocator.destroy(entry);
            }
            try self.entries.put(self.allocator, instance.id.bytes, entry);
        }

        const params = Params{
            .specs = definition.specs,
            .values = instance.values,
            .edit_layers = instance.edit_layers.items,
        };
        const generated = try generateNode(definition, entry.arena.allocator(), params);
        entry.generated = generated;
        entry.fingerprint = fingerprint;
        entry.initialized = true;
        self.stats.generated_misses += 1;
        return &entry.generated;
    }
};

fn hashSlice(hasher: *std.crypto.hash.Blake3, bytes: []const u8) void {
    const length: u64 = @intCast(bytes.len);
    hasher.update(std.mem.asBytes(&length));
    hasher.update(bytes);
}

fn hashValue(hasher: *std.crypto.hash.Blake3, value: Value) void {
    switch (value) {
        .f32 => |number| {
            hasher.update(&[_]u8{0});
            hasher.update(std.mem.asBytes(&number));
        },
        .f64 => |number| {
            hasher.update(&[_]u8{1});
            hasher.update(std.mem.asBytes(&number));
        },
        .i64 => |number| {
            hasher.update(&[_]u8{2});
            hasher.update(std.mem.asBytes(&number));
        },
        .u64 => |number| {
            hasher.update(&[_]u8{3});
            hasher.update(std.mem.asBytes(&number));
        },
        .boolean => |flag| {
            hasher.update(&[_]u8{4});
            hasher.update(&[_]u8{@intFromBool(flag)});
        },
        .bytes => |bytes| {
            hasher.update(&[_]u8{5});
            hashSlice(hasher, bytes);
        },
    }
}

fn hashDomainEdit(hasher: *std.crypto.hash.Blake3, edit: DomainEdit) void {
    switch (edit) {
        .height_delta => |delta| {
            hasher.update(&[_]u8{1});
            hasher.update(std.mem.asBytes(&delta));
        },
        .tile_paint => |paint| {
            hasher.update(&[_]u8{2});
            hasher.update(std.mem.asBytes(&paint));
        },
        .voxel_change => |change| {
            hasher.update(&[_]u8{3});
            hasher.update(std.mem.asBytes(&change));
        },
        .sdf_edit => |sdf| {
            hasher.update(&[_]u8{4});
            hasher.update(&[_]u8{@backingInt(sdf.operation)});
            switch (sdf.primitive) {
                .sphere => |sphere| {
                    hasher.update(&[_]u8{1});
                    hasher.update(std.mem.asBytes(&sphere));
                },
                .box => |box| {
                    hasher.update(&[_]u8{2});
                    hasher.update(std.mem.asBytes(&box));
                },
                .cylinder => |cylinder| {
                    hasher.update(&[_]u8{3});
                    hasher.update(std.mem.asBytes(&cylinder));
                },
                .capsule => |capsule| {
                    hasher.update(&[_]u8{4});
                    hasher.update(std.mem.asBytes(&capsule));
                },
                .torus => |torus| {
                    hasher.update(&[_]u8{5});
                    hasher.update(std.mem.asBytes(&torus));
                },
            }
        },
    }
}

fn fingerprintInstance(instance: *const Instance, definition: *const Definition) [16]u8 {
    var hasher = std.crypto.hash.Blake3.init(.{});
    hashSlice(&hasher, definition.name);
    hasher.update(std.mem.asBytes(&definition.version));
    const value_count: u64 = instance.values.len;
    hasher.update(std.mem.asBytes(&value_count));
    for (instance.values) |value| switch (value) {
        .float => |number| {
            hasher.update(&[_]u8{1});
            hasher.update(std.mem.asBytes(&number));
        },
        .int => |number| {
            hasher.update(&[_]u8{2});
            hasher.update(std.mem.asBytes(&number));
        },
        .boolean => |flag| {
            hasher.update(&[_]u8{3});
            hasher.update(&[_]u8{@intFromBool(flag)});
        },
    };
    const layer_count: u64 = instance.edit_layers.items.len;
    hasher.update(std.mem.asBytes(&layer_count));
    for (instance.edit_layers.items) |layer| {
        hashSlice(&hasher, layer.name);
        const edit_count: u64 = layer.edits.items.len;
        hasher.update(std.mem.asBytes(&edit_count));
        for (layer.edits.items) |edit| hashDomainEdit(&hasher, edit);
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    return digest[0..16].*;
}

fn findSpec(specs: []const ParamSpec, name: []const u8) ?usize {
    for (specs, 0..) |spec, index| {
        if (std.mem.eql(u8, spec.name, name)) return index;
    }
    return null;
}

fn copyValue(allocator: Allocator, value: Value) !Value {
    return switch (value) {
        .f32, .f64, .i64, .u64, .boolean => value,
        .bytes => |bytes| .{ .bytes = try allocator.dupe(u8, bytes) },
    };
}

fn copyGeneratedComponents(allocator: Allocator, source: []const GeneratedComponent) ![]GeneratedComponent {
    if (source.len == 0) return &.{};
    const result = try allocator.alloc(GeneratedComponent, source.len);
    for (source, 0..) |entry, index| {
        const fields = try allocator.alloc(FieldValue, entry.fields.len);
        for (entry.fields, 0..) |field, field_index| {
            fields[field_index] = .{
                .name = try allocator.dupe(u8, field.name),
                .value = try copyValue(allocator, field.value),
            };
        }
        result[index] = .{
            .name = try allocator.dupe(u8, entry.name),
            .fields = fields,
        };
    }
    return result;
}

fn valueMatchesKind(kind: ParamKind, value: ParamValue) bool {
    return switch (kind) {
        .float => value == .float,
        .int => value == .int,
        .boolean => value == .boolean,
    };
}

pub const OverriddenMask = packed struct {
    transform: bool = false,
    material: bool = false,
    visible: bool = false,
    component_fields: bool = false,
};

pub const ResolvedField = struct {
    name: []const u8,
    value: Value,
};

pub const ResolvedComponent = struct {
    name: []const u8,
    fields: []const ResolvedField = &.{},
};

pub const ResolvedNode = struct {
    /// Persistent identity derived from the instance ID and semantic path.
    id: Id,
    instance_id: Id,
    parent: ?Id,
    path: []const u8,
    local: Transform,
    material: []const u8,
    visible: bool,
    /// True when this node or an ancestor was suppressed by an override.
    removed: bool,
    overridden: OverriddenMask,
    /// Generator components with field overrides already applied.
    components: []const ResolvedComponent = &.{},
};

pub const DiagnosticKind = enum {
    orphaned_override,
    orphaned_added_child,
    added_child_conflict,
};

pub const Diagnostic = struct {
    instance_id: Id,
    path: []const u8,
    kind: DiagnosticKind,
};

/// Expansion output. The arena owns every path, material string, node, and diagnostic.
pub const ResolvedScene = struct {
    arena: std.heap.ArenaAllocator,
    nodes: []const ResolvedNode,
    diagnostics: []const Diagnostic,

    pub fn deinit(self: *ResolvedScene) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn find(self: *const ResolvedScene, instance_id: Id, path: []const u8) ?*const ResolvedNode {
        for (self.nodes) |*node| {
            if (node.instance_id.eql(instance_id) and std.mem.eql(u8, node.path, path)) return node;
        }
        return null;
    }

    pub fn activeCount(self: *const ResolvedScene) usize {
        var count: usize = 0;
        for (self.nodes) |node| {
            if (!node.removed) count += 1;
        }
        return count;
    }
};

const BuildContext = struct {
    allocator: Allocator,
    definitions: []const Definition,
    instance: *const Instance,
    override_consumed: std.StringHashMapUnmanaged(void) = .empty,
    nodes: std.ArrayListUnmanaged(ResolvedNode) = .empty,
    diagnostics: std.ArrayListUnmanaged(Diagnostic) = .empty,
};

/// Expand every instance into a fresh resolved scene. The result is deterministic for the
/// same document/definitions; no ECS or renderer state is consulted. Generators always run.
pub fn expand(
    backing_allocator: Allocator,
    document: *const Document,
    definitions: []const Definition,
) !ResolvedScene {
    return expandInternal(backing_allocator, document, definitions, null);
}

fn expandInternal(
    backing_allocator: Allocator,
    document: *const Document,
    definitions: []const Definition,
    cache: ?*ExpansionCache,
) !ResolvedScene {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);
    errdefer arena.deinit();
    const allocator = arena.allocator();

    var nodes: std.ArrayListUnmanaged(ResolvedNode) = .empty;
    var diagnostics: std.ArrayListUnmanaged(Diagnostic) = .empty;

    for (document.instances.items) |*instance| {
        const definition = findDefinition(definitions, instance.definition_name) orelse return error.UnknownDefinition;
        const generated: *const GeneratedNode = if (cache) |expansion_cache|
            try expansion_cache.generatedRoot(instance, definition)
        else blk: {
            const params = Params{
                .specs = definition.specs,
                .values = instance.values,
                .edit_layers = instance.edit_layers.items,
            };
            const slot = try allocator.create(GeneratedNode);
            slot.* = try generateNode(definition, allocator, params);
            break :blk slot;
        };

        var context = BuildContext{
            .allocator = allocator,
            .definitions = definitions,
            .instance = instance,
        };
        try emitGenerated(&context, generated, "", null, false, true, 0);
        for (instance.additions.items) |*added| {
            try emitAddedChild(&context, added);
        }
        try nodes.appendSlice(allocator, context.nodes.items);
        try diagnostics.appendSlice(allocator, context.diagnostics.items);

        // Any stored override that never matched a generated path is retained in the
        // document but reported here. This includes paths inside a removed subtree because
        // those nodes are still traversed and marked removed.
        var iterator = instance.overrides.iterator();
        while (iterator.next()) |entry| {
            if (!context.override_consumed.contains(entry.key_ptr.*)) {
                const path = try allocator.dupe(u8, entry.key_ptr.*);
                try diagnostics.append(allocator, .{
                    .instance_id = instance.id,
                    .path = path,
                    .kind = .orphaned_override,
                });
            }
        }
    }

    // Finish every arena allocation before copying the arena state into the result. Copying
    // an arena before later allocations would return a stale buffer list.
    const final_nodes = try allocator.dupe(ResolvedNode, nodes.items);
    const final_diagnostics = try allocator.dupe(Diagnostic, diagnostics.items);
    return .{
        .arena = arena,
        .nodes = final_nodes,
        .diagnostics = final_diagnostics,
    };
}

fn emitGenerated(
    context: *BuildContext,
    generated: *const GeneratedNode,
    parent_path: []const u8,
    parent_id: ?Id,
    removed_by_ancestor: bool,
    is_root: bool,
    depth: usize,
) !void {
    if (depth > 32) return error.ModelRecursionTooDeep;
    const allocator = context.allocator;
    const path = if (is_root)
        try allocator.dupe(u8, "")
    else blk: {
        if (generated.key.len == 0 or std.mem.indexOfScalar(u8, generated.key, '/') != null) {
            return error.InvalidNodeKey;
        }
        break :blk if (parent_path.len == 0)
            try allocator.dupe(u8, generated.key)
        else
            try std.fmt.allocPrint(allocator, "{s}/{s}", .{ parent_path, generated.key });
    };

    const node_id = Id.derive(context.instance.id, path);
    var local = generated.local;
    var material = generated.material;
    var visible = generated.visible;
    var removed = removed_by_ancestor;
    var overridden: OverriddenMask = .{};
    var override_fields: []const ComponentFieldOverride = &.{};

    if (context.instance.overrides.getPtr(path)) |override| {
        try context.override_consumed.put(allocator, overrideKeyFor(context.instance, path) orelse path, {});
        if (override.local) |value| {
            local = value;
            overridden.transform = true;
        }
        if (override.material) |value| {
            material = value;
            overridden.material = true;
        }
        if (override.visible) |value| {
            visible = value;
            overridden.visible = true;
        }
        if (override.fields.len != 0) override_fields = override.fields;
        removed = removed or override.removed;
    }
    if (removed) visible = false;

    const resolved_components = try resolveComponents(allocator, generated.components, override_fields, &overridden);

    try context.nodes.append(allocator, .{
        .id = node_id,
        .instance_id = context.instance.id,
        .parent = parent_id,
        .path = path,
        .local = local,
        .material = try allocator.dupe(u8, material),
        .visible = visible,
        .removed = removed,
        .overridden = overridden,
        .components = resolved_components,
    });

    if (generated.instance) |nested| {
        const nested_definition = findDefinition(context.definitions, nested.definition_name) orelse return error.UnknownDefinition;
        const nested_values = try allocator.alloc(ParamValue, nested_definition.specs.len);
        for (nested_definition.specs, 0..) |spec, index| nested_values[index] = spec.default;
        for (nested.assignments) |assignment| {
            const index = findSpec(nested_definition.specs, assignment.name) orelse return error.UnknownParameter;
            if (!valueMatchesKind(nested_definition.specs[index].kind, assignment.value)) return error.InvalidParameterType;
            nested_values[index] = assignment.value;
        }
        const nested_tree = try generateNode(nested_definition, allocator, .{
            .specs = nested_definition.specs,
            .values = nested_values,
        });
        for (nested_tree.children) |*child| {
            try emitGenerated(context, child, path, node_id, removed, false, depth + 1);
        }
    }

    for (generated.children) |*child| {
        try emitGenerated(context, child, path, node_id, removed, false, depth + 1);
    }
}

fn resolveComponents(
    allocator: Allocator,
    generated: []const GeneratedComponent,
    override_fields: []const ComponentFieldOverride,
    overridden: *OverriddenMask,
) ![]const ResolvedComponent {
    var components: std.ArrayListUnmanaged(ResolvedComponent) = .empty;
    for (generated) |source_component| {
        var fields: std.ArrayListUnmanaged(ResolvedField) = .empty;
        for (source_component.fields) |field| {
            try fields.append(allocator, .{
                .name = try allocator.dupe(u8, field.name),
                .value = try copyValue(allocator, field.value),
            });
        }
        try components.append(allocator, .{
            .name = try allocator.dupe(u8, source_component.name),
            .fields = try fields.toOwnedSlice(allocator),
        });
    }

    for (override_fields) |override_field| {
        overridden.component_fields = true;
        var component_index: ?usize = null;
        for (components.items, 0..) |resolved, index| {
            if (std.mem.eql(u8, resolved.name, override_field.component)) {
                component_index = index;
                break;
            }
        }
        if (component_index == null) {
            try components.append(allocator, .{
                .name = try allocator.dupe(u8, override_field.component),
                .fields = &.{},
            });
            component_index = components.items.len - 1;
        }
        const target = &components.items[component_index.?];
        var replaced = false;
        for (target.fields) |field| {
            if (std.mem.eql(u8, field.name, override_field.field)) {
                replaced = true;
                break;
            }
        }
        const new_len = target.fields.len + @intFromBool(!replaced);
        const new_fields = try allocator.alloc(ResolvedField, new_len);
        var write_index: usize = 0;
        for (target.fields) |field| {
            new_fields[write_index] = field;
            if (std.mem.eql(u8, field.name, override_field.field)) {
                new_fields[write_index] = .{
                    .name = field.name,
                    .value = try copyValue(allocator, override_field.value),
                };
            }
            write_index += 1;
        }
        if (!replaced) {
            new_fields[write_index] = .{
                .name = try allocator.dupe(u8, override_field.field),
                .value = try copyValue(allocator, override_field.value),
            };
        }
        target.fields = new_fields;
    }

    return components.toOwnedSlice(allocator);
}

fn findNodeByPath(context: *const BuildContext, path: []const u8) ?ResolvedNode {
    for (context.nodes.items) |node| {
        if (std.mem.eql(u8, node.path, path)) return node;
    }
    return null;
}

/// Added children are authored nodes stored beside the instance. They are emitted after the
/// generated tree, so their parent may be generated or an earlier added child.
fn emitAddedChild(context: *BuildContext, added: *const AddedChild) !void {
    const allocator = context.allocator;
    const path = if (added.parent_path.len == 0)
        try allocator.dupe(u8, added.key)
    else
        try std.fmt.allocPrint(allocator, "{s}/{s}", .{ added.parent_path, added.key });

    if (findNodeByPath(context, path) != null) {
        try context.diagnostics.append(allocator, .{
            .instance_id = context.instance.id,
            .path = path,
            .kind = .added_child_conflict,
        });
        return;
    }

    const parent = if (added.parent_path.len == 0)
        findNodeByPath(context, "")
    else
        findNodeByPath(context, added.parent_path);
    if (parent == null) {
        try context.diagnostics.append(allocator, .{
            .instance_id = context.instance.id,
            .path = path,
            .kind = .orphaned_added_child,
        });
        return;
    }

    const parent_node = parent.?;
    var local = added.local;
    var material = added.material;
    var visible = added.visible;
    var removed = parent_node.removed;
    var overridden: OverriddenMask = .{};
    var override_fields: []const ComponentFieldOverride = &.{};
    if (context.instance.overrides.getPtr(path)) |override| {
        try context.override_consumed.put(allocator, overrideKeyFor(context.instance, path) orelse path, {});
        if (override.local) |value| {
            local = value;
            overridden.transform = true;
        }
        if (override.material) |value| {
            material = value;
            overridden.material = true;
        }
        if (override.visible) |value| {
            visible = value;
            overridden.visible = true;
        }
        if (override.fields.len != 0) override_fields = override.fields;
        removed = removed or override.removed;
    }
    if (removed) visible = false;

    const resolved_components = try resolveComponents(allocator, added.components, override_fields, &overridden);
    try context.nodes.append(allocator, .{
        .id = Id.derive(context.instance.id, path),
        .instance_id = context.instance.id,
        .parent = parent_node.id,
        .path = path,
        .local = local,
        .material = try allocator.dupe(u8, material),
        .visible = visible,
        .removed = removed,
        .overridden = overridden,
        .components = resolved_components,
    });
}

/// Find the storage key owned by the document's override map so consumed keys compare by
/// pointer/content with the map iterator keys.
fn overrideKeyFor(instance: *const Instance, path: []const u8) ?[]const u8 {
    var iterator = instance.overrides.iterator();
    while (iterator.next()) |entry| {
        if (std.mem.eql(u8, entry.key_ptr.*, path)) return entry.key_ptr.*;
    }
    return null;
}

const testing = std.testing;

const shed_specs = [_]ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 4.0 } },
    .{ .name = "depth", .kind = .float, .default = .{ .float = 3.0 } },
    .{ .name = "height", .kind = .float, .default = .{ .float = 2.5 } },
    .{ .name = "roof_pitch", .kind = .float, .default = .{ .float = 25.0 } },
    .{ .name = "door", .kind = .boolean, .default = .{ .boolean = true } },
    .{ .name = "door_offset", .kind = .float, .default = .{ .float = 0.0 } },
};

fn shedGenerator(allocator: Allocator, params: Params) anyerror!GeneratedNode {
    const width: f32 = @floatCast(params.float("width"));
    const depth: f32 = @floatCast(params.float("depth"));
    const height: f32 = @floatCast(params.float("height"));
    const pitch: f32 = @floatCast(params.float("roof_pitch"));
    const door_offset: f32 = @floatCast(params.float("door_offset"));

    const floor = GeneratedNode{
        .key = "floor",
        .local = .{ .scale = .{ width, 0.1, depth } },
        .material = "concrete",
    };
    const front = GeneratedNode{
        .key = "front",
        .local = .{ .position = .{ 0, height * 0.5, depth * 0.5 } },
        .material = "siding",
    };
    const back = GeneratedNode{
        .key = "back",
        .local = .{ .position = .{ 0, height * 0.5, -depth * 0.5 } },
        .material = "siding",
    };
    const left = GeneratedNode{
        .key = "left",
        .local = .{ .position = .{ -width * 0.5, height * 0.5, 0 } },
        .material = "siding",
    };
    const right = GeneratedNode{
        .key = "right",
        .local = .{ .position = .{ width * 0.5, height * 0.5, 0 } },
        .material = "siding",
    };

    const walls_children = try allocator.dupe(GeneratedNode, &.{ front, back, left, right });
    var walls = GeneratedNode{
        .key = "walls",
        .children = walls_children,
    };
    const roof = GeneratedNode{
        .key = "roof",
        .local = .{ .position = .{ 0, height, 0 }, .rotation_degrees = .{ pitch, 0, 0 } },
        .material = "roof",
    };

    if (params.boolean("door")) {
        const door = GeneratedNode{
            .key = "door",
            .local = .{ .position = .{ door_offset, height * 0.4, depth * 0.5 } },
            .material = "oak",
        };
        const door_nodes = try allocator.dupe(GeneratedNode, &.{door});
        // A generated tree is immutable after generation; patching the front child through
        // a rebuilt array keeps the code straightforward for this demonstration generator.
        const rebuilt = try allocator.dupe(GeneratedNode, walls_children);
        rebuilt[0].children = door_nodes;
        walls.children = rebuilt;
    }

    const root_children = try allocator.dupe(GeneratedNode, &.{ floor, walls, roof });
    return .{ .key = "", .children = root_children };
}

const shed_definition = Definition{
    .name = "shed",
    .specs = &shed_specs,
    .generate = shedGenerator,
};
const demo_definitions = [_]Definition{shed_definition};

test "parameter changes regenerate geometry while absolute child overrides survive" {
    const shed_id = Id.fromWords(10, 20);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(shed_id, &shed_definition, &.{
        .{ .name = "door", .value = .{ .boolean = true } },
    });

    const custom_door = Transform{
        .position = .{ 0.75, 1.1, 1.9 },
        .rotation_degrees = .{ 0, 12, 0 },
        .scale = .{ 1.1, 1.2, 1.0 },
    };
    try document.setOverride(shed_id, "walls/front/door", .{
        .local = custom_door,
        .material = "painted-red",
    });

    var first = try expand(testing.allocator, &document, &demo_definitions);
    defer first.deinit();
    const first_door = first.find(shed_id, "walls/front/door").?;
    try testing.expectEqualStrings("painted-red", first_door.material);
    try testing.expect(first_door.local.eql(custom_door));
    try testing.expect(first_door.overridden.transform);
    try testing.expect(first_door.overridden.material);
    const first_floor = first.find(shed_id, "floor").?;
    try testing.expectEqual(@as(f32, 4.0), first_floor.local.scale[0]);

    // Parent parameters change: generated floor/walls move, but the door keeps the
    // absolute override instead of being reset or rebased.
    try document.setParam(shed_id, &shed_definition, "width", .{ .float = 9.0 });
    try document.setParam(shed_id, &shed_definition, "depth", .{ .float = 5.0 });
    try document.setParam(shed_id, &shed_definition, "roof_pitch", .{ .float = 40.0 });
    try document.setParam(shed_id, &shed_definition, "door_offset", .{ .float = -0.5 });

    var second = try expand(testing.allocator, &document, &demo_definitions);
    defer second.deinit();
    const second_door = second.find(shed_id, "walls/front/door").?;
    const second_floor = second.find(shed_id, "floor").?;
    const second_roof = second.find(shed_id, "roof").?;
    const second_front = second.find(shed_id, "walls/front").?;

    try testing.expectEqualStrings("painted-red", second_door.material);
    try testing.expect(second_door.local.eql(custom_door));
    try testing.expectEqual(@as(f32, 9.0), second_floor.local.scale[0]);
    try testing.expectEqual(@as(f32, 40.0), second_roof.local.rotation_degrees[0]);
    try testing.expectEqual(@as(f32, 2.5), second_front.local.position[2]);
    try testing.expectEqual(@as(usize, 0), second.diagnostics.len);
    // Generated node identity is stable across regeneration.
    try testing.expect(second_door.id.eql(first_door.id));
}

test "overrides are retained when a target disappears and become active again" {
    const shed_id = Id.fromWords(30, 40);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(shed_id, &shed_definition, &.{});
    try document.setOverride(shed_id, "walls/front/door", .{ .material = "brass", .visible = false });

    try document.setParam(shed_id, &shed_definition, "door", .{ .boolean = false });
    var without_door = try expand(testing.allocator, &document, &demo_definitions);
    defer without_door.deinit();

    try testing.expect(without_door.find(shed_id, "walls/front/door") == null);
    try testing.expectEqual(@as(usize, 1), without_door.diagnostics.len);
    try testing.expectEqual(DiagnosticKind.orphaned_override, without_door.diagnostics[0].kind);
    try testing.expectEqualStrings("walls/front/door", without_door.diagnostics[0].path);
    // The document still holds the override while the target is missing.
    try testing.expectEqualStrings("brass", document.getOverride(shed_id, "walls/front/door").?.material.?);

    try document.setParam(shed_id, &shed_definition, "door", .{ .boolean = true });
    var with_door = try expand(testing.allocator, &document, &demo_definitions);
    defer with_door.deinit();
    const door = with_door.find(shed_id, "walls/front/door").?;
    try testing.expectEqualStrings("brass", door.material);
    try testing.expect(door.overridden.visible);
    try testing.expect(!door.visible);
    try testing.expectEqual(@as(usize, 0), with_door.diagnostics.len);
}

test "removal suppresses descendants while keeping their overrides consumed" {
    const shed_id = Id.fromWords(50, 60);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(shed_id, &shed_definition, &.{});
    try document.setOverride(shed_id, "walls/front", .{ .removed = true });
    try document.setOverride(shed_id, "walls/front/door", .{ .material = "glass" });
    try document.setOverride(shed_id, "walls/front/missing", .{ .material = "orphan" });

    var scene = try expand(testing.allocator, &document, &demo_definitions);
    defer scene.deinit();

    const front = scene.find(shed_id, "walls/front").?;
    const door = scene.find(shed_id, "walls/front/door").?;
    const back = scene.find(shed_id, "walls/back").?;
    try testing.expect(front.removed);
    try testing.expect(!front.visible);
    try testing.expect(door.removed);
    try testing.expect(!door.visible);
    try testing.expectEqualStrings("glass", door.material);
    try testing.expect(!back.removed);
    try testing.expect(back.visible);
    try testing.expectEqual(@as(usize, 1), scene.diagnostics.len);
    try testing.expectEqualStrings("walls/front/missing", scene.diagnostics[0].path);
}

test "resolved identities and hierarchy come from instance ID and semantic path" {
    const shed_a = Id.fromWords(70, 80);
    const shed_b = Id.fromWords(70, 81);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(shed_a, &shed_definition, &.{});
    try document.addInstance(shed_b, &shed_definition, &.{});

    var scene = try expand(testing.allocator, &document, &demo_definitions);
    defer scene.deinit();

    const a_door = scene.find(shed_a, "walls/front/door").?;
    const b_door = scene.find(shed_b, "walls/front/door").?;
    const a_front = scene.find(shed_a, "walls/front").?;
    try testing.expect(!a_door.id.eql(b_door.id));
    try testing.expectEqual(a_front.id, a_door.parent.?);
    try testing.expect(a_door.id.eql(Id.derive(shed_a, "walls/front/door")));
    try testing.expectEqual(@as(usize, 18), scene.activeCount());
}

test "document validates parameter names, types, duplicate instances, and override paths" {
    const shed_id = Id.fromWords(90, 100);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(shed_id, &shed_definition, &.{});
    try testing.expectError(error.InstanceAlreadyExists, document.addInstance(shed_id, &shed_definition, &.{}));
    try testing.expectError(error.UnknownParameter, document.setParam(shed_id, &shed_definition, "nope", .{ .float = 1 }));
    try testing.expectError(error.InvalidParameterType, document.setParam(shed_id, &shed_definition, "width", .{ .boolean = true }));
    try testing.expectError(error.InvalidOverride, document.setOverride(shed_id, "walls//door", .{ .removed = true }));
    try testing.expectError(error.InvalidOverride, document.setOverride(shed_id, "/floor", .{ .removed = true }));
    try testing.expectError(error.InstanceNotFound, document.setOverride(Id.zero, "floor", .{}));
    try testing.expect(try document.clearOverride(shed_id, "missing") == false);
}

const lamp_specs = [_]ParamSpec{
    .{ .name = "brightness", .kind = .float, .default = .{ .float = 1.0 } },
};

fn lampGenerator(allocator: Allocator, params: Params) anyerror!GeneratedNode {
    const brightness: f32 = @floatCast(params.float("brightness"));
    const bulb = GeneratedNode{
        .key = "bulb",
        .local = .{ .scale = .{ brightness, brightness, brightness } },
        .material = "warm-glass",
    };
    const children = try allocator.dupe(GeneratedNode, &.{bulb});
    return .{ .key = "", .children = children };
}

const lamp_definition = Definition{
    .name = "lamp",
    .specs = &lamp_specs,
    .generate = lampGenerator,
};

fn lampHostGenerator(allocator: Allocator, _: Params) anyerror!GeneratedNode {
    const lamp_assignments = try allocator.dupe(ParamAssignment, &.{
        .{ .name = "brightness", .value = .{ .float = 2.0 } },
    });
    const lamp = GeneratedNode{
        .key = "lamp",
        .instance = .{ .definition_name = "lamp", .assignments = lamp_assignments },
    };
    const root = GeneratedNode{ .key = "fixture", .material = "metal" };
    const children = try allocator.dupe(GeneratedNode, &.{lamp});
    return .{ .key = "", .children = children, .instance = null, .material = root.material };
}

const host_specs = [_]ParamSpec{
    .{ .name = "enabled", .kind = .boolean, .default = .{ .boolean = true } },
};

fn lampOptionalGenerator(allocator: Allocator, params: Params) anyerror!GeneratedNode {
    const lamp_assignments = try allocator.dupe(ParamAssignment, &.{
        .{ .name = "brightness", .value = .{ .float = 3.0 } },
    });
    if (params.boolean("enabled")) {
        const lamp = GeneratedNode{
            .key = "lamp",
            .material = "metal",
            .instance = .{ .definition_name = "lamp", .assignments = lamp_assignments },
        };
        const children = try allocator.dupe(GeneratedNode, &.{lamp});
        return .{ .key = "", .children = children };
    }
    return .{ .key = "", .children = &.{} };
}

const host_definition = Definition{
    .name = "lamp-host",
    .specs = &host_specs,
    .generate = lampOptionalGenerator,
};

const nested_definitions = [_]Definition{ lamp_definition, host_definition };

test "nested instances expand under stable parent paths and overrides replay" {
    const host_id = Id.fromWords(101, 202);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(host_id, &host_definition, &.{});
    try document.setOverride(host_id, "lamp/bulb", .{ .material = "blue-glass" });

    var scene = try expand(testing.allocator, &document, &nested_definitions);
    defer scene.deinit();
    const lamp = scene.find(host_id, "lamp").?;
    const bulb = scene.find(host_id, "lamp/bulb").?;
    try testing.expectEqualStrings("metal", lamp.material);
    try testing.expect(!lamp.id.isZero());
    try testing.expectEqual(lamp.id, bulb.parent.?);
    try testing.expectEqualStrings("blue-glass", bulb.material);
    try testing.expectEqual(@as(f32, 3.0), bulb.local.scale[0]);
    try testing.expectEqual(@as(usize, 0), scene.diagnostics.len);

    // Parent parameter changes leave the nested override intact.
    try document.setParam(host_id, &host_definition, "enabled", .{ .boolean = false });
    var without_lamp = try expand(testing.allocator, &document, &nested_definitions);
    defer without_lamp.deinit();
    try testing.expect(without_lamp.find(host_id, "lamp") == null);
    try testing.expectEqual(@as(usize, 1), without_lamp.diagnostics.len);
    try testing.expectEqualStrings("lamp/bulb", without_lamp.diagnostics[0].path);

    try document.setParam(host_id, &host_definition, "enabled", .{ .boolean = true });
    var returned = try expand(testing.allocator, &document, &nested_definitions);
    defer returned.deinit();
    try testing.expectEqualStrings("blue-glass", returned.find(host_id, "lamp/bulb").?.material);
}

test "added children survive regeneration and can be overridden or removed with their parent" {
    const shed_id = Id.fromWords(303, 404);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(shed_id, &shed_definition, &.{});
    try document.addChild(shed_id, "walls/front", .{
        .key = "shelf",
        .local = .{ .position = .{ 0.5, 0.8, 1.6 } },
        .material = "steel",
    });
    try document.addChild(shed_id, "walls/front/shelf", .{
        .key = "bracket",
        .material = "iron",
    });
    try document.setOverride(shed_id, "walls/front/shelf", .{ .material = "brass" });
    try testing.expectError(error.AddedChildExists, document.addChild(shed_id, "walls/front", .{ .key = "shelf" }));

    try document.setParam(shed_id, &shed_definition, "width", .{ .float = 8.0 });
    var scene = try expand(testing.allocator, &document, &demo_definitions);
    defer scene.deinit();
    const front = scene.find(shed_id, "walls/front").?;
    const shelf = scene.find(shed_id, "walls/front/shelf").?;
    const bracket = scene.find(shed_id, "walls/front/shelf/bracket").?;
    try testing.expectEqualStrings("brass", shelf.material);
    try testing.expect(shelf.overridden.material);
    try testing.expectEqualStrings("iron", bracket.material);
    try testing.expectEqual(front.id, shelf.parent.?);
    try testing.expectEqual(shelf.id, bracket.parent.?);
    try testing.expectEqual(@as(usize, 2), document.addedChildCount(shed_id));

    try document.setOverride(shed_id, "walls/front", .{ .removed = true });
    var cut = try expand(testing.allocator, &document, &demo_definitions);
    defer cut.deinit();
    try testing.expect(cut.find(shed_id, "walls/front/shelf").?.removed);
    try testing.expect(cut.find(shed_id, "walls/front/shelf/bracket").?.removed);

    try testing.expect(try document.removeChild(shed_id, "walls/front", "shelf"));
    _ = try document.clearOverride(shed_id, "walls/front");
    var without_shelf = try expand(testing.allocator, &document, &demo_definitions);
    defer without_shelf.deinit();
    try testing.expect(without_shelf.find(shed_id, "walls/front/shelf") == null);
    // The child under the removed added node is now an orphaned addition, while its override
    // remains stored and is reported as orphaned too.
    try testing.expect(without_shelf.diagnostics.len >= 2);
}

test "added child under a missing parent is reported and retained" {
    const shed_id = Id.fromWords(505, 606);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(shed_id, &shed_definition, &.{});
    try document.addChild(shed_id, "walls/front/missing", .{ .key = "lamp", .material = "glass" });
    var scene = try expand(testing.allocator, &document, &demo_definitions);
    defer scene.deinit();
    try testing.expectEqual(@as(usize, 1), scene.diagnostics.len);
    try testing.expectEqual(DiagnosticKind.orphaned_added_child, scene.diagnostics[0].kind);
    try testing.expectEqual(@as(usize, 1), document.addedChildCount(shed_id));
}

const terrain_specs = [_]ParamSpec{
    .{ .name = "amplitude", .kind = .float, .default = .{ .float = 1.0 } },
};

fn terrainGenerator(allocator: Allocator, params: Params) anyerror!GeneratedNode {
    const amplitude: f32 = @floatCast(params.float("amplitude"));
    var children: std.ArrayListUnmanaged(GeneratedNode) = .empty;
    for (0..3) |x_usize| {
        for (0..3) |z_usize| {
            const x: i32 = @intCast(x_usize);
            const z: i32 = @intCast(z_usize);
            const base: f32 = amplitude * @as(f32, @floatFromInt(@mod(x * 3 + z * 5, 7)));
            const height = edits_mod.applyHeightLayers(base, params.edit_layers, x, z);
            const fields = try allocator.dupe(FieldValue, &.{
                .{ .name = "height", .value = .{ .f32 = height } },
            });
            const components = try allocator.dupe(GeneratedComponent, &.{
                .{ .name = "test.TerrainCell", .fields = fields },
            });
            const key = try std.fmt.allocPrint(allocator, "cell_{d}_{d}", .{ x, z });
            try children.append(allocator, .{
                .key = key,
                .components = components,
            });
        }
    }
    return .{ .key = "", .children = try children.toOwnedSlice(allocator) };
}

const terrain_definition = Definition{
    .name = "terrain",
    .specs = &terrain_specs,
    .generate = terrainGenerator,
};
const terrain_definitions = [_]Definition{terrain_definition};

fn componentField(scene: *const ResolvedScene, instance_id: Id, path: []const u8, component_name: []const u8, field_name: []const u8) ?Value {
    const node = scene.find(instance_id, path) orelse return null;
    for (node.components) |entry| {
        if (std.mem.eql(u8, entry.name, component_name)) {
            for (entry.fields) |field| {
                if (std.mem.eql(u8, field.name, field_name)) return field.value;
            }
        }
    }
    return null;
}

test "terrain height edits persist across procedural parameter changes and layers combine in order" {
    const terrain_id = Id.fromWords(707, 808);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(terrain_id, &terrain_definition, &.{});
    try document.addDomainEdit(terrain_id, "sculpt", .{ .height_delta = .{ .x = 1, .z = 1, .delta = 5.0 } });
    try document.addDomainEdit(terrain_id, "detail", .{ .height_delta = .{ .x = 1, .z = 1, .delta = 2.0 } });
    try document.addDomainEdit(terrain_id, "tiles", .{ .tile_paint = .{ .x = 1, .y = 1, .tile = 9 } });
    try testing.expectEqual(@as(usize, 2), document.domainEdits(terrain_id, "sculpt").len + document.domainEdits(terrain_id, "detail").len);

    var first = try expand(testing.allocator, &document, &terrain_definitions);
    defer first.deinit();
    // Base at (1,1) = amplitude * ((1*3 + 1*5) % 7) = 1, plus 5 + 2 from the two layers.
    try testing.expectEqual(@as(f32, 8.0), componentField(&first, terrain_id, "cell_1_1", "test.TerrainCell", "height").?.f32);
    try testing.expectEqual(@as(f32, 0.0), componentField(&first, terrain_id, "cell_0_0", "test.TerrainCell", "height").?.f32);

    try document.setParam(terrain_id, &terrain_definition, "amplitude", .{ .float = 3.0 });
    var second = try expand(testing.allocator, &document, &terrain_definitions);
    defer second.deinit();
    // Base is now 3, but both sparse edits remain anchored at the same cell: 3 + 5 + 2 = 10.
    try testing.expectEqual(@as(f32, 10.0), componentField(&second, terrain_id, "cell_1_1", "test.TerrainCell", "height").?.f32);
    // Untouched cells follow the new amplitude.
    try testing.expectEqual(@as(f32, 0.0), componentField(&second, terrain_id, "cell_0_0", "test.TerrainCell", "height").?.f32);
    try testing.expectEqual(@as(f32, 15.0), componentField(&second, terrain_id, "cell_0_1", "test.TerrainCell", "height").?.f32);

    // An override on the final generated field still applies on top of base + domain edits.
    try document.setFieldOverride(terrain_id, "cell_1_1", "test.TerrainCell", "height", .{ .f32 = 50.0 });
    var third = try expand(testing.allocator, &document, &terrain_definitions);
    defer third.deinit();
    try testing.expectEqual(@as(f32, 50.0), componentField(&third, terrain_id, "cell_1_1", "test.TerrainCell", "height").?.f32);

    try testing.expect(try document.clearDomainLayer(terrain_id, "sculpt"));
    try testing.expect(!try document.clearDomainLayer(terrain_id, "missing"));
    _ = try document.clearOverride(terrain_id, "cell_1_1");
    var fourth = try expand(testing.allocator, &document, &terrain_definitions);
    defer fourth.deinit();
    try testing.expectEqual(@as(f32, 5.0), componentField(&fourth, terrain_id, "cell_1_1", "test.TerrainCell", "height").?.f32);
}

var cache_test_generator_calls: usize = 0;

fn cachedGenerator(allocator: Allocator, params: Params) anyerror!GeneratedNode {
    cache_test_generator_calls += 1;
    const base: f32 = @floatCast(params.float("amplitude"));
    const value = edits_mod.applyHeightEdits(base, params.domainEdits("tune"), 0, 0);
    const fields = try allocator.dupe(FieldValue, &.{
        .{ .name = "value", .value = .{ .f32 = value } },
    });
    const components = try allocator.dupe(GeneratedComponent, &.{
        .{ .name = "test.CacheValue", .fields = fields },
    });
    const child = GeneratedNode{ .key = "body", .components = components };
    const children = try allocator.dupe(GeneratedNode, &.{child});
    return .{ .key = "", .children = children };
}

const cached_specs = [_]ParamSpec{
    .{ .name = "amplitude", .kind = .float, .default = .{ .float = 2.0 } },
};
const cached_definition = Definition{
    .name = "cached-thing",
    .specs = &cached_specs,
    .generate = cachedGenerator,
};
const cached_definitions = [_]Definition{cached_definition};

fn valueEql(a: Value, b: Value) bool {
    if (a.kind() != b.kind()) return false;
    return switch (a) {
        .f32 => |number| b.f32 == number,
        .f64 => |number| b.f64 == number,
        .i64 => |number| b.i64 == number,
        .u64 => |number| b.u64 == number,
        .boolean => |flag| b.boolean == flag,
        .bytes => |bytes| std.mem.eql(u8, bytes, b.bytes),
    };
}

fn resolvedScenesEqual(a: *const ResolvedScene, b: *const ResolvedScene) bool {
    if (a.nodes.len != b.nodes.len or a.diagnostics.len != b.diagnostics.len) return false;
    for (a.nodes, b.nodes) |first, second| {
        if (!first.id.eql(second.id)) return false;
        if (!first.instance_id.eql(second.instance_id)) return false;
        if ((first.parent == null) != (second.parent == null)) return false;
        if (first.parent != null and !first.parent.?.eql(second.parent.?)) return false;
        if (!std.mem.eql(u8, first.path, second.path)) return false;
        if (!std.mem.eql(u8, first.material, second.material)) return false;
        if (first.visible != second.visible or first.removed != second.removed) return false;
        if (!std.meta.eql(first.local, second.local)) return false;
        if (!std.meta.eql(first.overridden, second.overridden)) return false;
        if (first.components.len != second.components.len) return false;
        for (first.components, second.components) |first_component, second_component| {
            if (!std.mem.eql(u8, first_component.name, second_component.name)) return false;
            if (first_component.fields.len != second_component.fields.len) return false;
            for (first_component.fields, second_component.fields) |first_field, second_field| {
                if (!std.mem.eql(u8, first_field.name, second_field.name)) return false;
                if (!valueEql(first_field.value, second_field.value)) return false;
            }
        }
    }
    for (a.diagnostics, b.diagnostics) |first, second| {
        if (first.kind != second.kind or !first.instance_id.eql(second.instance_id)) return false;
        if (!std.mem.eql(u8, first.path, second.path)) return false;
    }
    return true;
}

test "expansion cache reuses generation, invalidates on inputs, and always equals cold expansion" {
    cache_test_generator_calls = 0;
    const thing_id = Id.fromWords(909, 1010);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(thing_id, &cached_definition, &.{});

    var cache = ExpansionCache.init(testing.allocator);
    defer cache.deinit();

    var first = try cache.expand(testing.allocator, &document, &cached_definitions);
    defer first.deinit();
    try testing.expectEqual(@as(usize, 1), cache_test_generator_calls);
    try testing.expectEqual(@as(usize, 1), cache.stats.generated_misses);
    try testing.expectEqual(@as(usize, 0), cache.stats.generated_hits);
    try testing.expectEqual(@as(f32, 2.0), componentField(&first, thing_id, "body", "test.CacheValue", "value").?.f32);

    // Unchanged document: no generator call. Overrides do not invalidate generation.
    try document.setFieldOverride(thing_id, "body", "test.CacheValue", "value", .{ .f32 = 99.0 });
    var overridden = try cache.expand(testing.allocator, &document, &cached_definitions);
    defer overridden.deinit();
    try testing.expectEqual(@as(usize, 1), cache_test_generator_calls);
    try testing.expectEqual(@as(usize, 1), cache.stats.generated_hits);
    try testing.expectEqual(@as(f32, 99.0), componentField(&overridden, thing_id, "body", "test.CacheValue", "value").?.f32);

    var cold_overridden = try expand(testing.allocator, &document, &cached_definitions);
    defer cold_overridden.deinit();
    try testing.expect(resolvedScenesEqual(&overridden, &cold_overridden));

    // A parameter change invalidates only this instance's generated root.
    _ = try document.setOverride(thing_id, "body", .{ .fields = &.{} });
    try document.setParam(thing_id, &cached_definition, "amplitude", .{ .float = 4.0 });
    var param_changed = try cache.expand(testing.allocator, &document, &cached_definitions);
    defer param_changed.deinit();
    // The previous cold control also ran the generator once (call 2), so this cache miss is
    // call 3.
    try testing.expectEqual(@as(usize, 3), cache_test_generator_calls);
    try testing.expectEqual(@as(usize, 2), cache.stats.generated_misses);
    try testing.expectEqual(@as(f32, 4.0), componentField(&param_changed, thing_id, "body", "test.CacheValue", "value").?.f32);

    // Domain edits participate in the cache key.
    try document.addDomainEdit(thing_id, "tune", .{ .height_delta = .{ .x = 0, .z = 0, .delta = 1.5 } });
    var edit_changed = try cache.expand(testing.allocator, &document, &cached_definitions);
    defer edit_changed.deinit();
    try testing.expectEqual(@as(usize, 4), cache_test_generator_calls);
    try testing.expectEqual(@as(f32, 5.5), componentField(&edit_changed, thing_id, "body", "test.CacheValue", "value").?.f32);

    var cold_edit = try expand(testing.allocator, &document, &cached_definitions);
    defer cold_edit.deinit();
    try testing.expectEqual(@as(usize, 5), cache_test_generator_calls);
    try testing.expect(resolvedScenesEqual(&edit_changed, &cold_edit));

    // Returning to the previous parameter value still misses because the last cached input
    // was the edited document; correctness is preserved and cold equivalence holds.
    try document.setParam(thing_id, &cached_definition, "amplitude", .{ .float = 2.0 });
    var combined = try cache.expand(testing.allocator, &document, &cached_definitions);
    defer combined.deinit();
    var cold_combined = try expand(testing.allocator, &document, &cached_definitions);
    defer cold_combined.deinit();
    try testing.expect(resolvedScenesEqual(&combined, &cold_combined));
}

const mixed_specs = [_]ParamSpec{
    .{ .name = "base_tile", .kind = .int, .default = .{ .int = 1 } },
    .{ .name = "base_distance", .kind = .float, .default = .{ .float = -1.0 } },
};

fn mixedGenerator(allocator: Allocator, params: Params) anyerror!GeneratedNode {
    const tile_base: u32 = @intCast(params.int("base_tile"));
    const tile = edits_mod.applyTileEdits(tile_base, params.domainEdits("tiles"), 2, 3);
    const voxel = edits_mod.applyVoxelEdits(.{ .solid = false, .material = 0 }, params.domainEdits("voxels"), 1, 2, 3);
    const sdf = edits_mod.applySdfEdits(@floatCast(params.float("base_distance")), params.domainEdits("shapes"), .{ 0.5, 0, 0 });
    const fields = try allocator.dupe(FieldValue, &.{
        .{ .name = "tile", .value = .{ .u64 = tile } },
        .{ .name = "voxel_solid", .value = .{ .boolean = voxel.solid } },
        .{ .name = "voxel_material", .value = .{ .u64 = voxel.material } },
        .{ .name = "sdf", .value = .{ .f32 = sdf } },
    });
    const components = try allocator.dupe(GeneratedComponent, &.{
        .{ .name = "test.Mixed", .fields = fields },
    });
    const child = GeneratedNode{ .key = "sample", .components = components };
    const children = try allocator.dupe(GeneratedNode, &.{child});
    return .{ .key = "", .children = children };
}
const mixed_definition = Definition{ .name = "mixed", .specs = &mixed_specs, .generate = mixedGenerator };
const mixed_definitions = [_]Definition{mixed_definition};

test "tile, voxel, and SDF layer edits reach generators and survive base parameter changes" {
    const mixed_id = Id.fromWords(111, 222);
    var document = Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(mixed_id, &mixed_definition, &.{});
    try document.addDomainEdit(mixed_id, "tiles", .{ .tile_paint = .{ .x = 2, .y = 3, .tile = 8 } });
    try document.addDomainEdit(mixed_id, "voxels", .{ .voxel_change = .{ .x = 1, .y = 2, .z = 3, .solid = true, .material = 6 } });
    try document.addDomainEdit(mixed_id, "shapes", .{ .sdf_edit = .{
        .operation = .subtract,
        .primitive = .{ .sphere = .{ .center = .{ 0.5, 0, 0 }, .radius = 0.25 } },
    } });

    var first = try expand(testing.allocator, &document, &mixed_definitions);
    defer first.deinit();
    try testing.expectEqual(@as(u64, 8), componentField(&first, mixed_id, "sample", "test.Mixed", "tile").?.u64);
    try testing.expect(componentField(&first, mixed_id, "sample", "test.Mixed", "voxel_solid").?.boolean);
    try testing.expectEqual(@as(u64, 6), componentField(&first, mixed_id, "sample", "test.Mixed", "voxel_material").?.u64);
    try testing.expectEqual(@as(f32, 0.25), componentField(&first, mixed_id, "sample", "test.Mixed", "sdf").?.f32);

    try document.setParam(mixed_id, &mixed_definition, "base_tile", .{ .int = 4 });
    try document.setParam(mixed_id, &mixed_definition, "base_distance", .{ .float = -2.0 });
    var second = try expand(testing.allocator, &document, &mixed_definitions);
    defer second.deinit();
    // The painted tile still overrides the new base; voxel edits still apply; the SDF
    // subtraction of the sphere still cuts the point despite the new base distance.
    try testing.expectEqual(@as(u64, 8), componentField(&second, mixed_id, "sample", "test.Mixed", "tile").?.u64);
    try testing.expect(componentField(&second, mixed_id, "sample", "test.Mixed", "voxel_solid").?.boolean);
    try testing.expectEqual(@as(f32, 0.25), componentField(&second, mixed_id, "sample", "test.Mixed", "sdf").?.f32);
}
