# Loomis editor: sprite and pixel-art authoring exploration

Status: **future idea / not scheduled.** This note records opportunities surfaced while
building the Phase 8 2D example (`apps/slime-slasher`). Nothing here is a delivery commitment;
a small external-tool/import workflow already works today.

## What works today

- Project textures are cooked from PNG/PPM/PGM source files into the asset pack.
- Authored `render.Sprite` nodes can be placed in a 2D scene with size, UV rect, color, layer
  mask, and a stable `texture_asset` ID. The editor resolves that ID through the shared UI
  texture registry at preview/play render time, so scenes and scripts never store GL handles.
- The Assets panel can assign/place a texture onto a sprite node, and the inspector exposes
  the texture asset picker for `render.Sprite.texture_asset`.
- Tilemaps use authored tileset atlases with plain layers and optional dual-grid auto-tile
  sets; sprite and tilemap entities share the same 2D camera/layer pipeline.
- `apps/slime-slasher` assembles its sprite/tile atlases offline from CC0 packs; see that
  project's `assets/CREDITS.md`.

## Candidate future slices (rough order of value)

1. **Sprite-sheet / atlas slicing and named frames.** A lightweight texture inspector that
   records grid or manual frame rectangles in a project asset, with named animation clips
   (idle/walk/attack/hurt) and a simple frame picker for `render.Sprite.uv`. The gameplay
   script should be able to read/advance named frames through generated typings rather than
   hard-coding UV numbers. This naturally complements the existing keyframe `.lanim` system
   and the tile atlas slicing already used for tilesets.
2. **External pixel editor bridge first.** Treat Aseprite/LibreSprite/Piskel files or
   exported PNG sheets as the authoring source of record, with deterministic import and hot
   reload in play mode. This keeps the engine small and lets pixel artists keep their tools;
   it matches the existing "scripts open in external IDE" stance.
3. **Minimal in-editor pixel/atlas editing (optional, later).** Only if the import bridge is
   not enough: a command-driven pixel grid editor over a derived RGBA working copy, palette
   swatches, pencil/fill/line/rectangle/eyedropper, frame and layer selection, undo/redo as
   sparse pixel patches, save-to-source and deterministic PNG encoding. It should reuse the
   shared ECS UI/input/layout path and touch-friendly mobile interaction, not introduce a DOM
   widget toolkit.
4. **Sprite animation preview and placement.** Timeline scrub/preview in the viewport,
   per-node frame offset/play-once/loop settings, and collision-following bounds so gameplay
   scripts can keep using authored entities without manual UV bookkeeping.
5. **Generator-input integration.** Anchor sprite/tile edits to existing parametric asset
   paths so regenerating a tileset or prefab does not silently discard user edits, following
   the same override/sparse-edit rules as terrain/voxel/SDF edits.

## Open questions before starting

- What is the authored source of truth: original Aseprite/LibreSprite file, a Loomis sheet
  sidecar + PNG, or an in-project pixel document? How does this interact with the project
  pack cooker and incremental cache?
- Do sprites share one atlas per character/object or per scene? How do named frames and
  animations map to `render.Sprite.uv`, and should the renderer batch by atlas automatically?
- How should undo/redo, hot reload, dirty tracking, and crash recovery work for pixel edits
  without rewriting whole source files on every stroke?
- Which operations are safe on mobile touch (pixel-perfect painting at DPR, pinch zoom/pan,
  palette and layer drawers) and what preview/testing coverage is practical in headless CI?
- Should generated typings expose frame names/clips as constants, or keep gameplay scripts on
  generic ECS fields until an animation component exists?

## Guardrails

- Do not block Phase 8 sample-game delivery or the existing tile/asset import workflow on a
  pixel editor.
- Keep authored data deterministic and versioned (register any new file format in
  `src/versioning.zig` and `tests/fixtures/formats/`).
- Reuse the shared ECS UI, layout, input, and RHI paths; no third-party DOM/UI toolkit and no
  new required runtime dependency for shipped games.
- Prefer a thin importer/bridge to external pixel tools before building a full editor.
