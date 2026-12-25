//! Material resolution and authored-light extraction shared by 3D scene rendering.

const std = @import("std");
const World = @import("../ecs/world.zig").World;
const Entity = @import("../ecs/entity.zig").Entity;
const math = @import("math.zig");
const types = @import("types.zig");
const components = @import("components.zig");

fn finiteOr(value: f32, fallback: f32) f32 {
    return if (std.math.isFinite(value)) value else fallback;
}

fn clamp01(value: f32) f32 {
    return std.math.clamp(finiteOr(value, 0), 0.0, 1.0);
}

fn clampColor(color: types.Color) types.Color {
    return .{
        .r = clamp01(color.r),
        .g = clamp01(color.g),
        .b = clamp01(color.b),
        .a = clamp01(color.a),
    };
}

pub fn resolveMaterial(world: *const World, entity: Entity, base: types.Material) types.Material {
    var material = base;
    material.tint = clampColor(base.tint);
    material.roughness = clamp01(base.roughness);
    material.metallic = clamp01(base.metallic);
    material.emissive = clampColor(base.emissive);
    const override = world.get(entity, components.Material3D) orelse return material;
    const tint = clampColor(override.tint);
    material.tint = .{
        .r = clamp01(material.tint.r * tint.r),
        .g = clamp01(material.tint.g * tint.g),
        .b = clamp01(material.tint.b * tint.b),
        .a = clamp01(material.tint.a * tint.a),
    };
    material.roughness = clamp01(override.roughness);
    material.metallic = clamp01(override.metallic);
    material.emissive = clampColor(override.emissive);
    material.unlit = override.unlit != 0;
    material.simple = override.simple != 0;
    return material;
}

pub fn lightFromComponent(component: components.Light3D, transform: components.Transform3D) types.Light {
    const color = clampColor(component.color);
    const kind: u32 = switch (component.kind) {
        .directional => 0,
        .point => 1,
        .spot => 2,
    };
    var light = types.Light{
        .kind = kind,
        .color = .{ color.r, color.g, color.b },
        .intensity = @max(finiteOr(component.intensity, 1.0), 0.0),
        .range = @max(finiteOr(component.range, 12.0), 0.001),
    };
    switch (component.kind) {
        .directional => {
            light.direction = transform.rotation.rotate(.{ 0, 1, 0 });
        },
        .point => {
            light.position = transform.position;
        },
        .spot => {
            light.position = transform.position;
            light.direction = transform.rotation.rotate(.{ 0, -1, 0 });
            const inner_degrees = std.math.clamp(finiteOr(component.inner_angle_degrees, 25.0), 0.0, 89.0);
            const outer_degrees = @max(inner_degrees, std.math.clamp(finiteOr(component.outer_angle_degrees, 45.0), 0.0, 89.0));
            light.inner_cos = @cos(inner_degrees * std.math.pi / 180.0);
            light.outer_cos = @cos(outer_degrees * std.math.pi / 180.0);
        },
    }
    return light;
}

/// Gather the frame's enabled authored lights in ECS iteration order. Without any authored
/// lights, returns the legacy single directional light.
pub fn buildLighting(world: *const World, view_position: [3]f32) !types.Lighting {
    var lighting = types.Lighting{
        .lights = undefined,
        .light_count = 0,
        .view_position = view_position,
    };
    for (&lighting.lights) |*entry| entry.* = .{};
    // Applications that do not use the full scene bridge may never register optional
    // render.Light3D; keep rendering with the legacy fallback in that case.
    var query = world.query(.{components.Light3D}, .{}) catch {
        lighting.lights[0] = types.default_light;
        lighting.light_count = 1;
        return lighting;
    };
    while (query.next()) |item| {
        const component = item.values[0].*;
        if (component.enabled == 0) continue;
        if (lighting.light_count >= types.max_lights) break;
        const transform = if (world.get(item.entity, components.Transform3D)) |value| value.* else components.Transform3D{};
        lighting.lights[lighting.light_count] = lightFromComponent(component, transform);
        lighting.light_count += 1;
    }
    if (lighting.light_count == 0) {
        lighting.lights[0] = types.default_light;
        lighting.light_count = 1;
    }
    return lighting;
}

const testing = std.testing;

test "material overrides multiply tint and clamp surface parameters" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(components.Material3D, "render.Material3D");
    const entity = try world.spawn();
    try world.set(entity, components.Material3D{
        .tint = .{ .r = 0.5, .g = 1.0, .b = 0.25, .a = 1.0 },
        .roughness = 2.0,
        .metallic = -1.0,
        .emissive = .{ .r = 1.0, .g = 0.25, .b = 0.0, .a = 1.0 },
        .unlit = 1,
        .simple = 1,
    });
    const base = types.Material{ .tint = .{ .r = 0.8, .g = 0.8, .b = 0.8, .a = 1.0 } };
    const resolved = resolveMaterial(&world, entity, base);
    try testing.expectApproxEqAbs(@as(f32, 0.4), resolved.tint.r, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.8), resolved.tint.g, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.2), resolved.tint.b, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), resolved.roughness, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), resolved.metallic, 0.0001);
    try testing.expect(resolved.unlit);
    try testing.expect(resolved.simple);
    try testing.expectApproxEqAbs(@as(f32, 0.25), resolved.emissive.g, 0.0001);

    const untouched_entity = try world.spawn();
    const untouched = resolveMaterial(&world, untouched_entity, base);
    try testing.expectApproxEqAbs(@as(f32, 0.8), untouched.tint.r, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), untouched.roughness, 0.0001);
    try testing.expect(!untouched.simple);

    const sanitized_base = resolveMaterial(&world, untouched_entity, .{
        .tint = .{ .r = std.math.nan(f32), .g = 2.0, .b = -1.0, .a = 1.0 },
        .roughness = std.math.inf(f32),
        .metallic = std.math.nan(f32),
        .emissive = .{ .r = 3.0, .g = -1.0, .b = std.math.nan(f32), .a = 1.0 },
    });
    try testing.expectApproxEqAbs(@as(f32, 0.0), sanitized_base.tint.r, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), sanitized_base.tint.g, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), sanitized_base.tint.b, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), sanitized_base.roughness, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), sanitized_base.metallic, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), sanitized_base.emissive.r, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), sanitized_base.emissive.g, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), sanitized_base.emissive.b, 0.0001);
}

test "authored lights build directional, point, and spot packets with fallback" {
    var world = World.init(testing.allocator);
    defer world.deinit();
    _ = try world.registerComponent(components.Light3D, "render.Light3D");
    _ = try world.registerComponent(components.Transform3D, "render.Transform3D");

    const fallback = try buildLighting(&world, .{ 1, 2, 3 });
    try testing.expectEqual(@as(u32, 1), fallback.light_count);
    try testing.expectEqual(@as(u32, 0), fallback.lights[0].kind);
    try testing.expectApproxEqAbs(@as(f32, 0.78), fallback.lights[0].intensity, 0.0001);
    try testing.expectEqual([3]f32{ 1, 2, 3 }, fallback.view_position);

    const directional = try world.spawn();
    try world.set(directional, components.Transform3D{
        .position = .{ 1, 5, 2 },
        .rotation = math.Quat.fromEulerDegrees(.{ 0, 0, 90 }),
    });
    try world.set(directional, components.Light3D{
        .kind = .directional,
        .color = .{ .r = 1.0, .g = 0.8, .b = 0.6, .a = 1.0 },
        .intensity = 0.5,
    });

    const point = try world.spawn();
    try world.set(point, components.Transform3D{ .position = .{ 3, 4, 5 } });
    try world.set(point, components.Light3D{
        .kind = .point,
        .color = .{ .r = 0.2, .g = 0.4, .b = 1.0, .a = 1.0 },
        .intensity = 2.0,
        .range = 9.0,
    });

    const spot = try world.spawn();
    try world.set(spot, components.Transform3D{
        .position = .{ -2, 6, 1 },
        .rotation = math.Quat.fromEulerDegrees(.{ 20, 0, 0 }),
    });
    try world.set(spot, components.Light3D{
        .kind = .spot,
        .intensity = 1.5,
        .range = 15.0,
        .inner_angle_degrees = 20.0,
        .outer_angle_degrees = 40.0,
    });

    const disabled = try world.spawn();
    try world.set(disabled, components.Light3D{ .enabled = 0 });

    const lighting = try buildLighting(&world, .{ 0, 0, 6 });
    try testing.expectEqual(@as(u32, 3), lighting.light_count);
    try testing.expectEqual(@as(u32, 0), lighting.lights[0].kind);
    try testing.expectApproxEqAbs(@as(f32, 0.8), lighting.lights[0].color[1], 0.0001);
    // Rotating local +Y by 90 degrees around Z points the directional light toward -X.
    try testing.expectApproxEqAbs(@as(f32, -1.0), lighting.lights[0].direction[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), lighting.lights[0].direction[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.0), lighting.lights[0].direction[2], 0.0001);

    try testing.expectEqual(@as(u32, 1), lighting.lights[1].kind);
    try testing.expectEqual([3]f32{ 3, 4, 5 }, lighting.lights[1].position);
    try testing.expectApproxEqAbs(@as(f32, 2.0), lighting.lights[1].intensity, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 9.0), lighting.lights[1].range, 0.0001);

    try testing.expectEqual(@as(u32, 2), lighting.lights[2].kind);
    try testing.expectEqual([3]f32{ -2, 6, 1 }, lighting.lights[2].position);
    try testing.expect(lighting.lights[2].inner_cos > lighting.lights[2].outer_cos);
    try testing.expectApproxEqAbs(@cos(20.0 * std.math.pi / 180.0), lighting.lights[2].inner_cos, 0.0001);
    try testing.expectApproxEqAbs(@cos(40.0 * std.math.pi / 180.0), lighting.lights[2].outer_cos, 0.0001);
}
