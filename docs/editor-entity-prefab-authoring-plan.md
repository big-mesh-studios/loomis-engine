# Editor Entity / Prefab Authoring Plan

Status: in progress (started 2027-01-01; M1–M4 complete, M5 next; M5 export design
settled as prebuilt player containers)

## Goal

Make placed game entities first-class editor-authored objects and give Luau a supported
runtime spawn path, so games like a Mega Man-style action platformer can be built primarily
from the editor:

1. Prefab instances are placed in room scenes with transforms/overrides (authored source).
2. Gameplay scripts can spawn prefab instances at runtime with `loomis.spawn_prefab`.
3. Room loading derives active entities/collision occupancy from scene objects.
4. A reusable 2D gameplay component kit follows (character/actor, hitbox/hurtbox, hazard,
   pickup, trigger, camera follow).
5. Visual 2D animation clips and named input actions complete the authoring loop.

## Current foundations

- Tilemaps (.tilemap), tileset collision flags, review rendering, and runtime collision
  masks are editor/authored-source driven.
- Scene documents support nodes, transforms, components, behaviors, and prefab instances
  with overrides and additions.
- The editor can place prefab instances from the Assets panel and MCP (`prefab_place`).
- `SceneRuntime.syncOverlay` loads room scenes over a persistent root scene.
- Luau has `loomis.spawn()` for low-level entity construction, plus `insert`/`remove`,
  `set_field`/`set_vector`/`set_text`, transforms, `set_parent`, and `despawn`.

## Workstream 1 — Editor-authored prefab entities in room scenes

### Authoring workflow today

1. Select a node subtree and **Promote to Prefab** (Inspector), or provide a `.lprefab`
   asset in `prefabs/` + `loomis.project`.
2. Open the room scene (e.g. `scenes/room_village.scene`).
3. Open **Assets**, filter/select the prefab, and click **Place** (or drag/place), or use MCP
   `prefab_place` with `name` and `position`. The node appears as a `prefab_instance`.
4. Move/rotate/scale it in the scene; edit child transforms, visibility, component fields, or
   behavior parameters to create sparse overrides in the instance inspector.
5. Play the scene: `SceneRuntime.syncOverlay` / `prefab.expand` expands instances into live
   ECS entities with stable derived IDs; edited overrides win over prefab defaults.
6. Save writes the room scene (embedded instance overrides) and any edited prefab source.
   Headless editor smoke covers promote, place, multi-instance expansion, overrides, source
   editing, reload, and play expansion.

- [x] Verify and document the editor prefab placement flow (Assets → Place / drag, scene
      tree, inspector overrides, MCP `prefab_place`).
- [x] Add `gameplay.Marker` component (kind/variant/id/target/entry/flags/grid coords/order)
      with editor inspector schema and prefab preview sprites.
- [x] Make room load consume authored prefab instances/markers as active room content:
      `content/room_markers.luau` queries `gameplay.Marker` entities, reconstructs room content
      tables, and hides preview sprites; `game.luau` applies it on every room entry.
- [x] Validate placed entity markers/overrides offline and enforce room-local ownership:
      `tools/room_layout_check.py` decodes scene/prefab binaries, validates ownership, ids,
      required fields, doors, reachability, and critical content; `render_tilemaps.py` uses
      the same expanded content.
- [x] Migrate Wickhaven room entities out of `rooms.luau` as the proof case: 49 marker
      prefabs (27 prop kinds + gameplay/pickup/enemy/NPC markers), 490 prefab instances across
      12 room scenes, `rooms.luau` reduced to metadata only, and `slice_scene_markers` scenario
      coverage added.

### Room entity marker workflow (M2)

1. Open a room scene (for example `scenes/room_village.scene`); the tilemap and existing
   prefab marker instances render in the viewport.
2. Place marker prefabs from **Assets** (`room_prop_*`, `room_door`, `room_enemy_*`,
   `room_npc_*`, `room_pickup_*`, etc.) or duplicate existing placed markers.
3. Select the instance and edit `gameplay.Marker` fields (`kind`, `variant`, `id`, `target`,
   `entry`, `flag`, `requires_flag`, `drop`, `tx`/`ty`, `order`) in the Inspector; position the
   instance in the room.
4. Run `python3 apps/wickhaven/tools/render_tilemaps.py` (or `room_layout_check.py`) to
   validate ownership, required fields, footprints/reachability, doors, and critical content.
5. At runtime `content/room_markers.luau` reads the active room's marker entities and hides
   their preview sprites so gameplay pools own rendering.

## Workstream 2 — Runtime prefab spawning API

Add typed Luau API:

```lua
local entity = loomis.spawn_prefab("enemy_met", x, y, z)
-- returns entity handle, or 0 / nil on failure; position optional (defaults 0,0,0)
```

Engine plumbing:

- `SceneRuntime.spawnPrefab(name, position)` expands the prefab source into unique runtime
  node IDs, spawns ECS entities, writes authored components, attaches scripts/behaviors,
  and registers mappings so room transitions clean them up.
- Spawned prefabs are owned by the current runtime world and removed by the next room
  overlay sync (or explicit `loomis.despawn` on the root handle).
- Host callback through the Luau bridge (`luau.zig`, `luau_bridge.cpp`,
  `script_runtime.zig`, editor runtime host, web `luau_host.js` + `main_web.zig`).
- Expose `loomis.spawn_prefab` in generated LuaLS + native Luau analysis definitions.
- [x] Expose `loomis.texture(name)` to resolve a texture asset name/path to the stable
      `render.Sprite.texture_asset` ID (0 when missing) across native/browser hosts, docs,
      and analysis definitions.

## Workstream 3 — 2D gameplay component kit

- [x] `gameplay.Character2D` actor component: move speed, acceleration/friction, gravity,
      jump, grounded, one-way platforms (tileset `one_way` flag + `collision.Box2D.one_way`),
      collision against tilemap masks and `collision.Box2D` components; host steps after
      scripts with `input_x`/`jump_requested` consumed each frame.
- [x] `gameplay.Health`, `gameplay.Hitbox2D`, `gameplay.Hurtbox2D`, `gameplay.Hazard`:
      team/layer-filtered contact damage, configurable i-frames, `gameplay.hit` /
      `gameplay.dead` events.
- [x] `gameplay.Pickup`, `gameplay.Trigger`, `gameplay.Door`, `gameplay.CameraFollow2D`
      host components with editor inspector schemas and gameplay events/room transitions.
- [x] Common behaviors implemented once in `src/gameplay2d.zig` and registered by every
      scene runtime, so prefabs use them without per-game copy-pasted scripts; tested with
      Zig unit tests (tilemap/bounds/one-way, damage/i-frames, pickups/triggers/doors, camera)
      and an end-to-end headless editor smoke driving the kit through Luau prefab spawns.

## Workstream 4 — Sprite animation + input authoring

- [x] Sprite-sheet 2D flipbook clip assets (`.lanim` v2, `kind = sprite`, `sheet = cols, rows`,
      `loop`, optional `target`/`texture`, and `frame = cell | hold_seconds` lines) alongside
      readable v1 transform clips. Explicit `fps = N` supplies default holds for omitted frame
      durations.
- [x] Editor Data panel animation section: clip list/new/delete, sheet/FPS/target/preview-
      texture fields, loop toggle, frame rows (cell/hold/add/delete), and a live timeline
      summary; edits are undoable, dirty-tracked, and saved through the manifest/session.
- [x] Named input actions in `loomis.project` (`input_action = name = key1, key2`) with Data
      panel add/delete/key editing and manifest persistence.
- [x] Runtime API `loomis.play_animation(entity, clip, loop?)`, `loomis.action_held`,
      `loomis.action_pressed`, `loomis.action_released`, and `loomis.action_axis` across
      native/browser bridges, typings, and analysis definitions (Luau bridge ABI 12).
- [x] Sprite clip playback through the existing `animation.Animator` system updates
      `render.Sprite.uv` (including y-sorted sprites); Wickhaven's hero base animation and
      controls now use authored `.lanim` clips and named actions (`move_*`, `jump`, `shoot`,
      `dash`, `use`, `item`, `pause`) instead of hardcoded axis indices.
- [x] Unit tests (`animation.zig`, `input_actions.zig`), editor headless smoke coverage for
      flipbook/timeline editing, named action editing, Luau playback/action edges, and
      save/reload; all Wickhaven scenarios pass through named actions.

## Workstream 5 — Validation, tests, export

- Offline validator for room scenes + prefab instances (spawn points, doors, triggers,
  reachability, missing prefabs/scripts).
- Scenario coverage for prefab spawning, cleanup on room transition, and editor placement.
- One-click standalone export from the editor project using prebuilt player containers.

### Export architecture (decided)

Export must not compile the engine per game. Each platform is a **prebuilt player
container** shipped ahead of time (built by us/CI, rebuilt only when the player engine or
pack/script ABI changes). The editor's Export button only cooks and packages:

1. Cook the project into `game.lmpack` (scripts, textures, audio, fonts, meshes, data;
   reuses the existing `project_cook` / `loomis-assetc cook` path).
2. Copy the matching prebuilt container for the target.
3. Patch small export config (title, root scene, player mode, save namespace, icon/version).
4. Zip/emit the bundle.

**Targets and container contents**

- **Web container:** `index.html`, player wasm (dedicated player target rather than the
  editor wasm where practical), host JS, `luau_host.js`, `luau_web.mjs`, runtime pack
  loader, and `game.lmpack` (or embedded/inlined pack).
- **Native desktop container:** prebuilt SDL/OpenGL player binary per OS/arch with the pack
  adjacent or embedded (single-file exe later).
- **Android container (later):** prebuilt unsigned APK shell that loads the pack from
  private storage; export inserts the pack and aligns/signs with installed build-tools.
  First-time template/build-tools setup is a one-time cost, not a per-export compile.

**Constraints**

- Container and project must agree on pack format / script ABI; verify at boot and show a
  clear error on mismatch.
- Exported output must not include editor code or project source authoring files; scripts
  live cooked inside the pack.
- Browsers restrict wasm/module/fetch from `file://`: a zip with `index.html` needs a static
  host unless the container embeds the pack into JS/HTML or ships a tiny launcher/PWA path.
- Export remains fast (asset cooking/compression + zip are the main costs); unsupported
  target/arch falls back to building or requires a matching template.

## Milestones

- [x] M1: prefab placement flow documented and smoke-tested; runtime
      `loomis.spawn_prefab(name, x, y, z)` and `loomis.texture(name)` implemented across
      native/browser bridges, typings, and analysis definitions. Editor headless smoke drives
      a Luau script that spawns a prefab, verifies its components, script, behavior params
      and defaults, and confirms despawn + dead handle after a Luau room transition;
      browser host ABI check passes.
- [x] M2: Wickhaven entities migrated to room-scene prefab/marker instances; rooms.luau
      reduced to room metadata. 49 marker prefabs + 490 scene prefab instances across 12 rooms;
      runtime `content/room_markers.luau` reconstructs content and hides preview sprites;
      offline validator/renderer decode scene markers directly; all 19 Wickhaven scenarios pass.
- [x] M3: 2D character/collider/trigger component kit usable from prefabs. Added
      `gameplay.Character2D`, `Health`, `Hitbox2D`, `Hurtbox2D`, `Hazard`, `Pickup`,
      `Trigger`, `Door`, and `CameraFollow2D` with editor schemas, host stepping, events,
      one-way tile/box platforms, and unit + editor smoke coverage.
- [x] M4: visual 2D flipbook animation authoring + named input actions. Added sprite clip
      v2 assets with Data-panel timeline/frame/sheet/FPS editing, `loomis.play_animation`
      applying sprite UVs via `animation.Animator`, named `input_action` manifest bindings
      with held/pressed/released/axis queries, and Wickhaven hero/control migration to them.
- [ ] M5: prebuilt player containers + pack/config export pipeline, plus an end-to-end
      Mega Man-style vertical slice authored through the editor as the acceptance test.
      In progress: the headless-playable `apps/nes-platformer` horizontal slice now exists
      (see `docs/nes-platformer-slice-plan.md`); desktop editor polish and container export
      remain.
      Staged export order: (1) cooked-pack web-player zip, (2) self-contained single-folder
      /single-HTML/PWA web build, (3) native desktop bundle, (4) Android APK template.

## Immediate next steps (resume here)

1. Start M5: prebuilt player container export (`loomis-assetc` cook step + matching player
   container copy + small config patch + zip) and the Mega Man-style action-platformer
   vertical slice authored through the editor as the acceptance test.
2. Keep the new sprite clip and named-action authoring flows in acceptance coverage while
   building the platformer slice (sprite sheets, clips, input actions, gameplay2d prefabs).
