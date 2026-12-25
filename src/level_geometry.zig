//! Deterministic structural level geometry assets (`.llevel`).
//!
//! A level asset owns three editable structural primitives:
//! - **walls**: polylines with height, thickness, per-line side, optional openings, and mitred
//!   corners built as oriented boxes plus corner wedges;
//! - **boxes/slabs**: centered oriented boxes with half extents, yaw, and colour;
//! - **prisms**: extruded polygon slabs (floor/ceiling/roof footprints).
//!
//! The asset is stored with a fixed binary layout and fixed little-endian float encoding, so
//! saving an unmodified level twice is byte-identical. Mesh generation and collision boxes are
//! derived from the same element data, keeping editor preview and runtime play geometry aligned.

const std = @import("std");
const versioning = @import("versioning.zig");
const types = @import("render/types.zig");
const mesh_data = @import("render/mesh.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;

pub const magic = "LMLEVEL1";
pub const format_version: u32 = versioning.level_geometry.current;

pub const max_elements: usize = 65536;
pub const max_points_per_outline: usize = 65536;
pub const max_lines: usize = 4096;
pub const max_openings: usize = 4096;
pub const max_string_bytes: usize = 4096;

const eps: f32 = 1.0e-6;
const turn_epsilon: f32 = 1.0e-6;
const max_miter_distance: f32 = 4.0;

pub const Error = error{
    OutOfMemory,
    InvalidLevel,
    UnsupportedVersion,
    CorruptLevel,
};

pub const Color = struct {
    r: u8 = 255,
    g: u8 = 255,
    b: u8 = 255,
    a: u8 = 255,

    pub fn fromRgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = 255 };
    }

    pub fn toRender(self: Color) types.Color {
        return .{
            .r = @as(f32, @floatFromInt(self.r)) / 255.0,
            .g = @as(f32, @floatFromInt(self.g)) / 255.0,
            .b = @as(f32, @floatFromInt(self.b)) / 255.0,
            .a = @as(f32, @floatFromInt(self.a)) / 255.0,
        };
    }
};

pub const white = Color{};

pub const Point2 = struct {
    x: f32 = 0,
    z: f32 = 0,
};

pub const WallSide = enum(u8) {
    centre = 0,
    left = 1,
    right = 2,
};

/// One rectangular hole in a single wall segment.
///
/// `start`/`end` are metres along the segment measured from its first point; `bottom`/`top`
/// are metres above the wall base plane. Openings never move the segment's line or mitre.
pub const Opening = struct {
    line_index: u32 = 0,
    segment_index: u32 = 0,
    start: f32 = 0,
    end: f32 = 1,
    bottom: f32 = 0,
    top: f32 = 2,
};

pub const WallLine = struct {
    points: []Point2 = &.{},
};

pub const Wall = struct {
    name: []u8 = &.{},
    base_y: f32 = 0,
    height: f32 = 3.0,
    thickness: f32 = 0.2,
    sides: []WallSide = &.{},
    lines: []WallLine = &.{},
    openings: []Opening = &.{},
    color: Color = white,
    material: []u8 = &.{},
};

pub const Box = struct {
    name: []u8 = &.{},
    position: [3]f32 = .{ 0, 0, 0 },
    half_extents: [3]f32 = .{ 0.5, 0.5, 0.5 },
    yaw: f32 = 0,
    color: Color = white,
    material: []u8 = &.{},
};

pub const Prism = struct {
    name: []u8 = &.{},
    center: [3]f32 = .{ 0, 0, 0 },
    height: f32 = 1.0,
    yaw: f32 = 0,
    points: []Point2 = &.{},
    color: Color = white,
    material: []u8 = &.{},
};

/// A collision primitive derived from the same solids as the render mesh. Boxes are oriented
/// boxes around a yaw about +Y; `half_extents.z` is measured along the rotated local +Z axis.
pub const ColliderBox = struct {
    center: [3]f32,
    half_extents: [3]f32,
    yaw: f32 = 0,
};

pub const Level = struct {
    allocator: Allocator,
    walls: ArrayList(Wall) = .empty,
    boxes: ArrayList(Box) = .empty,
    prisms: ArrayList(Prism) = .empty,

    pub fn init(allocator: Allocator) Level {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Level) void {
        for (self.walls.items) |*wall| {
            freeString(self.allocator, wall.name);
            freeString(self.allocator, wall.material);
            for (wall.lines) |line| {
                if (line.points.len != 0) self.allocator.free(line.points);
            }
            if (wall.lines.len != 0) self.allocator.free(wall.lines);
            if (wall.sides.len != 0) self.allocator.free(wall.sides);
            if (wall.openings.len != 0) self.allocator.free(wall.openings);
        }
        for (self.boxes.items) |*box| {
            freeString(self.allocator, box.name);
            freeString(self.allocator, box.material);
        }
        for (self.prisms.items) |*prism| {
            freeString(self.allocator, prism.name);
            freeString(self.allocator, prism.material);
            if (prism.points.len != 0) self.allocator.free(prism.points);
        }
        self.walls.deinit(self.allocator);
        self.boxes.deinit(self.allocator);
        self.prisms.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn validate(self: *const Level) Error!void {
        if (self.walls.items.len > max_elements or self.boxes.items.len > max_elements or self.prisms.items.len > max_elements) return error.InvalidLevel;

        for (self.walls.items) |*wall| {
            if (!finite(wall.base_y) or !(wall.height > eps) or !finite(wall.height)) return error.InvalidLevel;
            if (!(wall.thickness > eps) or !finite(wall.thickness)) return error.InvalidLevel;
            if (wall.lines.len == 0 or wall.lines.len > max_lines) return error.InvalidLevel;
            if (wall.sides.len != 0 and wall.sides.len != wall.lines.len) return error.InvalidLevel;
            if (wall.openings.len > max_openings) return error.InvalidLevel;
            if (wall.name.len > max_string_bytes or wall.material.len > max_string_bytes) return error.InvalidLevel;

            for (wall.lines, 0..) |*line, line_index| {
                if (line.points.len < 2 or line.points.len > max_points_per_outline) return error.InvalidLevel;
                for (line.points) |point| {
                    if (!finite(point.x) or !finite(point.z)) return error.InvalidLevel;
                }
                _ = line_index;
            }

            for (wall.openings) |open| {
                if (open.line_index >= wall.lines.len) return error.InvalidLevel;
                const line = &wall.lines[open.line_index];
                if (line.points.len < 2) return error.InvalidLevel;
                if (open.segment_index + 1 >= line.points.len) return error.InvalidLevel;
                const length = segmentLength2D(line.points[open.segment_index], line.points[open.segment_index + 1]);
                if (!finite(length) or length <= eps) return error.InvalidLevel;
                if (!finite(open.start) or !finite(open.end) or !finite(open.bottom) or !finite(open.top)) return error.InvalidLevel;
                if (!(open.start >= -eps and open.end > open.start + eps and open.end <= length + eps)) return error.InvalidLevel;
                if (!(open.bottom >= -eps and open.top > open.bottom + eps and open.top <= wall.height + eps)) return error.InvalidLevel;
            }
        }

        for (self.boxes.items) |*box| {
            for (box.position) |component| if (!finite(component)) return error.InvalidLevel;
            for (box.half_extents) |extent| if (!(extent > eps) or !finite(extent)) return error.InvalidLevel;
            if (!finite(box.yaw)) return error.InvalidLevel;
            if (box.name.len > max_string_bytes or box.material.len > max_string_bytes) return error.InvalidLevel;
        }

        for (self.prisms.items) |*prism| {
            for (prism.center) |component| if (!finite(component)) return error.InvalidLevel;
            if (!(prism.height > eps) or !finite(prism.height)) return error.InvalidLevel;
            if (!finite(prism.yaw)) return error.InvalidLevel;
            if (prism.points.len < 3 or prism.points.len > max_points_per_outline) return error.InvalidLevel;
            for (prism.points) |point| {
                if (!finite(point.x) or !finite(point.z)) return error.InvalidLevel;
            }
            if (prism.name.len > max_string_bytes or prism.material.len > max_string_bytes) return error.InvalidLevel;
        }
    }

    /// Append a copied wall. The caller keeps ownership of its input slices.
    pub fn addWall(self: *Level, wall: Wall) Error!usize {
        var copy = Wall{
            .name = try dupString(self.allocator, wall.name),
            .base_y = wall.base_y,
            .height = wall.height,
            .thickness = wall.thickness,
            .color = wall.color,
            .material = try dupString(self.allocator, wall.material),
        };
        errdefer {
            freeString(self.allocator, copy.name);
            freeString(self.allocator, copy.material);
        }
        if (wall.sides.len != 0) {
            copy.sides = try self.allocator.dupe(WallSide, wall.sides);
        }
        errdefer if (copy.sides.len != 0) self.allocator.free(copy.sides);
        if (wall.openings.len != 0) {
            copy.openings = try self.allocator.dupe(Opening, wall.openings);
        }
        errdefer if (copy.openings.len != 0) self.allocator.free(copy.openings);
        copy.lines = try self.allocator.alloc(WallLine, wall.lines.len);
        var built_lines: usize = 0;
        errdefer {
            for (copy.lines[0..built_lines]) |line| {
                if (line.points.len != 0) self.allocator.free(line.points);
            }
            if (copy.lines.len != 0) self.allocator.free(copy.lines);
        }
        for (wall.lines, 0..) |line, index| {
            copy.lines[index] = .{ .points = try self.allocator.dupe(Point2, line.points) };
            built_lines += 1;
        }
        try self.walls.append(self.allocator, copy);
        return self.walls.items.len - 1;
    }

    pub fn addBox(self: *Level, box: Box) Error!usize {
        const copy = Box{
            .name = try dupString(self.allocator, box.name),
            .position = box.position,
            .half_extents = box.half_extents,
            .yaw = box.yaw,
            .color = box.color,
            .material = try dupString(self.allocator, box.material),
        };
        errdefer {
            freeString(self.allocator, copy.name);
            freeString(self.allocator, copy.material);
        }
        try self.boxes.append(self.allocator, copy);
        return self.boxes.items.len - 1;
    }

    pub fn addPrism(self: *Level, prism: Prism) Error!usize {
        var copy = Prism{
            .name = try dupString(self.allocator, prism.name),
            .center = prism.center,
            .height = prism.height,
            .yaw = prism.yaw,
            .color = prism.color,
            .material = try dupString(self.allocator, prism.material),
        };
        errdefer {
            freeString(self.allocator, copy.name);
            freeString(self.allocator, copy.material);
        }
        copy.points = try self.allocator.dupe(Point2, prism.points);
        errdefer if (copy.points.len != 0) self.allocator.free(copy.points);
        try self.prisms.append(self.allocator, copy);
        return self.prisms.items.len - 1;
    }

    pub fn removeWall(self: *Level, index: usize) bool {
        if (index >= self.walls.items.len) return false;
        const wall = self.walls.orderedRemove(index);
        freeString(self.allocator, wall.name);
        freeString(self.allocator, wall.material);
        for (wall.lines) |line| {
            if (line.points.len != 0) self.allocator.free(line.points);
        }
        if (wall.lines.len != 0) self.allocator.free(wall.lines);
        if (wall.sides.len != 0) self.allocator.free(wall.sides);
        if (wall.openings.len != 0) self.allocator.free(wall.openings);
        return true;
    }

    pub fn removeBox(self: *Level, index: usize) bool {
        if (index >= self.boxes.items.len) return false;
        const box = self.boxes.orderedRemove(index);
        freeString(self.allocator, box.name);
        freeString(self.allocator, box.material);
        return true;
    }

    pub fn removePrism(self: *Level, index: usize) bool {
        if (index >= self.prisms.items.len) return false;
        const prism = self.prisms.orderedRemove(index);
        freeString(self.allocator, prism.name);
        freeString(self.allocator, prism.material);
        if (prism.points.len != 0) self.allocator.free(prism.points);
        return true;
    }

    pub fn isEmpty(self: *const Level) bool {
        return self.walls.items.len == 0 and self.boxes.items.len == 0 and self.prisms.items.len == 0;
    }
};

fn finite(value: f32) bool {
    return std.math.isFinite(value);
}

fn dupString(allocator: Allocator, value: []const u8) Error![]u8 {
    if (value.len == 0) return &.{};
    return allocator.dupe(u8, value);
}

fn freeString(allocator: Allocator, value: []u8) void {
    if (value.len != 0) allocator.free(value);
}

fn segmentLength2D(a: Point2, b: Point2) f32 {
    const dx = b.x - a.x;
    const dz = b.z - a.z;
    return @sqrt(dx * dx + dz * dz);
}

const Writer = struct {
    allocator: Allocator,
    bytes: ArrayList(u8) = .empty,

    fn deinit(self: *Writer) void {
        self.bytes.deinit(self.allocator);
    }
    fn raw(self: *Writer, data: []const u8) !void {
        try self.bytes.appendSlice(self.allocator, data);
    }
    fn u8v(self: *Writer, value: u8) !void {
        try self.bytes.append(self.allocator, value);
    }
    fn u32v(self: *Writer, value: u32) !void {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, value, .little);
        try self.raw(&buffer);
    }
    fn f32v(self: *Writer, value: f32) !void {
        try self.u32v(@bitCast(value));
    }
    fn string(self: *Writer, value: []const u8) !void {
        try self.u32v(@intCast(value.len));
        try self.raw(value);
    }
    fn color(self: *Writer, value: Color) !void {
        try self.u8v(value.r);
        try self.u8v(value.g);
        try self.u8v(value.b);
        try self.u8v(value.a);
    }
    fn finish(self: *Writer) ![]u8 {
        return self.bytes.toOwnedSlice(self.allocator);
    }
};

const Reader = struct {
    bytes: []const u8,
    cursor: usize = 0,

    fn take(self: *Reader, length: usize) ![]const u8 {
        if (length > self.bytes.len - self.cursor) return error.CorruptLevel;
        const result = self.bytes[self.cursor .. self.cursor + length];
        self.cursor += length;
        return result;
    }
    fn u8v(self: *Reader) !u8 {
        return (try self.take(1))[0];
    }
    fn u32v(self: *Reader) !u32 {
        var buffer: [4]u8 = undefined;
        @memcpy(&buffer, try self.take(4));
        return std.mem.readInt(u32, &buffer, .little);
    }
    fn f32v(self: *Reader) !f32 {
        return @bitCast(try self.u32v());
    }
    fn string(self: *Reader) ![]const u8 {
        const length = try self.u32v();
        if (length > max_string_bytes) return error.CorruptLevel;
        return self.take(length);
    }
    fn color(self: *Reader) !Color {
        return .{
            .r = try self.u8v(),
            .g = try self.u8v(),
            .b = try self.u8v(),
            .a = try self.u8v(),
        };
    }
};

pub fn encode(allocator: Allocator, level: *const Level) Error![]u8 {
    try level.validate();
    var writer: Writer = .{ .allocator = allocator };
    errdefer writer.deinit();

    try writer.raw(magic);
    try writer.u32v(format_version);

    try writer.u32v(@intCast(level.walls.items.len));
    for (level.walls.items) |*wall| {
        try writer.string(wall.name);
        try writer.f32v(wall.base_y);
        try writer.f32v(wall.height);
        try writer.f32v(wall.thickness);
        try writer.color(wall.color);
        try writer.string(wall.material);
        try writer.u32v(@intCast(wall.lines.len));
        for (wall.lines) |line| {
            try writer.u32v(@intCast(line.points.len));
            for (line.points) |point| {
                try writer.f32v(point.x);
                try writer.f32v(point.z);
            }
        }
        try writer.u32v(@intCast(wall.sides.len));
        for (wall.sides) |side| try writer.u8v(@intFromEnum(side));
        try writer.u32v(@intCast(wall.openings.len));
        for (wall.openings) |open| {
            try writer.u32v(open.line_index);
            try writer.u32v(open.segment_index);
            try writer.f32v(open.start);
            try writer.f32v(open.end);
            try writer.f32v(open.bottom);
            try writer.f32v(open.top);
        }
    }

    try writer.u32v(@intCast(level.boxes.items.len));
    for (level.boxes.items) |*box| {
        try writer.string(box.name);
        for (box.position) |component| try writer.f32v(component);
        for (box.half_extents) |component| try writer.f32v(component);
        try writer.f32v(box.yaw);
        try writer.color(box.color);
        try writer.string(box.material);
    }

    try writer.u32v(@intCast(level.prisms.items.len));
    for (level.prisms.items) |*prism| {
        try writer.string(prism.name);
        for (prism.center) |component| try writer.f32v(component);
        try writer.f32v(prism.height);
        try writer.f32v(prism.yaw);
        try writer.color(prism.color);
        try writer.string(prism.material);
        try writer.u32v(@intCast(prism.points.len));
        for (prism.points) |point| {
            try writer.f32v(point.x);
            try writer.f32v(point.z);
        }
    }

    return writer.finish();
}

pub fn decode(allocator: Allocator, bytes: []const u8) Error!Level {
    var reader: Reader = .{ .bytes = bytes };
    if (!std.mem.eql(u8, reader.take(magic.len) catch return error.CorruptLevel, magic)) return error.CorruptLevel;
    const encoded_version = reader.u32v() catch return error.CorruptLevel;
    if (!versioning.isSupported(.level_geometry, encoded_version)) return error.UnsupportedVersion;

    var level = Level.init(allocator);
    errdefer level.deinit();

    const wall_count = reader.u32v() catch return error.CorruptLevel;
    if (wall_count > max_elements) return error.CorruptLevel;
    try level.walls.ensureTotalCapacity(allocator, wall_count);
    for (0..wall_count) |_| {
        var wall = Wall{
            .name = try dupString(allocator, reader.string() catch return error.CorruptLevel),
        };
        errdefer {
            freeString(allocator, wall.name);
            freeString(allocator, wall.material);
            for (wall.lines) |line| if (line.points.len != 0) allocator.free(line.points);
            if (wall.lines.len != 0) allocator.free(wall.lines);
            if (wall.sides.len != 0) allocator.free(wall.sides);
            if (wall.openings.len != 0) allocator.free(wall.openings);
        }
        wall.base_y = reader.f32v() catch return error.CorruptLevel;
        wall.height = reader.f32v() catch return error.CorruptLevel;
        wall.thickness = reader.f32v() catch return error.CorruptLevel;
        wall.color = reader.color() catch return error.CorruptLevel;
        wall.material = try dupString(allocator, reader.string() catch return error.CorruptLevel);

        const line_count = reader.u32v() catch return error.CorruptLevel;
        if (line_count == 0 or line_count > max_lines) return error.CorruptLevel;
        wall.lines = try allocator.alloc(WallLine, line_count);
        for (wall.lines) |*line| line.* = .{};
        var built_lines: usize = 0;
        errdefer {
            for (wall.lines[0..built_lines]) |line| if (line.points.len != 0) allocator.free(line.points);
            // The outer errdefer also frees `wall.lines`; avoid a double free by clearing it.
            allocator.free(wall.lines);
            wall.lines = &.{};
        }
        for (wall.lines) |*line| {
            const point_count = reader.u32v() catch return error.CorruptLevel;
            if (point_count < 2 or point_count > max_points_per_outline) return error.CorruptLevel;
            const points = try allocator.alloc(Point2, point_count);
            errdefer allocator.free(points);
            for (points) |*point| {
                point.x = reader.f32v() catch return error.CorruptLevel;
                point.z = reader.f32v() catch return error.CorruptLevel;
            }
            line.points = points;
            built_lines += 1;
        }

        const side_count = reader.u32v() catch return error.CorruptLevel;
        if (side_count != 0 and side_count != line_count) return error.CorruptLevel;
        if (side_count != 0) {
            wall.sides = try allocator.alloc(WallSide, side_count);
            for (wall.sides) |*side| {
                const byte = reader.u8v() catch return error.CorruptLevel;
                side.* = std.enums.fromInt(WallSide, byte) orelse return error.CorruptLevel;
            }
        }

        const opening_count = reader.u32v() catch return error.CorruptLevel;
        if (opening_count > max_openings) return error.CorruptLevel;
        if (opening_count != 0) {
            wall.openings = try allocator.alloc(Opening, opening_count);
            for (wall.openings) |*open| {
                open.* = .{
                    .line_index = reader.u32v() catch return error.CorruptLevel,
                    .segment_index = reader.u32v() catch return error.CorruptLevel,
                    .start = reader.f32v() catch return error.CorruptLevel,
                    .end = reader.f32v() catch return error.CorruptLevel,
                    .bottom = reader.f32v() catch return error.CorruptLevel,
                    .top = reader.f32v() catch return error.CorruptLevel,
                };
            }
        }
        level.walls.appendAssumeCapacity(wall);
    }

    const box_count = reader.u32v() catch return error.CorruptLevel;
    if (box_count > max_elements) return error.CorruptLevel;
    try level.boxes.ensureTotalCapacity(allocator, box_count);
    for (0..box_count) |_| {
        var box = Box{
            .name = try dupString(allocator, reader.string() catch return error.CorruptLevel),
        };
        errdefer {
            freeString(allocator, box.name);
            freeString(allocator, box.material);
        }
        for (&box.position) |*component| component.* = reader.f32v() catch return error.CorruptLevel;
        for (&box.half_extents) |*component| component.* = reader.f32v() catch return error.CorruptLevel;
        box.yaw = reader.f32v() catch return error.CorruptLevel;
        box.color = reader.color() catch return error.CorruptLevel;
        box.material = try dupString(allocator, reader.string() catch return error.CorruptLevel);
        level.boxes.appendAssumeCapacity(box);
    }

    const prism_count = reader.u32v() catch return error.CorruptLevel;
    if (prism_count > max_elements) return error.CorruptLevel;
    try level.prisms.ensureTotalCapacity(allocator, prism_count);
    for (0..prism_count) |_| {
        var prism = Prism{
            .name = try dupString(allocator, reader.string() catch return error.CorruptLevel),
        };
        errdefer {
            freeString(allocator, prism.name);
            freeString(allocator, prism.material);
            if (prism.points.len != 0) allocator.free(prism.points);
        }
        for (&prism.center) |*component| component.* = reader.f32v() catch return error.CorruptLevel;
        prism.height = reader.f32v() catch return error.CorruptLevel;
        prism.yaw = reader.f32v() catch return error.CorruptLevel;
        prism.color = reader.color() catch return error.CorruptLevel;
        prism.material = try dupString(allocator, reader.string() catch return error.CorruptLevel);
        const point_count = reader.u32v() catch return error.CorruptLevel;
        if (point_count < 3 or point_count > max_points_per_outline) return error.CorruptLevel;
        prism.points = try allocator.alloc(Point2, point_count);
        for (prism.points) |*point| {
            point.x = reader.f32v() catch return error.CorruptLevel;
            point.z = reader.f32v() catch return error.CorruptLevel;
        }
        level.prisms.appendAssumeCapacity(prism);
    }

    if (reader.cursor != reader.bytes.len) return error.CorruptLevel;
    level.validate() catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.CorruptLevel,
    };
    return level;
}

// ---------------------------------------------------------------------------------------------
// CPU mesh + collision derivation
// ---------------------------------------------------------------------------------------------

pub const MeshBuild = struct {
    allocator: Allocator,
    vertices: []Vertex = &.{},
    indices: []u32 = &.{},
    colliders: []ColliderBox = &.{},
    bounds_min: [3]f32 = .{ 0, 0, 0 },
    bounds_max: [3]f32 = .{ 0, 0, 0 },

    pub fn deinit(self: *MeshBuild) void {
        if (self.vertices.len != 0) self.allocator.free(self.vertices);
        if (self.indices.len != 0) self.allocator.free(self.indices);
        if (self.colliders.len != 0) self.allocator.free(self.colliders);
        self.* = undefined;
    }

    pub fn meshData(self: *const MeshBuild) mesh_data.MeshData {
        return .{ .vertices = self.vertices, .indices = self.indices };
    }
};

fn cross3(a: [3]f32, b: [3]f32) [3]f32 {
    return .{
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    };
}

fn dot3(a: [3]f32, b: [3]f32) f32 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn sub3(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
}

fn add3(a: [3]f32, b: [3]f32) [3]f32 {
    return .{ a[0] + b[0], a[1] + b[1], a[2] + b[2] };
}

fn scale3(a: [3]f32, amount: f32) [3]f32 {
    return .{ a[0] * amount, a[1] * amount, a[2] * amount };
}

fn length3(a: [3]f32) f32 {
    return @sqrt(dot3(a, a));
}

fn normalize3(a: [3]f32) [3]f32 {
    const length = length3(a);
    if (length <= eps) return .{ 0, 0, 0 };
    return scale3(a, 1.0 / length);
}

fn dot2(a: [2]f32, b: [2]f32) f32 {
    return a[0] * b[0] + a[1] * b[1];
}

fn cross2(a: [2]f32, b: [2]f32) f32 {
    return a[0] * b[1] - a[1] * b[0];
}

fn normalize2(a: [2]f32) [2]f32 {
    const length = @sqrt(dot2(a, a));
    if (length <= eps) return .{ 0, 0 };
    return .{ a[0] / length, a[1] / length };
}

fn samePoint2(a: Point2, b: Point2) bool {
    return @abs(a.x - b.x) < turn_epsilon and @abs(a.z - b.z) < turn_epsilon;
}

fn segmentDirection(a: Point2, b: Point2) ?[3]f32 {
    const dx = b.x - a.x;
    const dz = b.z - a.z;
    const length = @sqrt(dx * dx + dz * dz);
    if (length <= eps) return null;
    return .{ dx / length, 0, dz / length };
}

fn yawFromDirection(ex: [3]f32) f32 {
    // Local +X after a yaw rotation is (cos yaw, 0, -sin yaw).
    return std.math.atan2(-ex[2], ex[0]);
}

const MeshBuilder = struct {
    allocator: Allocator,
    vertices: ArrayList(Vertex) = .empty,
    indices: ArrayList(u32) = .empty,
    colliders: ArrayList(ColliderBox) = .empty,

    fn deinit(self: *MeshBuilder) void {
        self.vertices.deinit(self.allocator);
        self.indices.deinit(self.allocator);
        self.colliders.deinit(self.allocator);
    }

    fn addVertex(self: *MeshBuilder, position: [3]f32, normal: [3]f32, color: types.Color) !u32 {
        const index: u32 = @intCast(self.vertices.items.len);
        try self.vertices.append(self.allocator, .{
            .position = position,
            .normal = normal,
            .uv = .{ 0, 0 },
            .color = color,
        });
        return index;
    }

    fn addQuad(self: *MeshBuilder, a: [3]f32, b: [3]f32, c: [3]f32, d: [3]f32, normal_in: [3]f32, color: types.Color) !void {
        const normal = normalize3(normal_in);
        const face = cross3(sub3(b, a), sub3(c, a));
        const flip = dot3(face, normal) < 0;
        const ia = try self.addVertex(a, normal, color);
        const ib = try self.addVertex(b, normal, color);
        const ic = try self.addVertex(c, normal, color);
        const id = try self.addVertex(d, normal, color);
        if (flip) {
            try self.indices.appendSlice(self.allocator, &.{ ia, ic, ib, ia, id, ic });
        } else {
            try self.indices.appendSlice(self.allocator, &.{ ia, ib, ic, ia, ic, id });
        }
    }

    fn addTriangle(self: *MeshBuilder, a: [3]f32, b: [3]f32, c: [3]f32, normal_in: [3]f32, color: types.Color) !void {
        const normal = normalize3(normal_in);
        const face = cross3(sub3(b, a), sub3(c, a));
        const flip = dot3(face, normal) < 0;
        const ia = try self.addVertex(a, normal, color);
        const ib = try self.addVertex(if (flip) c else b, normal, color);
        const ic = try self.addVertex(if (flip) b else c, normal, color);
        try self.indices.appendSlice(self.allocator, &.{ ia, ib, ic });
    }

    fn addBasisBox(
        self: *MeshBuilder,
        center: [3]f32,
        ex: [3]f32,
        ey: [3]f32,
        ez: [3]f32,
        half: [3]f32,
        color: types.Color,
        collide_yaw: ?f32,
    ) !void {
        const corners = [8][3]f32{
            add3(add3(add3(center, scale3(ex, -half[0])), scale3(ey, -half[1])), scale3(ez, -half[2])),
            add3(add3(add3(center, scale3(ex, half[0])), scale3(ey, -half[1])), scale3(ez, -half[2])),
            add3(add3(add3(center, scale3(ex, half[0])), scale3(ey, half[1])), scale3(ez, -half[2])),
            add3(add3(add3(center, scale3(ex, -half[0])), scale3(ey, half[1])), scale3(ez, -half[2])),
            add3(add3(add3(center, scale3(ex, -half[0])), scale3(ey, -half[1])), scale3(ez, half[2])),
            add3(add3(add3(center, scale3(ex, half[0])), scale3(ey, -half[1])), scale3(ez, half[2])),
            add3(add3(add3(center, scale3(ex, half[0])), scale3(ey, half[1])), scale3(ez, half[2])),
            add3(add3(add3(center, scale3(ex, -half[0])), scale3(ey, half[1])), scale3(ez, half[2])),
        };
        // -Z and +Z faces.
        try self.addQuad(corners[0], corners[1], corners[2], corners[3], scale3(ez, -1), color);
        try self.addQuad(corners[4], corners[5], corners[6], corners[7], ez, color);
        // -X and +X faces.
        try self.addQuad(corners[0], corners[3], corners[7], corners[4], scale3(ex, -1), color);
        try self.addQuad(corners[1], corners[2], corners[6], corners[5], ex, color);
        // -Y and +Y faces.
        try self.addQuad(corners[0], corners[4], corners[5], corners[1], scale3(ey, -1), color);
        try self.addQuad(corners[3], corners[2], corners[6], corners[7], ey, color);
        if (collide_yaw) |yaw| {
            try self.colliders.append(self.allocator, .{
                .center = center,
                .half_extents = half,
                .yaw = yaw,
            });
        }
    }

    fn addPrismWorld(
        self: *MeshBuilder,
        temp: Allocator,
        outline_xz: []const Point2,
        bottom_y: f32,
        top_y: f32,
        color: types.Color,
        add_collider: bool,
    ) !void {
        var clean: ArrayList(Point2) = .empty;
        defer clean.deinit(temp);
        for (outline_xz) |point| {
            if (clean.items.len != 0 and samePoint2(clean.items[clean.items.len - 1], point)) continue;
            try clean.append(temp, point);
        }
        if (clean.items.len > 1 and samePoint2(clean.items[0], clean.items[clean.items.len - 1])) {
            _ = clean.pop();
        }
        if (clean.items.len < 3) return;

        const area2 = polygonArea2(clean.items);
        if (@abs(area2) <= eps * eps) return;
        const ccw = area2 > 0;

        // Side walls.
        for (clean.items, 0..) |a, index| {
            const b = clean.items[(index + 1) % clean.items.len];
            const dx = b.x - a.x;
            const dz = b.z - a.z;
            if (@abs(dx) <= eps and @abs(dz) <= eps) continue;
            const outward: [3]f32 = if (ccw)
                normalize3(.{ dz, 0, -dx })
            else
                normalize3(.{ -dz, 0, dx });
            const bottom_a = [3]f32{ a.x, bottom_y, a.z };
            const bottom_b = [3]f32{ b.x, bottom_y, b.z };
            const top_a = [3]f32{ a.x, top_y, a.z };
            const top_b = [3]f32{ b.x, top_y, b.z };
            try self.addQuad(bottom_a, bottom_b, top_b, top_a, outward, color);
        }

        // Caps via ear clipping in XZ.
        var triangles: ArrayList([3]usize) = .empty;
        defer triangles.deinit(temp);
        try triangulatePolygon(temp, clean.items, &triangles);
        for (triangles.items) |tri| {
            const a = clean.items[tri[0]];
            const b = clean.items[tri[1]];
            const c = clean.items[tri[2]];
            const top_a = [3]f32{ a.x, top_y, a.z };
            const top_b = [3]f32{ b.x, top_y, b.z };
            const top_c = [3]f32{ c.x, top_y, c.z };
            try self.addTriangle(top_a, top_b, top_c, .{ 0, 1, 0 }, color);
            const bot_a = [3]f32{ a.x, bottom_y, a.z };
            const bot_b = [3]f32{ b.x, bottom_y, b.z };
            const bot_c = [3]f32{ c.x, bottom_y, c.z };
            try self.addTriangle(bot_a, bot_b, bot_c, .{ 0, -1, 0 }, color);
        }

        if (add_collider and top_y > bottom_y + eps) {
            var min_x: f32 = std.math.inf(f32);
            var max_x: f32 = -std.math.inf(f32);
            var min_z: f32 = std.math.inf(f32);
            var max_z: f32 = -std.math.inf(f32);
            for (clean.items) |point| {
                min_x = @min(min_x, point.x);
                max_x = @max(max_x, point.x);
                min_z = @min(min_z, point.z);
                max_z = @max(max_z, point.z);
            }
            if (max_x - min_x > eps and max_z - min_z > eps) {
                try self.colliders.append(self.allocator, .{
                    .center = .{ (min_x + max_x) * 0.5, (bottom_y + top_y) * 0.5, (min_z + max_z) * 0.5 },
                    .half_extents = .{ (max_x - min_x) * 0.5, (top_y - bottom_y) * 0.5, (max_z - min_z) * 0.5 },
                    .yaw = 0,
                });
            }
        }
    }
};

fn polygonArea2(points: []const Point2) f32 {
    var twice_area: f32 = 0;
    var j = points.len - 1;
    for (points, 0..) |point, i| {
        const prev = points[j];
        twice_area += prev.x * point.z - point.x * prev.z;
        j = i;
    }
    return twice_area;
}

fn pointInTriangle2D(p: Point2, a: Point2, b: Point2, c: Point2) bool {
    const ab = Point2{ .x = b.x - a.x, .z = b.z - a.z };
    const bc = Point2{ .x = c.x - b.x, .z = c.z - b.z };
    const ca = Point2{ .x = a.x - c.x, .z = a.z - c.z };
    const ap = Point2{ .x = p.x - a.x, .z = p.z - a.z };
    const bp = Point2{ .x = p.x - b.x, .z = p.z - b.z };
    const cp = Point2{ .x = p.x - c.x, .z = p.z - c.z };
    const c1 = ab.x * ap.z - ab.z * ap.x;
    const c2 = bc.x * bp.z - bc.z * bp.x;
    const c3 = ca.x * cp.z - ca.z * cp.x;
    const has_neg = c1 < -eps or c2 < -eps or c3 < -eps;
    const has_pos = c1 > eps or c2 > eps or c3 > eps;
    return !(has_neg and has_pos);
}

fn triangulatePolygon(temp: Allocator, points: []const Point2, out: *ArrayList([3]usize)) !void {
    const n = points.len;
    if (n < 3) return;
    const area2 = polygonArea2(points);
    var remaining: ArrayList(usize) = .empty;
    defer remaining.deinit(temp);
    try remaining.ensureTotalCapacity(temp, n);
    if (area2 > 0) {
        for (0..n) |i| remaining.appendAssumeCapacity(i);
    } else {
        var i = n;
        while (i > 0) {
            i -= 1;
            remaining.appendAssumeCapacity(i);
        }
    }

    while (remaining.items.len > 3) {
        var clipped = false;
        const count = remaining.items.len;
        for (0..count) |k| {
            const ia = remaining.items[(k + count - 1) % count];
            const ib = remaining.items[k];
            const ic = remaining.items[(k + 1) % count];
            const a = points[ia];
            const b = points[ib];
            const c = points[ic];
            const cross = (b.x - a.x) * (c.z - b.z) - (b.z - a.z) * (c.x - b.x);
            if (cross <= eps) continue;
            var contains = false;
            for (remaining.items, 0..) |other_index, other_pos| {
                if (other_pos == k or other_pos == (k + count - 1) % count or other_pos == (k + 1) % count) continue;
                const other = points[other_index];
                if (samePoint2(other, a) or samePoint2(other, b) or samePoint2(other, c)) continue;
                if (pointInTriangle2D(other, a, b, c)) {
                    contains = true;
                    break;
                }
            }
            if (contains) continue;
            try out.append(temp, .{ ia, ib, ic });
            _ = remaining.orderedRemove(k);
            clipped = true;
            break;
        }
        if (!clipped) {
            // Degenerate/self-intersecting outline: fall back to a fan over what remains.
            const first = remaining.items[0];
            var i: usize = 1;
            while (i + 1 < remaining.items.len) : (i += 1) {
                try out.append(temp, .{ first, remaining.items[i], remaining.items[i + 1] });
            }
            return;
        }
    }
    if (remaining.items.len == 3) {
        try out.append(temp, .{ remaining.items[0], remaining.items[1], remaining.items[2] });
    }
}

const Corner = struct {
    point: Point2,
    incoming: [2]f32, // unit direction in XZ (x,z)
    outgoing: [2]f32,
    side: WallSide,
};

const FreeEnd = struct {
    line_index: usize,
    point_index: usize,
    point: Point2,
    direction: [2]f32,
    kind: enum { start, end },
    side: WallSide,
};

fn cornerWedge(
    builder: *MeshBuilder,
    temp: Allocator,
    corner: Corner,
    base_y: f32,
    height: f32,
    thickness: f32,
    color: types.Color,
) !void {
    const incoming = corner.incoming;
    const outgoing = corner.outgoing;
    // turn = dot(cross(incoming3d, outgoing3d), up) = incoming.z*outgoing.x - incoming.x*outgoing.z.
    const turn = incoming[1] * outgoing[0] - incoming[0] * outgoing[1];
    const cosine = std.math.clamp(dot2(incoming, outgoing), -1, 1);
    if (cosine > 1 - turn_epsilon or cosine < -1 + turn_epsilon) return;
    if (@abs(turn) <= turn_epsilon) return;

    // right = cross(dir3d, up) in XZ = (-dir.z, dir.x).
    const right_incoming = [2]f32{ -incoming[1], incoming[0] };
    const right_outgoing = [2]f32{ -outgoing[1], outgoing[0] };

    var n0: [2]f32 = undefined;
    var n1: [2]f32 = undefined;
    var offset: f32 = undefined;
    if (corner.side == .centre) {
        const sign: f32 = if (turn > 0) 1 else -1;
        n0 = scale2(right_incoming, sign);
        n1 = scale2(right_outgoing, sign);
        offset = thickness * 0.5;
    } else {
        const outside = (corner.side == .left and turn < -turn_epsilon) or
            (corner.side == .right and turn > turn_epsilon);
        if (!outside) return;
        const sign: f32 = if (corner.side == .right) 1 else -1;
        n0 = scale2(right_incoming, sign);
        n1 = scale2(right_outgoing, sign);
        offset = thickness;
    }

    const p0_world = [2]f32{ corner.point.x + n0[0] * offset, corner.point.z + n0[1] * offset };
    const p1_world = [2]f32{ corner.point.x + n1[0] * offset, corner.point.z + n1[1] * offset };

    const ex = incoming;
    const ez = normalize2([2]f32{ -ex[1], ex[0] });
    const rel0 = [2]f32{ p0_world[0] - corner.point.x, p0_world[1] - corner.point.z };
    const rel1 = [2]f32{ p1_world[0] - corner.point.x, p1_world[1] - corner.point.z };
    const p0 = [2]f32{ dot2(rel0, ex), dot2(rel0, ez) };
    const p1 = [2]f32{ dot2(rel1, ex), dot2(rel1, ez) };
    const outgoing_local = [2]f32{ dot2(outgoing, ex), dot2(outgoing, ez) };

    const miter = intersectOutline(
        p0,
        .{ 1, 0 },
        p1,
        outgoing_local,
    ) orelse return;

    var points: [4][2]f32 = undefined;
    var point_count: usize = 0;
    points[point_count] = .{ 0, 0 };
    point_count += 1;
    points[point_count] = p0;
    point_count += 1;
    if (@sqrt(miter[0] * miter[0] + miter[1] * miter[1]) <= thickness * max_miter_distance) {
        points[point_count] = miter;
        point_count += 1;
    }
    points[point_count] = p1;
    point_count += 1;

    var min_x: f32 = std.math.inf(f32);
    var max_x: f32 = -std.math.inf(f32);
    var min_z: f32 = std.math.inf(f32);
    var max_z: f32 = -std.math.inf(f32);
    for (points[0..point_count]) |point| {
        min_x = @min(min_x, point[0]);
        max_x = @max(max_x, point[0]);
        min_z = @min(min_z, point[1]);
        max_z = @max(max_z, point[1]);
    }
    const centre_x = (min_x + max_x) * 0.5;
    const centre_z = (min_z + max_z) * 0.5;

    var outline_buf: [4]Point2 = undefined;
    for (points[0..point_count], 0..) |point, index| {
        const local_x = point[0] - centre_x;
        const local_z = point[1] - centre_z;
        const world_x = corner.point.x + ex[0] * (centre_x + local_x) + ez[0] * (centre_z + local_z);
        const world_z = corner.point.z + ex[1] * (centre_x + local_x) + ez[1] * (centre_z + local_z);
        outline_buf[index] = .{ .x = world_x, .z = world_z };
    }
    const outline = outline_buf[0..point_count];
    if (@abs(polygonArea2(outline)) <= thickness * thickness * 1.0e-9) return;

    // The wedge spans base_y..base_y+height; the corner point is already on the base plane
    // because walls always stand on their base_y across the whole polyline.
    try builder.addPrismWorld(temp, outline, base_y, base_y + height, color, false);
}

fn scale2(v: [2]f32, amount: f32) [2]f32 {
    return .{ v[0] * amount, v[1] * amount };
}

fn intersectOutline(p: [2]f32, d: [2]f32, q: [2]f32, e: [2]f32) ?[2]f32 {
    const denominator = d[0] * e[1] - d[1] * e[0];
    if (@abs(denominator) <= turn_epsilon) return null;
    const t = ((q[0] - p[0]) * e[1] - (q[1] - p[1]) * e[0]) / denominator;
    return .{ p[0] + d[0] * t, p[1] + d[1] * t };
}

fn addWallMesh(
    builder: *MeshBuilder,
    temp: Allocator,
    wall: *const Wall,
) !void {
    const color = wall.color.toRender();
    const half_height = wall.height * 0.5;
    const half_thickness = wall.thickness * 0.5;
    const up = [3]f32{ 0, 1, 0 };

    var corners: ArrayList(Corner) = .empty;
    defer corners.deinit(temp);
    var free_ends: ArrayList(FreeEnd) = .empty;
    defer free_ends.deinit(temp);

    for (wall.lines, 0..) |line, line_index| {
        const points = line.points;
        const segment_count = points.len - 1;
        const closed = points.len > 2 and samePoint2(points[0], points[points.len - 1]);
        const side: WallSide = if (wall.sides.len > line_index) wall.sides[line_index] else .centre;

        const directions = try temp.alloc(?[3]f32, segment_count);
        for (0..segment_count) |i| {
            directions[i] = segmentDirection(points[i], points[i + 1]);
        }

        for (0..segment_count) |segment_index| {
            const ex = directions[segment_index] orelse continue;
            const a = points[segment_index];
            const b = points[segment_index + 1];
            const length = segmentLength2D(a, b);
            if (length <= eps) continue;
            const ey = up;
            const ez = normalize3(cross3(ex, ey));
            const side_offset: f32 = switch (side) {
                .left => -half_thickness,
                .right => half_thickness,
                .centre => 0,
            };

            // Gather openings that belong to this segment.
            var along_cuts: ArrayList(f32) = .empty;
            defer along_cuts.deinit(temp);
            var vertical_cuts: ArrayList(f32) = .empty;
            defer vertical_cuts.deinit(temp);
            var openings: ArrayList(Opening) = .empty;
            defer openings.deinit(temp);
            for (wall.openings) |open| {
                if (open.line_index != line_index or open.segment_index != segment_index) continue;
                try openings.append(temp, open);
                try along_cuts.append(temp, std.math.clamp(open.start, 0, length));
                try along_cuts.append(temp, std.math.clamp(open.end, 0, length));
            }
            if (openings.items.len == 0) {
                const center = add3(
                    add3(
                        .{ (a.x + b.x) * 0.5, wall.base_y + half_height, (a.z + b.z) * 0.5 },
                        scale3(ez, side_offset),
                    ),
                    .{ 0, 0, 0 },
                );
                try builder.addBasisBox(center, ex, ey, ez, .{ length * 0.5, half_height, half_thickness }, color, yawFromDirection(ex));
                continue;
            }

            try along_cuts.append(temp, 0);
            try along_cuts.append(temp, length);
            try vertical_cuts.append(temp, 0);
            try vertical_cuts.append(temp, wall.height);
            for (openings.items) |open| {
                try vertical_cuts.append(temp, std.math.clamp(open.bottom, 0, wall.height));
                try vertical_cuts.append(temp, std.math.clamp(open.top, 0, wall.height));
            }
            sortUniqueF32(&along_cuts);
            sortUniqueF32(&vertical_cuts);

            for (0..along_cuts.items.len - 1) |ui| {
                const seg_u0 = along_cuts.items[ui];
                const seg_u1 = along_cuts.items[ui + 1];
                if (seg_u1 - seg_u0 <= eps) continue;
                const um = (seg_u0 + seg_u1) * 0.5;
                for (0..vertical_cuts.items.len - 1) |vi| {
                    const v0 = vertical_cuts.items[vi];
                    const v1 = vertical_cuts.items[vi + 1];
                    if (v1 - v0 <= eps) continue;
                    const vm = (v0 + v1) * 0.5;
                    var inside_opening = false;
                    for (openings.items) |open| {
                        if (um >= open.start and um <= open.end and vm >= open.bottom and vm <= open.top) {
                            inside_opening = true;
                            break;
                        }
                    }
                    if (inside_opening) continue;
                    const base_point = [3]f32{ a.x, wall.base_y, a.z };
                    const center = add3(
                        add3(
                            add3(base_point, scale3(ex, um)),
                            scale3(up, vm),
                        ),
                        scale3(ez, side_offset),
                    );
                    const cell_half = [3]f32{ (seg_u1 - seg_u0) * 0.5, (v1 - v0) * 0.5, half_thickness };
                    try builder.addBasisBox(center, ex, up, ez, cell_half, color, yawFromDirection(ex));
                }
            }
        }

        for (1..segment_count) |i| {
            const incoming = directions[i - 1] orelse continue;
            const outgoing = directions[i] orelse continue;
            try corners.append(temp, .{
                .point = points[i],
                .incoming = .{ incoming[0], incoming[2] },
                .outgoing = .{ outgoing[0], outgoing[2] },
                .side = side,
            });
        }
        if (closed and segment_count > 0) {
            const incoming = directions[segment_count - 1] orelse null;
            const outgoing = directions[0] orelse null;
            if (incoming != null and outgoing != null) {
                try corners.append(temp, .{
                    .point = points[0],
                    .incoming = .{ incoming.?[0], incoming.?[2] },
                    .outgoing = .{ outgoing.?[0], outgoing.?[2] },
                    .side = side,
                });
            }
        }
        if (!closed and segment_count > 0) {
            if (directions[0]) |start| {
                try free_ends.append(temp, .{
                    .line_index = line_index,
                    .point_index = 0,
                    .point = points[0],
                    .direction = .{ start[0], start[2] },
                    .kind = .start,
                    .side = side,
                });
            }
            if (directions[segment_count - 1]) |end| {
                try free_ends.append(temp, .{
                    .line_index = line_index,
                    .point_index = segment_count,
                    .point = points[segment_count],
                    .direction = .{ end[0], end[2] },
                    .kind = .end,
                    .side = side,
                });
            }
        }
    }

    // Pair free ends snapped to the same point, exactly as the reference wall builder does.
    if (free_ends.items.len > 1) {
        const paired = try temp.alloc(bool, free_ends.items.len);
        @memset(paired, false);
        for (0..free_ends.items.len) |i| {
            if (paired[i]) continue;
            const first = free_ends.items[i];
            var group: [16]usize = undefined;
            var group_count: usize = 0;
            for (i..free_ends.items.len) |j| {
                if (paired[j]) continue;
                if (samePoint2(first.point, free_ends.items[j].point)) {
                    if (group_count < group.len) {
                        group[group_count] = j;
                        group_count += 1;
                    }
                    paired[j] = true;
                }
            }
            if (group_count != 2) continue;
            const other = free_ends.items[group[1]];
            const both_centre = first.side == .centre and other.side == .centre;
            const same_side = if (first.kind != other.kind and first.side == other.side) first.side else null;
            if (!both_centre and same_side == null) continue;

            var incoming: [2]f32 = undefined;
            var outgoing: [2]f32 = undefined;
            var side: WallSide = undefined;
            if (first.kind == .end and other.kind == .start) {
                incoming = first.direction;
                outgoing = other.direction;
                side = if (both_centre) .centre else first.side;
            } else if (first.kind == .start and other.kind == .end) {
                incoming = other.direction;
                outgoing = first.direction;
                side = if (both_centre) .centre else first.side;
            } else if (both_centre and first.kind == .end) {
                incoming = first.direction;
                outgoing = scale2(other.direction, -1);
                side = .centre;
            } else if (both_centre) {
                incoming = scale2(first.direction, -1);
                outgoing = other.direction;
                side = .centre;
            } else {
                continue;
            }
            try corners.append(temp, .{
                .point = first.point,
                .incoming = incoming,
                .outgoing = outgoing,
                .side = side,
            });
        }
    }

    for (corners.items) |corner| {
        try cornerWedge(builder, temp, corner, wall.base_y, wall.height, wall.thickness, color);
    }
}

fn sortUniqueF32(list: *ArrayList(f32)) void {
    const items = list.items;
    std.mem.sort(f32, items, {}, struct {
        fn lessThan(_: void, a: f32, b: f32) bool {
            return a < b;
        }
    }.lessThan);
    var write: usize = 0;
    for (items) |value| {
        if (write == 0 or @abs(value - items[write - 1]) > eps) {
            items[write] = value;
            write += 1;
        }
    }
    list.items.len = write;
}

fn addBoxMesh(builder: *MeshBuilder, box: *const Box) !void {
    const yaw = box.yaw;
    const c = @cos(yaw);
    const s = @sin(yaw);
    const ex = [3]f32{ c, 0, -s };
    const ey = [3]f32{ 0, 1, 0 };
    const ez = [3]f32{ s, 0, c };
    try builder.addBasisBox(box.position, ex, ey, ez, box.half_extents, box.color.toRender(), yaw);
}

fn addPrismMesh(builder: *MeshBuilder, temp: Allocator, prism: *const Prism) !void {
    var outline: ArrayList(Point2) = .empty;
    defer outline.deinit(temp);
    try outline.ensureTotalCapacity(temp, prism.points.len);
    const yaw = prism.yaw;
    const c = @cos(yaw);
    const s = @sin(yaw);
    for (prism.points) |point| {
        const wx = prism.center[0] + point.x * c + point.z * s;
        const wz = prism.center[2] - point.x * s + point.z * c;
        outline.appendAssumeCapacity(.{ .x = wx, .z = wz });
    }
    const bottom = prism.center[1] - prism.height * 0.5;
    const top = prism.center[1] + prism.height * 0.5;
    try builder.addPrismWorld(temp, outline.items, bottom, top, prism.color.toRender(), true);
}

/// Build a combined CPU mesh with vertex colours and collision boxes for a level asset.
pub fn buildMesh(allocator: Allocator, level: *const Level) Error!MeshBuild {
    try level.validate();
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const temp = arena.allocator();

    var builder = MeshBuilder{ .allocator = allocator };
    errdefer builder.deinit();

    for (level.walls.items) |*wall| try addWallMesh(&builder, temp, wall);
    for (level.boxes.items) |*box| try addBoxMesh(&builder, box);
    for (level.prisms.items) |*prism| try addPrismMesh(&builder, temp, prism);

    var build = MeshBuild{
        .allocator = allocator,
        .vertices = try builder.vertices.toOwnedSlice(allocator),
        .indices = try builder.indices.toOwnedSlice(allocator),
        .colliders = try builder.colliders.toOwnedSlice(allocator),
    };
    errdefer build.deinit();
    if (build.vertices.len != 0) {
        var min = [3]f32{ std.math.inf(f32), std.math.inf(f32), std.math.inf(f32) };
        var max = [3]f32{ -std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
        for (build.vertices) |vertex| {
            for (0..3) |axis| {
                min[axis] = @min(min[axis], vertex.position[axis]);
                max[axis] = @max(max[axis], vertex.position[axis]);
            }
        }
        build.bounds_min = min;
        build.bounds_max = max;
    }
    return build;
}

const testing = std.testing;

test "level asset encodes deterministically and round-trips walls, boxes, prisms, and openings" {
    const allocator = testing.allocator;
    var level = Level.init(allocator);
    defer level.deinit();

    const line_points = [_]Point2{
        .{ .x = 0, .z = 0 },
        .{ .x = 4, .z = 0 },
        .{ .x = 4, .z = 3 },
        .{ .x = 0, .z = 3 },
    };
    const lines = [_]WallLine{.{ .points = @constCast(&line_points) }};
    const sides = [_]WallSide{.right};
    const openings = [_]Opening{.{
        .line_index = 0,
        .segment_index = 0,
        .start = 1.0,
        .end = 2.0,
        .bottom = 0.0,
        .top = 2.2,
    }};
    _ = try level.addWall(.{
        .name = @constCast("outer"),
        .base_y = 0.5,
        .height = 3.0,
        .thickness = 0.2,
        .sides = @constCast(&sides),
        .lines = @constCast(&lines),
        .openings = @constCast(&openings),
        .color = Color.fromRgb(206, 210, 197),
        .material = @constCast("plaster"),
    });
    _ = try level.addBox(.{
        .name = @constCast("desk"),
        .position = .{ 1, 0.55, 2 },
        .half_extents = .{ 0.6, 0.55, 1.3 },
        .yaw = 0.25,
        .color = Color.fromRgb(52, 43, 31),
        .material = @constCast("timber"),
    });
    const footprint = [_]Point2{
        .{ .x = -2, .z = -2 },
        .{ .x = 2, .z = -2 },
        .{ .x = 2, .z = 0 },
        .{ .x = 0, .z = 0 },
        .{ .x = 0, .z = 2 },
        .{ .x = -2, .z = 2 },
    };
    _ = try level.addPrism(.{
        .name = @constCast("ceiling"),
        .center = .{ 0, 3.5, 0 },
        .height = 0.4,
        .yaw = -0.1,
        .points = @constCast(&footprint),
        .color = Color.fromRgb(216, 215, 205),
        .material = @constCast("plaster"),
    });

    const first = try encode(allocator, &level);
    defer allocator.free(first);
    const second = try encode(allocator, &level);
    defer allocator.free(second);
    try testing.expectEqualSlices(u8, first, second);

    var restored = try decode(allocator, first);
    defer restored.deinit();
    try testing.expectEqual(@as(usize, 1), restored.walls.items.len);
    try testing.expectEqualStrings("outer", restored.walls.items[0].name);
    try testing.expectEqual(@as(usize, 4), restored.walls.items[0].lines[0].points.len);
    try testing.expectEqual(WallSide.right, restored.walls.items[0].sides[0]);
    try testing.expectEqual(@as(f32, 2.2), restored.walls.items[0].openings[0].top);
    try testing.expectEqual(@as(usize, 1), restored.boxes.items.len);
    try testing.expectEqual(@as(f32, 0.25), restored.boxes.items[0].yaw);
    try testing.expectEqual(@as(usize, 6), restored.prisms.items[0].points.len);

    const reencoded = try encode(allocator, &restored);
    defer allocator.free(reencoded);
    try testing.expectEqualSlices(u8, first, reencoded);

    // A newer or malformed version must not be guessed at.
    const bad_version = try allocator.dupe(u8, first);
    defer allocator.free(bad_version);
    bad_version[magic.len] = 99;
    try testing.expectError(error.UnsupportedVersion, decode(allocator, bad_version));
    try testing.expectError(error.CorruptLevel, decode(allocator, first[0 .. first.len - 1]));
}

test "wall mesh includes mitres and opening leaves a doorway gap in collision" {
    const allocator = testing.allocator;
    var level = Level.init(allocator);
    defer level.deinit();

    const line_points = [_]Point2{
        .{ .x = 0, .z = 0 },
        .{ .x = 4, .z = 0 },
    };
    const lines = [_]WallLine{.{ .points = @constCast(&line_points) }};
    const openings = [_]Opening{.{
        .line_index = 0,
        .segment_index = 0,
        .start = 1.0,
        .end = 2.2,
        .bottom = 0,
        .top = 2.1,
    }};
    _ = try level.addWall(.{
        .height = 3.0,
        .thickness = 0.2,
        .lines = @constCast(&lines),
        .openings = @constCast(&openings),
        .color = Color.fromRgb(200, 200, 200),
    });

    var build = try buildMesh(allocator, &level);
    defer build.deinit();
    try testing.expect(build.vertices.len > 0);
    try testing.expectEqual(@as(usize, 0), build.indices.len % 3);
    // The doorway splits the segment into left/right jambs, a header over the opening, and
    // the pieces on either side of the header cut; every solid cell gets a collider.
    try testing.expectEqual(@as(usize, 5), build.colliders.len);
    for (build.colliders) |collider| {
        // No collider covers the doorway centre at eye height.
        const inside_gap = collider.center[0] > 1.0 and collider.center[0] < 2.2 and
            collider.center[1] > 0.0 and collider.center[1] < 2.1;
        try testing.expect(!inside_gap);
    }
    // One collider spans above the doorway; its vertical centre is above 2.1m.
    var saw_header = false;
    for (build.colliders) |collider| {
        if (collider.center[1] > 2.1) saw_header = true;
    }
    try testing.expect(saw_header);
}

test "L-shaped wall adds a mitre wedge and prism mesh computes bounds" {
    const allocator = testing.allocator;
    var level = Level.init(allocator);
    defer level.deinit();

    const line_points = [_]Point2{
        .{ .x = 0, .z = 0 },
        .{ .x = 4, .z = 0 },
        .{ .x = 4, .z = 3 },
    };
    const lines = [_]WallLine{.{ .points = @constCast(&line_points) }};
    _ = try level.addWall(.{
        .height = 2.5,
        .thickness = 0.4,
        .lines = @constCast(&lines),
        .color = Color.fromRgb(210, 210, 200),
    });
    const footprint = [_]Point2{
        .{ .x = -3, .z = -3 },
        .{ .x = 3, .z = -3 },
        .{ .x = 3, .z = 3 },
        .{ .x = -3, .z = 3 },
    };
    _ = try level.addPrism(.{
        .center = .{ 0, 5, 0 },
        .height = 0.5,
        .points = @constCast(&footprint),
        .color = Color.fromRgb(180, 180, 190),
    });

    var build = try buildMesh(allocator, &level);
    defer build.deinit();
    try testing.expect(build.vertices.len > 0);
    try testing.expect(build.colliders.len >= 3);
    try testing.expectApproxEqAbs(@as(f32, -3.0), build.bounds_min[0], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 5.25), build.bounds_max[1], 0.001);
    // Wall mesh with an L corner has more geometry than two boxes (the wedge adds triangles).
    const two_box_vertices = 2 * 24;
    try testing.expect(build.vertices.len > two_box_vertices + 36);
}
