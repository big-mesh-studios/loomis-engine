# Loomis Animal Hospital proof slice

A hand-editable Loomis project recreating the current `spacescape-places/animal-hospital`
demo flow on Loomis's own ECS/Luau API. It is editor-openable and playable from editor Play
mode as well as the thin standalone hosts; see
[`docs/animal-hospital-editor-port-plan.md`](../../docs/animal-hospital-editor-port-plan.md)
for the port plan, verification status, and remaining desktop/mobile checks. The reference project is itself a work in progress;
this slice ports its existing intake loop:

1. Melty arrives at the front door, walks to the reception counter, waits, and nags on the
   reference tick schedule.
2. Use the reception camera → receipt photo overlay appears and forms appear on the counter.
3. Fill out the forms → Melty waits patiently.
4. Use the computer → forms are marked processed.
5. Use the printer → a patient label appears on the counter.
6. Pick up the label, then interact with Melty at the counter → Melty is served and walks
   a navigation route to one of the five patient rooms.

## Controls

- `W` / `S` or `Up` / `Down` — move forward / back
- `A` / `D` or `Left` / `Right` — strafe left / right
- Mouse — click the game screen to lock the pointer, then move the mouse to look around
- `Esc` — release the mouse pointer; use the window close button to exit
- `Enter` — start the next shift when the shift report is shown
- `E`, `F`, or left click — interact with the interactive object under the centre crosshair;
  `E`/touch `USE` also starts the next shift when the shift report is shown
- `Space` — jump
- Touch — the on-screen `ui.Joystick` moves/strafes, drag the game view to look around, the
  round `USE` button (above) interacts, and the round `JUMP` button (bottom-right) jumps. A
  round button at the top right requests fullscreen and locks the screen to landscape; tap it
  again to leave fullscreen.
- Hot reload: save `project/scripts/main.luau` or any required module (`actions.luau`,
  `navigation.luau`, `level_data.luau`). Native polls the project `scripts/` directory; browser
  polls the served `scripts/` folder (or point `?scriptBase=...` at the project scripts folder).
  `main.luau` implements `on_save_state`/`on_load_state`, so a successful reload keeps the
  existing level/prop/patient entities, HUD, and round state instead of rebuilding the world.
  Compile/runtime errors keep the previous callbacks and module source active.

## Project layout

```text
apps/animal-hospital/
  project/
    loomis.project
    scenes/hospital.scene  -- authored level node, props, lights, cameras, player, HUD + touch controls
    levels/hospital.llevel -- deterministic structural walls/floor/ceiling/desk asset
    scenarios/hospital_play.lscenario -- headless Play smoke check
    scripts/main.luau       -- gameplay/round state machine, intake flow, HUD + touch controls
    scripts/actions.luau    -- required journey actions (walkTo, waitAtCounter, waitInBed)
    scripts/navigation.luau -- required waypoints, room paths, and patient entry
    scripts/level_data.luau -- retained reference level data used by the journey
    assets/models/*.3mf     -- one-time conversions of the reference .sdfmod props
    assets/font.pgm, blip.ogg
  src/runtime.zig           -- thin shared-project consumer: scene/level/play session, player, HUD
  src/main_native.zig       -- SDL3 + OpenGL 3.3 host
  src/main_web.zig          -- wasm host
  web/index.html            -- standalone browser page with fullscreen control
```

Convert or regenerate a prop from its `.sdfmod` source with the repo-root Node script:

```sh
node tools/sdfmod-to-3mf.mjs apps/animal-hospital/project/assets/models/<name>.sdfmod
```

It meshes through the `sdf-modeller` TypeScript libraries at high resolution, then runs an
exact coplanar triangle decimation pass before writing the Loomis `.3mf` convention. The
sibling `big-mesh-studios` checkout is required (override with `BMS_ROOT`).

The editor project is authoritative. The standalone hosts load the same cooked pack, scene
document, level asset, player controller, shared `ui.*` HUD, and Luau scripts that the editor
uses for preview and Play mode.

## Host scripting additions used here

- `loomis.mesh(name)` resolves a cooked mesh asset to the handle stored in `MeshInstance3D.mesh`.
- `loomis.set_move_input(strafe, forward)` adds the touch joystick's analog movement axes; call
  with `0, 0` on release. `loomis.jump()` requests an edge-triggered jump.
- Shared HUD entities are updated with `loomis.set_text`/`loomis.set_field`. Play-mode UI input
  delivers `ui.press`/`ui.release` (button entity handles) and `ui.joystick` (`"x,y"` payload);
  the button and joystick visuals come from `ui.Button`, `ui.Style` corner radius, and
  `ui.Joystick` component fields.
- Existing generic ECS commands (`spawn`, `insert`, `set_field`, `set_vector`,
  `set_position3d`, `despawn`, `query`) spawn Melty, forms, and the printed label dynamically.
  Run `zig build luau-types` and generate `loomis.d.luau` into
  `project/.loomis/generated/` for external IDE completion.

## What is ported literally

- Structural walls, openings, reception desk, floor, and ceiling from the reference level
  (`hospital.llevel`), including collision AABBs matching the visible structural mesh.
- Chair, bed, and reception prop placement/yaw/scale from the reference level, transformed by
  `-290.9141, -56.4033, -25.3969` and scale `0.1`.
- Converted SDF props/patient as checked-in `.3mf` meshes regenerated from the spacescape
  `.sdfmod` files with `tools/sdfmod-to-3mf.mjs`, using per-prop voxel sizes tuned to the
  previous reference triangle budgets (bed `0.051292`, camera `0.067604`, chair `0.040777`,
  computer `0.043081`, printer `0.042963`, Melty `0.178058`, label `0.066134`) plus exact
  coplanar decimation. The eight reference prop meshes total 45,784 triangles / ~474 KB of
  `.3mf` files; `forms.3mf` is two boxes and decimates exactly to 244 triangles regardless of
  voxel size, while `dna-machine.3mf` adds 1,512 triangles / 16 KB.
- All hospital renderables (level, authored props, and script-spawned Melty/forms/label) use
  `render.Material3D.simple` fixed normal-based directional/ambient shading instead of the
  full 8-light loop; authored `render.Light3D` entities remain in the scene for lighting
  detail but are bypassed by the simple path. Opaque 3D draws are sorted front-to-back,
  backface-culled, and drawn without blending.
- A centre-screen crosshair (`HUD Crosshair`) targets interactive objects through a
  camera-ray `loomis.raycast3d` on layer 4: an AABB broad phase followed by triangle-precise
  mesh picking, so thin props like the printed label are chosen over an enclosing printer AABB
  only where the rendered surface is actually under the crosshair. Using with the crosshair on
  empty space does nothing. Touch `USE` sits above `JUMP` in the bottom-right stack.
- The hospital player uses `collision.Character3D.half_extents` `{ 0.32, 0.5, 0.32 }` and
  `eye_offset` `0.6` (authored at `y=0.5`), giving the reference 1.1 m first-person eye height.
  Projects can adjust `collision.Character3D.eye_offset` per player; the shared controller
  keeps its 0.75 default when no component overrides it.
- The intake journey action coroutine (`walkTo`, `waitAtCounter`, `waitInBed`), patient
  turn/walk/tick constants, nag lines, navigation waypoints/rooms `bed-1..bed-5`, photo/forms/
  computer/printer/label state machine, and computer panel timing.

## Deliberately simplified for the proof slice

- The reception photo is an overlay card rather than a GPU render-target capture; security
  cameras/monitors and dialog-choice flow are not in the current playable loop yet.
- Module loading uses Loomis project `require`: each module is a manifest `script = name = path`
  entry (packed into the project pack) and loaded from `main.luau` with `require("actions")`,
  `require("navigation")`, and `require("level_data")`. Module sources are reloaded with the
  same state-preserving hooks when edited.
- Touch controls are game-specific Luau + authored shared UI entities; a reusable joystick
  prefab can package this pattern later without changing the engine UI controls.

## Run

```sh
# Cook only
zig build animal-hospital-cook

# Native
./bootstrap.sh
./build.sh animal-hospital-native
./run-animal-hospital-native.sh

# Open the editable project in the Loomis editor (also works via editor-native [project])
./build.sh native
./run-editor-native.sh apps/animal-hospital/project

# Browser
./bootstrap.sh web
./build.sh animal-hospital-web
./serve-animal-hospital-web.sh        # serves zig-out/animal-hospital-web on port 8771
# open http://127.0.0.1:8771/index.html (use the device LAN address from a phone)
```

The browser Luau static libraries are built with `-fexceptions` by `./bootstrap.sh web`
(see the sandbox README).
