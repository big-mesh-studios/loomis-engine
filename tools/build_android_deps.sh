#!/usr/bin/env bash
# Build the pinned Android arm64 dependency required by the Loomis editor APK:
# Luau 0.751 static libraries. The engine font stack is self-contained (stb_truetype).
#
# Requirements:
#   - Android SDK + NDK (ANDROID_NDK_HOME / ANDROID_NDK_ROOT, or an NDK under ANDROID_SDK_ROOT)
#   - cmake and ninja on PATH
#
# Prefixes are installed under ${LOOMIS_ANDROID_DEPS_PREFIX:-${LOOMIS_DEPS_PREFIX:-$HOME/.local/share/loomis}/android}:
#   luau/0.751       include/{VM,Compiler,Ast,Common,Analysis,Config}, lib/libLuau.*.a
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

luau_prefix="$prefix_root/luau/$LOOMIS_LUAU_VERSION"

if [ -f "$luau_prefix/lib/libLuau.VM.a" ] && [ -f "$luau_prefix/lib/libLuau.Analysis.a" ] && [ -f "$luau_prefix/include/Analysis/Luau/Frontend.h" ]; then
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

echo "Building Luau $LOOMIS_LUAU_VERSION for $abi..."
luau_src="$work/luau-$LOOMIS_LUAU_VERSION"
git clone --depth 1 --branch "$LOOMIS_LUAU_VERSION" https://github.com/luau-lang/luau.git "$luau_src" >/dev/null
mkdir -p "$luau_prefix/include" "$luau_prefix/lib"
rm -rf "$luau_prefix/include/VM" "$luau_prefix/include/Compiler" "$luau_prefix/include/Ast" "$luau_prefix/include/Common" \
  "$luau_prefix/include/Analysis" "$luau_prefix/include/Config"
cp -a "$luau_src/VM/include" "$luau_prefix/include/VM"
cp -a "$luau_src/Compiler/include" "$luau_prefix/include/Compiler"
cp -a "$luau_src/Ast/include" "$luau_prefix/include/Ast"
cp -a "$luau_src/Common/include" "$luau_prefix/include/Common"
cp -a "$luau_src/Analysis/include" "$luau_prefix/include/Analysis"
cp -a "$luau_src/Config/include" "$luau_prefix/include/Config"
cmake -S "$luau_src" -B "$work/luau-build" "${cmake_common[@]}" \
  -DLUAU_BUILD_CLI=OFF \
  -DLUAU_BUILD_TESTS=OFF \
  -DLUAU_BUILD_WEB=OFF \
  -DLUAU_BUILD_SHARED=OFF \
  -DCMAKE_CXX_FLAGS="-fexceptions -g0" \
  -DCMAKE_C_FLAGS="-fexceptions -g0" >/dev/null
cmake --build "$work/luau-build" --target Luau.VM Luau.Compiler Luau.Ast Luau.Bytecode Luau.Common Luau.Analysis Luau.Config -j2 >/dev/null
cp "$work/luau-build"/libLuau.*.a "$luau_prefix/lib/"

echo "Android dependencies ready under $prefix_root:"
echo "  Luau:     $luau_prefix"
