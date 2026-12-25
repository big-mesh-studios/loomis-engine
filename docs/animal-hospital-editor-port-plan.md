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
4. **Resolution.** Convert models at the finest sdf-modeller viewport slider resolution
   (`0.0625`), using marching cubes. Where spacescape Animal Hospital uses a finer per-instance
   resolution (computer/camera `0.01`, Melty `0.02`), evaluate and keep the finer result if needed.
   Report triangle counts/file sizes to catch unexpectedly heavy assets.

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

Phases 1–5 are implemented: `.sdfmod` props were converted once to `.3mf`; `src/level_geometry.zig`
provides the versioned `.llevel` asset, meshing, colliders, and editor authoring; the hospital
scene/level/project run in editor preview/Play and in the thin native/web standalone hosts;
`src/first_person.zig` provides spacescape-style accelerated movement, jumping, collision, and
mouse look; Play-mode HUD uses shared `ui.*` components, including the new `ui.Joystick` control
for touch movement and round `ui.Button` controls for Use/Jump. Web Play locks the pointer on
click, supports touch drag-look, and the standalone mobile page includes a fullscreen-landscape
button. `serve-animal-hospital-web.sh` launches the browser build. Further polish: reusable
joystick prefab packaging and replacing the reception photo overlay with a render-target capture.
