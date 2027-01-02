// Browser host for the Phase 0 spike.
//
// This file supplies only platform services: WebGL2 calls, canvas sizing, events, and logging.
// UI layout, hit testing, text editing, shaders, vertex generation, and drawing decisions all
// live in the Zig wasm module. There is no DOM widget layer and no frameworks.

(() => {
  "use strict";

  const canvas = document.getElementById("canvas");
  const status = document.getElementById("status");
  const decoder = new TextDecoder();
  const encoder = new TextEncoder();

  let gl = null;
  let wasm = null;
  let memory = null;
  let luau = null;
  let luauHostPointer = 0;

  // WebGL objects are JavaScript objects, but wasm sees only u32/i32. GL object handles
  // therefore cross the boundary as integer IDs into these tables.
  const shaders = new Map();
  const programs = new Map();
  const vertexArrays = new Map();
  const buffers = new Map();
  const textures = new Map();
  const framebuffers = new Map();
  const uniformLocations = new Map();
  const audioBuffers = new Map();
  const audioChannels = new Map();
  let nextAudioHandle = 1;
  let nextAudioChannel = 1;
  let audioContext = null;
  let nextHandle = 1;

  function resumeAudioContext() {
    if (audioContext && audioContext.state === "suspended") audioContext.resume().catch(() => {});
  }
  if (typeof window !== "undefined") {
    window.addEventListener("pointerdown", resumeAudioContext, { passive: true });
    window.addEventListener("keydown", resumeAudioContext);
    window.addEventListener("touchstart", resumeAudioContext, { passive: true });
  }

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

  function shaderLog(shader) {
    return gl.getShaderInfoLog(shader) || "(no shader info log)";
  }

  function programLog(program) {
    return gl.getProgramInfoLog(program) || "(no program info log)";
  }

  // Imported by gl_api.zig. Names match its `loomis_gl_*` extern declarations.
  const imports = {
    loomis_log(pointer, length) {
      const message = decoder.decode(bytes(pointer, length));
      fatal(message);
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

    loomis_audio_upload(sampleRate, channels, pointer, frameCount) {
      const samples = new Int16Array(memory.buffer, pointer, frameCount * channels);
      const buffer = new AudioBuffer({
        length: frameCount,
        sampleRate,
        numberOfChannels: channels,
      });
      for (let channel = 0; channel < channels; channel += 1) {
        const destination = buffer.getChannelData(channel);
        for (let frame = 0; frame < frameCount; frame += 1) {
          destination[frame] = samples[frame * channels + channel] / 32768;
        }
      }
      const handle = nextAudioHandle++;
      audioBuffers.set(handle, buffer);
      return handle;
    },

    loomis_audio_play(handle, volume, loop) {
      imports.loomis_audio_play_channel(handle, volume, loop);
    },

    loomis_audio_play_channel(handle, volume, loop) {
      const buffer = audioBuffers.get(handle);
      if (!buffer) return 0;
      const Context = window.AudioContext || window.webkitAudioContext;
      if (!Context) return 0;
      if (!audioContext) audioContext = new Context();
      if (audioContext.state === "suspended") audioContext.resume().catch(() => {});
      const source = audioContext.createBufferSource();
      source.buffer = buffer;
      source.loop = loop !== 0;
      const gain = audioContext.createGain();
      gain.gain.value = Math.max(0, volume);
      source.connect(gain).connect(audioContext.destination);
      const channel = nextAudioChannel++;
      audioChannels.set(channel, { source, gain, volume: Math.max(0, volume) });
      source.onended = () => {
        if (audioChannels.get(channel) && audioChannels.get(channel).source === source) audioChannels.delete(channel);
      };
      source.start();
      return channel;
    },

    loomis_audio_stop(channel) {
      const entry = audioChannels.get(channel);
      if (!entry) return;
      audioChannels.delete(channel);
      try { entry.source.stop(); } catch {}
      try { entry.source.disconnect(); } catch {}
      try { entry.gain.disconnect(); } catch {}
    },

    loomis_audio_set_volume(channel, volume) {
      const entry = audioChannels.get(channel);
      if (!entry) return;
      entry.volume = Math.max(0, volume);
      entry.gain.gain.value = entry.volume;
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

    loomis_luau_context_get_behavior_declaration(_context, _outPointer) {
      return 0;
    },

    loomis_luau_context_invoke_behavior(_context, _entity, _hook, _dt, _valuesPointer, _valueCount, _errorPointer, _errorCapacity) {
      return -1;
    },

    loomis_luau_context_destroy(context) {
      if (luau && context) luau._loomis_luau_context_destroy(context);
    },
  };

  let currentDpr = 1;
  function resize() {
    const rect = canvas.getBoundingClientRect();
    const dpr = Math.min(Math.max(window.devicePixelRatio || 1, 1), 2);
    currentDpr = dpr;
    const width = Math.max(1, Math.round(rect.width * dpr));
    const height = Math.max(1, Math.round(rect.height * dpr));
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    if (wasm) {
      if (typeof wasm.loomis_set_dp_ratio === "function") wasm.loomis_set_dp_ratio(dpr);
      wasm.loomis_resize(canvas.width, canvas.height);
    }
  }

  function position(event) {
    const rect = canvas.getBoundingClientRect();
    return {
      x: ((event.clientX - rect.left) / rect.width) * canvas.width,
      y: ((event.clientY - rect.top) / rect.height) * canvas.height,
    };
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

  const fullscreenButton = document.getElementById("fullscreen-button");
  if (fullscreenButton) {
    fullscreenButton.addEventListener("click", (event) => {
      event.preventDefault();
      requestFullscreenLandscape();
      fullscreenButton.blur();
    });
  }
  const syncFullscreenButton = () => {
    if (!fullscreenButton) return;
    const active = Boolean(document.fullscreenElement);
    const label = active ? "Exit fullscreen" : "Enter fullscreen in landscape";
    fullscreenButton.setAttribute("aria-label", label);
    fullscreenButton.setAttribute("title", label);
    fullscreenButton.classList.toggle("is-fullscreen", active);
  };
  document.addEventListener("fullscreenchange", () => {
    syncFullscreenButton();
    resize();
  });
  syncFullscreenButton();

  const activePointerButtons = new Map();
  const touchLookPointers = new Map();

  function setPointerEventTime(event) {
    if (!wasm || typeof wasm.loomis_pointer_event_time !== "function") return;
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
    wasm.loomis_pointer_event_time(seconds);
  }

  function movePointer(x, y, pointerId) {
    if (typeof wasm.loomis_pointer_move_id === "function") {
      wasm.loomis_pointer_move_id(x, y, pointerId);
    } else {
      wasm.loomis_pointer_move(x, y);
    }
  }

  function pressPointer(x, y, pointerId) {
    if (typeof wasm.loomis_pointer_down_id === "function") {
      return wasm.loomis_pointer_down_id(x, y, pointerId) !== 0;
    }
    return wasm.loomis_pointer_down(x, y) !== 0;
  }

  function pressTouchPointer(x, y, pointerId) {
    if (typeof wasm.loomis_pointer_down_touch_id === "function") {
      return wasm.loomis_pointer_down_touch_id(x, y, pointerId) !== 0;
    }
    if (typeof wasm.loomis_pointer_down_touch === "function") {
      return wasm.loomis_pointer_down_touch(x, y) !== 0;
    }
    return pressPointer(x, y, pointerId);
  }

  function releasePointer(x, y, pointerId) {
    if (typeof wasm.loomis_pointer_up_id === "function") {
      wasm.loomis_pointer_up_id(x, y, pointerId);
    } else {
      wasm.loomis_pointer_up(x, y);
    }
  }

  canvas.addEventListener("pointermove", (event) => {
    if (!wasm) return;
    setPointerEventTime(event);
    if (document.pointerLockElement === canvas && typeof wasm.loomis_pointer_look === "function") {
      wasm.loomis_pointer_look(event.movementX || 0, event.movementY || 0);
      return;
    }
    if (touchLookPointers.has(event.pointerId)) {
      const last = touchLookPointers.get(event.pointerId);
      const dx = event.clientX - last.x;
      const dy = event.clientY - last.y;
      last.x = event.clientX;
      last.y = event.clientY;
      if ((dx !== 0 || dy !== 0) && typeof wasm.loomis_pointer_look === "function") {
        wasm.loomis_pointer_look(dx, dy);
      }
      return;
    }
    const p = position(event);
    movePointer(p.x, p.y, event.pointerId);
  });

  canvas.addEventListener("pointerdown", (event) => {
    if (event.button !== 0 || !wasm) return;
    setPointerEventTime(event);
    event.preventDefault();
    try {
      canvas.setPointerCapture(event.pointerId);
    } catch (_) {
      // The pointer may already have ended while the browser was dispatching this event.
    }
    canvas.focus();
    const p = position(event);
    if (event.pointerType === "touch") {
      const consumed = pressTouchPointer(p.x, p.y, event.pointerId);
      if (!consumed &&
          typeof wasm.loomis_pointer_lock_allowed === "function" &&
          wasm.loomis_pointer_lock_allowed(p.x, p.y) !== 0) {
        touchLookPointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
      }
      activePointerButtons.set(event.pointerId, event.button);
      return;
    }
    if (typeof wasm.loomis_pointer_lock_allowed === "function" &&
        wasm.loomis_pointer_lock_allowed(p.x, p.y) !== 0 &&
        document.pointerLockElement !== canvas && canvas.requestPointerLock) {
      try {
        const lockResult = canvas.requestPointerLock();
        if (lockResult && typeof lockResult.catch === "function") lockResult.catch(() => {});
      } catch (_) {}
    }
    activePointerButtons.set(event.pointerId, event.button);
    pressPointer(p.x, p.y, event.pointerId);
  });

  canvas.addEventListener("pointerup", (event) => {
    if (!wasm) return;
    setPointerEventTime(event);
    const p = position(event);
    touchLookPointers.delete(event.pointerId);
    releasePointer(p.x, p.y, event.pointerId);
    activePointerButtons.delete(event.pointerId);
  });

  canvas.addEventListener("pointercancel", (event) => {
    if (!wasm) return;
    setPointerEventTime(event);
    touchLookPointers.delete(event.pointerId);
    if (typeof wasm.loomis_pointer_cancel_id === "function") {
      wasm.loomis_pointer_cancel_id(event.pointerId);
    } else {
      const p = position(event);
      releasePointer(p.x, p.y, event.pointerId);
    }
    activePointerButtons.delete(event.pointerId);
  });

  canvas.addEventListener("contextmenu", (event) => event.preventDefault());

  const specialKeys = {
    Backspace: 1,
    Enter: 4,
    Escape: 5,
  };

  const heldKeys = {
    KeyW: 87,
    KeyA: 65,
    KeyS: 83,
    KeyD: 68,
    KeyQ: 81,
    KeyE: 69,
    Tab: 9,
    Digit1: 49,
    Digit2: 50,
    Digit3: 51,
    ArrowLeft: 37,
    ArrowUp: 38,
    ArrowRight: 39,
    ArrowDown: 40,
  };

  window.addEventListener("keydown", (event) => {
    if (!wasm || event.isComposing || event.ctrlKey || event.metaKey || event.altKey) return;

    const held = heldKeys[event.code];
    if (held !== undefined) {
      event.preventDefault();
      wasm.loomis_key_event(held, 1);
      return;
    }

    const special = specialKeys[event.key];
    if (special !== undefined) {
      event.preventDefault();
      wasm.loomis_special_key(special);
      return;
    }

    // Printable keys are taken directly from the key event. This is enough for the spike's
    // ASCII field. IME composition and full Unicode input need a deliberate follow-up.
    if (event.key.length === 1) {
      event.preventDefault();
      const codePoint = event.key.codePointAt(0);
      if (codePoint !== undefined) wasm.loomis_char_input(codePoint);
    }
  });

  window.addEventListener("keyup", (event) => {
    if (!wasm) return;
    const held = heldKeys[event.code];
    if (held !== undefined) {
      event.preventDefault();
      wasm.loomis_key_event(held, 0);
    }
  });

  window.addEventListener("blur", () => {
    if (wasm) wasm.loomis_clear_keys();
  });

  window.addEventListener("paste", (event) => {
    if (!wasm || !event.clipboardData) return;
    const text = event.clipboardData.getData("text/plain");
    if (!text) return;
    event.preventDefault();
    for (const character of text) {
      const codePoint = character.codePointAt(0);
      if (codePoint !== undefined) wasm.loomis_char_input(codePoint);
    }
  });

  window.addEventListener("resize", resize);
  if ("ResizeObserver" in window) new ResizeObserver(resize).observe(canvas);

  let lastFrameTime = 0;
  let fixedDeltaSeconds = null;
  function frame(now) {
    if (!lastFrameTime) lastFrameTime = now;
    const deltaSeconds = fixedDeltaSeconds !== null
      ? fixedDeltaSeconds
      : Math.min(Math.max((now - lastFrameTime) / 1000, 0), 0.05);
    lastFrameTime = now;
    if (wasm) wasm.loomis_frame(deltaSeconds);
    if (document.pointerLockElement === canvas && typeof wasm.loomis_pointer_lock_active === "function" &&
        wasm.loomis_pointer_lock_active() === 0) {
      document.exitPointerLock();
    }
    requestAnimationFrame(frame);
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
    const result = wasm.loomis_reload_script(
      namePointer,
      nameBytes.length,
      sourcePointer,
      sourceBytes.length,
    );
    wasm.loomis_free(namePointer, nameSize);
    wasm.loomis_free(sourcePointer, sourceSize);
    return result !== 0;
  }

  async function startScriptHotReload() {
    const params = new URLSearchParams(window.location.search);
    if (params.get("hot") === "0") return;
    const baseParameter = params.get("scriptBase") || "./scripts/";
    const baseUrl = new URL(
      baseParameter.endsWith("/") ? baseParameter : `${baseParameter}/`,
      window.location.href,
    );
    const scriptUrl = (name) => {
      const encodedName = name.split("/").map(encodeURIComponent).join("/");
      const url = new URL(`${encodedName}.luau`, baseUrl);
      url.searchParams.set("t", String(Date.now()));
      return url;
    };
    const fetchSource = async (name) => {
      try {
        const response = await fetch(scriptUrl(name), { cache: "no-store" });
        if (!response.ok) return null;
        return await response.text();
      } catch {
        return null;
      }
    };

    const watched = new Map();
    for (const name of wasmScriptNames()) {
      const source = await fetchSource(name);
      if (source !== null) watched.set(name, source);
    }
    if (watched.size === 0) return;

    let polling = false;
    const poll = async () => {
      if (polling) return;
      polling = true;
      try {
        for (const [name, previousSource] of watched) {
          const source = await fetchSource(name);
          if (source === null || source.length === 0 || source === previousSource) continue;
          if (reloadWasmScript(name, source)) {
            watched.set(name, source);
            console.info(`[loomis] hot reloaded scripts/${name}.luau`);
          } else {
            // Keep the previous VM running and only retry after the file changes again.
            watched.set(name, source);
            console.warn(`[loomis] scripts/${name}.luau reload failed; keeping previous context`);
          }
        }
      } finally {
        polling = false;
      }
      setTimeout(poll, 500);
    };
    setTimeout(poll, 500);
  }

  async function start() {
    resize();
    gl = canvas.getContext("webgl2", {
      alpha: false,
      antialias: true,
      depth: true,
      stencil: false,
      powerPreference: "high-performance",
    });
    if (!gl) {
      fatal("WebGL2 is required but this browser did not provide a context.");
      return;
    }

    try {
      const loadToken = `${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
      const wasmUrl = new URL(canvas.dataset.wasm || "./loomis_sandbox.wasm", window.location.href);
      wasmUrl.searchParams.set("v", loadToken);
      const response = await fetch(wasmUrl, { cache: "no-store" });
      if (!response.ok) throw new Error(`wasm request failed: ${response.status}`);
      const packUrl = new URL(canvas.dataset.pack || "./sandbox.pack", window.location.href);
      packUrl.searchParams.set("v", loadToken);
      const packResponse = await fetch(packUrl, { cache: "no-store" });
      if (!packResponse.ok) throw new Error(`pack request failed: ${packResponse.status}`);
      const packBytes = new Uint8Array(await packResponse.arrayBuffer());
      let projectPayload = null;
      if (canvas.dataset.scene && canvas.dataset.tileset && canvas.dataset.tilemap && canvas.dataset.font) {
        const sceneUrl = new URL(canvas.dataset.scene, window.location.href);
        sceneUrl.searchParams.set("v", loadToken);
        const tilesetUrl = new URL(canvas.dataset.tileset, window.location.href);
        tilesetUrl.searchParams.set("v", loadToken);
        const tilemapUrl = new URL(canvas.dataset.tilemap, window.location.href);
        tilemapUrl.searchParams.set("v", loadToken);
        const fontUrl = new URL(canvas.dataset.font, window.location.href);
        fontUrl.searchParams.set("v", loadToken);
        const [sceneResponse, tilesetResponse, tilemapResponse, fontResponse] = await Promise.all([
          fetch(sceneUrl, { cache: "no-store" }),
          fetch(tilesetUrl, { cache: "no-store" }),
          fetch(tilemapUrl, { cache: "no-store" }),
          fetch(fontUrl, { cache: "no-store" }),
        ]);
        if (!sceneResponse.ok) throw new Error(`scene request failed: ${sceneResponse.status}`);
        if (!tilesetResponse.ok) throw new Error(`tileset request failed: ${tilesetResponse.status}`);
        if (!tilemapResponse.ok) throw new Error(`tilemap request failed: ${tilemapResponse.status}`);
        if (!fontResponse.ok) throw new Error(`font request failed: ${fontResponse.status}`);
        projectPayload = {
          scene: new Uint8Array(await sceneResponse.arrayBuffer()),
          tileset: new Uint8Array(await tilesetResponse.arrayBuffer()),
          tilemap: new Uint8Array(await tilemapResponse.arrayBuffer()),
          font: new Uint8Array(await fontResponse.arrayBuffer()),
        };
      } else if (canvas.dataset.scene && canvas.dataset.level && canvas.dataset.font) {
        const sceneUrl = new URL(canvas.dataset.scene, window.location.href);
        sceneUrl.searchParams.set("v", loadToken);
        const levelUrl = new URL(canvas.dataset.level, window.location.href);
        levelUrl.searchParams.set("v", loadToken);
        const fontUrl = new URL(canvas.dataset.font, window.location.href);
        fontUrl.searchParams.set("v", loadToken);
        const [sceneResponse, levelResponse, fontResponse] = await Promise.all([
          fetch(sceneUrl, { cache: "no-store" }),
          fetch(levelUrl, { cache: "no-store" }),
          fetch(fontUrl, { cache: "no-store" }),
        ]);
        if (!sceneResponse.ok) throw new Error(`scene request failed: ${sceneResponse.status}`);
        if (!levelResponse.ok) throw new Error(`level request failed: ${levelResponse.status}`);
        if (!fontResponse.ok) throw new Error(`font request failed: ${fontResponse.status}`);
        projectPayload = {
          scene: new Uint8Array(await sceneResponse.arrayBuffer()),
          level: new Uint8Array(await levelResponse.arrayBuffer()),
          font: new Uint8Array(await fontResponse.arrayBuffer()),
        };
      }
      try {
        const luauFactory = await import(`./luau_web.mjs?v=${loadToken}`);
        luau = await luauFactory.default();
        if (!globalThis.LoomisLuauHost) {
          throw new Error("missing luau_host.js (shared Luau web ABI bridge)");
        }
        if (
          typeof luau._loomis_luau_bridge_abi_version !== "function" ||
          luau._loomis_luau_bridge_abi_version() !== globalThis.LoomisLuauHost.EXPECTED_ABI_VERSION
        ) {
          throw new Error("incompatible luau_web.mjs (stale cache or mismatched build)");
        }
        luauHostPointer = globalThis.LoomisLuauHost.install({
          luau,
          getWasm: () => wasm,
          getMemory: () => memory,
        });
      } catch (error) {
        console.warn("[loomis] Luau wasm module unavailable; using fallback systems", error);
        luau = null;
      }
      const { instance } = await WebAssembly.instantiate(await response.arrayBuffer(), {
        env: imports,
      });
      wasm = instance.exports;
      memory = wasm.memory;
      if (!memory) throw new Error("wasm module did not export memory");
      if (typeof wasm.loomis_set_dp_ratio === "function") wasm.loomis_set_dp_ratio(currentDpr);
      const packPointer = wasm.loomis_alloc(packBytes.length);
      if (!packPointer) throw new Error("could not allocate wasm asset buffer");
      new Uint8Array(memory.buffer, packPointer, packBytes.length).set(packBytes);
      if (projectPayload && projectPayload.tileset && projectPayload.tilemap) {
        const scenePointer = wasm.loomis_alloc(projectPayload.scene.length);
        const tilesetPointer = wasm.loomis_alloc(projectPayload.tileset.length);
        const tilemapPointer = wasm.loomis_alloc(projectPayload.tilemap.length);
        const fontPointer = wasm.loomis_alloc(projectPayload.font.length);
        if (!scenePointer || !tilesetPointer || !tilemapPointer || !fontPointer) throw new Error("could not allocate project payload buffer");
        new Uint8Array(memory.buffer, scenePointer, projectPayload.scene.length).set(projectPayload.scene);
        new Uint8Array(memory.buffer, tilesetPointer, projectPayload.tileset.length).set(projectPayload.tileset);
        new Uint8Array(memory.buffer, tilemapPointer, projectPayload.tilemap.length).set(projectPayload.tilemap);
        new Uint8Array(memory.buffer, fontPointer, projectPayload.font.length).set(projectPayload.font);
        if (typeof wasm.loomis_init_with_2d_project !== "function") {
          throw new Error("wasm module does not export loomis_init_with_2d_project");
        }
        wasm.loomis_init_with_2d_project(
          canvas.width,
          canvas.height,
          packPointer,
          packBytes.length,
          scenePointer,
          projectPayload.scene.length,
          tilesetPointer,
          projectPayload.tileset.length,
          tilemapPointer,
          projectPayload.tilemap.length,
          fontPointer,
          projectPayload.font.length,
        );
        wasm.loomis_free(scenePointer, projectPayload.scene.length);
        wasm.loomis_free(tilesetPointer, projectPayload.tileset.length);
        wasm.loomis_free(tilemapPointer, projectPayload.tilemap.length);
        wasm.loomis_free(fontPointer, projectPayload.font.length);
      } else if (projectPayload) {
        const scenePointer = wasm.loomis_alloc(projectPayload.scene.length);
        const levelPointer = wasm.loomis_alloc(projectPayload.level.length);
        const fontPointer = wasm.loomis_alloc(projectPayload.font.length);
        if (!scenePointer || !levelPointer || !fontPointer) throw new Error("could not allocate project payload buffer");
        new Uint8Array(memory.buffer, scenePointer, projectPayload.scene.length).set(projectPayload.scene);
        new Uint8Array(memory.buffer, levelPointer, projectPayload.level.length).set(projectPayload.level);
        new Uint8Array(memory.buffer, fontPointer, projectPayload.font.length).set(projectPayload.font);
        wasm.loomis_init_with_project(
          canvas.width,
          canvas.height,
          packPointer,
          packBytes.length,
          scenePointer,
          projectPayload.scene.length,
          levelPointer,
          projectPayload.level.length,
          fontPointer,
          projectPayload.font.length,
        );
        wasm.loomis_free(scenePointer, projectPayload.scene.length);
        wasm.loomis_free(levelPointer, projectPayload.level.length);
        wasm.loomis_free(fontPointer, projectPayload.font.length);
      } else {
        wasm.loomis_init_with_pack(canvas.width, canvas.height, packPointer, packBytes.length);
      }
      wasm.loomis_free(packPointer, packBytes.length);
      if (typeof wasm.loomis_set_dp_ratio === "function") wasm.loomis_set_dp_ratio(currentDpr);
      resize();
      canvas.focus();
      startScriptHotReload();
      const params = new URLSearchParams(window.location.search);
      const fixedStep = Number(params.get("fixedStep"));
      const fixedFrames = Number(params.get("fixedFrames"));
      if (params.get("fixedStep") !== null && Number.isFinite(fixedStep) && fixedStep > 0) {
        if (params.get("fixedFrames") !== null && Number.isFinite(fixedFrames) && fixedFrames > 0) {
          const count = Math.min(100000, Math.floor(fixedFrames));
          for (let index = 0; index < count; index += 1) wasm.loomis_frame(fixedStep);
          return;
        }
        fixedDeltaSeconds = fixedStep;
      }
      requestAnimationFrame(frame);
    } catch (error) {
      fatal(error instanceof Error ? error.stack || error.message : String(error));
    }
  }

  start();
})();
