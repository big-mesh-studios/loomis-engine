#!/usr/bin/env bash
# Build the Loomis editor Android arm64 debug APK with the Android NDK.
#
# Requirements:
#   - Zig 0.17.1 on PATH
#   - JDK (javac and jar) on PATH
#   - Android SDK (ANDROID_SDK_ROOT or ANDROID_HOME) with platforms/android-35 or newer,
#     build-tools (aapt2/d8/apksigner/zipalign) and an NDK installation
#   - Android arm64 dependencies from tools/bootstrap.sh android or tools/build_android_deps.sh
#     (FreeType, RmlUi, Luau)
# Output:
#   zig-out/android/loomis-editor-android-debug.apk
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
# shellcheck source=tools/deps.env
source "$root/tools/deps.env"

min_sdk=${LOOMIS_ANDROID_MIN_SDK:-24}
target_sdk=${LOOMIS_ANDROID_TARGET_SDK:-35}

sdk_root=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}
if [ -z "$sdk_root" ] && [ -d /usr/local/lib/android/sdk ]; then
  sdk_root=/usr/local/lib/android/sdk
fi
if [ -z "$sdk_root" ] || [ ! -d "$sdk_root" ]; then
  echo "ANDROID_SDK_ROOT/ANDROID_HOME is not set and no Android SDK was found" >&2
  exit 2
fi

ndk_dir=${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}
if [ -z "$ndk_dir" ]; then
  ndk_dir=$(ls -d "$sdk_root"/ndk/* 2>/dev/null | sort -V | tail -1 || true)
fi
if [ -z "$ndk_dir" ] || [ ! -d "$ndk_dir" ]; then
  echo "Android NDK not found under $sdk_root/ndk; install one with sdkmanager" >&2
  exit 2
fi

build_tools=${ANDROID_BUILD_TOOLS:-}
if [ -z "$build_tools" ]; then
  build_tools=$(ls -d "$sdk_root"/build-tools/* 2>/dev/null | sort -V | tail -1 || true)
fi
if [ -z "$build_tools" ] || [ ! -x "$build_tools/aapt2" ]; then
  echo "Android build-tools not found under $sdk_root/build-tools" >&2
  exit 2
fi

platform_jar=$(ls "$sdk_root"/platforms/android-*/android.jar 2>/dev/null | sort -V | tail -1 || true)
if [ -z "$platform_jar" ]; then
  echo "Android platform android.jar not found under $sdk_root/platforms" >&2
  exit 2
fi

if ! command -v javac >/dev/null 2>&1 || ! command -v jar >/dev/null 2>&1; then
  echo "A JDK (javac and jar) is required on PATH to build the editor activity" >&2
  exit 2
fi
d8="$build_tools/d8"
if [ ! -x "$d8" ]; then
  echo "d8 not found in Android build-tools at $d8" >&2
  exit 2
fi

deps_root="$LOOMIS_ANDROID_DEPS_PREFIX"
rmlui_prefix=${LOOMIS_ANDROID_RMLUI_PREFIX:-"$deps_root/rmlui/$LOOMIS_RMLUI_VERSION"}
freetype_prefix=${LOOMIS_ANDROID_FREETYPE_PREFIX:-"$deps_root/freetype/$LOOMIS_FREETYPE_VERSION"}
luau_prefix=${LOOMIS_ANDROID_LUAU_PREFIX:-"$deps_root/luau/$LOOMIS_LUAU_VERSION"}
if [ ! -f "$rmlui_prefix/lib/librmlui.a" ] || [ ! -f "$freetype_prefix/lib/libfreetype.a" ] || [ ! -f "$luau_prefix/lib/libLuau.VM.a" ]; then
  echo "Android editor dependencies missing under $deps_root; run ./bootstrap.sh android first" >&2
  exit 2
fi

toolchain="$ndk_dir/toolchains/llvm/prebuilt/linux-x86_64"
cc="$toolchain/bin/aarch64-linux-android${min_sdk}-clang"
cxx="$toolchain/bin/aarch64-linux-android${min_sdk}-clang++"
glue_dir="$ndk_dir/sources/android/native_app_glue"
if [ ! -x "$cc" ] || [ ! -x "$cxx" ]; then
  echo "NDK clang not found under $toolchain/bin" >&2
  exit 2
fi
if [ ! -f "$glue_dir/android_native_app_glue.c" ]; then
  echo "NDK native_app_glue source not found at $glue_dir" >&2
  exit 2
fi

echo "Using NDK: $ndk_dir"
echo "Using build-tools: $build_tools"
echo "Using platform jar: $platform_jar"
echo "Using editor deps: $deps_root"
echo "API levels: min=$min_sdk target=$target_sdk"

echo "Building Zig Android editor runtime..."
zig build android-editor-core -Doptimize=ReleaseSmall

out="$root/android-out"
rm -rf "$out"
mkdir -p "$out/obj" "$out/lib/arm64-v8a" "$out/assets" "$out/classes" "$out/dex" "$root/zig-out/android"

cflags=(-O2 -fPIC -I"$glue_dir" -I"$root/platform/android")
cxxflags=(
  -O2 -fPIC -std=c++17 -fexceptions -frtti -DRMLUI_STATIC_LIB
  -I"$rmlui_prefix/include"
  -I"$rmlui_prefix/backends"
  -I"$freetype_prefix/include/freetype2"
  -I"$luau_prefix/include/VM"
  -I"$luau_prefix/include/Compiler"
  -I"$luau_prefix/include/Ast"
  -I"$luau_prefix/include/Common"
)

echo "Compiling Android NativeActivity glue and editor facade..."
"$cc" "${cflags[@]}" -c "$glue_dir/android_native_app_glue.c" -o "$out/obj/native_app_glue.o"
"$cc" "${cflags[@]}" -c "$root/platform/android/android_main.c" -o "$out/obj/android_main.o"
"$cxx" "${cxxflags[@]}" -c "$root/apps/editor/src/editor_ui.cpp" -o "$out/obj/editor_ui.o"
# RmlUi's Android GL3 backend asks for GLSL ES 3.20 / <GLES3/gl32.h> but only uses
# ES 3.0 APIs. Compile a copy patched to ES 3.0 so the APK runs on wider hardware.
rmlui_gl3_src="$out/obj/RmlUi_Renderer_GL3.cpp"
sed -e 's/#version 320 es/#version 300 es/' -e 's|<GLES3/gl32.h>|<GLES3/gl3.h>|' \
  "$rmlui_prefix/backends/RmlUi_Renderer_GL3.cpp" > "$rmlui_gl3_src"
"$cxx" "${cxxflags[@]}" -c "$rmlui_gl3_src" -o "$out/obj/rmlui_gl3.o"
"$cxx" "${cxxflags[@]}" -c "$root/src/scripting/luau_bridge.cpp" -o "$out/obj/luau_bridge.o"

echo "Linking libloomis_android.so..."
"$cxx" -shared -o "$out/lib/arm64-v8a/libloomis_android.so" \
  "$out/obj/android_main.o" \
  "$out/obj/native_app_glue.o" \
  "$out/obj/editor_ui.o" \
  "$out/obj/rmlui_gl3.o" \
  "$out/obj/luau_bridge.o" \
  -Wl,--start-group \
  "$root/zig-out/android/libloomis_android_editor_core.a" \
  "$rmlui_prefix/lib/librmlui.a" \
  "$freetype_prefix/lib/libfreetype.a" \
  "$luau_prefix/lib/libLuau.VM.a" \
  "$luau_prefix/lib/libLuau.Compiler.a" \
  "$luau_prefix/lib/libLuau.Ast.a" \
  "$luau_prefix/lib/libLuau.Bytecode.a" \
  "$luau_prefix/lib/libLuau.Common.a" \
  -Wl,--end-group \
  -Wl,--no-undefined \
  -static-libstdc++ \
  -landroid -llog -lEGL -lGLESv3 -lm -ldl

echo "Staging editor project and font assets..."
cp -a "$root/apps/editor/project" "$out/assets/project"
cp "$root/apps/editor/assets/LatoLatin-Regular.ttf" "$out/assets/LatoLatin-Regular.ttf"
(cd "$root/apps/editor/project" && find . -type f -print | sed 's|^\./||' | LC_ALL=C sort) \
  > "$out/assets/project.manifest"

echo "Compiling editor activity and dex..."
javac --release 8 -classpath "$platform_jar" -d "$out/classes" \
  "$root/platform/android/java/dev/loomis/android/EditorActivity.java"
jar cf "$out/classes.jar" -C "$out/classes" .
"$d8" --release --min-api "$min_sdk" --lib "$platform_jar" \
  --output "$out/dex" "$out/classes.jar"
if [ ! -f "$out/dex/classes.dex" ]; then
  echo "d8 did not produce classes.dex" >&2
  exit 1
fi

echo "Packaging APK..."
"$build_tools/aapt2" compile --dir "$root/platform/android/res" -o "$out/res.zip"
"$build_tools/aapt2" link \
  -o "$out/app-unsigned.apk" \
  -I "$platform_jar" \
  --manifest "$root/platform/android/AndroidManifest.xml" \
  --min-sdk-version "$min_sdk" \
  --target-sdk-version "$target_sdk" \
  --version-code 1 \
  --version-name 0.1 \
  -A "$out/assets" \
  "$out/res.zip"
# Native libraries are stored uncompressed and page-aligned so they can be
# mapped directly on modern Android (extractNativeLibs=false semantics).
(cd "$out" && zip -q -0 -r app-unsigned.apk lib)
(cd "$out/dex" && zip -q "$out/app-unsigned.apk" classes.dex)
"$build_tools/zipalign" -f -p 4 "$out/app-unsigned.apk" "$out/app-aligned.apk"
keytool -genkeypair -keystore "$out/debug.keystore" \
  -storepass android -keypass android -alias androiddebugkey \
  -dname "CN=Android Debug,O=Android,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1
"$build_tools/apksigner" sign \
  --ks "$out/debug.keystore" --ks-key-alias androiddebugkey \
  --ks-pass pass:android --key-pass pass:android --min-sdk-version "$min_sdk" \
  --out "$root/zig-out/android/loomis-editor-android-debug.apk" "$out/app-aligned.apk"
"$build_tools/apksigner" verify --verbose "$root/zig-out/android/loomis-editor-android-debug.apk"
unzip -l "$root/zig-out/android/loomis-editor-android-debug.apk"
echo "Android editor APK ready: zig-out/android/loomis-editor-android-debug.apk"
