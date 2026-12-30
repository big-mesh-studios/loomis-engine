# Wickhaven's Last Light — engine suitability review

Date: 2026-12-30
Status: **slice implemented with standalone hosts; real-device verification and profiling pending**

Companion to [`action-adventure-demo-plan.md`](action-adventure-demo-plan.md),
[`action-adventure-slice-spec.md`](action-adventure-slice-spec.md), and
[`action-adventure-friction-log.md`](action-adventure-friction-log.md).

## What was built

- **Engine/editor foundations:** pixel-perfect 320×192 logical rendering + integer letterboxing
  (`Camera2D.logical_width/logical_height`), sprite feet anchors (`render.Sprite.anchor`),
  Y-sorting (`render.Sprite.y_sort`) with foreground tile layers
  (`render.TilemapRenderer.foreground_layer_mask`), multi-document room overlay sync in
  `SceneRuntime`/`PlaySession`, `loomis.enter_room(room, entry)` + `room.entered`/`room.failed`
  events, text save-storage callbacks (`loomis.storage_write/read/clear`), and extra
  interact/item/pause input axes with editor keyboard forwarding.
- **Project Luau library:** `rules`, `lib/collision` (AABB vs generated layout grid),
  `lib/save` (versioned Continue JSON schema), `content/rooms` (12-room graph/content),
  `content/dialogue` (NPCs/signs/banners/ending), `content/validate` (door reciprocity,
  scene/layout checks, dialogue refs, reachability, critical content), and `game` controller.
- **Verticals-slice content:** Wickhaven + 3 field rooms + 8 Sunken Lantern dungeon rooms,
  generated tilemaps/scenes with foreground tree layers, persistent game shell with HUD/title/
  pause/ending panels and 48 pooled sprites, keyboard + touch controls, sword/shield/flares,
  crawler/wisp enemies, steam vents, chests/keys/rack/heart container, two-phase Snuffer boss,
  auto/manual save points, dialogue/heal/shield grants, ending credits.
- **Temporary original placeholders:** 16-color tile/hero/object sheets and synthesized
  music/SFX recorded in `apps/wickhaven/project/assets/CREDITS.md`, plus the placeholder
  Android launcher icon; final art/audio replacement remains post-slice production.
- **Standalone hosts:** explicit shared-runtime player mode (manifest root scene, full-window,
  editor chrome/input/shortcuts suppressed), browser host auto-start (`wickhaven-web`), native
  SDL3/OpenGL host (`wickhaven-native`), Android player init/APK packaging with metadata/icon
  (`wickhaven-android`), cooked pack (`wickhaven-cook`), and documented save locations.

## Verification available here

- `zig build test` passes (including Y-sort/pixel-perfect/anchor/overlay/session/storage
  tests and the web Luau ABI check).
- Headless project scenarios pass (12 scenarios via `loomis_editor_headless_smoke
  apps/wickhaven/project ... --scenarios`): pixel pipeline test, two-room lifecycle,
  title/new game, Pell dialogue + shield, pause/save, continue, content/room-link validation,
  key-driven diegetic door transfer, chest persistence across room re-entry, shield block +
  sword combat, two-phase boss/Everflame/ending flow, and dialogue movement blocking.
- Headless player-mode smoke (`--player-smoke`) passes in 133 ms: standalone runtime startup,
  full-window viewport, suppressed editor shell, keyboard input, movement, pause/save, and log
  output.
- Browser standalone host smoke (`apps/wickhaven/tools/web_host_smoke.mjs`) passes: boots the
  built wasm + Luau module + authored project through a stub DOM/WebGL/WebAudio shim and
  verifies player-mode boot, all scripts compiled, movement, localStorage save, fresh-reload
  Continue, and named looping music + one-shot SFX requests. A 12-scenario run with the cooked
  pack also passes.
- Native standalone host compiled/linked/ran with the latest shared runtime on Termux using the
  local SDL3 prefix (Bionic manual-link fallback), loading the project and starting the game
  shell; Android player core (`loomis_android_player_init`/clear-input exports) compiled into
  `libloomis_android_editor_core.a`.
- Initial profiling notes are recorded in [`action-adventure-profiling.md`](action-adventure-profiling.md).
- Existing Slime Slasher and editor project scenarios still pass; `zig build test` passes.
- Standalone web target verified working on the user's device; real GPU draw-call/Y-sort/
  room-load profiling can be read with the optional `?profile=1` overlay.
- Remaining hardware verification: desktop native window/audio, Android APK/touch/audio/
  orientation/resume, and deeper browser real-WebGL/WebAudio stress/quota checks.

## Friction findings (see friction log)

| ID | Finding | Outcome |
| --- | --- | --- |
| FL-001 | No logical-resolution/integer-scale 2D presentation | Resolved engine/editor: `Camera2D.logical_width/height` + nearest render target + integer letterbox blit; real-device visual check pending. |
| FL-002 | Sprites center-anchored, no feet pivot | Resolved engine: `render.Sprite.anchor` (bottom-left origin, default center, feet `0.5, 0`). |
| Room overlay clobbering | Re-syncing root doc on room swap overwrote runtime-mutated HUD/player fields | Fixed with `SceneRuntime.syncOverlay` (reconcile only room overlay, keep root entities untouched). |
| FL-003 | Named audio playback not wired in host/editor | Resolved in all hosts: engine `audio.Mixer` fades, `loomis.audio_play/stop/volume` ABI 8, WAV loading, SDL3 multi-channel mixing (native), OpenSL ES mixing (Android), WebAudio channel hooks + unlock (browser); game migrated to named calls; cooker packs 16 sounds. Real-device hardware check pending. |
| FL-004 | Save storage durable adapters | Resolved in all hosts: atomic native/Android `<project>/.loomis/saves/*.sav`, browser localStorage hooks, corrupt/unsupported-version rejection, fresh-process Continue and browser reload Continue verified; device quota/resume check pending. |
| FL-005 | Standalone builds / real-device verification | Hosts/builds implemented: runtime player mode, browser `LOOMIS_PLAYER_MODE` host, native SDL3/OpenGL host, Android player init/APK script with icon/version metadata, save paths documented; headless player and Node browser-host smokes pass. Real-device visual/touch/audio/orientation/focus checks pending (local headless Chromium loses WebGL context under SwiftShader). |
| Sprite clips | Animation started as project UV-frame toggling, not named engine clips | Resolved as shared Luau module: `lib/sprite_anim` named clips (frames/fps/loop/once/speed/completion) + UV rect helper, authored clip table in `content/animations`, hero clips wired, loop/once validation. Engine-side clip authoring UI remains a future editor refinement. |
| Campaign state model | Campaign/progress/save live in a Luau table serialized via versioned JSON over engine storage callbacks, not an ECS plain-data resource/snapshot | Deliberate slice decision under the plan's "Luau game layer" boundary; the save schema is host-independent and keyed only by stable IDs. Migrating authoritative campaign state to an ECS resource remains a future engine decision/backlog item. |

## Assessment

The engine is suitable for a room-based top-down action-adventure slice: the editor project,
room overlays, tile/foreground layers, Y-sorted sprites, modal UI, touch overlay, combat/boss
logic, persisted room progress, deterministic headless scenarios, and standalone
native/browser/Android player hosts all work through supported Loomis features and a project
Luau library. The shield/contact direction bug found during scenario work was a project Luau
enemy-spacing rule fixed in `game.luau` (Crawlers stop just outside contact range so the facing
check remains readable). Named audio and durable saves work in editor and standalone hosts.
Remaining work is real-device visual/touch/audio/orientation/focus verification and profiling
(FL-005), plus post-slice replacement of placeholder art/audio.
