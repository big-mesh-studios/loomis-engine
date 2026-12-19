# ADR 0003: In-house RHI over the GL/WebGL2 common subset first

Status: accepted for Phase 0.

## Context

Loomis must render its editor UI and both 2D and 3D games on native desktop and in browsers.
WebGL2 is the guaranteed browser baseline. The project also values a small build footprint and
a toolchain that is mostly just Zig. The author is new to Zig, so the first rendering layer
should be small enough to understand and debug.

The Zig ecosystem has several capable rendering projects, including bindings to Dawn or
wgpu-native, native GPU abstractions, and higher-level game libraries. Most are centred on
WebGPU, Vulkan, or a native-only API. Using one as the engine's rendering foundation would
either discard WebGL2 as a first-class target, require maintaining two very different renderer
stacks, or pull in a large C++/Rust binary dependency before the engine's content model is
settled.

## Decision

Build a small Loomis RHI over the common feature subset of OpenGL 3.3/GLES 3.0 and WebGL2.

- The first RHI exposes only what both can do reliably: shader programs, buffers, vertex
  arrays, RGBA textures, render targets (where needed), simple pipeline state, and draw calls.
  No compute, storage buffers, geometry shaders, or bindless resources in the baseline.
- Shared Zig code owns the draw-list format, batching, shaders, atlas handling, resource
  lifetime, and render pass ordering. A thin backend below it maps semantic calls to GL on
  native and to WebGL2 in the browser.
- Native windowing, input, and GL context creation use SDL3. SDL3 is not the renderer and its
  GPU API is not the first backend.
- Browser GL calls are supplied by the small JavaScript host shim. The shim is a transport,
  not a second renderer.
- Shaders have one shared body and a target-specific version/precision header. The content
  and material model never exposes GLSL directly, so a Vulkan/Metal/D3D12 backend can be
  added later.
- Do not adopt a general Zig rendering framework for v1. Small focused libraries can still be
  evaluated behind Loomis interfaces for importers, font shaping, audio, or math if they earn
  their footprint.

The Phase 0 platform spike is the first test of this decision: one UI app using the same
vertex format, shader, atlas, and input logic running natively and in WebGL2.

## Consequences

- There is no Rendering Framework to learn before understanding Loomis's own renderer.
- We own shader loading, state tracking, resource uploads, and later render-graph work. The
  initial surface is intentionally tiny.
- Advanced rendering features are limited until a modern native backend exists. That is
  acceptable while WebGL2 is the compatibility floor.
- Native builds need SDL3 and a GL loader. Browser builds need a checked-in JS shim. Neither
  requires Node or Cargo at runtime or in the engine build.
- If the in-house RHI becomes a maintenance burden, it is isolated behind a narrow interface
  and can be replaced or supplemented without changing scene documents, materials, or model
  nodes.
