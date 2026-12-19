// Minimal browser host for the RmlUi retained-UI spike.
//
// This file only supplies the canvas, WebGL2 (through the Emscripten-built RmlUi module), input
// translation, and rAF scheduling. There is no DOM widget layer. Frames are requested only when
// the facade receives input or a resize, so an idle editor does not redraw continuously.

const canvas = document.getElementById("canvas");
const status = document.getElementById("status");

let module = null;
let ready = false;
let scheduled = false;
let frames = 0;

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
const KEY_LETTER_BASE = 32;

function fatal(message) {
  status.textContent = message;
  console.error(message);
}

function markDirty() {
  if (!ready || scheduled) return;
  scheduled = true;
  requestAnimationFrame(frame);
}

function frame() {
  scheduled = false;
  if (!ready) return;
  if (module._loomis_ui_frame()) {
    frames += 1;
  }
}

function cssSize() {
  return {
    width: Math.max(1, Math.round(canvas.clientWidth || 1100)),
    height: Math.max(1, Math.round(canvas.clientHeight || 700)),
  };
}

function resize() {
  const { width, height } = cssSize();
  if (canvas.width !== width) canvas.width = width;
  if (canvas.height !== height) canvas.height = height;
  if (!ready) return;
  module._loomis_ui_resize(width, height);
  markDirty();
}

function canvasPoint(event) {
  const rect = canvas.getBoundingClientRect();
  const x = ((event.clientX - rect.left) / Math.max(rect.width, 1)) * canvas.width;
  const y = ((event.clientY - rect.top) / Math.max(rect.height, 1)) * canvas.height;
  return { x, y };
}

function mapButton(button) {
  if (button === 0) return 0;
  if (button === 1) return 2;
  if (button === 2) return 1;
  return -1;
}

function mapModifiers(event) {
  return (
    (event.ctrlKey ? 1 : 0) |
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
  if (key.length === 1) {
    const upper = key.toUpperCase();
    if (upper >= "A" && upper <= "Z") {
      return KEY_LETTER_BASE + (upper.charCodeAt(0) - 65);
    }
  }
  return 0;
}

window.addEventListener("pointermove", (event) => {
  if (!ready) return;
  const p = canvasPoint(event);
  module._loomis_ui_pointer_move(p.x, p.y);
  markDirty();
});

canvas.addEventListener("pointerdown", (event) => {
  if (!ready) return;
  event.preventDefault();
  canvas.focus();
  const p = canvasPoint(event);
  const button = mapButton(event.button);
  if (button >= 0) module._loomis_ui_pointer_down(p.x, p.y, button);
  markDirty();
});

window.addEventListener("pointerup", (event) => {
  if (!ready) return;
  const p = canvasPoint(event);
  const button = mapButton(event.button);
  if (button >= 0) module._loomis_ui_pointer_up(p.x, p.y, button);
  markDirty();
});

canvas.addEventListener("pointerleave", () => {
  if (!ready) return;
  module._loomis_ui_pointer_leave();
  markDirty();
});

canvas.addEventListener(
  "wheel",
  (event) => {
    if (!ready) return;
    event.preventDefault();
    module._loomis_ui_wheel(event.deltaX, event.deltaY);
    markDirty();
  },
  { passive: false },
);

window.addEventListener("keydown", (event) => {
  if (!ready) return;
  if (event.isComposing) return;
  const key = mapKey(event);
  const modifiers = mapModifiers(event);
  const printable =
    event.key.length === 1 && !event.ctrlKey && !event.metaKey && !event.altKey;

  if (key !== 0 && !printable) {
    event.preventDefault();
    module._loomis_ui_key_down(key, modifiers);
    markDirty();
  } else if (printable) {
    event.preventDefault();
    const codepoint = event.key.codePointAt(0);
    if (codepoint !== undefined) module._loomis_ui_text_input_codepoint(codepoint);
    markDirty();
  }
});

window.addEventListener("keyup", (event) => {
  if (!ready) return;
  const key = mapKey(event);
  if (key !== 0) {
    module._loomis_ui_key_up(key, mapModifiers(event));
    markDirty();
  }
});

window.addEventListener("blur", () => {
  // Nothing persistent to release: the facade holds focus in its own retained tree.
});

window.addEventListener("resize", resize);

async function start() {
  const { width, height } = cssSize();
  canvas.width = width;
  canvas.height = height;
  try {
    const [factory, fontResponse] = await Promise.all([
      import("./rmlui_web.mjs"),
      fetch("./LatoLatin-Regular.ttf"),
    ]);
    if (!fontResponse.ok) throw new Error(`font request failed: ${fontResponse.status}`);
    const fontBytes = new Uint8Array(await fontResponse.arrayBuffer());
    // Emscripten creates the WebGL2 context on this canvas from the facade.
    module = await factory.default({ canvas });
    const fontPointer = module._malloc(fontBytes.length);
    if (!fontPointer) throw new Error("could not allocate font buffer");
    new Uint8Array(module.HEAPU8.buffer, fontPointer, fontBytes.length).set(fontBytes);
    const ok = module._loomis_ui_init_memory(width, height, fontPointer, fontBytes.length);
    module._free(fontPointer);
    if (!ok) throw new Error("RmlUi facade initialisation failed");
    ready = true;
    const coarse = window.matchMedia && window.matchMedia("(pointer: coarse)").matches;
    module._loomis_ui_set_coarse_pointer(coarse ? 1 : 0);
    canvas.focus();
    markDirty();
  } catch (error) {
    fatal(error instanceof Error ? error.message : String(error));
    return;
  }
}

window.__loomisUi = {
  get frames() {
    return frames;
  },
  state() {
    if (!ready) return null;
    const namePointer = module._loomis_ui_selected_name();
    return {
      selected: module._loomis_ui_selected_index(),
      name: module.UTF8ToString(namePointer),
      gizmo: module._loomis_ui_gizmo_mode(),
      mobile: module._loomis_ui_is_mobile() !== 0,
      drawer: module._loomis_ui_drawer_open() !== 0,
      playing: module._loomis_ui_is_playing() !== 0,
    };
  },
};

start();
