#!/bin/sh
# Start the agent relay for the static web editor. This does not serve the editor itself:
# serve zig-out/editor-web with any static server (for example ./serve-editor-web.sh) and
# open the pairing link printed by this command.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
editor_url=${1:-http://127.0.0.1:8000/}
port=${2:-8765}

exec python3 "$script_dir/tools/editor_mcp_relay.py" --port "$port" --editor-url "$editor_url"
