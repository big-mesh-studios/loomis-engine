# Loomis Animal Hospital proof slice

A hand-editable Loomis project recreating the current `spacescape-places/animal-hospital`
demo flow on Loomis's own ECS/Luau API. The reference project is itself a work in progress;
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

- `W` / `S` — move forward / back
- `A` / `D` — strafe left / right
- `Left` / `Right` arrows — turn
- `E`, `Space`, `Enter`, or left click — interact with the nearest prompt target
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
    scripts/main.luau       -- gameplay/round state machine, intake flow, hot-reload state hooks
    scripts/actions.luau    -- required journey actions (walkTo, waitAtCounter, waitInBed)
    scripts/navigation.luau -- required waypoints, room paths, and patient entry
    scripts/level_data.luau -- required wall centerlines, furniture/lamps, and palette
    assets/*.obj            -- placeholder meshes for furniture, patient, and counter props
    assets/font.pgm, blip.ogg
  src/runtime.zig           -- first-person player, collision, HUD, mesh lookup, Luau host
  src/main_native.zig       -- SDL3 + OpenGL 3.3 host
  src/main_web.zig          -- wasm host
  web/index.html
```

## Host scripting additions used here

- `loomis.mesh(name)` resolves a cooked mesh asset to the handle stored in `MeshInstance3D.mesh`.
- `loomis.set_hud(slot, text)` drives the prompt (0), narration (1), toast (2), and reception
  photo card (3).
- `loomis.set_hud_panel(label, value, max)` draws the progress panel.
- Existing generic ECS commands (`spawn`, `insert`, `set_field`, `set_vector`,
  `set_position3d`, `despawn`, `query`) build the entire level from Luau. Run
  `zig build luau-types` and generate `loomis.d.luau` into
  `project/.loomis/generated/` for external IDE completion.

## What is ported literally

- The wall centerlines copied from `animal-hospital.json` (`walls-107--291--36--25`).
  They are drawn as overlapping box segments with a collision AABB per segment, so joints
  are covered without a CSG pass. Door gaps are the gaps between line runs.
- Chair, bed, and counter prop placement/yaw from the reference level, transformed by
  `-290.9141, -56.4033, -25.3969` and scale `0.1`.
- The intake journey action coroutine (`walkTo`, `waitAtCounter`, `waitInBed`), patient
  turn/walk/tick constants, nag lines, navigation waypoints/rooms `bed-1..bed-5`, photo/forms/
  computer/printer/label state machine, and computer panel timing.

## Deliberately simplified for the proof slice

- The SDF level shapes and `.sdfmod` props/patient are represented by generated placeholder
  OBJ meshes and boxes. Direct `.sdfmod` loading/meshing is Phase 6 work; Phase 5 editor work
  can refine the walls and props.
- The reference's SDF cut-outs are approximated by opening the reception side wall so the
  player can reach the counter props. `reception-desk` is represented by a wooden counter box.
- The reception photo is an overlay card rather than a GPU render-target capture; security
  cameras/monitors and dialog-choice flow are not in the current playable loop yet.
- Module loading uses Loomis project `require`: each module is a manifest `script = name = path`
  entry (packed into the project pack) and loaded from `main.luau` with `require("actions")`,
  `require("navigation")`, and `require("level_data")`. Module sources are reloaded with the
  same state-preserving hooks when edited.

## Run

```sh
# Cook only
zig build animal-hospital-cook

# Native
zig build animal-hospital-native \
  -Dsdl3-prefix=/tmp/opencode/deps/sdl3 \
  -Dluau-prefix=$HOME/.local/share/luau/0.751
./zig-out/loomis_animal_hospital_native

# Browser
zig build animal-hospital-web \
  -Demxx=$HOME/emsdk/upstream/emscripten/em++ \
  -Dluau-prefix=$HOME/.local/share/luau/0.751 \
  -Dluau-wasm-lib=$HOME/.local/share/luau/0.751-wasm/lib
python3 -m http.server 8771 --bind 127.0.0.1 --directory zig-out/animal-hospital-web
# open http://127.0.0.1:8771/index.html
```

The browser Luau static libraries must be built with `-fexceptions` (see the sandbox README).
