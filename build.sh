#!/usr/bin/env bash
# Build Loomis targets with the cached dependency prefixes from ./bootstrap.sh.
#
# Usage: ./build.sh [target] [zig build arguments...]
#   (no target)       editor-native
#   native            editor-native
#   web               editor-web
#   android           Android arm64 debug APK (tools/build_android.sh)
#   test|smoke-test   unit tests + headless editor smoke build
#   <zig build step>  build that step, bootstrapping native/web deps when it
#                     ends in -native or -web
#
# Examples:
#   ./build.sh
#   ./build.sh native -Doptimize=ReleaseFast
#   ./build.sh web
#   ./build.sh android
#   ./build.sh sandbox-native
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
cd "$root"
# shellcheck source=tools/deps.env
source "$root/tools/deps.env"

usage() {
  cat <<EOF
Usage: ./build.sh [target] [zig build arguments...]

Targets:
  (none), native, editor-native   Build the native editor (default)
  web, editor-web                 Build the browser editor
  android                         Build the Android arm64 debug APK
  test, smoke-test                Run unit tests and build headless editor smoke
  <other zig build step>          Build that step; names ending in -native or
                                  -web select the matching dependency set

Environment:
  LOOMIS_DEPS_PREFIX              Dependency cache root (default: ~/.local/share/loomis)
  LOOMIS_WEB_DEPS_PREFIX          Optional browser dependency root
  LOOMIS_ANDROID_DEPS_PREFIX      Optional Android dependency root
  LOOMIS_NO_BOOTSTRAP=1           Fail instead of running ./bootstrap.sh automatically
  EMXX, EMSDK                     Emscripten C++ driver / SDK location

Extra arguments are forwarded to zig build.
EOF
}

target=""
extra=()
no_bootstrap=${LOOMIS_NO_BOOTSTRAP:-0}
for arg in "$@"; do
  case "$arg" in
    -h|--help)
      usage
      exit 0
      ;;
    --no-bootstrap)
      no_bootstrap=1
      ;;
    -*)
      extra+=("$arg")
      ;;
    *)
      if [ -z "$target" ]; then
        target=$arg
      else
        extra+=("$arg")
      fi
      ;;
  esac
done
if [ -z "$target" ]; then
  target=native
fi

require_zig() {
  if ! command -v zig >/dev/null 2>&1; then
    echo "Zig 0.17.1 is required on PATH (see README.md)" >&2
    exit 2
  fi
}

native_ready() {
  local sdl3="$LOOMIS_DEPS_PREFIX/sdl3/$LOOMIS_SDL3_VERSION"
  local rmlui="$LOOMIS_DEPS_PREFIX/rmlui/$LOOMIS_RMLUI_VERSION"
  local luau="$LOOMIS_DEPS_PREFIX/luau/$LOOMIS_LUAU_VERSION"
  [ -f "$sdl3/include/SDL3/SDL.h" ] || return 1
  compgen -G "$sdl3/lib/libSDL3.*" >/dev/null || return 1
  [ -f "$rmlui/lib/librmlui.a" ] || return 1
  [ -f "$rmlui/backends/RmlUi_Renderer_GL3.cpp" ] || return 1
  [ -f "$luau/include/VM/lua.h" ] || return 1
  for library in VM Compiler Ast Bytecode Common; do
    [ -f "$luau/lib/libLuau.$library.a" ] || return 1
  done
}

web_ready() {
  local rmlui_wasm="$LOOMIS_WEB_DEPS_PREFIX/rmlui/$LOOMIS_RMLUI_VERSION-wasm"
  local luau="$LOOMIS_WEB_DEPS_PREFIX/luau/$LOOMIS_LUAU_VERSION"
  local luau_wasm="$LOOMIS_WEB_DEPS_PREFIX/luau/$LOOMIS_LUAU_VERSION-wasm/lib"
  [ -n "${emxx:-}" ] || return 1
  [ -f "$rmlui_wasm/lib/librmlui.a" ] || return 1
  [ -f "$luau/include/VM/lua.h" ] || return 1
  [ -f "$luau_wasm/libLuau.VM.a" ] || return 1
  for library in Compiler Ast Bytecode Common; do
    [ -f "$luau_wasm/libLuau.$library.a" ] || return 1
  done
}

android_ready() {
  local root="$LOOMIS_ANDROID_DEPS_PREFIX"
  [ -f "$root/freetype/$LOOMIS_FREETYPE_VERSION/lib/libfreetype.a" ] || return 1
  [ -f "$root/rmlui/$LOOMIS_RMLUI_VERSION/lib/librmlui.a" ] || return 1
  [ -f "$root/luau/$LOOMIS_LUAU_VERSION/lib/libLuau.VM.a" ] || return 1
  for library in Compiler Ast Bytecode Common; do
    [ -f "$root/luau/$LOOMIS_LUAU_VERSION/lib/libLuau.$library.a" ] || return 1
  done
}

ensure_deps() {
  local kind=$1
  local ready=0
  case "$kind" in
    native)
      if native_ready; then ready=1; fi
      ;;
    web)
      if web_ready; then ready=1; fi
      ;;
    android)
      if android_ready; then ready=1; fi
      ;;
  esac
  if [ "$ready" -eq 1 ]; then
    return 0
  fi
  if [ "$no_bootstrap" -eq 1 ]; then
    echo "dependencies for '$kind' are missing; run ./bootstrap.sh $kind first" >&2
    exit 2
  fi
  echo "Dependencies for '$kind' are missing; running ./bootstrap.sh $kind..."
  "$root/bootstrap.sh" "$kind"
  case "$kind" in
    native)
      if ! native_ready; then
        echo "native dependencies are still incomplete after bootstrapping" >&2
        exit 2
      fi
      ;;
    web)
      if ! web_ready; then
        echo "web dependencies are still incomplete after bootstrapping" >&2
        exit 2
      fi
      ;;
    android)
      if ! android_ready; then
        echo "Android dependencies are still incomplete after bootstrapping" >&2
        exit 2
      fi
      ;;
  esac
}

case "$target" in
  android)
    if [ "${#extra[@]}" -gt 0 ]; then
      echo "the android target does not accept extra zig build arguments" >&2
      exit 2
    fi
    ensure_deps android
    require_zig
    exec "$root/tools/build_android.sh"
    ;;
  test|smoke-test)
    require_zig
    exec "$root/tools/build_headless_smoke.sh" "${extra[@]}"
    ;;
  native)
    step=editor-native
    deps=native
    ;;
  web)
    step=editor-web
    deps=web
    ;;
  *)
    step=$target
    case "$target" in
      *-native) deps=native ;;
      *-web) deps=web ;;
      *) deps="" ;;
    esac
    ;;
esac

if [ "$deps" = web ]; then
  emxx=$(loomis_find_emxx || true)
  if [ -z "$emxx" ]; then
    echo "em++ not found; activate emsdk, put em++ on PATH, or set EMXX" >&2
    exit 2
  fi
fi

if [ -n "$deps" ]; then
  ensure_deps "$deps"
fi

require_zig

zig_args=(build "$step" "-Ddeps-prefix=$LOOMIS_DEPS_PREFIX")
if [ "$deps" = web ]; then
  zig_args+=(
    "-Demxx=$emxx"
    "-Drmlui-wasm-prefix=$LOOMIS_WEB_DEPS_PREFIX/rmlui/$LOOMIS_RMLUI_VERSION-wasm"
    "-Dluau-prefix=$LOOMIS_WEB_DEPS_PREFIX/luau/$LOOMIS_LUAU_VERSION"
    "-Dluau-wasm-lib=$LOOMIS_WEB_DEPS_PREFIX/luau/$LOOMIS_LUAU_VERSION-wasm/lib"
  )
fi
zig_args+=("${extra[@]}")

exec zig "${zig_args[@]}"
