//! Minimal Android native engine host: EGL/GLES3 supplies the context (via android_main.c),
//! and this library renders a small ECS scene through the shared Loomis RHI/SceneRenderer.

const std = @import("std");
const loomis = @import("loomis");
const gl_impl = @import("gl.zig");

comptime {
    _ = gl_impl;
}

const Allocator = std.mem.Allocator;
const World = loomis.ecs.World;
const Entity = loomis.ecs.Entity;
const comp = loomis.render.components;
const rhi = loomis.render.rhi;
const scene_renderer = loomis.render.scene_renderer;
const mesh_mod = loomis.render.mesh;
const math = loomis.render.math;
const types = loomis.render.types;

const State = struct {
    allocator: Allocator,
    world: World,
    renderer: rhi.Renderer,
    assets: scene_renderer.RenderAssets,
    scene: scene_renderer.SceneRenderer,
    camera: Entity,
    cube: Entity,
    pyramid: Entity,
    width: i32 = 1280,
    height: i32 = 720,
    elapsed: f32 = 0,
};

var state: ?*State = null;

export fn loomis_android_init() callconv(.c) i32 {
    if (state != null) return 1;
    const allocator = std.heap.page_allocator;
    const s = allocator.create(State) catch return 0;
    errdefer allocator.destroy(s);
    s.* = .{
        .allocator = allocator,
        .world = World.init(allocator),
        .renderer = .{},
        .assets = scene_renderer.RenderAssets.init(allocator),
        .scene = undefined,
        .camera = Entity.null_entity,
        .cube = Entity.null_entity,
        .pyramid = Entity.null_entity,
    };
    const register = struct {
        fn each(world: *World) !void {
            _ = try world.registerComponent(comp.Transform3D, "render.Transform3D");
            _ = try world.registerComponent(comp.Camera3D, "render.Camera3D");
            _ = try world.registerComponent(comp.MeshInstance3D, "render.MeshInstance3D");
            _ = try world.registerComponent(comp.Scale3D, "render.Scale3D");
            _ = try world.registerComponent(comp.Shear3D, "render.Shear3D");
            _ = try world.registerComponent(comp.Terrain3D, "render.Terrain3D");
            _ = try world.registerComponent(comp.Sdf3D, "render.Sdf3D");
            _ = try world.registerComponent(comp.Voxel3D, "render.Voxel3D");
            _ = try world.registerComponent(comp.TilemapRenderer, "render.TilemapRenderer");
            _ = try world.registerComponent(loomis.scene_runtime.Visibility, "loomis.scene.Visibility");
        }
    }.each;
    register(&s.world) catch {
        allocator.destroy(s);
        return 0;
    };
    s.renderer.init() catch {
        allocator.destroy(s);
        return 0;
    };
    _ = s.assets.addMesh(&s.renderer, mesh_mod.cube()) catch {
        allocator.destroy(s);
        return 0;
    };
    _ = s.assets.addMesh(&s.renderer, mesh_mod.pyramid()) catch {
        allocator.destroy(s);
        return 0;
    };
    s.scene = scene_renderer.SceneRenderer.init(allocator, &s.renderer, &s.assets);
    s.camera = s.world.spawn() catch {
        allocator.destroy(s);
        return 0;
    };
    s.world.set(s.camera, comp.Camera3D{
        .eye = .{ 3.4, 2.6, 4.6 },
        .target = .{ 0.0, 0.65, 0.0 },
        .fov_degrees = 48,
        .near = 0.1,
        .far = 100,
        .layer_mask = 2,
        .background = .{ .r = 0.05, .g = 0.08, .b = 0.13, .a = 1 },
    }) catch return 0;
    s.cube = s.world.spawn() catch return 0;
    s.world.set(s.cube, comp.Transform3D{ .position = .{ 0.0, 0.85, 0.0 } }) catch return 0;
    s.world.set(s.cube, comp.Scale3D{ .scale = .{ 0.85, 0.85, 0.85 } }) catch return 0;
    s.world.set(s.cube, comp.MeshInstance3D{
        .mesh = 1,
        .tint = .{ .r = 0.55, .g = 0.75, .b = 0.95, .a = 1 },
        .layer_mask = 2,
    }) catch return 0;
    s.pyramid = s.world.spawn() catch return 0;
    s.world.set(s.pyramid, comp.Transform3D{ .position = .{ -1.9, 0.0, 0.3 } }) catch return 0;
    s.world.set(s.pyramid, comp.MeshInstance3D{
        .mesh = 2,
        .tint = .{ .r = 0.95, .g = 0.68, .b = 0.28, .a = 1 },
        .layer_mask = 2,
    }) catch return 0;
    state = s;
    return 1;
}

export fn loomis_android_shutdown() callconv(.c) void {
    const s = state orelse return;
    s.scene.deinit();
    s.assets.deinit();
    s.world.deinit();
    s.allocator.destroy(s);
    state = null;
}

export fn loomis_android_resize(width: i32, height: i32) callconv(.c) void {
    const s = state orelse return;
    s.width = @max(width, 1);
    s.height = @max(height, 1);
}

export fn loomis_android_render(time_seconds: f32) callconv(.c) void {
    const s = state orelse return;
    s.elapsed = time_seconds;
    if (s.world.getMut(s.cube, comp.Transform3D)) |transform_opt| {
        if (transform_opt) |transform| {
            transform.rotation = math.Quat.fromEulerDegrees(.{ 0, time_seconds * 60.0, 0 });
        }
    } else |_| {}
    if (s.world.getMut(s.pyramid, comp.Transform3D)) |transform_opt| {
        if (transform_opt) |transform| {
            transform.rotation = math.Quat.fromEulerDegrees(.{ 0, -time_seconds * 35.0, 0 });
        }
    } else |_| {}
    s.scene.renderCameraRegion(
        &s.world,
        s.camera,
        s.width,
        s.height,
        0,
        0,
        s.width,
        s.height,
        types.Color{ .r = 0.05, .g = 0.08, .b = 0.13, .a = 1 },
    ) catch {};
}
