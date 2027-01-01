-- Content validation for the Wickhaven living slice: room metadata, layout dimensions,
-- save schema, composition/animation clips, and atlas coverage. Scene-authored room
-- markers, doors, dialogue references, reachability, and critical content are validated
-- offline by apps/wickhaven/tools/room_layout_check.py.
local Rooms = require("content/rooms")
local Save = require("lib/save")
local SpriteAnim = require("lib/sprite_anim")
local Animations = require("content/animations")
local Atlas = require("content/atlas")

local Validate = {}

function Validate.run()
  local errors = {}
  local function err(message) errors[#errors + 1] = message end

  local required_rooms = {
    "room.village", "room.cliff_path", "room.pine_hollow", "room.lighthouse_approach",
    "room.lantern_entrance", "room.lantern_hub", "room.lantern_combat_a", "room.lantern_key_room",
    "room.lantern_combat_b", "room.lantern_item_room", "room.lantern_boss", "room.lantern_ending",
  }
  local valid_music = { village = true, field = true, dungeon = true, boss = true, ending = true }
  for _, id in ipairs(required_rooms) do
    if not Rooms[id] then err("missing room " .. id) end
  end

  for id, def in pairs(Rooms) do
    -- Room entities (doors, props, NPCs, enemies, pickups, hazards, cracks, braziers, boss,
    -- spawn) are scene-authored prefab markers validated offline by room_layout_check.py.
    -- Keep startup validation metadata-only so the first script frame stays within budget.
    local width, height = def.width, def.height
    if not width or not height then
      err("missing tilemap dimensions for " .. id)
    else
      if width <= 0 or height <= 0 then err("invalid map size for " .. id) end
      local is_overworld = (id == "room.village" or id == "room.cliff_path" or id == "room.pine_hollow" or id == "room.lighthouse_approach")
      if is_overworld then
        if width < 40 or height < 24 or width > 60 or height > 36 then
          err("overworld map size out of range for " .. id)
        end
      else
        if width < 32 or height < 22 or width > 48 or height > 32 then
          err("dungeon map size out of range for " .. id)
        end
      end
    end
    if not def.name or def.name == "" then err("missing room name for " .. id) end
    if not valid_music[def.music or ""] then err("invalid music track for " .. id) end
    if def.scene ~= ("scenes/room_" .. string.sub(id, 6) .. ".scene") then
      err("unexpected scene path for " .. id .. ": " .. tostring(def.scene))
    end
  end
  if not Rooms["room.lantern_item_room"].brazier_reward then err("missing brazier secret reward") end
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

  -- Composed-hero sprite clip playback & sheet bounds.
  local walk = SpriteAnim.new(Animations.hero_clips, "walk_down")
  local first = SpriteAnim.update(walk, 0.13)
  local second = SpriteAnim.update(walk, 0.13)
  if first == nil or second == nil or first == second then err("walk clip did not advance") end
  local attack = SpriteAnim.new(Animations.hero_clips, "attack_down")
  SpriteAnim.update(attack, 1.0)
  if not SpriteAnim.finished(attack) then err("attack clip did not finish") end
  if not SpriteAnim.play(attack, "attack_down", true) or SpriteAnim.finished(attack) then err("attack clip did not restart") end
  local hero_cells = Animations.hero_columns * Animations.hero_rows
  for name, clip in pairs(Animations.hero_clips) do
    for _, cell in ipairs(clip.frames) do
      if cell < 0 or cell >= hero_cells then err("hero clip out of bounds " .. name) end
    end
  end
  local sword_cells = Animations.sword_columns * Animations.sword_rows
  for name, clip in pairs(Animations.sword_clips) do
    for _, cell in ipairs(clip.frames) do
      if cell < 0 or cell >= sword_cells then err("sword clip out of bounds " .. name) end
    end
  end
  if not Animations.shield_offsets.down or not Animations.shield_block_offsets.left then err("missing shield offsets") end
  if #errors == 0 then loomis.log("animation validation ok") end

  -- Curated atlas entries used by the presentation layer must exist.
  local required_atlas = {
    "npc_maren", "npc_pell", "npc_june", "npc_tobin", "crawler_0", "wisp_0", "chest_closed", "chest_open",
    "heart", "tideheart", "key", "flare", "sign", "save_lamp", "brazier", "brazier_lit", "vent", "crack_wall",
    "everflame", "flame_0", "ember_0", "slash_0", "spin_0", "blast_0", "puff_0", "spark_0", "house_orange", "open_floor",
    "tree_green", "tree_dark", "lantern_gate", "pot", "bush",
  }
  for _, name in ipairs(required_atlas) do
    if not (Atlas.objects and Atlas.objects[name]) then err("missing atlas object " .. name) end
  end
  if #errors == 0 then loomis.log("atlas validation ok") end

  if #errors > 0 then
    for _, message in ipairs(errors) do loomis.log("validation error: " .. message) end
    return false, errors
  end
  loomis.log("content validated " .. tostring(#required_rooms) .. " rooms")
  return true, errors
end

return Validate
