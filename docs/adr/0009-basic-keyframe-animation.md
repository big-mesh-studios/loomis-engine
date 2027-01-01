# ADR 0009: Basic keyframe animation clips and ECS animator

Status: accepted.

## Context

Phase 7 needs basic animation without turning the first slice into a full skeletal/retargeting
system. Games need deterministic transform motion for props, cameras, and simple characters:
position, rotation, and scale over time, controllable from the editor and scripts. Animation
must work on native, WebGL2, and Android builds, survive scene save/load, and follow the
versioning rules in ADR 0008.

## Decision

### Clip asset format (`.lanim`)

Animation clips are deterministic line-oriented project assets with a versioned header:

```text
loomis_animation = 1
name = bob
duration = 2
track = position | @self | linear
key = 0 | 0, 0, 0
key = 1 | 0, 1, 0
key = 2 | 0, 0, 0
track = rotation | Spinner | step
key = 0 | 0, 0, 0
key = 1 | 0, 90, 0
```

- `name` must match the manifest entry (`animation = name = path`).
- `duration` is a positive duration in seconds; key times must be strictly increasing and within
  the duration.
- A `track` names one transform property (`position`, `rotation`, or `scale`), a target node,
  and an interpolation mode (`linear`, `step`, or `smooth`). `@self` targets the animator's own
  entity; otherwise the target matches the runtime `SceneName` of a scene/prefab node.
- Rotation values are authored Euler degrees, converted to quaternions when applied.
- `key` lines belong to the most recent track and each value is an `x, y, z` triple.
- Tracks apply in file order. Scale writes/creates the optional `render.Scale3D` component.
- The format is versioned under ADR 0008 (`migrate_forward`: v1 clips remain readable, new
  writes emit the current version, unknown newer versions are rejected). It is a source/authoring
  asset like `.lmdef`, `.ldata`, and `.lscenario`; it is not packed into the cooked asset pack in
  this slice.

### Sprite flipbook clips (v2)

Version 2 keeps transform clips readable and adds `kind = sprite` clips for 2D sprite-sheet
animation:

```text
loomis_animation = 2
name = hero_walk
kind = sprite
sheet = 4, 4
loop = true
target = @self
texture = hero_base
frame = 12 | 0.111111
frame = 13 | 0.111111
```

- `sheet` is `columns, rows`; each `frame` line is `cell | hold_seconds` (or omit hold and set
  `fps = N` to fill uniform holds). Duration is the sum of frame holds.
- `loop` (default true) is the clip's default playback mode; `play_animation` may override it.
- `target` names a runtime `SceneName` (`@self` by default); `texture` is optional metadata for
  editor timeline previews.
- Sampling maps the active cell into a top-left-origin UV rectangle `[u0, v_top, u1, v_bottom]`
  and writes `render.Sprite.uv` on the target, so y-sorted sprites play flipbooks through the
  existing sprite batch.
- The editor Data panel offers clip creation/deletion, sheet/FPS/loop/target/texture fields,
  frame rows, and a timeline summary; `loomis.play_animation(entity, clip, loop?)` adds or
  updates `animation.Animator` and restarts playback from time 0.

Project manifests declare clips with `animation = name = path`. Missing or malformed clips
produce data/validation diagnostics rather than failing the whole project open.

### Runtime component and playback

- `animation.Animator` is a plain-data ECS component with `clip` (128-byte inline name),
  `time`, `speed`, `loop`, and `playing`. It is available in the generic Add Component inspector
  and scene serialization (`SceneRuntime` creates defaults for it).
- A small deterministic system runs in play mode before scripts each simulation step:
  1. Read each animator's clip, advance `time` by `dt * speed`, wrap for looping clips, or clamp
     and clear `playing` at the end of non-looping clips.
  2. Sample every track at the new time using the track's interpolation mode.
  3. Apply sampled values to the animator entity (`@self`) or the named runtime entity.
- `stepOnce`, fixed-step play frames, scenario `advance` steps, and the initial play fork all
  use the same animation system. Pausing play stops animation time (no step is invoked).
- Scripts control animators through the reflected ECS APIs (`set_text`/`set_field` on
  `animation.Animator`) or the typed `loomis.play_animation(entity, clip, loop?)` helper
  (Luau bridge ABI 12).

### Scope and future extensions

This slice covers transform keyframes plus 2D sprite flipbooks. It does not add skeletal
rigs, skinning, animation state machines, blend trees, event markers, or root motion. Future
slices can extend the format with new track properties or a newer clip version while keeping
v1/v2 readable per ADR 0008.

## Consequences

- Simple motion is authored in data assets and plays deterministically without scripts, while
  scripts can start/stop/retime clips through generic ECS reflection.
- Transform tracks work for ordinary scene and prefab-expanded entities by authored name.
- Animation clips have explicit version/compatibility policy and fixture coverage.
- Richer animation remains an additive later feature rather than a coupling point in the first
  animation slice.
