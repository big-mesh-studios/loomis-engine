// Minimal browser host for the Loomis editor.
//
// This file owns only platform plumbing: one canvas WebGL2 context, the engine RHI's
// `loomis_gl_*` imports, the engine-driven ECS UI shell inside `loomis_editor.wasm`,
// text-input/IME/clipboard bridges, project persistence, and event-driven rAF scheduling.
// All editor policy, document ownership, commands, undo history, scene rendering, and
// editor chrome live in the Zig runtime.

(() => {
  "use strict";

  const canvas = document.getElementById("canvas");
  const status = document.getElementById("status");
  const profileElement = document.getElementById("profile");
  const decoder = new TextDecoder();
  const encoder = new TextEncoder();
  const playerMode = Boolean(globalThis.LOOMIS_PLAYER_MODE);
  const profileMode = playerMode && (
    new URLSearchParams(window.location.search).get("profile") === "1" ||
    Boolean(globalThis.LOOMIS_PROFILE)
  );
  const hostTimingNow = typeof performance !== "undefined" && performance.now ? () => performance.now() : () => Date.now();
  const hostBootStartTime = hostTimingNow();
  let hostReadyMs = 0;
  let lastProfileUpdate = 0;
  const heldKeys = new Set();

  let gl = null;
  let luau = null;
  let luauHostPointer = 0;
  let analysis = null;
  const analysisResultAllocations = new Map();
  let wasm = null;
  let memory = null;
  let ready = false;
  let scheduled = false;
  const pendingCaptures = [];
  let frames = 0;
  let lastFrameTime = 0;
  let frameTimeSamples = [];
  let frameTimeTotalMs = 0;
  let frameTimeCount = 0;
  let projectDirectoryHandle = null;
  let projectDirectoryName = "";
  let httpProjectBase = null;
  let projectSnapshots = new Map();
  let projectFileMap = new Map();
  let projectDisplayName = "Untitled Project";
  const projectMenuState = { storedProject: null };
  const projectMenuRequests = [];
  let projectMenuDrainScheduled = false;
  let projectSnapshotPersistTimer = null;
  let projectDbPromise = null;
  let fallbackDirPromise = null;
  let fallbackInitialized = false;
  let fallbackActive = false;
  let clipboardCache = "";
  let clipboardWriteChain = Promise.resolve();
  let imeInput = null;
  let imeComposing = false;
  let imeJustEnded = false;
  let pasteInFlight = false;
  let dprMediaQuery = null;
  let lastEditorSafeAreaKey = "";
  let namedAudioContext = null;
  let projectSoundPaths = new Map();
  const namedAudioBuffers = new Map();
  const namedAudioPending = new Map();
  const namedAudioChannels = new Map();
  const namedAudioPendingChannels = new Map();
  let nextNamedAudioToken = 1;

  if (typeof window !== "undefined") {
    const resumeAudio = () => {
      if (namedAudioContext && namedAudioContext.state === "suspended") namedAudioContext.resume().catch(() => {});
    };
    window.addEventListener("pointerdown", resumeAudio, { passive: true });
    window.addEventListener("keydown", resumeAudio);
    window.addEventListener("touchstart", resumeAudio, { passive: true });
  }

  const KEY_BACKSPACE = 1;
  const KEY_TAB = 2;
  const KEY_ENTER = 3;
  const KEY_ESCAPE = 4;
  const KEY_LEFT = 5;
  const KEY_RIGHT = 6;
  const KEY_UP = 7;
  const KEY_DOWN = 8;
  const KEY_HOME = 9;
  const KEY_END = 10;
  const KEY_DELETE = 11;
  const KEY_SPACE = 12;
  const KEY_LETTER_BASE = 32;

  const shaders = new Map();
  const programs = new Map();
  const vertexArrays = new Map();
  const buffers = new Map();
  const textures = new Map();
  const framebuffers = new Map();
  const uniformLocations = new Map();
  let nextHandle = 1;

  function own(table, object) {
    const handle = nextHandle++;
    table.set(handle, object);
    return handle;
  }

  function get(table, handle, kind) {
    const object = table.get(handle);
    if (!object) throw new TypeError(`${kind} handle ${handle} is not valid`);
    return object;
  }

  function fatal(message) {
    status.textContent = message;
    console.error(message);
  }

  function bytes(pointer, length) {
    return new Uint8Array(memory.buffer, pointer, length);
  }

  function readEngineString(pointer, length) {
    if (!pointer || !length) return "";
    return decoder.decode(bytes(pointer, length));
  }

  function installClipboardBridge() {
    globalThis.__loomisClipboardGet = () => clipboardCache;
    globalThis.__loomisClipboardSet = (text) => {
      const value = String(text ?? "");
      clipboardCache = value;
      try {
        if (navigator.clipboard && navigator.clipboard.writeText) {
          clipboardWriteChain = clipboardWriteChain
            .then(() => navigator.clipboard.writeText(value))
            .catch(() => {});
        }
      } catch {
        // Clipboard API may be unavailable in non-secure contexts; the in-host cache still works.
      }
    };
  }
  installClipboardBridge();

  function shaderLog(shader) {
    return gl.getShaderInfoLog(shader) || "(no shader info log)";
  }

  function programLog(program) {
    return gl.getProgramInfoLog(program) || "(no program info log)";
  }

  // Behavior metadata and invocation values cross between the engine wasm memory and the
  // Luau wasm module. Both sides use the same fixed C ABI, but pointers are module-local, so
  // every string, option list, and parameter record is copied explicitly.
  const luauBehaviorScratch = new Map();

  function releaseLuauBehaviorScratch(context) {
    const entry = luauBehaviorScratch.get(context);
    if (!entry) return;
    if (wasm && wasm.loomis_free) wasm.loomis_free(entry.pointer, entry.size);
    luauBehaviorScratch.delete(context);
  }

  function readLuauBytes(pointer, length) {
    if (!luau || !pointer || !length) return new Uint8Array(0);
    const heap = luau.HEAPU8;
    if (pointer < 0 || length < 0 || pointer > heap.length || length > heap.length - pointer) {
      throw new Error(
        "Luau bridge returned an out-of-range byte range (stale luau_web.mjs or bridge ABI mismatch). Reload the page without cache.",
      );
    }
    return new Uint8Array(heap.buffer, pointer, length).slice();
  }

  function engineBehaviorDeclaration(context, outPointer) {
    if (!luau || !wasm || !context || !outPointer) return 0;
    releaseLuauBehaviorScratch(context);
    const metaPointer = luau._malloc(32);
    if (!metaPointer) return 0;
    try {
      if (!luau._loomis_luau_context_get_behavior_declaration(context, metaPointer)) return 0;
      const source = new DataView(luau.HEAPU8.buffer);
      const readPointer = (offset) => source.getUint32(offset, true);
      const readLength = (offset) => source.getUint32(offset, true);
      const declaration = {
        name: readLuauBytes(readPointer(metaPointer), readLength(metaPointer + 4)),
        label: readLuauBytes(readPointer(metaPointer + 8), readLength(metaPointer + 12)),
        error: readLuauBytes(readPointer(metaPointer + 16), readLength(metaPointer + 20)),
        params: [],
      };
      const paramsPointer = readPointer(metaPointer + 24);
      const paramCount = readLength(metaPointer + 28);
      for (let index = 0; index < paramCount; index += 1) {
        const base = paramsPointer + index * 120;
        const optionsPointer = readPointer(base + 96);
        const optionLengthsPointer = readPointer(base + 100);
        const optionCount = readLength(base + 104);
        const options = [];
        for (let option = 0; option < optionCount; option += 1) {
          const textPointer = readPointer(optionsPointer + option * 4);
          const textLength = readLength(optionLengthsPointer + option * 4);
          options.push(readLuauBytes(textPointer, textLength));
        }
        declaration.params.push({
          name: readLuauBytes(readPointer(base), readLength(base + 4)),
          label: readLuauBytes(readPointer(base + 8), readLength(base + 12)),
          kind: source.getInt32(base + 16, true),
          hasDefault: source.getInt32(base + 20, true) !== 0,
          defaultKind: source.getInt32(base + 24, true),
          defaultNumber: source.getFloat64(base + 32, true),
          defaultBoolean: source.getInt32(base + 40, true) !== 0,
          defaultText: readLuauBytes(readPointer(base + 44), readLength(base + 48)),
          hasMin: source.getInt32(base + 52, true) !== 0,
          minValue: source.getFloat64(base + 56, true),
          hasMax: source.getInt32(base + 64, true) !== 0,
          maxValue: source.getFloat64(base + 72, true),
          hasStep: source.getInt32(base + 80, true) !== 0,
          stepValue: source.getFloat64(base + 88, true),
          options,
          schema: readLuauBytes(readPointer(base + 108), readLength(base + 112)),
        });
      }

      // Pack the declaration, parameter records, option tables, and strings into one engine
      // allocation. The owner frees it on the next declaration query or context destroy.
      let cursor = 32 + declaration.params.length * 120;
      const align = (alignment) => {
        cursor = (cursor + alignment - 1) & ~(alignment - 1);
      };
      const optionLayouts = [];
      for (const param of declaration.params) {
        if (param.options.length === 0) {
          optionLayouts.push(null);
          continue;
        }
        align(4);
        const pointers = cursor;
        cursor += param.options.length * 4;
        align(4);
        const lengths = cursor;
        cursor += param.options.length * 4;
        optionLayouts.push({ pointers, lengths, stringOffsets: [] });
      }
      const placed = [];
      const place = (text) => {
        const bytes = text || new Uint8Array(0);
        const entry = { text: bytes, offset: cursor };
        cursor += bytes.length;
        placed.push(entry);
        return entry;
      };
      const name = place(declaration.name);
      const label = place(declaration.label);
      const error = place(declaration.error);
      for (const param of declaration.params) {
        param.namePlace = place(param.name);
        param.labelPlace = place(param.label);
        param.defaultPlace = place(param.defaultText);
        param.schemaPlace = place(param.schema);
      }
      for (let index = 0; index < declaration.params.length; index += 1) {
        const layout = optionLayouts[index];
        if (!layout) continue;
        for (const option of declaration.params[index].options) layout.stringOffsets.push(place(option));
      }

      const blockSize = Math.max(cursor, 1);
      const block = wasm.loomis_alloc(blockSize);
      if (!block) return 0;
      luauBehaviorScratch.set(context, { pointer: block, size: blockSize });
      for (const entry of placed) {
        if (entry.text.length > 0) {
          new Uint8Array(memory.buffer, block + entry.offset, entry.text.length).set(entry.text);
        }
      }
      const target = new DataView(memory.buffer);
      const stringPointer = (placed) => (placed.text.length > 0 ? block + placed.offset : 0);
      target.setUint32(outPointer, stringPointer(name), true);
      target.setUint32(outPointer + 4, name.text.length, true);
      target.setUint32(outPointer + 8, stringPointer(label), true);
      target.setUint32(outPointer + 12, label.text.length, true);
      target.setUint32(outPointer + 16, stringPointer(error), true);
      target.setUint32(outPointer + 20, error.text.length, true);
      target.setUint32(outPointer + 24, declaration.params.length > 0 ? block + 32 : 0, true);
      target.setUint32(outPointer + 28, declaration.params.length, true);

      for (let index = 0; index < declaration.params.length; index += 1) {
        const param = declaration.params[index];
        const base = block + 32 + index * 120;
        const layout = optionLayouts[index];
        target.setUint32(base, stringPointer(param.namePlace), true);
        target.setUint32(base + 4, param.name.length, true);
        target.setUint32(base + 8, stringPointer(param.labelPlace), true);
        target.setUint32(base + 12, param.label.length, true);
        target.setInt32(base + 16, param.kind, true);
        target.setInt32(base + 20, param.hasDefault ? 1 : 0, true);
        target.setInt32(base + 24, param.defaultKind, true);
        target.setFloat64(base + 32, param.defaultNumber, true);
        target.setInt32(base + 40, param.defaultBoolean ? 1 : 0, true);
        target.setUint32(base + 44, stringPointer(param.defaultPlace), true);
        target.setUint32(base + 48, param.defaultText.length, true);
        target.setInt32(base + 52, param.hasMin ? 1 : 0, true);
        target.setFloat64(base + 56, param.minValue, true);
        target.setInt32(base + 64, param.hasMax ? 1 : 0, true);
        target.setFloat64(base + 72, param.maxValue, true);
        target.setInt32(base + 80, param.hasStep ? 1 : 0, true);
        target.setFloat64(base + 88, param.stepValue, true);
        target.setUint32(base + 96, layout ? block + layout.pointers : 0, true);
        target.setUint32(base + 100, layout ? block + layout.lengths : 0, true);
        target.setUint32(base + 104, param.options.length, true);
        target.setUint32(base + 108, stringPointer(param.schemaPlace), true);
        target.setUint32(base + 112, param.schema.length, true);
        if (layout) {
          for (let option = 0; option < param.options.length; option += 1) {
            const placed = layout.stringOffsets[option];
            target.setUint32(block + layout.pointers + option * 4, stringPointer(placed), true);
            target.setUint32(block + layout.lengths + option * 4, placed.text.length, true);
          }
        }
      }
      return 1;
    } finally {
      luau._free(metaPointer);
    }
  }

  function invokeLuauBehavior(context, entity, hook, dt, valuesPointer, valueCount, errorPointer, errorCapacity) {
    if (!luau || !wasm || !context) return -1;
    const count = Math.max(valueCount, 0);
    const valuesInLuau = count > 0 ? luau._malloc(count * 48) : 0;
    const allocatedStrings = [];
    const capacity = Math.max(errorCapacity, 256);
    const errorInLuau = luau._malloc(capacity);
    if ((count > 0 && !valuesInLuau) || !errorInLuau) {
      if (valuesInLuau) luau._free(valuesInLuau);
      if (errorInLuau) luau._free(errorInLuau);
      return -1;
    }
    try {
      const source = new DataView(memory.buffer);
      const target = new DataView(luau.HEAPU8.buffer);
      const copyEngineBytesToLuau = (bytes) => {
        if (bytes.length === 0) return { pointer: 0, failed: false };
        const pointer = luau._malloc(bytes.length);
        if (!pointer) return { pointer: 0, failed: true };
        allocatedStrings.push(pointer);
        luau.HEAPU8.set(bytes, pointer);
        return { pointer, failed: false };
      };
      for (let index = 0; index < count; index += 1) {
        const input = valuesPointer + index * 48;
        const output = valuesInLuau + index * 48;
        const namePointer = source.getUint32(input, true);
        const nameLength = source.getUint32(input + 4, true);
        const kind = source.getInt32(input + 8, true);
        const textPointer = source.getUint32(input + 28, true);
        const textLength = source.getUint32(input + 32, true);
        const fieldsPointer = source.getUint32(input + 36, true);
        const fieldCount = source.getUint32(input + 40, true);
        const name = readEngineBytes(namePointer, nameLength);
        const text = readEngineBytes(textPointer, textLength);
        const nameCopy = copyEngineBytesToLuau(name);
        const textCopy = copyEngineBytesToLuau(text);
        if (nameCopy.failed || textCopy.failed) return -1;
        target.setUint32(output, nameCopy.pointer, true);
        target.setUint32(output + 4, name.length, true);
        target.setInt32(output + 8, kind, true);
        target.setFloat64(output + 16, source.getFloat64(input + 16, true), true);
        target.setInt32(output + 24, source.getInt32(input + 24, true), true);
        target.setUint32(output + 28, textCopy.pointer, true);
        target.setUint32(output + 32, text.length, true);
        let fieldsInLuau = 0;
        let fieldsCountOut = 0;
        if (kind === 9 && fieldsPointer !== 0 && fieldCount > 0) {
          fieldsInLuau = luau._malloc(fieldCount * 40);
          if (!fieldsInLuau) return -1;
          allocatedStrings.push(fieldsInLuau);
          fieldsCountOut = fieldCount;
          for (let fieldIndex = 0; fieldIndex < fieldCount; fieldIndex += 1) {
            const fieldInput = fieldsPointer + fieldIndex * 40;
            const fieldOutput = fieldsInLuau + fieldIndex * 40;
            const fieldName = readEngineBytes(
              source.getUint32(fieldInput, true),
              source.getUint32(fieldInput + 4, true),
            );
            const fieldText = readEngineBytes(
              source.getUint32(fieldInput + 28, true),
              source.getUint32(fieldInput + 32, true),
            );
            const fieldNameCopy = copyEngineBytesToLuau(fieldName);
            const fieldTextCopy = copyEngineBytesToLuau(fieldText);
            if (fieldNameCopy.failed || fieldTextCopy.failed) return -1;
            target.setUint32(fieldOutput, fieldNameCopy.pointer, true);
            target.setUint32(fieldOutput + 4, fieldName.length, true);
            target.setInt32(fieldOutput + 8, source.getInt32(fieldInput + 8, true), true);
            target.setFloat64(fieldOutput + 16, source.getFloat64(fieldInput + 16, true), true);
            target.setInt32(fieldOutput + 24, source.getInt32(fieldInput + 24, true), true);
            target.setUint32(fieldOutput + 28, fieldTextCopy.pointer, true);
            target.setUint32(fieldOutput + 32, fieldText.length, true);
          }
        }
        target.setUint32(output + 36, fieldsInLuau, true);
        target.setUint32(output + 40, fieldsCountOut, true);
      }
      const status = luau._loomis_luau_context_invoke_behavior(
        context,
        entity,
        hook,
        dt,
        valuesInLuau,
        count,
        errorInLuau,
        capacity,
      );
      if (errorPointer && errorCapacity > 0) {
        let end = 0;
        while (end < capacity && luau.HEAPU8[errorInLuau + end] !== 0) end += 1;
        const max = Math.min(end, errorCapacity - 1);
        if (max > 0) new Uint8Array(memory.buffer, errorPointer, max).set(luau.HEAPU8.subarray(errorInLuau, errorInLuau + max));
        new Uint8Array(memory.buffer, errorPointer + max, 1)[0] = 0;
      }
      return status;
    } finally {
      for (const pointer of allocatedStrings) luau._free(pointer);
      if (valuesInLuau) luau._free(valuesInLuau);
      luau._free(errorInLuau);
    }
  }

  function readEngineBytes(pointer, length) {
    if (!pointer || !length) return new Uint8Array(0);
    return new Uint8Array(memory.buffer, pointer, length).slice();
  }

  function requestFullscreenLandscape() {
    if (document.fullscreenElement) {
      try {
        screen.orientation?.unlock?.();
      } catch (_) {}
      if (document.exitFullscreen) {
        try {
          const result = document.exitFullscreen();
          if (result && typeof result.catch === "function") result.catch(() => {});
        } catch (_) {}
      }
      return;
    }
    if (document.fullscreenEnabled === false) return;
    try {
      const target = document.documentElement;
      if (target.requestFullscreen) {
        const result = target.requestFullscreen();
        if (result && typeof result.catch === "function") result.catch(() => {});
      }
    } catch (_) {}
    // Ask for the landscape lock in the same user gesture. Browsers decide when the
    // fullscreen transition completes and may reject the lock; both are harmless.
    try {
      const result = screen.orientation?.lock?.("landscape");
      if (result && typeof result.catch === "function") result.catch(() => {});
    } catch (_) {}
  }

  document.addEventListener("fullscreenchange", () => {
    resize();
  });
  {
    const fullscreenButton = document.getElementById("fullscreen-button");
    if (fullscreenButton) {
      fullscreenButton.addEventListener("click", (event) => {
        event.preventDefault();
        requestFullscreenLandscape();
        requestFrame();
      });
    }
  }

  // Engine RHI imports, the engine clipboard bridge, and the Luau wasm module bridge.
  const PROJECT_MENU_EXAMPLES = [
    { id: "animal-hospital", name: "Animal Hospital" },
    { id: "editor-project", name: "Editor Demo" },
    { id: "editor-world", name: "Editor World" },
    { id: "nes-platformer", name: "NES Platformer" },
    { id: "slime-slasher", name: "Slime Slasher" },
    { id: "wickhaven", name: "Wickhaven" },
    { id: "sandbox", name: "Sandbox" },
  ];

  function toUint8Array(value) {
    if (!value) return new Uint8Array(0);
    if (value instanceof Uint8Array) return value;
    if (value instanceof ArrayBuffer) return new Uint8Array(value);
    if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
    if (Array.isArray(value)) return new Uint8Array(value);
    return new Uint8Array(0);
  }

  function projectManifestName(manifestBytes) {
    if (!manifestBytes) return "";
    try {
      const parsed = parseProjectManifest(decoder.decode(toUint8Array(manifestBytes)));
      return parsed.name || "";
    } catch {
      return "";
    }
  }

  function setProjectMenuStatusSafe(message) {
    if (!ready || !wasm || typeof wasm.loomis_editor_set_project_menu_status !== "function") return;
    const encoded = encoder.encode(String(message || ""));
    const pointer = wasm.loomis_alloc(Math.max(encoded.length, 1));
    if (!pointer) return;
    try {
      if (encoded.length > 0) new Uint8Array(memory.buffer, pointer, encoded.length).set(encoded);
      wasm.loomis_editor_set_project_menu_status(pointer, encoded.length);
    } finally {
      wasm.loomis_free(pointer, Math.max(encoded.length, 1));
    }
    requestFrame();
  }

  function setProjectMenuContinueSafe(available, name) {
    if (!ready || !wasm || typeof wasm.loomis_editor_set_project_menu_continue !== "function") return;
    const encoded = encoder.encode(String(name || ""));
    const pointer = wasm.loomis_alloc(Math.max(encoded.length, 1));
    if (!pointer) return;
    try {
      if (encoded.length > 0) new Uint8Array(memory.buffer, pointer, encoded.length).set(encoded);
      wasm.loomis_editor_set_project_menu_continue(available ? 1 : 0, pointer, encoded.length);
    } finally {
      wasm.loomis_free(pointer, Math.max(encoded.length, 1));
    }
    requestFrame();
  }

  function setProjectMenuBusySafe(busy) {
    if (!ready || !wasm || typeof wasm.loomis_editor_set_project_menu_busy !== "function") return;
    wasm.loomis_editor_set_project_menu_busy(busy ? 1 : 0);
    requestFrame();
  }

  function openProjectDb() {
    if (typeof indexedDB === "undefined") return Promise.resolve(null);
    if (!projectDbPromise) {
      projectDbPromise = new Promise((resolve) => {
        try {
          const request = indexedDB.open("loomis-editor-projects", 1);
          request.onupgradeneeded = () => {
            try {
              if (!request.result.objectStoreNames.contains("projects")) {
                request.result.createObjectStore("projects");
              }
            } catch {}
          };
          request.onsuccess = () => {
            const db = request.result;
            db.onversionchange = () => { try { db.close(); } catch {} };
            resolve(db);
          };
          request.onerror = () => resolve(null);
          request.onblocked = () => resolve(null);
        } catch {
          resolve(null);
        }
      });
    }
    return projectDbPromise;
  }

  async function readStoredProjectSnapshot() {
    const db = await openProjectDb();
    if (!db) return null;
    return new Promise((resolve) => {
      try {
        const tx = db.transaction("projects", "readonly");
        const request = tx.objectStore("projects").get("latest");
        request.onsuccess = () => {
          const record = request.result;
          if (!record || !Array.isArray(record.files)) {
            resolve(null);
            return;
          }
          resolve(record);
        };
        request.onerror = () => resolve(null);
      } catch {
        resolve(null);
      }
    });
  }

  async function writeProjectSnapshotToIdb() {
    const db = await openProjectDb();
    if (!db) return false;
    const manifest = projectFileMap.get("loomis.project");
    if (!manifest) return false;
    const files = [];
    for (const [path, data] of projectFileMap) {
      if (!path || !data) continue;
      files.push({ path, bytes: toUint8Array(data) });
    }
    const name = projectManifestName(manifest) || projectDisplayName || "Untitled Project";
    const record = { name, updatedAt: Date.now(), files };
    return new Promise((resolve) => {
      try {
        const tx = db.transaction("projects", "readwrite");
        tx.objectStore("projects").put(record, "latest");
        tx.oncomplete = () => resolve(true);
        tx.onerror = () => resolve(false);
        tx.onabort = () => resolve(false);
      } catch {
        resolve(false);
      }
    });
  }

  function scheduleProjectSnapshotPersist(delay = 120) {
    if (!projectFileMap.has("loomis.project")) return;
    if (projectSnapshotPersistTimer !== null) clearTimeout(projectSnapshotPersistTimer);
    projectSnapshotPersistTimer = setTimeout(() => {
      projectSnapshotPersistTimer = null;
      void writeProjectSnapshotToIdb().then((ok) => {
        if (!ok) return;
        projectMenuState.storedProject = { name: projectDisplayName };
      }).catch(() => {});
    }, delay);
  }

  function storedRecordToFileMap(record) {
    const map = new Map();
    for (const entry of record.files || []) {
      if (!entry) continue;
      const path = typeof entry.path === "string" ? entry.path : "";
      if (!path) continue;
      map.set(path, toUint8Array(entry.bytes));
    }
    if (!map.has("loomis.project") && record.manifest) {
      map.set("loomis.project", toUint8Array(record.manifest));
    }
    return map;
  }

  async function fetchProjectMapFromBase(baseUrl) {
    const manifestResponse = await fetch(new URL("loomis.project", baseUrl), { cache: "no-store" });
    if (!manifestResponse.ok) throw new Error(`missing loomis.project (${manifestResponse.status})`);
    const manifestBytes = new Uint8Array(await manifestResponse.arrayBuffer());
    const project = parseProjectManifest(decoder.decode(manifestBytes));
    if (project.scenes.length === 0) throw new Error("loomis.project declares no scenes");
    const map = new Map();
    map.set("loomis.project", manifestBytes);
    const paths = new Set();
    for (const scene of project.scenes) paths.add(scene);
    for (const script of project.scripts || []) paths.add(script.path);
    for (const texture of project.textures || []) paths.add(texture.path);
    for (const sound of project.sounds || []) paths.add(sound.path);
    for (const model of project.models || []) paths.add(model.path);
    for (const prefab of project.prefabs || []) paths.add(prefab.path);
    for (const entry of project.dataSchemas || []) paths.add(entry.path);
    for (const entry of project.dataTables || []) paths.add(entry.path);
    for (const entry of project.scenarios || []) paths.add(entry.path);
    for (const entry of project.animations || []) paths.add(entry.path);
    for (const mesh of project.meshes || []) paths.add(mesh.path);
    for (const tile of [...(project.tilesets || []), ...(project.tilemaps || [])]) paths.add(tile.path);
    for (const level of project.levels || []) paths.add(level.path);
    const required = new Set(project.scenes);
    for (const relative of paths) {
      try {
        const response = await fetch(new URL(relative, baseUrl), { cache: "no-store" });
        if (!response.ok) {
          if (required.has(relative)) throw new Error(`project file request failed: ${relative} (${response.status})`);
          // Missing scripts/assets are tolerated as empty so the editor can report them.
          if (project.scripts.some((script) => script.path === relative)) {
            map.set(relative, new Uint8Array(0));
          }
          continue;
        }
        map.set(relative, new Uint8Array(await response.arrayBuffer()));
      } catch (error) {
        if (required.has(relative)) throw error;
        if (project.scripts.some((script) => script.path === relative)) map.set(relative, new Uint8Array(0));
      }
    }
    try {
      const packResponse = await fetch(new URL(".loomis/cooked.lmpack", baseUrl), { cache: "no-store" });
      if (packResponse.ok) {
        const packBytes = new Uint8Array(await packResponse.arrayBuffer());
        if (packBytes.length > 0) map.set(".loomis/cooked.lmpack", packBytes);
      }
    } catch {}
    return map;
  }

  async function parseZipProject(arrayBuffer) {
    const bytes = new Uint8Array(arrayBuffer);
    if (bytes.length < 22) throw new Error("ZIP archive is too small");
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    let eocd = -1;
    const scanStart = Math.max(0, bytes.length - 65557);
    for (let index = bytes.length - 22; index >= scanStart; index -= 1) {
      if (view.getUint32(index, true) === 0x06054b50) {
        eocd = index;
        break;
      }
    }
    if (eocd < 0) throw new Error("not a ZIP archive (missing end of central directory)");
    const entryCount = view.getUint16(eocd + 10, true);
    let centralOffset = view.getUint32(eocd + 16, true);
    if (centralOffset === 0xffffffff) throw new Error("ZIP64 archives are not supported");
    let map = new Map();
    for (let entryIndex = 0; entryIndex < entryCount; entryIndex += 1) {
      if (centralOffset + 46 > bytes.length || view.getUint32(centralOffset, true) !== 0x02014b50) {
        throw new Error("corrupt ZIP central directory");
      }
      const flags = view.getUint16(centralOffset + 8, true);
      const method = view.getUint16(centralOffset + 10, true);
      const expectedCrc = view.getUint32(centralOffset + 16, true);
      const compressedSize = view.getUint32(centralOffset + 20, true);
      const uncompressedSize = view.getUint32(centralOffset + 24, true);
      const nameLength = view.getUint16(centralOffset + 28, true);
      const extraLength = view.getUint16(centralOffset + 30, true);
      const commentLength = view.getUint16(centralOffset + 32, true);
      const localOffset = view.getUint32(centralOffset + 42, true);
      const nameStart = centralOffset + 46;
      if (nameStart + nameLength > bytes.length) throw new Error("corrupt ZIP entry name");
      let name = decoder.decode(bytes.subarray(nameStart, nameStart + nameLength)).replace(/\\/g, "/");
      centralOffset = nameStart + nameLength + extraLength + commentLength;
      if (flags & 1) throw new Error("encrypted ZIP entries are not supported");
      if (compressedSize === 0xffffffff || uncompressedSize === 0xffffffff || localOffset === 0xffffffff) {
        throw new Error("ZIP64 archives are not supported");
      }
      name = name.replace(/^\.\/+/, "").replace(/^\/+/, "");
      if (!name || name.endsWith("/")) continue;
      const segments = name.split("/");
      if (segments.some((segment) => !segment || segment === "." || segment === "..")) {
        throw new Error(`unsafe ZIP entry path: ${name}`);
      }
      if (localOffset + 30 > bytes.length || view.getUint32(localOffset, true) !== 0x04034b50) {
        throw new Error(`corrupt ZIP local header for ${name}`);
      }
      const localNameLength = view.getUint16(localOffset + 26, true);
      const localExtraLength = view.getUint16(localOffset + 28, true);
      const dataStart = localOffset + 30 + localNameLength + localExtraLength;
      if (dataStart + compressedSize > bytes.length) throw new Error(`truncated ZIP entry ${name}`);
      const compressed = bytes.subarray(dataStart, dataStart + compressedSize);
      let data;
      if (method === 0) {
        data = compressed.slice();
      } else if (method === 8) {
        if (typeof DecompressionStream !== "function") {
          throw new Error("Deflate ZIP entries require DecompressionStream support");
        }
        const stream = new Blob([compressed]).stream().pipeThrough(new DecompressionStream("deflate-raw"));
        data = new Uint8Array(await new Response(stream).arrayBuffer());
      } else {
        throw new Error(`unsupported ZIP compression method ${method}`);
      }
      if (data.length !== uncompressedSize) throw new Error(`ZIP size mismatch for ${name}`);
      if (crc32(data) !== expectedCrc) throw new Error(`ZIP checksum mismatch for ${name}`);
      map.set(name, data);
    }
    if (!map.has("loomis.project")) {
      let root = null;
      let singleRoot = true;
      for (const path of map.keys()) {
        const slash = path.indexOf("/");
        if (slash <= 0) {
          singleRoot = false;
          break;
        }
        const prefix = path.slice(0, slash);
        if (root === null) root = prefix;
        else if (root !== prefix) {
          singleRoot = false;
          break;
        }
      }
      if (singleRoot && root) {
        const stripped = new Map();
        for (const [path, data] of map) stripped.set(path.slice(root.length + 1), data);
        map = stripped;
      }
    }
    if (!map.has("loomis.project")) throw new Error("ZIP archive does not contain loomis.project");
    return map;
  }

  function chooseZipArchive() {
    return new Promise((resolve) => {
      const input = document.createElement("input");
      input.type = "file";
      input.accept = ".zip,application/zip";
      input.setAttribute("aria-hidden", "true");
      input.style.display = "none";
      let settled = false;
      const finish = (value) => {
        if (settled) return;
        settled = true;
        input.remove();
        resolve(value);
      };
      input.addEventListener("change", () => {
        const file = input.files && input.files[0];
        if (!file) {
          finish(null);
          return;
        }
        file.arrayBuffer().then(finish, () => finish(null));
      });
      input.addEventListener("cancel", () => finish(null));
      document.body.appendChild(input);
      input.click();
    });
  }

  async function handleProjectMenuRequest(kind, exampleIndex) {
    try {
      if (kind === 1) {
        setProjectMenuBusySafe(true);
        setProjectMenuStatusSafe("Loading saved project...");
        const record = await readStoredProjectSnapshot();
        if (!record) {
          setProjectMenuStatusSafe("No saved project found in browser storage");
          setProjectMenuBusySafe(false);
          return;
        }
        const map = storedRecordToFileMap(record);
        await importProjectFileMap(map);
        notifyHostStatus(`Continued ${projectDisplayName}`);
        setProjectMenuBusySafe(false);
      } else if (kind === 2) {
        setProjectMenuBusySafe(true);
        setProjectMenuStatusSafe("Creating new project...");
        const base = new URL("./template/", window.location.href);
        const map = await fetchProjectMapFromBase(base);
        await importProjectFileMap(map);
        notifyHostStatus("Started new project");
        setProjectMenuBusySafe(false);
      } else if (kind === 3) {
        if (!("showDirectoryPicker" in window)) {
          setProjectMenuStatusSafe("Folder picker unavailable; use Load Project from Zip");
          setProjectMenuBusySafe(false);
          return;
        }
        setProjectMenuBusySafe(true);
        setProjectMenuStatusSafe("Choose a project folder...");
        let handle = null;
        try {
          handle = await window.showDirectoryPicker({ mode: "readwrite" });
        } catch (error) {
          if (error && error.name === "AbortError") {
            setProjectMenuStatusSafe("Folder selection cancelled");
            setProjectMenuBusySafe(false);
            return;
          }
          throw error;
        }
        if (!handle) {
          setProjectMenuStatusSafe("Folder selection cancelled");
          setProjectMenuBusySafe(false);
          return;
        }
        const ok = await connectProjectDirectory(handle);
        if (!ok) setProjectMenuBusySafe(false);
      } else if (kind === 4) {
        setProjectMenuBusySafe(true);
        setProjectMenuStatusSafe("Choose a project ZIP file...");
        const buffer = await chooseZipArchive();
        if (!buffer) {
          setProjectMenuStatusSafe("ZIP selection cancelled");
          setProjectMenuBusySafe(false);
          return;
        }
        setProjectMenuStatusSafe("Reading ZIP archive...");
        const map = await parseZipProject(buffer);
        setProjectMenuStatusSafe("Loading project from ZIP...");
        await importProjectFileMap(map);
        notifyHostStatus(`Opened project ZIP (${map.size} files)`);
        setProjectMenuBusySafe(false);
      } else if (kind === 5) {
        const example = PROJECT_MENU_EXAMPLES[Number(exampleIndex) | 0];
        if (!example) throw new Error("unknown example project");
        setProjectMenuBusySafe(true);
        setProjectMenuStatusSafe(`Loading example: ${example.name}...`);
        const base = new URL(`./examples/${example.id}/`, window.location.href);
        const map = await fetchProjectMapFromBase(base);
        await importProjectFileMap(map);
        notifyHostStatus(`Loaded example: ${example.name}`);
        setProjectMenuBusySafe(false);
      }
    } catch (error) {
      console.error("[loomis] project menu action failed", error);
      setProjectMenuStatusSafe(`Open project failed: ${(error && error.message) || error}`);
      setProjectMenuBusySafe(false);
    }
  }

  function enqueueProjectMenuRequest(kind, exampleIndex) {
    projectMenuRequests.push({ kind: Number(kind) | 0, exampleIndex: Number(exampleIndex) >>> 0 });
    if (projectMenuDrainScheduled) return;
    projectMenuDrainScheduled = true;
    setTimeout(() => {
      projectMenuDrainScheduled = false;
      void (async () => {
        while (projectMenuRequests.length > 0) {
          const request = projectMenuRequests.shift();
          await handleProjectMenuRequest(request.kind, request.exampleIndex);
        }
      })();
    }, 0);
  }

  const imports = {
    loomis_log(pointer, length) {
      fatal(decoder.decode(bytes(pointer, length)));
    },

    loomis_gl_clear(r, g, b, a) {
      gl.clearColor(r, g, b, a);
      gl.clear(gl.COLOR_BUFFER_BIT);
    },

    loomis_gl_viewport(width, height) {
      gl.viewport(0, 0, width, height);
    },

    loomis_gl_set_viewport(x, y, width, height) {
      gl.viewport(x, y, width, height);
    },

    loomis_gl_set_scissor(x, y, width, height) {
      gl.scissor(x, y, width, height);
      gl.enable(gl.SCISSOR_TEST);
    },

    loomis_gl_clear_scissor() {
      gl.disable(gl.SCISSOR_TEST);
    },

    loomis_gl_create_shader(kind) {
      const shader = gl.createShader(kind === 0 ? gl.VERTEX_SHADER : gl.FRAGMENT_SHADER);
      if (!shader) throw new Error(`could not create shader for kind ${kind}`);
      return own(shaders, shader);
    },

    loomis_gl_shader_source(handle, pointer, length) {
      gl.shaderSource(get(shaders, handle, "shader"), decoder.decode(bytes(pointer, length)));
    },

    loomis_gl_compile_shader(handle) {
      gl.compileShader(get(shaders, handle, "shader"));
    },

    loomis_gl_shader_compiled(handle) {
      const shader = get(shaders, handle, "shader");
      const ok = gl.getShaderParameter(shader, gl.COMPILE_STATUS);
      if (!ok) console.error(shaderLog(shader));
      return ok ? 1 : 0;
    },

    loomis_gl_create_program() {
      const program = gl.createProgram();
      if (!program) throw new Error("could not create shader program");
      return own(programs, program);
    },

    loomis_gl_attach_shader(programHandle, shaderHandle) {
      gl.attachShader(
        get(programs, programHandle, "program"),
        get(shaders, shaderHandle, "shader"),
      );
    },

    loomis_gl_link_program(handle) {
      gl.linkProgram(get(programs, handle, "program"));
    },

    loomis_gl_program_linked(handle) {
      const program = get(programs, handle, "program");
      const ok = gl.getProgramParameter(program, gl.LINK_STATUS);
      if (!ok) console.error(programLog(program));
      return ok ? 1 : 0;
    },

    loomis_gl_use_program(handle) {
      gl.useProgram(get(programs, handle, "program"));
    },

    loomis_gl_get_integer(capability) {
      let parameter = null;
      switch (capability) {
        case 1: parameter = gl.MAX_TEXTURE_SIZE; break;
        case 2: parameter = gl.MAX_VERTEX_UNIFORM_VECTORS; break;
        case 3: parameter = gl.MAX_FRAGMENT_UNIFORM_VECTORS; break;
        case 4: parameter = gl.MAX_TEXTURE_IMAGE_UNITS; break;
        default: return 0;
      }
      try {
        const value = gl.getParameter(parameter);
        return typeof value === "number" ? (value | 0) : 0;
      } catch {
        return 0;
      }
    },

    loomis_gl_get_string(kind, pointer, capacity) {
      let parameter = null;
      switch (kind) {
        case 0: parameter = gl.VENDOR; break;
        case 1: parameter = gl.RENDERER; break;
        case 2: parameter = gl.VERSION; break;
        case 3: parameter = gl.SHADING_LANGUAGE_VERSION; break;
        default: return -1;
      }
      try {
        const text = encoder.encode(String(gl.getParameter(parameter) ?? ""));
        if (!pointer) return -1;
        if (capacity <= 0) return text.length;
        const length = Math.min(text.length, (capacity | 0) - 1);
        if (length > 0) new Uint8Array(memory.buffer, pointer, length).set(text.subarray(0, length));
        new Uint8Array(memory.buffer, pointer + length, 1)[0] = 0;
        return length;
      } catch {
        return -1;
      }
    },

    loomis_gl_get_uniform(programHandle, pointer, length) {
      const program = get(programs, programHandle, "program");
      const location = gl.getUniformLocation(program, decoder.decode(bytes(pointer, length)));
      return location === null ? -1 : own(uniformLocations, location);
    },

    loomis_gl_uniform_1i(locationHandle, value) {
      gl.uniform1i(get(uniformLocations, locationHandle, "uniform"), value);
    },

    loomis_gl_uniform_2f(locationHandle, x, y) {
      gl.uniform2f(get(uniformLocations, locationHandle, "uniform"), x, y);
    },

    loomis_gl_uniform_mat4(locationHandle, pointer) {
      const matrix = new Float32Array(memory.buffer, pointer, 16);
      gl.uniformMatrix4fv(get(uniformLocations, locationHandle, "uniform"), false, matrix);
    },

    loomis_gl_uniform_1f(locationHandle, value) {
      gl.uniform1f(get(uniformLocations, locationHandle, "uniform"), value);
    },

    loomis_gl_uniform_3f(locationHandle, x, y, z) {
      gl.uniform3f(get(uniformLocations, locationHandle, "uniform"), x, y, z);
    },

    loomis_gl_uniform_4f(locationHandle, x, y, z, w) {
      gl.uniform4f(get(uniformLocations, locationHandle, "uniform"), x, y, z, w);
    },

    loomis_gl_create_vertex_array() {
      const vertexArray = gl.createVertexArray();
      if (!vertexArray) throw new Error("could not create vertex array");
      return own(vertexArrays, vertexArray);
    },

    loomis_gl_delete_vertex_array(handle) {
      if (!vertexArrays.has(handle)) return;
      gl.deleteVertexArray(vertexArrays.get(handle));
      vertexArrays.delete(handle);
    },

    loomis_gl_bind_vertex_array(handle) {
      gl.bindVertexArray(get(vertexArrays, handle, "vertex array"));
    },

    loomis_gl_create_buffer() {
      const buffer = gl.createBuffer();
      if (!buffer) throw new Error("could not create buffer");
      return own(buffers, buffer);
    },

    loomis_gl_delete_buffer(handle) {
      if (!buffers.has(handle)) return;
      gl.deleteBuffer(buffers.get(handle));
      buffers.delete(handle);
    },

    loomis_gl_bind_array_buffer(handle) {
      gl.bindBuffer(gl.ARRAY_BUFFER, get(buffers, handle, "buffer"));
    },

    loomis_gl_upload_array_buffer(pointer, length) {
      gl.bufferData(gl.ARRAY_BUFFER, bytes(pointer, length), gl.DYNAMIC_DRAW);
    },

    loomis_gl_bind_element_array_buffer(handle) {
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, get(buffers, handle, "buffer"));
    },

    loomis_gl_upload_element_buffer(pointer, length) {
      gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, bytes(pointer, length), gl.STATIC_DRAW);
    },

    loomis_gl_enable_attribute(index) {
      gl.enableVertexAttribArray(index);
    },

    loomis_gl_set_attribute(index, componentCount, strideBytes, offsetBytes) {
      gl.vertexAttribPointer(index, componentCount, gl.FLOAT, false, strideBytes, offsetBytes);
    },

    loomis_gl_create_texture() {
      const texture = gl.createTexture();
      if (!texture) throw new Error("could not create texture");
      return own(textures, texture);
    },

    loomis_gl_delete_texture(handle) {
      const texture = get(textures, handle, "texture");
      gl.deleteTexture(texture);
      textures.delete(handle);
    },

    loomis_gl_bind_texture_2d(handle) {
      gl.bindTexture(gl.TEXTURE_2D, get(textures, handle, "texture"));
    },

    loomis_gl_upload_rgba_texture(width, height, pointer) {
      gl.texImage2D(
        gl.TEXTURE_2D,
        0,
        gl.RGBA,
        width,
        height,
        0,
        gl.RGBA,
        gl.UNSIGNED_BYTE,
        bytes(pointer, width * height * 4),
      );
    },

    loomis_gl_allocate_rgba_texture(width, height) {
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, width, height, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    },

    loomis_gl_texture_nearest_clamp() {
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    },

    loomis_gl_texture_linear_mipmap_clamp() {
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    },

    loomis_gl_generate_mipmap() {
      gl.generateMipmap(gl.TEXTURE_2D);
    },

    loomis_gl_create_framebuffer() {
      const framebuffer = gl.createFramebuffer();
      if (!framebuffer) throw new Error("could not create framebuffer");
      return own(framebuffers, framebuffer);
    },

    loomis_gl_delete_framebuffer(handle) {
      const framebuffer = get(framebuffers, handle, "framebuffer");
      gl.deleteFramebuffer(framebuffer);
      framebuffers.delete(handle);
    },

    loomis_gl_bind_framebuffer(handle) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, handle === 0 ? null : get(framebuffers, handle, "framebuffer"));
    },

    loomis_gl_attach_color_texture(textureHandle) {
      const texture = get(textures, textureHandle, "texture");
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
      return gl.checkFramebufferStatus(gl.FRAMEBUFFER) === gl.FRAMEBUFFER_COMPLETE ? 1 : 0;
    },

    loomis_gl_active_texture_zero() {
      gl.activeTexture(gl.TEXTURE0);
    },

    loomis_gl_enable_blend() {
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
    },

    loomis_gl_enable_blend_premultiplied_source() {
      gl.enable(gl.BLEND);
      gl.blendFuncSeparate(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA, gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    },

    loomis_gl_enable_blend_premultiplied() {
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    },

    loomis_gl_depth_mask(write) {
      gl.depthMask(write !== 0);
    },

    loomis_gl_disable_blend() {
      gl.disable(gl.BLEND);
    },

    loomis_gl_enable_cull() {
      gl.enable(gl.CULL_FACE);
    },

    loomis_gl_disable_cull() {
      gl.disable(gl.CULL_FACE);
    },

    loomis_gl_enable_depth() {
      gl.enable(gl.DEPTH_TEST);
      gl.depthFunc(gl.LEQUAL);
    },

    loomis_gl_disable_depth() {
      gl.disable(gl.DEPTH_TEST);
    },

    loomis_gl_clear_depth() {
      gl.clearDepth(1.0);
      gl.clear(gl.DEPTH_BUFFER_BIT);
    },

    loomis_gl_draw_triangles(first, count) {
      gl.drawArrays(gl.TRIANGLES, first, count);
    },

    loomis_gl_draw_elements_triangles(count) {
      gl.drawElements(gl.TRIANGLES, count, gl.UNSIGNED_INT, 0);
    },

    // Engine clipboard bridge: the Zig shell/HUD input state calls these imports so the
    // browser clipboard cache and Clipboard API stay in sync without a DOM UI.
    loomis_host_clipboard_set(pointer, length) {
      const text = length > 0 ? decoder.decode(bytes(pointer, length)) : "";
      if (typeof globalThis.__loomisClipboardSet === "function") {
        globalThis.__loomisClipboardSet(text);
      } else {
        clipboardCache = text;
      }
    },

    loomis_host_clipboard_get(pointer, capacity) {
      if (!pointer || capacity <= 0 || !memory) return 0;
      const encoded = encoder.encode(clipboardCache);
      const count = Math.min(encoded.length, capacity);
      if (count > 0) new Uint8Array(memory.buffer, pointer, count).set(encoded.subarray(0, count));
      return count;
    },

    // Editor-only Luau analysis bridge. JSON results are copied into Zig wasm memory; the
    // returned pointer is freed through loomis_analysis_free (tracked in JS by size).
    loomis_analysis_create(definitionsPointer, definitionsLength) {
      if (!analysis || !memory || definitionsLength < 0) return 0;
      const definitions = new Uint8Array(memory.buffer, definitionsPointer, definitionsLength).slice();
      const ptr = analysis._malloc(Math.max(definitions.length, 1));
      if (!ptr) return 0;
      if (definitions.length > 0) analysis.HEAPU8.set(definitions, ptr);
      const id = analysis._loomis_analysis_create(ptr, definitionsLength);
      analysis._free(ptr);
      return id || 0;
    },

    loomis_analysis_destroy(session) {
      if (analysis && session) analysis._loomis_analysis_destroy(session);
    },

    loomis_analysis_reset(session) {
      if (!analysis || !session) return 1;
      return analysis._loomis_analysis_reset(session);
    },

    loomis_analysis_set_source(session, namePointer, nameLength, sourcePointer, sourceLength) {
      if (!analysis || !memory || !session || nameLength <= 0 || sourceLength < 0) return 1;
      const name = nameLength > 0 ? new Uint8Array(memory.buffer, namePointer, nameLength).slice() : new Uint8Array(0);
      const source = sourceLength > 0 ? new Uint8Array(memory.buffer, sourcePointer, sourceLength).slice() : new Uint8Array(0);
      const nameInAnalysis = analysis._malloc(name.length);
      const sourceInAnalysis = analysis._malloc(Math.max(source.length, 1));
      if (!nameInAnalysis || !sourceInAnalysis) {
        if (nameInAnalysis) analysis._free(nameInAnalysis);
        if (sourceInAnalysis) analysis._free(sourceInAnalysis);
        return 1;
      }
      analysis.HEAPU8.set(name, nameInAnalysis);
      if (source.length > 0) analysis.HEAPU8.set(source, sourceInAnalysis);
      const status = analysis._loomis_analysis_set_source(
        session,
        nameInAnalysis,
        name.length,
        sourceInAnalysis,
        source.length,
      );
      analysis._free(nameInAnalysis);
      analysis._free(sourceInAnalysis);
      return status;
    },

    loomis_analysis_remove_source(session, namePointer, nameLength) {
      if (!analysis || !memory || !session || nameLength <= 0) return 1;
      const name = new Uint8Array(memory.buffer, namePointer, nameLength).slice();
      const nameInAnalysis = analysis._malloc(name.length);
      if (!nameInAnalysis) return 1;
      analysis.HEAPU8.set(name, nameInAnalysis);
      const status = analysis._loomis_analysis_remove_source(session, nameInAnalysis, name.length);
      analysis._free(nameInAnalysis);
      return status;
    },

    loomis_analysis_set_specifier(session, specifierPointer, specifierLength, modulePointer, moduleLength) {
      if (!analysis || !memory || !session || specifierLength <= 0 || moduleLength <= 0) return 1;
      const specifier = new Uint8Array(memory.buffer, specifierPointer, specifierLength).slice();
      const module = new Uint8Array(memory.buffer, modulePointer, moduleLength).slice();
      const specifierInAnalysis = analysis._malloc(specifier.length);
      const moduleInAnalysis = analysis._malloc(module.length);
      if (!specifierInAnalysis || !moduleInAnalysis) {
        if (specifierInAnalysis) analysis._free(specifierInAnalysis);
        if (moduleInAnalysis) analysis._free(moduleInAnalysis);
        return 1;
      }
      analysis.HEAPU8.set(specifier, specifierInAnalysis);
      analysis.HEAPU8.set(module, moduleInAnalysis);
      const status = analysis._loomis_analysis_set_specifier(
        session,
        specifierInAnalysis,
        specifier.length,
        moduleInAnalysis,
        module.length,
      );
      analysis._free(specifierInAnalysis);
      analysis._free(moduleInAnalysis);
      return status;
    },

    loomis_analysis_check(session, modulePointer, moduleLength) {
      if (!analysis || !memory || !session || moduleLength <= 0) return 0;
      const module = new Uint8Array(memory.buffer, modulePointer, moduleLength).slice();
      const moduleInAnalysis = analysis._malloc(module.length);
      if (!moduleInAnalysis) return 0;
      analysis.HEAPU8.set(module, moduleInAnalysis);
      const resultPointer = analysis._loomis_analysis_check(session, moduleInAnalysis, module.length);
      analysis._free(moduleInAnalysis);
      let text = "{\"diagnostics\":[]}";
      if (resultPointer) {
        let end = resultPointer;
        while (analysis.HEAPU8[end] !== 0) end += 1;
        text = decoder.decode(analysis.HEAPU8.slice(resultPointer, end));
        analysis._loomis_analysis_free(resultPointer);
      }
      const encoded = encoder.encode(text);
      const size = encoded.length + 1;
      const enginePointer = wasm.loomis_alloc(size);
      if (!enginePointer) return 0;
      new Uint8Array(memory.buffer, enginePointer, size).set(encoded);
      new Uint8Array(memory.buffer, enginePointer + encoded.length, 1)[0] = 0;
      analysisResultAllocations.set(enginePointer, size);
      return enginePointer;
    },

    loomis_analysis_complete(session, modulePointer, moduleLength, line, column) {
      if (!analysis || !memory || !session || moduleLength <= 0) return 0;
      const module = new Uint8Array(memory.buffer, modulePointer, moduleLength).slice();
      const moduleInAnalysis = analysis._malloc(module.length);
      if (!moduleInAnalysis) return 0;
      analysis.HEAPU8.set(module, moduleInAnalysis);
      const resultPointer = analysis._loomis_analysis_complete(
        session,
        moduleInAnalysis,
        module.length,
        line,
        column,
      );
      analysis._free(moduleInAnalysis);
      let text = "{\"items\":[]}";
      if (resultPointer) {
        let end = resultPointer;
        while (analysis.HEAPU8[end] !== 0) end += 1;
        text = decoder.decode(analysis.HEAPU8.slice(resultPointer, end));
        analysis._loomis_analysis_free(resultPointer);
      }
      const encoded = encoder.encode(text);
      const size = encoded.length + 1;
      const enginePointer = wasm.loomis_alloc(size);
      if (!enginePointer) return 0;
      new Uint8Array(memory.buffer, enginePointer, size).set(encoded);
      new Uint8Array(memory.buffer, enginePointer + encoded.length, 1)[0] = 0;
      analysisResultAllocations.set(enginePointer, size);
      return enginePointer;
    },

    loomis_analysis_free(pointer) {
      if (!pointer || !wasm) return;
      const size = analysisResultAllocations.get(pointer);
      if (size) {
        wasm.loomis_free(pointer, size);
        analysisResultAllocations.delete(pointer);
      }
    },

    // Typed proxy to the Emscripten-build Luau VM module. Engine callbacks call back into
    // exported Zig functions directly with numbers; no JSON is involved.
    loomis_luau_context_create(_hostPointer, namePointer, nameLength, sourcePointer, sourceLength, _errorPointer, _errorCapacity) {
      if (!luau) return 0;
      const name = nameLength > 0 ? new Uint8Array(memory.buffer, namePointer, nameLength) : new Uint8Array(0);
      const source = new Uint8Array(memory.buffer, sourcePointer, sourceLength);
      const nameInLuau = luau._malloc(nameLength + 1);
      const sourceInLuau = luau._malloc(sourceLength);
      const errorInLuau = luau._malloc(512);
      if (!nameInLuau || !sourceInLuau || !errorInLuau) {
        if (nameInLuau) luau._free(nameInLuau);
        if (sourceInLuau) luau._free(sourceInLuau);
        if (errorInLuau) luau._free(errorInLuau);
        return 0;
      }
      if (nameLength > 0) luau.HEAPU8.set(name, nameInLuau);
      luau.HEAPU8[nameInLuau + nameLength] = 0;
      luau.HEAPU8.set(source, sourceInLuau);
      let context = 0;
      try {
        context = luau._loomis_luau_context_create(
          luauHostPointer,
          nameInLuau,
          nameLength,
          sourceInLuau,
          sourceLength,
          errorInLuau,
          512,
        );
      } catch (error) {
        console.warn("[loomis luau] create threw", error, error && error.stack);
      }
      luau._free(nameInLuau);
      luau._free(sourceInLuau);
      if (!context) {
        let end = errorInLuau;
        while (luau.HEAPU8[end] !== 0) end += 1;
        console.warn("[loomis luau] " + decoder.decode(luau.HEAPU8.slice(errorInLuau, end)));
      }
      luau._free(errorInLuau);
      return context || 0;
    },

    loomis_luau_context_update(context, entity, dt) {
      return luau ? luau._loomis_luau_context_update(context, entity, dt) : 0;
    },

    loomis_luau_context_start(context, entity) {
      return luau ? luau._loomis_luau_context_start(context, entity) : 0;
    },

    loomis_luau_context_destroy_entity(context, entity) {
      return luau ? luau._loomis_luau_context_destroy_entity(context, entity) : 0;
    },

    loomis_luau_context_frame(context, dt) {
      return luau ? luau._loomis_luau_context_frame(context, dt) : 0;
    },

    loomis_luau_context_advance(context, dt) {
      return luau ? luau._loomis_luau_context_advance(context, dt) : 0;
    },

    loomis_luau_context_dispatch_event(context, namePointer, nameLength, kind, number, boolean, textPointer, textLength) {
      if (!luau) return 0;
      const nameBytes = nameLength > 0 ? new Uint8Array(memory.buffer, namePointer, nameLength) : new Uint8Array(0);
      const textBytes = textLength > 0 ? new Uint8Array(memory.buffer, textPointer, textLength) : new Uint8Array(0);
      const nameInLuau = luau._malloc(nameLength + 1);
      const textInLuau = luau._malloc(textLength + 1);
      if (!nameInLuau || !textInLuau) {
        if (nameInLuau) luau._free(nameInLuau);
        if (textInLuau) luau._free(textInLuau);
        return 0;
      }
      if (nameLength > 0) luau.HEAPU8.set(nameBytes, nameInLuau);
      luau.HEAPU8[nameInLuau + nameLength] = 0;
      if (textLength > 0) luau.HEAPU8.set(textBytes, textInLuau);
      luau.HEAPU8[textInLuau + textLength] = 0;
      const result = luau._loomis_luau_context_dispatch_event(
        context,
        nameInLuau,
        nameLength,
        kind,
        number,
        boolean,
        textInLuau,
        textLength,
      );
      luau._free(nameInLuau);
      luau._free(textInLuau);
      return result;
    },

    loomis_luau_context_set_budget(context, checkBudget, timeBudget) {
      if (luau && context) luau._loomis_luau_context_set_budget(context, checkBudget, timeBudget);
    },

    loomis_luau_context_set_memory_budget(context, budgetBytes) {
      if (luau && context) luau._loomis_luau_context_set_memory_budget(context, budgetBytes);
    },

    loomis_luau_context_reload(context, namePointer, nameLength, sourcePointer, sourceLength, entity, errorPointer, errorCapacity) {
      if (!luau || !context) return -1;
      const name = nameLength > 0 ? new Uint8Array(memory.buffer, namePointer, nameLength) : new Uint8Array(0);
      const source = new Uint8Array(memory.buffer, sourcePointer, sourceLength);
      const capacity = Math.max(errorCapacity, 512);
      const nameInLuau = luau._malloc(nameLength + 1);
      const sourceInLuau = luau._malloc(Math.max(sourceLength, 1));
      const errorInLuau = luau._malloc(capacity);
      if (!nameInLuau || !sourceInLuau || !errorInLuau) {
        if (nameInLuau) luau._free(nameInLuau);
        if (sourceInLuau) luau._free(sourceInLuau);
        if (errorInLuau) luau._free(errorInLuau);
        return -1;
      }
      if (nameLength > 0) luau.HEAPU8.set(name, nameInLuau);
      luau.HEAPU8[nameInLuau + nameLength] = 0;
      luau.HEAPU8.set(source, sourceInLuau);
      luau.HEAPU8[errorInLuau] = 0;
      let status = -1;
      try {
        status = luau._loomis_luau_context_reload(
          context,
          nameInLuau,
          nameLength,
          sourceInLuau,
          sourceLength,
          entity,
          errorInLuau,
          capacity,
        );
      } catch (error) {
        console.warn("[loomis luau] reload threw", error, error && error.stack);
      }
      if (status < 0 && errorPointer && errorCapacity > 0) {
        const bytes = new Uint8Array(capacity);
        let end = 0;
        while (end < capacity && luau.HEAPU8[errorInLuau + end] !== 0) end += 1;
        bytes.set(luau.HEAPU8.subarray(errorInLuau, errorInLuau + end));
        const max = Math.min(end, errorCapacity - 1);
        new Uint8Array(memory.buffer, errorPointer, max).set(bytes.subarray(0, max));
        new Uint8Array(memory.buffer, errorPointer + max, 1)[0] = 0;
      }
      luau._free(nameInLuau);
      luau._free(sourceInLuau);
      luau._free(errorInLuau);
      return status;
    },

    loomis_luau_context_validate_source(namePointer, nameLength, sourcePointer, sourceLength, errorPointer, errorCapacity) {
      if (!luau) return 0;
      const name = nameLength > 0 ? new Uint8Array(memory.buffer, namePointer, nameLength) : new Uint8Array(0);
      const source = new Uint8Array(memory.buffer, sourcePointer, sourceLength);
      const capacity = Math.max(errorCapacity, 256);
      const nameInLuau = luau._malloc(nameLength + 1);
      const sourceInLuau = luau._malloc(Math.max(sourceLength, 1));
      const errorInLuau = luau._malloc(capacity);
      if (!nameInLuau || !sourceInLuau || !errorInLuau) {
        if (nameInLuau) luau._free(nameInLuau);
        if (sourceInLuau) luau._free(sourceInLuau);
        if (errorInLuau) luau._free(errorInLuau);
        return 0;
      }
      if (nameLength > 0) luau.HEAPU8.set(name, nameInLuau);
      luau.HEAPU8[nameInLuau + nameLength] = 0;
      luau.HEAPU8.set(source, sourceInLuau);
      luau.HEAPU8[errorInLuau] = 0;
      const ok = luau._loomis_luau_context_validate_source(
        nameInLuau,
        nameLength,
        sourceInLuau,
        sourceLength,
        errorInLuau,
        capacity,
      );
      if (!ok) {
        let end = errorInLuau;
        while (end < errorInLuau + capacity && luau.HEAPU8[end] !== 0) end += 1;
        const message = decoder.decode(luau.HEAPU8.slice(errorInLuau, end));
        console.warn("[loomis luau] Luau reload failed: " + message);
        if (errorPointer && errorCapacity > 0) {
          const encoded = encoder.encode(message);
          const count = Math.min(encoded.length, errorCapacity - 1);
          new Uint8Array(memory.buffer, errorPointer, count).set(encoded.subarray(0, count));
          new Uint8Array(memory.buffer, errorPointer + count, 1)[0] = 0;
        }
      }
      luau._free(nameInLuau);
      luau._free(sourceInLuau);
      luau._free(errorInLuau);
      return ok;
    },

    loomis_luau_context_get_behavior_declaration(context, outPointer) {
      return engineBehaviorDeclaration(context, outPointer);
    },

    loomis_luau_context_invoke_behavior(context, entity, hook, dt, valuesPointer, valueCount, errorPointer, errorCapacity) {
      return invokeLuauBehavior(context, entity, hook, dt, valuesPointer, valueCount, errorPointer, errorCapacity);
    },

    loomis_luau_context_destroy(context) {
      releaseLuauBehaviorScratch(context);
      if (luau && context) luau._loomis_luau_context_destroy(context);
    },

    // Browser project persistence hooks (native hosts use disk directly).
    loomis_host_pick_folder() {
      if (!("showDirectoryPicker" in window)) return 0;
      void pickProjectFolder();
      return 1;
    },

    loomis_host_project_menu_request(kind, exampleIndex) {
      enqueueProjectMenuRequest(kind, exampleIndex);
    },

    loomis_host_persistence_mode() {
      return projectDirectoryHandle ? 1 : 2;
    },

    loomis_host_pick_files() {
      if (!ready) return 0;
      return pickProjectFiles();
    },

    loomis_host_download_project() {
      if (!ready) return 0;
      return downloadProjectArchive();
    },

    loomis_host_write_file(pathPointer, pathLength, dataPointer, dataLength) {
      if (!wasm) return 0;
      const relative = decoder.decode(bytes(pathPointer, pathLength));
      const copy = new Uint8Array(memory.buffer, dataPointer, dataLength).slice();
      const isRecovery = relative.startsWith(".loomis/recovery/");
      if (!isRecovery) {
        projectFileMap.set(relative, copy);
        scheduleProjectSnapshotPersist();
      }
      if (projectDirectoryHandle) {
        const handle = projectDirectoryHandle;
        void writeDirectoryFile(handle, relative, copy).then(() => {
          if (!isRecovery) {
            projectSnapshots.set(relative, copy);
            notifyWriteResult(relative, true);
          }
        }).catch((error) => {
          console.error("[loomis] folder write failed", relative, error);
          if (!isRecovery) notifyWriteResult(relative, false);
        });
        return 1;
      }
      if (!isRecovery) projectSnapshots.set(relative, copy);
      void persistFallbackWrite(relative, copy).then((ok) => {
        if (!isRecovery) notifyWriteResult(relative, ok);
      }).catch((error) => {
        console.error("[loomis] browser storage write failed", relative, error);
        if (!isRecovery) notifyWriteResult(relative, false);
      });
      return 2;
    },

    loomis_host_delete_file(pathPointer, pathLength) {
      if (!wasm) return 0;
      const relative = decoder.decode(bytes(pathPointer, pathLength));
      projectFileMap.delete(relative);
      projectSnapshots.delete(relative);
      if (!relative.startsWith(".loomis/recovery/")) scheduleProjectSnapshotPersist();
      if (projectDirectoryHandle) {
        const handle = projectDirectoryHandle;
        void removeDirectoryFile(handle, relative).then(() => {
          notifyWriteResult(relative, true);
        }).catch((error) => {
          console.error("[loomis] folder delete failed", relative, error);
          notifyWriteResult(relative, false);
        });
        return 1;
      }
      void persistFallbackDelete(relative).then(() => {
        notifyWriteResult(relative, true);
      }).catch((error) => {
        console.error("[loomis] browser storage delete failed", relative, error);
        notifyWriteResult(relative, false);
      });
      return 2;
    },

    loomis_host_storage_write(keyPointer, keyLength, dataPointer, dataLength) {
      if (!wasm) return 0;
      try {
        const key = "loomis.save." + decoder.decode(bytes(keyPointer, keyLength));
        const value = decoder.decode(bytes(dataPointer, dataLength));
        window.localStorage.setItem(key, value);
        return 1;
      } catch (error) {
        console.error("[loomis] save storage write failed", error);
        return 0;
      }
    },

    loomis_host_storage_read(keyPointer, keyLength, outPointer, capacity) {
      if (!wasm) return -1;
      try {
        const key = "loomis.save." + decoder.decode(bytes(keyPointer, keyLength));
        const value = window.localStorage.getItem(key);
        if (value === null) return -1;
        const encoded = encoder.encode(value);
        if (capacity <= 0 || !outPointer) return encoded.length;
        if (capacity < encoded.length) return -1;
        new Uint8Array(memory.buffer, outPointer, encoded.length).set(encoded);
        return encoded.length;
      } catch (error) {
        console.error("[loomis] save storage read failed", error);
        return -1;
      }
    },

    loomis_host_storage_clear(keyPointer, keyLength) {
      if (!wasm) return 0;
      try {
        const key = "loomis.save." + decoder.decode(bytes(keyPointer, keyLength));
        window.localStorage.removeItem(key);
        return 1;
      } catch {
        return 0;
      }
    },

    // Engine audio imports (kept minimal; the editor plays project audio through the
    // asset/channel host hooks below).
    loomis_audio_upload() { return 0; },
    loomis_audio_play() {},
    loomis_audio_play_channel() { return 0; },
    loomis_audio_stop() {},
    loomis_audio_set_volume() {},

    loomis_host_audio_play(assetPointer, assetLength, channelPointer, channelLength, volume, loop, fade) {
      if (!wasm) return 0;
      const asset = decoder.decode(bytes(assetPointer, assetLength));
      const channel = decoder.decode(bytes(channelPointer, channelLength));
      const path = projectSoundPaths.get(asset);
      if (!path) return 0;
      const token = nextNamedAudioToken++;
      namedAudioPendingChannels.set(channel, token);
      const start = (buffer) => {
        if (!buffer || namedAudioPendingChannels.get(channel) !== token) return;
        namedAudioPendingChannels.delete(channel);
        stopNamedAudioChannel(channel, 0);
        const ctx = ensureNamedAudioContext();
        if (!ctx) return;
        const source = ctx.createBufferSource();
        source.buffer = buffer;
        source.loop = loop !== 0;
        const gain = ctx.createGain();
        const vol = Math.max(0, volume);
        if (fade > 0) {
          gain.gain.setValueAtTime(0, ctx.currentTime);
          gain.gain.linearRampToValueAtTime(vol, ctx.currentTime + fade);
        } else {
          gain.gain.value = vol;
        }
        source.connect(gain).connect(ctx.destination);
        namedAudioChannels.set(channel, { source, gain, volume: vol });
        source.onended = () => {
          const entry = namedAudioChannels.get(channel);
          if (entry && entry.source === source) namedAudioChannels.delete(channel);
        };
        source.start();
      };
      if (namedAudioBuffers.has(asset)) {
        start(namedAudioBuffers.get(asset));
      } else {
        loadNamedAudioBuffer(asset, path).then(start);
      }
      return 1;
    },

    loomis_host_audio_stop(channelPointer, channelLength, fade) {
      if (!wasm) return 0;
      const channel = decoder.decode(bytes(channelPointer, channelLength));
      namedAudioPendingChannels.delete(channel);
      return stopNamedAudioChannel(channel, fade) ? 1 : 0;
    },

    loomis_host_audio_volume(channelPointer, channelLength, volume, fade) {
      if (!wasm) return 0;
      const channel = decoder.decode(bytes(channelPointer, channelLength));
      const entry = namedAudioChannels.get(channel);
      if (!entry) return 0;
      const ctx = ensureNamedAudioContext();
      if (!ctx) return 0;
      const vol = Math.max(0, volume);
      entry.volume = vol;
      const now = ctx.currentTime;
      entry.gain.gain.cancelScheduledValues(now);
      if (fade > 0) {
        entry.gain.gain.setValueAtTime(entry.gain.gain.value, now);
        entry.gain.gain.linearRampToValueAtTime(vol, now + fade);
      } else {
        entry.gain.gain.setValueAtTime(vol, now);
      }
      return 1;
    },

    // Editor full screen toggle: request the browser fullscreen in landscape
    // (exits when already fullscreen), matching the standalone game hosts.
    loomis_host_request_fullscreen_landscape() {
      requestFullscreenLandscape();
    },

  };

  function cssSize() {
    return {
      width: Math.max(1, Math.round(canvas.clientWidth || 1280)),
      height: Math.max(1, Math.round(canvas.clientHeight || 800)),
    };
  }

  function hasCoarsePointer() {
    return Boolean(window.matchMedia && window.matchMedia("(pointer: coarse)").matches);
  }

  function currentDpr() {
    const value = Number(window.devicePixelRatio) || 1;
    return Math.min(Math.max(value, 0.5), hasCoarsePointer() ? 2 : 4);
  }

  function backingSize() {
    const css = cssSize();
    const dpr = currentDpr();
    return {
      width: Math.max(1, Math.round(css.width * dpr)),
      height: Math.max(1, Math.round(css.height * dpr)),
      dpr,
    };
  }

  function requestFrame() {
    if (!ready || scheduled) return;
    scheduled = true;
    requestAnimationFrame(frame);
  }

  function syncEditorSafeArea(scheduleFrame = true) {
    if (!ready || !wasm || typeof wasm.loomis_editor_set_safe_area !== "function") return;
    let bottom = 0;
    const textInputActive =
      typeof wasm.loomis_editor_debug_text_input_active === "function" &&
      wasm.loomis_editor_debug_text_input_active() !== 0;
    const viewport = window.visualViewport;
    if (textInputActive && viewport && typeof viewport.height === "number") {
      const cssHeight = canvas.clientHeight || window.innerHeight || 0;
      const visibleBottom = (viewport.offsetTop || 0) + viewport.height;
      const occludedCss = Math.max(0, cssHeight - visibleBottom);
      if (occludedCss > 0 && cssHeight > 0) {
        const scale = canvas.height / Math.max(canvas.clientHeight || cssHeight, 1);
        bottom = Math.round(Math.min(occludedCss, cssHeight) * scale);
      }
    }
    const key = `${bottom}`;
    if (key === lastEditorSafeAreaKey) return;
    lastEditorSafeAreaKey = key;
    wasm.loomis_editor_set_safe_area(0, 0, 0, bottom);
    if (scheduleFrame) requestFrame();
  }

  function bytesToBase64(bytes) {
    let binary = "";
    const chunk = 0x8000;
    for (let offset = 0; offset < bytes.length; offset += chunk) {
      binary += String.fromCharCode.apply(null, bytes.subarray(offset, Math.min(offset + chunk, bytes.length)));
    }
    return btoa(binary);
  }

  function captureWithOptions(options, resolve, reject) {
    let source = canvas;
    let cropX = 0;
    let cropY = 0;
    let cropWidth = 0;
    let cropHeight = 0;
    if (options && options.viewport_only) {
      const rect = window.__loomisEditor && typeof window.__loomisEditor.rect === "function"
        ? window.__loomisEditor.rect("viewport")
        : null;
      if (rect && rect.width > 0 && rect.height > 0) {
        // UI debug rects are already in canvas backing pixels (the wasm editor is resized to
        // canvas.width/canvas.height), so do not apply device-pixel-ratio scaling again.
        cropX = Math.max(0, Math.round(rect.x));
        cropY = Math.max(0, Math.round(rect.y));
        cropWidth = Math.max(1, Math.min(canvas.width - cropX, Math.round(rect.width)));
        cropHeight = Math.max(1, Math.min(canvas.height - cropY, Math.round(rect.height)));
        const output = document.createElement("canvas");
        output.width = cropWidth;
        output.height = cropHeight;
        const context = output.getContext("2d");
        if (context) {
          context.drawImage(canvas, cropX, cropY, cropWidth, cropHeight, 0, 0, cropWidth, cropHeight);
          source = output;
        }
      }
    }
    const width = source.width;
    const height = source.height;
    source.toBlob((blob) => {
      if (!blob) {
        reject(new Error("Canvas capture returned no image"));
        return;
      }
      blob.arrayBuffer().then((buffer) => {
        resolve({
          mime_type: "image/png",
          width,
          height,
          viewport_only: Boolean(options && options.viewport_only),
          data_base64: bytesToBase64(new Uint8Array(buffer)),
        });
      }).catch(reject);
    }, "image/png");
  }

  function flushPendingCaptures() {
    if (pendingCaptures.length === 0) return;
    const batch = pendingCaptures.splice(0);
    for (const capture of batch) captureWithOptions(capture.options, capture.resolve, capture.reject);
  }

  function frame(now) {
    scheduled = false;
    if (!ready) return;
    flushUiTouchScroll();
    const timingNow = typeof performance !== "undefined" && performance.now ? () => performance.now() : () => Date.now();
    const started = timingNow();
    if (!lastFrameTime) lastFrameTime = now;
    const deltaSeconds = Math.min(Math.max((now - lastFrameTime) / 1000, 0), 0.05);
    lastFrameTime = now;
    syncEditorSafeArea(false);
    const playing = wasm.loomis_editor_frame(deltaSeconds) !== 0;
    flushPendingCaptures();
    if (document.pointerLockElement === canvas && typeof wasm.loomis_editor_pointer_lock_active === "function" &&
        wasm.loomis_editor_pointer_lock_active() === 0) {
      document.exitPointerLock();
    }
    syncImeInput();
    frames += 1;
    const elapsed = timingNow() - started;
    frameTimeSamples.push(elapsed);
    if (frameTimeSamples.length > 4096) frameTimeSamples.shift();
    frameTimeTotalMs += elapsed;
    frameTimeCount += 1;
    if (profileMode && profileElement && (lastProfileUpdate === 0 || now - lastProfileUpdate >= 250)) {
      lastProfileUpdate = now;
      const stats = frameStats();
      const fps = stats.avgMs > 0 ? 1000 / stats.avgMs : 0;
      const memoryMiB = memory ? (memory.buffer.byteLength / (1024 * 1024)).toFixed(1) : "?";
      const profilerText = readEngineString(
        wasm.loomis_editor_debug_profiler_pointer(),
        wasm.loomis_editor_debug_profiler_length(),
      );
      profileElement.textContent = [
        `boot ${hostReadyMs.toFixed(0)}ms | fps ${fps.toFixed(0)} | frame avg ${stats.avgMs.toFixed(2)} p95 ${stats.p95Ms.toFixed(2)} max ${stats.maxMs.toFixed(2)} ms | wasm ${memoryMiB} MiB`,
        profilerText,
      ].join("\n");
    }
    if (playing || wasm.loomis_editor_needs_redraw() !== 0) requestFrame();
  }

  function frameStats() {
    if (frameTimeSamples.length === 0) {
      return { avgMs: 0, p95Ms: 0, maxMs: 0, samples: 0 };
    }
    const sorted = frameTimeSamples.slice().sort((a, b) => a - b);
    const average = sorted.reduce((total, value) => total + value, 0) / sorted.length;
    const p95Index = Math.min(sorted.length - 1, Math.floor(sorted.length * 0.95));
    return {
      avgMs: average,
      p95Ms: sorted[p95Index],
      maxMs: sorted[sorted.length - 1],
      samples: sorted.length,
    };
  }

  function resize() {
    if (!ready) return;
    const { width, height, dpr } = backingSize();
    if (canvas.width !== width) canvas.width = width;
    if (canvas.height !== height) canvas.height = height;
    wasm.loomis_editor_set_dp_ratio(dpr);
    wasm.loomis_editor_resize(width, height);
    const coarse = window.matchMedia && window.matchMedia("(pointer: coarse)").matches;
    wasm.loomis_editor_set_coarse_pointer(coarse ? 1 : 0);
    syncEditorSafeArea(false);
    requestFrame();
  }

  function watchDpr() {
    if (!window.matchMedia) return;
    if (dprMediaQuery) dprMediaQuery.removeEventListener("change", onDprChange);
    dprMediaQuery = window.matchMedia(`(resolution: ${window.devicePixelRatio || 1}dppx)`);
    dprMediaQuery.addEventListener("change", onDprChange, { once: true });
  }

  function onDprChange() {
    resize();
    watchDpr();
  }

  function canvasPoint(event) {
    const rect = canvas.getBoundingClientRect();
    return {
      x: ((event.clientX - rect.left) / Math.max(rect.width, 1)) * canvas.width,
      y: ((event.clientY - rect.top) / Math.max(rect.height, 1)) * canvas.height,
    };
  }

  function withEngineBytes(text, call) {
    if (!wasm) return;
    const encoded = encoder.encode(text);
    const size = Math.max(encoded.length, 1);
    const pointer = wasm.loomis_alloc(size);
    if (!pointer) return;
    try {
      if (encoded.length > 0) new Uint8Array(memory.buffer, pointer, encoded.length).set(encoded);
      call(pointer, encoded.length);
    } finally {
      wasm.loomis_free(pointer, size);
    }
  }

  function sendEngineText(text) {
    if (!ready || !wasm || !text) return;
    withEngineBytes(text, (pointer, length) => wasm.loomis_editor_text_input(pointer, length));
    requestFrame();
  }

  function sendEngineKey(key) {
    if (!ready || !wasm) return;
    wasm.loomis_editor_key_down(key, 0);
    wasm.loomis_editor_key_up(key, 0);
    requestFrame();
  }

  function sendEngineIme(text, kind) {
    if (!ready || !wasm) return;
    withEngineBytes(text, (pointer, length) => {
      if (kind === "update") wasm.loomis_editor_ime_update(pointer, length);
      else wasm.loomis_editor_ime_commit(pointer, length);
    });
    requestFrame();
  }

  function ensureImeInput() {
    if (imeInput) return imeInput;
    const input = document.createElement("textarea");
    input.setAttribute("aria-hidden", "true");
    input.setAttribute("autocomplete", "off");
    input.setAttribute("autocapitalize", "off");
    input.setAttribute("autocorrect", "off");
    input.setAttribute("spellcheck", "false");
    input.setAttribute("enterkeyhint", "done");
    input.setAttribute("tabindex", "-1");
    input.rows = 1;
    input.cols = 1;
    input.style.cssText = [
      "position:fixed",
      "left:0",
      "top:0",
      "width:1px",
      "height:1px",
      "padding:0",
      "margin:0",
      "border:0",
      "outline:none",
      "resize:none",
      "overflow:hidden",
      "opacity:0",
      "color:transparent",
      "background:transparent",
      "caret-color:transparent",
      "pointer-events:none",
      "font-size:16px",
      "line-height:1.2",
      "white-space:pre",
      "z-index:-1",
    ].join(";");
    input.addEventListener("compositionstart", () => {
      imeComposing = true;
      if (ready) {
        wasm.loomis_editor_ime_begin();
        requestFrame();
      }
    });
    input.addEventListener("compositionupdate", (event) => {
      if (ready) sendEngineIme(event.data || "", "update");
    });
    input.addEventListener("compositionend", (event) => {
      const data = event.data || "";
      imeComposing = false;
      imeJustEnded = true;
      input.value = "";
      window.setTimeout(() => {
        imeJustEnded = false;
      }, 0);
      if (ready) sendEngineIme(data, "commit");
      syncImeInput();
    });
    input.addEventListener("beforeinput", (event) => {
      const type = event.inputType || "";
      if (event.isComposing || imeComposing || type.startsWith("insertComposition")) return;
      if (type === "insertText" && event.data) {
        event.preventDefault();
        sendEngineText(event.data);
      } else if (type === "insertLineBreak" || type === "insertParagraph") {
        event.preventDefault();
        sendEngineKey(KEY_ENTER);
      } else if (type.startsWith("delete")) {
        event.preventDefault();
        sendEngineKey(type.includes("Forward") ? KEY_DELETE : KEY_BACKSPACE);
      } else if (type === "insertFromPaste") {
        event.preventDefault();
        const text = event.data || (event.dataTransfer && event.dataTransfer.getData("text/plain")) || clipboardCache;
        if (text) sendEngineText(text);
      }
    });
    input.addEventListener("input", (event) => {
      if (event.isComposing || imeComposing || imeJustEnded) {
        if (imeJustEnded) input.value = "";
        return;
      }
      const value = input.value;
      if (!value) return;
      input.value = "";
      sendEngineText(value);
    });
    document.body.appendChild(input);
    imeInput = input;
    return input;
  }

  function syncImeInput() {
    if (!ready || !wasm) return;
    const active = wasm.loomis_editor_debug_text_input_active() !== 0;
    if (!active) {
      imeComposing = false;
      if (imeInput && document.activeElement === imeInput) {
        imeInput.blur();
        canvas.focus();
      }
      return;
    }
    const input = ensureImeInput();
    const buffer = wasm.loomis_alloc(16);
    if (buffer) {
      try {
        if (wasm.loomis_editor_text_input_rect(buffer)) {
          const values = new Int32Array(memory.buffer, buffer, 4);
          const rect = canvas.getBoundingClientRect();
          const scaleX = rect.width / Math.max(canvas.width, 1);
          const scaleY = rect.height / Math.max(canvas.height, 1);
          input.style.left = `${rect.left + values[0] * scaleX}px`;
          input.style.top = `${rect.top + values[1] * scaleY}px`;
          input.style.width = `${Math.max(values[2] * scaleX, 24)}px`;
          input.style.height = `${Math.max(values[3] * scaleY, 24)}px`;
        }
      } finally {
        wasm.loomis_free(buffer, 16);
      }
    }
    if (document.activeElement !== input) {
      try {
        input.focus({ preventScroll: true });
      } catch {
        input.focus();
      }
    }
  }

  async function pasteFromClipboard(modifiers) {
    if (pasteInFlight) return;
    pasteInFlight = true;
    let text = clipboardCache;
    try {
      await clipboardWriteChain;
      if (navigator.clipboard && navigator.clipboard.readText) {
        text = await navigator.clipboard.readText();
      }
    } catch {
      // Permission denied or insecure context: fall back to the in-host cache.
    }
    pasteInFlight = false;
    clipboardCache = text || "";
    if (!ready || !wasm) return;
    const key = KEY_LETTER_BASE + 21; // V
    const pasteModifiers = modifiers | 1;
    wasm.loomis_editor_key_down(key, pasteModifiers);
    wasm.loomis_editor_key_up(key, pasteModifiers);
    requestFrame();
    syncImeInput();
  }

  function mapButton(button) {
    if (button === 0) return 0;
    if (button === 1) return 2;
    if (button === 2) return 1;
    return -1;
  }

  function mapModifiers(event) {
    return (
      (event.ctrlKey || event.metaKey ? 1 : 0) |
      (event.shiftKey ? 2 : 0) |
      (event.altKey ? 4 : 0) |
      (event.metaKey ? 8 : 0)
    );
  }

  function mapKey(event) {
    const key = event.key;
    if (key === "Backspace") return KEY_BACKSPACE;
    if (key === "Tab") return KEY_TAB;
    if (key === "Enter") return KEY_ENTER;
    if (key === "Escape") return KEY_ESCAPE;
    if (key === "ArrowLeft") return KEY_LEFT;
    if (key === "ArrowRight") return KEY_RIGHT;
    if (key === "ArrowUp") return KEY_UP;
    if (key === "ArrowDown") return KEY_DOWN;
    if (key === "Home") return KEY_HOME;
    if (key === "End") return KEY_END;
    if (key === "Delete") return KEY_DELETE;
    if (key === " ") return KEY_SPACE;
    if (key.length === 1) {
      const upper = key.toUpperCase();
      if (upper >= "A" && upper <= "Z") {
        return KEY_LETTER_BASE + (upper.charCodeAt(0) - 65);
      }
    }
    return 0;
  }

  const activePointerButtons = new Map();
  const activeTouchPoints = new Map();
  const touchLookPointers = new Map();
  const ignoredTouchPointers = new Set();
  let touchGestureActive = false;
  let touchPanPointerId = null;
  let touchPanStart = null;
  let touchPanMoved = false;
  let touchOrbitPointerId = null;
  let touchOrbitStart = null;
  let touchOrbitMoved = false;
  let touchScrollPointerId = null;
  let touchScrollStart = null;
  let touchScrollLast = null;
  let touchScrollMoved = false;
  let pendingUiTouchScrollDelta = 0;

  function setPointerEventTime(event) {
    if (typeof wasm.loomis_editor_pointer_event_time !== "function") return;
    let seconds = typeof event.timeStamp === "number" && Number.isFinite(event.timeStamp)
      ? event.timeStamp / 1000
      : 0;
    if (!(seconds > 0)) {
      const fallbackNow =
        typeof performance !== "undefined" && typeof performance.now === "function"
          ? performance.now()
          : Date.now();
      seconds = fallbackNow / 1000;
    }
    wasm.loomis_editor_pointer_event_time(seconds);
  }

  function editorPointerMove(p, pointerId) {
    if (typeof wasm.loomis_editor_pointer_move_id === "function") {
      wasm.loomis_editor_pointer_move_id(p.x, p.y, pointerId);
    } else {
      wasm.loomis_editor_pointer_move(p.x, p.y);
    }
  }

  function editorPointerDown(p, button, pointerId) {
    if (typeof wasm.loomis_editor_pointer_down_id === "function") {
      wasm.loomis_editor_pointer_down_id(p.x, p.y, button, pointerId);
    } else {
      wasm.loomis_editor_pointer_down(p.x, p.y, button);
    }
  }

  function editorPointerDownMod(p, button, modifiers, pointerId) {
    if (typeof wasm.loomis_editor_pointer_down_mod_id === "function") {
      wasm.loomis_editor_pointer_down_mod_id(p.x, p.y, button, modifiers, pointerId);
    } else {
      wasm.loomis_editor_pointer_down_mod(p.x, p.y, button, modifiers);
    }
  }

  function editorPointerDownTouchMod(p, button, modifiers, pointerId) {
    if (typeof wasm.loomis_editor_pointer_down_touch_mod_id === "function") {
      wasm.loomis_editor_pointer_down_touch_mod_id(p.x, p.y, button, modifiers, pointerId);
      return;
    }
    editorPointerDownMod(p, button, modifiers, pointerId);
  }

  function editorPointerDownTouch(p, pointerId) {
    if (typeof wasm.loomis_editor_pointer_down_touch_id === "function") {
      return wasm.loomis_editor_pointer_down_touch_id(p.x, p.y, pointerId) !== 0;
    }
    if (typeof wasm.loomis_editor_pointer_down_touch === "function") {
      return wasm.loomis_editor_pointer_down_touch(p.x, p.y) !== 0;
    }
    return false;
  }

  function editorPointerUp(p, button, pointerId) {
    if (typeof wasm.loomis_editor_pointer_up_id === "function") {
      wasm.loomis_editor_pointer_up_id(p.x, p.y, button, pointerId);
    } else {
      wasm.loomis_editor_pointer_up(p.x, p.y, button);
    }
  }

  function editorPointerCancel(pointerId) {
    if (typeof wasm.loomis_editor_pointer_cancel_id === "function") {
      wasm.loomis_editor_pointer_cancel_id(pointerId);
    }
  }

  function flushUiTouchScroll() {
    if (pendingUiTouchScrollDelta === 0) return;
    wasm.loomis_editor_touch_scroll_by(pendingUiTouchScrollDelta);
    pendingUiTouchScrollDelta = 0;
  }

  function touchPair() {
    return [...activeTouchPoints.entries()].filter(([pointerId]) => !ignoredTouchPointers.has(pointerId)).slice(0, 2);
  }

  function midpointAndDistance(pair) {
    const a = pair[0][1];
    const b = pair[1][1];
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    return {
      x: (a.x + b.x) * 0.5,
      y: (a.y + b.y) * 0.5,
      distance: Math.hypot(dx, dy),
    };
  }

  window.addEventListener("pointermove", (event) => {
    if (!ready) return;
    setPointerEventTime(event);
    if (document.pointerLockElement === canvas && typeof wasm.loomis_editor_pointer_look === "function") {
      const movementX = event.movementX || 0;
      const movementY = event.movementY || 0;
      if (movementX !== 0 || movementY !== 0) {
        wasm.loomis_editor_pointer_look(movementX, movementY);
        requestFrame();
      }
      return;
    }
    const p = canvasPoint(event);
    if (event.pointerType === "touch") {
      if (touchLookPointers.has(event.pointerId)) {
        const last = touchLookPointers.get(event.pointerId);
        const dx = event.clientX - last.x;
        const dy = event.clientY - last.y;
        last.x = event.clientX;
        last.y = event.clientY;
        if ((dx !== 0 || dy !== 0) && typeof wasm.loomis_editor_pointer_look === "function") {
          wasm.loomis_editor_pointer_look(dx, dy);
          requestFrame();
        }
        return;
      }
      const previousPair = touchPair();
      activeTouchPoints.set(event.pointerId, p);
      if (ignoredTouchPointers.has(event.pointerId)) return;
      if (touchGestureActive) {
        const nextPair = touchPair();
        if (previousPair.length === 2 && nextPair.length === 2) {
          const before = midpointAndDistance(previousPair);
          const after = midpointAndDistance(nextPair);
          wasm.loomis_editor_touch_pinch(before.x, before.y, after.x, after.y, before.distance, after.distance);
          requestFrame();
        }
        return;
      }
      if (touchPanPointerId === event.pointerId) {
        if (!touchPanMoved && Math.hypot(p.x - touchPanStart.x, p.y - touchPanStart.y) < 6) return;
        touchPanMoved = true;
        wasm.loomis_editor_touch_pan(p.x, p.y);
        requestFrame();
        return;
      }
      if (touchOrbitPointerId === event.pointerId) {
        if (!touchOrbitMoved && Math.hypot(p.x - touchOrbitStart.x, p.y - touchOrbitStart.y) < 6) return;
        touchOrbitMoved = true;
        wasm.loomis_editor_touch_orbit(p.x, p.y);
        requestFrame();
        return;
      }
      if (touchScrollPointerId === event.pointerId) {
        if (!touchScrollMoved && Math.hypot(p.x - touchScrollStart.x, p.y - touchScrollStart.y) < 6) return;
        touchScrollMoved = true;
        pendingUiTouchScrollDelta += p.y - touchScrollLast.y;
        touchScrollLast = p;
        requestFrame();
        return;
      }
    }
    editorPointerMove(p, event.pointerId);
    requestFrame();
  });

  canvas.addEventListener("pointerdown", (event) => {
    if (!ready) return;
    setPointerEventTime(event);
    event.preventDefault();
    try {
      canvas.setPointerCapture(event.pointerId);
    } catch (_) {
      // The pointer may already have ended while the browser was dispatching this event.
    }
    canvas.focus();
    const p = canvasPoint(event);
    const playing = event.pointerType === "touch" &&
      typeof wasm.loomis_editor_debug_playing === "function" &&
      wasm.loomis_editor_debug_playing() !== 0;
    if (event.pointerType === "touch") {
      activeTouchPoints.set(event.pointerId, p);
      if (touchGestureActive) {
        ignoredTouchPointers.add(event.pointerId);
        return;
      }
      if (!playing && touchPair().length >= 2) {
        const pair = touchPair();
        const center = midpointAndDistance(pair);
        if (wasm.loomis_editor_touch_begin(center.x, center.y)) {
          touchGestureActive = true;
          if (touchPanPointerId !== null) {
            wasm.loomis_editor_touch_pan_end();
            touchPanPointerId = null;
            touchPanStart = null;
            touchPanMoved = false;
          }
          if (touchOrbitPointerId !== null) {
            wasm.loomis_editor_touch_orbit_end();
            touchOrbitPointerId = null;
            touchOrbitStart = null;
            touchOrbitMoved = false;
          }
          if (touchScrollPointerId !== null) {
            flushUiTouchScroll();
            wasm.loomis_editor_touch_scroll_end();
            touchScrollPointerId = null;
            touchScrollStart = null;
            touchScrollLast = null;
            touchScrollMoved = false;
          }
          for (const [pointerId, point] of pair) {
            const activeButton = activePointerButtons.get(pointerId);
            if (activeButton !== undefined) {
              editorPointerUp(point, activeButton, pointerId);
              activePointerButtons.delete(pointerId);
            }
          }
          requestFrame();
        } else {
          ignoredTouchPointers.add(event.pointerId);
        }
        return;
      }
      if (wasm.loomis_editor_touch_scroll_begin(p.x, p.y)) {
        touchScrollPointerId = event.pointerId;
        touchScrollStart = p;
        touchScrollLast = p;
        touchScrollMoved = false;
        pendingUiTouchScrollDelta = 0;
        requestFrame();
        return;
      }
      if (wasm.loomis_editor_touch_pan_begin(p.x, p.y)) {
        touchPanPointerId = event.pointerId;
        touchPanStart = p;
        touchPanMoved = false;
        requestFrame();
        return;
      }
      if (wasm.loomis_editor_touch_orbit_begin(p.x, p.y)) {
        touchOrbitPointerId = event.pointerId;
        touchOrbitStart = p;
        touchOrbitMoved = false;
        requestFrame();
        return;
      }
    }
    // While the game is running, taps that land on an editor UI widget
    // (topbar buttons, the full screen toggle, ...) must reach the shell
    // input instead of being treated as play-world look input. Ask the
    // runtime whether the position hits a shell widget.
    let uiHit = 0;
    if (typeof wasm.loomis_editor_ui_widget_at === "function") {
      uiHit = wasm.loomis_editor_ui_widget_at(p.x, p.y);
    }
    if (playing && !uiHit) {
      const consumed = editorPointerDownTouch(p, event.pointerId);
      const pointerCaptured = typeof wasm.loomis_editor_ui_capture_active_id === "function"
        ? wasm.loomis_editor_ui_capture_active_id(event.pointerId) !== 0
        : (typeof wasm.loomis_editor_ui_capture_active === "function" && wasm.loomis_editor_ui_capture_active() !== 0);
      const captured = consumed || pointerCaptured;
      if (captured) {
        activePointerButtons.set(event.pointerId, 0);
      } else if (typeof wasm.loomis_editor_pointer_lock_allowed === "function" &&
          wasm.loomis_editor_pointer_lock_allowed(p.x, p.y) !== 0) {
        // In Play mode a touch drag on the viewport looks around. Touch never requests
        // pointer lock; only track client deltas for the look controller.
        touchLookPointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
      }
      syncImeInput();
      requestFrame();
      return;
    }
    const button = mapButton(event.button);
    if (button >= 0) {
      if (event.pointerType !== "touch" && button === 0 &&
          typeof wasm.loomis_editor_pointer_lock_allowed === "function" &&
          wasm.loomis_editor_pointer_lock_allowed(p.x, p.y) !== 0 &&
          document.pointerLockElement !== canvas && canvas.requestPointerLock) {
        try {
          const lockResult = canvas.requestPointerLock();
          if (lockResult && typeof lockResult.catch === "function") lockResult.catch(() => {});
        } catch (_) {}
      }
      activePointerButtons.set(event.pointerId, button);
      if (event.pointerType === "touch") {
        editorPointerDownTouchMod(p, button, mapModifiers(event), event.pointerId);
      } else {
        editorPointerDownMod(p, button, mapModifiers(event), event.pointerId);
      }
    }
    syncImeInput();
    requestFrame();
  });

  window.addEventListener("pointerup", (event) => {
    if (!ready) return;
    setPointerEventTime(event);
    const p = canvasPoint(event);
    if (event.pointerType === "touch") {
      if (touchLookPointers.delete(event.pointerId)) {
        editorPointerUp(p, 0, event.pointerId);
        activeTouchPoints.delete(event.pointerId);
        requestFrame();
        return;
      }
      activeTouchPoints.delete(event.pointerId);
      if (touchGestureActive) {
        if (activeTouchPoints.size === 0) {
          touchGestureActive = false;
          ignoredTouchPointers.clear();
        }
        requestFrame();
        return;
      }
      if (touchPanPointerId === event.pointerId) {
        wasm.loomis_editor_touch_pan_end();
        if (!touchPanMoved) {
          editorPointerDownTouchMod(p, 0, 0, event.pointerId);
          editorPointerUp(p, 0, event.pointerId);
        }
        touchPanPointerId = null;
        touchPanStart = null;
        touchPanMoved = false;
        requestFrame();
        return;
      }
      if (touchOrbitPointerId === event.pointerId) {
        wasm.loomis_editor_touch_orbit_end();
        if (!touchOrbitMoved) {
          editorPointerDownTouchMod(p, 0, 0, event.pointerId);
          editorPointerUp(p, 0, event.pointerId);
        }
        touchOrbitPointerId = null;
        touchOrbitStart = null;
        touchOrbitMoved = false;
        requestFrame();
        return;
      }
      if (touchScrollPointerId === event.pointerId) {
        flushUiTouchScroll();
        wasm.loomis_editor_touch_scroll_end();
        if (!touchScrollMoved) {
          editorPointerDownTouchMod(p, 0, 0, event.pointerId);
          editorPointerUp(p, 0, event.pointerId);
        }
        touchScrollPointerId = null;
        touchScrollStart = null;
        touchScrollLast = null;
        touchScrollMoved = false;
        pendingUiTouchScrollDelta = 0;
        requestFrame();
        return;
      }
      if (ignoredTouchPointers.delete(event.pointerId)) {
        if (activeTouchPoints.size === 0) ignoredTouchPointers.clear();
        return;
      }
    }
    const button = activePointerButtons.get(event.pointerId) ?? (event.pointerType === "touch" ? -1 : mapButton(event.button));
    if (button >= 0) editorPointerUp(p, button, event.pointerId);
    activePointerButtons.delete(event.pointerId);
    requestFrame();
  });

  window.addEventListener("pointercancel", (event) => {
    if (!ready) return;
    setPointerEventTime(event);
    const p = canvasPoint(event);
    if (event.pointerType === "touch") {
      if (touchLookPointers.delete(event.pointerId)) {
        editorPointerCancel(event.pointerId);
        activeTouchPoints.delete(event.pointerId);
        requestFrame();
        return;
      }
      activeTouchPoints.delete(event.pointerId);
      if (touchGestureActive) {
        if (activeTouchPoints.size === 0) {
          touchGestureActive = false;
          ignoredTouchPointers.clear();
        }
        requestFrame();
        return;
      }
      if (touchPanPointerId === event.pointerId) {
        wasm.loomis_editor_touch_pan_end();
        touchPanPointerId = null;
        touchPanStart = null;
        touchPanMoved = false;
        requestFrame();
        return;
      }
      if (touchOrbitPointerId === event.pointerId) {
        wasm.loomis_editor_touch_orbit_end();
        touchOrbitPointerId = null;
        touchOrbitStart = null;
        touchOrbitMoved = false;
        requestFrame();
        return;
      }
      if (touchScrollPointerId === event.pointerId) {
        pendingUiTouchScrollDelta = 0;
        wasm.loomis_editor_touch_scroll_end();
        touchScrollPointerId = null;
        touchScrollStart = null;
        touchScrollLast = null;
        touchScrollMoved = false;
        requestFrame();
        return;
      }
      if (ignoredTouchPointers.delete(event.pointerId)) {
        if (activeTouchPoints.size === 0) ignoredTouchPointers.clear();
        return;
      }
    }
    if (activePointerButtons.has(event.pointerId) || event.pointerType !== "touch") {
      editorPointerCancel(event.pointerId);
    }
    activePointerButtons.delete(event.pointerId);
    requestFrame();
  });

  canvas.addEventListener("pointerleave", () => {
    if (!ready) return;
    wasm.loomis_editor_pointer_leave();
    requestFrame();
  });

  canvas.addEventListener("contextmenu", (event) => event.preventDefault());

  canvas.addEventListener(
    "wheel",
    (event) => {
      if (!ready) return;
      event.preventDefault();
      const wheelUnit =
        event.deltaMode === 1 ? 33 : event.deltaMode === 2 ? Math.max(window.innerHeight, 1) : 1;
      wasm.loomis_editor_wheel(event.deltaX * wheelUnit, event.deltaY * wheelUnit);
      requestFrame();
    },
    { passive: false },
  );

  window.addEventListener("keydown", (event) => {
    if (!ready) return;
    if (event.isComposing) return;
    const key = mapKey(event);
    const modifiers = mapModifiers(event);
    const pressed = (event.key || "").toLowerCase();
    if ((event.ctrlKey || event.metaKey) && !event.altKey && pressed === "v" && wasm.loomis_editor_debug_text_input_active() !== 0) {
      event.preventDefault();
      void pasteFromClipboard(modifiers);
      return;
    }
    const printable =
      event.key.length === 1 && !event.ctrlKey && !event.metaKey && !event.altKey;

    if (key !== 0 || printable) {
      event.preventDefault();
      if (key !== 0) {
        wasm.loomis_editor_key_down(key, modifiers);
        heldKeys.add(key);
      }
      if (printable) {
        const codepoint = event.key.codePointAt(0);
        if (codepoint !== undefined) wasm.loomis_editor_text_input_codepoint(codepoint);
      }
      syncImeInput();
      requestFrame();
    }
  });

  window.addEventListener("keyup", (event) => {
    if (!ready) return;
    const key = mapKey(event);
    if (key !== 0) {
      heldKeys.delete(key);
      wasm.loomis_editor_key_up(key, mapModifiers(event));
      requestFrame();
    }
  });

  const releaseHeldKeys = () => {
    if (!ready || !wasm) return;
    for (const key of heldKeys) wasm.loomis_editor_key_up(key, 0);
    heldKeys.clear();
    if (typeof wasm.loomis_editor_clear_input === "function") wasm.loomis_editor_clear_input();
    requestFrame();
  };
  window.addEventListener("blur", releaseHeldKeys);
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) releaseHeldKeys();
  });

  window.addEventListener("paste", (event) => {
    if (!ready || event.isComposing) return;
    const text = event.clipboardData ? event.clipboardData.getData("text/plain") : "";
    event.preventDefault();
    clipboardCache = text || "";
    if (text) sendEngineText(text);
    syncImeInput();
    requestFrame();
  });

  window.addEventListener("resize", resize);
  if ("ResizeObserver" in window) new ResizeObserver(resize).observe(canvas);
  if (typeof window !== "undefined" && window.visualViewport) {
    window.visualViewport.addEventListener("resize", () => syncEditorSafeArea());
    window.visualViewport.addEventListener("scroll", () => syncEditorSafeArea());
  }

  function allocAndSet(source) {
    const size = Math.max(source.length, 1);
    const pointer = wasm.loomis_alloc(size);
    if (!pointer) throw new Error("could not allocate wasm buffer");
    if (source.length > 0) new Uint8Array(memory.buffer, pointer, source.length).set(source);
    return { pointer, size };
  }

  let scriptPaths = new Map();
  let scriptRelativePaths = new Map();
  let projectTextureEntries = [];
  let projectModelEntries = [];
  let projectMeshEntries = [];
  let projectPrefabEntries = [];
  let projectDataEntries = [];

  function parseProjectManifest(text) {
    let name = "";
    const scenes = [];
    const scripts = [];
    const textures = [];
    const sounds = [];
    const models = [];
    const prefabs = [];
    const dataSchemas = [];
    const dataTables = [];
    const scenarios = [];
    const animations = [];
    const meshes = [];
    const tilesets = [];
    const tilemaps = [];
    const levels = [];
    const baseName = (path) => {
      const name = path.split("/").pop() || path;
      const dot = name.lastIndexOf(".");
      return dot > 0 ? name.slice(0, dot) : name;
    };
    for (const rawLine of text.split("\n")) {
      const line = rawLine.split("#")[0].trim();
      if (!line) continue;
      const equals = line.indexOf("=");
      if (equals < 0) continue;
      const key = line.slice(0, equals).trim();
      const value = line.slice(equals + 1).trim();
      if (!value) continue;
      if (key === "scene") {
        scenes.push(value);
      } else if (key === "name") {
        if (!name) name = value;
      } else if (key === "script") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) scripts.push({ name, path });
        } else {
          scripts.push({ name: baseName(value), path: value });
        }
      } else if (key === "texture") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) textures.push({ name, path });
        }
      } else if (key === "sound") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) sounds.push({ name, path });
        }
      } else if (key === "model") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) models.push({ name, path });
        }
      } else if (key === "prefab") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) prefabs.push({ name, path });
        }
      } else if (key === "dataschema" || key === "data" || key === "scenario" || key === "animation") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) {
            if (key === "dataschema") dataSchemas.push({ name, path });
            else if (key === "data") dataTables.push({ name, path });
            else if (key === "scenario") scenarios.push({ name, path });
            else animations.push({ name, path });
          }
        }
      } else if (key === "tileset") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) tilesets.push({ name, path });
        }
      } else if (key === "tilemap") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) tilemaps.push({ name, path });
        }
      } else if (key === "level") {
        const inner = value.indexOf("=");
        if (inner >= 0) {
          const name = value.slice(0, inner).trim();
          const path = value.slice(inner + 1).trim();
          if (name && path) levels.push({ name, path });
        }
      } else if (key === "mesh") {
        const bar = value.indexOf("|");
        const assetValue = (bar >= 0 ? value.slice(0, bar) : value).trim();
        const optionsText = bar >= 0 ? value.slice(bar + 1).trim() : "";
        const inner = assetValue.indexOf("=");
        if (inner >= 0) {
          const name = assetValue.slice(0, inner).trim();
          const path = assetValue.slice(inner + 1).trim();
          let scale = 1;
          let fit = 0;
          if (optionsText) {
            const eq = optionsText.indexOf("=");
            if (eq >= 0) {
              const optionKey = optionsText.slice(0, eq).trim();
              const optionValue = Number(optionsText.slice(eq + 1).trim());
              if (Number.isFinite(optionValue) && optionValue > 0) {
                if (optionKey === "fit") fit = optionValue;
                else if (optionKey === "scale") scale = optionValue;
              }
            }
          }
          if (name && path) meshes.push({ name, path, scale, fit });
        }
      }
    }
    return { name, scenes, scripts, textures, sounds, models, prefabs, dataSchemas, dataTables, scenarios, animations, meshes, tilesets, tilemaps, levels };
  }

  function notifyHostStatus(message) {
    if (!wasm || !ready) return;
    const textBytes = encoder.encode(message);
    const pointer = wasm.loomis_alloc(Math.max(textBytes.length, 1));
    if (!pointer) return;
    if (textBytes.length > 0) new Uint8Array(memory.buffer, pointer, textBytes.length).set(textBytes);
    wasm.loomis_editor_host_status(pointer, textBytes.length);
    wasm.loomis_free(pointer, Math.max(textBytes.length, 1));
    requestFrame();
  }

  function notifyWriteResult(relative, ok) {
    if (!wasm || !ready) return;
    const pathBytes = encoder.encode(relative);
    const pointer = wasm.loomis_alloc(Math.max(pathBytes.length, 1));
    if (!pointer) return;
    if (pathBytes.length > 0) new Uint8Array(memory.buffer, pointer, pathBytes.length).set(pathBytes);
    wasm.loomis_editor_write_result(pointer, pathBytes.length, ok ? 1 : 0);
    wasm.loomis_free(pointer, Math.max(pathBytes.length, 1));
    requestFrame();
  }

  async function readDirectoryFile(root, relativePath) {
    const parts = relativePath.split("/").filter((part) => part.length > 0);
    if (parts.length === 0) throw new Error("empty path");
    let directory = root;
    for (let index = 0; index < parts.length - 1; index += 1) {
      directory = await directory.getDirectoryHandle(parts[index]);
    }
    const handle = await directory.getFileHandle(parts[parts.length - 1]);
    const file = await handle.getFile();
    return new Uint8Array(await file.arrayBuffer());
  }

  async function removeDirectoryFile(root, relativePath) {
    const parts = relativePath.split("/").filter((part) => part.length > 0);
    if (parts.length === 0) return;
    let directory = root;
    for (let index = 0; index < parts.length - 1; index += 1) {
      try {
        directory = await directory.getDirectoryHandle(parts[index]);
      } catch {
        return;
      }
    }
    try {
      await directory.removeEntry(parts[parts.length - 1]);
    } catch {}
  }

  async function writeDirectoryFile(root, relativePath, data) {
    const parts = relativePath.split("/").filter((part) => part.length > 0);
    if (parts.length === 0) throw new Error("empty path");
    let directory = root;
    for (let index = 0; index < parts.length - 1; index += 1) {
      directory = await directory.getDirectoryHandle(parts[index], { create: true });
    }
    const handle = await directory.getFileHandle(parts[parts.length - 1], { create: true });
    const writable = await handle.createWritable();
    await writable.write(data);
    await writable.close();
  }

  async function fetchOptionalPack(url) {
    const response = await fetch(url, { cache: "no-store" });
    if (!response.ok) return new Uint8Array(0);
    if (!response.body || !response.body.getReader) {
      return new Uint8Array(await response.arrayBuffer());
    }
    const reader = response.body.getReader();
    const chunks = [];
    let total = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (value && value.length > 0) {
        chunks.push(value);
        total += value.length;
      }
    }
    const result = new Uint8Array(total);
    let offset = 0;
    for (const chunk of chunks) {
      result.set(chunk, offset);
      offset += chunk.length;
    }
    return result;
  }

  function preloadProjectData(manifestBytes, sceneEntries, scriptEntries, textureEntries, modelEntries, meshEntries, tileEntries, levelEntries, prefabEntries, dataEntries, packBytes, recoveryEntries) {
    wasm.loomis_editor_preload_reset();
    {
      const manifest = allocAndSet(manifestBytes);
      const ok = wasm.loomis_editor_preload_manifest(manifest.pointer, manifestBytes.length);
      wasm.loomis_free(manifest.pointer, manifest.size);
      if (!ok) throw new Error("could not preload project manifest");
    }
    if (packBytes && packBytes.length > 0) {
      const pack = allocAndSet(packBytes);
      const ok = wasm.loomis_editor_preload_pack(pack.pointer, packBytes.length);
      wasm.loomis_free(pack.pointer, pack.size);
      if (!ok) throw new Error("could not preload cooked project pack");
    }
    for (const entry of sceneEntries) {
      const pathBytes = encoder.encode(entry.path);
      const path = allocAndSet(pathBytes);
      const scene = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_scene(path.pointer, pathBytes.length, scene.pointer, entry.bytes.length);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(scene.pointer, scene.size);
      if (!ok) throw new Error(`could not preload scene ${entry.path}`);
    }
    for (const entry of scriptEntries) {
      const nameBytes = encoder.encode(entry.name);
      const pathBytes = encoder.encode(entry.path);
      const name = allocAndSet(nameBytes);
      const path = allocAndSet(pathBytes);
      const source = allocAndSet(entry.source);
      const ok = wasm.loomis_editor_preload_script(
        name.pointer, nameBytes.length,
        path.pointer, pathBytes.length,
        source.pointer, entry.source.length,
      );
      wasm.loomis_free(name.pointer, name.size);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(source.pointer, source.size);
      if (!ok) throw new Error(`could not preload script ${entry.name}`);
    }
    for (const entry of textureEntries) {
      const nameBytes = encoder.encode(entry.name);
      const pathBytes = encoder.encode(entry.path);
      const name = allocAndSet(nameBytes);
      const path = allocAndSet(pathBytes);
      const data = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_texture(
        name.pointer, nameBytes.length,
        path.pointer, pathBytes.length,
        data.pointer, entry.bytes.length,
      );
      wasm.loomis_free(name.pointer, name.size);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(data.pointer, data.size);
      if (!ok) throw new Error(`could not preload texture ${entry.name}`);
    }
    for (const entry of modelEntries) {
      const nameBytes = encoder.encode(entry.name);
      const pathBytes = encoder.encode(entry.path);
      const name = allocAndSet(nameBytes);
      const path = allocAndSet(pathBytes);
      const data = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_model(
        name.pointer, nameBytes.length,
        path.pointer, pathBytes.length,
        data.pointer, entry.bytes.length,
      );
      wasm.loomis_free(name.pointer, name.size);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(data.pointer, data.size);
      if (!ok) throw new Error(`could not preload model definition ${entry.name}`);
    }
    for (const entry of meshEntries) {
      const nameBytes = encoder.encode(entry.name);
      const pathBytes = encoder.encode(entry.path);
      const name = allocAndSet(nameBytes);
      const path = allocAndSet(pathBytes);
      const data = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_mesh(
        name.pointer, nameBytes.length,
        path.pointer, pathBytes.length,
        data.pointer, entry.bytes.length,
        entry.scale, entry.fit || 0,
      );
      wasm.loomis_free(name.pointer, name.size);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(data.pointer, data.size);
      if (!ok) throw new Error(`could not preload mesh ${entry.name}`);
    }
    for (const entry of tileEntries || []) {
      const nameBytes = encoder.encode(entry.name);
      const pathBytes = encoder.encode(entry.path);
      const name = allocAndSet(nameBytes);
      const path = allocAndSet(pathBytes);
      const data = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_tile(
        name.pointer, nameBytes.length,
        path.pointer, pathBytes.length,
        data.pointer, entry.bytes.length,
      );
      wasm.loomis_free(name.pointer, name.size);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(data.pointer, data.size);
      if (!ok) throw new Error(`could not preload tile ${entry.name}`);
    }
    for (const entry of levelEntries || []) {
      const nameBytes = encoder.encode(entry.name);
      const pathBytes = encoder.encode(entry.path);
      const name = allocAndSet(nameBytes);
      const path = allocAndSet(pathBytes);
      const data = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_level(
        name.pointer, nameBytes.length,
        path.pointer, pathBytes.length,
        data.pointer, entry.bytes.length,
      );
      wasm.loomis_free(name.pointer, name.size);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(data.pointer, data.size);
      if (!ok) throw new Error(`could not preload level ${entry.name}`);
    }
    for (const entry of prefabEntries || []) {
      const nameBytes = encoder.encode(entry.name);
      const pathBytes = encoder.encode(entry.path);
      const name = allocAndSet(nameBytes);
      const path = allocAndSet(pathBytes);
      const data = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_prefab(
        name.pointer, nameBytes.length,
        path.pointer, pathBytes.length,
        data.pointer, entry.bytes.length,
      );
      wasm.loomis_free(name.pointer, name.size);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(data.pointer, data.size);
      if (!ok) throw new Error(`could not preload prefab ${entry.name}`);
    }
    for (const entry of dataEntries || []) {
      const nameBytes = encoder.encode(entry.name);
      const pathBytes = encoder.encode(entry.path);
      const name = allocAndSet(nameBytes);
      const path = allocAndSet(pathBytes);
      const data = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_data(
        entry.kind,
        name.pointer, nameBytes.length,
        path.pointer, pathBytes.length,
        data.pointer, entry.bytes.length,
      );
      wasm.loomis_free(name.pointer, name.size);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(data.pointer, data.size);
      if (!ok) throw new Error(`could not preload data file ${entry.name}`);
    }
    for (const entry of recoveryEntries || []) {
      const pathBytes = encoder.encode(entry.path);
      const path = allocAndSet(pathBytes);
      const data = allocAndSet(entry.bytes);
      const ok = wasm.loomis_editor_preload_recovery(path.pointer, pathBytes.length, data.pointer, entry.bytes.length);
      wasm.loomis_free(path.pointer, path.size);
      wasm.loomis_free(data.pointer, data.size);
      if (!ok) throw new Error(`could not preload recovery ${entry.path}`);
    }
  }

  function seedProjectSnapshots(scriptEntries, textureEntries, modelEntries, meshEntries, tileEntries, levelEntries, prefabEntries, dataEntries, soundEntries) {
    projectSnapshots = new Map();
    for (const entry of scriptEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.source));
    for (const entry of textureEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of modelEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of meshEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of tileEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of levelEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of prefabEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of dataEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of soundEntries || []) projectSnapshots.set(entry.path, new Uint8Array(entry.bytes));
  }

  function seedProjectFileMap(manifestBytes, sceneEntries, scriptEntries, textureEntries, modelEntries, meshEntries, tileEntries, levelEntries, prefabEntries, dataEntries, soundEntries) {
    const next = new Map();
    if (manifestBytes) next.set("loomis.project", new Uint8Array(manifestBytes));
    for (const entry of sceneEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of scriptEntries || []) next.set(entry.path, new Uint8Array(entry.source));
    for (const entry of textureEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of modelEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of meshEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of tileEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of levelEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of prefabEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of dataEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    for (const entry of soundEntries || []) next.set(entry.path, new Uint8Array(entry.bytes));
    projectFileMap = next;
  }

  function projectDataFromFileMap(map) {
    const manifestBytes = map.get("loomis.project");
    if (!manifestBytes) throw new Error("missing loomis.project");
    const manifestText = decoder.decode(manifestBytes);
    const project = parseProjectManifest(manifestText);
    if (project.scenes.length === 0) throw new Error("loomis.project declares no scenes");
    const bytesFor = (relative) => map.has(relative) ? map.get(relative) : new Uint8Array(0);
    const sceneEntries = project.scenes.map((scenePath) => ({ path: scenePath, bytes: bytesFor(scenePath) }));
    const scriptEntries = project.scripts.map((script) => ({
      name: script.name,
      path: script.path,
      source: bytesFor(script.path),
    }));
    const textureEntries = (project.textures || []).map((texture) => ({
      name: texture.name,
      path: texture.path,
      bytes: bytesFor(texture.path),
    }));
    const modelEntries = (project.models || []).map((model) => ({
      name: model.name,
      path: model.path,
      bytes: bytesFor(model.path),
    }));
    const prefabEntries = (project.prefabs || []).map((prefab) => ({
      name: prefab.name,
      path: prefab.path,
      bytes: bytesFor(prefab.path),
    }));
    const dataEntries = [
      ...(project.dataSchemas || []).map((entry) => ({ kind: 0, name: entry.name, path: entry.path, bytes: bytesFor(entry.path) })),
      ...(project.dataTables || []).map((entry) => ({ kind: 1, name: entry.name, path: entry.path, bytes: bytesFor(entry.path) })),
      ...(project.scenarios || []).map((entry) => ({ kind: 2, name: entry.name, path: entry.path, bytes: bytesFor(entry.path) })),
      ...(project.animations || []).map((entry) => ({ kind: 3, name: entry.name, path: entry.path, bytes: bytesFor(entry.path) })),
    ];
    const meshEntries = (project.meshes || []).map((mesh) => ({
      name: mesh.name,
      path: mesh.path,
      bytes: bytesFor(mesh.path),
      scale: mesh.scale,
      fit: mesh.fit,
    }));
    const tileEntries = (project.tilesets || []).concat(project.tilemaps || []).map((tile) => ({
      name: tile.name,
      path: tile.path,
      bytes: bytesFor(tile.path),
    }));
    const levelEntries = (project.levels || []).map((level) => ({
      name: level.name,
      path: level.path,
      bytes: bytesFor(level.path),
    }));
    const soundEntries = (project.sounds || []).map((sound) => ({
      name: sound.name,
      path: sound.path,
      bytes: bytesFor(sound.path),
    }));
    const packBytes = bytesFor(".loomis/cooked.lmpack");
    const recoveryEntries = [];
    for (const [relative, data] of map) {
      if (!relative.startsWith(".loomis/recovery/") || !data || data.length === 0) continue;
      recoveryEntries.push({
        path: relative.slice(".loomis/recovery/".length),
        bytes: data,
      });
    }
    return {
      manifestBytes,
      manifestText,
      project,
      sceneEntries,
      scriptEntries,
      textureEntries,
      modelEntries,
      prefabEntries,
      dataEntries,
      packBytes,
      meshEntries,
      tileEntries,
      levelEntries,
      soundEntries,
      recoveryEntries,
    };
  }

  async function readProjectDataFromDirectory(handle) {
    const manifestBytes = await readDirectoryFile(handle, "loomis.project");
    const map = new Map();
    map.set("loomis.project", manifestBytes);
    const project = parseProjectManifest(decoder.decode(manifestBytes));
    if (project.scenes.length === 0) throw new Error("loomis.project declares no scenes");
    const readOrEmpty = async (relative) => {
      try {
        return await readDirectoryFile(handle, relative);
      } catch {
        return new Uint8Array(0);
      }
    };
    for (const scenePath of project.scenes) map.set(scenePath, await readOrEmpty(scenePath));
    for (const script of project.scripts) map.set(script.path, await readOrEmpty(script.path));
    for (const texture of project.textures || []) map.set(texture.path, await readOrEmpty(texture.path));
    for (const model of project.models || []) map.set(model.path, await readOrEmpty(model.path));
    for (const prefab of project.prefabs || []) map.set(prefab.path, await readOrEmpty(prefab.path));
    for (const entry of project.dataSchemas || []) map.set(entry.path, await readOrEmpty(entry.path));
    for (const entry of project.dataTables || []) map.set(entry.path, await readOrEmpty(entry.path));
    for (const scenario of project.scenarios || []) map.set(scenario.path, await readOrEmpty(scenario.path));
    for (const animation of project.animations || []) map.set(animation.path, await readOrEmpty(animation.path));
    for (const mesh of project.meshes || []) map.set(mesh.path, await readOrEmpty(mesh.path));
    for (const tile of (project.tilesets || []).concat(project.tilemaps || [])) map.set(tile.path, await readOrEmpty(tile.path));
    for (const level of project.levels || []) map.set(level.path, await readOrEmpty(level.path));
    for (const sound of project.sounds || []) map.set(sound.path, await readOrEmpty(sound.path));
    const data = projectDataFromFileMap(map);
    const recoveryEntries = [];
    for (const scenePath of project.scenes) {
      try {
        const recoveryBytes = await readDirectoryFile(handle, `.loomis/recovery/${scenePath}`);
        if (recoveryBytes.length > 0) recoveryEntries.push({ path: scenePath, bytes: recoveryBytes });
      } catch {
        // No recovery copy for this scene.
      }
    }
    data.packBytes = await readOrEmpty(".loomis/cooked.lmpack");
    data.recoveryEntries = recoveryEntries;
    return data;
  }

  function ensureNamedAudioContext() {
    const Context = window.AudioContext || window.webkitAudioContext;
    if (!Context) return null;
    if (!namedAudioContext) namedAudioContext = new Context();
    if (namedAudioContext.state === "suspended") namedAudioContext.resume().catch(() => {});
    return namedAudioContext;
  }

  async function loadNamedAudioBuffer(asset, relative) {
    if (namedAudioBuffers.has(asset)) return namedAudioBuffers.get(asset);
    if (namedAudioPending.has(asset)) return namedAudioPending.get(asset);
    const promise = (async () => {
      try {
        const ctx = ensureNamedAudioContext();
        if (!ctx) return null;
        const bytes = await readActiveProjectFile(relative);
        if (!bytes || bytes.length === 0) return null;
        const buffer = await ctx.decodeAudioData(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength));
        namedAudioBuffers.set(asset, buffer);
        return buffer;
      } catch (error) {
        console.warn("[loomis] could not load audio asset", asset, error);
        return null;
      } finally {
        namedAudioPending.delete(asset);
      }
    })();
    namedAudioPending.set(asset, promise);
    return promise;
  }

  function stopNamedAudioChannel(channel, fade) {
    const entry = namedAudioChannels.get(channel);
    if (!entry) return false;
    namedAudioChannels.delete(channel);
    const ctx = namedAudioContext;
    try {
      if (ctx && fade > 0) {
        const now = ctx.currentTime;
        entry.gain.gain.cancelScheduledValues(now);
        entry.gain.gain.setValueAtTime(entry.gain.gain.value, now);
        entry.gain.gain.linearRampToValueAtTime(0, now + fade);
        entry.source.stop(now + fade);
      } else {
        entry.source.stop();
      }
    } catch {}
    return true;
  }

  function applyProjectData(data) {
    projectSoundPaths = new Map((data.project.sounds || []).map((sound) => [sound.name, sound.path]));
    namedAudioBuffers.clear();
    namedAudioPending.clear();
    for (const entry of namedAudioChannels.values()) { try { entry.source.stop(); } catch {} }
    namedAudioChannels.clear();
    namedAudioPendingChannels.clear();
    preloadProjectData(
      data.manifestBytes,
      data.sceneEntries,
      data.scriptEntries,
      data.textureEntries,
      data.modelEntries,
      data.meshEntries,
      data.tileEntries,
      data.levelEntries || [],
      data.prefabEntries,
      data.dataEntries || [],
      data.packBytes || new Uint8Array(0),
      data.recoveryEntries,
    );
    if (!wasm.loomis_editor_reopen_project()) {
      const message = readEngineStringAt(
        wasm.loomis_editor_error_pointer(),
        wasm.loomis_editor_error_length(),
      );
      throw new Error(message || "reopen failed");
    }
    scriptPaths = new Map(data.scriptEntries.map((entry) => [entry.name, entry.path]));
    scriptRelativePaths = new Map(data.scriptEntries.map((entry) => [entry.name, entry.path]));
    projectTextureEntries = data.textureEntries;
    projectModelEntries = data.modelEntries;
    projectPrefabEntries = data.prefabEntries || [];
    projectDataEntries = data.dataEntries || [];
    projectMeshEntries = data.meshEntries;
    seedProjectSnapshots(data.scriptEntries, data.textureEntries, data.modelEntries, data.meshEntries, data.tileEntries, data.levelEntries || [], data.prefabEntries, data.dataEntries || [], data.soundEntries || []);
    seedProjectFileMap(
      data.manifestBytes,
      data.sceneEntries,
      data.scriptEntries,
      data.textureEntries,
      data.modelEntries,
      data.meshEntries,
      data.tileEntries,
      data.levelEntries || [],
      data.prefabEntries,
      data.dataEntries || [],
      data.soundEntries || [],
    );
    projectDisplayName = (data.project && data.project.name) || projectManifestName(data.manifestBytes) || projectDirectoryName || "Untitled Project";
    scheduleProjectSnapshotPersist(0);
  }

  async function connectProjectDirectory(handle) {
    if (!ready || !wasm || !handle) return false;
    try {
      const data = await readProjectDataFromDirectory(handle);
      applyProjectData(data);
      projectDirectoryHandle = handle;
      projectDirectoryName = handle.name || "project";
      fallbackActive = false;
      notifyHostStatus(`Opened folder ${projectDirectoryName}`);
      requestFrame();
      return true;
    } catch (error) {
      console.error("[loomis] open project folder failed", error);
      const message = `Open folder failed: ${(error && error.message) || error}`;
      notifyHostStatus(message);
      setProjectMenuStatusSafe(message);
      return false;
    }
  }

  async function pickProjectFolder() {
    try {
      if (!("showDirectoryPicker" in window)) {
        notifyHostStatus("File System Access API unavailable; use Import Files or Download ZIP");
        return;
      }
      // Always show the picker so Open Folder can switch to a different project; never
      // silently reuse a previously selected (or IndexedDB-restored) folder handle.
      const handle = await window.showDirectoryPicker({ mode: "readwrite" });
      if (handle) await connectProjectDirectory(handle);
    } catch (error) {
      if (error && error.name === "AbortError") {
        notifyHostStatus("Folder selection cancelled");
        return;
      }
      console.error("[loomis] folder picker failed", error);
      notifyHostStatus(`Folder picker failed: ${(error && error.message) || error}`);
    }
  }

  function getFallbackDirectory() {
    if (!navigator.storage || !navigator.storage.getDirectory) return Promise.resolve(null);
    if (!fallbackDirPromise) {
      fallbackDirPromise = (async () => {
        try {
          const root = await navigator.storage.getDirectory();
          return await root.getDirectoryHandle("loomis-fallback-project", { create: true });
        } catch {
          return null;
        }
      })();
    }
    return fallbackDirPromise;
  }

  async function resetFallbackDirectory() {
    fallbackInitialized = false;
    fallbackDirPromise = null;
    return getFallbackDirectory();
  }

  let fallbackWriteChain = Promise.resolve();
  function persistFallbackWrite(relative, copy) {
    const task = fallbackWriteChain.then(async () => {
      const dir = await getFallbackDirectory();
      if (!dir) return true;
      if (!fallbackInitialized) {
        for (const [path, data] of projectFileMap) {
          await writeDirectoryFile(dir, path, data);
        }
        fallbackInitialized = true;
      }
      await writeDirectoryFile(dir, relative, copy);
      return true;
    });
    fallbackWriteChain = task.then(() => true, () => true);
    return task;
  }

  function persistFallbackDelete(relative) {
    const task = fallbackWriteChain.then(async () => {
      const dir = await getFallbackDirectory();
      if (!dir) return true;
      if (!fallbackInitialized) {
        for (const [path, data] of projectFileMap) {
          await writeDirectoryFile(dir, path, data);
        }
        fallbackInitialized = true;
      }
      await removeDirectoryFile(dir, relative);
      return true;
    });
    fallbackWriteChain = task.then(() => true, () => true);
    return task;
  }

  async function tryLoadFallbackProject() {
    if (!ready || !wasm) return false;
    await fallbackWriteChain.catch(() => {});
    const dir = await getFallbackDirectory();
    if (!dir) return false;
    let data = null;
    try {
      data = await readProjectDataFromDirectory(dir);
    } catch {
      return false;
    }
    if (!data) return false;
    try {
      applyProjectData(data);
      projectDirectoryHandle = null;
      projectDirectoryName = "browser storage";
      fallbackActive = true;
      fallbackInitialized = true;
      notifyHostStatus(`Opened browser storage project (${projectFileMap.size} files)`);
      requestFrame();
      return true;
    } catch (error) {
      console.error("[loomis] browser storage project failed", error);
      return false;
    }
  }

  async function importProjectFileMap(map) {
    const data = projectDataFromFileMap(map);
    await fallbackWriteChain.catch(() => {});
    const dir = await resetFallbackDirectory();
    fallbackWriteChain = Promise.resolve();
    applyProjectData(data);
    projectDirectoryHandle = null;
    projectDirectoryName = "browser storage";
    fallbackActive = true;
    if (dir) {
      for (const [path, dataBytes] of projectFileMap) {
        await writeDirectoryFile(dir, path, dataBytes);
      }
      fallbackInitialized = true;
    }
    notifyHostStatus(`Opened ${projectFileMap.size} project files`);
    requestFrame();
    return true;
  }

  function pickProjectFiles() {
    if (!ready) return 0;
    const input = document.createElement("input");
    input.type = "file";
    input.multiple = true;
    input.webkitdirectory = true;
    input.setAttribute("aria-hidden", "true");
    input.style.display = "none";
    input.addEventListener("change", () => {
      const files = Array.from(input.files || []);
      input.remove();
      if (files.length === 0) return;
      void (async () => {
        try {
          const raw = files.map((file) => ({
            file,
            relative: file.webkitRelativePath || file.name,
          }));
          const roots = new Set(raw.map((entry) => entry.relative.split("/")[0]));
          const stripRoot = roots.size === 1 && raw.every((entry) => entry.relative.includes("/"));
          const map = new Map();
          for (const entry of raw) {
            const key = stripRoot ? entry.relative.slice(entry.relative.indexOf("/") + 1) : entry.relative;
            map.set(key, new Uint8Array(await entry.file.arrayBuffer()));
          }
          await importProjectFileMap(map);
        } catch (error) {
          console.error("[loomis] import project files failed", error);
          notifyHostStatus(`Import failed: ${(error && error.message) || error}`);
        }
      })();
    });
    document.body.appendChild(input);
    input.click();
    return 1;
  }

  let crcTable = null;
  function crc32(data) {
    if (!crcTable) {
      crcTable = new Uint32Array(256);
      for (let n = 0; n < 256; n += 1) {
        let value = n;
        for (let k = 0; k < 8; k += 1) value = value & 1 ? 0xedb88320 ^ (value >>> 1) : value >>> 1;
        crcTable[n] = value >>> 0;
      }
    }
    let crc = 0xffffffff;
    for (let index = 0; index < data.length; index += 1) {
      crc = crcTable[(crc ^ data[index]) & 0xff] ^ (crc >>> 8);
    }
    return (crc ^ 0xffffffff) >>> 0;
  }

  function buildProjectZip(files) {
    const entries = Array.from(files.entries())
      .filter(([, data]) => data && data.length !== undefined)
      .sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
    const now = new Date();
    const dosTime = ((now.getHours() & 0x1f) << 11) | ((now.getMinutes() & 0x3f) << 5) | ((now.getSeconds() >> 1) & 0x1f);
    const dosDate = (((Math.max(now.getFullYear(), 1980) - 1980) & 0x7f) << 9) | (((now.getMonth() + 1) & 0x0f) << 5) | (now.getDate() & 0x1f);
    const localParts = [];
    const centralParts = [];
    let offset = 0;
    for (const [name, rawData] of entries) {
      const data = rawData instanceof Uint8Array ? rawData : new Uint8Array(rawData);
      const nameBytes = encoder.encode(name);
      const crc = crc32(data);
      const local = new Uint8Array(30 + nameBytes.length);
      const localView = new DataView(local.buffer);
      localView.setUint32(0, 0x04034b50, true);
      localView.setUint16(4, 20, true);
      localView.setUint16(6, 0x0800, true);
      localView.setUint16(8, 0, true);
      localView.setUint16(10, dosTime, true);
      localView.setUint16(12, dosDate, true);
      localView.setUint32(14, crc, true);
      localView.setUint32(18, data.length, true);
      localView.setUint32(22, data.length, true);
      localView.setUint16(26, nameBytes.length, true);
      localView.setUint16(28, 0, true);
      local.set(nameBytes, 30);
      localParts.push(local, data);

      const central = new Uint8Array(46 + nameBytes.length);
      const centralView = new DataView(central.buffer);
      centralView.setUint32(0, 0x02014b50, true);
      centralView.setUint16(4, 20, true);
      centralView.setUint16(6, 20, true);
      centralView.setUint16(8, 0x0800, true);
      centralView.setUint16(10, 0, true);
      centralView.setUint16(12, dosTime, true);
      centralView.setUint16(14, dosDate, true);
      centralView.setUint32(16, crc, true);
      centralView.setUint32(20, data.length, true);
      centralView.setUint32(24, data.length, true);
      centralView.setUint16(28, nameBytes.length, true);
      centralView.setUint16(30, 0, true);
      centralView.setUint16(32, 0, true);
      centralView.setUint16(34, 0, true);
      centralView.setUint16(36, 0, true);
      centralView.setUint32(38, 0, true);
      centralView.setUint32(42, offset, true);
      central.set(nameBytes, 46);
      centralParts.push(central);
      offset += local.length + data.length;
    }
    const centralOffset = offset;
    let centralSize = 0;
    for (const part of centralParts) centralSize += part.length;
    const eocd = new Uint8Array(22);
    const eocdView = new DataView(eocd.buffer);
    eocdView.setUint32(0, 0x06054b50, true);
    eocdView.setUint16(4, 0, true);
    eocdView.setUint16(6, 0, true);
    eocdView.setUint16(8, entries.length, true);
    eocdView.setUint16(10, entries.length, true);
    eocdView.setUint32(12, centralSize, true);
    eocdView.setUint32(16, centralOffset, true);
    eocdView.setUint16(20, 0, true);
    const total = offset + centralSize + eocd.length;
    const zip = new Uint8Array(total);
    let cursor = 0;
    for (const part of [...localParts, ...centralParts, eocd]) {
      zip.set(part, cursor);
      cursor += part.length;
    }
    return zip;
  }

  function downloadProjectArchive() {
    if (projectFileMap.size === 0) return 0;
    const zip = buildProjectZip(projectFileMap);
    const blob = new Blob([zip], { type: "application/zip" });
    const url = URL.createObjectURL(blob);
    const anchor = document.createElement("a");
    anchor.href = url;
    anchor.download = "loomis-project.zip";
    anchor.style.display = "none";
    document.body.appendChild(anchor);
    anchor.click();
    anchor.remove();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    return projectFileMap.size;
  }

  async function readActiveProjectFile(relative) {
    if (projectDirectoryHandle) {
      try {
        return await readDirectoryFile(projectDirectoryHandle, relative);
      } catch {
        return null;
      }
    }
    if (fallbackActive) {
      try {
        const dir = await getFallbackDirectory();
        if (dir) return await readDirectoryFile(dir, relative);
      } catch {
        return null;
      }
    }
    if (!httpProjectBase) return null;
    try {
      const url = new URL(relative, httpProjectBase);
      url.searchParams.set("t", String(Date.now()));
      const response = await fetch(url, { cache: "no-store" });
      if (!response.ok) return null;
      return new Uint8Array(await response.arrayBuffer());
    } catch {
      return null;
    }
  }

  async function startProjectWatchers() {
    const params = new URLSearchParams(window.location.search);
    if (params.get("hot") === "0") return;
    let polling = false;
    const poll = async () => {
      if (polling) return;
      polling = true;
      try {
        for (const name of wasmScriptNames()) {
          const relative = scriptRelativePaths.get(name);
          if (!relative) continue;
          const data = await readActiveProjectFile(relative);
          if (!data) continue;
          const previous = projectSnapshots.get(relative);
          if (previous && bytesEqual(data, previous)) continue;
          if (reloadWasmScript(name, decoder.decode(data))) {
            console.info(`[loomis] hot reloaded script ${relative}`);
          } else {
            console.warn(`[loomis] script ${name} reload failed; keeping previous context`);
          }
          projectSnapshots.set(relative, data);
        }
        for (const entry of projectModelEntries || []) {
          const data = await readActiveProjectFile(entry.path);
          if (!data) continue;
          const previous = projectSnapshots.get(entry.path);
          if (previous && bytesEqual(data, previous)) continue;
          if (reloadWasmModel(entry.name, data)) {
            console.info(`[loomis] hot reloaded model definition ${entry.path}`);
          }
          projectSnapshots.set(entry.path, data);
        }
        for (const entry of projectTextureEntries || []) {
          const data = await readActiveProjectFile(entry.path);
          if (!data) continue;
          const previous = projectSnapshots.get(entry.path);
          if (previous && bytesEqual(data, previous)) continue;
          if (reloadWasmTexture(entry.path, data)) {
            console.info(`[loomis] hot reloaded texture ${entry.path}`);
          }
          projectSnapshots.set(entry.path, data);
        }
        for (const entry of projectMeshEntries || []) {
          const data = await readActiveProjectFile(entry.path);
          if (!data) continue;
          const previous = projectSnapshots.get(entry.path);
          if (previous && bytesEqual(data, previous)) continue;
          if (reloadWasmMesh(entry.path, data)) {
            console.info(`[loomis] hot reloaded mesh ${entry.path}`);
          }
          projectSnapshots.set(entry.path, data);
        }
      } finally {
        polling = false;
      }
      setTimeout(poll, 600);
    };
    setTimeout(poll, 600);
  }

  function wasmScriptNames() {
    if (!wasm) return [];
    const count = wasm.loomis_script_count();
    const names = [];
    for (let index = 0; index < count; index += 1) {
      const pointer = wasm.loomis_script_name_pointer(index);
      const length = wasm.loomis_script_name_length(index);
      if (!pointer || !length) continue;
      names.push(decoder.decode(new Uint8Array(memory.buffer, pointer, length)));
    }
    return names;
  }

  function reloadWasmScript(name, source) {
    if (!wasm) return false;
    const nameBytes = encoder.encode(name);
    const sourceBytes = encoder.encode(source);
    const nameSize = Math.max(nameBytes.length, 1);
    const sourceSize = Math.max(sourceBytes.length, 1);
    const namePointer = wasm.loomis_alloc(nameSize);
    const sourcePointer = wasm.loomis_alloc(sourceSize);
    if (!namePointer || !sourcePointer) {
      if (namePointer) wasm.loomis_free(namePointer, nameSize);
      if (sourcePointer) wasm.loomis_free(sourcePointer, sourceSize);
      return false;
    }
    if (nameBytes.length > 0) new Uint8Array(memory.buffer, namePointer, nameBytes.length).set(nameBytes);
    if (sourceBytes.length > 0) new Uint8Array(memory.buffer, sourcePointer, sourceBytes.length).set(sourceBytes);
    const result = wasm.loomis_reload_script(namePointer, nameBytes.length, sourcePointer, sourceBytes.length);
    wasm.loomis_free(namePointer, nameSize);
    wasm.loomis_free(sourcePointer, sourceSize);
    if (ready) requestFrame();
    return result !== 0;
  }

  function bytesEqual(a, b) {
    if (!a || !b || a.length !== b.length) return false;
    for (let i = 0; i < a.length; i += 1) if (a[i] !== b[i]) return false;
    return true;
  }

  function reloadWasmModel(name, sourceBytes) {
    if (!wasm) return false;
    const nameBytes = encoder.encode(name);
    const nameSize = Math.max(nameBytes.length, 1);
    const sourceSize = Math.max(sourceBytes.length, 1);
    const namePointer = wasm.loomis_alloc(nameSize);
    const sourcePointer = wasm.loomis_alloc(sourceSize);
    if (!namePointer || !sourcePointer) {
      if (namePointer) wasm.loomis_free(namePointer, nameSize);
      if (sourcePointer) wasm.loomis_free(sourcePointer, sourceSize);
      return false;
    }
    new Uint8Array(memory.buffer, namePointer, nameBytes.length).set(nameBytes);
    new Uint8Array(memory.buffer, sourcePointer, sourceBytes.length).set(sourceBytes);
    const result = wasm.loomis_reload_model_def(namePointer, nameBytes.length, sourcePointer, sourceBytes.length);
    wasm.loomis_free(namePointer, nameSize);
    wasm.loomis_free(sourcePointer, sourceSize);
    if (ready) requestFrame();
    return result !== 0;
  }

  function reloadWasmMesh(path, bytes) {
    if (!wasm) return false;
    const pathBytes = encoder.encode(path);
    const pathSize = Math.max(pathBytes.length, 1);
    const dataSize = Math.max(bytes.length, 1);
    const pathPointer = wasm.loomis_alloc(pathSize);
    const dataPointer = wasm.loomis_alloc(dataSize);
    if (!pathPointer || !dataPointer) {
      if (pathPointer) wasm.loomis_free(pathPointer, pathSize);
      if (dataPointer) wasm.loomis_free(dataPointer, dataSize);
      return false;
    }
    new Uint8Array(memory.buffer, pathPointer, pathBytes.length).set(pathBytes);
    new Uint8Array(memory.buffer, dataPointer, bytes.length).set(bytes);
    const result = wasm.loomis_reload_mesh(pathPointer, pathBytes.length, dataPointer, bytes.length);
    wasm.loomis_free(pathPointer, pathSize);
    wasm.loomis_free(dataPointer, dataSize);
    if (ready) requestFrame();
    return result !== 0;
  }

  function reloadWasmTexture(path, bytes) {
    if (!wasm) return false;
    const pathBytes = encoder.encode(path);
    const pathSize = Math.max(pathBytes.length, 1);
    const dataSize = Math.max(bytes.length, 1);
    const pathPointer = wasm.loomis_alloc(pathSize);
    const dataPointer = wasm.loomis_alloc(dataSize);
    if (!pathPointer || !dataPointer) {
      if (pathPointer) wasm.loomis_free(pathPointer, pathSize);
      if (dataPointer) wasm.loomis_free(dataPointer, dataSize);
      return false;
    }
    new Uint8Array(memory.buffer, pathPointer, pathBytes.length).set(pathBytes);
    new Uint8Array(memory.buffer, dataPointer, bytes.length).set(bytes);
    const result = wasm.loomis_reload_texture(pathPointer, pathBytes.length, dataPointer, bytes.length);
    wasm.loomis_free(pathPointer, pathSize);
    wasm.loomis_free(dataPointer, dataSize);
    if (ready) requestFrame();
    return result !== 0;
  }

  async function start() {
    const { width, height, dpr } = backingSize();
    canvas.width = width;
    canvas.height = height;

    // The single canvas WebGL2 context is shared by the Loomis scene renderer and the ECS
    // UI renderer in the engine wasm module.
    gl = canvas.getContext("webgl2", {
      alpha: false,
      antialias: !hasCoarsePointer(),
      depth: true,
      stencil: false,
      preserveDrawingBuffer: false,
      powerPreference: "high-performance",
    });
    if (!gl) {
      fatal("WebGL2 is required but this browser did not provide a context.");
      return;
    }

    try {
      const projectBase = new URL("./project/", window.location.href);
      httpProjectBase = projectBase;
      const loadToken = `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
      const [wasmResponse, fontResponse, manifestResponse] = await Promise.all([
        fetch(`./loomis_editor.wasm?v=${loadToken}`, { cache: "no-store" }),
        fetch("./LatoLatin-Regular.ttf"),
        fetch(new URL("loomis.project", projectBase), { cache: "no-store" }),
      ]);
      if (!wasmResponse.ok) throw new Error(`wasm request failed: ${wasmResponse.status}`);
      if (!fontResponse.ok) throw new Error(`font request failed: ${fontResponse.status}`);
      if (!manifestResponse.ok) throw new Error(`manifest request failed: ${manifestResponse.status}`);

      const manifestText = await manifestResponse.text();
      const manifestBytes = encoder.encode(manifestText);
      const project = parseProjectManifest(manifestText);
      if (project.scenes.length === 0) throw new Error("loomis.project declares no scenes");
      projectSoundPaths = new Map((project.sounds || []).map((sound) => [sound.name, sound.path]));
      const fetchProjectFile = async (relative) => {
        const response = await fetch(new URL(relative, projectBase), { cache: "no-store" });
        if (!response.ok) throw new Error(`project file request failed: ${relative} (${response.status})`);
        return new Uint8Array(await response.arrayBuffer());
      };
      const sceneEntries = [];
      for (const scenePath of project.scenes) {
        sceneEntries.push({ path: scenePath, bytes: await fetchProjectFile(scenePath) });
      }
      const scriptEntries = [];
      for (const script of project.scripts) {
        scriptPaths.set(script.name, script.path);
        scriptRelativePaths.set(script.name, script.path);
        let source = new Uint8Array(0);
        try {
          source = await fetchProjectFile(script.path);
        } catch {
          source = new Uint8Array(0);
        }
        scriptEntries.push({ name: script.name, path: script.path, source });
      }
      const textureEntries = [];
      for (const texture of project.textures || []) {
        let bytes = new Uint8Array(0);
        try {
          bytes = await fetchProjectFile(texture.path);
        } catch {
          bytes = new Uint8Array(0);
        }
        textureEntries.push({ name: texture.name, path: texture.path, bytes });
      }
      projectTextureEntries = textureEntries;
      const modelEntries = [];
      for (const model of project.models || []) {
        let bytes = new Uint8Array(0);
        try {
          bytes = await fetchProjectFile(model.path);
        } catch {
          bytes = new Uint8Array(0);
        }
        modelEntries.push({ name: model.name, path: model.path, bytes });
      }
      projectModelEntries = modelEntries;
      const prefabEntries = [];
      for (const prefab of project.prefabs || []) {
        let bytes = new Uint8Array(0);
        try {
          bytes = await fetchProjectFile(prefab.path);
        } catch {
          bytes = new Uint8Array(0);
        }
        prefabEntries.push({ name: prefab.name, path: prefab.path, bytes });
      }
      projectPrefabEntries = prefabEntries;
      let packBytes = new Uint8Array(0);
      const requestedPack = new URLSearchParams(window.location.search).get("pack");
      if (requestedPack) {
        try {
          packBytes = await fetchOptionalPack(new URL(requestedPack, projectBase));
        } catch {
          packBytes = new Uint8Array(0);
        }
      }
      const dataEntries = [];
      for (const entry of project.dataSchemas || []) {
        let bytes = new Uint8Array(0);
        try {
          bytes = await fetchProjectFile(entry.path);
        } catch {
          bytes = new Uint8Array(0);
        }
        dataEntries.push({ kind: 0, name: entry.name, path: entry.path, bytes });
      }
      for (const entry of project.dataTables || []) {
        let bytes = new Uint8Array(0);
        try {
          bytes = await fetchProjectFile(entry.path);
        } catch {
          bytes = new Uint8Array(0);
        }
        dataEntries.push({ kind: 1, name: entry.name, path: entry.path, bytes });
      }
      for (const entry of project.scenarios || []) {
        let bytes = new Uint8Array(0);
        try {
          bytes = await fetchProjectFile(entry.path);
        } catch {
          bytes = new Uint8Array(0);
        }
        dataEntries.push({ kind: 2, name: entry.name, path: entry.path, bytes });
      }
      for (const entry of project.animations || []) {
        let bytes = new Uint8Array(0);
        try {
          bytes = await fetchProjectFile(entry.path);
        } catch {
          bytes = new Uint8Array(0);
        }
        dataEntries.push({ kind: 3, name: entry.name, path: entry.path, bytes });
      }
      projectDataEntries = dataEntries;
      const meshEntries = [];
      for (const mesh of project.meshes || []) {
        let bytes = new Uint8Array(0);
        try {
          bytes = await fetchProjectFile(mesh.path);
        } catch {
          bytes = new Uint8Array(0);
        }
        meshEntries.push({ name: mesh.name, path: mesh.path, bytes, scale: mesh.scale, fit: mesh.fit });
      }
      projectMeshEntries = meshEntries;
      const tileEntries = [];
      for (const tile of (project.tilesets || []).concat(project.tilemaps || [])) {
        let tileBytes = new Uint8Array(0);
        try {
          tileBytes = await fetchProjectFile(tile.path);
        } catch {
          tileBytes = new Uint8Array(0);
        }
        tileEntries.push({ name: tile.name, path: tile.path, bytes: tileBytes });
      }
      const levelEntries = [];
      for (const level of project.levels || []) {
        let levelBytes = new Uint8Array(0);
        try {
          levelBytes = await fetchProjectFile(level.path);
        } catch {
          levelBytes = new Uint8Array(0);
        }
        levelEntries.push({ name: level.name, path: level.path, bytes: levelBytes });
      }
      const soundEntries = [];
      for (const sound of project.sounds || []) {
        let soundBytes = new Uint8Array(0);
        try {
          soundBytes = await fetchProjectFile(sound.path);
        } catch {
          soundBytes = new Uint8Array(0);
        }
        soundEntries.push({ name: sound.name, path: sound.path, bytes: soundBytes });
      }
      seedProjectSnapshots(scriptEntries, textureEntries, modelEntries, meshEntries, tileEntries, levelEntries, prefabEntries, dataEntries, soundEntries);
      seedProjectFileMap(manifestBytes, sceneEntries, scriptEntries, textureEntries, modelEntries, meshEntries, tileEntries, levelEntries, prefabEntries, dataEntries, soundEntries);

      if (!globalThis.LoomisLuauHost) {
        throw new Error("missing luau_host.js (shared Luau web ABI bridge)");
      }
      const luauFactory = await import(`./luau_web.mjs?v=${loadToken}`);
      luau = await luauFactory.default();
      if (
        typeof luau._loomis_luau_bridge_abi_version !== "function" ||
        luau._loomis_luau_bridge_abi_version() !== globalThis.LoomisLuauHost.EXPECTED_ABI_VERSION
      ) {
        throw new Error(
          "Incompatible luau_web.mjs (stale browser cache or mismatched build). Reload the page without cache.",
        );
      }
      luauHostPointer = globalThis.LoomisLuauHost.install({
        luau,
        getWasm: () => wasm,
        getMemory: () => memory,
      });

      try {
        const analysisFactory = await import(`./luau_analysis_web.mjs?v=${loadToken}`);
        analysis = await analysisFactory.default();
      } catch (error) {
        analysis = null;
        console.warn("[loomis] Luau analysis module unavailable", error);
      }

      const { instance } = await WebAssembly.instantiate(await wasmResponse.arrayBuffer(), {
        env: imports,
      });
      wasm = instance.exports;
      memory = wasm.memory;
      if (!memory) throw new Error("wasm module did not export memory");

      const fontBytes = new Uint8Array(await fontResponse.arrayBuffer());
      wasm.loomis_editor_preload_reset();
      {
        const manifest = allocAndSet(manifestBytes);
        const ok = wasm.loomis_editor_preload_manifest(manifest.pointer, manifestBytes.length);
        wasm.loomis_free(manifest.pointer, manifest.size);
        if (!ok) throw new Error("could not preload project manifest");
      }
      if (packBytes.length > 0) {
        const pack = allocAndSet(packBytes);
        const ok = wasm.loomis_editor_preload_pack(pack.pointer, packBytes.length);
        wasm.loomis_free(pack.pointer, pack.size);
        if (!ok) throw new Error("could not preload cooked project pack");
      }
      for (const entry of sceneEntries) {
        const pathBytes = encoder.encode(entry.path);
        const path = allocAndSet(pathBytes);
        const scene = allocAndSet(entry.bytes);
        const ok = wasm.loomis_editor_preload_scene(path.pointer, pathBytes.length, scene.pointer, entry.bytes.length);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(scene.pointer, scene.size);
        if (!ok) throw new Error(`could not preload scene ${entry.path}`);
      }
      for (const entry of scriptEntries) {
        const nameBytes = encoder.encode(entry.name);
        const pathBytes = encoder.encode(entry.path);
        const name = allocAndSet(nameBytes);
        const path = allocAndSet(pathBytes);
        const source = allocAndSet(entry.source);
        const ok = wasm.loomis_editor_preload_script(
          name.pointer, nameBytes.length,
          path.pointer, pathBytes.length,
          source.pointer, entry.source.length,
        );
        wasm.loomis_free(name.pointer, name.size);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(source.pointer, source.size);
        if (!ok) throw new Error(`could not preload script ${entry.name}`);
      }
      for (const entry of textureEntries) {
        const nameBytes = encoder.encode(entry.name);
        const pathBytes = encoder.encode(entry.path);
        const name = allocAndSet(nameBytes);
        const path = allocAndSet(pathBytes);
        const bytes = allocAndSet(entry.bytes);
        const ok = wasm.loomis_editor_preload_texture(
          name.pointer, nameBytes.length,
          path.pointer, pathBytes.length,
          bytes.pointer, entry.bytes.length,
        );
        wasm.loomis_free(name.pointer, name.size);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(bytes.pointer, bytes.size);
        if (!ok) throw new Error(`could not preload texture ${entry.name}`);
      }
      for (const entry of modelEntries) {
        const nameBytes = encoder.encode(entry.name);
        const pathBytes = encoder.encode(entry.path);
        const name = allocAndSet(nameBytes);
        const path = allocAndSet(pathBytes);
        const bytes = allocAndSet(entry.bytes);
        const ok = wasm.loomis_editor_preload_model(
          name.pointer, nameBytes.length,
          path.pointer, pathBytes.length,
          bytes.pointer, entry.bytes.length,
        );
        wasm.loomis_free(name.pointer, name.size);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(bytes.pointer, bytes.size);
        if (!ok) throw new Error(`could not preload model definition ${entry.name}`);
      }
      for (const entry of meshEntries) {
        const nameBytes = encoder.encode(entry.name);
        const pathBytes = encoder.encode(entry.path);
        const name = allocAndSet(nameBytes);
        const path = allocAndSet(pathBytes);
        const bytes = allocAndSet(entry.bytes);
        const ok = wasm.loomis_editor_preload_mesh(
          name.pointer, nameBytes.length,
          path.pointer, pathBytes.length,
          bytes.pointer, entry.bytes.length,
          entry.scale, entry.fit || 0,
        );
        wasm.loomis_free(name.pointer, name.size);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(bytes.pointer, bytes.size);
        if (!ok) throw new Error(`could not preload mesh ${entry.name}`);
      }
      for (const entry of tileEntries) {
        const nameBytes = encoder.encode(entry.name);
        const pathBytes = encoder.encode(entry.path);
        const name = allocAndSet(nameBytes);
        const path = allocAndSet(pathBytes);
        const bytes = allocAndSet(entry.bytes);
        const ok = wasm.loomis_editor_preload_tile(
          name.pointer, nameBytes.length,
          path.pointer, pathBytes.length,
          bytes.pointer, entry.bytes.length,
        );
        wasm.loomis_free(name.pointer, name.size);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(bytes.pointer, bytes.size);
        if (!ok) throw new Error(`could not preload tile ${entry.name}`);
      }
      for (const entry of levelEntries) {
        const nameBytes = encoder.encode(entry.name);
        const pathBytes = encoder.encode(entry.path);
        const name = allocAndSet(nameBytes);
        const path = allocAndSet(pathBytes);
        const bytes = allocAndSet(entry.bytes);
        const ok = wasm.loomis_editor_preload_level(
          name.pointer, nameBytes.length,
          path.pointer, pathBytes.length,
          bytes.pointer, entry.bytes.length,
        );
        wasm.loomis_free(name.pointer, name.size);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(bytes.pointer, bytes.size);
        if (!ok) throw new Error(`could not preload level ${entry.name}`);
      }
      for (const entry of prefabEntries) {
        const nameBytes = encoder.encode(entry.name);
        const pathBytes = encoder.encode(entry.path);
        const name = allocAndSet(nameBytes);
        const path = allocAndSet(pathBytes);
        const bytes = allocAndSet(entry.bytes);
        const ok = wasm.loomis_editor_preload_prefab(
          name.pointer, nameBytes.length,
          path.pointer, pathBytes.length,
          bytes.pointer, entry.bytes.length,
        );
        wasm.loomis_free(name.pointer, name.size);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(bytes.pointer, bytes.size);
        if (!ok) throw new Error(`could not preload prefab ${entry.name}`);
      }
      for (const entry of dataEntries) {
        const nameBytes = encoder.encode(entry.name);
        const pathBytes = encoder.encode(entry.path);
        const name = allocAndSet(nameBytes);
        const path = allocAndSet(pathBytes);
        const bytes = allocAndSet(entry.bytes);
        const ok = wasm.loomis_editor_preload_data(
          entry.kind,
          name.pointer, nameBytes.length,
          path.pointer, pathBytes.length,
          bytes.pointer, entry.bytes.length,
        );
        wasm.loomis_free(name.pointer, name.size);
        wasm.loomis_free(path.pointer, path.size);
        wasm.loomis_free(bytes.pointer, bytes.size);
        if (!ok) throw new Error(`could not preload data file ${entry.name}`);
      }
      wasm.loomis_editor_set_dp_ratio(dpr);
      const font = allocAndSet(fontBytes);
      let ok = 0;
      try {
        ok = wasm.loomis_editor_init(width, height, font.pointer, fontBytes.length);
      } finally {
        wasm.loomis_free(font.pointer, font.size);
      }
      if (!ok) {
        const message = readEngineString(
          wasm.loomis_editor_error_pointer(),
          wasm.loomis_editor_error_length(),
        );
        throw new Error(`editor init failed: ${message || "unknown error"}`);
      }

      ready = true;
      const coarse = window.matchMedia && window.matchMedia("(pointer: coarse)").matches;
      wasm.loomis_editor_set_coarse_pointer(coarse ? 1 : 0);
      watchDpr();
      canvas.focus();
      if (playerMode) {
        if (typeof wasm.loomis_editor_start_player !== "function") {
          throw new Error("this wasm build does not expose the standalone player entry");
        }
        if (!wasm.loomis_editor_start_player()) {
          const message = readEngineString(
            wasm.loomis_editor_error_pointer(),
            wasm.loomis_editor_error_length(),
          );
          throw new Error(`player start failed: ${message || "unknown error"}`);
        }
        hostReadyMs = hostTimingNow() - hostBootStartTime;
        if (profileMode && profileElement) profileElement.setAttribute("data-active", "1");
        requestFrame();
      } else {
        startProjectWatchers();
        if (typeof wasm.loomis_editor_show_project_menu === "function") {
          wasm.loomis_editor_show_project_menu();
          requestFrame();
          void (async () => {
            const record = await readStoredProjectSnapshot();
            projectMenuState.storedProject = record;
            setProjectMenuContinueSafe(Boolean(record), (record && record.name) || "");
            if (record) {
              setProjectMenuStatusSafe("Continue your last project or choose an option.");
            } else {
              setProjectMenuStatusSafe("Choose a project to begin.");
            }
          })();
        }
        requestFrame();
      }
    } catch (error) {
      fatal(error instanceof Error ? error.stack || error.message : String(error));
    }
  }

  function readEngineStringAt(pointer, length) {
    if (!pointer || !length) return "";
    return decoder.decode(new Uint8Array(memory.buffer, pointer, length));
  }

  window.__loomisEditor = {
    get frames() {
      return frames;
    },
    resetFrameStats() {
      frameTimeSamples = [];
      frameTimeTotalMs = 0;
      frameTimeCount = 0;
      return true;
    },
    get supportsDirectoryPicker() {
      return "showDirectoryPicker" in window && Boolean(window.isSecureContext);
    },
    connectDirectoryHandle(handle) {
      return connectProjectDirectory(handle);
    },
    rect(id) {
      if (!ready || !wasm) return null;
      const encoded = encoder.encode(id);
      const idPointer = wasm.loomis_alloc(Math.max(encoded.length, 1));
      const outPointer = wasm.loomis_alloc(16);
      if (!idPointer || !outPointer) {
        if (idPointer) wasm.loomis_free(idPointer, Math.max(encoded.length, 1));
        if (outPointer) wasm.loomis_free(outPointer, 16);
        return null;
      }
      try {
        if (encoded.length > 0) new Uint8Array(memory.buffer, idPointer, encoded.length).set(encoded);
        const ok = wasm.loomis_editor_debug_ui_rect(idPointer, encoded.length, outPointer);
        if (!ok) return null;
        const values = new Int32Array(memory.buffer, outPointer, 4);
        return {
          x: values[0],
          y: values[1],
          width: values[2],
          height: values[3],
          cx: values[0] + values[2] / 2,
          cy: values[1] + values[3] / 2,
        };
      } finally {
        wasm.loomis_free(idPointer, Math.max(encoded.length, 1));
        wasm.loomis_free(outPointer, 16);
      }
    },
    scrollIntoView(id) {
      if (!ready || !wasm) return false;
      const encoded = encoder.encode(id);
      const idPointer = wasm.loomis_alloc(Math.max(encoded.length, 1));
      if (!idPointer) return false;
      try {
        if (encoded.length > 0) new Uint8Array(memory.buffer, idPointer, encoded.length).set(encoded);
        return wasm.loomis_editor_scroll_ui_element_into_view(idPointer, encoded.length) !== 0;
      } finally {
        wasm.loomis_free(idPointer, Math.max(encoded.length, 1));
      }
    },
    state() {
      if (!ready) return null;
      const name = readEngineStringAt(
        wasm.loomis_editor_debug_selected_name_pointer(),
        wasm.loomis_editor_debug_selected_name_length(),
      );
      const statusText = readEngineStringAt(
        wasm.loomis_editor_debug_status_pointer(),
        wasm.loomis_editor_debug_status_length(),
      );
      const profilerText = readEngineStringAt(
        wasm.loomis_editor_debug_profiler_pointer(),
        wasm.loomis_editor_debug_profiler_length(),
      );
      const scriptCount = wasm.loomis_editor_debug_script_count();
      const scriptInfos = [];
      for (let index = 0; index < scriptCount; index += 1) {
        const diagnostic = readEngineStringAt(
          wasm.loomis_editor_debug_script_diagnostic_pointer(index),
          wasm.loomis_editor_debug_script_diagnostic_length(index),
        );
        scriptInfos.push({
          ok: wasm.loomis_editor_debug_script_ok(index) !== 0,
          diagnostic,
        });
      }
      return {
        nodes: wasm.loomis_editor_debug_node_count(),
        selected: wasm.loomis_editor_debug_selected_index(),
        name,
        gizmo: wasm.loomis_editor_debug_gizmo(),
        playing: wasm.loomis_editor_debug_playing() !== 0,
        paused: wasm.loomis_editor_debug_play_paused() !== 0,
        timeScale: wasm.loomis_editor_debug_play_time_scale(),
        simElapsed: wasm.loomis_editor_debug_play_sim_elapsed(),
        playRunning: wasm.loomis_editor_debug_play_running() !== 0,
        dirty: wasm.loomis_editor_debug_dirty() !== 0,
        mobile: wasm.loomis_editor_debug_mobile() !== 0,
        drawer: wasm.loomis_editor_debug_drawer_open() !== 0,
        selectedX: wasm.loomis_editor_debug_selected_x(),
        canUndo: wasm.loomis_editor_debug_can_undo() !== 0,
        meshesDrawn: wasm.loomis_editor_debug_meshes_drawn(),
        status: statusText,
        profiler: profilerText,
        scenes: wasm.loomis_editor_debug_scene_count(),
        activeScene: wasm.loomis_editor_debug_active_scene(),
        scripts: scriptCount,
        selectedScript: wasm.loomis_editor_debug_selected_script(),
        scriptInfos,
        scriptInstances: wasm.loomis_editor_debug_script_instances(),
        cameraEyeX: wasm.loomis_editor_debug_camera_eye_x(),
        cameraTargetX: wasm.loomis_editor_debug_camera_target_x(),
        camera2dCenterX: wasm.loomis_editor_debug_camera_2d_center_x(),
        camera2dCenterY: wasm.loomis_editor_debug_camera_2d_center_y(),
        camera2dHalfHeight: wasm.loomis_editor_debug_camera_2d_half_height(),
        gizmoAxis: wasm.loomis_editor_debug_gizmo_axis(),
        selectedScaleX: wasm.loomis_editor_debug_selected_scale_x(),
        selectedYaw: wasm.loomis_editor_debug_selected_yaw(),
        selectedModelWidth: wasm.loomis_editor_debug_selected_model_width(),
        selectedModelOverrides: wasm.loomis_editor_debug_selected_model_override_count(),
        selectedModelRemoved: wasm.loomis_editor_debug_selected_model_removed() !== 0,
        terrainChunks: wasm.loomis_editor_debug_terrain_chunks_drawn(),
        terrainResident: wasm.loomis_editor_debug_terrain_chunks_resident(),
        terrainTriangles: wasm.loomis_editor_debug_terrain_triangles(),
        terrainLods: [
          wasm.loomis_editor_debug_terrain_lod(0),
          wasm.loomis_editor_debug_terrain_lod(1),
          wasm.loomis_editor_debug_terrain_lod(2),
        ],
        terrainResidentLods: [
          wasm.loomis_editor_debug_terrain_resident_lod(0),
          wasm.loomis_editor_debug_terrain_resident_lod(1),
          wasm.loomis_editor_debug_terrain_resident_lod(2),
        ],
        terrainBuilds: wasm.loomis_editor_debug_terrain_mesh_builds(),
        terrainBusy: wasm.loomis_editor_debug_terrain_busy() !== 0,
        sdfChunks: wasm.loomis_editor_debug_sdf_chunks_drawn(),
        sdfResident: wasm.loomis_editor_debug_sdf_chunks_resident(),
        sdfTriangles: wasm.loomis_editor_debug_sdf_triangles(),
        sdfResidentLods: [
          wasm.loomis_editor_debug_sdf_resident_lod(0),
          wasm.loomis_editor_debug_sdf_resident_lod(1),
          wasm.loomis_editor_debug_sdf_resident_lod(2),
        ],
        sdfBuilds: wasm.loomis_editor_debug_sdf_mesh_builds(),
        sdfBusy: wasm.loomis_editor_debug_sdf_busy() !== 0,
        voxelChunks: wasm.loomis_editor_debug_voxel_chunks_drawn(),
        voxelResident: wasm.loomis_editor_debug_voxel_chunks_resident(),
        voxelTriangles: wasm.loomis_editor_debug_voxel_triangles(),
        voxelResidentLods: [
          wasm.loomis_editor_debug_voxel_resident_lod(0),
          wasm.loomis_editor_debug_voxel_resident_lod(1),
          wasm.loomis_editor_debug_voxel_resident_lod(2),
        ],
        voxelBuilds: wasm.loomis_editor_debug_voxel_mesh_builds(),
        voxelBusy: wasm.loomis_editor_debug_voxel_busy() !== 0,
        textInputActive: wasm.loomis_editor_debug_text_input_active() !== 0,
        playerMode: typeof wasm.loomis_editor_debug_player_mode === "function"
          ? wasm.loomis_editor_debug_player_mode() !== 0
          : false,
        wasmMemoryBytes: memory ? memory.buffer.byteLength : 0,
        frameAvgMs: frameStats().avgMs,
        frameP95Ms: frameStats().p95Ms,
        frameMaxMs: frameStats().maxMs,
        frameSamples: frameStats().samples,
        frameTimeTotalMs,
        frameTimeCount,
        dpr: currentDpr(),
        folder: projectDirectoryName,
      };
    },
    textInputActive() {
      if (!ready || !wasm) return false;
      return wasm.loomis_editor_debug_text_input_active() !== 0;
    },
    textInputValue() {
      if (!ready || !wasm) return "";
      const capacity = 1024;
      const pointer = wasm.loomis_alloc(capacity);
      if (!pointer) return "";
      try {
        const length = wasm.loomis_editor_text_input_value_copy(pointer, capacity);
        if (!length) return "";
        const bytesCopy = new Uint8Array(memory.buffer, pointer, length).slice();
        return decoder.decode(bytesCopy);
      } finally {
        wasm.loomis_free(pointer, capacity);
      }
    },
    addNodes(count) {
      if (!ready || !wasm) return 0;
      const added = wasm.loomis_editor_debug_add_nodes(count);
      requestFrame();
      return added;
    },
    modelParam(index) {
      if (!ready || !wasm) return 0;
      return wasm.loomis_editor_debug_selected_model_param(index);
    },
    childCount(id) {
      if (!ready || !wasm) return 0;
      const encoded = encoder.encode(id);
      const size = Math.max(encoded.length, 1);
      const pointer = wasm.loomis_alloc(size);
      if (!pointer) return 0;
      try {
        if (encoded.length > 0) new Uint8Array(memory.buffer, pointer, encoded.length).set(encoded);
        return wasm.loomis_editor_debug_child_count(pointer, encoded.length);
      } finally {
        wasm.loomis_free(pointer, size);
      }
    },
    importProjectFiles(entries) {
      const map = new Map();
      for (const [path, data] of Object.entries(entries || {})) {
        if (typeof data === "string") map.set(path, encoder.encode(data));
        else if (data instanceof Uint8Array) map.set(path, data);
        else map.set(path, new Uint8Array(data));
      }
      return importProjectFileMap(map).catch((error) => {
        console.error("[loomis] import project files failed", error);
        return false;
      });
    },
    openFallbackProject() {
      return tryLoadFallbackProject();
    },
    gizmoArm(axis) {
      if (!ready) return null;
      const pointer = wasm.loomis_alloc(16);
      if (!pointer) return null;
      try {
        if (!wasm.loomis_editor_debug_gizmo_arm(axis, pointer)) return null;
        return Array.from(new Float32Array(memory.buffer, pointer, 4));
      } finally {
        wasm.loomis_free(pointer, 16);
      }
    },
    gizmoRing(axis) {
      if (!ready) return null;
      const pointer = wasm.loomis_alloc(16);
      if (!pointer) return null;
      try {
        if (!wasm.loomis_editor_debug_gizmo_ring(axis, pointer)) return null;
        return Array.from(new Float32Array(memory.buffer, pointer, 4));
      } finally {
        wasm.loomis_free(pointer, 16);
      }
    },
    playEntityY(name) {
      if (!ready) return null;
      const bytes = encoder.encode(name);
      const pointer = wasm.loomis_alloc(Math.max(bytes.length, 1));
      if (!pointer) return null;
      new Uint8Array(memory.buffer, pointer, bytes.length).set(bytes);
      const value = wasm.loomis_editor_debug_play_entity_y(pointer, bytes.length);
      wasm.loomis_free(pointer, Math.max(bytes.length, 1));
      return value;
    },
    playEntity(name) {
      if (!ready || !wasm) return null;
      const bytes = encoder.encode(name);
      const pointer = wasm.loomis_alloc(Math.max(bytes.length, 1));
      if (!pointer) return null;
      try {
        new Uint8Array(memory.buffer, pointer, bytes.length).set(bytes);
        const x = typeof wasm.loomis_editor_debug_play_entity_x === "function"
          ? wasm.loomis_editor_debug_play_entity_x(pointer, bytes.length)
          : NaN;
        const y = wasm.loomis_editor_debug_play_entity_y(pointer, bytes.length);
        return { x, y };
      } finally {
        wasm.loomis_free(pointer, Math.max(bytes.length, 1));
      }
    },
    playLogs() {
      if (!ready || !wasm || typeof wasm.loomis_editor_debug_play_log_count !== "function") return [];
      const count = wasm.loomis_editor_debug_play_log_count();
      const logs = [];
      for (let index = 0; index < count; index += 1) {
        const pointer = wasm.loomis_editor_debug_play_log_pointer(index);
        const length = wasm.loomis_editor_debug_play_log_length(index);
        logs.push(pointer && length ? readEngineString(pointer, length) : "");
      }
      return logs;
    },
    setAgentRelayState(state) {
      if (!ready || !wasm || typeof wasm.loomis_editor_set_agent_relay !== "function") return false;
      const codes = { connecting: 1, connected: 2, reconnecting: 3, rejected: 4, unavailable: 5 };
      const code = codes[state];
      if (code === undefined) return false;
      wasm.loomis_editor_set_agent_relay(code);
      requestFrame();
      return true;
    },
    captureView(options = {}) {
      return new Promise((resolve, reject) => {
        if (!ready || !wasm) {
          reject(new Error("Editor is still starting"));
          return;
        }
        pendingCaptures.push({ options, resolve, reject });
        requestFrame();
      });
    },
    agentRequest(payload) {
      if (!ready || !wasm || typeof wasm.loomis_editor_agent_request !== "function") {
        return JSON.stringify({
          api_version: 1,
          ok: false,
          error: { code: "unavailable", message: "Editor is still starting" },
        });
      }
      const bytes = encoder.encode(String(payload));
      const requestPointer = wasm.loomis_alloc(Math.max(bytes.length, 1));
      if (!requestPointer) {
        return JSON.stringify({
          api_version: 1,
          ok: false,
          error: { code: "internal", message: "Editor could not allocate a request buffer" },
        });
      }
      try {
        if (bytes.length > 0) new Uint8Array(memory.buffer, requestPointer, bytes.length).set(bytes);
        if (!wasm.loomis_editor_agent_request(requestPointer, bytes.length)) {
          return JSON.stringify({
            api_version: 1,
            ok: false,
            error: { code: "internal", message: "Editor could not handle the request" },
          });
        }
        // External requests can arrive while the event-driven editor is idle. Schedule the
        // same frame a user edit would, so committed changes and the relay indicator repaint.
        requestFrame();
        const responsePointer = wasm.loomis_editor_agent_response_pointer();
        const responseLength = wasm.loomis_editor_agent_response_length();
        if (!responsePointer || !responseLength) {
          return JSON.stringify({
            api_version: 1,
            ok: false,
            error: { code: "internal", message: "Editor returned an empty response" },
          });
        }
        return decoder.decode(new Uint8Array(memory.buffer, responsePointer, responseLength));
      } finally {
        wasm.loomis_free(requestPointer, Math.max(bytes.length, 1));
      }
    },
  };

  start();
})();
