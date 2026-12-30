-- Small AABB-vs-tile-grid collision helper driven by generated room layouts.
-- Layout rows are top-to-bottom; world tile y is 0 at the bottom, so row = 12 - ty.
local Collision = {}

local SOLID = {
  ["#"] = true,
  ["w"] = true,
  ["p"] = true,
  ["t"] = true,
  ["c"] = true,
}

function Collision.cell(grid, tx, ty)
  if tx < 0 or tx > 19 or ty < 0 or ty > 11 then return "#" end
  local row = 12 - ty
  local line = grid.rows[row]
  if not line then return "#" end
  return string.sub(line, tx + 1, tx + 1)
end

function Collision.solid(grid, tx, ty, extra_blocked)
  local ch = Collision.cell(grid, tx, ty)
  if SOLID[ch] then return true end
  if extra_blocked and extra_blocked(tx, ty, ch) then return true end
  return false
end

function Collision.collides(grid, x, y, hw, hh, extra_blocked)
  local min_tx = math.floor(x - hw)
  local max_tx = math.floor(x + hw)
  local min_ty = math.floor(y - hh)
  local max_ty = math.floor(y + hh)
  for ty = min_ty, max_ty do
    for tx = min_tx, max_tx do
      if Collision.solid(grid, tx, ty, extra_blocked) then return true end
    end
  end
  return false
end

function Collision.move(grid, x, y, dx, dy, hw, hh, extra_blocked)
  local nx = x + dx
  if not Collision.collides(grid, nx, y, hw, hh, extra_blocked) then x = nx end
  local ny = y + dy
  if not Collision.collides(grid, x, ny, hw, hh, extra_blocked) then y = ny end
  return x, y
end

return Collision
