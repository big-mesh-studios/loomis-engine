//! Outbound WebSocket client for connecting the native editor to the optional Loomis agent
//! relay. The bridge runs socket I/O on a background thread and hands JSON command requests to
//! the main loop so editor state is still mutated only on the main thread.

const std = @import("std");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const net = Io.net;

pub const ConnectionState = enum(u8) {
    hidden = 0,
    connecting = 1,
    connected = 2,
    reconnecting = 3,
    rejected = 4,
    unavailable = 5,
};

pub const Request = struct {
    id: []u8,
    payload: []u8,
};

const max_message_bytes = 1024 * 1024;
const reconnect_delay_ms = 800;

pub const Bridge = struct {
    allocator: Allocator,
    io: Io,
    relay_url: []u8,
    token: []u8,
    thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    state: std.atomic.Value(u8) = .init(@intFromEnum(ConnectionState.connecting)),
    mutex: std.Io.Mutex = .init,
    stream: ?net.Stream = null,
    connected: bool = false,
    incoming: std.ArrayListUnmanaged(Request) = .empty,
    last_error_logged: bool = false,

    pub fn start(allocator: Allocator, io: Io, relay_url: []const u8, token: []const u8) !*Bridge {
        const bridge = try allocator.create(Bridge);
        errdefer allocator.destroy(bridge);
        const url_copy = try allocator.dupe(u8, relay_url);
        errdefer allocator.free(url_copy);
        const token_copy = try allocator.dupe(u8, token);
        errdefer allocator.free(token_copy);
        bridge.* = .{
            .allocator = allocator,
            .io = io,
            .relay_url = url_copy,
            .token = token_copy,
        };
        bridge.thread = try std.Thread.spawn(.{}, threadMain, .{bridge});
        return bridge;
    }

    pub fn stop(self: *Bridge) void {
        if (self.stopping.swap(true, .acq_rel)) return;
        self.mutex.lockUncancelable(self.io);
        if (self.stream) |*stream| {
            stream.shutdown(self.io, .both) catch {};
        }
        self.mutex.unlock(self.io);
        if (self.thread) |thread| {
            thread.join();
            self.thread = null;
        }
        self.mutex.lockUncancelable(self.io);
        for (self.incoming.items) |request| {
            self.allocator.free(request.id);
            self.allocator.free(request.payload);
        }
        self.incoming.deinit(self.allocator);
        self.mutex.unlock(self.io);
    }

    pub fn destroy(self: *Bridge) void {
        self.stop();
        self.allocator.free(self.relay_url);
        self.allocator.free(self.token);
        self.allocator.destroy(self);
    }

    pub fn currentState(self: *const Bridge) ConnectionState {
        return std.enums.fromInt(ConnectionState, self.state.load(.acquire)) orelse .unavailable;
    }

    pub fn popRequest(self: *Bridge) ?Request {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.incoming.items.len == 0) return null;
        return self.incoming.orderedRemove(0);
    }

    pub fn sendResponse(self: *Bridge, id: []const u8, payload: []const u8) void {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(self.allocator);
        out.appendSlice(self.allocator, "{\"type\":\"response\",\"id\":") catch return;
        appendJsonString(&out, self.allocator, id) catch return;
        out.appendSlice(self.allocator, ",\"payload\":") catch return;
        appendJsonString(&out, self.allocator, payload) catch return;
        out.append(self.allocator, '}') catch return;
        self.sendFrame(0x1, out.items) catch {};
    }

    fn setState(self: *Bridge, state: ConnectionState) void {
        self.state.store(@intFromEnum(state), .release);
    }

    fn threadMain(self: *Bridge) void {
        var first_attempt = true;
        while (!self.stopping.load(.acquire)) {
            self.setState(if (first_attempt) .connecting else .reconnecting);
            first_attempt = false;
            self.runConnection() catch |err| {
                if (!self.stopping.load(.acquire) and !self.last_error_logged) {
                    self.last_error_logged = true;
                    std.debug.print("loomis-editor: agent relay unavailable: {s}\n", .{@errorName(err)});
                }
            };
            if (self.stopping.load(.acquire)) break;
            self.io.sleep(std.Io.Duration.fromMilliseconds(reconnect_delay_ms), .awake) catch {};
        }
        self.setState(.hidden);
    }

    fn runConnection(self: *Bridge) !void {
        const uri = try std.Uri.parse(self.relay_url);
        if (!std.mem.eql(u8, uri.scheme, "ws")) return error.UnsupportedRelayScheme;
        var host_buffer: [net.HostName.max_len]u8 = undefined;
        const host = try net.HostName.fromUri(uri, &host_buffer);
        const port: u16 = uri.port orelse 80;
        const stream = try host.connect(self.io, port, .{ .mode = .stream });
        var stream_open = true;
        defer if (stream_open) stream.close(self.io);

        const path_component = uri.path;
        var path_buffer: [1024]u8 = undefined;
        var path: []const u8 = try path_component.toRaw(&path_buffer);
        if (path.len == 0) path = "/";

        try self.handshake(stream, host.bytes, port, path);

        {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            if (self.stopping.load(.acquire)) return error.Stopped;
            self.stream = stream;
            self.connected = true;
        }
        stream_open = false;
        defer {
            self.mutex.lockUncancelable(self.io);
            if (self.stream) |active| {
                if (active.socket.handle == stream.socket.handle) self.stream = null;
            }
            self.connected = false;
            self.mutex.unlock(self.io);
            stream.close(self.io);
        }

        var hello: std.ArrayListUnmanaged(u8) = .empty;
        defer hello.deinit(self.allocator);
        try hello.appendSlice(self.allocator, "{\"type\":\"hello\",\"token\":");
        try appendJsonString(&hello, self.allocator, self.token);
        try hello.appendSlice(self.allocator, ",\"page\":\"native\",\"editor\":\"loomis-native\"}");
        try self.sendFrame(0x1, hello.items);
        self.setState(.connected);
        self.last_error_logged = false;

        while (!self.stopping.load(.acquire)) {
            const frame = readFrame(self.allocator, stream, self.io) catch return error.Disconnected;
            defer self.allocator.free(frame.payload);
            switch (frame.opcode) {
                0x1 => self.handleTextMessage(frame.payload) catch {},
                0x8 => return error.ClosedByRelay,
                0x9 => self.sendFrame(0xA, frame.payload) catch {},
                0xA => {},
                else => {},
            }
        }
    }

    fn handleTextMessage(self: *Bridge, bytes: []const u8) !void {
        if (bytes.len > max_message_bytes) return error.MessageTooLarge;
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const parsed = try std.json.parseFromSlice(std.json.Value, arena, bytes, .{});
        if (parsed.value != .object) return;
        const object = parsed.value.object;
        const kind_value = object.get("type") orelse return;
        if (kind_value != .string or !std.mem.eql(u8, kind_value.string, "request")) return;
        const id_value = object.get("id") orelse return;
        const payload_value = object.get("payload") orelse return;
        if (id_value != .string or payload_value != .string) return;
        const id = try self.allocator.dupe(u8, id_value.string);
        errdefer self.allocator.free(id);
        const payload = try self.allocator.dupe(u8, payload_value.string);
        errdefer self.allocator.free(payload);
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.incoming.append(self.allocator, .{ .id = id, .payload = payload });
    }

    fn handshake(self: *Bridge, stream: net.Stream, host: []const u8, port: u16, path: []const u8) !void {
        var key_raw: [16]u8 = undefined;
        self.io.random(&key_raw);
        var key_buffer: [32]u8 = undefined;
        const key = std.base64.standard.Encoder.encode(&key_buffer, &key_raw);

        var write_buffer: [2048]u8 = undefined;
        var writer = stream.writer(self.io, &write_buffer);
        try writer.interface.print(
            "GET {s} HTTP/1.1\r\nHost: {s}:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: 13\r\n\r\n",
            .{ path, host, port, key },
        );
        try writer.interface.flush();

        var response: [4096]u8 = undefined;
        var length: usize = 0;
        while (length < response.len) {
            var byte_buffer: [1]u8 = undefined;
            try readExact(stream, self.io, &byte_buffer);
            response[length] = byte_buffer[0];
            length += 1;
            if (length >= 4 and std.mem.eql(u8, response[length - 4 .. length], "\r\n\r\n")) break;
        }
        const head = response[0..length];
        const first_line_end = std.mem.find(u8, head, "\r\n") orelse return error.InvalidHandshake;
        const status_line = head[0..first_line_end];
        if (std.mem.find(u8, status_line, " 101") == null) return error.HandshakeRejected;

        var expected_input: [24 + 36]u8 = undefined;
        @memcpy(expected_input[0..key.len], key);
        @memcpy(expected_input[key.len..][0..36], "258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var sha_digest: [20]u8 = undefined;
        std.crypto.hash.Sha1.hash(expected_input[0 .. key.len + 36], &sha_digest, .{});
        var accept_buffer: [32]u8 = undefined;
        const expected_accept = std.base64.standard.Encoder.encode(&accept_buffer, &sha_digest);

        var found_accept = false;
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        while (lines.next()) |line| {
            if (line.len == 0) break;
            if (!std.ascii.startsWithIgnoreCase(line, "sec-websocket-accept:")) continue;
            const value = std.mem.trim(u8, line["sec-websocket-accept:".len..], " \t");
            if (std.mem.eql(u8, value, expected_accept)) found_accept = true;
        }
        if (!found_accept) return error.InvalidHandshake;
    }

    fn sendFrame(self: *Bridge, opcode: u8, payload: []const u8) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (!self.connected) return error.NotConnected;
        const stream = self.stream orelse return error.NotConnected;

        var header: [14]u8 = undefined;
        header[0] = 0x80 | opcode;
        var header_len: usize = 2;
        if (payload.len < 126) {
            header[1] = 0x80 | @as(u8, @intCast(payload.len));
        } else if (payload.len <= 0xFFFF) {
            header[1] = 0x80 | 126;
            std.mem.writeInt(u16, header[2..4], @intCast(payload.len), .big);
            header_len = 4;
        } else {
            header[1] = 0x80 | 127;
            std.mem.writeInt(u64, header[2..10], @intCast(payload.len), .big);
            header_len = 10;
        }
        var mask: [4]u8 = undefined;
        self.io.random(&mask);
        @memcpy(header[header_len..][0..4], &mask);
        header_len += 4;

        var write_buffer: [4096]u8 = undefined;
        var writer = stream.writer(self.io, &write_buffer);
        try writer.interface.writeAll(header[0..header_len]);
        var offset: usize = 0;
        while (offset < payload.len) {
            var chunk: [1024]u8 = undefined;
            const count = @min(payload.len - offset, chunk.len);
            for (0..count) |index| {
                chunk[index] = payload[offset + index] ^ mask[index % 4];
            }
            try writer.interface.writeAll(chunk[0..count]);
            offset += count;
        }
        try writer.interface.flush();
    }
};

const Frame = struct {
    opcode: u8,
    payload: []u8,
};

fn readExact(stream: net.Stream, io: Io, out: []u8) !void {
    var filled: usize = 0;
    while (filled < out.len) {
        var slice = [1][]u8{out[filled..]};
        const count = try stream.read(io, &slice);
        if (count == 0) return error.EndOfStream;
        filled += count;
    }
}

fn readFrame(allocator: Allocator, stream: net.Stream, io: Io) !Frame {
    var header: [2]u8 = undefined;
    try readExact(stream, io, &header);
    const final = (header[0] & 0x80) != 0;
    if (!final) return error.FragmentedFramesUnsupported;
    const opcode = header[0] & 0x0F;
    const masked = (header[1] & 0x80) != 0;
    var length: u64 = header[1] & 0x7F;
    if (length == 126) {
        var extended: [2]u8 = undefined;
        try readExact(stream, io, &extended);
        length = std.mem.readInt(u16, &extended, .big);
    } else if (length == 127) {
        var extended: [8]u8 = undefined;
        try readExact(stream, io, &extended);
        length = std.mem.readInt(u64, &extended, .big);
    }
    if (length > max_message_bytes) return error.MessageTooLarge;
    var mask: [4]u8 = undefined;
    if (masked) try readExact(stream, io, &mask);
    const payload = try allocator.alloc(u8, @intCast(length));
    errdefer allocator.free(payload);
    if (payload.len > 0) try readExact(stream, io, payload);
    if (masked) {
        for (payload, 0..) |*byte, index| byte.* ^= mask[index % 4];
    }
    return .{ .opcode = opcode, .payload = payload };
}

fn appendJsonString(out: *std.ArrayListUnmanaged(u8), allocator: Allocator, value: []const u8) !void {
    try out.append(allocator, '"');
    for (value) |byte| switch (byte) {
        '"' => try out.appendSlice(allocator, "\\\""),
        '\\' => try out.appendSlice(allocator, "\\\\"),
        '\n' => try out.appendSlice(allocator, "\\n"),
        '\r' => try out.appendSlice(allocator, "\\r"),
        '\t' => try out.appendSlice(allocator, "\\t"),
        0...8, 11, 12, 14...31 => {
            var buffer: [6]u8 = undefined;
            const escaped = std.fmt.bufPrint(&buffer, "\\u00{x:0>2}", .{byte}) catch unreachable;
            try out.appendSlice(allocator, escaped);
        },
        else => try out.append(allocator, byte),
    };
    try out.append(allocator, '"');
}
