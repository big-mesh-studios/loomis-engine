-- Runtime collision/occupancy grid derivation from authored tilemaps + room content.
--
-- Terrain collision comes from the engine's cached tilemap collision mask (Ground layer
-- tile IDs + tileset tile flags); entity footprints/blockers are overlaid from content/rooms.
-- Rows are top-down strings using the same cell language as lib/collision.luau expects.
local RoomGrid = {}

local TREE_KINDS = {
  tree_green = true, tree_green2 = true, tree_leafy = true, tree_big = true,
  tree_dark = true, tree_dark2 = true, tree_dead = true, tree_sakura = true,
}
local HOUSE_KINDS = {
  house_orange = true, house_beige = true, house_red = true, house_shop = true, house_green = true,
}
local SOLID_PROP_KINDS = {
  box = true, box_red = true, urn_blue = true, urn_gold = true, urn_red = true, urn_orange = true,
  crate = true, pillar = true, crystal = true,
}

function RoomGrid.build(def)
  local info = loomis.tilemap_info(def.map)
  if not info then return nil end
  local width, height = info.width, info.height
  local flags = loomis.tilemap_collision(def.map)
  if not flags then return nil end
  local cell_by_flag = {
    [0] = ".",
    [1] = "#",
    [2] = "w",
    [3] = "w",
    [4] = "v",
    [5] = "#",
    [6] = "w",
    [7] = "w",
  }

  local cells = {}
  for y = 1, height do
    local row = {}
    local flag_row = flags[y]
    for x = 1, width do
      local f = flag_row and flag_row[x] or 0
      row[x] = cell_by_flag[f] or "."
    end
    cells[y] = row
  end

  local function set_cell(px, py, ch)
    if px >= 0 and px < width and py >= 0 and py < height then
      cells[py + 1][px + 1] = ch
    end
  end

  for _, prop in ipairs(def.props or {}) do
    local kind = prop.kind
    local px = math.floor(prop.x)
    local py = height - 1 - math.floor(prop.y)
    if TREE_KINDS[kind] then
      set_cell(px, py, "t")
    elseif kind == "rock_brown" then
      set_cell(px, py, "r")
    elseif HOUSE_KINDS[kind] then
      local x0 = math.floor(prop.x) - 2
      local y0 = height - 3 - math.floor(prop.y)
      for cy = y0, y0 + 2 do
        for cx = x0, x0 + 3 do
          set_cell(cx, cy, "h")
        end
      end
    elseif SOLID_PROP_KINDS[kind] then
      set_cell(px, py, "x")
    end
  end
  for _, br in ipairs(def.breakables or {}) do
    local ch = br.kind == "bush" and "b" or "o"
    set_cell(math.floor(br.x), height - 1 - math.floor(br.y), ch)
  end
  for _, crack in ipairs(def.cracks or {}) do
    set_cell(crack.tx, crack.ty, "c")
  end
  for _, sw in ipairs(def.secret_walls or {}) do
    for _, c in ipairs(sw.cells or {}) do
      set_cell(c.x, c.y, "s")
    end
  end
  for _, hazard in ipairs(def.hazards or {}) do
    set_cell(math.floor(hazard.x), height - 1 - math.floor(hazard.y), "v")
  end

  local rows = {}
  for y = 1, height do
    rows[y] = table.concat(cells[y])
  end
  return { width = width, height = height, rows = rows }
end

return RoomGrid
