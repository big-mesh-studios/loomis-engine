-- Room B probe: logs when its script VM starts.

local M = {}

function M.on_start(entity)
  _ = entity
  loomis.log("probe b start")
end

return M
