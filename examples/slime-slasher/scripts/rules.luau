-- Shared tuning values and small helpers for Slime Slasher.
-- This is a plain Luau module loaded with `require("rules")` by game.luau.

local Rules = {}

Rules.MAX_HP = 5
Rules.MOVE_SPEED = 4.2
Rules.ATTACK_MOVE_FACTOR = 0.45
Rules.ATTACK_COOLDOWN = 0.34
Rules.ATTACK_DURATION = 0.26
Rules.ATTACK_HIT_START = 0.10
Rules.ATTACK_HIT_END = 0.82
Rules.ATTACK_RANGE = 1.65
Rules.ATTACK_POINT_BLANK = 0.80
Rules.ATTACK_HALF_ARC_DEGREES = 70
Rules.INVULNERABLE_TIME = 1.0
Rules.CONTACT_RANGE = 0.72
Rules.SLIME_SEPARATION = 0.62
Rules.KNOCKBACK = 5.5
Rules.SCORE_PER_SLIME = 10
Rules.WAVE_DELAY = 1.2
Rules.RESTART_DELAY = 0.45

Rules.MAP_WIDTH = 28
Rules.MAP_HEIGHT = 18
Rules.BOUNDS = { min_x = 1.25, max_x = 26.75, min_y = 1.25, max_y = 16.75 }

Rules.CAMERA_HALF_HEIGHT = 5.2
-- Camera2D uses a 2D world scale; the host viewport is roughly 16:10 in the editor.
Rules.CAMERA_HALF_WIDTH = 8.2

-- Waves are 1-based in comments and HUD text; `hp` above 1 marks an elite slime.
Rules.WAVES = {
  { count = 4, speed = 1.15, hp = 1 },
  { count = 6, speed = 1.35, hp = 1 },
  { count = 8, speed = 1.55, hp = 2 },
}

-- Deterministic ring of spawn points spread around the glade. The first point is intentionally
-- close to the player's starting spot so the first fight starts quickly.
Rules.SPAWN_POINTS = {
  { x = 16.0, y = 9.0 },
  { x = 21.5, y = 5.0 },
  { x = 6.5, y = 5.0 },
  { x = 21.5, y = 13.0 },
  { x = 6.5, y = 13.0 },
  { x = 14.0, y = 15.2 },
  { x = 14.0, y = 2.8 },
  { x = 24.5, y = 9.0 },
  { x = 3.5, y = 9.0 },
  { x = 9.5, y = 14.5 },
  { x = 18.5, y = 14.5 },
  { x = 9.5, y = 3.5 },
  { x = 18.5, y = 3.5 },
}

function Rules.clamp(value, lo, hi)
  if value < lo then return lo end
  if value > hi then return hi end
  return value
end

function Rules.atan2(y, x)
  if math.atan2 then return math.atan2(y, x) end
  return math.atan(y, x)
end

function Rules.cosine_half_arc()
  return math.cos(Rules.ATTACK_HALF_ARC_DEGREES * math.pi / 180)
end

return Rules
