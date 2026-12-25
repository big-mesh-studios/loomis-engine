//! Play-mode bridge between shared UI input events and simulation script events.
//!
//! The input controller never mutates authoritative components. In play mode its queued
//! `UiEvent` values are translated into frame-scoped script events at the fixed-step safe
//! phase; scripts then update HUD components through the normal ECS command path.

const std = @import("std");
const input = @import("input.zig");
const components = @import("components.zig");
const ecs_world = @import("../ecs/world.zig");

const World = ecs_world.World;
const Entity = @import("../ecs/entity.zig").Entity;

pub const ScriptEventKind = enum(c_int) {
    none = 0,
    number = 1,
    boolean = 2,
    string = 3,
};

pub const ScriptEvent = struct {
    name: []const u8,
    kind: ScriptEventKind = .none,
    number: f64 = 0,
    boolean: bool = false,
    text: [components.text_capacity]u8 = @splat(0),
    text_len: u16 = 0,

    pub fn textSlice(self: *const ScriptEvent) []const u8 {
        return self.text[0..self.text_len];
    }
};

fn entityNumber(entity: Entity) f64 {
    return @floatFromInt(entity.toBits());
}

/// Translate one transient UI input event into a named script event. Event names are stable:
/// `ui.click`, `ui.toggle`, `ui.range`, `ui.change`, `ui.commit`, `ui.cancel`, `ui.focus`,
/// `ui.blur`, `ui.drag_start`, `ui.drag`, `ui.drag_end`, `ui.scroll`, and `ui.joystick`
/// (a string `"x,y"` with y up, both in [-1, 1]).
pub fn mapScriptEvent(world: *const World, event: input.UiEvent) ScriptEvent {
    switch (event.action) {
        .press => return .{ .name = "ui.press", .kind = .number, .number = entityNumber(event.entity) },
        .release => return .{ .name = "ui.release", .kind = .number, .number = entityNumber(event.entity) },
        .click => return .{ .name = "ui.click", .kind = .number, .number = entityNumber(event.entity) },
        .change => {
            if (world.has(event.entity, components.Toggle)) {
                return .{ .name = "ui.toggle", .kind = .boolean, .boolean = event.checked };
            }
            if (world.has(event.entity, components.Range)) {
                return .{ .name = "ui.range", .kind = .number, .number = event.value };
            }
            if (world.has(event.entity, components.Joystick)) {
                var result = ScriptEvent{ .name = "ui.joystick", .kind = .string };
                const text = std.fmt.bufPrint(&result.text, "{d:.3},{d:.3}", .{ event.value, event.value_y }) catch "";
                result.text_len = @intCast(text.len);
                return result;
            }
            return .{ .name = "ui.change", .kind = .number, .number = event.value };
        },
        .commit => {
            var result = ScriptEvent{ .name = "ui.commit", .kind = .string };
            const text = event.textSlice();
            const length = @min(text.len, result.text.len - 1);
            @memcpy(result.text[0..length], text[0..length]);
            result.text_len = @intCast(length);
            return result;
        },
        .cancel => return .{ .name = "ui.cancel", .kind = .boolean, .boolean = true },
        .focus => return .{ .name = "ui.focus", .kind = .number, .number = entityNumber(event.entity) },
        .blur => return .{ .name = "ui.blur", .kind = .number, .number = entityNumber(event.entity) },
        .drag_start => return .{ .name = "ui.drag_start", .kind = .number, .number = entityNumber(event.entity) },
        .drag => return .{ .name = "ui.drag", .kind = .number, .number = event.value },
        .drag_end => return .{ .name = "ui.drag_end", .kind = .number, .number = entityNumber(event.entity) },
        .scroll => return .{ .name = "ui.scroll", .kind = .number, .number = event.value_y },
    }
}

const testing = std.testing;

test "ui play bridge maps widget actions to stable script events" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(components.Button, "ui.Button");
    _ = try world.registerComponent(components.Toggle, "ui.Toggle");
    _ = try world.registerComponent(components.Range, "ui.Range");
    _ = try world.registerComponent(components.Splitter, "ui.Splitter");
    _ = try world.registerComponent(components.Joystick, "ui.Joystick");
    const button = try world.spawn();
    const toggle = try world.spawn();
    const range = try world.spawn();
    const splitter = try world.spawn();
    const joystick = try world.spawn();
    try world.set(button, components.Button{});
    try world.set(toggle, components.Toggle{});
    try world.set(range, components.Range{});
    try world.set(splitter, components.Splitter{});
    try world.set(joystick, components.Joystick{});

    const click = mapScriptEvent(&world, .{ .entity = button, .action = .click });
    try testing.expectEqualStrings("ui.click", click.name);
    try testing.expectEqual(ScriptEventKind.number, click.kind);
    try testing.expectEqual(@as(f64, @floatFromInt(button.toBits())), click.number);

    const toggled = mapScriptEvent(&world, .{ .entity = toggle, .action = .change, .checked = true });
    try testing.expectEqualStrings("ui.toggle", toggled.name);
    try testing.expectEqual(ScriptEventKind.boolean, toggled.kind);
    try testing.expect(toggled.boolean);

    const ranged = mapScriptEvent(&world, .{ .entity = range, .action = .change, .value = 0.75 });
    try testing.expectEqualStrings("ui.range", ranged.name);
    try testing.expectEqual(@as(f64, 0.75), ranged.number);

    var commit_event = input.UiEvent{ .entity = button, .action = .commit };
    @memcpy(commit_event.text[0..7], "updated");
    commit_event.text_len = 7;
    const committed = mapScriptEvent(&world, commit_event);
    try testing.expectEqualStrings("ui.commit", committed.name);
    try testing.expectEqual(ScriptEventKind.string, committed.kind);
    try testing.expectEqualStrings("updated", committed.textSlice());

    const drag = mapScriptEvent(&world, .{ .entity = splitter, .action = .drag, .value = 12.5 });
    try testing.expectEqualStrings("ui.drag", drag.name);
    try testing.expectEqual(@as(f64, 12.5), drag.number);
    const scroll = mapScriptEvent(&world, .{ .entity = range, .action = .scroll, .value_y = 40 });
    try testing.expectEqualStrings("ui.scroll", scroll.name);
    try testing.expectEqual(@as(f64, 40), scroll.number);

    const stick = mapScriptEvent(&world, .{ .entity = joystick, .action = .change, .value = 0.5, .value_y = -0.25 });
    try testing.expectEqualStrings("ui.joystick", stick.name);
    try testing.expectEqual(ScriptEventKind.string, stick.kind);
    try testing.expectEqualStrings("0.500,-0.250", stick.textSlice());
}

fn noopAttach(_: ?*anyopaque, _: *World, _: Entity, _: []const u8) anyerror!void {}
fn noopDetach(_: ?*anyopaque, _: *World, _: Entity) anyerror!void {}

test "ui play lifecycle: HUD forks, snapshots, restores, and rebuilds without derived state" {
    const scene_document = @import("../scene_document.zig");
    const session = @import("../project/session.zig");
    const scene_runtime = @import("../scene_runtime.zig");
    const snapshot = @import("../ecs/snapshot.zig");
    const ui_world = @import("world.zig");
    const Id = @import("../core/id.zig").Id;

    const path = "apps/editor/project/scenes/ui_demo.scene";
    const bytes = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1024 * 1024));
    defer testing.allocator.free(bytes);
    var document = try scene_document.decode(testing.allocator, bytes, &.{});
    defer document.deinit();

    var label_id: ?Id = null;
    var button_id: ?Id = null;
    var toggle_id: ?Id = null;
    var range_id: ?Id = null;
    var input_id: ?Id = null;
    for (document.nodes.items) |node| {
        if (std.mem.eql(u8, node.name, "HUD Label")) label_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Button")) button_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Toggle")) toggle_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Range")) range_id = node.id;
        if (std.mem.eql(u8, node.name, "HUD Input")) input_id = node.id;
    }
    const label_node_id = label_id orelse return error.MissingLabel;
    const button_node_id = button_id orelse return error.MissingButton;
    const toggle_node_id = toggle_id orelse return error.MissingToggle;
    const range_node_id = range_id orelse return error.MissingRange;
    const input_node_id = input_id orelse return error.MissingInput;

    const binder = scene_runtime.ScriptBinder{ .attach = noopAttach, .detach = noopDetach };
    var play = session.PlaySession.init(testing.allocator);
    defer play.deinit();
    try play.start(&document, &.{}, &.{}, binder);
    const world = play.world().?;
    const runtime = play.sceneRuntime().?;
    try testing.expectEqual(@as(usize, 21), world.entityCount());
    const label_entity = runtime.entityFor(label_node_id) orelse return error.MissingLabelEntity;
    try testing.expect(runtime.entityFor(button_node_id) != null);
    try testing.expect(runtime.entityFor(toggle_node_id) != null);
    try testing.expect(runtime.entityFor(range_node_id) != null);
    try testing.expect(runtime.entityFor(input_node_id) != null);

    // Simulate a script updating authoritative HUD components through ECS commands.
    var played_label = world.get(label_entity, components.Text).?.*;
    played_label.set("Play score 42");
    try world.set(label_entity, played_label);
    var played_toggle = world.get(runtime.entityFor(toggle_node_id).?, components.Toggle).?.*;
    played_toggle.checked = false;
    try world.set(runtime.entityFor(toggle_node_id).?, played_toggle);
    var played_range = world.get(runtime.entityFor(range_node_id).?, components.Range).?.*;
    played_range.value = 0.25;
    try world.set(runtime.entityFor(range_node_id).?, played_range);

    // Layout is derived and snapshot-excluded; rebuilding after restore is deterministic.
    _ = try ui_world.update(testing.allocator, world, .{ .width = 640, .height = 360 });
    const play_bounds = world.get(label_entity, components.Bounds).?;
    const snapshot_bytes = try snapshot.encode(testing.allocator, world);
    defer testing.allocator.free(snapshot_bytes);

    var restored = World.init(testing.allocator);
    defer restored.deinit();
    var restored_runtime = try scene_runtime.SceneRuntime.init(testing.allocator, &restored, &.{}, binder);
    defer restored_runtime.deinit();
    try snapshot.decode(testing.allocator, &restored, snapshot_bytes);
    try testing.expect(restored.get(label_entity, components.Bounds) == null);
    try testing.expect(restored.get(runtime.entityFor(toggle_node_id).?, components.Toggle) != null);
    try testing.expect(restored.get(runtime.entityFor(range_node_id).?, components.Range) != null);
    try testing.expect(restored.get(runtime.entityFor(input_node_id).?, components.TextInput) != null);
    try testing.expectEqualStrings("Play score 42", restored.get(label_entity, components.Text).?.asSlice());
    try testing.expect(!restored.get(runtime.entityFor(toggle_node_id).?, components.Toggle).?.checked);
    try testing.expectEqual(@as(f32, 0.25), restored.get(runtime.entityFor(range_node_id).?, components.Range).?.value);
    _ = try ui_world.update(testing.allocator, &restored, .{ .width = 640, .height = 360 });
    try testing.expectEqual(play_bounds.rect, restored.get(label_entity, components.Bounds).?.rect);

    // The authored document is untouched and a fresh fork rebuilds from authored values.
    var authored_text: ?[]const u8 = null;
    for (document.nodes.items) |node| {
        if (!node.id.eql(label_node_id)) continue;
        for (node.components) |component| {
            if (!std.mem.eql(u8, component.name, "ui.Text")) continue;
            for (component.fields) |field| {
                if (std.mem.eql(u8, field.name, "text") and field.value == .bytes) {
                    authored_text = std.mem.sliceTo(field.value.bytes, 0);
                }
            }
        }
    }
    try testing.expectEqualStrings("HUD Kit Demo", authored_text.?);
    play.stop();
    try play.start(&document, &.{}, &.{}, binder);
    const fresh_label = play.sceneRuntime().?.entityFor(label_node_id).?;
    try testing.expectEqualStrings("HUD Kit Demo", play.world().?.get(fresh_label, components.Text).?.asSlice());
    try testing.expect(play.world().?.get(play.sceneRuntime().?.entityFor(toggle_node_id).?, components.Toggle).?.checked);
    try testing.expectEqual(@as(f32, 0.65), play.world().?.get(play.sceneRuntime().?.entityFor(range_node_id).?, components.Range).?.value);
}
