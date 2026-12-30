# Wickhaven's Last Light — engine suitability review

Date: 2026-12-30
Status: **interim review — slice implemented in editor + headless; standalone/device items open**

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
  music/SFX recorded in `apps/wickhaven/project/assets/CREDITS.md`.

## Verification available here

- `zig build test` passes (including new Y-sort/pixel-perfect/anchor/overlay/session/storage
  tests and the web Luau ABI check).
- Headless project scenarios pass (`loomis_editor_headless_smoke apps/wickhaven/project ...
  --scenarios`): pixel pipeline test, two-room lifecycle, title/new game, Pell dialogue +
  shield, pause/save, continue, content/room-link validation, and key-driven diegetic door
  transfer.
- Existing Slime Slasher and editor project scenarios still pass.

## Friction findings (see friction log)

| ID | Finding | Outcome |
| --- | --- | --- |
| FL-001 | No logical-resolution/integer-scale 2D presentation | Resolved engine/editor: `Camera2D.logical_width/height` + nearest render target + integer letterbox blit; real-device visual check pending. |
| FL-002 | Sprites center-anchored, no feet pivot | Resolved engine: `render.Sprite.anchor` (bottom-left origin, default center, feet `0.5, 0`). |
| Room overlay clobbering | Re-syncing root doc on room swap overwrote runtime-mutated HUD/player fields | Fixed with `SceneRuntime.syncOverlay` (reconcile only room overlay, keep root entities untouched). |
| FL-003 | Named audio playback not wired in host/editor | Resolved for editor/headless/web editor: engine `audio.Mixer` fades, `loomis.audio_play/stop/volume` ABI 8, native/headless WAV loading, web WebAudio hooks + unlock; game migrated to named calls; cooker packs 16 sounds. Standalone host reuses via FL-005. |
| FL-004 | Save storage durable adapters | Resolved for editor/headless/web editor: atomic native/Android `<project>/.loomis/saves/*.sav` files, browser localStorage hooks, corrupt/unsupported-version rejection checks, fresh-process durable Continue verified. Standalone host reuses via FL-005. |
| FL-005 | Standalone builds / real-device verification | Open: editor Play Here + headless only; no standalone Wickhaven host/native/web/Android build yet; local headless Chromium loses WebGL context under SwiftShader. |
| Sprite clips | Animation started as project UV-frame toggling, not named engine clips | Resolved as shared Luau module: `lib/sprite_anim` named clips (frames/fps/loop/once/speed/completion) + UV rect helper, authored clip table in `content/animations`, hero clips wired, loop/once validation. Engine-side clip authoring UI remains a future editor refinement. |
| Campaign state model | Campaign/progress/save live in a Luau table serialized via versioned JSON over engine storage callbacks, not an ECS plain-data resource/snapshot | Deliberate slice decision under the plan's "Luau game layer" boundary; the save schema is host-independent and keyed only by stable IDs. Migrating authoritative campaign state to an ECS resource remains a future engine decision/backlog item. |

## Assessment

The engine is suitable for a room-based top-down action-adventure slice: the editor project,
room overlays, tile/foreground layers, Y-sorted sprites, modal UI, touch overlay, combat/boss
logic, persisted room progress, and headless deterministic scenarios all work through supported
Loomis features and a project Luau library. The main remaining suitability blocker is delivery-platform work rather than gameplay
architecture: standalone Wickhaven host builds and real-device visual/touch/audio verification
plus profiling (FL-005). Named audio and durable save storage now work in the editor (native,
headless, and web editor) and are ready for the standalone host to reuse.
