//! Parent/child relations for runtime entities.
//!
//! Hierarchy is kept outside component columns because child lists vary in length and are not
//! plain fixed-size component data. World validates entity liveness and cycles, calls into this
//! store, and notifies it on despawn so recycled entity indices never inherit old relations.

const std = @import("std");
const Entity = @import("entity.zig").Entity;

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const Hierarchy = struct {
    parents: std.AutoHashMapUnmanaged(u32, Entity) = .empty,
    children: std.AutoHashMapUnmanaged(u32, ArrayList(Entity)) = .empty,

    pub fn deinit(self: *Hierarchy, allocator: Allocator) void {
        var iterator = self.children.valueIterator();
        while (iterator.next()) |list| list.deinit(allocator);
        self.children.deinit(allocator);
        self.parents.deinit(allocator);
        self.* = undefined;
    }

    pub fn parentOf(self: *const Hierarchy, child: Entity) ?Entity {
        return self.parents.get(child.index);
    }

    /// Children of `parent`, or an empty slice. The slice is borrowed and invalidated by any
    /// hierarchy mutation.
    pub fn childrenOf(self: *const Hierarchy, parent: Entity) []const Entity {
        if (self.children.get(parent.index)) |list| return list.items;
        return &.{};
    }

    /// True if `possible_ancestor` is `node` or one of its parents. Used for cycle checks
    /// where the candidate parent must not be inside the child's own subtree.
    pub fn isInSubtree(self: *const Hierarchy, node: Entity, possible_ancestor: Entity) bool {
        var cursor: ?Entity = node;
        while (cursor) |current| {
            if (current.eql(possible_ancestor)) return true;
            cursor = self.parents.get(current.index);
        }
        return false;
    }

    pub fn attach(self: *Hierarchy, allocator: Allocator, child: Entity, parent: Entity) error{OutOfMemory}!void {
        if (self.parents.get(child.index)) |existing_parent| {
            if (existing_parent.eql(parent)) return;
            self.detach(allocator, child);
        }

        const entry = try self.children.getOrPut(allocator, parent.index);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        errdefer {
            if (entry.value_ptr.items.len == 0) {
                var removed = self.children.fetchRemove(parent.index).?;
                removed.value.deinit(allocator);
            }
        }
        try entry.value_ptr.append(allocator, child);
        errdefer _ = entry.value_ptr.pop();

        try self.parents.put(allocator, child.index, parent);
    }

    pub fn detach(self: *Hierarchy, allocator: Allocator, child: Entity) void {
        const removed_parent = self.parents.fetchRemove(child.index) orelse return;
        const list = self.children.getPtr(removed_parent.value.index) orelse return;
        // Sibling order is the UI layout and draw order (matching Bevy's ordered
        // `Children` relationship), so removal must not swap the last child into the hole.
        var write: usize = 0;
        for (list.items) |candidate| {
            if (candidate.index == child.index) continue;
            list.items[write] = candidate;
            write += 1;
        }
        list.items.len = write;
        if (list.items.len == 0) {
            var removed = self.children.fetchRemove(removed_parent.value.index).?;
            removed.value.deinit(allocator);
        }
    }

    /// Called before an entity's slot is recycled. Its children become roots and its own
    /// parent loses the child entry. Handles stale-generation children defensively.
    pub fn onDespawn(self: *Hierarchy, allocator: Allocator, entity: Entity) void {
        self.detach(allocator, entity);
        if (self.children.fetchRemove(entity.index)) |removed_entry| {
            var removed_children = removed_entry;
            for (removed_children.value.items) |child| {
                if (self.parents.get(child.index)) |parent| {
                    if (parent.index == entity.index) _ = self.parents.remove(child.index);
                }
            }
            removed_children.value.deinit(allocator);
        }
    }
};
