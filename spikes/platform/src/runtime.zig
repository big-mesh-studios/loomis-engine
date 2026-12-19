//! The platform-independent part of the Phase 0 app. Both hosts own one `Runtime` and call
//! these methods from their event loops or exported wasm entry points.

const app_mod = @import("app.zig");
const gl = @import("gl_api.zig");
const rhi = @import("rhi.zig");

pub const Runtime = struct {
    app: app_mod.App = undefined,
    renderer: rhi.Renderer = .{},

    pub fn init(self: *Runtime, width: i32, height: i32, platform: app_mod.Platform) void {
        self.app = app_mod.App.init(width, height, platform);
        self.renderer.init() catch {
            gl.log("loomis: renderer initialisation failed; frames will only clear the canvas");
        };
    }

    pub fn resize(self: *Runtime, width: i32, height: i32) void {
        self.app.resize(width, height);
    }

    pub fn pointerMove(self: *Runtime, x: f32, y: f32) void {
        self.app.pointerMove(x, y);
    }

    pub fn pointerDown(self: *Runtime, x: f32, y: f32) void {
        self.app.pointerDown(x, y);
    }

    pub fn pointerUp(self: *Runtime, x: f32, y: f32) void {
        self.app.pointerUp(x, y);
    }

    pub fn charInput(self: *Runtime, code_point: u32) void {
        self.app.charInput(code_point);
    }

    pub fn specialKey(self: *Runtime, key: app_mod.SpecialKey) void {
        self.app.specialKey(key);
    }

    pub fn frame(self: *Runtime) void {
        const vertices = self.app.render();
        self.renderer.draw(
            self.app.width,
            self.app.height,
            self.app.draw_list.clear_color,
            vertices,
        );
    }
};
