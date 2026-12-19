#!/usr/bin/env bash
# Build the pinned RmlUi 6.3 and Luau 0.751 prefixes required by the browser editor.
#
# Usage: tools/build_web_deps.sh
# Optional arguments: <RmlUi source dir> <Luau source dir>
# Prefixes are installed under ${LOOMIS_WEB_DEPS_PREFIX:-${LOOMIS_DEPS_PREFIX:-$HOME/.local/share/loomis}}:
#   rmlui/6.3, rmlui/6.3-wasm, luau/0.751, luau/0.751-wasm/lib
# Existing prefixes are reused so the script can be called every build and cached in CI.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tools/deps.env
source "$root/tools/deps.env"
prefix_root="$LOOMIS_WEB_DEPS_PREFIX"
rmlui_src=${1:-}
luau_src=${2:-}

rmlui_native="$prefix_root/rmlui/$LOOMIS_RMLUI_VERSION"
rmlui_wasm="$prefix_root/rmlui/$LOOMIS_RMLUI_VERSION-wasm"
luau_local="$prefix_root/luau/$LOOMIS_LUAU_VERSION"
luau_wasm="$prefix_root/luau/$LOOMIS_LUAU_VERSION-wasm/lib"

if [ -f "$rmlui_wasm/lib/librmlui.a" ] && [ -f "$luau_wasm/libLuau.VM.a" ] && [ -f "$luau_local/include/VM/lua.h" ]; then
  echo "web dependencies already present under $prefix_root"
  exit 0
fi

emxx=$(loomis_find_emxx || true)
if [ -z "$emxx" ]; then
  echo "could not find em++ (activate emsdk or set EMXX)" >&2
  exit 2
fi
emxx=$(readlink -f "$emxx")
emdir=$(dirname "$emxx")
emcmake="$emdir/emcmake"
if [ ! -x "$emcmake" ]; then
  echo "could not find emcmake next to $emxx" >&2
  exit 2
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/loomis-web-deps.XXXXXX")
trap 'rm -rf "$work"' EXIT

if [ ! -f "$rmlui_wasm/lib/librmlui.a" ]; then
  if [ -z "$rmlui_src" ]; then
    rmlui_src="$work/RmlUi-$LOOMIS_RMLUI_VERSION"
    git clone --depth 1 --branch "$LOOMIS_RMLUI_VERSION" https://github.com/mikke89/RmlUi.git "$rmlui_src"
  fi
  "$root/spikes/rmlui/build_deps.sh" "$rmlui_src" "$rmlui_native" "$rmlui_wasm" "$emxx"
fi

if [ ! -f "$luau_wasm/libLuau.VM.a" ] || [ ! -f "$luau_local/include/VM/lua.h" ]; then
  if [ -z "$luau_src" ]; then
    luau_src="$work/luau-$LOOMIS_LUAU_VERSION"
    git clone --depth 1 --branch "$LOOMIS_LUAU_VERSION" https://github.com/luau-lang/luau.git "$luau_src"
  fi
  mkdir -p "$luau_local/include" "$luau_wasm"
  rm -rf "$luau_local/include/VM" "$luau_local/include/Compiler" "$luau_local/include/Ast" "$luau_local/include/Common"
  cp -a "$luau_src/VM/include" "$luau_local/include/VM"
  cp -a "$luau_src/Compiler/include" "$luau_local/include/Compiler"
  cp -a "$luau_src/Ast/include" "$luau_local/include/Ast"
  cp -a "$luau_src/Common/include" "$luau_local/include/Common"

  build="$work/luau-wasm-build"
  "$emcmake" cmake -S "$luau_src" -B "$build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DLUAU_BUILD_CLI=OFF \
    -DLUAU_BUILD_TESTS=OFF \
    -DLUAU_BUILD_WEB=OFF \
    -DLUAU_BUILD_SHARED=OFF \
    -DCMAKE_CXX_FLAGS="-fexceptions" \
    -DCMAKE_C_FLAGS="-fexceptions"
  cmake --build "$build" --target Luau.VM Luau.Compiler Luau.Ast Luau.Bytecode Luau.Common -j2
  cp "$build"/libLuau.*.a "$luau_wasm/"
fi

echo "web dependencies ready:"
echo "  RmlUi wasm prefix: $rmlui_wasm"
echo "  Luau headers:      $luau_local/include"
echo "  Luau wasm libs:    $luau_wasm"
