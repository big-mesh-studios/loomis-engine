-- Slime Slasher: a small top-down 2D hack-and-slash example for Loomis.
--
-- The script is attached to the authored `Player` node. Every visual (hero, sword, 12 pooled
-- slimes, camera, HUD labels, touch joystick/button) is authored in the scene; this script
-- owns the live gameplay state and drives the sprites through reflected ECS fields. No GPU
-- handles appear in Lua: sprite textures are authored with stable `render.Sprite.texture_asset`
-- IDs that the host resolves before rendering.
--
-- Controls:
--   Move   WASD / arrow keys, or the on-screen joystick on touch devices
--   Slash  F / E / Enter / click in the viewport (Space in the standalone host), or the
--          on-screen ATK button
--   Retry  Slash after winning or falling

local Rules = require("rules")

local M = {}

local SLIME_POOL = 12
local WHITE = { 1, 1, 1, 1 }
local HURT_TINT = { 1.0, 0.55, 0.55, 1 }
local ELITE_TINT = { 1.0, 0.82, 0.55, 1 }

local ATTACK_COS = Rules.cosine_half_arc()

local state = nil
local player_entity = 0
local sword_entity = 0
local camera_entity = 0
local slime_entities = {}
local hud = {}
local hud_text_cache = {}
local msg_visible_cache = nil
local touch = {
  joystick = 0,
  attack = 0,
  joy_x = 0,
  joy_y = 0,
  attack_pulse = false,
  last_use = false,
}

local function new_slime()
  return {
    active = false,
    dying = 0,
    age = 0,
    x = 0,
    y = 0,
    vx = 0,
    vy = 0,
    hp = 0,
    speed = 0,
    phase = 0,
    flash = 0,
    elite = false,
  }
end

local function bind_entities()
  player_entity = loomis.find("Player")
  sword_entity = loomis.find("Sword")
  camera_entity = loomis.find("Main Camera 2D")
  slime_entities = {}
  for i = 0, SLIME_POOL - 1 do
    slime_entities[i] = loomis.find("Slime " .. tostring(i))
  end
  hud.health = loomis.find("HUD Health")
  hud.score = loomis.find("HUD Score")
  hud.wave = loomis.find("HUD Wave")
  hud.message = loomis.find("HUD Message")
  hud.message_panel = loomis.find("HUD Message Panel")
  touch.joystick = loomis.find("Touch Joystick")
  touch.attack = loomis.find("Touch Attack")
  hud_text_cache = {}
  msg_visible_cache = nil
end

local function parse_axis_payload(payload)
  if type(payload) ~= "string" then return 0, 0 end
  local sx, sy = string.match(payload, "^([%-%d%.]+),([%-%d%.]+)$")
  local x = tonumber(sx)
  local y = tonumber(sy)
  if x == nil or y == nil then return 0, 0 end
  return math.max(-1, math.min(1, x)), math.max(-1, math.min(1, y))
end

local function bind_events()
  loomis.on("ui.joystick", function(payload)
    local x, y = parse_axis_payload(payload)
    touch.joy_x = x
    touch.joy_y = y
    if touch.joystick ~= nil and touch.joystick ~= 0 then
      loomis.set_field(touch.joystick, "ui.Joystick", "x", x)
      loomis.set_field(touch.joystick, "ui.Joystick", "y", y)
    end
    loomis.set_move_input(x, y)
  end)

  loomis.on("ui.press", function(entity)
    if entity == touch.attack then
      touch.attack_pulse = true
    end
  end)
end

local function reset_touch()
  touch.joy_x = 0
  touch.joy_y = 0
  touch.attack_pulse = false
  touch.last_use = false
  if touch.joystick ~= nil and touch.joystick ~= 0 then
    loomis.set_field(touch.joystick, "ui.Joystick", "x", 0)
    loomis.set_field(touch.joystick, "ui.Joystick", "y", 0)
  end
  loomis.set_move_input(0, 0)
end

local function spawn_wave(s, wave_index)
  local config = Rules.WAVES[wave_index + 1]
  for i = 1, SLIME_POOL do
    s.slimes[i] = new_slime()
  end
  local count = math.min(config.count, SLIME_POOL)
  for i = 1, count do
    local point = Rules.SPAWN_POINTS[((i - 1) % #Rules.SPAWN_POINTS) + 1]
    local slime = s.slimes[i]
    slime.active = true
    slime.x = point.x
    slime.y = point.y
    slime.hp = config.hp
    slime.speed = config.speed
    slime.phase = (i - 1) * 1.7
    slime.elite = config.hp > 1
  end
end

local function start_run(s)
  s.mode = "playing"
  s.score = 0
  s.wave = 0
  s.wave_timer = 0
  s.end_timer = 0
  s.message = ""
  s.msg_visible = false
  s.time = s.time or 0
  s.hero = {
    x = 14.0,
    y = 9.0,
    vx = 0,
    vy = 0,
    facing_x = 1,
    facing_y = 0,
    hp = Rules.MAX_HP,
    invuln = 0,
    attack_cd = 0,
    swing = 0,
    swing_hits = {},
  }
  s.slimes = s.slimes or {}
  s.cam_x = 14.0
  s.cam_y = 9.0
  spawn_wave(s, 0)
end

local function new_state()
  local s = {}
  start_run(s)
  return s
end

local function set_label(entity, key, text)
  if entity == nil or entity == 0 then return end
  if hud_text_cache[key] == text then return end
  hud_text_cache[key] = text
  loomis.set_text(entity, "ui.Text", "text", text)
end

local function refresh_hud(s)
  set_label(hud.health, "health", string.format("HP %d/%d", s.hero.hp, Rules.MAX_HP))
  set_label(hud.score, "score", string.format("SCORE %d", s.score))
  set_label(hud.wave, "wave", string.format("WAVE %d/%d", s.wave + 1, #Rules.WAVES))
  if hud.message_panel ~= nil and hud.message_panel ~= 0 and msg_visible_cache ~= s.msg_visible then
    msg_visible_cache = s.msg_visible
    loomis.set_field(hud.message_panel, "ui.Layout", "visible", s.msg_visible)
  end
  if s.msg_visible then
    set_label(hud.message, "message", s.message)
  end
end

local function read_attack_pressed()
  local use_now = loomis.input_axis(4) > 0.5
  local pressed = (use_now and not touch.last_use) or touch.attack_pulse
  touch.last_use = use_now
  touch.attack_pulse = false
  return pressed
end

local function clamp_to_arena(x, y)
  local b = Rules.BOUNDS
  return Rules.clamp(x, b.min_x, b.max_x), Rules.clamp(y, b.min_y, b.max_y)
end

local function damage_hero(s, source_dx, source_dy)
  local hero = s.hero
  if s.mode ~= "playing" or hero.invuln > 0 then return end
  hero.hp = hero.hp - 1
  hero.invuln = Rules.INVULNERABLE_TIME
  local length = math.sqrt(source_dx * source_dx + source_dy * source_dy)
  if length > 0.001 then
    hero.vx = source_dx / length * Rules.KNOCKBACK
    hero.vy = source_dy / length * Rules.KNOCKBACK
  end
  if hero.hp <= 0 then
    hero.hp = 0
    s.mode = "dead"
    s.end_timer = 0
    s.message = string.format("GAME OVER - SCORE %d - PRESS ATK TO RETRY", s.score)
    s.msg_visible = true
  end
end

local function hit_slimes(s)
  local hero = s.hero
  for i = 1, SLIME_POOL do
    local slime = s.slimes[i]
    if slime.active and slime.dying <= 0 and slime.hp > 0 and not hero.swing_hits[i] then
      local dx = slime.x - hero.x
      local dy = slime.y - hero.y
      local distance = math.sqrt(dx * dx + dy * dy)
      local in_arc = false
      if distance <= Rules.ATTACK_POINT_BLANK then
        in_arc = true
      elseif distance <= Rules.ATTACK_RANGE and distance > 0.001 then
        local dot = (dx * hero.facing_x + dy * hero.facing_y) / distance
        in_arc = dot >= ATTACK_COS
      end
      if in_arc then
        hero.swing_hits[i] = true
        slime.hp = slime.hp - 1
        slime.flash = 0.12
        local nx = if distance > 0.001 then dx / distance else 0
        local ny = if distance > 0.001 then dy / distance else 0
        if slime.hp <= 0 then
          slime.dying = 0.24
          slime.vx = nx * 5.0
          slime.vy = ny * 5.0
          s.score = s.score + Rules.SCORE_PER_SLIME
        else
          slime.x, slime.y = clamp_to_arena(slime.x + nx * 0.35, slime.y + ny * 0.35)
        end
      end
    end
  end
end

local function update_hero(s, dt, attack_pressed)
  local hero = s.hero
  hero.invuln = math.max(0, hero.invuln - dt)
  hero.attack_cd = math.max(0, hero.attack_cd - dt)
  if hero.swing > 0 then
    hero.swing = math.max(0, hero.swing - dt)
  end

  local move_x = loomis.input_axis(0)
  local move_y = loomis.input_axis(1)
  local length = math.sqrt(move_x * move_x + move_y * move_y)
  if length > 1 then
    move_x = move_x / length
    move_y = move_y / length
    length = 1
  end
  if length > 0.05 then
    hero.facing_x = move_x / length
    hero.facing_y = move_y / length
  end

  if attack_pressed and hero.attack_cd <= 0 then
    hero.attack_cd = Rules.ATTACK_COOLDOWN
    hero.swing = Rules.ATTACK_DURATION
    hero.swing_hits = {}
  end

  local speed = Rules.MOVE_SPEED
  if hero.swing > 0 then
    speed = speed * Rules.ATTACK_MOVE_FACTOR
  end
  local next_x = hero.x + move_x * speed * dt + hero.vx * dt
  local next_y = hero.y + move_y * speed * dt + hero.vy * dt
  hero.x, hero.y = clamp_to_arena(next_x, next_y)
  local decay = math.exp(-10 * dt)
  hero.vx = hero.vx * decay
  hero.vy = hero.vy * decay

  if hero.swing > 0 then
    local progress = 1 - hero.swing / Rules.ATTACK_DURATION
    if progress >= Rules.ATTACK_HIT_START and progress <= Rules.ATTACK_HIT_END then
      hit_slimes(s)
    end
  end
end

local function update_idle_hero(s, dt)
  local hero = s.hero
  hero.invuln = math.max(0, hero.invuln - dt)
  hero.attack_cd = math.max(0, hero.attack_cd - dt)
  if hero.swing > 0 then
    hero.swing = math.max(0, hero.swing - dt)
  end
  local decay = math.exp(-10 * dt)
  hero.vx = hero.vx * decay
  hero.vy = hero.vy * decay
  hero.x, hero.y = clamp_to_arena(hero.x + hero.vx * dt, hero.y + hero.vy * dt)
end

local function update_slimes(s, dt)
  local hero = s.hero
  for i = 1, SLIME_POOL do
    local slime = s.slimes[i]
    if slime.active then
      slime.age = slime.age + dt
      if slime.dying > 0 then
        slime.dying = slime.dying - dt
        slime.x, slime.y = clamp_to_arena(slime.x + slime.vx * dt, slime.y + slime.vy * dt)
        local decay = math.exp(-8 * dt)
        slime.vx = slime.vx * decay
        slime.vy = slime.vy * decay
        if slime.dying <= 0 then
          slime.dying = 0
          slime.active = false
        end
      else
        if slime.flash > 0 then
          slime.flash = math.max(0, slime.flash - dt)
        end
        if s.mode == "playing" and slime.age > 0.35 then
          local dx = hero.x - slime.x
          local dy = hero.y - slime.y
          local distance = math.sqrt(dx * dx + dy * dy)
          if distance > 0.001 then
            local step = math.min(slime.speed * dt, math.max(0, distance - 0.55))
            slime.x, slime.y = clamp_to_arena(slime.x + dx / distance * step, slime.y + dy / distance * step)
          end
          distance = math.sqrt((hero.x - slime.x) * (hero.x - slime.x) + (hero.y - slime.y) * (hero.y - slime.y))
          if distance < Rules.CONTACT_RANGE then
            damage_hero(s, hero.x - slime.x, hero.y - slime.y)
          end
        end
      end
    end
  end

  -- Keep slimes from stacking into one blob while they chase the hero.
  for i = 1, SLIME_POOL do
    local a = s.slimes[i]
    if a.active and a.dying <= 0 then
      for j = i + 1, SLIME_POOL do
        local b = s.slimes[j]
        if b.active and b.dying <= 0 then
          local dx = b.x - a.x
          local dy = b.y - a.y
          local distance = math.sqrt(dx * dx + dy * dy)
          if distance < Rules.SLIME_SEPARATION and distance > 0.0001 then
            local push = (Rules.SLIME_SEPARATION - distance) * 0.5
            local nx = dx / distance
            local ny = dy / distance
            a.x, a.y = clamp_to_arena(a.x - nx * push, a.y - ny * push)
            b.x, b.y = clamp_to_arena(b.x + nx * push, b.y + ny * push)
          end
        end
      end
    end
  end
end

local function update_wave(s, dt)
  if s.mode ~= "playing" then return end
  local any_active = false
  for i = 1, SLIME_POOL do
    if s.slimes[i].active then
      any_active = true
      break
    end
  end
  if any_active then
    s.wave_timer = 0
    return
  end
  s.wave_timer = s.wave_timer + dt
  if s.wave_timer < Rules.WAVE_DELAY then return end
  s.wave_timer = 0
  if s.wave + 1 < #Rules.WAVES then
    s.wave = s.wave + 1
    spawn_wave(s, s.wave)
  else
    s.mode = "won"
    s.end_timer = 0
    s.message = string.format("GLADE CLEARED! SCORE %d - PRESS ATK TO PLAY AGAIN", s.score)
    s.msg_visible = true
  end
end

local function apply_visuals(s, dt)
  local hero = s.hero

  -- Hero: bob, face left/right, and flicker during invulnerability.
  local bob = math.sin(s.time * 10) * 0.025
  local flip = 1
  if hero.facing_x < -0.01 then flip = -1 end
  loomis.set_position2d(player_entity, hero.x, hero.y)
  loomis.set_vector(player_entity, "render.Transform2D", "scale", { flip, 1.0 + bob })
  local hurt_flash = hero.invuln > 0 and (math.floor(s.time * 16) % 2 == 0)
  loomis.set_vector(player_entity, "render.Sprite", "color", if hurt_flash then HURT_TINT else WHITE)

  -- Sword: sweep an arc around the hero while a swing is active.
  if hero.swing > 0 then
    local progress = 1 - hero.swing / Rules.ATTACK_DURATION
    local facing_angle = Rules.atan2(hero.facing_y, hero.facing_x)
    local arc = (progress - 0.5) * 2.3
    local angle = facing_angle + arc
    local reach = 0.62 + 0.12 * math.sin(progress * math.pi)
    loomis.set_field(sword_entity, "render.Sprite", "layer_mask", 1)
    loomis.set_position2d(sword_entity, hero.x + math.cos(angle) * reach, hero.y + math.sin(angle) * reach)
    loomis.set_field(sword_entity, "render.Transform2D", "rotation_radians", angle - math.pi / 2)
    loomis.set_vector(sword_entity, "render.Transform2D", "scale", { 0.95, 0.95 })
    loomis.set_vector(sword_entity, "render.Sprite", "color", WHITE)
  else
    loomis.set_field(sword_entity, "render.Sprite", "layer_mask", 0)
  end

  -- Pooled slimes: squash/wobble idle animation, pop-in, hit flash, and death shrink.
  for i = 1, SLIME_POOL do
    local slime = s.slimes[i]
    local entity = slime_entities[i - 1]
    if entity ~= nil and entity ~= 0 then
      if slime.active then
        local wobble = math.sin(s.time * 7 + slime.phase)
        local base_scale = 0.86
        if slime.elite then base_scale = 1.0 end
        local scale_x = base_scale * (1 + 0.10 * wobble)
        local scale_y = base_scale * (1 - 0.10 * wobble)
        local alpha = 1
        if slime.age < 0.25 and slime.dying <= 0 then
          local grow = slime.age / 0.25
          scale_x = scale_x * grow
          scale_y = scale_y * grow
        end
        if slime.dying > 0 then
          local fade = slime.dying / 0.24
          alpha = fade
          scale_x = scale_x * (0.5 + 0.5 * fade)
          scale_y = scale_y * (0.5 + 0.5 * fade)
        end
        local color = WHITE
        if slime.flash > 0 or slime.dying > 0 then
          color = { 1, 1, 1, alpha }
        elseif slime.elite then
          color = ELITE_TINT
        end
        loomis.set_field(entity, "render.Sprite", "layer_mask", 1)
        loomis.set_position2d(entity, slime.x, slime.y)
        loomis.set_vector(entity, "render.Transform2D", "scale", { scale_x, scale_y })
        loomis.set_vector(entity, "render.Sprite", "color", color)
      else
        loomis.set_field(entity, "render.Sprite", "layer_mask", 0)
      end
    end
  end

  -- Camera2D smooth follow clamped inside the authored glade.
  local target_x = hero.x + hero.facing_x * 0.45
  local target_y = hero.y + hero.facing_y * 0.45
  local follow = math.min(1, dt * 6)
  s.cam_x = s.cam_x + (target_x - s.cam_x) * follow
  s.cam_y = s.cam_y + (target_y - s.cam_y) * follow
  s.cam_x = Rules.clamp(s.cam_x, Rules.CAMERA_HALF_WIDTH, Rules.MAP_WIDTH - Rules.CAMERA_HALF_WIDTH)
  s.cam_y = Rules.clamp(s.cam_y, Rules.CAMERA_HALF_HEIGHT, Rules.MAP_HEIGHT - Rules.CAMERA_HALF_HEIGHT)
  loomis.set_vector(camera_entity, "render.Camera2D", "center", { s.cam_x, s.cam_y })
end

function M.on_start(entity)
  player_entity = entity
  bind_entities()
  bind_events()
  reset_touch()
  state = new_state()
  refresh_hud(state)
  apply_visuals(state, 0)
end

function M.update(entity, dt)
  player_entity = entity
  if state == nil then
    state = new_state()
  end
  local step = math.min(dt, 0.05)
  local s = state
  s.time = s.time + step

  local attack_pressed = read_attack_pressed()
  if s.mode ~= "playing" then
    s.end_timer = s.end_timer + step
    if attack_pressed and s.end_timer >= Rules.RESTART_DELAY then
      start_run(s)
      s.hero.attack_cd = Rules.ATTACK_COOLDOWN
      attack_pressed = false
    end
  end

  if s.mode == "playing" then
    update_hero(s, step, attack_pressed)
  else
    update_idle_hero(s, step)
  end
  update_slimes(s, step)
  update_wave(s, step)
  refresh_hud(s)
  apply_visuals(s, step)
end

function M.on_save_state(entity)
  player_entity = entity
  return state
end

function M.on_load_state(saved, entity)
  player_entity = entity
  bind_entities()
  bind_events()
  reset_touch()
  if saved == nil or saved.hero == nil then
    state = new_state()
  else
    state = saved
    state.slimes = state.slimes or {}
    state.hero.swing_hits = state.hero.swing_hits or {}
  end
  refresh_hud(state)
  apply_visuals(state, 0)
end

function M.on_destroy(entity)
  player_entity = entity
end

return M
