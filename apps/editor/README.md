# Loomis editor shell

`apps/editor` is the Phase 5 editor application shell. It wires the Loomis-owned editor
backbone (`EditorState`, `ProjectSession`, `PlaySession`, `SceneDocument`, `SceneRuntime`, the
RHI scene renderer, and the generic `editor.script_runtime`) behind a retained RmlUi 6.3
facade on both native and browser targets.

## What runs here

- **Shared Zig runtime** (`src/runtime.zig`): owns `ProjectSession` (all declared scenes),
  `EditorState`, an edit preview `PlaySession`, a forked play-mode `PlaySession`, project script
  definitions, PPM textures, the RHI renderer/assets, and the RmlUi C ABI bridge.
- **Real RHI viewport**: the scene renders into the measured `#viewport` pane using
  `RHI.beginFrameRegion` / `SceneRenderer.renderCameraRegion`. RmlUi composites transparent
  retained chrome over the same frame.
- **Viewport interaction**:
  - click picking via camera rays against mesh-local AABB bounds;
  - interactive screen-space Move / Rotate / Scale gizmo handles drawn as an RHI overlay over
    the scene (pure math in `src/editor/gizmo.zig`, unit-tested);
  - drag commits as one semantic undo/redo edit (move position, rotate Euler axis, scale axis);
  - right-drag orbits the editor camera, middle-drag pans, wheel zooms, Reset View restores
    the authored camera;
  - camera management: camera nodes are scene entities, `+ Camera` adds and activates one,
    `Use Selected` makes a selected camera node the active viewport camera.
- **Reference tracing**: the scene's editor-only reference annotation renders the real project
  PPM texture as an RHI viewport overlay with visibility/opacity, and never enters play mode.
- **Scene + definition trees and model inspector**:
  - scene tree from the live authored document;
  - definition tree over registered parametric definitions (the editor demo registers a
    built-in `editor-box` with `width`/`height`/`depth`);
  - selecting a `model_instance` node shows its definition, resolved scale/node/component
    summary, parameter fields, and override state; parameters and tint/removed overrides are
    edited as undoable model-document snapshots (`model_io` bytes in scene history).
- **Retained RmlUi chrome** (`src/editor_ui.cpp`): scene graph, definition list, inspector,
  tools/gizmo/camera controls, reference panel, multi-scene File panel (open scene, new scene,
  save, save all), Scripts panel, and the viewport-first mobile Menu drawer. Widgets only queue
  commands; document, selection, history, dirty state, and layout stay Loomis-owned. Text and
  numeric fields commit on Enter/focus loss so each edit is one semantic history entry.
- **Scripts, diagnostics, typings, hot reload**:
  - project scripts are loaded from `loomis.project` listings (ordinary files on disk on
    native, fetched from the served project folder on web);
  - play mode attaches scripts through `scene_runtime.ScriptBinder` into a generic Luau runtime
    (`src/editor/script_runtime.zig`) with the full typed `loomis.*` API over the forked ECS
    world, deferred commands, events, module `require`, and per-VM budgets;
  - invalid script edits surface diagnostics in the Scripts panel while keeping the previous
    working VM active; valid edits hot reload in place preserving state on native and browser;
  - `Generate Typings` writes `.loomis/generated/loomis.d.luau` on native and reports generated
    bytes in the browser session; `Open in IDE` launches `xdg-open` on native and shows the
    script path in the browser.
- **Asset hot reload**: PPM textures are loaded into RHI textures and watched (native) or
  polled (browser); changes re-upload and redraw while editing.
- **Native host** (`src/main_native.zig`): SDL3 window + one OpenGL 3.3 context shared by the
  Loomis RHI wrappers and RmlUi's GL3 renderer. Edits redraw on input/resize; only play mode
  schedules continuous frames.
- **Browser host** (`web/host.js`, `web/index.html`): a minimal nonvisual JS host owns the single
  canvas WebGL2 context, supplies engine GL imports, forwards the RmlUi facade ABI to the
  co-loaded Emscripten UI module, bridges the Emscripten Luau module's typed callbacks, preloads
  manifest scenes/scripts/textures, and schedules rAF only when work is pending. No DOM UI.

## Build and run

Dependencies are external prefixes (RmlUi 6.3 is built by `spikes/rmlui/build_deps.sh`; Luau
0.751 native and wasm prefixes are described in `docs/PLAN.md`):

```sh
# Native
zig build editor-native \
  -Dsdl3-prefix=/tmp/opencode/deps/sdl3 \
  -Drmlui-prefix=$HOME/.local/share/rmlui/6.3 \
  -Dluau-prefix=$HOME/.local/share/luau/0.751
./zig-out/loomis_editor_native [project_dir] [font_path]

# Browser
zig build editor-web \
  -Demxx=$HOME/emsdk/upstream/emscripten/em++ \
  -Drmlui-wasm-prefix=$HOME/.local/share/rmlui/6.3-wasm \
  -Dluau-prefix=$HOME/.local/share/luau/0.751 \
  -Dluau-wasm-lib=$HOME/.local/share/luau/0.751-wasm/lib
python3 -m http.server 8787 --bind 127.0.0.1 --directory zig-out/editor-web
# open http://127.0.0.1:8787/index.html
```

## Smoke tests

```sh
# Native scripted state/input/render smoke (needs an X display; xvfb works)
xvfb-run -a -s "-screen 0 1280x800x24" ./zig-out/loomis_editor_native --smoke

# Browser interaction smoke via Chrome DevTools Protocol (no Playwright dependency)
LOOMIS_URL=http://127.0.0.1:8787/index.html \
LOOMIS_SERVED_PROJECT=zig-out/editor-web/project \
LOOMIS_SHOT_DIR=/tmp \
node apps/editor/web/smoke.cjs
```

Both smokes cover: no DOM controls, real RHI mesh draw counts, idle redraw = 0, viewport
picking, selection, rename/transform edits, undo/redo, move/scale/rotate gizmo drags, camera
orbit/zoom/reset/add/use, definition tree + model parameters/overrides with snapshot undo,
add/delete, save, multi-scene switching, scripts panel, typings, invalid/valid script hot reload,
texture hot reload, Luau play-mode updates and fork discard, and the mobile drawer/inspector flow.
Screenshots are written to `LOOMIS_SHOT_DIR`.

## Current scope and remaining polish

Implemented for the Phase 5 editor flow: scene/definition trees, inspector with resolved model
state and overrides, viewport picking and interactive gizmos, camera navigation/management,
editor-only reference bitmap overlay, project/scene save + switching, play-in-editor with Luau
module loading and state-preserving hot reload, script diagnostics/typings/external-IDE launch,
and script + texture hot reload on both targets.

Remaining polish before calling the whole Phase 5 gate done: DPR/IME/clipboard handling,
virtualized/drop-target docking beyond the current fixed desktop panels + mobile drawer,
browser project save/download/upload persistence beyond the in-memory session, native
`xdg-open` integration tests with an actual IDE, and project-defined parametric generator
registration beyond the built-in demo `editor-box` definition.
