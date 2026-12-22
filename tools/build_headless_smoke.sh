#!/usr/bin/env bash
# Build the headless editor smoke (no SDL/GL). Works on normal Linux and Termux.
# On Termux, Zig may fail to link due to libc detection/TLS quirks, so we fall
# back to a manual clang++ link of the compiled objects.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
# shellcheck source=tools/deps.env
source "$root/tools/deps.env"

deps_prefix=${LOOMIS_DEPS_PREFIX:-$HOME/.local/share/loomis}
rmlui_prefix="$deps_prefix/rmlui/$LOOMIS_RMLUI_VERSION"
luau_prefix="$deps_prefix/luau/$LOOMIS_LUAU_VERSION"
cxx=${CXX:-c++}
cc_bin=${CC:-cc}
out="$root/zig-out/loomis_editor_headless_smoke"

need_bootstrap=0
[ -f "$rmlui_prefix/lib/librmlui.a" ] || need_bootstrap=1
for lib in VM Compiler Ast Bytecode Common; do
  [ -f "$luau_prefix/lib/libLuau.$lib.a" ] || need_bootstrap=1
done
if [ "$need_bootstrap" -ne 0 ]; then
  echo "Missing RmlUi/Luau native deps; running ./bootstrap.sh native..." >&2
  "$root/bootstrap.sh" native
fi

mkdir -p "$root/zig-out"
work_dir="${TMPDIR:-$root/.zig-cache}/loomis-headless-link"
mkdir -p "$work_dir"

# First try the normal Zig build path (works on standard Linux).
build_log="$work_dir/zig-build.log"
if zig build editor-headless-smoke -Ddeps-prefix="$deps_prefix" "$@" 2>&1 | tee "$build_log"; then
  echo "Built $out"
  exit 0
fi

echo "zig build failed; showing error context..." >&2
grep -B20 -A5 "error:" "$build_log" | tail -60 >&2 || tail -40 "$build_log" >&2 || true
echo "attempting manual link fallback..." >&2

# Collect newest compiled objects from the Zig cache.
zcu=$(ls -t "$root"/.zig-cache/o/*/loomis_editor_headless_smoke_zcu.o 2>/dev/null | head -1 || true)
ui_obj=$(ls -t "$root"/.zig-cache/o/*/editor_ui_headless.o 2>/dev/null | head -1 || true)
bridge_obj=$(ls -t "$root"/.zig-cache/o/*/editor_luau_bridge_headless.o 2>/dev/null | head -1 || true)
stubs_obj=$(ls -t "$root"/.zig-cache/o/*/headless_stubs.o 2>/dev/null | head -1 || true)

if [ -z "$zcu" ] || [ -z "$ui_obj" ] || [ -z "$bridge_obj" ]; then
  echo "Could not find compiled headless smoke objects in .zig-cache/o" >&2
  exit 1
fi

work=${TMPDIR:-$root/.zig-cache}/loomis-headless-link
mkdir -p "$work"

# TLS alignment shim for Termux/Bionic + Zig-produced objects.
cat > "$work/tls_align.S" <<'ASM'
.section .tdata,"awT",@progbits
.p2align 6
.byte 0
.section .tbss,"awT",@nobits
.p2align 6
.byte 0
ASM
"$cc_bin" -c "$work/tls_align.S" -o "$work/tls_align.o"

# Compile stubs if zig cache object is missing/mismatched.
"$cc_bin" -O2 -fPIC -c "$root/apps/editor/src/headless_stubs.c" -o "$work/headless_stubs.o"

link_args=(
  "$work/tls_align.o"
  "$zcu"
  "$ui_obj"
  "$work/headless_stubs.o"
  "$bridge_obj"
  "$rmlui_prefix/lib/librmlui.a"
  "$luau_prefix/lib/libLuau.VM.a"
  "$luau_prefix/lib/libLuau.Compiler.a"
  "$luau_prefix/lib/libLuau.Ast.a"
  "$luau_prefix/lib/libLuau.Bytecode.a"
  "$luau_prefix/lib/libLuau.Common.a"
  -L"${PREFIX:-/usr}/lib"
  -lfreetype -lpthread
)

# Zig-produced objects may reference compiler-rt builtins (e.g. __extendxftf2).
clang_rt_builtins=$(ls "${PREFIX:-/usr}"/lib/clang/*/lib/linux/libclang_rt.builtins-*.a 2>/dev/null | head -1 || true)
if [ -n "$clang_rt_builtins" ]; then
  link_args+=("$clang_rt_builtins")
fi

# libm/libdl are not standalone on Termux/bionic.
if [ ! -f /system/bin/linker64 ] && [ -z "${TERMUX_VERSION:-}" ]; then
  link_args+=(-ldl -lm)
fi

# Use system C++ runtime.
if [ -f "${PREFIX:-/usr}/lib/libc++_shared.so" ]; then
  link_args+=("${PREFIX:-/usr}/lib/libc++_shared.so")
fi

"$cxx" -o "$out" "${link_args[@]}"

if command -v termux-elf-cleaner >/dev/null 2>&1; then
  termux-elf-cleaner "$out" >/dev/null 2>&1 || true
fi

echo "Built $out (manual link fallback)"
