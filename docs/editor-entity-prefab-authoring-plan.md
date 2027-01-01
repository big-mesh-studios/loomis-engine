# Editor Entity / Prefab Authoring Plan

Status: in progress (started 2027-01-01; runtime `loomis.spawn_prefab` core landing)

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
- Add visible marker/prefab sprites for common gameplay entity types (spawn, door, pickup,
  enemy spawn, trigger) with preview-friendly components.
- Make room load consume authored prefab instances/markers as active room content instead of
  hand-maintained Lua entity lists (`content/rooms.luau`).
- Validate placed entity markers/overrides offline and enforce room-local ownership.
- Migrate Wickhaven room entities out of `rooms.luau` as the proof case.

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
- Add `loomis.texture(name)` / sprite asset-ID lookup as a follow-up helper for runtime
  sprite prefabs.

## Workstream 3 — 2D gameplay component kit

- `gameplay.Character2D` / actor component: move speed, gravity, grounded, one-way
  platforms, collision queries against tilemap masks or physics components.
- `gameplay.Hitbox2D` / `gameplay.Hurtbox2D` / contact damage + i-frames.
- `gameplay.Hazard`, `gameplay.Pickup`, `gameplay.Trigger`, `gameplay.Door`,
  `gameplay.CameraFollow2D` behaviors inspectable in the editor.
- Common behaviors implemented once as reusable script behaviors/host components with
  parameters, not per-game hand-written copies.

## Workstream 4 — Sprite animation + input authoring

- Sprite sheet/frame slicing and 2D flipbook clip assets with an editor timeline.
- Named input actions (move/jump/shoot/dash/use) replacing hardcoded axis indices.
- Runtime API `loomis.play_animation(entity, clip)`, input action queries, and inspector
  wiring.

## Workstream 5 — Validation, tests, export

- Offline validator for room scenes + prefab instances (spawn points, doors, triggers,
  reachability, missing prefabs/scripts).
- Scenario coverage for prefab spawning, cleanup on room transition, and editor placement.
- One-click standalone export from the editor project.

## Milestones

- [x] M1 partial: prefab placement flow already smoke-tested in editor smoke; runtime
      `loomis.spawn_prefab(name, x, y, z)` core implemented (native/browser bridge + scene
      runtime ownership + analysis typings). Remaining: scripted/world smoke test and
      texture-id helper.
- [ ] M2: Wickhaven entities migrated to room-scene prefab/marker instances; rooms.luau
      reduced to room metadata.
- [ ] M3: 2D character/collider/trigger component kit usable from prefabs.
- [ ] M4: visual 2D animation + named input action authoring.
- [ ] M5: end-to-end Mega Man-style vertical slice authored through the editor.
