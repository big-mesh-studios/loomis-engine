# Wickhaven's Last Light

Original top-down 16-bit-style action-adventure demo for Loomis — the reference project for
the action-adventure vertical slice.

**Status:** playable slice in the editor (native/web), headless scenarios, and standalone
native/browser/Android player builds; the standalone web target has been verified on a real
device. Desktop native and Android hardware checks remain (see plan/friction log).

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

## Standalone builds

All three standalone hosts reuse the same authored project and the shared Loomis runtime in
explicit player mode (the manifest's first scene, `scenes/game.scene`, fills the window with
no editor chrome or editor shortcuts).

```sh
./bootstrap.sh
./build.sh wickhaven-native
./run-wickhaven-native.sh                 # native SDL3 + OpenGL 3.3 window

./build.sh wickhaven-web
./serve-wickhaven-web.sh 8773             # open http://127.0.0.1:8773/
# Optional on-screen profiling readout: http://127.0.0.1:8773/?profile=1

./bootstrap.sh android
./build.sh wickhaven-android              # zig-out/android/wickhaven-android-debug.apk
```

Headless standalone player smoke (runtime player mode, key input, pause/save, movement):

```sh
./build.sh smoke-test
./zig-out/loomis_editor_headless_smoke apps/wickhaven/project \
  apps/editor/assets/LatoLatin-Regular.ttf --player-smoke
```

Browser standalone host smoke (fake WebGL/WebAudio DOM shim; boots the built wasm + project,
checks player mode, keyboard movement, localStorage save/Continue reload, and named audio):

```sh
WICKHAVEN_SMOKE_STORAGE=/tmp/wickhaven-web-storage.json \
  node apps/wickhaven/tools/web_host_smoke.mjs zig-out/wickhaven-web
```

Cooked pack (optional for native `--pack` or deployment tooling):

```sh
./build.sh wickhaven-cook                 # zig-out/wickhaven-project/wickhaven.pack
```

Save locations:
- Native: `<project>/.loomis/saves/<sanitized-key>.sav` (profile key is `save.continue`, so
  `apps/wickhaven/project/.loomis/saves/save.continue.sav` when run from the repository).
- Browser: `localStorage["loomis.save.save.continue"]`.
- Android: `<app internal storage>/project/.loomis/saves/save.continue.sav` (the bundled
  project is copied once to app-private storage on first launch; saves survive restarts).

Android metadata: version code `1`, version name `0.1.0`, label `Wickhaven's Last Light`, and
the original placeholder lighthouse launcher icon in `platform/android/res-wickhaven/`.

### Real-device verification checklist (pending hardware)

These items cannot be completed in the local Termux/headless environment and are tracked under
FL-005:

- **Desktop native:** window/camera letterboxing at 16:9 and 5:3, keyboard movement/combat/
  pause, music loop + overlapping SFX, focus loss/resume, save file under the project
  `.loomis/saves/` and Continue after process restart.
- **Browser:** real WebGL2 pixel scaling/letterboxing, keyboard + touch joystick/buttons,
  WebAudio unlock on first gesture, localStorage save across page reload, fullscreen button,
  orientation change, focus loss/resume, and storage-quota failure handling.
- **Android:** install `wickhaven-android-debug.apk`, landscape touch controls, OpenSL ES
  music loop + SFX, save under app-private `project/.loomis/saves/` surviving process restart,
  home/app-switch resume, and rotation/lifecycle transitions.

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
- `slice_chest_persistence` — key chest opens once and stays opened across room re-entry.
- `slice_shield_combat` — facing contact is blocked by the Lamp-Shield; two sword swings
  defeat a Brine Crawler.
- `slice_boss_ending` — Signal Flares break both Snuffer phases, sword hits defeat it,
  Everflame unlocks the north door, ending pages advance, and the game returns to title.
- `slice_dialogue_blocking` — held movement input is frozen while dialogue/banner is open and
  resumes after closing it.

Scenarios use project-local `test.warp` / `test.set` events emitted only by scenario files to
place the player in a room/flag combination before exercising normal key input; normal play
never emits `test.*` events.

## Known gaps (see friction log FL-005)

- Desktop/Android hardware visual/touch/audio testing (standalone web verified on the user's
  device; local headless Chromium loses its WebGL context under SwiftShader). Native/browser
  logic and web host boot/save/audio are also checked by the headless player and Node host
  smokes.
- Final original art/audio replacement remains post-slice production; the slice ships the
  original placeholders recorded in `project/assets/CREDITS.md`.
- Durable saves: native/headless/Android write `<project>/.loomis/saves/<key>.sav` atomically;
  browser hosts use `localStorage` (`loomis.save.<key>`).
- Named audio: engine mixer + `loomis.audio_play/stop/volume` (ABI 8), WAV music/SFX via
  editor/headless/Android/native (SDL3 mixing) and WebAudio asset/channel hooks with gesture
  unlock in browser hosts.
