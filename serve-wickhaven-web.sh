#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
web_dir="$script_dir/zig-out/wickhaven-web"
port=${1:-8773}

if [ ! -f "$web_dir/loomis_editor.wasm" ] || [ ! -f "$web_dir/project/loomis.project" ]; then
    printf '%s\n' 'Wickhaven web build not found. Run ./build.sh wickhaven-web first.' >&2
    exit 1
fi

printf 'Wickhaven web player: http://127.0.0.1:%s/\n' "$port"
exec python3 -m http.server "$port" --bind 0.0.0.0 --directory "$web_dir"
