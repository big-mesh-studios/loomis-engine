# World-space UI (`ui.Root3D`)

`ui.Root3D` renders an ordinary ECS UI subtree into an offscreen texture and displays that
texture on a rectangle in the 3D scene. It reuses the same `ui.Layout`, `ui.Style`, `ui.Text`,
`ui.Image`, and widget components as HUDs. It is display-only: pointer input, hover, focus,
and widget events are not routed to 3D roots.

## Authoring

Add `ui.Root3D` to an entity that has a `render.Transform3D`, then add UI entities as children
of that entity.

```text
Monitor (Transform3D + ui.Root3D)
  Screen (ui.Layout 100% x 100%, ui.Style background)
    Title (ui.Layout + ui.Text)
    Button (ui.Layout + ui.Style + ui.Button)
```

`ui.Root3D` fields:

- `enabled` — disables layout, drawing, and releases the target.
- `width`, `height` — rectangle size in world units along the entity's local X and Y axes.
- `pixels_per_unit` — texture resolution. A width of 1.0 with 512 pixels per unit produces a
  512-pixel-wide canvas. If the requested size exceeds the GPU limit (or the engine's 4096
  pixel per-axis cap), both dimensions are reduced uniformly so aspect ratio is preserved.

The rectangle is centred on the root entity's origin, lies in its local XY plane, and faces
local +Z. Entity `render.Scale3D` scales the physical rectangle without changing layout or
texture resolution. UI children use target pixels as their layout unit; a 24px font at
`pixels_per_unit = 512` is 24 texture pixels, not 24 world units.

To attach the rectangle to a moving parent, add `render.LocalTransform3D` to the root and
parent it through the ECS hierarchy. `loomis.render.local_transform.updateWorld` resolves
parent position, quaternion rotation, and scale into the entity's world
`render.Transform3D`/`render.Scale3D`. Hosts must run it after script/game updates and before
spatial UI preparation or scene rendering. Entities without `LocalTransform3D` keep their
directly authored world transform and act as hierarchy roots. The reception computer screen
in the Animal Hospital demo uses this path: the local transform positions it in front of the
computer, while an inverse local scale keeps the floating panel at a readable physical size.
Scripts can build and attach runtime UI trees with `loomis.spawn`, `loomis.insert`,
`loomis.set_parent`, and the normal field setters. The printed patient label does this: its
`ui.Root3D` and `ui.Text` are spawned by the game script, parented under the label mesh, and
laid flat above its paper surface so the patient name travels with the label.

`Transform3D` itself is already world-space data: a position vector and a unit quaternion
(x, y, z, w). `LocalTransform3D` holds the same TRS shape but relative to the parent entity.
Parent shear is not inherited by this TRS system.

Roots may be nested anywhere in the scene hierarchy but cannot be nested inside another UI
root. Descendants of a 3D UI root are owned by it; the screen HUD layout pass ignores them.

## Rendering contract

Each enabled root has a runtime-only colour render target with linear, mipmapped sampling.
The target is cleared to transparent black. Rounded shapes, text, and images are blended into
it as premultiplied-alpha output, then the scene composites the texture with an unlit,
depth-tested, non-depth-writing transparent quad. Put an opaque full-canvas `ui.Style` child
behind screen content when the monitor should not be transparent.

The offscreen pass runs before the scene pass, so one target can be shared by every camera
rendering that frame. Runtime-only `ui.Bounds3D` values hold target-local layout output and
are never serialized. Authors should not expect `ui.Bounds` on 3D UI descendants.

Hosts use `loomis.ui.spatial.Manager`: call `prepare` after simulation/UI updates and before
scene rendering, then pass `surfaceSlice()` to the scene renderer with
`setUiSurfaces`. The manager owns target creation, resizing, and deletion and must be
deinitialized with the same RHI renderer.

## Known boundaries

- Display-only; interactive 3D UI needs ray-to-UV mapping and per-root UI input state.
- No automatic billboarding. Rotate the root entity toward the camera in a script or another
  transform system when a name tag should always face the viewer.
- Targets are redrawn every frame while enabled. A change-tracking cache can be added later
  if many large screens make that cost significant.
