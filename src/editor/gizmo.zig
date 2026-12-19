//! Renderer-independent viewport gizmo and picking math.
//!
//! The move/rotate/scale handles are pure screen-space arithmetic over a camera projection:
//! projection of axis arms and rings, pointer hit testing with a finger-sized grab radius, and
//! absolute drag deltas. Viewport picking uses a camera ray and mesh bounding spheres. Keeping
//! this renderer-free lets the editor draw the handles with any backend and test the math
//! numerically on both targets.

const std = @import("std");
const math = @import("../render/math.zig");

pub const Vec3 = math.Vec3;

/// A point relative to the viewport's top-left corner, in viewport pixels.
pub const ScreenPoint = struct {
    x: f32,
    y: f32,
};

pub const ScreenSize = struct {
    width: f32,
    height: f32,
};

pub const Axis = enum {
    x,
    y,
    z,

    pub fn index(self: Axis) usize {
        return switch (self) {
            .x => 0,
            .y => 1,
            .z => 2,
        };
    }

    pub fn unit(self: Axis) Vec3 {
        return switch (self) {
            .x => .{ 1, 0, 0 },
            .y => .{ 0, 1, 0 },
            .z => .{ 0, 0, 1 },
        };
    }
};

pub const axes = [_]Axis{ .x, .y, .z };

pub const axis_colors = [_][3]f32{
    .{ 0.878, 0.345, 0.298 }, // X #e0584c
    .{ 0.435, 0.749, 0.290 }, // Y #6fbf4a
    .{ 0.290, 0.525, 0.878 }, // Z #4a86e0
};

/// Fraction of camera distance spanned by an axis arm.
pub const view_share: f32 = 0.25;
/// Fraction of camera distance spanned by a rotate ring.
pub const ring_view_share: f32 = 0.3;
/// Pointer-to-handle grab radius in viewport pixels (finger-sized).
pub const grab_radius: f32 = 22.0;
/// Dead zone around the hub, where all three arms meet.
pub const hub_radius: f32 = 18.0;
/// Below this projected arm length, a drag cannot read a reliable distance.
pub const too_foreshortened: f32 = 10.0;
/// Number of segments used to project a rotate ring.
pub const around_count: usize = 48;

pub const ArmOnScreen = struct {
    axis: Axis,
    from: ScreenPoint,
    to: ScreenPoint,
};

pub const RingOnScreen = struct {
    axis: Axis,
    middle: ScreenPoint,
    around: [around_count]ScreenPoint,
    facing: bool,
};

pub const Frame = struct {
    origin: ScreenPoint,
    arm_length_world: f32,
    ring_radius_world: f32,
    arms: [3]?ArmOnScreen = .{ null, null, null },
    rings: [3]?RingOnScreen = .{ null, null, null },
};

pub const Ray = struct {
    origin: Vec3,
    direction: Vec3,
};

fn dot(a: Vec3, b: Vec3) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn subtract(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn add(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

fn scale(v: Vec3, amount: f32) Vec3 {
    return .{ v[0] * amount, v[1] * amount, v[2] * amount };
}

fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

fn normalize(v: Vec3) Vec3 {
    const length = @sqrt(dot(v, v));
    if (length == 0) return .{ 0, 0, 0 };
    return scale(v, 1.0 / length);
}

fn axisBasis(axis: Axis) struct { u: Vec3, v: Vec3 } {
    return switch (axis) {
        .x => .{ .u = .{ 0, 1, 0 }, .v = .{ 0, 0, 1 } },
        .y => .{ .u = .{ 0, 0, 1 }, .v = .{ 1, 0, 0 } },
        .z => .{ .u = .{ 1, 0, 0 }, .v = .{ 0, 1, 0 } },
    };
}

/// Project a world point through a column-major view-projection matrix. Returns null when the
/// point is behind the camera or outside clip depth.
pub fn projectToScreen(point: Vec3, view_projection: math.Mat4, size: ScreenSize) ?ScreenPoint {
    const x = view_projection[0] * point[0] + view_projection[4] * point[1] + view_projection[8] * point[2] + view_projection[12];
    const y = view_projection[1] * point[0] + view_projection[5] * point[1] + view_projection[9] * point[2] + view_projection[13];
    const z = view_projection[2] * point[0] + view_projection[6] * point[1] + view_projection[10] * point[2] + view_projection[14];
    const w = view_projection[3] * point[0] + view_projection[7] * point[1] + view_projection[11] * point[2] + view_projection[15];
    if (!(w > 0.00001)) return null;
    const ndc_x = x / w;
    const ndc_y = y / w;
    const ndc_z = z / w;
    if (ndc_z < -1.0 or ndc_z > 1.0) return null;
    return .{
        .x = ((ndc_x + 1.0) * 0.5) * size.width,
        .y = ((1.0 - ndc_y) * 0.5) * size.height,
    };
}

/// Build the screen-space move/rotate handle frame at a world-space pivot.
pub fn computeFrame(
    origin_world: Vec3,
    camera_eye: Vec3,
    view_projection: math.Mat4,
    size: ScreenSize,
) ?Frame {
    const origin = projectToScreen(origin_world, view_projection, size) orelse return null;
    const distance = @max(@sqrt(dot(subtract(camera_eye, origin_world), subtract(camera_eye, origin_world))), 0.001);
    var frame = Frame{
        .origin = origin,
        .arm_length_world = view_share * distance,
        .ring_radius_world = ring_view_share * distance,
    };
    for (axes) |axis| {
        const endpoint = add(origin_world, scale(axis.unit(), frame.arm_length_world));
        if (projectToScreen(endpoint, view_projection, size)) |to| {
            frame.arms[axis.index()] = .{ .axis = axis, .from = origin, .to = to };
        }
        const basis = axisBasis(axis);
        var ring = RingOnScreen{
            .axis = axis,
            .middle = origin,
            .around = undefined,
            .facing = dot(axis.unit(), subtract(camera_eye, origin_world)) > 0,
        };
        var valid = true;
        for (0..around_count) |step| {
            const angle = @as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(around_count)) * std.math.tau;
            const offset = add(scale(basis.u, @cos(angle) * frame.ring_radius_world), scale(basis.v, @sin(angle) * frame.ring_radius_world));
            ring.around[step] = projectToScreen(add(origin_world, offset), view_projection, size) orelse {
                valid = false;
                break;
            };
        }
        if (valid) frame.rings[axis.index()] = ring;
    }
    return frame;
}

pub fn distanceToSegment(point: ScreenPoint, from: ScreenPoint, to: ScreenPoint) f32 {
    const run_x = to.x - from.x;
    const run_y = to.y - from.y;
    const length_squared = run_x * run_x + run_y * run_y;
    if (length_squared == 0) {
        const dx = point.x - from.x;
        const dy = point.y - from.y;
        return @sqrt(dx * dx + dy * dy);
    }
    const along = std.math.clamp(((point.x - from.x) * run_x + (point.y - from.y) * run_y) / length_squared, 0.0, 1.0);
    const dx = point.x - (from.x + run_x * along);
    const dy = point.y - (from.y + run_y * along);
    return @sqrt(dx * dx + dy * dy);
}

/// Return the nearest arm under the pointer, or null at the hub / outside the grab radius.
pub fn armUnderPointer(pointer: ScreenPoint, frame: *const Frame) ?Axis {
    return armUnderPointerScaled(pointer, frame, 1.0);
}

/// Same hit test with a device-pixel scale for the finger-sized constants.
pub fn armUnderPointerScaled(pointer: ScreenPoint, frame: *const Frame, pixel_scale_in: f32) ?Axis {
    const pixel_scale = if (pixel_scale_in > 0.0) pixel_scale_in else 1.0;
    const hub_dx = pointer.x - frame.origin.x;
    const hub_dy = pointer.y - frame.origin.y;
    if (@sqrt(hub_dx * hub_dx + hub_dy * hub_dy) < hub_radius * pixel_scale) return null;
    var closest: ?Axis = null;
    var closest_distance: f32 = std.math.inf(f32);
    for (frame.arms) |maybe_arm| {
        const arm = maybe_arm orelse continue;
        const distance = distanceToSegment(pointer, arm.from, arm.to);
        if (distance <= grab_radius * pixel_scale and distance < closest_distance) {
            closest = arm.axis;
            closest_distance = distance;
        }
    }
    return closest;
}

pub fn ringUnderPointer(pointer: ScreenPoint, frame: *const Frame) ?Axis {
    return ringUnderPointerScaled(pointer, frame, 1.0);
}

pub fn ringUnderPointerScaled(pointer: ScreenPoint, frame: *const Frame, pixel_scale_in: f32) ?Axis {
    const pixel_scale = if (pixel_scale_in > 0.0) pixel_scale_in else 1.0;
    var closest: ?Axis = null;
    var closest_distance: f32 = std.math.inf(f32);
    for (frame.rings) |maybe_ring| {
        const ring = maybe_ring orelse continue;
        for (0..around_count) |step| {
            const from = ring.around[step];
            const to = ring.around[(step + 1) % around_count];
            const distance = distanceToSegment(pointer, from, to);
            if (distance <= grab_radius * pixel_scale and distance < closest_distance) {
                closest = ring.axis;
                closest_distance = distance;
            }
        }
    }
    return closest;
}

/// Project a pointer travel delta onto an arm's screen direction and convert to world units.
/// `dragged` is displacement since the grab began, not a pointer position.
pub fn distanceDragged(dragged: ScreenPoint, arm: ArmOnScreen, arm_length_world: f32) f32 {
    const run_x = arm.to.x - arm.from.x;
    const run_y = arm.to.y - arm.from.y;
    const on_screen = @sqrt(run_x * run_x + run_y * run_y);
    if (on_screen < too_foreshortened) return 0;
    const along = (dragged.x * run_x + dragged.y * run_y) / on_screen;
    return (along / on_screen) * arm_length_world;
}

/// Scale multiplier from a pointer drag along an arm: dragging one full projected arm length
/// doubles the scale; dragging back towards the hub shrinks it, clamped to a positive floor.
pub fn scaleFactorFromDrag(dragged: ScreenPoint, arm: ArmOnScreen) f32 {
    return @max(0.05, 1.0 + distanceDragged(dragged, arm, 1.0));
}

/// Radians swept around a rotate ring between the press point and the current pointer.
pub fn radiansDragged(from: ScreenPoint, to: ScreenPoint, ring: *const RingOnScreen) f32 {
    const swept = std.math.atan2(to.y - ring.middle.y, to.x - ring.middle.x) -
        std.math.atan2(from.y - ring.middle.y, from.x - ring.middle.x);
    return (if (ring.facing) @as(f32, -1.0) else @as(f32, 1.0)) * swept;
}

/// Build a world-space picking ray through a viewport-local pointer position.
pub fn buildRay(
    eye: Vec3,
    target: Vec3,
    up: Vec3,
    fov_degrees: f32,
    aspect: f32,
    pointer: ScreenPoint,
    size: ScreenSize,
) Ray {
    const forward = normalize(subtract(target, eye));
    const right = normalize(cross(forward, up));
    const corrected_up = cross(right, forward);
    const ndc_x = (pointer.x / @max(size.width, 1.0)) * 2.0 - 1.0;
    const ndc_y = 1.0 - (pointer.y / @max(size.height, 1.0)) * 2.0;
    const tan_half = @tan(fov_degrees * std.math.pi / 180.0 * 0.5);
    const direction = normalize(add(
        forward,
        add(scale(right, ndc_x * tan_half * aspect), scale(corrected_up, ndc_y * tan_half)),
    ));
    return .{ .origin = eye, .direction = direction };
}

/// Nearest positive ray/sphere intersection distance, or null on a miss.
pub fn raySphereIntersection(ray: Ray, center: Vec3, radius: f32) ?f32 {
    if (!(radius > 0)) return null;
    const oc = subtract(ray.origin, center);
    const b = dot(oc, ray.direction);
    const c = dot(oc, oc) - radius * radius;
    const discriminant = b * b - c;
    if (discriminant < 0) return null;
    const root = @sqrt(discriminant);
    const near = -b - root;
    const far = -b + root;
    if (near > 0) return near;
    if (far > 0) return far;
    return null;
}

/// Slab ray/AABB intersection in the box's own frame. Returns the nearest positive distance.
pub fn rayAabbIntersection(ray: Ray, min: Vec3, max: Vec3) ?f32 {
    var t_min: f32 = -std.math.inf(f32);
    var t_max: f32 = std.math.inf(f32);
    for (0..3) |axis| {
        const origin = ray.origin[axis];
        const direction = ray.direction[axis];
        if (@abs(direction) < 1e-8) {
            if (origin < min[axis] or origin > max[axis]) return null;
            continue;
        }
        var t1 = (min[axis] - origin) / direction;
        var t2 = (max[axis] - origin) / direction;
        if (t1 > t2) std.mem.swap(f32, &t1, &t2);
        t_min = @max(t_min, t1);
        t_max = @min(t_max, t2);
        if (t_min > t_max) return null;
    }
    if (t_max < 0) return null;
    return if (t_min > 0) t_min else t_max;
}

const testing = std.testing;

fn at(x: f32, y: f32) ScreenPoint {
    return .{ .x = x, .y = y };
}

fn ringOnScreen(axis: Axis, radius: f32, facing: bool, middle: ScreenPoint) RingOnScreen {
    var ring = RingOnScreen{
        .axis = axis,
        .middle = middle,
        .around = undefined,
        .facing = facing,
    };
    for (0..around_count) |step| {
        const angle = @as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(around_count)) * std.math.tau;
        ring.around[step] = .{
            .x = middle.x + @cos(angle) * radius,
            .y = middle.y + @sin(angle) * radius,
        };
    }
    return ring;
}

test "screen projection maps a camera target to viewport center" {
    const camera = @import("../render/components.zig").Camera3D{
        .eye = .{ 0, 2, 5 },
        .target = .{ 0, 0, 0 },
        .fov_degrees = 90,
        .near = 0.1,
        .far = 100,
    };
    const renderer = @import("../render/scene_renderer.zig");
    const view_projection = renderer.camera3DViewProjection(camera, 16.0 / 9.0);
    const projected = projectToScreen(.{ 0, 0, 0 }, view_projection, .{ .width = 1600, .height = 900 }).?;
    try testing.expectApproxEqAbs(@as(f32, 800), projected.x, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 450), projected.y, 0.001);
    try testing.expect(projectToScreen(.{ 0, 0, 20 }, view_projection, .{ .width = 1600, .height = 900 }) == null);
}

test "gizmo arms project and hit test with nearest-wins and hub dead zone" {
    const camera = @import("../render/components.zig").Camera3D{
        .eye = .{ 0, 0, 10 },
        .target = .{ 0, 0, 0 },
        .fov_degrees = 60,
        .near = 0.1,
        .far = 100,
    };
    const renderer = @import("../render/scene_renderer.zig");
    const view_projection = renderer.camera3DViewProjection(camera, 1.0);
    var frame = computeFrame(.{ 0, 0, 0 }, camera.eye, view_projection, .{ .width = 600, .height = 600 }).?;
    try testing.expectApproxEqAbs(@as(f32, 300), frame.origin.x, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 300), frame.origin.y, 0.001);
    try testing.expect(frame.arms[0] != null);
    try testing.expect(frame.arms[1] != null);
    try testing.expect(frame.arms[2] != null);

    // Synthetic screen-space layout matching the reference tests.
    var synthetic = Frame{
        .origin = at(100, 100),
        .arm_length_world = 4,
        .ring_radius_world = 4,
    };
    synthetic.arms[0] = .{ .axis = .x, .from = at(100, 100), .to = at(200, 100) };
    synthetic.arms[1] = .{ .axis = .y, .from = at(100, 100), .to = at(100, 20) };
    synthetic.arms[2] = .{ .axis = .z, .from = at(100, 100), .to = at(100, 100) };

    try testing.expectEqual(Axis.x, armUnderPointer(at(180, 103), &synthetic).?);
    try testing.expectEqual(Axis.y, armUnderPointer(at(97, 40), &synthetic).?);
    try testing.expect(armUnderPointer(at(100, 100), &synthetic) == null);
    try testing.expect(armUnderPointer(at(108, 108), &synthetic) == null);
    try testing.expect(armUnderPointer(at(100, 220), &synthetic) == null);
    try testing.expect(armUnderPointer(at(150, 100 + grab_radius - 1), &synthetic) == .x);
    try testing.expect(armUnderPointer(at(150, 100 + grab_radius + 1), &synthetic) == null);
    _ = &frame;
}

test "gizmo drag math is absolute and handles foreshortened arms" {
    const arm = ArmOnScreen{ .axis = .x, .from = at(100, 100), .to = at(200, 100) };
    try testing.expectApproxEqAbs(@as(f32, 2), distanceDragged(at(50, 0), arm, 4), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 4), distanceDragged(at(100, 0), arm, 4), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0), distanceDragged(at(0, 0), arm, 4), 0.001);
    try testing.expectApproxEqAbs(@as(f32, -4), distanceDragged(at(-100, 0), arm, 4), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0), distanceDragged(at(0, 90), arm, 4), 0.001);
    const head_on = ArmOnScreen{ .axis = .z, .from = at(100, 100), .to = at(101, 100) };
    try testing.expectApproxEqAbs(@as(f32, 0), distanceDragged(at(50, 0), head_on, 4), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 2), scaleFactorFromDrag(at(100, 0), arm), 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.05), scaleFactorFromDrag(at(-200, 0), arm), 0.001);
}

test "gizmo rotate rings hit test and sweep the right way" {
    var frame = Frame{ .origin = at(100, 100), .arm_length_world = 4, .ring_radius_world = 4 };
    const wide = ringOnScreen(.y, 60, true, at(100, 100));
    const narrow = ringOnScreen(.x, 20, true, at(100, 100));
    frame.rings[0] = narrow;
    frame.rings[1] = wide;
    try testing.expectEqual(Axis.y, ringUnderPointer(at(160, 100), &frame).?);
    var single = Frame{ .origin = at(100, 100), .arm_length_world = 4, .ring_radius_world = 4 };
    single.rings[1] = wide;
    try testing.expect(ringUnderPointer(at(100, 100), &single) == null);
    try testing.expect(ringUnderPointer(at(300, 100), &single) == null);
    try testing.expectEqual(Axis.x, ringUnderPointer(at(121, 100), &frame).?);
    try testing.expectEqual(Axis.y, ringUnderPointer(at(159, 100), &frame).?);
    try testing.expectApproxEqAbs(-@as(f32, std.math.pi) / 2.0, radiansDragged(at(160, 100), at(100, 160), &wide), 0.001);
    const behind = ringOnScreen(.y, 60, false, at(100, 100));
    try testing.expectApproxEqAbs(@as(f32, std.math.pi) / 2.0, radiansDragged(at(160, 100), at(100, 160), &behind), 0.001);
}

test "picking rays hit spheres in front of the camera" {
    const ray = buildRay(.{ 0, 0, 5 }, .{ 0, 0, 0 }, .{ 0, 1, 0 }, 60, 1.0, .{ .x = 300, .y = 300 }, .{ .width = 600, .height = 600 });
    const hit = raySphereIntersection(ray, .{ 0, 0, 0 }, 1.0).?;
    try testing.expectApproxEqAbs(@as(f32, 4), hit, 0.001);
    try testing.expect(raySphereIntersection(ray, .{ 0, 3, 0 }, 0.5) == null);
}

test "picking rays intersect local axis-aligned mesh bounds" {
    const ray = Ray{ .origin = .{ 0, 0, 5 }, .direction = .{ 0, 0, -1 } };
    const hit = rayAabbIntersection(ray, .{ -1, -1, -1 }, .{ 1, 1, 1 }).?;
    try testing.expectApproxEqAbs(@as(f32, 4), hit, 0.001);
    try testing.expect(rayAabbIntersection(ray, .{ 3, -1, -1 }, .{ 4, 1, 1 }) == null);
    const flat = rayAabbIntersection(.{ .origin = .{ 0, 2, 0 }, .direction = .{ 0, -1, 0 } }, .{ -5, 0, -5 }, .{ 5, 0, 5 }).?;
    try testing.expectApproxEqAbs(@as(f32, 2), flat, 0.001);
}
