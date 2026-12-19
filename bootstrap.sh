#!/usr/bin/env bash
# Build and cache the pinned dependencies needed by Loomis targets.
#
# Usage: ./bootstrap.sh [native|web|android|all]...
#   native   SDL3, RmlUi, and Luau for the desktop/native editor (default)
#   web      RmlUi and Luau wasm/native headers for the browser editor
#   android  FreeType, RmlUi, and Luau for the arm64 Android editor
#   all      native + web + android
#
# Dependencies are cached under ${LOOMIS_DEPS_PREFIX:-~/.local/share/loomis}.
# Existing prefixes are reused, so rerunning this script is fast and safe.
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=tools/deps.env
source "$root/tools/deps.env"

usage() {
  cat <<EOF
Usage: ./bootstrap.sh [target...]

Targets:
  native   SDL3, RmlUi, Luau for the native editor (default)
  web      RmlUi and Luau for the browser editor
  android  FreeType, RmlUi, Luau for the arm64 Android editor
  all      native + web + android

Dependency cache: $LOOMIS_DEPS_PREFIX
Override it with LOOMIS_DEPS_PREFIX, LOOMIS_WEB_DEPS_PREFIX, or
LOOMIS_ANDROID_DEPS_PREFIX.
EOF
}

targets=()
for arg in "$@"; do
  case "$arg" in
    -h|--help)
      usage
      exit 0
      ;;
    native|web|android)
      targets+=("$arg")
      ;;
    all)
      targets+=(native web android)
      ;;
    *)
      echo "unknown bootstrap target: $arg" >&2
      usage >&2
      exit 2
      ;;
  esac
done
if [ "${#targets[@]}" -eq 0 ]; then
  targets=(native)
fi

for target in "${targets[@]}"; do
  case "$target" in
    native)
      "$root/tools/build_native_deps.sh"
      ;;
    web)
      "$root/tools/build_web_deps.sh"
      ;;
    android)
      "$root/tools/build_android_deps.sh"
      ;;
  esac
done

echo
echo "Dependencies ready. Build with ./build.sh (or ./build.sh <target>)."
