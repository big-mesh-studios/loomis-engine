-- Authored room metadata for Wickhaven's Last Light.
-- Room entities (doors, props, NPCs, enemies, pickups, interactables, hazards,
-- cracks, braziers, boss, spawn) are scene-authored prefab marker instances in
-- scenes/room_*.scene and are read at runtime by content/room_markers.luau.
-- Tilemaps live in assets/maps/*.tilemap; collision grids are derived at runtime
-- from tilemap flags plus the active room's marker entities.
local RoomGrid = require("content/room_grid")

local defs = {
  ["room.village"] = {
    name = "Wickhaven",
    music = "village",
  },
  ["room.cliff_path"] = {
    name = "Cliff Path",
    music = "field",
  },
  ["room.pine_hollow"] = {
    name = "Pine Hollow",
    music = "field",
  },
  ["room.lighthouse_approach"] = {
    name = "Lighthouse Approach",
    music = "field",
  },
  ["room.lantern_entrance"] = {
    name = "Sunken Lantern: Entry",
    music = "dungeon",
    auto_save_flag = "save.dungeon_entrance",
  },
  ["room.lantern_hub"] = {
    name = "Sunken Lantern: Cistern Hub",
    music = "dungeon",
  },
  ["room.lantern_combat_a"] = {
    name = "Sunken Lantern: Cistern Landing",
    music = "dungeon",
  },
  ["room.lantern_key_room"] = {
    name = "Sunken Lantern: Lamp Room",
    music = "dungeon",
  },
  ["room.lantern_combat_b"] = {
    name = "Sunken Lantern: Pump Room",
    music = "dungeon",
  },
  ["room.lantern_item_room"] = {
    name = "Sunken Lantern: Flare Vault",
    music = "dungeon",
    crack_hint = true,
    brazier_reward = { lit_flags = {"flag.brazier.lantern_item_room.1", "flag.brazier.lantern_item_room.2"}, opens_flag = "flag.secret.item_room_open", banner = "Both braziers flare! A hidden cache opens to the east." },
  },
  ["room.lantern_boss"] = {
    name = "Sunken Lantern: Snuffer's Nest",
    music = "boss",
  },
  ["room.lantern_ending"] = {
    name = "Sunken Lantern: Beacon Chamber",
    music = "ending",
    ending = true,
  },
}

for id, def in pairs(defs) do
  local slug = string.sub(id, 6)
  def.id = id
  def.scene = "scenes/room_" .. slug .. ".scene"
  def.map = "map_" .. slug
  -- Resolve tilemap-backed fields lazily: script validation loads modules in a probe
  -- context without engine host callbacks, so top-level module code must stay pure data.
  setmetatable(def, {
    __index = function(self, key)
      if key == "grid" then
        local grid = RoomGrid.build(self)
        rawset(self, "grid", grid)
        return grid
      elseif key == "width" or key == "height" then
        local info = loomis.tilemap_info(self.map)
        if not info then return nil end
        rawset(self, "width", info.width)
        rawset(self, "height", info.height)
        return rawget(self, key)
      end
      return nil
    end,
  })
end

return defs
