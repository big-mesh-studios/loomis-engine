// Node-side smoke test for the Emscripten-built Luau wasm probe.
// The same generated ES module and wasm binary can be loaded by a browser page.

import createLuauProbe from "./build_wasm/luau_probe.mjs";

const module = await createLuauProbe();

const yieldedPtr = module._malloc(8);
const finishedPtr = module._malloc(8);
const errorPtr = module._malloc(256);
if (!yieldedPtr || !finishedPtr || !errorPtr) {
  console.error("wasm memory allocation failed");
  process.exit(1);
}

// Direct numeric arguments and linear-memory output pointers. No JSON or strings carry the
// values across the language boundary.
const status = module._loomis_luau_coroutine_probe(
  21.0,
  yieldedPtr,
  finishedPtr,
  errorPtr,
  256,
);

const yielded = module.HEAPF64[yieldedPtr >> 3];
const finished = module.HEAPF64[finishedPtr >> 3];
if (status !== 0) {
  const bytes = module.HEAPU8.subarray(errorPtr, errorPtr + 256);
  const end = bytes.indexOf(0);
  const message = new TextDecoder().decode(bytes.subarray(0, end < 0 ? bytes.length : end));
  console.error(`luau wasm probe failed status=${status}: ${message}`);
  process.exit(2);
}

console.log(`luau wasm probe: input=21 yielded=${yielded} finished=${finished}`);
module._free(yieldedPtr);
module._free(finishedPtr);
module._free(errorPtr);

if (yielded !== 42 || finished !== 42.5) process.exit(3);
