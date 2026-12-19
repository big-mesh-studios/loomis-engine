# Phase 0 Luau direct-binding spike

This spike embeds official **Luau 0.751** as a native library and calls it through a small C++
bridge with numeric arguments and results. There is no JSON or snapshot serialization. The
probe compiles a Luau chunk, calls a function with an input number, resumes a coroutine twice,
and returns both yielded and final numbers directly to Zig.

## What it proves

- Official Luau builds as static VM/Compiler/Ast/Bytecode/Common libraries outside the engine
  tree and links into a Zig object without Cargo or Node.
- A Zig entry can call typed numeric bridge functions; Luau values do not need to be encoded
  as strings.
- Coroutines are resumed by the host one step at a time, matching the scheduling model in the
  plan.
- A C++ bridge compiled with the system toolchain matches the static libraries' C++ ABI; a
  small C++ entry calls the Zig-exported probe entry.

## Run

Luau sources are pinned externally (not committed). Build its CMake static targets with
`LUAU_BUILD_CLI=OFF`, `LUAU_BUILD_TESTS=OFF`, `LUAU_BUILD_WEB=OFF`, `LUAU_BUILD_SHARED=OFF`
for the three-vector build. Arrange a prefix with:

```text
include/{VM,Compiler,Ast,Common}/
lib/libLuau.{VM,Compiler,Ast,Bytecode,Common}.a
```

Then run:

```sh
spikes/luau/build.sh /path/to/luau-prefix /path/to/zig
```

Expected output:

```text
luau native probe: input=21 yielded=42 finished=42.5
```

## Not yet covered

The browser/wasm VM build, lifetime-preserving script instances, engine component bindings,
hot reload, and time/instruction guards. The next scripting slice wraps this bridge in a
persistent context API and adds the wasm build path.
