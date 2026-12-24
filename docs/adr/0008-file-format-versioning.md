# ADR 0008: File format versioning and migration policy

Status: accepted.

## Context

Loomis projects are ordinary folders containing several authored and cooked file formats:
the project manifest, scene documents, embedded model documents, prefab sources and embedded
prefab overrides, model definitions, tilesets and tilemaps, typed data schemas/tables, smoke
scenarios, and cooked asset packs. Several have already changed layout while keeping older
files readable: scene documents are at v5 and accept v1-v4, asset packs are at v4 and accept
v1-v3, and the project manifest is at v2 while still accepting v1.

The Phase 7 gate requires compatibility tests for released file formats. Without one written
policy, changes can accidentally reinterpret old bytes, silently drop authored data, or
mistake a newer file for a malformed one. Runtime ECS snapshots and `.loomis/` cache metadata
are different: they are internal or disposable and should not create long-term migration debt.

## Decision

### Registry and ownership

`src/versioning.zig` is the single registry of on-disk and internal snapshot formats. For each
format it records the current version, minimum supported version, compatibility policy, file
extension, and owning source file. Parsers reference the registry constants and compatibility
checks rather than duplicating version rules. Tests assert that parser constants and the
registry agree.

Two policies are allowed:

- `migrate_forward`: the reader accepts released versions from `min_supported` through
  `current` and upgrades them in memory; writers always emit `current`.
- `exact_current`: only `current` is supported, used while a format has only one released
  layout.

### Reader and writer rules

- Older supported files are decoded, migrated in memory, and saved back at the current
  version. Saving an unmodified migrated document twice is byte-identical.
- A file with a version newer than `current` is rejected with an explicit unsupported-version
  error. It is never guessed at, truncated, or silently rewritten.
- A file older than `min_supported` is likewise rejected explicitly. Retiring a released
  reader requires a superseding ADR and at least one release cycle where the migration path
  remains available.
- Text format headers use `format_key = <unsigned integer>`. A missing or non-numeric header
  is a malformed file; a well-formed version outside the supported span is an
  unsupported-version diagnostic.
- Any on-disk layout change that an older reader could not safely interpret requires a version
  bump. Purely semantic additions that old readers can ignore safely may keep the version,
  but new readers must still reject unknown *versions* rather than assuming compatibility.
- Lossless authored text formats preserve unknown fields where defined (notably typed data
  assets keep unknown schema/table lines and future record fields verbatim). Strict formats
  reject unknown directives instead of dropping them.
- When editing a malformed or unsupported asset, the editor retains the raw source bytes on
  disk and reports a diagnostic; it must not overwrite the file with a partial interpretation.

### Disposable and internal formats

- `.loomis/cook/` cache metadata is disposable. An unknown or corrupt cook cache header falls
  back to a cold cook and is rewritten; it is not part of project compatibility.
- Runtime ECS snapshots are internal diagnostics/play-fork transport and use `exact_current`.
  They may change layout between engine versions without migration.

### Compatibility tests and release checklist

Checked-in fixtures under `tests/fixtures/formats/` cover released layouts. `src/format_compat.zig`
decodes them through the public parsers, verifies the migrated data, saves at the current
version, and checks that unknown newer and retired older versions fail explicitly.

When changing a format:

1. Update the registry entry and parser constants in `src/versioning.zig` and the owning file.
2. Add or update the decoder branch for the previous layout, and keep writing the current
   version.
3. Add a checked-in fixture for the newly released layout and compatibility/rejection tests in
   `src/format_compat.zig`.
4. If the change affects a public format contract or tool behavior, update this ADR or add a
   superseding ADR, plus `docs/PLAN.md` and user-facing documentation.

### Current format matrix

| Format | Current | Minimum supported | Policy |
| --- | ---: | ---: | --- |
| `loomis.project` | 2 | 1 | migrate_forward |
| Scene document (`.scene`) | 5 | 1 | migrate_forward |
| Cooked asset pack (`.lmpack`) | 4 | 1 | migrate_forward |
| Prefab asset (`.lprefab`) | 1 | 1 | exact_current |
| Embedded prefab overrides | 1 | 1 | exact_current |
| Embedded model document | 1 | 1 | exact_current |
| Project model definition (`.lmdef`) | 1 | 1 | exact_current |
| Tileset (`.ltileset`) | 1 | 1 | exact_current |
| Tilemap (`.ltilemap`) | 1 | 1 | exact_current |
| Typed data schema (`.ldschema`) | 1 | 1 | exact_current |
| Typed data table (`.ldata`) | 1 | 1 | exact_current |
| Smoke scenario (`.lscenario`) | 1 | 1 | exact_current |
| Animation clip (`.lanim`) | 1 | 1 | exact_current |
| Runtime ECS snapshot (internal) | 3 | 3 | exact_current |

## Consequences

- Released projects continue to open and save forward without hand edits.
- Newer files fail loudly instead of being damaged by older editors.
- Each future version bump has a concrete fixture and regression test requirement.
- Strict text formats treat a newer version as unsupported, not as a malformed typo.
- Disposable caches and internal snapshots avoid unnecessary compatibility machinery.
