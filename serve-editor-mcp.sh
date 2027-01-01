#!/bin/sh
# Start the agent relay only. The web editor stays a separate static server so it can be stopped
# independently and the native editor can use the same relay instead.
#
#   ./serve-editor-web.sh 8000                 # in one terminal (or any static host)
#   ./serve-editor-mcp.sh [editor_url] [port]  # in another terminal
#
# No editor_url means http://127.0.0.1:8000/. To expose the relay to a mobile browser that does
# not share Termux's loopback interface, set LOOMIS_RELAY_HOST=0.0.0.0. The script then uses this
# device's LAN address in the printed editor link and public MCP URL.
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
editor_url=${1:-}
relay_port=${2:-8765}
relay_host=${LOOMIS_RELAY_HOST:-127.0.0.1}
advertise_host=$relay_host
public_url=

if [ "$relay_host" = "127.0.0.1" ] || [ "$relay_host" = "localhost" ] || [ "$relay_host" = "::1" ]; then
    # Stable local-only defaults so the checked-in OpenCode loopback config works without
    # exporting tokens. LAN mode keeps generating random tokens unless explicitly supplied.
    : "${LOOMIS_MCP_AGENT_TOKEN:=dev-agent}"
    : "${LOOMIS_MCP_EDITOR_TOKEN:=dev-editor}"
    export LOOMIS_MCP_AGENT_TOKEN LOOMIS_MCP_EDITOR_TOKEN
fi

if [ -z "$editor_url" ] || [ "$relay_host" = "0.0.0.0" ]; then
    if [ "$relay_host" = "0.0.0.0" ]; then
        advertise_host=$(python3 -c '
import socket
try:
    probe = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    probe.connect(("8.8.8.8", 80))
    address = probe.getsockname()[0]
    probe.close()
    print(address if address and not address.startswith("127.") else "127.0.0.1")
except OSError:
    print("127.0.0.1")
')
    fi
    editor_url=${editor_url:-http://${advertise_host}:8000/}
    public_url="http://${advertise_host}:${relay_port}"
fi

if [ "$relay_host" != "127.0.0.1" ] && [ "$relay_host" != "localhost" ]; then
    printf '%s\n' "Relay listening on ${advertise_host}:${relay_port}. Make sure the static editor is also reachable at the printed editor URL." >&2
fi

exec python3 "$script_dir/tools/editor_mcp_relay.py" --host "$relay_host" --port "$relay_port" \
    ${public_url:+--public-url "$public_url"} --editor-url "$editor_url"
