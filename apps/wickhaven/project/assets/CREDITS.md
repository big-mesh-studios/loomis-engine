# Wickhaven's Last Light — asset provenance ledger

Status: **Living Slice curation ledger (CC0 Ninja Adventure pass)**. Every texture, tileset,
sprite sheet, font, music track, and sound effect shipped by the slice is recorded below.
All art and audio are now curated from the CC0 **Ninja Adventure Asset Pack** (plus a small
number of derived utility props built from its palette) and the shared Loomis bitmap/Lato
fonts. No third-party or ripped assets with redistribution restrictions are used. The full
114 MB source pack is **not** committed; only the compact curated subset below is shipped.

Project: `apps/wickhaven/` · Spec: [`docs/action-adventure-slice-spec.md`](../../../../docs/action-adventure-slice-spec.md) ·
Living Slice plan: [`docs/action-adventure-living-slice-plan.md`](../../../../docs/action-adventure-living-slice-plan.md)

## Primary art/audio source

- **Pack:** Ninja Adventure - Asset Pack
- **Authors:** Pixel-Boy + AAA
- **License:** CC0 1.0 Universal (public domain dedication; zipped pack ships `LICENSE.txt`
  with the CC0 1.0 text and `README.md` crediting Pixel-Boy + AAA)
- **Source URL:** <https://pixel-boy.itch.io/ninja-adventure-asset-pack> (downloaded upload
  `21032953`, pack title `Ninja Adventure - Asset Pack.zip`; the minimal GitHub mirror
  `pixel-boy/NinjaAdventure` was only used to confirm the project/CC0 provenance)
- **Curation script:** `apps/wickhaven/tools/curate_ninja_assets.py` (reads the unpacked full
  pack, packs compact project atlases, transcodes OGG audio, writes
  `scripts/content/atlas.luau`, `tools/generated_tiles.zig`, and
  `assets/curation_manifest.json`)
- **Exact file provenance:** every source file used is listed with its SHA-256 and every
  output's size/SHA-256 in [`curation_manifest.json`](curation_manifest.json). The manifest
  is the authoritative hashes record; the tables below summarize the curated subset.

## Rules

- Every texture, tileset, sprite sheet, font, music track, sound effect, and tool must have a
  row here with source/author and license.
- Edits/recrops/rescales and audio transcodes are recorded in the Notes column.
- Final check before release: confirm no Nintendo/Zelda names, characters, artwork, maps,
  music, sounds, fonts, or logos are present. The slice's story, names, map layouts,
  dialogue, and mechanics are original work made for Loomis.

## Textures, tilesets, sprites, and fonts

| Asset ID | File | Kind / size | Source (Ninja Adventure pack unless noted) | License | Notes / edits |
| --- | --- | --- | --- | --- | --- |
| `tiles_village` | `assets/tiles_village.png` | 16×16 tile atlas, 16×8 (256×128) | `Backgrounds/Tilesets/TilesetFloor.png` (seamless grass, dark grass, dirt, sand rows), `TilesetWater.png` (3×3 pool 9-slice), `TilesetTemple.png` (seamless warm stone plaza), `TilesetFloorDetail.png` (detail overlays), `TilesetNature.png` (canopy overhang) | CC0 1.0 | Seamless base tiles selected and repacked into a uniform 16×16 atlas; no recolor (duplicate atlas slots alias the same seamless tile so hash variants stay continuous) |
| `tiles_dungeon` | `assets/tiles_dungeon.png` | 16×16 tile atlas, 16×8 (256×128) | `Backgrounds/Tilesets/TilesetTemple.png` (floors, brick walls, pillars, arch, vent grate), `TilesetWater.png` (9-slice), `TilesetFloorDetail.png` (moss/pebble overlays), `TilesetFloor.png` | CC0 1.0 | Seamless base tiles selected and repacked; Temple swirl-stone floor `(0,9)` is **recolored** to a cool slate palette for the Sunken Lantern base floor (warm original kept for paths/plazas) to remove prefab-panel seams |
| `hero_base` | `assets/hero_base.png` | Composed-hero base sheet, 32×32 frames, 8×4 (256×128) | `Actor/CharacterAnimated/NinjaBlue/Separate/Walk.png` + `Attack.png` | CC0 1.0 | 4 directions × 4 walk + 4 attack frames repacked as rows = down/up/left/right, columns 0–3 walk / 4–7 attack |
| `hero_sword` | `assets/hero_sword.png` | Sword overlay sheet, 32×32 frames, 4×4 (128×128) | `Items/WeaponCharacter/Sword/Sprite.png` (held blade) | CC0 1.0 | Sword blade rotated/positioned per facing and swing frame by the curation script (derived edit; swing arcs also use pack FX) |
| `hero_shield` | `assets/hero_shield.png` | Shield overlay sheet, 32×32 frames, 2×1 (64×32) | `Items/Equipment/Weapon/Shield.png` (icon content cropped) | CC0 1.0 | Rest + raised block poses; raised pose edited (+2 px) so the guard reads clearly |
| `boss` | `assets/boss.png` | Boss sheet, 82×82 frames, 4×2 (328×164) | `Actor/Boss/TenguRed/Idle.png` (frames 0–3) + `Attack.png` (frames 1, 4, 6, 8) | CC0 1.0 | Row 0 = idle/hover, row 1 = wind-up/swoop/landed poses |
| `objects` | `assets/objects.png` | Named-rect sprite atlas, 448×172 (UV table in `scripts/content/atlas.luau`) | Characters: `Actor/Character/{Villager,OldMan,Woman,Village6}/SpriteSheet.png`; enemies: `Actor/Monster/Lizard/Lizard.png`, `Actor/Monster/BlueBat/SpriteSheet.png`; items: `Items/Treasure/LittleTreasureChest.png`, `GoldKey.png`, `Potion/Heart.png`, `LifePot.png`, `Projectile/Bomb.png`, `Object/{Pot,CrateEmpty}.png`, `Resource/{Bush,Rock}.png`; props: `TilesetNature.png` (trees/stumps/rocks), `TilesetHouse.png` (houses), `TilesetTemple.png` (gate arch + pillar + open-floor passage patch), `TilesetDungeon.png` (pots/boxes/urns/crystals/brazier), FX: `FX/Attack/{SlashCurved,CircularSlash}/SpriteSheet.png`, `FX/Elemental/Explosion/SpriteSheet.png`, `Flame/SpriteSheet.png`, `FX/Projectile/Fireball.png`, `FX/Particle/{Spark,Vase}.png` | CC0 1.0 | Repacked into one named-rect atlas for the pooled prop/entity renderer; row crops/sizes recorded in `curation_manifest.json` |
| `sign`, `save_lamp`, `brazier_lit` | inside `assets/objects.png` | 16×20 / 16×30 / 16×16 utility props | Drawn by `tools/curate_ninja_assets.py` using the pack's palette/wood/stone colors | CC0 1.0 (derived from pack palette) | Original derived props created for Wickhaven so the pack subset covers signposts, save lamps, and brazier bowls; no external art |
| `crack_wall` | inside `assets/objects.png` | 16×16 cracked brick overlay | `Backgrounds/Tilesets/TilesetTemple.png` brick tile + script-drawn fracture lines | CC0 1.0 | Derived edit so cracked walls read at a glance on the larger dungeon maps |
| `font` | `assets/font.pgm` | Bitmap font, 128×64 PGM | Shared Loomis sample bitmap font (`apps/slime-slasher/project/assets/font.pgm`, original to this repository) | Loomis project asset (original sample font) | Project manifest bitmap font; kept unchanged |
| `ui_ttf` | `/LatoLatin-Regular.ttf` (hosts) | TrueType host UI font | Łukasz Dziedzic / Lato (copied into standalone hosts from `apps/editor/assets/`) | SIL Open Font License 1.1 — full text in `apps/editor/assets/LICENSE.txt` | Used by the shared runtime UI text renderer; credited and licensed |
| `app_icon` | `platform/android/res-wickhaven/mipmap-*/ic_launcher.png` | Android launcher icon, 48–192 px | Loomis project (original placeholder) | Project-original placeholder (to be replaced) | Lighthouse/flame motif for the standalone Android package; unchanged in this pass |
| `tiles_village.tileset`, `tiles_dungeon.tileset` | `assets/*.tileset` | Loomis tileset metadata (256×128, 16×16 tiles, 16×8 grid) | Generated by `tools/generate_game_project.zig` | Project data | Slicing metadata for the curated atlases; `pipeline.tileset`/`pipeline.tilemap` remain the Phase 0 pixel-pipeline test room |

Removed temporary placeholders from the previous pass: `assets/hero.png`, the old
`tiles_village.png`/`objects.png` placeholders, all placeholder `assets/audio/*.wav` files,
and the old `tools/generate_spike_assets.py` / `tools/generate_audio.py` generators.

## Audio

All shipped sound is **OGG Vorbis** (`.ogg`). Music loops were transcoded from the pack's
OGG music to compact mono 32 kHz Vorbis (`-q:a 1`, metadata stripped); SFX were transcoded
from the pack's WAVs to mono 32 kHz Vorbis (`-q:a 1`). `sfx_brazier` is trimmed to 0.75 s;
`sfx_secret` and `sfx_gameover` are trimmed to 1.4 s. Exact source paths, byte sizes, and
SHA-256 hashes are in `curation_manifest.json`.

| Manifest sound | File | Source in Ninja Adventure pack | License | Notes / use |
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

Total shipped `assets/` footprint is about **2.0 MB** (29 OGGs ≈ 1.7 MB, PNGs ≈ 60 KB,
tilemaps/scenes/font/manifest the rest). Native/Android/headless runtimes decode OGG through
the vendored `third_party/stb_vorbis.c` (public domain/MIT); browsers decode OGG through
WebAudio `decodeAudioData`.

## Tools

| Tool | Version / source | License | Use | Status |
| --- | --- | --- | --- | --- |
| Loomis engine, editor, and `assetc` asset cooker | This repository | Project license | Engine, editor, OGG→PCM cooking, runtime | In use; `assetc` cooks `.ogg` sounds through `stb_vorbis` |
| `curate_ninja_assets.py` | This repository; Python 3, Pillow 13.0.0, ffmpeg 9.1 (local environment) | Project script; Pillow (HPND), ffmpeg (LGPL/GPL tool only) | Curates the CC0 Ninja Adventure subset: packs PNG atlases, recolors the seamless slate dungeon floor, rotates/derives sword/shield/utility props, transcodes music/SFX to compact OGG, emits atlas/tile metadata and provenance manifest | Used for the Living Slice asset import; source pack not committed |
| `render_tilemaps.py` | This repository; Python 3 + Pillow 13.0.0 | Project script; Pillow (HPND) | Renders every room tilemap + static content to `docs/tilemap-review/*.png` for seam/continuity review | In use; review renders in `docs/tilemap-review/` |
| `generate_game_project.zig` + `generate_pipeline_test.zig` | This repository | Project license | Deterministic room tilemaps/scenes, room/layout Luau data, `game.scene` shell, pipeline test room | In use |
| `tools/build_headless_smoke.sh`, `tools/build_android*.sh` | This repository | Project license | Headless smoke build and Android packagers (NDK clang compiles `stb_vorbis.c` for APK builds) | In use |
| `stb_vorbis.c` | v1.25, Sean Barrett (<https://github.com/nothings/stb>) | Public domain / MIT (header in file) | OGG Vorbis decoding in native/headless/Android runtime and `assetc` | Vendored in `third_party/stb_vorbis.c` |
