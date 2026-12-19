# RmlUi retained-UI spike

This spike evaluates **RmlUi 6.3** as the retained editor chrome behind a Loomis-owned C ABI
facade. It runs the same C++ facade on both targets:

- **Native**: SDL3 + OpenGL 3.3 host (`src/main_native.zig`) linked against an RmlUi 6.3 core
  static library built with the FreeType font engine.
- **Browser/wasm**: Emscripten module (`rmlui_web.mjs`) built with WebGL2 + the Emscripten
  FreeType port, loaded by a minimal JS host that supplies only canvas/input/rAF.

The Loomis side owns the retained editor state (selection, transform fields, reference overlay,
gizmo mode, active panel, mobile drawer visibility, undo/redo snapshots). RmlUi renders it as a
retained document/widget tree with RCSS style and native text input. There is no DOM UI.

## What it demonstrates

- Retained panels, tabs, tree rows, buttons, text inputs, a range control, checkboxes, and
  pane visibility all drawn through RmlUi on native and WebGL2.
- **Event-driven redraw**: the host requests animation frames only on input/resize; an idle
  editor issues zero additional frames (the browser smoke test asserts this).
- Text editing through RmlUi's text input widget, including selection/backspace/Enter change
  events updating the Loomis-owned state and history.
- Mobile layout decision: **viewport-first**. On narrow/coarse-pointer displays the scene
  graph and inspector vanish behind a top-bar **Menu** button. Opening it shows a full-screen
  panel drawer under a five-tab bar (`Scene`, `Tools`, `Inspect`, `Ref`, `File`); closing it
  restores the full viewport. Touch targets are ≥40px, tree rows 42px, fields 42px.
- Desktop layout: scene graph on the left, viewport in the center, tabbed
  Tools/Inspect/Reference/File panel on the right, with a thin status bar.
- Editor concepts carried from the reference editors:
  - scene graph list plus numeric inspector (voxelscape/spacescape editors),
  - a mock viewport overlay showing the selected node and axis-colored move/rotate/scale
    gizmo modes,
  - a Reference panel whose image is treated as editor-only tracing chrome, with placement
    opacity/show semantics from spacescape's `image-plane-state` / `ReferencePanel`,
  - undo/redo through Loomis-owned snapshots rather than widget IDs.

The gizmo itself is a mock visual in this spike. The pure screen-space hit-test/drag math to
port next lives in `spacescape/src/level-editor/view/move-handle.ts` and `rotate-handle.ts`
(originating in `sdf-modeller`), and the references' mobile touch-cluster/sheet patterns
informed the drawer layout. A scale gizmo should follow the same screen-projected-handle
approach.

## Build and run

RmlUi sources are pinned externally at tag `6.3` like Luau; they are not committed. Build the
native and Emscripten static prefixes once:

```sh
spikes/rmlui/build_deps.sh /path/to/RmlUi-6.3 \
  "$HOME/.local/share/rmlui/6.3" \
  "$HOME/.local/share/rmlui/6.3-wasm" \
  "$HOME/emsdk/upstream/emscripten/em++"
```

Then:

```sh
# Native (run from the repo root or pass the font path as the first argument)
zig build rmlui-spike-native \
  -Dsdl3-prefix=/tmp/opencode/deps/sdl3 \
  -Drmlui-prefix=$HOME/.local/share/rmlui/6.3
./zig-out/loomis_rmlui_spike_native

# Browser
zig build rmlui-spike-web \
  -Demxx=$HOME/emsdk/upstream/emscripten/em++ \
  -Drmlui-wasm-prefix=$HOME/.local/share/rmlui/6.3-wasm
python3 -m http.server 8786 --bind 127.0.0.1 --directory zig-out/rmlui-spike-web
# open http://127.0.0.1:8786/index.html
```

Browser interaction smoke (Playwright is test tooling only, not a build dependency):

```sh
NODE_PATH=/path/to/node_modules \
LOOMIS_URL=http://127.0.0.1:8786/index.html \
CHROME_PATH=/usr/bin/google-chrome \
LOOMIS_SHOT_DIR=/tmp \
node spikes/rmlui/web/smoke.cjs
```

The smoke test clicks scene nodes, edits the inspector by typing and Enter, switches tools and
the rotate gizmo, resizes to 390×780, verifies the viewport-first mobile state, opens the Menu
drawer, switches to Inspect, edits a field again, and asserts that idle frame counters do not
advance.

## Findings and limits

- **Works on both targets behind one facade**: RmlUi's GL3 renderer handles OpenGL 3.3 and
  WebGL2 (via its Emscripten GLES3 path) with the same retained widgets and text input.
- **Integration is C++-heavy**: the facade requires compiling RmlUi + FreeType natively and with
  Emscripten; future Loomis integration should keep it behind the C ABI and replace the direct
  GL3 renderer with a Loomis RHI-backed render interface or a shared GL batch path.
- **Font/DPI**: this spike uses CSS-pixel canvas resolution and the bundled Lato font loaded
  once. Production needs device-pixel-ratio handling, font fallback, and real clipboard/IME
  bridges; the web host currently forwards key events directly and has no hidden input for
  mobile soft keyboards.
- **No real image textures in the spike**: the reference image is represented as editor chrome
  and a labeled translucent overlay; actual user image loading should use RmlUi's texture
  interface or the Loomis asset pipeline.
- **Tree/tooling ownership**: scene-graph rows are static in this spike. The real editor should
  keep virtualized tree views, inspector binding, docking policy, and gizmo interaction
  editor-owned, with RmlUi supplying retained base widgets/layout/text.
- RmlUi does not supply a complete default theme for range inputs, checkboxes, or scrollbars;
  the spike adds explicit RCSS for `input.range slidertrack/sliderbar`, `input.checkbox`, and
  scrollbars. Real editor work should centralize that theme in the Loomis UI facade.
- The RmlUi font engine in this build rendered 16px input text as missing glyph boxes; the
  mobile inspector uses 14px text until that is investigated.
