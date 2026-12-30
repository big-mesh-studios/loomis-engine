# Wickhaven replacement art shortlist — SNES/LttP-style feel (non-Ninja)

Date: 2026-12-30
Status: **decided and implemented** — the recommended **ArMM1998** kit was chosen and
imported by `apps/wickhaven/tools/curate_armm_assets.py`; the previous Ninja Adventure art
subset and its curation script were removed once the ArMM1998 look was approved, while the
CC0 Ninja Adventure OGG audio stays active and is curated by
`apps/wickhaven/tools/curate_audio.py`. See "Outcome" below and
`apps/wickhaven/project/assets/CREDITS.md`.

Goal: move away from Ninja Adventure's pastel/chibi look toward the richer 16-bit SNES
action-adventure feel of *A Link to the Past* (lush round trees, textured grass, sandstone
paths, blue water with light rims, wooden/stone architecture, readable 16×16 tiles and a
16×32-ish hero with a directional sword swing), using **royalty-free/CC0 original art** and
keeping the original-IP guardrails (no Nintendo/Zelda names, ripped assets, or copied trade
dress).

Comparison board: [`asset-shortlist/candidates.jpg`](asset-shortlist/candidates.jpg)
(reference previews: [`armm1998-map.jpg`](asset-shortlist/armm1998-map.jpg),
[`armm1998-character.jpg`](asset-shortlist/armm1998-character.jpg),
[`adventure-awaits.jpg`](asset-shortlist/adventure-awaits.jpg)).

## Shortlist

| Candidate | License / source | What you get | LttP feel | Sprite sheet? | Notes / gaps |
| --- | --- | --- | --- | --- | --- |
| **ArMM1998 — "Zelda-like tilesets and sprites"** (OpenGameArt) | **CC0 1.0**, <https://opengameart.org/content/zelda-like-tilesets-and-sprites> (`gfx_3.zip`, 175 KB) | 16×16 overworld tileset (640×576: grass, dirt, cliffs, ponds, wooden houses, stone castle, bridges, trees/bushes), cave tileset (640×400), indoor tileset (640×400), character sheet (272×256, 16×32 frames: 4-dir walk + sword attack), NPC template, objects/UI/effects | **Closest match.** Its own preview looks like a SNES LttP clone: saturated green grass, pale winding dirt paths, round trees, cliff ledges, blue water. | **Yes** — hero with directional walk/sword; recolorable NPC template | Missing regular enemies/boss sheets; cave sheet is sparse (top-left ~320×200 populated); natural filler is drawing two original enemies/boss in its palette or adding tiny CC0 enemy sheets (bat/slime). Art is a prefab sheet like Ninja, so curation still needs seamless-tile picks. |
| **Adventure Awaits Asset Pack 1.0** — Ishtar Pixels (OpenGameArt / itch) | **CC0 1.0**, <https://opengameart.org/content/adventure-awaits-asset-pack-10> (`adventure_awaits_asset_pack_1.0.zip`, 209 KB) | 304×318 tile sheet: 2 round trees, 3 houses (blue/brown/red roofs), fence, crate, lush grass/dirt/cliff/watershore tiles, dungeon walls, small preview map | **Very high for overworld** — painterly SNES foliage/palette, arguably the nicest LttP-style grass/trees in the list | **No** — tiles/props only (no characters/enemies/items) | Best used as an overworld tileset/polish pass paired with ArMM1998 sprites, or as the village/field tile source while ArMM handles hero/cave/dungeon. Small sheet, limited dungeon variety. |
| **8-bit Adventure Pack** — Chequered Ink (itch.io) | **CC0 / public domain**, <https://ci.itch.io/8-bit-adventure-pack> (2.3 MB zip) | 333 overworld + 323 indoor tiles (12 animated), hero Papantzin with 107 poses, 35 enemies, 35 NPCs, 5 bosses, 17 items, effects, switches/blocks/teleporters, 9-slice UI | **Medium** — complete top-down adventure kit, but limited/high-contrast 8-bit palette feels like *Link's Awakening* / Oracle (GBC) rather than SNES LttP | **Yes — complete:** hero, enemies, NPCs, bosses | Best "everything in one CC0 pack" non-Ninja fallback; palette/outline is punchier and more 8-bit than LttP; Aztec-themed hero/items need curation/renaming. |
| **Puny World + Puny Dungeon + Puny Characters + Orcs** — merchant-shade (OpenGameArt / itch) | **CC0 1.0**, `16x16-puny-world-tileset`, `16x16-puny-dungeon-tileset`, `puny-characters` on OpenGameArt | Clean seamless 16×16 overworld + dungeon tilesets; 16×16/32×32 character sheets with 8-directional idle/walk/sword attack/hurt/death; orcs, slimes, soldiers, mages, archers | **Low/medium** — tidy old-school RPG, but flatter/muted tiles and small dark sprites feel less lush than LttP | **Yes** — many animated characters + orcs/slimes | Cohesive, tiny, very continuous tileset (good for avoiding seam bugs), but less SNES atmosphere. |
| **Tiny RPG — Forest** — Mounir Tohami (OpenGameArt) | **CC0 1.0**, <https://opengameart.org/content/tiny-rpg-forest> (5.6 MB zip) | 16×16 forest tileset, 32×32 hero with 4-dir walk/attack, 2 enemy types (treant/mole), objects, coins/gems, waterfall; bonus demo + music by Pascal Belisle (credit required for music) | **Medium** — polished and cohesive, but autumn red/purple palette and chunky 32×32 hero; forest-only, no town/dungeon | **Yes** — hero + two enemies | Green cap/tunic hero drifts closest to a Link-like silhouette — would need recolor/restyle to stay clear of trade dress; not enough biome variety. |
| **ARPG 16-bit TopDown Asset** — DYAR (itch.io) | Paid (sale ~$5+, commercial use; check itch page terms), <https://bou33ou.itch.io/arpg-topdown> | 16×16 SNES-style environment tiles, hero, enemies, items | Advertised 16-bit SNES style (not downloaded/evaluated) | Yes | Paid and not yet inspected; keep as fallback only if free CC0 options feel off. |

Not shortlisted:
- **CanariPack 8BIT TopDown** — license forbids redistributing the files (no redistribution),
  so it fails the project's guardrail.
- **Tiny RPG Fantasy / other ansimuz packs** — mostly side-view/JRPG battle art or larger
  paid sets; not the same top-down 16×16 LttP feel.
- **Idylwild's SNES Tileset** — CC0 but paid ($3.99) and tiles only; not evaluated live.

## Recommendation

1. **Primary tileset + hero sprite sheet: ArMM1998's 16×16 adventure kit (CC0).**
   It is the only free/CC0 candidate that combines a genuine SNES LttP-style overworld,
   cave and indoor tileset with a 4-direction 16×32 sword hero and a recolorable NPC template,
   and it is tiny (~175 KB). Its official preview already reads as the target feel.
2. **Optional overworld polish: Adventure Awaits 1.0 (CC0)** for lush grass/cliffs/trees/houses
   if ArMM's overworld feels too flat; both are CC0 and 16×16, so we can test a blended
   mockup before committing.
3. **Enemy/boss sprite gap:** keep the slice's two enemy archetypes + boss but source or draw
   them in ArMM's palette — e.g. pair with small CC0 bats/slimes or draw original Crawler /
   Wisp / Snuffer sprites using the ArMM palette. (Avoid adding another full style; two small
   enemies + one boss is within the content cap.)
4. **If you want one complete CC0 replacement pack instead:** **Chequered Ink 8-bit Adventure
   Pack** has hero + enemies + NPCs + bosses + tiles, at the cost of a GBC/8-bit rather than
   SNES palette.

## Outcome (implemented)

- **Chosen:** ArMM1998 — "Zelda-like tilesets and sprites" (CC0 1.0). Imported with
  `apps/wickhaven/tools/curate_armm_assets.py`, producing the project art interfaces
  (`tiles_village.png`, `tiles_dungeon.png`, `hero_base.png`, `hero_sword.png`,
  `hero_shield.png`, `boss.png`, `objects.png`, `atlas.luau`, `generated_tiles.zig`,
  `curation_manifest.json`).
- **Gap filled with original art:** The Crawler, Wisp, two-phase Snuffer boss, shield, NPC
  recolors, trees/trunks, utility props, and slash/spin/blast/puff FX are project-original
  pixel art drawn in the ArMM palette by the curation script; no extra third-party pack was
  needed.
- **Audio:** Kept the existing compact CC0 Ninja Adventure OGG set (29 files), now curated
  independently by `tools/curate_audio.py`; the art swap did not touch audio.
- **Prior art removed:** after approval of the ArMM1998 look, the Ninja art subset, its
  atlas/clips/metadata, and the old Ninja art curation script were deleted from the working
  tree; only the CC0 Ninja Adventure OGG audio remains active.
- **Verified:** 12 room review renders regenerated in `docs/tilemap-review/` and checked for
  seams; 17/17 headless scenarios pass from project directory and cooked pack; `zig build
  test`, headless player smoke, browser host smoke, and `wickhaven-web` rebuild pass.
- **Not adopted:** Adventure Awaits overworld polish (optional; ArMM current look accepted
  for this pass), Chequered Ink 8-bit fallback, Puny/Tiny RPG alternatives.

## Integration plan once a candidate is approved (completed for ArMM1998)

- Completed: `curate_armm_assets.py` produces the project interfaces
  `tiles_village.png`/`tiles_dungeon.png` (16×16, seamless base tiles), `hero_base.png` /
  `hero_sword.png` / `hero_shield.png`, `boss.png`, `objects.png` + `atlas.luau`,
  `generated_tiles.zig`; `curate_audio.py` handles the retained OGG audio. The old Ninja art
  subset was removed after approval.
- Map layouts/widths/camera/combat/gameplay remain unchanged; only tile atlas selection,
  prop sprite mapping, hero frame layout/clip tables (`content/animations.luau`) and
  atlas object names need remapping.
- The engine/renderer already supports **negative X scale** on `Transform2D.scale` for
  mirroring sprites (used for left-facing sword/slash overlays), so side-view attack animations
  need only one drawn direction and can be mirrored for the other.

## Focused feel test before switching

Completed: the ArMM1998 import regenerated all 12 room renders in `docs/tilemap-review/`
(previous Ninja renders remain in git history at `b6c7abb`), and seams were reviewed before
the swap was accepted.
