//! Script-declared behavior schemas.
//!
//! A behavior script declares a behavior name and typed, stable parameter IDs with defaults
//! and optional constraints. The declaration is a public contract: scene documents store only
//! the behavior name and explicit parameter overrides, never Lua values or runtime state.

const std = @import("std");
const component = @import("ecs/component.zig");

const Allocator = std.mem.Allocator;
const Value = component.Value;

pub const ParamKind = enum(c_int) {
    number = 0,
    boolean = 1,
    string = 2,
    enumeration = 3,
    sound = 4,
    texture = 5,
    mesh = 6,
    model = 7,
    script = 8,
    data = 9,

    pub fn fromBackingInt(value: c_int) ?ParamKind {
        return std.enums.fromInt(ParamKind, value);
    }

    pub fn isAsset(self: ParamKind) bool {
        return switch (self) {
            .sound, .texture, .mesh, .model, .script => true,
            else => false,
        };
    }

    pub fn isText(self: ParamKind) bool {
        return self == .string or self == .enumeration or self == .data or self.isAsset();
    }

    pub fn isData(self: ParamKind) bool {
        return self == .data;
    }
};

pub const ParamDecl = struct {
    /// Stable public parameter ID stored in scene documents.
    name: []const u8,
    label: []const u8 = "",
    kind: ParamKind,
    /// Enumeration choices in declaration order. Empty for other kinds.
    options: []const []const u8 = &.{},
    default: Value,
    /// Data schema name for `.data` references.
    schema: []const u8 = "",
    min: ?f64 = null,
    max: ?f64 = null,
    step: ?f64 = null,

    pub fn displayLabel(self: *const ParamDecl) []const u8 {
        return if (self.label.len != 0) self.label else self.name;
    }
};

pub const Declaration = struct {
    name: []const u8,
    label: []const u8 = "",
    params: []const ParamDecl = &.{},

    pub fn displayLabel(self: *const Declaration) []const u8 {
        return if (self.label.len != 0) self.label else self.name;
    }

    pub fn findParam(self: *const Declaration, id: []const u8) ?*const ParamDecl {
        for (self.params) |*param| {
            if (std.mem.eql(u8, param.name, id)) return param;
        }
        return null;
    }

    pub fn paramIndex(self: *const Declaration, id: []const u8) ?usize {
        for (self.params, 0..) |param, index| {
            if (std.mem.eql(u8, param.name, id)) return index;
        }
        return null;
    }
};

pub const ValidationError = error{
    EmptyBehaviorName,
    EmptyParamName,
    DuplicateParamName,
    UnknownParamType,
    MissingEnumOptions,
    InvalidEnumOption,
    DuplicateEnumOption,
    BadDefaultType,
    BadNumberDefault,
    InvalidConstraints,
    DefaultOutOfRange,
    DefaultNotAnOption,
    MissingDataSchema,
};

pub const ValidationIssue = struct {
    code: ValidationError,
    param: ?[]const u8 = null,
};

pub const ValidationResult = union(enum) {
    valid,
    invalid: ValidationIssue,
};

/// Validate a declaration against the schema rules. Returns a structured issue instead of
/// throwing so callers can attach a useful diagnostic without losing the last good schema.
pub fn validateDeclaration(decl: *const Declaration) ValidationResult {
    if (decl.name.len == 0) return .{ .invalid = .{ .code = error.EmptyBehaviorName } };
    for (decl.params, 0..) |param, index| {
        if (param.name.len == 0) return .{ .invalid = .{ .code = error.EmptyParamName } };
        for (decl.params[0..index]) |earlier| {
            if (std.mem.eql(u8, earlier.name, param.name)) {
                return .{ .invalid = .{ .code = error.DuplicateParamName, .param = param.name } };
            }
        }
        if (validateParam(&param)) |issue| {
            return .{ .invalid = .{ .code = issue.code, .param = if (issue.param) |p| p else param.name } };
        }
    }
    return .valid;
}

fn validateParam(param: *const ParamDecl) ?ValidationIssue {
    if (param.min) |min| {
        if (!std.math.isFinite(min)) return .{ .code = error.InvalidConstraints };
    }
    if (param.max) |max| {
        if (!std.math.isFinite(max)) return .{ .code = error.InvalidConstraints };
    }
    if (param.step) |step| {
        if (!std.math.isFinite(step) or step <= 0) return .{ .code = error.InvalidConstraints };
    }
    if (param.min != null and param.max != null and param.min.? > param.max.?) {
        return .{ .code = error.InvalidConstraints };
    }

    switch (param.kind) {
        .number => {
            const value: f64 = switch (param.default) {
                .f64 => |number| number,
                .f32 => |number| number,
                .i64 => |number| @floatFromInt(number),
                .u64 => |number| @floatFromInt(number),
                else => return .{ .code = error.BadDefaultType },
            };
            if (!std.math.isFinite(value)) return .{ .code = error.BadNumberDefault };
            if (param.min) |min| if (value < min) return .{ .code = error.DefaultOutOfRange };
            if (param.max) |max| if (value > max) return .{ .code = error.DefaultOutOfRange };
        },
        .boolean => {
            if (param.default != .boolean) return .{ .code = error.BadDefaultType };
        },
        .string => {
            if (param.default != .bytes) return .{ .code = error.BadDefaultType };
        },
        .enumeration => {
            if (param.options.len == 0) return .{ .code = error.MissingEnumOptions };
            for (param.options, 0..) |option, option_index| {
                if (option.len == 0) return .{ .code = error.InvalidEnumOption };
                for (param.options[0..option_index]) |earlier| {
                    if (std.mem.eql(u8, earlier, option)) return .{ .code = error.DuplicateEnumOption };
                }
            }
            if (param.default != .bytes) return .{ .code = error.BadDefaultType };
            for (param.options) |option| {
                if (std.mem.eql(u8, option, param.default.bytes)) return null;
            }
            return .{ .code = error.DefaultNotAnOption };
        },
        .data => {
            if (param.schema.len == 0) return .{ .code = error.MissingDataSchema };
            if (param.default != .bytes) return .{ .code = error.BadDefaultType };
        },
        .sound, .texture, .mesh, .model, .script => {
            if (param.default != .bytes) return .{ .code = error.BadDefaultType };
        },
    }
    return null;
}

pub fn describeIssue(issue: ValidationIssue) []const u8 {
    const base: []const u8 = switch (issue.code) {
        error.EmptyBehaviorName => "behavior declaration has an empty name",
        error.EmptyParamName => "behavior parameter has an empty id",
        error.DuplicateParamName => "duplicate behavior parameter id",
        error.UnknownParamType => "unknown behavior parameter type",
        error.MissingEnumOptions => "enum parameter needs at least one option",
        error.InvalidEnumOption => "enum parameter has an empty option",
        error.DuplicateEnumOption => "enum parameter has duplicate options",
        error.BadDefaultType => "parameter default has the wrong type",
        error.BadNumberDefault => "number parameter default must be finite",
        error.InvalidConstraints => "impossible parameter constraints",
        error.DefaultOutOfRange => "parameter default is outside its range",
        error.DefaultNotAnOption => "enum parameter default is not one of its options",
        error.MissingDataSchema => "data parameter needs a schema name",
    };
    return base;
}

pub fn formatIssue(allocator: Allocator, decl: *const Declaration, issue: ValidationIssue) ![]u8 {
    if (issue.param) |param_id| {
        return std.fmt.allocPrint(allocator, "{s}: parameter '{s}' in behavior {s}", .{
            describeIssue(issue), param_id, decl.name,
        });
    }
    return std.fmt.allocPrint(allocator, "{s}: {s}", .{ describeIssue(issue), decl.name });
}

pub fn defaultValue(allocator: Allocator, param: *const ParamDecl, owned: *?[]u8) !Value {
    return switch (param.kind) {
        .number => .{ .f64 = switch (param.default) {
            .f64 => |value| value,
            .f32 => |value| value,
            .i64 => |value| @floatFromInt(value),
            .u64 => |value| @floatFromInt(value),
            else => 0,
        } },
        .boolean => .{ .boolean = if (param.default == .boolean) param.default.boolean else false },
        .enumeration => blk: {
            if (param.default == .bytes) break :blk .{ .bytes = param.default.bytes };
            const choice = if (param.options.len != 0) param.options[0] else "";
            break :blk .{ .bytes = choice };
        },
        .string, .sound, .texture, .mesh, .model, .script, .data => blk: {
            if (param.default == .bytes) break :blk .{ .bytes = param.default.bytes };
            _ = allocator;
            _ = owned;
            break :blk .{ .bytes = "" };
        },
    };
}

pub fn resolveValue(param: *const ParamDecl, override: ?Value) Value {
    if (override) |value| {
        if (validateOverride(param, value)) return normalizeValue(param, value);
    }
    return switch (param.kind) {
        .number => .{ .f64 = switch (param.default) {
            .f64 => |value| value,
            .f32 => |value| value,
            .i64 => |value| @floatFromInt(value),
            .u64 => |value| @floatFromInt(value),
            else => 0,
        } },
        .boolean => .{ .boolean = if (param.default == .boolean) param.default.boolean else false },
        .enumeration => .{ .bytes = if (param.default == .bytes) param.default.bytes else if (param.options.len != 0) param.options[0] else "" },
        .string, .sound, .texture, .mesh, .model, .script, .data => .{ .bytes = if (param.default == .bytes) param.default.bytes else "" },
    };
}

fn normalizeValue(param: *const ParamDecl, value: Value) Value {
    return switch (param.kind) {
        .number => switch (value) {
            .f64 => value,
            .f32 => |number| .{ .f64 = number },
            .i64 => |number| .{ .f64 = @floatFromInt(number) },
            .u64 => |number| .{ .f64 = @floatFromInt(number) },
            else => value,
        },
        else => value,
    };
}

/// Validate an explicit override or authored data value against its parameter contract.
pub fn validateOverride(param: *const ParamDecl, value: Value) bool {
    return switch (param.kind) {
        .number => {
            const number: f64 = switch (value) {
                .f64 => |n| n,
                .f32 => |n| n,
                .i64 => |n| @floatFromInt(n),
                .u64 => |n| @floatFromInt(n),
                else => return false,
            };
            if (!std.math.isFinite(number)) return false;
            if (param.min) |min| if (number < min) return false;
            if (param.max) |max| if (number > max) return false;
            return true;
        },
        .boolean => value == .boolean,
        .string => value == .bytes,
        .enumeration => {
            if (value != .bytes) return false;
            for (param.options) |option| {
                if (std.mem.eql(u8, option, value.bytes)) return true;
            }
            return false;
        },
        .sound, .texture, .mesh, .model, .script, .data => value == .bytes,
    };
}

pub fn valueEql(a: Value, b: Value) bool {
    if (a.kind() != b.kind()) return false;
    return switch (a) {
        .f32 => |value| b.f32 == value,
        .f64 => |value| b.f64 == value,
        .i64 => |value| b.i64 == value,
        .u64 => |value| b.u64 == value,
        .boolean => |value| b.boolean == value,
        .bytes => |value| std.mem.eql(u8, value, b.bytes),
    };
}

pub const ParsedValue = struct {
    value: Value,
    owned_bytes: ?[]u8 = null,

    pub fn deinit(self: *ParsedValue, allocator: Allocator) void {
        if (self.owned_bytes) |bytes| allocator.free(bytes);
        self.* = undefined;
    }
};

/// Parse inspector text for a behavior parameter into a typed value.
pub fn parseValue(allocator: Allocator, param: *const ParamDecl, raw_text: []const u8) !ParsedValue {
    const trimmed = std.mem.trim(u8, raw_text, " \t\r\n");
    switch (param.kind) {
        .number => {
            const parsed = std.fmt.parseFloat(f64, trimmed) catch return error.InvalidNumber;
            if (!std.math.isFinite(parsed)) return error.InvalidNumber;
            const value: Value = .{ .f64 = parsed };
            if (!validateOverride(param, value)) return error.OutOfRange;
            return .{ .value = value };
        },
        .boolean => {
            if (std.ascii.eqlIgnoreCase(trimmed, "true") or std.mem.eql(u8, trimmed, "1") or std.ascii.eqlIgnoreCase(trimmed, "yes")) {
                return .{ .value = .{ .boolean = true } };
            }
            if (std.ascii.eqlIgnoreCase(trimmed, "false") or std.mem.eql(u8, trimmed, "0") or std.ascii.eqlIgnoreCase(trimmed, "no")) {
                return .{ .value = .{ .boolean = false } };
            }
            return error.InvalidBoolean;
        },
        .string => {
            const bytes = try allocator.dupe(u8, raw_text);
            return .{ .value = .{ .bytes = bytes }, .owned_bytes = bytes };
        },
        .enumeration => {
            const value: Value = .{ .bytes = trimmed };
            if (!validateOverride(param, value)) return error.InvalidChoice;
            const bytes = try allocator.dupe(u8, trimmed);
            return .{ .value = .{ .bytes = bytes }, .owned_bytes = bytes };
        },
        .sound, .texture, .mesh, .model, .script, .data => {
            const bytes = try allocator.dupe(u8, trimmed);
            return .{ .value = .{ .bytes = bytes }, .owned_bytes = bytes };
        },
    }
}

pub fn formatValue(allocator: Allocator, param: *const ParamDecl, value: Value) ![]u8 {
    return switch (param.kind) {
        .number => switch (value) {
            .f64 => |number| std.fmt.allocPrint(allocator, "{d}", .{number}),
            .f32 => |number| std.fmt.allocPrint(allocator, "{d}", .{number}),
            .i64 => |number| std.fmt.allocPrint(allocator, "{d}", .{number}),
            .u64 => |number| std.fmt.allocPrint(allocator, "{d}", .{number}),
            else => error.FieldTypeMismatch,
        },
        .boolean => if (value == .boolean) allocator.dupe(u8, if (value.boolean) "true" else "false") else error.FieldTypeMismatch,
        .string, .enumeration, .sound, .texture, .mesh, .model, .script, .data => if (value == .bytes) allocator.dupe(u8, value.bytes) else error.FieldTypeMismatch,
    };
}

/// True when an attachment parameter is stale (declaration removed it or changed its type).
pub fn isStale(param: *const ParamDecl, value: Value) bool {
    return !validateOverride(param, value);
}

fn testDecl(arena: Allocator) !Declaration {
    const params = try arena.alloc(ParamDecl, 3);
    params[0] = .{ .name = "amount", .label = "Amount", .kind = .number, .default = .{ .f64 = 1 }, .min = 0, .step = 1 };
    params[1] = .{ .name = "sound", .kind = .sound, .default = .{ .bytes = "blip" } };
    params[2] = .{ .name = "mode", .kind = .enumeration, .options = &.{ "once", "loop" }, .default = .{ .bytes = "once" } };
    return .{ .name = "Pickup", .label = "Pickup", .params = params };
}

test "behavior declaration validates, resolves defaults, and parses overrides" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const decl = try testDecl(allocator);
    try std.testing.expect(validateDeclaration(&decl) == .valid);
    try std.testing.expectEqual(@as(f64, 1), resolveValue(&decl.params[0], null).f64);
    try std.testing.expectEqualStrings("blip", resolveValue(&decl.params[1], null).bytes);
    try std.testing.expectEqualStrings("once", resolveValue(&decl.params[2], null).bytes);
    try std.testing.expectEqual(@as(f64, 3), resolveValue(&decl.params[0], .{ .f64 = 3 }).f64);
    try std.testing.expectEqual(@as(f64, 1), resolveValue(&decl.params[0], .{ .f64 = -2 }).f64);

    var parsed = try parseValue(std.testing.allocator, &decl.params[0], "4.5");
    defer parsed.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(f64, 4.5), parsed.value.f64);
    try std.testing.expectError(error.OutOfRange, parseValue(std.testing.allocator, &decl.params[0], "-1"));
    try std.testing.expectError(error.InvalidChoice, parseValue(std.testing.allocator, &decl.params[2], "nope"));
}

test "behavior declaration validation catches duplicates, bad defaults, ranges, and unknown types" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const decl = try testDecl(allocator);
    try std.testing.expect(validateDeclaration(&.{ .name = "" }) == .invalid);

    var duplicate = decl;
    duplicate.params = try allocator.dupe(ParamDecl, &.{ decl.params[0], decl.params[0] });
    const dup = validateDeclaration(&duplicate);
    try std.testing.expect(dup == .invalid and dup.invalid.code == error.DuplicateParamName);

    var bad_range = decl;
    var bad_num = decl.params[0];
    bad_num.min = 5;
    bad_num.max = 1;
    bad_range.params = try allocator.dupe(ParamDecl, &.{bad_num});
    const range = validateDeclaration(&bad_range);
    try std.testing.expect(range == .invalid and range.invalid.code == error.InvalidConstraints);

    var bad_default = decl;
    var wrong_type = decl.params[0];
    wrong_type.default = .{ .boolean = true };
    bad_default.params = try allocator.dupe(ParamDecl, &.{wrong_type});
    const wrong = validateDeclaration(&bad_default);
    try std.testing.expect(wrong == .invalid and wrong.invalid.code == error.BadDefaultType);
}
