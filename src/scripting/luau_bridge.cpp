// Native Luau script bridge for Loomis.
//
// A context owns one pinned Luau VM and one loaded project script. Engine functions are
// registered as direct typed closures calling host callbacks; no JSON or per-value
// serialization crosses the boundary. See ADR 0002.

#include "lua.h"
#include "lualib.h"
#include "luacode.h"

#include <cstdlib>
#include <cstring>

extern "C" {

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
} LoomisScriptHost;

typedef struct LoomisLuauContext {
    lua_State* state;
    LoomisScriptHost host;
    int update_ref;
    int start_ref;
    int destroy_ref;
} LoomisLuauContext;

static LoomisLuauContext* context_from_upvalue(lua_State* state) {
    return static_cast<LoomisLuauContext*>(lua_touserdata(state, lua_upvalueindex(1)));
}

static int script_log(lua_State* state) {
    LoomisLuauContext* context = context_from_upvalue(state);
    if (context && context->host.log_message) {
        const char* message = lua_tostring(state, 1);
        context->host.log_message(context->host.userdata, message ? message : "");
    }
    return 0;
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

static void set_error(char* buffer, size_t capacity, const char* message) {
    if (!buffer || capacity == 0) return;
    const char* text = message ? message : "unknown Luau error";
    std::strncpy(buffer, text, capacity - 1);
    buffer[capacity - 1] = '\0';
}

static void register_function(lua_State* state, LoomisLuauContext* context, const char* name, lua_CFunction function) {
    lua_pushlightuserdata(state, context);
    lua_pushcclosure(state, function, name, 1);
    lua_setfield(state, -2, name);
}

void* loomis_luau_context_create(const LoomisScriptHost* host, const char* source, size_t length, char* error, size_t error_capacity) {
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

    context->state = luaL_newstate();
    if (!context->state) {
        set_error(error, error_capacity, "could not create Luau state");
        delete context;
        return nullptr;
    }
    lua_State* state = context->state;
    luaL_openlibs(state);

    // Global `loomis` table of direct typed engine functions.
    lua_newtable(state);
    register_function(state, context, "log", script_log);
    register_function(state, context, "input_axis", script_input_axis);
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
    lua_setglobal(state, "loomis");

    size_t bytecode_size = 0;
    char* bytecode = luau_compile(source, length, nullptr, &bytecode_size);
    if (!bytecode) {
        set_error(error, error_capacity, "Luau compile failed");
        lua_close(state);
        delete context;
        return nullptr;
    }
    int load_status = luau_load(state, "=player.luau", bytecode, bytecode_size, 0);
    std::free(bytecode);
    if (load_status != LUA_OK) {
        set_error(error, error_capacity, lua_tostring(state, -1));
        lua_close(state);
        delete context;
        return nullptr;
    }

    // The chunk returns a table with an `update(dt)` function.
    if (lua_pcall(state, 0, 1, 0) != LUA_OK) {
        set_error(error, error_capacity, lua_tostring(state, -1));
        lua_close(state);
        delete context;
        return nullptr;
    }
    if (!lua_istable(state, -1)) {
        set_error(error, error_capacity, "script must return a table");
        lua_close(state);
        delete context;
        return nullptr;
    }
    const char* lifecycle_names[3] = { "update", "on_start", "on_destroy" };
    int* lifecycle_refs[3] = { &context->update_ref, &context->start_ref, &context->destroy_ref };
    const int table_index = lua_gettop(state);
    bool has_lifecycle = false;
    for (int i = 0; i < 3; ++i) {
        lua_getfield(state, table_index, lifecycle_names[i]);
        if (lua_isfunction(state, -1)) {
            *lifecycle_refs[i] = lua_ref(state, -1);
            has_lifecycle = true;
        }
        // lua_ref does not pop the value; always remove the pushed field.
        lua_pop(state, 1);
    }
    if (!has_lifecycle) {
        set_error(error, error_capacity, "script table must define update, on_start, or on_destroy");
        lua_close(state);
        delete context;
        return nullptr;
    }
    return context;
}

int loomis_luau_context_update(void* opaque_context, double entity, double dt) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state) return 1;
    if (context->update_ref == LUA_NOREF) return 0;
    lua_State* state = context->state;
    lua_getref(state, context->update_ref);
    lua_pushnumber(state, entity);
    lua_pushnumber(state, dt);
    if (lua_pcall(state, 2, 0, 0) != LUA_OK) {
        if (context->host.log_message) {
            const char* message = lua_tostring(state, -1);
            context->host.log_message(context->host.userdata, message ? message : "Luau update failed");
        }
        return 1;
    }
    return 0;
}

int loomis_luau_context_start(void* opaque_context, double entity) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state || context->start_ref == LUA_NOREF) return 0;
    lua_State* state = context->state;
    lua_getref(state, context->start_ref);
    lua_pushnumber(state, entity);
    if (lua_pcall(state, 1, 0, 0) != LUA_OK) {
        if (context->host.log_message) {
            const char* message = lua_tostring(state, -1);
            context->host.log_message(context->host.userdata, message ? message : "Luau on_start failed");
        }
        return 1;
    }
    return 0;
}

int loomis_luau_context_destroy_entity(void* opaque_context, double entity) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context || !context->state || context->destroy_ref == LUA_NOREF) return 0;
    lua_State* state = context->state;
    lua_getref(state, context->destroy_ref);
    lua_pushnumber(state, entity);
    if (lua_pcall(state, 1, 0, 0) != LUA_OK) {
        if (context->host.log_message) {
            const char* message = lua_tostring(state, -1);
            context->host.log_message(context->host.userdata, message ? message : "Luau on_destroy failed");
        }
        return 1;
    }
    return 0;
}

void loomis_luau_context_destroy(void* opaque_context) {
    LoomisLuauContext* context = static_cast<LoomisLuauContext*>(opaque_context);
    if (!context) return;
    if (context->state) lua_close(context->state);
    delete context;
}

} // extern "C"
