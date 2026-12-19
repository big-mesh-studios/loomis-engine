//! Runtime entity handles.
//!
//! An entity handle is only meaningful inside the world that issued it. Runtime entities are
//! intentionally not persistent identifiers: the scene reconciler maps stable document
//! addresses to entities and recreates them when a world is rebuilt.

const std = @import("std");

pub const Entity = struct {
    index: u32,
    generation: u32,

    pub const null_entity: Entity = .{
        .index = std.math.maxInt(u32),
        .generation = std.math.maxInt(u32),
    };

    pub fn isNull(self: Entity) bool {
        return self.index == std.math.maxInt(u32);
    }

    pub fn eql(self: Entity, other: Entity) bool {
        return self.index == other.index and self.generation == other.generation;
    }

    pub fn toBits(self: Entity) u64 {
        return (@as(u64, self.generation) << 32) | @as(u64, self.index);
    }

    pub fn fromBits(bits: u64) Entity {
        return .{
            .index = @truncate(bits),
            .generation = @truncate(bits >> 32),
        };
    }
};

test "entity handles pack and unpack without loss" {
    const entity: Entity = .{ .index = 17, .generation = 4 };
    try std.testing.expect(entity.eql(Entity.fromBits(entity.toBits())));
    try std.testing.expect(!entity.eql(.{ .index = 17, .generation = 5 }));
    try std.testing.expect(Entity.null_entity.isNull());
}
