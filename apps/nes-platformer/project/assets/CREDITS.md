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

No audio is included in this first pass.
