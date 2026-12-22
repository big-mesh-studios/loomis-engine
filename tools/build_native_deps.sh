#!/usr/bin/env bash
# Build the pinned native dependencies for Loomis:
#   SDL3 3.4.x, RmlUi 6.3, and Luau 0.751 static libraries.
#
# Usage: tools/build_native_deps.sh
# Prefixes are installed under ${LOOMIS_DEPS_PREFIX:-~/.local/share/loomis}:
#   sdl3/3.4.22       include/SDL3, lib/libSDL3.*
#   rmlui/6.3         include/RmlUi, backends/RmlUi_Renderer_GL3.*, lib/librmlui.a
#   luau/0.751        include/{VM,Compiler,Ast,Common}, lib/libLuau.*.a
# Existing prefixes are reused so this script is safe to call on every build.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tools/deps.env
source "$root/tools/deps.env"

native_root="$LOOMIS_DEPS_PREFIX"
sdl3_prefix="$native_root/sdl3/$LOOMIS_SDL3_VERSION"
rmlui_prefix="$native_root/rmlui/$LOOMIS_RMLUI_VERSION"
luau_prefix="$native_root/luau/$LOOMIS_LUAU_VERSION"

sdl3_ready() {
  [ -f "$sdl3_prefix/include/SDL3/SDL.h" ] || return 1
  compgen -G "$sdl3_prefix/lib/libSDL3.*" >/dev/null
}

rmlui_ready() {
  [ -f "$rmlui_prefix/lib/librmlui.a" ] \
    && [ -f "$rmlui_prefix/backends/RmlUi_Renderer_GL3.cpp" ] \
    && [ -d "$rmlui_prefix/include/RmlUi" ]
}

luau_ready() {
  [ -f "$luau_prefix/include/VM/lua.h" ] || return 1
  for library in VM Compiler Ast Bytecode Common; do
    [ -f "$luau_prefix/lib/libLuau.$library.a" ] || return 1
  done
}

if sdl3_ready && rmlui_ready && luau_ready; then
  echo "native dependencies already present under $native_root"
  exit 0
fi

missing=0
for tool in git cmake ninja; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "missing required tool: $tool" >&2
    missing=1
  fi
done
cxx_bin=${CXX:-g++}
if ! command -v "$cxx_bin" >/dev/null 2>&1; then
  echo "missing C++ compiler: $cxx_bin (set CXX or install g++)" >&2
  missing=1
fi
if [ "$missing" -ne 0 ]; then
  echo "install the native build prerequisites, then rerun ./bootstrap.sh" >&2
  exit 2
fi

jobs=${LOOMIS_BUILD_JOBS:-}
if [ -z "$jobs" ]; then
  jobs=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || printf '2')
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/loomis-native-deps.XXXXXX")
trap 'rm -rf "$work"' EXIT

if ! luau_ready; then
  echo "Building Luau $LOOMIS_LUAU_VERSION (native static libraries)..."
  luau_src="$work/luau-$LOOMIS_LUAU_VERSION"
  luau_build="$work/luau-build"
  git clone --depth 1 --branch "$LOOMIS_LUAU_VERSION" --quiet \
    https://github.com/luau-lang/luau.git "$luau_src"
  cmake -S "$luau_src" -B "$luau_build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DLUAU_BUILD_CLI=OFF \
    -DLUAU_BUILD_TESTS=OFF \
    -DLUAU_BUILD_WEB=OFF \
    -DLUAU_BUILD_SHARED=OFF \
    -DCMAKE_CXX_FLAGS="-fexceptions" \
    -DCMAKE_C_FLAGS="-fexceptions" >/dev/null
  cmake --build "$luau_build" --target Luau.VM Luau.Compiler Luau.Ast Luau.Bytecode Luau.Common -j "$jobs"
  mkdir -p "$luau_prefix/include" "$luau_prefix/lib"
  rm -rf "$luau_prefix/include/VM" "$luau_prefix/include/Compiler" \
    "$luau_prefix/include/Ast" "$luau_prefix/include/Common"
  cp -a "$luau_src/VM/include" "$luau_prefix/include/VM"
  cp -a "$luau_src/Compiler/include" "$luau_prefix/include/Compiler"
  cp -a "$luau_src/Ast/include" "$luau_prefix/include/Ast"
  cp -a "$luau_src/Common/include" "$luau_prefix/include/Common"
  for library in VM Compiler Ast Bytecode Common; do
    cp "$luau_build/libLuau.$library.a" "$luau_prefix/lib/"
  done
fi

if ! rmlui_ready; then
  echo "Building RmlUi $LOOMIS_RMLUI_VERSION..."
  rmlui_src="$work/RmlUi-$LOOMIS_RMLUI_VERSION"
  rmlui_build="$work/rmlui-build"
  git clone --depth 1 --branch "$LOOMIS_RMLUI_VERSION" --quiet \
    https://github.com/mikke89/RmlUi.git "$rmlui_src"
  cmake -S "$rmlui_src" -B "$rmlui_build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF \
    -DRMLUI_SAMPLES=OFF \
    -DRMLUI_TESTS=OFF \
    -DRMLUI_FONT_ENGINE=freetype \
    -DRMLUI_PRECOMPILED_HEADERS=OFF \
    -DRMLUI_COMPILER_OPTIONS=OFF >/dev/null
  cmake --build "$rmlui_build" --target rmlui_core -j "$jobs"
  mkdir -p "$rmlui_prefix/include" "$rmlui_prefix/backends" "$rmlui_prefix/lib"
  rm -rf "$rmlui_prefix/include/RmlUi"
  cp -a "$rmlui_src/Include/RmlUi" "$rmlui_prefix/include/RmlUi"
  cp "$rmlui_src/Backends/RmlUi_Renderer_GL3.h" "$rmlui_prefix/backends/"
  cp "$rmlui_src/Backends/RmlUi_Renderer_GL3.cpp" "$rmlui_prefix/backends/"
  cp "$rmlui_src/Backends/RmlUi_Include_GL3.h" "$rmlui_prefix/backends/"
  cp "$rmlui_build/librmlui.a" "$rmlui_prefix/lib/librmlui.a"
fi

if ! sdl3_ready; then
  echo "Building SDL3 $LOOMIS_SDL3_VERSION..."
  sdl3_src="$work/SDL3-$LOOMIS_SDL3_VERSION"
  sdl3_build="$work/sdl3-build"
  git clone --depth 1 --branch "release-$LOOMIS_SDL3_VERSION" --quiet \
    https://github.com/libsdl-org/SDL.git "$sdl3_src"
  cmake -S "$sdl3_src" -B "$sdl3_build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$sdl3_prefix" \
    -DSDL_SHARED=ON \
    -DSDL_STATIC=OFF \
    -DSDL_TESTS=OFF \
    -DSDL_EXAMPLES=OFF >/dev/null
  cmake --build "$sdl3_build" -j "$jobs"
  cmake --install "$sdl3_build" >/dev/null
fi

echo "native dependencies ready under $native_root":"
echo "  SDL3:  $sdl3_prefix"
echo "  RmlUi: $rmlui_prefix"
echo "  Luau:  $luau_prefix"
