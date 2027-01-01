// Native Luau script bridge for Loomis.
//
// A context owns one pinned Luau VM and one loaded project script. Engine functions are
// registered as direct typed closures calling host callbacks; no JSON or per-value
// serialization crosses the boundary. See ADR 0002.

#include "lua.h"
#include "lualib.h"
#include "luacode.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

extern "C" {

// Increment when the host<->Luau C ABI structs or semantics change. The browser host checks
// this before parsing behavior declarations so a stale cached luau_web.mjs fails clearly.
int loomis_luau_bridge_abi_version(void) { return 12; }

typedef struct LoomisScriptHost {
    void* userdata;
    void (*log_message)(void* userdata, const char* message);
    double (*input_axis)(void* userdata, int axis);
    void (*move_player)(void* userdata, double dx, double dy);
    void (*orbit_camera)(void* userdata, double yaw, double pitch, double zoom);
    double (*find_entity)(void* userdata, const char* name);
    int (*get_position2d)(void* userdata, double entity, double* out_x, double* out_y);
    int (*set_position2d)(void* userdata, double entity, double x, double y);
    int (*get_position3d)(void* userdata, double entity, double* out_x, double* out_y, double* out_z);
    int (*set_position3d)(void* userdata, double entity, double x, double y, double z);
    void (*play_sound)(void* userdata, int sound, double volume, int loop);
    int (*get_field)(void* userdata, double entity, const char* component, const char* field, double* out_number, int* out_boolean);
    int (*set_field)(void* userdata, double entity, const char* component, const char* field, int is_boolean, double number, int boolean);
    int (*query_count)(void* userdata, const char* c1, const char* c2, const char* c3);
    double (*query_entity)(void* userdata, const char* c1, const char* c2, const char* c3, int index);
    int (*despawn)(void* userdata, double entity);
    int (*is_alive)(void* userdata, double entity);
    double (*spawn)(void* userdata);
    int (*insert)(void* userdata, double entity, const char* component);
    int (*remove)(void* userdata, double entity, const char* component);
    int (*get_vector)(void* userdata, double entity, const char* component, const char* field, double* out_values, int max_values);
    int (*set_vector)(void* userdata, double entity, const char* component, const char* field, const double* values, int count);
    int (*get_scale3d)(void* userdata, double entity, double* out_x, double* out_y, double* out_z);
    int (*set_scale3d)(void* userdata, double entity, double x, double y, double z);
    int (*emit_event)(void* userdata, const char* name, int kind, double number, int boolean, const char* text);
    double (*mesh_handle)(void* userdata, const char* name);
    void (*set_hud)(void* userdata, int slot, const char* text);
    void (*set_hud_panel)(void* userdata, const char* label, double value, double max);
    int (*load_module)(void* userdata, const char* name, char* buffer, int capacity);
    int (*get_text)(void* userdata, double entity, const char* component, const char* field, char* out, int capacity);
    int (*set_text)(void* userdata, double entity, const char* component, const char* field, const char* text, int length);
    double (*raycast3d)(void* userdata, double ox, double oy, double oz, double dx, double dy, double dz, double max_distance, unsigned int layer_mask, double* out_values, int max_values);
    int (*overlap_sphere3d)(void* userdata, double x, double y, double z, double radius, unsigned int layer_mask, double* out_entities, int max_count);
    int (*move_and_slide3d)(void* userdata, double entity, double dx, double dy, double dz, double* out_values, int max_values);
    void (*set_move_input)(void* userdata, double x, double y);
    void (*request_jump)(void* userdata);
    int (*set_parent)(void* userdata, double child, double parent);
    int (*enter_room)(void* userdata, const char* room, const char* entry);
    int (*storage_write)(void* userdata, const char* key, const char* data);
    int (*storage_read)(void* userdata, const char* key, char* out, int capacity);
    int (*storage_clear)(void* userdata, const char* key);
    int (*audio_play)(void* userdata, const char* asset, const char* channel, double volume, int loop, double fade);
    int (*audio_stop)(void* userdata, const char* channel, double fade);
    int (*audio_volume)(void* userdata, const char* channel, double volume, double fade);
    int (*tilemap_info)(void* userdata, const char* map, uint32_t* out_width, uint32_t* out_height, uint32_t* out_layers);
    int (*tilemap_tileset)(void* userdata, const char* map, char* out, int capacity);
    int (*tilemap_layer_name)(void* userdata, const char* map, int layer_index, char* out, int capacity);
    int (*tilemap_layer_tiles)(void* userdata, const char* map, int layer_index, uint32_t* out, int capacity);
    int (*tilemap_collision)(void* userdata, const char* map, unsigned char* out, int capacity);
    double (*spawn_prefab)(void* userdata, const char* prefab, double x, double y, double z);
    unsigned int (*texture_id)(void* userdata, const char* name);
    double (*action)(void* userdata, const char* action, int mode);
    int (*play_animation)(void* userdata, double entity, const char* clip, int loop);
} LoomisScriptHost;

typedef struct LoomisBehaviorParamMeta {
    const char* name;
    size_t name_length;
    const char* label;
    size_t label_length;
    int kind;
    int has_default;
    int default_kind;
    double default_number;
    int default_boolean;
    const char* default_text;
    size_t default_text_length;
    int has_min;
    double min_value;
    int has_max;
    double max_value;
    int has_step;
    double step_value;
    const char* const* options;
    const size_t* option_lengths;
    size_t option_count;
    const char* schema;
    size_t schema_length;
} LoomisBehaviorParamMeta;

typedef struct LoomisBehaviorDeclarationMeta {
    const char* name;
    size_t name_length;
    const char* label;
    size_t label_length;
    const char* error;
    size_t error_length;
    const LoomisBehaviorParamMeta* params;
    size_t param_count;
} LoomisBehaviorDeclarationMeta;

typedef struct LoomisBehaviorValueField {
    const char* name;
    size_t name_length;
    int kind;
    double number;
    int boolean;
    const char* text;
    size_t text_length;
} LoomisBehaviorValueField;

typedef struct LoomisBehaviorParamValue {
    const char* name;
    size_t name_length;
    int kind;
    double number;
    int boolean;
    const char* text;
    size_t text_length;
    const LoomisBehaviorValueField* fields;
    size_t field_count;
} LoomisBehaviorParamValue;

struct LoomisEventSubscription {
    int id;
    std::string name;
    int callback_ref;
};

struct LoomisCoroutineEntry {
    int id;
    int thread_ref;
    lua_State* thread;
    double wake_time;
    bool waiting;
    bool cancelled;
};

struct LoomisAllocator {
    size_t used = 0;
    size_t peak = 0;
    size_t limit = 16 * 1024 * 1024;
    bool exceeded = false;
};

static void* loomis_lua_alloc(void* userdata, void* pointer, size_t old_size, size_t new_size) {
    LoomisAllocator* allocator = static_cast<LoomisAllocator*>(userdata);
    if (!allocator) return nullptr;
    if (new_size == 0) {
        if (pointer) {
            std::free(pointer);
            allocator->used = allocator->used >= old_size ? allocator->used - old_size : 0;
        }
        return nullptr;
    }
    const size_t base = pointer && allocator->used >= old_size ? allocator->used - old_size : (pointer ? 0 : allocator->used);
    if (allocator->limit > 0 && (new_size > allocator->limit || base > allocator->limit - new_size)) {
        allocator->exceeded = true;
        return nullptr;
    }
    void* result = std::realloc(pointer, new_size);
    if (result) {
        allocator->used = base + new_size;
        if (allocator->used > allocator->peak) allocator->peak = allocator->used;
    }
    return result;
}

struct LoomisBehaviorParamData {
    std::string name;
    std::string label;
    int kind = -1;
    bool has_default = false;
    int default_kind = 0;
    double default_number = 0.0;
    bool default_boolean = false;
    std::string default_text;
    bool has_min = false;
    double min_value = 0.0;
    bool has_max = false;
    double max_value = 0.0;
    bool has_step = false;
    double step_value = 0.0;
    std::vector<std::string> options;
    std::string schema;
};

struct LoomisBehaviorData {
    bool present = false;
    std::string error;
    std::string name;
    std::string label;
    std::vector<LoomisBehaviorParamData> params;
};

typedef struct LoomisLuauContext {
    lua_State* state;
    LoomisScriptHost host;
    int update_ref;
    int start_ref;
    int destroy_ref;
    int frame_ref;
    int save_ref;
    int load_ref;
    int require_cache_ref;
    double elapsed;
    double delta;
    lua_State* active_thread;
    int next_subscription_id;
    int next_coroutine_id;
    int check_budget;
    double time_budget;
    int guard_depth;
    int guard_checks;
    double guard_deadline;
    LoomisAllocator allocator;
    std::vector<LoomisEventSubscription> subscriptions;
    std::vector<LoomisCoroutineEntry> coroutines;
    LoomisBehaviorData behavior;
    int behavior_start_ref;
    int behavior_update_ref;
    int behavior_destroy_ref;
    std::vector<LoomisBehaviorParamMeta> behavior_param_meta;
    std::vector<const char*> behavior_option_ptrs;
    std::vector<size_t> behavior_option_lengths;
    LoomisBehaviorDeclarationMeta behavior_meta;
} LoomisLuauContext;

static LoomisLuauContext* context_from_upvalue(lua_State* state) {
    return static_cast<LoomisLuauContext*>(lua_touserdata(state, lua_upvalueindex(1)));
}

static void guard_interrupt(lua_State* state, int gc) {
    if (gc >= 0) return;
    lua_Callbacks* callbacks = lua_callbacks(state);
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(callbacks ? callbacks->userdata : nullptr);
    if (!context || context->guard_depth <= 0) return;
    context->guard_checks += 1;
    if (context->check_budget > 0 && context->guard_checks > context->check_budget) {
        lua_rawcheckstack(state, 1);
        luaL_error(state, "script instruction budget exceeded (limit=%d safepoints)", context->check_budget);
    }
    if (context->time_budget > 0.0 && (context->guard_checks & 31) == 0 &&
        lua_clock() > context->guard_deadline) {
        lua_rawcheckstack(state, 1);
        luaL_error(state, "script time budget exceeded (limit=%d ms)", static_cast<int>(context->time_budget * 1000.0 + 0.5));
    }
}

static void configure_guard(LoomisLuauContext* context) {
    if (!context || !context->state) return;
    lua_Callbacks* callbacks = lua_callbacks(context->state);
    if (!callbacks) return;
    callbacks->userdata = context;
    callbacks->interrupt =
        (context->check_budget > 0 || context->time_budget > 0.0) ? &guard_interrupt : nullptr;
}

static void begin_guard(LoomisLuauContext* context) {
    if (!context) return;
    if (context->guard_depth == 0) {
        context->guard_checks = 0;
        context->allocator.exceeded = false;
        context->guard_deadline =
            context->time_budget > 0.0 ? lua_clock() + context->time_budget : 0.0;
    }
    context->guard_depth += 1;
}

static void end_guard(LoomisLuauContext* context) {
    if (context && context->guard_depth > 0) context->guard_depth -= 1;
}

static int script_log(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (context && context->host.log_message) {
        const char* message = lua_tostring(state, 1);
        context->host.log_message(context->host.userdata, message ? message : "");
    }
    return 0;
}

static int script_traceback(lua_State* state);

static const char kModuleLoadingSentinel = 0;

static std::string normalize_module_name(const char* raw_name) {
    std::string name = raw_name ? raw_name : "";
    while (name.size() >= 2 && name[0] == '.' && name[1] == '/') name.erase(0, 2);
    while (!name.empty() && name[0] == '/') name.erase(0, 1);
    if (name.size() > 5 && name.compare(name.size() - 5, 5, ".luau") == 0) {
        name.erase(name.size() - 5);
    }
    return name;
}

static bool load_module_source(LoomisLuauContext* context, const char* name, std::vector<char>& source) {
    if (!context || !context->host.load_module || !name) return false;
    int size = context->host.load_module(context->host.userdata, name, nullptr, 0);
    if (size < 0) return false;
    source.resize(static_cast<size_t>(size));
    if (size == 0) return true;
    int copied = context->host.load_module(context->host.userdata, name, source.data(), size);
    return copied == size;
}

static int script_require(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* raw_name = lua_tostring(state, 1);
    if (!context || !raw_name || context->require_cache_ref == LUA_NOREF) {
        luaL_error(state, "require is unavailable in this script");
        return 0;
    }
    std::string module_name = normalize_module_name(raw_name);
    if (module_name.empty()) {
        luaL_error(state, "require: invalid module name");
        return 0;
    }
    lua_getref(state, context->require_cache_ref);
    const int cache_index = lua_gettop(state);
    lua_getfield(state, cache_index, module_name.c_str());
    if (!lua_isnil(state, -1)) {
        if (lua_islightuserdata(state, -1) && lua_touserdata(state, -1) == &kModuleLoadingSentinel) {
            luaL_error(state, "require: cyclic dependency loading module '%s'", module_name.c_str());
            return 0;
        }
        lua_remove(state, cache_index);
        return 1;
    }
    lua_pop(state, 1);
    lua_pushlightuserdata(state, const_cast<char*>(&kModuleLoadingSentinel));
    lua_setfield(state, cache_index, module_name.c_str());

    std::vector<char> source;
    if (!load_module_source(context, module_name.c_str(), source)) {
        lua_pushnil(state);
        lua_setfield(state, cache_index, module_name.c_str());
        luaL_error(state, "require: module '%s' was not found", module_name.c_str());
        return 0;
    }
    if (source.empty()) {
        lua_pushnil(state);
        lua_setfield(state, cache_index, module_name.c_str());
        luaL_error(state, "require: module '%s' is empty", module_name.c_str());
        return 0;
    }
    size_t bytecode_size = 0;
    char* bytecode = luau_compile(source.data(), source.size(), nullptr, &bytecode_size);
    if (!bytecode) {
        lua_pushnil(state);
        lua_setfield(state, cache_index, module_name.c_str());
        luaL_error(state, "require: module '%s' failed to compile", module_name.c_str());
        return 0;
    }
    lua_pushcfunction(state, script_traceback, "_traceback");
    const int handler_index = lua_gettop(state);
    std::string chunk_name = "=" + module_name + ".luau";
    int load_status = luau_load(state, chunk_name.c_str(), bytecode, bytecode_size, 0);
    std::free(bytecode);
    if (load_status != LUA_OK) {
        std::string message = "module load failed";
        if (const char* text = lua_tostring(state, -1)) message = text;
        lua_settop(state, cache_index);
        lua_pushnil(state);
        lua_setfield(state, cache_index, module_name.c_str());
        luaL_error(state, "require: module '%s' failed to load: %s", module_name.c_str(), message.c_str());
        return 0;
    }
    begin_guard(context);
    int call_status = lua_pcall(state, 0, 1, handler_index);
    end_guard(context);
    if (call_status != LUA_OK) {
        std::string message = "module failed";
        if (const char* text = lua_tostring(state, -1)) message = text;
        lua_settop(state, cache_index);
        lua_pushnil(state);
        lua_setfield(state, cache_index, module_name.c_str());
        luaL_error(state, "require: module '%s' failed: %s", module_name.c_str(), message.c_str());
        return 0;
    }
    if (lua_isnil(state, -1)) {
        lua_pop(state, 1);
        lua_pushboolean(state, 1);
    }
    lua_pushvalue(state, -1);
    lua_setfield(state, cache_index, module_name.c_str());
    lua_remove(state, -2); // handler
    lua_remove(state, cache_index); // cache table
    return 1;
}

static int script_traceback(lua_State* state) {
    const char* message = lua_tostring(state, 1);
    if (!message) message = "non-string Luau error";
    luaL_traceback(state, state, message, 1);
    return 1;
}

static int script_input_axis(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int axis = static_cast<int>(lua_tonumber(state, 1));
    double value = (context && context->host.input_axis) ? context->host.input_axis(context->host.userdata, axis) : 0.0;
    lua_pushnumber(state, value);
    return 1;
}

static int script_move_player(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (context && context->host.move_player) {
        context->host.move_player(context->host.userdata, lua_tonumber(state, 1), lua_tonumber(state, 2));
    }
    return 0;
}

static int script_orbit_camera(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (context && context->host.orbit_camera) {
        context->host.orbit_camera(
            context->host.userdata,
            lua_tonumber(state, 1),
            lua_tonumber(state, 2),
            lua_tonumber(state, 3));
    }
    return 0;
}

static int script_find(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* name = lua_tostring(state, 1);
    double entity = (context && context->host.find_entity && name) ? context->host.find_entity(context->host.userdata, name) : 0.0;
    lua_pushnumber(state, entity);
    return 1;
}

static int script_get_position2d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    double x = 0.0, y = 0.0;
    if (context && context->host.get_position2d &&
        context->host.get_position2d(context->host.userdata, lua_tonumber(state, 1), &x, &y)) {
        lua_pushnumber(state, x);
        lua_pushnumber(state, y);
        return 2;
    }
    lua_pushnil(state);
    return 1;
}

static int script_set_position2d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int ok = context && context->host.set_position2d &&
        context->host.set_position2d(context->host.userdata, lua_tonumber(state, 1), lua_tonumber(state, 2), lua_tonumber(state, 3));
    lua_pushboolean(state, ok);
    return 1;
}

static int script_get_position3d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    double x = 0.0, y = 0.0, z = 0.0;
    if (context && context->host.get_position3d &&
        context->host.get_position3d(context->host.userdata, lua_tonumber(state, 1), &x, &y, &z)) {
        lua_pushnumber(state, x);
        lua_pushnumber(state, y);
        lua_pushnumber(state, z);
        return 3;
    }
    lua_pushnil(state);
    return 1;
}

static int script_set_position3d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int ok = context && context->host.set_position3d &&
        context->host.set_position3d(context->host.userdata, lua_tonumber(state, 1), lua_tonumber(state, 2), lua_tonumber(state, 3), lua_tonumber(state, 4));
    lua_pushboolean(state, ok);
    return 1;
}

static int script_play_sound(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (context && context->host.play_sound) {
        context->host.play_sound(
            context->host.userdata,
            static_cast<int>(lua_tonumber(state, 1)),
            lua_tonumber(state, 2),
            static_cast<int>(lua_tonumber(state, 3)));
    }
    return 0;
}

static int script_get_field(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    double number = 0.0;
    int boolean = 0;
    const char* component = lua_tostring(state, 2);
    const char* field = lua_tostring(state, 3);
    int kind = (context && context->host.get_field && component && field)
        ? context->host.get_field(context->host.userdata, lua_tonumber(state, 1), component, field, &number, &boolean)
        : 0;
    if (kind == 1) {
        lua_pushnumber(state, number);
    } else if (kind == 2) {
        lua_pushboolean(state, boolean);
    } else {
        lua_pushnil(state);
    }
    return 1;
}

static int script_set_field(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* component = lua_tostring(state, 2);
    const char* field = lua_tostring(state, 3);
    int is_boolean = lua_isboolean(state, 4) ? 1 : 0;
    double number = is_boolean ? 0.0 : lua_tonumber(state, 4);
    int boolean = is_boolean ? (lua_toboolean(state, 4) ? 1 : 0) : 0;
    int ok = (context && context->host.set_field && component && field)
        ? context->host.set_field(context->host.userdata, lua_tonumber(state, 1), component, field, is_boolean, number, boolean)
        : 0;
    lua_pushboolean(state, ok);
    return 1;
}

static int script_get_text(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* component = lua_tostring(state, 2);
    const char* field = lua_tostring(state, 3);
    if (!context || !context->host.get_text || !component || !field) {
        lua_pushnil(state);
        return 1;
    }
    char buffer[256];
    int length = context->host.get_text(context->host.userdata, lua_tonumber(state, 1), component, field, buffer, sizeof(buffer));
    if (length < 0) {
        lua_pushnil(state);
        return 1;
    }
    lua_pushlstring(state, buffer, static_cast<size_t>(length));
    return 1;
}

static int script_set_text(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* component = lua_tostring(state, 2);
    const char* field = lua_tostring(state, 3);
    const char* text = lua_tostring(state, 4);
    int ok = 0;
    if (context && context->host.set_text && component && field && text) {
        ok = context->host.set_text(context->host.userdata, lua_tonumber(state, 1), component, field, text, static_cast<int>(std::strlen(text)));
    }
    lua_pushboolean(state, ok);
    return 1;
}

static void push_loomis_vec3_table(lua_State* state, double x, double y, double z) {
    lua_createtable(state, 3, 3);
    lua_pushnumber(state, x);
    lua_rawseti(state, -2, 1);
    lua_pushnumber(state, y);
    lua_rawseti(state, -2, 2);
    lua_pushnumber(state, z);
    lua_rawseti(state, -2, 3);
    lua_pushnumber(state, x);
    lua_setfield(state, -2, "x");
    lua_pushnumber(state, y);
    lua_setfield(state, -2, "y");
    lua_pushnumber(state, z);
    lua_setfield(state, -2, "z");
}

static const char* loomis_hit_kind_name(double code) {
    switch (static_cast<int>(code)) {
        case 1: return "box";
        case 2: return "sphere";
        case 3: return "terrain";
        case 4: return "sdf";
        case 5: return "voxel";
        case 6: return "mesh";
        default: return "unknown";
    }
}

static int read_host_string(
    int (*callback)(void* userdata, const char* map, char* out, int capacity),
    void* userdata,
    const char* map,
    std::string& result
) {
    if (!callback || !map) return -1;
    int length = callback(userdata, map, nullptr, 0);
    if (length < 0) return -1;
    result.resize(static_cast<size_t>(length));
    if (length == 0) return 0;
    int copied = callback(userdata, map, result.data(), length);
    if (copied != length) return -1;
    return copied;
}

static int resolve_tilemap_layer(lua_State* state, LoomisLuauContext* context, const char* map, int arg_index, uint32_t layer_count) {
    if (lua_type(state, arg_index) == LUA_TNUMBER) {
        int index = static_cast<int>(lua_tonumber(state, arg_index)) - 1;
        if (index < 0 || static_cast<uint32_t>(index) >= layer_count) return -1;
        return index;
    }
    const char* wanted = lua_tostring(state, arg_index);
    if (!wanted || !context->host.tilemap_layer_name) return -1;
    for (uint32_t index = 0; index < layer_count; ++index) {
        int length = context->host.tilemap_layer_name(context->host.userdata, map, static_cast<int>(index), nullptr, 0);
        if (length < 0) continue;
        std::vector<char> name(static_cast<size_t>(length));
        if (length > 0) {
            int copied = context->host.tilemap_layer_name(context->host.userdata, map, static_cast<int>(index), name.data(), length);
            if (copied != length) continue;
        }
        if (std::string(name.begin(), name.end()) == wanted) return static_cast<int>(index);
    }
    return -1;
}

static bool query_action(lua_State* state, int name_index, int mode) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* name = lua_tostring(state, name_index);
    if (!context || !context->host.action || !name) return false;
    return context->host.action(context->host.userdata, name, mode) != 0.0;
}

static int script_action_held(lua_State* state) {
    lua_pushboolean(state, query_action(state, 1, 0));
    return 1;
}

static int script_action_pressed(lua_State* state) {
    lua_pushboolean(state, query_action(state, 1, 1));
    return 1;
}

static int script_action_released(lua_State* state) {
    lua_pushboolean(state, query_action(state, 1, 2));
    return 1;
}

static int script_action_axis(lua_State* state) {
    const double negative = query_action(state, 1, 0) ? 1.0 : 0.0;
    const double positive = query_action(state, 2, 0) ? 1.0 : 0.0;
    lua_pushnumber(state, static_cast<double>(positive - negative));
    return 1;
}

static int script_play_animation(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* clip = lua_tostring(state, 2);
    if (!context || !context->host.play_animation || !clip) {
        lua_pushboolean(state, 0);
        return 1;
    }
    int loop = -1;
    if (lua_isnoneornil(state, 3)) {
        loop = -1;
    } else if (lua_isboolean(state, 3)) {
        loop = lua_toboolean(state, 3) ? 1 : 0;
    } else {
        loop = lua_tonumber(state, 3) != 0.0 ? 1 : 0;
    }
    const int ok = context->host.play_animation(context->host.userdata, lua_tonumber(state, 1), clip, loop);
    lua_pushboolean(state, ok != 0);
    return 1;
}

static int script_texture(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* name = lua_tostring(state, 1);
    unsigned int id = (context && context->host.texture_id && name)
        ? context->host.texture_id(context->host.userdata, name)
        : 0;
    lua_pushnumber(state, static_cast<double>(id));
    return 1;
}

static int script_spawn_prefab(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* prefab = lua_tostring(state, 1);
    if (!context || !context->host.spawn_prefab || !prefab) {
        lua_pushnumber(state, 0);
        return 1;
    }
    const double x = lua_isnoneornil(state, 2) ? 0.0 : lua_tonumber(state, 2);
    const double y = lua_isnoneornil(state, 3) ? 0.0 : lua_tonumber(state, 3);
    const double z = lua_isnoneornil(state, 4) ? 0.0 : lua_tonumber(state, 4);
    const double entity = context->host.spawn_prefab(context->host.userdata, prefab, x, y, z);
    lua_pushnumber(state, entity > 0.0 ? entity : 0.0);
    return 1;
}

static int script_tilemap_info(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* map = lua_tostring(state, 1);
    uint32_t width = 0, height = 0, layers = 0;
    if (!context || !context->host.tilemap_info || !map ||
        !context->host.tilemap_info(context->host.userdata, map, &width, &height, &layers)) {
        lua_pushnil(state);
        return 1;
    }
    lua_createtable(state, 0, 4);
    lua_pushnumber(state, static_cast<double>(width));
    lua_setfield(state, -2, "width");
    lua_pushnumber(state, static_cast<double>(height));
    lua_setfield(state, -2, "height");
    std::string tileset;
    if (read_host_string(context->host.tilemap_tileset, context->host.userdata, map, tileset) >= 0) {
        lua_pushlstring(state, tileset.data(), tileset.size());
        lua_setfield(state, -2, "tileset");
    } else {
        lua_pushnil(state);
        lua_setfield(state, -2, "tileset");
    }
    lua_createtable(state, static_cast<int>(layers), 0);
    for (uint32_t index = 0; index < layers; ++index) {
        if (!context->host.tilemap_layer_name) break;
        int length = context->host.tilemap_layer_name(context->host.userdata, map, static_cast<int>(index), nullptr, 0);
        if (length < 0) continue;
        std::vector<char> buffer(static_cast<size_t>(length));
        if (length > 0) {
            int copied = context->host.tilemap_layer_name(context->host.userdata, map, static_cast<int>(index), buffer.data(), length);
            if (copied != length) continue;
        }
        lua_pushlstring(state, buffer.data(), buffer.size());
        lua_rawseti(state, -2, static_cast<int>(index + 1));
    }
    lua_setfield(state, -2, "layers");
    return 1;
}

static int script_tilemap_rows(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* map = lua_tostring(state, 1);
    uint32_t width = 0, height = 0, layer_count = 0;
    if (!context || !context->host.tilemap_info || !context->host.tilemap_layer_tiles || !map ||
        !context->host.tilemap_info(context->host.userdata, map, &width, &height, &layer_count)) {
        lua_pushnil(state);
        return 1;
    }
    int layer_index = resolve_tilemap_layer(state, context, map, 2, layer_count);
    if (layer_index < 0) {
        lua_pushnil(state);
        return 1;
    }
    int count = context->host.tilemap_layer_tiles(context->host.userdata, map, layer_index, nullptr, 0);
    if (count < 0 || static_cast<uint32_t>(count) != width * height) {
        lua_pushnil(state);
        return 1;
    }
    std::vector<uint32_t> tiles(static_cast<size_t>(count));
    if (count > 0) {
        int copied = context->host.tilemap_layer_tiles(context->host.userdata, map, layer_index, tiles.data(), count);
        if (copied != count) {
            lua_pushnil(state);
            return 1;
        }
    }
    lua_createtable(state, static_cast<int>(height), 0);
    for (uint32_t row = 0; row < height; ++row) {
        lua_createtable(state, static_cast<int>(width), 0);
        for (uint32_t column = 0; column < width; ++column) {
            lua_pushnumber(state, static_cast<double>(tiles[static_cast<size_t>(row) * width + column]));
            lua_rawseti(state, -2, static_cast<int>(column + 1));
        }
        lua_rawseti(state, -2, static_cast<int>(row + 1));
    }
    return 1;
}

static int script_tilemap_collision(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* map = lua_tostring(state, 1);
    uint32_t width = 0, height = 0, layer_count = 0;
    if (!context || !context->host.tilemap_info || !context->host.tilemap_collision || !map ||
        !context->host.tilemap_info(context->host.userdata, map, &width, &height, &layer_count)) {
        lua_pushnil(state);
        return 1;
    }
    int count = context->host.tilemap_collision(context->host.userdata, map, nullptr, 0);
    if (count < 0 || static_cast<uint32_t>(count) != width * height) {
        lua_pushnil(state);
        return 1;
    }
    std::vector<unsigned char> flags(static_cast<size_t>(count));
    if (count > 0) {
        int copied = context->host.tilemap_collision(context->host.userdata, map, flags.data(), count);
        if (copied != count) {
            lua_pushnil(state);
            return 1;
        }
    }
    lua_createtable(state, static_cast<int>(height), 0);
    for (uint32_t row = 0; row < height; ++row) {
        lua_createtable(state, static_cast<int>(width), 0);
        for (uint32_t column = 0; column < width; ++column) {
            lua_pushnumber(state, static_cast<double>(flags[static_cast<size_t>(row) * width + column]));
            lua_rawseti(state, -2, static_cast<int>(column + 1));
        }
        lua_rawseti(state, -2, static_cast<int>(row + 1));
    }
    return 1;
}

static int script_raycast3d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (!context || !context->host.raycast3d) {
        lua_pushnil(state);
        return 1;
    }
    const int argc = lua_gettop(state);
    const double max_distance = (argc >= 7 && lua_type(state, 7) == LUA_TNUMBER) ? lua_tonumber(state, 7) : 1000.0;
    const unsigned int layer_mask = (argc >= 8 && lua_type(state, 8) == LUA_TNUMBER)
        ? static_cast<unsigned int>(lua_tonumber(state, 8))
        : 0xffffffffu;
    double values[8] = {0, 0, 0, 0, 0, 0, 0, 0};
    const double entity = context->host.raycast3d(
        context->host.userdata,
        lua_tonumber(state, 1),
        lua_tonumber(state, 2),
        lua_tonumber(state, 3),
        lua_tonumber(state, 4),
        lua_tonumber(state, 5),
        lua_tonumber(state, 6),
        max_distance,
        layer_mask,
        values,
        8);
    if (!(entity > 0.0)) {
        lua_pushnil(state);
        return 1;
    }
    lua_createtable(state, 0, 5);
    lua_pushnumber(state, entity);
    lua_setfield(state, -2, "entity");
    lua_pushnumber(state, values[0]);
    lua_setfield(state, -2, "distance");
    push_loomis_vec3_table(state, values[1], values[2], values[3]);
    lua_setfield(state, -2, "point");
    push_loomis_vec3_table(state, values[4], values[5], values[6]);
    lua_setfield(state, -2, "normal");
    lua_pushstring(state, loomis_hit_kind_name(values[7]));
    lua_setfield(state, -2, "kind");
    return 1;
}

static int script_overlap_sphere3d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (!context || !context->host.overlap_sphere3d) {
        lua_createtable(state, 0, 0);
        return 1;
    }
    const int argc = lua_gettop(state);
    const unsigned int layer_mask = (argc >= 6 && lua_type(state, 6) == LUA_TNUMBER)
        ? static_cast<unsigned int>(lua_tonumber(state, 6))
        : 0xffffffffu;
    double entities[128] = {0};
    const int count = context->host.overlap_sphere3d(
        context->host.userdata,
        lua_tonumber(state, 1),
        lua_tonumber(state, 2),
        lua_tonumber(state, 3),
        lua_tonumber(state, 4),
        layer_mask,
        entities,
        128);
    const int capped = count < 0 ? 0 : (count > 128 ? 128 : count);
    lua_createtable(state, capped, 0);
    for (int index = 0; index < capped; ++index) {
        lua_pushnumber(state, entities[index]);
        lua_rawseti(state, -2, index + 1);
    }
    return 1;
}

static int script_move_and_slide3d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (!context || !context->host.move_and_slide3d) {
        lua_pushnil(state);
        return 1;
    }
    double values[6] = {0, 0, 0, 0, 0, 0};
    const int ok = context->host.move_and_slide3d(
        context->host.userdata,
        lua_tonumber(state, 1),
        lua_tonumber(state, 2),
        lua_tonumber(state, 3),
        lua_tonumber(state, 4),
        values,
        6);
    if (!ok) {
        lua_pushnil(state);
        return 1;
    }
    lua_createtable(state, 0, 4);
    push_loomis_vec3_table(state, values[0], values[1], values[2]);
    lua_setfield(state, -2, "position");
    lua_pushboolean(state, values[3] != 0.0);
    lua_setfield(state, -2, "grounded");
    lua_pushboolean(state, values[4] != 0.0);
    lua_setfield(state, -2, "collided");
    lua_pushnumber(state, values[5]);
    lua_setfield(state, -2, "hits");
    return 1;
}

static int script_set_move_input(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (context && context->host.set_move_input) {
        const double x = lua_tonumber(state, 1);
        const double y = lua_tonumber(state, 2);
        context->host.set_move_input(context->host.userdata, x, y);
    }
    return 0;
}

static int script_request_jump(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (context && context->host.request_jump) {
        context->host.request_jump(context->host.userdata);
    }
    return 0;
}

static int script_set_parent(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int ok = (context && context->host.set_parent)
        ? context->host.set_parent(context->host.userdata, lua_tonumber(state, 1), lua_tonumber(state, 2))
        : 0;
    lua_pushboolean(state, ok);
    return 1;
}

static int script_enter_room(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* room = lua_tostring(state, 1);
    const char* entry = lua_gettop(state) >= 2 ? lua_tostring(state, 2) : "";
    if (!entry) entry = "";
    int ok = (context && context->host.enter_room && room)
        ? context->host.enter_room(context->host.userdata, room, entry)
        : 0;
    lua_pushboolean(state, ok != 0);
    return 1;
}

static int script_storage_write(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* key = lua_tostring(state, 1);
    size_t data_length = 0;
    const char* data = lua_tolstring(state, 2, &data_length);
    if (!context || !context->host.storage_write || !key || !data) {
        lua_pushboolean(state, 0);
        return 1;
    }
    // Storage keys/values are UTF-8 text (JSON saves). Embedded NUL is not supported.
    if (std::strlen(data) != data_length) {
        lua_pushboolean(state, 0);
        return 1;
    }
    int ok = context->host.storage_write(context->host.userdata, key, data);
    lua_pushboolean(state, ok != 0);
    return 1;
}

static int script_storage_read(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* key = lua_tostring(state, 1);
    if (!context || !context->host.storage_read || !key) {
        lua_pushnil(state);
        return 1;
    }
    int length = context->host.storage_read(context->host.userdata, key, nullptr, 0);
    if (length < 0) {
        lua_pushnil(state);
        return 1;
    }
    if (length == 0) {
        lua_pushlstring(state, "", 0);
        return 1;
    }
    std::vector<char> buffer(static_cast<size_t>(length));
    int copied = context->host.storage_read(context->host.userdata, key, buffer.data(), length);
    if (copied < 0) {
        lua_pushnil(state);
        return 1;
    }
    lua_pushlstring(state, buffer.data(), static_cast<size_t>(copied));
    return 1;
}

static int script_storage_clear(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* key = lua_tostring(state, 1);
    int ok = (context && context->host.storage_clear && key)
        ? context->host.storage_clear(context->host.userdata, key)
        : 0;
    lua_pushboolean(state, ok != 0);
    return 1;
}

static int script_audio_play(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* asset = lua_tostring(state, 1);
    const char* channel = lua_gettop(state) >= 2 ? lua_tostring(state, 2) : nullptr;
    if (!channel || !*channel) channel = asset;
    double volume = lua_isnoneornil(state, 3) ? 1.0 : lua_tonumber(state, 3);
    int loop = lua_isnoneornil(state, 4) ? 0 : (lua_toboolean(state, 4) ? 1 : 0);
    double fade = lua_isnoneornil(state, 5) ? 0.0 : lua_tonumber(state, 5);
    int ok = (context && context->host.audio_play && asset && channel)
        ? context->host.audio_play(context->host.userdata, asset, channel, volume, loop, fade)
        : 0;
    lua_pushboolean(state, ok != 0);
    return 1;
}

static int script_audio_stop(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* channel = lua_tostring(state, 1);
    double fade = lua_isnoneornil(state, 2) ? 0.0 : lua_tonumber(state, 2);
    int ok = (context && context->host.audio_stop && channel)
        ? context->host.audio_stop(context->host.userdata, channel, fade)
        : 0;
    lua_pushboolean(state, ok != 0);
    return 1;
}

static int script_audio_volume(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* channel = lua_tostring(state, 1);
    double volume = lua_isnoneornil(state, 2) ? 1.0 : lua_tonumber(state, 2);
    double fade = lua_isnoneornil(state, 3) ? 0.0 : lua_tonumber(state, 3);
    int ok = (context && context->host.audio_volume && channel)
        ? context->host.audio_volume(context->host.userdata, channel, volume, fade)
        : 0;
    lua_pushboolean(state, ok != 0);
    return 1;
}

static int script_query(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* c1 = lua_tostring(state, 1);
    const char* c2 = lua_tostring(state, 2);
    const char* c3 = lua_tostring(state, 3);
    if (!context || !context->host.query_count || !context->host.query_entity) {
        lua_newtable(state);
        return 1;
    }
    int count = context->host.query_count(context->host.userdata, c1, c2, c3);
    lua_createtable(state, count, 0);
    for (int i = 0; i < count; ++i) {
        lua_pushnumber(state, context->host.query_entity(context->host.userdata, c1, c2, c3, i));
        lua_rawseti(state, -2, i + 1);
    }
    return 1;
}

static int script_despawn(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int ok = context && context->host.despawn ? context->host.despawn(context->host.userdata, lua_tonumber(state, 1)) : 0;
    lua_pushboolean(state, ok);
    return 1;
}

static int script_is_alive(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int alive = context && context->host.is_alive ? context->host.is_alive(context->host.userdata, lua_tonumber(state, 1)) : 0;
    lua_pushboolean(state, alive);
    return 1;
}

static int script_spawn(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    double entity = (context && context->host.spawn) ? context->host.spawn(context->host.userdata) : 0.0;
    lua_pushnumber(state, entity);
    return 1;
}

static int script_insert(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* component = lua_tostring(state, 2);
    int ok = (context && context->host.insert && component)
        ? context->host.insert(context->host.userdata, lua_tonumber(state, 1), component)
        : 0;
    lua_pushboolean(state, ok);
    return 1;
}

static int script_remove(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* component = lua_tostring(state, 2);
    int ok = (context && context->host.remove && component)
        ? context->host.remove(context->host.userdata, lua_tonumber(state, 1), component)
        : 0;
    lua_pushboolean(state, ok);
    return 1;
}

static int script_get_vector(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* component = lua_tostring(state, 2);
    const char* field = lua_tostring(state, 3);
    double values[16];
    int count = (context && context->host.get_vector && component && field)
        ? context->host.get_vector(context->host.userdata, lua_tonumber(state, 1), component, field, values, 16)
        : 0;
    if (count <= 0) {
        lua_pushnil(state);
        return 1;
    }
    lua_createtable(state, count, 0);
    for (int i = 0; i < count; ++i) {
        lua_pushnumber(state, values[i]);
        lua_rawseti(state, -2, i + 1);
    }
    return 1;
}

static int script_set_vector(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* component = lua_tostring(state, 2);
    const char* field = lua_tostring(state, 3);
    int count = lua_objlen(state, 4);
    if (count <= 0 || count > 16) {
        lua_pushboolean(state, 0);
        return 1;
    }
    double values[16];
    for (int i = 0; i < count; ++i) {
        lua_rawgeti(state, 4, i + 1);
        values[i] = lua_tonumber(state, -1);
        lua_pop(state, 1);
    }
    int ok = (context && context->host.set_vector && component && field)
        ? context->host.set_vector(context->host.userdata, lua_tonumber(state, 1), component, field, values, count)
        : 0;
    lua_pushboolean(state, ok);
    return 1;
}

static int script_get_scale3d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    double x = 0.0, y = 0.0, z = 0.0;
    if (context && context->host.get_scale3d &&
        context->host.get_scale3d(context->host.userdata, lua_tonumber(state, 1), &x, &y, &z)) {
        lua_pushnumber(state, x);
        lua_pushnumber(state, y);
        lua_pushnumber(state, z);
        return 3;
    }
    lua_pushnil(state);
    return 1;
}

static int script_set_scale3d(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int argument_count = lua_gettop(state);
    double x = 0.0, y = 0.0, z = 0.0;
    bool valid = argument_count == 2 || argument_count == 4;
    if (argument_count == 2) {
        x = y = z = lua_tonumber(state, 2);
    } else if (argument_count == 4) {
        x = lua_tonumber(state, 2);
        y = lua_tonumber(state, 3);
        z = lua_tonumber(state, 4);
    }
    int ok = valid && context && context->host.set_scale3d &&
        context->host.set_scale3d(context->host.userdata, lua_tonumber(state, 1), x, y, z);
    lua_pushboolean(state, ok);
    return 1;
}

static int script_emit(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* name = lua_tostring(state, 1);
    if (!context || !context->host.emit_event || !name) {
        lua_pushboolean(state, 0);
        return 1;
    }
    int kind = 0;
    double number = 0.0;
    int boolean = 0;
    const char* text = "";
    if (lua_gettop(state) >= 2) {
        int type = lua_type(state, 2);
        if (type == LUA_TNUMBER) {
            kind = 1;
            number = lua_tonumber(state, 2);
        } else if (type == LUA_TBOOLEAN) {
            kind = 2;
            boolean = lua_toboolean(state, 2) ? 1 : 0;
        } else if (type == LUA_TSTRING) {
            kind = 3;
            text = lua_tostring(state, 2);
        } else if (type != LUA_TNIL && type != LUA_TNONE) {
            lua_pushboolean(state, 0);
            return 1;
        }
    }
    int ok = context->host.emit_event(context->host.userdata, name, kind, number, boolean, text ? text : "");
    lua_pushboolean(state, ok);
    return 1;
}

static int script_mesh(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* name = lua_tostring(state, 1);
    double handle = (context && context->host.mesh_handle && name)
        ? context->host.mesh_handle(context->host.userdata, name)
        : 0.0;
    lua_pushnumber(state, handle);
    return 1;
}

static int script_set_hud(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int slot = static_cast<int>(lua_tonumber(state, 1));
    const char* text = lua_tostring(state, 2);
    int ok = context && context->host.set_hud && text;
    if (ok) context->host.set_hud(context->host.userdata, slot, text);
    lua_pushboolean(state, ok);
    return 1;
}

static int script_set_hud_panel(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* label = lua_tostring(state, 1);
    if (!label) label = "";
    double value = lua_tonumber(state, 2);
    double max = lua_tonumber(state, 3);
    int ok = context && context->host.set_hud_panel;
    if (ok) context->host.set_hud_panel(context->host.userdata, label, value, max);
    lua_pushboolean(state, ok);
    return 1;
}

static int script_on(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    const char* name = lua_tostring(state, 1);
    if (!context || !name || !lua_isfunction(state, 2)) {
        lua_pushnumber(state, 0);
        return 1;
    }
    int callback_ref = lua_ref(state, 2);
    int id = context->next_subscription_id++;
    context->subscriptions.push_back(LoomisEventSubscription{ id, std::string(name), callback_ref });
    lua_pushnumber(state, static_cast<double>(id));
    return 1;
}

static int script_off(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    int id = static_cast<int>(lua_tonumber(state, 1));
    if (!context) {
        lua_pushboolean(state, 0);
        return 1;
    }
    for (size_t i = 0; i < context->subscriptions.size(); ++i) {
        if (context->subscriptions[i].id == id) {
            lua_unref(context->state, context->subscriptions[i].callback_ref);
            context->subscriptions.erase(context->subscriptions.begin() + static_cast<ptrdiff_t>(i));
            lua_pushboolean(state, 1);
            return 1;
        }
    }
    lua_pushboolean(state, 0);
    return 1;
}

static int script_time(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    lua_pushnumber(state, context ? context->elapsed : 0.0);
    return 1;
}

static int script_dt(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    lua_pushnumber(state, context ? context->delta : 0.0);
    return 1;
}

static int script_wait(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (!context) return 0;
    double seconds = lua_tonumber(state, 1);
    if (!std::isfinite(seconds) || seconds < 0.0) seconds = 0.0;
    bool found = false;
    for (auto& entry : context->coroutines) {
        if (entry.thread == state) {
            entry.waiting = true;
            entry.wake_time = context->elapsed + seconds;
            found = true;
            break;
        }
    }
    if (!found) {
        luaL_error(state, "loomis.wait must be called inside a loomis.start coroutine");
        return 0;
    }
    return lua_yield(state, 0);
}

static int script_wait_continuation(lua_State* state, int status) {
    (void)state;
    (void)status;
    return 0;
}

static int find_coroutine_index(LoomisLuauContext* context, int id) {
    for (size_t i = 0; i < context->coroutines.size(); ++i) {
        if (context->coroutines[i].id == id) return static_cast<int>(i);
    }
    return -1;
}

static void remove_coroutine_at(LoomisLuauContext* context, size_t index) {
    if (!context || !context->state || index >= context->coroutines.size()) return;
    int ref = context->coroutines[index].thread_ref;
    context->coroutines.erase(context->coroutines.begin() + static_cast<ptrdiff_t>(index));
    if (ref != LUA_NOREF) lua_unref(context->state, ref);
}

static void log_lua_error(LoomisLuauContext* context, const char* prefix, lua_State* source) {
    if (!context || !context->host.log_message || !source) return;
    const char* message = lua_tostring(source, -1);
    if (!message) message = "non-string Luau error";
    std::string output = prefix;
    output += ": ";
    if (context->allocator.exceeded) {
        char budget_message[160];
        std::snprintf(
            budget_message,
            sizeof(budget_message),
            "script memory budget exceeded (limit=%zu bytes, peak=%zu bytes)",
            context->allocator.limit,
            context->allocator.peak);
        output += budget_message;
        if (std::strstr(message, "memory") == nullptr) {
            output += " [";
            output += message;
            output += "]";
        }
        context->allocator.exceeded = false;
    } else {
        output += message;
    }
    context->host.log_message(context->host.userdata, output.c_str());
}

static void finish_coroutine_resume(
    LoomisLuauContext* context,
    int id,
    lua_State* thread,
    int status,
    const char* error_prefix) {
    int index = find_coroutine_index(context, id);
    if (status == LUA_YIELD) {
        if (index < 0) return;
        LoomisCoroutineEntry& entry = context->coroutines[static_cast<size_t>(index)];
        if (entry.cancelled) {
            remove_coroutine_at(context, static_cast<size_t>(index));
        } else if (!entry.waiting) {
            if (context->host.log_message) {
                context->host.log_message(
                    context->host.userdata,
                    "Luau coroutine yielded without loomis.wait and was cancelled");
            }
            remove_coroutine_at(context, static_cast<size_t>(index));
        }
        return;
    }
    if (status != LUA_OK) log_lua_error(context, error_prefix, thread);
    if (index >= 0) remove_coroutine_at(context, static_cast<size_t>(index));
}

static void resume_coroutine(LoomisLuauContext* context, int id) {
    int index = find_coroutine_index(context, id);
    if (index < 0) return;
    lua_State* thread = context->coroutines[static_cast<size_t>(index)].thread;
    context->coroutines[static_cast<size_t>(index)].waiting = false;
    lua_State* previous_active = context->active_thread;
    context->active_thread = thread;
    begin_guard(context);
    int status = lua_resume(thread, context->state, 0);
    end_guard(context);
    context->active_thread = previous_active;
    finish_coroutine_resume(context, id, thread, status, "Luau coroutine failed");
}

static int script_start(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (!context || !lua_isfunction(state, 1)) {
        lua_pushnumber(state, 0);
        return 1;
    }
    const int argument_count = lua_gettop(state);
    const int function_arg_count = argument_count - 1;
    // Wrap the user function in xpcall(handler) so coroutine errors carry a traceback
    // before lua_resume reports the failure.
    lua_getglobal(state, "loomis");
    lua_getfield(state, -1, "_wrap");
    lua_remove(state, -2);
    lua_pushvalue(state, 1);
    if (lua_pcall(state, 1, 1, 0) != LUA_OK) {
        lua_pop(state, 1);
        lua_pushnumber(state, 0);
        return 1;
    }
    const int wrapped_index = lua_gettop(state);
    lua_State* thread = lua_newthread(state);
    if (!thread) {
        lua_pushnumber(state, 0);
        return 1;
    }
    if (!lua_checkstack(thread, argument_count + 1)) {
        lua_pop(state, 1);
        lua_pushnumber(state, 0);
        return 1;
    }
    const int thread_ref = lua_ref(state, -1);
    lua_pop(state, 1);
    lua_pushvalue(state, wrapped_index);
    for (int i = 2; i <= argument_count; ++i) lua_pushvalue(state, i);
    lua_xmove(state, thread, argument_count);
    const int id = context->next_coroutine_id++;
    context->coroutines.push_back(LoomisCoroutineEntry{ id, thread_ref, thread, context->elapsed, false, false });
    lua_State* previous_active = context->active_thread;
    context->active_thread = thread;
    begin_guard(context);
    const int status = lua_resume(thread, context->state, function_arg_count);
    end_guard(context);
    context->active_thread = previous_active;
    finish_coroutine_resume(context, id, thread, status, "Luau coroutine failed");
    lua_pushnumber(state, static_cast<double>(id));
    return 1;
}

static int script_cancel(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (!context) {
        lua_pushboolean(state, 0);
        return 1;
    }
    int id = static_cast<int>(lua_tonumber(state, 1));
    int index = find_coroutine_index(context, id);
    if (index < 0) {
        lua_pushboolean(state, 0);
        return 1;
    }
    if (context->coroutines[static_cast<size_t>(index)].thread == context->active_thread) {
        context->coroutines[static_cast<size_t>(index)].cancelled = true;
    } else {
        remove_coroutine_at(context, static_cast<size_t>(index));
    }
    lua_pushboolean(state, 1);
    return 1;
}

static void set_error(char* buffer, size_t capacity, const char* message) {
    if (!buffer || capacity == 0) return;
    const char* text = message ? message : "unknown Luau error";
    std::strncpy(buffer, text, capacity - 1);
    buffer[capacity - 1] = '\0';
}

static std::string lua_optional_string(lua_State* state, int table_index, const char* key, bool* present = nullptr) {
    if (present) *present = false;
    lua_getfield(state, table_index, key);
    std::string result;
    if (lua_type(state, -1) == LUA_TSTRING) {
        size_t length = 0;
        const char* text = lua_tolstring(state, -1, &length);
        if (text) result.assign(text, length);
        if (present) *present = true;
    }
    lua_pop(state, 1);
    return result;
}

static int map_behavior_param_kind(const std::string& raw) {
    std::string type;
    type.reserve(raw.size());
    for (char ch : raw) type.push_back(static_cast<char>(std::tolower(static_cast<unsigned char>(ch))));
    if (type == "number" || type == "float") return 0;
    if (type == "boolean" || type == "bool") return 1;
    if (type == "string") return 2;
    if (type == "enum" || type == "enumeration" || type == "choice" || type == "options") return 3;
    if (type == "sound") return 4;
    if (type == "texture") return 5;
    if (type == "mesh") return 6;
    if (type == "model") return 7;
    if (type == "script") return 8;
    if (type == "data" || type == "dataref" || type == "data_record" || type == "record") return 9;
    return -1;
}

static LoomisBehaviorParamData capture_behavior_param(lua_State* state, int table_index, const std::string& name) {
    LoomisBehaviorParamData param;
    param.name = name;
    if (lua_type(state, table_index) != LUA_TTABLE) {
        param.kind = -1;
        return param;
    }
    param.label = lua_optional_string(state, table_index, "label");
    bool has_type = false;
    const std::string raw_type = lua_optional_string(state, table_index, "type", &has_type);
    if (has_type) param.kind = map_behavior_param_kind(raw_type);
    param.schema = lua_optional_string(state, table_index, "schema");
    if (param.schema.empty()) param.schema = lua_optional_string(state, table_index, "data_schema");
    if (param.schema.empty()) param.schema = lua_optional_string(state, table_index, "record_schema");

    lua_getfield(state, table_index, "default");
    if (!lua_isnil(state, -1)) {
        param.has_default = true;
        const int type = lua_type(state, -1);
        if (type == LUA_TNUMBER) {
            param.default_kind = 1;
            param.default_number = lua_tonumber(state, -1);
        } else if (type == LUA_TBOOLEAN) {
            param.default_kind = 2;
            param.default_boolean = lua_toboolean(state, -1) != 0;
        } else if (type == LUA_TSTRING) {
            param.default_kind = 3;
            size_t length = 0;
            const char* text = lua_tolstring(state, -1, &length);
            if (text) param.default_text.assign(text, length);
        } else {
            param.default_kind = 4;
        }
    }
    lua_pop(state, 1);

    const char* constraint_keys[3] = { "min", "max", "step" };
    for (int i = 0; i < 3; ++i) {
        lua_getfield(state, table_index, constraint_keys[i]);
        if (!lua_isnil(state, -1)) {
            double value = std::nan("");
            if (lua_type(state, -1) == LUA_TNUMBER) value = lua_tonumber(state, -1);
            if (i == 0) {
                param.has_min = true;
                param.min_value = value;
            } else if (i == 1) {
                param.has_max = true;
                param.max_value = value;
            } else {
                param.has_step = true;
                param.step_value = value;
            }
        }
        lua_pop(state, 1);
    }

    const char* option_keys[3] = { "options", "values", "choices" };
    for (int i = 0; i < 3 && param.options.empty(); ++i) {
        lua_getfield(state, table_index, option_keys[i]);
        if (lua_type(state, -1) == LUA_TTABLE) {
            const int option_count = static_cast<int>(lua_objlen(state, -1));
            for (int j = 0; j < option_count; ++j) {
                lua_rawgeti(state, -1, j + 1);
                std::string option;
                if (lua_type(state, -1) == LUA_TSTRING) {
                    size_t length = 0;
                    const char* text = lua_tolstring(state, -1, &length);
                    if (text) option.assign(text, length);
                }
                lua_pop(state, 1);
                param.options.push_back(std::move(option));
            }
        }
        lua_pop(state, 1);
    }
    return param;
}

static int ref_behavior_field(lua_State* state, int table_index, const char* primary, const char* alias) {
    lua_getfield(state, table_index, primary);
    if (lua_isfunction(state, -1)) return lua_ref(state, -1);
    lua_pop(state, 1);
    if (alias) {
        lua_getfield(state, table_index, alias);
        if (lua_isfunction(state, -1)) return lua_ref(state, -1);
        lua_pop(state, 1);
    }
    return LUA_NOREF;
}

static void capture_behavior_declaration(lua_State* state, LoomisLuauContext* context) {
    if (!context) return;
    if (context->behavior.present) {
        context->behavior.error = "script declares more than one behavior";
        return;
    }
    context->behavior = LoomisBehaviorData{};
    context->behavior.present = true;
    if (lua_gettop(state) < 1 || !lua_istable(state, 1)) {
        context->behavior.error = "behavior declaration must be a table";
        return;
    }
    const int table_index = 1;
    context->behavior.name = lua_optional_string(state, table_index, "name");
    context->behavior.label = lua_optional_string(state, table_index, "label");
    lua_getfield(state, table_index, "params");
    if (lua_type(state, -1) == LUA_TTABLE) {
        const int params_index = lua_gettop(state);
        lua_pushnil(state);
        while (lua_next(state, params_index) != 0) {
            // Stack: ... params key value
            std::string key;
            if (lua_type(state, -2) == LUA_TSTRING) {
                size_t length = 0;
                const char* text = lua_tolstring(state, -2, &length);
                if (text) key.assign(text, length);
            }
            if (key.empty()) {
                context->behavior.error = "behavior parameter ids must be non-empty strings";
            } else {
                context->behavior.params.push_back(capture_behavior_param(state, lua_gettop(state), key));
            }
            lua_pop(state, 1); // value, keep key for lua_next
        }
        lua_pop(state, 1); // params table
    } else if (!lua_isnil(state, -1)) {
        context->behavior.error = "behavior params must be a table";
        lua_pop(state, 1);
    } else {
        lua_pop(state, 1);
    }
    // Stable declaration ordering makes generated typings and diagnostics deterministic.
    std::sort(context->behavior.params.begin(), context->behavior.params.end(),
        [](const LoomisBehaviorParamData& a, const LoomisBehaviorParamData& b) { return a.name < b.name; });
    context->behavior_start_ref = ref_behavior_field(state, table_index, "start", "on_start");
    context->behavior_update_ref = ref_behavior_field(state, table_index, "update", nullptr);
    context->behavior_destroy_ref = ref_behavior_field(state, table_index, "destroy", "on_destroy");
}

static int script_behavior_decl(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (context) capture_behavior_declaration(state, context);
    if (lua_gettop(state) >= 1) {
        lua_pushvalue(state, 1);
        return 1;
    }
    lua_pushnil(state);
    return 1;
}

static void register_function(lua_State* state, LoomisLuauContext* context, const char* name, lua_CFunction function) {
    lua_pushlightuserdata(state, context);
    lua_pushcclosure(state, function, name, 1);
    lua_setfield(state, -2, name);
}

static void register_yieldable_function(
    lua_State* state,
    LoomisLuauContext* context,
    const char* name,
    lua_CFunction function,
    lua_Continuation continuation) {
    lua_pushlightuserdata(state, context);
    lua_pushcclosurek(state, function, name, 1, continuation);
    lua_setfield(state, -2, name);
}

static void register_global_function(lua_State* state, LoomisLuauContext* context, const char* name, lua_CFunction function) {
    lua_pushlightuserdata(state, context);
    lua_pushcclosure(state, function, name, 1);
    lua_setglobal(state, name);
}

void* loomis_luau_context_create(
    const LoomisScriptHost* host,
    const char* name,
    size_t name_length,
    const char* source,
    size_t length,
    char* error,
    size_t error_capacity) {
    if (!host || !source) {
        set_error(error, error_capacity, "invalid script host or source");
        return nullptr;
    }

    LoomisLuauContext* context = new LoomisLuauContext();
    context->state = nullptr;
    context->host = *host;
    context->update_ref = LUA_NOREF;
    context->start_ref = LUA_NOREF;
    context->destroy_ref = LUA_NOREF;
    context->frame_ref = LUA_NOREF;
    context->save_ref = LUA_NOREF;
    context->load_ref = LUA_NOREF;
    context->require_cache_ref = LUA_NOREF;
    context->behavior_start_ref = LUA_NOREF;
    context->behavior_update_ref = LUA_NOREF;
    context->behavior_destroy_ref = LUA_NOREF;
    context->elapsed = 0.0;
    context->delta = 0.0;
    context->active_thread = nullptr;
    context->next_subscription_id = 1;
    context->next_coroutine_id = 1;
    context->check_budget = 100000;
    context->time_budget = 0.1;
    context->guard_depth = 0;
    context->guard_checks = 0;
    context->guard_deadline = 0.0;
    context->allocator = LoomisAllocator{};

    context->state = lua_newstate(loomis_lua_alloc, &context->allocator);
    if (!context->state) {
        set_error(error, error_capacity, "could not create Luau state");
        delete context;
        return nullptr;
    }
    lua_State* state = context->state;
    luaL_openlibs(state);
    configure_guard(context);
    lua_newtable(state);
    context->require_cache_ref = lua_ref(state, -1);
    lua_pop(state, 1);
    register_global_function(state, context, "require", script_require);

    // Global `loomis` table of direct typed engine functions.
    lua_newtable(state);
    register_function(state, context, "log", script_log);
    register_function(state, context, "_traceback", script_traceback);
    register_function(state, context, "input_axis", script_input_axis);
    register_function(state, context, "set_move_input", script_set_move_input);
    register_function(state, context, "jump", script_request_jump);
    register_function(state, context, "set_parent", script_set_parent);
    register_function(state, context, "enter_room", script_enter_room);
    register_function(state, context, "storage_write", script_storage_write);
    register_function(state, context, "storage_read", script_storage_read);
    register_function(state, context, "storage_clear", script_storage_clear);
    register_function(state, context, "audio_play", script_audio_play);
    register_function(state, context, "audio_stop", script_audio_stop);
    register_function(state, context, "audio_volume", script_audio_volume);
    register_function(state, context, "tilemap_info", script_tilemap_info);
    register_function(state, context, "tilemap_rows", script_tilemap_rows);
    register_function(state, context, "tilemap_collision", script_tilemap_collision);
    register_function(state, context, "spawn_prefab", script_spawn_prefab);
    register_function(state, context, "texture", script_texture);
    register_function(state, context, "action_held", script_action_held);
    register_function(state, context, "action_pressed", script_action_pressed);
    register_function(state, context, "action_released", script_action_released);
    register_function(state, context, "action_axis", script_action_axis);
    register_function(state, context, "play_animation", script_play_animation);
    register_function(state, context, "move_player", script_move_player);
    register_function(state, context, "orbit_camera", script_orbit_camera);
    register_function(state, context, "find", script_find);
    register_function(state, context, "get_position2d", script_get_position2d);
    register_function(state, context, "set_position2d", script_set_position2d);
    register_function(state, context, "get_position3d", script_get_position3d);
    register_function(state, context, "set_position3d", script_set_position3d);
    register_function(state, context, "play_sound", script_play_sound);
    register_function(state, context, "get_field", script_get_field);
    register_function(state, context, "set_field", script_set_field);
    register_function(state, context, "get_text", script_get_text);
    register_function(state, context, "set_text", script_set_text);
    register_function(state, context, "raycast3d", script_raycast3d);
    register_function(state, context, "overlap_sphere3d", script_overlap_sphere3d);
    register_function(state, context, "move_and_slide", script_move_and_slide3d);
    register_function(state, context, "query", script_query);
    register_function(state, context, "despawn", script_despawn);
    register_function(state, context, "is_alive", script_is_alive);
    register_function(state, context, "spawn", script_spawn);
    register_function(state, context, "insert", script_insert);
    register_function(state, context, "remove", script_remove);
    register_function(state, context, "get_vector", script_get_vector);
    register_function(state, context, "set_vector", script_set_vector);
    register_function(state, context, "get_scale3d", script_get_scale3d);
    register_function(state, context, "set_scale3d", script_set_scale3d);
    register_function(state, context, "emit", script_emit);
    register_function(state, context, "mesh", script_mesh);
    register_function(state, context, "set_hud", script_set_hud);
    register_function(state, context, "set_hud_panel", script_set_hud_panel);
    register_function(state, context, "on", script_on);
    register_function(state, context, "off", script_off);
    register_function(state, context, "time", script_time);
    register_function(state, context, "dt", script_dt);
    register_function(state, context, "start", script_start);
    register_function(state, context, "cancel", script_cancel);
    register_function(state, context, "behavior", script_behavior_decl);
    register_function(state, context, "register_component", script_behavior_decl);
    register_yieldable_function(state, context, "wait", script_wait, script_wait_continuation);
    lua_setglobal(state, "loomis");

    // Small pure-Luau timer helpers built on the host-resumed coroutine scheduler.
    const char* helper_source =
        "loomis.TILE_SOLID = 1\n"
        "loomis.TILE_WATER = 2\n"
        "loomis.TILE_HAZARD = 4\n"
        "function loomis._wrap(fn)\n"
        "  return function(...)\n"
        "    local ok, result = xpcall(fn, loomis._traceback, ...)\n"
        "    if not ok then\n"
        "      error(result, 0)\n"
        "    end\n"
        "  end\n"
        "end\n"
        "function loomis.after(seconds, callback)\n"
        "  return loomis.start(function()\n"
        "    loomis.wait(seconds)\n"
        "    callback()\n"
        "  end)\n"
        "end\n"
        "function loomis.every(seconds, callback)\n"
        "  return loomis.start(function()\n"
        "    while true do\n"
        "      loomis.wait(seconds)\n"
        "      callback()\n"
        "    end\n"
        "  end)\n"
        "end\n";
    size_t helper_size = 0;
    char* helper_bytecode = luau_compile(helper_source, std::strlen(helper_source), nullptr, &helper_size);
    if (!helper_bytecode) {
        set_error(error, error_capacity, "Luau helper compile failed");
        lua_close(state);
        delete context;
        return nullptr;
    }
    int helper_status = luau_load(state, "=loomis_helpers.luau", helper_bytecode, helper_size, 0);
    std::free(helper_bytecode);
    if (helper_status != LUA_OK) {
        set_error(error, error_capacity, lua_tostring(state, -1));
        lua_close(state);
        delete context;
        return nullptr;
    }
    begin_guard(context);
    int helper_call = lua_pcall(state, 0, 0, 0);
    end_guard(context);
    if (helper_call != LUA_OK) {
        set_error(error, error_capacity, lua_tostring(state, -1));
        lua_close(state);
        delete context;
        return nullptr;
    }

    size_t bytecode_size = 0;
    char* bytecode = luau_compile(source, length, nullptr, &bytecode_size);
    if (!bytecode) {
        set_error(error, error_capacity, "Luau compile failed");
        lua_close(state);
        delete context;
        return nullptr;
    }
    std::string chunk_name = "=";
    if (name && name_length > 0) {
        chunk_name.append(name, name_length);
        chunk_name.append(".luau");
    } else {
        chunk_name.append("script.luau");
    }
    int load_status = luau_load(state, chunk_name.c_str(), bytecode, bytecode_size, 0);
    std::free(bytecode);
    if (load_status != LUA_OK) {
        set_error(error, error_capacity, lua_tostring(state, -1));
        lua_close(state);
        delete context;
        return nullptr;
    }

    // The chunk returns a table with lifecycle callbacks.
    begin_guard(context);
    int chunk_call = lua_pcall(state, 0, 1, 0);
    end_guard(context);
    if (chunk_call != LUA_OK) {
        set_error(error, error_capacity, lua_tostring(state, -1));
        lua_close(state);
        delete context;
        return nullptr;
    }
    if (!lua_istable(state, -1) && !(context->behavior.present && lua_isnil(state, -1))) {
        set_error(error, error_capacity, context->behavior.present
            ? "script must return a table or nil"
            : "script must return a table");
        lua_close(state);
        delete context;
        return nullptr;
    }
    const char* lifecycle_names[6] = { "update", "on_start", "on_destroy", "on_frame", "on_save_state", "on_load_state" };
    int* lifecycle_refs[6] = {
        &context->update_ref,
        &context->start_ref,
        &context->destroy_ref,
        &context->frame_ref,
        &context->save_ref,
        &context->load_ref,
    };
    if (lua_istable(state, -1)) {
        const int table_index = lua_gettop(state);
        for (int i = 0; i < 6; ++i) {
            lua_getfield(state, table_index, lifecycle_names[i]);
            if (lua_isfunction(state, -1)) {
                *lifecycle_refs[i] = lua_ref(state, -1);
            }
            lua_pop(state, 1);
        }
    }
    return context;
}

int loomis_luau_context_update(void* opaque_context, double entity, double dt) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state) return 1;
    if (context->update_ref == LUA_NOREF) return 0;
    lua_State* state = context->state;
    const int stack_top = lua_gettop(state);
    lua_pushcfunction(state, script_traceback, "_traceback");
    const int handler_index = lua_gettop(state);
    lua_getref(state, context->update_ref);
    lua_pushnumber(state, entity);
    lua_pushnumber(state, dt);
    begin_guard(context);
    int status = lua_pcall(state, 2, 0, handler_index);
    end_guard(context);
    if (status != LUA_OK) log_lua_error(context, "Luau update failed", state);
    lua_settop(state, stack_top);
    return status == LUA_OK ? 0 : 1;
}

int loomis_luau_context_start(void* opaque_context, double entity) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state || context->start_ref == LUA_NOREF) return 0;
    lua_State* state = context->state;
    const int stack_top = lua_gettop(state);
    lua_pushcfunction(state, script_traceback, "_traceback");
    const int handler_index = lua_gettop(state);
    lua_getref(state, context->start_ref);
    lua_pushnumber(state, entity);
    begin_guard(context);
    int status = lua_pcall(state, 1, 0, handler_index);
    end_guard(context);
    if (status != LUA_OK) log_lua_error(context, "Luau on_start failed", state);
    lua_settop(state, stack_top);
    return status == LUA_OK ? 0 : 1;
}

int loomis_luau_context_destroy_entity(void* opaque_context, double entity) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state || context->destroy_ref == LUA_NOREF) return 0;
    lua_State* state = context->state;
    const int stack_top = lua_gettop(state);
    lua_pushcfunction(state, script_traceback, "_traceback");
    const int handler_index = lua_gettop(state);
    lua_getref(state, context->destroy_ref);
    lua_pushnumber(state, entity);
    begin_guard(context);
    int status = lua_pcall(state, 1, 0, handler_index);
    end_guard(context);
    if (status != LUA_OK) log_lua_error(context, "Luau on_destroy failed", state);
    lua_settop(state, stack_top);
    return status == LUA_OK ? 0 : 1;
}

int loomis_luau_context_frame(void* opaque_context, double dt) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state || context->frame_ref == LUA_NOREF) return 0;
    lua_State* state = context->state;
    const int stack_top = lua_gettop(state);
    lua_pushcfunction(state, script_traceback, "_traceback");
    const int handler_index = lua_gettop(state);
    lua_getref(state, context->frame_ref);
    lua_pushnumber(state, dt);
    begin_guard(context);
    int status = lua_pcall(state, 1, 0, handler_index);
    end_guard(context);
    if (status != LUA_OK) log_lua_error(context, "Luau on_frame failed", state);
    lua_settop(state, stack_top);
    return status == LUA_OK ? 0 : 1;
}

int loomis_luau_context_advance(void* opaque_context, double dt) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context) return 1;
    if (!std::isfinite(dt) || dt < 0.0) dt = 0.0;
    context->delta = dt;
    context->elapsed += dt;
    if (context->coroutines.empty()) return 0;
    std::vector<int> ready;
    ready.reserve(context->coroutines.size());
    for (const auto& entry : context->coroutines) {
        if (entry.waiting && !entry.cancelled && entry.wake_time <= context->elapsed) {
            ready.push_back(entry.id);
        }
    }
    for (int id : ready) {
        int index = find_coroutine_index(context, id);
        if (index < 0) continue;
        const LoomisCoroutineEntry& entry = context->coroutines[static_cast<size_t>(index)];
        if (!entry.waiting || entry.cancelled || entry.wake_time > context->elapsed) continue;
        resume_coroutine(context, id);
    }
    return 0;
}

int loomis_luau_context_dispatch_event(
    void* opaque_context,
    const char* name,
    size_t name_length,
    int kind,
    double number,
    int boolean,
    const char* text,
    size_t text_length) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state || !name) return 0;
    std::string event_name(name, name_length);
    std::vector<int> subscription_ids;
    for (const auto& subscription : context->subscriptions) {
        if (subscription.name == event_name) subscription_ids.push_back(subscription.id);
    }
    lua_State* state = context->state;
    int called = 0;
    for (int id : subscription_ids) {
        int callback_ref = -1;
        for (const auto& subscription : context->subscriptions) {
            if (subscription.id == id) {
                callback_ref = subscription.callback_ref;
                break;
            }
        }
        if (callback_ref < 0) continue;
        const int stack_top = lua_gettop(state);
        lua_pushcfunction(state, script_traceback, "_traceback");
        const int handler_index = lua_gettop(state);
        lua_getref(state, callback_ref);
        if (!lua_isfunction(state, -1)) {
            lua_settop(state, stack_top);
            continue;
        }
        if (kind == 1) {
            lua_pushnumber(state, number);
        } else if (kind == 2) {
            lua_pushboolean(state, boolean != 0);
        } else if (kind == 3) {
            lua_pushlstring(state, text ? text : "", text_length);
        } else {
            lua_pushnil(state);
        }
        begin_guard(context);
        int status = lua_pcall(state, 1, 0, handler_index);
        end_guard(context);
        if (status != LUA_OK) {
            log_lua_error(context, "Luau event handler failed", state);
        }
        lua_settop(state, stack_top);
        ++called;
    }
    return called;
}

static void copy_reload_error(LoomisLuauContext* context, char* buffer, size_t capacity, const char* message) {
    const char* text = message ? message : "reload failed";
    if (buffer && capacity > 0) set_error(buffer, capacity, text);
    if (context && context->host.log_message) {
        std::string output = "Luau reload failed: ";
        output += text;
        context->host.log_message(context->host.userdata, output.c_str());
    }
}

static void discard_new_scheduler_entries(
    LoomisLuauContext* context,
    size_t old_subscription_count,
    size_t old_coroutine_count) {
    if (!context || !context->state) return;
    while (context->subscriptions.size() > old_subscription_count) {
        lua_unref(context->state, context->subscriptions.back().callback_ref);
        context->subscriptions.pop_back();
    }
    while (context->coroutines.size() > old_coroutine_count) {
        lua_unref(context->state, context->coroutines.back().thread_ref);
        context->coroutines.pop_back();
    }
}

// Reloads a context in the same Lua VM so `on_save_state(entity)` / `on_load_state(state, entity)`
// can pass live Lua values directly. Returns 1 when the load hook ran, 0 when the caller should
// fall back to `on_start`, and -1 on failure (old lifecycle callbacks remain active).
int loomis_luau_context_reload(
    void* opaque_context,
    const char* name,
    size_t name_length,
    const char* source,
    size_t source_length,
    double entity,
    char* error,
    size_t error_capacity) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state || !source || source_length == 0) {
        if (error && error_capacity > 0) set_error(error, error_capacity, "invalid reload context or source");
        return -1;
    }
    lua_State* state = context->state;
    const int stack_base = lua_gettop(state);
    const size_t old_subscription_count = context->subscriptions.size();
    const size_t old_coroutine_count = context->coroutines.size();

    // Compile before running the save hook so syntax errors do not disrupt live state.
    size_t bytecode_size = 0;
    char* bytecode = luau_compile(source, source_length, nullptr, &bytecode_size);
    if (!bytecode) {
        copy_reload_error(context, error, error_capacity, "Luau compile failed");
        return -1;
    }

    int saved_state_ref = LUA_NOREF;
    if (context->save_ref != LUA_NOREF) {
        lua_pushcfunction(state, script_traceback, "_traceback");
        const int handler_index = lua_gettop(state);
        lua_getref(state, context->save_ref);
        lua_pushnumber(state, entity);
        begin_guard(context);
        int status = lua_pcall(state, 1, 1, handler_index);
        end_guard(context);
        if (status != LUA_OK) {
            const char* message = lua_tostring(state, -1);
            copy_reload_error(context, error, error_capacity, message ? message : "on_save_state failed");
            lua_settop(state, stack_base);
            std::free(bytecode);
            return -1;
        }
        saved_state_ref = lua_ref(state, -1);
        lua_settop(state, stack_base);
    }

    // New code may declare a new behavior. Capture into a fresh declaration and restore the
    // previous working declaration and lifecycle refs if any part of reload fails.
    LoomisBehaviorData old_behavior = std::move(context->behavior);
    context->behavior = LoomisBehaviorData{};
    const int old_behavior_start_ref = context->behavior_start_ref;
    const int old_behavior_update_ref = context->behavior_update_ref;
    const int old_behavior_destroy_ref = context->behavior_destroy_ref;
    context->behavior_start_ref = LUA_NOREF;
    context->behavior_update_ref = LUA_NOREF;
    context->behavior_destroy_ref = LUA_NOREF;

    // New code must load current module sources, not tables cached by the previous generation.
    const int old_require_cache_ref = context->require_cache_ref;
    lua_newtable(state);
    context->require_cache_ref = lua_ref(state, -1);
    lua_settop(state, stack_base);

    auto fail_reload = [&](const char* message, int new_refs[6], int new_ref_count) {
        lua_settop(state, stack_base);
        discard_new_scheduler_entries(context, old_subscription_count, old_coroutine_count);
        for (int i = 0; i < new_ref_count; ++i) {
            if (new_refs[i] != LUA_NOREF) lua_unref(state, new_refs[i]);
        }
        if (context->require_cache_ref != LUA_NOREF) lua_unref(state, context->require_cache_ref);
        context->require_cache_ref = old_require_cache_ref;
        if (context->behavior_start_ref != LUA_NOREF) lua_unref(state, context->behavior_start_ref);
        if (context->behavior_update_ref != LUA_NOREF) lua_unref(state, context->behavior_update_ref);
        if (context->behavior_destroy_ref != LUA_NOREF) lua_unref(state, context->behavior_destroy_ref);
        context->behavior = std::move(old_behavior);
        context->behavior_start_ref = old_behavior_start_ref;
        context->behavior_update_ref = old_behavior_update_ref;
        context->behavior_destroy_ref = old_behavior_destroy_ref;
        if (saved_state_ref != LUA_NOREF) lua_unref(state, saved_state_ref);
        copy_reload_error(context, error, error_capacity, message);
        return -1;
    };

    lua_pushcfunction(state, script_traceback, "_traceback");
    const int handler_index = lua_gettop(state);
    std::string chunk_name = "=";
    if (name && name_length > 0) {
        chunk_name.append(name, name_length);
        chunk_name.append(".luau");
    } else {
        chunk_name.append("script.luau");
    }
    int load_status = luau_load(state, chunk_name.c_str(), bytecode, bytecode_size, 0);
    std::free(bytecode);
    if (load_status != LUA_OK) {
        const char* message = lua_tostring(state, -1);
        std::string copy = message ? message : "Luau load failed";
        int no_refs[6] = { LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF };
        return fail_reload(copy.c_str(), no_refs, 0);
    }
    begin_guard(context);
    int chunk_status = lua_pcall(state, 0, 1, handler_index);
    end_guard(context);
    if (chunk_status != LUA_OK || (!lua_istable(state, -1) && !(context->behavior.present && lua_isnil(state, -1)))) {
        std::string copy = chunk_status != LUA_OK
            ? (lua_tostring(state, -1) ? lua_tostring(state, -1) : "script error")
            : (context->behavior.present ? "script must return a table or nil" : "script must return a table");
        int no_refs[6] = { LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF };
        return fail_reload(copy.c_str(), no_refs, 0);
    }
    const char* names[6] = { "update", "on_start", "on_destroy", "on_frame", "on_save_state", "on_load_state" };
    int new_refs[6] = { LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF, LUA_NOREF };
    if (lua_istable(state, -1)) {
        const int table_index = lua_gettop(state);
        for (int i = 0; i < 6; ++i) {
            lua_getfield(state, table_index, names[i]);
            if (lua_isfunction(state, -1)) new_refs[i] = lua_ref(state, -1);
            lua_pop(state, 1);
        }
    }
    // Drop the handler and module table, leaving a clean stack for the load hook.
    lua_settop(state, stack_base);

    int used_load_hook = 0;
    if (new_refs[5] != LUA_NOREF) {
        lua_pushcfunction(state, script_traceback, "_traceback");
        const int hook_handler = lua_gettop(state);
        lua_getref(state, new_refs[5]);
        if (saved_state_ref != LUA_NOREF) lua_getref(state, saved_state_ref);
        else lua_pushnil(state);
        lua_pushnumber(state, entity);
        begin_guard(context);
        int hook_status = lua_pcall(state, 2, 0, hook_handler);
        end_guard(context);
        if (hook_status != LUA_OK) {
            const char* message = lua_tostring(state, -1);
            std::string copy = message ? message : "on_load_state failed";
            return fail_reload(copy.c_str(), new_refs, 6);
        }
        lua_settop(state, stack_base);
        used_load_hook = 1;
    }

    // Old event subscriptions and scheduler coroutines belong to the previous code generation.
    // Keep any subscriptions/coroutines created by the new chunk/load hook (appended after old).
    for (size_t i = 0; i < old_subscription_count && !context->subscriptions.empty(); ++i) {
        lua_unref(state, context->subscriptions.front().callback_ref);
        context->subscriptions.erase(context->subscriptions.begin());
    }
    for (size_t i = 0; i < old_coroutine_count && !context->coroutines.empty(); ++i) {
        lua_unref(state, context->coroutines.front().thread_ref);
        context->coroutines.erase(context->coroutines.begin());
    }
    if (old_require_cache_ref != LUA_NOREF) lua_unref(state, old_require_cache_ref);

    int* old_refs[6] = {
        &context->update_ref,
        &context->start_ref,
        &context->destroy_ref,
        &context->frame_ref,
        &context->save_ref,
        &context->load_ref,
    };
    for (int i = 0; i < 6; ++i) {
        if (*old_refs[i] != LUA_NOREF) lua_unref(state, *old_refs[i]);
        *old_refs[i] = new_refs[i];
    }
    if (old_behavior_start_ref != LUA_NOREF) lua_unref(state, old_behavior_start_ref);
    if (old_behavior_update_ref != LUA_NOREF) lua_unref(state, old_behavior_update_ref);
    if (old_behavior_destroy_ref != LUA_NOREF) lua_unref(state, old_behavior_destroy_ref);
    if (saved_state_ref != LUA_NOREF) lua_unref(state, saved_state_ref);
    lua_settop(state, stack_base);
    return used_load_hook;
}

int loomis_luau_context_validate_source(
    const char* name,
    size_t name_length,
    const char* source,
    size_t source_length,
    char* error,
    size_t error_capacity) {
    if (!source || source_length == 0) {
        set_error(error, error_capacity, "empty script source");
        return 0;
    }
    size_t bytecode_size = 0;
    char* bytecode = luau_compile(source, source_length, nullptr, &bytecode_size);
    if (!bytecode) {
        set_error(error, error_capacity, "Luau compile failed");
        return 0;
    }
    lua_State* probe = luaL_newstate();
    if (!probe) {
        std::free(bytecode);
        set_error(error, error_capacity, "could not create validation state");
        return 0;
    }
    std::string chunk_name = "=";
    if (name && name_length > 0) {
        chunk_name.append(name, name_length);
        chunk_name.append(".luau");
    } else {
        chunk_name.append("script.luau");
    }
    int status = luau_load(probe, chunk_name.c_str(), bytecode, bytecode_size, 0);
    std::free(bytecode);
    if (status != LUA_OK) {
        const char* message = lua_tostring(probe, -1);
        std::string copy = message ? message : "Luau compile failed";
        lua_close(probe);
        set_error(error, error_capacity, copy.c_str());
        return 0;
    }
    lua_close(probe);
    return 1;
}

void loomis_luau_context_set_memory_budget(void* opaque_context, double budget_bytes) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context) return;
    if (std::isfinite(budget_bytes) && budget_bytes > 0.0) {
        const double capped = budget_bytes > 1.0e12 ? 1.0e12 : budget_bytes;
        context->allocator.limit = static_cast<size_t>(capped);
    } else {
        context->allocator.limit = 0; // unlimited
    }
    context->allocator.exceeded = false;
}

void loomis_luau_context_set_budget(void* opaque_context, int check_budget, double time_budget) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context) return;
    context->check_budget = check_budget > 0 ? check_budget : 0;
    context->time_budget = (std::isfinite(time_budget) && time_budget > 0.0) ? time_budget : 0.0;
    configure_guard(context);
}

int loomis_luau_context_get_behavior_declaration(void* opaque_context, LoomisBehaviorDeclarationMeta* out) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context) return 0;
    if (out) {
        context->behavior_param_meta.clear();
        context->behavior_option_ptrs.clear();
        context->behavior_option_lengths.clear();
        size_t total_options = 0;
        for (const auto& param : context->behavior.params) total_options += param.options.size();
        context->behavior_param_meta.reserve(context->behavior.params.size());
        context->behavior_option_ptrs.reserve(total_options);
        context->behavior_option_lengths.reserve(total_options);
        for (const auto& param : context->behavior.params) {
            LoomisBehaviorParamMeta meta{};
            meta.name = param.name.c_str();
            meta.name_length = param.name.size();
            meta.label = param.label.c_str();
            meta.label_length = param.label.size();
            meta.kind = param.kind;
            meta.has_default = param.has_default ? 1 : 0;
            meta.default_kind = param.default_kind;
            meta.default_number = param.default_number;
            meta.default_boolean = param.default_boolean ? 1 : 0;
            meta.default_text = param.default_text.c_str();
            meta.default_text_length = param.default_text.size();
            meta.has_min = param.has_min ? 1 : 0;
            meta.min_value = param.min_value;
            meta.has_max = param.has_max ? 1 : 0;
            meta.max_value = param.max_value;
            meta.has_step = param.has_step ? 1 : 0;
            meta.step_value = param.step_value;
            meta.options = nullptr;
            meta.option_lengths = nullptr;
            meta.option_count = param.options.size();
            meta.schema = param.schema.c_str();
            meta.schema_length = param.schema.size();
            if (!param.options.empty()) {
                meta.options = context->behavior_option_ptrs.data() + context->behavior_option_ptrs.size();
                meta.option_lengths = context->behavior_option_lengths.data() + context->behavior_option_lengths.size();
                for (const auto& option : param.options) {
                    context->behavior_option_ptrs.push_back(option.c_str());
                    context->behavior_option_lengths.push_back(option.size());
                }
            }
            context->behavior_param_meta.push_back(meta);
        }
        // Pointers into behavior_option_ptrs/option_lengths may have moved while pushing, so fix up offsets.
        size_t cursor = 0;
        for (size_t i = 0; i < context->behavior_param_meta.size(); ++i) {
            const size_t count = context->behavior.params[i].options.size();
            if (count == 0) continue;
            context->behavior_param_meta[i].options = context->behavior_option_ptrs.data() + cursor;
            context->behavior_param_meta[i].option_lengths = context->behavior_option_lengths.data() + cursor;
            cursor += count;
        }
        out->name = context->behavior.name.c_str();
        out->name_length = context->behavior.name.size();
        out->label = context->behavior.label.c_str();
        out->label_length = context->behavior.label.size();
        out->error = context->behavior.error.c_str();
        out->error_length = context->behavior.error.size();
        out->params = context->behavior_param_meta.empty() ? nullptr : context->behavior_param_meta.data();
        out->param_count = context->behavior_param_meta.size();
    }
    return context->behavior.present ? 1 : 0;
}

int loomis_luau_context_invoke_behavior(
    void* opaque_context,
    double entity,
    int hook,
    double dt,
    const LoomisBehaviorParamValue* values,
    size_t value_count,
    char* error,
    size_t error_capacity) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state) return -1;
    lua_State* state = context->state;
    int ref = LUA_NOREF;
    int argument_count = 1;
    switch (hook) {
        case 0: ref = context->behavior_start_ref; break;
        case 1: ref = context->behavior_update_ref; argument_count = 2; break;
        case 2: ref = context->behavior_destroy_ref; break;
        default: return -1;
    }
    if (ref == LUA_NOREF) return 0;
    const int stack_top = lua_gettop(state);
    lua_pushcfunction(state, script_traceback, "_traceback");
    const int handler_index = lua_gettop(state);
    // self = { entity = <handle>, params = { [id] = value, ... } }
    lua_createtable(state, 0, 2);
    const int self_index = lua_gettop(state);
    lua_pushnumber(state, entity);
    lua_setfield(state, self_index, "entity");
    lua_createtable(state, static_cast<int>(value_count), 0);
    const int params_index = lua_gettop(state);
    for (size_t i = 0; i < value_count; ++i) {
        const LoomisBehaviorParamValue& value = values[i];
        lua_pushlstring(state, value.name ? value.name : "", value.name ? value.name_length : 0);
        switch (value.kind) {
            case 0: lua_pushnumber(state, value.number); break;
            case 1: lua_pushboolean(state, value.boolean != 0 ? 1 : 0); break;
            case 9: {
                lua_createtable(state, static_cast<int>(value.field_count), 0);
                for (size_t field_index = 0; field_index < value.field_count; ++field_index) {
                    const LoomisBehaviorValueField& field = value.fields[field_index];
                    lua_pushlstring(state, field.name ? field.name : "", field.name ? field.name_length : 0);
                    if (field.kind == 0) {
                        lua_pushnumber(state, field.number);
                    } else if (field.kind == 1) {
                        lua_pushboolean(state, field.boolean != 0 ? 1 : 0);
                    } else {
                        lua_pushlstring(state, field.text ? field.text : "", field.text ? field.text_length : 0);
                    }
                    lua_settable(state, -3);
                }
                break;
            }
            default:
                lua_pushlstring(state, value.text ? value.text : "", value.text ? value.text_length : 0);
                break;
        }
        lua_settable(state, params_index);
    }
    lua_setfield(state, self_index, "params");
    lua_getref(state, ref);
    lua_pushvalue(state, self_index);
    if (argument_count == 2) lua_pushnumber(state, dt);
    begin_guard(context);
    const int status = lua_pcall(state, argument_count, 0, handler_index);
    end_guard(context);
    if (status != LUA_OK) {
        const char* message = lua_tostring(state, -1);
        if (error && error_capacity > 0) set_error(error, error_capacity, message ? message : "behavior lifecycle failed");
        log_lua_error(context, "Luau behavior lifecycle failed", state);
    } else if (error && error_capacity > 0) {
        error[0] = '\0';
    }
    lua_settop(state, stack_top);
    return status == LUA_OK ? 0 : -1;
}

void loomis_luau_context_destroy(void* opaque_context) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context) return;
    if (context->state) lua_close(context->state);
    delete context;
}

} // extern "C"
