-- Room A probe: logs when its script VM starts so the scenario can verify room scripts
-- are loaded for the active room. It holds per-room state that must not leak to room B.

local M = {}

local ticks = 0

function M.on_start(entity)
  _ = entity
  loomis.log("probe a start")
end

function M.update(entity, dt)
  _ = entity
  _ = dt
  ticks = ticks + 1
  if ticks == 1 then
    loomis.log("probe a tick")
  end
end

return M
