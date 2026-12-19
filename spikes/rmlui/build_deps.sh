#!/usr/bin/env bash
# Build the pinned RmlUi 6.3 core + GL3 backend libraries for the native/spike and wasm hosts.
#
# Usage:
#   spikes/rmlui/build_deps.sh /path/to/RmlUi-6.3 /path/to/native-prefix /path/to/wasm-prefix [em++]
#
# RmlUi sources are pinned externally (tag 6.3) like Luau; they are not committed. The output
# prefixes contain:
#   include/RmlUi/...                     RmlUi public headers
#   backends/RmlUi_Renderer_GL3.{h,cpp}   RmlUi's GL3/WebGL2 render interface
#   backends/RmlUi_Include_GL3.h          glad header used by the native GL3 renderer
#   lib/librmlui.a                        RmlUi core built with the FreeType font engine
set -euo pipefail

if [ "$#" -lt 3 ]; then
  echo "usage: $0 /path/to/RmlUi-6.3 /path/to/native-prefix /path/to/wasm-prefix [em++]" >&2
  exit 2
fi

source_dir=$(cd "$1" && pwd)
native_prefix=$2
wasm_prefix=$3
emxx=${4:-${EMXX:-em++}}
emxx=$(command -v "$emxx" || true)
if [ -z "$emxx" ]; then
  echo "could not find em++ (pass it as the fourth argument or set EMXX)" >&2
  exit 2
fi
emxx=$(readlink -f "$emxx")
emdir=$(dirname "$emxx")
emcmake="$emdir/emcmake"
emcc="$emdir/emcc"
sysroot="$emdir/cache/sysroot"

if [ ! -f "$source_dir/CMakeLists.txt" ] || [ ! -d "$source_dir/Source/Core" ]; then
  echo "$source_dir does not look like an RmlUi source tree" >&2
  exit 2
fi

# CMake >=3.21 emits an install(TARGETS ... RUNTIME_DEPENDENCY_SET ...) here even
# when building a static library. Android/Termux host detection rejects that install
# form, while the static archive does not need runtime dependency installation.
sed -i 's/set(RMLUI_RUNTIME_DEPENDENCY_SET_ARG RUNTIME_DEPENDENCY_SET rmlui_runtime_dependencies PARENT_SCOPE)/set(RMLUI_RUNTIME_DEPENDENCY_SET_ARG "" PARENT_SCOPE)/' \
  "$source_dir/CMake/RuntimeUtilities.cmake"

work=$(mktemp -d "${TMPDIR:-/tmp}/loomis-rmlui-build.XXXXXX")
trap 'rm -rf "$work"' EXIT

install_prefix() {
  local prefix=$1
  local library=$2
  mkdir -p "$prefix/include" "$prefix/backends" "$prefix/lib"
  rm -rf "$prefix/include/RmlUi"
  cp -a "$source_dir/Include/RmlUi" "$prefix/include/RmlUi"
  cp "$source_dir/Backends/RmlUi_Renderer_GL3.h" "$prefix/backends/"
  cp "$source_dir/Backends/RmlUi_Renderer_GL3.cpp" "$prefix/backends/"
  cp "$source_dir/Backends/RmlUi_Include_GL3.h" "$prefix/backends/"
  cp "$library" "$prefix/lib/librmlui.a"
}

# Native static library (system FreeType).
cmake -S "$source_dir" -B "$work/native" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DRMLUI_SAMPLES=OFF \
  -DRMLUI_TESTS=OFF \
  -DRMLUI_FONT_ENGINE=freetype \
  -DRMLUI_PRECOMPILED_HEADERS=OFF \
  -DRMLUI_COMPILER_OPTIONS=OFF >/dev/null
cmake --build "$work/native" --target rmlui_core -j2 >/dev/null
install_prefix "$native_prefix" "$work/native/librmlui.a"

# Emscripten FreeType port for the wasm core build.
ft_include="$sysroot/include/freetype2"
ft_library="$sysroot/lib/wasm32-emscripten/libfreetype.a"
if [ ! -f "$ft_library" ]; then
  cat >"$work/ft_probe.c" <<'EOF'
#include <ft2build.h>
#include FT_FREETYPE_H
int main(void) { FT_Library library; return FT_Init_FreeType(&library); }
EOF
  "$emcc" "$work/ft_probe.c" -sUSE_FREETYPE=1 -o "$work/ft_probe.js" >/dev/null
fi

# Wasm static library (Emscripten FreeType port).
"$emcmake" cmake -S "$source_dir" -B "$work/wasm" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DRMLUI_SAMPLES=OFF \
  -DRMLUI_TESTS=OFF \
  -DRMLUI_FONT_ENGINE=freetype \
  -DRMLUI_PRECOMPILED_HEADERS=OFF \
  -DRMLUI_COMPILER_OPTIONS=OFF \
  -DFREETYPE_INCLUDE_DIR_ft2build="$ft_include" \
  -DFREETYPE_INCLUDE_DIR_freetype2="$ft_include" \
  -DFREETYPE_LIBRARY="$ft_library" >/dev/null
cmake --build "$work/wasm" --target rmlui_core -j2 >/dev/null
install_prefix "$wasm_prefix" "$work/wasm/librmlui.a"

echo "installed RmlUi 6.3 native prefix: $native_prefix"
echo "installed RmlUi 6.3 wasm prefix:   $wasm_prefix"
