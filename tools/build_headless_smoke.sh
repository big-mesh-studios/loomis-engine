#!/usr/bin/env bash
# Build the headless editor smoke (no SDL/GL). Works on standard Linux and Termux.
#
# On Termux/Bionic Zig's native libc probe looks for `crtbeginS.o`, which the Termux
# clang package does not expose under that name, and its internal linker cannot resolve
# Bionic's `/system` libc for this target. The fallback path below builds the Zig main
# object with a tiny `cc` shim (so Zig finds libc and emits a normal C `main`) and links
# it with Termux clang++/libc++ and the pinned Luau libraries.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
# shellcheck source=tools/deps.env
source "$root/tools/deps.env"

deps_prefix=${LOOMIS_DEPS_PREFIX:-$HOME/.local/share/loomis}
luau_prefix="$deps_prefix/luau/$LOOMIS_LUAU_VERSION"
cxx=${CXX:-c++}
cc_bin=${CC:-cc}
out="$root/zig-out/loomis_editor_headless_smoke"

need_bootstrap=0
for lib in VM Compiler Ast Bytecode Common Analysis Config; do
  [ -f "$luau_prefix/lib/libLuau.$lib.a" ] || need_bootstrap=1
done
if [ "$need_bootstrap" -ne 0 ]; then
  echo "Missing Luau native deps; running ./bootstrap.sh native..." >&2
  "$root/bootstrap.sh" native
fi

mkdir -p "$root/zig-out"
work_dir="${TMPDIR:-$root/.zig-cache}/loomis-headless-link"
mkdir -p "$work_dir"

# Zig's libc probe on Termux asks the C compiler for crtbeginS.o, which Termux clang
# reports by echoing the query name back. Point it at the equivalent dynamic CRT object
# through a private CC shim; normal Linux toolchains need no shim.
cc_path=$(command -v "$cc_bin" 2>/dev/null || printf '%s' "$cc_bin")
crtbegin_s=$("$cc_path" -print-file-name=crtbeginS.o 2>/dev/null || true)
crtbegin_dynamic=$("$cc_path" -print-file-name=crtbegin_dynamic.o 2>/dev/null || true)
needs_cc_shim=0
if [ "$crtbegin_s" = "crtbeginS.o" ] && [ -n "$crtbegin_dynamic" ] && [ "$crtbegin_dynamic" != "crtbegin_dynamic.o" ]; then
  needs_cc_shim=1
  sh_path=$(command -v sh 2>/dev/null || printf '/bin/sh')
  shim="$work_dir/loomis-cc-shim.sh"
  {
    printf '#!%s\n' "$sh_path"
    printf 'if [ "$1" = "-print-file-name=crtbeginS.o" ]; then\n'
    printf '  exec "%s" -print-file-name=crtbegin_dynamic.o\n' "$cc_path"
    printf 'fi\n'
    printf 'exec "%s" "$@"\n' "$cc_path"
  } > "$shim"
  chmod +x "$shim"
  export CC="$shim"
fi

# Standard Linux: let Zig build and link normally. On Termux go straight to the manual
# link path because Zig's internal linker does not resolve /system Bionic libs here.
if [ "$needs_cc_shim" -eq 0 ]; then
  build_log="$work_dir/zig-build.log"
  if zig build editor-headless-smoke -Ddeps-prefix="$deps_prefix" "$@" 2>&1 | tee "$build_log"; then
    echo "Built $out"
    exit 0
  fi
  echo "zig build failed; showing error context..." >&2
  grep -B20 -A5 "error:" "$build_log" | tail -60 >&2 || tail -40 "$build_log" >&2 || true
fi

echo "building headless smoke for Termux/Bionic..."
work="$work_dir"
main_obj="$work/loomis_editor_headless_smoke_main.o"
stubs_obj="$work/headless_stubs.o"
bridge_obj="$work/editor_luau_bridge_headless.o"
analysis_obj="$work/editor_luau_analysis_headless.o"
tls_obj="$work/tls_align.o"

# Build the Zig entry object with libc linked so it exports a C `main` instead of Zig's
# raw `_start`, allowing Termux clang++'s Bionic startup/CRT objects to initialize libc++
# and static constructors correctly.
zig build-obj -fPIC -OReleaseSafe -lc \
  --dep loomis \
  -Mroot="$root/apps/editor/src/main_headless_smoke.zig" \
  "$root/src/ui/font_stb.c" \
  "$root/third_party/stb_vorbis.c" \
  -OReleaseSafe \
  -Mloomis="$root/src/loomis.zig" \
  -femit-bin="$main_obj"

"$cc_path" -O2 -fPIC -c "$root/apps/editor/src/headless_stubs.c" -o "$stubs_obj"

bridge_args=("$cxx" -O2 -std=c++17 -fPIC)
for include_dir in VM Compiler Ast Common; do
  bridge_args+=("-I$luau_prefix/include/$include_dir")
done
bridge_args+=(-c "$root/src/scripting/luau_bridge.cpp" -o "$bridge_obj")
"${bridge_args[@]}"

analysis_args=("$cxx" -O2 -std=c++17 -fPIC)
for include_dir in VM Compiler Ast Common Analysis Config; do
  analysis_args+=("-I$luau_prefix/include/$include_dir")
done
analysis_args+=(-c "$root/src/scripting/luau_analysis.cpp" -o "$analysis_obj")
"${analysis_args[@]}"

# TLS alignment shim for Termux/Bionic + Zig-produced objects.
cat > "$work/tls_align.S" <<'ASM'
.section .tdata,"awT",@progbits
.p2align 6
.byte 0
.section .tbss,"awT",@nobits
.p2align 6
.byte 0
ASM
"$cc_path" -c "$work/tls_align.S" -o "$tls_obj"

link_args=(
  "$tls_obj"
  "$main_obj"
  "$stubs_obj"
  "$bridge_obj"
  "$analysis_obj"
  "$luau_prefix/lib/libLuau.Analysis.a"
  "$luau_prefix/lib/libLuau.Config.a"
  "$luau_prefix/lib/libLuau.VM.a"
  "$luau_prefix/lib/libLuau.Compiler.a"
  "$luau_prefix/lib/libLuau.Ast.a"
  "$luau_prefix/lib/libLuau.Bytecode.a"
  "$luau_prefix/lib/libLuau.Common.a"
  -lpthread
)

if [ "$needs_cc_shim" -eq 1 ]; then
  # Termux/Bionic: libc/libm/libdl are provided by the Android runtime; libc++_shared is
  # linked from the Termux prefix.
  link_args+=(-L"${PREFIX:-/data/data/com.termux/files/usr}/lib")
  if [ -f "${PREFIX:-/data/data/com.termux/files/usr}/lib/libc++_shared.so" ]; then
    link_args+=("${PREFIX:-/data/data/com.termux/files/usr}/lib/libc++_shared.so")
  fi
else
  link_args+=(-L"${PREFIX:-/usr}/lib")
  clang_rt_builtins=$(ls "${PREFIX:-/usr}"/lib/clang/*/lib/linux/libclang_rt.builtins-*.a 2>/dev/null | head -1 || true)
  if [ -n "$clang_rt_builtins" ]; then
    link_args+=("$clang_rt_builtins")
  fi
  if [ -f "${PREFIX:-/usr}/lib/libc++_shared.so" ]; then
    link_args+=("${PREFIX:-/usr}/lib/libc++_shared.so")
  fi
  link_args+=(-ldl -lm)
fi

"$cxx" -o "$out" "${link_args[@]}"

if command -v termux-elf-cleaner >/dev/null 2>&1; then
  termux-elf-cleaner "$out" >/dev/null 2>&1 || true
fi

echo "Built $out (manual link fallback)"
