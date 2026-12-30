# Action-adventure pixel-art pipeline spike

Date: 2026-12-30
Status: **spike run — findings recorded and fixes implemented (FL-001/FL-002); pending real-device visual confirmation**

This spike covers the Phase 0 checklist item in
[`action-adventure-demo-plan.md`](action-adventure-demo-plan.md): settle logical resolution,
tile/sprite sizes, foot anchors, palette, and sprite-sheet/atlas import, and check crisp
integer scaling in the editor and standalone hosts. It uses the locked slice spec
[`action-adventure-slice-spec.md`](action-adventure-slice-spec.md) and the Wickhaven project
under [`apps/wickhaven/project/`](../apps/wickhaven/project/).

## Spike artifacts

- **Test room:** `apps/wickhaven/project/scenes/pipeline_test.scene` — one 20×12 room with a
  `Camera2D` (center `10, 6`, `half_height 6`), a two-layer 20×12 tilemap (`Ground`,
  `Details`), four hero-sheet frames using explicit `render.Sprite.uv` rects, a feet marker at
  `(4, 3)`, and object-sheet icons.
- **Placeholder assets (original, 16-color palette):**
  - `project/assets/tiles_village.png` — 8×2 atlas of 16×16 tiles (128×32); includes a 1px
    checker tile (14) and a 1px stripe ruler tile (15) for visual scaling checks.
  - `project/assets/hero.png` — 64×24 sheet of four 16×24 Tavi frames.
  - `project/assets/objects.png` — 8×2 sheet of 16×16 object/pickup icons.
  - `project/assets/font.pgm` — shared Loomis sample bitmap font copied for project loading.
- **Tile/tileset/tilemap/scene generators:**
  - `apps/wickhaven/tools/generate_spike_assets.py` (Python 3 + Pillow 13, deterministic PNGs)
  - `apps/wickhaven/tools/generate_pipeline_test.zig` (Loomis `tile_assets`/`scene_document`
    writes `assets/pipeline.tileset`, `assets/pipeline.tilemap`, and `scenes/pipeline_test.scene`)
- **Headless check:** `project/scenarios/pipeline_test.lscenario` passes
  `./zig-out/loomis_editor_headless_smoke apps/wickhaven/project apps/editor/assets/LatoLatin-Regular.ttf --scenarios`.

Reproduce from the repository root:

```sh
python3 apps/wickhaven/tools/generate_spike_assets.py
zig run --dep loomis -Mroot=apps/wickhaven/tools/generate_pipeline_test.zig -Mloomis=src/loomis.zig
./zig-out/loomis_editor_headless_smoke apps/wickhaven/project \
  apps/editor/assets/LatoLatin-Regular.ttf --scenarios
```

## Results

| Topic | Result | Notes |
| --- | --- | --- |
| Logical resolution and grid | **Locked:** 320×192, 16×16 tiles, 20×12 tile single-screen rooms, landscape, integer scaling target | One tile = 1.0 world unit in the spike room; `Camera2D.half_height = 6` centered at `(10, 6)` spans 20×12 units at a 5:3 aspect. |
| Sprite sizes | **Locked:** hero 16×24 (1.0×1.5 world units), regular enemies 16×16–16×24, boss 48×48, items/chests 16×16, title 320×192 | Matches the slice spec. |
| Palette | **Locked:** 16 original colors (`#141b2b` … `#7a5a3a`) | Placeholder PNGs use only these colors plus transparent. |
| Texture import | **Works:** manifest `texture = name = path` entries load PNG/PPM/PGM; cooked into `AssetPack`; scenes reference stable `ui.texture.idFromName(name)` via `render.Sprite.texture_asset` | Headless scenario loads the scene, tileset/tilemap, textures, and sprites. |
| Tileset / tilemap import | **Works:** `.tileset` stores atlas texture name, 128×32 atlas size, 16×16 tile size, 0 margin/spacing; `.tilemap` stores 20×12, tile_size 1.0, Ground + Details plain layers; `validateAgainstTileset` passes | Tileset atlas tiles are 1-based IDs; layer order bottom-to-top. |
| Sprite-sheet / atlas slicing | **Workable today:** one PNG per sheet; frames are selected with explicit `render.Sprite.uv` rects (`0.25` u steps for the four 16×24 hero frames) | No named frames, clips, or sheet-slicing metadata in the engine yet (already planned P1 sprite animation). Keep generated UV tables checked in/generated rather than hand-typed. |
| Texture sampling | **Crisp by default:** all uploaded textures use `GL_NEAREST` + clamp (`Renderer.createTextureRgba` → `gl.textureNearestClamp`; web `host.js` sets `NEAREST`/`CLAMP_TO_EDGE`; native uses the same GL helper) | Nearest sampling avoids blur, but does not fix non-integer output scaling. |
| Foot anchors | **Resolved (FL-002):** `render.Sprite.anchor` added (normalized bottom-left `(0,0)` to top-right `(1,1)`, default center `0.5,0.5`; feet anchor `0.5,0`) | Renderer offsets quad corners and culling radius from the anchor; spike hero frames are placed at feet `y = 3` with anchor `0.5, 0`, aligned with the feet marker. Default center keeps older scenes unchanged. |
| Crisp integer scaling | **Resolved (FL-001):** `render.Camera2D.logical_width`/`logical_height` (0 = off) render 2D into a nearest-sampled logical-size target and present it centered at the largest integer scale with letterbox bars | Editor Play Here and standalone `renderCamera` use it automatically; free editor-camera preview zeroes logical size to keep tile/screen picking exact. Spike camera uses 320×192 and its scenario passes. Pending real-device/desktop visual confirmation. |

### Why crisp scaling is not confirmed

- `camera2DViewProjection` computes `half_width = half_height * aspect` from the render
  region's aspect and maps the camera bounds to the whole region. There is no logical
  resolution, integer scale, pixel snap, or letterbox pass.
- At an exact **960×576** region (5:3, 3× 320×192), the math is exact: 12 world units map to
  576 px = 48 px/unit, so each 16 px tile texel maps to 3×3 screen pixels.
- At **1280×720** (16:9), the same camera gets `half_width = 10.667` (21.33 units visible,
  cropping the 20-unit room) and 60 px/unit = **3.75 screen px per 16 px texel** — nearest
  sampling produces uneven 3/4 px texel runs instead of uniform 3× or 4× pixels.
- The editor viewport pane has arbitrary size (panels/chrome take space), so Play Here almost
  never lands on an exact 5:3 integer-multiple region. Standalone hosts sized to arbitrary
  window sizes have the same issue.
- **Environment note:** visual browser capture on this Termux host was blocked because
  headless Chromium/SwiftShader loses the WebGL context (`CONTEXT_LOST_WEBGL`) as soon as an
  engine scene draws (both the editor and Slime Slasher; a trivial clear survives). The
  headless project scenario passes, and the pixel math/code paths above are verified by
  inspection. Visual confirmation in editor Play Here and standalone hosts still needs a real
  device/desktop browser after the Phase 1 presentation fix lands.

## Phase 1 fixes implemented (from this spike)

1. **FL-001 — Pixel-perfect 2D presentation (implemented).** `render.Camera2D` now has
   `logical_width` and `logical_height` (0 = off). When both are nonzero, `SceneRenderer`
   renders 2D into a nearest-sampled target of that logical size (`RHI.createRenderTargetWithSampling(.nearest)`
   + `beginRenderTargetWithClear`) and blits it centered at the largest integer scale that fits
   the render region, clearing letterbox bars with the camera background. Editor Play Here
   and standalone `renderCamera` both pass their region and use it automatically; the free 2D
   editor-camera preview zeroes the logical size so tile/screen picking stays exact.
   HUD/modal UI remains the full-resolution ECS UI overlay for this slice. Unit tests cover
   placement math (5:3, 16:9, 1080p, offset panes, too-small fallback) and the Wickhaven test
   room camera is set to 320×192 with a passing scenario. Real-device visual confirmation is
   still pending because local headless SwiftShader lost the WebGL context.
2. **FL-002 — Sprite pivot/anchor (implemented).** `render.Sprite.anchor` is a normalized
   point from bottom-left `(0, 0)` to top-right `(1, 1)`, default center `(0.5, 0.5)`;
   bottom-center feet are `(0.5, 0)`. The renderer offsets quad corners and culling radius
   from the anchor, and the component schema exposes it. Default-center preserves existing
   projects; Wickhaven hero frames are placed at feet y=3 with anchor `0.5, 0` and the
   scenario passes. Unit tests cover center and feet bounds.
3. When the Phase 1 two-room gate builds the standalone Wickhaven host, reuse the same
   presentation policy so editor, browser, native, and Android look identical without
   project-side workarounds.

## Locked decisions from the spike

- Logical resolution **320×192** (5:3), **16×16** tiles, **20×12** single-screen rooms,
  landscape-first, integer scaling with letterboxing.
- Hero **16×24** with bottom-center feet anchor `render.Sprite.anchor = (0.5, 0)` (source
  bottom-center pixel `(8, 24)`); regular enemies 16×16–16×24; boss 48×48; items/chests
  16×16; title illustration 320×192.
- Original 16-color palette as listed in slice spec section 7.
- External pixel tools / PNG atlases are the source of truth. Tilesets/tilemaps/scenes are
  generated deterministically or authored in the Loomis editor; sprite sheets are single PNGs
  referenced by stable manifest texture names with explicit UV rects until named clips land.
- Placeholder assets are original temporary work tracked in
  [`apps/wickhaven/project/assets/CREDITS.md`](../apps/wickhaven/project/assets/CREDITS.md);
  final art must replace them and update provenance.

## Open follow-ups

- Confirm the FL-001/FL-002 implementation visually in editor Play Here and the standalone
  browser/native/Android hosts on a real device.
- Add named sprite-sheet frame/clip metadata with the Phase 1 sprite animation capability;
  until then keep per-frame UV tables generated or validated rather than hand-maintained.
- Create the remaining placeholder assets from the `CREDITS.md` list (enemies, Snuffer, UI
  icons, title, music, SFX) as Phase 2 content production starts.
