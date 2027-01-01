# NES Platformer Slice Plan

Status: playable headless slice complete (2027-01-01); desktop editor polish + M5 export pending

## Goal

Build a minimal, editor-authored one-level Mega Man-style action platformer as a practical
showcase of the Loomis editor/runtime and as the acceptance project for M5 export. The slice
should exercise tilemap collision, prefab instances, the reusable 2D gameplay component kit,
sprite flipbook animations, named input actions, HUD/UI, project scenarios, and later the
prebuilt player export pipeline.

Working folder: `apps/nes-platformer` (display name changeable; placeholder "Blue Circuit").

## Slice scope

One complete 16:9 level, roughly **80x18 tiles** at 16px (about four 20x12 screens with
horizontal scrolling), split into five areas:

1. **Start area** — safe tutorial space, on-screen controls, first health pickup.
2. **Platforming section** — gaps/pits, raised blocks, an optional short ladder route.
3. **Enemy section** — two or three patrol enemies, shooting tutorial.
4. **Hazard section** — spikes/floor hazard and a risky health pickup.
5. **Final area** — small enemy pair and a goal/teleporter trigger with "STAGE CLEAR".

Core mechanics:

- Run, jump, shoot, take damage, die/respawn at a checkpoint, and finish the level.
- **Player:** `gameplay.Character2D`, `gameplay.Health` (4 HP), `gameplay.Hurtbox2D`, and
  `animation.Animator` driven by `loomis.play_animation`.
- **Buster shots:** prefab spawned through `loomis.spawn_prefab`; sprite + `gameplay.Hitbox2D`
  team 1; max 2-3 active shots; despawn on walls/pits/hit.
- **Enemy:** one patrol archetype with `gameplay.Health`, `gameplay.Hurtbox2D`, contact
  `gameplay.Hazard`, and per-instance prefab overrides (speed/patrol range/HP). A second enemy
  type is a stretch goal.
- **Pickups:** `gameplay.Pickup` health pickup.
- **Triggers:** `gameplay.Trigger` for checkpoint and stage goal.
- **Camera:** authored `render.Camera2D` + `gameplay.CameraFollow2D` targeting `Player`,
  clamped to the level tilemap.
- **HUD:** authored `ui.Root`/`ui.Text` showing HP, controls hint, and "STAGE CLEAR", plus
  authored touch joystick and JUMP/FIRE buttons.
- **Named actions:** `move_left`, `move_right`, `jump`, `shoot`; **touch support** includes
  an authored `ui.Joystick` virtual stick plus virtual **JUMP** and **FIRE** `ui.Button`
  entities on the HUD, feeding the same gameplay paths as keyboard input.

Out of scope for v1: boss fights, weapon switching, charge shot, slide, moving platforms,
score combos, multi-level progression, save files. Ladders are a stretch goal if the climb
animation and a small script/component fit cleanly; otherwise use a jump route.

## Asset plan

Primary visual set:

- NES player sprite Megaman style Spritesheet + items:
  <https://claudiasiras.itch.io/nes-player-sprite-megaman-style-spritesheet-items>
- Platformer Megaman Tileset 16x16 Pixelart - Green:
  <https://claudiasiras.itch.io/platformer-megaman-tileset-16x16-pixelart-green>

License/provenance:

- Both packs are free for free and paid projects with credit **"Claudia Siras on Itch.io"**;
  do not resell or claim the art as our own.
- Add `apps/nes-platformer/project/assets/CREDITS.md` with source URLs, license notes, and
  modifications.
- Keep raw downloaded archives out of git; commit only the curated assets the project needs.

Curation:

- **Player:** pre-composite the grayscale body with the chosen blue tint and face into one
  ready-to-use sprite sheet via `tools/curate_assets.py`. This keeps gameplay clips and entity
  composition simple; keep the source face/body split documented in CREDITS.
- Generate authored `.lanim` sprite clips from the pack: `idle`, `run`, `jump/fall`, `shoot`,
  `shoot_run`, `shoot_air`, `hurt`, and optional `climb`. Left-facing uses horizontal flip.
- **Tileset:** slice `tileset_verde.png` as 16x16; create `.tileset` with solid/one-way/hazard
  flags; author the `.tilemap` in the editor (or bootstrap it with a deterministic tool, then
  polish in the editor).
- **Enemies/effects:** the supplied player pack has no enemies. In order of preference:
  1. Use a small compatible CC0/CC-BY 16x16 enemy pack matching the NES palette (for example
     preview "Mega Bot Assets Pack" CC0 on OpenGameArt before adopting).
  2. Otherwise create simple original 16x16 enemy/bullet/effect sprites in the same palette
     and record them as project-original art.
- Audio (CC0 OGG, wired): stage loop **Mega Bot Bay** by ansimuz (from the Mega Man-style
  **MegaBot Areas Pack 1**), stage-clear fanfare **Glorious victory fanfare NES** by
  congusbongus, and 7 sound effects from **SFX: The Ultimate 2017 8 bit Mini pack** by
  phoenix1291. Curated files live in `apps/nes-platformer/project/assets/audio/` and are
  declared in the manifest. Playback uses `loomis.audio_play` on logical `music`/`sfx`
  channels for the stage loop, fanfare, jump, shoot, pickup, enemy hit, enemy down, player
  hurt, and checkpoint. The two music tracks are re-encoded mono Vorbis (stage loop 496 KB,
  fanfare 116 KB) so first-play native decode stays within the 100 ms Luau script budget.

## Project layout

```text
apps/nes-platformer/
  project/
    loomis.project
    scenes/
      level1.scene                  # camera, tilemap, player, prefabs, HUD
    prefabs/
      player.lprefab
      enemy_patrol.lprefab
      player_shot.lprefab
      spike.lprefab
      pickup_health.lprefab
      checkpoint.lprefab
      goal.lprefab
    assets/
      player.png, tiles.png, items.png
      level1.tileset, level1.tilemap
      CREDITS.md
      audio/...
    animations/
      player_*.lanim
    scripts/
      rules.luau
      game.luau                    # HUD, state, respawn, stage clear, events
      player.luau                  # input -> Character2D, animation, shooting
      player_shot.luau
      behaviors/enemy_patrol.luau
    scenarios/
      slice_level1.lscenario
  tools/
    curate_assets.py               # source pack -> curated PNGs + .lanim
    render_level.py                # optional review render from authored tilemap/prefabs
  README.md
```

The level scene is the editor-owned source of truth: prefab instances for the player, enemies,
spikes, pickups, checkpoint, and goal; a layered tilemap; and authored camera/HUD nodes.
Component fields/prefab overrides own per-entity tuning; `rules.luau` holds game-level constants.

## Engine/editor gaps to watch

Most needs are covered by M1-M4. Likely friction points:

- **Ladders:** no dedicated component yet. Use a project script (trigger + manual vertical
  movement) or skip in the first pass. If generally useful, add `gameplay.Ladder2D` later.
- **Projectile wall collision/despawn:** no `Projectile2D` component. The shot script can use
  `loomis.tilemap_collision` to check/despawn against solids while host `Hitbox2D` handles
  damage. If awkward, add a small reusable projectile component in a follow-up.
- **Hit feedback:** `gameplay.hit` reports the damaged target, not the attacker. The shot
  script can do its own overlap check for despawn, or we later add source info if more games
  need it.
- **Enemy ledge/wall turning:** use the tilemap collision API in `enemy_patrol.luau`, or start
  with authored patrol ranges.

Avoid engine changes unless the slice clearly needs them; capture any fixes as small tested
commits.

## Testing and acceptance

Headless / local checks before export:

- `slice_level1.lscenario` runs the real game and verifies:
  - scene loads, player is grounded on the tilemap, HUD initial state;
  - run/jump via named actions, plus virtual joystick / Jump / Fire touch buttons;
  - shooting an enemy twice kills it (keyboard shot + touch FIRE shot);
  - health pickup collected and HUD updates;
  - spike/hazard damages player with i-frames;
  - death respawns at checkpoint;
  - reaching the goal triggers stage clear;
  - camera follows and clamps.
- Existing `zig build test`, editor headless smoke, and Wickhaven scenarios remain green.
- Optional `render_level.py` renders a review PNG to catch bad tile seams/placements.

Later on desktop PC (M5):

- Author/polish the level in the editor and verify pixel editor/tileset/timeline flows.
- Use this project as the M5 acceptance target: cook pack -> prebuilt web player container ->
  launch exported build and play through the level.
- Verify native desktop export container when available.

## Milestones

- [x] **Assets + scaffolding:** downloaded/curated Claudia Siras player + green tileset +
  items; generated `player.png`, `objects.png`, `.lanim` clips, tileset/tilemap, manifest,
  and `CREDITS.md`.
- [x] **Playable player sandbox:** 72x14 layered level tilemap, `player` prefab with
  `Character2D` + `Health` + `Hurtbox2D`, flipbook animation via `play_animation`, camera
  follow with map clamping.
- [x] **Combat + props:** `player_shot` prefab + script, `enemy_patrol` prefab with
  `EnemyPatrol` behavior params, health/hurt/hazard, pickups, checkpoint/goal triggers,
  HUD and game controller.
- [x] **Build level 1:** start/pit/platform/spike/checkpoint/plateau/final arena layout with
  one-way platform, hazards, two health pickups, five patrol enemies, and goal beacon.
  (Generated deterministically; editor polish remains for the desktop pass.)
- [x] **Audio wiring:** stage loop, stage-clear fanfare, and jump/shoot/pickup/enemy
  hit/enemy down/player hurt/checkpoint cues wired and exercised by the scenario.
- [x] **Scenarios + polish:** `slice_level1.lscenario` covers keyboard + touch joystick
  movement, keyboard + touch jump, one-way platform, pit respawn, pickup/HUD, two-shot enemy
  defeat (keyboard + touch FIRE), spikes/i-frames, checkpoint death respawn, camera clamp,
  and stage clear; app README + credits written.
- [ ] **Desktop pass / M5:** editor visual polish/ladders as desired, then M5
  prebuilt-container export and end-to-end playtest/export verification.

## Defaults

- Project folder `apps/nes-platformer`, display name changeable.
- Pre-composited player sheet for simplicity.
- One enemy type + spikes/pits for v1; second enemy/boss later.
- Virtual touch joystick + JUMP/FIRE buttons are included (same HUD widget pattern as
  Slime Slasher / Animal Hospital).
- Ladders as a stretch goal, not a blocker.
- Use the supplied Claudia Siras player + green tiles; add a small compatible CC0/CC-BY enemy
  pack or original palette-matched enemies for actual opponents.
