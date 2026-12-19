//! Persistent identifiers used by documents, assets, and model slots.
//!
//! IDs are values, never pointers or runtime entity handles. They survive serialization,
//! regeneration, and loading into a new process. Namespaced derivation is deterministic so
//! built-in documents can use stable IDs without shipping a lookup table of random values.

const std = @import("std");

pub const Id = struct {
    bytes: [16]u8,

    pub const zero: Id = .{ .bytes = @splat(0) };

    pub fn fromWords(hi: u64, lo: u64) Id {
        var bytes: [16]u8 = undefined;
        std.mem.writeInt(u64, bytes[0..8], hi, .big);
        std.mem.writeInt(u64, bytes[8..16], lo, .big);
        return .{ .bytes = bytes };
    }

    pub fn high(self: Id) u64 {
        return std.mem.readInt(u64, self.bytes[0..8], .big);
    }

    pub fn low(self: Id) u64 {
        return std.mem.readInt(u64, self.bytes[8..16], .big);
    }

    pub fn isZero(self: Id) bool {
        return std.mem.allEqual(u8, &self.bytes, 0);
    }

    pub fn eql(self: Id, other: Id) bool {
        return std.mem.eql(u8, &self.bytes, &other.bytes);
    }

    /// A deterministic ID derived from a namespace and a caller-owned stable name.
    /// The name must be semantic ("shed/door", not "child[3]").
    pub fn derive(namespace: Id, name: []const u8) Id {
        var hasher = std.crypto.hash.Blake3.init(.{});
        hasher.update(&namespace.bytes);
        hasher.update(&[_]u8{0});
        hasher.update(name);

        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        return .{ .bytes = digest[0..16].* };
    }

    pub fn toHex(self: Id) [32]u8 {
        return std.fmt.bytesToHex(self.bytes, .lower);
    }

    pub fn parse(text: []const u8) !Id {
        if (text.len != 32) return error.InvalidId;
        var bytes: [16]u8 = undefined;
        _ = std.fmt.hexToBytes(&bytes, text) catch return error.InvalidId;
        return .{ .bytes = bytes };
    }

    pub fn order(self: Id, other: Id) std.math.Order {
        return std.mem.order(u8, &self.bytes, &other.bytes);
    }
};

test "id formatting and parsing round trip" {
    const id = Id.fromWords(0x0123456789abcdef, 0xfedcba9876543210);
    const hex = id.toHex();

    try std.testing.expectEqualStrings("0123456789abcdeffedcba9876543210", &hex);
    try std.testing.expect((try Id.parse(&hex)).eql(id));
    try std.testing.expectEqual(@as(u64, 0x0123456789abcdef), id.high());
    try std.testing.expectEqual(@as(u64, 0xfedcba9876543210), id.low());
}

test "id parsing rejects malformed input" {
    try std.testing.expectError(error.InvalidId, Id.parse("short"));
    try std.testing.expectError(error.InvalidId, Id.parse("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"));
}

test "namespaced derivation is deterministic and separates names" {
    const ns = Id.fromWords(1, 2);
    const a = Id.derive(ns, "shed/door");
    const b = Id.derive(ns, "shed/door");
    const c = Id.derive(ns, "shed/window");
    const other_ns = Id.derive(Id.fromWords(1, 3), "shed/door");

    try std.testing.expect(a.eql(b));
    try std.testing.expect(!a.eql(c));
    try std.testing.expect(!a.eql(other_ns));
    try std.testing.expect(!a.isZero());
}

test "zero id is distinct from derived ids" {
    try std.testing.expect(Id.zero.isZero());
    try std.testing.expect(!Id.derive(Id.zero, "").isZero());
}
