//! Pixel-art document model for the editor's full-screen image editor.
//!
//! The document owns an RGBA8 pixel buffer, a saved-pixel fingerprint for dirty
//! tracking, and a private stroke-level undo/redo history. It has no renderer, UI,
//! filesystem, or image-codec dependencies so the same operations can be tested
//! headlessly.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const Rgba = [4]u8;
pub const transparent: Rgba = .{ 0, 0, 0, 0 };

/// Preset swatches shared by the pixel-editor view and runtime. The eyedropper can
/// still select any RGBA value from the image; this set simply covers common
/// pixel-art colours without requiring a separate colour-picker implementation.
pub const default_palette = [_]Rgba{
    .{ 0, 0, 0, 255 },      .{ 255, 255, 255, 255 }, .{ 127, 127, 127, 255 }, .{ 200, 200, 200, 255 },
    .{ 136, 57, 239, 255 }, .{ 62, 137, 72, 255 },   .{ 40, 120, 200, 255 },  .{ 80, 200, 220, 255 },
    .{ 240, 220, 90, 255 }, .{ 240, 150, 50, 255 },  .{ 220, 80, 60, 255 },   .{ 245, 130, 170, 255 },
    .{ 120, 70, 40, 255 },  .{ 190, 140, 90, 255 },  .{ 60, 40, 90, 255 },    .{ 20, 120, 110, 255 },
};

pub const max_dimension: u32 = 8192;
pub const max_pixels: usize = 16 * 1024 * 1024;
pub const max_history_edits: usize = 262_144;

pub const Tool = enum {
    pencil,
    eraser,
    fill,
    eyedropper,
    pan,
};

pub const PixelEdit = struct {
    index: u32,
    before: Rgba,
    after: Rgba,
};

pub const Change = struct {
    edits: []PixelEdit,
};

pub const Error = error{
    InvalidSize,
    ImageTooLarge,
    OutOfRange,
    OutOfMemory,
};

pub fn validateDimensions(width: u32, height: u32) Error!void {
    if (width == 0 or height == 0 or width > max_dimension or height > max_dimension) return error.InvalidSize;
    const count = std.math.mul(usize, width, height) catch return error.ImageTooLarge;
    if (count > max_pixels) return error.ImageTooLarge;
    _ = std.math.mul(usize, count, 4) catch return error.ImageTooLarge;
}

fn fingerprint(pixels: []const u8) u64 {
    return std.hash.Wyhash.hash(0x6c6f6f6d6973, pixels);
}

pub const Document = struct {
    allocator: Allocator,
    width: u32,
    height: u32,
    pixels: []u8,
    saved_fingerprint: u64,
    undo_stack: ArrayList(Change) = .empty,
    redo_stack: ArrayList(Change) = .empty,
    pending: ArrayList(PixelEdit) = .empty,
    change_open: bool = false,
    history_edits: usize = 0,

    pub fn init(allocator: Allocator, width: u32, height: u32, rgba: []const u8) Error!Document {
        try validateDimensions(width, height);
        const count = std.math.mul(usize, width, height) catch return error.ImageTooLarge;
        const byte_count = std.math.mul(usize, count, 4) catch return error.ImageTooLarge;
        if (rgba.len != byte_count) return error.InvalidSize;
        const owned = try allocator.dupe(u8, rgba);
        errdefer allocator.free(owned);
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .pixels = owned,
            .saved_fingerprint = fingerprint(owned),
        };
    }

    pub fn deinit(self: *Document) void {
        self.freeChanges(&self.undo_stack);
        self.freeChanges(&self.redo_stack);
        self.pending.deinit(self.allocator);
        self.allocator.free(self.pixels);
        self.* = undefined;
    }

    fn freeChanges(self: *Document, stack: *ArrayList(Change)) void {
        for (stack.items) |change| self.allocator.free(change.edits);
        stack.deinit(self.allocator);
        stack.* = .empty;
    }

    fn clearStack(self: *Document, stack: *ArrayList(Change)) void {
        for (stack.items) |change| {
            self.allocator.free(change.edits);
            self.history_edits -= change.edits.len;
        }
        stack.clearRetainingCapacity();
    }

    pub fn pixelCount(self: *const Document) usize {
        return self.pixels.len / 4;
    }

    pub fn isDirty(self: *const Document) bool {
        return fingerprint(self.pixels) != self.saved_fingerprint;
    }

    pub fn markSaved(self: *Document) void {
        self.saved_fingerprint = fingerprint(self.pixels);
    }

    pub fn canUndo(self: *const Document) bool {
        return self.undo_stack.items.len > 0;
    }

    pub fn canRedo(self: *const Document) bool {
        return self.redo_stack.items.len > 0;
    }

    fn checkedIndex(self: *const Document, x: i32, y: i32) ?u32 {
        if (x < 0 or y < 0) return null;
        const ux: u32 = @intCast(x);
        const uy: u32 = @intCast(y);
        if (ux >= self.width or uy >= self.height) return null;
        return uy * self.width + ux;
    }

    pub fn getPixel(self: *const Document, x: i32, y: i32) ?Rgba {
        const index = self.checkedIndex(x, y) orelse return null;
        const offset = @as(usize, index) * 4;
        return self.pixels[offset..][0..4].*;
    }

    fn writePixelRaw(self: *Document, index: u32, color: Rgba) void {
        const offset = @as(usize, index) * 4;
        self.pixels[offset..][0..4].* = color;
    }

    fn appendPending(self: *Document, index: u32, before: Rgba, after: Rgba) Error!void {
        try self.pending.append(self.allocator, .{ .index = index, .before = before, .after = after });
    }

    fn setPendingPixel(self: *Document, index: u32, color: Rgba) Error!void {
        const offset = @as(usize, index) * 4;
        const before = self.pixels[offset..][0..4].*;
        if (std.mem.eql(u8, &before, &color)) return;
        self.writePixelRaw(index, color);
        try self.appendPending(index, before, color);
    }

    /// Begin a grouped edit such as a pencil drag. Nested begins are rejected by
    /// simply keeping the existing group open; callers only track one stroke.
    pub fn beginChange(self: *Document) void {
        if (self.change_open) return;
        self.pending.clearRetainingCapacity();
        self.change_open = true;
    }

    /// Finish the current group, recording one undo step if any pixel changed.
    pub fn endChange(self: *Document) void {
        if (!self.change_open) return;
        self.change_open = false;
        if (self.pending.items.len == 0) return;
        const edits = self.pending.toOwnedSlice(self.allocator) catch {
            // The pixels were already modified. Keep them, but without an undo
            // entry, rather than silently reverting a valid edit.
            self.pending.clearRetainingCapacity();
            return;
        };
        self.clearStack(&self.redo_stack);
        self.undo_stack.append(self.allocator, .{ .edits = edits }) catch {
            self.allocator.free(edits);
            return;
        };
        self.history_edits += edits.len;
        self.trimHistory();
    }

    fn trimHistory(self: *Document) void {
        while (self.history_edits > max_history_edits and self.undo_stack.items.len > 1) {
            const oldest = self.undo_stack.orderedRemove(0);
            self.history_edits -= oldest.edits.len;
            self.allocator.free(oldest.edits);
        }
    }

    fn editPixel(self: *Document, x: i32, y: i32, color: Rgba) Error!bool {
        const index = self.checkedIndex(x, y) orelse return false;
        const offset = @as(usize, index) * 4;
        if (std.mem.eql(u8, self.pixels[offset..][0..4], &color)) return false;
        if (!self.change_open) {
            self.beginChange();
            try self.setPendingPixel(index, color);
            self.endChange();
        } else {
            try self.setPendingPixel(index, color);
        }
        return true;
    }

    /// Paint one pixel as part of the currently open change group.
    pub fn setPixel(self: *Document, x: i32, y: i32, color: Rgba) Error!bool {
        return self.editPixel(x, y, color);
    }

    /// Paint a Bresenham line, inclusive of both ends, inside the open group.
    pub fn drawLine(self: *Document, x0: i32, y0: i32, x1: i32, y1: i32, color: Rgba) Error!bool {
        var changed = false;
        var x = x0;
        var y = y0;
        const dx: i32 = @intCast(@abs(x1 - x0));
        const sx: i32 = if (x0 < x1) 1 else -1;
        const dy: i32 = -@as(i32, @intCast(@abs(y1 - y0)));
        const sy: i32 = if (y0 < y1) 1 else -1;
        var err = dx + dy;
        var guard: usize = 0;
        while (guard <= @as(usize, @intCast(dx - dy)) + 1) : (guard += 1) {
            if (try self.editPixel(x, y, color)) changed = true;
            if (x == x1 and y == y1) break;
            const e2 = err * 2;
            if (e2 >= dy) {
                err += dy;
                x += sx;
            }
            if (e2 <= dx) {
                err += dx;
                y += sy;
            }
        }
        return changed;
    }

    /// Replace the exact-colour four-connected region containing (x, y) as one
    /// undo step. An out-of-range start or a no-op replacement changes nothing.
    pub fn fill(self: *Document, x: i32, y: i32, color: Rgba) Error!bool {
        const start = self.checkedIndex(x, y) orelse return false;
        const start_offset = @as(usize, start) * 4;
        const target = self.pixels[start_offset..][0..4].*;
        if (std.mem.eql(u8, &target, &color)) return false;
        const count = self.pixelCount();
        const visited = try self.allocator.alloc(bool, count);
        defer self.allocator.free(visited);
        @memset(visited, false);
        var queue: ArrayList(u32) = .empty;
        defer queue.deinit(self.allocator);
        try queue.append(self.allocator, start);
        visited[start] = true;
        self.beginChange();
        errdefer self.rollbackPending();
        var cursor: usize = 0;
        while (cursor < queue.items.len) : (cursor += 1) {
            const index = queue.items[cursor];
            try self.setPendingPixel(index, color);
            const px = index % self.width;
            const py = index / self.width;
            if (px > 0) try self.fillVisit(visited, &queue, index - 1, target);
            if (px + 1 < self.width) try self.fillVisit(visited, &queue, index + 1, target);
            if (py > 0) try self.fillVisit(visited, &queue, index - self.width, target);
            if (py + 1 < self.height) try self.fillVisit(visited, &queue, index + self.width, target);
        }
        self.endChange();
        return true;
    }

    fn rollbackPending(self: *Document) void {
        var i = self.pending.items.len;
        while (i > 0) {
            i -= 1;
            const edit = self.pending.items[i];
            self.writePixelRaw(edit.index, edit.before);
        }
        self.pending.clearRetainingCapacity();
        self.change_open = false;
    }

    fn fillVisit(self: *Document, visited: []bool, queue: *ArrayList(u32), index: u32, target: Rgba) Error!void {
        if (visited[index]) return;
        const offset = @as(usize, index) * 4;
        if (!std.mem.eql(u8, self.pixels[offset..][0..4], &target)) return;
        visited[index] = true;
        try queue.append(self.allocator, index);
    }

    /// Group a fill-like batch operation that the caller performs through
    /// `setPixel`. Exposed so the runtime can use the same history semantics for
    /// future tools without reaching into the undo stack.
    pub fn commitOpenChange(self: *Document) void {
        self.endChange();
    }

    pub fn undo(self: *Document) bool {
        if (self.change_open) self.endChange();
        const change = self.undo_stack.pop() orelse return false;
        var i = change.edits.len;
        while (i > 0) {
            i -= 1;
            const edit = change.edits[i];
            self.writePixelRaw(edit.index, edit.before);
        }
        self.redo_stack.append(self.allocator, change) catch {
            self.history_edits -= change.edits.len;
            self.allocator.free(change.edits);
            return true;
        };
        return true;
    }

    pub fn redo(self: *Document) bool {
        if (self.change_open) self.endChange();
        const change = self.redo_stack.pop() orelse return false;
        for (change.edits) |edit| self.writePixelRaw(edit.index, edit.after);
        self.undo_stack.append(self.allocator, change) catch {
            self.history_edits -= change.edits.len;
            self.allocator.free(change.edits);
            return true;
        };
        self.trimHistory();
        return true;
    }
};

test "pixel document validates dimensions and copies its source" {
    try std.testing.expectError(error.InvalidSize, validateDimensions(0, 1));
    try std.testing.expectError(error.InvalidSize, validateDimensions(max_dimension + 1, 1));
    try std.testing.expectError(error.ImageTooLarge, validateDimensions(5000, 5000));
    var source = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    var doc = try Document.init(std.testing.allocator, 2, 1, &source);
    defer doc.deinit();
    source[0] = 99;
    try std.testing.expectEqual(@as(?Rgba, .{ 1, 2, 3, 4 }), doc.getPixel(0, 0));
    try std.testing.expect(!doc.isDirty());
    try std.testing.expectEqual(@as(?Rgba, null), doc.getPixel(-1, 0));
    try std.testing.expectEqual(@as(?Rgba, null), doc.getPixel(2, 0));
}

test "pencil strokes group into one undo step and dirty tracking follows saved state" {
    const blank = std.mem.zeroes([48]u8);
    var doc = try Document.init(std.testing.allocator, 4, 3, &blank);
    defer doc.deinit();
    doc.beginChange();
    _ = try doc.drawLine(0, 0, 3, 0, .{ 255, 0, 0, 255 });
    _ = try doc.drawLine(3, 0, 3, 2, .{ 255, 0, 0, 255 });
    doc.endChange();
    try std.testing.expect(doc.isDirty());
    try std.testing.expectEqual(@as(?Rgba, .{ 255, 0, 0, 255 }), doc.getPixel(3, 2));

    try std.testing.expect(doc.undo());
    try std.testing.expectEqual(@as(?Rgba, transparent), doc.getPixel(3, 2));
    try std.testing.expect(!doc.isDirty());
    try std.testing.expect(!doc.canUndo());
    try std.testing.expect(doc.canRedo());

    try std.testing.expect(doc.redo());
    try std.testing.expect(doc.isDirty());
    try std.testing.expectEqual(@as(?Rgba, .{ 255, 0, 0, 255 }), doc.getPixel(0, 0));
}

test "fill replaces only the exact connected region and undo restores it" {
    var pixels = std.mem.zeroes([36]u8);
    // A transparent middle column separates two opaque regions with the same colour.
    for ([_]usize{ 0, 3, 6, 2, 5, 8 }) |index| {
        pixels[index * 4] = 20;
        pixels[index * 4 + 3] = 255;
    }
    var doc = try Document.init(std.testing.allocator, 3, 3, &pixels);
    defer doc.deinit();
    try std.testing.expect(try doc.fill(0, 0, .{ 50, 60, 70, 255 }));
    try std.testing.expectEqual(@as(?Rgba, .{ 50, 60, 70, 255 }), doc.getPixel(0, 2));
    try std.testing.expectEqual(@as(?Rgba, .{ 0, 0, 0, 0 }), doc.getPixel(1, 1));
    try std.testing.expectEqual(@as(?Rgba, .{ 20, 0, 0, 255 }), doc.getPixel(2, 0));
    try std.testing.expect(doc.undo());
    try std.testing.expectEqual(@as(?Rgba, .{ 20, 0, 0, 255 }), doc.getPixel(0, 0));
    try std.testing.expect(!doc.isDirty());
}

test "a new edit clears redo and empty changes create no history" {
    const blank = std.mem.zeroes([8]u8);
    var doc = try Document.init(std.testing.allocator, 2, 1, &blank);
    defer doc.deinit();
    doc.beginChange();
    doc.endChange();
    try std.testing.expect(!doc.canUndo());

    _ = try doc.setPixel(0, 0, .{ 1, 2, 3, 4 });
    try std.testing.expect(doc.undo());
    try std.testing.expect(doc.canRedo());
    _ = try doc.setPixel(1, 0, .{ 5, 6, 7, 8 });
    try std.testing.expect(!doc.canRedo());
    try std.testing.expect(doc.canUndo());
}

test "markSaved establishes a new clean baseline" {
    const blank = std.mem.zeroes([4]u8);
    var doc = try Document.init(std.testing.allocator, 1, 1, &blank);
    defer doc.deinit();
    _ = try doc.setPixel(0, 0, .{ 9, 8, 7, 6 });
    try std.testing.expect(doc.isDirty());
    doc.markSaved();
    try std.testing.expect(!doc.isDirty());
    try std.testing.expect(doc.undo());
    try std.testing.expect(doc.isDirty());
}
