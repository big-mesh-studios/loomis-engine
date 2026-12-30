-- Content validation for the Wickhaven slice: room/door links, dialogue/sign references,
-- scene paths, generated layout dimensions, and critical-path reachability.
local Rooms = require("content/rooms")
local Layouts = require("content/layouts")
local Dialogue = require("content/dialogue")
local Save = require("lib/save")
local SpriteAnim = require("lib/sprite_anim")
local Animations = require("content/animations")

local Validate = {}

local OPPOSITE = { north = "south", south = "north", east = "west", west = "east" }

function Validate.run()
  local errors = {}
  local function err(message) errors[#errors + 1] = message end

  local required_rooms = {
    "room.village", "room.cliff_path", "room.pine_hollow", "room.lighthouse_approach",
    "room.lantern_entrance", "room.lantern_hub", "room.lantern_combat_a", "room.lantern_key_room",
    "room.lantern_combat_b", "room.lantern_item_room", "room.lantern_boss", "room.lantern_ending",
  }
  for _, id in ipairs(required_rooms) do
    if not Rooms[id] then err("missing room " .. id) end
  end

  for id, def in pairs(Rooms) do
    local layout = Layouts[id]
    if not layout then
      err("missing layout for " .. id)
    else
      if layout.scene ~= def.scene then err("scene mismatch for " .. id) end
      if not layout.rows or #layout.rows ~= 12 then err("layout rows for " .. id) end
      for row_index, row in ipairs(layout.rows or {}) do
        if #row ~= 20 then err(string.format("layout row width %s:%d", id, row_index)) end
      end
    end
    if def.scene ~= ("scenes/room_" .. string.sub(id, 6) .. ".scene") then
      -- ids are room.<slug>; generated scenes use scenes/room_<slug>.scene
      err("unexpected scene path for " .. id .. ": " .. tostring(def.scene))
    end
    for _, npc in ipairs(def.npcs or {}) do
      if not Dialogue.npcs[npc.id] then err("missing npc dialogue " .. npc.id) end
    end
    for _, sign in ipairs(def.signs or {}) do
      if not Dialogue.signs[sign.id] then err("missing sign dialogue " .. sign.id) end
    end
    for _, door in ipairs(def.doors or {}) do
      local target = Rooms[door.to]
      if not target then
        err("door target missing " .. id .. " -> " .. tostring(door.to))
      else
        local paired = false
        for _, back in ipairs(target.doors or {}) do
          if back.id == door.entry then
            paired = true
            if back.to ~= id then err("asymmetric door " .. id .. "." .. door.id .. " -> " .. door.to .. "." .. door.entry) end
            if OPPOSITE[door.dir] ~= back.dir then err("non-opposite door directions " .. id .. "." .. door.id) end
          end
        end
        if not paired then err("missing return door " .. id .. "." .. door.id .. " -> " .. door.to .. "." .. door.entry) end
      end
    end
  end

  -- Every room must be reachable from the start through doors (ignoring locks for reachability).
  local visited = {}
  local queue = { "room.village" }
  visited["room.village"] = true
  local head = 1
  while head <= #queue do
    local id = queue[head]
    head = head + 1
    local def = Rooms[id]
    if def then
      for _, door in ipairs(def.doors or {}) do
        if Rooms[door.to] and not visited[door.to] then
          visited[door.to] = true
          queue[#queue + 1] = door.to
        end
      end
    end
  end
  for _, id in ipairs(required_rooms) do
    if not visited[id] then err("unreachable room " .. id) end
  end

  -- Critical content checks.
  if not (Rooms["room.lantern_key_room"].chests or {})[1] then err("missing key chest") end
  if not (Rooms["room.lantern_item_room"].chests or {})[1] then err("missing flare chest") end
  if not Rooms["room.lantern_boss"].boss then err("missing boss") end
  if not (Rooms["room.lantern_boss"].pickups or {})[1] then err("missing everflame pickup") end
  if not Rooms["room.lantern_ending"].ending then err("missing ending room") end

  -- Save parser rejects corrupt input and unsupported format/content versions.
  if Save.decode("") ~= nil then err("empty save should be rejected") end
  if Save.decode("not json") ~= nil then err("corrupt save should be rejected") end
  if Save.decode('{"format_version":99,"content_version":1,"health":3,"max_health":3,"flares":0,"keys":0,"room":"room.village","entry":"start","x":1,"y":1}') ~= nil then
    err("unsupported format_version should be rejected")
  end
  if Save.decode('{"format_version":1,"content_version":99,"health":3,"max_health":3,"flares":0,"keys":0,"room":"room.village","entry":"start","x":1,"y":1}') ~= nil then
    err("unsupported content_version should be rejected")
  end
  if #errors == 0 then loomis.log("save validation ok") end

  -- Sprite clip playback supports loops, one-shot completion, and speed scaling.
  local walk = SpriteAnim.new(Animations.hero_clips, "walk_down")
  local first = SpriteAnim.update(walk, 0.13)
  local second = SpriteAnim.update(walk, 0.13)
  if first == nil or second == nil or first == second then err("walk clip did not advance") end
  local attack = SpriteAnim.new(Animations.hero_clips, "attack_down")
  SpriteAnim.update(attack, 1.0)
  if not SpriteAnim.finished(attack) then err("attack clip did not finish") end
  if not SpriteAnim.play(attack, "attack_down", true) or SpriteAnim.finished(attack) then err("attack clip did not restart") end
  if #errors == 0 then loomis.log("animation validation ok") end

  if #errors > 0 then
    for _, message in ipairs(errors) do loomis.log("validation error: " .. message) end
    return false, errors
  end
  loomis.log("content validated " .. tostring(#required_rooms) .. " rooms")
  return true, errors
end

return Validate
