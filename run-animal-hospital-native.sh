#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$script_dir"
binary="$script_dir/zig-out/loomis_animal_hospital_native"
pack="$script_dir/zig-out/animal-hospital-project/animal_hospital.pack"
project="$script_dir/apps/animal-hospital/project"

if [ ! -x "$binary" ] || [ ! -f "$pack" ]; then
    printf '%s\n' 'Animal Hospital native build not found. Run ./build.sh animal-hospital-native first.' >&2
    exit 1
fi

exec "$binary" \
    "$pack" \
    "$project/scripts/main.luau" \
    "$project/scenes/hospital.scene" \
    "$project/levels/hospital.llevel" \
    "$script_dir/apps/editor/assets/LatoLatin-Regular.ttf" \
    "$@"
