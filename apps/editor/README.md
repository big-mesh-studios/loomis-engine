# Loomis editor shell

`apps/editor` is the Phase 5 editor application shell. It wires the Loomis-owned editor
backbone (`EditorState`, `ProjectSession`, `PlaySession`, `SceneDocument`, `SceneRuntime`, and
the RHI scene renderer) behind a retained RmlUi 6.3 facade on both native and browser targets.

## What runs here

- **Shared Zig runtime** (`src/runtime.zig`): owns `ProjectSession`, `EditorState`, an edit
  preview `PlaySession`, a forked play-mode `PlaySession`, the RHI renderer/assets, and the
  RmlUi C ABI bridge. Preview/play worlds reconcile incrementally from the authored document
  with `scene_runtime.SceneRuntime`.
- **Real RHI viewport**: the scene is rendered into the measured `#viewport` pane using
  `RHI.beginFrameRegion` / `SceneRenderer.renderCameraRegion`. RmlUi then composites transparent
  retained chrome over the same frame, so the viewport shows the actual preview or play world
  rather than a mock canvas. `apps/editor/project/scenes/main.scene` is an authored demo scene
  with a saved camera, floor, lit crate, and a `render.Shear3D` jelly cube.
- **Retained RmlUi chrome** (`src/editor_ui.cpp`): scene graph rows, inspector fields, tools and
  gizmo mode, reference-image panel/overlay, file/save controls, status bar, and the
  viewport-first mobile Menu drawer. All widget actions are queued as small commands and
  applied by Zig; document, selection, history, dirty state, and layout remain Loomis-owned.
  Text/numeric inspector fields commit on Enter or focus loss so each edit is one semantic
  history entry.
- **Native host** (`src/main_native.zig`): SDL3 window + one OpenGL 3.3 context shared by the
  Loomis RHI wrappers and RmlUi's GL3 renderer. Edits redraw on input/resize; only play mode
  schedules continuous frames.
- **Browser host** (`web/host.js`, `web/index.html`): a minimal nonvisual JS host owns the single
  canvas WebGL2 context, supplies the engine `loomis_gl_*` imports, forwards the facade ABI into
  the co-loaded Emscripten RmlUi module on the same context, and schedules rAF only when work
  is pending. There is no DOM-rendered UI.

## Build and run

Dependencies are external prefixes (RmlUi 6.3 is built by `spikes/rmlui/build_deps.sh`):

```sh
# Native
zig build editor-native \
  -Dsdl3-prefix=/tmp/opencode/deps/sdl3 \
  -Drmlui-prefix=$HOME/.local/share/rmlui/6.3
./zig-out/loomis_editor_native [project_dir] [font_path]

# Browser
zig build editor-web \
  -Demxx=$HOME/emsdk/upstream/emscripten/em++ \
  -Drmlui-wasm-prefix=$HOME/.local/share/rmlui/6.3-wasm
python3 -m http.server 8787 --bind 127.0.0.1 --directory zig-out/editor-web
# open http://127.0.0.1:8787/index.html
```

## Smoke tests

```sh
# Native scripted state/input/render smoke (needs an X display; xvfb works)
xvfb-run -a -s "-screen 0 1280x800x24" ./zig-out/loomis_editor_native --smoke

# Browser interaction smoke via Chrome DevTools Protocol (no Playwright dependency)
LOOMIS_URL=http://127.0.0.1:8787/index.html \
LOOMIS_SHOT_DIR=/tmp \
node apps/editor/web/smoke.cjs
```

The browser smoke asserts no DOM controls, real RHI mesh draw counts, event-driven idle (no new
frames while idle), scene selection, inspector rename/transform editing, undo/redo, add/delete,
in-memory save, play/stop fork behavior, and the mobile Menu drawer/inspector flow. Screenshots
are written to `LOOMIS_SHOT_DIR`.

## Current scope and next steps

Implemented in this shell: authored scene tree + inspector, preview and forked play worlds,
real viewport rendering, semantic undo/redo, reference annotation panel/overlay, save through
the project session, mobile drawer layout, and native/web parity.

Still to wire for the full Phase 5 gate: interactive screen-space move/rotate/scale gizmo handles
over the viewport, bitmap reference-image loading/rendering through the asset pipeline, a
virtualized/docking panel system, asset cooking/script hot-reload and a real Luau `ScriptBinder`
inside editor play mode (the current runtime uses the no-op binder and the demo scene has no
scripts), project browser/multi-scene management, and DPR/IME/clipboard polish.
