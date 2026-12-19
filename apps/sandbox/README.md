# Loomis Phase 3 sandbox

A single ECS world rendered through the Loomis renderer on both WebGL2 and SDL3 + OpenGL 3.3.

- 2D domain: a small tile game — a 16x10 map, WASD-controlled player with tile collision,
  three cyan collectible gems, score/won state, reset, and five ambient moving sprites through
  a `Camera2D`.
- 3D domain: indexed cube/pyramid meshes and a ground plane through an orbit/zoom `Camera3D`, using
  quaternion transforms, optional `Scale3D` (including script-driven scale changes), a
  perspective camera, depth testing, a material tint, and directional lambert lighting with
  ambient fill.
- Keys `1` and `2` select the active 2D or 3D camera; Space or Enter toggles between them;
  Escape quits the native sandbox. In 2D, WASD moves the player (water and stone tiles block
  movement). Collect all three cyan gems to win; `R` resets the player, gems, and score.
  In 3D, arrow keys orbit the camera and Q/E zoom. Held-key state is tracked on both native and
  web hosts.
- The world is a normal ECS world: render components live on entities, animation runs as ECS
  systems in a schedule, and render extraction reads the active camera entity from a resource.
- A small screen-space overlay draws a panel, the active domain title, and control hints using
  the font atlas loaded from the runtime pack and the same RHI batch path as the scene.
- `assets/blip.ogg` is decoded at cook time into PCM in the pack. Camera switches play the
  sound through SDL3 audio natively or WebAudio in the browser; missing native audio devices
  leave the app running silently.
- Project scripts are cooked into the runtime pack by name. The sandbox loads `player.luau` and
  `bobber.luau` into separate Luau contexts and attaches them through `ScriptComponent`:
  the player entity runs the player/camera script, while the ground and 3D objects run the bobber
  script to demonstrate multiple script instances. Script modules may define
  `on_start(entity)`, `on_frame(dt)` (once per script context per frame), `update(entity, dt)`
  (per script entity), and `on_destroy(entity)`. The HUD shows `/ LUAU` when script contexts are
  active.
- Project modules: any manifest `script = name = scripts/...` entry can be loaded by scripts
  with Luau's global `require("name")` (leading `./` and `.luau` are accepted; nested names use
  `/`). Modules are cached per script VM instance, cyclic dependencies are diagnosed, and
  reloading a module-only entry reloads live script instances so they pick up the new module.
- Hot reload: native builds poll every packed script/module in the project `scripts/` directory;
  browser builds poll `scripts/<name>.luau` for every packed script/module (relative to the page,
  or override the folder with `?scriptBase=...`; add `?hot=0` to disable). Watchers poll with
  `no-store` every 500 ms and quietly disable watching if files are unavailable. New source is
  compile-checked before touching a VM. Existing entities/components stay; if the new script
  defines `on_save_state(entity)` / `on_load_state(state, entity)`, the old instance returns a
  Lua value that is passed directly to the new generation in the same VM (`on_start` is skipped).
  Scripts without `on_load_state` fall back to a fresh `on_start`. Failed compiles keep the
  previous callbacks/module source active until the file changes to valid source. Browser builds
  without the optional Luau VM module still fall back to built-in player/camera systems.
- The direct Luau API now includes `loomis.find(name)`, `get/set_position2d`, `get/set_position3d`,
  and `play_sound(0, volume, loop)` over named entities (`player`, `camera_2d`, `camera_3d`,
  `gem_0..2`, `ground`, `object_0..3`), generic reflected scalar fields via
  `get_field(entity, "sandbox.Player2D", "speed")` / `set_field(...)`, multi-component queries via
  `query("sandbox.Collectible", "render.Sprite")`, `is_alive(entity)`, and a frame-scoped command
  buffer: `spawn()` returns a reserved handle, `insert(entity, component)` adds a
  zero-initialised component, `remove`/`despawn` queue removals, and `set_field`/position setters
  queue mutations. Composite float fields (positions, colours, sizes, rotations, UV rects) are
  read as tables via `get_vector(entity, component, field)` and queued with
  `set_vector(entity, component, field, values)`. The optional 3D scale component has dedicated
  accessors: `get_scale3d(entity)` returns `x, y, z` or `nil`, and `set_scale3d(entity, s)` or
  `set_scale3d(entity, x, y, z)` queues the write and creates `render.Scale3D` when missing.
  Commands apply in script order at the frame boundary, so systems and rendering see one
  consistent post-command state. Reads and queries during the update see pre-command state;
  populated components are written with follow-up `set_field`/`set_vector`/position calls.
  Typings are generated from `src/scripting/typings.zig`.
- Per-entity script instances: each entity with a script component runs in its own Luau VM, so
  module locals, coroutines, subscriptions, and timers are isolated per entity. `on_start` and
  `on_destroy` run for the entity; `update(entity, dt)` runs per frame; `on_frame(dt)` runs once
  per script instance. Optional `on_save_state(entity)` / `on_load_state(state, entity)` hooks
  preserve live Lua values across hot reload without JSON serialization.
- Script safeguards: each context has default guards of 100,000 VM safepoints, 100 ms wall time
  per callback entry, and a 16 MiB memory budget. `Runtime.setScriptBudget(checks, seconds)` and
  `Runtime.setScriptMemoryBudget(bytes)` configure them (zero disables a limit). Violations log
  tracebacks/budget diagnostics and leave the world running.
- Deterministic fixed-step replay: append `?fixedStep=0.0166666667&fixedFrames=120` to the
  browser URL (or pass `--fixed-step=... --fixed-frames=...` to the native host) to run a fixed
  schedule; `tests/luau/fixed_step_parity.luau` verifies native/browser agreement.
- Scheduling and events: `loomis.time()` and `loomis.dt()` expose simulation time.
  `loomis.start(fn, ...)` launches a host-resumed coroutine; `loomis.wait(seconds)` yields it
  until a future frame, `loomis.after(seconds, fn)` runs a callback once, `loomis.every(seconds,
  fn)` repeats, and `loomis.cancel(handle)` stops a coroutine/timer. Named events use
  `loomis.emit(name, value?)`, `loomis.on(name, callback)`, and `loomis.off(subscription)`;
  payloads may be nil, numbers, booleans, or strings. Events emitted during a frame are delivered
  after script updates, handlers receive the event payload, and handler emissions are queued for
  the next frame. Gameplay collection emits `collected` (points number) and `game_won` (no
  payload) for scripts to observe.
- Runaway-loop guards: each script entry (lifecycle callback, event handler, or coroutine resume)
  is bounded by default to 100,000 VM safepoints and 100 ms wall time. Exceeding either raises a
  catchable script error containing a traceback with the real script name (for example
  `player.luau` or `bobber.luau`); the failed entry is aborted while the runtime keeps going and
  guards reset for the next entry. `Runtime.setScriptBudget(checks, seconds)` configures the
  budgets for all loaded contexts and future hot reloads; zero disables either limit. Browser
  and native hosts log these diagnostics without killing the app.
- Optional `render.Shear3D` component: entities without it are unskewed; otherwise its `shear`
  field (`{ xy, xz, yx, yz, zx, zy }`) is composed as `T * R * Shear * Scale` after `Scale3D`.
  Scripts can add it with `loomis.insert(entity, "render.Shear3D")` and animate it with
  `loomis.set_vector(entity, "render.Shear3D", "shear", { ...6 values... })` for cheap jelly
  deformation; it remains a separate optional component, never part of `Transform3D`.
- Mesh entries in `loomis.project` accept cook-time import options for models authored in other
  units or at the wrong size: `mesh = crate = assets/crate.stl | scale = 0.001` bakes a uniform
  factor into positions, and `mesh = hero = assets/hero.obj | fit = 1.75` scales the longest
  bounding-box axis to the requested metre size before packing. Runtime `Scale3D` remains
  available for per-entity adjustments.
- Browser builds with the optional Emscripten flags load a separately compiled Luau VM module
  (`luau_web.mjs`) and drive the same `player.luau` script through JS closures that call the Zig
  engine exports directly. Without the module, the browser falls back to built-in systems.
- `zig build luau-types` builds `loomis-luau-types`; run it with an output path such as
  `./zig-out/bin/loomis-luau-types apps/sandbox/project/.loomis/generated/loomis.d.luau` to
  generate LuaLS/Luau-LSP definitions for the direct `loomis.*` API. Generated files are ignored.

## Build and run

```sh
# Cook only
zig build sandbox-cook

# Browser (with Luau VM; omit the optional flags to build the built-in-system fallback).
# The wasm Luau static libraries must be compiled with -fexceptions so errors/pcall work.
# This also installs project scripts under zig-out/sandbox-web/scripts/ for hot reload.
zig build sandbox-web -Demxx=$HOME/emsdk/upstream/emscripten/em++ \
  -Dluau-prefix=$HOME/.local/share/luau/0.751 \
  -Dluau-wasm-lib=$HOME/.local/share/luau/0.751-wasm/lib
python3 -m http.server 8767 --bind 127.0.0.1 --directory zig-out/sandbox-web
# open http://127.0.0.1:8767/index.html and press 1 / 2
# Edit zig-out/sandbox-web/scripts/player.luau to see browser hot reload.
# Or serve the repo root and point at the authored scripts:
#   python3 -m http.server 8767 --bind 127.0.0.1
#   open http://127.0.0.1:8767/zig-out/sandbox-web/index.html?scriptBase=../../apps/sandbox/project/scripts/

# Native (default pack path: zig-out/sandbox-project/sandbox.pack)
zig build sandbox-native -Dsdl3-prefix=/path/to/sdl3 -Dluau-prefix=$HOME/.local/share/luau/0.751
./zig-out/loomis_sandbox_native
# optional arguments: [pack-path] [script-path]
./zig-out/loomis_sandbox_native path/to/another.pack path/to/player.luau
```

The engine web host (`platform/web/host.js`) and native GL/audio bindings (`platform/native*.zig`)
now live under `platform/`. The Phase 0 spike keeps its historical standalone copies.

## What this slice proves

- Engine math (`src/render/math.zig`), RHI (`src/render/rhi.zig`), ECS render components, and
  scene extraction (`src/render/scene_renderer.zig`) run unchanged in both hosts.
- 2D and 3D are separate render domains selected by camera components and layer masks, while
  sharing one GPU submission path.
- Runtime 3D orientation is quaternion-based; Euler angles are not stored in `Transform3D`.
  Scale is an optional separate `Scale3D` component, and imported meshes can bake import-time
  `scale`/`fit` sizing from the project manifest. Shear can later follow the same pattern.
- The browser host renders without DOM widgets; the native host uses SDL3 for windowing,
  input, audio, and the OpenGL 3.3 context. No Vulkan context is required.
- `project/loomis.project` is the authored project folder. `zig build sandbox-cook` (also a
  dependency of both sandbox builds) cooks its PPM/PGM/OBJ sources through `loomis-assetc` into
  a runtime pack. Native reads the pack file from disk; the browser fetches `sandbox.pack` and
  passes the bytes into wasm. Runtime startup decodes that pack and uploads its assets.

## Not in this slice yet

Streamed/chunked pack delivery and runtime file watching, scene documents in the project
manifest, OGG streaming/music control, native voice mixing, a reusable retained/in-game UI and
richer text layout, textured/skinned mesh materials, shadows, sprite/tile batching optimisation,
voxel and SDF chunk meshing, and the dual-grid tile representation. Those arrive in subsequent Phase 3/6 slices.
