# ADR 0006: Authoritative game state lives in plain-data ECS components

Status: accepted.

## Context

Loomis aims to support time-travel debugging and rollback netcode later. Both need to capture,
compare, restore, and replay authoritative simulation state cheaply and deterministically. State
hidden in renderer objects, editor widgets, script closures, audio nodes, or ad-hoc globals
cannot be snapshotted or rolled back safely, and it silently breaks replay determinism.

The editor shell also has transient state (selection, panel layout, open picker, filters, undo
history, dirty flags). That state is not part of a running game and must stay clearly separated
from simulation state.

## Decision

- **All authoritative game/simulation state is stored in ordinary ECS components** (or
  world-level ECS resources where the value is genuinely global, such as the game clock or
  fixed-step input snapshot). This includes gameplay variables, health, scores, timers,
  inventory, AI state, physics state, HUD/overlay layout and text, 2D objects, cameras, and
  script-owned persistent data.
- **Components are plain data.** Store scalars, fixed-size vectors/matrices, booleans, small
  inline values, stable authored IDs, and handles/indices into asset tables. Never store raw
  pointers, slices, or owned allocations in game state. Graphics, audio, texture, mesh, and
  script VM objects live in resources/asset tables and are referenced by stable IDs or handles.
- **Scripts own behavior, not hidden persistent state.** Luau code may keep short-lived locals
  for the current tick or derived caches, but any value that affects future simulation steps
  or must survive save/load, snapshots, time travel, or rollback belongs in an ECS component or
  resource and is written through the ECS API. Declared behaviors and their parameter values
  remain authored scene data; runtime values they compute for gameplay live in components.
- **HUD, 2D, and overlay objects are ordinary ECS entities/components.** Do not build a second
  retained scene graph, immediate-mode mutable cache, or UI-owned gameplay state parallel to
  the ECS. Editor chrome may read game state, but the game must not depend on editor/UI state.
- **Renderer, audio, and editor state are derived or presentation-only.** They must be
  rebuildable from ECS state (plus immutable assets) and must never be an authority for a
  simulation decision. Render extraction, GPU/audio handles, editor selection, panel layout,
  open widgets, filters, and status messages stay outside simulation snapshots.
- **Simulation advances deterministically.** Use a fixed-step simulation clock and ordered
  systems/commands. Gameplay changes caused by input or scripts go through defined step phases
  and safe-point commands; nondeterministic values (wall-clock time, unseeded randomness,
  platform event ordering) are passed in as explicit inputs or seeded state stored in the ECS.
- **Future snapshots and rollback operate on ECS world state.** Snapshot/restore must cover all
  registered simulation components and resources by value. Any component that cannot be copied
  by value, or any mutable state outside the ECS that affects simulation, is a bug against this
  contract and should be moved into the ECS or explicitly classified as derived/presentation.

## Consequences

- Time-travel capture, rollback, replay, and deterministic tests can reuse the same ECS
  snapshot/copy machinery already used for editor preview and play forks.
- New gameplay features should begin by defining plain-data components (and resources only for
  genuinely world-level state) rather than app-level mutable structs or script closures.
- HUD/2D objects can be inspected, scripted, saved, and rolled back like any other entity; the
  editor must treat them as such instead of inventing a separate overlay state store.
- This adds discipline when adding renderer/audio features: keep caches and handles derived and
  disposable, and keep the authoritative state in ECS.
