-- Tuning constants and map-size-aware door helpers for Wickhaven's Last Light.
local Rules = {}

Rules.TILE = 1.0
Rules.PLAYER_HALF_W = 0.28
Rules.PLAYER_HALF_H = 0.22
Rules.MOVE_SPEED = 3.6
Rules.ATTACK_DURATION = 0.24
Rules.ATTACK_HIT_START = 0.04
Rules.ATTACK_HIT_END = 0.17
Rules.ATTACK_COOLDOWN = 0.30
Rules.ATTACK_RANGE = 1.45
Rules.ATTACK_HALF_ARC = 0.60
Rules.COMBO_WINDOW = 0.55
Rules.COMBO_DAMAGE = { 1, 1, 2 }
Rules.COMBO_RANGE = { 1.45, 1.55, 1.8 }
Rules.COMBO_ARC = { 0.60, 0.68, 0.85 }
Rules.SPIN_CHARGE_TIME = 0.55
Rules.SPIN_DURATION = 0.34
Rules.SPIN_RADIUS = 2.1
Rules.SPIN_DAMAGE = 2
Rules.PARRY_WINDOW = 0.22
Rules.PARRY_STUN_TIME = 1.35
Rules.INVULN_TIME = 1.0
Rules.KNOCKBACK_SPEED = 4.5
Rules.KNOCKBACK_DECAY = 12.0
Rules.INTERACT_RANGE = 1.6
Rules.MAX_FLARES = 8
Rules.FLARE_FUSE = 1.05
Rules.FLARE_TOSS_SPEED = 4.4
Rules.FLARE_TOSS_OFFSET = 0.55
Rules.FLARE_FRICTION = 5.0
Rules.FLARE_BOUNCE = 0.55
Rules.FLARE_RADIUS = 2.0
Rules.FLARE_CHAIN_RADIUS = 2.2
Rules.FLARE_MAX_ACTIVE = 4
Rules.FLARE_SELF_RADIUS = 0.85
Rules.CRAWLER_SPEED = 1.5
Rules.CRAWLER_HP = 2
Rules.CRAWLER_NOTICE = 6.0
Rules.CRAWLER_LUNGE_RANGE = 2.4
Rules.CRAWLER_WINDUP = 0.42
Rules.CRAWLER_LUNGE_TIME = 0.28
Rules.CRAWLER_LUNGE_SPEED = 5.2
Rules.CRAWLER_RECOVER = 0.85
Rules.WISP_SPEED = 0.95
Rules.WISP_HP = 1
Rules.WISP_SHOT_SPEED = 3.4
Rules.WISP_TELEGRAPH = 0.55
Rules.WISP_COOLDOWN = 1.8
Rules.BOSS_HP = 16
Rules.BOSS_PHASE_TWO_HP = 8
Rules.BOSS_STUN_TIME = 2.6
Rules.BOSS_AIR_TIME = 1.35
Rules.BOSS_WINDUP_TIME = 0.45
Rules.BOSS_SWOOP_TIME = 0.52
Rules.BOSS_SWOOP_SPEED = 5.6
Rules.BOSS_LAND_TIME = 1.25
Rules.BOSS_EMBER_COUNT = 8
Rules.BOSS_EMBER_SPEED = 2.3
Rules.HEART_PICKUP_RADIUS = 0.72
Rules.HAZARD_PERIOD = 3.0
Rules.HAZARD_WARN = 0.6
Rules.HAZARD_ACTIVE = 0.5

Rules.VIEW_HALF_W = 10.0
Rules.VIEW_HALF_H = 6.0
Rules.CAM_DEADZONE = 0.35
Rules.CAM_LOOKAHEAD = 0.65
Rules.CAM_SMOOTH = 7.5
Rules.CAM_SHAKE_MAX = 0.32

Rules.SAVE_KEY = "save.continue"
Rules.SAVE_FORMAT = 1
Rules.SAVE_CONTENT = 1

Rules.DIR_VEC = {
  north = { 0, 1 },
  south = { 0, -1 },
  east = { 1, 0 },
  west = { -1, 0 },
}

-- Compute an entry spawn from the current map dimensions. Entry names are the side of the
-- door the player came through ("west" = arrived at the western edge, etc.).
function Rules.door_spawn(def, entry)
  if not def then return 3.0, 4.0 end
  if entry == "start" and def.spawn then return def.spawn.x, def.spawn.y end
  local w = def.width or 20
  local h = def.height or 12
  local mx = w * 0.5
  local my = h * 0.5
  if entry == "north" then return mx, h - 2.5 end
  if entry == "south" then return mx, 2.5 end
  if entry == "west" then return 2.5, my end
  if entry == "east" then return w - 2.5, my end
  if def.spawn then return def.spawn.x, def.spawn.y end
  return mx, my
end

function Rules.door_triggered(def, dir, x, y)
  if not def then return false end
  local w = def.width or 20
  local h = def.height or 12
  local mx = w * 0.5
  local my = h * 0.5
  if dir == "north" then return math.abs(x - mx) <= 1.25 and y >= h - 0.95 end
  if dir == "south" then return math.abs(x - mx) <= 1.25 and y <= 0.95 end
  if dir == "west" then return x <= 0.95 and math.abs(y - my) <= 1.25 end
  if dir == "east" then return x >= w - 0.95 and math.abs(y - my) <= 1.25 end
  return false
end

-- Clamp world coordinates/targets for the camera to the current map bounds.
function Rules.camera_clamp(def, x, y)
  local w = def and def.width or 20
  local h = def and def.height or 12
  local hw = Rules.VIEW_HALF_W
  local hh = Rules.VIEW_HALF_H
  local cx = x
  local cy = y
  if w <= hw * 2 then cx = w * 0.5 else cx = math.max(hw, math.min(w - hw, x)) end
  if h <= hh * 2 then cy = h * 0.5 else cy = math.max(hh, math.min(h - hh, y)) end
  return cx, cy
end

return Rules
