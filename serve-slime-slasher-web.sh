#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
web_dir="$script_dir/zig-out/slime-slasher-web"
port=${1:-8772}

if [ ! -f "$web_dir/loomis_slime_slasher.wasm" ] ||
   [ ! -f "$web_dir/slime_slasher.pack" ] ||
   [ ! -f "$web_dir/scenes/slime_glade.scene" ]; then
    printf '%s\n' 'Slime Slasher web build not found. Run zig build slime-slasher-web first.' >&2
    exit 1
fi

printf 'Slime Slasher: http://127.0.0.1:%s/\n' "$port"
exec python3 -m http.server "$port" --bind 0.0.0.0 --directory "$web_dir"
