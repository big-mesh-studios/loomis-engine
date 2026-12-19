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

## Browser/wasm probe

Luau 0.751 is also built as Emscripten static libraries and linked with the same C++ bridge into
an ES module plus wasm binary. Values still cross directly as numbers and linear-memory
pointers; there is no JSON bridge.

```sh
# Build Luau's wasm static libraries once with emcmake (see build_wasm.sh header).
spikes/luau/build_wasm.sh /path/to/luau-wasm-build /path/to/em++
node spikes/luau/wasm_test.mjs
```

Expected:

```text
luau wasm probe: input=21 yielded=42 finished=42.5
```

For a browser check, serve `spikes/luau/` and open `web_test.html`; it runs the same probe
through the generated ES module. In Phase 0 this was verified in Node and headless Chromium.
The wasm probe is 697 KiB; the Emscripten glue is separate and is not part of the Zig platform
host yet.

## Not yet covered

Lifetime-preserving script instances, engine component bindings, hot reload, time/instruction
guards, and integrating the Luau wasm module with the Zig engine module/host. The next
scripting slice wraps this bridge in a persistent context API and replaces the probe-specific
Emscripten glue with the engine's chosen wasm integration.
