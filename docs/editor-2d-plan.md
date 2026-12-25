# Loomis editor: 2D tile-game workflow plan

Status: implementation complete; pending physical Android device validation. The
tileset/tilemap data model, binary formats, manifest v2 compatibility, session asset loading,
runtime preload wiring, editor camera, Camera2D node support, authoring UI, layered rendering,
undo patches, painting tools, dual-grid mask editing, touch input handling, and Play Here
validation are in place. Headless editor smoke covers the end-to-end 2D authoring/save/reopen
flow; the remaining checklist item is on-device Android interaction verification.

## Goals and non-goals

A user can open a project, create a 2D scene, import a tileset atlas, paint plain and
dual-grid tilemap layers, set up a `Camera2D`, attach a Luau script, press Play Here, and
save/reopen the project. Edits are undoable and the editor camera never alters authored
cameras.

First release includes:

- 2D workspace, free 2D editor camera, authored `Camera2D`, preview and play camera.
- Tileset assets with atlas slicing and named 16-mask auto-tile sets.
- Layered tilemap assets: plain layers and dual-grid/auto-tile layers composited with
  transparency, bottom to top.
- Brush, eraser, rectangle, flood fill, and eyedropper on the active layer.
- Touch-friendly web interaction on Android.
- Script picker and end-to-end Play Here verification.

Out of scope for this release:

- Rule-based blob/Wang autotiling beyond the 16 corner-mask set, animated tiles, random
  variants, or multi-tile stamps.
- A general asset browser, prefabs, terrain/SDF/voxel sculpting, embedded Luau editor.
- Full native Android editor UX parity beyond the shared runtime/editor host; browser and
  NativeActivity builds both exist, with browser remaining the primary Android touch-testing
  surface for now.
- Script API changes; authored tilemaps feed the existing runtime and Luau API.

## UX direction

- Shared ECS UI shell chrome, command-driven edits, no idle redraw.
- One viewport tool strip: Select, Brush, Eraser, Rectangle, Fill, Eyedropper, with shortcuts
  and visible active-tool state.
- Direct manipulation and numeric fields edit the same authored data.
- Layer list with active layer, visibility, lock, order, and Solo.
- Auto-tile layers expose materials/auto-tile sets in the palette rather than raw tiles.
- Touch: one finger paints with the active tool, two fingers pan/pinch-zoom, palette and
  tools are reachable without hover or right-click.

## Dual-grid and transparency model

A dual-grid sample cell lives on the sample lattice; each rendered output cell uses the four
surrounding samples. Bits are `1=top-left`, `2=top-right`, `4=bottom-left`, `8=bottom-right`.
Out-of-bounds samples are empty.

An **auto-tile set** is a named 16-entry `mask -> tile` mapping owned by a tileset. Slots may
be unassigned, and mask 0 defaults to transparent for overlay sets but may map to a tile for
base sets. Atlas RGBA is preserved and authored auto-tile rendering is untinted.

Transparent overlay sets avoid pairwise transition atlases: rock's 16-tile transparent set
draws over sand or grass, which show through. Layers composite bottom-to-top with alpha;
only source cells/samples are saved. Derived corner tiles are never stored. Undo records
sparse sample patches (one brush stroke, rectangle, or fill per history entry).

## Data model

- `Tileset` asset: atlas texture reference, tile size, margin, spacing, derived columns/rows,
  and named auto-tile sets (`name`, 16 tile slots).
- `Tilemap` asset: dimensions (sample dimensions for auto-tile layers), tile size, and ordered
  layers. A plain layer owns tile IDs; an auto-tile layer owns occupancy samples and an
  auto-tile set reference.
- A scene `Tilemap` node references one tilemap asset and carries transform, visibility, and
  camera layer mask. Layers are edited in the tilemap panel, not as separate scene nodes.
- Project manifest gets `tileset` and `tilemap` entries with a bumped project version while
  continuing to read version 1 projects. Scene format bumps with backward reading if the
  tilemap node reference needs new fields.
- Files are deterministic, length-delimited/binary where appropriate, with round-trip tests.

## Rendering

- Extend `render/scene_renderer.TilemapRenderer` / authored tilemap resource path to draw
  layers in order, resolving auto-tile masks through the layer's mapping and blending RGBA.
- Keep the existing plain tilemap and built-in dual-grid demo compatible.
- Do not tint authored tiles. Paint changes mark only the affected output cells/map dirty;
  preview and play use independent data so play-mode changes never leak back.

## Milestones

### 1. 2D workspace and `Camera2D`

- Separate free 2D editor camera (center/zoom) from authored `Camera2D`; pan, zoom, fit, reset.
- Explicit Add Camera 2D and Add Camera 3D. Authored startup/active camera drives preview/play,
  not a first-camera fallback.
- Camera inspector: center, half height, layer mask, background, startup/preview/play actions.
- New 2D Scene action creates a Camera2D and tilemap node.
- Shared screen/world/tile math with tests.

### 2. Tileset, auto-tile, layered tilemap data and persistence

- Formats, loaders/encoders, project manifest/session integration, browser folder/OPFS/ZIP.
- Tilemap assets and auto-tile sets in the editor runtime; preview/play copies.
- Sparse patch undo/redo interleaved with scene node history; dirty tracking for tile assets.
- Renderer integration including alpha layer compositing and deterministic order.
- Existing project/demo compatibility and round-trip tests.

### 3. Tilemap authoring UX

- 3a plain layers: tileset import/slicing, tileset palette, layers panel, Select/Brush/Eraser/
  Rectangle/Flood Fill/Eyedropper, ghost/grid overlay, stroke undo, mouse and touch input.
- 3b dual-grid: auto-tile set 4x4 mask-mapping editor, material palette, sample-lattice grid,
  composited ghost preview, erase reveals lower layers, Solo toggle.

### 4. Close the 2D play loop

- Script picker with New Script/Open in IDE; Play Here uses active Camera2D and authored maps;
  validation for malformed/missing assets; clear tool/layer/tile and save status.
- Shared property-field handling for new camera/tileset/tilemap panels where practical.

## Verification

- Unit tests: tileset slicing, all 16 masks, edges/out-of-bounds, custom mapping/unassigned
  slots, layer compositing order and transparency, sample-to-output neighbor updates,
  rectangle/fill bounds, sparse patch undo/redo, deterministic save/reload.
- Headless editor smoke (shared runtime): create 2D scene, paint plain and auto-tile layers,
  undo/redo, visual palette/mask/material previews, composited ghosts, touch pan/pinch,
  save/reopen, and Play Here; rock over sand and grass transparency.
- Web-on-Android touch check for paint, pinch/pan, palette, file import, and persistence.
- Existing tests stay green; idle redraw remains zero.

## Delivery order

1. Formats and engine/editor tilemap data + renderer with a small vertical slice.
2. 2D workspace and Camera2D.
3. Plain painting tools, then dual-grid auto-tile UI.
4. Play loop, mobile-browser checks, docs/plan status update.

## Progress log

- [x] Plan written (`docs/editor-2d-plan.md`)
- [x] Slice 1: 2D workspace and Camera2D
- [x] Slice 2: tileset, auto-tile, layered tilemap data and renderer
- [x] Slice 3a core: plain and dual-grid painting tools, interpolated strokes, rectangle,
  flood fill, eyedropper, sparse stroke undo, layer controls, tileset creation/slicing, and
  auto-tile slot editing are wired to authored tilemap data.
- [x] Slice 3a viewport aids: active-map grid and brush/eraser hover ghost are drawn in the 2D viewport
- [x] Slice 3a touch gesture: one finger paints; two fingers pan/zoom the 2D editor camera when the gesture starts in the viewport
- [x] Slice 3a finish: visual atlas palette with checkerboard-backed tile thumbnails
- [ ] Slice 3a finish: Android device interaction check (headless touch pan/pinch coverage added)
- [x] Slice 3b mask selection: mobile-friendly 4x4 corner-mask picker selects a mask for numeric tile assignment
- [x] Slice 3b sample aids: active auto-tile layer shows the sample lattice and a hovered sample marker
- [x] Slice 3b finish: visual tile/material mapping palette with assigned tile previews per mask and auto-set material thumbnails, plus composited material ghost previews (lower visible layers under the resolved paint/erase tile)
- [x] Slice 4 core: New 2D Scene, New Script, and authored tilemap validation before Play Here
- [x] Slice 4 finish: end-to-end save/reopen and Play Here verification in the headless smoke test (temp project copy, disk save, reopen, restored layers/paint/auto mappings, Play Here fork)

Mobile web input is canvas-based because the shared UI shell is rendered into the canvas rather than DOM
elements. The editor canvas disables browser touch gestures, captures active pointers, closes
drags on pointer cancellation, and sizes to the dynamic viewport. Android device verification
is still required.

Android build follow-up: the Android entry point now loads manifest tileset/tilemap assets and
passes them through the shared runtime initializer. This keeps the native Android build aligned
with the web and desktop project-loading paths.

Phase 8 companion slice (2026-12-25): `apps/slime-slasher/` exercises the 2D workflow end to
end as an authored tilemap + sprites game. It added stable `render.Sprite.texture_asset` IDs
resolved by the editor/standalone hosts, texture picker/placement support for sprite nodes,
sprite texture validation, scenario `press`/`release` directives for authored touch buttons,
and a shared web host path for scene + tileset + tilemap payloads. Future sprite-sheet/pixel
authoring ideas are recorded in [`sprite-authoring-plan.md`](sprite-authoring-plan.md).
