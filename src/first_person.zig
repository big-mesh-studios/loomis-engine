//! Reusable first-person player controller and camera follow path.
//!
//! The controller is driven by input axes from the editor/standalone script runtime and uses
//! `collision.moveCharacter3D` against the world's authored colliders, including colliders
//! generated from structural `.llevel` assets. Editor Play mode and the thin standalone
//! Animal Hospital hosts share this module so movement, collision, and camera framing agree.

const std = @import("std");
const Id = @import("core/id.zig").Id;
const world_mod = @import("ecs/world.zig");
const scene_document = @import("scene_document.zig");
const scene_runtime = @import("scene_runtime.zig");
const render = @import("render/components.zig");
const math = @import("render/math.zig");
const collision_mod = @import("collision.zig");

const World = world_mod.World;
const Entity = @import("ecs/entity.zig").Entity;

pub const default_half_extents = [3]f32{ 0.32, 0.85, 0.32 };
pub const default_eye_offset: f32 = 0.75;
/// Movement defaults follow the reference spacescape player, converted from its 0.1m world
/// units: 60 u/s walk, 600 u/s² acceleration, 180 u/s² gravity, 56 u/s jump, 0.005 rad/px look.
pub const default_speed: f32 = 6.0;
pub const default_acceleration: f32 = 60.0;
pub const default_gravity: f32 = 18.0;
pub const default_jump_speed: f32 = 5.6;
pub const default_look_sensitivity: f32 = 0.005;

/// Optional multiplier on the controller's target walking speed. Scripts may insert and update
/// this component on the controlled entity, for example while a movement consumable is active.
pub const SpeedModifier = struct {
    multiplier: f32 = 1.0,
};

pub const Controller = struct {
    entity: ?Entity = null,
    camera_id: ?Id = null,
    yaw: f32 = 0,
    pitch: f32 = 0,
    velocity: [2]f32 = .{ 0, 0 },
    vertical_velocity: f32 = 0,
    grounded: bool = false,

    /// Resolve the authored `Player` and `Player Camera` nodes after the scene has been
    /// reconciled into a runtime world.
    pub fn bind(document: *const scene_document.SceneDocument, scene_rt: *const scene_runtime.SceneRuntime) Controller {
        var controller = Controller{};
        var player_id: ?Id = null;
        var yaw_degrees: f32 = 0;
        for (document.nodes.items) |node| {
            if (std.mem.eql(u8, node.name, "Player")) {
                player_id = node.id;
                yaw_degrees = node.transform.rotation_degrees[1];
            } else if (std.mem.eql(u8, node.name, "Player Camera") and node.kind == .camera3d) {
                controller.camera_id = node.id;
            }
        }
        if (player_id) |id| {
            controller.entity = scene_rt.entityFor(id);
            controller.yaw = yaw_degrees * std.math.pi / 180.0;
        }
        return controller;
    }

    pub fn look(self: *Controller, delta_x: f32, delta_y: f32) void {
        if (!std.math.isFinite(delta_x) or !std.math.isFinite(delta_y)) return;
        self.yaw = wrapAngle(self.yaw - delta_x * default_look_sensitivity);
        self.pitch = std.math.clamp(self.pitch - delta_y * default_look_sensitivity, -1.35, 1.35);
    }

    pub fn update(
        self: *Controller,
        world: *World,
        forward_axis_in: f32,
        strafe_axis_in: f32,
        jump_pressed: bool,
        camera_entity: ?Entity,
        dt: f32,
    ) void {
        if (dt <= 0 or !std.math.isFinite(dt)) return;
        const entity = self.entity orelse return;
        if (!world.isAlive(entity)) return;
        const transform = world.get(entity, render.Transform3D) orelse return;

        var half_extents = default_half_extents;
        var collision_mask: u32 = 0xffffffff;
        var eye_offset = default_eye_offset;
        var speed_multiplier: f32 = 1.0;
        if (world.get(entity, SpeedModifier)) |modifier| {
            if (std.math.isFinite(modifier.multiplier) and modifier.multiplier > 0) speed_multiplier = modifier.multiplier;
        }
        if (world.get(entity, collision_mod.CharacterController3D)) |controller| {
            if (controller.enabled == 0) return;
            half_extents = controller.half_extents;
            collision_mask = controller.collision_mask;
            eye_offset = if (std.math.isFinite(controller.eye_offset) and controller.eye_offset >= 0) controller.eye_offset else default_eye_offset;
        }

        const forward_axis = if (std.math.isFinite(forward_axis_in)) std.math.clamp(forward_axis_in, -1, 1) else 0;
        const strafe_axis = if (std.math.isFinite(strafe_axis_in)) std.math.clamp(strafe_axis_in, -1, 1) else 0;
        const sin_yaw = @sin(self.yaw);
        const cos_yaw = @cos(self.yaw);
        const forward = [3]f32{ sin_yaw, 0, cos_yaw };
        const right = [3]f32{ -cos_yaw, 0, sin_yaw };
        var target_x = forward[0] * forward_axis + right[0] * strafe_axis;
        var target_z = forward[2] * forward_axis + right[2] * strafe_axis;
        const move_len = @sqrt(target_x * target_x + target_z * target_z);
        if (move_len > 1.0) {
            target_x /= move_len;
            target_z /= move_len;
        }
        target_x *= default_speed * speed_multiplier;
        target_z *= default_speed * speed_multiplier;
        const max_delta = default_acceleration * dt;
        self.velocity[0] = moveTowards(self.velocity[0], target_x, max_delta);
        self.velocity[1] = moveTowards(self.velocity[1], target_z, max_delta);

        if (self.grounded) {
            if (jump_pressed) {
                self.vertical_velocity = default_jump_speed;
                self.grounded = false;
            } else {
                // A tiny downward probe keeps the character grounded while walking off ledges
                // becomes airborne immediately.
                self.vertical_velocity = -0.2;
            }
        } else {
            self.vertical_velocity -= default_gravity * dt;
        }

        const result = collision_mod.moveCharacter3D(world, entity, half_extents, transform.position, .{
            self.velocity[0] * dt,
            self.vertical_velocity * dt,
            self.velocity[1] * dt,
        }, .{
            .layer_mask = collision_mask,
            .include_terrain = true,
        });
        if (result.collided) {
            // Kill the component of velocity into the obstruction so sliding along a wall is
            // smooth and there is no stored energy pressing back through it.
            const moved_x = result.position[0] - transform.position[0];
            const moved_z = result.position[2] - transform.position[2];
            if (@abs(moved_x) < @abs(self.velocity[0] * dt) * 0.5) self.velocity[0] = 0;
            if (@abs(moved_z) < @abs(self.velocity[1] * dt) * 0.5) self.velocity[1] = 0;
        }
        self.grounded = result.grounded and self.vertical_velocity <= 0.0;
        if (self.grounded) self.vertical_velocity = 0;
        if (world.getMut(entity, render.Transform3D) catch null) |player_transform| {
            player_transform.position = result.position;
            player_transform.rotation = math.Quat.fromAxisAngle(.{ 0, 1, 0 }, self.yaw);
        }
        if (world.getMut(entity, collision_mod.CharacterController3D) catch null) |controller| {
            controller.grounded = @intFromBool(self.grounded);
        }
        const camera = camera_entity orelse return;
        if (world.getMut(camera, render.Camera3D) catch null) |camera_comp| {
            const eye = [3]f32{ result.position[0], result.position[1] + eye_offset, result.position[2] };
            const cos_pitch = @cos(self.pitch);
            camera_comp.eye = eye;
            camera_comp.target = .{
                eye[0] + sin_yaw * cos_pitch,
                eye[1] + @sin(self.pitch),
                eye[2] + cos_yaw * cos_pitch,
            };
            camera_comp.up = .{ 0, 1, 0 };
        }
    }
};

fn moveTowards(current: f32, target: f32, max_delta: f32) f32 {
    const difference = target - current;
    if (@abs(difference) <= max_delta) return target;
    return current + std.math.sign(difference) * max_delta;
}

fn wrapAngle(angle: f32) f32 {
    var value = angle;
    while (value > std.math.pi) value -= 2.0 * std.math.pi;
    while (value < -std.math.pi) value += 2.0 * std.math.pi;
    return value;
}

const testing = std.testing;

test "first person controller binds authored nodes and moves with collision" {
    var document = scene_document.SceneDocument.init(testing.allocator);
    defer document.deinit();
    const player_id = Id.fromWords(77, 1);
    const camera_id = Id.fromWords(77, 2);
    try document.addNode(.{ .id = camera_id, .name = "Player Camera", .kind = .camera3d });
    try document.addNode(.{
        .id = player_id,
        .name = "Player",
        .kind = .group,
        .transform = .{ .position = .{ 0, 0.85, 0 }, .rotation_degrees = .{ 0, 180, 0 } },
    });
    var world = World.init(testing.allocator);
    defer world.deinit();
    var scene_rt = try scene_runtime.SceneRuntime.init(testing.allocator, &world, &.{}, .{});
    defer scene_rt.deinit();
    _ = try scene_rt.sync(&document);
    var controller = Controller.bind(&document, &scene_rt);
    try testing.expect(controller.entity != null);
    try testing.expect(controller.camera_id != null);
    try testing.expectApproxEqAbs(std.math.pi, controller.yaw, 0.001);

    // A floor keeps gravity grounded and a wall box in front of the player (-Z) stops forward movement.
    const floor = try world.spawn();
    try world.set(floor, render.Transform3D{ .position = .{ 0, -0.5, 0 } });
    try world.set(floor, collision_mod.BoxCollider3D{ .half_extents = .{ 20, 0.5, 20 } });
    const wall = try world.spawn();
    try world.set(wall, render.Transform3D{ .position = .{ 0, 1, -2 } });
    try world.set(wall, collision_mod.BoxCollider3D{ .half_extents = .{ 1, 1, 0.25 } });
    const camera_entity = scene_rt.entityFor(camera_id).?;
    try world.set(camera_entity, render.Camera3D{});
    var step: usize = 0;
    while (step < 60) : (step += 1) {
        controller.update(&world, 1, 0, false, camera_entity, 1.0 / 60.0);
    }
    const transform = world.get(controller.entity.?, render.Transform3D).?;
    try testing.expect(transform.position[2] > -1.7);
    try testing.expect(transform.position[2] < -1.0);
    const camera = world.get(camera_entity, render.Camera3D).?;
    try testing.expectApproxEqAbs(transform.position[0], camera.eye[0], 0.001);
    try testing.expectApproxEqAbs(transform.position[1] + default_eye_offset, camera.eye[1], 0.001);
    const yaw_before = controller.yaw;
    controller.look(100, -50);
    try testing.expect(controller.yaw < yaw_before);
    try testing.expect(controller.pitch > 0);

    // Per-character eye offset and half height let projects configure a shorter first-person
    // view (matching the reference 1.1 m eye above a 1 m capsule) without changing defaults.
    const player_entity = controller.entity.?;
    try world.set(player_entity, collision_mod.CharacterController3D{
        .half_extents = .{ 0.32, 0.5, 0.32 },
        .eye_offset = 0.6,
    });
    const reset_transform = (try world.getMut(player_entity, render.Transform3D)).?;
    reset_transform.position[1] = 0.5;
    controller.pitch = 0;
    controller.grounded = true;
    controller.update(&world, 0, 0, false, camera_entity, 1.0 / 60.0);
    const grounded_transform = world.get(player_entity, render.Transform3D).?;
    const configured_camera = world.get(camera_entity, render.Camera3D).?;
    try testing.expectApproxEqAbs(0.5, grounded_transform.position[1], 0.001);
    try testing.expectApproxEqAbs(1.1, configured_camera.eye[1], 0.001);
}
