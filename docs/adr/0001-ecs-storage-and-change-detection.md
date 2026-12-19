# ADR 0001: Dynamic sparse-set ECS first, explicit change ticks

Status: accepted for the foundation implementation.

## Context

Loomis needs an ECS that supports compiled game systems, editor-added components, reflection
for serialization and the inspector, and deterministic simulation on native and web targets.
The authored scene and parametric model expansion are separate from the runtime ECS; they
produce entities and components through a reconciler.

Two early decisions affect nearly every later module:

1. Storage layout and component registration.
2. How systems and tools discover what changed without a reactive framework.

## Decision

### Storage

Use a dynamically registered component schema and one sparse-set column per component for
the foundation implementation. Typed Zig functions resolve a component ID and copy plain-data
values into column storage. The same storage can be reached through component ID for future
serialization and script bindings.

Columns are dynamic and may be added at runtime. Components are plain data: pointers, slices,
and owned allocations are rejected at compile time. Owned state belongs in resources, assets,
or referents addressed by handles. Column storage currently uses 16-byte words and supports
component alignment up to 16 bytes.

Each entity has a generation-stamped handle. Reusing a slot increments its generation, so a
stale handle never resolves to a new entity. Despawning removes every component column entry.

This is not a permanent commitment to sparse sets. The public contract is the typed API,
component IDs, and change semantics. If profiling shows archetype iteration is needed, the
storage can change behind that contract.

### Change detection

The world has a logical tick. `set` records addition and change ticks; `getMut` records a
change tick when it hands out a mutable pointer; `get` does not. Queries can select a
component mask that must have changed after a supplied tick. A read-only query never mutates
the world, and structural mutations during query iteration are invalid. Systems will collect
spawn/despawn/insert/remove operations in a command buffer and apply them after iteration.

Change ticks are the only runtime change mechanism in the core. A reactive graph, if wanted
later, can be built as an ordinary layer consuming these ticks. Parametric document expansion
does not use ECS ticks because it runs before entities exist; it has its own memoised
invalidation graph.

## Consequences

- Component storage is flexible enough for editor and future scripting use.
- Multi-component queries select the rarest required column as the driver. Querying several
  large columns may be slower than archetype iteration; benchmark before optimising.
- Dynamic component registration makes field-level reflection metadata a separate next step.
  The schema currently records stable name, Zig type name, size, and alignment.
- Owned per-component allocations are not available. This is intentional and keeps snapshots,
  copies, and script access predictable.
- Deferred commands, ordered schedules, and resources are implemented alongside the storage.
  Events and hierarchy remain the next core additions. Command application is ordered and
  not transactional: operations before a failure stay applied, while unapplied spawn
  reservations are cancelled.
- Resource and component registration both require stable names, but field-level reflection
  metadata is still to come.

## Alternatives considered

- **Archetype ECS immediately.** Potentially faster for large homogeneous iterations, but
  more machinery for runtime-registered editor/script components. Revisit with benchmarks.
- **Reactive signals as the change substrate.** Rejected for the core. Explicit invalidation is
  enough for document expansion, and change ticks are enough for runtime tools.
- **Hand-written components per subsystem outside a common registry.** Rejected because the
  serializer, inspector, Luau bindings, and scene expansion need one schema surface.
