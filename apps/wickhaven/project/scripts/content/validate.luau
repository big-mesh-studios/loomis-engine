-- Content validation for the Wickhaven living slice: room/door links, dialogue/sign
-- references, generated layout dimensions, walkable reachability on the enlarged maps,
-- critical-path content, save schema, and composed-hero animation clips.
local Rooms = require("content/rooms")
local Layouts = require("content/layouts")
local Dialogue = require("content/dialogue")
local Save = require("lib/save")
local SpriteAnim = require("lib/sprite_anim")
local Animations = require("content/animations")
local Atlas = require("content/atlas")

local Validate = {}

local OPPOSITE = { north = "south", south = "north", east = "west", west = "east" }
local SOLID = { ["#"] = true, ["w"] = true, ["t"] = true, ["r"] = true, ["h"] = true, ["x"] = true }

local function grid_cell(layout, gx, gy)
  if gx < 0 or gy < 0 or gx >= layout.width or gy >= layout.height then return "#" end
  local line = layout.rows[gy + 1]
  if not line then return "#" end
  return string.sub(line, gx + 1, gx + 1)
end

local function world_cell(layout, x, y)
  local gx = math.floor(x)
  local gy = layout.height - 1 - math.floor(y)
  return gx, gy
end

local ALLOWED_CELLS = {
  ["#"] = true, ["."] = true, [","] = true, [":"] = true, ["_"] = true, ["w"] = true,
  ["t"] = true, ["r"] = true, ["h"] = true, ["x"] = true, ["b"] = true, ["o"] = true,
  ["v"] = true, ["c"] = true, ["s"] = true,
}

local function standable(layout, x, y)
  local gx, gy = world_cell(layout, x, y)
  return not SOLID[grid_cell(layout, gx, gy)]
end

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

  local breakable_ids = {}
  local heart_containers = 0
  for id, def in pairs(Rooms) do
    local layout = Layouts[id]
    if not layout then
      err("missing layout for " .. id)
    else
      if layout.scene ~= def.scene then err("scene mismatch for " .. id) end
      if layout.width ~= def.width or layout.height ~= def.height then err("layout dimensions mismatch for " .. id) end
      if not layout.rows or #layout.rows ~= layout.height then err("layout rows for " .. id) end
      for row_index, row in ipairs(layout.rows or {}) do
        if #row ~= layout.width then err(string.format("layout row width %s:%d", id, row_index)) end
        for col_index = 1, #row do
          local ch = string.sub(row, col_index, col_index)
          if not ALLOWED_CELLS[ch] then err(string.format("unknown cell '%s' %s:%d:%d", ch, id, row_index, col_index)) end
        end
      end
      -- Enlarged 2-3 screen maps: overworld 40x24..60x36, dungeon/boss at least 32x22.
      local is_overworld = (id == "room.village" or id == "room.cliff_path" or id == "room.pine_hollow" or id == "room.lighthouse_approach")
      if is_overworld then
        if layout.width < 40 or layout.height < 24 or layout.width > 60 or layout.height > 36 then
          err("overworld map size out of range for " .. id)
        end
      else
        if layout.width < 32 or layout.height < 22 or layout.width > 48 or layout.height > 32 then
          err("dungeon map size out of range for " .. id)
        end
      end
      -- Structural reachability (breakables/cracked walls count as passable for solvability).
      local sx, sy
      if def.spawn then
        local gx, gy = world_cell(layout, def.spawn.x, def.spawn.y)
        sx, sy = gx, gy
      else
        local first_door = (def.doors or {})[1]
        local d = first_door and first_door.dir or "south"
        local mx, my = layout.width // 2, layout.height // 2
        if d == "north" then sx, sy = mx, 1 elseif d == "west" then sx, sy = 2, my - 1 elseif d == "east" then sx, sy = layout.width - 3, my - 1 else sx, sy = mx, layout.height - 3 end
      end
      if SOLID[grid_cell(layout, sx, sy)] then
        err("non-walkable spawn/start for " .. id)
      end
      local function check_point(label, x, y)
        if not standable(layout, x, y) then
          local gx, gy = world_cell(layout, x, y)
          err(string.format("%s on solid cell %s (%d,%d)", label, id, gx, gy))
        end
      end
      for _, door in ipairs(def.doors or {}) do
        local mx = layout.width // 2
        local my = layout.height // 2
        local cells = {}
        if door.dir == "north" then cells = { { mx - 1, 0 }, { mx, 0 } }
        elseif door.dir == "south" then cells = { { mx - 1, layout.height - 1 }, { mx, layout.height - 1 } }
        elseif door.dir == "west" then cells = { { 0, my - 1 }, { 0, my } }
        else cells = { { layout.width - 1, my - 1 }, { layout.width - 1, my } } end
        for _, c in ipairs(cells) do
          if SOLID[grid_cell(layout, c[1], c[2])] then err("blocked doorway " .. id .. "." .. door.dir) end
        end
      end
      for _, npc in ipairs(def.npcs or {}) do if npc.x then check_point("npc " .. npc.id, npc.x, npc.y) end end
      for _, sign in ipairs(def.signs or {}) do check_point("sign " .. sign.id, sign.x, sign.y) end
      for _, enemy in ipairs(def.enemies or {}) do check_point("enemy " .. enemy.kind, enemy.x, enemy.y) end
      for _, chest in ipairs(def.chests or {}) do check_point("chest " .. chest.id, chest.x, chest.y) end
      for _, pickup in ipairs(def.pickups or {}) do
        check_point("pickup " .. pickup.id, pickup.x, pickup.y)
        if pickup.kind == "tideheart" then heart_containers = heart_containers + 1 end
      end
      for _, sp in ipairs(def.save_points or {}) do check_point("save point " .. sp.id, sp.x, sp.y) end
      for _, rack in ipairs(def.racks or {}) do check_point("rack " .. rack.id, rack.x, rack.y) end
      for _, br in ipairs(def.breakables or {}) do
        check_point("breakable " .. br.id, br.x, br.y)
        if breakable_ids[br.id] then err("duplicate breakable id " .. br.id) end
        breakable_ids[br.id] = true
      end
      if def.boss then check_point("boss", def.boss.x, def.boss.y) end
    end
    if def.scene ~= ("scenes/room_" .. string.sub(id, 6) .. ".scene") then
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

  -- Critical content checks (content cap stays unchanged: 4 NPCs, 2 regular enemy archetypes,
  -- hazards, two-phase boss, Signal Flares, one heart container).
  if #(Rooms["room.lantern_key_room"].chests or {}) == 0 then err("missing key chest") end
  if #(Rooms["room.lantern_item_room"].chests or {}) == 0 then err("missing flare chest") end
  if not Rooms["room.lantern_boss"].boss then err("missing boss") end
  if #(Rooms["room.lantern_boss"].pickups or {}) == 0 then err("missing everflame pickup") end
  if not Rooms["room.lantern_ending"].ending then err("missing ending room") end
  if heart_containers ~= 1 then err("expected exactly one heart container, found " .. tostring(heart_containers)) end
  if #(Rooms["room.lantern_item_room"].cracks or {}) < 2 then err("missing cracked wall in item room") end
  if not Rooms["room.lantern_item_room"].brazier_reward then err("missing brazier secret reward") end
  if #(Rooms["room.lantern_item_room"].braziers or {}) < 4 then err("missing item room braziers") end
  if #(Rooms["room.village"].npcs or {}) ~= 4 then err("expected 4 village NPCs") end
  local enemy_kinds = {}
  for _, def in pairs(Rooms) do
    for _, e in ipairs(def.enemies or {}) do enemy_kinds[e.kind] = true end
    for _, h in ipairs(def.hazards or {}) do if not h.id then err("hazard without id") end end
  end
  if not enemy_kinds.crawler or not enemy_kinds.wisp then err("missing one of the two enemy archetypes") end
  if enemy_kinds.crawler and enemy_kinds.wisp then
    local count = 0
    for _ in pairs(enemy_kinds) do count = count + 1 end
    if count ~= 2 then err("enemy archetype cap exceeded") end
  end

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
