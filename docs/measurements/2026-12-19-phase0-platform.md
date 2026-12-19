# Phase 0 platform spike measurements

Date: 2026-12-19. Machine: old 2012 laptop class, Linux x86_64. Software GL was used for the
automated native check under Xvfb. No Vulkan context was created or required.

## Artifacts

| Artifact | Size |
| --- | ---: |
| Browser wasm (`loomis_phase0.wasm`, ReleaseSmall) | 552 KiB |
| Same wasm, gzip -6 | 5.3 KiB |
| Browser host JS | 10 KiB |
| Browser HTML | 1.2 KiB |
| Native executable (ReleaseSmall, dynamically linked SDL3) | 691 KiB |
| SDL3 3.4.22 shared library (system dependency) | 3.9 MiB |
| Zig 0.17.1 toolchain, uncompressed | 412 MiB |
| Zig 0.17.1 archive | 55 MiB |
| Repository `.zig-cache` after core + web + native builds | 296 MiB |

Luau wasm artifacts: the probe module (`luau_probe.wasm`) is 697 KiB and its generated ES glue
is 16 KiB. The native Luau probe executable linked against the Luau 0.751 static libraries is
about 5.0 MiB. Luau was compiled outside the repo with Emscripten 3.1.74 for the wasm probe.

The wasm gzip figure is dominated by mostly-zero static buffers and compresses unusually
well. It is still the actual transfer size of the spike module. The cache includes Zig's
build-runner compilation and a debug native build as well as the final release artifacts; it
is not a clean-cache lower bound.

## Build observations

- First `zig build` compiled the Zig 0.17 build runner for about 3.5 minutes on this machine.
  Subsequent builds were cached.
- Cold SDL3 `translate-c` took about 2 minutes; cached translation was about 0.2 seconds.
- Native ReleaseSmall rebuild after the cold steps was about 12 seconds.
- Web wasm ReleaseSmall compile was about 1 second once dependencies were cached.
- SDL3 was built as a shared library from the pinned 3.4.22 source with optional X11 extensions
  disabled because their development packages were absent. The GL context and input path work
  without them.

## Functional checks

- `zig build test`: 8 Phase 0 tests and 22 core ECS/ID tests pass.
- Headless Chromium (Playwright, ANGLE/SwiftShader WebGL2): canvas UI renders, click focuses the
  field, text types, caret moves, backspace edits, Escape leaves the field, button increments,
  page has zero input/textarea/select/button elements, console has no errors.
- Native under Xvfb with Mesa software OpenGL: SDL3 creates an OpenGL 3.3 core context, the
  same UI frame renders, and the process runs until terminated. Native synthetic input was not
  automated in this pass; the shared app's editing/hit-test logic is covered by unit tests and
  the browser interaction smoke test.

## Follow-ups exposed by the spike

- Zig 0.17 removed `@cImport`; C dependencies need `translate-c` build steps or checked-in
  bindings. Translation time should be watched on slow machines.
- WebGL object handles cannot cross directly into wasm as numbers; the JS host keeps handle
  tables for shaders, programs, buffers, VAOs, textures, and uniform locations.
- The local build script renders uppercase glyphs for lowercase input, uses a fixed bitmap
  font, and does not handle browser IME composition or high-DPI native scaling.
- The native host currently builds against Linux SDL3 shared libraries and rpaths the supplied
  prefix. Packaging SDL3 and non-Linux native hosts remain future platform work.
