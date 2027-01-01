//! Named input action key mapping.
//!
//! Projects bind semantic action names (move_left, jump, shoot, ...) to one or more physical
//! keys in `loomis.project` (`input_action = name = key1, key2`). The script runtime tracks
//! key down/pressed/released bitsets so Luau queries named actions instead of hardcoded axis
//! indices.

const std = @import("std");

pub const max_keys_per_action: usize = 8;

/// Logical host key codes shared with `ui.input` and platform key mappers.
pub const key_backspace: c_int = 1;
pub const key_tab: c_int = 2;
pub const key_enter: c_int = 3;
pub const key_escape: c_int = 4;
pub const key_left: c_int = 5;
pub const key_right: c_int = 6;
pub const key_up: c_int = 7;
pub const key_down: c_int = 8;
pub const key_home: c_int = 9;
pub const key_end: c_int = 10;
pub const key_delete: c_int = 11;
pub const key_space: c_int = 12;
pub const key_letter_base: c_int = 32;

pub const Key = enum(u6) {
    a = 0,
    b,
    c,
    d,
    e,
    f,
    g,
    h,
    i,
    j,
    k,
    l,
    m,
    n,
    o,
    p,
    q,
    r,
    s,
    t,
    u,
    v,
    w,
    x,
    y,
    z,
    left,
    right,
    up,
    down,
    space,
    enter,
    escape,
    tab,
    backspace,
    delete,
    home,
    end,
    _,
};

pub fn keyBit(key: Key) u64 {
    return @as(u64, 1) << @intCast(@backingInt(key));
}

pub fn keyFromName(raw: []const u8) ?Key {
    var buffer: [32]u8 = undefined;
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0 or trimmed.len > buffer.len) return null;
    var lower: []u8 = buffer[0..trimmed.len];
    for (trimmed, 0..) |char, index| lower[index] = std.ascii.toLower(char);
    const name: []const u8 = lower;
    if (name.len == 1) {
        const c = name[0];
        if (c >= 'a' and c <= 'z') return @fromBackingInt(@intCast(@as(u6, @intCast(c - 'a'))));
        if (c >= '0' and c <= '9') return null;
    }
    if (std.mem.eql(u8, name, "left") or std.mem.eql(u8, name, "arrowleft")) return .left;
    if (std.mem.eql(u8, name, "right") or std.mem.eql(u8, name, "arrowright")) return .right;
    if (std.mem.eql(u8, name, "up") or std.mem.eql(u8, name, "arrowup")) return .up;
    if (std.mem.eql(u8, name, "down") or std.mem.eql(u8, name, "arrowdown")) return .down;
    if (std.mem.eql(u8, name, "space") or std.mem.eql(u8, name, "spacebar")) return .space;
    if (std.mem.eql(u8, name, "enter") or std.mem.eql(u8, name, "return")) return .enter;
    if (std.mem.eql(u8, name, "escape") or std.mem.eql(u8, name, "esc")) return .escape;
    if (std.mem.eql(u8, name, "tab")) return .tab;
    if (std.mem.eql(u8, name, "backspace")) return .backspace;
    if (std.mem.eql(u8, name, "delete") or std.mem.eql(u8, name, "del")) return .delete;
    if (std.mem.eql(u8, name, "home")) return .home;
    if (std.mem.eql(u8, name, "end")) return .end;
    return null;
}

/// Map a host logical key code (`ui.input` key_* / key_letter_base letters) to a key bit.
pub fn keyBitFromCode(code: c_int) ?u6 {
    if (code >= key_letter_base and code < key_letter_base + 26) {
        return @intCast(code - key_letter_base);
    }
    if (code == key_left) return @backingInt(Key.left);
    if (code == key_right) return @backingInt(Key.right);
    if (code == key_up) return @backingInt(Key.up);
    if (code == key_down) return @backingInt(Key.down);
    if (code == key_space) return @backingInt(Key.space);
    if (code == key_enter) return @backingInt(Key.enter);
    if (code == key_escape) return @backingInt(Key.escape);
    if (code == key_tab) return @backingInt(Key.tab);
    if (code == key_backspace) return @backingInt(Key.backspace);
    if (code == key_delete) return @backingInt(Key.delete);
    if (code == key_home) return @backingInt(Key.home);
    if (code == key_end) return @backingInt(Key.end);
    return null;
}

pub fn maskFromKeys(keys: []const []const u8) u64 {
    var mask: u64 = 0;
    for (keys) |key| {
        const parsed = keyFromName(key) orelse continue;
        mask |= keyBit(parsed);
    }
    return mask;
}

const testing = std.testing;

test "input action names map to key bits and aliases" {
    try testing.expectEqual(Key.a, keyFromName("A").?);
    try testing.expectEqual(Key.space, keyFromName("space").?);
    try testing.expectEqual(Key.escape, keyFromName("esc").?);
    try testing.expectEqual(Key.enter, keyFromName("return").?);
    try testing.expect(keyFromName("nope") == null);
    const mask = maskFromKeys(&.{ "A", "left", "space" });
    try testing.expect((mask & keyBit(.a)) != 0);
    try testing.expect((mask & keyBit(.left)) != 0);
    try testing.expect((mask & keyBit(.space)) != 0);
    try testing.expect((mask & keyBit(.b)) == 0);
    try testing.expect(keyBitFromCode(key_letter_base + 10) != null);
    try testing.expect(keyBitFromCode(key_space) != null);
}
