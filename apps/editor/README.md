# Loomis editor shell

`apps/editor` is the Phase 6 editor application shell. It wires the Loomis-owned editor
backbone (`EditorState`, `ProjectSession`, `PlaySession`, `SceneDocument`, `SceneRuntime`, the
RHI scene renderer, and the generic `editor.script_runtime`) behind the shared plain-data ECS
UI shell on both native and browser targets.

## What runs here

- **Shared Zig runtime** (`src/runtime.zig`): owns `ProjectSession` (all declared scenes),
  `EditorState`, an edit preview `PlaySession`, a forked play-mode `PlaySession`, project script
  definitions, PPM textures, the RHI renderer/assets, and the transient keyed editor UI world.
- **Real RHI viewport**: the scene renders into the measured `#viewport` pane using
  `RHI.beginFrameRegion` / `SceneRenderer.renderCameraRegion`. The shared UI renderer composites
  transparent editor chrome over the same frame using the same RHI path as game HUDs.
- **Viewport interaction**:
  - click picking via camera rays against mesh-local AABB bounds;
  - interactive screen-space Move / Rotate / Scale gizmo handles drawn as an RHI overlay over
    the scene (pure math in `src/editor/gizmo.zig`, unit-tested);
  - drag commits as one semantic undo/redo edit (move position, rotate Euler axis, scale axis);
  - right-drag orbits the editor camera, middle-drag pans, wheel zooms, Reset View restores
    the authored camera; touch follows three.js OrbitControls conventions with one-finger orbit
    and two-finger pan/zoom in 3D;
  - camera management: camera nodes are scene entities, `+ Camera` adds and activates one,
    `Use Selected` makes a selected camera node the active viewport camera. When a scene
    contains multiple cameras and none is active, preview uses a runtime-only free editor
    camera (never written to the scene) so the viewport and editor shell stay usable; the
    renderer still draws the shell if a scene render fails.
- **Reference tracing**: the scene's editor-only reference annotation renders the real project
  PPM/PGM texture as an RHI viewport overlay with visibility/opacity, and never enters play mode.
  The demo scene ships with the reference overlay hidden so first-time Play/Edit exploration is
  unobstructed; toggle it from the Ref tab.
- **Project asset pipeline**: manifest `mesh` entries (`.obj`, `.stl`, `.3mf`, with `scale`/`fit`
  import options) upload into `RenderAssets` and register script mesh names; manifest `texture`
  entries load P6 PPM/P5 PGM images; manifest `model` entries load project-defined `.lmdef`
  parametric generators (`param` declarations + nested generated node templates with
  `parent=<key>`, arithmetic expressions/functions for transforms/tint/layer/visibility, plus
  `pitch`/`roll`) alongside the built-in `editor-box` definition.
- **Desktop panel layout + virtualized lists**: draggable splitters resize the scene graph and
  side panel, the top-bar `Dock Left`/`Dock Right` button moves the side panel to either side of
  the viewport, and `Tools → Reset Panels` restores defaults. Scene, definition, and script lists
  are windowed/virtualized with top/bottom spacers so large scenes only instantiate visible rows
  while preserving click handling and selected-row scrolling; mobile keeps the viewport-first
  drawer and hides splitters.
- **Scene + definition trees and model inspector**:
  - scene tree from the live authored document;
  - definition tree over code-registered definitions plus project `.lmdef` definitions (the demo
    ships `models/crate.lmdef` with `width`/`height`/`depth` and a generated lid);
  - selecting a `model_instance` node shows its definition, resolved scale/node/component
    summary, a generic parameter editor generated from any definition's `param` specs (width,
    height, and depth keep their stable `inp-mw`/`inp-mh`/`inp-md` ids), and override state;
    parameter edits and tint/removed overrides are undoable model-document snapshots (`model_io`
    bytes in scene history);
  - the generic Components inspector is generated from the authoring catalogue
    (`src/editor/component_schema.zig`): it lists the node's kind-provided and authored
    components, edits scalar/vector/color fields through typed parse/validation, resets fields
    to defaults, and adds/removes optional components as undoable whole-component commands.
    Components provided by a node kind cannot be removed; the schema is tested against runtime
    reflection field names and storage kinds.
- **Optional world geometry**: entities carry optional `render.Terrain3D`, `render.Sdf3D`, or
  `render.Voxel3D` components (`+ Terrain`, `+ SDF`, `+ Voxel` in the scene panel). Each stream
  is component-gated, chunks with distance LODs, supports editor-editable parameters and anchored
  sparse edits, and settles under budgeted cooperative (browser) or worker-thread (native) jobs.
  `apps/editor/project_world` is a representative terrain + CSG SDF + greedy voxel scene plus a
  2D dual-grid tilemap scene. Its default `island` tileset uses the beach/water atlas in
  `assets/Sprite-0003.png` with the transparent grass atlas in `assets/Sprite-0004.png`, arranged
  as separate dual-grid layers. A transparent water auto-tile set uses Sprite-0003's water and
  shoreline pixels for a lake layer on top of land; the default map includes a small lake.
  Users can select or import another tileset in the tile editor.
  The sample atlas art comes from [hack-01](https://github.com/clinuxrulz/hack-01/tree/main/public).
  The same starter tileset and map are included in `apps/editor/project`, so `New 2D` in the
  editor demo has the island tiles available in Tools.
  The editor also has `+ Tile` creation with dual-grid/atlas inspector fields. Run
  `loomis_editor_native --benchmark [project]` to print settle, average,
  p95, and max frame timings against native load/frame budgets (build with `-Doptimize=ReleaseFast`
  for the release budgets).
- **glTF/GLB import + profiler**: manifest mesh entries accept self-contained `.gltf`/`.glb`
  files (embedded base64 or GLB binary buffers, node transforms, materials, multi-part meshes)
  alongside OBJ/STL/3MF; `apps/editor/project_world/scenes/gltf.scene` demonstrates the imported
  pyramid mesh. Texture import supports PNG/PPM/PGM and sound cooking supports PCM16 WAV.
  `loomis_editor_native --cook <out.lmpack> [project]` (or
  `loomis_editor_headless_smoke <project> <font> --cook <out.lmpack>`) cooks manifest textures,
  meshes, WAV sounds, scripts, and fonts into a deterministic `AssetPack` v4 archive with a
  section directory. Manifest `font = name = path` entries bake glyph metrics, kerning, and
  coverage atlas pages at default sizes 12/16/20/24/32; `FontProvider.initCooked` uses them
  without a TrueType parser. Incremental cooks reuse `.loomis/cook/cache.txt` plus the cached
  pack when source SHA-256 hashes and import options match, producing the same bytes as a cold
  cook. Optional cooked-pack project loading is available via `loomis_editor_native --pack
  <file>`, `loomis_editor_headless_smoke --pack <file>`, or a browser-served
  pack requested with `?pack=.loomis/cooked.lmpack`; packed textures, meshes, and scripts take precedence over source
  files while scenes, models, and data assets stay authored sources. Tools → Profiler reports
  CPU frame average/peak, draw calls, mesh culling, tiles, and
  terrain/SDF/voxel chunk/triangle/build counts each frame.
- **Shared ECS UI shell** (`src/editor_ui.zig`): an exclusive full-screen Luau code editor
  screen (the normal shell and scene viewport are not built or rendered while it is open, which
  keeps code scrolling responsive; closing restores the previous editor shell), scene graph,
  definition list, inspector,
  tools/gizmo/camera/font controls (the Tools tab FONT section changes the global font
  scale with Font -, Font +, Reset, 0.5x, and 2x; every editor chrome text is scaled and the
  UI font is re-baked at the resulting sizes), reference panel, multi-scene File panel (open scene, new scene,
  save, save all), Scripts panel, tile authoring, and the viewport-first mobile Menu drawer,
  built from the same `ui.*` components and renderer as game HUDs. Widgets only queue `Action`
  values applied through the editor command path; document, selection, history, dirty state,
  and layout stay Loomis-owned. Text and numeric fields commit on Enter/focus loss so each edit
  is one semantic history entry. Phase 3 authoring speed adds multi-selection and box selection,
  subtree clipboard/reparent/reorder with edit-lock and tree filtering, snapping with editable
  increments and visible 2D/3D grids (Alt-drag bypasses snapping), a searchable command palette
  and shortcut reference (Ctrl/Cmd+P, Ctrl/Cmd+Z/Y/S/D/C/X/V and Delete, disabled in text
  fields), and a File-panel recovery section. Autosave writes per-scene copies under
  `.loomis/recovery/` without changing saved scenes or undo history; reload detects recovery
  copies, Restore is a normal document load that reports whether it differs from the saved file,
  and explicit Save or Discard clears the copy. Phase 4 adds an **Assets** panel with a
  searchable/filterable catalog of built-ins and manifest meshes, models, textures, sounds,
  tilesets, tilemaps, and scripts; texture/tileset/tilemap previews and missing/error states;
  path/import metadata (`scale`/`fit`); mesh/model/tilemap placement via the Place button, drag
  into the 2D/3D viewport at the cursor, or drag onto a tree node as a child; and behavior-flow
  attachment for script assets. Asset-reference inspector fields (mesh handles, UI textures, and
  behavior asset params) have a shared picker with search, Clear Field, and New Script for script
  fields. The same panel runs **Validate Project** over the shared
  `src/editor/project_validation.zig` checks (missing/malformed assets, scripts/behaviors,
  removed/incompatible behavior params, invalid models/tilemaps, duplicate/missing IDs, broken
  hierarchy, missing model/camera/reference targets); results show severity, scene, node, and
  direct locate/open actions. Validation also runs on project load and as a non-blocking play
  preflight warning. Phase 5 adds **prefabs and overrides** (see
  `docs/adr/0007-prefabs-and-overrides.md`): Promote to Prefab moves a selected subtree into a
  deterministic `.lprefab` project asset and replaces it with an instance; placed instances and
  nested prefabs expand into the scene tree/viewport/play world with stable local IDs and no
  runtime override components. Prefab instance/child rows show override markers and an override
  list/diff; inspector edits author transform, visibility, component, and behavior parameter
  overrides, with orphaned overrides retained and flagged. Controls include Revert to Prefab,
  Apply to Prefab (all or selected node), Add Child, Edit Source/Finish with all instances updating
  when the source edit finishes, Unpack Prefab, and Break Link into an independent variant asset. Prefab assets are
  listed in the Assets palette (search/filter/Edit Source) and can be placed or dragged
  like other assets; project validation reports missing/malformed sources, cycles, and orphaned
  overrides. Scene format v5 stores prefab links plus embedded instance data while v1–v4 scenes
  still decode.
- **Pixel editor**: selecting an editable image in **Assets** enables **Edit** for PNG textures
  and tilesets whose atlas resolves to a manifest PNG source; PPM/PGM, built-in, missing, or
  read-only images keep the button disabled with a short explanation. Opening builds an
  exclusive full-screen screen instead of the normal editor shell and bypasses scene viewport
  layout/rendering; closing returns to the same selected asset with refreshed thumbnails and
  previews. The canvas draws through the RHI with nearest sampling, a transparency checkerboard,
  pixel grid at high zoom, and tile boundaries for tilesets. Tools cover pencil, eraser,
  exact-colour bucket fill, eyedropper, pan, palette + alpha presets, zoom/fit, tile-grid toggle,
  and local undo/redo grouped per stroke; tool/undo/save/close shortcuts and pointer/touch input
  are owned by the pixel editor while open. Canvas navigation supports cursor-anchored mouse wheel
  zoom, two-finger pinch zoom/pan on touch, one-pointer panning with the Pan tool from anywhere in
  the canvas, and middle/right-mouse or Alt-drag panning without leaving the active drawing tool.
  **Edit Colour** opens an RGBA picker popup for the selected palette swatch (or the current
  custom/eyedropped colour) with red/green/blue/alpha sliders and editable numeric text fields
  (commit on Enter/focus loss), a live swatch/hex readout, and Apply/Cancel; applying updates the
  selected palette entry and drawing colour without dirtying the pixel document. Saving verifies
  the encoded RGBA8 PNG by decoding it
  first, checks the on-open source baseline on native so external changes are not overwritten,
  writes atomically through a temporary file, and reloads the runtime texture and tilemap/sprite
  users. Dirty close asks **Save & Close / Discard / Cancel** in-screen; failed saves keep the
  editor open. Images over the pixel/texture limits are rejected before opening. See
  `docs/pixel-editor-plan.md`; layers, selections, resizing, animation metadata, and image
  recovery copies remain out of scope.
- **Scripts, diagnostics, typings, hot reload**:
  - project scripts are loaded from `loomis.project` listings (ordinary files on disk on
    native, fetched from the served project folder on web);
  - play mode attaches scripts through `scene_runtime.ScriptBinder` into a generic Luau runtime
    (`src/editor/script_runtime.zig`) with the full typed `loomis.*` API over the forked ECS
    world, deferred commands, events, module `require`, and per-VM budgets;
  - invalid script edits surface diagnostics in the Scripts panel while keeping the previous
    working VM active; valid edits hot reload in place preserving state on native and browser;
  - `Generate Typings` writes `.loomis/generated/loomis.d.luau` on native and to the browser
    fallback workspace in the browser; `Open in IDE` launches the configured external editor on
    native (`--editor <command>` or `LOOMIS_EXTERNAL_EDITOR`, with `{path}` substitution, default
    `xdg-open`) and copies the script path to the clipboard as its browser fallback. `Copy Path`
    is always available. Launch/exit errors report the editor command and failure reason.
- **Asset hot reload**: project scripts, PPM/PGM textures, manifest meshes, `.lmdef` model
  definitions, and prefab source files (native) are watched (or polled in the browser for the
  non-prefab assets); valid changes rebind/redraw while editing, while invalid changes report
  diagnostics/status and keep the previous working data. Prefab source edits update instances
  without discarding overrides that still apply.
- **Play as a debugging loop (Phase 2 first slice)**: `Play Here` starts the forked play world
  with the selected camera node as the play camera (falling back to the authored active camera)
  without changing the authored camera or selection; the play-here camera override is cleared
  on stop. The top bar gains Pause/Resume, Step, Slow, and Restart controls. Pausing stops
  simulation time and script timers together (script keyboard input is disabled while paused
  and script input is cleared), single-step advances one fixed simulation step and forces
  paused, slow motion cycles 1x -> 0.5x -> 0.25x -> 1x, and restart rebuilds a fresh fork with
  reset timing. The viewport mode pill reports EDIT MODE / PLAYING / PAUSED, and continuous
  redraw/scheduling follows the run only while it is running (not while paused). In native
  Play mode, Escape releases captured pointer lock; Space jumps when no text field is active.
- **Native host** (`src/main_native.zig`): SDL3 window + one OpenGL 3.3 context shared by the
  Loomis RHI wrappers and UI renderer. Edits redraw on input/resize; the run schedules
  continuous frames only while playing and not paused. SDL clipboard hooks and IME text-editing
  events drive the shared UI input state, and SDL text input is started/stopped with text-field
  focus using the focused field's physical rectangle.
- **Browser host** (`web/host.js`, `web/index.html`): a minimal nonvisual JS host owns the single
  canvas WebGL2 context, supplies engine GL imports and clipboard hooks, bridges the Emscripten
  Luau module's typed callbacks through the shared `platform/web/luau_host.js` table (copied into
  the web build by `build.zig`), preloads manifest scenes/scripts/textures, and schedules rAF
  only when work is pending. The engine wasm module owns the editor chrome and input state; no
  DOM UI is rendered. A lazily created, invisible textarea is positioned over the focused text
  field as the browser IME/soft-keyboard sink. The build installs the host scripts under
  content-hashed filenames (`host-<hash>.js`, `luau_host-<hash>.js`) and generates
  `index.html` to reference them, preventing stale browser cache reuse. `zig build test` runs
  `tools/web_abi_check.zig` to verify the shared Luau callback table, field order, and
  Emscripten signatures match the Zig/C++ host ABI structs and bridge version.
- **DPR/IME/clipboard polish**: the canvas backing store renders at physical `devicePixelRatio`
  pixels while UI layout uses logical units scaled by the same ratio (logical viewport sizes
  still drive the mobile layout); copy/cut/paste use the browser Clipboard API with a
  synchronous in-host cache for `Ctrl/Cmd+V` and native SDL clipboard support; IME preedit and
  commit text render through the shared input controller on both targets, including browser
  composition events and soft-keyboard `beforeinput`/`input` routing. Android NativeActivity
  shows/hides the system soft keyboard as shared text inputs focus and blur, forwarding
  commits/deletions into the same controller.
- **Folder-backed browser projects**: `Connect Folder` in the File panel uses the browser File
  System Access API (`showDirectoryPicker`) to read a real project folder, reopens the live
  editor on that project, writes Save/Save All/typings changes back through directory handles,
  always shows the picker on Open Folder (it does not auto-reconnect a cached handle, so another
  project folder can be chosen), and watches directory handles for script/model/texture/mesh
  hot reload. Browsers without the directory picker use a complete fallback workflow: Save/Save
  All/typings writes persist the project snapshot in origin-private browser storage (OPFS) and
  reopen it on reload, `Import Files` loads a project folder through a hidden nonvisual directory
  input, and `Download ZIP` exports a standard stored ZIP archive of the current project.
- **Project menu**: the editor shows a project menu screen (an exclusive full-screen UI
  built on the shared ECS UI shell) before any project is loaded. It offers Continue Project
  (enabled only when a saved project exists and shows its name), New Project, Load Project
  from Folder, Load Project from Zip, and Load Example Project (with the example list).
  The menu stays open with an error/status when a load fails and closes after a successful
  project load.

## Shared ECS UI shell (Milestone 7)

The editor uses the shared plain-data ECS UI components and renderer exclusively: there is no
external UI toolkit, font library, or C++ editor facade dependency. `src/editor_ui.zig` builds the 6a–6d shell
(top bar, status/profiler strip, panel tabs, resizable panels, desktop side docking, mobile
drawer/tabs, play controls, virtualized scene/definition/scene/script lists, a generated
component/field inspector with Transform above Components/Add Component, tile/tileset
authoring with atlas/mask previews and layer controls, reference overlay controls, and shared
shell text-input/clipboard/IME/touch routing) from a transient keyed UI world and routes
widget/splitter/list/inspector/authoring actions through the existing editor command path.
The same UI vocabulary powers `apps/editor/project/scenes/ui_demo.scene` and play-mode HUD
scripts.

## Project menu

On startup the editor shows a project menu screen (an exclusive full-screen UI built on the
shared ECS UI shell) instead of the normal editor chrome. The menu offers:

- **Continue Project**: enabled only when a saved project exists; it shows the saved
  project's name. Browser: the snapshot stored in IndexedDB (`loomis-editor-projects`
  database, `projects` store, record key `latest` with `{ name, updatedAt, files }`).
  Native: the project path remembered in the state dir (`LOOMIS_EDITOR_STATE_DIR`,
  default `$XDG_STATE_HOME/loomis-editor` or `~/.local/state/loomis-editor`) in
  `last_project.txt`.
- **New Project**: creates a minimal blank project (manifest plus an empty scene).
- **Load Project from Folder**: browser File System Access directory picker; native SDL open
  folder dialog.
- **Load Project from Zip**: browser file input / native SDL open file dialog. ZIP entries
  may be stored or deflate-compressed; sizes and CRC32 are verified, one optional root
  folder is stripped, and `loomis.project` is required.
- **Load Example Project**: toggles the example list; each listed example is loaded from
  the bundled examples.

Example projects (animal hospital, editor project, editor world, NES platformer, slime
slasher, Wickhaven, sandbox) are bundled with the editor build: `zig build editor-web`
installs them under `editor-web/examples/<id>`, and the native package build installs them
under `zig-out/examples/<id>`. Native example resolution order: `LOOMIS_EDITOR_EXAMPLES`,
`--examples-dir <path>`, `zig-out/examples/<id>`, `<exe_dir>/examples/<id>`,
`<exe_dir>/../share/loomis-editor/examples/<id>`, then the repository `apps/*/project`
locations. The native editor accepts `--no-menu` to skip the startup menu and
`--examples-dir <path>` to point at the examples root. On the browser the menu opens
after the wasm host is ready; host-side menu requests (folder/ZIP/example actions) are
handled by the host and reported back to the runtime.

The headless smoke asserts the menu is closed by default, that `showProjectMenu`/
`hideProjectMenu` build and restore the exclusive menu screen, and that no menu request
is pending.

The Android editor APK (`tools/build_android.sh`) bundles the same example projects under
`assets/examples/<id>/` and stages them into app-private storage, so the bundled examples
load there too. Folder loading uses the Android Storage Access Framework picker; ZIP
selection is not available on Android and the menu reports it as unavailable.

## Build and run

Run from the repository root. Dependencies are pinned and cached under
`~/.local/share/loomis` by `./bootstrap.sh` (see the root `README.md` for prerequisites and
cache overrides). `./build.sh` runs the matching bootstrap automatically if a prefix is missing.

```sh
# Native
./bootstrap.sh
./build.sh
./run-editor-native.sh [project_dir] [font_path]

# Browser
./bootstrap.sh web
./build.sh web
python3 -m http.server 8787 --bind 127.0.0.1 --directory zig-out/editor-web
# open http://127.0.0.1:8787/index.html
```

`./build.sh` forwards extra arguments to `zig build` (for example,
`./build.sh native -Doptimize=ReleaseFast`). `build.zig` still accepts `-Ddeps-prefix=/path` or
the individual `-Dsdl3-prefix`, `-Dluau-prefix`, and `-Dluau-wasm-lib` options for manual
dependency layouts.

## Smoke tests

```sh
# Headless scripted UI smoke (no SDL/GL; runs in console/Termux)
./build.sh smoke-test
./zig-out/loomis_editor_headless_smoke apps/editor/project apps/editor/assets/LatoLatin-Regular.ttf
# Run the project's smoke scenarios only (headless project check)
./zig-out/loomis_editor_headless_smoke apps/editor/project apps/editor/assets/LatoLatin-Regular.ttf --scenarios
# Cook a project pack (also available as native --cook)
./zig-out/loomis_editor_headless_smoke apps/editor/project apps/editor/assets/LatoLatin-Regular.ttf --cook zig-out/demo.lmpack
# Open/check with a cooked pack
./zig-out/loomis_editor_headless_smoke apps/editor/project apps/editor/assets/LatoLatin-Regular.ttf --scenarios --pack zig-out/demo.lmpack
```

The headless smoke covers the editor UI logic without a display: selection, rename/transform
edits, undo/redo, gizmo drags, camera orbit/zoom/reset/add/use, definition tree (built-in +
project `.lmdef`) + model parameters/overrides with snapshot undo, add/delete, save,
multi-scene switching, scripts panel, typings, invalid/valid script hot reload, texture/model/
mesh hot reload, Luau play-mode updates and fork discard, the mobile drawer/inspector flow,
project folder switching, divider resizing/side docking, virtualized scene-list scrolling,
configurable external-editor launch, soft-keyboard editing, tilemap authoring, snapping/grid,
command-palette and shortcut flows, recovery copy write/reload/restore/discard with idle
redraw checks, asset palette search/filter/placement/drag-drop and picker assignment, pixel
editor eligibility/exclusive-screen gating/painting/undo-redo/save/texture refresh/external
conflict prompt/unsaved close prompt/tileset grid return flow, project
validation issue location with non-blocking play preflight, and prefab promote/placement/
behavior overrides/play expansion/source editing/save-reload/revert-apply/added children/removals/
unpack/break link/missing-source/cycle validation, data asset tables/form/search/edit/add/delete
with unknown-field preservation and undo, typed component/behavior data pickers, scenario
pass/fail reports, missing data/scenario validation, and a mobile Data-tab touch pass, plus
project cooking with baked fonts, incremental cache reuse, pack v4 section/font decoding,
pack-overrides-source loading, and legacy pack reads, plus authored `.lanim` clip loading,
play-mode animation stepping, completion holds, component schema inspection, and scene-save
round trips, plus sprite-flipbook clip/timeline authoring and named input action editing.

## Data assets and project scenarios

Projects can declare schema-driven tuning data without adding another hand-written panel per
feature. Add `dataschema = name = path` entries for `.ldschema` files and `data = name = path`
entries for `.ldata` files in `loomis.project`; both formats are deterministic line-oriented
text. Schemas support `string`, `number`, `integer`, `boolean`, and `enum` fields with optional
labels, defaults, and enum options. Record tables reference one schema (`schema = item`) and
store stable record IDs (`record = health_pack`) with `field.<name> = value` lines. Unknown
fields (for example fields added by a newer editor) and tables whose schema is temporarily
missing are retained verbatim and reported through validation rather than rewritten.

The shared Data panel (`Data / Test`) lists tables, searches records, edits fields in a
generated form, adds/deletes records through undoable history entries, and opens typed record
pickers for:

- authored `data.RecordRef` component fields (`schema` + `record`); and
- behavior parameters declared with `type = "data"` and `schema = "item"` (for example
  `Pickup`'s `use_item` parameter), which arrive in Luau hooks as `self.params.<name>` tables
  containing the record `id` and resolved typed fields.

The demo project ships `data/item.ldschema`, `data/items.ldata`, a typed HUD reference on
`scenes/ui_demo.scene`, and scenarios under `scenarios/`.

Project smoke scenarios (`.lscenario`, declared with `scenario = name = path`) run the same
fixed-step runner in the editor and headlessly. They select a scene, set behavior parameters or
component fields, inject keys/events, advance fixed `steps`, and assert entities, components,
positions, behavior parameters, logs, and events. Common directives look like:

```text
loomis_scenario = 1
name = pickup_flow
scene = scenes/level2.scene
set_param = Pillar | Pickup | amount | 3
set_param = Pillar | Pickup | use_item | sword
steps = 2
assert_entity = Pillar
assert_param = Pillar | Pickup | amount | 3
assert_position_y = Pillar | 3.75
assert_log = Pickup start amount=3 sound=blip item=Sword
```

Run scenarios from the Data panel (`Run All`, `Run Selected`) or headlessly for a project
check with the same runner and failure messages:

```sh
./zig-out/loomis_editor_headless_smoke apps/editor/project apps/editor/assets/LatoLatin-Regular.ttf --scenarios
```

A scenario run stops any current Play fork and leaves authored scenes, dirty state, and saves
untouched. Real-time input and arbitrary Luau side effects are not promised to be reproducible.

## File format compatibility and migration

Authored and cooked files follow the policy in `docs/adr/0008-file-format-versioning.md`.
`src/versioning.zig` records each format's current/minimum supported version and migration
policy; readers decode released older layouts, writers save the current layout, and newer or
retired versions fail with explicit diagnostics instead of being overwritten. Checked-in
released fixtures under `tests/fixtures/formats/` are exercised by `src/format_compat.zig`, and
compatibility tests cover scene v1-v4, asset pack v1-v3, project manifest v1, data/scenario/
model-definition v1, prefab/model/tile fixtures, and newer-version rejection.

## Lighting and materials

The 3D shader supports up to eight authored lights plus ambient light, roughness/metallic
specular shading, emissive surfaces, and an unlit override. Existing scenes without a
`render.Light3D` component keep the legacy single directional light automatically.

- `render.Light3D` component: `kind` (`directional`, `point`, or `spot`), `color`, `intensity`,
  `range`, spot inner/outer cone angles, and `enabled`. Directional/spot lights use the entity's
  `Transform3D` rotation (local -Y is the light ray); point and spot lights use its position.
- `render.Material3D` component: multiplies the renderable's `tint`, sets `roughness` and
  `metallic`, adds `emissive` colour, and optionally marks the surface `unlit` (base colour
  only) or `simple` (fixed normal-based key/fill/ambient shading that bypasses scene lights,
  giving top/front/side faces distinct shades without the light loop). It applies to mesh
  instances, terrain, SDF, and voxel entities; `render.MeshInstance3D.tint` and texture remain
  the base material inputs. Opaque 3D meshes are drawn front-to-back with backface culling and
  blending disabled; 2D batches and UI keep blending and no culling.
- Both components are authorable from the generic Add Component inspector and round-trip through
  scene saves.
- Older-hardware compatibility: the RHI queries GL/GLES3/WebGL2 capabilities at startup
  (texture size, uniform-vector limits, renderer/version strings), validates minimum limits,
  compiles a bounded light-capacity shader variant when uniform limits are low, rejects
  oversized texture uploads cleanly, and sanitizes finite/clamped material and light uniforms.
  The profiler line reports the active GL renderer/version plus max texture size, light
  capacity, and vertex/fragment uniform vectors.

## Animation clips (transform + 2D flipbook)

Project manifests can declare deterministic clips with `animation = name = path` pointing at
`.lanim` files (see `docs/adr/0009-basic-keyframe-animation.md`). Version 1 clips contain
`position`, `rotation` (Euler degrees), and `scale` tracks with `linear`, `step`, or `smooth`
interpolation; `@self` targets the animator entity, otherwise tracks address a runtime node by
name.

Version 2 adds sprite flipbooks:

```text
loomis_animation = 2
name = hero_walk
kind = sprite
sheet = 4, 4
loop = true
texture = hero_base
frame = 12 | 0.111111
frame = 13 | 0.111111
```

`sheet` gives the sprite-sheet columns and rows; each `frame = cell | hold_seconds` line selects
a zero-based sheet cell and its display time (or use `fps = N` with `frame = cell` for uniform
holds). Optional `target` names another scene entity (`@self` by default). The **Data** tab's
**2D Animation Clips** section creates/deletes clips and edits sheet, FPS, loop, target,
preview texture, and frame rows, with a timeline summary and undoable history.

Attach `animation.Animator` from the component inspector and choose a clip name, or play it from
Luau:

```lua
loomis.play_animation(entity, "hero_walk")        -- authored loop default
loomis.play_animation(entity, "attack_right", false) -- explicit one-shot override
```

The runtime adds/updates `animation.Animator` and restarts the clip at time 0. In play mode the
animation system advances `time`/`speed`, honors `loop` and `playing`, and applies transform
tracks or samples sprite UVs into `render.Sprite.uv` before scripts each fixed step. Scripts can
also control animator fields directly with `set_text`/`set_field`. Pausing play freezes
animation, and `Step` advances one animation/script step together.

## Named input actions

Projects bind semantic action names to physical keys in `loomis.project`:

```text
input_action = move_left = A, left
input_action = move_right = D, right
input_action = jump = space
input_action = shoot = F, J
input_action = dash = K
input_action = use = E
```

The **Data** tab's **INPUT ACTIONS** section edits keys, adds actions, and deletes them; changes
persist in the manifest and mark the project dirty. Scripts query actions instead of hardcoded
axis indices:

```lua
local mx = loomis.action_axis("move_left", "move_right")
if loomis.action_pressed("jump") then end
if loomis.action_held("shoot") then end
if loomis.action_released("use") then end
```

`action_pressed`/`action_released` are edge queries true only on the transition frame;
`action_axis(negative, positive)` returns -1, 0, or 1. The legacy numeric `loomis.input_axis`
remains available for existing projects.

## Collision queries and character controller

`src/collision.zig` provides deterministic collision queries without a full physics engine:

- `collision.Box3D`, `collision.Sphere3D`, `collision.Box2D`, and
  `collision.Character3D` authoring/runtime components (with conservative world-space AABBs
  derived from transforms and optional `render.Scale3D`);
- ray and overlap queries against colliders, terrain heightfields, SDF fields, voxel
  occupancy, and mesh bounds; `loomis.raycast3d` mesh hits use an AABB broad phase followed
  by a triangle-precise fine phase when the host provides pickable mesh geometry;
- axis-separated character movement with wall sliding and grounded checks.

Project scripts can use:

```lua
local hit = loomis.raycast3d(ox, oy, oz, dx, dy, dz, max_distance, layer_mask)
-- hit = { entity, distance, point={x,y,z}, normal={x,y,z}, kind="box"|... } or nil
local nearby = loomis.overlap_sphere3d(x, y, z, radius, layer_mask)
local moved = loomis.move_and_slide(entity, dx, dy, dz)
-- moved = { position={x,y,z}, grounded, collided, hits } or nil
```

`move_and_slide` uses `collision.Character3D.half_extents` and `collision_mask` when present,
queues the new `Transform3D` position through the normal command path, and updates the
component's `grounded` field. `collision.Character3D.eye_offset` configures the shared
first-person camera's eye height above the character centre (default `0.75`; the Animal
Hospital project uses `0.6` with `{ 0.32, 0.5, 0.32 }` half extents for a 1.1 m eye height).
This is intentionally a query/controller layer rather than a general rigid-body physics
engine.

## 2D gameplay component kit

`src/gameplay2d.zig` supplies reusable prefab-authorable 2D components stepped by the host
after scripts each fixed frame:

- `gameplay.Character2D` — platformer actor with acceleration/friction/gravity/jump fields,
  grounded state, one-way platforms, and collision against an optional tilemap collision mask
  (`tilemap` + `tile_size`) plus `collision.Box2D` colliders. Scripts set `input_x` and
  `jump_requested`; the host consumes/resets them after moving the entity's `Transform2D`.
- `gameplay.Health` — current/max HP, configurable invulnerability window, and dead state.
- `gameplay.Hitbox2D` / `gameplay.Hurtbox2D` — team/layer-filtered rectangles; active
  overlaps apply damage through `Health` once per i-frame window.
- `gameplay.Hazard` — contact-damage region applied to overlapping characters/hurtboxes.
- `gameplay.Pickup` — radius pickup that emits `pickup.collected` (text = `kind`) and
  despawns when `consume` is enabled.
- `gameplay.Trigger` — area emitting `trigger.entered` / `trigger.exited` (text = `id`),
  with optional `once`.
- `gameplay.Door` — area that queues a room transition on overlap and emits
  `door.entered` / `door.failed` (text = `target_room`).
- `gameplay.CameraFollow2D` — smooth/deadzone/offset follow for `render.Camera2D`, optional
  clamp to the target's tilemap bounds.

Damage events emit `gameplay.hit` / `gameplay.dead` with the entity handle as the numeric
payload. `collision.Box2D.one_way` and tileset `one_way` flag (bit 8, toggleable in
Tools → Tile Authoring) provide jump-through platforms. All kit components are listed in the
generic Add Component inspector and round-trip through scenes/prefabs.

## UI components

The editor authoring catalogue (`src/editor/component_schema.zig`) includes the shared UI
components: `ui.Root`, `ui.Layout`, `ui.Style`, `ui.Text`, `ui.Image`, `ui.Button`,
`ui.Toggle`, `ui.Range`, `ui.TextInput`, `ui.Scroll`, `ui.Splitter`, and `ui.Joystick`
(under the `UI` category). To add one to an entity, select a node in the scene graph/inspector, open the
authoring components list, and click the matching available entry. The component is added to
the node's authored components; use the node's parent/child relationships (as with any other
component) to compose UI trees. `ui.Bounds` is derived runtime state and is intentionally not
in the authoring picker.

`ui.Layout` exposes all layout fields in the generated inspector: lengths (`auto`, `px`, `%`,
`vw`, `vh`), edge shorthand (`top, right, bottom, left` or one repeated value), flex
direction/justify/align enums, flex grow/shrink/basis, gap, insets, anchor/offset, overflow,
and visibility. `ui.Style` exposes background RGBA, border RGBA, border width, and corner
radius. `ui.Text` exposes fixed-capacity UTF-8 text, font asset ID, pixel size, line height,
color, alignment, wrapping, and clip/ellipsis overflow. `ui.Image` exposes a stable texture
asset ID, tint, source UV rectangle, and stretch/contain/cover fit. Widget components expose
button/tab state, toggle checked/disabled, range value/min/max/step, text input
value/placeholder/kind/read-only state, scroll axes, splitter drag axis, and joystick
x/y/dead-zone/disabled/jump state. `ui.Joystick` draws a circular base and knob; pointer drags
emit `ui.press`/`ui.release` plus `ui.joystick` events whose payload is `"x,y"` in `[-1, 1]` with
y up. With `jump` enabled (the default) the base and drag origin move to the pointer-down
location while held and return to the layout centre on release. Button labels become round when authored with a square size and a half-size corner
radius.

The engine UI pipeline measures text and images during layout, rasterises TrueType glyphs
through the self-contained `src/ui/text.zig` font provider, resolves project textures and
generated tile/mask previews through `src/ui/texture.zig`, and renders shapes, images, and
glyphs through the shared RHI with DPR scaling and scissor clipping. `src/ui/input.zig`
provides the platform-neutral widget state machine: pointer/key hit testing, focus traversal,
text editing with caret/selection/clipboard/IME, scroll offsets applied through layout, and
splitter drag events.

`apps/editor/project/scenes/ui_demo.scene` demonstrates the full shared UI vocabulary: a
rounded/bordered panel, title label, fitted image child, button with a child text label,
checkbox toggle row, range slider, text input, scrollable list with scrollbar, and a
splitter bar. `HUD Label` also carries a typed `data.RecordRef` component (`schema = item`,
`record = health_pack`) so the UI demo exercises the data picker and validation path alongside
the shared UI components. Widget hover/active/focus/disabled/selected visuals come from the built-in
`src/ui/theme.zig` dark theme; text inputs render their transient edit buffer, selection,
caret, and IME preedit from the UI controller. Pressing Play/Play Here on the UI demo scene
runs `scripts/hud_demo.luau`: play-mode HUD input is delivered as named script events
(`ui.click`, `ui.toggle`, `ui.range`, `ui.commit`, `ui.scroll`, `ui.drag`, `ui.press`,
`ui.release`, `ui.joystick`, ...) and the script
updates authoritative UI components through `loomis.set_field`/`loomis.set_text`, including
`ui.Text.text` and `ui.TextInput.value` fixed-capacity text fields. Engine-level HUD layout,
text/image draw-list, widget-state rendering, input interaction, play fork/snapshot/restore,
and glyph-atlas tests run under `zig build test` without SDL, a UI toolkit, or libc.

## Publishing to GitHub Pages

`.github/workflows/pages.yml` runs on pushes to `main` (and manually via `workflow_dispatch`):
it provisions Zig 0.17.1 and Emscripten 3.1.74, builds/caches the pinned Luau 0.751 prefixes,
checks for removed UI-toolkit leftovers, runs the headless smoke test, builds `editor-web` with
`./build.sh web`, and publishes `zig-out/editor-web` to the `gh-pages` branch with
`peaceiris/actions-gh-pages`. Enable
**Settings → Pages → Deploy from a branch → `gh-pages` / `/(root)`** once in the repository
settings to serve it.

## Current scope and remaining polish

Implemented for the Phase 5 editor flow: scene/definition trees, inspector with resolved model
state and overrides, viewport picking and interactive gizmos, camera navigation/management,
editor-only reference bitmap overlay, project/scene save + switching, play-in-editor with Luau
module loading and state-preserving hot reload, script diagnostics/typings/external-IDE launch,
and script + texture hot reload on both targets.

Phase 5.1 polish is complete for the desktop/browser editor flow: DPR, IME, clipboard,
resizable/dockable panels, virtualized lists, fallback browser persistence, configurable external
editor launch, nested/expression-capable `.lmdef` generators, and generic definition parameters
are all implemented and covered by the headless smoke suite. The browser editor is published to GitHub
Pages by `.github/workflows/pages.yml` on pushes to main. The NativeActivity Android editor
target (`platform/android/`, GLES3 RHI + shared ECS UI shell + Luau) is built by
`.github/workflows/android.yml` with `./bootstrap.sh android` and `./build.sh android`
(`tools/build_android_deps.sh` / `tools/build_android.sh`); it bundles `apps/editor/project`
and the Lato font as APK assets and supports touch/DPR input, shared text-input soft-keyboard
entry/deletion, panel drag scrolling, and an in-memory clipboard. Open Folder uses the Android
Storage Access Framework tree picker, copies the selected project into app-private storage as
`opened_project`, and reopens that copy on the next launch; project file saves are mirrored back
to the originally selected folder through the persisted tree permission. Tapping the code editor
re-requests the soft keyboard after it was dismissed with the Android back button. It follows the device orientation and supports
portrait and landscape. Android system-bar/display-cutout insets are forwarded from the
activity to the shared editor layout, keeping the top bar and bottom tabs/status controls above
3-button navigation bars and cutouts in both orientations. Richer IME composition and viewport
touch gestures remain future polish.
