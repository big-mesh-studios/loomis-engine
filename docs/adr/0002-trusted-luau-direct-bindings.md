# ADR 0002: Luau scripts are trusted project code with direct bindings

Status: accepted.

## Context

Luau is the primary gameplay scripting language. A service such as the spacescape reference
might execute scripts supplied by arbitrary third parties and therefore needs hard sandboxing
and a serialization boundary. Loomis scripts are written by the people using the engine in
their own project.

## Decision

Treat project scripts as trusted code.

- Bind engine functions directly to Luau through the C API and typed Zig wrappers. Expose
  components and engine handles as lightweight userdata or typed values; do not use JSON,
  snapshots, or per-call serialization as the normal path.
- Scripts run on the world thread at defined schedule points. World mutation may use direct
  engine calls; structural edits still go through safe points so ECS storage and iteration
  remain valid. This is a correctness rule, not a security boundary.
- Omit the hostile-code sandbox from the scripting design. OS-facing editor facilities such
  as file access can be exposed where useful.
- Keep optional instruction/time and memory guards for editor responsiveness and accidental
  runaway loops. They are diagnostics and safety nets, not containment against an attacker.
- Pin official Luau and own the small binding layer. Prefer an in-process VM on both native
  and wasm. If wasm linking requires a separate VM module, keep typed calls and handles
  direct through linear memory rather than reintroducing JSON.
- Use the same component/API schemas for inspector metadata and generated Luau typings.

## Consequences

- Hot script paths avoid serialization overhead and can work with engine values directly.
- Regressions in a script can crash the editor process; editor work should make autosave and
  recovery reliable, and optional guards should catch the common runaway cases.
- API changes for scripts are engine API changes. Generated documentation and typings are
  part of the scripting deliverable.
