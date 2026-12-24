# ADR 0007: Prefabs, stable local identity, and override resolution

Status: accepted.

## Context

The editor already expands parametric model instances from stable semantic paths and keeps
overrides as authored data rather than baking generated nodes. Prefabs need the same qualities
for ordinary authored node trees: a reusable source asset, multiple scene instances, local
transform/component/behavior overrides, added children, removals, nesting, and deterministic
save/load. They also need editor authoring flows (promote, revert, apply to source, unpack,
break link) and validation for missing sources and cycles.

## Decision

### Identity

- A prefab asset is a project source file (`.lprefab`) with a stable manifest name. Its source
  tree is a `SceneDocument`; prefab-internal node IDs are local identities with meaning only
  inside that prefab source. Editing names or reordering siblings does not change them.
- A scene prefab instance is an authored scene node of kind `prefab_instance`. The scene node's
  persistent ID is the instance identity. The root of the expanded tree reuses that ID, so
  selecting or addressing the instance root is stable across reload/source edits.
- Expanded child runtime IDs are derived deterministically from the scene instance ID and the
  prefab-internal node ID (or added-child local ID). This keeps hierarchy and engine state
  stable across source edits and avoids colliding copies when a prefab is placed multiple
  times.
- Promoted prefab source transforms are stored relative to the prefab root. On resolution the
  instance node's placement transform is combined with the prefab-local transform (translation
  scaled/rotated by placement, quaternion multiplied, scale multiplied). Nested prefab
  placements compose in the same way.

### Authoring data and overrides

- Prefab instance authoring data lives in an embedded `prefab.Document` serialized with the
  scene (scene format v5). Each entry is keyed by the scene instance node ID and stores:
  - the prefab asset name;
  - sparse overrides keyed by prefab-internal local node ID: transform, visibility, removal,
    component field values, and behavior parameter overrides;
  - added children stored as node snapshots with their own local node ID and parent local ID.
- Overrides are absolute authored values, not deltas. Unmodified fields continue to follow the
  prefab source. Removing a property from the source retains orphaned overrides in the document
  and reports them during validation/expansion instead of silently dropping data.
- Resolution order is deterministic:
  1. Expand the prefab source tree, including any nested prefab instances and their embedded
     overrides/additions.
  2. Apply the scene instance's node override for the addressed local node: transform,
     visibility, removal, component fields, then behavior parameter overrides.
  3. Emit added children after the source nodes (they may parent to source or added nodes).
  4. Missing prefab sources and cycles emit an unresolved placeholder and diagnostics; they
     never delete scene nodes or recurse indefinitely.
- Nested prefab cycles are detected by prefab asset name on the active expansion stack. Depth is
  also bounded as a defense in depth. Missing or cyclic references are validation errors.

### Editor commands

- **Promote to prefab** moves the selected authored subtree into a new prefab asset and replaces
  the selection with a prefab instance node preserving the root's scene ID/name/placement.
- **Revert to prefab** clears overrides for the selected prefab node (or all local overrides for
  the instance), restoring source-following values.
- **Apply to prefab** writes resolved override values for the instance back into the prefab
  source asset and clears the applied overrides; all other instances update.
- **Unpack prefab** removes the instance node and bakes the currently resolved tree (including
  overrides/additions/removals) into ordinary authored scene nodes.
- **Break link** requires distinct semantics from unpacking: it copies the current resolved tree
  into a new prefab asset and retargets the instance to that asset, keeping an independent
  prefab source while leaving ordinary scene nodes alone. Unpacking removes the prefab link
  entirely.

### Persistence and compatibility

- Prefab assets use a deterministic binary wrapper (`LMPREFAB1`) containing the prefab name,
  reserved preview metadata, and an encoded `SceneDocument`. Prefab instance authoring data is
  embedded as a deterministic block in scene format v5.
- Scene format v1–v4 still decodes: older scenes contain no prefab asset field and no prefab
  instance document. Scene v5 adds the optional prefab name per node and appends the prefab
  document after the embedded model document.
- Manifest entries use `prefab = name = path`. Missing or malformed prefab files leave a
  validation error and an unresolved placeholder rather than failing the whole project open.

## Consequences

- Prefab editing is explicit and source edits propagate to unmodified instance values.
- Runtime play/render paths expand prefab instances through the same authored-to-runtime bridge
  as ordinary scenes; override bookkeeping is never emitted as a runtime ECS component.
- Source-level prefab editing/browsing UI can evolve later without changing identity or
  resolution semantics.
