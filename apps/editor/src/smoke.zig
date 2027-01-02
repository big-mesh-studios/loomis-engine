const std = @import("std");
const loomis = @import("loomis");
const runtime_mod = @import("runtime.zig");

const key_enter: c_int = 3;
const key_escape: c_int = 4;

const FullscreenHookProbe = struct {
    fn call(context: ?*anyopaque, fullscreen: bool) void {
        const probe: *bool = @ptrCast(@alignCast(context));
        probe.* = fullscreen;
    }
};

const FileWriteProbe = struct {
    count: usize = 0,
    last_path: [256]u8 = undefined,
    last_len: usize = 0,

    fn call(context: ?*anyopaque, path: []const u8) void {
        const probe: *FileWriteProbe = @ptrCast(@alignCast(context orelse return));
        probe.count += 1;
        const length = @min(path.len, probe.last_path.len);
        @memcpy(probe.last_path[0..length], path[0..length]);
        probe.last_len = length;
    }

    fn matches(self: *const FileWriteProbe, path: []const u8) bool {
        return self.last_len == path.len and std.mem.eql(u8, self.last_path[0..self.last_len], path);
    }
};

fn smokeExpect(ok: bool, message: []const u8) !void {
    if (!ok) {
        std.debug.print("FAIL  {s}\n", .{message});
        return error.SmokeFailed;
    }
    std.debug.print("PASS  {s}\n", .{message});
}
fn smokePlayLogContains(runtime: *runtime_mod.Runtime, needle: []const u8) bool {
    const count = runtime.debugPlayLogCount();
    var index: i32 = 0;
    while (index < count) : (index += 1) {
        if (std.mem.indexOf(u8, runtime.debugPlayLogMessage(index), needle) != null) return true;
    }
    return false;
}

fn smokePlayEntityHasComponent(runtime: *runtime_mod.Runtime, entity_name: []const u8, component_name: []const u8) bool {
    const world = runtime.play.world() orelse return false;
    const component_id = world.componentIdByName(component_name) orelse return false;
    var query = world.query(.{loomis.scene_runtime.SceneName}, .{}) catch return false;
    while (query.next()) |item| {
        if (!std.mem.eql(u8, item.values[0].asSlice(), entity_name)) continue;
        return world.hasId(item.entity, component_id);
    }
    return false;
}

fn smokePlaySpriteUv(runtime: *runtime_mod.Runtime, entity_name: []const u8) ?[4]f32 {
    const world = runtime.play.world() orelse return null;
    var query = world.query(.{loomis.scene_runtime.SceneName}, .{}) catch return null;
    while (query.next()) |item| {
        if (!std.mem.eql(u8, item.values[0].asSlice(), entity_name)) continue;
        const sprite = world.get(item.entity, loomis.render.components.Sprite) orelse return null;
        return sprite.uv;
    }
    return null;
}

const SmokeFieldOverride = struct {
    field: []const u8,
    value: []const u8,
};

fn smokeMakeComponent(allocator: std.mem.Allocator, name: []const u8, overrides: []const SmokeFieldOverride) !loomis.model.GeneratedComponent {
    const schema = loomis.editor.component_schema;
    const index = schema.componentIndex(name) orelse return error.SmokeUnknownComponent;
    const spec = &schema.components[index];
    var comp = try schema.makeDefaultComponent(allocator, spec);
    const fields = @constCast(comp.fields);
    for (overrides) |override| {
        var found = false;
        for (spec.fields, 0..) |*field_spec, field_index| {
            if (!std.mem.eql(u8, field_spec.name, override.field)) continue;
            const parsed = try schema.parseValue(allocator, field_spec, override.value);
            fields[field_index].value = parsed.value;
            found = true;
            break;
        }
        if (!found) return error.SmokeUnknownComponentField;
    }
    comp.fields = fields;
    return comp;
}

fn smokeMakeMarkerPrefab(allocator: std.mem.Allocator, name: []const u8, position: [3]f32, components: []const loomis.model.GeneratedComponent) !loomis.prefab.Source {
    const path = try std.fmt.allocPrint(allocator, "prefabs/{s}.lprefab", .{name});
    defer allocator.free(path);
    var source = try loomis.prefab.Source.init(allocator, name, path);
    errdefer source.deinit(allocator);
    try source.document.setName(name);
    try source.document.addNode(.{
        .id = loomis.Id.derive(loomis.Id.fromWords(0x474D3200, 0), name),
        .name = name,
        .kind = .sprite,
        .transform = .{ .position = position },
        .components = components,
    });
    return source;
}

fn smokeClick(runtime: *runtime_mod.Runtime, x: f32, y: f32) void {
    smokeClickWithModifiers(runtime, x, y, 0);
}

fn smokeClickWithModifiers(runtime: *runtime_mod.Runtime, x: f32, y: f32, modifiers: c_int) void {
    runtime.pointerMove(x, y);
    runtime.pointerDownWithModifiers(x, y, 0, modifiers);
    runtime.pointerUp(x, y, 0);
    _ = runtime.frame(0);
    runtime.pointerMove(x + 0.5, y + 0.5);
    _ = runtime.frame(0);
}

fn smokeSelectAllAndType(runtime: *runtime_mod.Runtime, text: []const u8) void {
    runtime.keyDown(32, 1); // Ctrl+A
    runtime.keyUp(32, 1);
    _ = runtime.frame(0);
    runtime.textInputUtf8(text);
    _ = runtime.frame(0);
    runtime.keyDown(key_enter, 0);
    runtime.keyUp(key_enter, 0);
    _ = runtime.frame(0);
}

fn smokeRectOnScreen(rect: [4]i32) bool {
    return rect[1] >= 0 and rect[1] + rect[3] <= 800 and rect[0] >= 0 and rect[0] + rect[2] <= 1280;
}

fn smokeStroke(runtime: *runtime_mod.Runtime, from: [2]f32, to: [2]f32) void {
    runtime.pointerMove(from[0], from[1]);
    _ = runtime.frame(0);
    runtime.pointerDown(from[0], from[1], 0);
    _ = runtime.frame(0);
    runtime.pointerMove(to[0], to[1]);
    _ = runtime.frame(0);
    runtime.pointerUp(to[0], to[1], 0);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
}

fn smokeAgentEditorRevision(allocator: std.mem.Allocator, response: []const u8) !i64 {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, arena.allocator(), response, .{});
    defer parsed.deinit();
    const data = parsed.value.object.get("data") orelse return error.MissingData;
    const editor = data.object.get("editor") orelse data;
    const revision = editor.object.get("buffer_revision") orelse return error.MissingRevision;
    return revision.integer;
}

fn smokeCopyTree(io: std.Io, allocator: std.mem.Allocator, source: []const u8, dest: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    cwd.deleteTree(io, dest) catch {};
    try cwd.createDirPath(io, dest);
    var src = try cwd.openDir(io, source, .{ .iterate = true });
    defer src.close(io);
    var walker = try src.walk(allocator);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        const out_path = try std.fs.path.join(allocator, &.{ dest, entry.path });
        defer allocator.free(out_path);
        switch (entry.kind) {
            .directory => try cwd.createDirPath(io, out_path),
            .file => try src.copyFile(entry.path, cwd, out_path, io, .{ .make_path = true, .replace = true }),
            else => {},
        }
    }
}

fn smokeClickId(runtime: *runtime_mod.Runtime, id: []const u8) !void {
    try smokeClickIdWithModifiers(runtime, id, 0);
}

fn smokeClickIdWithModifiers(runtime: *runtime_mod.Runtime, id: []const u8, modifiers: c_int) !void {
    var rect = runtime.debugUiRect(id) orelse {
        std.debug.print("FAIL  smoke: missing UI element {s}\n", .{id});
        return error.SmokeMissingElement;
    };
    // Always scroll the target into its scrolling ancestor when needed; layout-dependent
    // clipping can leave an element inside the window bounds but outside its panel viewport.
    runtime.scrollUiElementIntoView(id);
    _ = runtime.frame(0);
    if (runtime.debugUiRect(id)) |scrolled| rect = scrolled;
    if (!smokeRectOnScreen(rect)) {
        runtime.scrollUiElementIntoView(id);
        _ = runtime.frame(0);
        const scrolled = runtime.debugUiRect(id);
        if (scrolled) |value| rect = value;
    }
    const cx: f32 = @as(f32, @floatFromInt(rect[0])) + @as(f32, @floatFromInt(rect[2])) * 0.5;
    const cy: f32 = @as(f32, @floatFromInt(rect[1])) + @as(f32, @floatFromInt(rect[3])) * 0.5;
    smokeClickWithModifiers(runtime, cx, cy, modifiers);
}

fn smokeDragScreen(runtime: *runtime_mod.Runtime, from_x: f32, from_y: f32, to_x: f32, to_y: f32) void {
    runtime.pointerMove(from_x, from_y);
    _ = runtime.frame(0);
    runtime.pointerDown(from_x, from_y, 0);
    _ = runtime.frame(0);
    runtime.pointerMove((from_x + to_x) * 0.5, (from_y + to_y) * 0.5);
    _ = runtime.frame(0);
    runtime.pointerMove(to_x, to_y);
    _ = runtime.frame(0);
    runtime.pointerUp(to_x, to_y, 0);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
}

fn smokeTouchDragScreen(runtime: *runtime_mod.Runtime, from_x: f32, from_y: f32, to_x: f32, to_y: f32) void {
    runtime.pointerMoveId(from_x, from_y, 0);
    _ = runtime.frame(0);
    runtime.pointerDownTouchId(from_x, from_y, 0);
    _ = runtime.frame(0);
    runtime.pointerMoveId((from_x + to_x) * 0.5, (from_y + to_y) * 0.5, 0);
    _ = runtime.frame(0);
    runtime.pointerMoveId(to_x, to_y, 0);
    _ = runtime.frame(0);
    runtime.pointerUpId(to_x, to_y, 0, 0);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
}

fn smokeDragGizmo(runtime: *runtime_mod.Runtime, axis: i32, drag_pixels: f32, ring: bool) !void {
    try smokeDragGizmoWithModifiers(runtime, axis, drag_pixels, ring, 0);
}

fn smokeDragGizmoWithModifiers(runtime: *runtime_mod.Runtime, axis: i32, drag_pixels: f32, ring: bool, modifiers: c_int) !void {
    const points = (if (ring) runtime.debugGizmoRingPoint(axis) else runtime.debugGizmoArm(axis)) orelse {
        std.debug.print("FAIL  smoke: missing gizmo handle for axis {d}\n", .{axis});
        return error.SmokeMissingGizmo;
    };
    const from_x = points[0];
    const from_y = points[1];
    const to_x = points[2];
    const to_y = points[3];
    const dx = to_x - from_x;
    const dy = to_y - from_y;
    const length = @sqrt(dx * dx + dy * dy);
    if (length < 0.001) return error.SmokeMissingGizmo;
    const ux = dx / length;
    const uy = dy / length;
    const start_x = if (ring) from_x else from_x + ux * length * 0.35;
    const start_y = if (ring) from_y else from_y + uy * length * 0.35;
    const end_x = if (ring) to_x else start_x + ux * drag_pixels;
    const end_y = if (ring) to_y else start_y + uy * drag_pixels;
    runtime.pointerMove(start_x, start_y);
    _ = runtime.frame(0);
    runtime.pointerDownWithModifiers(start_x, start_y, 0, modifiers);
    _ = runtime.frame(0);
    runtime.pointerMove(end_x, end_y);
    _ = runtime.frame(0);
    runtime.pointerUp(end_x, end_y, 0);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
}

pub fn run(runtime: *runtime_mod.Runtime, scripts: []const runtime_mod.ScriptFile, models: []const runtime_mod.ModelFile, meshes: []const runtime_mod.MeshFile, gpu: bool) !void {
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugNodeCount() == 8, "smoke: eight authored nodes loaded");
    try smokeExpect(runtime.state.document.reference != null and !runtime.state.document.reference.?.visible, "smoke: demo reference image starts hidden");
    try smokeExpect(runtime.debugUiRect("definition-row-0") != null, "smoke: definition tree lists built-in model definition");
    try smokeExpect(runtime.debugUiRect("definition-row-1") != null, "smoke: definition tree lists project model definition");
    try smokeExpect(runtime.debugSelectedIndex() == -1, "smoke: no initial selection");
    if (gpu) try smokeExpect(runtime.debugMeshesDrawn() >= 3, "smoke: real RHI viewport drew meshes");
    if (gpu) {
        try smokeExpect(runtime.debugBackendMaxTextureSize() >= 512, "smoke: GL backend reports usable texture-size capability");
        try smokeExpect(runtime.debugBackendMaxLights() > 0, "smoke: GL backend selects a bounded light capacity");
        try smokeExpect(runtime.debugBackendRendererText().len > 0 and runtime.debugBackendVersionText().len > 0, "smoke: GL backend reports renderer and version");
    }
    try smokeExpect(runtime.debugSceneCount() == 3, "smoke: three project scenes loaded");
    try smokeExpect(runtime.debugScriptCount() == 3, "smoke: project scripts loaded");

    // Viewport picking: click the crate's projected body in the center viewport.
    const viewport_rect = runtime.debugUiRect("viewport") orelse return error.SmokeMissingElement;
    const pick_x: f32 = @as(f32, @floatFromInt(viewport_rect[0])) + @as(f32, @floatFromInt(viewport_rect[2])) * 0.5;
    const pick_y: f32 = @as(f32, @floatFromInt(viewport_rect[1])) + @as(f32, @floatFromInt(viewport_rect[3])) * 0.44;
    smokeClick(runtime, pick_x, pick_y);
    try smokeExpect(runtime.debugSelectedIndex() == 3 and std.mem.eql(u8, runtime.debugSelectedName(), "Crate"), "smoke: viewport click picks Crate");

    try smokeClickId(runtime, "node-row-3");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Crate"), "smoke: scene graph click selects Crate");
    try smokeExpect(runtime.debugUiRect("inp-mw") == null, "smoke: model inspector hidden for non-model node");

    try smokeClickId(runtime, "inp-name");
    smokeSelectAllAndType(runtime, "Native Crate");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Native Crate"), "smoke: inspector rename commits");
    try smokeExpect(runtime.debugDirty() and runtime.debugCanUndo(), "smoke: edit marks dirty and builds history");

    // System clipboard copy/paste through the host clipboard bridge.
    try smokeClickId(runtime, "inp-name");
    runtime.keyDown(32, 1); // Ctrl+A
    runtime.keyUp(32, 1);
    runtime.keyDown(32 + 2, 1); // Ctrl+C
    runtime.keyUp(32 + 2, 1);
    _ = runtime.frame(0);
    smokeSelectAllAndType(runtime, "Clipboard Temp");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Clipboard Temp"), "smoke: clipboard setup renames node");
    try smokeClickId(runtime, "inp-name");
    runtime.keyDown(32, 1); // Ctrl+A
    runtime.keyUp(32, 1);
    runtime.keyDown(32 + 21, 1); // Ctrl+V
    runtime.keyUp(32 + 21, 1);
    _ = runtime.frame(0);
    runtime.keyDown(key_enter, 0);
    runtime.keyUp(key_enter, 0);
    _ = runtime.frame(0);
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Native Crate"), "smoke: system clipboard paste restores copied field");

    // IME preedit -> commit path.
    try smokeClickId(runtime, "inp-name");
    try smokeExpect(runtime.debugTextInputActive(), "smoke: focused text field activates text input");
    runtime.keyDown(32, 1); // Ctrl+A
    runtime.keyUp(32, 1);
    _ = runtime.frame(0);
    runtime.textEditingUtf8("にほ", -1, -1);
    _ = runtime.frame(0);
    runtime.textEditingUtf8("日本", -1, -1);
    _ = runtime.frame(0);
    runtime.textEditingUtf8("", -1, -1);
    _ = runtime.frame(0);
    runtime.textInputUtf8("日本");
    _ = runtime.frame(0);
    runtime.keyDown(key_enter, 0);
    runtime.keyUp(key_enter, 0);
    _ = runtime.frame(0);
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "日本"), "smoke: IME preedit/commit edits inspector field");

    try smokeClickId(runtime, "inp-x");
    smokeSelectAllAndType(runtime, "2.5");
    try smokeExpect(@abs(runtime.debugSelectedX() - 2.5) < 0.001, "smoke: transform edit updates authored preview");
    if (gpu) try smokeExpect(runtime.debugMeshesDrawn() >= 3, "smoke: preview still renders after edit");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedX()) < 0.001, "smoke: undo restores transform");
    try smokeClickId(runtime, "btn-redo");
    try smokeExpect(@abs(runtime.debugSelectedX() - 2.5) < 0.001, "smoke: redo reapplies transform");

    // Model instance inspector: params, override creation, and snapshot undo.
    try smokeClickId(runtime, "node-row-6");
    try smokeExpect(runtime.debugUiRect("inp-mw") != null, "smoke: model instance inspector shown");
    try smokeExpect(@abs(runtime.debugSelectedModelWidth() - 1.5) < 0.001, "smoke: model width param loaded");
    try smokeClickId(runtime, "inp-mw");
    smokeSelectAllAndType(runtime, "2.0");
    try smokeExpect(@abs(runtime.debugSelectedModelWidth() - 2.0) < 0.001, "smoke: model param edit updates model document");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedModelWidth() - 1.5) < 0.001, "smoke: undo restores model param");
    try smokeClickId(runtime, "btn-redo");
    try smokeExpect(@abs(runtime.debugSelectedModelWidth() - 2.0) < 0.001, "smoke: redo reapplies model param");
    try smokeClickId(runtime, "btn-undo");
    try smokeClickId(runtime, "btn-model-override-tint");
    try smokeExpect(runtime.debugSelectedModelOverrideCount() == 1, "smoke: model tint override created");
    try smokeClickId(runtime, "btn-model-hide");
    try smokeExpect(runtime.debugSelectedModelRemoved(), "smoke: model removed override toggled");
    try smokeClickId(runtime, "btn-model-clear-overrides");
    try smokeExpect(runtime.debugSelectedModelOverrideCount() == 0 and !runtime.debugSelectedModelRemoved(), "smoke: model overrides cleared");

    // Generic parameter inspector for arbitrary .lmdef specs.
    try smokeExpect(runtime.debugUiRect("inp-mp-3") != null, "smoke: generic .lmdef parameter field shown");
    try smokeClickId(runtime, "inp-mp-3");
    smokeSelectAllAndType(runtime, "0.25");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated crate.lid_lift") != null, "smoke: arbitrary .lmdef parameter edit commits");
    try smokeExpect(@abs(runtime.debugSelectedModelParam(3) - 0.25) < 0.001, "smoke: arbitrary .lmdef parameter updates document");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedModelParam(3)) < 0.001, "smoke: undo restores arbitrary .lmdef parameter");

    try smokeClickId(runtime, "tab-tools");
    try smokeClickId(runtime, "gizmo-rotate-btn");
    try smokeExpect(runtime.debugGizmo() == 2, "smoke: rotate gizmo selection");
    try smokeClickId(runtime, "gizmo-move-btn");

    // Gizmo move drag on the Jelly Cube along X, then undo the semantic edit.
    try smokeClickId(runtime, "node-row-4");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Jelly Cube"), "smoke: select Jelly Cube for gizmo drag");
    const before_move_x = runtime.debugSelectedX();
    runtime.pointerMove(0, 0);
    _ = runtime.frame(0);
    try smokeDragGizmo(runtime, 0, 26.0, false);
    try smokeExpect(runtime.debugSelectedX() > before_move_x + 0.05, "smoke: gizmo move drag updates position");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedX() - before_move_x) < 0.01, "smoke: undo restores gizmo move");

    // Gizmo scale drag.
    try smokeClickId(runtime, "gizmo-scale-btn");
    const before_scale_x = runtime.debugSelectedScaleX();
    try smokeDragGizmo(runtime, 0, 18.0, false);
    try smokeExpect(runtime.debugSelectedScaleX() > before_scale_x + 0.02, "smoke: gizmo scale drag updates scale");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedScaleX() - before_scale_x) < 0.01, "smoke: undo restores gizmo scale");

    // Gizmo rotate ring drag.
    try smokeClickId(runtime, "gizmo-rotate-btn");
    const before_yaw = runtime.debugSelectedYaw();
    try smokeDragGizmo(runtime, 1, 26.0, true);
    try smokeExpect(@abs(runtime.debugSelectedYaw() - before_yaw) > 5.0, "smoke: gizmo rotate ring updates yaw");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(@abs(runtime.debugSelectedYaw() - before_yaw) < 0.1, "smoke: undo restores gizmo rotation");

    // Camera orbit, zoom, and reset view.
    const vp = runtime.debugUiRect("viewport") orelse return error.SmokeMissingElement;
    const cam_cx: f32 = @as(f32, @floatFromInt(vp[0])) + @as(f32, @floatFromInt(vp[2])) * 0.5;
    const cam_cy: f32 = @as(f32, @floatFromInt(vp[1])) + @as(f32, @floatFromInt(vp[3])) * 0.5;
    const eye_before = runtime.debugCameraEyeX();
    runtime.pointerMove(cam_cx, cam_cy);
    _ = runtime.frame(0);
    runtime.pointerDown(cam_cx, cam_cy, 1);
    runtime.pointerMove(cam_cx + 45.0, cam_cy);
    _ = runtime.frame(0);
    runtime.pointerUp(cam_cx + 45.0, cam_cy, 1);
    _ = runtime.frame(0);
    try smokeExpect(@abs(runtime.debugCameraEyeX() - eye_before) > 0.1, "smoke: right-drag orbits viewport camera");
    try smokeClickId(runtime, "btn-reset-view");
    try smokeExpect(@abs(runtime.debugCameraEyeX() - eye_before) < 0.1, "smoke: reset view restores authored camera");
    runtime.pointerMove(cam_cx, cam_cy);
    runtime.wheel(0, 60);
    _ = runtime.frame(0);
    try smokeExpect(@abs(runtime.debugCameraEyeX() - eye_before) > 0.05, "smoke: wheel zooms viewport camera");
    try smokeClickId(runtime, "btn-reset-view");

    try smokeClickId(runtime, "btn-add-camera");
    try smokeExpect(runtime.debugNodeCount() == 9 and std.mem.startsWith(u8, runtime.debugSelectedName(), "Camera"), "smoke: add camera creates camera node");
    try smokeExpect(@abs(runtime.debugCameraEyeX() - 8.0) < 0.2, "smoke: added camera becomes active viewport camera");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(runtime.debugNodeCount() == 8 and @abs(runtime.debugCameraEyeX() - 6.0) < 0.2, "smoke: undo add camera restores previous camera");
    try smokeClickId(runtime, "node-row-1");
    try smokeClickId(runtime, "btn-use-camera");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Active camera") != null, "smoke: use selected camera command");

    try smokeClickId(runtime, "btn-add-cube");
    try smokeExpect(runtime.debugNodeCount() == 9 and std.mem.startsWith(u8, runtime.debugSelectedName(), "Cube"), "smoke: add cube command");
    try smokeClickId(runtime, "btn-delete-node");
    try smokeExpect(runtime.debugNodeCount() == 8, "smoke: delete node command");
    try smokeClickId(runtime, "btn-undo");
    try smokeExpect(runtime.debugNodeCount() == 9, "smoke: undo delete restores node");

    try smokeClickId(runtime, "tab-file");
    try smokeClickId(runtime, "btn-save");
    try smokeExpect(!runtime.debugDirty(), "smoke: save clears dirty in memory");
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Saved scene"), "smoke: save status");

    // Multi-scene switch through the project panel.
    try smokeClickId(runtime, "scene-row-1");
    try smokeExpect(runtime.debugActiveScene() == 1 and runtime.debugNodeCount() == 5, "smoke: scene row opens second scene");
    if (gpu) try smokeExpect(runtime.debugMeshesDrawn() >= 3, "smoke: manifest OBJ mesh renders in second scene");
    if (models.len > 0) {
        _ = runtime.reloadModelDefinition(models[0].name, models[0].bytes);
        try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Reloaded model definition") != null, "smoke: project model definition hot reload");
        _ = runtime.reloadModelDefinition(models[0].name, "loomis_model_def = 1\nnode = bad");
        try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "reload failed") != null, "smoke: invalid model definition hot reload rejected");
        _ = runtime.reloadModelDefinition(models[0].name, models[0].bytes);
    }
    if (meshes.len > 0) {
        _ = runtime.reloadMeshSource(meshes[0].path, meshes[0].bytes);
        try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Reloaded mesh") != null, "smoke: manifest mesh hot reload");
    }
    try smokeClickId(runtime, "scene-row-0");
    try smokeExpect(runtime.debugActiveScene() == 0 and runtime.debugNodeCount() == 9, "smoke: scene row switches back to main scene");

    // Scripts panel: list, typings, and diagnostics/hot reload state.
    try smokeClickId(runtime, "tab-scripts");
    try smokeClickId(runtime, "script-row-0");
    try smokeExpect(runtime.debugSelectedScript() == 0 and runtime.debugScriptOK(0), "smoke: script row selects valid jelly script");
    try smokeClickId(runtime, "btn-generate-typings");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Generated typings") != null, "smoke: generate typings command reports success");
    if (scripts.len > 0) {
        const original = scripts[0].source;
        _ = runtime.reloadScriptSource(scripts[0].name, "return { update = function(");
        try smokeExpect(!runtime.debugScriptOK(0), "smoke: invalid hot reload surfaces diagnostic");
        _ = runtime.reloadScriptSource(scripts[0].name, original);
        try smokeExpect(runtime.debugScriptOK(0), "smoke: valid hot reload restores script");
    }

    // Script-declared behavior vertical slice: attach, tune, duplicate, play, hot reload defaults.
    try smokeClickId(runtime, "tab-inspector");
    try smokeClickId(runtime, "node-row-7");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Coin"), "smoke: coin node selected");
    var pickup_entry: i32 = -1;
    {
        var i: i32 = 0;
        while (i < runtime.debugBehaviorEntryCount()) : (i += 1) {
            if (std.mem.eql(u8, runtime.debugBehaviorEntryName(i), "Pickup")) {
                pickup_entry = i;
                break;
            }
        }
    }
    try smokeExpect(pickup_entry >= 0, "smoke: Pickup behavior declared by script");
    const pickup_schema = runtime.debugBehaviorSchemaIndex(pickup_entry);
    var choice_id_buf: [48]u8 = undefined;
    const choice_id = try std.fmt.bufPrint(&choice_id_buf, "component-choice-{d}", .{pickup_schema});
    try smokeClickId(runtime, choice_id);
    try smokeExpect(runtime.debugBehaviorEntryAttached(pickup_entry), "smoke: Pickup behavior attached to Coin");
    var amount_id_buf: [48]u8 = undefined;
    const amount_id = try std.fmt.bufPrint(&amount_id_buf, "cf-{d}-0", .{pickup_schema});
    try smokeClickId(runtime, amount_id);
    smokeSelectAllAndType(runtime, "3");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated Pickup.amount") != null, "smoke: Pickup amount override commits");

    try smokeClickId(runtime, "btn-duplicate-node");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Coin Copy"), "smoke: duplicate node selects copy");
    var copy_pickup_entry: i32 = -1;
    {
        var i: i32 = 0;
        while (i < runtime.debugBehaviorEntryCount()) : (i += 1) {
            if (std.mem.eql(u8, runtime.debugBehaviorEntryName(i), "Pickup") and runtime.debugBehaviorEntryAttached(i)) {
                copy_pickup_entry = i;
                break;
            }
        }
    }
    try smokeExpect(copy_pickup_entry >= 0, "smoke: duplicated node keeps Pickup attachment");
    const copy_pickup_schema = runtime.debugBehaviorSchemaIndex(copy_pickup_entry);
    var copy_amount_id_buf: [48]u8 = undefined;
    const copy_amount_id = try std.fmt.bufPrint(&copy_amount_id_buf, "cf-{d}-0", .{copy_pickup_schema});
    try smokeClickId(runtime, copy_amount_id);
    smokeSelectAllAndType(runtime, "7");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated Pickup.amount") != null, "smoke: duplicated Pickup override commits");

    try smokeClickId(runtime, "btn-play");
    try smokeExpect(runtime.debugPlaying(), "smoke: play mode starts for behavior slice");
    _ = runtime.frame(0.1);
    _ = runtime.frame(0.1);
    // Full screen toggle is visible only while the game is running.
    try smokeExpect(runtime.debugUiRect("btn-fullscreen") != null, "smoke: full screen toggle visible while play is active");
    // The web host routes touch taps that land on a shell widget to the shell
    // input; the runtime exposes a hit test for that decision.
    {
        const fs_rect = runtime.debugUiRect("btn-fullscreen") orelse return error.SmokeMissingElement;
        const fs_cx: f32 = @as(f32, @floatFromInt(fs_rect[0])) + @as(f32, @floatFromInt(fs_rect[2])) * 0.5;
        const fs_cy: f32 = @as(f32, @floatFromInt(fs_rect[1])) + @as(f32, @floatFromInt(fs_rect[3])) * 0.5;
        try smokeExpect(runtime.uiWidgetHit(fs_cx, fs_cy), "smoke: ui widget hit test finds the full screen toggle");
        try smokeExpect(!runtime.uiWidgetHit(5.0, 5.0), "smoke: ui widget hit test misses empty space");
    }
    var fullscreen_hook_state = false;
    runtime.setFullscreenHook(&fullscreen_hook_state, FullscreenHookProbe.call);
    try smokeClickId(runtime, "btn-fullscreen");
    _ = runtime.frame(0.1);
    try smokeExpect(runtime.debugUiRect("topbar") == null, "smoke: game mode hides the editor topbar");
    try smokeExpect(runtime.debugUiRect("btn-fullscreen") != null, "smoke: full screen toggle remains in game mode");
    try smokeExpect(fullscreen_hook_state, "smoke: entering full screen notifies platform orientation hook");
    try smokeClickId(runtime, "btn-fullscreen");
    _ = runtime.frame(0.1);
    try smokeExpect(runtime.debugUiRect("topbar") != null, "smoke: exiting game mode restores the editor topbar");
    try smokeExpect(!fullscreen_hook_state, "smoke: leaving full screen notifies platform orientation hook");
    runtime.setFullscreenHook(null, null);
    const coin_y = runtime.debugPlayEntityY("Coin");
    const coin_copy_y = runtime.debugPlayEntityY("Coin Copy");
    try smokeExpect(@abs(coin_y - 3.5) < 0.2, "smoke: Coin Pickup amount drives play position");
    try smokeExpect(@abs(coin_copy_y - 7.5) < 0.2, "smoke: duplicated Coin keeps independent Pickup amount");
    try smokeClickId(runtime, "btn-play");

    // Default-only change updates non-overridden instance; explicit override survives hot reload.
    try smokeClickId(runtime, "node-row-7");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Coin"), "smoke: reselect Coin for default-reset");
    var reset_id_buf: [48]u8 = undefined;
    const reset_id = try std.fmt.bufPrint(&reset_id_buf, "cf-reset-{d}-0", .{pickup_schema});
    try smokeClickId(runtime, reset_id);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Reset Pickup.amount") != null, "smoke: Pickup amount reset to default");
    const pickup_script_source =
        \\-- Demo authored behavior for Phase 1b vertical slice.
        \\local base_y = nil
        \\return loomis.behavior {
        \\  name = "Pickup",
        \\  params = {
        \\    amount = { type = "number", default = 2, min = 0, step = 1, label = "Amount" },
        \\    sound = { type = "sound", default = "blip", label = "Sound" },
        \\  },
        \\  on_start = function(self)
        \\    local _, y = loomis.get_position3d(self.entity)
        \\    base_y = y or 0
        \\  end,
        \\  update = function(self, _dt)
        \\    if base_y == nil then
        \\      local _, y = loomis.get_position3d(self.entity)
        \\      base_y = y or 0
        \\    end
        \\    local x, _, z = loomis.get_position3d(self.entity)
        \\    if x == nil then return end
        \\    loomis.set_position3d(self.entity, x, base_y + tonumber(self.params.amount), z)
        \\  end,
        \\}
    ;
    _ = runtime.reloadScriptSource("pickup", pickup_script_source);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Reloaded script pickup") != null, "smoke: Pickup script hot reload");
    try smokeClickId(runtime, "btn-play");
    _ = runtime.frame(0.1);
    _ = runtime.frame(0.1);
    const coin_y_default = runtime.debugPlayEntityY("Coin");
    const coin_copy_override = runtime.debugPlayEntityY("Coin Copy");
    try smokeExpect(@abs(coin_y_default - 2.5) < 0.2, "smoke: default-only Pickup change updates non-overridden instance");
    try smokeExpect(@abs(coin_copy_override - 7.5) < 0.2, "smoke: explicit Pickup override survives hot reload");
    try smokeClickId(runtime, "btn-play");
    // restore pickup source for remaining smoke
    const pickup_original =
        \\-- Demo authored behavior for Phase 1b vertical slice.
        \\-- Declares a Pickup behavior with stable typed params and lifecycle hooks.
        \\
        \\local base_y = nil
        \\
        \\return loomis.behavior {
        \\  name = "Pickup",
        \\  params = {
        \\    amount = { type = "number", default = 1, min = 0, step = 1, label = "Amount" },
        \\    sound = { type = "sound", default = "blip", label = "Sound" },
        \\  },
        \\
        \\  on_start = function(self)
        \\    local _, y = loomis.get_position3d(self.entity)
        \\    base_y = y or 0
        \\    loomis.log("Pickup start amount=" .. tostring(self.params.amount) .. " sound=" .. tostring(self.params.sound))
        \\  end,
        \\
        \\  update = function(self, _dt)
        \\    if base_y == nil then
        \\      local _, y = loomis.get_position3d(self.entity)
        \\      base_y = y or 0
        \\    end
        \\    local x, _, z = loomis.get_position3d(self.entity)
        \\    if x == nil then return end
        \\    -- Make the authored amount visible in play smokes.
        \\    loomis.set_position3d(self.entity, x, base_y + tonumber(self.params.amount), z)
        \\  end,
        \\
        \\  on_destroy = function(self)
        \\    loomis.log("Pickup destroy amount=" .. tostring(self.params.amount))
        \\  end,
        \\}
    ;
    _ = runtime.reloadScriptSource("pickup", pickup_original);

    // Play mode with Luau script attached to Jelly Cube.
    try smokeClickId(runtime, "btn-play");
    try smokeExpect(runtime.debugPlaying(), "smoke: play mode starts forked world");
    try smokeExpect(runtime.debugScriptInstances() >= 1, "smoke: play mode attaches Luau script");
    try smokeExpect(runtime.needsRedraw(), "smoke: play mode keeps redraw active");
    _ = runtime.frame(0.1);
    _ = runtime.frame(0.1);
    const scripted_y = runtime.debugPlayEntityY("Jelly Cube");
    try smokeExpect(!std.math.isNan(scripted_y) and @abs(scripted_y - 0.75) > 0.02, "smoke: Luau script updates play world entity");
    try smokeClickId(runtime, "btn-play");
    try smokeExpect(!runtime.debugPlaying(), "smoke: play mode stops and discards fresh world");
    try smokeExpect(runtime.debugScriptInstances() == 0, "smoke: stopping play destroys script VMs");
    // Phase 2 slice: Play Here and run controls (pause, step, slow motion, restart).
    try smokeClickId(runtime, "tab-file");
    const camera_eye_before = runtime.debugCameraEyeX();
    try smokeClickId(runtime, "btn-play-here");
    try smokeExpect(runtime.debugPlaying(), "smoke: Play Here starts play mode");
    try smokeExpect(@abs(runtime.debugCameraEyeX() - camera_eye_before) < 1e-6, "smoke: Play Here keeps authored camera");
    try smokeExpect(runtime.debugPlayRunning(), "smoke: Play Here run is running");
    try smokeClickId(runtime, "btn-play-pause");
    try smokeExpect(runtime.debugPlayPaused(), "smoke: pause marks play paused");
    try smokeExpect(!runtime.debugPlayRunning(), "smoke: paused play is not running");
    const sim_elapsed_before = runtime.debugPlaySimElapsed();
    _ = runtime.frame(0.1);
    try smokeExpect(@abs(runtime.debugPlaySimElapsed() - sim_elapsed_before) < 1e-6, "smoke: paused play freezes simulation time");
    try smokeClickId(runtime, "btn-play-pause");
    try smokeExpect(runtime.debugPlayRunning(), "smoke: resume unpauses the play");
    try smokeClickId(runtime, "btn-play-step");
    try smokeExpect(runtime.debugPlayPaused(), "smoke: single step forces paused");
    try smokeClickId(runtime, "btn-play-restart");
    try smokeExpect(runtime.debugPlayRunning(), "smoke: restart resumes the run");
    try smokeClickId(runtime, "btn-play-slow");
    try smokeExpect(@abs(runtime.debugPlayTimeScale() - 0.5) < 1e-6, "smoke: slow motion cycles to 0.5x");
    try smokeClickId(runtime, "btn-play-slow");
    try smokeExpect(@abs(runtime.debugPlayTimeScale() - 0.25) < 1e-6, "smoke: slow motion cycles to 0.25x");
    try smokeClickId(runtime, "btn-play");
    try smokeExpect(!runtime.debugPlaying(), "smoke: stopping Play Here discards the fork");

    runtime.resize(390, 780);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugMobile(), "smoke: narrow viewport switches to mobile layout");
    try smokeExpect(!runtime.debugDrawerOpen(), "smoke: mobile drawer starts closed (viewport-first)");
    try smokeClickId(runtime, "btn-menu");
    try smokeExpect(runtime.debugDrawerOpen(), "smoke: mobile Menu opens drawer");
    try smokeClickId(runtime, "node-row-4");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Jelly Cube"), "smoke: mobile scene row selection");
    try smokeClickId(runtime, "m-tab-inspect");
    try smokeExpect(runtime.debugUiRect("inp-name") != null, "smoke: mobile inspector visible");
    try smokeClickId(runtime, "inp-name");
    smokeSelectAllAndType(runtime, "Jelly Mobile");
    try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Jelly Mobile"), "smoke: mobile inspector edit commits");
    try smokeClickId(runtime, "m-tab-data");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("data-table-0") != null and runtime.debugUiRect("btn-run-scenarios") != null, "smoke: mobile Data tab exposes data assets and scenario controls");

    // Desktop panel resize/dock and virtualized scene list.
    runtime.resize(1280, 800);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(!runtime.debugMobile(), "smoke: desktop layout restored for panel tests");
    const scene_before = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    const split_scene = runtime.debugUiRect("split-scene") orelse return error.SmokeMissingElement;
    const split_x: f32 = @as(f32, @floatFromInt(split_scene[0] + @divTrunc(split_scene[2], 2)));
    const split_y: f32 = @as(f32, @floatFromInt(split_scene[1] + @divTrunc(split_scene[3], 2)));
    runtime.pointerMove(split_x, split_y);
    _ = runtime.frame(0);
    runtime.pointerDown(split_x, split_y, 0);
    _ = runtime.frame(0);
    runtime.pointerMove(split_x + 48.0, split_y);
    _ = runtime.frame(0);
    runtime.pointerUp(split_x + 48.0, split_y, 0);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    const scene_after = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    try smokeExpect(scene_after[2] >= scene_before[2] + 36, "smoke: dragging scene splitter resizes scene panel");
    try smokeClickId(runtime, "btn-dock-side");
    _ = runtime.frame(0);
    const side_docked_left = runtime.debugUiRect("side-panel") orelse return error.SmokeMissingElement;
    const scene_docked_left = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    try smokeExpect(side_docked_left[0] < scene_docked_left[0], "smoke: dock side panel left reorders workspace");
    try smokeClickId(runtime, "btn-dock-side");
    _ = runtime.frame(0);
    const side_docked_right = runtime.debugUiRect("side-panel") orelse return error.SmokeMissingElement;
    const scene_docked_right = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    try smokeExpect(side_docked_right[0] > scene_docked_right[0], "smoke: dock side panel returns to the right");
    try smokeClickId(runtime, "tab-tools");
    try smokeClickId(runtime, "btn-reset-layout");
    _ = runtime.frame(0);
    const scene_reset = runtime.debugUiRect("scene-panel") orelse return error.SmokeMissingElement;
    try smokeExpect(@abs(scene_reset[2] - 240) <= 4, "smoke: reset panels restores default widths");

    const nodes_before = runtime.debugNodeCount();
    const added_nodes = runtime.debugAddNodes(140);
    try smokeExpect(added_nodes == 140 and runtime.debugNodeCount() == nodes_before + 140, "smoke: large scene nodes added for virtualization test");
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    const virtual_children = runtime.debugUiChildCount("scene-list");
    try smokeExpect(virtual_children > 0 and virtual_children < 60, "smoke: scene list virtualizes large scene");
    try smokeExpect(runtime.debugUiRect("node-row-0") != null, "smoke: virtualized scene list renders initial rows");
    const list_rect = runtime.debugUiRect("scene-list") orelse return error.SmokeMissingElement;
    const list_x: f32 = @as(f32, @floatFromInt(list_rect[0] + @divTrunc(list_rect[2], 2)));
    const list_y: f32 = @as(f32, @floatFromInt(list_rect[1] + @divTrunc(list_rect[3], 2)));
    // Touch dragging a scene row body scrolls the scene list instead of reordering or selecting.
    const touch_row = runtime.debugUiRect("node-row-1") orelse return error.SmokeMissingElement;
    const jelly_index_before_touch_scroll = runtime.debugNodeIndexByName("Jelly Cube");
    const selected_before_touch_scroll = runtime.debugSelectedIndex();
    const touch_x: f32 = @as(f32, @floatFromInt(touch_row[0] + @divTrunc(touch_row[2], 4)));
    const touch_y: f32 = @as(f32, @floatFromInt(touch_row[1] + @divTrunc(touch_row[3], 2)));
    smokeTouchDragScreen(runtime, touch_x, touch_y, touch_x, touch_y - 120.0);
    try smokeExpect(runtime.debugUiRect("node-row-0") == null, "smoke: touch drag on scene row body scrolls scene list");
    try smokeExpect(runtime.debugNodeIndexByName("Jelly Cube") == jelly_index_before_touch_scroll, "smoke: touch scene list scroll does not reorder nodes");
    try smokeExpect(runtime.debugSelectedIndex() == selected_before_touch_scroll, "smoke: touch scene list scroll does not select the pressed row");
    runtime.pointerMove(list_x, list_y);
    _ = runtime.frame(0);
    runtime.wheel(0, 100);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("node-row-0") == null, "smoke: scrolling scene list updates virtual window");
    try smokeExpect(runtime.debugUiChildCount("scene-list") < 60, "smoke: scrolled scene list stays virtualized");
    var visible_later_index: i32 = -1;
    var visible_later_rect: [4]i32 = .{ 0, 0, 0, 0 };
    var candidate: i32 = 1;
    while (candidate < runtime.debugNodeCount()) : (candidate += 1) {
        var row_id_buffer: [32]u8 = undefined;
        const row_id = std.fmt.bufPrint(&row_id_buffer, "node-row-{d}", .{candidate}) catch "";
        if (runtime.debugUiRect(row_id)) |rect| {
            const center_x = rect[0] + @divTrunc(rect[2], 2);
            const center_y = rect[1] + @divTrunc(rect[3], 2);
            if (center_x >= list_rect[0] and center_x <= list_rect[0] + list_rect[2] and
                center_y >= list_rect[1] and center_y <= list_rect[1] + list_rect[3])
            {
                visible_later_index = candidate;
                visible_later_rect = rect;
                break;
            }
        }
    }
    try smokeExpect(visible_later_index > 0, "smoke: scrolling scene list renders later virtual rows");
    const later_x: f32 = @as(f32, @floatFromInt(visible_later_rect[0] + @divTrunc(visible_later_rect[2], 2)));
    const later_y: f32 = @as(f32, @floatFromInt(visible_later_rect[1] + @divTrunc(visible_later_rect[3], 2)));
    smokeClick(runtime, later_x, later_y);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugSelectedIndex() == visible_later_index, "smoke: selecting a virtualized row works");

    // Configurable external editor launch and clipboard path fallback.
    try smokeClickId(runtime, "tab-scripts");
    try smokeClickId(runtime, "script-row-0");
    runtime.setExternalEditor("/bin/true {path}");
    try smokeClickId(runtime, "btn-script-ide");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Opened scripts/jelly.luau with /bin/true"), "smoke: configurable external editor launches");
    runtime.setExternalEditor("/definitely/missing/loomis-editor");
    try smokeClickId(runtime, "btn-script-ide");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "launch failed") != null, "smoke: missing external editor reports launch failure");
    try smokeClickId(runtime, "btn-script-copy-path");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Copied script path: scripts/jelly.luau"), "smoke: copy script path command reports status");

    // Code editor fractional scrolling, visible-row virtualization, and touch fling momentum.
    try smokeClickId(runtime, "btn-script-code");
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    const code_area = runtime.debugUiRect("code-editor-area") orelse return error.SmokeMissingElement;
    try smokeExpect(runtime.debugUiRect("topbar") == null and runtime.debugUiRect("scene-panel") == null and runtime.debugUiRect("viewport") == null, "smoke: code editor replaces the normal editor shell");
    try smokeExpect(code_area[2] > 1000, "smoke: exclusive code editor uses the full editor width");
    const code_visible = runtime.debugCodeEditorVisibleLineCount();
    try smokeExpect(code_visible > 0, "smoke: code editor reports visible line count");
    var code_hidden_key_buffer: [32]u8 = undefined;
    const code_hidden_key = std.fmt.bufPrint(&code_hidden_key_buffer, "code-line-{d}", .{code_visible}) catch return error.SmokeMissingElement;
    try smokeExpect(runtime.debugUiRect(code_hidden_key) == null, "smoke: code editor renders only visible rows initially");
    // A virtual-keyboard inset shrinks the code editor and keeps diagnostics/status visible.
    runtime.setSafeAreaInsets(0, 0, 0, 300);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    const code_keyboard_visible = runtime.debugCodeEditorVisibleLineCount();
    try smokeExpect(code_keyboard_visible < code_visible, "smoke: keyboard inset shrinks code editor viewport");
    const code_diagnostics = runtime.debugUiRect("code-editor-diagnostics") orelse return error.SmokeMissingElement;
    try smokeExpect(code_diagnostics[1] + code_diagnostics[3] <= 500, "smoke: code editor diagnostics stay above keyboard inset");
    var code_keyboard_hidden_buffer: [32]u8 = undefined;
    const code_keyboard_hidden_key = std.fmt.bufPrint(&code_keyboard_hidden_buffer, "code-line-{d}", .{code_keyboard_visible}) catch return error.SmokeMissingElement;
    try smokeExpect(runtime.debugUiRect(code_keyboard_hidden_key) == null, "smoke: keyboard shrink renders only visible rows");
    runtime.setSafeAreaInsets(0, 0, 0, 0);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    runtime.wheel(0, 20);
    _ = runtime.frame(0);
    _ = runtime.frame(0);
    const code_wheel_scroll = runtime.debugCodeEditorScrollLine();
    try smokeExpect(code_wheel_scroll > 1.4 and code_wheel_scroll < 1.6, "smoke: code editor wheel scrolls fractionally");
    try smokeExpect(runtime.debugUiRect(code_hidden_key) != null, "smoke: fractional code scroll renders the partially visible row");
    const code_cx: f32 = @as(f32, @floatFromInt(code_area[0] + @divTrunc(code_area[2], 2)));
    const code_start_y: f32 = @as(f32, @floatFromInt(code_area[1] + code_area[3])) - 24.0;
    const code_end_y = code_start_y - 80.0;
    runtime.setPointerEventTime(10.0);
    runtime.pointerMoveId(code_cx, code_start_y, 0);
    _ = runtime.frame(0);
    runtime.setPointerEventTime(10.02);
    runtime.pointerDownTouchId(code_cx, code_start_y, 0);
    runtime.setPointerEventTime(10.04);
    runtime.pointerMoveId(code_cx, code_start_y - 40.0, 0);
    _ = runtime.frame(0);
    runtime.setPointerEventTime(10.06);
    runtime.pointerMoveId(code_cx, code_end_y, 0);
    _ = runtime.frame(0);
    runtime.setPointerEventTime(10.08);
    runtime.pointerUpId(code_cx, code_end_y, 0, 0);
    try smokeExpect(runtime.uiScrollAnimating(), "smoke: code editor touch release starts fling momentum");
    var code_fling_frames: usize = 0;
    while (runtime.uiScrollAnimating() and code_fling_frames < 240) : (code_fling_frames += 1) {
        _ = runtime.frame(1.0 / 60.0);
    }
    try smokeExpect(!runtime.uiScrollAnimating(), "smoke: code editor fling settles");
    try smokeExpect(code_fling_frames > 1 and code_fling_frames < 240, "smoke: code editor fling animates over multiple frames");
    try smokeExpect(runtime.debugCodeEditorScrollLine() > code_wheel_scroll + 1.0, "smoke: code editor fling carries release velocity");
    try smokeExpect(!runtime.needsRedraw(), "smoke: settled code editor stops requesting redraws");
    // Live analysis diagnostics and type-aware completion without saving.
    runtime.debugCodeEditorSetSource("local value = 1");
    _ = runtime.frame(0.05);
    _ = runtime.frame(0.05);
    _ = runtime.frame(0.05);
    try smokeExpect(!runtime.debugCodeEditorCompletionVisible(), "smoke: normal typing does not open completion popup");
    runtime.debugCodeEditorSetSource("local broken = missing_symbol\nloomis.fi");
    _ = runtime.frame(0.05);
    _ = runtime.frame(0.05);
    _ = runtime.frame(0.05);
    try smokeExpect(runtime.debugCodeEditorDiagnosticCount() > 0, "smoke: live analysis reports diagnostics before save");
    try smokeExpect(runtime.debugCodeEditorDiagnosticLine(0) == 0, "smoke: live diagnostic maps to the edited line");
    try smokeExpect(runtime.debugUiRect("code-line-0-code-m0-0") != null, "smoke: live diagnostic renders a red squiggle mark");
    try smokeExpect(runtime.debugCodeEditorCompletionVisible(), "smoke: analysis opens completion popup");
    try smokeExpect(runtime.debugUiRect("code-completion-popup") != null, "smoke: completion popup renders in the code area");
    const completion_count = runtime.debugCodeEditorCompletionCount();
    var completion_has_find = false;
    var completion_index: usize = 0;
    while (completion_index < completion_count) : (completion_index += 1) {
        if (std.mem.eql(u8, runtime.debugCodeEditorCompletionLabel(completion_index), "find")) completion_has_find = true;
    }
    try smokeExpect(completion_count > 0 and completion_has_find, "smoke: completion includes loomis API members");
    runtime.keyDown(key_enter, 0);
    runtime.keyUp(key_enter, 0);
    _ = runtime.frame(0.05);
    try smokeExpect(!runtime.debugCodeEditorCompletionVisible(), "smoke: accepting completion dismisses popup");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugCodeEditorBufferSlice(), "loomis.find()") != null, "smoke: accepting completion inserts the selected member");
    try smokeClickId(runtime, "btn-code-revert");
    _ = runtime.frame(0);
    const code_tap_show_before = runtime.debugTextInputShowRequest();
    const code_tap_x: f32 = @as(f32, @floatFromInt(code_area[0] + @divTrunc(code_area[2], 2)));
    const code_tap_y: f32 = @as(f32, @floatFromInt(code_area[1] + @divTrunc(code_area[3], 2)));
    smokeClick(runtime, code_tap_x, code_tap_y);
    try smokeExpect(runtime.debugTextInputShowRequest() == code_tap_show_before + 1, "smoke: tapping code editor re-requests the soft keyboard");
    runtime.keyDown(key_escape, 0);
    runtime.keyUp(key_escape, 0);
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("code-editor-area") == null, "smoke: code editor closes after scroll test");
    try smokeExpect(runtime.debugUiRect("topbar") != null and runtime.debugUiRect("viewport") != null, "smoke: closing code editor restores the normal editor shell");

    // Agent command surface: script/behavior queries and the Luau code editor lifecycle.
    {
        const agent_allocator = std.heap.page_allocator;
        const listed = try runtime.handleAgentRequest(agent_allocator, "{\"kind\":\"query\",\"name\":\"script.list\"}");
        defer agent_allocator.free(listed);
        try smokeExpect(std.mem.indexOf(u8, listed, "\"scripts\":[") != null and std.mem.indexOf(u8, listed, "\"name\":\"jelly\"") != null, "smoke: agent script_list exposes project scripts");
        const fetched = try runtime.handleAgentRequest(agent_allocator, "{\"kind\":\"query\",\"name\":\"script.get\",\"arguments\":{\"name\":\"pickup\"}}");
        defer agent_allocator.free(fetched);
        try smokeExpect(std.mem.indexOf(u8, fetched, "\"behavior\":\"Pickup\"") != null and std.mem.indexOf(u8, fetched, "loomis.behavior") != null, "smoke: agent script_get returns source and declared behavior");
        const behaviors = try runtime.handleAgentRequest(agent_allocator, "{\"kind\":\"query\",\"name\":\"schema.list_behaviors\"}");
        defer agent_allocator.free(behaviors);
        try smokeExpect(std.mem.indexOf(u8, behaviors, "\"name\":\"Pickup\"") != null and std.mem.indexOf(u8, behaviors, "\"name\":\"amount\"") != null, "smoke: agent schema_list_behaviors exposes script-declared schema");

        const opened = try runtime.handleAgentRequest(agent_allocator, "{\"kind\":\"command\",\"name\":\"code_editor.open\",\"arguments\":{\"name\":\"jelly\"}}");
        defer agent_allocator.free(opened);
        try smokeExpect(std.mem.indexOf(u8, opened, "\"open\":true") != null and std.mem.indexOf(u8, opened, "\"script_name\":\"jelly\"") != null, "smoke: agent code_editor_open opens script");
        const open_revision = try smokeAgentEditorRevision(agent_allocator, opened);
        const edit_request = try std.fmt.allocPrint(
            agent_allocator,
            "{{\"kind\":\"command\",\"name\":\"code_editor.replace_range\",\"arguments\":{{\"start\":0,\"end\":0,\"text\":\"-- agent\\n\",\"expected_buffer_revision\":{d}}}}}",
            .{open_revision},
        );
        defer agent_allocator.free(edit_request);
        const edited = try runtime.handleAgentRequest(agent_allocator, edit_request);
        defer agent_allocator.free(edited);
        try smokeExpect(std.mem.indexOf(u8, edited, "\"dirty\":true") != null and std.mem.startsWith(u8, runtime.debugCodeEditorBufferSlice(), "-- agent\n"), "smoke: agent code_editor_replace_range edits buffer");
        const edit_revision = try smokeAgentEditorRevision(agent_allocator, edited);
        const stale_request = try std.fmt.allocPrint(
            agent_allocator,
            "{{\"kind\":\"command\",\"name\":\"code_editor.revert\",\"arguments\":{{\"expected_buffer_revision\":{d}}}}}",
            .{open_revision},
        );
        defer agent_allocator.free(stale_request);
        const stale = try runtime.handleAgentRequest(agent_allocator, stale_request);
        defer agent_allocator.free(stale);
        try smokeExpect(std.mem.indexOf(u8, stale, "\"code\":\"conflict\"") != null, "smoke: stale code editor buffer revision returns conflict");
        const revert_request = try std.fmt.allocPrint(
            agent_allocator,
            "{{\"kind\":\"command\",\"name\":\"code_editor.revert\",\"arguments\":{{\"expected_buffer_revision\":{d}}}}}",
            .{edit_revision},
        );
        defer agent_allocator.free(revert_request);
        const reverted = try runtime.handleAgentRequest(agent_allocator, revert_request);
        defer agent_allocator.free(reverted);
        try smokeExpect(std.mem.indexOf(u8, reverted, "\"dirty\":false") != null and !std.mem.startsWith(u8, runtime.debugCodeEditorBufferSlice(), "-- agent\n"), "smoke: agent code_editor_revert restores saved source");
        const revert_revision = try smokeAgentEditorRevision(agent_allocator, reverted);
        const close_request = try std.fmt.allocPrint(
            agent_allocator,
            "{{\"kind\":\"command\",\"name\":\"code_editor.close\",\"arguments\":{{\"expected_buffer_revision\":{d}}}}}",
            .{revert_revision},
        );
        defer agent_allocator.free(close_request);
        const closed = try runtime.handleAgentRequest(agent_allocator, close_request);
        defer agent_allocator.free(closed);
        try smokeExpect(std.mem.indexOf(u8, closed, "\"open\":false") != null and runtime.debugUiRect("code-editor-area") == null, "smoke: agent code_editor_close closes editor");
    }

    // Project folder switching: the panel asks the host for a native folder dialog, and the
    // runtime can reopen a saved project folder from disk.
    try smokeClickId(runtime, "tab-file");
    try smokeClickId(runtime, "btn-connect-folder");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Choose a project folder"), "smoke: Open Folder requests native folder picker");
    try smokeExpect(runtime.takeFolderPickRequest(), "smoke: Open Folder request reaches host");
    const project_dir = runtime.project.project_dir orelse return error.SmokeMissingProjectDir;
    try smokeClickId(runtime, "btn-save");
    try smokeExpect(!runtime.debugDirty(), "smoke: save before opening another project clears dirty");
    try smokeExpect(runtime.openProjectDirectory(project_dir), "smoke: open project reloads folder from disk");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugNodeCount() == 8, "smoke: reopened project restores authored scene data");
    try smokeExpect(runtime.debugSceneCount() == 3, "smoke: reopened project restores project scenes");
    try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Opened project from folder"), "smoke: reopened project reports status");
    try smokeExpect(runtime.scripts.collision_mesh_bounds != null and runtime.scripts.collision_mesh_ray != null, "smoke: reopened project keeps script mesh collision providers");

    // Native file-write hooks receive script saves so hosts can mirror saves to a real folder.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-script-write";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: script write temp project opens");
        _ = runtime.frame(0);
        runtime.setDiskIo(io);
        var probe = FileWriteProbe{};
        runtime.setFileWriteHook(&probe, FileWriteProbe.call);
        defer runtime.setFileWriteHook(null, null);
        try smokeClickId(runtime, "tab-scripts");
        try smokeClickId(runtime, "script-row-0");
        try smokeClickId(runtime, "btn-script-code");
        _ = runtime.frame(0);
        _ = runtime.frame(0);
        runtime.debugCodeEditorSetSource("local value = 42\n");
        try smokeClickId(runtime, "btn-code-save");
        _ = runtime.frame(0);
        try smokeExpect(probe.count > 0 and probe.matches("scripts/jelly.luau"), "smoke: script Save notifies file-write hook");
        try smokeClickId(runtime, "btn-code-close");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: script write scenario restores original project");
        _ = runtime.frame(0);
    }

    // 2D authoring end-to-end: work on a temporary project copy so save/reopen exercises disk
    // persistence without modifying apps/editor/project.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-2d";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: 2D temp project copy opens");
        _ = runtime.frame(0);
        runtime.setDiskIo(io);

        try smokeClickId(runtime, "btn-new-scene-2d");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Created 2D scene"), "smoke: New 2D creates a 2D scene");
        try smokeExpect(runtime.debugSceneCount() == 4 and runtime.debugActiveScene() == 3, "smoke: 2D scene added and activated");
        try smokeExpect(runtime.debugNodeCount() == 3, "smoke: 2D scene contains Camera2D and tilemap nodes");

        try smokeClickId(runtime, "tab-tools");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugUiRect("palette-tile-1") != null, "smoke: 2D palette exposes visual atlas thumbnails");
        try smokeExpect(runtime.debugUiRect("mask-image-0") != null and runtime.debugUiRect("mask-tile-0") != null, "smoke: auto-tile mask slots show mask and assigned tile previews");
        try smokeExpect(runtime.debugUiRect("auto-set-preview-0") != null, "smoke: auto-tile set buttons show material thumbnails");
        try smokeExpect(runtime.debugAutoSlot(13) == 3, "smoke: active auto-tile mapping resolves sand mask 13");

        try smokeClickId(runtime, "palette-tile-5");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPaletteTile() == 5, "smoke: palette click selects tile 5");

        try smokeClickId(runtime, "tile-add-plain");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Added plain layer"), "smoke: tile panel adds a plain layer");
        try smokeExpect(runtime.debugActiveTilemapLayerCount() == 4 and runtime.debugActiveTileLayer() == 3 and runtime.debugTileLayerKind(3) == 0, "smoke: plain layer becomes active");

        try smokeClickId(runtime, "tool-brush");
        _ = runtime.frame(0);
        const plain_from = runtime.debugTileScreenPoint(4, 4, false);
        const plain_to = runtime.debugTileScreenPoint(6, 4, false);
        smokeStroke(runtime, plain_from, plain_to);
        try smokeExpect(runtime.debugTileSourceValue(3, 4, 4) == 5 and runtime.debugTileSourceValue(3, 5, 4) == 5 and runtime.debugTileSourceValue(3, 6, 4) == 5, "smoke: plain brush stroke paints tiles");
        try smokeExpect(runtime.debugDirty(), "smoke: tile stroke marks the project dirty");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugTileSourceValue(3, 4, 4) == 0 and runtime.debugTileSourceValue(3, 5, 4) == 0, "smoke: undo reverts plain tile stroke");
        try smokeClickId(runtime, "btn-redo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugTileSourceValue(3, 4, 4) == 5 and runtime.debugTileSourceValue(3, 6, 4) == 5, "smoke: redo reapplies plain tile stroke");

        try smokeClickId(runtime, "tile-add-auto");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugActiveTilemapLayerCount() == 5 and runtime.debugActiveTileLayer() == 4 and runtime.debugTileLayerKind(4) == 1, "smoke: dual-grid layer added and active");
        const sample_a = runtime.debugTileScreenPoint(4, 4, true);
        const sample_b = runtime.debugTileScreenPoint(4, 5, true);
        const sample_c = runtime.debugTileScreenPoint(5, 4, true);
        smokeStroke(runtime, sample_a, sample_b);
        smokeClick(runtime, sample_c[0], sample_c[1]);
        try smokeExpect(runtime.debugTileSourceValue(4, 4, 4) == 1 and runtime.debugTileSourceValue(4, 4, 5) == 1 and runtime.debugTileSourceValue(4, 5, 4) == 1, "smoke: dual-grid brush paints occupancy samples");
        try smokeExpect(runtime.debugTileResolvedValue(4, 4, 4) == 3, "smoke: dual-grid mask 13 resolves to the sand mapping");
        try smokeExpect(runtime.debugTileResolvedValue(3, 4, 4) == 5 and runtime.debugTileCompositedValue(4, 4) == 3, "smoke: auto-tile layer composites above plain layer");

        const hover_sample = runtime.debugTileScreenPoint(6, 5, true);
        runtime.pointerMove(hover_sample[0], hover_sample[1]);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugAutoGhostTile(5, 4) == 39, "smoke: composited auto-tile ghost resolves the next paint mask");
        try smokeClickId(runtime, "tool-eraser");
        _ = runtime.frame(0);
        runtime.pointerMove(hover_sample[0], hover_sample[1]);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugAutoGhostTile(5, 4) == 1, "smoke: eraser ghost previews the mask after clearing a bit");

        try smokeClickId(runtime, "tool-select");
        _ = runtime.frame(0);
        const viewport = runtime.debugUiRect("viewport") orelse return error.SmokeMissingElement;
        const mid_x = @as(f32, @floatFromInt(viewport[0])) + @as(f32, @floatFromInt(viewport[2])) * 0.5;
        const mid_y = @as(f32, @floatFromInt(viewport[1])) + @as(f32, @floatFromInt(viewport[3])) * 0.5;
        const cam_before_pinch = runtime.debugEditorCamera2D();
        runtime.touchPinch(mid_x, mid_y, mid_x + 24, mid_y, 40, 80);
        _ = runtime.frame(0);
        const cam_after_pinch = runtime.debugEditorCamera2D();
        try smokeExpect(cam_after_pinch[2] < cam_before_pinch[2] * 0.65, "smoke: two-finger pinch zooms the 2D editor camera");
        try smokeExpect(runtime.canStartTouchPan(mid_x, mid_y) and runtime.beginTouchPan(mid_x, mid_y), "smoke: one-finger Select touch pan starts");
        runtime.updateTouchPan(mid_x + 30, mid_y + 12);
        runtime.endTouchPan();
        _ = runtime.frame(0);
        const cam_after_pan = runtime.debugEditorCamera2D();
        try smokeExpect(@abs(cam_after_pan[0] - cam_after_pinch[0]) > 0.001 or @abs(cam_after_pan[1] - cam_after_pinch[1]) > 0.001, "smoke: touch drag pans the 2D editor camera");

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Saved scene and tile assets"), "smoke: 2D save writes scene and tile assets to disk");
        try smokeExpect(!runtime.debugDirty(), "smoke: 2D save clears dirty state");
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: saved 2D project reopens from disk");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugSceneCount() == 4, "smoke: reopened project restores added 2D scene");
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "scene-row-3");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugActiveScene() == 3, "smoke: reopened 2D scene can be activated");
        try smokeExpect(runtime.debugActiveTilemapLayerCount() == 5 and runtime.debugTileLayerKind(3) == 0 and runtime.debugTileLayerKind(4) == 1, "smoke: reopened tilemap restores added layers");
        try smokeExpect(runtime.debugTileSourceValue(3, 4, 4) == 5 and runtime.debugTileSourceValue(3, 6, 4) == 5, "smoke: reopened tilemap restores plain paint");
        try smokeExpect(runtime.debugTileSourceValue(4, 4, 4) == 1 and runtime.debugTileSourceValue(4, 4, 5) == 1 and runtime.debugTileSourceValue(4, 5, 4) == 1, "smoke: reopened tilemap restores dual-grid samples");
        try smokeExpect(runtime.debugTileResolvedValue(4, 4, 4) == 3 and runtime.debugTileCompositedValue(4, 4) == 3, "smoke: reopened auto-tile mapping resolves painted cells");
        try smokeExpect(runtime.debugAutoSlot(13) == 3, "smoke: reopened tileset restores auto-tile mask mapping");

        try smokeClickId(runtime, "btn-play-here");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPlaying() and std.mem.startsWith(u8, runtime.debugStatus(), "Play Here:"), "smoke: Play Here starts from the reopened 2D scene");
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPlaying(), "smoke: stopping 2D Play Here discards the fork");

        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: 2D scenario restores the original project");
        _ = runtime.frame(0);
    }

    // Play debugging loop: live inspector, live edits, single-step, hot reload, Apply to Scene,
    // script error attribution, pause-on-error, and stop-without-apply isolation.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-play";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: play debug temp project copy opens");
        _ = runtime.frame(0);
        runtime.setDiskIo(io);

        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, "node-row-7");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Coin"), "smoke: Coin selected for play debugging");
        var play_pickup_entry: i32 = -1;
        {
            var i: i32 = 0;
            while (i < runtime.debugBehaviorEntryCount()) : (i += 1) {
                if (std.mem.eql(u8, runtime.debugBehaviorEntryName(i), "Pickup")) {
                    play_pickup_entry = i;
                    break;
                }
            }
        }
        try smokeExpect(play_pickup_entry >= 0, "smoke: Pickup behavior available for play debugging");
        const play_pickup_schema = runtime.debugBehaviorSchemaIndex(play_pickup_entry);
        var play_play_pickup_choice_buf: [48]u8 = undefined;
        const play_pickup_choice = try std.fmt.bufPrint(&play_play_pickup_choice_buf, "component-choice-{d}", .{play_pickup_schema});
        try smokeClickId(runtime, play_pickup_choice);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugBehaviorEntryAttached(play_pickup_entry), "smoke: Pickup attached to Coin for play debugging");
        var play_pickup_amount_buf: [48]u8 = undefined;
        const play_pickup_amount_id = try std.fmt.bufPrint(&play_pickup_amount_buf, "cf-{d}-0", .{play_pickup_schema});
        const original_pickup_source = try allocator.dupe(u8, runtime.scripts.scriptSource("pickup") orelse return error.SmokeMissingElement);
        defer allocator.free(original_pickup_source);

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-play-here");
        _ = runtime.frame(0.1);
        _ = runtime.frame(0.1);
        try smokeExpect(runtime.debugPlaying(), "smoke: Play Here starts for play debugging");
        try smokeExpect(std.mem.eql(u8, runtime.debugPlaySelectedName(), "Coin") and !runtime.debugPlaySelectedRuntimeOnly(), "smoke: Play Here maps authored selection to runtime entity");
        try smokeClickId(runtime, "tab-inspector");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugUiRect("play-inspector-heading") != null and runtime.debugUiRect(play_pickup_amount_id) != null, "smoke: play inspector shows live entity fields");
        try smokeExpect(@abs(runtime.debugPlayEntityY("Coin") - 1.5) < 0.3, "smoke: behavior runs in play fork with default parameters");
        const play_viewport = runtime.debugUiRect("viewport") orelse return error.SmokeMissingElement;
        const play_pick_x: f32 = @as(f32, @floatFromInt(play_viewport[0])) + @as(f32, @floatFromInt(play_viewport[2])) * 0.5;
        const play_pick_y: f32 = @as(f32, @floatFromInt(play_viewport[1])) + @as(f32, @floatFromInt(play_viewport[3])) * 0.44;
        smokeClick(runtime, play_pick_x, play_pick_y);
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugPlaySelectedName(), "Crate"), "smoke: viewport click selects a runtime entity while playing");
        try smokeClickId(runtime, "node-row-7");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugPlaySelectedName(), "Coin"), "smoke: scene tree selection maps to play entity");

        try smokeClickId(runtime, "btn-play-pause");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPlayPaused(), "smoke: play paused for live inspection");
        try smokeClickId(runtime, play_pickup_amount_id);
        smokeSelectAllAndType(runtime, "4");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugPlayBehaviorParamNumber("Coin", "Pickup", "amount") - 4.0) < 1e-6, "smoke: live play edit updates running behavior binding");
        try smokeExpect(runtime.debugPlayPendingEdits() == 1 and runtime.debugUiRect("play-edit-0") != null, "smoke: live edit recorded as apply candidate");

        try smokeClickId(runtime, "btn-play-step");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPlayPaused() and @abs(runtime.debugPlayEntityY("Coin") - 4.5) < 0.3, "smoke: single step advances scripts using live values");

        const hot_pickup_source =
            \\local base_y = nil
            \\return loomis.behavior {
            \\  name = "Pickup",
            \\  params = {
            \\    amount = { type = "number", default = 1, min = 0, step = 1, label = "Amount" },
            \\    sound = { type = "sound", default = "blip", label = "Sound" },
            \\  },
            \\  on_start = function(self)
            \\    local _, y = loomis.get_position3d(self.entity)
            \\    base_y = y or 0
            \\  end,
            \\  update = function(self, _dt)
            \\    if base_y == nil then
            \\      local _, y = loomis.get_position3d(self.entity)
            \\      base_y = y or 0
            \\    end
            \\    local x, _, z = loomis.get_position3d(self.entity)
            \\    if x == nil then return end
            \\    loomis.set_position3d(self.entity, x, base_y + tonumber(self.params.amount) * 2, z)
            \\  end,
            \\}
        ;
        try smokeExpect(runtime.reloadScriptSource("pickup", hot_pickup_source), "smoke: hot reload while paused succeeds");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-play-step");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugPlayEntityY("Coin") - 12.5) < 0.3, "smoke: hot reloaded behavior applies on next step without restart");
        try smokeExpect(std.mem.eql(u8, runtime.debugPlaySelectedName(), "Coin") and runtime.debugPlayPendingEdits() == 1, "smoke: hot reload preserves play selection and live edits");
        try smokeExpect(runtime.reloadScriptSource("pickup", original_pickup_source), "smoke: original Pickup script restored after hot reload test");

        try smokeClickId(runtime, "play-edit-0");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-apply-play-edits");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPlayPendingEdits() == 1 and @abs(runtime.debugAuthoredBehaviorParamNumber("Coin", "Pickup", "amount") - 1.0) < 1e-6, "smoke: unselected play edits are not applied");
        try smokeClickId(runtime, "play-edit-0");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-apply-play-edits");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPlayPendingEdits() == 0 and runtime.debugDirty(), "smoke: Apply to Scene clears play edits and dirties the scene");
        try smokeExpect(@abs(runtime.debugAuthoredBehaviorParamNumber("Coin", "Pickup", "amount") - 4.0) < 1e-6, "smoke: Apply to Scene copies the chosen live value");

        try smokeClickId(runtime, play_pickup_amount_id);
        smokeSelectAllAndType(runtime, "6");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPlayPendingEdits() == 1, "smoke: second live edit recorded");
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPlaying() and runtime.debugPlayPendingEdits() == 0, "smoke: stopping play discards the fork and pending live edits");
        try smokeExpect(@abs(runtime.debugAuthoredBehaviorParamNumber("Coin", "Pickup", "amount") - 4.0) < 1e-6, "smoke: stop without apply leaves authored scene unchanged");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugAuthoredBehaviorParamNumber("Coin", "Pickup", "amount") - 1.0) < 1e-6, "smoke: Apply to Scene is one undoable authored edit");

        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0.1);
        _ = runtime.frame(0.1);
        try smokeExpect(runtime.debugPlaying(), "smoke: play restarts for script error test");
        try smokeClickId(runtime, "play-pause-on-error");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPauseOnScriptError(), "smoke: Pause on script error enabled");
        const broken_pickup_source =
            \\return loomis.behavior {
            \\  name = "Pickup",
            \\  params = {
            \\    amount = { type = "number", default = 1, min = 0, step = 1, label = "Amount" },
            \\    sound = { type = "sound", default = "blip", label = "Sound" },
            \\  },
            \\  update = function(self, _dt)
            \\    error("smoke boom")
            \\  end,
            \\}
        ;
        try smokeExpect(runtime.reloadScriptSource("pickup", broken_pickup_source), "smoke: script with runtime error reloads");
        _ = runtime.frame(0.1);
        try smokeExpect(runtime.debugPlaying() and runtime.debugPlayPaused(), "smoke: Pause on script error pauses the world");
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Paused on script error") and std.mem.indexOf(u8, runtime.debugStatus(), "Coin") != null and std.mem.indexOf(u8, runtime.debugStatus(), "pickup") != null, "smoke: script error identifies node and script");
        var error_log_index: i32 = -1;
        {
            var i: i32 = 0;
            while (i < runtime.debugPlayLogCount()) : (i += 1) {
                if (runtime.debugPlayLogIsError(i)) error_log_index = i;
            }
        }
        try smokeExpect(error_log_index >= 0, "smoke: script error recorded in node log");
        try smokeExpect(std.mem.eql(u8, runtime.debugPlayLogScript(error_log_index), "pickup") and std.mem.eql(u8, runtime.debugPlayLogNodeName(error_log_index), "Coin") and std.mem.indexOf(u8, runtime.debugPlayLogMessage(error_log_index), "smoke boom") != null, "smoke: error log carries script, node, and message");
        try smokeExpect(!std.math.isNan(runtime.debugPlayEntityY("Coin")) and std.mem.eql(u8, runtime.debugPlaySelectedName(), "Coin"), "smoke: paused-on-error world remains inspectable");

        runtime.setExternalEditor("/bin/true {path}");
        var error_log_buf: [48]u8 = undefined;
        const error_log_id = try std.fmt.bufPrint(&error_log_buf, "play-log-{d}", .{error_log_index});
        try smokeClickId(runtime, error_log_id);
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Opened scripts/pickup.luau with /bin/true"), "smoke: clicking error log opens owning script in IDE");

        try smokeExpect(runtime.reloadScriptSource("pickup", original_pickup_source), "smoke: original Pickup restored after error test");
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPlaying(), "smoke: error play session stopped after inspection");

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: play debug scenario restores original project");
        _ = runtime.frame(0);
    }

    // Multi-selection editing slice: modifier/touch selection, shared/mixed inspector,
    // multi-node field and transform edits, pivot, align/distribute, and box selection.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-multi";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: multi-select temp project copy opens");
        _ = runtime.frame(0);
        runtime.setDiskIo(io);

        try smokeClickId(runtime, "node-row-3");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Crate") and runtime.debugSelectedCount() == 1, "smoke: single node selected before multi-select");
        try smokeClickIdWithModifiers(runtime, "node-row-4", loomis.ui.input.modifier_shift);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugSelectedCount() == 2 and runtime.debugNodeSelected(3) and runtime.debugNodeSelected(4), "smoke: shift-click tree row adds to selection");
        try smokeExpect(runtime.debugUiRect("multi-inspector-heading") != null, "smoke: multi-selection inspector shown");
        try smokeExpect(runtime.debugInspectorMixedTransform(0), "smoke: multi inspector reports mixed transform values");
        try smokeClickIdWithModifiers(runtime, "node-row-4", loomis.ui.input.modifier_ctrl);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugSelectedCount() == 1 and std.mem.eql(u8, runtime.debugSelectedName(), "Crate"), "smoke: ctrl-click tree row toggles selection off");

        try smokeClickId(runtime, "btn-multi-select");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugMultiSelect(), "smoke: touch Multi mode enabled");
        try smokeClickId(runtime, "node-row-4");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugSelectedCount() == 2, "smoke: Multi mode click toggles another tree row on");
        try smokeClickId(runtime, "btn-multi-select");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugMultiSelect(), "smoke: touch Multi mode disabled");

        try smokeClickId(runtime, "tab-inspector");
        _ = runtime.frame(0);
        const mesh_schema = runtime.debugComponentSchemaIndex("render.MeshInstance3D");
        try smokeExpect(mesh_schema >= 0, "smoke: MeshInstance3D schema available for multi edit");
        try smokeExpect(runtime.debugInspectorFieldMixed(mesh_schema, 1), "smoke: multi inspector marks differing shared fields mixed");
        const old_crate_mask = runtime.debugNodeFieldNumber(3, "render.MeshInstance3D", "layer_mask");
        const old_jelly_mask = runtime.debugNodeFieldNumber(4, "render.MeshInstance3D", "layer_mask");
        var mesh_field_buffer: [48]u8 = undefined;
        const mesh_field_id = try std.fmt.bufPrint(&mesh_field_buffer, "cf-{d}-2", .{mesh_schema});
        try smokeClickId(runtime, mesh_field_id);
        smokeSelectAllAndType(runtime, "4");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeFieldNumber(3, "render.MeshInstance3D", "layer_mask") == 4 and runtime.debugNodeFieldNumber(4, "render.MeshInstance3D", "layer_mask") == 4, "smoke: multi field edit applies to all eligible nodes");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeFieldNumber(3, "render.MeshInstance3D", "layer_mask") == old_crate_mask and runtime.debugNodeFieldNumber(4, "render.MeshInstance3D", "layer_mask") == old_jelly_mask, "smoke: multi field edit undo restores all nodes in one step");
        try smokeClickId(runtime, "btn-redo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeFieldNumber(3, "render.MeshInstance3D", "layer_mask") == 4 and runtime.debugNodeFieldNumber(4, "render.MeshInstance3D", "layer_mask") == 4, "smoke: multi field edit redo reapplies all nodes");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);

        const crate_before_field = runtime.debugNodePosition(3);
        const jelly_before_field = runtime.debugNodePosition(4);
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "3.0");
        _ = runtime.frame(0);
        const crate_after_field = runtime.debugNodePosition(3);
        const jelly_after_field = runtime.debugNodePosition(4);
        try smokeExpect(@abs(crate_after_field[0] - 3.0) < 0.001, "smoke: multi transform field sets primary value");
        try smokeExpect(@abs((jelly_after_field[0] - jelly_before_field[0]) - (3.0 - crate_before_field[0])) < 0.01, "smoke: multi transform field applies delta to all selected nodes");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        const crate_restored_field = runtime.debugNodePosition(3);
        const jelly_restored_field = runtime.debugNodePosition(4);
        try smokeExpect(@abs(crate_restored_field[0] - crate_before_field[0]) < 0.001 and @abs(jelly_restored_field[0] - jelly_before_field[0]) < 0.001, "smoke: multi transform field undo restores all nodes in one step");

        const crate_before_gizmo = runtime.debugNodePosition(3);
        const jelly_before_gizmo = runtime.debugNodePosition(4);
        smokeDragGizmo(runtime, 0, 40.0, false) catch |err| return err;
        _ = runtime.frame(0);
        const crate_after_gizmo = runtime.debugNodePosition(3);
        const jelly_after_gizmo = runtime.debugNodePosition(4);
        const crate_delta = crate_after_gizmo[0] - crate_before_gizmo[0];
        try smokeExpect(@abs(crate_delta) > 0.01, "smoke: multi-selection gizmo move changes primary node");
        try smokeExpect(@abs((jelly_after_gizmo[0] - jelly_before_gizmo[0]) - crate_delta) < 0.01, "smoke: multi-selection gizmo move shifts all selected nodes");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        const crate_restored_gizmo = runtime.debugNodePosition(3);
        try smokeExpect(@abs(crate_restored_gizmo[0] - crate_before_gizmo[0]) < 0.001, "smoke: multi-selection gizmo move is one undo step");

        const arm_before_pivot = runtime.debugGizmoArm(0) orelse return error.SmokeMissingGizmo;
        try smokeClickId(runtime, "btn-pivot-center");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPivotCenter(), "smoke: transform pivot toggled to selection center");
        const arm_after_pivot = runtime.debugGizmoArm(0) orelse return error.SmokeMissingGizmo;
        try smokeExpect(@abs(arm_after_pivot[0] - arm_before_pivot[0]) + @abs(arm_after_pivot[1] - arm_before_pivot[1]) > 1.0, "smoke: selection-center pivot moves gizmo origin");
        try smokeClickId(runtime, "btn-pivot-center");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPivotCenter(), "smoke: transform pivot toggled back to primary");

        try smokeClickId(runtime, "node-row-3");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-multi-select");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "node-row-4");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "node-row-7");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-multi-select");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugSelectedCount() == 3 and runtime.debugNodeSelected(3) and runtime.debugNodeSelected(4) and runtime.debugNodeSelected(7), "smoke: three nodes selected for align and distribute");

        const align_before_3 = runtime.debugNodePosition(3);
        const align_before_4 = runtime.debugNodePosition(4);
        const align_before_7 = runtime.debugNodePosition(7);
        try smokeClickId(runtime, "align-x-center");
        _ = runtime.frame(0);
        const align_after_3 = runtime.debugNodePosition(3);
        const align_after_4 = runtime.debugNodePosition(4);
        const align_after_7 = runtime.debugNodePosition(7);
        try smokeExpect(@abs(align_after_3[0] - align_after_4[0]) < 0.001 and @abs(align_after_4[0] - align_after_7[0]) < 0.001, "smoke: align center X aligns selected nodes");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        const align_restored_3 = runtime.debugNodePosition(3);
        const align_restored_4 = runtime.debugNodePosition(4);
        const align_restored_7 = runtime.debugNodePosition(7);
        try smokeExpect(@abs(align_restored_3[0] - align_before_3[0]) < 0.001 and @abs(align_restored_4[0] - align_before_4[0]) < 0.001 and @abs(align_restored_7[0] - align_before_7[0]) < 0.001, "smoke: align undo restores all selected nodes in one step");

        try smokeClickId(runtime, "dist-x");
        _ = runtime.frame(0);
        const dist_positions = [_]f32{
            runtime.debugNodePosition(3)[0],
            runtime.debugNodePosition(4)[0],
            runtime.debugNodePosition(7)[0],
        };
        var sorted_dist = dist_positions;
        var sort_i: usize = 1;
        while (sort_i < sorted_dist.len) : (sort_i += 1) {
            const value_to_sort = sorted_dist[sort_i];
            var insert_at = sort_i;
            while (insert_at > 0 and sorted_dist[insert_at - 1] > value_to_sort) : (insert_at -= 1) {
                sorted_dist[insert_at] = sorted_dist[insert_at - 1];
            }
            sorted_dist[insert_at] = value_to_sort;
        }
        try smokeExpect(@abs((sorted_dist[1] - sorted_dist[0]) - (sorted_dist[2] - sorted_dist[1])) < 0.01, "smoke: distribute X spaces selected nodes evenly");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugNodePosition(3)[0] - align_before_3[0]) < 0.001 and @abs(runtime.debugNodePosition(4)[0] - align_before_4[0]) < 0.001 and @abs(runtime.debugNodePosition(7)[0] - align_before_7[0]) < 0.001, "smoke: distribute undo restores all selected nodes");

        const box_viewport = runtime.debugUiRect("viewport") orelse return error.SmokeMissingElement;
        const box_point_3 = runtime.debugNodeScreenPoint(3) orelse return error.SmokeMissingElement;
        const box_point_4 = runtime.debugNodeScreenPoint(4) orelse return error.SmokeMissingElement;
        const box_start_x = @as(f32, @floatFromInt(box_viewport[0])) + 8.0;
        const box_start_y = @as(f32, @floatFromInt(box_viewport[1])) + 8.0;
        const box_end_x = @min(@as(f32, @floatFromInt(box_viewport[0] + box_viewport[2])) - 8.0, @max(box_point_3[0], box_point_4[0]) + 16.0);
        const box_end_y = @min(@as(f32, @floatFromInt(box_viewport[1] + box_viewport[3])) - 8.0, @max(box_point_3[1], box_point_4[1]) + 16.0);
        smokeDragScreen(runtime, box_start_x, box_start_y, box_end_x, box_end_y);
        try smokeExpect(runtime.debugNodeSelected(3) and runtime.debugNodeSelected(4), "smoke: viewport box selection selects nodes inside rectangle");
        try smokeExpect(runtime.debugUiRect("multi-inspector-heading") != null, "smoke: box selection opens multi inspector");

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: multi-select scenario restores original project");
        _ = runtime.frame(0);
    }

    // Phase 3.3: tree filtering, visibility/edit-lock, clipboard/cut/paste across scenes,
    // multi-duplicate, drag reparent/reorder, and touch reorder/outdent controls.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-tree";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: tree workflow temp project copy opens");
        _ = runtime.frame(0);
        runtime.setDiskIo(io);

        try smokeExpect(runtime.debugSceneRowCount() == 8, "smoke: scene tree starts unfiltered");
        try smokeClickId(runtime, "scene-filter");
        smokeSelectAllAndType(runtime, "Coin");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugSceneRowCount() == 2 and runtime.debugUiRect("node-row-0") != null, "smoke: tree filter keeps matching nodes and ancestors");
        try smokeClickId(runtime, "btn-clear-scene-filter");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugSceneRowCount() == 8, "smoke: clearing tree filter restores hierarchy");

        try smokeClickId(runtime, "node-row-3");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Crate"), "smoke: Crate selected for lock test");
        const crate_x_before_lock = runtime.debugNodePosition(3)[0];
        try smokeClickId(runtime, "btn-node-lock");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeLocked(3) and std.mem.startsWith(u8, runtime.debugStatus(), "Locked Crate"), "smoke: edit lock toggled on");
        try smokeExpect(runtime.debugGizmoArm(0) == null, "smoke: locked node hides viewport gizmo");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "5.0");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugStatus(), "Node is locked") and @abs(runtime.debugNodePosition(3)[0] - crate_x_before_lock) < 0.001, "smoke: locked node refuses transform field edits");
        try smokeClickId(runtime, "btn-node-visible");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugNodeVisible(3) and runtime.debugNodeLocked(3), "smoke: visibility toggles independently of edit lock");
        try smokeClickId(runtime, "btn-node-visible");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeVisible(3), "smoke: hidden node shown again");
        try smokeClickId(runtime, "btn-node-lock");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugNodeLocked(3), "smoke: edit lock toggled off");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "5.0");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugNodePosition(3)[0] - 5.0) < 0.001, "smoke: unlocked node accepts transform edits");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);

        const jelly_index = runtime.debugNodeIndexByName("Jelly Cube");
        try smokeExpect(jelly_index >= 0 and std.mem.eql(u8, runtime.debugNodeParentName(jelly_index), "Scene"), "smoke: Jelly Cube starts under scene root");
        const drag_handle = runtime.debugUiRect("node-row-4-handle") orelse return error.SmokeMissingElement;
        const target_row = runtime.debugUiRect("node-row-3") orelse return error.SmokeMissingElement;
        const drag_from_x = @as(f32, @floatFromInt(drag_handle[0] + @divTrunc(drag_handle[2], 2)));
        const drag_from_y = @as(f32, @floatFromInt(drag_handle[1] + @divTrunc(drag_handle[3], 2)));
        const drag_to_x = @as(f32, @floatFromInt(target_row[0] + @divTrunc(target_row[2], 2)));
        const drag_to_y = @as(f32, @floatFromInt(target_row[1] + @divTrunc(target_row[3], 2)));
        smokeDragScreen(runtime, drag_from_x, drag_from_y, drag_to_x, drag_to_y);
        const dropped_jelly_index = runtime.debugNodeIndexByName("Jelly Cube");
        try smokeExpect(dropped_jelly_index >= 0 and std.mem.eql(u8, runtime.debugNodeParentName(dropped_jelly_index), "Crate"), "smoke: dragging tree handle reparents node inside target");
        try smokeClickId(runtime, "btn-node-outdent");
        _ = runtime.frame(0);
        const outdented_jelly_index = runtime.debugNodeIndexByName("Jelly Cube");
        try smokeExpect(outdented_jelly_index >= 0 and std.mem.eql(u8, runtime.debugNodeParentName(outdented_jelly_index), "Scene"), "smoke: Out button outdents selected node");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        const undo_outdent_index = runtime.debugNodeIndexByName("Jelly Cube");
        try smokeExpect(std.mem.eql(u8, runtime.debugNodeParentName(undo_outdent_index), "Crate"), "smoke: undo restores outdented parent");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeIndexByName("Jelly Cube") == jelly_index and std.mem.eql(u8, runtime.debugNodeParentName(jelly_index), "Scene"), "smoke: undo restores dragged node order and parent");

        try smokeClickId(runtime, "node-row-4");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-node-up");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeIndexByName("Jelly Cube") == jelly_index - 1, "smoke: touch Up button reorders sibling");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeIndexByName("Jelly Cube") == jelly_index, "smoke: undo restores sibling order");

        try smokeClickId(runtime, "node-row-7");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Coin"), "smoke: Coin selected for cut");
        try smokeClickId(runtime, "btn-node-cut");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == 7 and std.mem.startsWith(u8, runtime.debugStatus(), "Cut 1 node"), "smoke: Cut copies and removes selected subtree");
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "scene-row-1");
        _ = runtime.frame(0);
        const second_scene_nodes = runtime.debugNodeCount();
        try smokeExpect(runtime.debugActiveScene() == 1, "smoke: switched to second scene for cross-scene paste");
        try smokeClickId(runtime, "node-row-0");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-node-paste");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == second_scene_nodes + 1 and std.mem.eql(u8, runtime.debugSelectedName(), "Coin"), "smoke: Paste inserts clipboard subtree into another scene");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == second_scene_nodes, "smoke: paste is one undoable edit");
        try smokeClickId(runtime, "btn-redo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == second_scene_nodes + 1, "smoke: paste redo restores inserted subtree");

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "scene-row-0");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "node-row-3");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-multi-select");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "node-row-4");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-multi-select");
        _ = runtime.frame(0);
        const before_multi_dup = runtime.debugNodeCount();
        try smokeClickId(runtime, "btn-duplicate-node");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == before_multi_dup + 2 and runtime.debugSelectedCount() == 2, "smoke: multi-selection duplicate clones each selected root");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == before_multi_dup, "smoke: multi-selection duplicate is one undoable edit");

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save-all");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: tree workflow scenario restores original project");
        _ = runtime.frame(0);
    }

    // Phase 3.4: snapping/grid, command palette/shortcut reference, touch access, and recovery copies.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-phase34-ui";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: snap and palette temp project opens");
        _ = runtime.frame(0);

        try smokeExpect(runtime.debugSnapEnabled() and runtime.debugGridVisible(), "smoke: snapping and grid start enabled");
        try smokeExpect(@abs(runtime.debugSnapIncrement(0) - 0.5) < 0.001 and @abs(runtime.debugSnapIncrement(1) - 15.0) < 0.001 and @abs(runtime.debugSnapIncrement(2) - 0.1) < 0.001, "smoke: default snap increments exposed");
        try smokeClickId(runtime, "node-row-3");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "1.2");
        try smokeExpect(@abs(runtime.debugSelectedX() - 1.0) < 0.001, "smoke: transform field commit snaps move position");
        try smokeClickId(runtime, "inp-yaw");
        smokeSelectAllAndType(runtime, "22");
        try smokeExpect(@abs(runtime.debugSelectedYaw() - 15.0) < 0.001, "smoke: transform field commit snaps rotation");
        try smokeClickId(runtime, "inp-sx");
        smokeSelectAllAndType(runtime, "1.23");
        try smokeExpect(@abs(runtime.debugSelectedScaleX() - 1.2) < 0.001, "smoke: transform field commit snaps scale");

        try smokeClickId(runtime, "tab-tools");
        try smokeClickId(runtime, "btn-snap-toggle");
        try smokeExpect(!runtime.debugSnapEnabled(), "smoke: snap toggle disables snapping");
        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "1.33");
        try smokeExpect(@abs(runtime.debugSelectedX() - 1.33) < 0.001, "smoke: disabled snapping accepts unsnapped field value");
        try smokeClickId(runtime, "btn-undo");
        try smokeClickId(runtime, "tab-tools");
        try smokeClickId(runtime, "snap-move");
        smokeSelectAllAndType(runtime, "0.25");
        try smokeExpect(@abs(runtime.debugSnapIncrement(0) - 0.25) < 0.001, "smoke: move snap increment edits");
        try smokeClickId(runtime, "btn-snap-toggle");
        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "1.3");
        try smokeExpect(@abs(runtime.debugSelectedX() - 1.25) < 0.001, "smoke: edited snap increment applies to transform field");

        try smokeClickId(runtime, "tab-tools");
        try smokeClickId(runtime, "btn-grid-toggle");
        try smokeExpect(!runtime.debugGridVisible(), "smoke: grid toggle hides grid");
        try smokeClickId(runtime, "btn-grid-toggle");
        try smokeExpect(runtime.debugGridVisible(), "smoke: grid toggle shows grid");

        runtime.keyDown(32 + 15, 1); // Ctrl/Cmd+P
        runtime.keyUp(32 + 15, 1);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugCommandPaletteOpen() and runtime.debugUiRect("palette-query") != null, "smoke: primary shortcut opens command palette");
        try smokeExpect(runtime.debugTextInputActive(), "smoke: palette search receives keyboard focus");
        runtime.textInputUtf8("Duplicate");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPaletteResultCount() == 1, "smoke: palette search filters commands");
        const nodes_before_palette_duplicate = runtime.debugNodeCount();
        try smokeClickId(runtime, "palette-command-0");
        try smokeExpect(!runtime.debugCommandPaletteOpen(), "smoke: running palette command closes palette");
        try smokeExpect(runtime.debugNodeCount() == nodes_before_palette_duplicate + 1, "smoke: palette command runs through editor command path");
        runtime.keyDown(32 + 25, 1); // Ctrl/Cmd+Z
        runtime.keyUp(32 + 25, 1);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == nodes_before_palette_duplicate, "smoke: primary shortcut undo restores palette edit");

        try smokeClickId(runtime, "node-row-3");
        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, "inp-name");
        try smokeExpect(runtime.debugTextInputActive(), "smoke: text field focused before shortcut guard test");
        runtime.keyDown(32 + 15, 1);
        runtime.keyUp(32 + 15, 1);
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugCommandPaletteOpen(), "smoke: text entry focus blocks command palette shortcut");
        try smokeClickId(runtime, "tab-tools");
        try smokeExpect(!runtime.debugTextInputActive(), "smoke: blurring field clears text input focus");

        try smokeClickId(runtime, "node-row-3");
        try smokeClickId(runtime, "tab-tools");
        try smokeClickId(runtime, "gizmo-move-btn");
        const before_snap_drag = runtime.debugSelectedX();
        try smokeDragGizmo(runtime, 0, 26.0, false);
        const after_snap_drag = runtime.debugSelectedX();
        try smokeExpect(@abs(after_snap_drag - before_snap_drag) > 0.001, "smoke: snapped gizmo move changes position");
        try smokeExpect(@abs(after_snap_drag / 0.25 - @round(after_snap_drag / 0.25)) < 0.001, "smoke: gizmo move snap lands on increment");
        try smokeClickId(runtime, "btn-undo");
        const before_bypass_drag = runtime.debugSelectedX();
        try smokeDragGizmoWithModifiers(runtime, 0, 26.0, false, 4);
        const after_bypass_drag = runtime.debugSelectedX();
        try smokeExpect(@abs(after_bypass_drag - before_bypass_drag) > 0.001, "smoke: Alt-drag still moves selected node");
        const snapped_bypass = @round(after_bypass_drag / 0.25) * 0.25;
        try smokeExpect(@abs(after_bypass_drag - snapped_bypass) > 0.002, "smoke: held Alt bypasses gizmo snapping");
        try smokeClickId(runtime, "btn-undo");

        try smokeClickId(runtime, "btn-shortcuts-open");
        try smokeExpect(runtime.debugShortcutsOpen() and runtime.debugUiRect("shortcuts-panel") != null, "smoke: shortcut reference opens from Tools panel");
        runtime.keyDown(key_escape, 0);
        runtime.keyUp(key_escape, 0);
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugShortcutsOpen(), "smoke: Escape closes shortcut reference");
        try smokeClickId(runtime, "btn-command-palette");
        try smokeExpect(runtime.debugCommandPaletteOpen() and runtime.debugUiRect("palette-panel") != null, "smoke: topbar command button opens palette");
        runtime.textInputUtf8("Toggle Grid");
        _ = runtime.frame(0);
        runtime.keyDown(key_enter, 0);
        runtime.keyUp(key_enter, 0);
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugCommandPaletteOpen() and !runtime.debugGridVisible(), "smoke: Enter runs first filtered palette command");
        try smokeClickId(runtime, "btn-grid-toggle");
        try smokeExpect(runtime.debugGridVisible(), "smoke: grid restored after keyboard palette command");
        try smokeClickId(runtime, "btn-command-palette");
        try smokeExpect(runtime.debugCommandPaletteOpen(), "smoke: palette reopened for Escape test");
        runtime.keyDown(key_escape, 0);
        runtime.keyUp(key_escape, 0);
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugCommandPaletteOpen(), "smoke: Escape closes command palette");

        runtime.resize(390, 780);
        _ = runtime.frame(0);
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-menu");
        try smokeClickId(runtime, "m-tab-tools");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugUiRect("btn-snap-toggle") != null, "smoke: touch Tools panel exposes snap toggle");
        try smokeClickId(runtime, "btn-snap-toggle");
        try smokeExpect(!runtime.debugSnapEnabled(), "smoke: touch snap toggle works without hover");
        try smokeClickId(runtime, "btn-snap-toggle");
        try smokeClickId(runtime, "m-tab-file");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugUiRect("btn-recovery-save") != null, "smoke: touch File panel exposes recovery actions");
        runtime.resize(1280, 800);
        _ = runtime.frame(0);
        _ = runtime.frame(0);

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save-all");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: snap and palette scenario restores original project");
        _ = runtime.frame(0);
    }

    // Autosave recovery copies: disk copy, reload, restore, save clearing, periodic update, discard.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-recovery";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        runtime.setDiskIo(io);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: recovery temp project opens");
        _ = runtime.frame(0);

        const main_scene_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "scenes/main.scene" });
        defer allocator.free(main_scene_path);
        const recovery_path = try std.fs.path.join(allocator, &.{ temp_project_dir, ".loomis/recovery/scenes/main.scene" });
        defer allocator.free(recovery_path);
        const saved_scene_before = try std.Io.Dir.cwd().readFileAlloc(io, main_scene_path, allocator, .limited(32 * 1024 * 1024));
        defer allocator.free(saved_scene_before);
        try smokeExpect(!runtime.debugRecoveryAvailable(), "smoke: fresh project has no recovery copy");

        try smokeClickId(runtime, "node-row-3");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "2.5");
        try smokeExpect(runtime.debugDirty(), "smoke: edit before autosave is dirty");
        try smokeExpect(runtime.debugRecoveryAvailable() and runtime.debugRecoveryDiffers(), "smoke: dirty edit writes autosave recovery copy");
        const saved_scene_after_autosave = try std.Io.Dir.cwd().readFileAlloc(io, main_scene_path, allocator, .limited(32 * 1024 * 1024));
        defer allocator.free(saved_scene_after_autosave);
        try smokeExpect(std.mem.eql(u8, saved_scene_before, saved_scene_after_autosave), "smoke: autosave does not change saved scene file");
        const recovery_first = try std.Io.Dir.cwd().readFileAlloc(io, recovery_path, allocator, .limited(32 * 1024 * 1024));
        defer allocator.free(recovery_first);
        try smokeExpect(recovery_first.len > 0 and !std.mem.eql(u8, recovery_first, saved_scene_before), "smoke: recovery file stores separate copy");
        try smokeExpect(runtime.debugCanUndo(), "smoke: autosave does not clear undo history");
        try smokeClickId(runtime, "btn-undo");
        try smokeExpect(@abs(runtime.debugSelectedX()) < 0.001, "smoke: undo still works after autosave");
        try smokeClickId(runtime, "btn-redo");
        try smokeExpect(@abs(runtime.debugSelectedX() - 2.5) < 0.001, "smoke: redo still works after autosave");

        var files = try runtime_mod.readProjectFiles(allocator, io, temp_project_dir);
        defer files.deinit();
        try runtime.openProject(temp_project_dir, files.manifest_bytes, files.scenes, files.scripts, files.textures, files.models, files.meshes, files.tiles, files.levels, files.prefabs, files.data_files, &.{});
        runtime.setDiskIo(io);
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugDirty() and runtime.debugRecoveryAvailable() and runtime.debugRecoveryDiffers(), "smoke: reload detects recovery copy differing from saved scene");
        const crate_saved_index = runtime.debugNodeIndexByName("Crate");
        try smokeExpect(crate_saved_index >= 0 and @abs(runtime.debugNodePosition(crate_saved_index)[0]) < 0.001, "smoke: reload before restore keeps saved scene values");
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-recovery-restore");
        try smokeExpect(runtime.debugDirty() and !runtime.debugCanUndo(), "smoke: recovery restore is a normal dirty document load");
        try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Restored recovery") != null and std.mem.indexOf(u8, runtime.debugStatus(), "differs") != null, "smoke: restore reports recovery differs from saved file");
        const crate_restored_index = runtime.debugNodeIndexByName("Crate");
        try smokeExpect(crate_restored_index >= 0 and @abs(runtime.debugNodePosition(crate_restored_index)[0] - 2.5) < 0.001, "smoke: recovery restore loads snapshot content");

        try smokeClickId(runtime, "btn-save");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugDirty() and !runtime.debugRecoveryAvailable(), "smoke: explicit save clears recovery copy");
        const recovery_after_save = try std.Io.Dir.cwd().readFileAlloc(io, recovery_path, allocator, .limited(32 * 1024 * 1024));
        defer allocator.free(recovery_after_save);
        try smokeExpect(recovery_after_save.len == 0, "smoke: saved recovery file is cleared from disk");

        try smokeClickId(runtime, "node-row-3");
        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "1.5");
        try smokeExpect(runtime.debugRecoveryAvailable(), "smoke: first dirty edit after save creates recovery copy again");
        const recovery_first_after_edit = try std.Io.Dir.cwd().readFileAlloc(io, recovery_path, allocator, .limited(32 * 1024 * 1024));
        defer allocator.free(recovery_first_after_edit);
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "2.25");
        var autosave_frames: usize = 0;
        while (autosave_frames < 45) : (autosave_frames += 1) _ = runtime.frame(0.05);
        const recovery_updated = try std.Io.Dir.cwd().readFileAlloc(io, recovery_path, allocator, .limited(32 * 1024 * 1024));
        defer allocator.free(recovery_updated);
        try smokeExpect(recovery_updated.len > 0 and !std.mem.eql(u8, recovery_first_after_edit, recovery_updated), "smoke: autosave timer updates recovery copy");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.needsRedraw(), "smoke: idle redraw stays zero after autosave timer");

        var crash_files = try runtime_mod.readProjectFiles(allocator, io, temp_project_dir);
        defer crash_files.deinit();
        try runtime.openProject(temp_project_dir, crash_files.manifest_bytes, crash_files.scenes, crash_files.scripts, crash_files.textures, crash_files.models, crash_files.meshes, crash_files.tiles, crash_files.levels, crash_files.prefabs, crash_files.data_files, &.{});
        runtime.setDiskIo(io);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugRecoveryAvailable() and runtime.debugRecoveryDiffers(), "smoke: updated recovery survives reload");
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-recovery-discard");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugRecoveryAvailable() and std.mem.indexOf(u8, runtime.debugStatus(), "Discarded recovery") != null, "smoke: discard removes recovery copy");
        const recovery_discarded = try std.Io.Dir.cwd().readFileAlloc(io, recovery_path, allocator, .limited(32 * 1024 * 1024));
        defer allocator.free(recovery_discarded);
        try smokeExpect(recovery_discarded.len == 0, "smoke: discarded recovery file is empty on disk");

        var final_files = try runtime_mod.readProjectFiles(allocator, io, temp_project_dir);
        defer final_files.deinit();
        try runtime.openProject(temp_project_dir, final_files.manifest_bytes, final_files.scenes, final_files.scripts, final_files.textures, final_files.models, final_files.meshes, final_files.tiles, final_files.levels, final_files.prefabs, final_files.data_files, &.{});
        runtime.setDiskIo(io);
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugRecoveryAvailable(), "smoke: discarded recovery does not return after reload");
        try smokeClickId(runtime, "node-row-3");
        try smokeExpect(@abs(runtime.debugSelectedX() - 2.5) < 0.001, "smoke: saved scene remains authoritative after recovery discard");
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: recovery scenario restores original project");
        _ = runtime.frame(0);
    }

    // Phase 4: asset palette/placement, asset picker, and shared project validation.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-phase4";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        runtime.setDiskIo(io);

        const cwd = std.Io.Dir.cwd();
        const manifest_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "loomis.project" });
        defer allocator.free(manifest_path);
        const original_manifest = try cwd.readFileAlloc(io, manifest_path, allocator, .limited(1024 * 1024));
        defer allocator.free(original_manifest);
        const extended_manifest = try std.fmt.allocPrint(allocator, "{s}\ntexture = missing_texture = assets/missing.png\nscript = missing_script = scripts/missing.luau\nmodel = missing_model = models/missing.lmdef\nmesh = missing_mesh = assets/missing.obj\nsound = missing_sound = assets/missing.wav\n", .{original_manifest});
        defer allocator.free(extended_manifest);
        try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = extended_manifest });

        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: phase4 temp project opens");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugAssetCount() == 18, "smoke: asset palette indexes built-ins and manifest assets");
        const missing_texture_index = runtime.debugAssetIndexByName("texture", "missing_texture");
        const missing_sound_index = runtime.debugAssetIndexByName("sound", "missing_sound");
        try smokeExpect(missing_texture_index >= 0 and runtime.debugAssetStatus(missing_texture_index) != 0, "smoke: missing texture asset has error state");
        try smokeExpect(missing_sound_index >= 0 and runtime.debugAssetStatus(missing_sound_index) == 1, "smoke: missing sound file is detected");
        try smokeExpect(runtime.debugValidationErrorCount() >= 5, "smoke: project-load validation reports missing referenced assets");

        try smokeClickId(runtime, "tab-assets");
        _ = runtime.frame(0);
        // Touch dragging an asset row body scrolls the Assets panel instead of dragging the asset.
        runtime.scrollUiElementIntoView("asset-row-0");
        _ = runtime.frame(0);
        const touch_asset_before = runtime.debugUiRect("asset-row-0") orelse return error.SmokeMissingElement;
        const touch_asset_x: f32 = @as(f32, @floatFromInt(touch_asset_before[0] + @divTrunc(touch_asset_before[2], 2)));
        const touch_asset_y: f32 = @as(f32, @floatFromInt(touch_asset_before[1] + @divTrunc(touch_asset_before[3], 2)));
        smokeTouchDragScreen(runtime, touch_asset_x, touch_asset_y, touch_asset_x, touch_asset_y - 120.0);
        const touch_asset_after = runtime.debugUiRect("asset-row-0") orelse return error.SmokeMissingElement;
        try smokeExpect(touch_asset_after[1] < touch_asset_before[1] - 40, "smoke: touch drag on asset row body scrolls assets panel");
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "missing");
        try smokeExpect(runtime.debugVisibleAssetCount() == 5, "smoke: asset palette search finds missing assets");
        try smokeClickId(runtime, "asset-row-0");
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedAssetName(), "missing_mesh"), "smoke: asset row selects missing mesh asset");
        try smokeClickId(runtime, "btn-asset-clear-search");
        try smokeExpect(runtime.debugVisibleAssetCount() == 18, "smoke: clearing asset search restores all assets");
        try smokeClickId(runtime, "asset-filter-script");
        try smokeExpect(runtime.debugVisibleAssetCount() == 4, "smoke: asset kind filter isolates scripts");
        try smokeClickId(runtime, "asset-filter-all");

        // Mesh asset: place via button, then drag into the viewport; both are undoable.
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "pyramid");
        try smokeExpect(runtime.debugVisibleAssetCount() == 1, "smoke: asset search narrows to pyramid mesh");
        try smokeClickId(runtime, "asset-row-0");
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedAssetName(), "pyramid"), "smoke: pyramid mesh asset selected");
        const baseline_nodes = runtime.debugNodeCount();
        try smokeClickId(runtime, "btn-asset-place");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == baseline_nodes + 1 and std.mem.eql(u8, runtime.debugSelectedKind(), "mesh") and std.mem.startsWith(u8, runtime.debugSelectedName(), "pyramid"), "smoke: Place creates a selected mesh node");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == baseline_nodes, "smoke: undo removes placed mesh asset");
        runtime.scrollUiElementIntoView("asset-row-0");
        _ = runtime.frame(0);
        const asset_row_rect = runtime.debugUiRect("asset-row-0") orelse return error.SmokeMissingElement;
        const phase4_viewport_rect = runtime.debugUiRect("viewport") orelse return error.SmokeMissingElement;
        smokeDragScreen(
            runtime,
            @as(f32, @floatFromInt(asset_row_rect[0] + @divTrunc(asset_row_rect[2], 2))),
            @as(f32, @floatFromInt(asset_row_rect[1] + @divTrunc(asset_row_rect[3], 2))),
            @as(f32, @floatFromInt(phase4_viewport_rect[0] + @divTrunc(phase4_viewport_rect[2], 2))),
            @as(f32, @floatFromInt(phase4_viewport_rect[1] + @divTrunc(phase4_viewport_rect[3], 2))),
        );
        try smokeExpect(runtime.debugNodeCount() == baseline_nodes + 1 and std.mem.eql(u8, runtime.debugSelectedKind(), "mesh"), "smoke: dragging mesh asset into viewport places node at cursor");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == baseline_nodes, "smoke: undo removes viewport-dropped mesh asset");

        // Model and tilemap assets create their proper node kinds with one undo step.
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "crate");
        try smokeExpect(runtime.debugVisibleAssetCount() == 1, "smoke: asset search finds crate model");
        try smokeClickId(runtime, "asset-row-0");
        try smokeClickId(runtime, "btn-asset-place");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == baseline_nodes + 1 and std.mem.eql(u8, runtime.debugSelectedKind(), "model_instance") and std.mem.startsWith(u8, runtime.debugSelectedName(), "crate"), "smoke: placing model asset creates model_instance node");
        try smokeClickId(runtime, "tab-inspector");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugUiRect("inp-mw") != null, "smoke: placed model opens parametric model inspector");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == baseline_nodes, "smoke: model placement and embedded instance undo together");
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "island_map");
        try smokeExpect(runtime.debugVisibleAssetCount() == 1, "smoke: asset search finds island tilemap");
        try smokeClickId(runtime, "asset-row-0");
        try smokeClickId(runtime, "btn-asset-place");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == baseline_nodes + 1 and std.mem.eql(u8, runtime.debugSelectedKind(), "tilemap") and std.mem.startsWith(u8, runtime.debugSelectedName(), "island_map"), "smoke: placing tilemap asset creates tilemap node");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugNodeCount() == baseline_nodes, "smoke: undo removes placed tilemap");

        // Script asset drag attaches through the behavior flow instead of creating a bare node.
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "pickup");
        try smokeExpect(runtime.debugVisibleAssetCount() == 1, "smoke: asset search finds pickup behavior script");
        runtime.scrollUiElementIntoView("asset-row-0");
        _ = runtime.frame(0);
        const script_row_rect = runtime.debugUiRect("asset-row-0") orelse return error.SmokeMissingElement;
        const crate_row_rect = runtime.debugUiRect("node-row-3") orelse return error.SmokeMissingElement;
        smokeDragScreen(
            runtime,
            @as(f32, @floatFromInt(script_row_rect[0] + @divTrunc(script_row_rect[2], 2))),
            @as(f32, @floatFromInt(script_row_rect[1] + @divTrunc(script_row_rect[3], 2))),
            @as(f32, @floatFromInt(crate_row_rect[0] + @divTrunc(crate_row_rect[2], 2))),
            @as(f32, @floatFromInt(crate_row_rect[1] + @divTrunc(crate_row_rect[3], 2))),
        );
        try smokeExpect(runtime.debugNodeHasBehavior(3, "Pickup") and runtime.debugNodeCount() == baseline_nodes, "smoke: script asset drop attaches behavior without creating node");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugNodeHasBehavior(3, "Pickup"), "smoke: undo removes attached behavior");

        // Inspector component asset picker: clear and replace a mesh handle.
        try smokeClickId(runtime, "node-row-4");
        try smokeClickId(runtime, "tab-inspector");
        const mesh_schema = runtime.debugComponentSchemaIndex("render.MeshInstance3D");
        try smokeExpect(mesh_schema >= 0, "smoke: mesh component schema available for picker");
        const selected_mesh_index = runtime.debugSelectedIndex();
        const mesh_handle_before = runtime.debugNodeFieldNumber(selected_mesh_index, "render.MeshInstance3D", "mesh");
        var pick_key_buffer: [64]u8 = undefined;
        const pick_key = try std.fmt.bufPrint(&pick_key_buffer, "cf-pick-{d}-0", .{mesh_schema});
        try smokeClickId(runtime, pick_key);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugAssetPickerOpen() and runtime.debugUiRect("asset-picker-panel") != null, "smoke: mesh field opens asset picker");
        try smokeClickId(runtime, "btn-asset-picker-clear-field");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugAssetPickerOpen() and runtime.debugNodeFieldNumber(selected_mesh_index, "render.MeshInstance3D", "mesh") == 0, "smoke: asset picker clear empties mesh reference");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeClickId(runtime, pick_key);
        _ = runtime.frame(0);
        runtime.textInputUtf8("pyramid");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "picker-asset-0");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugAssetPickerOpen() and runtime.debugNodeFieldNumber(selected_mesh_index, "render.MeshInstance3D", "mesh") > 2.0, "smoke: asset picker replaces mesh reference without typing a path");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugNodeFieldNumber(selected_mesh_index, "render.MeshInstance3D", "mesh") - mesh_handle_before) < 0.001, "smoke: asset picker assignment undoes as one history entry");

        // Behavior asset picker (sound parameter on an attached Pickup behavior).
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "pickup");
        runtime.scrollUiElementIntoView("asset-row-0");
        _ = runtime.frame(0);
        const script_row_rect2 = runtime.debugUiRect("asset-row-0") orelse return error.SmokeMissingElement;
        const coin_row_rect = runtime.debugUiRect("node-row-7") orelse return error.SmokeMissingElement;
        smokeDragScreen(
            runtime,
            @as(f32, @floatFromInt(script_row_rect2[0] + @divTrunc(script_row_rect2[2], 2))),
            @as(f32, @floatFromInt(script_row_rect2[1] + @divTrunc(script_row_rect2[3], 2))),
            @as(f32, @floatFromInt(coin_row_rect[0] + @divTrunc(coin_row_rect[2], 2))),
            @as(f32, @floatFromInt(coin_row_rect[1] + @divTrunc(coin_row_rect[3], 2))),
        );
        try smokeExpect(runtime.debugNodeHasBehavior(7, "Pickup"), "smoke: Pickup attached to Coin for behavior picker");
        try smokeClickId(runtime, "node-row-7");
        try smokeClickId(runtime, "tab-inspector");
        _ = runtime.frame(0);
        var pickup_schema_index: i32 = -1;
        {
            var behavior_index: i32 = 0;
            while (behavior_index < runtime.debugBehaviorEntryCount()) : (behavior_index += 1) {
                if (std.mem.eql(u8, runtime.debugBehaviorEntryName(behavior_index), "Pickup") and runtime.debugBehaviorEntryAttached(behavior_index)) {
                    pickup_schema_index = runtime.debugBehaviorSchemaIndex(behavior_index);
                    break;
                }
            }
        }
        try smokeExpect(pickup_schema_index >= 0, "smoke: attached Pickup behavior schema exposed");
        var sound_pick_buffer: [64]u8 = undefined;
        const sound_pick_id = try std.fmt.bufPrint(&sound_pick_buffer, "cf-pick-{d}-1", .{pickup_schema_index});
        try smokeClickId(runtime, sound_pick_id);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugAssetPickerOpen() and runtime.debugUiRect("asset-picker-panel") != null, "smoke: behavior sound field opens asset picker");
        try smokeClickId(runtime, "picker-asset-0");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugAssetPickerOpen() and std.mem.indexOf(u8, runtime.debugStatus(), "Assigned sound asset blip") != null, "smoke: asset picker assigns behavior sound parameter");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugNodeHasBehavior(7, "Pickup"), "smoke: undo removes test behavior attachment");

        // Validation results locate a node issue and open its scene; play preflight warns without blocking.
        const crate_id = runtime.state.document.nodes.items[3].id;
        _ = try runtime.state.addNodeBehavior(crate_id, "MissingBehavior");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "btn-asset-validate");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugValidationErrorCount() >= 6, "smoke: Validate Project reports missing behavior issue");
        var behavior_issue_index: i32 = -1;
        {
            var issue_index: i32 = 0;
            while (issue_index < runtime.debugValidationIssueCount()) : (issue_index += 1) {
                if (std.mem.indexOf(u8, runtime.debugValidationMessage(issue_index), "missing behavior 'MissingBehavior'") != null) {
                    behavior_issue_index = issue_index;
                    break;
                }
            }
        }
        try smokeExpect(behavior_issue_index >= 0 and std.mem.eql(u8, runtime.debugValidationNodeName(behavior_issue_index), "Crate"), "smoke: validation issue carries scene/node target");
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "scene-row-1");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugActiveScene() == 1, "smoke: switched away before resolving validation issue");
        try smokeClickId(runtime, "tab-assets");
        var issue_row_buffer: [64]u8 = undefined;
        const issue_row_id = try std.fmt.bufPrint(&issue_row_buffer, "validation-row-{d}", .{behavior_issue_index});
        try smokeClickId(runtime, issue_row_id);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugActiveScene() == 0 and std.mem.eql(u8, runtime.debugSelectedName(), "Crate"), "smoke: validation issue action opens scene and selects problem node");
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Located Crate"), "smoke: validation issue resolution reports location");
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPlaying() and std.mem.indexOf(u8, runtime.debugStatus(), "validation issue") != null, "smoke: play preflight warns without blocking");
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPlaying(), "smoke: preflight-warned play stops normally");

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save-all");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: phase4 scenario restores original project");
        _ = runtime.frame(0);
    }

    // Pixel editor: eligibility, exclusive screen, painting/history, save, conflict, close prompt.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-pixel";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        runtime.setDiskIo(io);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: pixel editor temp project opens");
        _ = runtime.frame(0);

        // Non-PNG image assets expose Edit disabled with an explanation and cannot open.
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "reference");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugVisibleAssetCount() == 1, "smoke: asset search finds reference image");
        try smokeClickId(runtime, "asset-row-0");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedAssetName(), "reference"), "smoke: reference texture selected");
        try smokeExpect(runtime.debugUiRect("btn-asset-edit-image") != null, "smoke: image asset exposes Edit");
        try smokeExpect(runtime.debugUiRect("asset-edit-note") != null, "smoke: non-PNG image explains disabled Edit");
        try smokeClickId(runtime, "btn-asset-edit-image");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPixelEditorOpen(), "smoke: disabled Edit does not open pixel editor for PPM");

        // Editable PNG texture opens the exclusive full-screen editor.
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "tiles_png");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugVisibleAssetCount() >= 1, "smoke: asset search finds editable tiles PNG");
        try smokeClickId(runtime, "asset-row-0");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedAssetName(), "tiles_png"), "smoke: editable PNG texture selected");
        try smokeExpect(runtime.debugUiRect("asset-edit-note") == null, "smoke: editable PNG has no disabled note");
        const scene_dirty_before = runtime.debugDirty();
        const scene_undo_before = runtime.debugCanUndo();
        try smokeClickId(runtime, "btn-asset-edit-image");
        _ = runtime.frame(0);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorOpen(), "smoke: Edit opens the full-screen pixel editor");
        try smokeExpect(runtime.debugUiRect("pixel-topbar") != null and runtime.debugUiRect("pixel-canvas-region") != null, "smoke: pixel editor builds its dedicated screen");
        try smokeExpect(runtime.debugUiRect("topbar") == null and runtime.debugUiRect("scene-panel") == null and runtime.debugUiRect("viewport") == null and runtime.debugUiRect("btn-asset-edit-image") == null, "smoke: normal editor shell is replaced while pixel editor is open");
        const pixel_w = runtime.debugPixelEditorWidth();
        const pixel_h = runtime.debugPixelEditorHeight();
        try smokeExpect(pixel_w == 768 and pixel_h == 256, "smoke: pixel editor decodes authored PNG dimensions");

        // Keyboard shortcuts belong to the pixel editor, not the scene or command palette.
        runtime.keyDown(32 + 15, 1); // Ctrl/Cmd+P
        runtime.keyUp(32 + 15, 1);
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugCommandPaletteOpen(), "smoke: command palette shortcut is swallowed in pixel editor");
        runtime.keyDown(32 + 26, 1); // Ctrl/Cmd+Z
        runtime.keyUp(32 + 26, 1);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugDirty() == scene_dirty_before and runtime.debugCanUndo() == scene_undo_before, "smoke: pixel keyboard shortcuts cannot undo or dirty the scene");
        runtime.keyDown(32 + 4, 0); // E selects eraser
        runtime.keyUp(32 + 4, 0);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorTool() == 1, "smoke: pixel tool hotkey selects eraser");
        runtime.keyDown(32 + 15, 0); // P selects pencil
        runtime.keyUp(32 + 15, 0);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorTool() == 0, "smoke: pixel tool hotkey selects pencil");

        // Palette + alpha controls update the drawing colour, then paint and undo/redo group as one stroke.
        try smokeClickId(runtime, "pixel-color-4");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-pixel-alpha-128");
        _ = runtime.frame(0);
        const chosen_color = runtime.debugPixelEditorColor();
        try smokeExpect(std.mem.eql(u8, &chosen_color, &[_]u8{ 136, 57, 239, 128 }), "smoke: palette swatch and alpha preset update drawing colour");
        const canvas_rect = runtime.debugUiRect("pixel-canvas-region") orelse return error.SmokeMissingElement;
        const zoom_est = @as(f32, @floatFromInt(runtime.debugPixelEditorZoomPercent())) / 100.0;
        const paint_x = @as(f32, @floatFromInt(canvas_rect[0])) + @as(f32, @floatFromInt(canvas_rect[2])) * 0.5 + zoom_est * 0.25;
        const paint_y = @as(f32, @floatFromInt(canvas_rect[1])) + @as(f32, @floatFromInt(canvas_rect[3])) * 0.5 + zoom_est * 0.25;
        const center_x = @divTrunc(pixel_w, 2);
        const center_y = @divTrunc(pixel_h, 2);
        const before_pixel = runtime.debugPixelEditorPixel(center_x, center_y);
        smokeClickWithModifiers(runtime, paint_x, paint_y, 0);
        _ = runtime.frame(0);
        const after_pixel = runtime.debugPixelEditorPixel(center_x, center_y);
        try smokeExpect(std.mem.eql(u8, &after_pixel, &[_]u8{ 136, 57, 239, 128 }), "smoke: painting writes the selected RGBA pixel");
        try smokeExpect(runtime.debugPixelEditorDirty() and runtime.debugPixelEditorCanUndo(), "smoke: painting marks pixel document dirty and records undo");
        try smokeExpect(runtime.debugDirty() == scene_dirty_before and runtime.debugCanUndo() == scene_undo_before, "smoke: painting never dirties or records scene history");

        try smokeClickId(runtime, "btn-pixel-undo");
        _ = runtime.frame(0);
        const undone_pixel = runtime.debugPixelEditorPixel(center_x, center_y);
        try smokeExpect(std.mem.eql(u8, &undone_pixel, &before_pixel) and !runtime.debugPixelEditorDirty(), "smoke: Undo restores the pixel and cleared dirty state");
        try smokeClickId(runtime, "btn-pixel-redo");
        _ = runtime.frame(0);
        const redone_pixel = runtime.debugPixelEditorPixel(center_x, center_y);
        try smokeExpect(std.mem.eql(u8, &redone_pixel, &after_pixel) and runtime.debugPixelEditorDirty(), "smoke: Redo reapplies the pixel stroke");

        // Save writes verified PNG, refreshes runtime texture pixels, and keeps editor open/clean.
        try smokeClickId(runtime, "btn-pixel-save");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugPixelEditorStatus(), "Saved"), "smoke: Save reports the saved source");
        try smokeExpect(!runtime.debugPixelEditorDirty(), "smoke: successful Save clears pixel dirty state");
        const refreshed_pixel = runtime.debugTexturePixel("tiles_png", center_x, center_y);
        try smokeExpect(std.mem.eql(u8, &refreshed_pixel, &after_pixel), "smoke: Save refreshes runtime texture pixels");
        const tiles_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "assets/tiles.png" });
        defer allocator.free(tiles_path);
        const saved_disk = try std.Io.Dir.cwd().readFileAlloc(io, tiles_path, allocator, .limited(4 * 1024 * 1024));
        defer allocator.free(saved_disk);
        var saved_png = try loomis.assets.png.parse(allocator, saved_disk);
        defer saved_png.deinit(allocator);
        const saved_offset = (@as(usize, @intCast(center_y)) * @as(usize, @intCast(pixel_w)) + @as(usize, @intCast(center_x))) * 4;
        try smokeExpect(std.mem.eql(u8, saved_png.rgba[saved_offset..][0..4], &after_pixel), "smoke: saved PNG on disk contains the edited pixel");

        // Clean close returns to the normal shell with the same asset selected.
        try smokeClickId(runtime, "btn-pixel-close");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPixelEditorOpen(), "smoke: clean Close leaves pixel editor");
        try smokeExpect(runtime.debugUiRect("pixel-topbar") == null and runtime.debugUiRect("topbar") != null and runtime.debugUiRect("viewport") != null, "smoke: closing restores the normal editor shell");
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedAssetName(), "tiles_png") and runtime.debugUiRect("btn-asset-edit-image") != null, "smoke: closing keeps the image asset selected in Assets");

        // Unsaved close prompt: Cancel keeps editing, Discard drops work; surface model is blocked while modal.
        try smokeClickId(runtime, "btn-asset-edit-image");
        _ = runtime.frame(0);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorOpen(), "smoke: pixel editor reopens from selected asset");
        const reopen_canvas = runtime.debugUiRect("pixel-canvas-region") orelse return error.SmokeMissingElement;
        const reopen_zoom = @as(f32, @floatFromInt(runtime.debugPixelEditorZoomPercent())) / 100.0;
        const reopen_x = @as(f32, @floatFromInt(reopen_canvas[0])) + @as(f32, @floatFromInt(reopen_canvas[2])) * 0.5 + reopen_zoom * 0.25;
        const reopen_y = @as(f32, @floatFromInt(reopen_canvas[1])) + @as(f32, @floatFromInt(reopen_canvas[3])) * 0.5 + reopen_zoom * 0.25;
        smokeClickWithModifiers(runtime, reopen_x, reopen_y, 0);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorDirty(), "smoke: second session paints dirty pixels");
        try smokeClickId(runtime, "btn-pixel-close");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorOpen() and runtime.debugPixelEditorConfirmClose(), "smoke: closing dirty pixels shows Save/Discard/Cancel prompt");
        try smokeExpect(runtime.debugUiRect("pixel-confirm-backdrop") != null and runtime.debugUiRect("btn-pixel-confirm-save") != null and runtime.debugUiRect("btn-pixel-confirm-cancel") != null, "smoke: unsaved prompt renders inside pixel screen");
        // Clicking the canvas behind the prompt must not paint.
        const masked_before = runtime.debugPixelEditorPixel(center_x, center_y);
        smokeClickWithModifiers(runtime, reopen_x, reopen_y, 0);
        _ = runtime.frame(0);
        const masked_after = runtime.debugPixelEditorPixel(center_x, center_y);
        try smokeExpect(std.mem.eql(u8, &masked_before, &masked_after), "smoke: unsaved prompt blocks canvas painting");
        try smokeClickId(runtime, "btn-pixel-confirm-cancel");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorOpen() and !runtime.debugPixelEditorConfirmClose() and runtime.debugPixelEditorDirty(), "smoke: Cancel closes prompt and keeps dirty pixels");
        try smokeClickId(runtime, "btn-pixel-close");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-pixel-confirm-discard");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPixelEditorOpen() and std.mem.eql(u8, runtime.debugSelectedAssetName(), "tiles_png"), "smoke: Discard closes back to the selected asset");
        const after_discard_pixel = runtime.debugTexturePixel("tiles_png", center_x, center_y);
        try smokeExpect(std.mem.eql(u8, &after_discard_pixel, &after_pixel), "smoke: Discard keeps the previously saved pixels");

        // External source changes block save instead of being overwritten; failed Save & Close keeps editing.
        try smokeClickId(runtime, "btn-asset-edit-image");
        _ = runtime.frame(0);
        _ = runtime.frame(0);
        const conflict_canvas = runtime.debugUiRect("pixel-canvas-region") orelse return error.SmokeMissingElement;
        const conflict_zoom = @as(f32, @floatFromInt(runtime.debugPixelEditorZoomPercent())) / 100.0;
        const conflict_x = @as(f32, @floatFromInt(conflict_canvas[0])) + @as(f32, @floatFromInt(conflict_canvas[2])) * 0.5 + conflict_zoom * 0.25;
        const conflict_y = @as(f32, @floatFromInt(conflict_canvas[1])) + @as(f32, @floatFromInt(conflict_canvas[3])) * 0.5 + conflict_zoom * 0.25;
        smokeClickWithModifiers(runtime, conflict_x, conflict_y, 0);
        _ = runtime.frame(0);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tiles_path, .data = "external-change" });
        try smokeClickId(runtime, "btn-pixel-close");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-pixel-confirm-save");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorOpen() and runtime.debugPixelEditorDirty() and !runtime.debugPixelEditorConfirmClose(), "smoke: failed Save & Close keeps the pixel editor open");
        try smokeExpect(std.mem.indexOf(u8, runtime.debugPixelEditorStatus(), "Save blocked") != null, "smoke: external source conflict blocks save with explanation");
        const tampered_disk = try std.Io.Dir.cwd().readFileAlloc(io, tiles_path, allocator, .limited(1024));
        defer allocator.free(tampered_disk);
        try smokeExpect(std.mem.eql(u8, tampered_disk, "external-change"), "smoke: conflicted save does not overwrite the external file");
        try smokeClickId(runtime, "btn-pixel-close");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-pixel-confirm-discard");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPixelEditorOpen(), "smoke: conflict work can be discarded");
        // Restore the bytes the runtime already saved so the shared atlas can be reopened below.
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tiles_path, .data = saved_disk });

        // Tileset asset opens its atlas with the tile grid toggle reachable after hiding the grid.
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "island");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "asset-row-0");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedAssetName(), "island"), "smoke: tileset asset selected for atlas editing");
        try smokeClickId(runtime, "btn-asset-edit-image");
        _ = runtime.frame(0);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorOpen() and runtime.debugPixelEditorGridVisible(), "smoke: tileset opens atlas with tile grid enabled");
        try smokeExpect(runtime.debugUiRect("btn-pixel-toggle-grid") != null, "smoke: tileset grid toggle visible");

        // Navigation: cursor-anchored wheel zoom, pinch zoom/pan, and pointer panning.
        _ = runtime.frame(0);
        const nav_rect = runtime.debugUiRect("pixel-canvas-region") orelse return error.SmokeMissingElement;
        const nav_cx: f32 = @as(f32, @floatFromInt(nav_rect[0])) + @as(f32, @floatFromInt(nav_rect[2])) * 0.5;
        const nav_cy: f32 = @as(f32, @floatFromInt(nav_rect[1])) + @as(f32, @floatFromInt(nav_rect[3])) * 0.5;
        const fit_zoom = runtime.debugPixelEditorZoomValue();
        const fit_pan = runtime.debugPixelEditorPanValue();
        try smokeExpect(fit_zoom > 0 and @abs(fit_pan[0]) < 0.01 and @abs(fit_pan[1]) < 0.01, "smoke: pixel editor starts fitted to the canvas");
        const zoom_cursor_x = nav_cx + fit_zoom * 0.25;
        const zoom_cursor_y = nav_cy + fit_zoom * 0.25;
        runtime.pointerMove(zoom_cursor_x, zoom_cursor_y);
        _ = runtime.frame(0);
        const wheel_anchor_before = runtime.debugPixelEditorPixelAtScreen(zoom_cursor_x, zoom_cursor_y);
        runtime.wheel(0, -100);
        _ = runtime.frame(0);
        const wheel_zoom = runtime.debugPixelEditorZoomValue();
        try smokeExpect(wheel_zoom > fit_zoom * 1.05 and wheel_zoom < fit_zoom * 1.15, "smoke: mouse wheel zooms in smoothly");
        const wheel_anchor_after = runtime.debugPixelEditorPixelAtScreen(zoom_cursor_x, zoom_cursor_y);
        try smokeExpect(std.meta.eql(wheel_anchor_before, wheel_anchor_after), "smoke: mouse wheel zoom keeps the pixel under the cursor fixed");
        runtime.wheel(0, 100);
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugPixelEditorZoomValue() - fit_zoom) < 0.01, "smoke: mouse wheel zooms back out to the fitted scale");
        try smokeExpect(runtime.canStartTouchGesture(nav_cx, nav_cy) and !runtime.canStartTouchGesture(@as(f32, @floatFromInt(nav_rect[0])) - 10.0, nav_cy), "smoke: pixel editor claims two-finger gestures only inside its canvas");

        const pinch_old_x = nav_cx + fit_zoom * 0.25;
        const pinch_old_y = nav_cy + fit_zoom * 0.25;
        const pinch_new_x = pinch_old_x + 16.0;
        const pinch_new_y = pinch_old_y + 8.0;
        const pinch_anchor_before = runtime.debugPixelEditorPixelAtScreen(pinch_old_x, pinch_old_y);
        runtime.touchPinch(pinch_old_x, pinch_old_y, pinch_new_x, pinch_new_y, 100.0, 200.0);
        _ = runtime.frame(0);
        const pinch_zoom = runtime.debugPixelEditorZoomValue();
        try smokeExpect(@abs(pinch_zoom - fit_zoom * 2.0) < 0.02, "smoke: spreading two fingers zooms proportionally");
        const pinch_anchor_after = runtime.debugPixelEditorPixelAtScreen(pinch_new_x, pinch_new_y);
        try smokeExpect(std.meta.eql(pinch_anchor_before, pinch_anchor_after), "smoke: pinch zoom anchors and pans at the finger midpoint");

        const pan_before_drag = runtime.debugPixelEditorPanValue();
        runtime.pointerMove(nav_cx, nav_cy);
        _ = runtime.frame(0);
        runtime.pointerDown(nav_cx, nav_cy, 2); // middle mouse button
        runtime.pointerMove(nav_cx + 40.0, nav_cy + 25.0);
        _ = runtime.frame(0);
        runtime.pointerUp(nav_cx + 40.0, nav_cy + 25.0, 2);
        _ = runtime.frame(0);
        const pan_after_drag = runtime.debugPixelEditorPanValue();
        try smokeExpect(@abs((pan_after_drag[0] - pan_before_drag[0]) - 40.0) < 0.5 and @abs((pan_after_drag[1] - pan_before_drag[1]) - 25.0) < 0.5, "smoke: pointer drag with the middle button pans the canvas");
        try smokeClickId(runtime, "btn-pixel-zoom-fit");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugPixelEditorZoomValue() - fit_zoom) < 0.01 and @abs(runtime.debugPixelEditorPanValue()[0]) < 0.01 and @abs(runtime.debugPixelEditorPanValue()[1]) < 0.01, "smoke: Fit restores the fitted view after navigation");

        try smokeClickId(runtime, "btn-pixel-tool-pan");
        _ = runtime.frame(0);
        const pan_tool_before = runtime.debugPixelEditorPanValue();
        const empty_x = @as(f32, @floatFromInt(nav_rect[0])) + 2.0;
        const empty_y = @as(f32, @floatFromInt(nav_rect[1])) + 2.0;
        runtime.pointerMove(empty_x, empty_y);
        _ = runtime.frame(0);
        runtime.pointerDown(empty_x, empty_y, 0);
        runtime.pointerMove(empty_x + 20.0, empty_y + 10.0);
        _ = runtime.frame(0);
        runtime.pointerUp(empty_x + 20.0, empty_y + 10.0, 0);
        _ = runtime.frame(0);
        const pan_tool_after = runtime.debugPixelEditorPanValue();
        try smokeExpect(@abs((pan_tool_after[0] - pan_tool_before[0]) - 20.0) < 0.5 and @abs((pan_tool_after[1] - pan_tool_before[1]) - 10.0) < 0.5, "smoke: Pan tool drags from outside the image to pan");
        try smokeClickId(runtime, "btn-pixel-zoom-fit");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugPixelEditorZoomValue() - fit_zoom) < 0.01 and @abs(runtime.debugPixelEditorPanValue()[0]) < 0.01 and @abs(runtime.debugPixelEditorPanValue()[1]) < 0.01, "smoke: Fit restores the fitted view after Pan tool drag");

        // RGBA colour picker popup edits the selected palette colour.
        try smokeClickId(runtime, "pixel-color-4");
        _ = runtime.frame(0);
        const palette_before_edit = runtime.debugPixelEditorPaletteColor(4);
        try smokeExpect(std.mem.eql(u8, &runtime.debugPixelEditorColor(), &palette_before_edit), "smoke: selecting a palette swatch sets the drawing colour");
        try smokeClickId(runtime, "btn-pixel-edit-color");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorColorPickerOpen(), "smoke: Edit Colour opens the RGBA picker popup");
        try smokeExpect(runtime.debugUiRect("pixel-color-picker-backdrop") != null and runtime.debugUiRect("btn-pixel-color-apply") != null and runtime.debugUiRect("btn-pixel-color-cancel") != null, "smoke: RGBA picker popup renders inside the pixel editor");
        try smokeExpect(runtime.debugUiRect("pixel-color-slider-0") != null and runtime.debugUiRect("pixel-color-slider-3") != null and runtime.debugUiRect("pixel-color-value-3") != null, "smoke: RGBA picker exposes R/G/B/A sliders and values");
        const red_slider = runtime.debugUiRect("pixel-color-slider-0") orelse return error.SmokeMissingElement;
        smokeClickWithModifiers(
            runtime,
            @as(f32, @floatFromInt(red_slider[0] + red_slider[2] - 1)),
            @as(f32, @floatFromInt(red_slider[1] + @divTrunc(red_slider[3], 2))),
            0,
        );
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-pixel-color-apply");
        _ = runtime.frame(0);
        const palette_after_edit = runtime.debugPixelEditorPaletteColor(4);
        try smokeExpect(!runtime.debugPixelEditorColorPickerOpen() and palette_after_edit[0] >= 240, "smoke: applying RGBA picker updates the selected palette colour");
        try smokeExpect(std.mem.eql(u8, &runtime.debugPixelEditorColor(), &palette_after_edit), "smoke: applying RGBA picker updates the drawing colour");
        try smokeClickId(runtime, "btn-pixel-edit-color");
        _ = runtime.frame(0);
        const cancel_slider = runtime.debugUiRect("pixel-color-slider-0") orelse return error.SmokeMissingElement;
        smokeClickWithModifiers(
            runtime,
            @as(f32, @floatFromInt(cancel_slider[0] + 1)),
            @as(f32, @floatFromInt(cancel_slider[1] + @divTrunc(cancel_slider[3], 2))),
            0,
        );
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-pixel-color-cancel");
        _ = runtime.frame(0);
        const palette_after_cancel = runtime.debugPixelEditorPaletteColor(4);
        try smokeExpect(!runtime.debugPixelEditorColorPickerOpen() and std.mem.eql(u8, &palette_after_cancel, &palette_after_edit), "smoke: cancelling RGBA picker keeps the palette unchanged");
        try smokeExpect(std.mem.eql(u8, &runtime.debugPixelEditorColor(), &palette_after_edit), "smoke: cancelling RGBA picker keeps the drawing colour");
        try smokeClickId(runtime, "btn-pixel-edit-color");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "pixel-color-value-1");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugTextInputActive(), "smoke: clicking an RGBA value activates text editing");
        smokeSelectAllAndType(runtime, "77");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPixelEditorColorPickerOpen() and std.mem.indexOf(u8, runtime.textInputValue(), "77") != null, "smoke: typing into an RGBA text field keeps the picker open");
        try smokeClickId(runtime, "btn-pixel-color-apply");
        _ = runtime.frame(0);
        const palette_after_text = runtime.debugPixelEditorPaletteColor(4);
        try smokeExpect(palette_after_text[1] == 77 and std.mem.eql(u8, &runtime.debugPixelEditorColor(), &palette_after_text), "smoke: applying an edited RGBA text field updates the palette colour");

        try smokeClickId(runtime, "btn-pixel-toggle-grid");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPixelEditorGridVisible() and runtime.debugUiRect("btn-pixel-toggle-grid") != null, "smoke: hiding tile grid keeps toggle reachable");
        try smokeClickId(runtime, "btn-pixel-close");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPixelEditorOpen() and std.mem.eql(u8, runtime.debugSelectedAssetName(), "island") and runtime.debugUiRect("topbar") != null, "smoke: tileset close returns to the same selected asset");

        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: pixel editor scenario restores original project");
        _ = runtime.frame(0);
    }

    // Phase 5: prefabs, overrides, source edits, unpack/break link, and validation.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-phase5";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        runtime.setDiskIo(io);

        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: phase5 temp project opens");
        _ = runtime.frame(0);

        // Seed a small two-node door subtree with the Pickup behavior, then promote it.
        const root_id = runtime.state.document.nodes.items[0].id;
        const door_id = loomis.Id.fromWords(0xD001, 1);
        const panel_id = loomis.Id.fromWords(0xD001, 2);
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = door_id,
            .parent = root_id,
            .name = "Door",
            .kind = .group,
            .transform = .{ .position = .{ 2, 0, 0 } },
        });
        const tint = [4]f32{ 0.8, 0.6, 0.35, 1.0 };
        var panel_fields = [_]loomis.model.FieldValue{
            .{ .name = "mesh", .value = .{ .u64 = 1 } },
            .{ .name = "tint", .value = .{ .bytes = std.mem.sliceAsBytes(&tint) } },
            .{ .name = "layer_mask", .value = .{ .u64 = 2 } },
        };
        var panel_components = [_]loomis.model.GeneratedComponent{
            .{ .name = "render.MeshInstance3D", .fields = &panel_fields },
        };
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = panel_id,
            .parent = door_id,
            .name = "Panel",
            .kind = .mesh,
            .transform = .{ .position = .{ 2.5, 1, 0 } },
            .components = &panel_components,
        });
        try smokeExpect(try runtime.state.addNodeBehavior(door_id, "Pickup"), "smoke: phase5 door behavior attached");
        try smokeExpect(runtime.state.selectNode(door_id), "smoke: phase5 door selected");
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
        _ = runtime.frame(0);

        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, "node-row-8");
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Door"), "smoke: phase5 door subtree selected");
        try smokeClickId(runtime, "inp-prefab-name");
        smokeSelectAllAndType(runtime, "door");
        try smokeClickId(runtime, "btn-promote-prefab");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Promoted subtree to prefab door"), "smoke: promote subtree to prefab");
        try smokeExpect(runtime.debugPrefabSourceCount() == 1 and runtime.debugPrefabSourceStatus("door") == 0, "smoke: promoted prefab source is registered and valid");
        try smokeExpect(runtime.debugPrefabSourceNodeCount("door") == 2, "smoke: promoted prefab holds root and child nodes");
        try smokeExpect(std.mem.eql(u8, runtime.debugNodeKind(8), "prefab_instance") and std.mem.eql(u8, runtime.debugNodePrefabAssetName(8), "door"), "smoke: scene node replaced by prefab instance");
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedKind(), "prefab_instance"), "smoke: promoted instance stays selected");
        try smokeExpect(runtime.debugExpandedNodeCount() == 10, "smoke: prefab expansion emits source tree in place");
        const panel_row = runtime.debugExpandedNodeIndexByName("Panel");
        try smokeExpect(panel_row >= 0 and runtime.debugExpandedNodeName(@intCast(panel_row)).len == 5, "smoke: expanded prefab child appears in tree");

        // Select the prefab child row and author a transform override; verify marking and revert.
        try smokeClickId(runtime, "tab-inspector");
        var panel_row_buf: [32]u8 = undefined;
        try smokeClickId(runtime, try std.fmt.bufPrint(&panel_row_buf, "node-row-{d}", .{panel_row}));
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPrefabSelected() and std.mem.startsWith(u8, runtime.debugStatus(), "Selected prefab child"), "smoke: prefab child tree row selects override context");
        try smokeExpect(std.mem.eql(u8, runtime.debugExpandedNodeName(runtime.debugExpandedNodeIndexByName("Panel")), "Panel"), "smoke: prefab child stays resolved");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "4");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Updated prefab child transform"), "smoke: prefab child transform edit creates override");
        try smokeExpect(@abs(runtime.debugExpandedNodeX(runtime.debugExpandedNodeIndexByName("Panel")) - 4.0) < 0.001, "smoke: prefab child override drives resolved transform");
        try smokeExpect(runtime.debugPrefabOverrideCountForNode("Door") == 1, "smoke: prefab child override listed");
        try smokeExpect(runtime.debugUiRect("btn-prefab-revert-node") != null and runtime.debugUiRect("prefab-child-info") != null, "smoke: prefab child inspector controls visible");

        // Save writes the prefab asset and manifest; reopen preserves the override.
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Saved scene"), "smoke: save with prefab reports saved scene");
        try smokeExpect(runtime.debugPrefabSourceExistsOnDisk("door"), "smoke: prefab asset saved to disk");
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: reopen project with prefab");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPrefabSourceStatus("door") == 0 and runtime.debugPrefabSourceNodeCount("door") == 2, "smoke: reopened project loads prefab source");
        try smokeExpect(runtime.debugExpandedNodeCount() == 10 and @abs(runtime.debugExpandedNodeX(runtime.debugExpandedNodeIndexByName("Panel")) - 4.0) < 0.001, "smoke: reopened prefab instance keeps transform override");
        try smokeExpect(runtime.debugPrefabOverrideCountForNode("Door") == 1, "smoke: reopened override bookkeeping persists");

        // Prefab source hot reload accepts valid files, rejects malformed ones, and keeps overrides.
        {
            const source = runtime.project.findPrefabConst("door") orelse return error.SmokeMissingPrefab;
            const bytes = try loomis.prefab.encodeSource(allocator, source, runtime.definitions);
            defer allocator.free(bytes);
            try smokeExpect(runtime.reloadPrefabSource("door", bytes), "smoke: prefab source reload succeeds");
            _ = runtime.frame(0);
            try smokeExpect(!runtime.reloadPrefabSource("door", "not-a-prefab"), "smoke: malformed prefab reload rejected");
            try smokeExpect(runtime.debugPrefabSourceStatus("door") == 2, "smoke: malformed prefab source reports invalid state");
            try smokeExpect(runtime.reloadPrefabSource("door", bytes), "smoke: valid prefab reload restores source");
            _ = runtime.frame(0);
            try smokeExpect(runtime.debugPrefabSourceStatus("door") == 0 and runtime.debugExpandedNodeCount() == 10, "smoke: reloaded prefab expands normally");
            try smokeExpect(@abs(runtime.debugExpandedNodeX(runtime.debugExpandedNodeIndexByName("Panel")) - 4.0) < 0.001, "smoke: reload preserves local override");
        }

        // Place prefab instances from the Asset palette.
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "asset-search");
        smokeSelectAllAndType(runtime, "door");
        try smokeExpect(runtime.debugVisibleAssetCount() == 1 and runtime.debugAssetIndexByName("prefab", "door") >= 0, "smoke: asset palette lists prefab source");
        try smokeClickId(runtime, "asset-row-0");
        try smokeExpect(runtime.debugUiRect("btn-asset-edit-source") != null, "smoke: prefab asset offers Edit Source");
        const before_place = runtime.debugNodeCount();
        try smokeClickId(runtime, "btn-asset-place");
        _ = runtime.frame(0);
        var inst_a_buf: [64]u8 = undefined;
        const selected_a = runtime.debugSelectedName();
        const len_a = @min(selected_a.len, inst_a_buf.len);
        @memcpy(inst_a_buf[0..len_a], selected_a[0..len_a]);
        const inst_a = inst_a_buf[0..len_a];
        try smokeExpect(runtime.debugNodeCount() == before_place + 1 and std.mem.eql(u8, runtime.debugSelectedKind(), "prefab_instance") and std.mem.startsWith(u8, inst_a, "door "), "smoke: placing prefab asset creates prefab instance node");
        try smokeClickId(runtime, "btn-asset-place");
        _ = runtime.frame(0);
        var inst_b_buf: [64]u8 = undefined;
        const selected_b = runtime.debugSelectedName();
        const len_b = @min(selected_b.len, inst_b_buf.len);
        @memcpy(inst_b_buf[0..len_b], selected_b[0..len_b]);
        const inst_b = inst_b_buf[0..len_b];
        try smokeExpect(runtime.debugNodeCount() == before_place + 2 and !std.mem.eql(u8, inst_a, inst_b), "smoke: prefab can be placed multiple times");
        try smokeExpect(runtime.debugExpandedNodeCount() == 14, "smoke: placed prefab instances expand into the viewport scene");
        try smokeExpect(std.mem.eql(u8, runtime.debugNodePrefabAssetName(runtime.debugNodeIndexByName(inst_a)), "door"), "smoke: placed prefab instance references source");

        // Different behavior energy override on the first placed instance.
        const inst_a_row = runtime.debugExpandedNodeIndexByName(inst_a);
        const inst_b_row = runtime.debugExpandedNodeIndexByName(inst_b);
        try smokeExpect(inst_a_row > 0 and inst_b_row > 0, "smoke: placed prefab instances appear in scene tree");
        try smokeClickId(runtime, "tab-inspector");
        var row_buf: [32]u8 = undefined;
        try smokeClickId(runtime, try std.fmt.bufPrint(&row_buf, "node-row-{d}", .{inst_a_row}));
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), inst_a), "smoke: placed prefab instance selected");
        var phase5_pickup_entry: i32 = -1;
        {
            var i: i32 = 0;
            while (i < runtime.debugBehaviorEntryCount()) : (i += 1) {
                if (std.mem.eql(u8, runtime.debugBehaviorEntryName(i), "Pickup")) {
                    phase5_pickup_entry = i;
                    break;
                }
            }
        }
        try smokeExpect(phase5_pickup_entry >= 0, "smoke: prefab behavior available for instance override");
        const phase5_pickup_schema = runtime.debugBehaviorSchemaIndex(phase5_pickup_entry);
        var amount_buf: [48]u8 = undefined;
        try smokeClickId(runtime, try std.fmt.bufPrint(&amount_buf, "cf-{d}-0", .{phase5_pickup_schema}));
        smokeSelectAllAndType(runtime, "4");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Updated prefab Pickup.amount"), "smoke: prefab instance behavior param override commits");
        try smokeExpect(@abs(runtime.debugExpandedNodeBehaviorParamNumber(runtime.debugExpandedNodeIndexByName(inst_a), "Pickup", "amount") - 4.0) < 0.001, "smoke: first prefab instance has overridden energy");
        try smokeExpect(@abs(runtime.debugExpandedNodeBehaviorParamNumber(runtime.debugExpandedNodeIndexByName(inst_b), "Pickup", "amount") - 1.0) < 0.001, "smoke: second prefab instance keeps prefab default energy");
        try smokeExpect(runtime.debugPrefabOverrideCountForNode(inst_a) == 1, "smoke: prefab instance behavior override listed");
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0.1);
        _ = runtime.frame(0.1);
        const y_a = runtime.debugPlayEntityY(inst_a);
        const y_b = runtime.debugPlayEntityY(inst_b);
        try smokeExpect(!std.math.isNan(y_a) and !std.math.isNan(y_b) and @abs((y_a - y_b) - 3.0) < 0.5, "smoke: Play expands prefab instances and applies per-instance behavior overrides");
        try smokeClickId(runtime, "btn-play");

        // Removal override and override row revert on the second instance.
        try smokeClickId(runtime, "tab-inspector");
        const inst_b_child_row = inst_b_row + 1;
        var child_row_buf: [32]u8 = undefined;
        try smokeClickId(runtime, try std.fmt.bufPrint(&child_row_buf, "node-row-{d}", .{inst_b_child_row}));
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPrefabSelected(), "smoke: second instance child selected");
        const expanded_before_remove = runtime.debugExpandedNodeCount();
        try smokeClickId(runtime, "btn-prefab-remove-node");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugExpandedNodeCount() == expanded_before_remove - 1 and runtime.debugPrefabOverrideCountForNode(inst_b) == 1, "smoke: removal override hides prefab child");
        try smokeClickId(runtime, "prefab-override-row-0");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugExpandedNodeCount() == expanded_before_remove and runtime.debugPrefabOverrideCountForNode(inst_b) == 0, "smoke: override row reverts removal and restores child");

        // Added child on the instance, then delete it.
        const inst_b_root_row = runtime.debugExpandedNodeIndexByName(inst_b);
        try smokeClickId(runtime, try std.fmt.bufPrint(&row_buf, "node-row-{d}", .{inst_b_root_row}));
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-prefab-add-child");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Added child to prefab instance"), "smoke: Add Child authors added prefab child");
        try smokeExpect(runtime.debugExpandedNodeCount() == expanded_before_remove + 1 and runtime.debugPrefabOverrideCountForNode(inst_b) == 1, "smoke: added child expands under prefab instance");
        try smokeClickId(runtime, "btn-prefab-remove-node");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugExpandedNodeCount() == expanded_before_remove and runtime.debugPrefabOverrideCountForNode(inst_b) == 0, "smoke: deleting added child restores instance");

        // Local override survives source edit while unmodified children follow the source.
        try smokeClickId(runtime, try std.fmt.bufPrint(&child_row_buf, "node-row-{d}", .{inst_b_child_row}));
        _ = runtime.frame(0);
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "6");
        _ = runtime.frame(0);
        try smokeExpect(@abs(runtime.debugExpandedNodeX(runtime.debugExpandedNodeIndexByName(inst_b) + 1) - 6.0) < 0.001, "smoke: second instance local child override set");
        const inst_a_root_row = runtime.debugExpandedNodeIndexByName(inst_a);
        try smokeClickId(runtime, try std.fmt.bufPrint(&row_buf, "node-row-{d}", .{inst_a_root_row}));
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-prefab-edit-source");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Editing prefab source: door") and runtime.debugNodeCount() == 2, "smoke: Edit Source loads prefab source document");
        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, "node-row-1");
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedName(), "Panel"), "smoke: prefab source child selected for editing");
        try smokeClickId(runtime, "inp-x");
        smokeSelectAllAndType(runtime, "1");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "btn-prefab-finish-assets");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Finished prefab door"), "smoke: Finish Prefab Edit returns to scene");
        try smokeExpect(@abs(runtime.debugPrefabSourceNodeX("door", 1) - 1.0) < 0.001, "smoke: prefab source edited transform committed");
        const a_root = runtime.debugExpandedNodeIndexByName(inst_a);
        const b_root = runtime.debugExpandedNodeIndexByName(inst_b);
        try smokeExpect(a_root >= 0 and b_root >= 0, "smoke: placed instances remain after source edit");
        try smokeExpect(@abs(runtime.debugExpandedNodeX(a_root + 1) - (runtime.debugExpandedNodeX(a_root) + 1.0)) < 0.001, "smoke: unmodified prefab instance follows source edit");
        try smokeExpect(@abs(runtime.debugExpandedNodeX(b_root + 1) - 6.0) < 0.001 and runtime.debugPrefabOverrideCountForNode(inst_b) == 1, "smoke: local override survives prefab source edit");

        // Apply the surviving node override back into the prefab source.
        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, try std.fmt.bufPrint(&child_row_buf, "node-row-{d}", .{b_root + 1}));
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-prefab-apply-node");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Applied node override to prefab door"), "smoke: Apply Node writes override to prefab source");
        try smokeExpect(runtime.debugPrefabOverrideCountForNode(inst_b) == 0, "smoke: applied override is cleared from instance");
        try smokeExpect(@abs(runtime.debugPrefabSourceNodeX("door", 1) - (6.0 - runtime.debugExpandedNodeX(runtime.debugExpandedNodeIndexByName(inst_b)))) < 0.01, "smoke: prefab source adopts applied override value");
        try smokeExpect(@abs(runtime.debugExpandedNodeX(runtime.debugExpandedNodeIndexByName(inst_b) + 1) - 6.0) < 0.001, "smoke: resolved instance keeps applied value");

        // Revert to prefab clears a local override on the second instance.
        const b_root2 = runtime.debugExpandedNodeIndexByName(inst_b);
        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, try std.fmt.bufPrint(&row_buf, "node-row-{d}", .{b_root2}));
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-prefab-add-child");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPrefabOverrideCountForNode(inst_b) == 1, "smoke: instance has override before revert");
        try smokeClickId(runtime, try std.fmt.bufPrint(&row_buf, "node-row-{d}", .{runtime.debugExpandedNodeIndexByName(inst_b)}));
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-prefab-revert");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugPrefabOverrideCountForNode(inst_b) == 0, "smoke: Revert to Prefab clears all instance overrides and additions");

        // Unpack one instance and Break Link on another.
        const a_root2 = runtime.debugExpandedNodeIndexByName(inst_a);
        try smokeClickId(runtime, "tab-inspector");
        try smokeClickId(runtime, try std.fmt.bufPrint(&row_buf, "node-row-{d}", .{a_root2}));
        _ = runtime.frame(0);
        const doc_before_unpack = runtime.debugNodeCount();
        try smokeClickId(runtime, "btn-prefab-unpack");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Unpacked prefab"), "smoke: Unpack prefab bakes instance");
        try smokeExpect(runtime.debugNodeCount() == doc_before_unpack + 1 and !std.mem.eql(u8, runtime.debugSelectedKind(), "prefab_instance"), "smoke: unpacked prefab becomes ordinary nodes");
        const b_root3 = runtime.debugExpandedNodeIndexByName(inst_b);
        try smokeClickId(runtime, try std.fmt.bufPrint(&row_buf, "node-row-{d}", .{b_root3}));
        _ = runtime.frame(0);
        const source_count_before = runtime.debugPrefabSourceCount();
        try smokeClickId(runtime, "btn-prefab-break-link");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.startsWith(u8, runtime.debugStatus(), "Broke prefab link: created door_variant"), "smoke: Break Link creates independent prefab asset");
        try smokeExpect(runtime.debugPrefabSourceCount() == source_count_before + 1 and runtime.debugPrefabSourceStatus("door_variant") == 0, "smoke: break link registers variant source");
        try smokeExpect(std.mem.eql(u8, runtime.debugNodePrefabAssetName(runtime.debugNodeIndexByName(inst_b)), "door_variant"), "smoke: break link retargets instance");
        try smokeExpect(runtime.debugPrefabSourceNodeCount("door_variant") == 2 and runtime.debugPrefabOverrideCountForNode(inst_b) == 0, "smoke: break link bakes resolved tree into variant");

        // Missing and cyclic prefab references stay as unresolved placeholders and report validation errors.
        const orphan_id = loomis.Id.fromWords(0xD001, 9);
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = orphan_id,
            .parent = root_id,
            .name = "Orphan Prefab",
            .kind = .prefab_instance,
            .prefab_asset = "missing_prefab",
        });
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugExpandedNodeCount() > 0, "smoke: missing prefab expands to placeholder without dropping nodes");
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "btn-asset-validate");
        _ = runtime.frame(0);
        var saw_missing_prefab = false;
        {
            var issue: i32 = 0;
            while (issue < runtime.debugValidationIssueCount()) : (issue += 1) {
                if (std.mem.indexOf(u8, runtime.debugValidationMessage(issue), "prefab asset 'missing_prefab' is missing") != null) {
                    saw_missing_prefab = true;
                    break;
                }
            }
        }
        try smokeExpect(saw_missing_prefab, "smoke: validation reports missing prefab source");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);

        // Runtime prefab spawning from Luau: spawn a prefab, verify its authored components,
        // script, behavior parameters, and room-transition cleanup.
        try runtime.scripts.addDefinition("prefab_probe", "scripts/prefab_probe.luau",
            \\local M = {}
            \\function M.on_start(entity)
            \\  local x, _, _ = loomis.get_position3d(entity)
            \\  if x ~= nil and math.abs(x - 10) < 0.01 then
            \\    local tex = loomis.texture("tiles_png")
            \\    loomis.log("prefab_probe spawned x=10 tex_nonzero=" .. tostring(tex > 0))
            \\  end
            \\end
            \\return M
        );
        try runtime.scripts.addDefinition("prefab_spawner", "scripts/prefab_spawner.luau",
            \\local M = {}
            \\local spawned = 0
            \\local tick = 0
            \\function M.on_start(_entity)
            \\  spawned = loomis.spawn_prefab("door", 10, 2, 0)
            \\  local tex = loomis.texture("tiles_png")
            \\  local same = loomis.texture("assets/tiles.png")
            \\  local missing = loomis.texture("missing_texture")
            \\  loomis.log("prefab_spawner spawned=" .. tostring(spawned > 0) .. " tex=" .. tostring(tex > 0 and tex == same) .. " missing=" .. tostring(missing == 0))
            \\end
            \\function M.update(_entity, dt)
            \\  if dt <= 0 then return end
            \\  tick = tick + 1
            \\  if spawned == 0 then return end
            \\  if tick == 1 then
            \\    local x, _, _ = loomis.get_position3d(spawned)
            \\    loomis.log("prefab_spawner pos=" .. tostring(math.floor((x or -1) + 0.5)) .. " alive=" .. tostring(loomis.is_alive(spawned)))
            \\  elseif tick == 2 then
            \\    local ok = loomis.enter_room("level2", "start")
            \\    loomis.log("prefab_spawner enter_room=" .. tostring(ok))
            \\  elseif tick == 3 then
            \\    loomis.log("prefab_spawner after_transition alive=" .. tostring(loomis.is_alive(spawned)))
            \\  end
            \\end
            \\return M
        );
        runtime.scripts.validateAllDefinitions();
        if (runtime.project.findPrefab("door")) |source| {
            if (loomis.prefab.sourceRootNode(&source.document)) |source_root| {
                try source.document.setNodeScript(source_root.id, "prefab_probe");
            }
            source.dirty = true;
        }
        const spawner_id = loomis.Id.fromWords(0xD001, 10);
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = spawner_id,
            .parent = root_id,
            .name = "Spawner",
            .kind = .group,
            .script = "prefab_spawner",
        });
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
        _ = runtime.frame(0);
        {
            const spawner_node = runtime.state.document.findNodeConst(spawner_id) orelse return error.SmokeMissingElement;
            const script_index = runtime.scripts.definitionIndex("prefab_spawner") orelse return error.SmokeMissingElement;
            const script_def = runtime.scripts.definitionAt(script_index) orelse return error.SmokeMissingElement;
            try smokeExpect(script_def.valid and std.mem.eql(u8, spawner_node.script orelse "", "prefab_spawner"), "smoke: spawn_prefab test spawner node and script are authored");
        }
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0.1);
        try smokeExpect(runtime.debugPlaying(), "smoke: spawn_prefab play session starts");
        try smokeExpect(smokePlayLogContains(runtime, "prefab_spawner spawned=true tex=true missing=true"), "smoke: Luau spawn_prefab returns an entity and loomis.texture resolves asset IDs");
        try smokeExpect(smokePlayLogContains(runtime, "prefab_probe spawned x=10 tex_nonzero=true"), "smoke: spawned prefab script runs on_start");
        try smokeExpect(smokePlayLogContains(runtime, "prefab_spawner pos=10 alive=true"), "smoke: spawned prefab root is alive at the requested position");
        try smokeExpect(@abs(runtime.debugPlayEntityX("door") - 10.0) < 0.01, "smoke: spawned prefab root uses the placement transform");
        try smokeExpect(smokePlayEntityHasComponent(runtime, "door", "render.Transform3D"), "smoke: spawned prefab root carries authored components");
        try smokeExpect(@abs(runtime.debugPlayBehaviorParamNumber("door", "Pickup", "amount") - 1.0) < 0.001, "smoke: spawned prefab behavior binding uses prefab default params");
        try smokeExpect(@abs(runtime.debugPlayEntityY("door") - 3.0) < 0.01, "smoke: spawned prefab behavior updates the live entity");
        _ = runtime.frame(0.1);
        try smokeExpect(smokePlayLogContains(runtime, "prefab_spawner enter_room=true"), "smoke: Luau room transition queued after spawn");
        try smokeExpect(std.math.isNan(runtime.debugPlayEntityX("door")), "smoke: room transition despawns runtime-spawned prefab entities");
        _ = runtime.frame(0.1);
        try smokeExpect(smokePlayLogContains(runtime, "prefab_spawner after_transition alive=false"), "smoke: spawned prefab handle reports dead after room transition");
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugPlaying(), "smoke: spawn_prefab test leaves play cleanly");

        // Introduce a self-cycle in a prefab source; expansion/validation must terminate with a clear error.
        if (runtime.project.findPrefab("door")) |source| {
            try source.document.addNode(.{
                .id = loomis.Id.fromWords(0xD001, 0x77),
                .parent = loomis.Id.fromWords(0xD001, 1),
                .name = "Door Self Cycle",
                .kind = .prefab_instance,
                .prefab_asset = "door",
            });
            source.dirty = true;
        }
        runtime.asset_catalog_dirty = true;
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugExpandedNodeCount() > 0 and runtime.debugExpandedNodeCount() < 1000, "smoke: prefab cycle expands to bounded placeholder");
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "btn-asset-validate");
        _ = runtime.frame(0);
        var saw_cycle = false;
        {
            var issue: i32 = 0;
            while (issue < runtime.debugValidationIssueCount()) : (issue += 1) {
                if (std.mem.indexOf(u8, runtime.debugValidationMessage(issue), "prefab cycle detected") != null) {
                    saw_cycle = true;
                    break;
                }
            }
        }
        try smokeExpect(saw_cycle, "smoke: validation reports prefab cycle with explanation");

        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save-all");
        _ = runtime.frame(0);

        // Reusable 2D gameplay kit components on prefabs: character movement, health/
        // i-frames, hazard contact, pickup collection, and trigger events driven from Luau.
        {
            const actor_comps = [_]loomis.model.GeneratedComponent{
                try smokeMakeComponent(allocator, "gameplay.Character2D", &.{
                    .{ .field = "half_extents", .value = "0.3, 0.4" },
                    .{ .field = "move_speed", .value = "4" },
                    .{ .field = "acceleration", .value = "100" },
                    .{ .field = "friction", .value = "100" },
                    .{ .field = "gravity", .value = "0" },
                    .{ .field = "jump_speed", .value = "8" },
                    .{ .field = "collision_mask", .value = "65535" },
                    .{ .field = "tile_size", .value = "1" },
                }),
                try smokeMakeComponent(allocator, "gameplay.Health", &.{
                    .{ .field = "current", .value = "2" },
                    .{ .field = "max", .value = "2" },
                    .{ .field = "invulnerable_time", .value = "0.5" },
                }),
                try smokeMakeComponent(allocator, "gameplay.Hurtbox2D", &.{
                    .{ .field = "team", .value = "1" },
                    .{ .field = "half_extents", .value = "0.35, 0.45" },
                }),
                try smokeMakeComponent(allocator, "gameplay.Trigger", &.{
                    .{ .field = "id", .value = "zone" },
                    .{ .field = "once", .value = "true" },
                    .{ .field = "half_extents", .value = "1.5, 1.5" },
                }),
            };
            const pickup_comps = [_]loomis.model.GeneratedComponent{
                try smokeMakeComponent(allocator, "gameplay.Pickup", &.{
                    .{ .field = "kind", .value = "gem" },
                    .{ .field = "radius", .value = "0.8" },
                }),
            };
            const hazard_comps = [_]loomis.model.GeneratedComponent{
                try smokeMakeComponent(allocator, "gameplay.Hazard", &.{
                    .{ .field = "damage", .value = "1" },
                    .{ .field = "team", .value = "0" },
                    .{ .field = "half_extents", .value = "0.8, 0.8" },
                }),
            };
            _ = try runtime.project.addPrefabSource(try smokeMakeMarkerPrefab(allocator, "g2d_actor", .{ 0, 0, 0 }, &actor_comps));
            _ = try runtime.project.addPrefabSource(try smokeMakeMarkerPrefab(allocator, "g2d_pickup", .{ 0, 0, 0 }, &pickup_comps));
            _ = try runtime.project.addPrefabSource(try smokeMakeMarkerPrefab(allocator, "g2d_hazard", .{ 0, 0, 0 }, &hazard_comps));
            try runtime.scripts.addDefinition("g2d_test", "scripts/g2d_test.luau",
                \\local M = {}
                \\local actor = 0
                \\local ticks = 0
                \\function M.on_start(_entity)
                \\  loomis.on("pickup.collected", function(kind) loomis.log("g2d pickup=" .. tostring(kind)) end)
                \\  loomis.on("trigger.entered", function(id) loomis.log("g2d trigger=" .. tostring(id)) end)
                \\  loomis.on("gameplay.hit", function(target) loomis.log("g2d hit=" .. tostring(target > 0)) end)
                \\  actor = loomis.spawn_prefab("g2d_actor", 20, 5, 0)
                \\  loomis.spawn_prefab("g2d_pickup", 20.4, 5, 0)
                \\  loomis.spawn_prefab("g2d_hazard", 20, 5, 0)
                \\  loomis.set_field(actor, "gameplay.Character2D", "input_x", 1)
                \\  loomis.log("g2d spawned=" .. tostring(actor > 0))
                \\end
                \\function M.update(_entity, dt)
                \\  if dt <= 0 then return end
                \\  ticks = ticks + 1
                \\  if ticks == 1 or ticks == 2 then
                \\    local x = loomis.get_position2d(actor)
                \\    local hp = loomis.get_field(actor, "gameplay.Health", "current")
                \\    loomis.log(string.format("g2d tick%d x=%.2f hp=%s", ticks, x or -1, tostring(hp)))
                \\  end
                \\end
                \\return M
            );
            runtime.scripts.validateAllDefinitions();
            try runtime.state.document.setNodeScript(spawner_id, "g2d_test");
            runtime.ui_model_dirty = true;
            runtime.redraw_requested = true;
            _ = runtime.frame(0);
            try smokeClickId(runtime, "btn-play");
            _ = runtime.frame(0.1);
            _ = runtime.frame(0.1);
            try smokeExpect(smokePlayLogContains(runtime, "g2d spawned=true"), "smoke: gameplay2d prefabs spawn through Luau");
            try smokeExpect(smokePlayLogContains(runtime, "g2d tick1 x=20.00 hp=2"), "smoke: Character2D starts at authored prefab position with Health");
            try smokeExpect(smokePlayLogContains(runtime, "g2d tick2 x=20.20 hp=1"), "smoke: Character2D movement and Hazard contact damage step host-side");
            try smokeExpect(smokePlayLogContains(runtime, "g2d pickup=gem"), "smoke: Pickup overlap emits pickup.collected and consumes");
            try smokeExpect(smokePlayLogContains(runtime, "g2d trigger=zone"), "smoke: Trigger overlap emits trigger.entered");
            try smokeExpect(smokePlayLogContains(runtime, "g2d hit=true"), "smoke: hitbox/hazard damage emits gameplay.hit");
            try smokeClickId(runtime, "btn-play");
            _ = runtime.frame(0);
        }

        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: phase5 scenario restores original project");
        _ = runtime.frame(0);
    }

    // Phase 6: typed data assets, searchable/editable tables, typed reference picker,
    // validation, and project scenarios (same runner shown in the editor Data panel).
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-phase6";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        runtime.setDiskIo(io);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: phase6 temp project opens");
        _ = runtime.frame(0);

        try smokeExpect(runtime.debugDataSchemaCount() == 1 and runtime.debugDataTableCount() == 1, "smoke: data schema and table load from manifest");
        try smokeExpect(std.mem.eql(u8, runtime.debugDataTableName(0), "items") and runtime.debugDataRecordCountForTable("items") == 2, "smoke: data table exposes stable records");
        try smokeExpect(std.mem.eql(u8, runtime.debugDataTableStatus("items"), "ok"), "smoke: data table parses cleanly");
        try smokeExpect(runtime.debugScenarioCount() == 2 and std.mem.eql(u8, runtime.debugScenarioName(0), "pickup_flow") and std.mem.eql(u8, runtime.debugScenarioStatus(0), "ok"), "smoke: project scenarios load and parse");

        // Data panel: table selection, searchable records, form view, field editing, undo, unknown field preservation.
        try smokeClickId(runtime, "tab-data");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugActiveDataTable().len == 5 and std.mem.eql(u8, runtime.debugActiveDataTable(), "items"), "smoke: Data panel selects the first table");
        try smokeExpect(runtime.debugDataRecordVisibleCount() == 2, "smoke: Data panel lists all records");
        try smokeExpect(runtime.debugUiRect("data-table-0") != null and runtime.debugUiRect("data-table-info") != null, "smoke: Data panel shows table and schema metadata");
        try smokeClickId(runtime, "data-record-search");
        smokeSelectAllAndType(runtime, "sword");
        try smokeExpect(runtime.debugDataRecordVisibleCount() == 1, "smoke: data record search filters records");
        try smokeClickId(runtime, "btn-data-clear-search");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugDataRecordVisibleCount() == 2, "smoke: clearing data search restores records");
        try smokeClickId(runtime, "data-record-row-0");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugSelectedDataRecordId(), "health_pack"), "smoke: selecting a data record shows its form");
        try smokeExpect(std.mem.eql(u8, runtime.debugDataFieldDisplayValue(0), "\"Health Kit\"") and std.mem.eql(u8, runtime.debugDataFieldDisplayValue(1), "5"), "smoke: data form resolves typed field view");
        try smokeExpect(runtime.debugUiRect("data-field-1") != null and runtime.debugUiRect("data-field-4") != null, "smoke: data form exposes known and unknown fields");
        try smokeClickId(runtime, "data-field-1");
        smokeSelectAllAndType(runtime, "7");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugDataRecordFieldText("items", "health_pack", "energy"), "7"), "smoke: editing a data field updates the record");
        try smokeExpect(runtime.debugDataTableSourceContribution("items", "field.future_flag = raw_new_value"), "smoke: editing a data field preserves unknown fields");
        try smokeExpect(runtime.debugDataDirtyCount() > 0, "smoke: data edit marks the project session dirty");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugDataRecordFieldText("items", "health_pack", "energy"), "5"), "smoke: data field edit participates in undo history");

        // Invalid data is preserved and diagnosed before Play.
        try smokeClickId(runtime, "data-field-1");
        smokeSelectAllAndType(runtime, "not_a_number");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugDataRecordFieldText("items", "health_pack", "energy"), "not_a_number"), "smoke: invalid data field text is kept verbatim");
        try smokeExpect(runtime.debugDataFieldInvalid(1), "smoke: data form marks invalid fields");
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "btn-asset-validate");
        _ = runtime.frame(0);
        var saw_data_validation = false;
        {
            var issue: i32 = 0;
            while (issue < runtime.debugValidationIssueCount()) : (issue += 1) {
                if (std.mem.indexOf(u8, runtime.debugValidationMessage(issue), "invalid for schema 'item'") != null) {
                    saw_data_validation = true;
                    break;
                }
            }
        }
        try smokeExpect(saw_data_validation, "smoke: project validation reports invalid typed data values");
        try smokeClickId(runtime, "tab-data");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugDataRecordFieldText("items", "health_pack", "energy"), "5") and !runtime.debugDataFieldInvalid(1), "smoke: undo restores valid data after a failed edit");

        // Add and delete records, then save/reload to prove stable on-disk round trip.
        try smokeClickId(runtime, "data-new-record");
        smokeSelectAllAndType(runtime, "elixir");
        try smokeClickId(runtime, "btn-data-add-record");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugDataRecordCountForTable("items") == 3 and std.mem.eql(u8, runtime.debugSelectedDataRecordId(), "elixir"), "smoke: Add creates a record with the typed schema defaults");
        try smokeClickId(runtime, "btn-data-delete-record");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugDataRecordCountForTable("items") == 2 and runtime.debugSelectedDataRecordId().len == 0, "smoke: Delete removes the selected record");
        try smokeClickId(runtime, "data-record-row-0");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "data-field-1");
        smokeSelectAllAndType(runtime, "7");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: phase6 temp project reopens after data save");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.eql(u8, runtime.debugDataRecordFieldText("items", "health_pack", "energy"), "7"), "smoke: saved data record reloads from disk");
        try smokeExpect(runtime.debugDataTableSourceContribution("items", "field.future_flag = raw_new_value"), "smoke: saved data keeps unknown fields");

        // Typed component reference picker: add data.RecordRef to Coin and pick a record.
        const coin_id = blk: {
            for (runtime.state.document.nodes.items) |node| {
                if (std.mem.eql(u8, node.name, "Coin")) break :blk node.id;
            }
            return error.SmokeMissingElement;
        };
        var schema_bytes: [128]u8 = @splat(0);
        @memcpy(schema_bytes[0..4], "item");
        var record_bytes: [128]u8 = @splat(0);
        const data_fields = [_]loomis.model.FieldValue{
            .{ .name = "schema", .value = .{ .bytes = schema_bytes[0..] } },
            .{ .name = "record", .value = .{ .bytes = record_bytes[0..] } },
        };
        const data_components = [_]loomis.model.GeneratedComponent{
            .{ .name = "data.RecordRef", .fields = &data_fields },
        };
        try smokeExpect(try runtime.state.addNodeComponent(coin_id, data_components[0]), "smoke: data.RecordRef component added for typed picker");
        try smokeExpect(try runtime.state.addNodeBehavior(coin_id, "Pickup"), "smoke: Pickup attached for data parameter picker");
        try smokeExpect(runtime.state.selectNode(coin_id), "smoke: Coin selected for data picker");
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
        _ = runtime.frame(0);
        try smokeClickId(runtime, "tab-inspector");
        _ = runtime.frame(0);
        const data_ref_schema = runtime.debugComponentSchemaIndex("data.RecordRef");
        try smokeExpect(data_ref_schema >= 0, "smoke: data.RecordRef schema is inspectable");
        var data_pick_key_buffer: [64]u8 = undefined;
        const data_pick_key = try std.fmt.bufPrint(&data_pick_key_buffer, "cf-data-pick-{d}-1", .{data_ref_schema});
        try smokeClickId(runtime, data_pick_key);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugDataPickerOpen() and runtime.debugUiRect("data-picker-panel") != null, "smoke: data-reference field opens typed record picker");
        try smokeExpect(runtime.debugDataPickerRecordCount() == 2, "smoke: typed record picker lists schema records");
        try smokeExpect(std.mem.eql(u8, runtime.debugDataPickerRecordId(0), "health_pack") and std.mem.eql(u8, runtime.debugDataPickerRecordId(1), "sword"), "smoke: typed record picker exposes stable record IDs");
        try smokeClickId(runtime, "data-picker-row-1");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugDataPickerOpen(), "smoke: picking a record closes the data picker");
        var picked_record: []const u8 = "";
        if (runtime.state.document.findNodeComponentConst(coin_id, "data.RecordRef")) |component_value| {
            for (component_value.fields) |field| {
                if (std.mem.eql(u8, field.name, "record") and field.value == .bytes) {
                    picked_record = std.mem.sliceTo(field.value.bytes, 0);
                }
            }
        }
        try smokeExpect(std.mem.eql(u8, picked_record, "sword"), "smoke: typed record picker writes the selected record ID");

        // Behavior data parameter picker: Pickup declares `use_item` referencing schema `item`.
        var data_pickup_schema: i32 = -1;
        {
            var behavior_index: i32 = 0;
            while (behavior_index < runtime.debugBehaviorEntryCount()) : (behavior_index += 1) {
                if (std.mem.eql(u8, runtime.debugBehaviorEntryName(behavior_index), "Pickup") and runtime.debugBehaviorEntryAttached(behavior_index)) {
                    data_pickup_schema = runtime.debugBehaviorSchemaIndex(behavior_index);
                    break;
                }
            }
        }
        try smokeExpect(data_pickup_schema >= 0, "smoke: Pickup data parameter schema exposed");
        var behavior_pick_key_buffer: [64]u8 = undefined;
        const behavior_pick_key = try std.fmt.bufPrint(&behavior_pick_key_buffer, "cf-data-pick-{d}-2", .{data_pickup_schema});
        try smokeClickId(runtime, behavior_pick_key);
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugDataPickerOpen() and runtime.debugDataPickerRecordCount() == 2, "smoke: behavior data parameter opens typed record picker");
        try smokeClickId(runtime, "data-picker-row-1");
        _ = runtime.frame(0);
        var authored_behavior_item: []const u8 = "";
        if (runtime.state.document.findBehaviorConst(coin_id, "Pickup")) |attachment| {
            for (attachment.params) |param| {
                if (std.mem.eql(u8, param.name, "use_item") and param.value == .bytes) authored_behavior_item = param.value.bytes;
            }
        }
        try smokeExpect(std.mem.eql(u8, authored_behavior_item, "sword"), "smoke: behavior data parameter stores selected record ID");
        try smokeExpect(runtime.debugUiRect("btn-undo") != null, "smoke: data picker assignment stays in shared history");
        try smokeClickId(runtime, "btn-undo");
        _ = runtime.frame(0);

        // Project scenarios: run all through the Data panel, then verify failure output and step detail.
        try smokeClickId(runtime, "tab-data");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugUiRect("scenario-row-0") != null and runtime.debugUiRect("scenario-row-1") != null, "smoke: Data panel lists project scenarios");
        try smokeClickId(runtime, "btn-run-scenarios");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugScenarioRan() and runtime.debugScenarioPassed() == 2 and runtime.debugScenarioFailed() == 0, "smoke: Run All executes project scenarios in the editor");
        try smokeExpect(std.mem.indexOf(u8, runtime.debugScenarioReport(), "[PASS] pickup_flow") != null and std.mem.indexOf(u8, runtime.debugScenarioReport(), "[PASS] ui_click_flow") != null, "smoke: scenario report lists passing scenarios");
        try smokeExpect(std.mem.indexOf(u8, runtime.debugScenarioReport(), "pickup_flow") != null, "smoke: scenario report names executed scenarios");
        try smokeExpect(runtime.debugUiRect("scenario-status") != null, "smoke: scenario summary appears in the Data panel");
        const scenario_asset = runtime.project.findScenario("pickup_flow") orelse return error.SmokeMissingElement;
        const scenario_original = try allocator.dupe(u8, scenario_asset.source);
        defer allocator.free(scenario_original);
        try scenario_asset.replaceBytes(
            \\loomis_scenario = 1
            \\name = pickup_flow
            \\scene = scenes/level2.scene
            \\steps = 1
            \\assert_param = Pillar | Pickup | amount | 99
            \\
        , true);
        runtime.debugRunScenario(0);
        try smokeExpect(runtime.debugScenarioFailed() == 1 and std.mem.indexOf(u8, runtime.debugScenarioReport(), "[FAIL] pickup_flow") != null and std.mem.indexOf(u8, runtime.debugScenarioReport(), "step 2: expected Pickup.amount = 99") != null, "smoke: failing scenario reports step, assertion, and actual value");
        try scenario_asset.replaceBytes(scenario_original, false);
        _ = runtime.frame(0);
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save-all");
        _ = runtime.frame(0);

        // Missing data/scenario files and malformed scenarios report validation diagnostics on load.
        const missing_dir = ".zig-cache/tmp/loomis-editor-smoke-phase6-missing";
        defer std.Io.Dir.cwd().deleteTree(io, missing_dir) catch {};
        try smokeCopyTree(io, allocator, original_project_dir, missing_dir);
        const manifest_path = try std.fs.path.join(allocator, &.{ missing_dir, "loomis.project" });
        defer allocator.free(manifest_path);
        const base_manifest = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path, allocator, .limited(1024 * 1024));
        defer allocator.free(base_manifest);
        const extended_manifest = try std.fmt.allocPrint(allocator, "{s}\ndataschema = ghost_schema = data/ghost.ldschema\ndata = ghost = data/ghost.ldata\nscenario = bad = scenarios/bad.lscenario\n", .{base_manifest});
        defer allocator.free(extended_manifest);
        try std.Io.Dir.cwd().createDirPath(io, try std.fs.path.join(allocator, &.{ missing_dir, "scenarios" }));
        const bad_scenario_path = try std.fs.path.join(allocator, &.{ missing_dir, "scenarios/bad.lscenario" });
        defer allocator.free(bad_scenario_path);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = bad_scenario_path, .data = "loomis_scenario = 1\nname = bad\nunknown = fail\n" });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = manifest_path, .data = extended_manifest });
        try smokeExpect(runtime.openProjectDirectory(missing_dir), "smoke: phase6 missing-asset project opens");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "tab-assets");
        try smokeClickId(runtime, "btn-asset-validate");
        _ = runtime.frame(0);
        var saw_missing_schema = false;
        var saw_missing_table = false;
        var saw_bad_scenario = false;
        {
            var issue: i32 = 0;
            while (issue < runtime.debugValidationIssueCount()) : (issue += 1) {
                const message = runtime.debugValidationMessage(issue);
                if (std.mem.indexOf(u8, message, "data schema 'ghost_schema' is missing") != null) saw_missing_schema = true;
                if (std.mem.indexOf(u8, message, "data table 'ghost' is missing") != null) saw_missing_table = true;
                if (std.mem.indexOf(u8, message, "scenario 'bad' is malformed") != null) saw_bad_scenario = true;
            }
        }
        try smokeExpect(saw_missing_schema and saw_missing_table and saw_bad_scenario, "smoke: validation reports missing data assets and malformed scenarios");

        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: phase6 scenario restores original project");
        _ = runtime.frame(0);
    }

    // Phase 7: cooked pack loading, baked fonts, incremental cook cache, and compatibility.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-phase7";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        runtime.setDiskIo(io);

        const cwd = std.Io.Dir.cwd();
        const manifest_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "loomis.project" });
        defer allocator.free(manifest_path);
        const pack_path = try std.fs.path.join(allocator, &.{ temp_project_dir, ".loomis/cooked.lmpack" });
        defer allocator.free(pack_path);
        const cook_stats = try loomis.assets.project_cook.cookProject(io, allocator, temp_project_dir, pack_path, .{});
        try smokeExpect(cook_stats.fonts == 1 and cook_stats.textures == 2 and cook_stats.meshes == 1 and cook_stats.audios == 1 and cook_stats.scripts == 3 and cook_stats.cooked == 8 and cook_stats.reused == 0, "smoke: project cook bakes textures, meshes, audio, scripts, and fonts");
        const first_pack = try cwd.readFileAlloc(io, pack_path, allocator, .limited(128 * 1024 * 1024));
        defer allocator.free(first_pack);
        const cached_stats = try loomis.assets.project_cook.cookProject(io, allocator, temp_project_dir, pack_path, .{});
        try smokeExpect(cached_stats.reused == 8 and cached_stats.cooked == 0, "smoke: incremental cook reuses every unchanged asset");
        const second_pack = try cwd.readFileAlloc(io, pack_path, allocator, .limited(128 * 1024 * 1024));
        defer allocator.free(second_pack);
        try smokeExpect(std.mem.eql(u8, first_pack, second_pack), "smoke: incremental pack bytes match cold cook");

        var decoded_pack = try loomis.assets.AssetPack.decode(allocator, first_pack);
        defer decoded_pack.deinit();
        const directory = try loomis.assets.pack.PackDirectory.open(first_pack);
        try smokeExpect(directory.section(.fonts) != null and directory.section(.textures) != null, "smoke: cooked pack exposes section directory");
        const baked_font = decoded_pack.findFont("ui") orelse return error.SmokeMissingElement;
        try smokeExpect(baked_font.sizes.len == 5 and baked_font.glyphs.len > 100 and baked_font.pages.len >= 1, "smoke: cooked pack contains baked font metrics, glyphs, and atlas pages");
        try smokeExpect(baked_font.findGlyph(16, 'A') != null and baked_font.findGlyph(32, 'A') != null, "smoke: baked font exposes expected raster sizes");

        // Mutate sources after cooking: opening with the pack must use packed assets.
        const temp_script_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "scripts/jelly.luau" });
        defer allocator.free(temp_script_path);
        try cwd.writeFile(io, .{ .sub_path = temp_script_path, .data = "return { update = function(entity, dt) end } -- modified-source\n" });
        const temp_texture_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "assets/reference.ppm" });
        defer allocator.free(temp_texture_path);
        try cwd.writeFile(io, .{ .sub_path = temp_texture_path, .data = "" });

        try smokeExpect(runtime.openProjectDirectoryWithPack(temp_project_dir, first_pack), "smoke: phase7 project opens with cooked pack");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugCookedPackLoaded() and runtime.debugCookedPackTextureCount() == 2 and runtime.debugCookedPackMeshCount() == 1, "smoke: cooked pack records load into project runtime");
        try smokeExpect(runtime.debugCookedPackAudioCount() == 1 and runtime.debugCookedPackScriptCount() == 3 and runtime.debugCookedPackFontCount() == 1 and std.mem.eql(u8, runtime.debugCookedPackFontName(0), "ui"), "smoke: cooked pack loads audio, scripts, and fonts");
        try smokeExpect(runtime.debugTextureWidth("reference") == 160 and std.mem.eql(u8, runtime.debugTextureSourceKind("reference"), "pack"), "smoke: cooked pack texture overrides missing source");
        const packed_script = runtime.scripts.scriptSource("jelly") orelse "";
        try smokeExpect(std.mem.indexOf(u8, packed_script, "Demo play-mode script") != null and std.mem.indexOf(u8, packed_script, "modified-source") == null, "smoke: cooked pack script overrides modified source");
        try smokeExpect(!runtime.debugDirty(), "smoke: opening with a cooked pack leaves project clean");

        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: phase7 source project reopens without pack");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.debugCookedPackLoaded() and runtime.debugTextureWidth("reference") < 0, "smoke: source load is used without a cooked pack");
        const source_script = runtime.scripts.scriptSource("jelly") orelse "";
        try smokeExpect(std.mem.indexOf(u8, source_script, "modified-source") != null, "smoke: source script is used without a cooked pack");

        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: phase7 scenario restores original project");
        _ = runtime.frame(0);
    }

    // Phase 7: collision components, ray/overlap queries, and the script character controller.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-collision";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        runtime.setDiskIo(io);
        const cwd = std.Io.Dir.cwd();
        const manifest_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "loomis.project" });
        defer allocator.free(manifest_path);
        const base_manifest = try cwd.readFileAlloc(io, manifest_path, allocator, .limited(1024 * 1024));
        defer allocator.free(base_manifest);
        const extended_manifest = try std.fmt.allocPrint(allocator, "{s}\nscript = collision_probe = scripts/collision_probe.luau\n", .{base_manifest});
        defer allocator.free(extended_manifest);
        try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = extended_manifest });
        const probe_script =
            \\return loomis.behavior {
            \\  name = "CollisionProbe",
            \\  update = function(self, _dt)
            \\    if moved then return end
            \\    moved = true
            \\    local hit = loomis.raycast3d(96, 50, 50, 1, 0, 0, 20, 1)
            \\    if hit then
            \\      loomis.log("raycast=" .. tostring(hit.kind) .. " d=" .. string.format("%.2f", hit.distance))
            \\    else
            \\      loomis.log("raycast=none")
            \\    end
            \\    local around = loomis.overlap_sphere3d(101, 50, 50, 0.75, 1)
            \\    loomis.log("overlap=" .. tostring(#around))
            \\    local result = loomis.move_and_slide(self.entity, 5, 0, 0)
            \\    if result then
            \\      loomis.log(string.format("slide x=%.2f collided=%s hits=%d posx=%.2f", result.position.x, tostring(result.collided), result.hits, result.position.x))
            \\    else
            \\      loomis.log("slide=none")
            \\    end
            \\  end,
            \\}
        ;
        const probe_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "scripts/collision_probe.luau" });
        defer allocator.free(probe_path);
        try cwd.writeFile(io, .{ .sub_path = probe_path, .data = probe_script });
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: collision temp project opens");
        _ = runtime.frame(0);

        const root_id = runtime.state.document.nodes.items[0].id;
        const wall_id = loomis.Id.fromWords(0xC011, 1);
        const player_id = loomis.Id.fromWords(0xC011, 2);
        const light_id = loomis.Id.fromWords(0xC011, 3);
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = wall_id,
            .parent = root_id,
            .name = "Collision Wall",
            .kind = .group,
            .transform = .{ .position = .{ 102, 50, 50 } },
        });
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = player_id,
            .parent = root_id,
            .name = "Collision Player",
            .kind = .group,
            .transform = .{ .position = .{ 97, 51, 50 } },
        });
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = light_id,
            .parent = root_id,
            .name = "Collision Light",
            .kind = .group,
            .transform = .{ .position = .{ 100, 54, 50 } },
        });
        const box_spec = blk_spec: {
            for (&loomis.editor.component_schema.components) |*spec| {
                if (std.mem.eql(u8, spec.name, "collision.Box3D")) break :blk_spec spec;
            }
            return error.SmokeMissingElement;
        };
        const char_spec = blk_spec: {
            for (&loomis.editor.component_schema.components) |*spec| {
                if (std.mem.eql(u8, spec.name, "collision.Character3D")) break :blk_spec spec;
            }
            return error.SmokeMissingElement;
        };
        const material_spec = blk_spec: {
            for (&loomis.editor.component_schema.components) |*spec| {
                if (std.mem.eql(u8, spec.name, "render.Material3D")) break :blk_spec spec;
            }
            return error.SmokeMissingElement;
        };
        const light_spec = blk_spec: {
            for (&loomis.editor.component_schema.components) |*spec| {
                if (std.mem.eql(u8, spec.name, "render.Light3D")) break :blk_spec spec;
            }
            return error.SmokeMissingElement;
        };
        var box_component = try loomis.editor.component_schema.makeDefaultComponent(allocator, box_spec);
        defer loomis.editor.component_schema.freeGeneratedComponent(allocator, &box_component);
        var char_component = try loomis.editor.component_schema.makeDefaultComponent(allocator, char_spec);
        defer loomis.editor.component_schema.freeGeneratedComponent(allocator, &char_component);
        var material_component = try loomis.editor.component_schema.makeDefaultComponent(allocator, material_spec);
        defer loomis.editor.component_schema.freeGeneratedComponent(allocator, &material_component);
        var light_component = try loomis.editor.component_schema.makeDefaultComponent(allocator, light_spec);
        defer loomis.editor.component_schema.freeGeneratedComponent(allocator, &light_component);
        try smokeExpect(try runtime.state.addNodeComponent(wall_id, box_component), "smoke: collision wall accepts Box3D component");
        try smokeExpect(try runtime.state.addNodeComponent(player_id, char_component), "smoke: collision player accepts Character3D component");
        try smokeExpect(try runtime.state.addNodeComponent(player_id, material_component), "smoke: render.Material3D component added to authored scene");
        try smokeExpect(try runtime.state.addNodeComponent(light_id, light_component), "smoke: render.Light3D component added to authored scene");
        try smokeExpect(try runtime.state.addNodeBehavior(player_id, "CollisionProbe"), "smoke: collision probe behavior attached");
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
        _ = runtime.frame(0);
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-play");
        _ = runtime.frame(0.1);
        var saw_raycast = false;
        var saw_overlap = false;
        var saw_slide = false;
        {
            var log_index: usize = 0;
            while (log_index < runtime.scripts.logCount()) : (log_index += 1) {
                const entry = runtime.scripts.logAt(log_index) orelse continue;
                if (std.mem.indexOf(u8, entry.message, "raycast=box") != null and std.mem.indexOf(u8, entry.message, "d=5.50") != null) saw_raycast = true;
                if (std.mem.indexOf(u8, entry.message, "overlap=1") != null) saw_overlap = true;
                if (std.mem.indexOf(u8, entry.message, "slide x=101.10 collided=true hits=1") != null) saw_slide = true;
            }
        }
        try smokeExpect(saw_raycast, "smoke: Lua raycast3d hits box collider at expected distance");
        try smokeExpect(saw_overlap, "smoke: Lua overlap_sphere3d finds box collider");
        try smokeExpect(saw_slide, "smoke: Lua move_and_slide slides the character into the wall");
        try smokeClickId(runtime, "btn-play");
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: collision temp project reopens after lighting/material save");
        _ = runtime.frame(0);
        try smokeExpect(runtime.state.document.findNodeComponentConst(player_id, "render.Material3D") != null and runtime.state.document.findNodeComponentConst(light_id, "render.Light3D") != null, "smoke: material and light components round-trip through scene save");
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: collision scenario restores original project");
        _ = runtime.frame(0);
    }

    // Phase 7: basic animation clips and the ECS animator component.
    {
        const io = runtime.process_io orelse return error.SmokeMissingIo;
        const allocator = std.heap.page_allocator;
        const original_project_dir = try allocator.dupe(u8, runtime.project.project_dir orelse return error.SmokeMissingProjectDir);
        defer allocator.free(original_project_dir);
        const temp_project_dir = ".zig-cache/tmp/loomis-editor-smoke-animation";
        defer std.Io.Dir.cwd().deleteTree(io, temp_project_dir) catch {};
        const saved_io = runtime.io;
        defer runtime.setDiskIo(saved_io);
        try smokeCopyTree(io, allocator, original_project_dir, temp_project_dir);
        runtime.setDiskIo(io);
        const cwd = std.Io.Dir.cwd();
        const manifest_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "loomis.project" });
        defer allocator.free(manifest_path);
        const base_manifest = try cwd.readFileAlloc(io, manifest_path, allocator, .limited(1024 * 1024));
        defer allocator.free(base_manifest);
        const extended_manifest = try std.fmt.allocPrint(allocator, "{s}\nanimation = bob = animations/bob.lanim\nanimation = hero_walk = animations/hero_walk.lanim\ninput_action = move_left = A, left\ninput_action = jump = space\n", .{base_manifest});
        defer allocator.free(extended_manifest);
        try cwd.writeFile(io, .{ .sub_path = manifest_path, .data = extended_manifest });
        try cwd.createDirPath(io, try std.fs.path.join(allocator, &.{ temp_project_dir, "animations" }));
        const animation_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "animations/bob.lanim" });
        defer allocator.free(animation_path);
        const animation_source =
            \\loomis_animation = 1
            \\name = bob
            \\duration = 1
            \\track = position | @self | linear
            \\key = 0 | 0, 0, 0
            \\key = 1 | 0, 2, 0
        ;
        try cwd.writeFile(io, .{ .sub_path = animation_path, .data = animation_source });
        const sprite_animation_path = try std.fs.path.join(allocator, &.{ temp_project_dir, "animations/hero_walk.lanim" });
        defer allocator.free(sprite_animation_path);
        const sprite_animation_source =
            \\loomis_animation = 2
            \\name = hero_walk
            \\kind = sprite
            \\sheet = 4, 1
            \\loop = true
            \\texture = hero_base
            \\frame = 0 | 0.125
            \\frame = 1 | 0.125
            \\frame = 2 | 0.125
            \\frame = 3 | 0.125
        ;
        try cwd.writeFile(io, .{ .sub_path = sprite_animation_path, .data = sprite_animation_source });
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: animation temp project opens");
        _ = runtime.frame(0);
        try smokeExpect(runtime.project.findAnimationConst("bob") != null and runtime.project.findAnimationConst("bob").?.status == .ok, "smoke: animation clip loads from manifest");
        {
            const sprite_asset = runtime.project.findAnimationConst("hero_walk") orelse return error.SmokeMissingElement;
            try smokeExpect(sprite_asset.status == .ok and sprite_asset.clip != null and sprite_asset.clip.?.kind == .sprite and sprite_asset.clip.?.frames.len == 4, "smoke: v2 sprite flipbook clip loads with frames");
            try smokeExpect(runtime.project.manifest.input_actions.items.len == 2 and std.mem.eql(u8, runtime.project.manifest.input_actions.items[0].name, "move_left") and runtime.project.manifest.input_actions.items[0].keys.len == 2, "smoke: named input actions load from manifest");
        }

        // Data panel: flipbook clip authoring and named input action authoring.
        try smokeClickId(runtime, "tab-data");
        _ = runtime.frame(0);
        try smokeExpect(runtime.debugUiRect("animation-0") != null and runtime.debugUiRect("animation-1") != null, "smoke: Data panel lists authored animation clips");
        try smokeClickId(runtime, "animation-1");
        _ = runtime.frame(0);
        try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "hero_walk") != null, "smoke: selecting a sprite clip updates animation editor");
        try smokeExpect(runtime.debugUiRect("animation-sheet") != null and runtime.debugUiRect("animation-frame-0-cell") != null and runtime.debugUiRect("animation-timeline") != null, "smoke: sprite clip shows sheet, frame timeline, and frame rows");
        try smokeExpect(runtime.debugUiRect("btn-animation-cells") != null, "smoke: sprite clip exposes explicit cell layout toggle");
        try smokeClickId(runtime, "animation-texture");
        smokeSelectAllAndType(runtime, "tiles_png");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "btn-animation-cells");
        _ = runtime.frame(0);
        {
            const clip_opt = (runtime.project.findAnimationConst("hero_walk") orelse return error.SmokeMissingElement).clip;
            const layout = if (clip_opt) |clip| clip.cell_layout else null;
            try smokeExpect(layout != null and layout.?.cell_width == 192 and layout.?.cell_height == 256 and layout.?.gap == 0, "smoke: explicit cell layout derives initial pixel cells from the loaded texture");
            try smokeExpect(runtime.debugUiRect("animation-cell-origin") != null and runtime.debugUiRect("animation-cell-size") != null and runtime.debugUiRect("animation-cell-gap") != null and runtime.debugUiRect("animation-sheet-size") != null, "smoke: explicit cell layout shows origin, size, gap, and live texture size");
        }
        try smokeClickId(runtime, "animation-cell-size");
        smokeSelectAllAndType(runtime, "100, 100");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "animation-cell-gap");
        smokeSelectAllAndType(runtime, "2");
        _ = runtime.frame(0);
        {
            const clip_opt = (runtime.project.findAnimationConst("hero_walk") orelse return error.SmokeMissingElement).clip;
            const layout = if (clip_opt) |clip| clip.cell_layout else null;
            try smokeExpect(layout != null and layout.?.cell_width == 100 and layout.?.cell_height == 100 and layout.?.gap == 2, "smoke: editing explicit cell size and gap updates the clip");
            const source = (runtime.project.findAnimationConst("hero_walk") orelse return error.SmokeMissingElement).source;
            try smokeExpect(std.mem.startsWith(u8, source, "loomis_animation = 3\n") and std.mem.indexOf(u8, source, "cell_gap = 2\n") != null, "smoke: explicit cell layout writes version 3 geometry");
        }
        try smokeClickId(runtime, "btn-animation-cells");
        _ = runtime.frame(0);
        try smokeExpect((runtime.project.findAnimationConst("hero_walk") orelse return error.SmokeMissingElement).clip.?.cell_layout != null and std.mem.indexOf(u8, runtime.debugStatus(), "again") != null, "smoke: discarding a non-uniform cell layout requires confirmation");
        try smokeClickId(runtime, "btn-animation-cells");
        _ = runtime.frame(0);
        try smokeExpect((runtime.project.findAnimationConst("hero_walk") orelse return error.SmokeMissingElement).clip.?.cell_layout == null, "smoke: confirmed discard returns the clip to a uniform grid");
        try smokeClickId(runtime, "animation-fps");
        smokeSelectAllAndType(runtime, "10");
        _ = runtime.frame(0);
        {
            const clip_opt = (runtime.project.findAnimationConst("hero_walk") orelse return error.SmokeMissingElement).clip;
            try smokeExpect(clip_opt != null and @abs(clip_opt.?.frames[0].hold - 0.1) < 0.001, "smoke: editing animation FPS rewrites frame holds");
        }
        try smokeClickId(runtime, "btn-animation-add-frame");
        _ = runtime.frame(0);
        try smokeExpect(runtime.project.findAnimationConst("hero_walk").?.clip.?.frames.len == 5, "smoke: Add Frame appends a sheet cell");
        try smokeClickId(runtime, "animation-frame-4-delete");
        _ = runtime.frame(0);
        try smokeExpect(runtime.project.findAnimationConst("hero_walk").?.clip.?.frames.len == 4, "smoke: Delete removes an animation frame");
        try smokeClickId(runtime, "animation-frame-1-cell");
        smokeSelectAllAndType(runtime, "2");
        _ = runtime.frame(0);
        try smokeExpect(runtime.project.findAnimationConst("hero_walk").?.clip.?.frames[1].cell == 2, "smoke: frame cell edit updates the clip sheet index");
        try smokeClickId(runtime, "btn-animation-loop");
        _ = runtime.frame(0);
        try smokeExpect(!runtime.project.findAnimationConst("hero_walk").?.clip.?.loop, "smoke: loop toggle updates the clip loop mode");
        try smokeClickId(runtime, "btn-animation-loop");
        _ = runtime.frame(0);
        try smokeClickId(runtime, "animation-new-name");
        smokeSelectAllAndType(runtime, "ui_flip");
        try smokeClickId(runtime, "btn-animation-add");
        _ = runtime.frame(0);
        try smokeExpect(runtime.project.findAnimationConst("ui_flip") != null and runtime.project.findAnimationConst("ui_flip").?.status == .ok, "smoke: New creates a sprite animation clip asset");
        try smokeExpect(runtime.project.findAnimationConst("ui_flip").?.clip.?.kind == .sprite and runtime.project.findAnimationConst("ui_flip").?.dirty, "smoke: new animation clip starts as an editable sprite flipbook");
        try smokeExpect(runtime.debugUiRect("input-action-row-0") != null and runtime.debugUiRect("input-action-row-1") != null, "smoke: Data panel lists named input actions");
        try smokeClickId(runtime, "input-action-keys-0");
        smokeSelectAllAndType(runtime, "A, left, W");
        _ = runtime.frame(0);
        try smokeExpect(runtime.project.manifest.input_actions.items[0].keys.len == 3, "smoke: editing input action keys updates the project manifest");
        try smokeClickId(runtime, "input-new-name");
        smokeSelectAllAndType(runtime, "dash");
        try smokeClickId(runtime, "input-new-keys");
        smokeSelectAllAndType(runtime, "K");
        try smokeClickId(runtime, "btn-input-action-add");
        _ = runtime.frame(0);
        try smokeExpect(runtime.project.manifest.input_actions.items.len == 3 and std.mem.eql(u8, runtime.project.manifest.input_actions.items[2].name, "dash") and runtime.project.manifest.input_actions.items[2].keys.len == 1, "smoke: Add Input Action appends a named action");
        try smokeClickId(runtime, "tab-file");
        _ = runtime.frame(0);

        const root_id = runtime.state.document.nodes.items[0].id;
        const animated_id = loomis.Id.fromWords(0xA1A1, 1);
        var clip_bytes: [128]u8 = @splat(0);
        @memcpy(clip_bytes[0..3], "bob");
        const animator_fields = [_]loomis.model.FieldValue{
            .{ .name = "clip", .value = .{ .bytes = clip_bytes[0..] } },
            .{ .name = "time", .value = .{ .f32 = 0 } },
            .{ .name = "speed", .value = .{ .f32 = 1 } },
            .{ .name = "loop", .value = .{ .u64 = 0 } },
            .{ .name = "playing", .value = .{ .u64 = 1 } },
        };
        const animator_components = [_]loomis.model.GeneratedComponent{
            .{ .name = "animation.Animator", .fields = &animator_fields },
        };
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = animated_id,
            .parent = root_id,
            .name = "Animated Crate",
            .kind = .group,
            .components = &animator_components,
        });
        try smokeExpect(runtime.debugComponentSchemaIndex("animation.Animator") >= 0, "smoke: animation.Animator schema is inspectable");

        // Runtime sprite playback and named input actions through Luau.
        const sprite_id = loomis.Id.fromWords(0xA1A1, 2);
        const controller_id = loomis.Id.fromWords(0xA1A1, 3);
        const sprite_components = [_]loomis.model.GeneratedComponent{
            try smokeMakeComponent(allocator, "render.Sprite", &.{}),
        };
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = sprite_id,
            .parent = root_id,
            .name = "Sprite Crate",
            .kind = .sprite,
            .components = &sprite_components,
        });
        try runtime.state.addNode(runtime.state.document.nodes.items.len, .{
            .id = controller_id,
            .parent = root_id,
            .name = "M4 Controller",
            .kind = .script,
        });
        try runtime.scripts.addDefinition("m4_play", "scripts/m4_play.luau",
            \\local M = {}
            \\local sprite = nil
            \\local ticks = 0
            \\function M.on_start(_entity)
            \\  sprite = loomis.find("Sprite Crate")
            \\  local ok = sprite ~= nil and loomis.play_animation(sprite, "hero_walk", false)
            \\  local missing = sprite ~= nil and loomis.play_animation(sprite, "does_not_exist", false)
            \\  loomis.log("m4 play=" .. tostring(ok) .. " missing=" .. tostring(missing))
            \\end
            \\function M.update(_entity, dt)
            \\  if dt <= 0 then return end
            \\  ticks = ticks + 1
            \\  if ticks == 1 then
            \\    loomis.log("m4 action1 held=" .. tostring(loomis.action_held("move_left")) .. " pressed=" .. tostring(loomis.action_pressed("move_left")))
            \\  elseif ticks == 2 then
            \\    loomis.log("m4 action2 held=" .. tostring(loomis.action_held("move_left")) .. " released=" .. tostring(loomis.action_released("move_left")))
            \\  end
            \\end
            \\return M
        );
        runtime.scripts.validateAllDefinitions();
        try runtime.state.document.setNodeScript(controller_id, "m4_play");
        runtime.ui_model_dirty = true;
        runtime.redraw_requested = true;
        _ = runtime.frame(0);
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-play");
        runtime.scripts.actionKeyEventCode(loomis.ui.input.key_letter_base + 0, true); // A
        _ = runtime.frame(0.05);
        const uv_first = smokePlaySpriteUv(runtime, "Sprite Crate");
        try smokeExpect(uv_first != null and @abs(uv_first.?[2] - uv_first.?[0] - 0.25) < 0.01, "smoke: play_animation applies a sprite clip frame UV to the target");
        runtime.scripts.actionKeyEventCode(loomis.ui.input.key_letter_base + 0, false);
        _ = runtime.frame(0.15);
        const uv_second = smokePlaySpriteUv(runtime, "Sprite Crate");
        try smokeExpect(uv_second != null and @abs(uv_second.?[0] - uv_first.?[0]) > 0.01, "smoke: sprite clip advances cells during play");
        try smokeExpect(smokePlayLogContains(runtime, "m4 play=true missing="), "smoke: Luau play_animation returns true for valid clips and false for missing clips");
        try smokeExpect(smokePlayLogContains(runtime, "m4 action1 held=true pressed=true"), "smoke: named action query reports held and pressed edges");
        try smokeExpect(smokePlayLogContains(runtime, "m4 action2 held=false released=true"), "smoke: named action query reports released edge");
        var animation_frames: usize = 0;
        while (animation_frames < 10) : (animation_frames += 1) _ = runtime.frame(0.05);
        try smokeExpect(@abs(runtime.debugPlayEntityY("Animated Crate") - 1.2) < 0.05, "smoke: animation clip drives authored node position during play");
        var finish_frames: usize = 0;
        while (finish_frames < 10) : (finish_frames += 1) _ = runtime.frame(0.05);
        try smokeExpect(@abs(runtime.debugPlayEntityY("Animated Crate") - 2.0) < 0.05, "smoke: non-looping animation reaches its final keyframe");
        _ = runtime.frame(0.05);
        try smokeExpect(@abs(runtime.debugPlayEntityY("Animated Crate") - 2.0) < 0.05, "smoke: finished animation holds its end pose");
        try smokeClickId(runtime, "btn-play");
        try smokeClickId(runtime, "tab-file");
        try smokeClickId(runtime, "btn-save");
        _ = runtime.frame(0);
        try smokeExpect(runtime.openProjectDirectory(temp_project_dir), "smoke: animation temp project reopens after save");
        _ = runtime.frame(0);
        try smokeExpect(runtime.state.document.findNodeComponentConst(animated_id, "animation.Animator") != null, "smoke: animation.Animator round-trips through scene save");
        {
            const saved_walk = runtime.project.findAnimationConst("hero_walk") orelse return error.SmokeMissingElement;
            try smokeExpect(saved_walk.status == .ok and saved_walk.clip != null and saved_walk.clip.?.frames.len == 4 and saved_walk.clip.?.frames[1].cell == 2, "smoke: edited sprite flipbook clip persists across save/reload");
            try smokeExpect(runtime.project.findAnimationConst("ui_flip") != null and runtime.project.findAnimationConst("ui_flip").?.status == .ok, "smoke: newly authored animation clip persists across save/reload");
            try smokeExpect(runtime.project.manifest.input_actions.items.len == 3 and std.mem.eql(u8, runtime.project.manifest.input_actions.items[0].keys[2], "W") and std.mem.eql(u8, runtime.project.manifest.input_actions.items[2].name, "dash"), "smoke: edited and added input actions persist across save/reload");
        }
        try smokeExpect(runtime.openProjectDirectory(original_project_dir), "smoke: animation scenario restores original project");
        _ = runtime.frame(0);
    }

    // Tools tab FONT controls change the global font scale and re-bake the UI font.
    try smokeClickId(runtime, "tab-tools");
    try smokeExpect(runtime.debugUiRect("font-scale-up") != null, "smoke: Tools tab exposes font scale controls");
    try smokeClickId(runtime, "font-scale-up");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Font scale:") != null, "smoke: font scale action updates status");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiFontSizeCount() > 0, "smoke: font scale change re-bakes UI font sizes");

    if (!gpu) return;

    // Optional world geometry: terrain only exists once an entity has render.Terrain3D.    if (!gpu) return;

    // Optional world geometry: terrain only exists once an entity has render.Terrain3D.
    try smokeExpect(runtime.debugTerrainChunksResident() == 0, "smoke: no terrain geometry before component exists");
    try smokeClickId(runtime, "btn-add-terrain");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugTerrainBusy(), "smoke: adding terrain schedules chunk jobs");
    var terrain_frames: usize = 0;
    while (runtime.debugTerrainBusy() and terrain_frames < 400) : (terrain_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugTerrainBusy(), "smoke: terrain streaming settles under budgets");
    try smokeExpect(runtime.debugTerrainChunksDrawn() > 0, "smoke: terrain chunks render");
    try smokeExpect(runtime.debugTerrainTriangles() > 1000, "smoke: terrain draws real triangle geometry");
    try smokeExpect(runtime.debugTerrainResidentLod(0) > 0 and runtime.debugTerrainResidentLod(1) > 0 and runtime.debugTerrainResidentLod(2) > 0, "smoke: terrain streams full, coarse, and far LOD rings");
    try smokeExpect(runtime.debugTerrainChunksResident() >= 40, "smoke: terrain window holds expected resident chunks");
    try smokeClickId(runtime, "tab-inspector");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("inp-terrain-amplitude") != null, "smoke: terrain component inspector visible");
    const terrain_builds_before = runtime.debugTerrainMeshBuilds();
    try smokeClickId(runtime, "inp-terrain-amplitude");
    smokeSelectAllAndType(runtime, "10");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated terrain.amplitude") != null, "smoke: terrain parameter edit commits");
    try smokeExpect(runtime.debugTerrainBusy(), "smoke: terrain parameter edit schedules rebuild");
    terrain_frames = 0;
    while (runtime.debugTerrainBusy() and terrain_frames < 400) : (terrain_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugTerrainBusy(), "smoke: terrain rebuild settles");
    try smokeExpect(runtime.debugTerrainMeshBuilds() > terrain_builds_before, "smoke: terrain parameter edit rebuilds resident chunks");
    try smokeExpect(runtime.debugTerrainChunksDrawn() > 0, "smoke: rebuilt terrain still renders");
    try smokeClickId(runtime, "inp-terrain-edit-delta");
    smokeSelectAllAndType(runtime, "1.5");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated terrain.edit_delta") != null, "smoke: terrain sparse edit field commits");
    try smokeExpect(runtime.debugTerrainBusy(), "smoke: terrain sparse edit schedules rebuild");
    terrain_frames = 0;
    while (runtime.debugTerrainBusy() and terrain_frames < 400) : (terrain_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugTerrainBusy(), "smoke: terrain sparse edit rebuild settles");

    // Optional SDF solid: Surface Nets chunks only exist once an entity has render.Sdf3D.
    try smokeExpect(runtime.debugSdfChunksResident() == 0, "smoke: no sdf geometry before component exists");
    try smokeClickId(runtime, "btn-add-sdf");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugSdfBusy(), "smoke: adding sdf schedules surface-nets jobs");
    var sdf_frames: usize = 0;
    while (runtime.debugSdfBusy() and sdf_frames < 1200) : (sdf_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugSdfBusy(), "smoke: sdf streaming settles under budgets");
    try smokeExpect(runtime.debugSdfChunksDrawn() > 0, "smoke: sdf chunks render");
    try smokeExpect(runtime.debugSdfTriangles() > 100, "smoke: sdf draws surface-nets triangles");
    try smokeExpect(runtime.debugSdfChunksResident() > 0, "smoke: sdf window holds resident chunks");
    try smokeExpect(runtime.debugSdfResidentLod(0) + runtime.debugSdfResidentLod(1) + runtime.debugSdfResidentLod(2) > 0, "smoke: sdf chunks report LOD rings");
    try smokeClickId(runtime, "tab-inspector");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("inp-sdf-operand-size") != null, "smoke: sdf component inspector visible");
    const sdf_builds_before = runtime.debugSdfMeshBuilds();
    try smokeClickId(runtime, "inp-sdf-operand-size");
    smokeSelectAllAndType(runtime, "1.5");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated sdf.operand_size") != null, "smoke: sdf parameter edit commits");
    try smokeExpect(runtime.debugSdfBusy(), "smoke: sdf parameter edit schedules rebuild");
    sdf_frames = 0;
    while (runtime.debugSdfBusy() and sdf_frames < 1200) : (sdf_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugSdfBusy(), "smoke: sdf rebuild settles");
    try smokeExpect(runtime.debugSdfMeshBuilds() > sdf_builds_before, "smoke: sdf parameter edit rebuilds resident chunks");
    try smokeExpect(runtime.debugSdfChunksDrawn() > 0, "smoke: rebuilt sdf still renders");

    // Optional voxel volume: greedy-meshed chunks only exist with render.Voxel3D attached.
    try smokeExpect(runtime.debugVoxelChunksResident() == 0, "smoke: no voxel geometry before component exists");
    try smokeClickId(runtime, "btn-add-voxel");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugVoxelBusy(), "smoke: adding voxel schedules chunk jobs");
    var voxel_frames: usize = 0;
    while (runtime.debugVoxelBusy() and voxel_frames < 800) : (voxel_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugVoxelBusy(), "smoke: voxel streaming settles under budgets");
    try smokeExpect(runtime.debugVoxelChunksDrawn() > 0, "smoke: voxel chunks render");
    try smokeExpect(runtime.debugVoxelTriangles() > 0, "smoke: voxel draws greedy-merged triangles");
    try smokeExpect(runtime.debugVoxelChunksResident() > 0, "smoke: voxel window holds resident chunks");
    try smokeExpect(runtime.debugVoxelResidentLod(0) + runtime.debugVoxelResidentLod(1) + runtime.debugVoxelResidentLod(2) > 0, "smoke: voxel chunks report LOD rings");
    try smokeClickId(runtime, "tab-inspector");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("inp-voxel-size") != null, "smoke: voxel component inspector visible");
    const voxel_builds_before = runtime.debugVoxelMeshBuilds();
    try smokeClickId(runtime, "inp-voxel-size");
    smokeSelectAllAndType(runtime, "2.5");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated voxel.size") != null, "smoke: voxel parameter edit commits");
    try smokeExpect(runtime.debugVoxelBusy(), "smoke: voxel parameter edit schedules rebuild");
    voxel_frames = 0;
    while (runtime.debugVoxelBusy() and voxel_frames < 800) : (voxel_frames += 1) {
        _ = runtime.frame(0);
    }
    try smokeExpect(!runtime.debugVoxelBusy(), "smoke: voxel rebuild settles");
    try smokeExpect(runtime.debugVoxelMeshBuilds() > voxel_builds_before, "smoke: voxel parameter edit rebuilds resident chunks");
    try smokeExpect(runtime.debugVoxelChunksDrawn() > 0, "smoke: rebuilt voxel still renders");

    // The profiler overlay refreshes on a 0.2s interval driven by frame dt.
    var profiler_frames: usize = 0;
    while (profiler_frames < 5) : (profiler_frames += 1) _ = runtime.frame(0.05);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugProfilerText(), "draws") != null, "smoke: profiler overlay reports frame and draw stats");
    try smokeExpect(std.mem.indexOf(u8, runtime.debugProfilerText(), "GL ") != null and std.mem.indexOf(u8, runtime.debugProfilerText(), "uniforms v") != null, "smoke: profiler overlay reports GL backend capabilities");

    // Tilemap creation + dual-grid inspector workflow.
    try smokeClickId(runtime, "btn-add-tilemap");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Added tilemap") != null, "smoke: add tilemap creates node");
    try smokeClickId(runtime, "tab-inspector");
    _ = runtime.frame(0);
    try smokeExpect(runtime.debugUiRect("inp-tilemap-dual-grid") != null, "smoke: tilemap component inspector visible");
    try smokeClickId(runtime, "inp-tilemap-dual-grid");
    smokeSelectAllAndType(runtime, "0");
    _ = runtime.frame(0);
    try smokeExpect(std.mem.indexOf(u8, runtime.debugStatus(), "Updated tilemap.dual_grid") != null, "smoke: tilemap dual-grid toggle commits");

    // ECS UI HUD slice: bottom-right anchored panel with rounded border, text and image
    // children in the editor (non-playing) world.
    try smokeExpect(runtime.debugUiFontLoaded(), "smoke: UI font provider loaded the project font");
    const hud_world = runtime.preview.world() orelse return error.SmokeMissingElement;
    const hud_root = try hud_world.spawn();
    const hud_badge = try hud_world.spawn();
    const hud_label = try hud_world.spawn();
    const hud_icon = try hud_world.spawn();
    try hud_world.set(hud_root, loomis.ui.components.Root{});
    try hud_world.set(hud_root, loomis.ui.components.Layout{
        .width = .{ .percent = 100 },
        .height = .{ .percent = 100 },
    });
    try hud_world.set(hud_badge, loomis.ui.components.Layout{
        .position = .absolute,
        .width = .{ .px = 160 },
        .height = .{ .px = 40 },
        .right = .{ .px = 20 },
        .bottom = .{ .px = 20 },
        .padding = .{
            .left = .{ .px = 10 },
            .right = .{ .px = 10 },
            .top = .{ .px = 8 },
            .bottom = .{ .px = 8 },
        },
    });
    try hud_world.set(hud_badge, loomis.ui.components.Style{
        .background = .{ .r = 1, .g = 0, .b = 0, .a = 1 },
        .border = .{ .r = 1, .g = 1, .b = 1, .a = 1 },
        .border_width = 2,
        .corner_radius = 8,
    });
    var hud_text = loomis.ui.components.Text{ .pixel_size = 16 };
    hud_text.set("Health 100");
    try hud_world.set(hud_label, hud_text);
    try hud_world.set(hud_label, loomis.ui.components.Layout{ .width = .auto, .height = .auto });
    try hud_world.set(hud_icon, loomis.ui.components.Image{
        .texture = loomis.ui.texture.idFromName("reference"),
        .fit = .contain,
    });
    try hud_world.set(hud_icon, loomis.ui.components.Layout{
        .position = .absolute,
        .width = .{ .px = 24 },
        .height = .{ .px = 24 },
        .right = .{ .px = 8 },
        .top = .{ .px = 8 },
    });
    try hud_world.setParent(hud_badge, hud_root);
    try hud_world.setParent(hud_label, hud_badge);
    try hud_world.setParent(hud_icon, hud_badge);
    _ = runtime.frame(0.1);
    _ = runtime.frame(0.1);
    const badge_bounds = hud_world.get(hud_badge, loomis.ui.components.Bounds) orelse
        return error.SmokeMissingHudBounds;
    const label_bounds = hud_world.get(hud_label, loomis.ui.components.Bounds) orelse
        return error.SmokeMissingHudBounds;
    const icon_bounds = hud_world.get(hud_icon, loomis.ui.components.Bounds) orelse
        return error.SmokeMissingHudBounds;
    const vp_w: i32 = runtime.debugViewportWidth();
    const vp_h: i32 = runtime.debugViewportHeight();
    try smokeExpect(@abs(badge_bounds.rect.x + badge_bounds.rect.width - (@as(f32, @floatFromInt(vp_w)) - 20.0)) < 0.01, "smoke: HUD badge anchored to bottom-right");
    try smokeExpect(@abs(badge_bounds.rect.y + badge_bounds.rect.height - (@as(f32, @floatFromInt(vp_h)) - 20.0)) < 0.01, "smoke: HUD badge bottom inset applied");
    try smokeExpect(@abs(badge_bounds.rect.width - 160.0) < 0.01 and @abs(badge_bounds.rect.height - 40.0) < 0.01, "smoke: HUD badge size");
    try smokeExpect(label_bounds.rect.width > 0 and label_bounds.rect.height > 0, "smoke: HUD text measured into layout");
    try smokeExpect(@abs(icon_bounds.rect.right() - (badge_bounds.rect.right() - 8.0)) < 0.01, "smoke: HUD image child anchored inside panel");
    const draw_summary = runtime.debugUiDrawSummary(hud_world);
    try smokeExpect(draw_summary.shapes >= 1, "smoke: HUD draw list includes rounded panel shape");
    try smokeExpect(draw_summary.images == 1, "smoke: HUD draw list includes image quad");
    try smokeExpect(draw_summary.texts == 1 and draw_summary.glyphs >= 8, "smoke: HUD draw list includes text glyphs");
    try smokeExpect(runtime.debugNodeCount() == 8, "smoke: eight authored nodes still loaded");
    try smokeExpect(runtime.debugScriptCount() == 3, "smoke: three scripts still loaded");
    // DPR change reflows the logical layout: viewport halves, insets stay.
    runtime.setDpRatio(2.0);
    _ = runtime.frame(0.1);
    _ = runtime.frame(0.1);
    const scaled_bounds = hud_world.get(hud_badge, loomis.ui.components.Bounds) orelse
        return error.SmokeMissingHudBounds;
    const logical_w: f32 = @as(f32, @floatFromInt(vp_w)) / runtime.dp_ratio;
    const logical_h: f32 = @as(f32, @floatFromInt(vp_h)) / runtime.dp_ratio;
    try smokeExpect(@abs(scaled_bounds.rect.x + scaled_bounds.rect.width - (logical_w - 20.0)) < 0.01, "smoke: HUD badge reflows with DPR");
    try smokeExpect(@abs(scaled_bounds.rect.y + scaled_bounds.rect.height - (logical_h - 20.0)) < 0.01, "smoke: HUD badge reflows with DPR (y)");
    runtime.setDpRatio(1.0);
    _ = runtime.frame(0.1);
}
