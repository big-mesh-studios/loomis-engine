// Native Luau direct-binding probe.
//
// The exported functions take and return numeric values directly across the C ABI. There is
// no JSON, snapshot, or string protocol. This is a small first proof for the trusted project
// scripting model recorded in ADR 0002.

#include "lua.h"
#include "lualib.h"
#include "luacode.h"

#include <cstdlib>
#include <cstring>

namespace {

const char* kSource = R"LUAU(
local function makeJob(n)
    return coroutine.create(function()
        local doubled = n * 2
        coroutine.yield(doubled)
        return doubled + 0.5
    end)
end

return makeJob
)LUAU";

} // namespace

extern "C" {

// Returns 0 on success. On success `yielded` and `finished` hold the values produced by the
// coroutine before and after its resume. Non-zero status indicates a compile/load/call/yield
// failure; a short diagnostic is written to `error_buffer` when it is non-null.
int loomis_luau_coroutine_probe(double input, double* yielded, double* finished, char* error_buffer, int error_capacity) {
    if (!yielded || !finished) return 1;

    lua_State* state = luaL_newstate();
    if (!state) return 2;
    luaL_openlibs(state);

    size_t bytecode_size = 0;
    char* bytecode = luau_compile(kSource, std::strlen(kSource), nullptr, &bytecode_size);
    if (!bytecode) {
        lua_close(state);
        return 3;
    }

    int status = luau_load(state, "=loomis_probe", bytecode, bytecode_size, 0);
    std::free(bytecode);
    if (status != LUA_OK) {
        if (error_buffer && error_capacity > 0) {
            const char* message = lua_tostring(state, -1);
            std::strncpy(error_buffer, message ? message : "luau_load failed", static_cast<size_t>(error_capacity - 1));
            error_buffer[error_capacity - 1] = '\0';
        }
        lua_close(state);
        return 4;
    }

    // Run the chunk to obtain makeJob.
    if (lua_pcall(state, 0, 1, 0) != LUA_OK) {
        lua_close(state);
        return 5;
    }

    // Call makeJob(input) with a directly pushed number, producing a coroutine thread.
    lua_pushnumber(state, input);
    if (lua_pcall(state, 1, 1, 0) != LUA_OK) {
        lua_close(state);
        return 6;
    }
    lua_State* coroutine = lua_tothread(state, -1);
    if (!coroutine) {
        lua_close(state);
        return 7;
    }

    int resume_status = lua_resume(coroutine, nullptr, 0);
    if (resume_status != LUA_YIELD) {
        lua_close(state);
        return 8;
    }
    *yielded = lua_tonumber(coroutine, -1);

    resume_status = lua_resume(coroutine, nullptr, 0);
    if (resume_status != LUA_OK) {
        lua_close(state);
        return 9;
    }
    *finished = lua_tonumber(coroutine, -1);

    lua_close(state);
    return 0;
}

} // extern "C"
