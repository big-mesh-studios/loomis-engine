# Loomis editor: authoring-flow plan

Status: active implementation plan. Phases 1–6 are implemented (multi-selection, tree/clipboard
operations, snapping/grid, command palette/shortcuts, autosave recovery, asset palette/placement,
shared project validation, prefabs/overrides, typed data assets, and project smoke scenarios).
This plan turns the current editor shell into a tight loop from an idea to a playable, correct
scene. It builds on the existing command-driven document, reflected ECS components, forked play
world, and script hot reload.
The 2D tile workflow remains owned by [`editor-2d-plan.md`](editor-2d-plan.md); this plan covers
the shared authoring features it and 3D scenes both need.

## Target loop

A creator should be able to open a project, assemble a scene, attach reusable behavior, tune it
without editing code, run the relevant part of the scene, inspect and correct a problem while it
runs, and save with confidence. Each step should be reachable by mouse, keyboard, and touch
where that step applies to mobile.

Work is ordered so each phase makes the next one cheaper:

1. Generate the inspector from component metadata.
2. Let scripts declare authoring parameters (behaviors).
3. Make Play a debugging loop.
4. Improve everyday scene editing and placement.
5. Add prefabs and overrides.
6. Add project validation, data assets, and broader project testing tools.

## Principles

- **The document is authoritative.** Runtime and play state never leak into a scene implicitly.
  Applying a runtime value back is an explicit, undoable command.
- **Schemas are the source of truth.** Component fields, behavior parameters, and data assets
  generate editor UI and validation from one declaration. Do not add another hand-written panel
  for each runtime feature.
- **Every edit is a semantic command.** Add, remove, reset, multi-edit, duplicate, reparent, and
  apply-back go through the existing history path and have useful undo labels.
- **Editing stays responsive.** Keep command-driven edits and event-driven redraw; no idle
  redraw and no continuous frame loop outside Play.
- **Touch is a first-class input.** Actions that use hover, right-click, or modifier keys need a
  long-press, drawer, or visible-button equivalent.
- **Missing content is preserved and diagnosed.** Unknown components, scripts, parameters, and
  prefabs survive load/save until the user resolves them; the editor never silently drops data.

## Deliberate non-goals

These are useful products, but they do not need to block the authoring loop:

- an embedded Luau code editor (external IDE launch, diagnostics, and generated typings already
  cover this);
- a visual scripting graph;
- a general-purpose digital asset manager;
- a full UI designer for runtime HUDs;
- collaborative editing or a server-backed project store.

---

## Phase 1: Schema-driven inspector and behavior parameters

The two halves ship together: generic component editing provides the UI that script-defined
behaviors reuse.

### 1a. Add Component and generated fields

**Goal:** Every authorable runtime component can be added, inspected, reset, and removed without
a dedicated editor button.

- Build a component catalogue from registered component schemas. Mark which components are
  authorable, which are required by a node kind, and which have dependencies or companions.
- Add a searchable **Add Component** picker grouped by category. `+ Cube`, `+ Terrain`, `+ Tile`,
  and similar shortcuts may remain as presets, but all of them use the same add path.
- Inspector rows are generated from field reflection: booleans, numbers, strings, enums,
  vectors, colors, and asset references. Metadata may declare a label, group, unit, range,
  step, or enum choices; reflection provides the fallback.
- Provide **Reset to default** and **Remove component**. Required components and components
  required by another present component cannot be removed until the dependency is removed.
- Commit each edit once on Enter or focus loss. Use drag-to-scrub for unbounded numbers and
  sliders only where a declared range makes them meaningful. Vector rows stay compact and
  preserve component order.
- Leave the inspector ready for mixed values when several nodes are selected; multi-selection
  itself arrives in Phase 3.

**Acceptance**

- An optional component with no dedicated toolbar button can be added, edited, reset, removed,
  undone, and redone.
- Removing a required or depended-on component is refused with a clear reason.
- Existing node-specific inspector sections and all current smokes keep working.
- The component catalogue, not a second list in the UI, determines what can be added.

### 1b. Script-declared behaviors

**Goal:** A reusable script can expose the values a designer should tune, and the editor shows
those values as a component on each node.

A script declares a behavior name, stable parameter IDs, types, defaults, and optional
constraints next to its lifecycle functions:

```lua
return loomis.behavior {
  name = "Pickup",
  params = {
    amount = { type = "number", default = 1, min = 0, step = 1 },
    sound = { type = "sound" },
  },
  start = function(self) ... end,
  update = function(self, dt) ... end,
}
```

- Start with number, boolean, string, enum, and asset parameters (sound, texture, mesh, model,
  and script where useful). Add vectors and colors once their widgets exist in the generic
  inspector.
- Validate declarations when scripts load: duplicate parameter IDs, bad defaults, impossible
  ranges, and unknown types produce diagnostics without replacing the last working declaration.
- Attach and detach a behavior through Add Component. Store its identity, explicit parameter
  values, and any behavior-owned authored data in the scene document. Runtime state, closures,
  and coroutine state are never serialized.
- Absent values mean "use the default", so changing a default updates instances that did not
  override it. Only explicit overrides need to be stored.
- Give parameter values the same override/reset semantics as component fields. Hot reload
  preserves them, updates validation, and flags removed or type-changed parameters instead of
  deleting them. Values for temporarily missing scripts are retained.
- A missing script or behavior is an unresolved component: shown in the inspector with a
  diagnostic and kept intact through save/reload.
- Treat the exported declaration and node data as a public contract. Bump the scene format with
  backward reading and record stable identity rules before shipping, including what happens
  when a script file is renamed.
- Extend generated Luau typings so scripts and tools can see their own parameter declarations.

**Acceptance**

- Attach `Pickup` to a node, tune `amount` and `sound` in the inspector, duplicate the node with
  different values, save, reload, and play with those values.
- Editing only the script's default updates non-overridden instances; an explicit override
  survives both saves and hot reload.
- A declaration error or missing script leaves the node and its stored values intact and
  reports a useful diagnostic.
- No handwritten inspector code is needed for a new behavior.

### Phase 1 vertical slice

Place a coin, attach `Pickup`, tune its value, duplicate it with a different value, and play the
scene with both values taking effect. This proves the generic inspector, declaration bridge,
serialization, and runtime consumption before adding more types or widgets.

---

## Phase 2: Play as a debugging loop

**Goal:** Running the scene explains what is happening and lets the creator correct it without
losing their place.

The forked `PlaySession` and state-preserving hot reload are the base. Keep normal Play and add
faster ways into the same runtime rather than a second play implementation.

### Starting and controlling a run

- **Play Here** runs the whole scene with the selected camera as the play camera and selects the
  corresponding runtime entity for inspection. It changes neither the authored active camera
  nor gameplay state. A later start-marker or player-spawn feature is separate from this.
- Add pause/resume, single-step, slow motion, and restart. Pausing stops simulation time and
  script timers together; single-step advances one explicit simulation step. Inspector edits
  and hot reload remain available while paused.
- Keep a clear PLAYING / PAUSED state in the viewport and disable gameplay input while paused,
  apart from explicit step/control actions.
- Preserve the current selection, camera, and inspector across play start, stop, and valid hot
  reload whenever the entity still exists.

### Inspecting a live entity

- Click a runtime entity in the paused or running viewport to select it. Resolve authored nodes
  to runtime entities through their stable addresses; runtime-spawned entities are selectable
  too and are labelled as runtime-only.
- Show a read-only runtime view of its components, behavior parameters, and hierarchy. This is
  live data, visibly separate from authored state.
- Show attached script diagnostics and logs filtered to the selected node. Clicking an error
  opens the script in the configured external editor where supported, with Copy Path as the
  fallback.
- Offer an optional **Pause on script error** setting. Do not attempt to reflect arbitrary Luau
  locals; script-visible values are params, components, and explicit debug output.

### Applying corrections

- Allow behavior parameter and component field edits in the play inspector to change the
  running world for experimentation.
- Add an explicit **Apply to scene** action for compatible authored fields. It copies only the
  selected values into the authored document as one undoable edit and marks the scene dirty.
  Runtime-only fields, spawned entities, and transient state are never candidates.
- Stopping Play still discards the fork. If apply-back left a scene change, it remains as a
  normal undoable document edit.

**Acceptance**

- Pause, inspect a pickup's live values, hot reload its script while paused, step, and see the
  new behavior without restarting.
- A script error identifies the node and script, and Pause on script error leaves the world
  available for inspection.
- Apply to scene produces exactly the chosen authored changes; stopping without applying leaves
  the document unchanged.
- Play Here never modifies the authored camera choice.

---

## Phase 3: Everyday editing speed

**Goal:** Building and rearranging a level is quick with both a pointer and touch.

### Selection and transforms

- Support multi-selection with a primary node, additive/toggle selection in the tree and
  viewport, and box selection in 2D and 3D.
- Show common inspector values across a selection and display mixed values honestly. Editing a
  shared field applies one command to all eligible nodes.
- Transform around a predictable pivot (primary node or selection center), with world/local
  space for Move/Rotate/Scale. One drag or field commit is one history entry.
- Add align and distribute commands for the relevant axes.

### Tree and clipboard operations

- Duplicate, cut, copy, and paste nodes, including between scenes. Duplicates receive new
  persistent IDs while internal parent/child and other node references are remapped to the new
  copies. Pasted content becomes one undoable edit.
- Drag to reparent and to reorder among siblings, using the existing cycle checks. Dropping on
  an expanded parent appends a child; make the before/inside/after target clear.
- Add independent visibility and edit-lock toggles. Lock prevents viewport and transform edits
  but does not hide the node or change runtime visibility.
- Add tree search/filter with a clear way to return to the full hierarchy. Add plain transform
  groups only if a real need appears beyond hierarchy; tags and layers remain component data,
  not tree folders.
- Provide visible touch equivalents, especially long-press context actions and drawers for
  multi-selection operations.

### Snapping, discovery, and recovery

- Add toggleable move, rotation, and scale snapping with editable increments and a visible grid
  in the 2D and 3D editors. A held modifier or clearly visible toggle temporarily disables
  snapping; touch has a persistent toggle.
- Add a command palette and a simple shortcut reference. Bind platform-appropriate primary
  modifiers and avoid stealing text-entry keys while a field is focused.
- Autosave a recovery copy without changing the saved project or the undo stack. Recover after
  a crash or unusable browser state, and keep explicit save separate from recovery. Restoring a
  recovery copy is a normal document load and reports when it differs from the saved file.

**Acceptance**

- Multi-select, transform, duplicate, reparent, lock, snap, and undo/redo behave consistently in
  both the tree and viewport, with one useful undo entry per action.
- Copy/paste between two scenes preserves hierarchy and internal references without reusing
  authored IDs.
- Touch users can select several nodes, duplicate, reparent, toggle snapping, open context
  actions, and recover an autosave without hover or right-click.
- Idle redraw remains zero after adding selection, snapping, and autosave timers.

---

## Phase 4: Asset placement and project validation

**Goal:** Content is easy to find and place, and broken references are found before Play.

### Asset palette and placement

- Build a searchable asset view over manifest entries and project files: meshes, textures,
  sounds, tilesets, tilemaps, models, scripts, and later prefabs. Show useful thumbnails or
  generated previews and a clear missing/error state.
- Drag assets into the scene tree or viewport. Meshes, models, tilemaps, and prefabs create or
  configure the appropriate node at a sensible cursor-based position; behavior scripts attach
  through the behavior flow rather than creating a bare node.
- Use the same asset picker for asset-reference fields in components and behaviors, with clear
  and create-new actions where supported. Keep paths visible enough to diagnose project layout
  problems.
- Preserve existing file watching, folder projects, and import/reimport behavior. Import and
  reimport settings should be inspectable after creation rather than one-time prompts.
- The visual tile palette, auto-tile material mapping, and composited material ghost from
  [`editor-2d-plan.md`](editor-2d-plan.md) are implemented and serve as the first concrete
  palette reference.

### Project validation

- Add **Validate project** with a results list containing severity, message, scene/node, and a
  direct action to open the scene and select the problem.
- Initial checks: malformed or missing referenced assets; missing scripts, behaviors, and
  prefab sources; removed or incompatible behavior parameters; invalid model definitions and
  tilemaps; duplicate or missing persistent IDs; invalid hierarchy; and unusable references
  such as a camera or model target that does not exist.
- Run validation on demand and as a preflight before Play. Do not prevent editing, saving, or
  playing while issues exist; make the warning visible and the resulting behavior explicit.
- Offer automatic fixes only when the correct action is unambiguous. Otherwise take the user to
  the field and explain the choices.
- Use the same checks in editor, project-load, and headless project tests so a command-line test
  does not have a weaker definition of validity.

**Acceptance**

- An asset can be found by search, dragged into the viewport, placed, inspected, and replaced
  through its reference field without typing a path.
- The 2D workflow from creating a tileset through painting with a material preview completes
  without numeric tile guessing.
- Validation finds representative broken references without crashing or mutating the project,
  and each issue can be located in one action.
- Preflight never blocks a deliberate play session with warning-only issues.

---

## Phase 5: Prefabs and overrides

**Goal:** Turn repeated authored objects into reusable building blocks while keeping variations
local and understandable.

- **Promote to prefab** moves the selected node and descendants into a new project prefab asset
  and replaces the selection with an instance. Prefab-internal IDs have stable local meaning;
  the scene instance keeps its own persistent identity.
- Instances author transform and component/behavior overrides, added children, and removals.
  Unmodified values continue to follow the prefab source. Mark every overridden field in the
  inspector and provide **Revert to prefab**, **Apply to prefab**, and a list/diff of overrides.
- Define nested prefab expansion and disallow cycles with a clear explanation. Reuse the stable
  address, override, and reconciliation approach used by model instances where it fits; keep
  separately documented semantics if prefab instances support things models do not.
- Support editing the prefab source and updating all instances without discarding overrides
  that still apply. Removed source properties leave overrides visible as orphans until resolved.
- Add **Unpack prefab** and **Break link**. Unpacking preserves current resolved values as
  ordinary nodes; breaking a link keeps an independent editable copy only if it has distinct,
  documented semantics from unpacking.
- Save prefab assets atomically and deterministically. Add metadata for previews and open/edit
  prefab flows later; prefab placement uses the Phase 4 asset palette.
- This changes a public project format and override contract. Write an ADR for identity,
  nesting, override application order, and save/load compatibility before implementation. Start
  with single-level prefabs and prove override/revert/update before adding nesting.

**Acceptance**

- A door made of nodes and a behavior can be promoted, placed several times with different
  energies, and the instances stay in sync when the source art or default changes.
- A local override survives source edits and save/reload and can be reverted or applied back.
- Deleting the source or introducing a cycle produces a clear unresolved state rather than
  deleting nodes or looping during expansion.
- Play expands prefab instances through the same authored-to-runtime path as ordinary nodes and
  never treats override bookkeeping as runtime components.

---

## Phase 6: Data assets, testing tools, and follow-through

These features multiply the value of the earlier phases and should follow stable behavior
parameters and validation.

### Typed data assets

- Let scripts or the project declare a schema for tunable content such as items, enemies,
  dialogue, waves, or balance tables. The editor generates a searchable table/form view and a
  typed reference picker from that schema.
- Data assets use stable record IDs, validate before Play, and are referenced from behavior
  parameters and component fields. Start with one record shape and a small set of field types;
  do not build a general relational database.
- Preserve unknown records and fields from newer projects or temporarily missing schemas, with
  diagnostics rather than lossy rewriting.

### Project testing tools

- Add project-level smoke scenarios that load a scene, perform declared setup and input or
  behavior actions, advance a number of simulation steps, and assert observable outcomes such
  as component values, spawned/despawned entities, events, and logs. Run the same scenario in
  the editor and headlessly for a project check.
- Keep the runner honest about determinism: fixed-step execution where the project supports it,
  recorded failure output, and no promise that arbitrary Luau side effects or real-time input
  are reproducible.
- Start with assertions on runtime state and logs. Deterministic input recording/replay and
  screenshot checks are separate follow-ups once fixed-step execution is dependable.
- Continue adding headless editor smoke coverage for each feature above, including a
  touch-oriented pass where host input can be simulated.

**Acceptance**

- A behavior can reference a validated data record through a picker, and editing the record
  changes Play without editing Lua.
- One scenario can fail in the editor and in a headless project check with the same message,
  and a passing run leaves the project and saves untouched.
- Missing schemas, removed fields, and invalid records are reported and never silently erased.

---

## Cross-cutting verification and compatibility

Every phase is expected to keep these green unless it deliberately changes the contract:

- **Document tests:** deterministic save/load round trips, backward reading, unresolved content
  preservation, stable IDs, and override precedence.
- **History tests:** every new action is one undoable command or compound command, including
  refusal/no-op cases that must not add history.
- **Headless editor smoke:** keyboard/mouse flow, touch flow where available, folder and
  fallback persistence, hot reload, and zero idle redraw.
- **Runtime boundary:** preview/play worlds remain forks; authored data contains no runtime
  handles, Luau state, or transient entities.
- **Docs at the change:** update generated typings and user-facing project documentation with
  any public script or file-format change, and mark the matching checklist items here as they
  land.

## Progress log

- [x] Editor project shell: project folder switching via a shared runtime folder reload, async SDL Open Folder dialog on desktop, Android SAF tree import into app-private storage, and headless smoke coverage
- [x] Phase 1: schema-driven inspector and behavior parameters
  - [x] 1a: component catalogue, generated Add Component inspector, add/remove/reset with whole-component undo
  - [x] 1b: script-declared behaviors and parameter overrides
- [x] Phase 2: Play debugging loop
  - [x] Starting and controlling a run: Play Here (selected camera as play camera, authored camera untouched), pause/resume, single-step, slow motion, restart, PLAYING/PAUSED viewport state, and input gating while paused
  - [x] Inspecting a live entity: play viewport and tree selection resolve authored nodes to runtime entities, runtime-only entities are labelled, and the play inspector shows live components, behavior parameters, hierarchy, script diagnostics, and node-filtered logs
  - [x] Applying corrections: live play edits update the running world, selected edits apply to the authored scene as one undoable edit, and stopping Play discards the fork and pending edits
  - [x] Script errors and pausing: errors carry node/script attribution and logs, clicking an error opens the owning script, and Pause on script error freezes the inspectable world
- [x] Phase 3: everyday editing speed
  - [x] 3.1: multi-selection with a primary node (selection set + `selection` primary mirror), additive selection (`addToSelection`), toggle selection (`toggleNode`), `setSelection`, selection-driven tree row selected flags
  - [x] 3.2: multi-selection editing: Shift/Ctrl/Cmd tree and viewport selection, touch-friendly Multi toggle, 2D/3D box selection, shared inspector with honest mixed values, one-undo multi-node component/behavior edits, relative transform field edits, primary/center pivot, multi-node gizmo move/rotate/scale, align and distribute commands, and headless smoke coverage
  - [x] 3.3: tree and clipboard operations: subtree copy/cut/paste/duplicate with persistent ID remapping across scenes, drag reparent/reorder with before/inside/after indicators, independent visibility/edit-lock with transform/drag enforcement, tree search/filter, touch reorder/outdent buttons, and smoke coverage
  - [x] 3.4: snapping (move/rotate/scale with editable increments and visible 2D/3D grids, Alt-drag bypass, field/gizmo/align integration), command palette and shortcut reference with primary-modifier shortcuts and text-entry guards, and autosave recovery copies under `.loomis/recovery/` with reload/restore/discard, explicit-save clearing, and idle-redraw smoke coverage
- [x] Phase 4: asset palette and project validation
  - [x] 4.1: asset palette/placement: searchable/filterable catalog over built-ins and manifest meshes, models, textures, sounds, tilesets, tilemaps, and scripts; texture/tileset/tilemap previews and missing/error states; mesh/model/tilemap placement via button, drag into the viewport with cursor-world placement, or drag onto a tree node; script drops attach behaviors (or script bindings) without creating bare nodes; shared asset picker for mesh/texture/behavior asset fields with clear and script create-new actions, paths, and import metadata; placement/model-node history is one undo step
  - [x] 4.2: shared project validation: `editor.project_validation` checks missing/malformed assets, missing/invalid scripts and behaviors, removed/incompatible behavior params, invalid model definitions/tilemaps, duplicate/missing node IDs, broken hierarchy/cycles, missing model targets, unresolved mesh/tilemap references, missing reference textures, and missing cameras; Assets panel results list with severity/scene/node and one-action locate/open; project-load validation, play preflight warning, and headless tests share the same checks
- [x] Phase 5: prefabs and overrides (see ADR 0007 for identity, nesting, override order, and v5 scene format)
  - [x] 5.1: prefab asset and resolution core: deterministic `.lprefab` source wrapper, manifest `prefab` entries, scene format v5 with per-node prefab links and embedded prefab-instance data (overrides, added children), transform/visibility/component/behavior overrides, removals, added children, nested prefab expansion, cycle detection with unresolved placeholders and diagnostics, and play/preview expansion through `SceneRuntime` without runtime override components
  - [x] 5.2: authoring flows: Promote to Prefab (moves the subtree into a source asset and replaces it with an instance), expanded prefab rows in the scene tree with prefab-child selection, inspector override markers, offset diffs/orphan list with one-tap revert, Revert to Prefab / Apply to Prefab (all or node), Add Child, Edit Source mode with Finish, Unpack Prefab, Break Link into an independent variant asset, and prefab asset placement through the Assets palette
  - [x] 5.3: validation and persistence: shared project validation reports missing/malformed prefab sources, cycles, orphaned overrides, and prefab-instance data issues; prefab files save atomically/deterministically and reopen with overrides; native hot reload replaces source data without discarding applicable overrides; headless smoke covers promote, multiple placements, behavior energy overrides, play expansion, source edits, save/reload, revert/apply, added children/removals, unpack/break link, and missing/cycle states
- [x] Phase 6: data assets and project testing tools
  - [x] 6.1: typed data assets: deterministic `.ldschema` schemas and `.ldata` record tables with stable record IDs, string/number/integer/boolean/enum field types, manifest `dataschema`/`data` entries, lossless unknown-field/record preservation, schema resolution and diagnostics, Data panel table/form/search/edit/add/delete with shared undo history, typed reference pickers for `data.RecordRef` component fields and behavior `type = "data"` parameters, Lua record tables exposed as behavior param values, and shared validation for missing/malformed schemas/tables, invalid field values, and missing records
  - [x] 6.2: project testing tools: deterministic `.lscenario` fixed-step scenarios with setup actions, input/event actions, state/component/position/behavior-parameter/entity/log/event assertions, editor Data-panel Run Selected/Run All with recorded failure output, headless `--scenarios` project check using the same runner and messages, passing runs leaving authored state and saves untouched, and headless smoke coverage including mobile Data publishing
  - [x] 6.3: follow-through: `apps/editor/project` data assets and typed `data.RecordRef` on the UI demo HUD, Pickup behavior data parameter plus `pickup_flow` and `ui_click_flow` scenarios, web/Android/headless preload and save parity, generated typings describe data parameters, and docs/README updated

Check off individual slices inside a phase as they are completed. Keep this file as the shared
status and sequencing record; update it when a slice is split, deferred, or superseded by an ADR.
