//! Shared project validation for the editor, play preflight, and headless tests.
//!
//! Validation is read-only: it inspects the project manifest/catalog, authored scene
//! documents, embedded model instances, script declarations, and behavior overrides without
//! mutating them. Issues carry an optional scene/node target so the editor can open the
//! problem in one action.

const std = @import("std");
const Id = @import("../core/id.zig").Id;
const model = @import("../model.zig");
const scene_document = @import("../scene_document.zig");
const script_runtime = @import("../editor/script_runtime.zig");
const behavior_schema = @import("../behavior_schema.zig");
const prefab = @import("../prefab.zig");
const data_assets = @import("../data_assets.zig");
const scenario_mod = @import("../project/scenario.zig");
const animation_mod = @import("../animation.zig");
const ui_texture = @import("../ui/texture.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const AssetKind = enum {
    mesh,
    model,
    texture,
    sound,
    tileset,
    tilemap,
    level,
    script,
    prefab,

    pub fn label(self: AssetKind) []const u8 {
        return switch (self) {
            .mesh => "mesh",
            .model => "model",
            .texture => "texture",
            .sound => "sound",
            .tileset => "tileset",
            .tilemap => "tilemap",
            .level => "level",
            .script => "script",
            .prefab => "prefab",
        };
    }

    pub fn pluralLabel(self: AssetKind) []const u8 {
        return switch (self) {
            .mesh => "Meshes",
            .model => "Models",
            .texture => "Textures",
            .sound => "Sounds",
            .tileset => "Tilesets",
            .tilemap => "Tilemaps",
            .level => "Levels",
            .script => "Scripts",
            .prefab => "Prefabs",
        };
    }

    pub fn parseLabel(text: []const u8) ?AssetKind {
        if (std.ascii.eqlIgnoreCase(text, "mesh")) return .mesh;
        if (std.ascii.eqlIgnoreCase(text, "model")) return .model;
        if (std.ascii.eqlIgnoreCase(text, "texture")) return .texture;
        if (std.ascii.eqlIgnoreCase(text, "sound")) return .sound;
        if (std.ascii.eqlIgnoreCase(text, "tileset")) return .tileset;
        if (std.ascii.eqlIgnoreCase(text, "tilemap")) return .tilemap;
        if (std.ascii.eqlIgnoreCase(text, "level")) return .level;
        if (std.ascii.eqlIgnoreCase(text, "script")) return .script;
        if (std.ascii.eqlIgnoreCase(text, "prefab")) return .prefab;
        return null;
    }
};

pub const AssetStatus = enum { ok, missing, invalid };

pub const AssetInfo = struct {
    kind: AssetKind,
    name: []const u8,
    path: []const u8 = "",
    status: AssetStatus = .ok,
    detail: []const u8 = "",
};

pub const MeshHandleInfo = struct {
    handle: u64,
    asset_name: []const u8,
    part_name: []const u8 = "",
};

pub const Severity = enum { error_issue, warning };

pub const Issue = struct {
    severity: Severity,
    message: []const u8,
    scene_index: ?usize = null,
    scene_path: []const u8 = "",
    node_id: ?Id = null,
    node_index: ?usize = null,
    node_name: []const u8 = "",
    field_hint: []const u8 = "",
    asset_kind: ?AssetKind = null,
    asset_name: []const u8 = "",
};

pub const Context = struct {
    scene_paths: []const []const u8 = &.{},
    scenes: []const *const scene_document.SceneDocument = &.{},
    definitions: []const model.Definition = &.{},
    scripts: []const script_runtime.ScriptDefinition = &.{},
    assets: []const AssetInfo = &.{},
    mesh_handles: []const MeshHandleInfo = &.{},
    prefabs: []const prefab.Source = &.{},
    data: ?*const data_assets.Store = null,
    scenarios: []const scenario_mod.ScenarioAsset = &.{},
    animations: []const animation_mod.ClipAsset = &.{},
};

pub const Report = struct {
    arena: std.heap.ArenaAllocator,
    issues: []Issue = &.{},

    pub fn deinit(self: *Report) void {
        self.arena.deinit();
        self.* = undefined;
    }

    pub fn issueCount(self: *const Report) usize {
        return self.issues.len;
    }

    pub fn errorCount(self: *const Report) usize {
        var count: usize = 0;
        for (self.issues) |issue| {
            if (issue.severity == .error_issue) count += 1;
        }
        return count;
    }

    pub fn warningCount(self: *const Report) usize {
        var count: usize = 0;
        for (self.issues) |issue| {
            if (issue.severity == .warning) count += 1;
        }
        return count;
    }

    pub fn hasErrors(self: *const Report) bool {
        return self.errorCount() != 0;
    }
};

fn addAssetIssue(list: *ArrayList(Issue), arena: Allocator, asset: AssetInfo) !void {
    if (asset.status == .ok) return;
    const label = asset.kind.label();
    const status_text = if (asset.status == .missing) "missing" else "malformed";
    const message = if (asset.detail.len > 0)
        try std.fmt.allocPrint(arena, "{s} asset '{s}' is {s} at '{s}': {s}", .{ label, asset.name, status_text, asset.path, asset.detail })
    else
        try std.fmt.allocPrint(arena, "{s} asset '{s}' is {s} at '{s}'", .{ label, asset.name, status_text, asset.path });
    try list.append(arena, .{
        .severity = .error_issue,
        .message = message,
        .asset_kind = asset.kind,
        .asset_name = try arena.dupe(u8, asset.name),
    });
}

fn appendNodeIssue(
    list: *ArrayList(Issue),
    arena: Allocator,
    severity: Severity,
    scene_index: usize,
    scene_path: []const u8,
    node_index: usize,
    node: scene_document.SceneNode,
    field_hint: []const u8,
    comptime fmt: []const u8,
    args: anytype,
) !void {
    try list.append(arena, .{
        .severity = severity,
        .message = try std.fmt.allocPrint(arena, fmt, args),
        .scene_index = scene_index,
        .scene_path = try arena.dupe(u8, scene_path),
        .node_id = node.id,
        .node_index = node_index,
        .node_name = try arena.dupe(u8, node.name),
        .field_hint = field_hint,
    });
}

fn appendSceneIssue(
    list: *ArrayList(Issue),
    arena: Allocator,
    severity: Severity,
    scene_index: usize,
    scene_path: []const u8,
    field_hint: []const u8,
    comptime fmt: []const u8,
    args: anytype,
) !void {
    try list.append(arena, .{
        .severity = severity,
        .message = try std.fmt.allocPrint(arena, fmt, args),
        .scene_index = scene_index,
        .scene_path = try arena.dupe(u8, scene_path),
        .field_hint = field_hint,
    });
}

fn findAsset(assets: []const AssetInfo, kind: AssetKind, name: []const u8) ?AssetInfo {
    for (assets) |asset| {
        if (asset.kind == kind and std.mem.eql(u8, asset.name, name)) return asset;
    }
    return null;
}

fn assetAvailable(assets: []const AssetInfo, kind: AssetKind, name: []const u8) bool {
    if (name.len == 0) return true;
    if (kind == .mesh and (std.mem.eql(u8, name, "cube") or std.mem.eql(u8, name, "plane"))) return true;
    if (kind == .model and std.mem.eql(u8, name, "editor-box")) return true;
    const asset = findAsset(assets, kind, name) orelse return false;
    return asset.status == .ok;
}

fn findScript(scripts: []const script_runtime.ScriptDefinition, name: []const u8) ?*const script_runtime.ScriptDefinition {
    for (scripts) |*definition| {
        if (std.mem.eql(u8, definition.name, name)) return definition;
    }
    return null;
}

fn findBehaviorDeclaration(
    scripts: []const script_runtime.ScriptDefinition,
    behavior_name: []const u8,
) ?*const behavior_schema.Declaration {
    for (scripts) |definition| {
        if (!definition.valid) continue;
        const owned = definition.declaration orelse continue;
        if (std.mem.eql(u8, owned.decl.name, behavior_name)) return &owned.decl;
    }
    return null;
}

fn nodeHasComponent(node: scene_document.SceneNode, component_name: []const u8) bool {
    for (node.components) |component| {
        if (std.mem.eql(u8, component.name, component_name)) return true;
    }
    return false;
}

fn componentU64(node: scene_document.SceneNode, component_name: []const u8, field_name: []const u8) ?u64 {
    for (node.components) |component| {
        if (!std.mem.eql(u8, component.name, component_name)) continue;
        for (component.fields) |field| {
            if (!std.mem.eql(u8, field.name, field_name)) continue;
            return switch (field.value) {
                .u64 => |value| value,
                .i64 => |value| if (value >= 0) @intCast(value) else null,
                .f64 => |value| if (value >= 0 and value <= @as(f64, @floatFromInt(std.math.maxInt(u64)))) @intFromFloat(value) else null,
                else => null,
            };
        }
    }
    return null;
}

fn findMeshHandle(handles: []const MeshHandleInfo, handle: u64) ?MeshHandleInfo {
    for (handles) |entry| {
        if (entry.handle == handle) return entry;
    }
    return null;
}

fn findOrphanBehaviorParam(decl: *const behavior_schema.Declaration, param_name: []const u8) ?*const behavior_schema.ParamDecl {
    return decl.findParam(param_name);
}

fn storedBehaviorValue(attachment: scene_document.BehaviorAttachment, param_name: []const u8) ?@import("../ecs/component.zig").Value {
    for (attachment.params) |param| {
        if (std.mem.eql(u8, param.name, param_name)) return param.value;
    }
    return null;
}

fn paramKindAsset(kind: behavior_schema.ParamKind) ?AssetKind {
    return switch (kind) {
        .sound => .sound,
        .texture => .texture,
        .mesh => .mesh,
        .model => .model,
        .script => .script,
        else => null,
    };
}

fn validateScene(
    list: *ArrayList(Issue),
    arena: Allocator,
    ctx: Context,
    scene_index: usize,
    scene_path: []const u8,
    document: *const scene_document.SceneDocument,
) !void {
    var camera_count: usize = 0;
    for (document.nodes.items, 0..) |node, node_index| {
        if (node.id.isZero()) {
            try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "id", "node '{s}' has a missing persistent ID", .{node.name});
        }
        for (document.nodes.items[0..node_index]) |earlier| {
            if (earlier.id.eql(node.id)) {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "id", "duplicate persistent node ID on '{s}' (also used by '{s}')", .{ node.name, earlier.name });
                break;
            }
        }
        if (node.name.len == 0) {
            try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "name", "node at index {d} has an empty name", .{node_index});
        }
        if (node.kind == .camera3d or node.kind == .camera2d) camera_count += 1;

        if (node.parent) |parent_id| {
            if (document.findNodeConst(parent_id) == null) {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "parent", "node '{s}' references missing parent ID", .{node.name});
            }
            var current: ?Id = parent_id;
            var guard: usize = 0;
            while (current) |ancestor_id| {
                if (ancestor_id.eql(node.id)) {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "parent", "node '{s}' is part of an invalid hierarchy cycle", .{node.name});
                    break;
                }
                const ancestor = document.findNodeConst(ancestor_id) orelse break;
                current = ancestor.parent;
                guard += 1;
                if (guard > document.nodes.items.len + 1) {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "parent", "hierarchy cycle reaches beyond node '{s}'", .{node.name});
                    break;
                }
            }
        }

        if (node.script) |script_name| {
            if (findScript(ctx.scripts, script_name)) |definition| {
                if (!definition.valid or definition.diagnostic.len != 0) {
                    const diagnostic: []const u8 = if (definition.diagnostic.len != 0) definition.diagnostic else "script validation failed";
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "script", "script '{s}' on node '{s}' is invalid: {s}", .{ script_name, node.name, diagnostic });
                }
            } else {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "script", "node '{s}' references missing script '{s}'", .{ node.name, script_name });
            }
        } else if (node.kind == .script) {
            try appendNodeIssue(list, arena, .warning, scene_index, scene_path, node_index, node, "script", "script node '{s}' has no script attached", .{node.name});
        }

        // UI layout/render traversal only visits children carrying ui.Layout. A ui.Text (or
        // image) node without ui.Layout is silently invisible in every host; catch it here.
        if (nodeHasComponent(node, "ui.Text") and !nodeHasComponent(node, "ui.Layout")) {
            try appendNodeIssue(list, arena, .warning, scene_index, scene_path, node_index, node, "ui.Layout", "ui.Text node '{s}' has no ui.Layout component and will not be laid out or rendered", .{node.name});
        }
        if (nodeHasComponent(node, "ui.Image") and !nodeHasComponent(node, "ui.Layout")) {
            try appendNodeIssue(list, arena, .warning, scene_index, scene_path, node_index, node, "ui.Layout", "ui.Image node '{s}' has no ui.Layout component and will not be laid out or rendered", .{node.name});
        }

        if (node.kind == .mesh) {
            const handle = componentU64(node, "render.MeshInstance3D", "mesh");
            if (handle == null or handle.? == 0) {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "render.MeshInstance3D.mesh", "mesh node '{s}' has no mesh reference", .{node.name});
            } else if (findMeshHandle(ctx.mesh_handles, handle.?)) |mesh| {
                if (!assetAvailable(ctx.assets, .mesh, mesh.asset_name)) {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "render.MeshInstance3D.mesh", "mesh node '{s}' references missing or invalid mesh asset '{s}'", .{ node.name, mesh.asset_name });
                }
            } else {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "render.MeshInstance3D.mesh", "mesh node '{s}' references unknown mesh handle {d}", .{ node.name, handle.? });
            }
        }

        if (node.kind == .sprite) {
            const texture_id = componentU64(node, "render.Sprite", "texture_asset");
            if (texture_id == null or texture_id.? == 0) {
                try appendNodeIssue(list, arena, .warning, scene_index, scene_path, node_index, node, "render.Sprite.texture_asset", "sprite node '{s}' has no texture asset", .{node.name});
            } else {
                var matched = false;
                for (ctx.assets) |asset| {
                    if (asset.kind != .texture or asset.status != .ok) continue;
                    if (ui_texture.idFromName(asset.name) == @as(u32, @truncate(texture_id.?)) or
                        ui_texture.idFromName(asset.path) == @as(u32, @truncate(texture_id.?)))
                    {
                        matched = true;
                        break;
                    }
                }
                if (!matched) {
                    try appendNodeIssue(list, arena, .warning, scene_index, scene_path, node_index, node, "render.Sprite.texture_asset", "sprite node '{s}' references an unknown texture asset ID {d}", .{ node.name, texture_id.? });
                }
            }
        }

        if (node.kind == .tilemap) {
            if (node.tilemap_asset) |asset_name| {
                if (asset_name.len == 0) {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "tilemap_asset", "tilemap node '{s}' has an empty tilemap reference", .{node.name});
                } else if (findAsset(ctx.assets, .tilemap, asset_name)) |asset| {
                    if (asset.status != .ok) {
                        try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "tilemap_asset", "tilemap node '{s}' references {s} tilemap asset '{s}'", .{
                            node.name,
                            if (asset.status == .missing) "missing" else "invalid",
                            asset_name,
                        });
                    }
                } else {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "tilemap_asset", "tilemap node '{s}' references missing tilemap asset '{s}'", .{ node.name, asset_name });
                }
            } else {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "tilemap_asset", "tilemap node '{s}' has no tilemap asset reference", .{node.name});
            }
        }

        if (node.kind == .level) {
            if (node.level_asset) |asset_name| {
                if (asset_name.len == 0) {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "level_asset", "level node '{s}' has an empty level reference", .{node.name});
                } else if (findAsset(ctx.assets, .level, asset_name)) |asset| {
                    if (asset.status != .ok) {
                        try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "level_asset", "level node '{s}' references {s} level asset '{s}'", .{
                            node.name,
                            if (asset.status == .missing) "missing" else "invalid",
                            asset_name,
                        });
                    }
                } else {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "level_asset", "level node '{s}' references missing level asset '{s}'", .{ node.name, asset_name });
                }
            } else {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "level_asset", "level node '{s}' has no level asset reference", .{node.name});
            }
        }

        if (node.kind == .model_instance) {
            if (node.model_instance) |instance_id| {
                var instance_definition: ?[]const u8 = null;
                for (document.models.instances.items) |instance| {
                    if (instance.id.eql(instance_id)) {
                        instance_definition = instance.definition_name;
                        break;
                    }
                }
                if (instance_definition) |definition_name| {
                    if (model.findDefinition(ctx.definitions, definition_name) == null) {
                        try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "model_instance", "model node '{s}' targets missing model definition '{s}'", .{ node.name, definition_name });
                    }
                } else {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "model_instance", "model node '{s}' targets missing embedded model instance", .{node.name});
                }
            } else {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "model_instance", "model node '{s}' has no model target", .{node.name});
            }
        }

        const animator_clip = componentText(node, "animation.Animator", "clip");
        if (animator_clip.len != 0) {
            var clip_ok = false;
            for (ctx.animations) |*asset| {
                if (asset.status == .ok and std.mem.eql(u8, asset.name, animator_clip)) {
                    clip_ok = true;
                    break;
                }
            }
            if (!clip_ok) {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "animation.Animator.clip", "node '{s}' references missing or invalid animation clip '{s}'", .{ node.name, animator_clip });
            }
        }

        const data_schema_ref = componentText(node, "data.RecordRef", "schema");
        const data_record_ref = componentText(node, "data.RecordRef", "record");
        if (data_schema_ref.len != 0 or data_record_ref.len != 0) {
            if (ctx.data) |store| {
                if (data_schema_ref.len == 0) {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "data.RecordRef.schema", "data record reference on node '{s}' has no schema", .{node.name});
                } else {
                    const schema_asset = store.findSchemaConst(data_schema_ref);
                    if (schema_asset == null or schema_asset.?.status != .ok) {
                        try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "data.RecordRef.schema", "node '{s}' references missing data schema '{s}'", .{ node.name, data_schema_ref });
                    } else if (data_record_ref.len == 0) {
                        try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "data.RecordRef.record", "data record reference on node '{s}' has an empty record for schema '{s}'", .{ node.name, data_schema_ref });
                    } else if (store.findRecordForSchema(data_schema_ref, data_record_ref) == null) {
                        try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "data.RecordRef.record", "node '{s}' references missing data record '{s}' in schema '{s}'", .{ node.name, data_record_ref, data_schema_ref });
                    }
                }
            }
        }

        for (node.behaviors, 0..) |attachment, behavior_index| {
            for (node.behaviors[0..behavior_index]) |earlier| {
                if (std.mem.eql(u8, earlier.name, attachment.name)) {
                    try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, "behaviors", "node '{s}' has duplicate behavior '{s}'", .{ node.name, attachment.name });
                    break;
                }
            }
            const field_hint = behaviorFieldHint(node, attachment);
            if (findBehaviorDeclaration(ctx.scripts, attachment.name)) |decl| {
                for (attachment.params, 0..) |stored, param_index| {
                    if (stored.name.len == 0) {
                        try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "behavior '{s}' on '{s}' has an empty parameter name", .{ attachment.name, node.name });
                        continue;
                    }
                    for (attachment.params[0..param_index]) |earlier| {
                        if (std.mem.eql(u8, earlier.name, stored.name)) {
                            try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "behavior '{s}' on '{s}' has duplicate parameter '{s}'", .{ attachment.name, node.name, stored.name });
                            break;
                        }
                    }
                    if (findOrphanBehaviorParam(decl, stored.name)) |param| {
                        if (!behavior_schema.validateOverride(param, stored.value)) {
                            try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "behavior '{s}' parameter '{s}' on '{s}' is incompatible with its declaration", .{ attachment.name, stored.name, node.name });
                        }
                    } else {
                        try appendNodeIssue(list, arena, .warning, scene_index, scene_path, node_index, node, field_hint, "removed behavior parameter '{s}' on '{s}.{s}' is preserved", .{ stored.name, node.name, attachment.name });
                    }
                }
                for (decl.params) |*param| {
                    if (param.kind == .data) {
                        const value = if (storedBehaviorValue(attachment, param.name)) |stored|
                            behavior_schema.resolveValue(param, stored)
                        else
                            behavior_schema.resolveValue(param, null);
                        const record_id: []const u8 = if (value == .bytes) value.bytes else "";
                        if (ctx.data) |store| {
                            if (param.schema.len == 0) {
                                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "behavior '{s}' parameter '{s}' on '{s}' has no data schema", .{ attachment.name, param.name, node.name });
                            } else if (store.findSchemaConst(param.schema) == null or store.findSchemaConst(param.schema).?.status != .ok) {
                                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "behavior '{s}' parameter '{s}' on '{s}' references missing data schema '{s}'", .{ attachment.name, param.name, node.name, param.schema });
                            } else if (record_id.len == 0) {
                                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "behavior '{s}' parameter '{s}' on '{s}' has an empty data record in schema '{s}'", .{ attachment.name, param.name, node.name, param.schema });
                            } else if (store.findRecordForSchema(param.schema, record_id) == null) {
                                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "behavior '{s}' parameter '{s}' on '{s}' references missing data record '{s}' in schema '{s}'", .{ attachment.name, param.name, node.name, record_id, param.schema });
                            }
                        }
                        continue;
                    }
                    const asset_kind = paramKindAsset(param.kind) orelse continue;
                    const value = if (storedBehaviorValue(attachment, param.name)) |stored|
                        behavior_schema.resolveValue(param, stored)
                    else
                        behavior_schema.resolveValue(param, null);
                    if (value != .bytes or value.bytes.len == 0) continue;
                    if (!assetAvailable(ctx.assets, asset_kind, value.bytes)) {
                        try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "behavior '{s}' parameter '{s}' on '{s}' references missing {s} asset '{s}'", .{
                            attachment.name,
                            param.name,
                            node.name,
                            asset_kind.label(),
                            value.bytes,
                        });
                    }
                }
            } else {
                try appendNodeIssue(list, arena, .error_issue, scene_index, scene_path, node_index, node, field_hint, "missing behavior '{s}' on node '{s}' (no valid script declares it)", .{ attachment.name, node.name });
            }
        }
    }

    if (document.reference) |reference| {
        if (reference.asset_path.len > 0) {
            var matched = false;
            for (ctx.assets) |asset| {
                if (asset.kind != .texture or asset.status != .ok) continue;
                if (std.mem.eql(u8, asset.name, reference.asset_path) or
                    std.mem.eql(u8, asset.path, reference.asset_path) or
                    std.mem.eql(u8, std.fs.path.stem(asset.path), reference.asset_path) or
                    std.mem.eql(u8, std.fs.path.stem(reference.asset_path), asset.name))
                {
                    matched = true;
                    break;
                }
            }
            if (!matched) {
                try appendSceneIssue(list, arena, .warning, scene_index, scene_path, "reference", "reference image '{s}' is missing from project textures", .{reference.asset_path});
            }
        }
    }
    if (camera_count == 0) {
        try appendSceneIssue(list, arena, .warning, scene_index, scene_path, "camera", "scene '{s}' has no camera node; preview and play use a fallback camera", .{scene_path});
    }
}

fn behaviorFieldHint(node: scene_document.SceneNode, attachment: scene_document.BehaviorAttachment) []const u8 {
    _ = node;
    _ = attachment;
    return "behaviors";
}

fn validateDataStore(list: *ArrayList(Issue), arena: Allocator, store: *const data_assets.Store) !void {
    for (store.schemas.items) |*schema_asset| {
        switch (schema_asset.status) {
            .missing => {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "data schema '{s}' is missing at '{s}'", .{ schema_asset.name, schema_asset.path }),
                    .field_hint = "data",
                });
                continue;
            },
            .invalid => {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "data schema '{s}' is malformed at '{s}': {s}", .{ schema_asset.name, schema_asset.path, schema_asset.diagnostic }),
                    .field_hint = "data",
                });
                continue;
            },
            .ok => {},
        }
        const schema = schema_asset.schema orelse continue;
        if (!std.mem.eql(u8, schema.name, schema_asset.name)) {
            try list.append(arena, .{
                .severity = .error_issue,
                .message = try std.fmt.allocPrint(arena, "data schema name '{s}' does not match manifest name '{s}'", .{ schema.name, schema_asset.name }),
                .field_hint = "data",
            });
        }
        for (schema.fields, 0..) |field, field_index| {
            if (field.name.len == 0) {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "data schema '{s}' has an empty field name", .{schema_asset.name}),
                    .field_hint = "data",
                });
            }
            for (schema.fields[0..field_index]) |earlier| {
                if (std.mem.eql(u8, earlier.name, field.name)) {
                    try list.append(arena, .{
                        .severity = .error_issue,
                        .message = try std.fmt.allocPrint(arena, "data schema '{s}' has duplicate field '{s}'", .{ schema_asset.name, field.name }),
                        .field_hint = "data",
                    });
                    break;
                }
            }
            if (!field.default_valid) {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "data schema '{s}' field '{s}' has an invalid default value", .{ schema_asset.name, field.name }),
                    .field_hint = "data",
                });
            }
            if (field.kind == .enumeration) {
                if (field.options.len == 0) {
                    try list.append(arena, .{
                        .severity = .error_issue,
                        .message = try std.fmt.allocPrint(arena, "data schema '{s}' enum field '{s}' has no options", .{ schema_asset.name, field.name }),
                        .field_hint = "data",
                    });
                }
                for (field.options, 0..) |option, option_index| {
                    for (field.options[0..option_index]) |earlier| {
                        if (std.mem.eql(u8, earlier, option)) {
                            try list.append(arena, .{
                                .severity = .error_issue,
                                .message = try std.fmt.allocPrint(arena, "data schema '{s}' enum field '{s}' has duplicate option '{s}'", .{ schema_asset.name, field.name, option }),
                                .field_hint = "data",
                            });
                            break;
                        }
                    }
                }
            }
        }
    }
    for (store.tables.items) |*table| {
        switch (table.status) {
            .missing => {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "data table '{s}' is missing at '{s}'", .{ table.name, table.path }),
                    .field_hint = "data",
                });
                continue;
            },
            .invalid => {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "data table '{s}' is malformed at '{s}': {s}", .{ table.name, table.path, table.diagnostic }),
                    .field_hint = "data",
                });
                continue;
            },
            .ok => {},
        }
        if (table.schema_name.len == 0) {
            try list.append(arena, .{
                .severity = .error_issue,
                .message = try std.fmt.allocPrint(arena, "data table '{s}' has no schema reference", .{table.name}),
                .field_hint = "data",
            });
        }
        const schema_asset: ?*const data_assets.SchemaAsset = store.findSchemaConst(table.schema_name);
        const schema: ?*const data_assets.Schema = if (schema_asset) |asset|
            if (asset.status == .ok) if (asset.schema) |*decl| decl else null else null
        else
            null;
        if (table.schema_name.len != 0 and schema == null) {
            try list.append(arena, .{
                .severity = .error_issue,
                .message = try std.fmt.allocPrint(arena, "data table '{s}' references missing schema '{s}'", .{ table.name, table.schema_name }),
                .field_hint = "data",
            });
        }
        for (table.records, 0..) |record, record_index| {
            if (record.id.len == 0) {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "data table '{s}' has a record with an empty id", .{table.name}),
                    .field_hint = "data",
                });
            }
            for (table.records[0..record_index]) |earlier| {
                if (std.mem.eql(u8, earlier.id, record.id)) {
                    try list.append(arena, .{
                        .severity = .error_issue,
                        .message = try std.fmt.allocPrint(arena, "data table '{s}' has duplicate record id '{s}'", .{ table.name, record.id }),
                        .field_hint = "data",
                    });
                    break;
                }
            }
            for (record.fields, 0..) |field, field_index| {
                for (record.fields[0..field_index]) |earlier| {
                    if (std.mem.eql(u8, earlier.name, field.name)) {
                        try list.append(arena, .{
                            .severity = .error_issue,
                            .message = try std.fmt.allocPrint(arena, "data record '{s}' has duplicate field '{s}'", .{ record.id, field.name }),
                            .field_hint = "data",
                        });
                        break;
                    }
                }
                const schema_field = if (schema) |decl| decl.findField(field.name) else null;
                if (schema != null and schema_field == null) {
                    try list.append(arena, .{
                        .severity = .warning,
                        .message = try std.fmt.allocPrint(arena, "data record '{s}' field '{s}' is not in schema '{s}'; preserved", .{ record.id, field.name, table.schema_name }),
                        .field_hint = "data",
                    });
                    continue;
                }
                if (schema_field) |decl_field| {
                    _ = data_assets.parseValue(arena, decl_field.kind, decl_field.options, field.text) catch |err| {
                        try list.append(arena, .{
                            .severity = .error_issue,
                            .message = try std.fmt.allocPrint(arena, "data record '{s}' field '{s}' is invalid for schema '{s}': {s}", .{ record.id, field.name, table.schema_name, @errorName(err) }),
                            .field_hint = "data",
                        });
                    };
                }
            }
        }
    }
}

fn validateAnimations(list: *ArrayList(Issue), arena: Allocator, ctx: Context) !void {
    for (ctx.animations) |*asset| {
        switch (asset.status) {
            .missing => {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "animation clip '{s}' is missing at '{s}'", .{ asset.name, asset.path }),
                    .field_hint = "animation",
                });
            },
            .invalid => {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "animation clip '{s}' is malformed at '{s}': {s}", .{ asset.name, asset.path, asset.diagnostic }),
                    .field_hint = "animation",
                });
            },
            .ok => {},
        }
    }
}

fn validateScenarios(list: *ArrayList(Issue), arena: Allocator, ctx: Context) !void {
    for (ctx.scenarios) |*asset| {
        switch (asset.status) {
            .missing => {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "scenario '{s}' is missing at '{s}'", .{ asset.name, asset.path }),
                    .field_hint = "scenario",
                });
                continue;
            },
            .invalid => {
                try list.append(arena, .{
                    .severity = .error_issue,
                    .message = try std.fmt.allocPrint(arena, "scenario '{s}' is malformed at '{s}': {s}", .{ asset.name, asset.path, asset.diagnostic }),
                    .field_hint = "scenario",
                });
                continue;
            },
            .ok => {},
        }
        const parsed = asset.scenario orelse continue;
        if (parsed.name.len != 0 and !std.mem.eql(u8, parsed.name, asset.name)) {
            try list.append(arena, .{
                .severity = .warning,
                .message = try std.fmt.allocPrint(arena, "scenario name '{s}' differs from manifest name '{s}'", .{ parsed.name, asset.name }),
                .field_hint = "scenario",
            });
        }
        var scene_found = false;
        for (ctx.scene_paths) |scene_path| {
            if (std.mem.eql(u8, scene_path, parsed.scene)) {
                scene_found = true;
                break;
            }
        }
        if (!scene_found) {
            try list.append(arena, .{
                .severity = .error_issue,
                .message = try std.fmt.allocPrint(arena, "scenario '{s}' references missing scene '{s}'", .{ asset.name, parsed.scene }),
                .field_hint = "scenario",
            });
        }
    }
}

fn componentText(node: scene_document.SceneNode, component_name: []const u8, field_name: []const u8) []const u8 {
    for (node.components) |component| {
        if (!std.mem.eql(u8, component.name, component_name)) continue;
        for (component.fields) |field| {
            if (!std.mem.eql(u8, field.name, field_name)) continue;
            if (field.value == .bytes) return std.mem.sliceTo(field.value.bytes, 0);
            return "";
        }
        return "";
    }
    return "";
}

fn validatePrefabData(
    list: *ArrayList(Issue),
    arena: Allocator,
    ctx: Context,
    scene_index: usize,
    scene_path: []const u8,
    document: *const scene_document.SceneDocument,
) !void {
    if (!prefab.hasPrefabInstances(document) and document.prefabs.instances.items.len == 0) return;
    if (prefab.hasPrefabInstances(document)) {
        var expanded = prefab.expand(arena, document, ctx.prefabs, &.{}) catch |err| {
            const message = try std.fmt.allocPrint(arena, "prefab expansion failed: {s}", .{@errorName(err)});
            try list.append(arena, .{
                .severity = .error_issue,
                .message = message,
                .scene_index = scene_index,
                .scene_path = try arena.dupe(u8, scene_path),
            });
            return;
        };
        defer expanded.deinit();
        for (expanded.diagnostics) |diagnostic| {
            const owner_id = diagnostic.owner_root_id;
            const node = if (owner_id) |id| document.findNodeConst(id) else null;
            const severity: Severity = if (diagnostic.severity == .warning) .warning else .error_issue;
            try list.append(arena, .{
                .severity = severity,
                .message = try arena.dupe(u8, diagnostic.message),
                .scene_index = scene_index,
                .scene_path = try arena.dupe(u8, scene_path),
                .node_id = owner_id,
                .node_index = if (owner_id) |id| document.nodeIndex(id) else null,
                .node_name = if (node) |entry| try arena.dupe(u8, entry.name) else "",
                .field_hint = "prefab",
            });
        }
    }
    for (document.prefabs.instances.items) |instance| {
        const node = document.findNodeConst(instance.id) orelse {
            const hex = instance.id.toHex();
            try list.append(arena, .{
                .severity = .warning,
                .message = try std.fmt.allocPrint(arena, "prefab instance data for missing scene node {s} is preserved", .{&hex}),
                .scene_index = scene_index,
                .scene_path = try arena.dupe(u8, scene_path),
                .field_hint = "prefab",
            });
            continue;
        };
        if (node.kind != .prefab_instance) {
            try appendNodeIssue(list, arena, .warning, scene_index, scene_path, document.nodeIndex(node.id) orelse 0, node.*, "prefab", "prefab instance data on node '{s}' is not linked to a prefab instance node", .{node.name});
            continue;
        }
        const asset_name = node.prefab_asset orelse "";
        const summaries = prefab.collectOverrideSummaries(arena, document, ctx.prefabs, node.id, asset_name) catch &.{};
        for (summaries) |summary| {
            if (!summary.orphan) continue;
            if (summary.kind != .component_field and summary.kind != .behavior_param) continue;
            try appendNodeIssue(list, arena, .warning, scene_index, scene_path, document.nodeIndex(node.id) orelse 0, node.*, "prefab", "orphaned prefab override ({s}: {s}) is preserved", .{ summary.local_name, summary.label });
        }
    }
}

/// Validate the current project context and return an owned report. The report contains
/// all detected errors and warnings in deterministic order.
pub fn validate(backing: Allocator, ctx: Context) !Report {
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const allocator = arena.allocator();
    var issues: ArrayList(Issue) = .empty;

    for (ctx.assets) |asset| {
        try addAssetIssue(&issues, allocator, asset);
    }
    if (ctx.data) |store| {
        try validateDataStore(&issues, allocator, store);
    }
    try validateScenarios(&issues, allocator, ctx);
    try validateAnimations(&issues, allocator, ctx);
    const scene_count = @min(ctx.scenes.len, ctx.scene_paths.len);
    for (ctx.scenes[0..scene_count], ctx.scene_paths[0..scene_count]) |document, scene_path| {
        const scene_index = indexOfScene(ctx, document);
        try validateScene(&issues, allocator, ctx, scene_index, scene_path, document);
        try validatePrefabData(&issues, allocator, ctx, scene_index, scene_path, document);
    }
    const slice = try issues.toOwnedSlice(allocator);
    return .{ .arena = arena, .issues = slice };
}

fn indexOfScene(ctx: Context, document: *const scene_document.SceneDocument) usize {
    for (ctx.scenes, 0..) |scene, index| {
        if (scene == document) return index;
    }
    return 0;
}

const testing = std.testing;

test "project validation reports duplicate IDs, hierarchy, asset, model, tilemap, and mesh issues" {
    var document = scene_document.SceneDocument.init(testing.allocator);
    defer document.deinit();
    const root = Id.fromWords(90, 1);
    const orphan = Id.fromWords(90, 2);
    const missing_parent = Id.fromWords(90, 99);
    try document.addNode(.{ .id = root, .name = "Root", .kind = .group });
    var duplicate_node = scene_document.SceneNode{ .id = root, .name = "Duplicate", .kind = .group };
    duplicate_node.name = "Duplicate";
    try document.nodes.append(document.arena.allocator(), duplicate_node);
    try document.addNode(.{ .id = orphan, .parent = missing_parent, .name = "Orphan", .kind = .group });
    var mesh_fields = [_]model.FieldValue{
        .{ .name = "mesh", .value = .{ .u64 = 77 } },
    };
    var mesh_components = [_]model.GeneratedComponent{
        .{ .name = "render.MeshInstance3D", .fields = &mesh_fields },
    };
    try document.addNode(.{
        .id = Id.fromWords(90, 3),
        .parent = root,
        .name = "Broken Mesh",
        .kind = .mesh,
        .components = &mesh_components,
    });
    try document.addNode(.{
        .id = Id.fromWords(90, 4),
        .parent = root,
        .name = "Broken Map",
        .kind = .tilemap,
        .tilemap_asset = "missing_map",
    });
    try document.addNode(.{
        .id = Id.fromWords(90, 5),
        .parent = root,
        .name = "Broken Model",
        .kind = .model_instance,
        .model_instance = Id.fromWords(90, 500),
    });

    const scene_paths = [_][]const u8{"scenes/broken.scene"};
    const scenes = [_]*const scene_document.SceneDocument{&document};
    const assets = [_]AssetInfo{
        .{ .kind = .tilemap, .name = "missing_map", .path = "tiles/missing.ltmap", .status = .missing },
        .{ .kind = .texture, .name = "missing_tex", .path = "assets/missing.png", .status = .invalid, .detail = "decode failed" },
    };
    const handles = [_]MeshHandleInfo{.{ .handle = 1, .asset_name = "cube", .part_name = "cube" }};
    var report = try validate(testing.allocator, .{
        .scene_paths = &scene_paths,
        .scenes = &scenes,
        .assets = &assets,
        .mesh_handles = &handles,
    });
    defer report.deinit();
    try testing.expect(report.errorCount() >= 7);
    try testing.expect(report.warningCount() >= 1);
    var saw_duplicate = false;
    var saw_parent = false;
    var saw_mesh = false;
    var saw_tilemap = false;
    var saw_model = false;
    var saw_asset = false;
    for (report.issues) |issue| {
        if (std.mem.indexOf(u8, issue.message, "duplicate persistent node ID") != null) saw_duplicate = true;
        if (std.mem.indexOf(u8, issue.message, "missing parent ID") != null) saw_parent = true;
        if (std.mem.indexOf(u8, issue.message, "unknown mesh handle") != null) saw_mesh = true;
        if (std.mem.indexOf(u8, issue.message, "missing tilemap asset") != null) saw_tilemap = true;
        if (std.mem.indexOf(u8, issue.message, "missing embedded model instance") != null) saw_model = true;
        if (std.mem.indexOf(u8, issue.message, "malformed at 'assets/missing.png'") != null) saw_asset = true;
    }
    try testing.expect(saw_duplicate and saw_parent and saw_mesh and saw_tilemap and saw_model and saw_asset);
}

test "project validation reports missing, cyclic, and orphaned prefab references" {
    var door = try prefab.Source.init(testing.allocator, "door", "prefabs/door.lprefab");
    defer door.deinit(testing.allocator);
    try door.document.setName("door");
    const door_root = Id.fromWords(0xE001, 1);
    const door_child = Id.fromWords(0xE001, 2);
    try door.document.addNode(.{ .id = door_root, .name = "Door", .kind = .group });
    var door_fields = [_]model.FieldValue{
        .{ .name = "mesh", .value = .{ .u64 = 1 } },
    };
    var door_components = [_]model.GeneratedComponent{
        .{ .name = "render.MeshInstance3D", .fields = &door_fields },
    };
    try door.document.addNode(.{
        .id = door_child,
        .parent = door_root,
        .name = "Panel",
        .kind = .mesh,
        .components = &door_components,
    });
    var loop = try prefab.Source.init(testing.allocator, "loop", "prefabs/loop.lprefab");
    defer loop.deinit(testing.allocator);
    try loop.document.setName("loop");
    const loop_root = Id.fromWords(0xE001, 10);
    try loop.document.addNode(.{ .id = loop_root, .name = "Loop", .kind = .group });
    try loop.document.addNode(.{
        .id = Id.fromWords(0xE001, 11),
        .parent = loop_root,
        .name = "Loop Self",
        .kind = .prefab_instance,
        .prefab_asset = "loop",
    });

    var document = scene_document.SceneDocument.init(testing.allocator);
    defer document.deinit();
    const root = Id.fromWords(0xE001, 100);
    try document.addNode(.{ .id = root, .name = "Root", .kind = .group });
    try document.addNode(.{
        .id = Id.fromWords(0xE001, 101),
        .parent = root,
        .name = "Missing",
        .kind = .prefab_instance,
        .prefab_asset = "missing",
    });
    const loop_instance = Id.fromWords(0xE001, 102);
    try document.addNode(.{
        .id = loop_instance,
        .parent = root,
        .name = "Loop Instance",
        .kind = .prefab_instance,
        .prefab_asset = "loop",
    });
    const door_instance = Id.fromWords(0xE001, 103);
    try document.addNode(.{
        .id = door_instance,
        .parent = root,
        .name = "Door Instance",
        .kind = .prefab_instance,
        .prefab_asset = "door",
    });
    try document.prefabs.setAssetName(door_instance, "door");
    try document.prefabs.setComponentFieldOverride(door_instance, door_child, "render.MeshInstance3D", "removed_field", .{ .u64 = 1 });

    const scene_paths = [_][]const u8{"scenes/main.scene"};
    const scenes = [_]*const scene_document.SceneDocument{&document};
    const prefabs = [_]prefab.Source{ door, loop };
    var report = try validate(testing.allocator, .{
        .scene_paths = &scene_paths,
        .scenes = &scenes,
        .prefabs = &prefabs,
        .assets = &[_]AssetInfo{
            .{ .kind = .prefab, .name = "door", .path = "prefabs/door.lprefab", .status = .ok },
            .{ .kind = .prefab, .name = "loop", .path = "prefabs/loop.lprefab", .status = .ok },
        },
    });
    defer report.deinit();
    var saw_missing = false;
    var saw_cycle = false;
    var saw_orphan = false;
    for (report.issues) |issue| {
        if (std.mem.indexOf(u8, issue.message, "prefab asset 'missing' is missing") != null) saw_missing = true;
        if (std.mem.indexOf(u8, issue.message, "prefab cycle detected") != null) saw_cycle = true;
        if (std.mem.indexOf(u8, issue.message, "orphaned prefab override") != null) saw_orphan = true;
    }
    try testing.expect(saw_missing and saw_cycle and saw_orphan);
}
