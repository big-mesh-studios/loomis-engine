# Loomis

Loomis is a Zig game engine for 2D and 3D games, with a tree-and-parameters editor over an
ECS runtime. The architecture and delivery plan are in [`docs/PLAN.md`](docs/PLAN.md).

The repository has reached the Phase 4 proof-project gate and has a first Phase 5 editor shell.
It contains the core runtime (persistent IDs, a schema-backed deterministic ECS, hierarchy,
snapshots, commands, schedules, events), the parametric model/override layer with domain edits,
caching, persistence, and reconciliation, the sandbox and Animal Hospital proof projects, and
`apps/editor`: a Loomis-owned editor runtime with an authored scene tree/inspector, preview and
forked play worlds, and a real RHI viewport under the shared ECS UI shell on native SDL3/OpenGL
and browser WebGL2.

## Toolchain

The project pins **Zig 0.17.1**. `build.zig.zon` records the minimum version. The engine core
has no external package dependencies, so these work from a fresh clone without bootstrapping:

```sh
zig version        # expect 0.17.1
zig build test
zig build web      # Phase 0 WebGL2 spike -> zig-out/web
```

`zig build test` also runs `tools/web_abi_check.zig`, which guards the browser Luau host ABI.
All web Luau callbacks live once in `platform/web/luau_host.js` (copied into each web build by
`build.zig`) and are checked against `Host` in `src/scripting/luau.zig`, `LoomisScriptHost` in
`src/scripting/luau_bridge.cpp`, and the C++ bridge ABI version. Adding, reordering, or
changing a Luau host callback requires updating `platform/web/luau_host.js` (and bumping the
bridge ABI version when its semantics change), otherwise `zig build test` fails with the
mismatched field or Emscripten signature. Web targets also emit browser host scripts under
content-hashed filenames (`host-<hash>.js`, `luau_host-<hash>.js`) and generate `index.html`
to reference them, so browsers cannot reuse a stale cached host script after a rebuild.

Install Zig 0.17.1 and put it on `PATH`. Editor builds also need Git, CMake, Ninja, and a C++17
compiler. Native builds need an OpenGL 3.3 driver; browser builds need Emscripten; Android builds
need a JDK plus the Android SDK and NDK. Fonts are rasterised by the engine's built-in
`stb_truetype` provider, so no external font library installation is required.
On Termux, target the browser editor (`./bootstrap.sh web` / `./build.sh web`); native editor
builds are intended for desktop development machines.

### Quick start: editor builds

Dependencies are pinned and cached outside the repo by `./bootstrap.sh`. `./build.sh` runs the
matching bootstrap automatically when a prefix is missing. Run these from the repository root.

Native editor:

```sh
./bootstrap.sh
./build.sh
./run-editor-native.sh          # wraps ./zig-out/loomis_editor_native [project] [font_path]
```

Headless editor smoke (no SDL/GL; runs in console/Termux):

```sh
./bootstrap.sh   # provides SDL3/Luau prefixes
./build.sh smoke-test
./zig-out/loomis_editor_headless_smoke apps/editor/project apps/editor/assets/LatoLatin-Regular.ttf
# Optional: run only project smoke scenarios as a headless project check
./zig-out/loomis_editor_headless_smoke apps/editor/project apps/editor/assets/LatoLatin-Regular.ttf --scenarios
```

`./build.sh smoke-test` (or `tools/build_headless_smoke.sh`) builds the smoke binary. On Termux it falls back to a manual `clang++` link if Zig cannot link the final binary.

Browser editor:

```sh
./bootstrap.sh web
./build.sh web
./serve-editor-web.sh 8787  # or: python3 -m http.server 8787 --bind 127.0.0.1 --directory zig-out/editor-web
```

`./build.sh web` auto-detects `em++` from `PATH`; activate `emsdk` or set `EMXX`/`EMSDK` if it
is not on `PATH`. The built site remains fully static. To let an MCP agent control an open editor
tab, start the optional separate relay with `./serve-editor-mcp.sh` and open the printed pairing
link; see `docs/editor-mcp.md` (including static/HTTPS hosting).

Native editor agent relay:

The native editor can also connect outbound to the same relay. Start the relay with fixed editor
and agent tokens so your client configuration stays stable, then use the `Native editor:` command
line printed by the relay (or pass the flags yourself):

```sh
LOOMIS_MCP_EDITOR_TOKEN=dev-editor LOOMIS_MCP_AGENT_TOKEN=dev-agent \
  ./serve-editor-mcp.sh http://127.0.0.1:8000/ 8765

./run-editor-native.sh \
  --agent-relay ws://127.0.0.1:8765/editor \
  --editor-token dev-editor
```

`--agent-relay`/`--mcp-relay` accepts a `ws://` relay URL and `--editor-token` (or the
`LOOMIS_MCP_EDITOR_TOKEN` environment variable) supplies the editor connection token printed by
the relay. `LOOMIS_AGENT_RELAY` can supply the URL as well. The native bridge currently speaks
plain `ws://`; use the local relay or a TLS tunnel that terminates WebSocket on loopback. The
editor's status bar shows the relay connection state, and the same versioned query/command
surface (including scene, script, behavior, and Luau code editor commands) is available to MCP
agents. See [`docs/editor-mcp.md`](docs/editor-mcp.md).

Connect OpenCode to the editor MCP server:

Keep the agent token in an environment variable rather than in the config file (it must match
the `LOOMIS_MCP_AGENT_TOKEN`/`--agent-token` used when starting the relay):

```sh
export LOOMIS_MCP_AGENT_TOKEN=dev-agent
```

Add a remote server under `mcp.servers` in your global
`~/.config/opencode/opencode.jsonc` (or project `opencode.jsonc`), disabling OAuth because the
relay uses a bearer header:

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "servers": {
      "loomis-editor": {
        "type": "remote",
        "url": "http://127.0.0.1:8765/mcp",
        "oauth": false,
        "headers": {
          "Authorization": "Bearer {env:LOOMIS_MCP_AGENT_TOKEN}"
        }
      }
    }
  }
}
```

Check the connection with `opencode mcp list` (OpenCode watches config files and reloads MCP
servers live; `/reload` forces a full reload if needed). Start the relay and connect an editor
(native or browser) before calling editor tools. The relay prints the MCP endpoint URL and the
paired editor link/command on startup.

Android arm64 debug APK:

```sh
./bootstrap.sh android
./build.sh android
# output: zig-out/android/loomis-editor-android-debug.apk
```

Pushes to `main` also publish that debug APK as a public GitHub Release asset:

<https://github.com/big-mesh-studios/loomis-engine/releases/download/android-latest/loomis-editor-android-debug.apk>

The release is public and does not require a GitHub account to download.

Other targets and options:

```sh
./build.sh test                      # zig build test
./build.sh sandbox-native            # other zig build steps are accepted
./build.sh sandbox-web
./build.sh native -Doptimize=ReleaseFast
LOOMIS_NO_BOOTSTRAP=1 ./build.sh web # fail instead of bootstrapping
```

Dependencies default to `~/.local/share/loomis`:

```text
sdl3/3.4.22/           luau/0.751/        luau/0.751-wasm/
android/luau/0.751/
```

Override the cache with `LOOMIS_DEPS_PREFIX`, `LOOMIS_WEB_DEPS_PREFIX`, or
`LOOMIS_ANDROID_DEPS_PREFIX`. `build.zig` also accepts a single `-Ddeps-prefix=/path` or the
individual `-Dsdl3-prefix`, `-Dluau-prefix`, and `-Dluau-wasm-lib` options for manual setups.

Pushes to `main` build and publish the browser editor to the root of the `gh-pages` branch and
the standalone Animal Hospital web build under `/animal-hospital/`, through
`.github/workflows/pages.yml` (enable **Settings → Pages → Deploy from a branch → `gh-pages` /
`/ (root)`** once in the repository). The workflow bootstraps the editor dependencies, runs the
headless smoke test, builds `editor-web` and `animal-hospital-web`, stages both into one site,
and publishes it with `peaceiris/actions-gh-pages`.

The native hosts additionally need an OpenGL 3.3 driver; `./bootstrap.sh` builds and caches
the pinned SDL3 3.4.22 shared library and Luau 0.751 prefixes. No Vulkan context is required. The browser Luau static libraries must be compiled with `-fexceptions` (and the bridge
is compiled with the same flag) so Luau runtime errors and `pcall` are catchable in wasm; see
`spikes/luau/build_wasm.sh`. Both sandbox hosts support script hot reload (the browser polls
the project's served `scripts/<name>.luau` files and keeps the previous VM on compile errors).
See [`apps/sandbox/README.md`](apps/sandbox/README.md) for controls, hot-reload URLs, and scope.

See [`spikes/platform/README.md`](spikes/platform/README.md) for running both hosts and the
optional browser interaction smoke test.

## Current layout

- `src/core/id.zig` — persistent 128-bit IDs, hex encoding, namespaced derivation.
- `src/ecs/entity.zig` — runtime entity handles with generations.
- `src/ecs/component.zig` — component IDs, field reflection metadata, typed values, and the plain-data rule.
- `src/ecs/resource.zig` — world-level plain-data singletons with change timestamps.
- `src/ecs/world.zig` — sparse-set storage, change ticks, queries, lifecycle, hierarchy, and reflected field access.
- `src/ecs/hierarchy.zig` — parent/child relations, reparenting, cycle checks, and despawn cleanup.
- `src/ecs/commands.zig` — deferred spawn/despawn/set/remove and hierarchy operations over reserved entities.
- `src/ecs/schedule.zig` — deterministic, explicitly ordered system execution.
- `src/ecs/events.zig` — double-buffered typed event channels.
- `src/ecs/snapshot.zig` — deterministic binary snapshots of slots, components, hierarchy, and tick.
- `src/model.zig` — parametric documents, stable paths, override replay, nested instances, added children, and cached expansion.
- `src/edits.zig` — sparse height, tile, voxel, and SDF edits applied in generator input domains.
- `src/model_io.zig` — deterministic parametric model document save/load bytes.
- `src/scene_document.zig` — deterministic authored scene document format (nodes, hierarchy, components, scripts, reference-image annotation, embedded model document).
- `src/scene_runtime.zig` — scene-document-to-ECS reconciliation, model-instance expansion, quaternion transform conversion, and script-binder callbacks.
- `src/project/session.zig` — project manifest/scene session open/save with dirty tracking, plus forked play-mode worlds.
- `src/editor/` — Zig-owned editor state, mobile drawer/panel policy, and semantic scene undo/redo.
- `src/scene.zig` — reconciliation of resolved nodes and reflected components into ECS with change-aware writes.
- `src/history.zig` — undo/redo over semantic parameter, override, and field edits.
- `src/render/` — math (column-major matrices, quaternions), RHI/lighting/material shading, mesh data, font atlas, overlay UI, render components, and ECS scene renderer.
- `src/collision.zig` — deterministic ray/overlap collision queries, terrain/SDF/voxel/mesh-bound queries, collider/character components, and an axis-separated character controller.
- `src/versioning.zig` / `src/format_compat.zig` — central file-format version registry and compatibility tests against checked-in released fixtures.
- `src/animation.zig` — deterministic transform keyframe clips (`.lanim`), playback sampling, and the `animation.Animator` ECS component.
- `src/assets/` — versioned runtime asset packs (textures, meshes, audio, scripts, baked fonts, section directory), OBJ/STL/3MF/glTF mesh import, PNG/PGM/PPM texture import, WAV/OGG audio import, font atlas cooking, and deterministic incremental project cooking with `.loomis/cook/` metadata.
- `src/audio.zig` — minimal PCM upload/playback API over native SDL3/WebAudio host backends.
- `src/scripting/` — native Luau bridge and direct typed script context wrapper.
- `apps/sandbox/project/scripts/player.luau` — native sandbox player/camera script.
- `third_party/stb_vorbis.c` — vendored public-domain/MIT OGG decoder used by the native cooker.
- `src/project/manifest.zig` — `loomis.project` manifest parsing/serialization.
- `tools/assetc.zig` — native source-asset cooker (`cook <project-dir> <out.pack>` or raw asset specs; meshes accept `.obj`, `.stl`, `.3mf`, glTF/GLB, and project mesh entries may bake `| scale = ...` or `| fit = ...` import sizing; project cooks also bake manifest fonts and reuse `.loomis/cook/` cache entries).
- `tools/luau_types.zig` — generates LuaLS/Luau-LSP definitions for `.loomis/generated/loomis.d.luau`.
- `apps/sandbox/project/` — checked-in sample project with manifest, scripts directory, and PPM/PGM/OBJ sources.
- `apps/sandbox/` — Phase 3 running world: 2D collectible tile mini-game, 3D orbitable lit scene, web/native hosts.
- `apps/animal-hospital/` — editor-openable Loomis project port of `animal-hospital`: `.llevel` structural geometry, converted `.3mf` props, authored scene and gameplay/HUD scripts, first-person + touch controls, intake flow, and thin native/web hosts (see `docs/animal-hospital-editor-port-plan.md`).
- `apps/slime-slasher/` — Phase 8 2D example: editor-openable top-down hack-and-slash project (CC0 Kenney sprites/tiles, layered authored tilemap, `Camera2D` follow, pooled slimes, sword arc combat, waves/score/HUD, shared `ui.Joystick` + `ui.Button` touch controls, Luau modules and scenario), plus thin standalone native (`./build.sh slime-slasher-native`) and browser (`zig build slime-slasher-web`) hosts. See `apps/slime-slasher/README.md` and `docs/sprite-authoring-plan.md` for the recorded future pixel/atlas authoring exploration.
- `apps/wickhaven/` — *Wickhaven's Last Light* original top-down action-adventure vertical slice (Phase 0–3 reference project): locked slice spec, 12 authored rooms/scenes/tilemaps, persistent shell with HUD/title/pause/ending/touch controls, Luau collision/save/rules/content modules, 12 headless scenarios, and standalone native/browser/Android player hosts (`./build.sh wickhaven-native`, `./build.sh wickhaven-web`, `./build.sh wickhaven-android`) reusing the shared runtime in explicit player mode; provenance in `project/assets/CREDITS.md`, delivery status in `docs/action-adventure-demo-plan.md` and the friction log.
- `apps/editor/` — Phase 5 editor shell: shared Zig runtime over `EditorState`/`ProjectSession`/`PlaySession`, real RHI viewport, shared ECS UI shell, native SDL3/OpenGL and browser WebGL2 hosts, folder-backed browser projects via File System Access API, and a headless UI smoke test.
- `platform/` — shared web and native host bindings (WebGL2/WebAudio host script, shared browser Luau callback table in `platform/web/luau_host.js`, SDL3/OpenGL/audio wrappers), plus the `android/` EGL/GLES3 NativeActivity host.
- `tools/web_abi_check.zig` — `zig build test` guard verifying the shared browser Luau callback table matches the Zig/C++ host ABI structs, ABI version, and web HTML includes.
- Android: `platform/android/` hosts the compiled editor (`editor_main.zig` + the shared
  `apps/editor/src/runtime.zig`) in a NativeActivity with EGL/GLES3, the shared ECS UI shell
  rendered through the RHI, and Luau scripts. `./bootstrap.sh android` (`tools/build_android_deps.sh`)
  cross-builds the pinned Android arm64 Luau 0.751 prefix; `./build.sh android`
  (`tools/build_android.sh`) builds the Zig editor core, links the NDK host and Luau bridge into
  `libloomis_android.so`, bundles the default editor project and font as APK assets, and
  packages a signed debug APK
  (`zig-out/android/loomis-editor-android-debug.apk`). `.github/workflows/android.yml` builds
  the editor APK on pushes to `main` and publishes it as the public `android-latest` prerelease
  (with the `.so` also kept as a workflow artifact). `./build.sh wickhaven-android`
  (`tools/build_android_wickhaven.sh`) reuses the same runtime in player mode for the
  *Wickhaven's Last Light* standalone APK (`zig-out/android/wickhaven-android-debug.apk`,
  original placeholder lighthouse icon/version metadata, saves in app-private
  `project/.loomis/saves/`).
- `src/loomis.zig` — public module surface.
- `spikes/platform/` — Phase 0 shared no-DOM UI app with WebGL2 and SDL3/OpenGL hosts.
- `spikes/luau/` — Phase 0 Luau direct-binding coroutine probe, natively and in wasm/browser.
- `docs/PLAN.md` — agreed architecture and phased gates.
- `docs/adr/` — decisions that affect formats or public contracts.
- `docs/measurements/` — Phase 0 footprint and spike measurements.

## Core rules already in code

- Authored data uses persistent `Id` values. Runtime `Entity` handles are never saved.
- Authoritative game/simulation state (including script-owned persistent state and HUD/2D
  objects) lives in plain-data ECS components or world resources so time travel, rollback, and
  deterministic replay remain possible; renderer/audio handles and editor UI state stay
  derived. See `docs/adr/0006-authoritative-game-state-in-ecs.md`.
- Components are registered plain data. Use resources, assets, or handles for owned
  allocations so copying and snapshotting remain deterministic.
- `set` and `getMut` mark a component changed at the current world tick. `get` does not.
- Queries are read-only and pick the smallest selected column as their driver. Structural
  changes go through `Commands`; spawned entities are reserved immediately and become visible
  only when the buffer is applied at a safe point. A buffer dropped without applying releases
  its reservations.
- A schedule runs systems in registration order. Named `after` dependencies must already be
  registered, so moving code cannot silently change ordering.
- Resources are the world-level place for clocks, input snapshots, and owned state. They use
  the same plain-data rule as components.
- IDs derived for model slots use semantic names, never list positions.
