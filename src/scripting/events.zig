//! Frame-scoped named events for project scripts.
//!
//! Scripts and engine systems push plain-data events into a queue resource. The runtime
//! delivers one frame's batch to script subscriptions at the safe point after script updates;
//! emissions made by handlers are queued for the next frame.

const std = @import("std");

pub const name_capacity = 40;
pub const text_capacity = 80;
pub const queue_capacity = 128;

pub const Kind = enum(u8) {
    none,
    number,
    boolean,
    string,
};

pub const Event = struct {
    kind: Kind = .none,
    name: [name_capacity]u8 = @splat(0),
    text: [text_capacity]u8 = @splat(0),
    number: f64 = 0,
    boolean: bool = false,

    pub fn make(name: []const u8, kind: Kind, options: struct {
        number: f64 = 0,
        boolean: bool = false,
        text: []const u8 = "",
    }) ?Event {
        if (name.len == 0 or name.len >= name_capacity) return null;
        if (textLength(options.text) >= text_capacity) return null;
        if (kind == .number and !std.math.isFinite(options.number)) return null;
        var event: Event = .{
            .kind = kind,
            .number = if (kind == .number) options.number else 0,
            .boolean = if (kind == .boolean) options.boolean else false,
        };
        @memcpy(event.name[0..name.len], name);
        if (kind == .string) @memcpy(event.text[0..options.text.len], options.text);
        return event;
    }

    pub fn nameSlice(self: *const Event) []const u8 {
        return std.mem.sliceTo(&self.name, 0);
    }

    pub fn textSlice(self: *const Event) []const u8 {
        return std.mem.sliceTo(&self.text, 0);
    }
};

fn textLength(text: []const u8) usize {
    return text.len;
}

/// Fixed-capacity FIFO resource. `head` and `count` form a ring buffer; pushing while a batch
/// is being delivered reuses slots already popped from the current batch.
pub const Queue = struct {
    events: [queue_capacity]Event = @splat(.{}),
    head: usize = 0,
    count: usize = 0,

    pub fn push(self: *Queue, event: Event) bool {
        if (self.count >= self.events.len) return false;
        const index = (self.head + self.count) % self.events.len;
        self.events[index] = event;
        self.count += 1;
        return true;
    }

    pub fn pop(self: *Queue) ?Event {
        if (self.count == 0) return null;
        const event = self.events[self.head];
        self.head = (self.head + 1) % self.events.len;
        self.count -= 1;
        return event;
    }

    pub fn clear(self: *Queue) void {
        self.head = 0;
        self.count = 0;
    }
};

const testing = std.testing;

test "script event queue preserves order across wraparound" {
    var queue = Queue{};
    for (0..queue_capacity + 10) |index| {
        const event = Event.make("tick", .number, .{ .number = @floatFromInt(index) }).?;
        if (!queue.push(event)) {
            const popped = queue.pop().?;
            try testing.expectEqual(@as(f64, @floatFromInt(index - queue_capacity)), popped.number);
            try testing.expect(queue.push(event));
        }
    }
    const first = queue.pop().?;
    try testing.expectEqual(@as(f64, 10), first.number);
    try testing.expectEqualStrings("tick", first.nameSlice());
    try testing.expectEqual(@as(usize, queue_capacity - 1), queue.count);
}

test "script event queue stores typed payloads and rejects oversized names" {
    const string_event = Event.make("greet", .string, .{ .text = "hello" }).?;
    try testing.expectEqual(Kind.string, string_event.kind);
    try testing.expectEqualStrings("hello", string_event.textSlice());
    try testing.expectEqualStrings("greet", string_event.nameSlice());

    const boolean_event = Event.make("ready", .boolean, .{ .boolean = true }).?;
    try testing.expect(boolean_event.boolean);
    try testing.expect(Event.make("", .none, .{}) == null);
    try testing.expect(Event.make("1234567890123456789012345678901234567890", .none, .{}) == null);
    try testing.expect(Event.make("bad", .number, .{ .number = std.math.nan(f64) }) == null);
}
