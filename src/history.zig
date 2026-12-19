//! Undo/redo for semantic model document edits.
//!
//! Edits are stored as the intent (parameter change or override change) with before/after
//! values, not as ECS diffs. Undoing and redoing therefore go through the same document API as
//! a user edit and keep generator invalidation/override semantics consistent.

const std = @import("std");
const Id = @import("core/id.zig").Id;
const model = @import("model.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const HistoryError = error{
    OutOfMemory,
    NothingToUndo,
    NothingToRedo,
} || model.DocumentError;

const OwnedOverride = struct {
    local: ?model.Transform = null,
    material: ?[]u8 = null,
    visible: ?bool = null,
    removed: bool = false,
    fields: []model.ComponentFieldOverride = &.{},

    fn init(allocator: Allocator, override: model.NodeOverride) !OwnedOverride {
        var result: OwnedOverride = .{
            .local = override.local,
            .material = if (override.material) |material| try allocator.dupe(u8, material) else null,
            .visible = override.visible,
            .removed = override.removed,
        };
        errdefer result.deinit(allocator);
        if (override.fields.len != 0) {
            const fields = try allocator.alloc(model.ComponentFieldOverride, override.fields.len);
            for (override.fields, 0..) |field, index| {
                fields[index] = .{
                    .component = try allocator.dupe(u8, field.component),
                    .field = try allocator.dupe(u8, field.field),
                    .value = switch (field.value) {
                        .bytes => |bytes| .{ .bytes = try allocator.dupe(u8, bytes) },
                        else => field.value,
                    },
                };
            }
            result.fields = fields;
        }
        return result;
    }

    fn deinit(self: *OwnedOverride, allocator: Allocator) void {
        if (self.material) |material| allocator.free(material);
        for (self.fields) |field| {
            allocator.free(field.component);
            allocator.free(field.field);
            if (field.value == .bytes) allocator.free(field.value.bytes);
        }
        if (self.fields.len != 0) allocator.free(self.fields);
        self.* = undefined;
    }

    fn view(self: *const OwnedOverride) model.NodeOverride {
        return .{
            .local = self.local,
            .material = self.material,
            .visible = self.visible,
            .removed = self.removed,
            .fields = self.fields,
        };
    }

    fn eql(a: ?*const OwnedOverride, b: ?*const OwnedOverride) bool {
        if (a == null or b == null) return a == null and b == null;
        return overrideEql(a.?.view(), b.?.view());
    }
};

const Edit = union(enum) {
    set_param: struct {
        instance_id: Id,
        definition: *const model.Definition,
        name: []u8,
        before: model.ParamValue,
        after: model.ParamValue,
    },
    set_override: struct {
        instance_id: Id,
        path: []u8,
        before: ?OwnedOverride,
        after: ?OwnedOverride,
    },

    fn deinit(self: *Edit, allocator: Allocator) void {
        switch (self.*) {
            .set_param => |*edit| allocator.free(edit.name),
            .set_override => |*edit| {
                allocator.free(edit.path);
                if (edit.before) |*before| before.deinit(allocator);
                if (edit.after) |*after| after.deinit(allocator);
            },
        }
        self.* = undefined;
    }
};

pub const History = struct {
    allocator: Allocator,
    entries: ArrayList(Edit) = .empty,
    /// Number of entries currently applied. Entries at and after this index are redoable.
    cursor: usize = 0,

    pub fn init(allocator: Allocator) History {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *History) void {
        for (self.entries.items) |*entry| entry.deinit(self.allocator);
        self.entries.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn setParam(
        self: *History,
        document: *model.Document,
        instance_id: Id,
        definition: *const model.Definition,
        name: []const u8,
        value: model.ParamValue,
    ) HistoryError!bool {
        const before = document.param(instance_id, definition, name) orelse return error.UnknownParameter;
        const after = value;
        if (before.eql(after)) return false;

        // Validate/apply through the document first so a failed edit leaves no history entry.
        try document.setParam(instance_id, definition, name, after);
        const owned_name = self.allocator.dupe(u8, name) catch |err| {
            // The document has already changed; make the edit atomic by restoring it.
            document.setParam(instance_id, definition, name, before) catch {};
            return err;
        };
        errdefer self.allocator.free(owned_name);

        try self.discardRedo();
        self.entries.append(self.allocator, .{ .set_param = .{
            .instance_id = instance_id,
            .definition = definition,
            .name = owned_name,
            .before = before,
            .after = after,
        } }) catch |err| {
            document.setParam(instance_id, definition, name, before) catch {};
            return err;
        };
        self.cursor += 1;
        return true;
    }

    /// Set one reflected component field and record a history entry preserving all other
    /// override values on the node.
    pub fn setFieldOverride(
        self: *History,
        document: *model.Document,
        instance_id: Id,
        path: []const u8,
        component_name: []const u8,
        field_name: []const u8,
        value: model.Value,
    ) HistoryError!bool {
        const existing = document.getOverride(instance_id, path) orelse model.NodeOverride{};
        var replaced = false;
        for (existing.fields) |field| {
            if (std.mem.eql(u8, field.component, component_name) and std.mem.eql(u8, field.field, field_name)) {
                replaced = true;
                break;
            }
        }
        const fields = try self.allocator.alloc(model.ComponentFieldOverride, existing.fields.len + @intFromBool(!replaced));
        defer self.allocator.free(fields);
        var write_index: usize = 0;
        for (existing.fields) |field| {
            fields[write_index] = field;
            if (std.mem.eql(u8, field.component, component_name) and std.mem.eql(u8, field.field, field_name)) {
                fields[write_index] = .{ .component = component_name, .field = field_name, .value = value };
            }
            write_index += 1;
        }
        if (!replaced) fields[write_index] = .{ .component = component_name, .field = field_name, .value = value };
        var updated = existing;
        updated.fields = fields;
        return self.setOverride(document, instance_id, path, updated);
    }

    pub fn setOverride(
        self: *History,
        document: *model.Document,
        instance_id: Id,
        path: []const u8,
        override: model.NodeOverride,
    ) HistoryError!bool {
        const before_view = document.getOverride(instance_id, path);
        if (before_view) |existing| {
            if (overrideEql(existing, override)) return false;
        }

        try document.setOverride(instance_id, path, override);
        var before = if (before_view) |existing| try OwnedOverride.init(self.allocator, existing) else null;
        errdefer if (before) |*owned| owned.deinit(self.allocator);
        var after = try OwnedOverride.init(self.allocator, override);
        errdefer after.deinit(self.allocator);
        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);

        try self.discardRedo();
        try self.entries.append(self.allocator, .{ .set_override = .{
            .instance_id = instance_id,
            .path = owned_path,
            .before = before,
            .after = after,
        } });
        self.cursor += 1;
        return true;
    }

    pub fn clearOverride(
        self: *History,
        document: *model.Document,
        instance_id: Id,
        path: []const u8,
    ) HistoryError!bool {
        const before_view = document.getOverride(instance_id, path) orelse return false;
        if (!try document.clearOverride(instance_id, path)) return false;

        var before = try OwnedOverride.init(self.allocator, before_view);
        errdefer before.deinit(self.allocator);
        const owned_path = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned_path);

        try self.discardRedo();
        try self.entries.append(self.allocator, .{ .set_override = .{
            .instance_id = instance_id,
            .path = owned_path,
            .before = before,
            .after = null,
        } });
        self.cursor += 1;
        return true;
    }

    pub fn canUndo(self: *const History) bool {
        return self.cursor > 0;
    }

    pub fn canRedo(self: *const History) bool {
        return self.cursor < self.entries.items.len;
    }

    pub fn undo(self: *History, document: *model.Document) HistoryError!void {
        if (self.cursor == 0) return error.NothingToUndo;
        const entry = &self.entries.items[self.cursor - 1];
        switch (entry.*) {
            .set_param => |edit| try document.setParam(edit.instance_id, edit.definition, edit.name, edit.before),
            .set_override => |*edit| {
                if (edit.before) |before| {
                    try document.setOverride(edit.instance_id, edit.path, before.view());
                } else {
                    _ = try document.clearOverride(edit.instance_id, edit.path);
                }
            },
        }
        self.cursor -= 1;
    }

    pub fn redo(self: *History, document: *model.Document) HistoryError!void {
        if (self.cursor == self.entries.items.len) return error.NothingToRedo;
        const entry = &self.entries.items[self.cursor];
        switch (entry.*) {
            .set_param => |edit| try document.setParam(edit.instance_id, edit.definition, edit.name, edit.after),
            .set_override => |*edit| {
                if (edit.after) |after| {
                    try document.setOverride(edit.instance_id, edit.path, after.view());
                } else {
                    _ = try document.clearOverride(edit.instance_id, edit.path);
                }
            },
        }
        self.cursor += 1;
    }

    fn discardRedo(self: *History) !void {
        if (self.cursor == self.entries.items.len) return;
        for (self.entries.items[self.cursor..]) |*entry| entry.deinit(self.allocator);
        self.entries.items.len = self.cursor;
    }
};

fn overrideEql(a: model.NodeOverride, b: model.NodeOverride) bool {
    if (!std.meta.eql(a.local, b.local)) return false;
    if (!std.meta.eql(a.visible, b.visible)) return false;
    if (a.removed != b.removed) return false;
    if (a.material == null or b.material == null) {
        if (a.material != null or b.material != null) return false;
    } else if (!std.mem.eql(u8, a.material.?, b.material.?)) return false;
    if (a.fields.len != b.fields.len) return false;
    for (a.fields, b.fields) |first, second| {
        if (!std.mem.eql(u8, first.component, second.component)) return false;
        if (!std.mem.eql(u8, first.field, second.field)) return false;
        if (first.value.kind() != second.value.kind()) return false;
        switch (first.value) {
            .f32 => |value| if (second.value.f32 != value) return false,
            .f64 => |value| if (second.value.f64 != value) return false,
            .i64 => |value| if (second.value.i64 != value) return false,
            .u64 => |value| if (second.value.u64 != value) return false,
            .boolean => |value| if (second.value.boolean != value) return false,
            .bytes => |value| if (!std.mem.eql(u8, value, second.value.bytes)) return false,
        }
    }
    return true;
}

const testing = std.testing;

const specs = [_]model.ParamSpec{
    .{ .name = "width", .kind = .float, .default = .{ .float = 2.0 } },
};
fn generator(_: Allocator, params: model.Params) anyerror!model.GeneratedNode {
    _ = params;
    return .{ .key = "", .children = &.{} };
}
const thing_definition = model.Definition{ .name = "thing", .specs = &specs, .generate = generator };

test "history undoes and redoes parameter and override edits" {
    const thing_id = Id.fromWords(1, 1);
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(thing_id, &thing_definition, &.{});
    var history = History.init(testing.allocator);
    defer history.deinit();

    try testing.expect(!try history.setParam(&document, thing_id, &thing_definition, "width", .{ .float = 2.0 }));
    try testing.expect(!history.canUndo());
    try testing.expect(try history.setParam(&document, thing_id, &thing_definition, "width", .{ .float = 5.0 }));
    try testing.expectEqual(@as(f64, 5.0), document.param(thing_id, &thing_definition, "width").?.float);

    try testing.expect(try history.setOverride(&document, thing_id, "door", .{ .material = "oak" }));
    try testing.expectEqualStrings("oak", document.getOverride(thing_id, "door").?.material.?);
    try testing.expect(try history.setOverride(&document, thing_id, "door", .{ .material = "red", .removed = true }));

    try history.undo(&document);
    try testing.expectEqualStrings("oak", document.getOverride(thing_id, "door").?.material.?);
    try testing.expect(!document.getOverride(thing_id, "door").?.removed);
    try history.undo(&document);
    try testing.expect(document.getOverride(thing_id, "door") == null);
    try history.undo(&document);
    try testing.expectEqual(@as(f64, 2.0), document.param(thing_id, &thing_definition, "width").?.float);
    try testing.expect(!history.canUndo());
    try testing.expectError(error.NothingToUndo, history.undo(&document));

    try history.redo(&document);
    try testing.expectEqual(@as(f64, 5.0), document.param(thing_id, &thing_definition, "width").?.float);
    try history.redo(&document);
    try testing.expectEqualStrings("oak", document.getOverride(thing_id, "door").?.material.?);
    try history.redo(&document);
    try testing.expect(document.getOverride(thing_id, "door").?.removed);
    try testing.expectError(error.NothingToRedo, history.redo(&document));
}

test "new edits after undo discard the redo branch" {
    const thing_id = Id.fromWords(2, 2);
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(thing_id, &thing_definition, &.{});
    var history = History.init(testing.allocator);
    defer history.deinit();

    _ = try history.setParam(&document, thing_id, &thing_definition, "width", .{ .float = 3.0 });
    _ = try history.setParam(&document, thing_id, &thing_definition, "width", .{ .float = 4.0 });
    try history.undo(&document);
    try testing.expect(history.canRedo());
    _ = try history.setParam(&document, thing_id, &thing_definition, "width", .{ .float = 9.0 });
    try testing.expect(!history.canRedo());
    try testing.expectEqual(@as(f64, 9.0), document.param(thing_id, &thing_definition, "width").?.float);
    try history.undo(&document);
    try testing.expectEqual(@as(f64, 3.0), document.param(thing_id, &thing_definition, "width").?.float);
}

test "clearing an override is undoable" {
    const thing_id = Id.fromWords(3, 3);
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(thing_id, &thing_definition, &.{});
    var history = History.init(testing.allocator);
    defer history.deinit();

    _ = try history.setOverride(&document, thing_id, "door", .{ .visible = false });
    try testing.expect(try history.clearOverride(&document, thing_id, "door"));
    try testing.expect(document.getOverride(thing_id, "door") == null);
    try history.undo(&document);
    try testing.expect(document.getOverride(thing_id, "door") != null);
    try testing.expect(!document.getOverride(thing_id, "door").?.visible.?);
    try history.redo(&document);
    try testing.expect(document.getOverride(thing_id, "door") == null);
}

test "field overrides undo and redo without losing component or field data" {
    const thing_id = Id.fromWords(4, 4);
    var document = model.Document.init(testing.allocator);
    defer document.deinit();
    try document.addInstance(thing_id, &thing_definition, &.{});
    var history = History.init(testing.allocator);
    defer history.deinit();

    try document.setFieldOverride(thing_id, "body", "test.Health", "current", .{ .u64 = 5 });
    try testing.expect(try history.setFieldOverride(&document, thing_id, "body", "test.Health", "current", .{ .u64 = 9 }));
    try testing.expectEqual(@as(u64, 9), document.getOverride(thing_id, "body").?.fields[0].value.u64);
    try history.undo(&document);
    const restored = document.getOverride(thing_id, "body").?;
    try testing.expectEqualStrings("test.Health", restored.fields[0].component);
    try testing.expectEqualStrings("current", restored.fields[0].field);
    try testing.expectEqual(@as(u64, 5), restored.fields[0].value.u64);
    try history.redo(&document);
    try testing.expectEqual(@as(u64, 9), document.getOverride(thing_id, "body").?.fields[0].value.u64);
}
