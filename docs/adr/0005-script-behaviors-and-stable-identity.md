# ADR 0005: Script-declared behaviors and stable identity

Status: accepted; first slice implemented.

## Context

Phase 1b adds reusable behaviors declared by Luau scripts. A behavior is authoring data: the
scene document must store what the creator attached and tuned, while the runtime loads code,
resolves defaults, and runs lifecycle hooks. The system must survive script edits, reloads,
missing files, and renames without silently dropping authored values.

## Decision

- A script declares a behavior with `loomis.behavior { ... }` or
  `loomis.register_component { ... }`. The declaration contains a behavior name, typed
  parameter specs (stable IDs, defaults, constraints/options), and lifecycle hooks.
- Scene documents store behavior attachments as `{ name, params, data }`:
  - `name` is the declared behavior name.
  - `params` contains only explicit overrides.
  - `data` contains behavior-owned authored data only.
  Runtime state (VMs, closures, coroutines, transient caches) is never serialized.
- `name` is the stable authored identity for an attachment. Renaming a script file keeps the
  attachment if the script still declares the same behavior name. Changing the declared
  behavior name leaves the old attachment unresolved; the document keeps its stored overrides
  and data and the inspector reports it as missing.
- Parameter IDs are stable contract keys. Omitted values mean "use declaration default", so
  non-overridden instances follow default changes. Explicit overrides remain explicit.
- When a declaration reload changes a parameter type or removes a parameter, stored values are
  retained and flagged as stale/type-changed instead of being deleted. Invalid values can be
  reset to the declaration default.
- If a script is missing, invalid, or declares no behavior, the attachment remains in the
  document and is shown as unresolved with a diagnostic. The last working declaration is not
  replaced by an invalid reload.
- Scene format v3 stores `behaviors`; v1/v2 scenes decode with empty behavior lists.

## Consequences

- Behavior authoring is generic: no handwritten inspector per behavior.
- Save files are durable across code changes because only explicit authored intent is stored.
- Behavior-name renames are breaking identity changes and should be handled deliberately;
  script-file moves/renames are not, as long as the declared name stays the same.
- Runtime/play state cannot leak into authored scenes through behavior attachments.
