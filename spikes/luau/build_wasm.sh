#!/usr/bin/env bash
# Build the browser/wasm Luau direct-binding probe.
#
# Usage: spikes/luau/build_wasm.sh /path/to/luau-wasm-build /path/to/em++
#   luau-wasm-build contains the Emscripten-built static Luau libraries from the pinned
#   Luau 0.751 source tree (LUAU_BUILD_CLI=OFF, LUAU_BUILD_TESTS=OFF, LUAU_BUILD_WEB=OFF,
#   compiled with -fexceptions so Luau errors/pcall are catchable in wasm).
#
# Output: spikes/luau/build_wasm/luau_probe.mjs and .wasm. Then run:
#   node spikes/luau/wasm_test.mjs
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 /path/to/luau-wasm-build /path/to/em++" >&2
  exit 2
fi

build_dir=$1
emxx=$2
source_dir=${LUAU_SOURCE_DIR:-"$(cd "$build_dir/.." && pwd)/luau-0.751"}
here=$(cd "$(dirname "$0")" && pwd)
out=${LOOMIS_LUAU_WASM_OUT:-"$here/build_wasm"}
mkdir -p "$out"

"$emxx" -O2 -std=c++17 -fexceptions \
  -I"$source_dir/VM/include" -I"$source_dir/Compiler/include" \
  -I"$source_dir/Ast/include" -I"$source_dir/Common/include" \
  "$here/bridge.cpp" \
  -Wl,--start-group \
  "$build_dir/libLuau.VM.a" "$build_dir/libLuau.Compiler.a" \
  "$build_dir/libLuau.Ast.a" "$build_dir/libLuau.Bytecode.a" \
  "$build_dir/libLuau.Common.a" \
  -Wl,--end-group \
  --no-entry \
  -sMODULARIZE=1 -sEXPORT_ES6=1 -sENVIRONMENT=node,web \
  -sALLOW_MEMORY_GROWTH=0 \
  -sEXPORTED_FUNCTIONS='["_loomis_luau_coroutine_probe","_malloc","_free"]' \
  -sEXPORTED_RUNTIME_METHODS='["HEAPF64","HEAPU8"]' \
  -o "$out/luau_probe.mjs"

echo "built $out/luau_probe.mjs and $out/luau_probe.wasm"
