# Wickhaven's Last Light — asset provenance ledger

Status: **ArMM1998 art pass (Living Slice)**. Active art is curated from the CC0
**ArMM1998 16×16 top-down adventure kit**; active audio remains the compact OGG Vorbis set
curated from the CC0 **Ninja Adventure Asset Pack** (the Ninja art subset was moved to
`apps/wickhaven/asset_variants/ninja_adventure/` on the side). No third-party or ripped
assets with redistribution restrictions are used.

Project: `apps/wickhaven/` · Spec: [`docs/action-adventure-slice-spec.md`](../../../../docs/action-adventure-slice-spec.md) ·
Living Slice plan: [`docs/action-adventure-living-slice-plan.md`](../../../../docs/action-adventure-living-slice-plan.md)

## Primary art source (ArMM1998, CC0 1.0)

- **Pack:** "Zelda-like tilesets and sprites" / 16×16 top-down adventure kit by **ArMM1998
  (Armando Montero)**
- **License:** **CC0 1.0 Universal**
- **Source URL:** <https://opengameart.org/content/zelda-like-tilesets-and-sprites>
  (`gfx_3.zip`, 174.8 KB unpacked to `gfx/`)
- **Curation script:** `apps/wickhaven/tools/curate_armm_assets.py` (reads
  `Overworld.png`, `cave.png`, `Inner.png`, `character.png`, `objects.png`; packs compact
  project atlases, extracts hero sword/swing overlays, recolors/derives variants, writes
  `scripts/content/atlas.luau`, `tools/generated_tiles.zig`, and `curation_manifest.json`)
- **Exact hashes:** source file SHA-256 values and output hashes are in
  [`curation_manifest.json`](curation_manifest.json). Source pack is not committed.
- **Previous art kept on the side:** the curated Ninja Adventure art PNGs, atlas, clip/offset
  table, generated tile metadata, and manifest snapshot are archived under
  `apps/wickhaven/asset_variants/ninja_adventure/` (not loaded by the project manifest).

## Textures, tilesets, sprites, and fonts

| Asset ID | File | Kind / size | Source | License | Notes / edits |
| --- | --- | --- | --- | --- | --- |
| `tiles_village` | `assets/tiles_village.png` | 16×16 tile atlas, 16×8 (256×128) | ArMM1998 `Overworld.png`, `cave.png`, `Inner.png` | CC0 1.0 | Seamless base grass/dirt/stone/water tiles selected from the prefab sheet; dark forest grass and hedge border derived by shading; blue water 9-slice rim derived from the water fill; grass/pebble/flower detail overlays are project-original pixels in the ArMM palette; 2×2 canopy overhang from the pack's round tree canopy |
| `tiles_dungeon` | `assets/tiles_dungeon.png` | 16×16 tile atlas, 16×8 (256×128) | ArMM1998 `Overworld.png`, `Inner.png`, `cave.png` | CC0 1.0 | Inner blue-grey stone slab floor, light paver paths, slate brick walls (top cap derived), cave-water 9-slice, derived vent grate, moss/pebble overlays in ArMM palette |
| `hero_base` | `assets/hero_base.png` | Composed-hero base sheet, 4×4 frames of 16×32 (64×128) | ArMM1998 `character.png` walk rows | CC0 1.0 | Repacked as rows down/up/left/right, 4 walk frames each; attack base reuses standing frame |
| `hero_sword` | `assets/hero_sword.png` | Sword/swing overlay sheet, 4×4 frames of 32×32 (128×128) | ArMM1998 `character.png` attack rows (extracted) | CC0 1.0 | Blade + slash pixels separated from attack frames into a transparent overlay (rows down/up/right/left); left-facing swings reuse right row mirrored with negative X scale |
| `hero_shield` | `assets/hero_shield.png` | Shield overlay sheet, 2 frames of 16×32 (32×32) | Project-original pixel art in ArMM palette | Project-original derived (CC0-compatible) | Rest + raised block heater shield with gold/steel palette and diamond emblem |
| `boss` | `assets/boss.png` | Boss sheet, 4×2 frames of 48×48 (192×96) | Project-original pixel art in ArMM palette | Project-original derived (CC0-compatible) | "The Snuffer" ash-owl: hover flap frames + wind-up/swoop/landed poses with ember belly lantern |
| `objects` | `assets/objects.png` | Named-rect sprite atlas (UV table in `scripts/content/atlas.luau`) | ArMM1998: `Overworld.png` (houses 99,0/192,0, stall, arch gate, round canopy, crate tile reference), `character.png` (recolored front frame for 4 NPCs), `objects.png` (chests, hearts, pot, flare orb, flames/embers, sparkles); project-original derived: shield/enemies/boss assets, trees/trunks/dead tree, rocks, pillar, bush, crystals, urns, key, sign, save lamp, brazier, crate/box, crack wall, vent, open floor, key, heart container, slash/spin/blast/puff FX | CC0 1.0 + project-original derived | One named-rect atlas for the pooled prop/entity renderer; exact rects in `curation_manifest.json`. Left-facing slash FX mirrors via negative X scale |
| `sign`, `save_lamp`, `brazier_lit`, `crate`/`box`, `pot`, `bush`, `rock_brown`, `rock_grey`, `pillar`, `crystal`, `crystal_white`, `flare`, `key`, `tideheart`, `trees`, `enemies`, `boss`, FX arcs/blasts/puffs | inside `assets/objects.png` / `boss.png` | 16×16–48×48 sprites | Drawn by `tools/curate_armm_assets.py` using the ArMM palette; trees reuse the pack canopy + derived trunk; NPCs recolor the pack front frame | CC0 1.0 pack pieces + project-original derived pixel art | Fills the slice's content needs (two enemy archetypes, boss, items, breakables, braziers, FX) in the ArMM style; no Ninja art is used in these active sprites |
| `font` | `assets/font.pgm` | Bitmap font, 128×64 PGM | Shared Loomis sample bitmap font (`apps/slime-slasher/project/assets/font.pgm`, original to this repository) | Loomis project asset (original sample font) | Project manifest bitmap font; unchanged |
| `ui_ttf` | `/LatoLatin-Regular.ttf` (hosts) | TrueType host UI font | Łukasz Dziedzic / Lato (copied into standalone hosts from `apps/editor/assets/`) | SIL Open Font License 1.1 — full text in `apps/editor/assets/LICENSE.txt` | Used by the shared runtime UI text renderer; credited and licensed |
| `app_icon` | `platform/android/res-wickhaven/mipmap-*/ic_launcher.png` | Android launcher icon, 48–192 px | Loomis project (original placeholder) | Project-original placeholder | Lighthouse/flame motif for the standalone Android package; unchanged in this pass |
| `tiles_village.tileset`, `tiles_dungeon.tileset` | `assets/*.tileset` | Loomis tileset metadata (256×128, 16×16 tiles, 16×8 grid) | Generated by `tools/generate_game_project.zig` | Project data | Slicing metadata for the curated ArMM atlases; `pipeline.tileset`/`pipeline.tilemap` remain the Phase 0 pixel-pipeline test room |
| `ninja_adventure_variant` | `apps/wickhaven/asset_variants/ninja_adventure/*` | Previous curated Ninja art subset + atlas/clips/manifest snapshot | CC0 1.0 Ninja Adventure Asset Pack (Pixel-Boy + AAA), curated by `tools/curate_ninja_assets.py` | CC0 1.0 | Kept on the side, not loaded by `loomis.project`; audio from this pack remains active |

Removed/replaced from active assets in this pass: old `tiles_village.png`, `tiles_dungeon.png`,
`hero_base.png`, `hero_sword.png`, `hero_shield.png`, `boss.png`, `objects.png` (Ninja
Adventure art) — archived under `asset_variants/ninja_adventure/`.

## Audio

Audio note: the art swap to ArMM1998 does not change audio. All shipped sound is **OGG Vorbis** (`.ogg`). Music loops were transcoded from the pack's
OGG music to compact mono 32 kHz Vorbis (`-q:a 1`, metadata stripped); SFX were transcoded
from the pack's WAVs to mono 32 kHz Vorbis (`-q:a 1`). `sfx_brazier` is trimmed to 0.75 s;
`sfx_secret` and `sfx_gameover` are trimmed to 1.4 s. Exact source paths, byte sizes, and
SHA-256 hashes are in `curation_manifest.json`.

| Manifest sound | File | Source in Ninja Adventure pack (audio kept from previous CC0 pass) | License | Notes / use |
| --- | --- | --- | --- | --- |
| `music_title` | `assets/audio/music_title.ogg` | `Audio/Musics/26 - Lost Village.ogg` | CC0 1.0 | Title / return-to-title loop |
| `music_village` | `assets/audio/music_village.ogg` | `Audio/Musics/4 - Village.ogg` | CC0 1.0 | Wickhaven village loop |
| `music_field` | `assets/audio/music_field.ogg` | `Audio/Musics/23 - Road.ogg` | CC0 1.0 | Cliff Path, Pine Hollow, Lighthouse Approach |
| `music_dungeon` | `assets/audio/music_dungeon.ogg` | `Audio/Musics/21 - Dungeon.ogg` | CC0 1.0 | Sunken Lantern rooms |
| `music_boss` | `assets/audio/music_boss.ogg` | `Audio/Musics/17 - Fight.ogg` | CC0 1.0 | Snuffer's Nest |
| `music_ending` | `assets/audio/music_ending.ogg` | `Audio/Musics/8 - End Theme.ogg` | CC0 1.0 | Beacon Chamber ending |
| `sfx_sword` | `assets/audio/sfx_sword.ogg` | `Audio/Sounds/Whoosh & Slash/Slash2.wav` | CC0 1.0 | Sword swing |
| `sfx_spin` | `assets/audio/sfx_spin.ogg` | `Audio/Sounds/Whoosh & Slash/Sword2.wav` | CC0 1.0 | Combo finisher / spin |
| `sfx_hit` | `assets/audio/sfx_hit.ogg` | `Audio/Sounds/Hit & Impact/Hit1.wav` | CC0 1.0 | Sword/enemy/reflected hit |
| `sfx_hurt` | `assets/audio/sfx_hurt.ogg` | `Audio/Sounds/Hit & Impact/Hit3.wav` | CC0 1.0 | Player damage |
| `sfx_break` | `assets/audio/sfx_break.ogg` | `Audio/Sounds/Hit & Impact/Impact.wav` | CC0 1.0 | Breakables / cracked wall |
| `sfx_shield_block` | `assets/audio/sfx_shield_block.ogg` | `Audio/Sounds/Hit & Impact/Hit5.wav` | CC0 1.0 | Normal shield block |
| `sfx_parry` | `assets/audio/sfx_parry.ogg` | `Audio/Sounds/Hit & Impact/Hit6.wav` | CC0 1.0 | Timed parry |
| `sfx_pickup` | `assets/audio/sfx_pickup.ogg` | `Audio/Sounds/Bonus/Coin.wav` | CC0 1.0 | Heart / drop / item pickup |
| `sfx_chest` | `assets/audio/sfx_chest.ogg` | `Audio/Sounds/Bonus/Bonus2.wav` | CC0 1.0 | Chest opening |
| `sfx_door` | `assets/audio/sfx_door.ogg` | `Audio/Sounds/Menu/Accept3.wav` | CC0 1.0 | Room transition |
| `sfx_locked` | `assets/audio/sfx_locked.ogg` | `Audio/Sounds/Menu/Cancel.wav` | CC0 1.0 | Locked door / dialogs |
| `sfx_menu` | `assets/audio/sfx_menu.ogg` | `Audio/Sounds/Menu/Menu6.wav` | CC0 1.0 | Dialogue / menu confirm |
| `sfx_flare_toss` | `assets/audio/sfx_flare_toss.ogg` | `Audio/Sounds/Jump & Bounce/Bounce.wav` | CC0 1.0 | Signal Flare toss |
| `sfx_flare_bounce` | `assets/audio/sfx_flare_bounce.ogg` | `Audio/Sounds/Jump & Bounce/Bounce2.wav` | CC0 1.0 | Flare wall bounce |
| `sfx_flare_explode` | `assets/audio/sfx_flare_explode.ogg` | `Audio/Sounds/Elemental/Explosion.wav` | CC0 1.0 | Signal Flare blast |
| `sfx_brazier` | `assets/audio/sfx_brazier.ogg` | `Audio/Sounds/Elemental/Fire2.wav` | CC0 1.0 | Brazier lit (trimmed 0.75 s) |
| `sfx_heal` | `assets/audio/sfx_heal.ogg` | `Audio/Sounds/Magic & Skill/Heal.wav` | CC0 1.0 | Heal |
| `sfx_secret` | `assets/audio/sfx_secret.ogg` | `Audio/Jingles/Secret1.wav` | CC0 1.0 | Secret cache opened (trimmed 1.4 s) |
| `sfx_boss_defeat` | `assets/audio/sfx_boss_defeat.ogg` | `Audio/Sounds/Elemental/Explosion2.wav` | CC0 1.0 | Snuffer defeated |
| `sfx_victory` | `assets/audio/sfx_victory.ogg` | `Audio/Jingles/Success1.wav` | CC0 1.0 | Everflame recovered / boss victory |
| `sfx_alert` | `assets/audio/sfx_alert.ogg` | `Audio/Sounds/Alert/Alert.wav` | CC0 1.0 | Enemy/boss telegraphs |
| `sfx_splash` | `assets/audio/sfx_splash.ogg` | `Audio/Sounds/Elemental/WaterDrop.wav` | CC0 1.0 | Water/ambient punctuation |
| `sfx_gameover` | `assets/audio/sfx_gameover.ogg` | `Audio/Jingles/GameOver.wav` | CC0 1.0 | Game over (trimmed 1.4 s) |

Total shipped `assets/` footprint is about **1.9 MB** (29 OGGs ≈ 1.55 MiB, 7 ArMM PNGs
≈ 34 KB, tilemaps/scenes/font/manifest the rest). Native/Android/headless runtimes decode OGG through
the vendored `third_party/stb_vorbis.c` (public domain/MIT); browsers decode OGG through
WebAudio `decodeAudioData`.

## Tools

| Tool | Version / source | License | Use | Status |
| --- | --- | --- | --- | --- |
| Loomis engine, editor, and `assetc` asset cooker | This repository | Project license | Engine, editor, OGG→PCM cooking, runtime | In use; `assetc` cooks `.ogg` sounds through `stb_vorbis` |
| `curate_armm_assets.py` | This repository; Python 3, Pillow 13.0.0, ffmpeg (local environment) | Project script; Pillow (HPND), ffmpeg tool only | Curates ArMM1998 tiles/characters/objects, extracts hero sword overlay, builds derived shields/boss/enemies/FX/utility props in the ArMM palette, emits atlas/tile metadata/provenance manifest | **Active art curation tool** |
| `curate_ninja_assets.py` | This repository; Python 3, Pillow 13.0.0, ffmpeg 9.1 | Project script; Pillow (HPND), ffmpeg tool only | Curates the preserved Ninja Adventure art variant and the active OGG audio set (deterministic OGG encoding) | Kept for the archived variant/audio provenance |
| `render_tilemaps.py` | This repository; Python 3 + Pillow 13.0.0 | Project script; Pillow (HPND) | Renders every room tilemap + static content to `docs/tilemap-review/*.png` for seam/continuity review | In use; review renders in `docs/tilemap-review/` |
| `generate_game_project.zig` + `generate_pipeline_test.zig` | This repository | Project license | Deterministic room tilemaps/scenes, room/layout Luau data, `game.scene` shell, pipeline test room | In use |
| `tools/build_headless_smoke.sh`, `tools/build_android*.sh` | This repository | Project license | Headless smoke build and Android packagers (NDK clang compiles `stb_vorbis.c` for APK builds) | In use |
| `stb_vorbis.c` | v1.25, Sean Barrett (<https://github.com/nothings/stb>) | Public domain / MIT (header in file) | OGG Vorbis decoding in native/headless/Android runtime and `assetc` | Vendored in `third_party/stb_vorbis.c` |
| Ninja Adventure Asset Pack (audio source) | Pixel-Boy + AAA, <https://pixel-boy.itch.io/ninja-adventure-asset-pack> (`76` OGG audio files source; curated 29 OGG outputs) | CC0 1.0 | Active music/SFX (see audio table above); OGG files in `assets/audio/` | Source pack not committed |
