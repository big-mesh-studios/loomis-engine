#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
web_dir="$script_dir/zig-out/editor-web"
port=${1:-8000}

if [ ! -f "$web_dir/project/loomis.project" ]; then
    printf '%s\n' 'Web editor build not found. Run ./build.sh web first.' >&2
    exit 1
fi

exec python3 -m http.server "$port" --bind 0.0.0.0 --directory "$web_dir"
