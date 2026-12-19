#!/usr/bin/env bash
# Build the pinned Android arm64 dependencies required by the Loomis editor APK:
# FreeType 2.13.3 (RmlUi font engine), RmlUi 6.3 core, and Luau 0.751 static libraries.
#
# Requirements:
#   - Android SDK + NDK (ANDROID_NDK_HOME / ANDROID_NDK_ROOT, or an NDK under ANDROID_SDK_ROOT)
#   - cmake and ninja on PATH
#
# Prefixes are installed under ${LOOMIS_ANDROID_DEPS_PREFIX:-${LOOMIS_DEPS_PREFIX:-$HOME/.local/share/loomis}/android}:
#   freetype/2.13.3  include/freetype2, lib/libfreetype.a
#   rmlui/6.3        include/RmlUi, backends/RmlUi_Renderer_GL3.*, lib/librmlui.a
#   luau/0.751       include/{VM,Compiler,Ast,Common}, lib/libLuau.*.a
# Existing prefixes are reused so CI can cache them.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tools/deps.env
source "$root/tools/deps.env"
prefix_root="$LOOMIS_ANDROID_DEPS_PREFIX"
api=${LOOMIS_ANDROID_MIN_SDK:-24}
abi=${LOOMIS_ANDROID_ABI:-arm64-v8a}

sdk_root=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}
if [ -z "$sdk_root" ] && [ -d /usr/local/lib/android/sdk ]; then
  sdk_root=/usr/local/lib/android/sdk
fi
ndk_dir=${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}
if [ -z "$ndk_dir" ] && [ -n "$sdk_root" ] && [ -d "$sdk_root/ndk" ]; then
  ndk_dir=$(ls -d "$sdk_root"/ndk/* 2>/dev/null | sort -V | tail -1 || true)
fi
if [ -z "$ndk_dir" ] || [ ! -d "$ndk_dir" ]; then
  echo "Android NDK not found; set ANDROID_NDK_HOME or install one with sdkmanager" >&2
  exit 2
fi
toolchain="$ndk_dir/build/cmake/android.toolchain.cmake"
if [ ! -f "$toolchain" ]; then
  echo "NDK CMake toolchain not found at $toolchain" >&2
  exit 2
fi
if ! command -v cmake >/dev/null 2>&1 || ! command -v ninja >/dev/null 2>&1; then
  echo "cmake and ninja are required to build Android dependencies" >&2
  exit 2
fi

freetype_prefix="$prefix_root/freetype/$LOOMIS_FREETYPE_VERSION"
rmlui_prefix="$prefix_root/rmlui/$LOOMIS_RMLUI_VERSION"
luau_prefix="$prefix_root/luau/$LOOMIS_LUAU_VERSION"

if [ -f "$freetype_prefix/lib/libfreetype.a" ] \
  && [ -f "$rmlui_prefix/lib/librmlui.a" ] \
  && [ -f "$luau_prefix/lib/libLuau.VM.a" ]; then
  echo "Android dependencies already present under $prefix_root"
  exit 0
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/loomis-android-deps.XXXXXX")
trap 'rm -rf "$work"' EXIT
cmake_common=(
  -G Ninja
  -DCMAKE_TOOLCHAIN_FILE="$toolchain"
  -DANDROID_ABI="$abi"
  -DANDROID_PLATFORM="android-$api"
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
)

if [ ! -f "$freetype_prefix/lib/libfreetype.a" ]; then
  echo "Building FreeType $LOOMIS_FREETYPE_VERSION for $abi..."
  # FreeType release tags use hyphens (VER-2-13-3), not dots.
  freetype_tag="VER-${LOOMIS_FREETYPE_VERSION//./-}"
  git clone --depth 1 --branch "$freetype_tag" https://github.com/freetype/freetype.git "$work/freetype" >/dev/null
  cmake -S "$work/freetype" -B "$work/freetype-build" "${cmake_common[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DFT_DISABLE_ZLIB=TRUE \
    -DFT_DISABLE_BZIP2=TRUE \
    -DFT_DISABLE_PNG=TRUE \
    -DFT_DISABLE_HARFBUZZ=TRUE \
    -DFT_DISABLE_BROTLI=TRUE >/dev/null
  cmake --build "$work/freetype-build" --target freetype -j2 >/dev/null
  cmake --install "$work/freetype-build" --prefix "$freetype_prefix" >/dev/null
fi

if [ ! -f "$rmlui_prefix/lib/librmlui.a" ]; then
  echo "Building RmlUi $LOOMIS_RMLUI_VERSION for $abi..."
  rmlui_src="$work/RmlUi-$LOOMIS_RMLUI_VERSION"
  git clone --depth 1 --branch "$LOOMIS_RMLUI_VERSION" https://github.com/mikke89/RmlUi.git "$rmlui_src" >/dev/null
  # CMake >=3.21 emits an install(TARGETS ... RUNTIME_DEPENDENCY_SET ...) here even on
  # Android, where that install form is unsupported. RmlUi's Android build only needs the
  # static archive, so disable the dependency-set argument before configuring.
  sed -i 's/set(RMLUI_RUNTIME_DEPENDENCY_SET_ARG RUNTIME_DEPENDENCY_SET rmlui_runtime_dependencies PARENT_SCOPE)/set(RMLUI_RUNTIME_DEPENDENCY_SET_ARG "" PARENT_SCOPE)/' \
    "$rmlui_src/CMake/RuntimeUtilities.cmake"
  cmake -S "$rmlui_src" -B "$work/rmlui-build" "${cmake_common[@]}" \
    -DBUILD_SHARED_LIBS=OFF \
    -DRMLUI_SAMPLES=OFF \
    -DRMLUI_TESTS=OFF \
    -DRMLUI_FONT_ENGINE=freetype \
    -DRMLUI_PRECOMPILED_HEADERS=OFF \
    -DRMLUI_COMPILER_OPTIONS=OFF \
    -DCMAKE_PREFIX_PATH="$freetype_prefix" \
    -DFREETYPE_INCLUDE_DIR_ft2build="$freetype_prefix/include/freetype2" \
    -DFREETYPE_INCLUDE_DIR_freetype2="$freetype_prefix/include/freetype2" \
    -DFREETYPE_INCLUDE_DIRS="$freetype_prefix/include/freetype2" \
    -DFREETYPE_LIBRARY="$freetype_prefix/lib/libfreetype.a" >/dev/null
  cmake --build "$work/rmlui-build" --target rmlui_core -j2 >/dev/null
  mkdir -p "$rmlui_prefix/include" "$rmlui_prefix/backends" "$rmlui_prefix/lib"
  rm -rf "$rmlui_prefix/include/RmlUi"
  cp -a "$rmlui_src/Include/RmlUi" "$rmlui_prefix/include/RmlUi"
  cp "$rmlui_src/Backends/RmlUi_Renderer_GL3.h" "$rmlui_prefix/backends/"
  cp "$rmlui_src/Backends/RmlUi_Renderer_GL3.cpp" "$rmlui_prefix/backends/"
  cp "$rmlui_src/Backends/RmlUi_Include_GL3.h" "$rmlui_prefix/backends/"
  cp "$work/rmlui-build/librmlui.a" "$rmlui_prefix/lib/librmlui.a"
fi

if [ ! -f "$luau_prefix/lib/libLuau.VM.a" ]; then
  echo "Building Luau $LOOMIS_LUAU_VERSION for $abi..."
  luau_src="$work/luau-$LOOMIS_LUAU_VERSION"
  git clone --depth 1 --branch "$LOOMIS_LUAU_VERSION" https://github.com/luau-lang/luau.git "$luau_src" >/dev/null
  mkdir -p "$luau_prefix/include" "$luau_prefix/lib"
  rm -rf "$luau_prefix/include/VM" "$luau_prefix/include/Compiler" "$luau_prefix/include/Ast" "$luau_prefix/include/Common"
  cp -a "$luau_src/VM/include" "$luau_prefix/include/VM"
  cp -a "$luau_src/Compiler/include" "$luau_prefix/include/Compiler"
  cp -a "$luau_src/Ast/include" "$luau_prefix/include/Ast"
  cp -a "$luau_src/Common/include" "$luau_prefix/include/Common"
  cmake -S "$luau_src" -B "$work/luau-build" "${cmake_common[@]}" \
    -DLUAU_BUILD_CLI=OFF \
    -DLUAU_BUILD_TESTS=OFF \
    -DLUAU_BUILD_WEB=OFF \
    -DLUAU_BUILD_SHARED=OFF \
    -DCMAKE_CXX_FLAGS="-fexceptions" \
    -DCMAKE_C_FLAGS="-fexceptions" >/dev/null
  cmake --build "$work/luau-build" --target Luau.VM Luau.Compiler Luau.Ast Luau.Bytecode Luau.Common -j2 >/dev/null
  cp "$work/luau-build"/libLuau.*.a "$luau_prefix/lib/"
fi

echo "Android dependencies ready under $prefix_root:"
echo "  FreeType: $freetype_prefix"
echo "  RmlUi:    $rmlui_prefix"
echo "  Luau:     $luau_prefix"
