#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
web_dir="$script_dir/zig-out/animal-hospital-web"
port=${1:-8771}

if [ ! -f "$web_dir/loomis_animal_hospital.wasm" ] ||
   [ ! -f "$web_dir/animal_hospital.pack" ] ||
   [ ! -f "$web_dir/scenes/hospital.scene" ] ||
   [ ! -f "$web_dir/levels/hospital.llevel" ]; then
    printf '%s\n' 'Animal Hospital web build not found. Run ./build.sh animal-hospital-web first.' >&2
    exit 1
fi

printf 'Animal Hospital: http://127.0.0.1:%s/\n' "$port"
exec python3 -m http.server "$port" --bind 0.0.0.0 --directory "$web_dir"
