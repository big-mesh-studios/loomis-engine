-- Runtime bridge from scene-authored `gameplay.Marker` prefab instances to room data.
--
-- Room scenes are the authored source of truth for props, doors, encounters, pickups,
-- interactables, hazards, cracks, and braziers. On room entry this module queries the
-- active scene overlay, converts marker components/transforms into the tables game.luau
-- consumes, and hides the preview sprites so the pooled gameplay renderer owns visuals.
local RoomMarkers = {}

local COMPONENT = "gameplay.Marker"

local function text_field(entity, field)
  local value = loomis.get_text(entity, COMPONENT, field)
  if type(value) ~= "string" then return "" end
  return value
end

local function number_field(entity, field)
  local value = loomis.get_field(entity, COMPONENT, field)
  if type(value) == "number" then return value end
  return 0
end

local function bool_field(entity, field)
  return loomis.get_field(entity, COMPONENT, field) == true
end

local function marker_position(entity)
  local x, y = loomis.get_position2d(entity)
  if x ~= nil and y ~= nil then return x, y end
  local x3, y3 = loomis.get_position3d(entity)
  if x3 ~= nil and y3 ~= nil then return x3, y3 end
  return 0, 0
end

function RoomMarkers.collect()
  local data = {
    spawn = nil,
    doors = {},
    npcs = {},
    signs = {},
    enemies = {},
    chests = {},
    pickups = {},
    save_points = {},
    racks = {},
    hazards = {},
    props = {},
    breakables = {},
    cracks = {},
    secret_walls = {},
    braziers = {},
    boss = nil,
  }
  local secret_wall_by_flag = {}
  local entities = loomis.query(COMPONENT)
  local markers = {}
  for _, entity in ipairs(entities) do
    local kind = text_field(entity, "kind")
    local variant = text_field(entity, "variant")
    local id = text_field(entity, "id")
    local group = text_field(entity, "group")
    local target = text_field(entity, "target")
    local entry = text_field(entity, "entry")
    local flag = text_field(entity, "flag")
    local requires_flag = text_field(entity, "requires_flag")
    local drop = text_field(entity, "drop")
    local tx = number_field(entity, "tx")
    local ty = number_field(entity, "ty")
    local order = number_field(entity, "order")
    local locked_key = bool_field(entity, "locked_key")
    local hint = bool_field(entity, "hint")
    local x, y = marker_position(entity)

    -- Preview sprite from the prefab is editor-facing; gameplay visuals use the pool.
    if loomis.get_field(entity, "render.Sprite", "layer_mask") ~= nil then
      loomis.set_field(entity, "render.Sprite", "layer_mask", 0)
    end
    markers[#markers + 1] = {
      kind = kind, variant = variant, id = id, group = group, target = target,
      entry = entry, flag = flag, requires_flag = requires_flag, drop = drop,
      tx = tx, ty = ty, order = order, locked_key = locked_key, hint = hint,
      x = x, y = y,
    }
  end
  -- Scene reconciliation reuses ECS slots, so component-query order is not authored order.
  -- Sort by explicit marker order and deterministic tie-breakers before building room lists.
  table.sort(markers, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    if a.kind ~= b.kind then return a.kind < b.kind end
    if a.x ~= b.x then return a.x < b.x end
    if a.y ~= b.y then return a.y < b.y end
    if a.variant ~= b.variant then return a.variant < b.variant end
    return a.id < b.id
  end)
  for _, marker in ipairs(markers) do
    local kind = marker.kind
    local variant = marker.variant
    local id = marker.id
    local group = marker.group
    local target = marker.target
    local entry = marker.entry
    local flag = marker.flag
    local requires_flag = marker.requires_flag
    local drop = marker.drop
    local tx = marker.tx
    local ty = marker.ty
    local locked_key = marker.locked_key
    local hint = marker.hint
    local x, y = marker.x, marker.y

    if kind == "spawn" then
      data.spawn = { x = x, y = y }
    elseif kind == "door" then
      local door = { id = id, dir = variant, to = target, entry = entry }
      if requires_flag ~= "" then door.requires_flag = requires_flag end
      if locked_key then door.locked_key = true end
      data.doors[#data.doors + 1] = door
    elseif kind == "npc" then
      data.npcs[#data.npcs + 1] = { id = id, x = x, y = y }
    elseif kind == "sign" then
      data.signs[#data.signs + 1] = { id = id, x = x, y = y }
    elseif kind == "enemy" then
      data.enemies[#data.enemies + 1] = { kind = variant, x = x, y = y }
    elseif kind == "chest" then
      data.chests[#data.chests + 1] = { id = id, gives = variant, x = x, y = y }
    elseif kind == "pickup" then
      local pickup = { id = id, kind = variant, x = x, y = y }
      if requires_flag ~= "" then pickup.requires_flag = requires_flag end
      data.pickups[#data.pickups + 1] = pickup
    elseif kind == "save_point" then
      data.save_points[#data.save_points + 1] = { id = id, x = x, y = y }
    elseif kind == "rack" then
      data.racks[#data.racks + 1] = { id = id, x = x, y = y }
    elseif kind == "hazard" then
      data.hazards[#data.hazards + 1] = { id = id, x = x, y = y }
    elseif kind == "prop" then
      data.props[#data.props + 1] = { kind = variant, x = x, y = y }
    elseif kind == "breakable" then
      data.breakables[#data.breakables + 1] = { id = id, kind = variant, x = x, y = y, drop = drop }
    elseif kind == "crack" then
      data.cracks[#data.cracks + 1] = {
        group = group,
        flag = flag,
        tx = math.floor(tx + 0.5),
        ty = math.floor(ty + 0.5),
        x = x,
        y = y,
        hint = hint,
      }
    elseif kind == "secret_wall" then
      local key = flag
      local wall = secret_wall_by_flag[key]
      if not wall then
        wall = { flag = flag, cells = {} }
        secret_wall_by_flag[key] = wall
        data.secret_walls[#data.secret_walls + 1] = wall
      end
      wall.cells[#wall.cells + 1] = {
        x = math.floor(tx + 0.5),
        y = math.floor(ty + 0.5),
      }
    elseif kind == "brazier" then
      data.braziers[#data.braziers + 1] = { id = id, x = x, y = y, flag = flag }
    elseif kind == "boss" then
      data.boss = { id = id, x = x, y = y }
    end
  end
  return data
end

function RoomMarkers.apply(def)
  local data = RoomMarkers.collect()
  def.spawn = data.spawn
  def.doors = data.doors
  def.npcs = data.npcs
  def.signs = data.signs
  def.enemies = data.enemies
  def.chests = data.chests
  def.pickups = data.pickups
  def.save_points = data.save_points
  def.racks = data.racks
  def.hazards = data.hazards
  def.props = data.props
  def.breakables = data.breakables
  def.cracks = data.cracks
  def.secret_walls = data.secret_walls
  def.braziers = data.braziers
  def.boss = data.boss
  return data
end

return RoomMarkers
