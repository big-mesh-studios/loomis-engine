//! Typed project data assets (schemas and record tables).
//!
//! A schema declares a small set of typed fields; a data table references one schema and
//! stores stable record IDs with textual field values. Parsing is intentionally lossless:
//! unknown fields, duplicate/unknown records, and extra schema/table lines are retained in
//! the authored text so a newer project or a temporarily missing schema never loses data.
//!
//! Schema files use `loomis_data_schema = 1`; table files use `loomis_data = 1`. Both are
//! deterministic line-oriented text so they stay diff-friendly in version control and in
//! browser folder/OPFS storage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const versioning = @import("versioning.zig");

pub const schema_header_key = "loomis_data_schema";
pub const data_header_key = "loomis_data";
pub const schema_header = "loomis_data_schema = 1";
pub const data_header = "loomis_data = 1";

pub const AssetStatus = enum { ok, missing, invalid };

pub const FieldType = enum {
    string,
    number,
    integer,
    boolean,
    enumeration,

    pub fn label(self: FieldType) []const u8 {
        return switch (self) {
            .string => "string",
            .number => "number",
            .integer => "integer",
            .boolean => "boolean",
            .enumeration => "enum",
        };
    }

    pub fn parse(text: []const u8) ?FieldType {
        if (std.mem.eql(u8, text, "string")) return .string;
        if (std.mem.eql(u8, text, "number") or std.mem.eql(u8, text, "float")) return .number;
        if (std.mem.eql(u8, text, "integer") or std.mem.eql(u8, text, "int")) return .integer;
        if (std.mem.eql(u8, text, "boolean") or std.mem.eql(u8, text, "bool")) return .boolean;
        if (std.mem.eql(u8, text, "enum") or std.mem.eql(u8, text, "enumeration")) return .enumeration;
        return null;
    }
};

pub const Value = union(enum) {
    string: []const u8,
    number: f64,
    integer: i64,
    boolean: bool,

    pub fn eql(self: Value, other: Value) bool {
        if (@backingInt(self) != @backingInt(other)) return false;
        return switch (self) {
            .string => |text| std.mem.eql(u8, text, other.string),
            .number => |number| number == other.number,
            .integer => |integer| integer == other.integer,
            .boolean => |flag| flag == other.boolean,
        };
    }
};

pub const ParseValueError = error{
    InvalidString,
    InvalidEscape,
    InvalidNumber,
    InvalidInteger,
    InvalidBoolean,
    InvalidEnumOption,
    OutOfMemory,
};

fn trimText(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r");
}

pub fn parseStringText(arena: Allocator, raw: []const u8) ParseValueError![]const u8 {
    const trimmed = trimText(raw);
    if (trimmed.len == 0) return arena.dupe(u8, "") catch error.OutOfMemory;
    if (trimmed[0] != '"') return arena.dupe(u8, trimmed) catch error.OutOfMemory;
    if (trimmed.len < 2 or trimmed[trimmed.len - 1] != '"') return error.InvalidString;
    var output: ArrayList(u8) = .empty;
    var index: usize = 1;
    while (index + 1 < trimmed.len) : (index += 1) {
        const ch = trimmed[index];
        if (ch != '\\') {
            output.append(arena, ch) catch return error.OutOfMemory;
            continue;
        }
        index += 1;
        if (index + 1 > trimmed.len - 1) return error.InvalidEscape;
        const escaped = trimmed[index];
        const decoded: u8 = switch (escaped) {
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            '"' => '"',
            '\\' => '\\',
            else => return error.InvalidEscape,
        };
        output.append(arena, decoded) catch return error.OutOfMemory;
    }
    return output.toOwnedSlice(arena) catch error.OutOfMemory;
}

pub fn formatStringValue(allocator: Allocator, text: []const u8) ![]u8 {
    var output: ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    try output.append(allocator, '"');
    for (text) |ch| {
        switch (ch) {
            '"' => try output.appendSlice(allocator, "\\\""),
            '\\' => try output.appendSlice(allocator, "\\\\"),
            '\n' => try output.appendSlice(allocator, "\\n"),
            '\r' => try output.appendSlice(allocator, "\\r"),
            '\t' => try output.appendSlice(allocator, "\\t"),
            else => try output.append(allocator, ch),
        }
    }
    try output.append(allocator, '"');
    return output.toOwnedSlice(allocator);
}

pub fn formatValue(allocator: Allocator, value: Value) ![]u8 {
    return switch (value) {
        .string => |text| formatStringValue(allocator, text),
        .number => |number| std.fmt.allocPrint(allocator, "{d}", .{number}),
        .integer => |integer| std.fmt.allocPrint(allocator, "{d}", .{integer}),
        .boolean => |flag| allocator.dupe(u8, if (flag) "true" else "false"),
    };
}

pub fn parseValue(arena: Allocator, kind: FieldType, options: []const []const u8, raw: []const u8) ParseValueError!Value {
    const trimmed = trimText(raw);
    switch (kind) {
        .string => return .{ .string = try parseStringText(arena, trimmed) },
        .enumeration => {
            const text = try parseStringText(arena, trimmed);
            for (options) |option| {
                if (std.mem.eql(u8, option, text)) return .{ .string = text };
            }
            return error.InvalidEnumOption;
        },
        .number => {
            const number = std.fmt.parseFloat(f64, trimmed) catch return error.InvalidNumber;
            if (!std.math.isFinite(number)) return error.InvalidNumber;
            return .{ .number = number };
        },
        .integer => {
            const integer = std.fmt.parseInt(i64, trimmed, 10) catch return error.InvalidInteger;
            return .{ .integer = integer };
        },
        .boolean => {
            if (std.ascii.eqlIgnoreCase(trimmed, "true") or std.mem.eql(u8, trimmed, "1") or std.ascii.eqlIgnoreCase(trimmed, "yes")) {
                return .{ .boolean = true };
            }
            if (std.ascii.eqlIgnoreCase(trimmed, "false") or std.mem.eql(u8, trimmed, "0") or std.ascii.eqlIgnoreCase(trimmed, "no")) {
                return .{ .boolean = false };
            }
            return error.InvalidBoolean;
        },
    }
}

pub const SchemaField = struct {
    name: []const u8,
    label: []const u8 = "",
    kind: FieldType,
    options: []const []const u8 = &.{},
    default_text: []const u8 = "",
    default_value: Value = .{ .string = "" },
    default_valid: bool = true,
    extra_lines: []const []const u8 = &.{},

    pub fn displayLabel(self: *const SchemaField) []const u8 {
        return if (self.label.len != 0) self.label else self.name;
    }
};

pub const Schema = struct {
    name: []const u8,
    label: []const u8 = "",
    fields: []SchemaField = &.{},
    extra_lines: []const []const u8 = &.{},

    pub fn findField(self: *const Schema, name: []const u8) ?*const SchemaField {
        for (self.fields) |*field| {
            if (std.mem.eql(u8, field.name, name)) return field;
        }
        return null;
    }

    pub fn fieldIndex(self: *const Schema, name: []const u8) ?usize {
        for (self.fields, 0..) |field, index| {
            if (std.mem.eql(u8, field.name, name)) return index;
        }
        return null;
    }
};

pub const RecordField = struct {
    name: []const u8,
    text: []const u8,
};

pub const Record = struct {
    id: []const u8,
    fields: []RecordField = &.{},

    pub fn findField(self: *const Record, name: []const u8) ?*const RecordField {
        for (self.fields) |*field| {
            if (std.mem.eql(u8, field.name, name)) return field;
        }
        return null;
    }
};

fn parseSchemaArena(arena: Allocator, source: []const u8) !Schema {
    var lines = std.mem.splitScalar(u8, source, '\n');
    var saw_header = false;
    var name: []const u8 = "";
    var label: []const u8 = "";
    var fields: ArrayList(SchemaField) = .empty;
    var extras: ArrayList([]const u8) = .empty;
    var current: ?SchemaField = null;
    var current_extras: ArrayList([]const u8) = .empty;

    while (lines.next()) |raw_line| {
        const line = trimText(raw_line);
        if (line.len == 0) continue;
        if (line[0] == '#') continue;
        if (!saw_header) {
            const header_version = versioning.parseHeaderLine(line, schema_header_key) orelse return error.InvalidSchemaHeader;
            if (!versioning.isSupported(.data_schema, header_version)) return error.UnsupportedSchemaVersion;
            saw_header = true;
            continue;
        }
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidSchemaLine;
        const key = trimText(line[0..equals]);
        const value = trimText(line[equals + 1 ..]);
        if (std.mem.eql(u8, key, "name")) {
            name = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "label")) {
            label = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "field")) {
            if (current != null) {
                current.?.extra_lines = try current_extras.toOwnedSlice(arena);
                try fields.append(arena, current.?);
            }
            current_extras = .empty;
            current = .{
                .name = try arena.dupe(u8, value),
                .label = "",
                .kind = .string,
                .default_text = "",
                .default_value = .{ .string = "" },
            };
        } else if (current == null) {
            try extras.append(arena, try arena.dupe(u8, line));
        } else if (std.mem.eql(u8, key, "type")) {
            current.?.kind = FieldType.parse(value) orelse return error.InvalidSchemaFieldType;
        } else if (std.mem.eql(u8, key, "default")) {
            current.?.default_text = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "label")) {
            current.?.label = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "options")) {
            var options: ArrayList([]const u8) = .empty;
            var tokens = std.mem.splitScalar(u8, value, ',');
            while (tokens.next()) |token| {
                const option = trimText(token);
                if (option.len == 0) return error.InvalidSchemaOptions;
                try options.append(arena, try arena.dupe(u8, option));
            }
            current.?.options = try options.toOwnedSlice(arena);
        } else {
            try current_extras.append(arena, try arena.dupe(u8, line));
        }
    }
    if (!saw_header) return error.InvalidSchemaHeader;
    if (current != null) {
        current.?.extra_lines = try current_extras.toOwnedSlice(arena);
        try fields.append(arena, current.?);
    }
    if (name.len == 0) return error.MissingSchemaName;

    const field_slice = try fields.toOwnedSlice(arena);
    for (field_slice) |*field| {
        if (field.default_text.len == 0) {
            field.default_value = switch (field.kind) {
                .string => .{ .string = "" },
                .number => .{ .number = 0 },
                .integer => .{ .integer = 0 },
                .boolean => .{ .boolean = false },
                .enumeration => .{ .string = if (field.options.len != 0) field.options[0] else "" },
            };
            field.default_valid = field.kind != .enumeration or field.options.len != 0;
        } else {
            field.default_value = parseValue(arena, field.kind, field.options, field.default_text) catch blk: {
                field.default_valid = false;
                break :blk switch (field.kind) {
                    .string, .enumeration => .{ .string = "" },
                    .number => .{ .number = 0 },
                    .integer => .{ .integer = 0 },
                    .boolean => .{ .boolean = false },
                };
            };
        }
    }
    return .{
        .name = name,
        .label = label,
        .fields = field_slice,
        .extra_lines = try extras.toOwnedSlice(arena),
    };
}

pub const SchemaAsset = struct {
    allocator: Allocator,
    name: []u8,
    path: []u8,
    source: []u8,
    arena: std.heap.ArenaAllocator,
    schema: ?Schema = null,
    status: AssetStatus = .ok,
    diagnostic: []u8 = &.{},
    dirty: bool = false,

    pub fn init(allocator: Allocator, name: []const u8, path: []const u8, bytes: []const u8) !SchemaAsset {
        const name_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(name_copy);
        const path_copy = try allocator.dupe(u8, path);
        errdefer allocator.free(path_copy);
        const source_copy = try allocator.dupe(u8, bytes);
        errdefer allocator.free(source_copy);
        var asset = SchemaAsset{
            .allocator = allocator,
            .name = name_copy,
            .path = path_copy,
            .source = source_copy,
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
        asset.reparse();
        return asset;
    }

    pub fn deinit(self: *SchemaAsset) void {
        self.allocator.free(self.name);
        self.allocator.free(self.path);
        self.allocator.free(self.source);
        if (self.diagnostic.len != 0) self.allocator.free(self.diagnostic);
        self.arena.deinit();
        self.* = undefined;
    }

    fn clearDiagnostic(self: *SchemaAsset) void {
        if (self.diagnostic.len != 0) self.allocator.free(self.diagnostic);
        self.diagnostic = &.{};
    }

    fn setDiagnostic(self: *SchemaAsset, message: []const u8) void {
        self.clearDiagnostic();
        self.diagnostic = self.allocator.dupe(u8, message) catch &.{};
    }

    pub fn reparse(self: *SchemaAsset) void {
        _ = self.arena.reset(.retain_capacity);
        self.schema = null;
        self.clearDiagnostic();
        if (self.source.len == 0) {
            self.status = .missing;
            self.setDiagnostic("schema file missing or empty");
            return;
        }
        const schema = parseSchemaArena(self.arena.allocator(), self.source) catch |err| {
            self.status = .invalid;
            const message = std.fmt.allocPrint(self.allocator, "schema file malformed: {s}", .{parseErrorMessage.describe(err)}) catch "schema file malformed";
            defer self.allocator.free(message);
            self.setDiagnostic(message);
            return;
        };
        self.schema = schema;
        self.status = .ok;
    }

    pub fn replaceBytes(self: *SchemaAsset, bytes: []const u8, mark_dirty: bool) !void {
        const source_copy = try self.allocator.dupe(u8, bytes);
        self.allocator.free(self.source);
        self.source = source_copy;
        self.dirty = mark_dirty;
        self.reparse();
    }

    pub fn encode(self: *const SchemaAsset) ![]u8 {
        const schema = self.schema orelse return self.allocator.dupe(u8, self.source);
        var output: ArrayList(u8) = .empty;
        errdefer output.deinit(self.allocator);
        try output.print(self.allocator, "{s}\n", .{schema_header});
        try output.print(self.allocator, "name = {s}\n", .{schema.name});
        if (schema.label.len != 0) try output.print(self.allocator, "label = {s}\n", .{schema.label});
        for (schema.fields) |*field| {
            try output.print(self.allocator, "field = {s}\n", .{field.name});
            try output.print(self.allocator, "type = {s}\n", .{field.kind.label()});
            const default_text = try formatValue(self.allocator, field.default_value);
            defer self.allocator.free(default_text);
            try output.print(self.allocator, "default = {s}\n", .{default_text});
            if (field.label.len != 0 and !std.mem.eql(u8, field.label, field.name)) {
                try output.print(self.allocator, "label = {s}\n", .{field.label});
            }
            if (field.kind == .enumeration) {
                try output.appendSlice(self.allocator, "options = ");
                for (field.options, 0..) |option, index| {
                    if (index != 0) try output.appendSlice(self.allocator, ", ");
                    try output.appendSlice(self.allocator, option);
                }
                try output.append(self.allocator, '\n');
            }
            for (field.extra_lines) |extra| try output.print(self.allocator, "{s}\n", .{extra});
        }
        for (schema.extra_lines) |extra| try output.print(self.allocator, "{s}\n", .{extra});
        return output.toOwnedSlice(self.allocator);
    }
};

pub const TableAsset = struct {
    allocator: Allocator,
    name: []u8,
    path: []u8,
    source: []u8,
    arena: std.heap.ArenaAllocator,
    schema_name: []const u8 = "",
    records: []Record = &.{},
    extra_lines: []const []const u8 = &.{},
    status: AssetStatus = .ok,
    diagnostic: []u8 = &.{},
    dirty: bool = false,

    pub fn init(allocator: Allocator, name: []const u8, path: []const u8, bytes: []const u8) !TableAsset {
        const name_copy = try allocator.dupe(u8, name);
        errdefer allocator.free(name_copy);
        const path_copy = try allocator.dupe(u8, path);
        errdefer allocator.free(path_copy);
        const source_copy = try allocator.dupe(u8, bytes);
        errdefer allocator.free(source_copy);
        var asset = TableAsset{
            .allocator = allocator,
            .name = name_copy,
            .path = path_copy,
            .source = source_copy,
            .arena = std.heap.ArenaAllocator.init(allocator),
        };
        asset.reparse();
        return asset;
    }

    pub fn deinit(self: *TableAsset) void {
        self.allocator.free(self.name);
        self.allocator.free(self.path);
        self.allocator.free(self.source);
        if (self.diagnostic.len != 0) self.allocator.free(self.diagnostic);
        self.arena.deinit();
        self.* = undefined;
    }

    fn clearDiagnostic(self: *TableAsset) void {
        if (self.diagnostic.len != 0) self.allocator.free(self.diagnostic);
        self.diagnostic = &.{};
    }

    fn setDiagnostic(self: *TableAsset, message: []const u8) void {
        self.clearDiagnostic();
        self.diagnostic = self.allocator.dupe(u8, message) catch &.{};
    }

    pub fn reparse(self: *TableAsset) void {
        _ = self.arena.reset(.retain_capacity);
        self.records = &.{};
        self.schema_name = "";
        self.extra_lines = &.{};
        self.clearDiagnostic();
        if (self.source.len == 0) {
            self.status = .missing;
            self.setDiagnostic("data file missing or empty");
            return;
        }
        self.parseTable(self.arena.allocator()) catch |err| {
            self.status = .invalid;
            const message = std.fmt.allocPrint(self.allocator, "data file malformed: {s}", .{parseErrorMessage.describe(err)}) catch "data file malformed";
            defer self.allocator.free(message);
            self.setDiagnostic(message);
            return;
        };
        self.status = .ok;
    }

    fn parseTable(self: *TableAsset, arena: Allocator) !void {
        var lines = std.mem.splitScalar(u8, self.source, '\n');
        var saw_header = false;
        var records: ArrayList(Record) = .empty;
        var extras: ArrayList([]const u8) = .empty;
        var current: ?Record = null;
        while (lines.next()) |raw_line| {
            const line = trimText(raw_line);
            if (line.len == 0 or line[0] == '#') continue;
            if (!saw_header) {
                const header_version = versioning.parseHeaderLine(line, data_header_key) orelse return error.InvalidDataHeader;
                if (!versioning.isSupported(.data_table, header_version)) return error.UnsupportedDataVersion;
                saw_header = true;
                continue;
            }
            const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidDataLine;
            const key = trimText(line[0..equals]);
            const value = trimText(line[equals + 1 ..]);
            if (std.mem.eql(u8, key, "schema")) {
                self.schema_name = try arena.dupe(u8, value);
            } else if (std.mem.eql(u8, key, "record")) {
                if (current) |finished| try records.append(arena, finished);
                current = .{ .id = try arena.dupe(u8, value) };
            } else if (std.mem.startsWith(u8, key, "field.")) {
                const field_name = key["field.".len..];
                if (field_name.len == 0 or current == null) return error.InvalidDataLine;
                var fields: ArrayList(RecordField) = .empty;
                if (current.?.fields.len != 0) try fields.appendSlice(arena, current.?.fields);
                try fields.append(arena, .{
                    .name = try arena.dupe(u8, field_name),
                    .text = try arena.dupe(u8, value),
                });
                current.?.fields = try fields.toOwnedSlice(arena);
            } else {
                try extras.append(arena, try arena.dupe(u8, line));
            }
        }
        if (!saw_header) return error.InvalidDataHeader;
        if (current) |finished| try records.append(arena, finished);
        self.records = try records.toOwnedSlice(arena);
        self.extra_lines = try extras.toOwnedSlice(arena);
    }

    pub fn replaceBytes(self: *TableAsset, bytes: []const u8, mark_dirty: bool) !void {
        const source_copy = try self.allocator.dupe(u8, bytes);
        self.allocator.free(self.source);
        self.source = source_copy;
        self.dirty = mark_dirty;
        self.reparse();
    }

    pub fn findRecordIndex(self: *const TableAsset, id: []const u8) ?usize {
        for (self.records, 0..) |record, index| {
            if (std.mem.eql(u8, record.id, id)) return index;
        }
        return null;
    }

    pub fn setRecordFieldText(self: *TableAsset, record_index: usize, field_name: []const u8, text: []const u8) !bool {
        if (record_index >= self.records.len) return false;
        const arena = self.arena.allocator();
        const trimmed = trimText(text);
        const record = &self.records[record_index];
        var found: ?usize = null;
        for (record.fields, 0..) |field, index| {
            if (std.mem.eql(u8, field.name, field_name)) {
                found = index;
                break;
            }
        }
        if (found) |index| {
            if (std.mem.eql(u8, record.fields[index].text, trimmed)) return false;
            var fields = try arena.alloc(RecordField, record.fields.len);
            @memcpy(fields, record.fields);
            fields[index].text = try arena.dupe(u8, trimmed);
            record.fields = fields;
            return true;
        }
        const fields = try arena.alloc(RecordField, record.fields.len + 1);
        @memcpy(fields[0..record.fields.len], record.fields);
        fields[record.fields.len] = .{
            .name = try arena.dupe(u8, field_name),
            .text = try arena.dupe(u8, trimmed),
        };
        record.fields = fields;
        return true;
    }

    pub fn addRecord(self: *TableAsset, id: []const u8, schema: ?*const Schema) !bool {
        const trimmed = trimText(id);
        if (trimmed.len == 0) return false;
        if (self.findRecordIndex(trimmed) != null) return false;
        const arena = self.arena.allocator();
        var fields: ArrayList(RecordField) = .empty;
        if (schema) |decl| {
            for (decl.fields) |*field| {
                const text = try formatValue(arena, field.default_value);
                try fields.append(arena, .{
                    .name = try arena.dupe(u8, field.name),
                    .text = text,
                });
            }
        }
        const records = try arena.alloc(Record, self.records.len + 1);
        @memcpy(records[0..self.records.len], self.records);
        records[self.records.len] = .{
            .id = try arena.dupe(u8, trimmed),
            .fields = try fields.toOwnedSlice(arena),
        };
        self.records = records;
        return true;
    }

    pub fn removeRecord(self: *TableAsset, record_index: usize) !bool {
        if (record_index >= self.records.len) return false;
        const arena = self.arena.allocator();
        const records = try arena.alloc(Record, self.records.len - 1);
        var write: usize = 0;
        for (self.records, 0..) |record, index| {
            if (index == record_index) continue;
            records[write] = record;
            write += 1;
        }
        self.records = records;
        return true;
    }

    pub fn encode(self: *const TableAsset) ![]u8 {
        if (self.status != .ok) return self.allocator.dupe(u8, self.source);
        var output: ArrayList(u8) = .empty;
        errdefer output.deinit(self.allocator);
        try output.print(self.allocator, "{s}\n", .{data_header});
        if (self.schema_name.len != 0) try output.print(self.allocator, "schema = {s}\n", .{self.schema_name});
        for (self.records) |record| {
            try output.print(self.allocator, "record = {s}\n", .{record.id});
            for (record.fields) |field| {
                try output.print(self.allocator, "field.{s} = {s}\n", .{ field.name, field.text });
            }
        }
        for (self.extra_lines) |extra| try output.print(self.allocator, "{s}\n", .{extra});
        return output.toOwnedSlice(self.allocator);
    }
};

pub const ResolvedField = struct {
    name: []const u8,
    kind: FieldType,
    value: Value,
    present: bool = true,
    known: bool = true,
};

pub const ResolvedRecord = struct {
    id: []const u8,
    schema_name: []const u8,
    fields: []ResolvedField,
};

pub const RecordMatch = struct {
    table_index: usize,
    record_index: usize,
};

pub const Store = struct {
    allocator: Allocator,
    schemas: ArrayList(SchemaAsset) = .empty,
    tables: ArrayList(TableAsset) = .empty,

    pub fn init(allocator: Allocator) Store {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Store) void {
        for (self.schemas.items) |*schema| schema.deinit();
        for (self.tables.items) |*table| table.deinit();
        self.schemas.deinit(self.allocator);
        self.tables.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clear(self: *Store) void {
        for (self.schemas.items) |*schema| schema.deinit();
        for (self.tables.items) |*table| table.deinit();
        self.schemas.clearRetainingCapacity();
        self.tables.clearRetainingCapacity();
    }

    pub fn findSchemaIndex(self: *const Store, name: []const u8) ?usize {
        for (self.schemas.items, 0..) |schema, index| {
            if (std.mem.eql(u8, schema.name, name)) return index;
        }
        return null;
    }

    pub fn findSchemaConst(self: *const Store, name: []const u8) ?*const SchemaAsset {
        const index = self.findSchemaIndex(name) orelse return null;
        return &self.schemas.items[index];
    }

    pub fn findSchema(self: *Store, name: []const u8) ?*SchemaAsset {
        const index = self.findSchemaIndex(name) orelse return null;
        return &self.schemas.items[index];
    }

    pub fn findTableIndex(self: *const Store, name: []const u8) ?usize {
        for (self.tables.items, 0..) |table, index| {
            if (std.mem.eql(u8, table.name, name)) return index;
        }
        return null;
    }

    pub fn findTableConst(self: *const Store, name: []const u8) ?*const TableAsset {
        const index = self.findTableIndex(name) orelse return null;
        return &self.tables.items[index];
    }

    pub fn findTable(self: *Store, name: []const u8) ?*TableAsset {
        const index = self.findTableIndex(name) orelse return null;
        return &self.tables.items[index];
    }

    pub fn addSchemaBytes(self: *Store, name: []const u8, path: []const u8, bytes: []const u8) !usize {
        if (self.findSchemaIndex(name) != null) return error.DuplicateDataSchema;
        var asset = try SchemaAsset.init(self.allocator, name, path, bytes);
        errdefer asset.deinit();
        try self.schemas.append(self.allocator, asset);
        return self.schemas.items.len - 1;
    }

    pub fn addTableBytes(self: *Store, name: []const u8, path: []const u8, bytes: []const u8) !usize {
        if (self.findTableIndex(name) != null) return error.DuplicateDataTable;
        var asset = try TableAsset.init(self.allocator, name, path, bytes);
        errdefer asset.deinit();
        try self.tables.append(self.allocator, asset);
        return self.tables.items.len - 1;
    }

    pub fn dirtyCount(self: *const Store) usize {
        var count: usize = 0;
        for (self.schemas.items) |schema| if (schema.dirty) {
            count += 1;
        };
        for (self.tables.items) |table| if (table.dirty) {
            count += 1;
        };
        return count;
    }

    pub fn markDirty(self: *Store, kind: u8, name: []const u8, dirty: bool) void {
        if (kind == 0) {
            if (self.findSchema(name)) |schema| schema.dirty = dirty;
        } else if (kind == 1) {
            if (self.findTable(name)) |table| table.dirty = dirty;
        }
    }

    pub fn findRecordForSchema(self: *const Store, schema_name: []const u8, record_id: []const u8) ?RecordMatch {
        for (self.tables.items, 0..) |table, table_index| {
            if (table.status != .ok) continue;
            if (!std.mem.eql(u8, table.schema_name, schema_name)) continue;
            for (table.records, 0..) |record, record_index| {
                if (std.mem.eql(u8, record.id, record_id)) {
                    return .{ .table_index = table_index, .record_index = record_index };
                }
            }
        }
        return null;
    }

    pub fn findTableForSchema(self: *const Store, schema_name: []const u8) ?usize {
        for (self.tables.items, 0..) |table, index| {
            if (table.status == .ok and std.mem.eql(u8, table.schema_name, schema_name)) return index;
        }
        return null;
    }

    /// Resolve a record into typed fields using the table's schema. Missing schema fields
    /// fall back to schema defaults; unknown record fields are retained as string values.
    pub fn resolveRecord(self: *const Store, arena: Allocator, schema_name: []const u8, record_id: []const u8) !?ResolvedRecord {
        const match = self.findRecordForSchema(schema_name, record_id) orelse return null;
        const table = &self.tables.items[match.table_index];
        const record = &table.records[match.record_index];
        var fields: ArrayList(ResolvedField) = .empty;
        const schema_asset = self.findSchemaConst(schema_name);
        const schema: ?*const Schema = if (schema_asset) |asset| if (asset.status == .ok) &asset.schema.? else null else null;
        if (schema) |decl| {
            for (decl.fields) |*field| {
                const raw = record.findField(field.name);
                var value: Value = field.default_value;
                var present = false;
                if (raw) |record_field| {
                    if (parseValue(arena, field.kind, field.options, record_field.text)) |parsed| {
                        value = parsed;
                        present = true;
                    } else |_| {
                        value = field.default_value;
                    }
                }
                if (value == .string and schema_asset == null) {
                    value = .{ .string = try arena.dupe(u8, value.string) };
                }
                try fields.append(arena, .{
                    .name = try arena.dupe(u8, field.name),
                    .kind = field.kind,
                    .value = value,
                    .present = present,
                    .known = true,
                });
            }
            for (record.fields) |*field| {
                if (decl.findField(field.name) != null) continue;
                try fields.append(arena, .{
                    .name = try arena.dupe(u8, field.name),
                    .kind = .string,
                    .value = .{ .string = parseStringText(arena, field.text) catch (try arena.dupe(u8, field.text)) },
                    .present = true,
                    .known = false,
                });
            }
        } else {
            for (record.fields) |*field| {
                try fields.append(arena, .{
                    .name = try arena.dupe(u8, field.name),
                    .kind = .string,
                    .value = .{ .string = parseStringText(arena, field.text) catch (try arena.dupe(u8, field.text)) },
                    .present = true,
                    .known = false,
                });
            }
        }
        return .{
            .id = try arena.dupe(u8, record.id),
            .schema_name = try arena.dupe(u8, schema_name),
            .fields = try fields.toOwnedSlice(arena),
        };
    }

    pub fn replaceAssetBytes(self: *Store, kind: u8, name: []const u8, bytes: []const u8, mark_dirty: bool) !bool {
        if (kind == 0) {
            const schema = self.findSchema(name) orelse return false;
            try schema.replaceBytes(bytes, mark_dirty);
            return true;
        }
        if (kind == 1) {
            const table = self.findTable(name) orelse return false;
            try table.replaceBytes(bytes, mark_dirty);
            return true;
        }
        return false;
    }
};

pub const parseErrorMessage = struct {
    pub fn describe(err: anyerror) []const u8 {
        return switch (err) {
            error.InvalidSchemaHeader => "missing or invalid loomis_data_schema header",
            error.UnsupportedSchemaVersion => "unsupported loomis_data_schema version",
            error.InvalidSchemaLine => "expected key = value line",
            error.InvalidSchemaFieldType => "unknown field type (use string, number, integer, boolean, or enum)",
            error.InvalidSchemaOptions => "enum options must be non-empty comma-separated names",
            error.MissingSchemaName => "schema is missing name",
            error.InvalidDataHeader => "missing or invalid loomis_data header",
            error.UnsupportedDataVersion => "unsupported loomis_data version",
            error.InvalidDataLine => "invalid data line or field outside a record",
            else => @errorName(err),
        };
    }
};

pub fn recordSummary(arena: Allocator, schema: ?*const Schema, record: *const Record) ![]const u8 {
    var output: ArrayList(u8) = .empty;
    if (schema) |decl| {
        for (decl.fields) |*field| {
            const raw = record.findField(field.name);
            if (output.items.len != 0) try output.appendSlice(arena, " | ");
            const value = if (raw) |record_field| record_field.text else field.default_text;
            try output.print(arena, "{s}={s}", .{ field.name, value });
        }
    }
    for (record.fields) |field| {
        if (schema) |decl| if (decl.findField(field.name) != null) continue;
        if (output.items.len != 0) try output.appendSlice(arena, " | ");
        try output.print(arena, "{s}={s}", .{ field.name, field.text });
    }
    return output.toOwnedSlice(arena);
}

const testing = std.testing;

test "data asset schema and table parse, resolve, preserve unknown fields, and encode" {
    var store = Store.init(testing.allocator);
    defer store.deinit();
    const schema_source =
        \\loomis_data_schema = 1
        \\name = item
        \\label = Item
        \\field = name
        \\type = string
        \\default = "Unnamed"
        \\field = energy
        \\type = number
        \\default = 1
        \\field = pickup
        \\type = boolean
        \\default = true
        \\field = rarity
        \\type = enum
        \\options = common, rare
        \\default = "common"
    ;
    _ = try store.addSchemaBytes("item", "data/item.ldschema", schema_source);
    const table_source =
        \\loomis_data = 1
        \\schema = item
        \\record = health_pack
        \\field.name = "Health Pack"
        \\field.energy = 5
        \\field.pickup = true
        \\field.rarity = "rare"
        \\field.future_flag = raw_new_value
        \\record = sword
        \\field.name = "Sword"
        \\field.energy = 2
    ;
    _ = try store.addTableBytes("items", "data/items.ldata", table_source);
    try testing.expectEqual(@as(usize, 1), store.schemas.items.len);
    try testing.expectEqual(AssetStatus.ok, store.tables.items[0].status);
    try testing.expectEqual(@as(usize, 2), store.tables.items[0].records.len);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const resolved = (try store.resolveRecord(arena.allocator(), "item", "health_pack")).?;
    try testing.expectEqual(@as(usize, 5), resolved.fields.len);
    try testing.expectEqualStrings("Health Pack", resolved.fields[0].value.string);
    try testing.expectEqual(@as(f64, 5), resolved.fields[1].value.number);
    try testing.expect(resolved.fields[2].value.boolean);
    try testing.expectEqualStrings("rare", resolved.fields[3].value.string);
    try testing.expectEqualStrings("raw_new_value", resolved.fields[4].value.string);
    const sword = (try store.resolveRecord(arena.allocator(), "item", "sword")).?;
    try testing.expectEqual(@as(f64, 2), sword.fields[1].value.number);
    try testing.expect(sword.fields[2].value.boolean);

    // Editing a known field preserves unknown fields and records.
    const table = store.findTable("items").?;
    try testing.expect(try table.setRecordFieldText(0, "energy", "7"));
    const encoded = try table.encode();
    defer testing.allocator.free(encoded);
    try testing.expect(std.mem.indexOf(u8, encoded, "field.future_flag = raw_new_value") != null);
    try testing.expect(std.mem.indexOf(u8, encoded, "field.energy = 7") != null);
    try testing.expect(std.mem.indexOf(u8, encoded, "record = sword") != null);

    // Replacing bytes reparses; syntax errors preserve the raw source.
    try table.replaceBytes("bad header", true);
    try testing.expectEqual(AssetStatus.invalid, table.status);
    const preserved = try table.encode();
    defer testing.allocator.free(preserved);
    try testing.expectEqualStrings("bad header", preserved);
    try table.replaceBytes(encoded, false);
    try testing.expectEqual(AssetStatus.ok, table.status);
}

test "data asset store keeps tables when schema is missing and reports missing files" {
    var store = Store.init(testing.allocator);
    defer store.deinit();
    _ = try store.addSchemaBytes("missing_schema", "data/missing.ldschema", "");
    _ = try store.addTableBytes("items", "data/items.ldata",
        \\loomis_data = 1
        \\schema = absent
        \\record = one
        \\field.name = "One"
    );
    try testing.expectEqual(AssetStatus.missing, store.schemas.items[0].status);
    try testing.expectEqual(AssetStatus.ok, store.tables.items[0].status);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const resolved = (try store.resolveRecord(arena.allocator(), "absent", "one")).?;
    try testing.expectEqual(@as(usize, 1), resolved.fields.len);
    try testing.expectEqualStrings("One", resolved.fields[0].value.string);
    try testing.expect(!resolved.fields[0].known);
}
