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

pub const ComponentMeta = struct {
    id: ComponentId,
    /// Stable document/serialization name. Must be chosen deliberately and changed only via
    /// an explicit migration.
    name: []const u8,
    /// Zig type name used to resolve the typed API. Not a file-format identifier.
    type_name: []const u8,
    size: usize,
    alignment: usize,
};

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
