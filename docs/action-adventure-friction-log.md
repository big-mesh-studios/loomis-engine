# Action-adventure demo friction log

Status: **active — Phase 0**

This log tracks engine, editor, host, and content-pipeline friction encountered while building
the *Wickhaven's Last Light* vertical slice
([`action-adventure-slice-spec.md`](action-adventure-slice-spec.md),
[`action-adventure-demo-plan.md`](action-adventure-demo-plan.md)). It enforces the plan's
**no-shortcuts rule**:

- Classify every gap as a **general engine/editor capability** (fix in engine/editor with
  tests) or a **project-specific game rule** (stays in project Luau).
- Temporary workarounds are allowed only to keep content moving while the real fix is
  designed. Each workaround gets an entry here and a `TODO(engine)` or `TODO(editor)` marker
  with an owner/issue link, and must be removed or explicitly deferred by a recorded decision
  before Phase 3 acceptance.
- Silent or undocumented workarounds fail acceptance. If the same workaround is needed twice
  or hurts authoring, treat it as an engine/editor finding.

## Entry format

| Field | Meaning |
| --- | --- |
| ID | `FL-001`, `FL-002`, ... |
| Date / phase | When found and which plan phase |
| Area | Room lifecycle, collision, Y-sort, animation, audio, save, modal input, editor authoring, host, pipeline, ... |
| Blocker | Concrete observed problem and minimal reproduction or project reference |
| Temporary workaround | What unblocked progress; include the `TODO(engine)`/`TODO(editor)` marker and owner/issue link |
| Classification | General engine/editor capability vs. project-specific Luau rule (with reasoning) |
| Planned real fix / backlog decision | General fix with test, or recorded decision to defer |
| Status | Open / resolved in engine-editor / workaround removed / deferred (decision link) |

## Entries

| ID | Date / phase | Area | Blocker | Temporary workaround | Classification | Planned real fix / backlog decision | Status |
| --- | --- | --- | --- | --- | --- | --- | --- |
| FL-001 | 2026-12-30 / Phase 0 | 2D rendering: pixel-perfect presentation (editor Play Here + standalone hosts) | No fixed logical-resolution / integer-scale presentation for 2D scenes. `camera2DViewProjection` stretches the camera bounds to the full render region using the region's aspect; textures are `NEAREST`, but at 1280×720 a 16px tile maps to 3.75px (uneven nearest pixel runs) and the 20-unit room is cropped. Editor viewport panes and arbitrary window sizes are not exact multiples of 320×192. See [`action-adventure-art-pipeline-spike.md`](action-adventure-art-pipeline-spike.md). | None in project code; resolved in engine, no shim left. | General engine/editor capability — every 2D pixel-art game needs a logical-resolution presentation policy; not a project rule. | **Resolved in engine/editor:** `render.Camera2D.logical_width`/`logical_height` (0 = off) render the 2D domain into a nearest-sampled logical-size target and present it at the largest centered integer scale with letterbox bars (`SceneRenderer.renderPixelPerfect2D`, `pixelPerfectPlacement`); RHI adds `createRenderTargetWithSampling(.nearest)` + `beginRenderTargetWithClear`. Editor Play Here and standalone `renderCamera` use it automatically; editor free-camera preview zeroes logical size so tile/screen picking stays exact. Unit tests cover placement/scale/letterbox/fallback; Wickhaven spike camera uses 320×192 and its scenario passes. Remaining: real-device/desktop visual confirmation (local headless SwiftShader context loss). | Resolved in engine/editor — visual device check pending. |
| FL-002 | 2026-12-30 / Phase 0 | 2D sprites: foot anchors / pivots | `render.Sprite` quads are centered on `Transform2D.position`; there is no anchor/pivot field. Feet-anchored characters and Y-sorting need manual half-height offsets (spike 16×24 hero placed at `y = feet_y + 0.75`; feet marker at `(4, 3)`). | None left; spike sprites migrated to the anchor field. | General engine capability — pivots/feet anchors apply to any 2D sprite game and affect authoring and Y-sorting; not a project-only rule. | **Resolved in engine:** `render.Sprite.anchor` added (normalized bottom-left `(0,0)` to top-right `(1,1)`, default center `0.5, 0.5`; feet anchor `0.5, 0`). Renderer offsets quad corners and culling radius from the anchor, component schema exposes the field, default-center preserves existing projects. Wickhaven hero frames now sit at feet y=3 with anchor `0.5, 0`; unit tests cover center/feet bounds. | Resolved in engine. |
| FL-003 | 2026-12-30 / Phase 1-2 | Named audio playback (engine host + editor/standalone hosts) | Named audio assets/calls had no host playback or channels; editor `ScriptRuntime` sound callback was a no-op and there was no music/SFX channel/fade API or editor/standalone audio adapter. | None left in editor hosts; standalone Wickhaven host still pending under FL-005. | General engine/host capability — named channels, loops/fades, and browser unlock are cross-game audio features. | **Resolved in engine/editor hosts:** `audio.Mixer` channel/fade manager; Luau `loomis.audio_play/stop/volume` (ABI 8) with host `SoundHost` callbacks; editor runtime decodes manifest WAVs and drives the mixer on native/headless/Android, web editor uses WebAudio asset/channel hooks with localStorage-independent lazy decode and first-gesture unlock; game uses named music/SFX calls; placeholder music converted to WAV (OGG still supported by `assetc` cook). `--cook` now packs all 16 sounds (4 textures, 16 sounds). | Resolved for editor/headless/web editor; standalone hosts under FL-005. |
| FL-004 | 2026-12-30 / Phase 1-2 | Durable save storage adapters (native/browser/Android) | `loomis.storage_write/read/clear` callbacks and the versioned JSON Continue schema worked in memory only; no durable browser/native/Android adapter was wired. | None left in editor hosts; standalone Wickhaven host pending under FL-005. | General host/engine capability — durable cross-platform save storage is required by any game and is not project logic. | **Resolved in engine/editor hosts:** native/headless/Android write atomic `<project>/.loomis/saves/<sanitized-key>.sav` files (temp + rename); browser editor uses `localStorage` via `loomis_host_storage_write/read/clear`; corrupt and unsupported format/content versions are rejected (`content/validate.luau` checks); fresh-process Continue verified reading the saved file. | Resolved for editor/headless/web editor; standalone hosts under FL-005. |
| FL-005 | 2026-12-30 / Phase 2-3 | Standalone Wickhaven hosts + device verification | The slice is playable through editor Play Here and headless scenarios, but no standalone Wickhaven native/web/Android host or build step exists yet, and real-device visual/touch/audio verification is pending (local headless Chromium loses WebGL context under SwiftShader). | Editor Play Here + headless project scenarios are the verified path. `TODO(host)` standalone runtime/build targets; `TODO(engine)` project multi-scene loader for standalone host. | Host/project delivery work with existing engine APIs; editor/headless validation already uses the shared runtime. | Build thin native/web standalone hosts reusing `PlaySession` + `ScriptRuntime` + room overlay + storage/sound adapters; add build steps, icons/version metadata, documented save paths, and real-device checks for touch/audio/orientation/resume. | Open. |
