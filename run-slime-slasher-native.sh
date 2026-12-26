#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$script_dir"
binary="$script_dir/zig-out/loomis_slime_slasher_native"
pack="$script_dir/zig-out/slime-slasher-project/slime_slasher.pack"
project="$script_dir/apps/slime-slasher/project"

if [ ! -x "$binary" ] || [ ! -f "$pack" ]; then
    printf '%s\n' 'Slime Slasher native build not found. Run ./build.sh slime-slasher-native first.' >&2
    exit 1
fi

exec "$binary" \
    "$pack" \
    "$project/scripts/game.luau" \
    "$project/scenes/slime_glade.scene" \
    "$project/assets/glade.tileset" \
    "$project/assets/glade.tilemap" \
    "$script_dir/apps/editor/assets/LatoLatin-Regular.ttf" \
    "$@"
