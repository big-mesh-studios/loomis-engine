#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$script_dir"
binary="$script_dir/zig-out/loomis_wickhaven_native"
project="$script_dir/apps/wickhaven/project"
font="$script_dir/apps/editor/assets/LatoLatin-Regular.ttf"

if [ ! -x "$binary" ]; then
    printf '%s\n' 'Wickhaven native build not found. Run ./build.sh wickhaven-native first.' >&2
    exit 1
fi

exec "$binary" "$project" "$font" "$@"
