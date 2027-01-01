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
#
# When run interactively, type `o` then Enter to open the printed editor pairing link in the
# system browser (termux-open-url on Termux, xdg-open/open elsewhere).
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
editor_url=${1:-}
relay_port=${2:-8765}
relay_host=${LOOMIS_RELAY_HOST:-127.0.0.1}
advertise_host=$relay_host
public_url=

case "$relay_host" in
    127.0.0.1|localhost|::1)
        # Stable local-only defaults so the OpenCode loopback config works without exporting
        # tokens. LAN mode keeps generating random secrets unless explicitly supplied.
        : "${LOOMIS_MCP_AGENT_TOKEN:=dev-agent}"
        : "${LOOMIS_MCP_EDITOR_TOKEN:=dev-editor}"
        ;;
esac
if [ -z "${LOOMIS_MCP_AGENT_TOKEN:-}" ]; then
    LOOMIS_MCP_AGENT_TOKEN=$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')
fi
if [ -z "${LOOMIS_MCP_EDITOR_TOKEN:-}" ]; then
    LOOMIS_MCP_EDITOR_TOKEN=$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')
fi
export LOOMIS_MCP_AGENT_TOKEN LOOMIS_MCP_EDITOR_TOKEN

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

if [ -n "$public_url" ]; then
    relay_public_url=$public_url
else
    relay_public_url=${LOOMIS_RELAY_PUBLIC_URL:-http://${relay_host}:${relay_port}}
fi
editor_link=$(python3 -c '
import sys, urllib.parse
base, public, token = sys.argv[1:4]
p = urllib.parse.urlsplit(public)
scheme = {"http": "ws", "https": "wss"}.get(p.scheme, p.scheme)
ws = urllib.parse.urlunsplit((scheme, p.netloc, p.path.rstrip("/"), "", "")) + "/editor"
print(base + "#" + urllib.parse.urlencode({"agentRelay": ws, "agentToken": token}))
' "$editor_url" "$relay_public_url" "$LOOMIS_MCP_EDITOR_TOKEN")

if [ "$relay_host" != "127.0.0.1" ] && [ "$relay_host" != "localhost" ]; then
    printf '%s\n' "Relay listening on ${advertise_host}:${relay_port}. Make sure the static editor is also reachable at the printed editor URL." >&2
fi

python3 "$script_dir/tools/editor_mcp_relay.py" --host "$relay_host" --port "$relay_port" \
    ${public_url:+--public-url "$public_url"} --editor-url "$editor_url" &
relay_pid=$!
watcher_pid=

cleanup() {
    if [ -n "$watcher_pid" ]; then
        kill "$watcher_pid" 2>/dev/null || true
    fi
    kill "$relay_pid" 2>/dev/null || true
    wait "$relay_pid" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 0' INT TERM

launch_browser() {
    if [ -n "${LOOMIS_OPEN_COMMAND:-}" ]; then
        "$LOOMIS_OPEN_COMMAND" "$editor_link" >/dev/null 2>&1 &
    elif command -v termux-open-url >/dev/null 2>&1; then
        termux-open-url "$editor_link" >/dev/null 2>&1 &
    elif command -v termux-open >/dev/null 2>&1; then
        termux-open "$editor_link" >/dev/null 2>&1 &
    elif command -v xdg-open >/dev/null 2>&1; then
        xdg-open "$editor_link" >/dev/null 2>&1 &
    elif command -v open >/dev/null 2>&1; then
        open "$editor_link" >/dev/null 2>&1 &
    else
        printf '%s\n' "Open this link in a browser: $editor_link" >&2
    fi
}

if [ -t 0 ]; then
    printf '%s\n' "Press o then Enter to open the editor in the browser." >&2
    (
        while kill -0 "$relay_pid" 2>/dev/null; do
            sleep 1
        done
        kill -TERM $$ 2>/dev/null || true
    ) &
    watcher_pid=$!
    while IFS= read -r line; do
        case "$line" in
            o|O) launch_browser ;;
        esac
    done
else
    while kill -0 "$relay_pid" 2>/dev/null; do
        sleep 1
    done
fi
exit 1
