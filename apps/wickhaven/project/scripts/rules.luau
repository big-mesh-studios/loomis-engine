-- Tuning constants for Wickhaven's Last Light.
local Rules = {}

Rules.TILE = 1.0
Rules.PLAYER_HALF_W = 0.28
Rules.PLAYER_HALF_H = 0.22
Rules.MOVE_SPEED = 3.6
Rules.ATTACK_DURATION = 0.24
Rules.ATTACK_HIT_START = 0.05
Rules.ATTACK_HIT_END = 0.18
Rules.ATTACK_COOLDOWN = 0.34
Rules.ATTACK_RANGE = 1.45
Rules.ATTACK_HALF_ARC = 0.55
Rules.INVULN_TIME = 1.0
Rules.KNOCKBACK_SPEED = 4.5
Rules.KNOCKBACK_DECAY = 12.0
Rules.INTERACT_RANGE = 1.5
Rules.MAX_FLARES = 8
Rules.FLARE_FUSE = 0.75
Rules.FLARE_RADIUS = 1.65
Rules.FLARE_MAX_ACTIVE = 4
Rules.CRAWLER_SPEED = 1.45
Rules.CRAWLER_HP = 2
Rules.CRAWLER_LUNGE_RANGE = 2.2
Rules.WISP_SPEED = 0.9
Rules.WISP_HP = 1
Rules.WISP_SHOT_SPEED = 3.2
Rules.WISP_TELEGRAPH = 0.45
Rules.BOSS_HP = 12
Rules.BOSS_PHASE_TWO_HP = 6
Rules.BOSS_STUN_TIME = 2.5
Rules.BOSS_HEART_VALUE = 1
Rules.HEART_PICKUP_RADIUS = 0.7
Rules.HAZARD_PERIOD = 3.0
Rules.HAZARD_WARN = 0.6
Rules.HAZARD_ACTIVE = 0.5

Rules.SOUND = {
  music_overworld = 1,
  music_dungeon = 2,
  music_boss = 3,
  sword = 4,
  hit = 5,
  hurt = 6,
  pickup = 7,
  chest = 8,
  door = 9,
  menu = 10,
  locked = 11,
  bomb_place = 12,
  bomb_explode = 13,
  shield_block = 14,
  heal = 15,
  boss_defeat = 16,
}

Rules.SAVE_KEY = "save.continue"
Rules.SAVE_FORMAT = 1
Rules.SAVE_CONTENT = 1

Rules.DIR_VEC = {
  north = { 0, 1 },
  south = { 0, -1 },
  east = { 1, 0 },
  west = { -1, 0 },
}

Rules.DOOR_TRIGGER = {
  north = { min_x = 9.1, max_x = 10.9, min_y = 11.1, max_y = 99 },
  south = { min_x = 9.1, max_x = 10.9, min_y = -99, max_y = 0.9 },
  east = { min_x = 19.1, max_x = 99, min_y = 5.1, max_y = 6.9 },
  west = { min_x = -99, max_x = 0.9, min_y = 5.1, max_y = 6.9 },
}

Rules.DOOR_SPAWN = {
  north = { x = 10.0, y = 9.5 },
  south = { x = 10.0, y = 2.5 },
  east = { x = 17.5, y = 6.0 },
  west = { x = 2.5, y = 6.0 },
}

return Rules
