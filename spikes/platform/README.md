# Phase 0 platform spike

One small no-DOM UI app, compiled for two hosts:

- **Web:** Zig `wasm32-freestanding` calling WebGL2 through a checked-in JavaScript host.
- **Native:** Zig + SDL3 + OpenGL 3.3 through a semantic GL wrapper module.

The UI on screen is entirely canvas/GL output. The HTML page has no widgets or inputs; its
only element besides the canvas is an initially empty status/error area.

## What it proves

- The same app logic, layout, hit testing, text editing, vertex format, shader source bodies,
  font atlas, and draw-list builder run on both targets (`src/app.zig`, `src/font.zig`,
  `src/rhi.zig`, `src/runtime.zig`).
- WebGL2 and native OpenGL use the same single-shader, single-texture, single-draw-call path
  (`src/gl_api.zig` is the semantic seam).
- Pointer clicks, typing, backspace, caret movement, button clicks, and resize reach the
  shared app on the web without DOM controls.
- The browser build needs no Emscripten, Node, Cargo, or rendering framework. The JS file is
  a host shim, not a renderer.
- The native build needs Zig, SDL3, and OpenGL. It does not create or use a Vulkan context.

## Build and run

```sh
zig build test
zig build web
python3 -m http.server 8765 --bind 127.0.0.1 --directory zig-out/web
# open http://127.0.0.1:8765/index.html
```

The web step writes `zig-out/web/index.html`, `host.js`, and `loomis_phase0.wasm`.

Native builds need an SDL3 prefix containing `include/` and `lib/`. The Phase 0 environment
used SDL 3.4.22 built as a shared library. A small Linux build configuration is:

```sh
cmake -S SDL3-3.4.22 -B sdl3-build \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PWD/sdl3" \
  -DSDL_SHARED=ON -DSDL_STATIC=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF \
  -DSDL_WAYLAND=OFF -DSDL_X11_XSCRNSAVER=OFF -DSDL_X11_XSHAPE=OFF \
  -DSDL_X11_XSYNC=OFF -DSDL_X11_XTEST=OFF -DSDL_X11_XCURSOR=OFF \
  -DSDL_X11_XFIXES=OFF -DSDL_X11_XDBE=OFF -DSDL_X11_XINPUT=OFF \
  -DSDL_X11_XRANDR=OFF
cmake --build sdl3-build -j4
cmake --install sdl3-build
zig build native -Dsdl3-prefix="$PWD/sdl3"
./zig-out/loomis_phase0_native
```

SDL3 bindings are generated at build time with `translate-c`; Zig 0.17 no longer has
`@cImport`.

For a machine without a display server, the spike was checked with software GL:

```sh
LIBGL_ALWAYS_SOFTWARE=1 xvfb-run -a -s "-screen 0 960x640x24 +extension GLX +render" \
  ./zig-out/loomis_phase0_native
```

## Controls

- Click the field and type printable ASCII.
- Left/right arrows move the caret; Backspace deletes; Enter/Escape leave the field.
- Click the button to increment the counter.
- Resize the window or canvas to relayout.

The lowercase letters are intentionally displayed with the bitmap font's uppercase glyphs;
the typed buffer preserves the original characters. Browser IME composition and full Unicode
input are not implemented in this spike. The browser clamps device pixel ratio at 2, and the
native host does not enable high-DPI drawable scaling yet.

## Optional browser smoke test

`web/smoke.cjs` uses Playwright to click, type, move the caret, and screenshot both states. It
checks that the page contains no input, textarea, select, or button elements and fails on
console errors. Playwright is test-only and is not an engine dependency. See the comments at
the top of the file for invocation.

## Files

| File | Role |
| --- | --- |
| `src/app.zig` | shared UI state, layout, hit testing, text editing, draw list |
| `src/font.zig` | 5x7 bitmap glyph data and generated alpha atlas |
| `src/rhi.zig` | shared shader, upload, and draw path |
| `src/gl_api.zig` | semantic GL operations used by the shared renderer |
| `src/runtime.zig` | shared host-facing operations |
| `src/main_web.zig` | wasm exports |
| `src/native_gl.zig` | native GL function-pointer loader and exported wrappers |
| `src/main_native.zig` | SDL3 window, OpenGL context, event loop |
| `web/index.html`, `web/host.js` | canvas page and nonvisual browser host |

## Not in this spike

Text shaping and real font loading, DOM accessibility, IME, GPU resource deletion and
general RHI object lifetimes, textures beyond the font atlas, render targets, audio, and a
graphical test harness. Those are engine work items, not prerequisites for the platform gate.
