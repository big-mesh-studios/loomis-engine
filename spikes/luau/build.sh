#!/usr/bin/env bash
# Build and run the native Luau direct-binding probe.
#
# Usage: spikes/luau/build.sh /path/to/luau-prefix /path/to/zig
#   luau-prefix must contain:
#     include/{VM,Compiler,Ast,Common}/
#     lib/libLuau.VM.a libLuau.Compiler.a libLuau.Ast.a libLuau.Bytecode.a libLuau.Common.a
#
# The Phase 0 environment used Luau 0.751 built with its CMake static targets,
# LUAU_BUILD_CLI=OFF, LUAU_BUILD_TESTS=OFF. Luau is pinned and built outside the engine tree;
# it is not committed. The final link uses g++ so the C++ runtime matches how Luau was built.
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 /path/to/luau-prefix /path/to/zig" >&2
  exit 2
fi

prefix=$1
zig=$2
here=$(cd "$(dirname "$0")" && pwd)
out=${LOOMIS_LUAU_OUT:-"$here/build"}
mkdir -p "$out"

g++ -O2 -std=c++17 \
  -I"$prefix/include/VM" -I"$prefix/include/Compiler" \
  -I"$prefix/include/Ast" -I"$prefix/include/Common" \
  -c "$here/bridge.cpp" -o "$out/bridge.o"

"$zig" build-obj "$here/main.zig" -OReleaseSafe -fPIC -fno-entry \
  -fno-stack-check -fno-stack-protector -fcompiler-rt -femit-bin="$out/main.o"

g++ "$out/main.o" "$out/bridge.o" "$here/entry.cpp" \
  -Wl,--start-group \
  "$prefix/lib/libLuau.VM.a" "$prefix/lib/libLuau.Compiler.a" \
  "$prefix/lib/libLuau.Ast.a" "$prefix/lib/libLuau.Bytecode.a" \
  "$prefix/lib/libLuau.Common.a" \
  -Wl,--end-group -lm -o "$out/luau_native_probe"

"$out/luau_native_probe"
