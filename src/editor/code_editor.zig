//! Pure text-buffer and Luau syntax-highlighting helpers for the editor's built-in code
//! editor. The runtime owns file I/O, Luau validation, and rendering; this module stays
//! toolkit- and host-independent so editing and highlighting behavior are unit-testable.

const std = @import("std");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const TokenKind = enum(u8) {
    plain = 0,
    keyword = 1,
    builtin = 2,
    comment = 3,
    string = 4,
    number = 5,
    operator = 6,
};

pub const Token = struct {
    start: usize,
    end: usize,
    kind: TokenKind,
};

const keywords = [_][]const u8{
    "and",      "break", "do",     "else", "elseif", "end",    "false",
    "for",      "function", "if",  "in",   "local",  "nil",    "not",
    "or",       "repeat", "return", "then", "true",  "until",   "while",
    "continue", "export", "type",
};

const builtins = [_][]const u8{
    "loomis", "require", "self", "math", "string", "table", "pairs", "ipairs",
    "tostring", "tonumber", "print", "task", "bit32", "utf8", "os", "game",
};

fn containsName(list: []const []const u8, word: []const u8) bool {
    for (list) |entry| {
        if (std.mem.eql(u8, entry, word)) return true;
    }
    return false;
}

fn isIdentifierStart(byte: u8) bool {
    return std.ascii.isAlphabetic(byte) or byte == '_';
}

fn isIdentifierChar(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

fn isOperator(byte: u8) bool {
    return switch (byte) {
        '+', '-', '*', '/', '%', '^', '#', '=', '~', '<', '>', '&', '|' => true,
        else => false,
    };
}

fn appendToken(out: *ArrayList(Token), allocator: Allocator, start: usize, end: usize, kind: TokenKind) !void {
    if (end <= start) return;
    try out.append(allocator, .{ .start = start, .end = end, .kind = kind });
}

/// Tokenize one Luau source line into contiguous spans covering every byte. This is
/// deliberately line-based (plain `--` comments, single-line strings, identifiers, numbers,
/// and operators); long bracket strings/comments remain plain text for now.
pub fn tokenizeLine(allocator: Allocator, line: []const u8, out: *ArrayList(Token)) !void {
    out.clearRetainingCapacity();
    var index: usize = 0;
    var plain_start: ?usize = null;
    while (index < line.len) {
        const byte = line[index];
        if (byte == '-' and index + 1 < line.len and line[index + 1] == '-') {
            if (plain_start) |start| try appendToken(out, allocator, start, index, .plain);
            plain_start = null;
            try appendToken(out, allocator, index, line.len, .comment);
            index = line.len;
            break;
        }
        if (byte == '"' or byte == '\'') {
            if (plain_start) |start| try appendToken(out, allocator, start, index, .plain);
            plain_start = null;
            var end = index + 1;
            while (end < line.len) {
                if (line[end] == '\\' and end + 1 < line.len) {
                    end += 2;
                    continue;
                }
                if (line[end] == byte) {
                    end += 1;
                    break;
                }
                end += 1;
            }
            try appendToken(out, allocator, index, end, .string);
            index = end;
            continue;
        }
        if (std.ascii.isDigit(byte) or (byte == '.' and index + 1 < line.len and std.ascii.isDigit(line[index + 1]))) {
            if (plain_start) |start| try appendToken(out, allocator, start, index, .plain);
            plain_start = null;
            var end = index + 1;
            while (end < line.len and (std.ascii.isAlphanumeric(line[end]) or line[end] == '.' or line[end] == '_')) : (end += 1) {}
            try appendToken(out, allocator, index, end, .number);
            index = end;
            continue;
        }
        if (isIdentifierStart(byte)) {
            var end = index + 1;
            while (end < line.len and isIdentifierChar(line[end])) : (end += 1) {}
            const word = line[index..end];
            if (containsName(&keywords, word)) {
                if (plain_start) |start| try appendToken(out, allocator, start, index, .plain);
                plain_start = null;
                try appendToken(out, allocator, index, end, .keyword);
            } else if (containsName(&builtins, word)) {
                if (plain_start) |start| try appendToken(out, allocator, start, index, .plain);
                plain_start = null;
                try appendToken(out, allocator, index, end, .builtin);
            } else if (plain_start == null) {
                plain_start = index;
            }
            index = end;
            continue;
        }
        if (isOperator(byte)) {
            if (plain_start) |start| try appendToken(out, allocator, start, index, .plain);
            plain_start = null;
            var end = index + 1;
            while (end < line.len and isOperator(line[end])) : (end += 1) {}
            try appendToken(out, allocator, index, end, .operator);
            index = end;
            continue;
        }
        if (plain_start == null) plain_start = index;
        index += 1;
    }
    if (plain_start) |start| try appendToken(out, allocator, start, line.len, .plain);
}

/// Extract the 1-based source line from a Luau compiler error such as
/// `game.luau:27: Expected ')' ...` or `scripts/game.luau:27: ...`.
pub fn diagnosticLine(message: []const u8) ?usize {
    var index: usize = 0;
    while (index < message.len) : (index += 1) {
        if (message[index] != ':' or index + 1 >= message.len or !std.ascii.isDigit(message[index + 1])) continue;
        var end = index + 1;
        var value: usize = 0;
        while (end < message.len and std.ascii.isDigit(message[end])) : (end += 1) {
            value = value * 10 + (message[end] - '0');
        }
        if (value > 0 and end < message.len and message[end] == ':') return value;
    }
    return null;
}

fn isContinuation(byte: u8) bool {
    return (byte & 0xC0) == 0x80;
}

fn prevBoundary(slice: []const u8, from: usize) usize {
    var index = @min(from, slice.len);
    if (index == 0) return 0;
    index -= 1;
    while (index > 0 and isContinuation(slice[index])) index -= 1;
    return index;
}

fn nextBoundary(slice: []const u8, from: usize) usize {
    if (from >= slice.len) return slice.len;
    var index = from + 1;
    while (index < slice.len and isContinuation(slice[index])) index += 1;
    return index;
}

pub const CaretPosition = struct {
    line: usize = 0,
    column: usize = 0,
};

/// Editable multi-line UTF-8 text buffer with a byte caret, vertical-movement goal column,
/// and vertical scroll position. All edits normalize CRLF/CR line endings to LF.
pub const CodeBuffer = struct {
    allocator: Allocator,
    text: ArrayList(u8) = .empty,
    caret: usize = 0,
    preferred_column: ?usize = null,
    /// Fractional index of the line at the top edge of the viewport. Whole values align
    /// lines to the top; fractional values allow smooth pixel scrolling and fling motion.
    scroll_line: f32 = 0,
    revision: u64 = 0,
    dirty: bool = false,

    pub fn init(allocator: Allocator) CodeBuffer {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *CodeBuffer) void {
        self.text.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn slice(self: *const CodeBuffer) []const u8 {
        return self.text.items;
    }

    pub fn clear(self: *CodeBuffer) void {
        self.text.clearRetainingCapacity();
        self.caret = 0;
        self.preferred_column = null;
        self.scroll_line = 0;
        self.dirty = false;
        self.revision +%= 1;
    }

    pub fn setText(self: *CodeBuffer, source: []const u8) !void {
        self.clear();
        try self.appendNormalized(source);
    }

    fn appendNormalized(self: *CodeBuffer, source: []const u8) !void {
        var index: usize = 0;
        while (index < source.len) : (index += 1) {
            const byte = source[index];
            if (byte == '\r') {
                if (index + 1 < source.len and source[index + 1] == '\n') continue;
                try self.text.append(self.allocator, '\n');
            } else {
                try self.text.append(self.allocator, byte);
            }
        }
    }

    pub fn insertText(self: *CodeBuffer, value: []const u8) !void {
        if (value.len == 0) return;
        var normalized: ArrayList(u8) = .empty;
        defer normalized.deinit(self.allocator);
        var index: usize = 0;
        while (index < value.len) : (index += 1) {
            const byte = value[index];
            if (byte == '\r') {
                if (index + 1 < value.len and value[index + 1] == '\n') continue;
                try normalized.append(self.allocator, '\n');
            } else {
                try normalized.append(self.allocator, byte);
            }
        }
        if (normalized.items.len == 0) return;
        const at = @min(self.caret, self.text.items.len);
        try self.text.insertSlice(self.allocator, at, normalized.items);
        self.caret = at + normalized.items.len;
        self.preferred_column = null;
        self.dirty = true;
        self.revision +%= 1;
    }

    /// Replace the byte range `[start, end)` with plain text (used by completion insertion and
    /// agent range edits). Like `insertText`, line endings are normalized to LF.
    pub fn replaceRange(self: *CodeBuffer, start: usize, end: usize, value: []const u8) !void {
        const length = self.text.items.len;
        const from = @min(start, length);
        const to = @min(@max(end, from), length);
        var normalized: ArrayList(u8) = .empty;
        defer normalized.deinit(self.allocator);
        var index: usize = 0;
        while (index < value.len) : (index += 1) {
            const byte = value[index];
            if (byte == '\r') {
                if (index + 1 < value.len and value[index + 1] == '\n') continue;
                try normalized.append(self.allocator, '\n');
            } else {
                try normalized.append(self.allocator, byte);
            }
        }
        try self.text.replaceRange(self.allocator, from, to - from, normalized.items);
        self.caret = from + normalized.items.len;
        self.preferred_column = null;
        self.dirty = true;
        self.revision +%= 1;
    }

    pub fn insertCodepoint(self: *CodeBuffer, codepoint: u21) !void {
        var bytes: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(codepoint, &bytes) catch return;
        try self.insertText(bytes[0..length]);
    }

    pub fn backspace(self: *CodeBuffer) bool {
        if (self.caret == 0 or self.text.items.len == 0) return false;
        const at = @min(self.caret, self.text.items.len);
        const start = prevBoundary(self.text.items, at);
        self.text.replaceRange(self.allocator, start, at - start, "") catch return false;
        self.caret = start;
        self.preferred_column = null;
        self.dirty = true;
        self.revision +%= 1;
        return true;
    }

    pub fn delete(self: *CodeBuffer) bool {
        if (self.caret >= self.text.items.len) return false;
        const end = nextBoundary(self.text.items, self.caret);
        self.text.replaceRange(self.allocator, self.caret, end - self.caret, "") catch return false;
        self.preferred_column = null;
        self.dirty = true;
        self.revision +%= 1;
        return true;
    }

    pub fn lineCount(self: *const CodeBuffer) usize {
        var count: usize = 1;
        for (self.text.items) |byte| {
            if (byte == '\n') count += 1;
        }
        return count;
    }

    pub fn lineStart(self: *const CodeBuffer, line: usize) usize {
        if (line == 0) return 0;
        var current: usize = 0;
        for (self.text.items, 0..) |byte, index| {
            if (byte != '\n') continue;
            current += 1;
            if (current == line) return index + 1;
        }
        return self.text.items.len;
    }

    pub fn lineEnd(self: *const CodeBuffer, line: usize) usize {
        const start = self.lineStart(line);
        var end = start;
        while (end < self.text.items.len and self.text.items[end] != '\n') : (end += 1) {}
        return end;
    }

    pub fn lineSlice(self: *const CodeBuffer, line: usize) []const u8 {
        const start = self.lineStart(line);
        const end = self.lineEnd(line);
        if (start > self.text.items.len or end < start) return "";
        return self.text.items[start..end];
    }

    pub fn caretPosition(self: *const CodeBuffer) CaretPosition {
        const caret = @min(self.caret, self.text.items.len);
        var line: usize = 0;
        var line_start: usize = 0;
        for (self.text.items[0..caret], 0..) |byte, index| {
            if (byte == '\n') {
                line += 1;
                line_start = index + 1;
            }
        }
        return .{ .line = line, .column = caret - line_start };
    }

    pub fn setCaret(self: *CodeBuffer, offset: usize) void {
        self.caret = @min(offset, self.text.items.len);
        self.preferred_column = null;
    }

    pub fn setCaretLineColumn(self: *CodeBuffer, line: usize, column: usize) void {
        const start = self.lineStart(@min(line, self.lineCount() - 1));
        const end = self.lineEnd(@min(line, self.lineCount() - 1));
        var clamped = @min(column, end - start);
        while (clamped > 0 and start + clamped < self.text.items.len and isContinuation(self.text.items[start + clamped])) {
            clamped -= 1;
        }
        self.caret = start + clamped;
        self.preferred_column = null;
    }

    pub fn moveLeft(self: *CodeBuffer) void {
        self.caret = prevBoundary(self.text.items, @min(self.caret, self.text.items.len));
        self.preferred_column = null;
    }

    pub fn moveRight(self: *CodeBuffer) void {
        self.caret = nextBoundary(self.text.items, @min(self.caret, self.text.items.len));
        self.preferred_column = null;
    }

    fn moveVertical(self: *CodeBuffer, delta: isize) void {
        const position = self.caretPosition();
        const count: isize = @intCast(self.lineCount());
        var target: isize = @as(isize, @intCast(position.line)) + delta;
        if (target < 0) target = 0;
        if (target >= count) target = count - 1;
        const target_line: usize = @intCast(target);
        const start = self.lineStart(target_line);
        const end = self.lineEnd(target_line);
        const goal = self.preferred_column orelse position.column;
        var column = @min(goal, end - start);
        while (column > 0 and start + column < self.text.items.len and isContinuation(self.text.items[start + column])) {
            column -= 1;
        }
        self.caret = start + column;
        if (self.preferred_column == null) self.preferred_column = position.column;
    }

    pub fn moveUp(self: *CodeBuffer) void {
        self.moveVertical(-1);
    }

    pub fn moveDown(self: *CodeBuffer) void {
        self.moveVertical(1);
    }

    pub fn moveHome(self: *CodeBuffer) void {
        self.caret = self.lineStart(self.caretPosition().line);
        self.preferred_column = null;
    }

    pub fn moveEnd(self: *CodeBuffer) void {
        self.caret = self.lineEnd(self.caretPosition().line);
        self.preferred_column = null;
    }

    pub fn maxScroll(self: *const CodeBuffer, visible_lines: usize) usize {
        const total = self.lineCount();
        if (total == 0) return 0;
        // Allow scrolling until the last real line can sit near the top of the viewport.
        // This keeps bottom-of-file code editable when a mobile virtual keyboard covers
        // the lower part of the screen.
        const min_visible: usize = @max(@min(@max(visible_lines / 4, 3), visible_lines), 1);
        const limit = if (total > min_visible) total - min_visible else 0;
        const page_limit = if (total > visible_lines) total - visible_lines else 0;
        return @max(limit, page_limit);
    }

    pub fn setScrollLine(self: *CodeBuffer, line: f32, visible_lines: usize) void {
        if (!std.math.isFinite(line)) return;
        const max_scroll: f32 = @floatFromInt(self.maxScroll(visible_lines));
        self.scroll_line = std.math.clamp(line, 0, max_scroll);
    }

    pub fn clampScroll(self: *CodeBuffer, visible_lines: usize) void {
        if (!std.math.isFinite(self.scroll_line)) {
            self.scroll_line = 0;
            return;
        }
        const max_scroll: f32 = @floatFromInt(self.maxScroll(visible_lines));
        self.scroll_line = std.math.clamp(self.scroll_line, 0, max_scroll);
    }

    pub fn firstVisibleLine(self: *const CodeBuffer) usize {
        if (!(self.scroll_line > 0)) return 0;
        return @intFromFloat(@floor(self.scroll_line));
    }

    /// Fractional part of the top line offset in `[0, 1)`, used to position rendered rows.
    pub fn scrollFraction(self: *const CodeBuffer) f32 {
        const base = @floor(self.scroll_line);
        const fraction = self.scroll_line - base;
        if (!(fraction > 0.0001)) return 0;
        return std.math.clamp(fraction, 0, 1);
    }

    /// Keep the caret line inside a viewport of `visible_lines` rows by adjusting `scroll_line`.
    pub fn ensureCaretVisible(self: *CodeBuffer, visible_lines: usize) void {
        if (visible_lines == 0) return;
        const max_scroll: f32 = @floatFromInt(self.maxScroll(visible_lines));
        if (!std.math.isFinite(self.scroll_line)) self.scroll_line = 0;
        self.scroll_line = std.math.clamp(self.scroll_line, 0, max_scroll);
        const caret_line: f32 = @floatFromInt(self.caretPosition().line);
        // Keep a small bottom margin so the caret isn't hidden behind a mobile virtual keyboard.
        const bottom_margin: usize = @min(@max(visible_lines / 4, 2), if (visible_lines > 2) visible_lines - 2 else 0);
        if (caret_line < self.scroll_line) {
            self.scroll_line = caret_line;
        } else {
            const visible_bottom = self.scroll_line + @as(f32, @floatFromInt(visible_lines));
            const caret_row_from_top = caret_line - self.scroll_line;
            const max_row: f32 = @floatFromInt(if (visible_lines > bottom_margin + 1) visible_lines - bottom_margin - 1 else 0);
            if (caret_line >= visible_bottom or caret_row_from_top > max_row) {
                self.scroll_line = if (caret_line > max_row) caret_line - max_row else 0;
            }
        }
        self.scroll_line = std.math.clamp(self.scroll_line, 0, max_scroll);
    }

    pub fn scrollBy(self: *CodeBuffer, delta_lines: f32, visible_lines: usize) void {
        self.setScrollLine(self.scroll_line + delta_lines, visible_lines);
    }
};

const testing = std.testing;

test "code buffer inserts, normalizes line endings, deletes, and moves by lines" {
    var buffer = CodeBuffer.init(testing.allocator);
    defer buffer.deinit();
    try buffer.setText("local x = 1\r\nreturn x");
    try testing.expectEqualStrings("local x = 1\nreturn x", buffer.slice());
    try testing.expectEqual(@as(usize, 2), buffer.lineCount());
    try testing.expectEqual(@as(usize, 0), buffer.caretPosition().line);
    try testing.expectEqual(@as(usize, 0), buffer.caretPosition().column);
    buffer.setCaret(buffer.slice().len);
    try testing.expectEqual(@as(usize, 1), buffer.caretPosition().line);
    try testing.expectEqual(@as(usize, 8), buffer.caretPosition().column);

    buffer.setCaretLineColumn(0, 6); // after "local "
    try buffer.insertText("value\r\n");
    try testing.expectEqualStrings("local value\nx = 1\nreturn x", buffer.slice());
    try testing.expectEqual(@as(usize, 1), buffer.caretPosition().line);
    try testing.expectEqual(@as(usize, 0), buffer.caretPosition().column);

    try testing.expect(buffer.backspace());
    try testing.expectEqualStrings("local valuex = 1\nreturn x", buffer.slice());
    try testing.expect(buffer.delete());
    try testing.expectEqualStrings("local value = 1\nreturn x", buffer.slice());
    try testing.expect(buffer.delete());
    try testing.expectEqualStrings("local value= 1\nreturn x", buffer.slice());

    try buffer.setText("one\ntwo\nthree");
    buffer.setCaretLineColumn(1, 3);
    buffer.moveUp();
    try testing.expectEqual(@as(usize, 0), buffer.caretPosition().line);
    try testing.expectEqual(@as(usize, 3), buffer.caretPosition().column);
    buffer.moveDown();
    try testing.expectEqual(@as(usize, 1), buffer.caretPosition().line);
    try testing.expectEqual(@as(usize, 3), buffer.caretPosition().column);
    buffer.moveDown();
    try testing.expectEqual(@as(usize, 2), buffer.caretPosition().line);
    try testing.expectEqual(@as(usize, 3), buffer.caretPosition().column);
    buffer.moveHome();
    try testing.expectEqual(@as(usize, 0), buffer.caretPosition().column);
    buffer.moveEnd();
    try testing.expectEqual(@as(usize, 5), buffer.caretPosition().column);
    buffer.setCaret(8);
    buffer.ensureCaretVisible(1);
    try testing.expectEqual(@as(f32, 2.0), buffer.scroll_line);
    buffer.scrollBy(5, 2);
    try testing.expectEqual(@as(f32, 1.0), buffer.scroll_line);
}

test "code buffer range replacement normalizes line endings and advances revision" {
    var buffer = CodeBuffer.init(testing.allocator);
    defer buffer.deinit();
    try buffer.setText("local x = 1\nreturn x");
    const before = buffer.revision;
    try buffer.replaceRange(0, 0, "-- agent\r\n");
    try testing.expectEqualStrings("-- agent\nlocal x = 1\nreturn x", buffer.slice());
    try testing.expectEqual(before + 1, buffer.revision);
    try testing.expectEqual(@as(usize, 9), buffer.caret);
    try buffer.replaceRange(9, 14, "y");
    try testing.expectEqualStrings("-- agent\ny x = 1\nreturn x", buffer.slice());
    try testing.expect(buffer.dirty);
}

test "code buffer supports fractional scrolling and visible-line queries" {
    var buffer = CodeBuffer.init(testing.allocator);
    defer buffer.deinit();
    try buffer.setText("0\n1\n2\n3\n4\n5\n6\n7\n8\n9");
    buffer.setScrollLine(3.35, 4);
    try testing.expectApproxEqAbs(@as(f32, 3.35), buffer.scroll_line, 0.0001);
    try testing.expectEqual(@as(usize, 3), buffer.firstVisibleLine());
    try testing.expectApproxEqAbs(@as(f32, 0.35), buffer.scrollFraction(), 0.0001);
    buffer.scrollBy(0.4, 4);
    try testing.expectApproxEqAbs(@as(f32, 3.75), buffer.scroll_line, 0.0001);
    buffer.scrollBy(-1.5, 4);
    try testing.expectApproxEqAbs(@as(f32, 2.25), buffer.scroll_line, 0.0001);
    buffer.setScrollLine(-4.0, 4);
    try testing.expectEqual(@as(f32, 0.0), buffer.scroll_line);
    try testing.expectEqual(@as(f32, 0.0), buffer.scrollFraction());
    buffer.setScrollLine(999.0, 4);
    try testing.expectEqual(@as(f32, @floatFromInt(buffer.maxScroll(4))), buffer.scroll_line);
}

test "code buffer handles multibyte characters and vertical movement on short lines" {
    var buffer = CodeBuffer.init(testing.allocator);
    defer buffer.deinit();
    try buffer.setText("-- αβ\nx\nlonger");
    buffer.setCaretLineColumn(0, 5); // 2 bytes for "-- ", 2 for α
    try testing.expectEqual(@as(usize, 5), buffer.caretPosition().column);
    buffer.moveRight();
    try testing.expectEqual(@as(usize, 7), buffer.caretPosition().column);
    buffer.moveLeft();
    try testing.expectEqual(@as(usize, 5), buffer.caretPosition().column);
    buffer.setCaretLineColumn(0, 6);
    buffer.moveDown();
    try testing.expectEqual(@as(usize, 1), buffer.caretPosition().line);
    try testing.expectEqual(@as(usize, 1), buffer.caretPosition().column);
    try testing.expect(buffer.backspace());
    try testing.expectEqualStrings("-- αβ\n\nlonger", buffer.slice());
    try buffer.setText("\n\n");
    buffer.setCaret(2);
    buffer.ensureCaretVisible(1);
    try testing.expectEqual(@as(f32, 2.0), buffer.scroll_line);
}

test "Luau line tokenizer emits contiguous spans with keywords, builtins, strings, numbers, comments" {
    const line = "local x = loomis.find(\"hero\") + 42 -- comment";
    var tokens: ArrayList(Token) = .empty;
    defer tokens.deinit(testing.allocator);
    try tokenizeLine(testing.allocator, line, &tokens);
    try testing.expect(tokens.items.len > 0);
    try testing.expectEqual(@as(usize, 0), tokens.items[0].start);
    try testing.expectEqual(line.len, tokens.items[tokens.items.len - 1].end);
    for (tokens.items, 0..) |token, index| {
        if (index > 0) try testing.expectEqual(tokens.items[index - 1].end, token.start);
        if (index + 1 < tokens.items.len) try testing.expectEqual(token.end, tokens.items[index + 1].start);
    }
    var saw_keyword = false;
    var saw_builtin = false;
    var saw_string = false;
    var saw_comment = false;
    var saw_number = false;
    for (tokens.items) |token| {
        const text = line[token.start..token.end];
        if (token.kind == .keyword and std.mem.eql(u8, text, "local")) saw_keyword = true;
        if (token.kind == .builtin and std.mem.eql(u8, text, "loomis")) saw_builtin = true;
        if (token.kind == .string and std.mem.eql(u8, text, "\"hero\"")) saw_string = true;
        if (token.kind == .comment) saw_comment = true;
        if (token.kind == .number and std.mem.eql(u8, text, "42")) saw_number = true;
    }
    try testing.expect(saw_keyword and saw_builtin and saw_string and saw_comment and saw_number);

    // Comment markers inside strings do not start a comment.
    try tokenizeLine(testing.allocator, "local url = \"a--b\"", &tokens);
    for (tokens.items) |token| try testing.expect(token.kind != .comment);

    // The tokenizer covers an empty line with no spans.
    try tokenizeLine(testing.allocator, "", &tokens);
    try testing.expectEqual(@as(usize, 0), tokens.items.len);
}

test "diagnostic line extraction handles Luau compile errors" {
    try testing.expectEqual(@as(?usize, 12), diagnosticLine("game.luau:12: Expected ')' (to close '('), got 'end'"));
    try testing.expectEqual(@as(?usize, 3), diagnosticLine("scripts/game.luau:3: unexpected symbol"));
    try testing.expectEqual(@as(?usize, 105), diagnosticLine("stdin:105: boom"));
    try testing.expectEqual(@as(?usize, null), diagnosticLine("Luau compile failed"));
    try testing.expectEqual(@as(?usize, null), diagnosticLine("game.luau: no line here"));
}
