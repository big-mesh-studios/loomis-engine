// Shared browser host bridge for the native Luau C++ bridge ABI.
//
// Both platform/web/host.js (standalone sandbox / Animal Hospital / Slime Slasher) and
// apps/editor/web/host.js (browser editor) load this file. Keep HOST_CALLBACKS in the exact
// order and with the exact Emscripten signatures of `LoomisScriptHost` in
// src/scripting/luau_bridge.cpp / `Host` in src/scripting/luau.zig.
// tools/web_abi_check.zig verifies this table against the Zig Host declaration in `zig build test`.

(() => {
  "use strict";

  const EXPECTED_ABI_VERSION = 12;

  function installLuauHostBridge(options) {
    const luau = options && options.luau;
    const getWasm = options && options.getWasm;
    const getMemory = options && options.getMemory;
    if (!luau || typeof getWasm !== "function" || typeof getMemory !== "function") return 0;

    const encoder = new TextEncoder();
    const decoder = new TextDecoder();

    function readLuauCString(pointer) {
      let end = pointer;
      while (luau.HEAPU8[end] !== 0) end += 1;
      return decoder.decode(luau.HEAPU8.slice(pointer, end));
    }

    function callQueryCount(componentPointers) {
      if (!getWasm()) return 0;
      const encoded = componentPointers.map((pointer) => (pointer ? encoder.encode(readLuauCString(pointer)) : null));
      const allocated = encoded.map((bytes) => {
        if (!bytes) return 0;
        const pointer = getWasm().loomis_alloc(bytes.length);
        if (pointer) new Uint8Array(getMemory().buffer, pointer, bytes.length).set(bytes);
        return pointer;
      });
      const count = getWasm().loomis_script_query_count(
        allocated[0], encoded[0] ? encoded[0].length : 0,
        allocated[1], encoded[1] ? encoded[1].length : 0,
        allocated[2], encoded[2] ? encoded[2].length : 0,
      );
      for (let i = 0; i < 3; i += 1) {
        if (allocated[i] && encoded[i]) getWasm().loomis_free(allocated[i], encoded[i].length);
      }
      return count;
    }

    function callQueryEntity(componentPointers, index) {
      if (!getWasm()) return 0;
      const encoded = componentPointers.map((pointer) => (pointer ? encoder.encode(readLuauCString(pointer)) : null));
      const allocated = encoded.map((bytes) => {
        if (!bytes) return 0;
        const pointer = getWasm().loomis_alloc(bytes.length);
        if (pointer) new Uint8Array(getMemory().buffer, pointer, bytes.length).set(bytes);
        return pointer;
      });
      const entity = getWasm().loomis_script_query_entity(
        allocated[0], encoded[0] ? encoded[0].length : 0,
        allocated[1], encoded[1] ? encoded[1].length : 0,
        allocated[2], encoded[2] ? encoded[2].length : 0,
        index,
      );
      for (let i = 0; i < 3; i += 1) {
        if (allocated[i] && encoded[i]) getWasm().loomis_free(allocated[i], encoded[i].length);
      }
      return entity;
    }

    // [Host field name, Emscripten function signature, JS callback].
    const HOST_CALLBACKS = [
    ["log_message", "vii", (_userdata, messagePointer) => {
      console.warn("[loomis luau] " + readLuauCString(messagePointer));
    }],
    ["input_axis", "dii", (_userdata, axis) => {
      return getWasm() ? getWasm().loomis_script_input_axis(axis) : 0;
    }],
    ["move_player", "vidd", (_userdata, dx, dy) => {
      if (getWasm()) getWasm().loomis_script_move_player(dx, dy);
    }],
    ["orbit_camera", "viddd", (_userdata, yaw, pitch, zoom) => {
      if (getWasm()) getWasm().loomis_script_orbit_camera(yaw, pitch, zoom);
    }],
    ["find_entity", "dii", (_userdata, namePointer) => {
      if (!getWasm()) return 0;
      const name = readLuauCString(namePointer);
      const bytes = encoder.encode(name);
      const pointer = getWasm().loomis_alloc(bytes.length);
      if (!pointer) return 0;
      new Uint8Array(getMemory().buffer, pointer, bytes.length).set(bytes);
      const result = getWasm().loomis_script_find_entity(pointer, bytes.length);
      getWasm().loomis_free(pointer, bytes.length);
      return result;
    }],
    ["get_position2d", "iidii", (_userdata, entity, outX, outY) => {
      if (!getWasm()) return 0;
      const x = getWasm().loomis_script_get2d_x(entity);
      if (Number.isNaN(x)) return 0;
      const y = getWasm().loomis_script_get2d_y(entity);
      luau.HEAPF64[outX >> 3] = x;
      luau.HEAPF64[outY >> 3] = y;
      return 1;
    }],
    ["set_position2d", "iiddd", (_userdata, entity, x, y) => {
      return getWasm() ? getWasm().loomis_script_set2d(entity, x, y) : 0;
    }],
    ["get_position3d", "iidiii", (_userdata, entity, outX, outY, outZ) => {
      if (!getWasm()) return 0;
      const x = getWasm().loomis_script_get3d_x(entity);
      if (Number.isNaN(x)) return 0;
      luau.HEAPF64[outX >> 3] = x;
      luau.HEAPF64[outY >> 3] = getWasm().loomis_script_get3d_y(entity);
      luau.HEAPF64[outZ >> 3] = getWasm().loomis_script_get3d_z(entity);
      return 1;
    }],
    ["set_position3d", "iidddd", (_userdata, entity, x, y, z) => {
      return getWasm() ? getWasm().loomis_script_set3d(entity, x, y, z) : 0;
    }],
    ["play_sound", "viidi", (_userdata, sound, volume, loop) => {
      if (getWasm()) getWasm().loomis_script_play_sound(sound, volume, loop);
    }],
    ["get_field", "iidiiii", (_userdata, entity, componentPointer, fieldPointer, outNumber, outBoolean) => {
      if (!getWasm()) return 0;
      const component = encoder.encode(readLuauCString(componentPointer));
      const field = encoder.encode(readLuauCString(fieldPointer));
      const componentInEngine = getWasm().loomis_alloc(component.length);
      const fieldInEngine = getWasm().loomis_alloc(field.length);
      const outputInEngine = getWasm().loomis_alloc(16);
      if (!componentInEngine || !fieldInEngine || !outputInEngine) return 0;
      new Uint8Array(getMemory().buffer, componentInEngine, component.length).set(component);
      new Uint8Array(getMemory().buffer, fieldInEngine, field.length).set(field);
      const kind = getWasm().loomis_script_get_field(entity, componentInEngine, component.length, fieldInEngine, field.length, outputInEngine);
      if (kind !== 0) {
        const output = new Float64Array(getMemory().buffer, outputInEngine, 2);
        if (kind === 1) luau.HEAPF64[outNumber >> 3] = output[0];
        if (kind === 2) luau.HEAP32[outBoolean >> 2] = output[0] !== 0 ? 1 : 0;
      }
      getWasm().loomis_free(componentInEngine, component.length);
      getWasm().loomis_free(fieldInEngine, field.length);
      getWasm().loomis_free(outputInEngine, 16);
      return kind;
    }],
    ["set_field", "iidiiidi", (_userdata, entity, componentPointer, fieldPointer, isBoolean, number, boolean) => {
      if (!getWasm()) return 0;
      const component = encoder.encode(readLuauCString(componentPointer));
      const field = encoder.encode(readLuauCString(fieldPointer));
      const componentInEngine = getWasm().loomis_alloc(component.length);
      const fieldInEngine = getWasm().loomis_alloc(field.length);
      if (!componentInEngine || !fieldInEngine) return 0;
      new Uint8Array(getMemory().buffer, componentInEngine, component.length).set(component);
      new Uint8Array(getMemory().buffer, fieldInEngine, field.length).set(field);
      const ok = getWasm().loomis_script_set_field(entity, componentInEngine, component.length, fieldInEngine, field.length, isBoolean, number, boolean);
      getWasm().loomis_free(componentInEngine, component.length);
      getWasm().loomis_free(fieldInEngine, field.length);
      return ok;
    }],
    ["query_count", "iiiii", (_userdata, c1, c2, c3) => {
      return callQueryCount([c1, c2, c3]);
    }],
    ["query_entity", "diiiii", (_userdata, c1, c2, c3, index) => {
      return callQueryEntity([c1, c2, c3], index);
    }],
    ["despawn", "iid", (_userdata, entity) => {
      return getWasm() ? getWasm().loomis_script_despawn(entity) : 0;
    }],
    ["is_alive", "iid", (_userdata, entity) => {
      return getWasm() ? getWasm().loomis_script_is_alive(entity) : 0;
    }],
    ["spawn", "di", (_userdata) => {
      return getWasm() ? getWasm().loomis_script_spawn() : 0;
    }],
    ["insert", "iidi", (_userdata, entity, componentPointer) => {
      if (!getWasm()) return 0;
      const component = encoder.encode(readLuauCString(componentPointer));
      const pointer = getWasm().loomis_alloc(component.length);
      if (!pointer) return 0;
      new Uint8Array(getMemory().buffer, pointer, component.length).set(component);
      const result = getWasm().loomis_script_insert(entity, pointer, component.length);
      getWasm().loomis_free(pointer, component.length);
      return result;
    }],
    ["remove", "iidi", (_userdata, entity, componentPointer) => {
      if (!getWasm()) return 0;
      const component = encoder.encode(readLuauCString(componentPointer));
      const pointer = getWasm().loomis_alloc(component.length);
      if (!pointer) return 0;
      new Uint8Array(getMemory().buffer, pointer, component.length).set(component);
      const result = getWasm().loomis_script_remove(entity, pointer, component.length);
      getWasm().loomis_free(pointer, component.length);
      return result;
    }],
    ["get_vector", "iidiiii", (_userdata, entity, componentPointer, fieldPointer, outValues, maxValues) => {
      if (!getWasm()) return 0;
      const component = encoder.encode(readLuauCString(componentPointer));
      const field = encoder.encode(readLuauCString(fieldPointer));
      const componentInEngine = getWasm().loomis_alloc(component.length);
      const fieldInEngine = getWasm().loomis_alloc(field.length);
      const valuesInEngine = getWasm().loomis_alloc(maxValues * 8);
      if (!componentInEngine || !fieldInEngine || !valuesInEngine) return 0;
      new Uint8Array(getMemory().buffer, componentInEngine, component.length).set(component);
      new Uint8Array(getMemory().buffer, fieldInEngine, field.length).set(field);
      const count = getWasm().loomis_script_get_vector(entity, componentInEngine, component.length, fieldInEngine, field.length, valuesInEngine, maxValues);
      if (count > 0) {
        const values = new Float64Array(getMemory().buffer, valuesInEngine, count);
        for (let i = 0; i < count; i += 1) luau.HEAPF64[(outValues >> 3) + i] = values[i];
      }
      getWasm().loomis_free(componentInEngine, component.length);
      getWasm().loomis_free(fieldInEngine, field.length);
      getWasm().loomis_free(valuesInEngine, maxValues * 8);
      return count;
    }],
    ["set_vector", "iidiiii", (_userdata, entity, componentPointer, fieldPointer, valuesPointer, count) => {
      if (!getWasm()) return 0;
      const component = encoder.encode(readLuauCString(componentPointer));
      const field = encoder.encode(readLuauCString(fieldPointer));
      const componentInEngine = getWasm().loomis_alloc(component.length);
      const fieldInEngine = getWasm().loomis_alloc(field.length);
      const valuesInEngine = getWasm().loomis_alloc(count * 8);
      if (!componentInEngine || !fieldInEngine || !valuesInEngine) return 0;
      new Uint8Array(getMemory().buffer, componentInEngine, component.length).set(component);
      new Uint8Array(getMemory().buffer, fieldInEngine, field.length).set(field);
      new Float64Array(getMemory().buffer, valuesInEngine, count).set(new Float64Array(luau.HEAPF64.buffer, valuesPointer, count));
      const ok = getWasm().loomis_script_set_vector(entity, componentInEngine, component.length, fieldInEngine, field.length, valuesInEngine, count);
      getWasm().loomis_free(componentInEngine, component.length);
      getWasm().loomis_free(fieldInEngine, field.length);
      getWasm().loomis_free(valuesInEngine, count * 8);
      return ok;
    }],
    ["get_scale3d", "iidiii", (_userdata, entity, outX, outY, outZ) => {
      if (!getWasm()) return 0;
      const x = getWasm().loomis_script_get_scale3d_x(entity);
      if (Number.isNaN(x)) return 0;
      luau.HEAPF64[outX >> 3] = x;
      luau.HEAPF64[outY >> 3] = getWasm().loomis_script_get_scale3d_y(entity);
      luau.HEAPF64[outZ >> 3] = getWasm().loomis_script_get_scale3d_z(entity);
      return 1;
    }],
    ["set_scale3d", "iidddd", (_userdata, entity, x, y, z) => {
      return getWasm() ? getWasm().loomis_script_set_scale3d(entity, x, y, z) : 0;
    }],
    ["emit_event", "iiiidii", (_userdata, namePointer, kind, number, boolean, textPointer) => {
      if (!getWasm()) return 0;
      const name = encoder.encode(readLuauCString(namePointer));
      const text = kind === 3 ? encoder.encode(readLuauCString(textPointer)) : new Uint8Array(0);
      const nameBuffer = Math.max(name.length, 1);
      const textBuffer = Math.max(text.length, 1);
      const nameInEngine = getWasm().loomis_alloc(nameBuffer);
      const textInEngine = getWasm().loomis_alloc(textBuffer);
      if (!nameInEngine || !textInEngine) {
        if (nameInEngine) getWasm().loomis_free(nameInEngine, nameBuffer);
        if (textInEngine) getWasm().loomis_free(textInEngine, textBuffer);
        return 0;
      }
      if (name.length > 0) new Uint8Array(getMemory().buffer, nameInEngine, name.length).set(name);
      if (text.length > 0) new Uint8Array(getMemory().buffer, textInEngine, text.length).set(text);
      const result = getWasm().loomis_script_emit_event(
        nameInEngine,
        name.length,
        kind,
        number,
        boolean,
        textInEngine,
        text.length,
      );
      getWasm().loomis_free(nameInEngine, nameBuffer);
      getWasm().loomis_free(textInEngine, textBuffer);
      return result;
    }],
    ["mesh_handle", "dii", (_userdata, namePointer) => {
      if (!getWasm() || !getWasm().loomis_script_mesh_handle) return 0;
      const name = encoder.encode(readLuauCString(namePointer));
      const size = Math.max(name.length, 1);
      const pointer = getWasm().loomis_alloc(size);
      if (!pointer) return 0;
      if (name.length > 0) new Uint8Array(getMemory().buffer, pointer, name.length).set(name);
      const result = getWasm().loomis_script_mesh_handle(pointer, name.length);
      getWasm().loomis_free(pointer, size);
      return result;
    }],
    ["set_hud", "viii", (_userdata, slot, textPointer) => {
      if (!getWasm() || !getWasm().loomis_script_set_hud) return;
      const text = encoder.encode(readLuauCString(textPointer));
      const size = Math.max(text.length, 1);
      const pointer = getWasm().loomis_alloc(size);
      if (!pointer) return;
      if (text.length > 0) new Uint8Array(getMemory().buffer, pointer, text.length).set(text);
      getWasm().loomis_script_set_hud(slot, pointer, text.length);
      getWasm().loomis_free(pointer, size);
    }],
    ["set_hud_panel", "viidd", (_userdata, labelPointer, value, max) => {
      if (!getWasm() || !getWasm().loomis_script_set_hud_panel) return;
      const label = encoder.encode(readLuauCString(labelPointer));
      const size = Math.max(label.length, 1);
      const pointer = getWasm().loomis_alloc(size);
      if (!pointer) return;
      if (label.length > 0) new Uint8Array(getMemory().buffer, pointer, label.length).set(label);
      getWasm().loomis_script_set_hud_panel(pointer, label.length, value, max);
      getWasm().loomis_free(pointer, size);
    }],
    ["load_module", "iiiii", (_userdata, namePointer, bufferPointer, capacity) => {
      if (!getWasm() || !getWasm().loomis_script_source) return -1;
      const name = encoder.encode(readLuauCString(namePointer));
      const nameSize = Math.max(name.length, 1);
      const nameInEngine = getWasm().loomis_alloc(nameSize);
      if (!nameInEngine) return -1;
      if (name.length > 0) new Uint8Array(getMemory().buffer, nameInEngine, name.length).set(name);
      const length = getWasm().loomis_script_source(nameInEngine, name.length, 0, 0);
      if (length < 0) {
        getWasm().loomis_free(nameInEngine, nameSize);
        return -1;
      }
      if (capacity <= 0 || !bufferPointer) {
        getWasm().loomis_free(nameInEngine, nameSize);
        return length;
      }
      if (capacity < length) {
        getWasm().loomis_free(nameInEngine, nameSize);
        return -1;
      }
      const sourceSize = Math.max(length, 1);
      const sourceInEngine = getWasm().loomis_alloc(sourceSize);
      if (!sourceInEngine) {
        getWasm().loomis_free(nameInEngine, nameSize);
        return -1;
      }
      const copied = getWasm().loomis_script_source(nameInEngine, name.length, sourceInEngine, capacity);
      if (copied === length) {
        luau.HEAPU8.set(new Uint8Array(getMemory().buffer, sourceInEngine, length), bufferPointer);
      }
      getWasm().loomis_free(sourceInEngine, sourceSize);
      getWasm().loomis_free(nameInEngine, nameSize);
      return copied;
    }],
    ["get_text", "iidiiii", (_userdata, entity, componentPointer, fieldPointer, outPointer, capacity) => {
      if (!getWasm() || !getWasm().loomis_script_get_text) return -1;
      const component = encoder.encode(readLuauCString(componentPointer));
      const field = encoder.encode(readLuauCString(fieldPointer));
      const componentInEngine = getWasm().loomis_alloc(component.length);
      const fieldInEngine = getWasm().loomis_alloc(field.length);
      const outCapacity = Math.max(capacity, 1);
      const outputInEngine = getWasm().loomis_alloc(outCapacity);
      if (!componentInEngine || !fieldInEngine || !outputInEngine) return -1;
      new Uint8Array(getMemory().buffer, componentInEngine, component.length).set(component);
      new Uint8Array(getMemory().buffer, fieldInEngine, field.length).set(field);
      const length = getWasm().loomis_script_get_text(entity, componentInEngine, component.length, fieldInEngine, field.length, outputInEngine, capacity);
      if (length > 0) {
        const copied = Math.min(length, capacity);
        luau.HEAPU8.set(new Uint8Array(getMemory().buffer, outputInEngine, copied), outPointer);
      }
      getWasm().loomis_free(componentInEngine, component.length);
      getWasm().loomis_free(fieldInEngine, field.length);
      getWasm().loomis_free(outputInEngine, outCapacity);
      return length;
    }],
    ["set_text", "iidiiii", (_userdata, entity, componentPointer, fieldPointer, textPointer, length) => {
      if (!getWasm() || !getWasm().loomis_script_set_text) return 0;
      const component = encoder.encode(readLuauCString(componentPointer));
      const field = encoder.encode(readLuauCString(fieldPointer));
      const text = new Uint8Array(luau.HEAPU8.buffer, textPointer, Math.max(length, 0)).slice();
      const componentInEngine = getWasm().loomis_alloc(Math.max(component.length, 1));
      const fieldInEngine = getWasm().loomis_alloc(Math.max(field.length, 1));
      const textInEngine = getWasm().loomis_alloc(Math.max(text.length, 1));
      if (!componentInEngine || !fieldInEngine || !textInEngine) return 0;
      if (component.length > 0) new Uint8Array(getMemory().buffer, componentInEngine, component.length).set(component);
      if (field.length > 0) new Uint8Array(getMemory().buffer, fieldInEngine, field.length).set(field);
      if (text.length > 0) new Uint8Array(getMemory().buffer, textInEngine, text.length).set(text);
      const ok = getWasm().loomis_script_set_text(
        entity,
        componentInEngine, component.length,
        fieldInEngine, field.length,
        textInEngine, text.length,
      );
      getWasm().loomis_free(componentInEngine, Math.max(component.length, 1));
      getWasm().loomis_free(fieldInEngine, Math.max(field.length, 1));
      getWasm().loomis_free(textInEngine, Math.max(text.length, 1));
      return ok;
    }],
    ["raycast3d", "didddddddiii", (_userdata, ox, oy, oz, dx, dy, dz, maxDistance, layerMask, outValuesPointer, maxValues) => {
      if (!getWasm() || !getWasm().loomis_script_raycast3d || maxValues < 8) return 0;
      const outputInEngine = getWasm().loomis_alloc(64);
      if (!outputInEngine) return 0;
      const entity = getWasm().loomis_script_raycast3d(
        ox, oy, oz, dx, dy, dz, maxDistance, layerMask, outputInEngine, 8,
      );
      if (entity > 0) {
        const output = new Float64Array(getMemory().buffer, outputInEngine, 8);
        for (let index = 0; index < 8; index += 1) {
          luau.HEAPF64[(outValuesPointer >> 3) + index] = output[index];
        }
      }
      getWasm().loomis_free(outputInEngine, 64);
      return entity;
    }],
    ["overlap_sphere3d", "iiddddiii", (_userdata, x, y, z, radius, layerMask, outEntitiesPointer, maxCount) => {
      if (!getWasm() || !getWasm().loomis_script_overlap_sphere3d || maxCount <= 0) return 0;
      const capacity = Math.min(maxCount, 128);
      const outputInEngine = getWasm().loomis_alloc(capacity * 8);
      if (!outputInEngine) return 0;
      const count = getWasm().loomis_script_overlap_sphere3d(x, y, z, radius, layerMask, outputInEngine, capacity);
      const capped = Math.max(0, Math.min(count, capacity));
      if (capped > 0) {
        const output = new Float64Array(getMemory().buffer, outputInEngine, capped);
        for (let index = 0; index < capped; index += 1) {
          luau.HEAPF64[(outEntitiesPointer >> 3) + index] = output[index];
        }
      }
      getWasm().loomis_free(outputInEngine, capacity * 8);
      return capped;
    }],
    ["move_and_slide3d", "iiddddii", (_userdata, entity, dx, dy, dz, outValuesPointer, maxValues) => {
      if (!getWasm() || !getWasm().loomis_script_move_and_slide3d || maxValues < 6) return 0;
      const outputInEngine = getWasm().loomis_alloc(48);
      if (!outputInEngine) return 0;
      const ok = getWasm().loomis_script_move_and_slide3d(entity, dx, dy, dz, outputInEngine, 6);
      if (ok) {
        const output = new Float64Array(getMemory().buffer, outputInEngine, 6);
        for (let index = 0; index < 6; index += 1) {
          luau.HEAPF64[(outValuesPointer >> 3) + index] = output[index];
        }
      }
      getWasm().loomis_free(outputInEngine, 48);
      return ok;
    }],
    ["set_move_input", "vidd", (_userdata, x, y) => {
      if (getWasm() && getWasm().loomis_script_set_move_input) getWasm().loomis_script_set_move_input(x, y);
    }],
    ["request_jump", "vi", (_userdata) => {
      if (getWasm() && getWasm().loomis_script_jump) getWasm().loomis_script_jump();
    }],
    ["set_parent", "iidd", (_userdata, child, parent) => {
      if (!getWasm() || !getWasm().loomis_script_set_parent) return 0;
      return getWasm().loomis_script_set_parent(child, parent);
    }],
    ["enter_room", "iiii", (_userdata, roomPointer, entryPointer) => {
      if (!getWasm() || !getWasm().loomis_script_enter_room) return 0;
      const room = encoder.encode(readLuauCString(roomPointer));
      const entry = entryPointer ? encoder.encode(readLuauCString(entryPointer)) : new Uint8Array(0);
      const roomBuffer = Math.max(room.length, 1);
      const entryBuffer = Math.max(entry.length, 1);
      const roomInEngine = getWasm().loomis_alloc(roomBuffer);
      const entryInEngine = getWasm().loomis_alloc(entryBuffer);
      if (!roomInEngine || !entryInEngine) {
        if (roomInEngine) getWasm().loomis_free(roomInEngine, roomBuffer);
        if (entryInEngine) getWasm().loomis_free(entryInEngine, entryBuffer);
        return 0;
      }
      if (room.length > 0) new Uint8Array(getMemory().buffer, roomInEngine, room.length).set(room);
      if (entry.length > 0) new Uint8Array(getMemory().buffer, entryInEngine, entry.length).set(entry);
      const result = getWasm().loomis_script_enter_room(roomInEngine, room.length, entryInEngine, entry.length);
      getWasm().loomis_free(roomInEngine, roomBuffer);
      getWasm().loomis_free(entryInEngine, entryBuffer);
      return result;
    }],
    ["storage_write", "iiii", (_userdata, keyPointer, dataPointer) => {
      if (!getWasm() || !getWasm().loomis_script_storage_write) return 0;
      const key = encoder.encode(readLuauCString(keyPointer));
      const data = encoder.encode(readLuauCString(dataPointer));
      const keyBuffer = Math.max(key.length, 1);
      const dataBuffer = Math.max(data.length, 1);
      const keyInEngine = getWasm().loomis_alloc(keyBuffer);
      const dataInEngine = getWasm().loomis_alloc(dataBuffer);
      if (!keyInEngine || !dataInEngine) {
        if (keyInEngine) getWasm().loomis_free(keyInEngine, keyBuffer);
        if (dataInEngine) getWasm().loomis_free(dataInEngine, dataBuffer);
        return 0;
      }
      if (key.length > 0) new Uint8Array(getMemory().buffer, keyInEngine, key.length).set(key);
      if (data.length > 0) new Uint8Array(getMemory().buffer, dataInEngine, data.length).set(data);
      const result = getWasm().loomis_script_storage_write(keyInEngine, key.length, dataInEngine, data.length);
      getWasm().loomis_free(keyInEngine, keyBuffer);
      getWasm().loomis_free(dataInEngine, dataBuffer);
      return result;
    }],
    ["storage_read", "iiiii", (_userdata, keyPointer, outPointer, capacity) => {
      if (!getWasm() || !getWasm().loomis_script_storage_read) return -1;
      const key = encoder.encode(readLuauCString(keyPointer));
      const keyBuffer = Math.max(key.length, 1);
      const keyInEngine = getWasm().loomis_alloc(keyBuffer);
      if (!keyInEngine) return -1;
      if (key.length > 0) new Uint8Array(getMemory().buffer, keyInEngine, key.length).set(key);
      if (capacity <= 0 || !outPointer) {
        const length = getWasm().loomis_script_storage_read(keyInEngine, key.length, 0, 0);
        getWasm().loomis_free(keyInEngine, keyBuffer);
        return length;
      }
      const outInEngine = getWasm().loomis_alloc(capacity);
      if (!outInEngine) {
        getWasm().loomis_free(keyInEngine, keyBuffer);
        return -1;
      }
      const copied = getWasm().loomis_script_storage_read(keyInEngine, key.length, outInEngine, capacity);
      if (copied > 0) {
        const source = new Uint8Array(getMemory().buffer, outInEngine, copied);
        luau.HEAPU8.set(source, outPointer);
      }
      getWasm().loomis_free(keyInEngine, keyBuffer);
      getWasm().loomis_free(outInEngine, capacity);
      return copied;
    }],
    ["storage_clear", "iii", (_userdata, keyPointer) => {
      if (!getWasm() || !getWasm().loomis_script_storage_clear) return 0;
      const key = encoder.encode(readLuauCString(keyPointer));
      const keyBuffer = Math.max(key.length, 1);
      const keyInEngine = getWasm().loomis_alloc(keyBuffer);
      if (!keyInEngine) return 0;
      if (key.length > 0) new Uint8Array(getMemory().buffer, keyInEngine, key.length).set(key);
      const result = getWasm().loomis_script_storage_clear(keyInEngine, key.length);
      getWasm().loomis_free(keyInEngine, keyBuffer);
      return result;
    }],
    ["audio_play", "iiiidid", (_userdata, assetPointer, channelPointer, volume, loop, fade) => {
      if (!getWasm() || !getWasm().loomis_script_audio_play) return 0;
      const asset = encoder.encode(readLuauCString(assetPointer));
      const channel = encoder.encode(readLuauCString(channelPointer));
      const assetBuffer = Math.max(asset.length, 1);
      const channelBuffer = Math.max(channel.length, 1);
      const assetInEngine = getWasm().loomis_alloc(assetBuffer);
      const channelInEngine = getWasm().loomis_alloc(channelBuffer);
      if (!assetInEngine || !channelInEngine) {
        if (assetInEngine) getWasm().loomis_free(assetInEngine, assetBuffer);
        if (channelInEngine) getWasm().loomis_free(channelInEngine, channelBuffer);
        return 0;
      }
      if (asset.length > 0) new Uint8Array(getMemory().buffer, assetInEngine, asset.length).set(asset);
      if (channel.length > 0) new Uint8Array(getMemory().buffer, channelInEngine, channel.length).set(channel);
      const result = getWasm().loomis_script_audio_play(
        assetInEngine, asset.length, channelInEngine, channel.length, volume, loop, fade,
      );
      getWasm().loomis_free(assetInEngine, assetBuffer);
      getWasm().loomis_free(channelInEngine, channelBuffer);
      return result;
    }],
    ["audio_stop", "iiid", (_userdata, channelPointer, fade) => {
      if (!getWasm() || !getWasm().loomis_script_audio_stop) return 0;
      const channel = encoder.encode(readLuauCString(channelPointer));
      const channelBuffer = Math.max(channel.length, 1);
      const channelInEngine = getWasm().loomis_alloc(channelBuffer);
      if (!channelInEngine) return 0;
      if (channel.length > 0) new Uint8Array(getMemory().buffer, channelInEngine, channel.length).set(channel);
      const result = getWasm().loomis_script_audio_stop(channelInEngine, channel.length, fade);
      getWasm().loomis_free(channelInEngine, channelBuffer);
      return result;
    }],
    ["audio_volume", "iiidd", (_userdata, channelPointer, volume, fade) => {
      if (!getWasm() || !getWasm().loomis_script_audio_volume) return 0;
      const channel = encoder.encode(readLuauCString(channelPointer));
      const channelBuffer = Math.max(channel.length, 1);
      const channelInEngine = getWasm().loomis_alloc(channelBuffer);
      if (!channelInEngine) return 0;
      if (channel.length > 0) new Uint8Array(getMemory().buffer, channelInEngine, channel.length).set(channel);
      const result = getWasm().loomis_script_audio_volume(channelInEngine, channel.length, volume, fade);
      getWasm().loomis_free(channelInEngine, channelBuffer);
      return result;
    }],
    ["tilemap_info", "iiiiii", (_userdata, mapPointer, outWidth, outHeight, outLayers) => {
      if (!getWasm() || !getWasm().loomis_script_tilemap_info) return 0;
      const encoded = encoder.encode(readLuauCString(mapPointer));
      const mapBuffer = Math.max(encoded.length, 1);
      const mapInEngine = getWasm().loomis_alloc(mapBuffer);
      const outInEngine = getWasm().loomis_alloc(12);
      if (!mapInEngine || !outInEngine) {
        if (mapInEngine) getWasm().loomis_free(mapInEngine, mapBuffer);
        if (outInEngine) getWasm().loomis_free(outInEngine, 12);
        return 0;
      }
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, mapInEngine, encoded.length).set(encoded);
      const ok = getWasm().loomis_script_tilemap_info(mapInEngine, encoded.length, outInEngine, outInEngine + 4, outInEngine + 8);
      if (ok) {
        const values = new Uint32Array(getMemory().buffer, outInEngine, 3);
        luau.HEAP32[outWidth >> 2] = values[0];
        luau.HEAP32[outHeight >> 2] = values[1];
        luau.HEAP32[outLayers >> 2] = values[2];
      }
      getWasm().loomis_free(mapInEngine, mapBuffer);
      getWasm().loomis_free(outInEngine, 12);
      return ok;
    }],
    ["tilemap_tileset", "iiiii", (_userdata, mapPointer, outPointer, capacity) => {
      if (!getWasm() || !getWasm().loomis_script_tilemap_tileset) return -1;
      const encoded = encoder.encode(readLuauCString(mapPointer));
      const mapBuffer = Math.max(encoded.length, 1);
      const mapInEngine = getWasm().loomis_alloc(mapBuffer);
      if (!mapInEngine) return -1;
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, mapInEngine, encoded.length).set(encoded);
      if (capacity <= 0 || !outPointer) {
        const length = getWasm().loomis_script_tilemap_tileset(mapInEngine, encoded.length, 0, 0);
        getWasm().loomis_free(mapInEngine, mapBuffer);
        return length;
      }
      const outInEngine = getWasm().loomis_alloc(capacity);
      if (!outInEngine) {
        getWasm().loomis_free(mapInEngine, mapBuffer);
        return -1;
      }
      const copied = getWasm().loomis_script_tilemap_tileset(mapInEngine, encoded.length, outInEngine, capacity);
      if (copied > 0) luau.HEAPU8.set(new Uint8Array(getMemory().buffer, outInEngine, copied), outPointer);
      getWasm().loomis_free(mapInEngine, mapBuffer);
      getWasm().loomis_free(outInEngine, capacity);
      return copied;
    }],
    ["tilemap_layer_name", "iiiiii", (_userdata, mapPointer, layerIndex, outPointer, capacity) => {
      if (!getWasm() || !getWasm().loomis_script_tilemap_layer_name) return -1;
      const encoded = encoder.encode(readLuauCString(mapPointer));
      const mapBuffer = Math.max(encoded.length, 1);
      const mapInEngine = getWasm().loomis_alloc(mapBuffer);
      if (!mapInEngine) return -1;
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, mapInEngine, encoded.length).set(encoded);
      if (capacity <= 0 || !outPointer) {
        const length = getWasm().loomis_script_tilemap_layer_name(mapInEngine, encoded.length, layerIndex, 0, 0);
        getWasm().loomis_free(mapInEngine, mapBuffer);
        return length;
      }
      const outInEngine = getWasm().loomis_alloc(capacity);
      if (!outInEngine) {
        getWasm().loomis_free(mapInEngine, mapBuffer);
        return -1;
      }
      const copied = getWasm().loomis_script_tilemap_layer_name(mapInEngine, encoded.length, layerIndex, outInEngine, capacity);
      if (copied > 0) luau.HEAPU8.set(new Uint8Array(getMemory().buffer, outInEngine, copied), outPointer);
      getWasm().loomis_free(mapInEngine, mapBuffer);
      getWasm().loomis_free(outInEngine, capacity);
      return copied;
    }],
    ["tilemap_layer_tiles", "iiiiii", (_userdata, mapPointer, layerIndex, outPointer, capacity) => {
      if (!getWasm() || !getWasm().loomis_script_tilemap_layer_tiles) return -1;
      const encoded = encoder.encode(readLuauCString(mapPointer));
      const mapBuffer = Math.max(encoded.length, 1);
      const mapInEngine = getWasm().loomis_alloc(mapBuffer);
      if (!mapInEngine) return -1;
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, mapInEngine, encoded.length).set(encoded);
      if (capacity <= 0 || !outPointer) {
        const count = getWasm().loomis_script_tilemap_layer_tiles(mapInEngine, encoded.length, layerIndex, 0, 0);
        getWasm().loomis_free(mapInEngine, mapBuffer);
        return count;
      }
      const bytes = capacity * 4;
      const outInEngine = getWasm().loomis_alloc(bytes);
      if (!outInEngine) {
        getWasm().loomis_free(mapInEngine, mapBuffer);
        return -1;
      }
      const copied = getWasm().loomis_script_tilemap_layer_tiles(mapInEngine, encoded.length, layerIndex, outInEngine, capacity);
      if (copied > 0) luau.HEAPU8.set(new Uint8Array(getMemory().buffer, outInEngine, copied * 4), outPointer);
      getWasm().loomis_free(mapInEngine, mapBuffer);
      getWasm().loomis_free(outInEngine, bytes);
      return copied;
    }],
    ["tilemap_collision", "iiiii", (_userdata, mapPointer, outPointer, capacity) => {
      if (!getWasm() || !getWasm().loomis_script_tilemap_collision) return -1;
      const encoded = encoder.encode(readLuauCString(mapPointer));
      const mapBuffer = Math.max(encoded.length, 1);
      const mapInEngine = getWasm().loomis_alloc(mapBuffer);
      if (!mapInEngine) return -1;
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, mapInEngine, encoded.length).set(encoded);
      if (capacity <= 0 || !outPointer) {
        const count = getWasm().loomis_script_tilemap_collision(mapInEngine, encoded.length, 0, 0);
        getWasm().loomis_free(mapInEngine, mapBuffer);
        return count;
      }
      const outInEngine = getWasm().loomis_alloc(capacity);
      if (!outInEngine) {
        getWasm().loomis_free(mapInEngine, mapBuffer);
        return -1;
      }
      const copied = getWasm().loomis_script_tilemap_collision(mapInEngine, encoded.length, outInEngine, capacity);
      if (copied > 0) luau.HEAPU8.set(new Uint8Array(getMemory().buffer, outInEngine, copied), outPointer);
      getWasm().loomis_free(mapInEngine, mapBuffer);
      getWasm().loomis_free(outInEngine, capacity);
      return copied;
    }],
    ["spawn_prefab", "diiddd", (_userdata, namePointer, x, y, z) => {
      if (!getWasm() || !getWasm().loomis_script_spawn_prefab) return 0;
      const encoded = encoder.encode(readLuauCString(namePointer));
      const nameBuffer = Math.max(encoded.length, 1);
      const nameInEngine = getWasm().loomis_alloc(nameBuffer);
      if (!nameInEngine) return 0;
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, nameInEngine, encoded.length).set(encoded);
      const result = getWasm().loomis_script_spawn_prefab(nameInEngine, encoded.length, x, y, z);
      getWasm().loomis_free(nameInEngine, nameBuffer);
      return result;
    }],
    ["texture_id", "iii", (_userdata, namePointer) => {
      if (!getWasm() || !getWasm().loomis_script_texture_id) return 0;
      const encoded = encoder.encode(readLuauCString(namePointer));
      const nameBuffer = Math.max(encoded.length, 1);
      const nameInEngine = getWasm().loomis_alloc(nameBuffer);
      if (!nameInEngine) return 0;
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, nameInEngine, encoded.length).set(encoded);
      const result = getWasm().loomis_script_texture_id(nameInEngine, encoded.length);
      getWasm().loomis_free(nameInEngine, nameBuffer);
      return result;
    }],
    ["action", "diii", (_userdata, namePointer, mode) => {
      if (!getWasm() || !getWasm().loomis_script_action) return 0;
      const encoded = encoder.encode(readLuauCString(namePointer));
      const buffer = Math.max(encoded.length, 1);
      const pointer = getWasm().loomis_alloc(buffer);
      if (!pointer) return 0;
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, pointer, encoded.length).set(encoded);
      const result = getWasm().loomis_script_action(pointer, encoded.length, mode);
      getWasm().loomis_free(pointer, buffer);
      return result;
    }],
    ["play_animation", "iidii", (_userdata, entity, namePointer, loop) => {
      if (!getWasm() || !getWasm().loomis_script_play_animation) return 0;
      const encoded = encoder.encode(readLuauCString(namePointer));
      const buffer = Math.max(encoded.length, 1);
      const pointer = getWasm().loomis_alloc(buffer);
      if (!pointer) return 0;
      if (encoded.length > 0) new Uint8Array(getMemory().buffer, pointer, encoded.length).set(encoded);
      const result = getWasm().loomis_script_play_animation(entity, pointer, encoded.length, loop);
      getWasm().loomis_free(pointer, buffer);
      return result;
    }],
    ];

    const pointer = luau._malloc((HOST_CALLBACKS.length + 1) * 4);
    if (!pointer) return 0;
    const words = pointer >> 2;
    luau.HEAP32[words] = 0; // userdata
    for (let index = 0; index < HOST_CALLBACKS.length; index += 1) {
      const entry = HOST_CALLBACKS[index];
      luau.HEAP32[words + 1 + index] = luau.addFunction(entry[2], entry[1]);
    }
    return pointer;
  }

  globalThis.LoomisLuauHost = {
    EXPECTED_ABI_VERSION,
    install: installLuauHostBridge,
  };
})();
