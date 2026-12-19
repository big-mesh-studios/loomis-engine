# Loomis engine plan

Status: agreed working plan. This is a direction document and delivery checklist, not a
promise of dates. Update it when a gate is met or a decision below is superseded by an ADR.

## Confirmed assumptions

- **WebGL2 works everywhere; modern native backends are accelerators.** The first renderer
  targets the common subset available through WebGL2 and desktop OpenGL/GLES. Vulkan, Metal,
  and D3D12 class backends come before a production 1.0 release.
- **No DOM UI permits a nonvisual browser host.** A small JavaScript shim supplies the canvas,
  WebGL2 context, events, files, clipboard, storage, workers, and audio. It does not draw
  widgets. A hidden input may be used where browser IME requires one.
- **Mesh-only 3D needs automatic slicing later.** Large meshes should eventually be split into
  spatially bounded render chunks so culling, uploads, and LOD behave more like voxel/SDF
  chunks. This is a later rendering optimisation, not a requirement for the geometry
  interfaces or the first mesh renderer.

## What the reference projects contribute

The references are sources of working ideas, not architectures to port.

- `online-quote-beta/apps/online-quote` stores model edits as sparse component changes keyed
  by stable model-node paths and reapplies them over a regenerated parametric tree. Its
  reactive layer delivers updates; the override semantics do not depend on reactivity.
  Loomis keeps the stable-address and override model and starts with explicit invalidation and
  ECS change ticks.
- `big-mesh-studios/apps/voxelscape` and `.../spacescape` both render through WebGL2 and
  produce voxel/SDF geometry as chunks before the render pass. Useful patterns are bounded
  uploads, cancellation, worker jobs, padding between chunks, Surface Nets, and optional
  Dual Contouring/QEF for sharp SDF features. The TypeScript/Three.js structure does not
  carry over.
- `spacescape`'s Luau integration places the VM behind a command bridge, schedules
  coroutines within host-owned budgets, and pins one VM version. Loomis uses the same
  boundary.

## The central design: three layers

The scene tree a user edits and the ECS world a game runs are separate representations.

```text
Project document                         Runtime
────────────────                         ───────
Scene nodes, model instances,     expand     Runtime ECS world
stable IDs, parameter values  ────────────▶  entities + components
definition references, overrides             │
                                             ▼
                                       Game systems + Luau
                                             │
                                             ▼
                                       Render extraction
                                             │
                              ┌──────────────┴──────────────┐
                              ▼                             ▼
                       2D render domain              3D render domain
                       Camera2D + layers             Camera3D + layers
                              │                             │
                              └─────────── RHI ─────────────┘
```

1. **The project document is authoritative for authored state.** It contains scene nodes,
   model definitions, instances, parameter values, overrides, scripts, and asset references.
   It uses persistent IDs and the same component schemas as runtime, but it is not an ECS
   world.
2. **Expansion produces a resolved scene, then reconciles it into ECS.** Each resolved node
   has a stable address and normally becomes one runtime entity with generated hierarchy and
   components. The editor tree is a view of the document with resolved instances expanded.
   Runtime `Parent`/`Children` relationships exist for systems; mutating a runtime entity does
   not edit the document.
3. **Play mode starts from a fresh runtime world.** Gameplay changes do not leak into the
   authored scene. Play-in-editor runs a forked world and discards it on stop unless the user
   explicitly applies something back.

This prevents the usual conflict between a node tree and an ECS: the tree is an authoring
interface; ECS ownership, queries, and scheduling belong to the live game.

## Parametric model system

A **model definition** owns parameters and semantically named child slots. A **model
instance** references a definition, supplies parameter values, and owns an override tree.
Plain scene nodes are edited directly. Instances generate resolved children, which may
include nested instances.

### Changes and overrides

- Parameter changes regenerate the unmodified result first.
- Overrides are applied afterward by stable target address: child slot, nested instance,
  component, and field.
- Values are generally **absolute overrides**, not deltas. Regenerating a wall with a new
  width does not alter an overridden window material or local transform unless that field is
  explicitly designed as an offset.
- A parent change never erases overrides. If a target disappears or changes type, the
  override remains stored but inactive, with a diagnostic and ways to remove or rebind it.
- Children added to an instance are stored outside the generated tree and anchored to a slot,
  so regeneration does not absorb or discard them.
- **Bake/explode** replaces an instance with concrete editable nodes. **Edit definition**
  changes the shared definition and affects instances that have not overridden that detail.
  These are visibly different modes.
- Generated identities come from stable semantic keys, never array indices or hashes of
  generated geometry. Repeated children such as studs use a stable role/coordinate key so
  insertion does not rename following children.

### Invalidation and reconciliation

ECS change events cannot drive expansion because affected entities do not exist yet.
Generators have a dependency graph keyed by parameter inputs, definition versions, override
changes, and edit layers. Unchanged subtrees reuse cached output. Changed output is compared
structurally by stable address and reconciled into ECS. This is memoized evaluation with
explicit invalidation, not a reactive framework. ECS change ticks remain available for
gameplay and editor views later.

Geometry requests are versioned and asynchronous. A scene commit can publish a new node
immediately; jobs for superseded versions are cancelled and stale geometry is never
displayed. Material or transform overrides do not trigger remeshing; geometry-affecting
inputs do.

### Component and domain edits

Component overrides handle custom doors, materials, transforms, and similar node-level
changes. Landscapes, voxels, tiles, and SDFs also need **sparse edits in the generator's
input domain**: height offsets, painted tiles, added/removed voxels, carving operations, or
extra SDF boolean operations. These are not edits to the resulting mesh. A noise parameter
can change the terrain while a carved tunnel or flattened building pad stays anchored.

Each domain edit declares whether it is anchored in object-local space or world space.

## Runtime ECS

The ECS is Bevy-like in capabilities, not necessarily storage implementation.

- Generational entity handles and registered component schemas.
- Dynamic component addition/removal through commands at safe points.
- Ordered schedules with explicit system ordering; fixed-step simulation is separate from
  rendering.
- Per-component change ticks, added/changed/removed queries, and buffered events.
- Hierarchy/relations and typed resources.
- Runtime reflection for serialization, the inspector, and generated Luau bindings.

Start with dynamic component storage behind a typed Zig API and benchmark before committing
to archetypes. Editor and scripted components are numerous and change shape frequently.
Parallel system execution comes later. A deterministic single-threaded schedule first is
easier to test and is the only option available on the web without extra requirements.

## Rendering, 2D, and 3D

The first native backend exposes the WebGL2-compatible subset through desktop
OpenGL/GLES. Core features avoid compute, storage buffers, and bindless resources. Those
become capabilities of advanced backends later.

A small RHI owns command buffers, resources, pipeline state, targets, and frame submission.
Above it:

- Batched 2D sprites, text, and tilemaps.
- A 3D mesh path for static/dynamic meshes and instances.
- Cameras as components with projection, viewport, target, clear behaviour, render order,
  and layer mask.
- Render targets for minimaps, previews, and split views.

**2D and 3D are separate render domains.** 2D uses `Transform2D`; 3D is right-handed, Y-up
`Transform3D` with metres as the base unit. Runtime 3D orientation is stored as a quaternion;
Euler angles are an authoring/editor representation converted to and from the quaternion at
the UI boundary. Scale and shear are optional separate components (`Scale3D`, `Shear3D`)
composed when resolving the world matrix (`T * R * Shear * Scale`), not required fields on
every transform. The six scalar shear channels make cheap squash/skew/jelly effects possible
by animating `render.Shear3D.shear` while runtime orientation remains a quaternion.
A `Camera2D` selects 2D layers and a `Camera3D` selects 3D layers. Sprites in
a 3D world use a separate 3D sprite/billboard component.

Choosing the active camera is a viewport/runtime setting, not an operation that deletes or
hides other nodes. Objects outside a camera's layers still exist and simulate. The editor
can select a scene camera or use its own free camera. Several cameras can draw to different
viewports or targets.

Tilemaps, voxel volumes, SDF solids, and ordinary meshes converge as **geometry chunks
submitted to the renderer**. Only their generators differ.

### Mesh auto-slicing (later pass)

Mesh-only objects should not render all their geometry as one unbounded unit. A later
geometry-processing pass can split a mesh into chunks along a spatial grid, deduplicating
vertices on chunk boundaries and retaining the original mesh as the authoring/collision
source. It should reuse the same chunk submission, bounds, cancellation, and upload-budget
mechanisms as voxel/SDF chunks. Trigger thresholds, chunk shape, skinned meshes, and handling
of meshes that move as rigid bodies need their own design and benchmarks. Do not block the
first mesh renderer or the chunk interface on this.

### Voxels and SDFs

- Voxel worlds are chunked volume data plus sparse edit layers, never entities per voxel.
  Meshing uses face culling/greedy merging, lighting/AO, chunk padding, and LOD.
- SDFs are chunked fields built from primitives and CSG operations plus edit operations.
  The baseline converts them to meshes, initially with Surface Nets and Dual Contouring/QEF
  where sharp edges matter. Fullscreen raymarching can be an optional effect later.
- Generation and meshing use a job interface with native threads and a cooperative
  main-thread fallback on the web. Web Workers and shared memory are optimisations, not
  requirements.
- Collision queries operate on voxel/SDF data directly, not on the display mesh.
- Chunk coordinates and world positions use wide integers/double precision on the CPU.
  Rendering uses camera-relative transforms so float32 GPUs remain usable far from origin.

## Luau

Luau scripts are written by the project's own users, not run as third-party code. They are
**trusted project code**, so the engine does not need the strict sandbox that a service
running untrusted scripts would require. We should trade those security boundaries for
performance and a direct authoring API.

- Bind the Luau C API directly to typed Zig functions and lightweight userdata/handles.
  Components and engine values cross the boundary without JSON, per-call serialization, or
  snapshot copies. Entity handles retain generation checks.
- Scripts run on the world thread at defined points in the schedule and may mutate the world
  through the engine API. Structural changes still need defined safe points so iteration and
  ownership remain valid; this is a correctness rule, not a security boundary.
- Coroutines are resumed by the host scheduler. Keep instruction/time and memory budgets as
  optional diagnostics and editor safeguards against accidental runaway loops, not as a
  hostile-code containment mechanism. File access and OS-facing editor APIs can be exposed
  where useful; access to filesystem or process facilities is not treated as a privilege
  escalation.
- Component/API definitions used by the inspector and serializer also generate Luau
  documentation and typings. Hot reload replaces script state in the editor while preserving
  entity identity. The Luau analyzer is a separate editor-only artifact, never required by a
  shipped game.

Official Luau is pinned and adapted directly. An early spike must prove native and browser
execution and measure the direct-binding path. For wasm, the preferred shape is an
in-process Luau VM compiled with the engine so calls stay direct. If the C++ runtime cannot
link cleanly into the Zig wasm module, a separately compiled pinned Luau wasm module is the
fallback; the binding should still pass typed values and handles directly through linear
memory rather than JSON strings.

## Editor and no-DOM UI

The editor and game UI use the same renderer on desktop and web. A thin platform layer
handles windows natively. On the web, a small JavaScript host supplies canvas, WebGL2,
input, resizing, files, clipboard, storage, audio, and workers.

The editor is command-driven so undo/redo and panel synchronization do not depend on widget
state. Core views:

- Project/assets, scene tree, viewport, inspector, console, history, and a script-file panel.
- Clear separation between a **definition tree** and an **instance tree**.
- Resolved values alongside override badges; direct viewport edits create overrides.
- Camera creation, selection, preview, layers, and drag/drop into the scene.
- A "play here" launch that creates the separate runtime world.
- Script files are opened in the user's external IDE by default; the engine provides file
  selection, generated API typings, diagnostics, reload state, and launch/reveal-in-IDE
  actions. An embedded code editor can be added later over the same plain script files
  without changing the project format or script binding model; it is not required for the
  editor MVP.

Do not write a general-purpose UI toolkit first. Evaluate **dvui** (Zig 0.17, SDL3, web,
docking) behind a Loomis UI facade. Adopt base widgets if RHI and input integration work on
both targets; keep tree views, inspectors, docking policy, and gizmos as editor-owned
controls. A custom draw-list renderer remains the fallback.

Canvas text needs careful selection, clipboard, and browser IME handling. Screen-reader
accessibility needs an optional semantic bridge later. Both are real editor work.

## Project folder and external scripts

A Loomis game is an ordinary project folder that the user can open in any IDE and version
control normally. Loomis owns level/scene editing, model-node setup, asset cooking, project
settings, play mode, and runtime. Scripts are plain Luau files edited outside the engine.

```text
my-game/
  loomis.project          project manifest and settings
  scenes/                 authored scene/level documents
  models/                 parametric model definitions/instances and edit layers
  scripts/                user Luau code, edited in the IDE of choice
  assets/                 source assets and meta files
  .loomis/                generated caches, cooked packs, generated Luau typings (ignored)
```

- The engine exposes stable scene/node IDs and component APIs to scripts; it does not make
  scripts depend on generated runtime entity handles. Script files are associated with
  components through project data, so renaming a script file or moving it is an explicit
  project operation.
- The engine should generate Luau API/type definitions into `.loomis/generated/` for external
  language servers such as LuaLS. The IDE remains responsible for editing, completion, source
  control, and language-server hosting; Loomis may add a diagnostics/problems panel and an
  optional editor-open command, but no integrated code editor is required.
- `.loomis/` is disposable and regenerated from sources plus the cook step. Runtime packs and
  bytecode live there or in a build output, never as the authored project of record.
- Native opens a project folder directly. Browser builds need a host bridge: File System Access
  API where available, an imported folder/zip, or a development server serving the project.
  This platform difference stays behind the host layer.
- File watching and reload matter in both modes: script edits from the external IDE and asset
  edits trigger recompilation/cook and, in play mode, script/asset hot reload at safe points.

Phase 3 implication: the next asset/project slice adds a project manifest plus loader/cook
pipeline that produces runtime packs. The current asset pack is an output format, not the
project format. Phase 4 maps script components and generated bindings onto project scripts;
Phase 5 removes the integrated code editor from scope and focuses on level/node authoring.

## Reusing external modelling tools

Existing Big Mesh Studios modelling tools should be reusable without coupling Loomis to their
runtime internals:

- `rm-stacker` authors sprite stacks (zip of six face PNGs, palette, parts/motions/cuts) and
  exports a baked solid as 3MF (millimetres, Z-up on the print bed, colorgroup colours, one
  object per part) or STL (uncoloured triangle soup).
- `sdf-modeller` authors `.sdfmod` projects (zip of `manifest.json` + `model.bin`, CSG/SDF
  parts) and exports baked solids as 3MF (same core layout, per-corner colours `p1/p2/p3`) or
  STL.

Two import tiers:

1. **Baked exchange first.** 3MF and STL from either tool become static mesh assets in Loomis
   packs. Importers convert millimetres/Z-up print coordinates into metres/Y-up engine space
   by a proper rotation, and 3MF preserves parts and colours. STL import is implemented in
   `src/assets/stl.zig`; 3MF import is implemented in `src/assets/three_mf.zig` (stored/deflated
   ZIP, model units, shared colorgroup, per-face or per-corner colours, multiple objects,
   print Z-up -> engine Y-up). Both are selectable by the source cooker from the file extension.
2. **Native source formats later.** Direct `.sdfmod` loading into SDF/model nodes (parametric
   CSG re-evaluation in engine) and direct sprite-stack loading into voxel/model nodes (PNG
   decode, face solver, edits/cuts/motions) are separate project-format integrations. They
   give live re-meshing and parameter editing, while tier 1 already makes models usable as
   authored static assets.

## Build, assets, and disk usage

Pin **Zig 0.17.1** and upgrade deliberately. Zig is pre-1.0 and its build API changes
substantially between releases; core engine code should depend mainly on the standard
library and Loomis abstractions. External Zig packages, C libraries, and UI code stay behind
adapters.

- Native windowing/input: SDL3 first.
- C/C++ dependencies: pinned and built with the Zig toolchain where practical. No Cargo or
  Node toolchain in the normal engine build. Luau and the wasm host are the spikes to
  validate.
- Source assets use persistent IDs and meta sidecars. Imported data is content-addressed and
  cached separately from Zig's build cache.
- Native games load a cooked pack. Web games load the same data through streamed fetches.
  Scripts are compiled, textures/materials target-specific, and caches are never committed.
- CI records clean cache size, incremental rebuild cost, binary size, and web pack size.
  Budgets come from initial measurements and then become regression gates.

## Delivery order

Gates, not calendar estimates. This is a multi-year project for a small team; phases 2, 3,
and 5 are the largest.

### Phase 0 — De-risk and establish the baseline

Pin Zig, establish modules and CI, and build small spikes: one native/WebGL2 canvas app
sharing most code, a no-DOM UI panel with real text input, a Luau native/browser coroutine
test using the direct binding path, and disk-footprint measurements of toolchain and
dependencies. Record ADRs for RHI baseline, UI approach, scripting host, and wasm toolchain.

Progress (2026-12-19): Zig 0.17.1 is pinned; the shared no-DOM UI app runs through WebGL2 and
SDL3 + OpenGL 3.3; basic ASCII text entry, caret editing, hit testing, and layout work on
both hosts; ADR 0003 records the in-house RHI decision; footprint and build measurements are
in `docs/measurements/2026-12-19-phase0-platform.md`. The Luau 0.751 direct-binding coroutine
probe runs natively and as a wasm module in headless Chromium (`spikes/luau/`); the production
Luau integration now uses a separately compiled Emscripten module with direct JS closures.
The retained UI-toolkit evaluation is also complete: `spikes/rmlui/` proves RmlUi 6.3 behind a
Loomis-owned C ABI facade on native SDL3/OpenGL and browser WebGL2 with retained widgets,
editable text, mobile viewport/drawer layout, and event-driven redraw (idle frames do not
advance). Still open for this phase: automated input coverage on the native host.

**Gate:** the same minimal app runs natively and in a browser, and expensive unknowns have
measured answers.

### Phase 1 — Core runtime and schemas

Math, IDs, component registry/reflection, ECS storage, commands, schedules, change ticks,
events, hierarchy, serialization/versioning, snapshotting, and undoable document commands.

Progress: IDs, ECS storage, commands, resources, schedules, change ticks, event channels,
field reflection, hierarchy (including recursive despawn and command support), deterministic
component/hierarchy/resource snapshots, semantic model-edit undo/redo, deterministic
parametric model documents (`model_io.zig`), and authored scene documents
(`scene_document.zig`) are implemented and tested. Still open: replay equivalence tests and the
iteration benchmark baseline.

**Gate:** deterministic replay, snapshot round trips, and changed-component queries pass;
ECS iteration has a benchmark baseline.

### Phase 2 — Parametric documents and reconciliation

Model definitions, instances, stable addresses, parameter evaluation, override replay,
orphan diagnostics, added children, bake, incremental output-to-ECS reconciliation, and
the sparse-edit contract. Build a diagnostic harness rather than the full editor.

Progress: the core Phase 2 contract is implemented and tested. `src/model.zig`,
`src/scene.zig`, `src/history.zig`, `src/edits.zig`, and `src/model_io.zig` cover typed scalar
parameters, generated trees, semantic paths, absolute and reflected component-field overrides,
removal, nested model instances, authored added children, orphan diagnostics, resolved node
IDs, change-aware ECS reconciliation, incremental expansion caching with cold-equivalence
tests, sparse height/tile/voxel/SDF generator-input edit layers, undo/redo, and deterministic
document persistence. A user-facing shed/landscape demonstration app and actual chunk meshing
are deliberately left to the renderer/world-geometry phases; the gate is currently exercised
by automated tests rather than a standalone application.

**Gate:** changing shed width or roof pitch preserves a customized door and nested instance;
a terrain noise change preserves a carved tunnel and flattened pad; nested instances,
deletion, and undo work. Incremental expansion must equal a cold rebuild for the same
document.

### Phase 3 — First running world

RHI and initial GL/WebGL2 backend, 2D sprite/tile renderer, basic 3D mesh renderer, cameras
and layers, input, minimal audio, asset loading, cooked runtime packs, and Luau-free sample
logic.

Progress: **the sandbox gate is met** in `apps/sandbox/` and `src/render/`. The same ECS-driven
project runs in WebGL2 (headless Chromium) and natively through SDL3 + OpenGL 3.3:

- Engine math (column-major matrices, quaternions; separate optional `Scale3D`), shared RHI,
  ECS render components, selectable `Camera2D`/`Camera3D` domains with layer masks.
- 2D: tilemap/sprite rendering, three collectible gems, score/won state, reset, animated ambient
  sprites, player tile collision, camera-bounds culling.
- 3D: general indexed meshes (OBJ/STL/3MF cooked, cube/plane/pyramid built-ins), material
  tint/texture, directional lighting + ambient, depth-tested draw, orbit/zoom camera, frustum
  culling, render statistics. Optional `Scale3D` and `Shear3D` components compose as
  `T * R * Shear * Scale`, and scripts can drive `render.Shear3D.shear` through the generic
  reflected vector/field commands for cheap jelly-style deformation.
- Project pipeline: checked-in `loomis.project`, OBJ/STL/3MF/PGM/PPM/OGG sources, native
  `loomis-assetc` cooker, cooked pack delivery (disk native, fetch web), OGG Vorbis decoded at
  cook time to PCM with SDL3/WebAudio playback.
- Runtime: held-key input on both hosts, deterministic schedule, ECS animation/player/camera/
  collection systems, basic font/rect overlay with mode/score hints. Shared engine host bindings
  live under `platform/`.

Deliberately deferred to later phases (not blocking this gate): streamed/chunked pack delivery
and file watching (Phase 4), voxel/SDF chunk renderers and dual-grid tilemaps (Phase 6), mesh
auto-slicing (Phase 7), native multi-voice mixing/long music control, and direct `.sdfmod`/
sprite-stack loaders (Phase 6+).

**Gate:** a small tile game and walkable 3D scene run on desktop and in the browser, with 2D
and 3D cameras coexisting and selectable.

### Phase 4 — Luau gameplay runtime

Direct typed bindings, world mutation at defined schedule points, generated bindings,
script components mapped to project-folder Luau files, generated IDE typings, coroutine
scheduling, optional runaway-loop guards, errors, file-watch hot reload, and browser/native
parity. Editing and language-server UI stay in the user's external IDE.

Progress: direct numeric bindings and host-resumed coroutines are proven natively and in a
wasm browser probe (`spikes/luau/`). The sandbox now has a persistent native Luau context loaded
from `scripts/player.luau`; the script drives player movement and 3D camera orbit through direct
typed `loomis.*` callbacks inside the frame loop, with a built-in-system fallback when no script
context exists. `loomis-luau-types` generates LuaLS/Luau-LSP definitions into a project's
`.loomis/generated/loomis.d.luau`, and native save-driven hot reload replaces the VM context only
when the new script compiles. Browser builds load a separately compiled Emscripten Luau VM
(`luau_web.mjs`); JS closure imports call Zig engine exports directly, so the same project script
drives player/camera behavior in WebGL2 without JSON. Project scripts are cooked into asset packs
by name, loaded into separate contexts, and attached to entities with `ScriptComponent`.
Lifecycle callbacks `on_start(entity)`, `update(entity, dt)`, and `on_destroy(entity)` are wired;
multiple script instances (`player` and `bobber` in the sandbox) run in one frame with their
mutations still going through the shared deferred command buffer. Composite float fields are
exposed as tables through reflected `get_vector`/`set_vector` (deferred writes), covering
positions, scales, colours, rotations/quaternions, UVs, and other small POD fields. The optional
`Scale3D` component has direct `get_scale3d`/`set_scale3d` bindings (uniform or per-axis,
creating the component when absent); the optional `Shear3D` component (`render.Shear3D.shear`
six values, composed `T * R * Shear * Scale`) is registered and accessible through the generic
reflected `insert`/`set_vector` API for jelly-style effects. `loomis.project` mesh entries can bake a uniform import
`scale` or `fit`-to-longest-axis size into cooked geometry for models authored in unsuitable
units. Script modules can also define `on_frame(dt)` (once per context per frame) in addition
to per-entity `update(entity, dt)`. Fixed-step `time()`/`dt()` plus host-resumed coroutines
(`start`, `wait`, `cancel`) and timer helpers (`after`, `every`) run on the world thread and
still flush mutations through the shared command buffer. Named script events (`emit`, `on`,
`off`) carry optional number/boolean/string payloads through a frame-scoped queue; handlers run
at the event safe point after script updates, engine systems emit `collected`/`game_won`, and
handler emissions wait for the next frame. Browser Luau libraries are built with `-fexceptions`
so runtime errors are catchable instead of escaping the wasm VM. Each top-level script entry has
optional runaway-loop safeguards (default 100,000 VM safepoints and 100 ms wall time, configurable
through the host runtime; zero disables either) that raise catchable errors and reset on the next
entry. Lifecycle, coroutine, and event-handler failures report bounded tracebacks using the
actual script asset name while the runtime continues running. Project scripts can split large
logic across project-level `require` modules: every manifest `script = name = scripts/...` entry
is packed and resolvable by name inside a script VM (`require("actions")`, or relative paths
like `require("hospital/navigation")`), with per-VM module caching, cyclic-dependency detection,
tracebacks using the module name, and cache refresh on reload. Native and browser hot reload
compile-check replacement source before touching live VMs. Reloading a script with attached
entities runs in the same VM: `on_save_state(entity)` returns any Lua value that is passed
directly to the replacement generation's `on_load_state(state, entity)` without serialization,
so tables, references, and live Lua objects survive while `on_start` is skipped; without a load
hook the fresh `on_start` fallback runs. Each entity carrying `ScriptComponent` gets its own VM
instance (module locals, coroutines, timers, and event subscriptions are isolated per entity;
`on_frame(dt)` runs per instance and `update(entity, dt)` still receives the entity handle).
Successful reload clears old per-generation scheduler entries and the module cache while
preserving ECS world entities/resources and handles. Editing a module-only definition reloads
all live script instances so their fresh require caches pick it up. The browser host polls each
packed script/module file (`scripts/<name>.luau`, optionally redirected with `?scriptBase=` and
disabled with `?hot=0`) and the native host polls the same names under the project scripts
directory; failures keep the previous callbacks and module source active. The Phase 4 proof
target is now running in `apps/animal-hospital/`: a hand-editable Loomis project split across
`main.luau` and required `actions`, `navigation`, and `level_data` modules, with the reference
wall centerlines, chairs/beds/counter placement, first-person movement/collision, and the intake
flow (patient journey coroutine, camera→forms→computer→printer→label handoff, room walk,
HUD prompts/panels/photo card). Its state hooks preserve the round state, HUD, and existing
level/patient entities across native and browser hot reload, including module edits. Its SDF
shapes and `.sdfmod` models are placeholder OBJ/boxes pending Phase 5 editor polish and Phase 6
SDF loading. Each VM has an optional memory budget (default 16 MiB), configurable from the host
runtime and reported as `script memory budget exceeded` on allocation failure. The fixed-step
gate is demonstrated by `tests/luau/fixed_step_parity.luau`: with 120 frames at
`dt=0.0166666667`, native and browser both produce
`PARITY step=120 digest=1830214158 events=3025 coro=1 pos=1.25,2.50,-3.75 alive=true`.

Scripting API direction: the general Luau ECS API is the foundation; sandbox-oriented helpers
such as `move_player`/`orbit_camera` are thin conveniences over it. Named entity lookup, transform
access, sound playback, generic scalar component-field reads/writes through ECS reflection
(`get_field`/`set_field`), composite float fields via reflected `get_vector`/`set_vector`,
multi-component queries, and a frame-scoped deferred command buffer (`spawn` with reserved
handles, zero-initialised `insert`, `remove`, `despawn`, field/vector/position/scale writes;
`is_alive`) are the first general pieces. Host-resumed coroutines, frame timers, named
frame-scoped script events, and optional per-entry safepoint/wall-time runaway-loop guards with
traceback diagnostics are layered on those primitives. All script mutations flush in order at
one safe point before rendering. Import-time mesh `scale`/`fit` options in `loomis.project`
handle models authored in unsuitable units, while runtime `Scale3D` remains an optional
component for per-instance or scripted sizing and `Shear3D` is an optional, separately
composed skew/jelly component driven through reflected `insert`/`set_vector` calls. A concrete target for this phase and the
editor ramp-up is recreating the `spacescape` `animal-hospital` game using Loomis's own API (API
compatibility with the SpaceScape guest library is not required). That target will drive the
needed ECS query/command surface, script components, timers/coroutines, audio, UI, and interaction
with level/world content.

**Gate met:** sample game logic runs in Luau through the direct bindings without JSON
(`apps/sandbox` and `apps/animal-hospital`); accidental runaway loops are interrupted by
safepoint/time budgets; and the fixed-step parity probe produces identical results natively and
in the browser for the supported feature set.

### Phase 5 — Editor MVP

Both editor targets, docking/panels, scene and definition trees, inspector with resolved and
overridden states, viewport picking/gizmos, override creation, camera management, undo/redo,
project save/load, play-in-editor, script-file panel, external-IDE launch, generated API
information/typings, diagnostics, and hot reload. No integrated Luau text editor is required
in the MVP; an embedded editor remains an optional later addition over the same script files.

UI model preference: **use retained-mode UI for the level editor**, with event-driven redraws
and no continuous render loop while the editor is idle, to keep CPU/GPU activity and battery
use low. Immediate-mode UI is acceptable—and often a good fit—for running games. This affects
the toolkit evaluation in Phase 0: an immediate-only toolkit needs a retained wrapper or
should be replaced for the editor chrome, while game UI can use an immediate path.

Existing small platform-independent UI libraries are welcome where they reduce work behind a
Loomis UI facade. Evaluate retained-mode options such as RmlUi, LVGL, or CEGUI/Crazy Eddie's
GUI, smaller layout/text
libraries, and immediate-mode options such as Dear ImGui/dvui for game and debug UI. Do not
rewrite generic widgets, layout, text editing, or docking from scratch unless the available
libraries fail the retained/input/renderer integration requirements. The editor's retained
state, command model, undo integration, and redraw scheduling stay Loomis-owned so the UI
library remains replaceable.

Editor backbone progress (2026-12-19): `src/scene_document.zig` defines the deterministic
authored scene format (stable node IDs, hierarchy, node kinds, authoring transforms, script
attachments, reflected component fields, an optional editor-only reference-image annotation,
and an embedded parametric model document). `src/editor/state.zig` owns selection, panel/
drawer/mobile layout state, gizmo/tool mode, play state, dirty tracking, and the
selection-based editing commands; `src/editor/history.zig` provides semantic undo/redo for
scene node/reference edits including node add/remove. ECS snapshots capture/restore present
resources (`format_version = 2`). `src/project/session.zig` opens/saves `loomis.project` and
declared scene files with per-scene dirty state; `PlaySession` forks a fresh runtime world
from the active scene and discards gameplay mutations on stop. `src/scene_runtime.zig`
reconciles scene documents into ECS: stable node/entity mapping, hierarchy, authored Euler ->
quaternion `Transform3D` conversion, optional `Scale3D`/`Shear3D`, `Transform2D` for 2D node
kinds, reflected component fields, expanded parametric model instances with overrides, and
host `ScriptBinder` callbacks. What remains before a usable editor app: cook/watch wiring,
production RmlUi/RHI integration, optional play-apply-back/undo semantics, and the real
viewport/gizmo/reference UI.

UI direction update (2026-12-19): the RmlUi 6.3 spike (`spikes/rmlui/`) passed its native and
WebGL2/browser evaluation behind a small C ABI facade, so RmlUi is the first retained-widget
candidate behind a Loomis UI facade. The facade keeps selection, transforms, reference image
state, gizmo mode, panel/drawer state, history, and dirty scheduling Loomis-owned; RmlUi supplies
retained widgets/layout/text. The spike also records the editor interaction direction:

- **Mobile is viewport-first.** Below the narrow/coarse-pointer breakpoint, scene graph and
  panels disappear behind a top-bar Menu button that toggles a full-screen drawer under a
  `Scene / Tools / Inspect / Ref / File` tab row. Closing the drawer leaves the level viewport
  with only compact HUD pills, maximizing visible level-design area. Touch targets are at least
  40px, tree rows 42px, fields 42px, and gizmo hit radius follows the references' finger-sized
  22px rule. Desktop keeps the scene graph beside the viewport and a tabbed right-hand panel.
- **Scene graph + inspector + viewport are linked.** The scene tree remains a primary navigation
  surface, with numeric inspector fields as the exact/secondary path alongside viewport gizmos
  (voxelscape/spacescape pattern).
- **Reference-image tracing is editor-only chrome.** It carries placement/width/rotation/
  opacity/visibility as a reference overlay, never level geometry or play-mode content, and is
  edited from its own panel (`spacescape` image-plane/ReferencePanel pattern).
- **Gizmo math stays renderer-independent.** Port the pure screen-space projection/hit-test/
  drag arithmetic from spacescape's `move-handle` (originated in `sdf-modeller`) and rotate-handle
  modules, and add scale handles with the same screen-projected approach. Gizmos draw over the
  scene with depth testing off and are tested by numeric unit tests before rendering.
- **The real 3D viewport remains Loomis-rendered.** RmlUi chrome and the Loomis scene renderer
  must share the GL/WebGL2 context; the spike's direct RmlUi GL3 renderer is evaluation-only and
  the production facade needs an RHI-backed render interface plus DPR/IME/clipboard handling.

Editor shell progress (2026-12-19): `apps/editor/` now wires `EditorState`, `ProjectSession`,
`PlaySession`, the RHI scene renderer, and the RmlUi facade into one shared runtime with native
SDL3/OpenGL and browser WebGL2 hosts. `RHI.beginFrameRegion`/`SceneRenderer.renderCameraRegion`
render the real preview or forked-play world only into the measured viewport pane, while RmlUi
draws transparent retained chrome over the same frame. On the web, one canvas WebGL2 context is
created by the minimal JS host and reused by the Emscripten RmlUi module; the freestanding Zig
wasm forwards facade calls across memories, with lightweight `loomis_gl_*` glue as on the
existing sandbox. The scene graph is built from the live authored document, inspector edits
submit commands through Zig history, reference-image state drives an editor-only chrome overlay,
and Save writes the encoded document through the project session (in-memory on web, disk on
native). Redraws are event-driven in edit mode (verified idle-frame counts) and continuous only
in play mode; the mobile layout stays viewport-first behind the Menu drawer. Both native
(`--smoke`) and browser (`apps/editor/web/smoke.cjs`) smoke tests pass, covering selection,
rename, transform edits, undo/redo, add/delete, save, play/stop, RHI mesh draw counts, and
mobile drawer interaction. Known follow-ups before the Phase 5 gate: interactive gizmo handle
projection/dragging, actual reference-image bitmap loading, virtualized/docking tree panels,
wiring the Luau script binder/asset cooking into editor play mode, and DPR/IME/clipboard polish.

Phase 5 progress update (2026-12-19, second pass): `apps/editor/` now covers the remaining
editor interaction and runtime loop: renderer-independent screen-space gizmo math
(`src/editor/gizmo.zig`) drives interactive RHI-overlaid move/rotate/scale handles and
ray/AABB viewport picking with single-edit undo commits; right-drag/middle-drag/wheel camera
navigation, reset-view, camera creation, and active camera selection work; the project demo
includes two scenes and a model-instance scene plus a built-in `editor-box` definition, with a
definition tree, model parameter editor, resolved/override display, and snapshot-based model
undo/redo in scene history; the reference annotation now renders a real PPM project texture as
editor-only RHI chrome; ProjectSession loads all manifest scenes with scene switching/new scene
and Save/Save All; the generic `editor.script_runtime` attaches Luau scripts through the scene
bridge in forked play worlds with direct `loomis.*` bindings, events, module loading, budgets,
diagnostics, typings generation, external-IDE launch (native), and state-preserving script hot
reload on both targets; PPM textures also hot reload. Native and browser smoke tests pass with
the expanded coverage. Remaining polish: DPR/IME/clipboard, fuller virtualized docking beyond
fixed panels, browser-side project download/upload persistence, and project-defined generator
loading beyond the built-in demo definition.

Phase 5 content-pipeline follow-up (2026-12-19): the editor now loads the full manifest asset
set: OBJ/STL/3MF meshes with `scale`/`fit` options upload into `RenderAssets` and register
script mesh names, PPM/PGM textures load into RHI textures, and project `.lmdef` files define
parametric generators (typed parameters + generated node templates) registered beside the
built-in `editor-box` definition. The demo uses `models/crate.lmdef` and a manifest OBJ mesh in
the second scene. Scripts, textures, meshes, and model definitions all hot reload on native and
browser. (The native Android editor target described below was subsequently implemented with
GLES3 RHI, EGL/NativeActivity, RmlUi/Luau, and touch/DPR/IME.) Browser folder-backed projects are now implemented: `Connect Folder` in the browser editor
uses the File System Access API directory picker, reads the manifest/scenes/scripts/models/
textures/meshes into the live runtime, writes Save/Save All/typings back through directory
handles, persists the handle in IndexedDB for reconnect, and polls folder handles for
script/model/texture/mesh hot reload; browsers without directory pickers keep the served/
in-memory fallback. The browser editor now also has a GitHub Actions workflow
(`.github/workflows/pages.yml`) that builds/caches the pinned web dependencies, runs the browser
smoke, and publishes `zig-out/editor-web` to the `gh-pages` branch for GitHub Pages on pushes to
main via `peaceiris/actions-gh-pages` (with `./bootstrap.sh web` / `./build.sh web`, backed by
`tools/build_web_deps.sh`, for reproducible Luau/RmlUi prefixes).

Phase 5.1 input/display polish (2026-12-19): the browser host now sizes the canvas backing store
by `devicePixelRatio`, passes physical dimensions to the engine/RmlUi, and scales RmlUi `dp`
units via the context density-independent pixel ratio; logical viewport dimensions still drive
the mobile layout, pointer/picking/gizmo/camera math stays in physical pixels, and overlay
thickness/grab radii scale with the ratio. Native windows apply SDL pixel/logical scale the
same way. Clipboard copy/cut/paste uses the browser Clipboard API with a synchronous host cache
(async `readText` for paste) behind RmlUi's `SystemInterface`, and SDL clipboard on native. IME
preedit/commit text is handled through a custom `RmlUi::TextInputHandler`: SDL text-editing
events on native and a lazily created invisible textarea with composition/`beforeinput`/`input`
events on the browser (no visible DOM UI); RmlUi renders preedit text in its own input widgets.
Both smoke suites cover high-DPI backing/layout/pointer scaling, system clipboard round-trips,
IME preedit/commit, and browser soft-keyboard input. Also fixed `model.Document` instances to
own their copied `definition_name` strings so project definition hot reload can replace the
parsed definition arena without invalidating scene documents. Phase 5.1 workflow polish (2026-12-19): desktop panels are resizable via draggable splitters,
the side panel docks left/right, and panel widths/docking are Loomis runtime layout state; mobile
stays viewport-first with hidden splitters. Scene, definition, and script lists are virtualized
with spacer-windowed rows and scroll events, keeping RmlUi element counts bounded for large
scenes while preserving selection/click lookup. Wheel scrolling is instant so event-driven
redraws do not leave an animation pending. The editor exposes configurable native external-editor
launch (`--editor`, `LOOMIS_EXTERNAL_EDITOR`, `{path}` substitution, structured launch/exit error
reporting, default `xdg-open`), `Copy Path`, and browser path-copy fallback for `Open in IDE`.
Browsers without File System Access directory handles now persist saves/typings as a complete
project snapshot in OPFS, reopen it on startup, import a project folder via a hidden nonvisual
file input, and download a stored ZIP archive via the host. Both smoke suites cover splitter
resize, side docking/reset, virtualized scrolling/selection, configurable editor launch/copy
fallback, OPFS reopen, ZIP contents, and file import. Phase 5.1 generator/UI finish (2026-12-19): `.lmdef` node templates now support nested
`parent=<key>` hierarchies (root/cycle/missing-parent validation), parameter and arithmetic
expressions (`+ - * /`, parentheses, unary signs, `min`/`max`/`clamp`/`abs`/`floor`/`ceil`/
`round`), expression-capable mesh handles/tint/layer mask, `pitch`/`roll`, and Boolean-aware
`visible` expressions. The model inspector now generates parameter rows from arbitrary
definition specs (keeping stable width/height/depth input ids) and commits individual changes via
`SET_MODEL_PARAM` undoable document snapshots; the demo `crate.lmdef` exercises nested parent and
expression features. Phase 5.1 polish is complete for the desktop/browser editor; DPR/IME
foundations will be reused later for Android, which remains parked behind Phase 6 world geometry.

**Gate:** a user can build, customize, save, and run the shed and tile scenes in Loomis,
edit the associated Luau scripts in an external IDE with generated typings, and see script
and asset changes reload without hand-editing project files outside the IDE.

### Phase 6 — World geometry

Chunk/job layer, tilemaps, voxel volumes and terrain edits, SDF primitives/CSG and edits,
Surface Nets, optional sharp-edge meshing, chunk padding/seams, streaming, LOD, cancellation,
upload budgets, and the wasm fallback scheduler.

Progress: the first component-gated heightfield terrain slice is implemented in
`src/world/terrain.zig` and `src/render/terrain_renderer.zig`. Entities carrying
`render.Terrain3D` stream chunk meshes with constant world extents across three distance LOD
bands, budgeted cooperative mesh jobs and GPU uploads, generation-based cancellation on
parameter/band changes, skirt seams, GPU mesh eviction/deletion, and editor `+ Terrain` creation
with undoable component-field edits. The SDF slice is implemented in `src/world/surface_nets.zig`,
`src/world/sdf.zig`, and `src/render/sdf_renderer.zig`: `render.Sdf3D` entities stream bounded
Surface Nets chunks with sphere/box primitives, union/subtract/intersect CSG, inline anchored CSG
edits, low-padding cell ownership for seamless same-LOD boundaries, coarse-cell overlap across
finer neighbours, optional QEF placement plus sharp-normal splitting, distance LOD bands,
generation cancellation, upload budgets, GPU mesh eviction, and editor `+ SDF` creation/field
editing. The voxel slice is implemented in `src/world/voxel.zig` and
`src/render/voxel_renderer.zig`: `render.Voxel3D` entities stream bounded greedy-meshed voxel
chunks with a one-voxel padding ring for face culling, anchored inline `VoxelChange` sparse
edits, coarse-cell overlap across finer neighbours, distance LOD, generation cancellation,
upload budgets, GPU mesh eviction, and editor `+ Voxel` creation/field editing. Phase 6 geometry
now also includes cylinder/capsule/torus SDF primitives with editor secondary-dimension fields,
anchored inline terrain height edits (`HeightDelta` smooth bumps), dual-grid tilemap corner-mask
rendering behind `TilemapRenderer.dual_grid`, and `src/world/jobs.zig` native worker-thread
chunk jobs with a synchronous wasm fallback (terrain, SDF, and voxel streams submit/collect
tasks through it, with cooperative per-frame budgets on wasm). Sparse domain edits are exposed
as editor component fields (`Terrain3D.edit_x/edit_z/edit_delta`, `Voxel3D.edit_*`,
`Sdf3D.edit_*`), preserving undo/rebuild behavior. Phase 6 gate closeout (2026-12-19):
`apps/editor/project_world` supplies a representative terrain + CSG SDF + greedy voxel demo
scene; `loomis_editor_native --benchmark [project]` reports load/settle frame budgets for all
three streams, and the browser smoke logs equivalent load timing while asserting per-stream
budgets (native debug run: terrain ~2.9s, SDF ~1.4s, voxel ~1.4s; browser debug wasm smoke:
terrain ~6.7s, SDF ~2.6s, voxel ~1.9s, all inside the 15s/20s budgets). Gate hardening
(2026-12-19): native `--benchmark` now reports average/p95/max frame times and enforces explicit
release budgets (5s load, 300ms p95 frame in software-GL headless Xvfb; measured ReleaseFast
default run terrain ~2.6s/p95 120ms, SDF ~1.0s/p95 124ms, voxel ~1.2s/p95 186ms, world project
~2.2s total), while browser smoke resets host frame timers per stream and asserts load plus
average/p95 frame budgets (600ms/1200ms headless SwiftShader). Added `+ Tilemap` editor node
workflow with built-in dual-grid corner tilemap asset, tilemap inspector fields (dual grid,
tile size, atlas columns/rows), a 2D camera tilemap demo scene (`apps/editor/project_world/
scenes/tilemap.scene`, verified drawing 38 tiles in the native benchmark), and per-vertex voxel
ambient occlusion shading.

**Gate:** representative voxel and SDF scenes from the references run, remain editable
while procedural parameters change, and meet measured frame/load budgets on both targets.

### Phase 7 — Production pipeline and platform hardening

Full asset import and incremental cooking, glTF/textures/fonts/audio, streaming packs, the
modern native GPU backend, stronger lighting/materials, collision and character queries,
basic animation, profiling tools, and migration/versioning rules. Mesh auto-slicing can be
added here once mesh rendering workloads justify it.

Phase 7 progress (2026-12-19): asset import foundation and profiling tooling first slice.
Added `src/assets/gltf.zig` glTF 2.0/GLB importer: embedded base64 or GLB binary buffers,
position/normal/uv/color/index accessors (float and normalized integer components), indexed or
non-indexed triangle primitives, node TRS/matrix scene traversal with position/normal transforms,
material baseColorFactor, and multiple mesh/node parts. External `.bin` URIs and non-triangle
primitive modes are rejected with explicit errors. The editor mesh pipeline now accepts
`.gltf`/`.GLTF` and `.glb`/`.GLB` alongside OBJ/STL/3MF (including hot reload), and
`apps/editor/project_world` includes `assets/gltf_pyramid.gltf` plus `scenes/gltf.scene`
(verified by the native benchmark rendering the imported mesh). Added a Profiler readout in the
Tools panel fed by a new `loomis_ui_set_profiler` facade: CPU frame time average/peak, draw calls,
drawn/culled meshes, tile count, and terrain/SDF/voxel chunk/triangle/build counters, exposed in
native/browser smoke checks and browser state. Remaining Phase 7 work: PNG/audio/font cooking,
cooked pack project integration and incremental cache, stronger lighting/materials, collision
queries, animation, modern native backend, and migration rules. Android platform target (2026-12-19): added the first arm64 Android
NativeActivity host (`platform/android/`) using EGL/GLES3 direct GL wrappers and a minimal
ECS demo scene rendered through the shared RHI/SceneRenderer, an `android-engine` Zig build step
(`zig build android-engine`) producing `libloomis_android_engine.a`, and
`tools/build_android.sh` to link NDK native_app_glue + engine into `libloomis_android.so` and
package/sign a debug APK (`zig-out/android/loomis-android-debug.apk`). A GitHub Actions workflow
`.github/workflows/android.yml` installs Android SDK/build-tools/NDK on pushes to `main`,
uploads the APK + `.so` artifacts, and publishes the APK as the public `android-latest`
prerelease asset. The editor Android port now builds the shared Loomis editor
runtime (`platform/android/editor_main.zig` + `apps/editor/src/runtime.zig`) into a
NativeActivity with EGL/GLES3, native RmlUi GL3 chrome, Luau scripts, touch/DPR input, and
bundled project/font assets (`zig-out/android/loomis-editor-android-debug.apk`). The root
`./bootstrap.sh android` and `./build.sh android` wrappers (with `tools/deps.env` for pinned
versions) reproduce that build.
Second Phase 7 slice (2026-12-19):
added `src/assets/png.zig` (8-bit grayscale/RGB/RGBA non-interlaced PNG with zlib IDAT and all
five scanline filters, CRC validation), `src/assets/wav.zig` (uncompressed PCM16 mono/stereo
WAV), and `src/assets/cook.zig` helpers that cook textures (PNG/PPM/PGM), meshes
(OBJ/STL/3MF/glTF/GLB with scale/fit), WAV audio, and scripts into the deterministic
`AssetPack` container. Editor texture loading/hot reload now recognizes PNG alongside PPM/PGM.
Added `loomis_editor_native --cook <out.lmpack> [project]` to cook a project's manifest assets;
cooking `apps/editor/project_world` (which now includes `assets/tiles.png`, `assets/blip.wav`,
and `scripts/world.luau`) produces byte-identical packs across runs
(1 texture, 1 mesh, 1 sound, 1 script, 5823 bytes, sha256 cdc3c4ee...). Remaining Phase 7:
cooked-pack project loading/streaming integration, incremental cook cache metadata, stronger
lighting/materials, collision queries, animation, modern native backend, and migration rules.

**Gate:** projects cook and package reproducibly; a modern native backend and WebGL2 web
target run the same content; compatibility tests cover released file formats.

### Phase 8 — 1.0

Complete two substantial sample games: one 2D tile-based and one 3D using mesh plus
voxel/SDF content. Fix API and file-format issues revealed by building them, then document
and freeze extension surfaces.

**Gate:** both games ship from the editor without engine-side patches, and supported
format, scripting, and plugin contracts are clear.

## Cross-cutting work

- Deterministic and incremental-equals-cold tests.
- Image tests across native and browser rendering.
- Malformed-file tests and tests for accidental script failures or runaway loops.
- Footprint measurements and performance benchmarks.
- Short architecture records for decisions affecting file formats or public APIs.
- The plan is updated when a gate is met.

## Deliberate first-release non-goals

- A full visual scripting graph. Luau is the scripting language; model definitions are
  tree/parameter driven.
- A general rigid-body physics engine initially. Collision queries, character controllers,
  voxel/SDF queries, and mesh queries come first.
- Compute-based voxel meshing or GI, primary ray-marched SDF rendering, or bindless-class
  rendering while WebGL2 is the baseline.
- Mobile, consoles, multiplayer/networking, and third-party scripting languages.
- Full DOM-rendered accessibility in the browser editor; an optional bridge comes later.
- Mesh auto-slicing in the first renderer; design it once chunked mesh rendering has real
  workloads to measure.
