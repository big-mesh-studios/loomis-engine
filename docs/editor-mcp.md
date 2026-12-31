# Editor agent relay

The web editor can optionally connect out to a separate relay process that exposes an MCP
endpoint for agents. The editor itself stays a static site: building or opening it normally does
not require Python, a relay, or any special server. GitHub Pages can host the editor unchanged.

```
static editor tab  --outbound WebSocket-->  relay  <--HTTP MCP--  agent
```

The editor sends the relay its normal versioned query/command requests. The relay turns those
into MCP tools and waits for the editor tab to answer. The relay never edits project files.
Commands run on the editor's main loop through the same document/history operations as the UI,
so edits appear on the next frame and are undoable with the normal editor history.

## Local use

Build the static editor and serve it with any static server:

```sh
./build.sh web
./serve-editor-web.sh 8000
```

In another terminal, start the relay:

```sh
./serve-editor-mcp.sh http://127.0.0.1:8000/ 8765
```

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
- `scene_get_tree` and `scene_get_node` (node details include components and behaviour names)
- `schema_list_components`: component fields, kinds, defaults, ranges, and enum choices
- `project_list_scenes`: scene paths, active scene, and dirty flags

Commands:

- Node authoring: create group, create built-in cube, rename, transform, visibility, lock/unlock,
  reparent, duplicate, and subtree delete
- Components: add, remove, set a field, and clear a field back to its default
- Selection and presentation: select nodes, set panel, tool, gizmo, reset the viewport camera
- History and saving: undo, redo, `project_save`
- Project scenes: create a scene, open another scene by path
- Play mode: enter/leave through the editor's normal validation and forked-world path

Document-changing commands require `expected_revision` from the latest read. If the user edits
in between, the command returns a conflict instead of overwriting that change. The revision also
changes on undo/redo and when another document is loaded. Commands reject locked nodes and edits
inside prefab instance trees.

Saving uses whichever path the open editor already uses (project folder, browser storage, or
download), so an agent does not get a separate filesystem capability. A successful save does not
change the document revision and does not add an undo entry.

Still not exposed: script/code editing and file creation, asset import/catalog operations,
behaviour add/remove and parameter editing (the script-declared schema is not wired into the
catalog yet), and prefab source/override authoring. A browser refresh discards unsaved changes
just as it does for manual edits.
