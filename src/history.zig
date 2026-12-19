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

    fn init(allocator: Allocator, override: model.NodeOverride) !OwnedOverride {
        return .{
            .local = override.local,
            .material = if (override.material) |material| try allocator.dupe(u8, material) else null,
            .visible = override.visible,
            .removed = override.removed,
        };
    }

    fn deinit(self: *OwnedOverride, allocator: Allocator) void {
        if (self.material) |material| allocator.free(material);
        self.* = undefined;
    }

    fn view(self: *const OwnedOverride) model.NodeOverride {
        return .{
            .local = self.local,
            .material = self.material,
            .visible = self.visible,
            .removed = self.removed,
        };
    }

    fn eql(a: ?*const OwnedOverride, b: ?*const OwnedOverride) bool {
        if (a == null or b == null) return a == null and b == null;
        const first = a.?;
        const second = b.?;
        if (!std.meta.eql(first.local, second.local)) return false;
        if (!std.meta.eql(first.visible, second.visible)) return false;
        if (first.removed != second.removed) return false;
        if (first.material == null or second.material == null) return first.material == null and second.material == null;
        return std.mem.eql(u8, first.material.?, second.material.?);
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
    if (a.material == null or b.material == null) return a.material == null and b.material == null;
    return std.mem.eql(u8, a.material.?, b.material.?);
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
