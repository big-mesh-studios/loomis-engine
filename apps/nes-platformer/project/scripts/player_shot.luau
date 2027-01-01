-- Buster pellet: moves horizontally, stops at solid tiles, expires, and lets Hitbox2D apply
-- damage for one frame before requesting despawn.
local Rules = require("rules")

local dir = 1
local life = Rules.SHOT_LIFETIME
local pending_hit = false
local map_info = nil
local solid_rows = nil
local map = Rules.MAP

local function read_direction(entity)
  local scale = loomis.get_vector(entity, "render.Transform2D", "scale")
  if scale and (scale[1] or 1) < 0 then return -1 end
  return 1
end

local function is_solid_tile(world_x, world_y)
  if not map_info or not solid_rows then return false end
  local tx = math.floor(world_x)
  local ty = math.floor(world_y)
  if tx < 0 or tx >= map_info.width or ty < 0 or ty >= map_info.height then return true end
  -- tilemap_collision returns top-down rows (row 1 = top); world y is bottom-up.
  local row_index = map_info.height - ty
  local row = solid_rows[row_index]
  if not row then return true end
  local flags = tonumber(row[tx + 1]) or 0
  return (flags % 2) == 1
end

function M_on_start(entity)
  dir = read_direction(entity)
  life = Rules.SHOT_LIFETIME
  pending_hit = false
  map_info = loomis.tilemap_info(map)
  solid_rows = loomis.tilemap_collision(map)
  if not map_info or not solid_rows then
    -- Fall back to map bounds if the tilemap is unavailable.
    map_info = map_info or { width = 72, height = 14 }
    solid_rows = nil
  end
end

function M_update(entity, dt)
  if dt <= 0 then return end
  if pending_hit then
    loomis.despawn(entity)
    return
  end
  life = life - dt
  if life <= 0 then
    loomis.despawn(entity)
    return
  end
  local x, y = loomis.get_position2d(entity)
  if x == nil or y == nil then return end
  local nx = x + dir * Rules.SHOT_SPEED * dt
  local ny = y
  if is_solid_tile(nx, ny) then
    loomis.despawn(entity)
    return
  end
  -- Detect an enemy hurtbox; despawn one frame later so host Hitbox2D applies damage this frame.
  local overlapping_enemy = false
  for _, other in ipairs(loomis.query("gameplay.Hurtbox2D")) do
    local team = tonumber(loomis.get_field(other, "gameplay.Hurtbox2D", "team") or 0)
    if team ~= 1 then
      local ox, oy = loomis.get_position2d(other)
      local half = loomis.get_vector(other, "gameplay.Hurtbox2D", "half_extents")
      if ox ~= nil and oy ~= nil and half then
        if math.abs(nx - ox) <= (half[1] or 0) + 0.22 and math.abs(ny - oy) <= (half[2] or 0) + 0.16 then
          overlapping_enemy = true
          break
        end
      end
    end
  end
  if overlapping_enemy then pending_hit = true end
  loomis.set_position2d(entity, nx, ny)
  loomis.set_vector(entity, "render.Transform2D", "scale", { dir, 1 })
end

return { on_start = M_on_start, update = M_update }
