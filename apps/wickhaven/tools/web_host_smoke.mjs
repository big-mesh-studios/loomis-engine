#!/usr/bin/env node
// Headless boot/input/save smoke for the standalone Wickhaven browser player.
//
// Node cannot provide WebGL2 or real WebAudio, so this harness supplies a recording
// stub GL context and AudioContext plus a tiny DOM/RAF/fetch shim, then loads the exact
// built web host (`zig-out/wickhaven-web/host-*.js`), wasm, Luau module, and authored
// project files. It verifies the standalone page boot path, player-mode startup, keyboard
// movement, pause/save, localStorage persistence, reload Continue, and named audio requests.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import vm from "node:vm";

const here = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(here, "../../..");
const webDir = path.resolve(repoRoot, process.argv[2] || "zig-out/wickhaven-web");
const storageKey = "loomis.save.save.continue";

function fail(message) {
  console.error("FAIL  " + message);
  process.exitCode = 1;
  throw new Error(message);
}
function expect(condition, message) {
  if (!condition) fail(message);
  console.log("PASS  " + message);
}

function installFakeBrowser({ storage, audioRecorder }) {
  const listeners = new Map();
  const addListener = (target) => (type, fn) => {
    if (!listeners.has(target)) listeners.set(target, new Map());
    const table = listeners.get(target);
    if (!table.has(type)) table.set(type, []);
    table.get(type).push(fn);
  };
  const dispatch = (target, type, event) => {
    const table = listeners.get(target);
    const list = table && table.get(type);
    if (!list) return;
    for (const fn of list) fn(event);
  };
  const rafQueue = [];
  const requestAnimationFrame = (callback) => {
    rafQueue.push(callback);
    return rafQueue.length;
  };
  const status = { textContent: "", style: {} };
  const fullscreenButton = { addEventListener: () => {}, style: {} };
  const canvasListeners = new Map();
  const canvas = {
    width: 0,
    height: 0,
    clientWidth: 960,
    clientHeight: 540,
    style: {},
    dataset: {},
    tabIndex: 0,
    addEventListener(type, fn) {
      if (!canvasListeners.has(type)) canvasListeners.set(type, []);
      canvasListeners.get(type).push(fn);
    },
    dispatch(type, event) {
      const list = canvasListeners.get(type) || [];
      for (const fn of list) fn(event);
    },
    setPointerCapture() {},
    focus() {},
    requestPointerLock() {
      return Promise.resolve();
    },
    getBoundingClientRect() {
      return { left: 0, top: 0, width: this.clientWidth, height: this.clientHeight };
    },
    getContext(kind) {
      if (kind !== "webgl2") return null;
      return new Proxy(
        {},
        {
          get(_target, property) {
            if (typeof property !== "string") return undefined;
            if (property === "getParameter") return () => 4096;
            if (property === "getShaderParameter" || property === "getProgramParameter") return () => true;
            if (property === "getUniformLocation") return () => ({});
            if (property === "checkFramebufferStatus") return () => 36053;
            if (property === "getExtension") return () => null;
            if (property === "getShaderInfoLog" || property === "getProgramInfoLog") return () => "";
            if (property === "getError") return () => 0;
            if (property === "isContextLost") return () => false;
            if (property === "getAttribLocation") return () => 0;
            if (property.startsWith("create")) return () => ({});
            if (property[0] >= "A" && property[0] <= "Z") return 1;
            return () => undefined;
          },
        },
      );
    },
  };

  const makeElement = () => ({
    style: {},
    value: "",
    setAttribute() {},
    addEventListener() {},
    remove() {},
    click() {},
    focus() {},
    blur() {},
    appendChild() {},
  });

  const fakeWindow = {
    location: new URL("http://127.0.0.1:8773/index.html"),
    devicePixelRatio: 1,
    addEventListener: addListener("window"),
    removeEventListener() {},
    setTimeout: globalThis.setTimeout.bind(globalThis),
    clearTimeout: globalThis.clearTimeout.bind(globalThis),
    setInterval: globalThis.setInterval.bind(globalThis),
    clearInterval: globalThis.clearInterval.bind(globalThis),
    requestAnimationFrame,
    cancelAnimationFrame() {},
    matchMedia(query) {
      return {
        matches: query.includes("resolution") ? true : false,
        addEventListener() {},
        removeEventListener() {},
      };
    },
    localStorage: {
      getItem(key) {
        return storage.has(key) ? storage.get(key) : null;
      },
      setItem(key, value) {
        storage.set(key, String(value));
      },
      removeItem(key) {
        storage.delete(key);
      },
    },
    screen: {
      orientation: { lock: () => Promise.resolve(), unlock() {} },
    },
    LOOMIS_PLAYER_MODE: true,
  };
  const fakeDocument = {
    fullscreenEnabled: false,
    fullscreenElement: null,
    pointerLockElement: null,
    activeElement: null,
    body: { appendChild() {} },
    documentElement: { requestFullscreen: () => Promise.resolve() },
    addEventListener: addListener("document"),
    exitFullscreen() {},
    getElementById(id) {
      if (id === "canvas") return canvas;
      if (id === "status") return status;
      if (id === "fullscreen-button") return fullscreenButton;
      return null;
    },
    createElement() {
      return makeElement();
    },
  };

  class AudioParamStub {
    constructor() {
      this.value = 0;
    }
    setValueAtTime(value) {
      this.value = value;
    }
    linearRampToValueAtTime(value) {
      this.value = value;
    }
    cancelScheduledValues() {}
  }
  class AudioNodeStub {
    connect(destination) {
      return destination;
    }
  }
  class GainStub extends AudioNodeStub {
    constructor() {
      super();
      this.gain = new AudioParamStub();
    }
  }
  class SourceStub extends AudioNodeStub {
    constructor() {
      super();
      this.buffer = null;
      this.loop = false;
      this.onended = null;
    }
    start() {
      audioRecorder.started.push({ loop: this.loop });
    }
    stop() {
      audioRecorder.stopped += 1;
    }
  }
  class AudioContextStub {
    constructor() {
      this.state = "running";
      this.currentTime = 0;
      this.destination = new AudioNodeStub();
      audioRecorder.contexts += 1;
    }
    createBufferSource() {
      return new SourceStub();
    }
    createGain() {
      return new GainStub();
    }
    decodeAudioData(_bytes) {
      audioRecorder.decoded += 1;
      return Promise.resolve({ duration: 1, length: 1, sampleRate: 48000, numberOfChannels: 2 });
    }
    resume() {
      return Promise.resolve();
    }
  }
  fakeWindow.AudioContext = AudioContextStub;
  fakeWindow.webkitAudioContext = AudioContextStub;

  const globals = {
    window: fakeWindow,
    document: fakeDocument,
    navigator: { clipboard: {}, storage: undefined },
    screen: fakeWindow.screen,
    location: fakeWindow.location,
    localStorage: fakeWindow.localStorage,
    requestAnimationFrame,
    cancelAnimationFrame() {},
    AudioContext: AudioContextStub,
    webkitAudioContext: AudioContextStub,
    matchMedia: fakeWindow.matchMedia,
    LOOMIS_PLAYER_MODE: true,
  };
  for (const [name, value] of Object.entries(globals)) {
    Object.defineProperty(globalThis, name, { value, configurable: true, writable: true });
  }
  globalThis.window.document = fakeDocument;

  const fetched = [];
  globalThis.fetch = async (url) => {
    const resolved = new URL(String(url), fakeWindow.location.href);
    const relative = decodeURIComponent(resolved.pathname).replace(/^\/+/, "");
    const filePath = path.join(webDir, relative);
    fetched.push(relative);
    if (!fs.existsSync(filePath) || !fs.statSync(filePath).isFile()) {
      return { ok: false, status: 404, async arrayBuffer() { return new ArrayBuffer(0); }, async text() { return ""; } };
    }
    const data = fs.readFileSync(filePath);
    return {
      ok: true,
      status: 200,
      async arrayBuffer() {
        return data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
      },
      async text() {
        return data.toString("utf8");
      },
    };
  };

  return {
    canvas,
    dispatch,
    rafQueue,
    status,
    fakeWindow,
    fakeDocument,
    runRaf(now) {
      const callbacks = rafQueue.splice(0, rafQueue.length);
      for (const callback of callbacks) callback(now);
    },
  };
}

async function waitFor(predicate, label, timeoutMs = 20000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  fail(`timed out waiting for ${label}`);
}

async function main() {
  const continueMode = process.argv.includes("--continue");
  const storageFile = process.env.WICKHAVEN_SMOKE_STORAGE || "";
  const indexHtml = fs.readFileSync(path.join(webDir, "index.html"), "utf8");
  const hostMatch = indexHtml.match(/src="\.\/(host-[^"]+\.js)"/);
  const luauMatch = indexHtml.match(/src="\.\/(luau_host-[^"]+\.js)"/);
  if (!hostMatch) fail("generated index.html does not reference a hashed host script");
  if (!luauMatch) fail("generated index.html does not reference a hashed luau host script");
  const hostPath = path.join(webDir, hostMatch[1]);
  const luauBridgePath = path.join(webDir, luauMatch[1]);
  expect(indexHtml.includes("window.LOOMIS_PLAYER_MODE = true"), "player page enables standalone player mode before host boot");
  expect(fs.existsSync(path.join(webDir, "loomis_editor.wasm")), "web build contains loomis_editor.wasm");
  expect(fs.existsSync(path.join(webDir, "project", "loomis.project")), "web build contains authored project");
  expect(!fs.existsSync(path.join(webDir, "project", ".loomis")), "web build excludes local .loomis saves");

  const storage = new Map();
  if (continueMode) {
    expect(Boolean(storageFile) && fs.existsSync(storageFile), "reload harness has persisted localStorage contents");
    for (const [key, value] of Object.entries(JSON.parse(fs.readFileSync(storageFile, "utf8")))) storage.set(key, value);
  }
  const audioRecorder = { started: [], stopped: 0, decoded: 0, contexts: 0 };
  const env = installFakeBrowser({ storage, audioRecorder });
  vm.runInThisContext(fs.readFileSync(luauBridgePath, "utf8"), { filename: luauBridgePath });
  expect(Boolean(globalThis.LoomisLuauHost), "shared Luau browser host bridge loaded");
  const luauModuleUrl = pathToFileURL(path.join(webDir, "luau_web.mjs")).href;
  globalThis.__loomisPreloadedLuauModule = await import(luauModuleUrl);
  let hostSource = fs.readFileSync(hostPath, "utf8");
  const dynamicImport = "await import(`./luau_web.mjs?v=${loadToken}`)";
  if (!hostSource.includes(dynamicImport)) fail("built host does not have the expected Luau module import");
  hostSource = hostSource.replace(dynamicImport, "globalThis.__loomisPreloadedLuauModule");
  vm.runInThisContext(hostSource, { filename: hostPath });

  const editor = globalThis.window.__loomisEditor;
  expect(Boolean(editor), "browser host exposes __loomisEditor diagnostics");
  const bootStart = performance.now();
  await waitFor(() => editor.state() !== null, "web player boot");
  const bootMs = performance.now() - bootStart;
  let state = editor.state();
  expect(state.playerMode, "standalone web host starts runtime in player mode");
  expect(state.playing && state.playRunning, "player mode is running the authored game shell");
  if (!state.scriptInfos.every((entry) => entry.ok)) {
    console.error("script diagnostics:", JSON.stringify(state.scriptInfos));
    console.error("logs:", JSON.stringify(editor.playLogs()));
  }
  expect(state.scripts > 0 && state.scriptInfos.every((entry) => entry.ok), "all authored Luau scripts compiled");
  expect(env.status.textContent === "", `no boot error (status: ${env.status.textContent})`);

  const pump = (frames, start) => {
    let now = start;
    for (let index = 0; index < frames; index += 1) {
      now += 16.6667;
      env.runRaf(now);
    }
    return now;
  };
  const settle = () => new Promise((resolve) => setTimeout(resolve, 10));
  let now = pump(6, 0);
  await settle();

  const sendKey = (key, down) => {
    const event = {
      key,
      code: `Key${key.toUpperCase()}`,
      isComposing: false,
      ctrlKey: false,
      metaKey: false,
      altKey: false,
      shiftKey: false,
      preventDefault() {},
      repeat: false,
    };
    env.dispatch("window", down ? "keydown" : "keyup", event);
  };
  const tapKey = (key, frames = 4) => {
    sendKey(key, true);
    now = pump(1, now);
    sendKey(key, false);
    now = pump(frames, now);
  };

  if (continueMode) {
    const savedData = JSON.parse(storage.get(storageKey));
    tapKey("q", 20);
    await settle();
    const restored = editor.playEntity("Player");
    expect(restored && Math.abs(restored.x - savedData.x) < 0.05 && Math.abs(restored.y - savedData.y) < 0.05,
      "Continue restores the saved player position in the village after reload");
    expect(restored.x > 4.5, "Continue resumes the saved run rather than a fresh title state");
    console.log("PASS  standalone browser player continues a saved game across reload");
    return;
  }

  // Title -> New Game -> village.
  tapKey("e", 20);
  await settle();
  state = editor.state();
  expect(state.playing && state.simElapsed > 0, "keyboard input advances the standalone game simulation");

  // Hold D and verify player movement through the authored collision/script path.
  const startPosition = editor.playEntity("Player");
  expect(startPosition && Number.isFinite(startPosition.x), "player entity is addressable in the play world");
  sendKey("d", true);
  now = pump(25, now);
  sendKey("d", false);
  now = pump(3, now);
  const movedPosition = editor.playEntity("Player");
  expect(movedPosition && startPosition && movedPosition.x > startPosition.x + 0.5, "held movement key moves the player right in the village");
  expect(Math.abs(movedPosition.y - startPosition.y) < 0.05, "unobstructed horizontal movement stays on the village row");

  // Pause and save to localStorage.
  tapKey("p", 4);
  tapKey("q", 4);
  await settle();
  expect(storage.has(storageKey), "pause save writes localStorage loomis.save.save.continue");
  const saved = storage.get(storageKey);
  expect(saved.includes("room.village"), "saved Continue payload records the village room");
  const savedData = JSON.parse(saved);
  expect(Math.abs(savedData.x - movedPosition.x) < 0.05, "saved Continue payload records the moved player position");
  expect(audioRecorder.decoded > 0, "named audio decoding requested OGG assets through WebAudio");
  expect(audioRecorder.started.some((entry) => entry.loop), "named music channel started a looping WebAudio source");
  expect(audioRecorder.started.some((entry) => !entry.loop), "named SFX channel started a one-shot WebAudio source");

  if (storageFile) {
    fs.writeFileSync(storageFile, JSON.stringify(Object.fromEntries(storage.entries())));
    const child = await new Promise((resolve, reject) => {
      import("node:child_process").then(({ spawn }) => {
        const childProcess = spawn(
          process.execPath,
          [fileURLToPath(import.meta.url), webDir, "--continue"],
          { env: { ...process.env, WICKHAVEN_SMOKE_STORAGE: storageFile }, stdio: "inherit" },
        );
        childProcess.on("error", reject);
        childProcess.on("exit", (code) => resolve(code));
      }).catch(reject);
    });
    expect(child === 0, "fresh reload of the standalone browser player continues from localStorage");
  }
  const finalState = editor.state();
  console.log(`METRIC web_boot_ms=${bootMs.toFixed(1)} wasm_memory_bytes=${finalState.wasmMemoryBytes} frame_avg_ms=${finalState.frameAvgMs.toFixed(2)} frame_p95_ms=${finalState.frameP95Ms.toFixed(2)} frames=${finalState.frameSamples}`);
  console.log(`METRIC profiler=${JSON.stringify(finalState.profiler)}`);
  console.log("PASS  standalone browser player boot, input, save, and audio verified");
}

main().catch((error) => {
  console.error(error.stack || error);
  process.exitCode = 1;
});
