//! Minimal engine math for the first renderer slice.
//!
//! Right-handed, column-major 4x4 matrices ready for OpenGL/WebGL uniforms. 3D uses Y-up with
//! metres as the base unit. 2D uses X-right/Y-up through an orthographic camera.

const std = @import("std");

pub const Vec2 = [2]f32;
pub const Vec3 = [3]f32;
pub const Mat4 = [16]f32;

pub const identity: Mat4 = .{
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
};

pub fn multiply(a: Mat4, b: Mat4) Mat4 {
    var result: Mat4 = undefined;
    for (0..4) |column| {
        for (0..4) |row| {
            var sum: f32 = 0;
            for (0..4) |k| sum += a[k * 4 + row] * b[column * 4 + k];
            result[column * 4 + row] = sum;
        }
    }
    return result;
}

pub fn translation(x: f32, y: f32, z: f32) Mat4 {
    var result = identity;
    result[12] = x;
    result[13] = y;
    result[14] = z;
    return result;
}

pub fn scaling(x: f32, y: f32, z: f32) Mat4 {
    var result = identity;
    result[0] = x;
    result[5] = y;
    result[10] = z;
    return result;
}

pub fn rotationX(radians: f32) Mat4 {
    const c = @cos(radians);
    const s = @sin(radians);
    var result = identity;
    result[5] = c;
    result[6] = s;
    result[9] = -s;
    result[10] = c;
    return result;
}

pub fn rotationY(radians: f32) Mat4 {
    const c = @cos(radians);
    const s = @sin(radians);
    var result = identity;
    result[0] = c;
    result[2] = -s;
    result[8] = s;
    result[10] = c;
    return result;
}

pub fn rotationZ(radians: f32) Mat4 {
    const c = @cos(radians);
    const s = @sin(radians);
    var result = identity;
    result[0] = c;
    result[1] = s;
    result[4] = -s;
    result[5] = c;
    return result;
}

pub fn ortho(left: f32, right: f32, bottom: f32, top: f32, near: f32, far: f32) Mat4 {
    var result: Mat4 = @splat(0);
    result[0] = 2.0 / (right - left);
    result[5] = 2.0 / (top - bottom);
    result[10] = -2.0 / (far - near);
    result[12] = -(right + left) / (right - left);
    result[13] = -(top + bottom) / (top - bottom);
    result[14] = -(far + near) / (far - near);
    result[15] = 1.0;
    return result;
}

pub fn perspective(fov_y_radians: f32, aspect: f32, near: f32, far: f32) Mat4 {
    const f = 1.0 / @tan(fov_y_radians * 0.5);
    var result: Mat4 = @splat(0);
    result[0] = f / aspect;
    result[5] = f;
    result[10] = (far + near) / (near - far);
    result[11] = -1.0;
    result[14] = (2.0 * far * near) / (near - far);
    return result;
}

/// Right-handed unit quaternion used for runtime 3D orientation.
pub const Quat = struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
    w: f32 = 1,

    pub const identity: Quat = .{};

    pub fn fromAxisAngle(axis: Vec3, radians: f32) Quat {
        const unit = normalize(axis);
        const half = radians * 0.5;
        const s = @sin(half);
        return .{ .x = unit[0] * s, .y = unit[1] * s, .z = unit[2] * s, .w = @cos(half) };
    }

    pub fn multiply(a: Quat, b: Quat) Quat {
        return .{
            .x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            .y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            .z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
            .w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        };
    }

    pub fn normalized(self: Quat) Quat {
        const length = @sqrt(self.x * self.x + self.y * self.y + self.z * self.z + self.w * self.w);
        if (length == 0) return .{};
        return .{ .x = self.x / length, .y = self.y / length, .z = self.z / length, .w = self.w / length };
    }

    /// Editor-facing helper: compose Y * X * Z rotations given in degrees. Runtime storage is
    /// still the quaternion; this is only for conversion at authoring boundaries.
    pub fn fromEulerDegrees(degrees: Vec3) Quat {
        const factor = std.math.pi / 180.0;
        const qx = fromAxisAngle(.{ 1, 0, 0 }, degrees[0] * factor);
        const qy = fromAxisAngle(.{ 0, 1, 0 }, degrees[1] * factor);
        const qz = fromAxisAngle(.{ 0, 0, 1 }, degrees[2] * factor);
        return Quat.multiply(qy, Quat.multiply(qx, qz)).normalized();
    }

    pub fn toMat4(self: Quat) Mat4 {
        const q = self.normalized();
        const xx = q.x * q.x;
        const yy = q.y * q.y;
        const zz = q.z * q.z;
        const xy = q.x * q.y;
        const xz = q.x * q.z;
        const yz = q.y * q.z;
        const xw = q.x * q.w;
        const yw = q.y * q.w;
        const zw = q.z * q.w;
        var result = Mat4{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
        result[0] = 1 - 2 * (yy + zz);
        result[1] = 2 * (xy + zw);
        result[2] = 2 * (xz - yw);
        result[4] = 2 * (xy - zw);
        result[5] = 1 - 2 * (xx + zz);
        result[6] = 2 * (yz + xw);
        result[8] = 2 * (xz + yw);
        result[9] = 2 * (yz - xw);
        result[10] = 1 - 2 * (xx + yy);
        return result;
    }

    pub fn rotate(self: Quat, point: Vec3) Vec3 {
        return transformPoint(self.toMat4(), point);
    }
};

fn dot(a: Vec3, b: Vec3) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn subtract(a: Vec3, b: Vec3) Vec3 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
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
    return .{ v[0] / length, v[1] / length, v[2] / length };
}

pub fn lookAt(eye: Vec3, target: Vec3, up: Vec3) Mat4 {
    const forward = normalize(subtract(target, eye));
    const side = normalize(cross(forward, up));
    const corrected_up = cross(side, forward);

    var result = identity;
    result[0] = side[0];
    result[1] = corrected_up[0];
    result[2] = -forward[0];
    result[4] = side[1];
    result[5] = corrected_up[1];
    result[6] = -forward[1];
    result[8] = side[2];
    result[9] = corrected_up[2];
    result[10] = -forward[2];
    result[12] = -dot(side, eye);
    result[13] = -dot(corrected_up, eye);
    result[14] = dot(forward, eye);
    return result;
}

pub fn transformPoint(matrix: Mat4, point: Vec3) Vec3 {
    return .{
        matrix[0] * point[0] + matrix[4] * point[1] + matrix[8] * point[2] + matrix[12],
        matrix[1] * point[0] + matrix[5] * point[1] + matrix[9] * point[2] + matrix[13],
        matrix[2] * point[0] + matrix[6] * point[1] + matrix[10] * point[2] + matrix[14],
    };
}

const testing = std.testing;

fn expectVec3(expected: Vec3, actual: Vec3) !void {
    for (expected, actual) |a, b| try testing.expectApproxEqAbs(a, b, 0.0001);
}

test "matrix multiplication and transform compose in the expected order" {
    const scale = scaling(2, 3, 4);
    const translate = translation(10, 20, 30);
    const combined = multiply(translate, scale);
    try expectVec3(.{ 12, 23, 34 }, transformPoint(combined, .{ 1, 1, 1 }));
    try expectVec3(.{ 1, 1, 1 }, transformPoint(multiply(identity, identity), .{ 1, 1, 1 }));
}

test "orthographic camera maps a centered region to clip space" {
    const projection = ortho(-4, 4, -3, 3, -1, 1);
    try expectVec3(.{ -1, -1, 0 }, transformPoint(projection, .{ -4, -3, 0 }));
    try expectVec3(.{ 1, 1, 0 }, transformPoint(projection, .{ 4, 3, 0 }));
    try expectVec3(.{ 0, 0, 0 }, transformPoint(projection, .{ 0, 0, 0 }));
}

test "perspective and lookAt place the target at the centre of clip space" {
    const view = lookAt(.{ 0, 2, 5 }, .{ 0, 0, 0 }, .{ 0, 1, 0 });
    const projection = perspective(std.math.pi * 0.5, 1.5, 0.1, 100);
    const clip = transformPoint(multiply(projection, view), .{ 0, 0, 0 });
    try testing.expectApproxEqAbs(@as(f32, 0), clip[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0), clip[1], 0.0001);
    // OpenGL clip-space z for a visible point is between -w and +w; transformPoint omits the
    // divide, so a point in front of the camera has positive clip z.
    try testing.expect(clip[2] > 0);
}

test "rotation matrices rotate around their axis" {
    const rotated = rotationZ(std.math.pi * 0.5);
    const point = transformPoint(rotated, .{ 1, 0, 0 });
    try testing.expectApproxEqAbs(@as(f32, 0), point[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1), point[1], 0.0001);
    const around_y = transformPoint(rotationY(std.math.pi * 0.5), .{ 0, 0, 1 });
    try testing.expectApproxEqAbs(@as(f32, 1), around_y[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0), around_y[2], 0.0001);
}

test "quaternions compose rotations and match axis rotation matrices" {
    const q = Quat.fromAxisAngle(.{ 0, 0, 1 }, std.math.pi * 0.5);
    const rotated = q.rotate(.{ 1, 0, 0 });
    try testing.expectApproxEqAbs(@as(f32, 0), rotated[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1), rotated[1], 0.0001);
    const around_y = Quat.fromAxisAngle(.{ 0, 1, 0 }, std.math.pi * 0.5).rotate(.{ 0, 0, 1 });
    try testing.expectApproxEqAbs(@as(f32, 1), around_y[0], 0.0001);

    const euler = Quat.fromEulerDegrees(.{ 0, 90, 0 });
    const from_euler = euler.rotate(.{ 1, 0, 0 });
    try testing.expectApproxEqAbs(@as(f32, 0), from_euler[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0), from_euler[1], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, -1), from_euler[2], 0.0001);
}
