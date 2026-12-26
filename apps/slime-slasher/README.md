# Loomis Slime Slasher (Phase 8 2D example)

A small, generic top-down 2D hack-and-slash game that demonstrates the Loomis editor's
2D tile-game workflow, authored sprites, shared ECS HUD, Luau gameplay, and mobile touch
controls. It is an editor-openable Loomis project and also has a thin standalone browser
host. All art is CC0 (see [`project/assets/CREDITS.md`](project/assets/CREDITS.md)).

The gameplay loop is deliberately simple and original:

- You are a generic knight with a sword in a small glade of short grass, long grass, and a
  stone path/plaza.
- Slimes chase you in real time and deal contact damage with a short invulnerability window.
- Slash in an arc around your facing direction to clear three waves of slimes (4, 6, then 8
  tougher elites). Score 10 per slime, keep an eye on your 5 HP, and retry after falling or
  clearing the glade.
- The camera follows the hero, clamped inside the authored map. The glade is a layered
  authored tilemap (`Ground` + `Details`), and every actor, effect, HUD label, and touch
  control is an authored scene entity driven by Luau through reflected ECS fields.

## Controls

| Action | Desktop | Touch / mobile |
| --- | --- | --- |
| Move | `WASD` or arrow keys | On-screen `ui.Joystick` (bottom-left) |
| Slash | `F`, `E`, `Enter`, or click in the play viewport (standalone web also accepts `Space`) | Round `ATK` button (bottom-right) |
| Retry | Slash after winning or falling | Tap `ATK` after winning or falling |

The joystick and `ATK` button are shared `ui.Joystick` / `ui.Button` widgets, reusing the
same pattern as Animal Hospital. They are always present in the HUD (so desktop play also
shows where the touch controls are); the joystick feeds the page's `loomis.move_input` axes
and the button emits `ui.press` / `ui.release` script events. Desktop input and touch input
go through the same `input_axis` / HUD event -> Luau path.

## Project layout

```text
apps/slime-slasher/
  project/
    loomis.project
    scenes/slime_glade.scene      -- Camera2D, layered tilemap, 12 pooled slimes, Player, Sword, HUD + touch
    assets/
      tiles.png                   -- 4x2 atlas: short grass, long grass, flowers, stone variants
      hero.png, slime.png, sword.png
      font.pgm
      glade.tileset, glade.tilemap
      CREDITS.md                  -- Kenney CC0 Tiny Dungeon + Tiny Town provenance/license
    scripts/
      rules.luau                  -- tuning tables (loadable with require("rules"))
      game.luau                   -- gameplay/AI/combat/waves/HUD/touch/hot-reload state
    scenarios/slime_slasher.lscenario
  tools/generate_project.zig       -- deterministic scene/tileset/tilemap generator
  src/runtime.zig                 -- thin standalone shared-project host (2D tilemap + sprites + HUD)
  src/main_native.zig             -- SDL3 + OpenGL 3.3 host
  src/main_web.zig                -- wasm entry exports
  web/index.html                  -- standalone browser page with fullscreen control
```

The authored scene is the source of truth. Sprites reference textures with a stable
`render.Sprite.texture_asset` ID (`ui.texture.idFromName` of the manifest texture name); the
editor and standalone host resolve that ID to the transient GPU handle before rendering.
The 12 slime entities are authored hidden and reused as a pool by the script, so gameplay
does not need runtime texture handles.

## Run

### In the editor

```sh
./build.sh native
./run-editor-native.sh apps/slime-slasher/project
```

Or open the project folder in the browser editor. Select `Main Camera 2D` and press Play /
Play Here. The editor's 2D viewport shows the same tilemap, sprites, and HUD as standalone
play; selecting `Player` in the scene tree shows the `render.Sprite` fields (including the
texture asset picker), and the Assets panel's Place action on a texture creates a new sprite
node at the drop/default position or assigns the texture to a selected sprite/`ui.Image`.

### Headless project check (scenario)

```sh
./build.sh smoke-test
./zig-out/loomis_editor_headless_smoke apps/slime-slasher/project \
  apps/editor/assets/LatoLatin-Regular.ttf --scenarios
```

The scenario runs the real `game.luau` through the shared play runtime and covers startup HUD
state, keyboard movement, facing + slash hit detection, score update, `ui.joystick` events,
and the authored `Touch Attack` button's `ui.press` / `ui.release` path. The scenario
directives `press = <node>` and `release = <node>` emit the same numbered `ui.press` /
`ui.release` events the UI input bridge produces.

### Standalone native build

```sh
./bootstrap.sh
./build.sh slime-slasher-native
./run-slime-slasher-native.sh
```

### Standalone browser build

```sh
zig build slime-slasher-web
./serve-slime-slasher-web.sh     # serves zig-out/slime-slasher-web on port 8772
# open http://127.0.0.1:8772/index.html (use the machine's LAN address from a phone)
```

`zig build slime-slasher-cook` builds just the cooked pack. The standalone host reads the
authored scene, tileset, tilemap, cooked pack, and TTF font through the shared
`platform/web/host.js` (which also supports the existing Animal Hospital level payload).
On Termux, Zig's native `assetc` link step may be unavailable; the checked-in
`zig-out/bin/loomis-assetc` binary (or a desktop build) can cook the pack manually:

```sh
./zig-out/bin/loomis-assetc cook apps/slime-slasher/project \
  zig-out/slime-slasher-web/slime_slasher.pack
```

## Gameplay script notes

- `game.luau` keeps authoritative run state in a plain Lua table and pushes visuals every
  frame through the existing reflected API (`set_position2d`, `set_vector`, `set_field`,
  `set_text`, `play_sound`-free). It never touches GPU handles.
- Touch joystick updates the authored `ui.Joystick` fields so the knob visually follows the
  finger, and calls `loomis.set_move_input`; `ui.press` on `Touch Attack` edge-triggers a
  slash in the same frame sequence as pressing `F`.
- Player invulnerability flashes the hero tint; slimes squash/wobble, pop in, flash on hit,
  shrink/fade on death, and separate from each other while chasing. Wave 3 slimes have 2 HP
  and an elite tint.
- `on_save_state` / `on_load_state` preserve run state across native/browser script hot
  reload. `on_load_state` rebinds HUD/touch entities and event subscriptions.
- `rules.luau` is a plain `require("rules")` module; edit tuning values and reload.

## Future exploration

The example needed hand-prepared CC0 pixel art and atlas assembly; a lightweight in-editor
pixel/atlas/animator workflow is out of scope for now but is recorded as a future idea in
[`docs/sprite-authoring-plan.md`](../../docs/sprite-authoring-plan.md).
