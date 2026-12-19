#!/usr/bin/env bash
# Build the Loomis Android arm64 demo APK with the Android NDK.
#
# Requirements:
#   - Zig 0.17.1 on PATH
#   - Android SDK (ANDROID_SDK_ROOT or ANDROID_HOME) with platforms/android-34 or newer,
#     build-tools (aapt2/apksigner/zipalign) and an NDK installation.
# Output:
#   zig-out/android/loomis-android-debug.apk
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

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

ndk_dir=${ANDROID_NDK_HOME:-}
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

toolchain="$ndk_dir/toolchains/llvm/prebuilt/linux-x86_64"
cc="$toolchain/bin/aarch64-linux-android${min_sdk}-clang"
glue_dir="$ndk_dir/sources/android/native_app_glue"
if [ ! -x "$cc" ]; then
  echo "NDK clang not found at $cc" >&2
  exit 2
fi
if [ ! -f "$glue_dir/android_native_app_glue.c" ]; then
  echo "NDK native_app_glue source not found at $glue_dir" >&2
  exit 2
fi

echo "Using NDK: $ndk_dir"
echo "Using build-tools: $build_tools"
echo "Using platform jar: $platform_jar"
echo "API levels: min=$min_sdk target=$target_sdk"

echo "Building Zig Android engine library..."
zig build android-engine -Doptimize=ReleaseSmall

out="$root/android-out"
rm -rf "$out"
mkdir -p "$out/lib/arm64-v8a" "$root/zig-out/android"

echo "Compiling native Android activity glue..."
"$cc" -O2 -fPIC -I"$glue_dir" -c "$glue_dir/android_native_app_glue.c" -o "$out/native_app_glue.o"
"$cc" -O2 -fPIC -I"$glue_dir" -c "$root/platform/android/android_main.c" -o "$out/android_main.o"

echo "Linking libloomis_android.so..."
"$cc" -shared -o "$out/lib/arm64-v8a/libloomis_android.so" \
  "$out/android_main.o" "$out/native_app_glue.o" \
  "$root/zig-out/android/libloomis_android_engine.a" \
  -landroid -llog -lEGL -lGLESv3 -lm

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
  "$out/res.zip"
# Native libraries are stored uncompressed and page-aligned so they can be
# mapped directly on modern Android (extractNativeLibs=false semantics).
(cd "$out" && zip -q -0 -r app-unsigned.apk lib)
"$build_tools/zipalign" -f -p 4 "$out/app-unsigned.apk" "$out/app-aligned.apk"
keytool -genkeypair -keystore "$out/debug.keystore" \
  -storepass android -keypass android -alias androiddebugkey \
  -dname "CN=Android Debug,O=Android,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1
"$build_tools/apksigner" sign \
  --ks "$out/debug.keystore" --ks-key-alias androiddebugkey \
  --ks-pass pass:android --key-pass pass:android --min-sdk-version "$min_sdk" \
  --out "$root/zig-out/android/loomis-android-debug.apk" "$out/app-aligned.apk"
"$build_tools/apksigner" verify --verbose "$root/zig-out/android/loomis-android-debug.apk"
unzip -l "$root/zig-out/android/loomis-android-debug.apk"
echo "Android APK ready: zig-out/android/loomis-android-debug.apk"
