# Loomis Phase 3 sandbox

A single ECS world rendered through the Loomis renderer on both WebGL2 and SDL3 + OpenGL 3.3.

- 2D domain: a 16x10 tile map plus five ECS-driven moving sprites through a `Camera2D`.
- 3D domain: indexed cube/pyramid meshes and a ground plane through a `Camera3D`, using
  quaternion transforms, optional `Scale3D`, a perspective camera, depth testing, a material
  tint, and directional lambert lighting with ambient fill.
- Keys `1` and `2` select the active 2D or 3D camera; Space or Enter toggles between them;
  Escape quits the native sandbox.
- The world is a normal ECS world: render components live on entities, animation runs as ECS
  systems in a schedule, and render extraction reads the active camera entity from a resource.
- A small screen-space overlay draws a panel, the active domain title, and control hints using
  the font atlas loaded from the runtime pack and the same RHI batch path as the scene.

## Build and run

```sh
# Browser
zig build sandbox-web
python3 -m http.server 8767 --bind 127.0.0.1 --directory zig-out/sandbox-web
# open http://127.0.0.1:8767/index.html and press 1 / 2

# Native
zig build sandbox-native -Dsdl3-prefix=/path/to/sdl3
./zig-out/loomis_sandbox_native
```

The host shims are still separate from the Phase 0 spike hosts; promoting their common GL
table into the engine platform layer is a cleanup for the next Phase 3 slice.

## What this slice proves

- Engine math (`src/render/math.zig`), RHI (`src/render/rhi.zig`), ECS render components, and
  scene extraction (`src/render/scene_renderer.zig`) run unchanged in both hosts.
- 2D and 3D are separate render domains selected by camera components and layer masks, while
  sharing one GPU submission path.
- Runtime 3D orientation is quaternion-based; Euler angles are not stored in `Transform3D`.
  Scale is an optional separate `Scale3D` component. Shear can later follow the same pattern.
- The browser host renders without DOM widgets; the native host uses SDL3 for windowing,
  input, and the OpenGL 3.3 context. No Vulkan context is required.
- Runtime startup authors a cooked asset pack containing the tile atlas, font atlas, and
  cube/plane/pyramid meshes, encodes/decodes it, then uploads only the decoded assets to the GPU.

## Not in this slice yet

On-disk/network pack delivery into the sandbox (the source cooker builds packs; the sandbox still
authors and decodes its pack in memory), audio, a reusable retained/in-game UI and richer text
layout, textured/skinned mesh materials, shadows, frustum culling, sprite/tile batching
optimisation, voxel and SDF chunk meshing, and the dual-grid tile representation. Those arrive in subsequent Phase 3/6 slices.
