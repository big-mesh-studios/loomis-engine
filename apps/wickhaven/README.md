# Wickhaven's Last Light

Original top-down 16-bit-style action-adventure demo for Loomis — the reference project for
the action-adventure vertical slice.

**Status:** playable slice in the editor (native/web) + headless scenarios; standalone hosts
and real-device verification remain (see plan/friction log).

- Locked slice spec: [`docs/action-adventure-slice-spec.md`](../../docs/action-adventure-slice-spec.md)
- Parent plan: [`docs/action-adventure-demo-plan.md`](../../docs/action-adventure-demo-plan.md)
- Suitability review: [`docs/action-adventure-suitability-review.md`](../../docs/action-adventure-suitability-review.md)
- Friction log: [`docs/action-adventure-friction-log.md`](../../docs/action-adventure-friction-log.md)
- Asset ledger: [`project/assets/CREDITS.md`](project/assets/CREDITS.md)

## Play

Open `apps/wickhaven/project` in the Loomis editor, select `Main Camera 2D` in `game.scene`,
and press **Play Here**. Headless check:

```sh
./build.sh smoke-test
./zig-out/loomis_editor_headless_smoke apps/wickhaven/project \
  apps/editor/assets/LatoLatin-Regular.ttf --scenarios
```

Controls: WASD/arrows move; F/J attack; E interact/confirm; Q/K Signal Flares; P pause
(or touch joystick + USE/ATK/ITEM/MENU). Title: E New Game, Q Continue. Dialogue/banners:
E advances. Pause: E resume, Q save. Game over: E retry from last save, Q title.

## Regenerate content/tools

```sh
python3 apps/wickhaven/tools/generate_spike_assets.py      # placeholder PNGs
zig run --dep loomis -Mroot=apps/wickhaven/tools/generate_pipeline_test.zig -Mloomis=src/loomis.zig
zig run --dep loomis -Mroot=apps/wickhaven/tools/generate_game_project.zig -Mloomis=src/loomis.zig
python3 apps/wickhaven/tools/generate_audio.py             # placeholder music/SFX
```

`generate_game_project.zig` writes the 12 room tilemaps/scenes, generated
`scripts/content/layouts.luau` collision/layout grids, and the persistent `scenes/game.scene`
shell (camera, player, HUD/title/pause/ending panels, pooled sprites, touch controls).

## Project layout

```text
apps/wickhaven/
  project/
    loomis.project
    scenes/                 -- game.scene shell + 12 room scenes + room-lifecycle test scenes
    assets/                 -- tiles_village/hero/objects PNGs, font, pipeline tileset/tilemaps,
                               audio/*, maps/*.tilemap, CREDITS.md
    scripts/
      rules.luau            -- tuning/constants/sound ids/save key
      game.luau             -- persistent controller (state machine, combat, boss, rooms, UI)
      content/layouts.luau  -- GENERATED room grids + scene/map refs
      content/rooms.luau    -- room graph + doors, NPCs, enemies, chests, pickups, hazards
      content/dialogue.luau -- original dialogue, signs, banners, ending
      content/validate.luau -- room/door/dialogue/critical-content validation
      lib/collision.luau    -- AABB vs tile grid movement
      lib/save.luau         -- versioned Continue JSON schema
      lib/sprite_anim.luau  -- shared named sprite-clip playback (frames/fps/loop/once)
      content/animations.luau -- authored hero sprite clips
      room_test.luau, probe_a.luau, probe_b.luau -- two-room lifecycle test scripts
    scenarios/              -- headless smoke/lifecycle/slice scenarios
  tools/                    -- deterministic placeholder asset/audio/project generators
```

## Scenarios

- `pipeline_test` — 320×192 pixel-art test room (anchors, UV frames, tilemap).
- `room_lifecycle` — persistent root + Room A → Room B → Room A overlay transfers and spawn
  placement with old-room teardown.
- `slice_title` — title → New Game → village loaded with persistent HUD/player.
- `slice_village_pell` — walk to Old Pell, page dialogue, grant Lamp-Shield banner.
- `slice_save` / `slice_continue` — pause save and Continue restore (in-runtime storage).
- `slice_content` — validates 12-room door reciprocity, scenes/layouts, dialogue refs, and
  reachability.
- `slice_room_transfer` — keyboard-driven walk through the east door from village to Cliff
  Path with spawn placement.

## Known gaps (see friction log FL-005)

- Standalone Wickhaven native/web/Android builds and real-device visual/touch/audio testing.
- Remaining headless scenarios: chest persistence, combat/shield, boss defeat, ending flow.
- Durable saves: native/headless/Android write `<project>/.loomis/saves/<key>.sav` atomically;
  web editor uses `localStorage` (`loomis.save.<key>`).
- Named audio: engine mixer + `loomis.audio_play/stop/volume` (ABI 8), WAV music/SFX via
  editor/headless/Android, WebAudio asset/channel hooks with gesture unlock in web editor.
