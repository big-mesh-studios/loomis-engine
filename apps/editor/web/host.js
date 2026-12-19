// Minimal browser host for the Loomis editor.
//
// This file owns only platform plumbing: one canvas WebGL2 context, the engine RHI's
// `loomis_gl_*` imports, lightweight forwarding of the retained RmlUi facade ABI into the
// Emscripten UI module on that same WebGL2 context, and event-driven rAF scheduling. All
// editor policy, document ownership, commands, undo history, and scene rendering live in
// the Zig runtime; all retained chrome lives in RmlUi.

(() => {
  "use strict";

  const canvas = document.getElementById("canvas");
  const status = document.getElementById("status");
  const decoder = new TextDecoder();

  let gl = null;
  let rml = null;
  let wasm = null;
  let memory = null;
  let ready = false;
  let scheduled = false;
  let frames = 0;
  let lastFrameTime = 0;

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

  const shaders = new Map();
  const programs = new Map();
  const vertexArrays = new Map();
  const buffers = new Map();
  const textures = new Map();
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

  function copyToRml(pointer, length) {
    if (!rml || !length) return 0;
    const buffer = rml._malloc(length);
    if (!buffer) return 0;
    rml.HEAPU8.set(bytes(pointer, length), buffer);
    return buffer;
  }

  function freeRml(pointer) {
    if (pointer) rml._free(pointer);
  }

  function withRmlString(pointer, length, call) {
    const buffer = copyToRml(pointer, length);
    try {
      return call(buffer, length);
    } finally {
      freeRml(buffer);
    }
  }

  function shaderLog(shader) {
    return gl.getShaderInfoLog(shader) || "(no shader info log)";
  }

  function programLog(program) {
    return gl.getProgramInfoLog(program) || "(no program info log)";
  }

  // Engine RHI imports plus RmlUi facade forwarding. The facade accepts (pointer, length)
  // strings; crossing between the two wasm memories copies exact bytes only.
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

    loomis_gl_bind_vertex_array(handle) {
      gl.bindVertexArray(get(vertexArrays, handle, "vertex array"));
    },

    loomis_gl_create_buffer() {
      const buffer = gl.createBuffer();
      if (!buffer) throw new Error("could not create buffer");
      return own(buffers, buffer);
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

    loomis_gl_texture_nearest_clamp() {
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    },

    loomis_gl_active_texture_zero() {
      gl.activeTexture(gl.TEXTURE0);
    },

    loomis_gl_enable_blend() {
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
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

    // ---- Retained RmlUi facade forwarding ----

    loomis_ui_init_memory(width, height, fontPointer, fontLength) {
      const fontInUi = copyToRml(fontPointer, fontLength);
      try {
        return rml._loomis_ui_init_memory(width, height, fontInUi, fontLength);
      } finally {
        freeRml(fontInUi);
      }
    },

    loomis_ui_shutdown() {
      if (rml) rml._loomis_ui_shutdown();
    },

    loomis_ui_resize(width, height) {
      rml._loomis_ui_resize(width, height);
    },

    loomis_ui_is_dirty() {
      return rml._loomis_ui_is_dirty();
    },

    loomis_ui_invalidate() {
      rml._loomis_ui_invalidate();
    },

    loomis_ui_frame() {
      return rml._loomis_ui_frame();
    },

    loomis_ui_pointer_move(x, y) {
      rml._loomis_ui_pointer_move(x, y);
    },

    loomis_ui_pointer_down(x, y, button) {
      rml._loomis_ui_pointer_down(x, y, button);
    },

    loomis_ui_pointer_up(x, y, button) {
      rml._loomis_ui_pointer_up(x, y, button);
    },

    loomis_ui_pointer_leave() {
      rml._loomis_ui_pointer_leave();
    },

    loomis_ui_wheel(dx, dy) {
      rml._loomis_ui_wheel(dx, dy);
    },

    loomis_ui_key_down(key, modifiers) {
      rml._loomis_ui_key_down(key, modifiers);
    },

    loomis_ui_key_up(key, modifiers) {
      rml._loomis_ui_key_up(key, modifiers);
    },

    loomis_ui_text_input_codepoint(codepoint) {
      rml._loomis_ui_text_input_codepoint(codepoint);
    },

    loomis_ui_set_header(projectPointer, projectLength, scenePointer, sceneLength, playing, dirty, canUndo, canRedo) {
      const project = copyToRml(projectPointer, projectLength);
      const scene = copyToRml(scenePointer, sceneLength);
      try {
        rml._loomis_ui_set_header(project, projectLength, scene, sceneLength, playing, dirty, canUndo, canRedo);
      } finally {
        freeRml(project);
        freeRml(scene);
      }
    },

    loomis_ui_set_status(pointer, length) {
      withRmlString(pointer, length, (buffer, len) => rml._loomis_ui_set_status(buffer, len));
    },

    loomis_ui_set_layout(tool, gizmo, panel, mobilePanel, drawerOpen, mobile) {
      rml._loomis_ui_set_layout(tool, gizmo, panel, mobilePanel, drawerOpen, mobile);
    },

    loomis_ui_clear_nodes() {
      rml._loomis_ui_clear_nodes();
    },

    loomis_ui_add_node(pointer, length, kind, depth, selected) {
      withRmlString(pointer, length, (buffer, len) => rml._loomis_ui_add_node(buffer, len, kind, depth, selected));
    },

    loomis_ui_commit_nodes() {
      rml._loomis_ui_commit_nodes();
    },

    loomis_ui_set_selection(namePointer, nameLength, x, y, z, yaw, sx, sy, sz, visible, scriptPointer, scriptLength) {
      const name = copyToRml(namePointer, nameLength);
      const script = copyToRml(scriptPointer, scriptLength);
      try {
        rml._loomis_ui_set_selection(name, nameLength, x, y, z, yaw, sx, sy, sz, visible, script, scriptLength);
      } finally {
        freeRml(name);
        freeRml(script);
      }
    },

    loomis_ui_set_reference(pointer, length, opacity, visible) {
      withRmlString(pointer, length, (buffer, len) => rml._loomis_ui_set_reference(buffer, len, opacity, visible));
    },

    loomis_ui_viewport_rect(outX, outY, outWidth, outHeight) {
      const buffer = rml._malloc(16);
      try {
        rml._loomis_ui_viewport_rect(buffer, buffer + 4, buffer + 8, buffer + 12);
        const values = new Int32Array(rml.HEAP32.buffer, buffer, 4);
        new Int32Array(memory.buffer, outX, 1)[0] = values[0];
        new Int32Array(memory.buffer, outY, 1)[0] = values[1];
        new Int32Array(memory.buffer, outWidth, 1)[0] = values[2];
        new Int32Array(memory.buffer, outHeight, 1)[0] = values[3];
      } finally {
        rml._free(buffer);
      }
    },

    loomis_ui_poll_command() {
      return rml._loomis_ui_poll_command();
    },

    loomis_ui_command_index() {
      return rml._loomis_ui_command_index();
    },

    loomis_ui_command_flag() {
      return rml._loomis_ui_command_flag();
    },

    loomis_ui_command_value(index) {
      return rml._loomis_ui_command_value(index);
    },

    loomis_ui_command_text_copy(out, capacity) {
      if (!out || capacity <= 0) return 0;
      const buffer = rml._malloc(capacity);
      try {
        const length = rml._loomis_ui_command_text_copy(buffer, capacity);
        if (length > 0) {
          new Uint8Array(memory.buffer, out, length).set(
            new Uint8Array(rml.HEAPU8.buffer, buffer, length),
          );
        }
        return length;
      } finally {
        rml._free(buffer);
      }
    },
  };

  function cssSize() {
    return {
      width: Math.max(1, Math.round(canvas.clientWidth || 1280)),
      height: Math.max(1, Math.round(canvas.clientHeight || 800)),
    };
  }

  function requestFrame() {
    if (!ready || scheduled) return;
    scheduled = true;
    requestAnimationFrame(frame);
  }

  function frame(now) {
    scheduled = false;
    if (!ready) return;
    if (!lastFrameTime) lastFrameTime = now;
    const deltaSeconds = Math.min(Math.max((now - lastFrameTime) / 1000, 0), 0.05);
    lastFrameTime = now;
    const playing = wasm.loomis_editor_frame(deltaSeconds) !== 0;
    frames += 1;
    if (playing || wasm.loomis_editor_needs_redraw() !== 0) requestFrame();
  }

  function resize() {
    if (!ready) return;
    const { width, height } = cssSize();
    if (canvas.width !== width) canvas.width = width;
    if (canvas.height !== height) canvas.height = height;
    wasm.loomis_editor_resize(width, height);
    const coarse = window.matchMedia && window.matchMedia("(pointer: coarse)").matches;
    wasm.loomis_editor_set_coarse_pointer(coarse ? 1 : 0);
    requestFrame();
  }

  function canvasPoint(event) {
    const rect = canvas.getBoundingClientRect();
    return {
      x: ((event.clientX - rect.left) / Math.max(rect.width, 1)) * canvas.width,
      y: ((event.clientY - rect.top) / Math.max(rect.height, 1)) * canvas.height,
    };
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
    wasm.loomis_editor_pointer_move(p.x, p.y);
    requestFrame();
  });

  canvas.addEventListener("pointerdown", (event) => {
    if (!ready) return;
    event.preventDefault();
    canvas.focus();
    const p = canvasPoint(event);
    const button = mapButton(event.button);
    if (button >= 0) wasm.loomis_editor_pointer_down(p.x, p.y, button);
    requestFrame();
  });

  window.addEventListener("pointerup", (event) => {
    if (!ready) return;
    const p = canvasPoint(event);
    const button = mapButton(event.button);
    if (button >= 0) wasm.loomis_editor_pointer_up(p.x, p.y, button);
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
      wasm.loomis_editor_wheel(event.deltaX, event.deltaY);
      requestFrame();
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
      wasm.loomis_editor_key_down(key, modifiers);
      requestFrame();
    } else if (printable) {
      event.preventDefault();
      const codepoint = event.key.codePointAt(0);
      if (codepoint !== undefined) wasm.loomis_editor_text_input_codepoint(codepoint);
      requestFrame();
    }
  });

  window.addEventListener("keyup", (event) => {
    if (!ready) return;
    const key = mapKey(event);
    if (key !== 0) {
      wasm.loomis_editor_key_up(key, mapModifiers(event));
      requestFrame();
    }
  });

  window.addEventListener("resize", resize);
  if ("ResizeObserver" in window) new ResizeObserver(resize).observe(canvas);

  function allocAndSet(source) {
    const size = Math.max(source.length, 1);
    const pointer = wasm.loomis_alloc(size);
    if (!pointer) throw new Error("could not allocate wasm buffer");
    if (source.length > 0) new Uint8Array(memory.buffer, pointer, source.length).set(source);
    return { pointer, size };
  }

  async function start() {
    const { width, height } = cssSize();
    canvas.width = width;
    canvas.height = height;

    // Create the single WebGL2 context before Emscripten's facade attaches to the same canvas;
    // canvas.getContext("webgl2") then returns this same context. Stencil is enabled because
    // RmlUi's GL3 renderer uses stencil clipping.
    gl = canvas.getContext("webgl2", {
      alpha: false,
      antialias: true,
      depth: true,
      stencil: true,
      preserveDrawingBuffer: false,
      powerPreference: "high-performance",
    });
    if (!gl) {
      fatal("WebGL2 is required but this browser did not provide a context.");
      return;
    }

    try {
      const [uiFactory, wasmResponse, fontResponse, manifestResponse, sceneResponse] = await Promise.all([
        import("./editor_ui_web.mjs"),
        fetch("./loomis_editor.wasm"),
        fetch("./LatoLatin-Regular.ttf"),
        fetch("./project/loomis.project"),
        fetch("./project/scenes/main.scene"),
      ]);
      if (!wasmResponse.ok) throw new Error(`wasm request failed: ${wasmResponse.status}`);
      if (!fontResponse.ok) throw new Error(`font request failed: ${fontResponse.status}`);
      if (!manifestResponse.ok) throw new Error(`manifest request failed: ${manifestResponse.status}`);
      if (!sceneResponse.ok) throw new Error(`scene request failed: ${sceneResponse.status}`);

      rml = await uiFactory.default({ canvas });
      const { instance } = await WebAssembly.instantiate(await wasmResponse.arrayBuffer(), {
        env: imports,
      });
      wasm = instance.exports;
      memory = wasm.memory;
      if (!memory) throw new Error("wasm module did not export memory");

      const fontBytes = new Uint8Array(await fontResponse.arrayBuffer());
      const manifestBytes = new Uint8Array(await manifestResponse.arrayBuffer());
      const sceneBytes = new Uint8Array(await sceneResponse.arrayBuffer());
      const scenePathBytes = new TextEncoder().encode("scenes/main.scene");

      const font = allocAndSet(fontBytes);
      const manifest = allocAndSet(manifestBytes);
      const scene = allocAndSet(sceneBytes);
      const scenePath = allocAndSet(scenePathBytes);
      let ok = 0;
      try {
        ok = wasm.loomis_editor_init(
          width,
          height,
          manifest.pointer,
          manifestBytes.length,
          scenePath.pointer,
          scenePathBytes.length,
          scene.pointer,
          sceneBytes.length,
          font.pointer,
          fontBytes.length,
        );
      } finally {
        wasm.loomis_free(font.pointer, font.size);
        wasm.loomis_free(manifest.pointer, manifest.size);
        wasm.loomis_free(scene.pointer, scene.size);
        wasm.loomis_free(scenePath.pointer, scenePath.size);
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
      canvas.focus();
      requestFrame();
    } catch (error) {
      fatal(error instanceof Error ? error.stack || error.message : String(error));
    }
  }

  window.__loomisEditor = {
    get frames() {
      return frames;
    },
    state() {
      if (!ready) return null;
      const name = readEngineString(
        wasm.loomis_editor_debug_selected_name_pointer(),
        wasm.loomis_editor_debug_selected_name_length(),
      );
      const statusText = readEngineString(
        wasm.loomis_editor_debug_status_pointer(),
        wasm.loomis_editor_debug_status_length(),
      );
      return {
        nodes: wasm.loomis_editor_debug_node_count(),
        selected: wasm.loomis_editor_debug_selected_index(),
        name,
        gizmo: wasm.loomis_editor_debug_gizmo(),
        playing: wasm.loomis_editor_debug_playing() !== 0,
        dirty: wasm.loomis_editor_debug_dirty() !== 0,
        mobile: wasm.loomis_editor_debug_mobile() !== 0,
        drawer: wasm.loomis_editor_debug_drawer_open() !== 0,
        selectedX: wasm.loomis_editor_debug_selected_x(),
        canUndo: wasm.loomis_editor_debug_can_undo() !== 0,
        meshesDrawn: wasm.loomis_editor_debug_meshes_drawn(),
        status: statusText,
      };
    },
  };

  start();
})();
