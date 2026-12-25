# Animal Hospital editor port plan

Date: 2026-12-25

## Goal

Bring the spacescape Animal Hospital demo into Loomis as a real editor-openable project. A user
must be able to open the project in the Loomis editor, see the hospital floor, ceiling/roof, walls,
and props, adjust structural geometry (especially wall runs) in the editor, save/reload, and play
the intake flow in the existing editor Play mode. The standalone `apps/animal-hospital` native and
web hosts remain thin consumers of the same project.

## Decisions

1. **One-time model conversion.** Convert the current spacescape `animal-hospital` `.sdfmod`
   assets once to `.3mf` and check the outputs into the Loomis project. Future model updates are
   made manually through the sdf-modeller app; no maintained converter is added to either repo.
   A temporary Node/TypeScript conversion script (run from the spacescape workspace so it can
   reuse `@big-mesh-studios/csg` and `@big-mesh-studios/meshing`) will be used for the one-time
   conversion and removed afterwards.
2. **Structural geometry asset.** Add a versioned deterministic `.llevel` project asset. It stores
   wall runs, boxes/slabs, and extruded polygon prisms. A lightweight scene component references
   the level asset. This follows the existing tilemap asset pattern and avoids moving large point
   arrays through generic ECS reflection or changing scene serialization.
3. **Thin standalone consumers.** The editor project (`apps/animal-hospital/project`) is the
   source of truth. The dedicated animal-hospital native/web apps load the same project/assets and
   share gameplay/controller code where practical instead of maintaining a separate hard-coded
   scene builder.
4. **Resolution.** Match the geometry spacescape Animal Hospital actually renders at runtime:
   marching cubes with its `FIGURE_MESH_BUDGET` (max 48 samples on the longest axis, min 6),
   per-instance resolutions where set (chair `0.12`, bed `0.1`, computer/camera `0.01`, Melty
   `0.02`) and the derived default (`min(1.0, longest/16)`) for printer/forms/label. This keeps
   visual parity while avoiding the 5–7× heavier sdf-modeller print resolutions. Report triangle
   counts/file sizes to catch unexpectedly heavy assets.

## Work plan

### Phase 1 — 3MF audit and one-time conversion

- Audit/harden `src/assets/three_mf.zig` against actual sdf-modeller/game-export 3MF output:
  units, Z-up to Y-up conversion, deflated ZIP, per-corner colours, object naming if emitted.
- Add/verify tests for the converted models and loading in editor/cook/native/web paths.
- Run a temporary Node conversion script from spacescape for:
  `hospital-bed`, `hospital-camera`, `hospital-chair`, `hospital-computer`,
  `hospital-printer`, `melty`, `forms`, `label`.
- Write `.3mf` outputs into `apps/animal-hospital/project/assets/models/` with stable names
  (`bed`, `camera`, `chair`, `computer`, `printer`, `patient`, `forms`, `label`).
- Verify scale/bounds/colours match the reference placement and update the manifest mesh entries.

### Phase 2 — Structural geometry primitives and `.llevel` asset

- Add `src/level_geometry.zig`:
  - deterministic versioned `.llevel` parse/encode (and compatibility fixture);
  - walls: polylines, height, thickness, per-line side, mitred corners, optional door/window
    openings, colour/material;
  - boxes/slabs: position/size/yaw/colour/material;
  - extruded polygon prisms/slabs for ceiling/roof outlines;
  - CPU mesh generation with vertex colours and collision AABBs;
  - wall/prism geometry matches collision geometry.
- Register `level = name = path` manifest assets and load them through the project session/runtime
  and all hosts (native, headless, web, Android).
- Add runtime/editor rendering + picking support and structural asset updates/hot reload.
- Convert the spacescape level data into an initial hospital `.llevel`:
  walls item, floor box, ceiling polygon, reception desk, and visible cut-out openings.

### Phase 3 — Editor structural authoring

- Implement the existing `Walls` tool placeholder:
  - draw wall polylines by clicking on the active horizontal plane;
  - finish/close with click/Enter, cancel with Escape;
  - select points/segments, move points with the viewport and inspector;
  - add/delete segments/points; edit height, thickness, side, colour/material;
  - optional doorway/window opening editing.
- Add structural box/slab and polygon-prism creation/edit controls.
- Ensure structural edits use existing undo/redo, dirty/save, validation, and headless smoke.
- Show walls/floor/ceiling in the editor viewport and allow selecting them from the scene.

### Phase 4 — Editor-openable hospital project and playable game

- Add `apps/animal-hospital/project/scenes/hospital.scene` with the structural level node,
  converted prop meshes, lights, and cameras.
- Update `main.luau`/modules to use authored entities instead of building geometry at startup;
  retain dynamic Melty/forms/label spawning and the intake flow.
- Port HUD prompt/narration/toast/photo/computer panel to shared `ui.*` entities updated by script.
- Add a reusable first-person controller/camera path for editor Play mode using shared collision
  queries, camera updates, keyboard/touch interaction, and Use input.
- Keep standalone native/web hosts as thin consumers of the same project/runtime.

### Phase 5 — Verification

- `zig build test` and new unit/fixture tests for `.llevel`, wall/prism meshing, and 3MF inputs.
- Headless editor smoke: open hospital project, view structural geometry, adjust a wall, undo/redo,
  save/reload, Play mode runs the intake flow.
- `./build.sh web`, browser Playwright load, `zig build android-editor-core`, UI-clean check.
- Report converted model triangle counts/sizes and 3MF loader results.

## Implementation status (2026-12-25)

Phases 1–5 are implemented. Later follow-up work is also included in the current `wip` branch:

- **Assets and project**: `.sdfmod` props were converted once to checked-in `.3mf` meshes at
  spacescape's runtime `FIGURE_MESH_BUDGET` resolutions (52,260 model triangles, ~506 KB of
  `.3mf` files, ~8.2 MB cooked pack); `hospital.llevel` holds the structural
  walls/openings/floor/ceiling/reception desk; the editor-openable `hospital.scene` project is
  the source of truth for the editor and the thin native/web standalone hosts. The converted
  meshes use neutral white tint so vertex colours are preserved. Static and script-spawned
  meshes use `render.Material3D.simple` cheap normal-based directional/ambient shading instead
  of the full scene light loop.
- **Editor and runtime**: `src/level_geometry.zig` provides versioned deterministic `.llevel`
  encode/decode, meshing, colliders, and editor structural authoring (Walls tool, boxes/slabs,
  polygon prisms, inspector fields, undo/redo, save/reload). Scene document v6 `.level` nodes
  reference level assets; native, web, headless, and Android editor hosts pass level files into
  the shared runtime.
- **Gameplay and controls**: the shared `src/first_person.zig` controller provides
  spacescape-style acceleration, collision sliding, jumping, mouse look, and pointer lock.
  `collision.Character3D` carries a per-player `eye_offset`; the hospital authors half extents
  `{ 0.32, 0.5, 0.32 }` and `eye_offset` `0.6` (1.1 m eye height, matching spacescape), while
  the shared default remains 0.75. Opaque 3D meshes draw front-to-back with backface culling
  and blending disabled; 2D and UI batches remain blended and unculled.
  Play-mode HUD uses authored shared `ui.*` entities; scripts update them through normal ECS
  commands. A centred `HUD Crosshair` targets interactive props/characters through
  `loomis.raycast3d` on a dedicated interaction layer, using an AABB broad phase and
  triangle-precise mesh fine phase; use input only acts on the object actually under the
  crosshair. Touch controls use the standard `ui.Joystick` component plus round `ui.Button`
  entities for Use/Jump (Use above Jump in the bottom-right stack), with touch drag-look and
  an analog `ui.joystick` script event.
- **Mobile web**: clicking Play locks the pointer on desktop; touch drag looks around; the
  standalone page includes a round fullscreen-landscape toggle matching spacescape's behavior.
- **Helpers**: `serve-animal-hospital-web.sh`, `run-animal-hospital-native.sh`, and
  `run-editor-native.sh` launch the built web/native targets.

### Verification completed in this workspace (Termux)

- `zig build test`
- `./build.sh test` and full headless smoke (518 PASS)
- `hospital_play.lscenario` (`[PASS] hospital_play`, including HUD prompt/touch-entity assertions)
- `./build.sh editor-web` and `zig build android-editor-core`
- Playwright checks against the standalone web build for pointer lock/non-locking HUD clicks,
  touch joystick movement, touch drag-look, Use interaction, Jump, and fullscreen/landscape
  toggle calls

### Remaining verification and follow-ups

- **Desktop PC**: build/run `editor-native` and `animal-hospital-native` and verify SDL
  relative-mouse/pointer lock, rendering, gameplay, and game pack loading:
  `./build.sh native && ./run-editor-native.sh`;
  `./build.sh animal-hospital-native && ./run-animal-hospital-native.sh`.
- **Real mobile device**: test the served web build for touch controls, safe-area layout,
  fullscreen-landscape behavior, and hot reload. Headless Chromium on Termux crashes SwiftShader
  on any WebGL triangle draw (including a minimal triangle test), so browser screenshots could
  not be validated locally; logic/state was verified through the wasm exports and pointer events.
- **Android**: build/install the editor APK (`./build.sh android`) on a device. The Android editor
  core compiles and now loads `.llevel` assets, but APK/device verification was not possible here.
- **Optional polish**: package the touch joystick/buttons as a reusable prefab; replace the
  reception-photo overlay card with a render-target capture; optionally expose fullscreen in
  editor mobile Play as well.
