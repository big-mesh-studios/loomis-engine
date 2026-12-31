# Basic pixel editor plan

## Goal

Selecting an editable image in the editor's Assets tab offers an **Edit** action. It opens a full-screen pixel editor that replaces the normal editor screen. Closing the pixel editor returns to the normal editor with the same asset selected, so its updated thumbnail and preview can be reviewed immediately.

This is a focused editor for raster touch-ups, not an animation or sprite-sheet authoring tool.

## What counts as an editable image

- A texture asset backed by a PNG source file. Sprite sheets are textures today, so they are covered without introducing a new asset type.
- A tileset asset whose atlas resolves to an editable PNG source. The editor opens that atlas image; the tileset's tile size, margin, spacing, and auto-tile data are not changed.
- The button appears only on image-bearing assets. It is disabled with a short explanation when the source is built in, missing, read-only, or not a PNG.

Editing operates on the decoded RGBA pixels. Saving writes a standard RGBA8 PNG and therefore does not preserve PNG palette/index information or ancillary metadata. That is acceptable for the first version but should be stated rather than discovered on save. PPM/PGM and animated or layered source formats are not editable here.

An image can be shared by several tilesets, sprites, or scenes. Saving it updates all of them, so the editor should show the source filename and make clear that the change affects every user of that image.

## The full-screen screen

The pixel editor is an editor mode, separate from game full-screen mode. While it is open, the runtime does not build or lay out the normal editor shell and does not lay out or render the scene viewport. It builds a dedicated UI tree containing only the pixel editor, drawn with the existing UI components and renderer. The normal shell and scene rendering resume only after the editor closes.

Using a real branch in the UI build/render path is deliberate: merely setting the existing panels to invisible would still pay for building the shell behind the editor. The current game full-screen behavior can remain as it is.

The screen has three parts:

- A top bar with Close, the asset and source name, an unsaved marker, Undo/Redo, and Save.
- A large canvas with a checkerboard for transparency, a visible pixel grid at high zoom, and tile boundaries when opened from a tileset.
- A tool and colour area: pencil, eraser, bucket fill, eyedropper, current colour, recent colours, alpha, and zoom/fit.

It should work in portrait and landscape and respect safe areas. The editor fills the available editor window but does not request landscape or change operating-system full-screen state, since that would work against portrait painting on a phone. Narrow layouts put the tools in a compact strip or drawer rather than shrinking them to unusable buttons.

The canvas is drawn by the runtime, not as an ordinary UI image. That lets it use nearest-neighbour sampling, integer screen zoom where possible, a crisp grid and cursor, and redraws limited to the canvas while a stroke is in progress. The rest of the pixel-editor UI is only rebuilt when a control or its state changes.

## Editing model

A pixel document owns a width, height, RGBA pixel buffer, original saved pixels, and its own undo/redo history. It has no renderer or UI dependencies.

First-version tools:

- Pencil draws the current RGBA colour; eraser clears pixels to fully transparent.
- Bucket fill replaces one exact-colour, four-connected region and stops at the image edges.
- Eyedropper selects the pixel's colour, including its alpha, and does not create an undo step.
- Undo and redo cover completed strokes and fills. A drag from press to release is one undo step; eyedropper and zoom changes are not steps. A new edit clears redo.

Changes are recorded as sparse pixel patches rather than copied images. History has a memory or step limit so a large image cannot grow memory without bound. Images above a practical pixel or texture-size limit are rejected before opening, with an explanation.

Undo, redo, and dirty state in the pixel editor are separate from the scene's history and dirty state. Spraying pixels must never become scene edits, and Shift+Z in the pixel editor must not undo a scene change.

Input routing changes for the whole screen while this mode is active. Pointer input captures the canvas during a stroke, including movement or release outside it, and touch gestures support pan and pinch zoom without painting. Keyboard shortcuts for painting, save, close, and local undo/redo go to the pixel editor; all other editor shortcuts and text focus are unavailable until it closes. Escape and the platform back action use the same close path as the Close button.

## Saving and closing

Opening reads the selected source through the project's asset information, decodes it, and remembers the exact source bytes it started from. No scene recovery copy or autosave is involved in image edits.

Saving:

1. Encodes the document to PNG in memory and checks that decoding it reproduces the document's pixels.
2. Reads the source again and compares it with the bytes seen on open. If another process changed it, do not overwrite it; explain the conflict and offer to reload the source or keep the current work. Reloading discards the current edits and therefore requires confirmation.
3. Writes through a temporary file in the same directory followed by replacement/rename where the platform supports it. The editor's file host needs the same operation on the web; a direct write is not enough for a safe image save.
4. Reloads the runtime texture and the asset previews using the saved bytes, without changing image dimensions or asset records, and records the new bytes as the saved baseline.

The panel remains open after Save so more work can be done. A failed write leaves the document dirty and shows the error. If writing succeeds but refreshing the runtime texture fails, report that the file was saved but the preview could not be refreshed; do not imply the save failed.

Closing with no unsaved changes returns immediately. With changes, the pixel editor asks **Save / Discard / Cancel** inside its own screen. Cancel returns to painting; a save failure keeps the editor open; Discard is the only path that drops work. After a clean close or a successful save, the runtime rebuilds the normal shell with the Assets tab still active and the image still selected, then redraws it. Saved changes have already been reloaded, so the thumbnail, tileset preview, and scene view show the result being reviewed.

If play mode is active, opening the pixel editor first leaves play through the normal stop path. This avoids running a play session behind the editor or mixing play-time scene edits with source-image changes.

## Implementation shape

- **Pixel document:** a standalone editor-core module for pixels, operations, sparse history, dirty tracking, and PNG-related limits. It is tested without a window, renderer, or project.
- **PNG encoding:** add an RGBA8 encoder beside the existing decoder, with deterministic output and alpha preserved. The editor uses the existing image decoder to open sources.
- **Pixel editor session:** runtime-owned state containing the document, source identity and baseline bytes, original dimensions, optional tileset grid, canvas texture, view transform, active stroke, and save/conflict state. It is the only thing allowed to mutate the document.
- **Pixel editor UI:** a separate view builder using the existing UI primitives, with explicit actions for controls and a canvas rectangle for drawing and gestures. A dedicated UI shell/tree means normal-shell controls and actions are absent, not covered up.
- **Runtime mode and routing:** open/close transitions, input routing, skipping normal-shell sync and scene rendering, canvas drawing, and restoration of the shell, focus, selection, and redraw state. Canvas textures and transient allocations are released on close.
- **Assets integration:** an Edit action next to the existing image asset actions, with eligibility computed from the actual source rather than the label of the asset kind.

## Delivery order

1. **Document and encoding.** Pixel operations, sparse undo/redo, limits, PNG encode/decode round trips, and tests. No UI changes yet.
2. **Session and source handling.** Open from a selected asset, baseline and dimensions, save with verification and conflict handling, texture reload, and source-write support on native and web. Exercise this without the full UI where possible.
3. **Gated screen and basic tools.** Replace the normal screen while open, draw the canvas and tool UI, handle pointer and touch drawing, pan/zoom, keyboard ownership, and local undo/redo. Verify that the normal shell and scene viewport are not being built or rendered.
4. **Review flow and polish.** Tileset grid, dirty-close choices, Save/Discard/Cancel, restore the selected asset after close, refreshed thumbnails and previews, compact portrait layout, and native/web touch checks.

## Acceptance and coverage

The work is complete when a user can select an editable texture or tileset in Assets, edit pixels full-screen, save or discard deliberately, and close back to that same selected asset with the updated image visible throughout the editor. Non-editable images cannot enter the editor, external changes are not silently overwritten, and painting input cannot affect the scene.

Coverage should include:

- Pixel-operation boundaries, alpha, fill connectivity, undo/redo grouping and limits, and dirty transitions.
- PNG round trips with transparency, plus decoding encoded output before it is allowed to replace a source.
- Eligible and ineligible assets, save failures, external-change conflicts, and cleanup of canvas and session resources.
- Headless editor tests proving that opening gates the normal shell and closes back to the previous Assets selection, that shell actions and shortcuts do not receive input, and that save refreshes the image before review.
- Manual mouse and touch checks on native and web, including portrait and landscape layouts, interrupted strokes, and closing with unsaved work.

Out of scope for this plan: layers, selections, shapes, resizing or re-slicing, animation/frame metadata, new sidecar image formats, image autosave or crash recovery, and agent or MCP access. Keeping pixel operations in the standalone document leaves room to add those later without making this screen depend on them.
