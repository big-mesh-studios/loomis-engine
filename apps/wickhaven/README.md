# Wickhaven's Last Light

Original top-down 16-bit-style action-adventure demo for Loomis — the reference project for
the action-adventure vertical slice. The **Living Slice** pass replaces the temporary
placeholders with CC0 ArMM1998 16×16 tiles/hero art (plus original derived sprites in its
palette) and CC0 Ninja Adventure OGG music/SFX, enlarged scrolling maps with a smooth clamped
camera, a composed hero (base + sword + shield layers), combo/parry/spin combat, Signal Flare
tool puzzles, and a two-phase Snuffer boss.

**Status:** playable slice in the editor (native/web), headless scenarios, and standalone
native/browser/Android player builds. The standalone web target was verified on a real device
before this pass; the rebuilt Living Slice web player still needs a final on-device visual
check (local desktop/Android hardware checks remain pending, see below).

- Slice spec: [`docs/action-adventure-slice-spec.md`](../../docs/action-adventure-slice-spec.md)
- Living Slice plan: [`docs/action-adventure-living-slice-plan.md`](../../docs/action-adventure-living-slice-plan.md)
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

Controls (keyboard / touch, driven by named `input_action` bindings in `loomis.project`):

- **Move:** WASD/arrows or touch joystick.
- **Attack / combo:** tap F/J (or ATK). Three timed taps chain a combo; the third hit is a
  wider, heavier finisher.
- **Guard / parry / spin:** hold F/J (or hold ATK) with the Lamp-Shield to brace. A front
  block still turns aside blows automatically; raising the guard just before a hit lands is a
  timed **parry** that stuns nearby enemies and reflects Wisp embers. Hold through the charge
  glow, then release to unleash a **spin finisher**.
- **Signal Flares:** Q/K (or ITEM). Flares toss forward, bounce off walls, blink, chain, and
  burst — cracking walls, lighting braziers, breaking pots/bushes, and stunning the boss.
- **Interact/confirm:** E (or USE). **Pause/save:** P (or MENU).
- Title: E New Game, Q Continue. Dialogue/banners: E advances. Pause: E resume, Q save.
  Game over: E retry from last save, Q title.

Slice content: 12 areas (4 overworld + 8 dungeon) on 2–3 screen maps, 4 NPCs, 2 regular enemy
archetypes (Brine Crawler lunge, Cinder Wisp embers) plus floor vents, a two-phase Snuffer
boss, Signal Flares, one heart container, destructibles with drops, cracked walls, a brazier
secret cache, and a 20–30 minute target.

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
checks player mode, keyboard movement, localStorage save/Continue reload, and named OGG audio):

```sh
WICKHAVEN_SMOKE_STORAGE=/tmp/wickhaven-web-storage.json \
  node apps/wickhaven/tools/web_host_smoke.mjs zig-out/wickhaven-web
```

Cooked pack (optional for native `--pack` or deployment tooling):

```sh
zig build assetc
./zig-out/bin/loomis-assetc cook apps/wickhaven/project /tmp/wickhaven.pack
./zig-out/loomis_editor_headless_smoke apps/wickhaven/project \
  apps/editor/assets/LatoLatin-Regular.ttf --pack /tmp/wickhaven.pack --scenarios
```

Audio in all runtimes is **OGG Vorbis** (29 files: 6 music loops + 23 SFX, ~1.7 MB). Native,
headless, and Android hosts decode OGG through `third_party/stb_vorbis.c` on first use;
browsers decode through WebAudio. Android builds compile `stb_vorbis.c` with the NDK clang in
`tools/build_android.sh` / `tools/build_android_wickhaven.sh`.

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

- **Desktop native:** window/camera letterboxing at 16:9 and 5:3, keyboard movement/combo/
  parry/spin/flare, enlarged map camera scrolling, pause, OGG music loop + overlapping SFX,
  focus loss/resume, save file under the project `.loomis/saves/` and Continue after restart.
- **Browser:** real WebGL2 pixel scaling/letterboxing, keyboard + touch joystick/buttons
  (including hold-ATK guard/parry/charge-release spin), WebAudio unlock and OGG decode on
  first gesture, localStorage save across page reload, fullscreen button, orientation change,
  focus loss/resume, and storage-quota failure handling.
- **Android:** install `wickhaven-android-debug.apk`, landscape touch controls, OpenSL ES
  OGG music loop + SFX, save under app-private `project/.loomis/saves/` surviving process
  restart, home/app-switch resume, and rotation/lifecycle transitions.

## Regenerate content/tools

```sh
# 1. Curate the CC0 ArMM1998 art set from a local unpacked copy of the pack's gfx/ folder:
#    https://opengameart.org/content/zelda-like-tilesets-and-sprites (pack not committed)
python3 apps/wickhaven/tools/curate_armm_assets.py "/path/to/gfx"
# writes project/assets/{tiles_village,tiles_dungeon,hero_base,hero_sword,hero_shield,boss,objects}.png,
# project/assets/curation_manifest.json (preserving the active OGG audio metadata),
# project/scripts/content/atlas.luau, tools/generated_tiles.zig
#
# The active OGG audio set is curated separately by curate_audio.py from the CC0 Ninja
# Adventure pack: https://pixel-boy.itch.io/ninja-adventure-asset-pack (audio only; the
# previous Ninja art subset was removed after the ArMM1998 swap was accepted).

# 2. Map editing workflow: the 12 room tilemaps in project/assets/maps/*.tilemap are the
#    authored visual source of truth (edit them in the Loomis editor or via the tilemap MCP
#    tools). Per-tile collision flags live on the tilesets (tiles_village.tileset /
#    tiles_dungeon.tileset) and can be toggled for the selected palette tile in Tools → Tile
#    Authoring or via the tilemap_set_tile_flags MCP command. Room entities/doors/props are
#    authored as prefab marker instances in project/scenes/room_*.scene using prefabs in
#    project/prefabs/*.lprefab (gameplay.Marker component + preview sprite). content/rooms.luau
#    holds room metadata only; content/room_markers.luau queries the active room scene at
#    runtime. The game derives room collision grids in content/room_grid.luau via the engine
#    loomis.tilemap_* API. Validate maps, tile flags, marker ownership/fields, borders/doors,
#    and reachability with:
python3 apps/wickhaven/tools/room_layout_check.py

# 3. Regenerate the Phase 0 pixel-pipeline / room-lifecycle test rooms:
zig run --dep loomis -Mroot=apps/wickhaven/tools/generate_pipeline_test.zig -Mloomis=src/loomis.zig

# 4. Render every room tilemap + static content to PNG for visual seam review
#    (also runs the room layout check first):
python3 apps/wickhaven/tools/render_tilemaps.py      # docs/tilemap-review/*.png
```

Replacement-art research and the decision record (SNES/LttP-style non-Ninja candidates,
licenses, previews) are in
[`docs/asset-replacement-shortlist.md`](../../docs/asset-replacement-shortlist.md). The
ArMM1998 kit was chosen and imported; the previous Ninja art subset was removed after
acceptance, leaving only the CC0 Ninja Adventure OGG audio.

Map tilemaps (`assets/maps/*.tilemap`, Ground + Detail + Foreground layers), tileset
collision flags (`assets/tiles_*.tileset`), and room scenes (`scenes/room_*.scene`) are
authored sources of truth. Room entities are `prefab_instance` nodes referencing marker
prefabs in `prefabs/` (each carries a `gameplay.Marker` component plus a preview sprite in
the editor); `content/rooms.luau` is metadata only (name, music, auto-save flag, ending,
brazier reward). The engine caches a collision mask per tilemap from the Ground layer +
tileset tile flags and exposes it to Luau (`loomis.tilemap_info`, `loomis.tilemap_rows`,
`loomis.tilemap_collision`). On room entry, `content/room_markers.luau` queries
`gameplay.Marker` entities, reconstructs room content tables, and hides their preview
sprites; `content/room_grid.luau` then overlays prop/breakable/crack/secret-wall/hazard cells
using shared footprint metadata in `content/room_footprints.luau`. `tools/room_layout_check.py`
decodes the scene/prefab binaries directly to mirror the derivation offline and validate
room-local marker ownership, required fields, borders/doors, reachability, and critical
content. `tools/render_tilemaps.py` consumes the same expanded markers for review renders. `curate_armm_assets.py` writes `generated_tiles.zig`,
`scripts/content/atlas.luau`, and the tileset assets; `curate_audio.py` re-curates the active
OGG audio and audio provenance entries without touching the ArMM art.

## Project layout

```text
apps/wickhaven/
  project/
    loomis.project
    scenes/                 -- game.scene shell + 12 room scenes (prefab marker instances) + tests
    prefabs/                -- room marker/entity prefabs (gameplay.Marker + preview sprite)
    assets/                 -- curated ArMM1998 PNGs + derived sprites, tilesets, font, pipeline
                               test assets, audio/*.ogg (29, Ninja CC0), maps/*.tilemap,
                               CREDITS.md, curation_manifest.json
    animations/             -- authored hero flipbook clips (hero_idle/walk/attack_* .lanim)
    scripts/
      rules.luau            -- tuning/constants, map-size-aware door spawn/trigger, camera clamp
      game.luau             -- persistent controller (state machine, camera, composed hero,
                               combat/parry/spin, flares, braziers/cracks, boss, rooms, UI)
      content/room_grid.luau -- runtime collision grid derivation from tilemap flags + markers
      content/room_markers.luau -- queries gameplay.Marker scene prefabs into room content
      content/rooms.luau    -- room metadata only (name, music, flags, brazier reward)
      content/atlas.luau    -- GENERATED object UV table for objects.png
      content/animations.luau -- sword/shield clip tables and composed-layer offsets
      content/dialogue.luau -- original dialogue, signs, banners, ending
      content/validate.luau -- room/door/dimension/cell/content/atlas/animation validation
      lib/collision.luau    -- data-driven AABB vs tile-grid movement
      lib/save.luau         -- versioned Continue JSON schema
      lib/sprite_anim.luau  -- shared named sprite-clip playback (frames/fps/loop/once)
      room_test.luau, probe_a.luau, probe_b.luau -- two-room lifecycle test scripts
    scenarios/              -- 19 headless smoke/lifecycle/slice scenarios
  tools/                    -- ArMM art/audio curation, room_layout_check.py, review renderer, web smoke
```

## Scenarios

- `pipeline_test` — 320×192 pixel-pipeline test room (anchors, UV frames, tilemap).
- `room_lifecycle` — persistent root + Room A → Room B → Room A overlay transfers and spawn
  placement with old-room teardown.
- `slice_scene_markers` — scene-authored prefab markers populate room content, expose
  `gameplay.Marker` fields/transforms, hide preview sprites, and unload across room changes.
- `slice_title` — title → New Game → village loaded with persistent HUD/player and hidden
  composed layers.
- `slice_village_pell` — page Old Pell's guard/parry/combo/flare hints, grant Lamp-Shield,
  shield overlay becomes visible.
- `slice_save` / `slice_continue` — pause save and Continue restore (in-runtime storage).
- `slice_content` — validates 12-room graph, door reciprocity, enlarged map dimensions, cell
  chars, door/item placement, dialogue/npc/sign refs, atlas entries, animation clips, save
  schema, content cap, and critical content.
- `slice_room_transfer` — keyboard walk through the enlarged village east door into Cliff
  Path with a snapped clamped camera and spawn placement.
- `slice_chest_persistence` — key chest opens once and stays opened across room re-entry.
- `slice_shield_combat` — automatic facing block; two-hit combo defeats a Brine Crawler.
- `slice_boss_ending` — two Signal Flare + two-combo cycles clear both Snuffer phases,
  Everflame unlocks the north door, ending pages advance, title returns.
- `slice_dialogue_blocking` — held movement input is frozen while dialogue/banner is open and
  resumes after closing it.
- `slice_composed_hero` — shield idle/walk offsets, sword attack overlay, layer masks, and
  facing-specific sword/shield positions.
- `slice_camera_follow` — camera snap on entry, eased follow without teleport snap, and
  clamping at all four edges of the enlarged village plus boss-arena entry.
- `slice_spin_parry` — charged guard release spin kills a Crawler; timed guard parry stuns a
  lunging Crawler.
- `slice_flare_puzzle` — Flare Vault chest/rack, flare toss cracking the north wall, lighting
  both braziers to open the secret cache, walking through the secret wall and collecting the
  hidden heart.
- `slice_ember_parry` — timed guard parry reflects a Wisp ember back and defeats the Wisp.
- `slice_death_respawn` — dying in a later room and choosing Try Again restores the saved room
  without leaking pooled sprites from the death room.

Scenarios use project-local `test.warp` / `test.set` / `test.probe` events emitted only by
scenario files to place the player in a room/flag combination or request camera/game state
probes before exercising normal key input; normal play never emits `test.*` events.

## Known gaps (see friction log FL-005)

- Desktop/Android hardware visual/touch/audio testing (standalone web was verified on the
  user's device before the Living Slice rebuild; rebuild still needs a final on-device check).
  Native/browser logic and web host boot/save/OGG audio are also checked by the headless player
  and Node host smokes.
- Android APK is not built locally (no Android SDK/NDK in this environment); build scripts
  compile and link the vendored `stb_vorbis.c` decoder via NDK clang.
- Durable saves: native/headless/Android write `<project>/.loomis/saves/<key>.sav` atomically;
  browser hosts use `localStorage` (`loomis.save.<key>`). The save content version remains 1;
  restored positions are clamped to each enlarged map's bounds.
- Named audio: engine mixer + `loomis.audio_play/stop/volume`, all `.ogg`; native/headless/
  Android decode OGG lazily on first use through `stb_vorbis`, browser hosts decode through
  WebAudio with gesture unlock.
