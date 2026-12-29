//! Static checks for the browser Luau host ABI.
//!
//! The C++ Luau bridge calls back into both Zig (`Host` in src/scripting/luau.zig) and the
//! browser host through Emscripten `addFunction` thunks. The callback table lives once in
//! platform/web/luau_host.js; this test keeps its field order/signatures, the Zig Host struct,
//! the C++ LoomisScriptHost struct, and the bridge ABI version in sync.

const std = @import("std");

const HostCallback = struct {
    name: []const u8,
    signature: []const u8,
};

fn readRepoFile(allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, allocator, .limited(1024 * 1024));
}

fn emscriptenTypeCode(raw: []const u8) !u8 {
    const text = std.mem.trim(u8, raw, " \t\r\n,");
    if (std.mem.eql(u8, text, "void")) return 'v';
    if (std.mem.eql(u8, text, "f64")) return 'd';
    if (std.mem.eql(u8, text, "f32")) return 'f';
    if (std.mem.eql(u8, text, "i32") or
        std.mem.eql(u8, text, "u32") or
        std.mem.eql(u8, text, "c_int") or
        std.mem.eql(u8, text, "c_uint")) return 'i';
    if (std.mem.indexOfScalar(u8, text, '*') != null) return 'i';
    return error.UnsupportedHostType;
}

const ParsedZigHost = struct {
    all_fields: [][]const u8,
    callbacks: []HostCallback,
};

fn parseZigHost(allocator: std.mem.Allocator, source: []const u8) !ParsedZigHost {
    const marker = "pub const Host = extern struct {";
    const start = std.mem.indexOf(u8, source, marker) orelse return error.MissingZigHost;
    const body_start = start + marker.len;
    const body_end = std.mem.indexOfPos(u8, source, body_start, "\n};") orelse return error.MalformedZigHost;
    const body = source[body_start..body_end];

    var all_fields: std.ArrayList([]const u8) = .empty;
    var callbacks: std.ArrayList(HostCallback) = .empty;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        const name = std.mem.trim(u8, line[0..colon], " \t");
        if (name.len == 0) continue;
        try all_fields.append(allocator, name);

        const fn_marker = "?*const fn (";
        const fn_pos = std.mem.indexOf(u8, line, fn_marker) orelse continue;
        const args_start = fn_pos + fn_marker.len;
        const args_end = std.mem.indexOfScalarPos(u8, line, args_start, ')') orelse return error.MalformedZigHost;
        const args = line[args_start..args_end];
        const conv_marker = " callconv(.c) ";
        const conv_pos = std.mem.indexOfPos(u8, line, args_end, conv_marker) orelse return error.MalformedZigHost;
        const ret_start = conv_pos + conv_marker.len;
        var ret_end = line.len;
        if (std.mem.indexOfPos(u8, line, ret_start, " = null")) |idx| ret_end = idx;
        const ret = std.mem.trim(u8, line[ret_start..ret_end], " \t,");

        var signature: [64]u8 = undefined;
        var signature_len: usize = 0;
        signature[signature_len] = try emscriptenTypeCode(ret);
        signature_len += 1;
        var params = std.mem.splitScalar(u8, args, ',');
        while (params.next()) |param| {
            const trimmed = std.mem.trim(u8, param, " \t");
            if (trimmed.len == 0) continue;
            signature[signature_len] = try emscriptenTypeCode(trimmed);
            signature_len += 1;
        }
        try callbacks.append(allocator, .{
            .name = name,
            .signature = try allocator.dupe(u8, signature[0..signature_len]),
        });
    }
    if (all_fields.items.len == 0) return error.EmptyZigHost;
    return .{ .all_fields = all_fields.items, .callbacks = callbacks.items };
}

fn parseJsCallbacks(allocator: std.mem.Allocator, source: []const u8) ![]HostCallback {
    const marker = "const HOST_CALLBACKS = [";
    const start = std.mem.indexOf(u8, source, marker) orelse return error.MissingJsCallbackTable;
    const body_start = start + marker.len;
    const body_end = std.mem.indexOfPos(u8, source, body_start, "\n    ];") orelse return error.MalformedJsCallbackTable;
    const body = source[body_start..body_end];

    var callbacks: std.ArrayList(HostCallback) = .empty;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (!std.mem.startsWith(u8, line, "[\"")) continue;
        var quotes = std.mem.splitScalar(u8, line, '"');
        _ = quotes.next();
        const name = quotes.next() orelse return error.MalformedJsCallbackEntry;
        _ = quotes.next();
        const signature = quotes.next() orelse return error.MalformedJsCallbackEntry;
        try callbacks.append(allocator, .{
            .name = try allocator.dupe(u8, name),
            .signature = try allocator.dupe(u8, signature),
        });
    }
    return callbacks.items;
}

fn parseCppStructFields(allocator: std.mem.Allocator, source: []const u8) ![][]const u8 {
    const marker = "typedef struct LoomisScriptHost {";
    const start = std.mem.indexOf(u8, source, marker) orelse return error.MissingCppHost;
    const body_start = start + marker.len;
    const body_end = std.mem.indexOfPos(u8, source, body_start, "} LoomisScriptHost;") orelse return error.MalformedCppHost;
    const body = source[body_start..body_end];

    var fields: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, body, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;
        if (std.mem.indexOf(u8, line, "(*")) |paren| {
            const name_start = paren + 2;
            const name_end = std.mem.indexOfScalarPos(u8, line, name_start, ')') orelse return error.MalformedCppHost;
            try fields.append(allocator, try allocator.dupe(u8, line[name_start..name_end]));
        } else {
            const semicolon = std.mem.indexOfScalar(u8, line, ';') orelse line.len;
            const declaration = std.mem.trim(u8, line[0..semicolon], " \t");
            const space = std.mem.lastIndexOfAny(u8, declaration, " \t") orelse return error.MalformedCppHost;
            try fields.append(allocator, try allocator.dupe(u8, std.mem.trim(u8, declaration[space + 1 ..], " \t")));
        }
    }
    return fields.items;
}

fn parseVersionAfter(source: []const u8, marker: []const u8) !u32 {
    const start = std.mem.indexOf(u8, source, marker) orelse return error.MissingAbiVersion;
    const digits_start = start + marker.len;
    var end = digits_start;
    while (end < source.len and std.ascii.isDigit(source[end])) end += 1;
    if (end == digits_start) return error.MalformedAbiVersion;
    return std.fmt.parseInt(u32, source[digits_start..end], 10);
}

test "web Luau host callbacks match Zig and C++ Host ABI" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const zig_source = try readRepoFile(allocator, "src/scripting/luau.zig");
    const cpp_source = try readRepoFile(allocator, "src/scripting/luau_bridge.cpp");
    const js_source = try readRepoFile(allocator, "platform/web/luau_host.js");
    const zig_host = try parseZigHost(allocator, zig_source);
    const js_callbacks = try parseJsCallbacks(allocator, js_source);
    const cpp_fields = try parseCppStructFields(allocator, cpp_source);

    try std.testing.expectEqual(zig_host.all_fields.len, cpp_fields.len);
    for (zig_host.all_fields, cpp_fields) |zig_field, cpp_field| {
        try std.testing.expectEqualStrings(zig_field, cpp_field);
    }

    try std.testing.expectEqual(zig_host.callbacks.len, js_callbacks.len);
    for (zig_host.callbacks, js_callbacks) |zig_callback, js_callback| {
        try std.testing.expectEqualStrings(zig_callback.name, js_callback.name);
        try std.testing.expectEqualStrings(zig_callback.signature, js_callback.signature);
    }

    const js_version = try parseVersionAfter(js_source, "const EXPECTED_ABI_VERSION = ");
    const cpp_version = try parseVersionAfter(cpp_source, "int loomis_luau_bridge_abi_version(void) { return ");
    try std.testing.expectEqual(cpp_version, js_version);

    const host_paths = [_][]const u8{
        "platform/web/host.js",
        "apps/editor/web/host.js",
    };
    for (host_paths) |path| {
        const host_source = try readRepoFile(allocator, path);
        try std.testing.expect(std.mem.indexOf(u8, host_source, "LoomisLuauHost.install(") != null);
        try std.testing.expect(std.mem.indexOf(u8, host_source, "luau.addFunction(") == null);
    }

    const html_paths = [_][]const u8{
        "apps/sandbox/web/index.html",
        "apps/animal-hospital/web/index.html",
        "apps/slime-slasher/web/index.html",
        "apps/editor/web/index.html",
    };
    for (html_paths) |path| {
        const html = try readRepoFile(allocator, path);
        try std.testing.expect(std.mem.indexOf(u8, html, "{{HOST_JS}}") != null);
        try std.testing.expect(std.mem.indexOf(u8, html, "{{LUAU_HOST_JS}}") != null);
    }
}
