-- Persistent room-lifecycle test controller for the Phase 1 two-room scenario.
-- Lives in the root shell scene (never unloaded) and drives room transfers via
-- loomis.enter_room(room, entry); the engine emits room.entered(entry) after the swap.

local M = {}

local frames = 0
local requested_a = false
local requested_b = false
local returned_a = false
local next_request_at = -1

local function log(message)
  loomis.log(message)
end

local function place_at_spawn(entry)
  local spawn = loomis.find("Spawn " .. entry)
  local player = loomis.find("Player")
  local hud = loomis.find("HUD Status")
  if spawn and player then
    local x, y = loomis.get_position2d(spawn)
    loomis.set_position2d(player, x, y)
    log("placed " .. entry .. " " .. tostring(x) .. "," .. tostring(y))
  else
    log("missing spawn or player for " .. tostring(entry))
  end
  if hud then
    loomis.set_text(hud, "ui.Text", "text", tostring(entry))
  end
end

loomis.on("room.entered", function(entry)
  log("entered " .. tostring(entry))
  place_at_spawn(tostring(entry))
  next_request_at = frames + 2
end)

loomis.on("room.failed", function(room)
  log("failed " .. tostring(room))
end)

function M.on_start(entity)
  _ = entity
  log("controller start")
end

function M.update(entity, dt)
  _ = entity
  _ = dt
  frames = frames + 1
  if frames == 1 and not requested_a then
    requested_a = true
    local ok = loomis.enter_room("Room A", "start")
    log("request A " .. tostring(ok))
    return
  end
  if next_request_at > 0 and frames >= next_request_at then
    if not requested_b then
      requested_b = true
      next_request_at = -1
      local ok = loomis.enter_room("Room B", "west")
      log("request B " .. tostring(ok))
    elseif not returned_a then
      returned_a = true
      next_request_at = -1
      local ok = loomis.enter_room("Room A", "east")
      log("request A2 " .. tostring(ok))
    end
  end
end

return M
