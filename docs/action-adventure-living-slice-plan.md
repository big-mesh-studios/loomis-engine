# Wickhaven's Last Light — Living Slice Plan

Status: **implemented and verified headlessly** — second pass replacing placeholder
presentation and making the world, camera, combat, and audio feel like a complete small
action-adventure. Real desktop/Android hardware checks remain tracked in the friction log
(FL-005); the rebuilt standalone web player still needs a final on-device visual check.

Parent plan: [`action-adventure-demo-plan.md`](action-adventure-demo-plan.md)
Slice spec: [`action-adventure-slice-spec.md`](action-adventure-slice-spec.md)
Friction log: [`action-adventure-friction-log.md`](action-adventure-friction-log.md)

## Locked decisions

- **Primary art source:** [ArMM1998 — "Zelda-like tilesets and sprites"](https://opengameart.org/content/zelda-like-tilesets-and-sprites)
  (Armando Montero, CC0 1.0) — 16×16 overworld/cave/indoor tiles, 16×32 4-direction sword
  hero, and objects. The pack has no regular enemies or boss, so the Brine Crawler, Cinder
  Wisp, Snuffer boss, shield, trees/trunks, and utility/FX sprites are project-original pixel
  art in the ArMM palette.
- **Audio source (unchanged by art swap):** [Ninja Adventure Asset Pack](https://pixel-boy.itch.io/ninja-adventure-asset-pack)
  by Pixel-Boy + AAA, CC0 1.0. The previous curated Ninja art subset is archived under
  `apps/wickhaven/asset_variants/ninja_adventure/` (not loaded by `loomis.project`).
  Only the curated subset the slice needs is committed (about 2.0 MB total assets,
  1.9 MB in `assets/`); exact source files/hashes/edits are recorded in
  `apps/wickhaven/project/assets/CREDITS.md` and `curation_manifest.json`.
- **Audio:** all SFX and music are compact `.ogg` Vorbis files (29 total: 6 music loops + 23
  SFX, ~1.7 MB). Music loops were re-encoded to mono 32 kHz q1; SFX were transcoded from the
  pack's WAVs to OGG. Native/headless/Android decode OGG through vendored `stb_vorbis` lazily
  per sound; browsers decode through WebAudio.
- **Map scale:** 12 areas (4 overworld + 8 dungeon) enlarged to 2–3 screens each:
  overworld 44×26 / 52×28 / 54×32 / 48×28; dungeon 36×24 / 44×28 / 44×28 / 36×24 / 40×26 /
  40×26; boss and ending arenas 32×22. At the 320×192 logical resolution with 16px tiles the
  logical view is **20×12 tiles**, so maps scroll 2–3 screens in each direction with
  landmarks, side alcoves, secrets, water 9-slice basins, and a Foreground layer.
- **Camera:** smooth follow with small dead zone, facing look-ahead only while moving or
  swinging, clamped to current map bounds, snapped on room entry/Continue, and a camera shake
  hook for heavy hits/parries/flares/boss feedback. Room transfers still use
  `loomis.enter_room(room, entry)` to load the next room scene/tilemap over the persistent
  shell; door spawn/trigger regions are derived from each map's dimensions.
- **Composed hero:** separate `Player` (base), `Player Sword`, and `Player Shield` sprite
  layers driven by `content/animations.luau` + `lib/sprite_anim.luau`; shield is visible
  during idle/walk/guard and the sword overlay is shown during attacks/spin. Facing tables
  set equipment offsets and y-sort draw order (shield in front when facing down/side, behind
  when facing up; sword draws front except overhead for up).
- **Slice target:** 20–30 minutes with the same content cap: 12 areas, 2 regular enemy
  archetypes + hazards + two-phase boss, 4 NPCs, 1 dungeon item (Signal Flares), 1 heart
  container, plus a brazier side-challenge/cache and destructible drops.

## Phase 1 — Asset import and presentation spike — done

- [x] Acquired the CC0 Ninja Adventure full pack and inspected character, weapon, shield,
  enemy, boss, tileset, FX, music, and SFX sheets (GitHub mirror confirmed minimal).
- [x] Chose a cohesive hero/NPC set (`NinjaBlue`, `Villager`, `OldMan`, `Woman`, `Village6`),
  two enemy archetypes (`Lizard` = Brine Crawler, `BlueBat` = Cinder Wisp), and the two-phase
  boss (`TenguRed` = the Snuffer).
- [x] Built compact 16×16 tile atlases for overworld/village and the Sunken Lantern dungeon,
  a named-rect `objects.png` atlas (NPCs, enemies, chests, pickups, pots/bushes, houses,
  trees, rocks, gate arch, pillars, braziers, FX frames), and `boss.png`.
- [x] Added composed hero sheets (`hero_base.png`, `hero_sword.png`, `hero_shield.png`) and
  wired base/sword/shield overlay drawing with facing offsets, layer masks, block pose, and
  y-sort ordering in `game.scene` + `game.luau`.
- [x] Updated `assets/CREDITS.md` and `assets/curation_manifest.json` with exact source
  URLs, pack authors, CC0 license, imported files/hashes, derived edits, and removed
  placeholder assets; re-ran the Nintendo/Zelda IP guardrail scan. (Art later replaced by
  the ArMM1998 pass below; active audio still comes from this pack.)
- [x] Kept the curated subset small (~2.0 MB assets; source pack not committed); removed old
  placeholder generators and WAV placeholders.

## Phase 2 — Larger maps, dynamic bounds, camera follow — done

- [x] Removed hardcoded 20×12 bounds/spawns/triggers from `lib/collision.luau`, `rules.luau`,
  and `game.luau`; door spawns/triggers and camera clamps derive from each room's generated
  width/height.
- [x] Rewrote `tools/generate_game_project.zig` to generate 12 enlarged maps with Ground,
  Detail, and Foreground layers, hand-designed path networks, landmarks, ponds/cisterns,
  buildings, alcoves, breakables, cracks, braziers, vents, and all room content into
  generated `layouts.luau` + `rooms.luau`.
- [x] Added camera controller: exponential smoothing, dead zone, facing look-ahead while
  active, map-bounds clamping, snap on room entry/Continue, deterministic shake, and room
  title fade-in.
- [x] Updated `content/validate.luau` to validate dynamic rows/widths, map-size ranges,
  allowed cells, door gaps, spawn/object standability, critical content, atlas entries,
  composed-hero clip bounds/offsets, and content caps.
- [x] Added headless coverage: `slice_room_transfer` (large-map transfer + snapped camera),
  `slice_camera_follow` (follow easing and all-edge clamping), `slice_composed_hero`
  (layer masks + facing offsets), and re-verified all original slice scenarios on the new
  coordinates.

## Phase 3 — Combat feel, verbs, and exploration fun — done

- [x] **Shield parry:** automatic front block kept; holding Attack with the shield raises a
  guard pose, a fresh raise within 0.22 s parries (stuns nearby melee enemies, staggers the
  boss, reflects Wisp embers back as friendly projectiles), with `sfx_parry`, spark flash,
  hitstop, and camera shake.
- [x] **Sword combo / spin finisher:** three-tap combo (1/1/2 damage, wider finisher arc,
  knockback, slash FX, hitstop, shake); holding through a charged guard glows and releasing
  triggers a 360° spin finisher (2 damage) with `sfx_spin` and `spin` FX.
- [x] **Signal Flares as a tool:** tossed with forward velocity, wall bounces, friction,
  blinking fuse, chain detonation, self-damage caution, cracked-wall opening, brazier
  lighting, breakables, enemies, and boss coat/cocoon stun. Flare Vault brazier pair opens
  a secret cache behind a secret wall.
- [x] **Enemy upgrades:** Crawler chase → wind-up telegraph → lunge → recovery, knockback and
  parry stun; Wisp drift, fixed-aim telegraph spark, reflectable ember, parry defeat; boss
  phase 1 air → wind-up → swoop → landed/stun with flare vulnerability; phase 2 rooted cocoon
  with rotating 8-ember rings, Cinder Wisp adds, and flare-cracked exposure.
- [x] **Exploration rewards:** destructible pots/bushes with heart/flare drops, hidden heart
  caches (side alcoves and brazier secret), key chest, flare chest, flare rack, hub save
  lamp, and updated Old Pell/Tobin hints for the new mechanics.
- [x] **Juice/UX:** room-name fade card, boss HUD panel (`THE SNUFFER hp/max PHASE n`), room
  title, hitstop, screen shake, parry/block flash, low-health HUD warning, room/pickup
  sparkles, boss phase banner, title hint line, and hold-ATK touch support via
  `ui.press`/`ui.release`.
- [x] Updated headless coverage: `slice_spin_parry`, `slice_ember_parry`,
  `slice_flare_puzzle`, `slice_shield_combat`, `slice_boss_ending`, and
  `slice_dialogue_blocking`.

## Phase 4 — Audio and presentation — done

- [x] Imported 6 Ninja Adventure music loops (title/village/field/dungeon/boss/ending) and
  23 SFX as OGG Vorbis; manifest and `game.luau` map named tracks and gameplay SFX.
- [x] Added native/headless/Android OGG decoding through `src/assets/ogg.zig` +
  `third_party/stb_vorbis.c`, with lazy per-asset decode/upload in the shared runtime (so
  first audio use no longer decodes every track); browser WebAudio path unchanged and
  verified with the Node host smoke. Android build scripts compile/link `stb_vorbis.c` with
  NDK clang.
- [x] Title/village/field/dungeon/boss/ending music switching, victory/game-over jingles,
  and manifest/CREDITS final provenance pass (CC0 Ninja Adventure audio + ArMM1998/derived
  art + shared fonts only).

## Phase 4b — ArMM1998 art replacement pass — done

- [x] User chose the recommended ArMM1998 kit; added `tools/curate_armm_assets.py` reading
  `Overworld.png`, `cave.png`, `Inner.png`, `character.png`, and `objects.png` and emitting
  the same asset interfaces as the Ninja curation script.
- [x] Preserved the previous curated Ninja art subset (PNG atlases, `atlas.luau`,
  `animations.luau`, `generated_tiles.zig`, manifest snapshot) under
  `apps/wickhaven/asset_variants/ninja_adventure/`; audio files and audio manifest entries
  are unchanged.
- [x] Built seamless ArMM village/dungeon tile atlases from the sheets' flat tiles (bright
  grass, shaded dark grass, dirt, slate pavers, hedge border, Inner blue-grey stone slabs,
  slate brick walls with derived top cap, cave-water 9-slice). Sparse grass/dirt/moss detail
  overlays and the vent/crack/objects are project-original pixels in the ArMM palette.
- [x] Repacked the hero as 16×32 walk rows (down/up/left/right) in `hero_base.png`, extracted
  blade + slash arcs from the source 32×32 attack frames into `hero_sword.png` (left-facing
  attacks mirror the right row with negative X scale), and authored a 2-frame heater shield
  overlay. Updated `content/animations.luau` and hero/shield/boss sprite sizes + offsets.
- [x] Authored the ArMM-palette gap assets in the curation script: Brine Crawler and Cinder
  Wisp frames, two-phase Snuffer boss (48×48, 4×2), 4 recolored NPCs, trees/trunks, houses
  and recolored roofs, rocks/pillar/urns/chests/items, and slash/spin/blast/puff FX.
- [x] Re-rendered all 12 tilemap review maps and reviewed seams; replaced the initial busy
  flecked slate floor with the calm `Inner` slab tile, fixed the cave-water source cell, and
  updated `docs/tilemap-review/README.md`. All 12 rooms remain reachable by flood fill.
- [x] Re-ran verification after the swap: `zig build test`, 17/17 headless scenarios from
  both project directory and cooked pack, headless player smoke, Node browser host smoke,
  and `wickhaven-web` rebuild; updated `CREDITS.md`, manifest, README, and shortlist status.

## Phase 5 — Verification and delivery polish — done headlessly; hardware checks pending

- [x] 17 headless scenarios pass from the project directory and from a cooked pack
  (`assetc cook`: 8 textures, 29 OGG sounds, 14 scripts, 51 items cooked by the
  `curate_ninja_assets.py`/`curate_armm_assets.py` outputs).
- [x] Browser standalone Node host smoke passes: boot, player mode, keyboard movement,
  pause/save, localStorage Continue after reload, named OGG decode/play, looping music +
  one-shot SFX. Web build rebuilt (`zig build wickhaven-web`, wasm ~1.7 MB; clean project
  tree ~6.2 MB including host/font/Luau module).
- [x] `zig build test` passes. Local `wickhaven-native`/Android real-build checks remain
  blocked by the known Termux/Bionic SDL/NDK limitations (FL-005); no PC/Android SDK locally.
- [x] Softlock review: every room's walkable cells, doors, NPCs, chests, pickups,
  breakables, and enemies verified reachable by an independent flood fill; doors gated by
  key/crack/everflame flags have their prerequisite content verified by validation and
  scenarios.
- [ ] Final real-device visual/touch/audio pass on the rebuilt standalone web player
  (`?profile=1` for metrics) and on desktop/Android hardware when available.
