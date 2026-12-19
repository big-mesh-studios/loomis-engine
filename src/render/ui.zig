//! Immediate screen-space overlay renderer for text and rectangles.
//!
//! This is intentionally separate from the retained-mode editor plans; it is a small game/
//! debug overlay built on the same RHI batch path and font atlas.

const std = @import("std");
const rhi = @import("rhi.zig");
const types = @import("types.zig");
const math = @import("math.zig");
const font = @import("font.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Vertex = types.Vertex;
const Color = types.Color;
const TextureHandle = types.TextureHandle;

pub const UiRenderer = struct {
    allocator: Allocator,
    renderer: *rhi.Renderer,
    font_texture: TextureHandle,
    scratch: ArrayList(Vertex) = .empty,

    pub fn init(allocator: Allocator, renderer: *rhi.Renderer, font_texture: TextureHandle) UiRenderer {
        return .{ .allocator = allocator, .renderer = renderer, .font_texture = font_texture };
    }

    pub fn deinit(self: *UiRenderer) void {
        self.scratch.deinit(self.allocator);
        self.* = undefined;
    }

    fn projection(width: i32, height: i32) math.Mat4 {
        return math.ortho(0, @floatFromInt(@max(width, 1)), @floatFromInt(@max(height, 1)), 0, -1, 1);
    }

    pub fn drawRect(self: *UiRenderer, width: i32, height: i32, x: f32, y: f32, rectangle_width: f32, rectangle_height: f32, color: Color) void {
        self.scratch.clearRetainingCapacity();
        self.pushQuad(x, y, x + rectangle_width, y + rectangle_height, 0.5, 0.5, 0.5, 0.5, color) catch return;
        self.renderer.drawBatch(self.scratch.items, self.renderer.solidTexture(), projection(width, height), false);
        self.scratch.clearRetainingCapacity();
    }

    pub fn drawText(self: *UiRenderer, width: i32, height: i32, x: f32, y: f32, scale: f32, content: []const u8, color: Color) void {
        self.scratch.clearRetainingCapacity();
        var cursor = x;
        const cell_size: f32 = @floatFromInt(font.cell_size);
        const u_step = cell_size / @as(f32, @floatFromInt(font.atlas_width));
        const v_step = cell_size / @as(f32, @floatFromInt(font.atlas_height));
        const glyph_size = cell_size * scale;
        for (content) |byte| {
            const cell = font.cellFor(byte);
            const column = cell % font.columns;
            const row = cell / font.columns;
            const tex_u0 = @as(f32, @floatFromInt(column)) * u_step;
            const tex_v0 = @as(f32, @floatFromInt(row)) * v_step;
            self.pushQuad(
                @floor(cursor),
                @floor(y),
                @floor(cursor) + glyph_size,
                @floor(y) + glyph_size,
                tex_u0,
                tex_v0,
                tex_u0 + u_step,
                tex_v0 + v_step,
                color,
            ) catch return;
            cursor += 6.0 * scale;
        }
        self.renderer.drawBatch(self.scratch.items, self.font_texture, projection(width, height), false);
        self.scratch.clearRetainingCapacity();
    }

    fn pushQuad(self: *UiRenderer, x0: f32, y0: f32, x1: f32, y1: f32, tex_u0: f32, tex_v0: f32, tex_u1: f32, tex_v1: f32, color: Color) !void {
        const corners = [4][2]f32{ .{ x0, y0 }, .{ x1, y0 }, .{ x1, y1 }, .{ x0, y1 } };
        const uvs = [4][2]f32{ .{ tex_u0, tex_v0 }, .{ tex_u1, tex_v0 }, .{ tex_u1, tex_v1 }, .{ tex_u0, tex_v1 } };
        const order = [6]usize{ 0, 1, 2, 0, 2, 3 };
        for (order) |index| {
            try self.scratch.append(self.allocator, .{
                .position = .{ corners[index][0], corners[index][1], 0 },
                .normal = .{ 0, 0, 1 },
                .uv = uvs[index],
                .color = color,
            });
        }
    }
};
