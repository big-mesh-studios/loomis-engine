# Editor agent relay

The web editor can optionally connect out to a separate relay process that exposes an MCP
endpoint for agents. The editor itself stays a static site: building or opening it normally does
not require Python, a relay, or any special server. GitHub Pages can host the editor unchanged.
The native editor can also connect outbound to the same relay with `--agent-relay` and
`--editor-token` (see below).

```
static editor tab  --outbound WebSocket-->  relay  <--HTTP MCP--  agent
```

The editor sends the relay its normal versioned query/command requests. The relay turns those
into MCP tools and waits for the editor tab to answer. The relay never edits project files.
Commands run on the editor's main loop through the same document/history operations as the UI,
so edits appear on the next frame and are undoable with the normal editor history.

## Local use

Build the web editor, then use the convenience launcher to start the static editor and relay
together:

```sh
./build.sh web
./serve-editor-web-mcp.sh
```

The launcher serves the editor on port 8000 and the relay on port 8765 and stops both on Ctrl+C.
By default it listens on loopback (`127.0.0.1`), so the printed link is a secure-context
`http://127.0.0.1` URL and the relay is not exposed on the network. In loopback mode the
launchers default to the stable local tokens `dev-agent` (agent) and `dev-editor` (editor) when
`LOOMIS_MCP_AGENT_TOKEN` / `LOOMIS_MCP_EDITOR_TOKEN` are unset, so the local OpenCode config works
without exporting them. Use `LOOMIS_DEV_HOST=0.0.0.0 ./serve-editor-web-mcp.sh` to listen on the
LAN and print a link using the device's LAN address for browsers on other devices; in LAN mode
leave the tokens unset to generate random secrets or supply strong values explicitly.

To run the pieces separately—for example while using the native editor so the static web server
is not started—use:

```sh
./serve-editor-web.sh 8000    # only when you want the web editor
./serve-editor-mcp.sh         # relay only
```

Both launchers accept `o` followed by Enter while running in an interactive terminal to open the
printed editor pairing link in the system browser (`termux-open-url` on Termux, `xdg-open` or
`open` elsewhere).

`serve-editor-mcp.sh` accepts an editor URL and relay port (`./serve-editor-mcp.sh
http://127.0.0.1:8000/ 8765`). It uses the same loopback token defaults. Set
`LOOMIS_RELAY_HOST=0.0.0.0` when the relay needs to be reachable from a mobile browser on the
LAN; the printed link then uses the LAN address and tokens are generated randomly unless supplied.

The relay prints three things:

- an MCP URL (`http://127.0.0.1:8765/mcp`) and an agent bearer token;
- an editor link that is the static editor URL plus a fragment containing the WebSocket URL and
  a separate editor token.

Open that editor link in the browser tab you want agents to control. The editor's own status bar
shows the relay state at its bottom-right end. Opening the editor without the fragment opens no agent
connection and does not load any relay configuration.

Point the MCP client at the printed MCP URL with `Authorization: Bearer <agent token>`. The
relay has separate secrets for agents and editors, so an agent token cannot register as an
editor.

## GitHub Pages and other static hosts

The built `zig-out/editor-web` directory can be uploaded to GitHub Pages as-is. The normal page
continues to work without an agent connection.

## Native editor

The native SDL3 editor can connect outbound to the same relay. It prints a ready-to-run native
command line with the relay URL and editor token. For example, with fixed tokens:

```sh
LOOMIS_MCP_EDITOR_TOKEN=dev-editor LOOMIS_MCP_AGENT_TOKEN=dev-agent \
  ./serve-editor-mcp.sh http://127.0.0.1:8000/ 8765

./run-editor-native.sh \
  --agent-relay ws://127.0.0.1:8765/editor \
  --editor-token dev-editor
```

`--mcp-relay` is accepted as an alias for `--agent-relay`; `--agent-token` is accepted as an
alias for `--editor-token`. The URL can also come from `LOOMIS_AGENT_RELAY` /
`LOOMIS_MCP_RELAY_URL` and the editor token from `LOOMIS_MCP_EDITOR_TOKEN` /
`LOOMIS_AGENT_TOKEN`. Native relay support currently uses plain `ws://`; use a loopback TLS
tunnel if the relay is remote. Requests are still executed on the editor's main loop, and the
status bar shows the relay connection state.

## Connecting OpenCode

Set the agent token in the environment (use the same value passed to the relay as
`LOOMIS_MCP_AGENT_TOKEN` or `--agent-token`), then add the relay as a remote MCP server in
OpenCode V2 config (`~/.config/opencode/opencode.jsonc` or project `opencode.jsonc`):

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "servers": {
      "loomis-editor": {
        "type": "remote",
        "url": "http://127.0.0.1:8765/mcp",
        "oauth": false,
        "headers": {
          "Authorization": "Bearer {env:LOOMIS_MCP_AGENT_TOKEN}"
        }
      }
    }
  }
}
```

Run `opencode mcp list` to confirm the server is connected. OpenCode reloads MCP config on save;
`/reload` forces a full reload. The MCP URL is the `public-url` plus `/mcp` (printed by the
relay).

A page served over HTTPS can only open a `wss://` WebSocket. The local relay above speaks plain
HTTP/WebSocket, so it works with a locally served (`http://`) editor. For GitHub Pages, deploy
the relay behind a TLS reverse proxy and start it with the public addresses:

```sh
python3 tools/editor_mcp_relay.py \
  --host 127.0.0.1 --port 8765 \
  --public-url https://relay.example.com \
  --editor-url https://user.github.io/repo/ \
  --allow-origin https://user.github.io
```

The printed editor link then contains the `wss://` relay URL. Put the relay behind TLS and do
not expose it without authentication. Tokens are generated on every start unless
`LOOMIS_MCP_AGENT_TOKEN` / `LOOMIS_MCP_EDITOR_TOKEN` (or the matching flags) are supplied.

## Current surface

Queries:

- `editor_get_state`: scene name, revision, dirty flag, selection, and undo/redo status
- `editor_capture_view`: return the rendered web editor as an MCP PNG image, optionally cropped to
  the viewport, with dimensions, scene name, and revision metadata
- `scene_get_tree` and `scene_get_node` (node details include components and behaviour names)
- `schema_list_components`: component fields, kinds, defaults, ranges, and enum choices
- `schema_list_behaviors`: script-declared behaviors, owning scripts, parameters, kinds,
  defaults, ranges, choices, and data schemas
- `project_list_scenes`: scene paths, active scene, and dirty flags
- `asset_list`: asset catalog entries with kind, name, path, load status, and detail
- `tilemap_get_state`: active tilemap/tileset, dimensions, active layer, palette tile, layers,
  and the active tileset's per-tile collision flags
- `tilemap_set_tile_flags`: set per-tile collision metadata on a tileset (bit 1 solid,
  bit 2 water, bit 4 hazard) and invalidate cached tilemap collision masks
- `pixel_editor_get_state` and `pixel_editor_get_pixel`: open pixel document and RGBA pixel reads
- `prefab_get_edit_state`: whether a prefab source session is open, its name, and dirty state
- `prefab_inspect_instance`: source and added child nodes with prefab-local ids and parents
- `script_list`, `script_get`: project scripts with paths, selection, compile diagnostics,
  declared behavior names, and optional full source
- `code_editor_get_state`: open Luau script, dirty state, buffer revision, caret, diagnostics,
  saved compile status, and current buffer source

Commands:

- Node authoring: create group, create built-in cube, rename, transform, visibility, lock/unlock,
  reparent, duplicate, and subtree delete
- Components: add, remove, set a field, and clear a field back to its default
- Behaviors and scripts on nodes: attach/remove script-declared behaviors, override/clear behavior
  parameters, and set/clear a node's script attachment
- Scripts and Luau code editor: create/select/reload scripts, open/close the built-in code editor,
  revert or save the buffer, set the entire buffer, or replace a byte range. Buffer edits require
  `expected_buffer_revision` from `code_editor_get_state` and stay in memory until
  `code_editor_save`
- Selection and presentation: select nodes, set panel, tool, gizmo, reset the viewport camera
- History and saving: undo, redo, `project_save`
- Project scenes: create a scene, open another scene by path
- Model assets: import/replace `.lmdef` source text and delete unreferenced imported models
- Tilemaps: create a tilemap node, add/select a layer, choose a palette tile, set cells with
  undoable tilemap edits, and toggle per-tile collision flags in Tools → Tile Authoring
- Pixel editor: open a PNG texture/tileset, set pixels or flood-fill, undo/redo, save PNG, close
- Prefabs: place an existing healthy prefab asset, promote a regular node subtree into a new
  prefab asset, open/save/finish prefab source sessions, inspect instance children, and override
  child transform/visibility/component-field overrides or remove a child from an instance
- Play mode: enter/leave through the editor's normal validation and forked-world path

Scene-document commands require `expected_revision` from the latest read. If the user edits in
between, the command returns a conflict instead of overwriting that change. The revision also
changes on undo/redo and when another document is loaded. Commands reject locked nodes and edits
inside prefab instance trees. Code editor commands use a separate `expected_buffer_revision`
because script buffers are runtime-owned, not part of the scene document history; closing a dirty
editor fails unless `discard=true` is passed explicitly.

Saving uses whichever path the open editor already uses (project folder, browser storage, or
download), so an agent does not get a separate filesystem capability. A successful save does not
change the document revision and does not add an undo entry. Code editor Luau diagnostics may be
pending immediately after an edit; re-read `code_editor_get_state` after a frame to see updated
analysis.

Rendered view capture is currently specific to the web editor; the native editor does not yet
provide the image source.

Still not exposed: importing/deleting asset kinds other than model definitions, tileset/tilemap
asset creation and palette editing beyond cell writes, prefab behavior overrides, adding prefab
children, apply/revert/break-link/unpack operations, reference image and model param/override
authoring, and level/terrain/data asset authoring. A browser refresh discards unsaved changes
just as it does for manual edits.
