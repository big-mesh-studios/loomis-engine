# Blue Circuit slice asset credits

## Player sprite pack

- **NES player sprite Megaman style - Spritesheet + items** by **Claudia Siras on Itch.io**
  (<https://claudiasiras.itch.io/nes-player-sprite-megaman-style-spritesheet-items>).
- License/source note: free to use in free and paid projects with credit to
  **Claudia Siras on Itch.io**; do not resell or claim the art as your own.
- Source download: `megaman_v4.zip` (raw archive not committed).
- Curated changes: `player.png` composites the pack's animation GIFs into a 5x4 25px cell
  sheet and tints the grayscale body blue while preserving the yellow face; `items.png` is a
  copy of `spritesheet_items.png`. Authored flipbook clips are in `../animations/`.

## Tileset

- **Platformer Megaman Tileset 16x16 Pixelart - Green** by **Claudia Siras on Itch.io**
  (<https://claudiasiras.itch.io/platformer-megaman-tileset-16x16-pixelart-green>).
- License/source note: free to use in free and paid projects with credit to
  **Claudia Siras on Itch.io**; do not resell or claim the art as your own.
- Source download: `tileset_verde.png` (raw download not committed); `tiles.png` is a copy.
- Per-tile collision flags in `../level1.tileset` were authored for the level (solid tech
  blocks 21-27, one-way platform tile 16, hazard spike tile 28).

## Project-original art

- `objects.png`: enemy walk frames, goal beacon, checkpoint beacon, and buster pellet drawn
  for this slice in a matching NES-style palette using code in `../../tools/curate_assets.py`.
- `font.pgm`: copied from the repository's existing Loomis demo asset set.

## Audio

All audio is CC0 1.0 (public domain dedication). Raw downloads are not committed. Sound
effects are copied unchanged under `audio/`; the two music tracks were re-encoded with
ffmpeg (`libvorbis`, mono) to keep first-play native decode within the runtime's script
budget and to keep the slice small. Both keep their original duration.

### Music

- `audio/music_stage1.ogg` — **Mega Bot Bay** by **ansimuz** (optional credit), from
  **MegaBot Areas Pack 1** (<https://opengameart.org/content/megabot-areas-pack-1>),
  CC0 1.0. The pack is an NES-era Mega Man-style area set with three music tracks. Source:
  `Mega Bot Areas Pack 1 Files/Music/Mega Bot Bay Music/Mega Bot Bay.wav`; re-encoded to
  32 kHz mono Vorbis q2 (~61 kbps, 496 KB, 65.1 s) for the stage loop.
- `audio/music_stage_clear.ogg` — **Glorious victory fanfare NES** by **congusbongus**
  (<https://opengameart.org/content/glorious-victory-fanfare-nes>), CC0 1.0. Source file:
  `victory2_0.ogg`; re-encoded from 192 kbps to 44.1 kHz mono Vorbis q4 (~84 kbps,
  116 KB, 11.0 s). NES/Famicom-style stage-clear fanfare.

### Sound effects

- `audio/sfx_*.ogg` — selected OGG files from **SFX: The Ultimate 2017 8 bit Mini pack** by
  **phoenix1291 / SwissArcadeGameEntertainment**
  (<https://opengameart.org/content/sfx-the-ultimate-2017-8-bit-mini-pack>), CC0 1.0.

| Curated file | Source file in pack |
|---|---|
| `sfx_jump.ogg` | `Jump/Ogg/Jump__001.ogg` |
| `sfx_shoot.ogg` | `Pew/Ogg/Pew__001.ogg` |
| `sfx_enemy_hit.ogg` | `Punch1/Ogg/Punch1__001.ogg` |
| `sfx_enemy_down.ogg` | `Explosion1/Ogg/Explosion1__002.ogg` |
| `sfx_pickup.ogg` | `Pickup/Ogg/Pickup__002.ogg` |
| `sfx_player_hurt.ogg` | `Ouch/Ogg/Ouch__001.ogg` |
| `sfx_checkpoint.ogg` | `Powerup/Ogg/Powerup__001.ogg` |
