-- Sandbox gameplay script (entity is the script component owner). Loaded by the native Luau runtime; the engine supplies the
-- `loomis` table of direct typed callbacks.

local M = {}

local MOVE_SPEED = 4.2
local ORBIT_SPEED = 1.8
local PITCH_SPEED = 1.2
local ZOOM_SPEED = 5.0

local MOVE_X_AXIS = 0
local MOVE_Y_AXIS = 1
local ORBIT_X_AXIS = 2
local ORBIT_Y_AXIS = 3
local ZOOM_AXIS = 4

function M.update(entity, dt)
    local move_x = loomis.input_axis(MOVE_X_AXIS)
    local move_y = loomis.input_axis(MOVE_Y_AXIS)
    if move_x ~= 0 or move_y ~= 0 then
        local length = math.sqrt(move_x * move_x + move_y * move_y)
        loomis.move_player(move_x / length * MOVE_SPEED * dt, move_y / length * MOVE_SPEED * dt)
    end

    local orbit_x = loomis.input_axis(ORBIT_X_AXIS)
    local orbit_y = loomis.input_axis(ORBIT_Y_AXIS)
    local zoom = loomis.input_axis(ZOOM_AXIS)
    if orbit_x ~= 0 or orbit_y ~= 0 or zoom ~= 0 then
        loomis.orbit_camera(
            orbit_x * ORBIT_SPEED * dt,
            orbit_y * PITCH_SPEED * dt,
            zoom * ZOOM_SPEED * dt
        )
    end
end

return M
