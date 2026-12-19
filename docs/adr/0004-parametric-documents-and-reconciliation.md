# ADR 0004: Parametric documents, stable paths, and ECS reconciliation

Status: accepted; first slice implemented.

## Context

Model instances must remain live while parents change: a shed's width and roof pitch regenerate
its structure without discarding a customized door. The runtime must also be an ECS, while the
editor tree and parameters are durable project data.

## Decision

- A `Document` owns model instances, parameter values, and overrides. Expansion never mutates
  the document and produces a fresh `ResolvedScene`.
- Generators return trees keyed by semantic segments. A resolved node's persistent identity is
  derived from the instance ID and its semantic path, never from a list index or generated
  geometry hash.
- Overrides are absolute field values stored by path: transform, material, visibility, and
  removal. They are applied after generation. Missing targets are reported as orphaned
  diagnostics and retained; if the target returns, the override applies again.
- Removed nodes and their descendants stay in the resolved output marked removed. Their stored
  overrides still count as consumed, while a removed descendant's entities are removed from
  ECS. This distinguishes "temporarily suppressed" from "orphaned".
- `Reconciler` maps persistent node IDs to runtime entities. It spawns missing nodes, compares
  plain-data component values before writing so equal values do not bump ECS change ticks,
  removes suppressed nodes, and despawns entities absent from the new resolved scene.
- Expansion currently recomputes each instance; memoised cached expansion can replace it as
  long as cold and incremental results remain equal. Generators and reconciliation depend only
  on document data and the generator registry, not renderer or editor state.

## Current slice and next additions

Implemented: scalar parameters, generated trees, absolute and reflected component-field
overrides, removal, orphan diagnostics, nested instances, children added to instances,
deterministic resolved node IDs, change-aware ECS reconciliation, undo/redo, sparse domain edit
layers (height, tile, voxel, SDF), incremental generated-tree caching, and deterministic
document encoding/decoding. Automated tests exercise all of these, including cold-equivalence
checks for cached expansion.

Still separate: a standalone demonstration application and actual chunk generation/meshing
from domain edits. Those consume this contract in later rendering/world-geometry work; the
document, identity, and reconciliation contracts do not need to change for them.

## Consequences

- Parent regeneration and child customization are independent by construction.
- Override paths are semantic API: renaming a generator's key orphans existing overrides and
  must be handled with an explicit migration if projects depend on it.
- A removed node's runtime entity is despawned. Reappearance issues a new runtime handle while
  the persistent node ID stays the same.
- The reconciler is a safe-point operation and currently mutates the world directly. It should
  not run during query iteration.
