//! Shared native host bindings for Loomis apps: OpenGL wrappers and SDL3 audio.

pub const gl = @import("native_gl.zig");
pub const audio = @import("native_audio.zig");
