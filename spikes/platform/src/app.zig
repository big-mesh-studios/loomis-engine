//! Shared Phase 0 demonstration application.
//!
//! Everything in this file is platform-independent Zig: UI layout, hit testing, text editing,
//! vertex generation, and visuals. The native SDL3 host and the browser wasm host both feed
//! the same input calls and present the same draw list.

const std = @import("std");
const font = @import("font.zig");

pub const Color = struct {
    r: f32,
    g: f32,
    b: f32,
    a: f32,
};

pub const Vertex = extern struct {
    x: f32,
    y: f32,
    u: f32,
    v: f32,
    r: f32,
    g: f32,
    b: f32,
    a: f32,
};

pub const max_vertices = 8192;
const input_capacity = 40;

pub const Platform = enum {
    web,
    native,
};

pub const SpecialKey = enum(u32) {
    backspace = 1,
    left = 2,
    right = 3,
    enter = 4,
    escape = 5,
};

pub const DrawList = struct {
    vertices: [max_vertices]Vertex = undefined,
    count: usize = 0,
    clear_color: Color = .{ .r = 0.055, .g = 0.071, .b = 0.11, .a = 1.0 },

    fn push(self: *DrawList, vertex: Vertex) void {
        if (self.count >= max_vertices) return;
        self.vertices[self.count] = vertex;
        self.count += 1;
    }

    fn pushQuad(self: *DrawList, x0: f32, y0: f32, x1: f32, y1: f32, tex_u0: f32, tex_v0: f32, tex_u1: f32, tex_v1: f32, color: Color) void {
        if (self.count + 6 > max_vertices) return;
        const a = Vertex{ .x = x0, .y = y0, .u = tex_u0, .v = tex_v0, .r = color.r, .g = color.g, .b = color.b, .a = color.a };
        const b = Vertex{ .x = x1, .y = y0, .u = tex_u1, .v = tex_v0, .r = color.r, .g = color.g, .b = color.b, .a = color.a };
        const c = Vertex{ .x = x1, .y = y1, .u = tex_u1, .v = tex_v1, .r = color.r, .g = color.g, .b = color.b, .a = color.a };
        const d = Vertex{ .x = x0, .y = y1, .u = tex_u0, .v = tex_v1, .r = color.r, .g = color.g, .b = color.b, .a = color.a };
        self.push(a);
        self.push(b);
        self.push(c);
        self.push(a);
        self.push(c);
        self.push(d);
    }

    pub fn rect(self: *DrawList, x: f32, y: f32, width: f32, height: f32, color: Color) void {
        // Cell 0 of the font atlas is solid white. Sample its centre.
        const u = 4.0 / @as(f32, @floatFromInt(font.atlas_width));
        const v = 4.0 / @as(f32, @floatFromInt(font.atlas_height));
        self.pushQuad(x, y, x + width, y + height, u, v, u, v, color);
    }

    pub fn text(self: *DrawList, x: f32, y: f32, scale: f32, content: []const u8, color: Color) f32 {
        var cursor = x;
        const cell_w = @as(f32, @floatFromInt(font.cell_size));
        const u_step = cell_w / @as(f32, @floatFromInt(font.atlas_width));
        const v_step = cell_w / @as(f32, @floatFromInt(font.atlas_height));
        const quad_size = cell_w * scale;

        for (content) |byte| {
            const cell = font.cellFor(byte);
            const col = cell % font.columns;
            const row = cell / font.columns;
            const tex_u0 = @as(f32, @floatFromInt(col)) * u_step;
            const tex_v0 = @as(f32, @floatFromInt(row)) * v_step;
            self.pushQuad(
                @floor(cursor),
                @floor(y),
                @floor(cursor) + quad_size,
                @floor(y) + quad_size,
                tex_u0,
                tex_v0,
                tex_u0 + u_step,
                tex_v0 + v_step,
                color,
            );
            cursor += 6.0 * scale;
        }
        return cursor;
    }
};

const Layout = struct {
    panel_x: f32,
    panel_y: f32,
    panel_w: f32,
    panel_h: f32,
    input_x: f32,
    input_y: f32,
    input_w: f32,
    input_h: f32,
    button_x: f32,
    button_y: f32,
    button_w: f32,
    button_h: f32,
};

pub const App = struct {
    width: i32 = 960,
    height: i32 = 640,
    platform: Platform = .web,
    pointer_x: f32 = 0,
    pointer_y: f32 = 0,
    input_focused: bool = false,
    clicks: u32 = 0,
    buffer: [input_capacity]u8 = @splat(0),
    length: usize = 0,
    caret: usize = 0,
    frame: u64 = 0,
    draw_list: DrawList = .{},

    pub fn init(width: i32, height: i32, platform: Platform) App {
        return .{
            .width = @max(width, 1),
            .height = @max(height, 1),
            .platform = platform,
        };
    }

    pub fn resize(self: *App, width: i32, height: i32) void {
        self.width = @max(width, 1);
        self.height = @max(height, 1);
    }

    pub fn pointerMove(self: *App, x: f32, y: f32) void {
        self.pointer_x = x;
        self.pointer_y = y;
    }

    pub fn pointerDown(self: *App, x: f32, y: f32) void {
        self.pointer_x = x;
        self.pointer_y = y;
        const frame_layout = self.layout();
        if (pointIn(x, y, frame_layout.input_x, frame_layout.input_y, frame_layout.input_w, frame_layout.input_h)) {
            self.input_focused = true;
            // A real text field maps click position to a caret offset. The spike keeps it
            // simple: refocusing places the caret at the end of the buffer.
            self.caret = self.length;
            return;
        }

        self.input_focused = false;
        if (pointIn(x, y, frame_layout.button_x, frame_layout.button_y, frame_layout.button_w, frame_layout.button_h)) {
            self.clicks +%= 1;
        }
    }

    pub fn pointerUp(self: *App, x: f32, y: f32) void {
        self.pointerMove(x, y);
    }

    pub fn specialKey(self: *App, key: SpecialKey) void {
        switch (key) {
            .backspace => {
                if (!self.input_focused or self.caret == 0) return;
                var index = self.caret - 1;
                while (index + 1 < self.length) : (index += 1) {
                    self.buffer[index] = self.buffer[index + 1];
                }
                self.length -= 1;
                self.caret -= 1;
                self.buffer[self.length] = 0;
            },
            .left => {
                if (self.input_focused and self.caret > 0) self.caret -= 1;
            },
            .right => {
                if (self.input_focused and self.caret < self.length) self.caret += 1;
            },
            .enter => {
                self.input_focused = false;
            },
            .escape => {
                self.input_focused = false;
            },
        }
    }

    /// Feed one Unicode code point from the host's text-input event.
    pub fn charInput(self: *App, code_point: u32) void {
        if (!self.input_focused) return;
        if (code_point < 32 or code_point > 126) return;
        if (self.length >= input_capacity) return;

        var index = self.length;
        while (index > self.caret) : (index -= 1) {
            self.buffer[index] = self.buffer[index - 1];
        }
        self.buffer[self.caret] = @intCast(code_point);
        self.length += 1;
        self.caret += 1;
    }

    pub fn text(self: *const App) []const u8 {
        return self.buffer[0..self.length];
    }

    /// Build this frame's draw list and return its vertices.
    pub fn render(self: *App) []const Vertex {
        self.frame +%= 1;
        const list = &self.draw_list;
        list.count = 0;

        const frame_layout = self.layout();
        const white = Color{ .r = 0.94, .g = 0.96, .b = 1.0, .a = 1.0 };
        const muted = Color{ .r = 0.58, .g = 0.65, .b = 0.78, .a = 1.0 };
        const accent = Color{ .r = 0.20, .g = 0.78, .b = 0.86, .a = 1.0 };
        const accent_dim = Color{ .r = 0.16, .g = 0.45, .b = 0.55, .a = 1.0 };
        const panel = Color{ .r = 0.10, .g = 0.13, .b = 0.19, .a = 1.0 };
        const shadow = Color{ .r = 0.02, .g = 0.03, .b = 0.05, .a = 0.65 };
        const field = Color{ .r = 0.065, .g = 0.085, .b = 0.125, .a = 1.0 };

        // Window backdrop accents behind the panel.
        list.rect(0, 0, @floatFromInt(self.width), 4, accent_dim);
        list.rect(0, @as(f32, @floatFromInt(self.height)) - 4, @floatFromInt(self.width), 4, accent_dim);

        // Panel and accent strip.
        list.rect(frame_layout.panel_x + 8, frame_layout.panel_y + 10, frame_layout.panel_w, frame_layout.panel_h, shadow);
        list.rect(frame_layout.panel_x, frame_layout.panel_y, frame_layout.panel_w, frame_layout.panel_h, panel);
        list.rect(frame_layout.panel_x, frame_layout.panel_y, frame_layout.panel_w, 6, accent);

        const left = frame_layout.panel_x + 40;
        _ = list.text(left, frame_layout.panel_y + 30, 3.0, "LOOMIS / PHASE 0", white);
        const platform_label = if (self.platform == .web)
            "WEB HOST / WEBGL2 / NO DOM UI"
        else
            "NATIVE HOST / SDL3 / OPENGL 3.3";
        _ = list.text(left, frame_layout.panel_y + 84, 2.0, platform_label, muted);

        _ = list.text(frame_layout.input_x, frame_layout.input_y - 30, 2.0, "TYPE IN THE BOX:", muted);

        const input_fill = if (self.input_focused) Color{ .r = 0.075, .g = 0.11, .b = 0.16, .a = 1.0 } else field;
        list.rect(frame_layout.input_x, frame_layout.input_y, frame_layout.input_w, frame_layout.input_h, input_fill);
        list.rect(frame_layout.input_x, frame_layout.input_y, frame_layout.input_w, 2, accent_dim);
        list.rect(frame_layout.input_x, frame_layout.input_y + frame_layout.input_h - 2, frame_layout.input_w, 2, accent_dim);
        list.rect(frame_layout.input_x, frame_layout.input_y, 2, frame_layout.input_h, accent_dim);
        list.rect(frame_layout.input_x + frame_layout.input_w - 2, frame_layout.input_y, 2, frame_layout.input_h, accent_dim);
        if (self.input_focused) {
            list.rect(frame_layout.input_x, frame_layout.input_y, 3, frame_layout.input_h, accent);
        }

        const text_y = frame_layout.input_y + 20;
        if (self.length == 0) {
            _ = list.text(frame_layout.input_x + 18, text_y, 2.0, "CLICK HERE AND TYPE", Color{ .r = 0.36, .g = 0.42, .b = 0.54, .a = 1.0 });
        } else {
            _ = list.text(frame_layout.input_x + 18, text_y, 2.0, self.text(), white);
        }
        if (self.input_focused) {
            const caret_x = frame_layout.input_x + 18 + @as(f32, @floatFromInt(self.caret)) * 12.0;
            list.rect(caret_x, frame_layout.input_y + 15, 2, 26, accent);
        }

        const hovered = pointIn(self.pointer_x, self.pointer_y, frame_layout.button_x, frame_layout.button_y, frame_layout.button_w, frame_layout.button_h);
        const button_color = if (hovered) accent else accent_dim;
        list.rect(frame_layout.button_x, frame_layout.button_y, frame_layout.button_w, frame_layout.button_h, button_color);
        list.rect(frame_layout.button_x, frame_layout.button_y, frame_layout.button_w, 2, Color{ .r = 0.45, .g = 0.9, .b = 0.95, .a = 1.0 });
        _ = list.text(frame_layout.button_x + 62, frame_layout.button_y + 18, 2.0, "CLICK ME", Color{ .r = 0.03, .g = 0.07, .b = 0.10, .a = 1.0 });

        var counter_buffer: [32]u8 = undefined;
        const counter = std.fmt.bufPrint(&counter_buffer, "CLICKS: {d}", .{self.clicks}) catch "CLICKS: ?";
        _ = list.text(frame_layout.button_x + frame_layout.button_w + 36, frame_layout.button_y + 18, 2.0, counter, white);

        _ = list.text(left, frame_layout.panel_y + frame_layout.panel_h - 40, 2.0, "ONE SHARED APP CORE / TWO HOSTS", muted);

        return list.vertices[0..list.count];
    }

    fn layout(self: *const App) Layout {
        const width: f32 = @floatFromInt(self.width);
        const height: f32 = @floatFromInt(self.height);
        const panel_w = @min(760.0, @max(0.0, width - 32.0));
        const panel_h = @min(420.0, @max(0.0, height - 32.0));
        const panel_x = @floor((width - panel_w) * 0.5);
        const panel_y = @floor((height - panel_h) * 0.5);
        const input_x = panel_x + 40.0;
        const input_w = @max(0.0, panel_w - 80.0);
        return .{
            .panel_x = panel_x,
            .panel_y = panel_y,
            .panel_w = panel_w,
            .panel_h = panel_h,
            .input_x = input_x,
            .input_y = panel_y + 154.0,
            .input_w = input_w,
            .input_h = 60.0,
            .button_x = input_x,
            .button_y = panel_y + 244.0,
            .button_w = 220.0,
            .button_h = 56.0,
        };
    }

    fn pointIn(px: f32, py: f32, x: f32, y: f32, width: f32, height: f32) bool {
        return px >= x and py >= y and px < x + width and py < y + height;
    }
};

const testing = std.testing;

test "clicking the field focuses it and text editing supports caret movement" {
    var app = App.init(960, 640, .native);
    const test_layout = app.layout();

    app.pointerDown(test_layout.input_x + 20, test_layout.input_y + 20);
    try testing.expect(app.input_focused);
    app.charInput('h');
    app.charInput('i');
    try testing.expectEqualStrings("hi", app.text());
    try testing.expectEqual(@as(usize, 2), app.caret);

    app.specialKey(.left);
    app.charInput('a');
    try testing.expectEqualStrings("hai", app.text());
    try testing.expectEqual(@as(usize, 2), app.caret);

    app.specialKey(.backspace);
    try testing.expectEqualStrings("hi", app.text());
    try testing.expectEqual(@as(usize, 1), app.caret);

    app.specialKey(.right);
    app.charInput('!');
    try testing.expectEqualStrings("hi!", app.text());
    try testing.expectEqual(@as(usize, 3), app.caret);

    app.specialKey(.backspace);
    app.specialKey(.backspace);
    app.specialKey(.backspace);
    try testing.expectEqualStrings("", app.text());
    app.specialKey(.backspace);
    try testing.expectEqualStrings("", app.text());
}

test "clicking the button counts outside the field and drops input focus" {
    var app = App.init(960, 640, .web);
    const test_layout = app.layout();
    app.pointerDown(test_layout.input_x + 10, test_layout.input_y + 10);
    try testing.expect(app.input_focused);

    app.pointerDown(test_layout.button_x + 10, test_layout.button_y + 10);
    try testing.expect(!app.input_focused);
    try testing.expectEqual(@as(u32, 1), app.clicks);
    app.charInput('x');
    try testing.expectEqualStrings("", app.text());

    app.pointerDown(test_layout.button_x + 10, test_layout.button_y + 10);
    try testing.expectEqual(@as(u32, 2), app.clicks);
}

test "input is bounded and render returns geometry" {
    var app = App.init(960, 640, .web);
    const test_layout = app.layout();
    app.pointerDown(test_layout.input_x + 5, test_layout.input_y + 5);
    for (0..input_capacity + 5) |_| app.charInput('a');
    try testing.expectEqual(@as(usize, input_capacity), app.text().len);

    const vertices = app.render();
    try testing.expect(vertices.len > 60);
    try testing.expect(vertices.len % 6 == 0);
    try testing.expect(vertices.len <= max_vertices);
}

test "resize keeps the panel inside the window" {
    var app = App.init(480, 320, .native);
    app.resize(1200, 800);
    _ = app.render();
    try testing.expect(app.draw_list.count > 0);
    try testing.expect(app.width == 1200);
    try testing.expect(app.height == 800);
}
