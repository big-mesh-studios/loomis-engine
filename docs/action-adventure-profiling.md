# Wickhaven's Last Light — delivery profiling notes

Date: 2026-12-30
Environment: aarch64 Termux (Android/Bionic) host, Node 24 for browser-host harness,
`zig 0.17.1`; no desktop GPU/SwiftShader WebGL context available locally.

This is a first measurement pass, not a hardware performance claim. GPU timing, real WebGL
draw-call counts, and Y-sort/batching cost still need the real-device pass tracked by FL-005.

## Measured here

| Measurement | Value | Method / caveat |
| --- | --- | --- |
| Authored project tree | **828 KB**, 78 files | `find apps/wickhaven/project -path '*/.loomis' -prune ...` (excludes local saves/cook cache) |
| Save slot JSON | **324 bytes** | `apps/wickhaven/project/.loomis/saves/save.continue.sav` after full ending save |
| Browser player bundle | **4.1 MB** total | `zig-out/wickhaven-web` including authored project, font, host, Luau VM, wasm |
| — `loomis_editor.wasm` | **1,767,587 bytes** | wasm32 ReleaseSmall build |
| — `luau_web.mjs` | **963,698 bytes** | Emscripten single-file Luau VM module |
| — content-hashed browser host | **146,910 bytes** | shared editor/standalone host script |
| — Lato font | **148,540 bytes** | SIL OFL host UI font |
| Native player executable | **3,378,104 bytes** | aarch64 SDL3/OpenGL/Luau build, stripped by ReleaseSmall |
| Headless smoke executable | **~20 MB** | ReleaseSafe + debug symbols (test/smoke tool, not shipped) |
| Comparable Slime Slasher web example | **1.8 MB** | existing `zig-out/slime-slasher-web` (different content scope/features; context only) |
| Headless standalone player smoke | **133 ms** end-to-end | wall time for init + player-mode boot + key/pause/save/move frames (`--player-smoke`) |
| Browser standalone boot | **403 ms** | Node host harness from page boot to player mode ready with fake WebGL/WebAudio/DOM; CPU-side only |
| Browser wasm linear memory | **13,041,664 bytes (~12.4 MiB)** | `state().wasmMemoryBytes` after player boot + save/continue |
| Browser CPU-side frame time | **avg 2.78 ms, p95 6.46 ms** over 65 frames | fake GL/WebAudio shim (no real rasterization or audio decode cost) |
| Authored runtime scene shell | 1 logical 320×192 Camera2D, persistent player/HUD/title/pause/ending/touch widgets, 48 pooled sprite entities | `scenes/game.scene` + generator; room tilemaps are 20×12 tiles with ground + foreground layers |

## Browser host smoke metrics (Node 24)

`node apps/wickhaven/tools/web_host_smoke.mjs zig-out/wickhaven-web` prints:

```text
METRIC web_boot_ms=403.1 wasm_memory_bytes=13041664 frame_avg_ms=2.78 frame_p95_ms=6.46 frames=65
METRIC profiler="frame 16.7ms avg 16.6 peak 16.7 | draws 0 meshes 0/0 tiles 0 | ... GL 4096 (4096) tex 4096 lights 8 ..."
```

The stub GL context intentionally does not submit real GPU work; `draws 0 / tiles 0` reflects
that the stub cannot validate the GPU draw path. Use the real browser/device run (FL-005) for
draw-call counts, Y-sort/batching timing, and room-load spikes.

## Save size and replay

The full-ending save is a flat 324-byte JSON object with version fields, inventory flags,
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
