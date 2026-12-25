//! Project-level deterministic smoke scenarios.
//!
//! A scenario is a small line-oriented script that selects a scene, performs setup/input
//! actions, advances fixed simulation steps, and asserts on runtime state, logs, and events.
//! The editor and the headless project check execute the same runner and report the same
//! failure lines. Scenarios only read the project; running one never edits or saves it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const versioning = @import("../versioning.zig");

pub const header_key = "loomis_scenario";
pub const header = "loomis_scenario = 1";

pub const AssetStatus = enum { ok, missing, invalid };

pub const SetBehaviorParam = struct {
    node: []const u8,
    behavior: []const u8,
    param: []const u8,
    value: []const u8,
};

pub const SetComponentField = struct {
    node: []const u8,
    component: []const u8,
    field: []const u8,
    value: []const u8,
};

pub const KeyAction = struct {
    key: []const u8,
    down: bool,
};

pub const EventAction = struct {
    name: []const u8,
    kind: []const u8,
    value: []const u8 = "",
};

pub const ComponentAssert = struct {
    node: []const u8,
    component: []const u8,
    field: []const u8,
    value: []const u8,
};

pub const PositionAssert = struct {
    node: []const u8,
    axis: u8,
    value: f64,
};

pub const BehaviorParamAssert = struct {
    node: []const u8,
    behavior: []const u8,
    param: []const u8,
    value: []const u8,
};

pub const Step = union(enum) {
    set_behavior_param: SetBehaviorParam,
    set_component_field: SetComponentField,
    key: KeyAction,
    event: EventAction,
    /// Emit the shared play-mode `ui.press` / `ui.release` script event for a named node
    /// (used to exercise authored touch buttons in deterministic scenarios).
    press: []const u8,
    release: []const u8,
    advance: u32,
    assert_entity: []const u8,
    assert_no_entity: []const u8,
    assert_entity_count: usize,
    assert_component: ComponentAssert,
    assert_position: PositionAssert,
    assert_behavior_param: BehaviorParamAssert,
    assert_log: []const u8,
    assert_log_count: usize,
    assert_event: []const u8,
    assert_event_count: usize,
};

pub const Scenario = struct {
    name: []const u8 = "",
    scene: []const u8 = "",
    steps: []Step = &.{},
};

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r");
}

fn splitParts(arena: Allocator, raw: []const u8) ![]const []const u8 {
    var parts: ArrayList([]const u8) = .empty;
    var current: ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < raw.len) : (index += 1) {
        const ch = raw[index];
        if (ch == '\\' and index + 1 < raw.len) {
            index += 1;
            try current.append(arena, raw[index]);
        } else if (ch == '|') {
            try parts.append(arena, try arena.dupe(u8, trim(current.items)));
            current = .empty;
        } else {
            try current.append(arena, ch);
        }
    }
    try parts.append(arena, try arena.dupe(u8, trim(current.items)));
    return parts.toOwnedSlice(arena);
}

fn parseScenarioArena(arena: Allocator, source: []const u8) !Scenario {
    var lines = std.mem.splitScalar(u8, source, '\n');
    var saw_header = false;
    var scenario = Scenario{};
    var steps: ArrayList(Step) = .empty;
    var line_number: usize = 0;
    while (lines.next()) |raw_line| {
        line_number += 1;
        const line = trim(raw_line);
        if (line.len == 0 or line[0] == '#') continue;
        if (!saw_header) {
            const header_version = versioning.parseHeaderLine(line, header_key) orelse return error.InvalidScenarioHeader;
            if (!versioning.isSupported(.scenario, header_version)) return error.UnsupportedScenarioVersion;
            saw_header = true;
            continue;
        }
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidScenarioLine;
        const key = trim(line[0..equals]);
        const value = trim(line[equals + 1 ..]);
        if (std.mem.eql(u8, key, "name")) {
            scenario.name = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "scene")) {
            scenario.scene = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "step") or std.mem.eql(u8, key, "steps") or std.mem.eql(u8, key, "advance")) {
            const count = std.fmt.parseInt(u32, value, 10) catch return error.InvalidScenarioStepCount;
            if (count == 0 or count > 100000) return error.InvalidScenarioStepCount;
            try steps.append(arena, .{ .advance = count });
        } else if (std.mem.eql(u8, key, "set_param") or std.mem.eql(u8, key, "set_behavior_param")) {
            const parts = try splitParts(arena, value);
            if (parts.len != 4 or parts[0].len == 0 or parts[1].len == 0 or parts[2].len == 0) return error.InvalidScenarioAction;
            try steps.append(arena, .{ .set_behavior_param = .{
                .node = parts[0],
                .behavior = parts[1],
                .param = parts[2],
                .value = parts[3],
            } });
        } else if (std.mem.eql(u8, key, "set_field") or std.mem.eql(u8, key, "set_component_field")) {
            const parts = try splitParts(arena, value);
            if (parts.len != 4 or parts[0].len == 0 or parts[1].len == 0 or parts[2].len == 0) return error.InvalidScenarioAction;
            try steps.append(arena, .{ .set_component_field = .{
                .node = parts[0],
                .component = parts[1],
                .field = parts[2],
                .value = parts[3],
            } });
        } else if (std.mem.eql(u8, key, "key") or std.mem.eql(u8, key, "input")) {
            const parts = try splitParts(arena, value);
            if (parts.len != 2 or parts[0].len == 0) return error.InvalidScenarioAction;
            const down = if (std.ascii.eqlIgnoreCase(parts[1], "down") or std.ascii.eqlIgnoreCase(parts[1], "press") or std.mem.eql(u8, parts[1], "1") or std.ascii.eqlIgnoreCase(parts[1], "true"))
                true
            else if (std.ascii.eqlIgnoreCase(parts[1], "up") or std.ascii.eqlIgnoreCase(parts[1], "release") or std.mem.eql(u8, parts[1], "0") or std.ascii.eqlIgnoreCase(parts[1], "false"))
                false
            else
                return error.InvalidScenarioAction;
            try steps.append(arena, .{ .key = .{ .key = parts[0], .down = down } });
        } else if (std.mem.eql(u8, key, "emit") or std.mem.eql(u8, key, "event")) {
            const parts = try splitParts(arena, value);
            if (parts.len < 1 or parts[0].len == 0) return error.InvalidScenarioAction;
            try steps.append(arena, .{ .event = .{
                .name = parts[0],
                .kind = if (parts.len >= 2) parts[1] else "none",
                .value = if (parts.len >= 3) parts[2] else "",
            } });
        } else if (std.mem.eql(u8, key, "press") or std.mem.eql(u8, key, "ui_press")) {
            if (value.len == 0) return error.InvalidScenarioAction;
            try steps.append(arena, .{ .press = try arena.dupe(u8, value) });
        } else if (std.mem.eql(u8, key, "release") or std.mem.eql(u8, key, "ui_release")) {
            if (value.len == 0) return error.InvalidScenarioAction;
            try steps.append(arena, .{ .release = try arena.dupe(u8, value) });
        } else if (std.mem.eql(u8, key, "assert_entity")) {
            if (value.len == 0) return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_entity = try arena.dupe(u8, value) });
        } else if (std.mem.eql(u8, key, "assert_no_entity") or std.mem.eql(u8, key, "assert_entity_missing")) {
            if (value.len == 0) return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_no_entity = try arena.dupe(u8, value) });
        } else if (std.mem.eql(u8, key, "assert_entity_count")) {
            const count = std.fmt.parseInt(usize, value, 10) catch return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_entity_count = count });
        } else if (std.mem.eql(u8, key, "assert_field") or std.mem.eql(u8, key, "assert_component")) {
            const parts = try splitParts(arena, value);
            if (parts.len != 4 or parts[0].len == 0 or parts[1].len == 0 or parts[2].len == 0) return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_component = .{
                .node = parts[0],
                .component = parts[1],
                .field = parts[2],
                .value = parts[3],
            } });
        } else if (std.mem.eql(u8, key, "assert_position")) {
            const parts = try splitParts(arena, value);
            if (parts.len != 3 or parts[0].len == 0 or parts[1].len == 0) return error.InvalidScenarioAssertion;
            const axis: u8 = if (std.ascii.eqlIgnoreCase(parts[1], "x"))
                0
            else if (std.ascii.eqlIgnoreCase(parts[1], "y"))
                1
            else if (std.ascii.eqlIgnoreCase(parts[1], "z"))
                2
            else
                return error.InvalidScenarioAssertion;
            const expected = std.fmt.parseFloat(f64, parts[2]) catch return error.InvalidScenarioAssertion;
            if (!std.math.isFinite(expected)) return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_position = .{ .node = parts[0], .axis = axis, .value = expected } });
        } else if (std.mem.eql(u8, key, "assert_position_x") or std.mem.eql(u8, key, "assert_position_y") or std.mem.eql(u8, key, "assert_position_z")) {
            const parts = try splitParts(arena, value);
            if (parts.len != 2 or parts[0].len == 0) return error.InvalidScenarioAssertion;
            const axis: u8 = if (std.mem.endsWith(u8, key, "_x")) 0 else if (std.mem.endsWith(u8, key, "_y")) 1 else 2;
            const expected = std.fmt.parseFloat(f64, parts[1]) catch return error.InvalidScenarioAssertion;
            if (!std.math.isFinite(expected)) return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_position = .{ .node = parts[0], .axis = axis, .value = expected } });
        } else if (std.mem.eql(u8, key, "assert_param") or std.mem.eql(u8, key, "assert_behavior_param")) {
            const parts = try splitParts(arena, value);
            if (parts.len != 4 or parts[0].len == 0 or parts[1].len == 0 or parts[2].len == 0) return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_behavior_param = .{
                .node = parts[0],
                .behavior = parts[1],
                .param = parts[2],
                .value = parts[3],
            } });
        } else if (std.mem.eql(u8, key, "assert_log")) {
            try steps.append(arena, .{ .assert_log = try arena.dupe(u8, value) });
        } else if (std.mem.eql(u8, key, "assert_log_count")) {
            const count = std.fmt.parseInt(usize, value, 10) catch return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_log_count = count });
        } else if (std.mem.eql(u8, key, "assert_event")) {
            if (value.len == 0) return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_event = try arena.dupe(u8, value) });
        } else if (std.mem.eql(u8, key, "assert_event_count")) {
            const count = std.fmt.parseInt(usize, value, 10) catch return error.InvalidScenarioAssertion;
            try steps.append(arena, .{ .assert_event_count = count });
        } else {
            return error.InvalidScenarioLine;
        }
    }
    if (!saw_header) return error.InvalidScenarioHeader;
    if (scenario.scene.len == 0) return error.MissingScenarioScene;
    scenario.steps = try steps.toOwnedSlice(arena);
    return scenario;
}

pub fn describeError(err: anyerror) []const u8 {
    return switch (err) {
        error.InvalidScenarioHeader => "missing or invalid loomis_scenario header",
        error.UnsupportedScenarioVersion => "unsupported loomis_scenario version",
        error.InvalidScenarioLine => "unknown scenario directive or malformed line",
        error.InvalidScenarioAction => "invalid scenario action arguments",
        error.InvalidScenarioAssertion => "invalid scenario assertion arguments",
        error.InvalidScenarioStepCount => "step count must be between 1 and 100000",
        error.MissingScenarioScene => "scenario is missing a scene path",
        else => @errorName(err),
    };
}

pub const ScenarioAsset = struct {
    allocator: Allocator,
    name: []u8,
    path: []u8,
    source: []u8,
    arena: std.heap.ArenaAllocator,
    scenario: ?Scenario = null,
    status: AssetStatus = .ok,
    diagnostic: []u8 = &.{},
    dirty: bool = false,

    pub fn init(allocator: Allocator, name: []const u8, path: []const u8, bytes: []const u8) !ScenarioAsset {
        const name_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(name_copy);
        const path_copy = try allocator.dupe(u8, path);
        errdefer allocator.free(path_copy);
        const source_copy = try allocator.dupe(u8, bytes);
        errdefer allocator.free(source_copy);
        var asset = ScenarioAsset{
            .allocator = allocator,
            .name = name_copy,
            .path = path_copy,
            .source = source_copy,
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
        asset.reparse();
        return asset;
    }

    pub fn deinit(self: *ScenarioAsset) void {
        self.allocator.free(self.name);
        self.allocator.free(self.path);
        self.allocator.free(self.source);
        if (self.diagnostic.len != 0) self.allocator.free(self.diagnostic);
        self.arena.deinit();
        self.* = undefined;
    }

    fn clearDiagnostic(self: *ScenarioAsset) void {
        if (self.diagnostic.len != 0) self.allocator.free(self.diagnostic);
        self.diagnostic = &.{};
    }

    fn setDiagnostic(self: *ScenarioAsset, message: []const u8) void {
        self.clearDiagnostic();
        self.diagnostic = self.allocator.dupe(u8, message) catch &.{};
    }

    pub fn reparse(self: *ScenarioAsset) void {
        _ = self.arena.reset(.retain_capacity);
        self.scenario = null;
        self.clearDiagnostic();
        if (self.source.len == 0) {
            self.status = .missing;
            self.setDiagnostic("scenario file missing or empty");
            return;
        }
        const parsed = parseScenarioArena(self.arena.allocator(), self.source) catch |err| {
            self.status = .invalid;
            const message = std.fmt.allocPrint(self.allocator, "scenario file malformed: {s}", .{describeError(err)}) catch "scenario file malformed";
            defer self.allocator.free(message);
            self.setDiagnostic(message);
            return;
        };
        self.scenario = parsed;
        self.status = .ok;
    }

    pub fn replaceBytes(self: *ScenarioAsset, bytes: []const u8, mark_dirty: bool) !void {
        const source_copy = try self.allocator.dupe(u8, bytes);
        self.allocator.free(self.source);
        self.source = source_copy;
        self.dirty = mark_dirty;
        self.reparse();
    }

    pub fn encode(self: *const ScenarioAsset) ![]u8 {
        return self.allocator.dupe(u8, self.source);
    }
};

const testing = std.testing;

test "scenario parser reads actions, steps, and assertions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const parsed = try parseScenarioArena(arena.allocator(),
        \\loomis_scenario = 1
        \\name = pickup_flow
        \\scene = scenes/main.scene
        \\set_param = Coin | Pickup | amount | 3
        \\set_field = Coin | render.MeshInstance3D | layer_mask | 2
        \\key = W | down
        \\event = ui.click | string | hello
        \\steps = 4
        \\assert_entity = Coin
        \\assert_no_entity = Ghost
        \\assert_entity_count = 9
        \\assert_component = Coin | render.MeshInstance3D | layer_mask | 2
        \\assert_position_y = Coin | 4.5
        \\assert_param = Coin | Pickup | amount | 3
        \\assert_log = Pickup start amount=3
        \\assert_event = ui.click
        \\press = Touch Attack
        \\release = Touch Attack
    );
    try testing.expectEqualStrings("pickup_flow", parsed.name);
    try testing.expectEqualStrings("scenes/main.scene", parsed.scene);
    try testing.expectEqual(@as(usize, 15), parsed.steps.len);
    try testing.expectEqual(Step{ .advance = 4 }, parsed.steps[4]);
    try testing.expectEqualStrings("Coin", parsed.steps[5].assert_entity);
    try testing.expectEqualStrings("Touch Attack", parsed.steps[13].press);
    try testing.expectEqualStrings("Touch Attack", parsed.steps[14].release);
    switch (parsed.steps[9]) {
        .assert_position => |assertion| {
            try testing.expectEqual(@as(u8, 1), assertion.axis);
            try testing.expectEqual(@as(f64, 4.5), assertion.value);
        },
        else => return error.ExpectedPositionAssertion,
    }
}

test "scenario asset preserves invalid source and reports malformed lines" {
    var asset = try ScenarioAsset.init(testing.allocator, "bad", "scenarios/bad.lscenario",
        \\loomis_scenario = 1
        \\name = bad
        \\scene = scenes/main.scene
        \\unknown = fail
    );
    defer asset.deinit();
    try testing.expectEqual(AssetStatus.invalid, asset.status);
    const encoded = try asset.encode();
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.indexOf(u8, encoded, "unknown = fail") != null);
    try asset.replaceBytes("", true);
    try testing.expectEqual(AssetStatus.missing, asset.status);
}
