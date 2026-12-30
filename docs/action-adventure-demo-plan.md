# Original top-down action-adventure demo plan

Status: **Phases 0–2 slice complete; standalone hosts implemented and headless-verified; Living Slice (CC0 ArMM1998 art + original derived sprites, CC0 Ninja Adventure OGG audio, enlarged scrolling maps/camera, composed hero, combat/flare upgrades) implemented and headless-verified — see [`action-adventure-living-slice-plan.md`](action-adventure-living-slice-plan.md);
real-device visual/touch/audio verification and profiling pending** — slice spec locked for
*Wickhaven's Last Light* in [`action-adventure-slice-spec.md`](action-adventure-slice-spec.md);
friction log in [`action-adventure-friction-log.md`](action-adventure-friction-log.md); review
in [`action-adventure-suitability-review.md`](action-adventure-suitability-review.md).
FL-001/FL-002, room lifecycle, tile collision/controller, Y-sorting/foreground layers, modal
flow, the 12-room slice, save/continue schema + durable storage adapters, named audio, touch
overlay, 12 headless scenarios, and standalone native/browser/Android player hosts are
implemented. Open: real-device visual/touch/audio/orientation/focus verification and
profiling measurements (FL-005); final art/audio replacement remains post-slice production.

This plan describes an original 16-bit-style top-down action-adventure demo for Loomis,
inspired by the structure and feel of classic top-down adventure games such as *The Legend
of Zelda: A Link to the Past*. It is not a remake, romhack, fangame, or port: the title,
world, story, characters, map layouts, pixel art, music, sound effects, item names, and UI
wording are all original.

The demo has two purposes:

1. **Reference game.** Give Loomis a complete, recognizable original game that exercises the
   2D tile workflow, real-time combat, exploration, persistence, and native/mobile delivery
   without depending on another game's licence or source engine.
2. **Engine suitability test.** Exercise the Loomis engine and editor end to end to confirm
   they are suitable for creating 2D top-down action-adventure games of this style—tilemap
   authoring, room transfers, tile collision, draw ordering, sprite animation, modal input,
   audio, saves, and native/Android/optional-browser delivery. Engine or editor friction
   found along the way is a result in its own right: record it as a concrete gap with a
   minimal reproduction or project reference, and fix general capabilities in the engine
   instead of burying repeated workarounds in the demo.

`apps/slime-slasher` already proves the basic top-down action loop; this project is the next
step: rooms, items, NPCs, saves, audio, and a short beginning-to-ending adventure.

## 1. Recommendation and scope

Build the demo as a normal standalone project under `apps/` (final slug and title decided in
pre-production), following the `apps/slime-slasher` layout: authored scenes, tilesets,
tilemaps, Luau scripts, a thin standalone host, and optional browser host. Prefer original
content over imported assets even when a permissively licensed asset would be quicker.

The first deliverable is a **15–25 minute vertical slice**, not a full game:

- **Overworld:** a small village, a field/forest path, and a dungeon entrance.
- **Dungeon:** 6–8 rooms with a key/locked door, a chest, a dungeon item, and a boss.
- **Items:** sword, shield, keys, recovery hearts, one heart container, and **one** dungeon
  item (bombs or bow; lock the choice before content production).
- **Enemies:** two or three regular enemy archetypes plus one boss with two readable phases.
- **NPCs and story:** a small original premise, three or four NPCs with short dialogue, a
  hint-giver, a heal point, and a brief ending.
- **Flow:** title → new game/continue → explore → dungeon → item → boss → ending → credits.
- **Platforms:** editor Play Here, standalone native build, Android build, and the optional
  browser build from the same project.

### Engine suitability goals

- Prove a developer can build a complete room-based 2D action game with the Loomis editor,
  scripts/data, and external pixel-art tools without editing engine source.
- Exercise the runtime capabilities this genre depends on: tile collision, room lifecycle,
  Y-sorting and foreground layers, sprite animation, modal input/dialogue, named audio, and
  save/restore across native, browser, and Android.
- Surface missing or awkward engine, editor, and host features early, and separate true
  general capabilities from project-specific rules that can stay in Luau.
- Enforce a **no-shortcuts rule**: do not permanently bypass a missing general capability
  with demo-only Luau or per-scene hacks. Temporary shims may unblock progress only while
  the real engine/editor change is tracked, and they must be removed before the slice is
  accepted. A playable demo carried by private workarounds does not prove the engine is
  suitable.
- Keep a short friction log while building: each entry names the blocker, any workaround
  used, the planned engine/editor solution or backlog decision, and whether the workaround
  was removed.

### No-shortcuts rule

Classify every gap before working around it:

- **General engine/editor capability** — room/map lifecycle, 2D ordering, tile collision
  queries, sprite animation, named audio, save storage, modal input, authoring workflow,
  and similar cross-game features — is implemented in the engine/editor with tests. Gameplay
  tuning stays in Luau, but core runtime or editor gaps do not.
- **Project-specific game rule** — damage formulas, item effects, boss patterns, dialogue,
  room triggers, and similar content logic — stays in the project's Luau library.

Temporary workarounds are allowed only to keep content moving while the real fix is
designed. Each one gets a friction-log entry and a `TODO(engine)` or `TODO(editor)` marker
with an issue link or owner. Phase gates require each workaround to be replaced by the real
fix or explicitly deferred in a recorded decision; silent or undocumented workarounds fail
acceptance.

### Non-goals for the first slice

- Any Nintendo/Zelda IP, naming, characters, story, sprites, maps, music, sound, fonts, or
  recognizable trade dress; no remake or "reimagining" of an existing game's world.
- Multiple dungeons, a dark/alternate world, time travel, a large overworld, dozens of
  items, trading sequences, minigames, fishing, procedural generation, or a quest log.
- Porting or running any other game/engine, source-engine compatibility, or a general
  importer.
- Turn-based battles, party members, dialogue trees, voice acting, localization, online
  play, or mod support.
- Mid-room or mid-boss saves, save-anywhere, multiple save slots beyond what Continue needs,
  or cloud saves.
- In-editor pixel-art or map-generator tools; external art tools remain the source of truth
  for pixel art (see `sprite-authoring-plan.md`).
- Gamepad support, remapping, colorblind/assist modes, or accessibility settings in the
  first slice; revisit after the core loop works.
- A general-purpose scripting language for cutscenes; a small Luau-driven trigger and
  dialogue model is enough.

## 2. Legal and content guardrails

Borrow genre conventions, not expression. Sword combat, shields, hearts, keys, chests,
dungeons, bosses, and top-down movement are allowed; specific characters, names, worlds,
stories, maps, art, music, sound effects, logos, and UI presentation are not.

- Do not use the words Zelda, Link, Hyrule, Triforce, Ganon, or any other Nintendo name in
  the title, story, items, or marketing. Do not use "The Legend of Zelda" or "A Link to the
  Past" in the game title or store description. "Inspired by classic 16-bit top-down
  action-adventure games" is the safe framing.
- Do not recreate specific *A Link to the Past* maps, dungeon layouts, room order, sprite
  proportions, item icons, title-screen composition, logo styling, music, or text. An
  original game can share the genre's camera, pacing, and structure.
- Keep a `CREDITS.md` provenance record for every texture, tileset, sprite sheet, font,
  music track, sound effect, and tool. Prefer original commissioned or in-house art/music,
  or CC0 assets with recorded sources; never include an unlicensed font or sound pack.
- When in doubt about a name or visual, choose something that does not evoke the Zelda
  franchise. Run a trademark/search check on the final title before release.

## 3. What Loomis already provides

These are usable foundations, not gaps:

- A 2D scene/render path with `Camera2D`, layered authored tilemaps, plain layers, 16-mask
  dual-grid auto-tile layers, and static sprites with atlas UV rectangles, tint, scale, and
  camera layer masks.
- A shared ECS UI renderer with layout, text, images, buttons, toggles, ranges, text input,
  scrolling, and touch controls; play-mode UI events are available to Luau.
- Luau scripts and required modules, timers, host-resumed coroutines, named events, ECS
  spawn/despawn/query/reflected-field access, and script hot reload with state handoff.
- Project-authored scenes, tilesets, tilemaps, data schemas/tables, animations, and asset
  packs; cooked PNG/OGG/WAV assets and TTF/PGM fonts.
- Native, WebGL2/browser, and Android hosts, plus headless project scenarios in the editor
  smoke runner.
- `apps/slime-slasher` as a working example of top-down movement, facing, melee arc combat,
  enemy waves, HUD, Luau state, and touch input. Its state is a live Lua table, not a
  save-game model.

## 4. Gap register

Priorities are for the first playable vertical slice.

| Area | Needed for the demo | Current state | Likely home | Priority |
| --- | --- | --- | --- | --- |
| Room and map lifecycle | Load/unload a room or map, spawn at a named door, keep campaign state and HUD alive, return through the same door | Play mode loads one authored scene; multiple scenes exist but the public runtime has no scene-switch or streaming API | Engine + project map data | P0 |
| Campaign and room state | Inventory, health, keys, flags, boss defeat, opened chests, solved triggers, current room, RNG state; room changes that persist while a room is unloaded | No campaign model; rebuilding a scene resets its entities | Engine state/save model with a Luau game layer | P0 |
| Save/load | Versioned save/continue, durable storage on native/browser/Android, corrupt-save handling, safe save points | `on_save_state`/`on_load_state` only preserve script state for hot reload; the internal ECS snapshot is not a public game-save facility | Engine storage adapters + project save schema | P0 |
| Tile collision and character movement | Solid tiles, water/pits, four-direction movement with a collision box, door triggers, entity blocking, knockback without clipping | Slime Slasher uses custom arena clamping; Box2D and an internal 2D raycast exist, but there is no general script-facing 2D character controller | Luau library first; engine 2D queries only if needed | P0 |
| 2D draw order and occlusion | Player and enemies Y-sorted, trees/roofs/walls drawing in front of actors, stable order independent of spawn order or texture batching | Tilemaps render first, then sprites grouped by texture; no Y-sort, priority, or foreground tile-layer relationship | Engine | P0 |
| Pixel-perfect 2D presentation | Fixed 320×192 logical resolution, integer scaling and letterboxing in editor Play Here and standalone hosts | Textures sample nearest, but 2D cameras stretch into the full viewport region/aspect; no logical-resolution target, integer scale, or letterbox (spike FL-001) | Engine + editor + hosts | P1 |
| Sprite foot anchor / pivot | Characters and props anchored at their feet for placement and Y-sorting | `render.Sprite` quads are centered on position; no anchor field (spike FL-002) | Engine | P1 |
| Sprite animation | Named idle/walk/attack/shield/hurt/death/boss clips, loop/once, speed, completion, readable by gameplay | Sprites are static quads; scripts can write UVs/transforms manually, but there is no sprite-sheet playback system | Engine component or shared animation module | P1 |
| Named audio | Background music loops, ambience if needed, several SFX, independent channels, volume, fades, browser audio unlock | PCM upload/play exists, but the scripting API exposes only a one-shot `play_sound` for a fixed blip | Engine | P1 |
| Combat and interactions | Sword arc/shield/knockback/i-frames, projectiles, enemy AI, boss phases, drops, chests, doors, keys, switches, pickups | Slime Slasher has script-specific arc combat, chasing enemies, and hit flashes; nothing is reusable yet | Luau project library | P1 |
| Dialogue and modal input | NPC message boxes, paging, typewriter reveal or instant text, confirm/cancel, item banners, pause menu; gameplay frozen while open | UI primitives exist and can be authored as entities; each `ui.Text` is fixed-capacity (128 UTF-8 bytes), and there is no dialogue runtime or modal input ownership | Luau library with a small engine input-context hook if needed | P1 |
| Title, pause, and ending flow | Title/new game/continue, pause menu, save action, retry after game over, ending and credits | UI primitives and layout exist; no shared menu stack or screen-flow pattern | Luau project library | P1 |
| Screen transitions | Room/dungeon fades, flash/shake, short transitions without leaking input | Scripts can tint or move sprites and HUD elements; no transition abstraction | Luau helper or small engine overlay layer | P1 |
| Content pipeline and authoring | Original tilesets, autotile sets, sprite sheets, music, SFX, fonts, and room data imported and validated | Textures and tilesets are authored/imported through existing tools; sprite-sheet slicing and pixel authoring are future ideas | External art tools + existing asset/editor pipeline | P1 |
| Debug and validation | Inspect room state/flags, validate door links, item references, and critical-path data; scenario coverage | Editor shows ECS components; Lua game data is opaque; headless scenarios exist | Luau debug overlay + data validation + headless tests | P2 |
| Optional presentation | Animated water/waterfalls, parallax/clouds, tall multi-tile props, weather | Static tile layers and scripted sprites cover the first slice without them | Defer until the static slice needs a specific effect | P2/P3 |

## 5. Design decisions to settle before implementation

### Room and state architecture

- Separate **campaign state** (inventory, health, keys, flags, play time), **room runtime
  state** (live enemies, projectiles, effects), and **room progress** (opened chests,
  defeated one-time enemies/bosses, collected pickups). Do not serialize a whole ECS world
  as the save format.
- Give every room, door/transfer point, chest, pickup, trigger, and one-time enemy a stable
  authored string ID. Never key saved state by runtime entity index, array position, or
  display name.
- Choose whether each room gets a fresh scene/ECS world with campaign state attached, or
  one world where room-scoped entities are spawned and despawned. Regardless, define who
  owns the persistent player/HUD/camera and when old room entities and scripts are released.
- Pair doors explicitly (room A door ID → room B door ID) and validate the room graph in
  data/headless tests so a missing link cannot strand the player.

### Save model

- Define a small game-save schema independent of ECS internals, with a format version and
  content version. Keep a fixture or two so older saves can be migrated or rejected safely.
- Save campaign state, sparse room progress, RNG state, current room/door or player pose,
  and play time. Rebuild sprites, UI, cameras, animation playback, and transient coroutines
  from that data on load.
- Keep saving simple and safe: save from the pause menu or a fixed save point while no
  dialogue, transition, knockback, or boss sequence is unresolved. Do not promise saves in
  the middle of a hit or cutscene.
- Specify slot metadata, overwrite behavior, storage failure/quota, and corrupt-save
  recovery. Keep storage behind a host interface so native, browser, and Android backends
  can differ without leaking into gameplay code.

### Rendering, camera, and collision

- Adopt an explicit 2D ordering model: ground tile layers → Y-sorted actors, enemies,
  projectiles, pickups, and props → foreground/overhead tile layers or sprites → HUD/modal
  UI. Ordering must not depend on ECS query order or texture batching; measure the cost of
  sorting and batching on a populated room.
- Use a `Camera2D` clamped to the current room or area bounds. Decide in pre-production
  whether dungeon rooms are exactly one screen (simplest, classic feel) or scroll; start
  with single-screen rooms for the slice, with a fade or short slide on transfer.
- Set a pixel-grid policy in the art spike: logical resolution, tile size, integer camera
  zoom, and sampling that keeps pixel art crisp. Define foot anchors so Y-sorting uses the
  character's feet, not the sprite top.
- Prefer a project Luau collision helper built from authored tile solidity/room metadata
  (AABB vs solid tiles, axis-separated movement) over new engine physics. Add a general
  engine 2D query only if the slice demonstrably needs one.

### Engine versus Luau boundary

- **Engine:** room/scene loading and transfer hooks, host save storage, named audio, Y-sort
  and foreground rendering, sprite animation playback if it needs renderer support, modal
  input ownership.
- **Project Luau library:** combat/damage, shield, i-frames, enemy AI, boss phases, items,
  inventory and flags, dialogue screens, door/chest/switch logic, menus, title/ending flow,
  transitions if the UI layer can express them.
- Do not add hearts, keys, swords, or quest flags to the engine core. Keep reusable pieces
  in a project library that a second action demo could consume.

### Content pipeline and controls

- External pixel tools (Aseprite/LibreSprite/Piskel or PNG atlases) are the source of truth
  for sprites/tiles; the Loomis editor authors rooms, layers, collisions metadata, and
  scripted scene objects. Keep source files and `CREDITS.md` alongside the project assets.
- Pick a small original palette and tile/sprite resolution in Phase 0. Limit the art list
  before making it: one player 4-direction set, two or three enemies, one boss, one village
  tileset, one field/forest tileset, one dungeon tileset, a small UI set, and one title
  illustration.
- Control map to settle in pre-production: movement (keyboard/touch joystick), sword,
  interact/confirm, dungeon item, and pause. Decide whether shield is a hold action or
  automatic, and keep the touch overlay to a readable set of buttons with a modal-safe
  pause/save path. No gamepad requirement in the first slice.

## 6. Vertical-slice content spec

Lock this in Phase 0; treat every addition as a scope increase.

| Piece | First-slice contents |
| --- | --- |
| Original premise | Short original story with one objective (for example, recover a stolen village relic), a hero, 3–4 NPCs, one boss, and a brief ending. No existing franchise names or plot beats. |
| Village | Starting point, 3–4 NPCs with short dialogue, hint/instruction, heal point, save/continue flow, exit to the field. |
| Field/forest path | Two or three single-screen rooms with a signpost or two, two or three regular enemies, a heart pickup, and the dungeon entrance. |
| Dungeon | 6–8 single-screen rooms: entrance, hub, two combat rooms, key room, locked door, item room, boss room, reward/ending room. |
| Items | Sword (starting or first reward), shield, 1–2 small keys, 1 dungeon item (bombs **or** bow), 1 heart container, recovery hearts. The dungeon item opens the route or is required for the boss. |
| Enemies and boss | One melee/contact enemy, one ranged or charging enemy, one environmental hazard, and a boss with two phases and clear telegraphs. |
| Audio | One title/village/overworld loop, one dungeon loop, one boss loop, and a short list of SFX (sword, hit, hurt, pickup, chest, door, menu, boss defeat). All original or clearly licensed. |
| Completion | Defeat the boss, collect the relic/reward, show a short ending and credits, then return to title. Continue restores a saved game. |

## 7. Delivery plan

### Phase 0 — Pre-production and content lock

- [x] Choose the original title, premise, hero, NPCs, boss, item names, and visual direction;
      check them against the legal guardrails above. (Locked: *Wickhaven's Last Light* — Tavi,
      The Snuffer, Signal Flares, original 16-color coastal palette; see slice spec.)
- [x] Write the one-page slice spec: room graph and door links, item/enemy/boss list, NPC
      dialogue, save points, and the critical path from title to ending.
      (`docs/action-adventure-slice-spec.md`)
- [ ] Run a pixel-art pipeline spike: settle logical resolution, tile size, sprite sizes, foot
      anchors, palette, and how sprite sheets/atlases are imported. Confirm crisp integer
      scaling in the editor and standalone hosts. (Spike run — findings in
      `docs/action-adventure-art-pipeline-spike.md`, test room in `apps/wickhaven/project`;
      320×192 / 16×16 tiles / 16-color palette / import flow locked. Nearest sampling works;
      FL-001 (pixel-perfect presentation) and FL-002 (sprite anchors) are now implemented in
      Phase 1 with tests; standalone web pixel presentation was confirmed on the user's
      device — checkbox closes after desktop/Android host confirmation, since local headless
      Chromium lost its WebGL context.)
- [x] Produce the asset list and a `CREDITS.md` skeleton; commission or create the original
      tilesets, player/enemy/boss sprites, UI, font, music, and SFX. Use temporary
      programmer art for engineering until final art lands. (Original project-placeholder
      tiles/hero/objects/icon and synthesized music/SFX are created and fully recorded in
      `apps/wickhaven/project/assets/CREDITS.md`; final art/audio replacement is explicitly
      deferred as a post-slice production task, not an engine gap — recorded decision.)
- [x] Define the Luau data model for rooms, doors, items, enemies, dialogue, and flags, with
      stable string IDs and validation rules. (Slice spec section 8.)

Exit: a locked slice spec, an art style test, placeholder content for engineering, and a
provenance ledger with every planned asset accounted for.

### Phase 1 — Engine foundations and two-room gate

- [x] **Room lifecycle and transfers.** Register authored rooms, load/unload a room, enter at
      a named door, keep the campaign/HUD/modal state alive, release old room entities, and
      validate room-door links. (`PlaySession.enterRoom`/`leaveRoom` overlay via
      `SceneRuntime.syncOverlay` without rewriting runtime-mutated root components;
      `loomis.enter_room(room, entry)` + `room.entered`; old room entities/scripts detached
      and despawned; two-room `room_lifecycle` scenario passes; `content/validate.luau`
      checks door reciprocity, scenes/layouts, dialogue refs, reachability, critical content.)
- [x] **Campaign and room persistence.** Implement campaign state, sparse room-progress
      overlays keyed by stable IDs, and deterministic RNG state. (Slice implements campaign
      state + sparse `room_id -> stable_id` progress in the Luau game layer over versioned
      save callbacks; slice logic is deterministic and does not currently need RNG. Note:
      campaign state is a Luau table, not an ECS resource — see review/FL-004 decision.)
- [x] **Save/load.** Define the versioned save schema and safe save points; expose save,
      load, continue, and slot metadata to Luau; implement native, browser, and Android
      storage adapters; add corrupt-save and older-save tests. (Versioned JSON schema,
      `loomis.storage_write/read/clear` callbacks, pause/lamp/auto checkpoints, headless
      save/continue scenarios, atomic `<project>/.loomis/saves/*.sav` native/Android files,
      browser localStorage hooks, and corrupt/unsupported-version rejection checks done;
      fresh-process durable Continue verified.)
- [x] **Tile collision and controller.** Add a Luau AABB/tile collision helper with
      axis-separated four-direction movement, solid/water/pit tiles, door triggers, entity
      blocking, and knockback clipping. (`lib/collision.luau` + layout grids; door transfers
      and movement exercised by `slice_room_transfer` / dialogue scenarios.)
- [x] **Pixel-perfect 2D presentation.** Add fixed logical-resolution (320×192) integer
      scaling/letterboxing for authored 2D cameras in editor Play Here and standalone hosts,
      with viewport/overlay coordinate mapping and tests (FL-001). `Camera2D.logical_width/
      logical_height` render to a nearest logical-size target and integer-scale/letterbox it;
      editor Play Here and standalone hosts use it automatically. Tests pass; real-device
      visual confirmation still pending.
- [x] **Sprite anchors.** Add a `render.Sprite` anchor/pivot field (default center; feet
      anchored on characters/props) so placement and Y-sorting use the feet point directly
      (FL-002). `render.Sprite.anchor` added with bottom-left origin, default center and feet
      `(0.5, 0)`; renderer, schema, and unit tests updated.
- [x] **2D ordering.** Add Y-sorting and foreground/overhead tile or sprite layers sufficient
      for characters to pass behind trees, walls, and each other; add ordering checks.
      (`render.Sprite.y_sort` feet-Y sorting with stable-ID tie break and
      `render.TilemapRenderer.foreground_layer_mask`; unit test + room Foreground layers.)
- [x] **Sprite animation.** Add a data-driven way to define and play named clips (loop/once,
      speed, completion) from sprite sheets, driven by Luau gameplay. (`lib/sprite_anim.luau`
      shared clip player with named clips/frames/fps/loop/once/speed/completion and UV-rect
      helper; `content/animations.luau` hero idle/walk/attack clips; game drives hero clips;
      validation checks loop progression + one-shot completion/restart. Engine-side clip
      authoring UI remains a future editor refinement.)
- [x] **Named audio.** Expose asset-backed music/SFX channels with loops, volume, fades, and
      browser audio-unlock handling. (Engine `audio.Mixer`, `loomis.audio_play/stop/volume`
      ABI 8, editor native/headless WAV handles + mixer, web editor WebAudio asset/channel
      hooks with gesture unlock; music/SFX calls migrated to named API; `--cook` packs all
      16 sounds. Standalone hosts reuse this via FL-005.)
- [x] **Modal input and transitions.** Provide input contexts that freeze gameplay while
      dialogue/menus are open, plus a reusable fade/flash helper for room transfers.
      (Project Luau modal state machine freezes gameplay for title/dialogue/banners/pause/
      gameover/ending and room transitions use a timed Fade panel; keyboard + touch share the
      same input axes/events.)

Exit gate: in a throwaway two-room test project, the player walks through a door, is blocked
by a solid tile and a tree, walks behind and in front of that tree correctly, opens a chest,
saves, restarts the build, continues with the chest still open, and hears music plus a
named SFX on native, browser, and Android. (Wickhaven's equivalent flow is verified by the
12 headless scenarios + standalone player/browser host smokes; real-device visual/touch/audio
checks on native, browser, and Android hardware remain under FL-005.)

### Phase 2 — Playable vertical slice

- [x] Build the project Luau action-adventure library: inventory/flags, damage, knockback,
      i-frames, shield, sword hit detection, projectiles, enemy AI, boss phases, drops,
      chests/doors/keys/switches/pickups, and room triggers. (`rules`, `lib/collision`,
      `lib/save`, `content/rooms`, `content/dialogue`, `content/validate`, `game`; recovery
      heart drops are not spawned, regular enemies respawn on room entry.)
- [x] Build title/new game/continue, NPC dialogue paging, item banners, pause/save menu,
      game-over/retry, ending, and credits on top of the modal/persistence foundations.
- [x] Author the original overworld and dungeon rooms in the Loomis editor with real tilesets,
      collision metadata, door links, sprites, and scene entities. (12 generated room scenes/
      tilemaps + game shell + generated layout-grid collision data + placeholder assets;
      runtime pool sprites/controller-driven props; editor-openable project.)
- [x] Implement the control map for keyboard and touch (movement, sword, interact, item,
      pause), with clear touch labels and a layout that works in portrait and landscape as
      appropriate for the demo. (WASD/arrows + F/J attack, E interact, Q/K item, P pause;
      `ui.Joystick` + USE/ATK/ITEM/MENU buttons; modal-safe; not device-tested yet.)
- [x] Wire all original music/SFX and add the short tutorial signs/dialogue needed to reach
      the ending without external instructions. (Original placeholder tracks/SFX, manifest,
      named `loomis.audio_play/stop/volume` calls, editor native/headless + web editor
      playback, signs and tutorial dialogue wired; standalone build verification under FL-005.)
- [x] Keep the slice within the content cap: one overworld hub, one 6–8 room dungeon, one
      dungeon item, 2–3 regular enemies, one boss, 15–25 minutes.

Exit: the slice is playable from title to ending in the editor and standalone builds, with
at least one working save/continue loop and an item that matters to the boss or route.

### Phase 3 — Polish, hardening, and delivery

- [x] Tune movement, attack feel, enemy telegraphs, knockback, camera/room transitions, and
      pacing; add a brief opening hook and readable feedback for damage, low health, and
      locked doors. (Opening title/dialogue hook, HUD health, red low-health HUD warning,
      invulnerability flash, locked/cracked-wall banners + SFX, Wisp/vent/boss telegraphs,
      attack animation, knockback/hit flash, room fade, and Crawler stand-off spacing for
      readable shield blocks are in place; standalone web verified on device — native/Android
      feel check remains with the device pass.)
- [x] Run a softlock pass: every door, key, item, boss retry, save/load, and room re-entry
      path; confirm the player cannot lose a required item or get stuck. (Reviewed all 12
      rooms and door reciprocity/reachability validation; key chest persists and hub key door
      consumes a key only once while setting the unlock flag; Signal Flare wall and boss
      checks have the refillable rack in the Flare Vault; boss room/ending cannot save but
      post-boss/post-Everflame auto-saves and retry/Continue restore safely; boss defeat
      flags suppress boss respawn on Continue. Crawler overlap that broke shield direction was
      fixed in `game.luau` and covered by `slice_shield_combat`.)
- [x] Add headless scenarios for collision/movement, door transfer, chest/state persistence,
      dialogue blocking input, save/load roundtrip, boss defeat, and ending flow; validate
      room links and item/flag references at load. (12 scenarios pass: pipeline art, room
      lifecycle, title/new game, Pell dialogue/shield, pause/save, continue, content/room-link
      validation, key-driven door transfer, chest persistence across room re-entry,
      shield/combat, two-phase boss/Everflame/ending flow, and dialogue movement blocking;
      room links, dialogue refs, layouts, save parser, and sprite clips are validated at
      start-up.)
- [x] Complete the credits/licence screen and `CREDITS.md`; confirm no Zelda/Nintendo names,
      logos, sprites, maps, music, or other protected material are present. (`CREDITS.md`
      finalized as a placeholder-slice ledger covering textures, fonts including host Lato
      OFL, audio, tools, and the Android launcher icon; in-game ending includes a short
      credits line; project/scripts/assets/hosts scanned clean for Nintendo/Zelda names or
      protected material; final art/audio replacement is recorded as post-slice production.)
- [x] Write a short engine suitability review from the friction log: what worked, which
      capabilities required workarounds or game-specific Luau code, and which gaps merit
      general engine/editor work; link reproducible cases where possible.
      (`docs/action-adventure-suitability-review.md`)
- [ ] Produce native, Android, and optional browser builds of the same project without a
      bundled Chromium/NW.js/Electron runtime in the native build; add icons/version
      metadata and document the save location. (Native/browser standalone player builds are
      produced and run/verified headlessly via shared runtime player mode; `wickhaven-native`,
      `wickhaven-web`, `wickhaven-cook`, and Android `wickhaven-android` APK script + icon/
      version metadata + save paths are implemented. Local environment has no Android
      SDK/NDK, so the APK itself was not built here; native desktop `zig build wickhaven-native`
      target is standard SDL3/Luau and was compile/link/run checked locally on Termux with its
      Bionic manual-link fallback — FL-005.)
- [ ] Test on real devices: keyboard desktop, touch Android/browser, audio unlock, focus
      changes, storage quota, rotation/orientation, and resume. (Standalone web target
      verified working on the user's device; native desktop verification still needs PC
      access and Android APK testing needs a CI/SDK build — FL-005; checklist in
      `apps/wickhaven/README.md`.)
- [ ] Profile room load time, Y-sort/batching cost, draw calls/sprites, and save size; record
      startup time, memory, and package size beside a comparable browser-shell build where
      one can be measured. Report measurements rather than assuming a performance lead.
      (Initial measurements recorded in `docs/action-adventure-profiling.md`: authored
      project 828 KB, save JSON 324 bytes, web player bundle 4.1 MB (wasm 1.77 MB, Luau VM
      964 KB), native binary 3.38 MB, headless player smoke 133 ms, Node-host boot 403 ms,
      wasm linear memory 12.4 MiB, CPU-side frame avg 2.78 ms / p95 6.46 ms under stub
      GL/WebAudio; `?profile=1` overlay added for real-device draw/GPU measurements; real
      GPU draw calls/Y-sort batching/room-load timings remain pending hardware profiling.)

## 8. Acceptance criteria

- A new game reaches the ending without debug commands or manual state edits, and is
  playable in roughly 15–25 minutes.
- Movement collides correctly with solid tiles, water/pits, closed doors, and enemy bodies;
  knockback and room transfers never clip the player out of bounds.
- The player and enemies draw in the correct order relative to ground tiles, trees/walls,
  foreground layers, and each other, independent of spawn order.
- Opened chests, collected items, defeated one-time enemies/bosses, and solved triggers stay
  solved after leaving and re-entering a room and after save/reload.
- Save, close the build, reopen, and Continue restores inventory, health, keys, flags,
  current room/entry point, and play time on native, browser, and Android; an older save
  fixture loads or is rejected with a clear message.
- Dialogue, pause, item banners, and menus block gameplay input and are usable with keyboard
  and touch; the player does not move underneath an open panel.
- Music loops and SFX channels work on all hosts without losing audio after focus changes or
  the first user interaction.
- The dungeon item is required for the boss or the route to it; the boss can be defeated
  and the ending/credits reached.
- Every asset, font, and audio file has a recorded licence and provenance; no Nintendo/Zelda
  name, character, artwork, map, music, or logo is present.
- The game remains a normal editable Loomis project (scenes, tilesets, scripts, data, and
  headless scenarios) and produces native and Android builds without a bundled browser
  runtime. The optional browser build shares the same game logic and content.
- The engine suitability review exists and is backed by the slice: each engine/editor
  limitation encountered has a documented general fix, a deliberate Luau-level workaround,
  or a recorded backlog item.
- No open demo-only workaround remains for a general engine/editor capability: every
  friction-log entry is either resolved in the engine/editor or explicitly deferred by a
  recorded decision, and the slice runs on supported engine features plus documented
  project Luau.

## 9. Deferred items and open questions

- A larger overworld, multiple dungeons, parallel/alternate worlds, time travel, dungeon
  maps/compasses, trading sequences, shops/economy, minigames, and a larger item roster.
- Animated tiles (water/waterfalls), parallax/weather, tall multi-tile props, and cutscene
  camera work; add only when a static/scripted substitute cannot carry the slice.
- Gamepad support, control remapping, accessibility options, localization, and difficulty
  options.
- A general dialogue/cutscene scripting language, portraits, rich text, and voice.
- Whether sprite animation, collision helpers, and modal input remain shared Luau modules or
  become editor-aware engine features depends on the slice's real needs and a second
  consumer.
- In-editor pixel/atlas editing remains deferred to `sprite-authoring-plan.md`; revisit only
  if external tools block content production.
- Store submissions, auto-updaters, telemetry/crash reporting, and a cross-platform
  packaging wizard are product work beyond proving the demo builds.

## 10. Main risks

- **Scope creep from the genre.** "Zelda-like" can expand into a full overworld and many
  dungeons. Enforce the content cap in section 6 and reject additions unless they replace
  something already in the slice.
- **IP/trade-dress drift.** Similarity creeps in through names, item icons, map layouts, UI
  framing, or music. Keep the legal checklist in section 2 and review title, art, and store
  text before release.
- **Content production is the bottleneck.** Original art, music, and story take longer than
  the code for a small slice. Lock a small asset list, use programmer art early, and avoid
  bespoke cutscenes or large sprite counts.
- **Save and state design arrives late.** Bolting persistence onto live Lua tables causes a
  rewrite. Phase 1's two-room save/continue gate blocks Phase 2 content work.
- **Drawing order is treated as cosmetic.** Y-sorting and foreground layers affect room
  authoring; settle them before creating many rooms and tall props.
- **Host differences appear late.** Browser audio unlock, storage quotas, Android file
  access, and touch layout need real-device checks, not only headless scenarios.
- **Engine gaps get hidden by game-specific workarounds.** A playable demo can mask missing
  general capabilities with one-off Luau code; the no-shortcuts rule treats that as a
  failure, not a solution. Keep the friction log current, mark temporary shims, and remove
  them before acceptance. If the same workaround is needed twice or hurts authoring, treat
  it as an engine/editor finding.
- **The demo stalls on tooling.** Resist building a pixel editor, map generator, or engine
  animation editor for this slice; use external art tools and existing editor workflows
  until repeated pain justifies a general feature.
- **Native delivery claims get ahead of measurement.** Keep the native-build pitch to the
  concrete point—no bundled browser engine—and report measured startup, memory, and package
  size rather than promising a performance advantage.
