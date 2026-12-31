#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$script_dir"
binary="$script_dir/zig-out/loomis_editor_native"
project="$script_dir/apps/editor/project"
if [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ]; then
    project="$1"
    shift
fi

if [ ! -x "$binary" ]; then
    printf '%s\n' 'Native editor build not found. Run ./build.sh native first.' >&2
    exit 1
fi

exec "$binary" "$project" "$@"
