# Loomis ECS UI components and RmlUi removal plan

Status: proposed. No implementation has started. This plan makes the editor chrome and game
HUDs use the same plain-data ECS UI components, renderer, and input path, then removes RmlUi
from the engine and editor builds.

Related documents:

- [`docs/adr/0006-authoritative-game-state-in-ecs.md`](adr/0006-authoritative-game-state-in-ecs.md)
  governs what is simulation state and what is derived presentation state.
- [`docs/PLAN.md`](PLAN.md) records the no-DOM editor and UI-toolkit direction.
- [`docs/editor-2d-plan.md`](editor-2d-plan.md) and
  [`docs/editor-authoring-flow-plan.md`](editor-authoring-flow-plan.md) describe editor behavior
  that must keep working through the migration.

## Goal

1. Provide a small, engine-owned UI component vocabulary for HUDs and editor chrome.
2. Keep authoritative HUD state in the simulation ECS, while editor chrome state stays
   transient and derived from the editor model.
3. Replace the RmlUi-backed editor shell with the same UI components and renderer.
4. Remove RmlUi from native, wasm, Android, headless, bootstrap, build scripts, CI, and docs.
   Remove FreeType too once the engine font pipeline no longer needs it.

This is not a reimplementation of RmlUi. There will be no HTML/RML parser, CSS selector or
cascade engine, DOM, animation system, or general-purpose UI framework. Only the subset the
Loomis editor uses today, plus what a modest script-driven game HUD needs, is in scope.

## Constraints

- **One component vocabulary, two lifetimes.** A game HUD lives on entities in the simulation
  world and is snapshotted. Editor chrome lives in a separate, non-snapshotted editor UI world
  and is rebuilt from editor view state. Both worlds register the same `ui.*` components and
  run the same layout, input, and draw systems.
- **Plain data only.** UI components contain numbers, booleans, enums, fixed-size arrays,
  fixed-capacity inline strings, and stable asset/handle IDs. They never own slices, pointers,
  or heap allocations. Layout rectangles, glyph runs, focus/hover state, scroll offsets,
  caret/selection, IME preedit, and GPU handles are derived runtime state.
- **Commands at the boundary.** Editor widget actions go through the existing Zig-owned
  editor action/command path; widgets never mutate `EditorState` or the authored document
  directly. Game UI actions emit events into the simulation at a defined step phase so
  scripts change authoritative components through normal ECS commands, preserving
  play/undo/fork and future rollback behavior.
- **One renderer.** UI uses the shared GL3/WebGL2/GLES RHI (`src/render/rhi.zig`,
  `src/render/gl_api.zig`), not a toolkit-owned GL backend. Chrome can draw over the scene
  without clearing, and game HUD drawing is clipped to the game viewport region.
- **Event-driven redraw.** Editing does not introduce an idle redraw loop. Structural UI
  changes, animations/presentation timers, and play mode remain the only redraw sources.

## What the current editor actually uses

`apps/editor/src/editor_ui.cpp` contains the RML document, inline CSS, widget event handlers,
custom render interface, text input/IME/clipboard bridge, and the retained C ABI consumed by
`apps/editor/src/runtime.zig`. The migration surface is:

| Area | Current use to replace |
| --- | --- |
| Tree and containers | `div`, `span`, `button`, `label`, `img`, `aside`, `section`; nested panels, tabs, rows, lists, and overlays. |
| Layout | Row/column flex, gap, flex shorthand, fixed/percentage sizing, padding/margin, absolute/fixed positioning, insets, z-index, box sizing, overflow/scroll containers. |
| Paint | Solid/rgba colors, borders, corner radii, opacity, background images, selected/disabled/hover/focus appearance. |
| Typography | Font family/size, line height, wrapping, alignment, muted/status text, monospace-ish fields. |
| Widgets | Buttons and tab buttons, text fields, checkboxes, range slider, scrollable lists, draggable splitters, mobile drawer/tabs. |
| Interaction | Click/change, pointer move/down/up/leave, wheel, touch scroll, keyboard focus/tab/activate/cancel, blur, commit on Enter/blur. |
| Text editing | UTF-8 text input, selection, caret, copy/paste clipboard, IME preedit/commit/cancel, hidden-input coordination on web/Android. |
| Dynamic content | `SetInnerRML`, `SetClass`, `SetProperty`, `SetValue`, generated rows, selection/highlight changes, status/profiler text. |
| Virtualized lists | Scene tree, definitions, scripts, and palette rows created for the visible scroll window using layout/scroll queries. |
| Images | Tile atlas previews and 16-mask auto-tile previews generated from tile assets, reference image overlay, plus ordinary image textures. |
| Presentation | High-DPI ratio scaling, transparent chrome over the RHI viewport, viewport element rectangle, and a headless no-op render path. |

RmlUi is not the only dependency involved. `build.zig`, `tools/build_native_deps.sh`,
`tools/build_web_deps.sh`, `tools/build_android_deps.sh`, `tools/build_android.sh`,
`tools/build_headless_smoke.sh`, `bootstrap.sh`, `build.sh`, and the workflows in
`.github/workflows` also build/link RmlUi and FreeType. The editor host plumbing is spread
across `apps/editor/src/main_native.zig`, `apps/editor/src/main_web.zig`,
`apps/editor/web/host.js`, `apps/editor/web/index.html`, `platform/android/editor_main.zig`,
and `apps/editor/src/main_headless_smoke.zig`. Existing smoke coverage in
`apps/editor/src/smoke.zig` depends heavily on element IDs and current interaction behavior.

## Target architecture

### 1. Worlds and ownership

**Simulation UI.** HUD entities are ordinary entities in the game `World`, marked by UI
components. A UI tree root carries a `ui.Root`; parent/child relations use the existing ECS
hierarchy. The scene runtime registers the UI components, the authoring schema exposes them,
and snapshots include them by value. UI components are therefore editable in the scene
document/inspector and can be scripted through the ECS/scripting API. A visual HUD designer is
not required for the first release.

**Editor UI.** `EditorState` and other editor/project models remain the authority for editor
data. A transient editor UI world (or equivalent UI-tree host backed by the same component
structs and systems) holds chrome nodes built from a view model of those models. It is never
included in game snapshots or play forks. Focus, edited field buffers, hover, splitter drags,
scroll offsets, and IME state live in the editor UI host, not in `EditorState`.

The renderer accepts one or more UI trees with a target viewport rectangle and logical-to-
physical scale. In play/play-here, game HUD nodes draw inside the game viewport first; editor
chrome draws in the surrounding/overlapping chrome pass. Input routing checks editor chrome
first, then viewport/game input, so the two worlds never share focus.

### 2. Proposed UI components

Names are proposed and should be finalized with tests before implementation. Start small and
grow only against the feature checklist:

- `ui.Root` — root marker, viewport anchoring/scale, optional theme reference.
- `ui.Layout` — display/flex direction/wrap, justification/alignment, width/height and
  min/max sizing modes, flex grow/shrink/basis, margin/padding/gap, absolute/fixed/relative
  position with insets, z-index, box sizing, overflow, visibility and opacity.
- `ui.Style` — background color, border color/width, corner radius, and the small set of
  draw properties needed by current panels. Theme presets provide role/state styling; there
  is no textual stylesheet or selector cascade.
- `ui.Text` — fixed-capacity inline UTF-8 text (or a stable text-asset ID for longer/localized
  strings), font asset ID, pixel size, line height, color, alignment, wrapping, and overflow
  behavior. Dynamic HUD strings are written through ECS/script APIs and are snapshotted with
  the component. Truncation is explicit and diagnosed.
- `ui.Image` — texture ID, tint, source UV rectangle, and fit/stretch mode. Tile/mask preview
  textures are resolved through an engine texture provider keyed by tile asset and generation.
- `ui.Button` — disabled/selected/toggle state for button and tab-like controls.
- `ui.Toggle` — checkbox state (`checked`, `disabled`).
- `ui.Range` — slider value, min, max, step, disabled.
- `ui.TextInput` — bounded UTF-8 value, placeholder, disabled/read-only state, and input
  kind (plain text/numeric). Uncommitted edit buffers and selection stay transient at runtime.
- `ui.Scroll` — axis/configuration for overflow scrolling. Scroll offsets are transient
  presentation state; a game that needs persistent scroll state owns that in its own
  component/script.

Inline text capacity is selected from the longest editor labels/status states and a small HUD
allowance. It must be verified at authoring/load time; it never turns into hidden heap data
inside a component.

Derived per-node runtime data includes resolved style/computed layout rectangle, clip
rectangle, text lines/glyph runs, scroll extents, hover/focus/active IDs, pointer capture,
selection/caret, IME composition, and atlas/draw handles. Rebuilding these from component
state must produce identical layout and draw output; only the authoritative component fields
go into snapshots.

### 3. Layout and editing flow

Before finalizing `ui.Layout` and its sizing/positioning fields, investigate Bevy UI for
inspiration and borrow vocabulary rather than code where it fits the small scope here:
responsive length/percentage units (logical pixels, percent of parent, viewport-relative
width/height/min/max), flex direction/grow/shrink/basis/alignment, absolute placement with
edge insets, and normalized anchor positioning so controls like a bottom-right HUD button
reflow automatically as the viewport or DPR changes. Decide which subset earns its keep
against the feature checklist; do not pull in a general layout engine or CSS model.

The UI host has deterministic headless layout: measure children bottom-up, arrange
top-down, resolve absolute/fixed offsets and scroll containers, then produce hit rectangles
and a draw list. Start with layout of dirty trees rather than adding an incremental cache
before profiling shows a need. Change ticks/invalidation can avoid relayout while idle.

Editor chrome flow:

```text
EditorState / session / script / tile view data
        -> editor view-model builder
        -> transient UI world components
        -> layout + input + draw systems
        -> host/renderer

widget input -> UI action/event -> editor action dispatch -> EditorState command/undo/change
```

Stable editor node keys identify controls across rebuilds so a focused text field keeps its
caret/selection while the surrounding tree is patched. Editor UI test/debug lookups
(`debugUiRect`, `scrollUiElementIntoView`, and smoke selectors) use a key-to-entity table in
the editor UI host; element IDs do not become general-purpose UI strings or DOM emulation.
Exact element IDs used by current smoke tests are preserved during migration or replaced by
explicit test updates once behavior is covered elsewhere.

Virtualized lists remain a host/view-model concern: given the scroll viewport and row size,
the editor builder creates only the visible row entities. The shared UI system supplies
scroll measurement/input and then lays out whichever rows exist; it does not mutate the
simulation world to virtualize game content.

### 4. Rendering, fonts, and generated textures

Extend the shared RHI and replace the placeholder `src/render/ui.zig` path with a UI batch
renderer:

- Scissor/clip rectangles through `gl_api.zig`/`rhi.zig`, with state save/restore and optional
  linear texture sampling.
- A UI shader/batch path for solid and rounded/bordered rectangles, textured image quads,
  and glyph atlas quads, with straight/premultiplied alpha handled consistently. Use scissor
  for rectangular clipping; use shader/SDF shapes for radius/border rather than depending on
  RmlUi's stencil renderer. Add stencil only if a real non-rectangular clip requirement
  appears.
- Overlay rendering that does not clear the scene, preserves the scene viewport, and can be
  restricted to a viewport rectangle. Existing `beginOverlay`/`beginFrameRegion` are the
  starting points.
- Logical-pixel layout with physical-pixel rasterization at the current DPR. Rendering,
  input coordinates, viewport rectangles, and text atlases all use the same scale contract.

Fonts move behind an engine `FontProvider`/`FontAtlas` boundary instead of RmlUi's FreeType
backend. It decodes UTF-8, measures and rasterizes glyphs into cached atlas pages keyed by
font/pixel size/glyph, supports kerning when present in the font asset, and handles line
wrapping, line height, caret/selection rectangles, and IME preedit display. Initial scope is
the font assets used today (including `apps/editor/assets/LatoLatin-Regular.ttf`) and Unicode
input covered by those glyphs; complex script shaping is a later feature, not a reason to
copy a browser layout engine.

To keep the build self-contained, vendor a small TrueType rasterizer behind that boundary
(for example a single-header rasterizer selected in a short implementation decision) rather
than requiring system FreeType. The UI code must not depend on FreeType types; a temporary
FreeType bridge is acceptable only if needed to de-risk phases, and has a removal task.
Font assets need a normal engine asset path/manifest entry and a built-in editor font on
native, web, and Android.

Tile previews and 16-mask previews are generated by an engine UI texture provider/cache that
uses already-loaded tile atlas data and invalidates on generation changes. This replaces the
custom `loomis-tile:`/`loomis-mask:` RmlUi render-interface URLs.

### 5. Input, text editing, and commands

One platform-neutral UI input controller owns:

- Pointer hit testing through layout/clip/z order, hover, press/capture, click/change,
  wheel, and touch scroll.
- Focus traversal and activation, plus keyboard key/character input with modifier bits.
- A UTF-8 text editor with caret/selection, clipboard copy/cut/paste, and IME preedit,
  commit, and cancel. Platform hosts continue to own hidden input fields, SDL text editing,
  and Android IME show/hide, but forward events to this controller instead of RmlUi.
- Redraw scheduling/input capture so pointer and text input callbacks work on native, web,
  and Android with high-DPI coordinates.

Editor text fields keep the current commit semantics: editing is local until Enter/blur,
then a semantic action applies the value and records undo. The new controller never calls
editor mutation code from inside layout or rendering.

## Proposed module placement

New code should live behind clear boundaries so later removal is mechanical:

- `src/ui/components.zig` — plain-data UI components and reflection metadata.
- `src/ui/layout.zig` — tree traversal, measure/arrange, scroll extents, hit shapes.
- `src/ui/input.zig` — focus, pointer/keyboard routing, text editing/IME/clipboard state.
- `src/ui/text.zig` — font atlas, measurement, wrapping, glyph runs (with RHI texture upload).
- `src/ui/renderer.zig` (extending/replacing `src/render/ui.zig`) — UI draw-list extraction
  and batching through RHI.
- `src/ui/world.zig` — helper for registering/driving a UI tree on a `World`, shared by the
  simulation and transient editor worlds.
- `apps/editor/src/editor_ui.zig` — new Zig editor chrome builder, view-model sync, and
  action mapping. It replaces the C++ facade, not `EditorState`/history/commands.

UI components register in `src/scene_runtime.zig` (for simulation worlds) and in the editor
UI world; authoring metadata is added to `src/editor/component_schema.zig` where fields are
editable. Scripting/type generation follows the same component reflection path as other
plain-data components. Snapshot tests verify `src/ecs/snapshot.zig` includes simulation UI
and excludes editor UI.

## Milestones

Each milestone leaves the existing editor shippable. RmlUi stays until the new editor shell
is complete.

### 0. Freeze the checklist and baseline

- Turn the feature table above into an explicit checklist cross-referenced to the current
  `editor_ui.cpp` widgets/CSS and `apps/editor/src/smoke.zig` cases.
- Record baseline headless smoke results and the element IDs currently queried by runtime and
  smoke tests.
- Confirm which host surfaces and build scripts touch RmlUi/FreeType (the list below).

Exit: every current RmlUi feature and editor interaction has a target component/system or an
explicit justified drop.

### 1. Plain-data UI components, world helper, and headless layout

- Add the initial `ui.*` components with reflection and plain-data tests, plus registration
  and snapshot round-trip tests.
- Implement deterministic layout, scrolling geometry, hit testing, z-order, and a test font
  metrics provider; add the transient editor UI world helper.
- Verify derived layout can be discarded and rebuilt identically after snapshot restore.

Exit: headless tests cover flex/column/row, gaps, fixed/percentage sizing, absolute/fixed
positioning, borders/padding, overflow/scroll, clipping, and hit testing. No rendering or
platform dependency is required.

### 2. RHI UI rendering and text/font pipeline

- Add RHI sampler/scissor/clip support and the UI batch/shader path; implement overlay draw
  without clearing, viewport-region drawing, DPR scaling, and draw-list extraction.
- Implement font asset loading, the `FontProvider`/`FontAtlas` cache with a self-contained
  TrueType rasterizer, UTF-8 text measurement/wrapping/glyph rendering, and the tile/mask
  texture cache.
- Prove the pipeline on native and web in a small non-editor test HUD, including crisp text
  at multiple DPRs, rounded/bordered panels, images, and clipping.

Exit: the test HUD renders on native and browser through the shared RHI with no RmlUi types
or GL backends. Layout and draw-list tests are headless; native/web smoke verifies pixels/state
and asset loading.

### 3. Widgets, input, and text editing

- Implement button/tab, toggle, range, text input, scroll view, splitter drag, focus
  navigation, hover/active/disabled/selected states, and generic action/event emission.
- Implement the platform-neutral text editor/input controller: caret/selection, clipboard,
  IME preedit/commit/cancel, touch scroll, high-DPI pointer mapping, and event-driven redraw.
- Wire native, web, and Android platform adapters to the new controller without RmlUi.

Exit: headless interaction tests cover all widget behaviors and event order. Native and web
smoke cover keyboard/clipboard/IME, DPR, touch scroll, and confirm no idle redraws.

### 4. Game HUD components and scripting

- Register UI components for simulation worlds, expose them through authoring schema,
  scripts/typings, and scene serialization; add a `ui.Root` screen-space pass after the game
  scene, clipped to the game viewport.
- Route play-mode HUD input through simulation-safe events so scripts update HUD components;
  verify snapshots/restores, play forks, and deterministic ordering include only authoritative
  UI component data, not derived layout/input state.
- Add a small sample HUD (text plus buttons/range/value display) and tests for rebuild after
  restore/fork.

Exit: a user game can create and drive HUD entities with ECS components/scripts, and the HUD
survives fork/snapshot/restore without relying on editor state or cached layout.

### 5. New Zig editor shell behind a backend switch

Build `apps/editor/src/editor_ui.zig` from `EditorState`/session/script/tile view data into
the transient UI world. The old RmlUi shell remains selectable until the end of this
milestone. Add controls in vertical slices, with the new shell running behind a build/runtime
switch for headless comparison:

- **5a — Shell:** top bar, status strip, panel tabs, resizable split panels, mobile drawer and
  tabs, play/play-here controls, status/profiler text, toolbar states.
- **5b — Lists and authoring:** scene list and scene tree, definitions/scripts panels,
  generated component/field inspector, model/terrain/SDF/voxel/tilemap fields, selection and
  disabled/error states; visible-row virtualization.
- **5c — 2D authoring and images:** tileset/tilemap palette, auto-tile strip/grid, tile/mask
  preview textures, tile layer controls, reference image overlay.
- **5d — Input and polish:** all text commit/blur semantics, keyboard/focus traversal,
  clipboard/IME, touch/mobile behavior, tooltips/empty states, and debug rect/scroll queries.

Preserve behavior and fixes accumulated in the C++ shell; do not reintroduce direct widget
mutation of editor models. Actions call the same editor command/state operations the current
command poller invokes.

Exit: the new shell matches the feature checklist and passes the headless smoke suite plus
native/web/Android interaction checks. Element IDs used by tests are provided by the editor
UI test registry or replaced by equivalent assertions.

### 6. Cut over and remove RmlUi

- Make the Zig shell the only default editor UI. Delete `editor_ui.cpp`, its C ABI and all
  `loomis_ui_*` externs/calls in `apps/editor/src/runtime.zig`, RmlUi native/web/Android host
  plumbing, and RmlUi/FreeType build/link flags.
- Remove RmlUi/FreeType dependency versions and prerequisite checks, old cache entries, and
  the `spikes/rmlui/` evaluation targets/artifacts once nothing references them.
- Update `apps/editor/web/host.js` and `index.html` so only the Zig/WebGL2 host, input bridge,
  and engine-driven UI remain; keep hidden-input/IME/clipboard integration and remove the
  Emscripten UI module import/proxies.
- Update `build.zig`, `bootstrap.sh`, `build.sh`, `tools/build_*`, `tools/deps.env`, CI
  workflows, and README/editor docs. Add a repository/build guard for RmlUi/FreeType leftovers
  (historical plan docs excluded).
- Remove FreeType when the self-contained font provider is in use and all targets, including
  Android, load the built-in/project fonts without it.

Exit: clean bootstrap/builds for headless, native, web, and Android succeed without RmlUi
(nor FreeType if removed), all smokes pass, and searches/build outputs contain no RmlUi
dependency.

## Verification

- **Component/snapshot tests:** plain-data checks, reflection/catalogue agreement,
  snapshot encode/decode, restore/fork rebuild of layout, and proof editor UI is not in game
  snapshots.
- **Layout/text tests:** deterministic golden cases for sizing, flex, absolute positioning,
  clipping/scrolling, wrapping, UTF-8, truncation, DPR-selected raster sizes, and virtualized
  index-to-row windows.
- **Input tests:** z/clip hit testing, pointer capture, wheel/touch scroll, focus traversal,
  commit on Enter/blur, disabled/selected states, clipboard, selection/caret movement, and
  IME preedit/commit/cancel.
- **Rendering checks:** headless draw-list assertions plus native/web smoke on the shared
  canvas, including overlay-without-clear, viewport clipping, transparency, and a scene
  frame around UI.
- **Editor behavior:** keep the existing smoke scenarios working through porting: node
  creation/selection/transforms, inspector/component editing, tileset/tilemap authoring,
  undo/redo/dirty state, reference image, scripts, play/play-here, status/profiler, mobile
  layout/drawer, DPR, clipboard, and IME.
- **Performance/cleanliness:** preserve event-driven redraw, no per-frame allocation in the
  steady UI path, bounded font atlases, and measure layout/draw cost in the existing
  profiler before adding incremental complexity.

## Main risks and mitigations

- **Scope creep toward a general UI toolkit.** Keep the feature checklist and non-goals in
  this document; reject selectors, DOM APIs, and unused effects unless a concrete editor/HUD
  requirement adds them.
- **Text quality and international input.** Font atlas/layout differences are the least
  mechanical part. Put all font behavior behind `FontProvider`, test real IME and clipboard
  paths on native/web/Android, and keep complex shaping/fallback fonts explicitly scoped out
  until needed.
- **Editor regression during a long port.** Build the new shell behind a switch, port by
  panel/behavior, and keep the old shell shippable until every smoke scenario is covered.
- **GL state conflicts or dual-toolkit rendering.** Render only one editor chrome backend at
  a time; give the UI renderer explicit viewport/clip/state save/restore and test it over a
  real RHI scene frame.
- **State leaking across ADR 0006 boundaries.** Separate worlds, snapshot tests, and the
  rule that derived presentation state is rebuilt make leaks testable. Never put focus,
  caret, scroll, or layout caches in simulation components/resources.
- **Incomplete dependency cleanup.** Treat removal as a grep-and-clean-build checklist across
  every target; the final CI check must start from an empty dependency prefix, not reuse a
  developer cache.

## Progress log

- 2026-12-23: Plan written. Investigation complete; implementation not started.
- 2026-12-23: Paused before implementation to investigate Bevy UI layout/sizing for
  inspiration (responsive units, flex/absolute placement, normalized anchors).
