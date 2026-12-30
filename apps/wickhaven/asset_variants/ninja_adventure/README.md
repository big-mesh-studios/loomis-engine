# Ninja Adventure art variant (kept on the side)

This folder preserves the curated CC0 Ninja Adventure art set that was replaced in the
Living Slice's ArMM1998 pass. It is **not** loaded by `project/loomis.project`.

Contents:
- `tiles_village.png`, `tiles_dungeon.png`, `hero_base.png`, `hero_sword.png`,
  `hero_shield.png`, `boss.png`, `objects.png`
- `atlas.luau` -> copy to `project/scripts/content/atlas.luau` to restore object UVs
- `animations.luau` -> copy to `project/scripts/content/animations.luau` to restore clip layout/offsets
- `generated_tiles.zig` -> copy to `tools/generated_tiles.zig` before regenerating maps
- `curation_manifest.json` -> Ninja art + OGG audio provenance manifest snapshot

The curated subset was produced by `tools/curate_ninja_assets.py` from the full CC0
Ninja Adventure Asset Pack. Audio (OGG music/SFX) is unchanged by the art swap and remains
active in `project/assets/audio/`.
