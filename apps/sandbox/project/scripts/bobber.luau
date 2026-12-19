-- Attached to 3D scene objects to demonstrate script components and lifecycle callbacks.
local M = {}
local bases = {}
local time = 0

function M.on_start(entity)
    local x, y, z = loomis.get_position3d(entity)
    if x ~= nil then bases[entity] = { x, y, z } end
end

function M.update(entity, dt)
    time += dt
    local base = bases[entity]
    if base == nil then return end
    loomis.set_position3d(entity, base[1], base[2] + math.sin(time * 2.0 + entity) * 0.08, base[3])
end

function M.on_destroy(entity)
    bases[entity] = nil
end

return M
