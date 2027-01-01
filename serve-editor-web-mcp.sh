#!/bin/sh
# Convenience launcher: static web editor + MCP relay in one foreground process.
#
#   ./serve-editor-web-mcp.sh [web_port] [relay_port]
#
# Stops both servers together on Ctrl+C. For native editing, keep using the relay-only
# ./serve-editor-mcp.sh so the static web server is not started.
#
# By default both services listen on loopback (127.0.0.1), which keeps the editor in a secure
# context for browser folder access and avoids exposing the relay on the network. Set
# LOOMIS_DEV_HOST=0.0.0.0 to serve the LAN; the printed editor link then uses this device's LAN
# address for browsers on another device.
#
# When run interactively, type `o` then Enter to open the printed editor pairing link in the
# system browser (termux-open-url on Termux, xdg-open/open elsewhere).
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
web_dir="$script_dir/zig-out/editor-web"
web_port=${1:-8000}
relay_port=${2:-8765}
dev_host=${LOOMIS_DEV_HOST:-127.0.0.1}

if [ ! -f "$web_dir/project/loomis.project" ]; then
    printf '%s\n' 'Web editor build not found. Run ./build.sh web first.' >&2
    exit 1
fi

advertise_host=$dev_host
if [ "$dev_host" = "0.0.0.0" ]; then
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
    printf '%s\n' "Serving web editor and relay on the local network at ${advertise_host}." >&2
fi

case "$dev_host" in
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

editor_url="http://${advertise_host}:${web_port}/"
relay_ws_url="ws://${advertise_host}:${relay_port}/editor"
editor_link=$(python3 -c '
import sys, urllib.parse
base, relay, token = sys.argv[1:4]
print(base + "#" + urllib.parse.urlencode({"agentRelay": relay, "agentToken": token}))
' "$editor_url" "$relay_ws_url" "$LOOMIS_MCP_EDITOR_TOKEN")

python3 -m http.server "$web_port" --bind "$dev_host" --directory "$web_dir" &
static_pid=$!
python3 "$script_dir/tools/editor_mcp_relay.py" \
    --host "$dev_host" --port "$relay_port" \
    --public-url "http://${advertise_host}:${relay_port}" \
    --editor-url "$editor_url" &
relay_pid=$!
watcher_pid=

cleanup() {
    if [ -n "$watcher_pid" ]; then
        kill "$watcher_pid" 2>/dev/null || true
    fi
    kill "$static_pid" "$relay_pid" 2>/dev/null || true
    wait "$static_pid" 2>/dev/null || true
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
        while kill -0 "$static_pid" 2>/dev/null && kill -0 "$relay_pid" 2>/dev/null; do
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
    while kill -0 "$static_pid" 2>/dev/null && kill -0 "$relay_pid" 2>/dev/null; do
        sleep 1
    done
fi

# If either server exits or input closes, clean up the other instead of leaving a half-running
# stack.
exit 1
