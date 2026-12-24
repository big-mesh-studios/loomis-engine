//! Component identity and registration metadata.
//!
//! Component storage is dynamically registered so the inspector, serializer, and scripting
//! bindings can operate on the same components as compiled game systems. A component must be
//! plain data: owned allocations belong in resources or assets referenced by handles. This
//! keeps snapshotting and safe points deterministic.

const std = @import("std");

pub const ComponentId = enum(u32) {
    _,
};

pub const FieldKind = enum {
    f32,
    f64,
    i64,
    u64,
    boolean,
    /// Composite or otherwise opaque plain-data field. The whole field is copied as bytes.
    bytes,
};

pub const FieldMeta = struct {
    name: []const u8,
    kind: FieldKind,
    offset: usize,
    size: usize,
};

pub const Value = union(FieldKind) {
    f32: f32,
    f64: f64,
    i64: i64,
    u64: u64,
    boolean: bool,
    bytes: []const u8,

    pub fn kind(self: Value) FieldKind {
        return std.meta.activeTag(self);
    }
};

pub const ComponentMeta = struct {
    id: ComponentId,
    /// Stable document/serialization name. Must be chosen deliberately and changed only via
    /// an explicit migration.
    name: []const u8,
    /// Zig type name used to resolve the typed API. Not a file-format identifier.
    type_name: []const u8,
    size: usize,
    alignment: usize,
    fields: []const FieldMeta,
    /// Derived/runtime-only components are rebuilt deterministically from authoritative state
    /// and are excluded from world snapshots.
    runtime_only: bool = false,
};

/// Generate field metadata from a plain-data component type using Zig's compile-time type
/// information. Scalar fields use typed values; nested structs, arrays, IDs, and unions are
/// exposed as fixed-size byte fields until dedicated value kinds exist for them.
pub fn fieldMetas(comptime T: type) []const FieldMeta {
    return comptime blk: {
        const info = @typeInfo(T);
        if (info != .@"struct") break :blk &.{};
        const result = blk2: {
            var fields: [info.@"struct".field_types.len]FieldMeta = undefined;
            for (info.@"struct".field_types, 0..) |field_type, index| {
                const name: []const u8 = info.@"struct".field_names[index];
                fields[index] = .{
                    .name = name,
                    .kind = kindFor(field_type),
                    .offset = @offsetOf(T, info.@"struct".field_names[index]),
                    .size = @sizeOf(field_type),
                };
            }
            break :blk2 fields;
        };
        break :blk &result;
    };
}

fn kindFor(comptime T: type) FieldKind {
    return switch (T) {
        f32 => .f32,
        f64 => .f64,
        i32, i64 => .i64,
        u32, u64 => .u64,
        bool => .boolean,
        else => switch (@typeInfo(T)) {
            .@"enum" => if (@sizeOf(T) == @sizeOf(u32) or @sizeOf(T) == @sizeOf(u64)) .u64 else .bytes,
            else => .bytes,
        },
    };
}

pub fn findField(fields: []const FieldMeta, name: []const u8) ?*const FieldMeta {
    for (fields) |*field| {
        if (std.mem.eql(u8, field.name, name)) return field;
    }
    return null;
}

/// Read a reflected field from plain component memory into an owning value for scalars, or a
/// borrowed byte slice for composite fields.
pub fn readField(component: *const anyopaque, field: *const FieldMeta) Value {
    const base: [*]const u8 = @ptrCast(component);
    return switch (field.kind) {
        .f32 => .{ .f32 = @as(*align(1) const f32, @ptrCast(base + field.offset)).* },
        .f64 => .{ .f64 = @as(*align(1) const f64, @ptrCast(base + field.offset)).* },
        .i64 => blk: {
            const pointer: *align(1) const i32 = @ptrCast(base + field.offset);
            break :blk .{ .i64 = if (field.size == @sizeOf(i32)) pointer.* else @as(*align(1) const i64, @ptrCast(base + field.offset)).* };
        },
        .u64 => blk: {
            const pointer: *align(1) const u32 = @ptrCast(base + field.offset);
            break :blk .{ .u64 = if (field.size == @sizeOf(u32)) pointer.* else @as(*align(1) const u64, @ptrCast(base + field.offset)).* };
        },
        .boolean => .{ .boolean = @as(*align(1) const bool, @ptrCast(base + field.offset)).* },
        .bytes => .{ .bytes = (base + field.offset)[0..field.size] },
    };
}

/// Write a reflected value into component memory. Checks that the value kind and byte length
/// match the field before touching storage.
pub fn writeField(component: *anyopaque, field: *const FieldMeta, value: Value) error{FieldTypeMismatch}!void {
    if (value.kind() != field.kind) return error.FieldTypeMismatch;
    const base: [*]u8 = @ptrCast(component);
    switch (value) {
        .f32 => |scalar| @as(*align(1) f32, @ptrCast(base + field.offset)).* = scalar,
        .f64 => |scalar| @as(*align(1) f64, @ptrCast(base + field.offset)).* = scalar,
        .i64 => |scalar| {
            if (field.size == @sizeOf(i32)) {
                @as(*align(1) i32, @ptrCast(base + field.offset)).* = @intCast(scalar);
            } else {
                @as(*align(1) i64, @ptrCast(base + field.offset)).* = scalar;
            }
        },
        .u64 => |scalar| {
            if (field.size == @sizeOf(u32)) {
                @as(*align(1) u32, @ptrCast(base + field.offset)).* = @intCast(scalar);
            } else {
                @as(*align(1) u64, @ptrCast(base + field.offset)).* = scalar;
            }
        },
        .boolean => |flag| @as(*align(1) bool, @ptrCast(base + field.offset)).* = flag,
        .bytes => |data| {
            if (data.len != field.size) return error.FieldTypeMismatch;
            @memcpy((base + field.offset)[0..field.size], data);
        },
    }
}

/// Plain-data check shared by components and resources. It intentionally rejects pointers,
/// slices, and untagged unions because they either own memory or contain pointers. Engine
/// handles, IDs, numeric values, fixed arrays, optionals of plain data, and tagged unions of
/// plain data are accepted. This is what makes snapshots and copies deterministic.
pub fn isPlainData(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .void, .bool, .int, .float, .@"enum", .error_set, .null => true,
        .array => |info| isPlainData(info.child),
        .vector => |info| isPlainData(info.child),
        .optional => |info| isPlainData(info.child),
        .@"struct" => |info| blk: {
            for (info.field_types) |field_type| {
                if (!isPlainData(field_type)) break :blk false;
            }
            break :blk true;
        },
        .@"union" => |info| blk: {
            if (info.tag_type == null) break :blk false;
            for (info.field_types) |field_type| {
                if (!isPlainData(field_type)) break :blk false;
            }
            break :blk true;
        },
        else => false,
    };
}
