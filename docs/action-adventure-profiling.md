# Wickhaven's Last Light — delivery profiling notes

Date: 2026-12-30 (Living Slice pass; ArMM1998 art replacement refreshed)
Environment: aarch64 Termux (Android/Bionic) host, Node 24 for browser-host harness,
`zig 0.17.1`; no desktop GPU/SwiftShader WebGL context available locally.

This is a headless/host measurement pass, not a hardware performance claim. GPU timing, real
WebGL draw-call counts, and Y-sort/batching cost still need the real-device pass tracked by
FL-005.

## Measured here (Living Slice)

| Measurement | Value | Method / caveat |
| --- | --- | --- |
| Authored project tree | **2,171,982 bytes (~2.07 MiB)**, 104 files | `find apps/wickhaven/project` excluding local `.loomis` saves/cook cache |
| — curated assets | **1,865,270 bytes (~1.78 MiB)** | 29 OGGs (1,626,148 bytes), 7 ArMM PNGs (34,171 bytes), tilesets/maps/scenes/font/manifest/CREDITS |
| Save slot JSON | **230 bytes** | `apps/wickhaven/project/.loomis/saves/save.continue.sav` after headless scenario run |
| Cooked pack (`assetc cook`) | **18,519,919 bytes** | 8 textures, 29 OGG sounds (decoded PCM), 14 scripts, 51 items; source project stays ~2.07 MiB |
| Browser player bundle | **5,242,863 bytes (~5.0 MiB)**, 111 files | `zig-out/wickhaven-web` after removing stale placeholder `hero.png`/old WAVs from earlier builds (project install tree is additive) |
| — `loomis_editor.wasm` | **1,767,587 bytes** | wasm32 ReleaseSmall build of the shared runtime in player mode |
| — `luau_web.mjs` | **963,698 bytes** | Emscripten single-file Luau VM module |
| — content-hashed browser host | **148,259 bytes** | shared editor/standalone host script |
| — Lato font | **148,540 bytes** | SIL OFL host UI font |
| Headless standalone player smoke | **~273 ms** wall time | `--player-smoke`, including OGG lazy-decode test path setup and boot/key/pause/save/move frames |
| Browser standalone boot | **646.2 ms** | Node host harness from page boot to player mode ready with fake WebGL/WebAudio/DOM; CPU-side only |
| Browser wasm linear memory | **19,005,440 bytes (~18.1 MiB)** | `state().wasmMemoryBytes` after player boot + save/continue (ArMM atlas/pool/scene shell) |
| Browser CPU-side frame time | **avg 4.94 ms, p95 6.27 ms** over 65 frames | fake GL/WebAudio shim (no real rasterization or audio decode cost) |
| Authored runtime scene shell | 1 logical 320×192 Camera2D, camera, composed hero base/sword/shield, dedicated boss sprite, 192 pooled prop/entity sprites, HUD/boss/room-title/title/pause/ending/touch widgets | `scenes/game.scene` + generator; 12 room tilemaps are 32×22–54×32 tiles with Ground + Detail + Foreground layers |
| Map scale / view | logical view 20×12 tiles (16px tiles at 320×192); rooms are 2–3 screens in each direction | overworld 44×26–54×32, dungeon 36×24–44×28, boss/ending 32×22 |
| Headless scenarios | **17/17 PASS** | project directory and cooked pack; includes camera clamp/follow, composed hero offsets, spin/parry/ember-parry, flare puzzle/secret cache, boss ending |

## Browser host smoke metrics (Node 24)

`node apps/wickhaven/tools/web_host_smoke.mjs zig-out/wickhaven-web` prints:

```text
METRIC web_boot_ms=646.2 wasm_memory_bytes=19005440 frame_avg_ms=4.94 frame_p95_ms=6.27 frames=65
METRIC profiler="frame 16.7ms avg 16.6 peak 16.7 | draws 0 meshes 0/0 tiles 0 | ... GL 4096 (4096) tex 4096 lights 8 ..."
```

The stub GL context intentionally does not submit real GPU work; `draws 0 / tiles 0` reflects
that the stub cannot validate the GPU draw path. Use the real browser/device run (FL-005) for
draw-call counts, Y-sort/batching timing, and room-load spikes. The shared native/headless/
Android runtime now decodes OGG files lazily per asset (`ensureSoundLoaded`) instead of
decoding all manifest sounds on first `audio_play`, avoiding a multi-track startup hitch and
keeping idle memory lower.

## Save size and replay

The save is a compact JSON object (230 bytes for the village save in the headless run) with version fields, inventory flags,
sparse room progress (`room.lantern_boss:pickup.everflame=1`), and the current room/entry/x/y.
The native file adapter writes temp+rename under `<project>/.loomis/saves/`; the browser
standalone adapter writes `localStorage["loomis.save.save.continue"]`; fresh reload Continue
was verified by the Node host smoke and fresh-process native/headless saves by the headless
scenarios.

## Real-device browser profiling overlay

The standalone web player accepts `?profile=1` (or `window.LOOMIS_PROFILE = true` before host
load) to show a small readout at the bottom of the screen with browser boot time, CPU-side
FPS/frame timings, wasm linear memory, and the engine profiler text (draws/meshes/tiles when
the real WebGL renderer is running). Example: `http://<device>:8773/?profile=1`.

## Follow-up measurements needed on hardware

- Real GPU frame time, draw calls, batched/UI draw breakdown, and Y-sort cost on the 12 rooms
  (use the `?profile=1` readout on the verified device or browser devtools).
- Per-room load times (tilemap upload + overlay sync) on desktop native and Android.
- Audio startup/decode time and overlap quality with SDL3/OpenSL ES/WebAudio devices.
- Process RSS/package/install size on desktop and Android release builds, and real
  WebGL2 + WebAudio browser behavior under focus/blur/orientation changes.
