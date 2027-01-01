-- Player controller: named actions + touch controls -> Character2D, flipbook animation,
-- and buster shots.
local Rules = require("rules")

local current_clip = nil
local facing = 1
local shoot_timer = 0.0
local shoot_anim = 0.0
local hurt_timer = 0.0
local last_health = Rules.PLAYER_MAX_HP
local shots = {}

-- Touch HUD state. The joystick feeds an analog horizontal axis; Jump and Fire are authored
-- ui.Button entities that emit ui.press/ui.release. Press edges are latched until update so
-- a press+release drained in the same frame still acts.
local touch_joystick = nil
local touch_jump = nil
local touch_fire = nil
local joy_x = 0.0
local touch_jump_pulse = false
local touch_fire_held = false
local touch_fire_pulse = false

local function parse_axis_payload(payload)
  if type(payload) ~= "string" then return 0.0, 0.0 end
  local sx, sy = string.match(payload, "^([%-%d%.]+),([%-%d%.]+)$")
  local x = tonumber(sx)
  local y = tonumber(sy)
  if x == nil or y == nil then return 0.0, 0.0 end
  return math.max(-1, math.min(1, x)), math.max(-1, math.min(1, y))
end

local function play_clip(entity, name, loop, force)
  if not force and current_clip == name then return end
  if loomis.play_animation(entity, name, loop) then
    current_clip = name
  end
end

local function bind_touch_controls()
  touch_joystick = loomis.find("Touch Joystick")
  touch_jump = loomis.find("Touch Jump")
  touch_fire = loomis.find("Touch Fire")

  loomis.on("ui.joystick", function(payload)
    local x, y = parse_axis_payload(payload)
    joy_x = x
    if touch_joystick and loomis.is_alive(touch_joystick) then
      loomis.set_field(touch_joystick, "ui.Joystick", "x", x)
      loomis.set_field(touch_joystick, "ui.Joystick", "y", y)
    end
  end)

  loomis.on("ui.press", function(entity)
    if entity == touch_jump then
      touch_jump_pulse = true
    elseif entity == touch_fire then
      touch_fire_held = true
      touch_fire_pulse = true
    end
  end)

  loomis.on("ui.release", function(entity)
    if entity == touch_fire then
      touch_fire_held = false
    end
  end)
end

function M_on_start(entity)
  facing = 1
  shoot_timer = 0.0
  shoot_anim = 0.0
  hurt_timer = 0.0
  last_health = tonumber(loomis.get_field(entity, "gameplay.Health", "current") or Rules.PLAYER_MAX_HP)
  shots = {}
  current_clip = nil
  joy_x = 0.0
  touch_jump_pulse = false
  touch_fire_held = false
  touch_fire_pulse = false
  bind_touch_controls()
  play_clip(entity, "player_idle", true, true)
end

function M_update(entity, dt)
  if dt <= 0 then return end

  local enabled = loomis.get_field(entity, "gameplay.Character2D", "enabled")
  if enabled == false then
    loomis.set_field(entity, "gameplay.Character2D", "input_x", 0)
    loomis.set_field(entity, "gameplay.Character2D", "jump_requested", false)
    touch_jump_pulse = false
    touch_fire_pulse = false
    touch_fire_held = false
    return
  end

  local health = tonumber(loomis.get_field(entity, "gameplay.Health", "current") or 0)
  if health < last_health then
    hurt_timer = 0.28
    current_clip = nil
  elseif health > last_health then
    hurt_timer = 0
    current_clip = nil
  end
  last_health = health

  if hurt_timer > 0 then hurt_timer = math.max(0, hurt_timer - dt) end
  if shoot_anim > 0 then shoot_anim = math.max(0, shoot_anim - dt) end
  if shoot_timer > 0 then shoot_timer = math.max(0, shoot_timer - dt) end

  local key_x = loomis.action_axis("move_left", "move_right") or 0
  local mx = math.max(-1, math.min(1, key_x + joy_x))
  loomis.set_field(entity, "gameplay.Character2D", "input_x", mx)
  if math.abs(mx) > 0.1 then
    facing = mx > 0 and 1 or -1
  end
  loomis.set_vector(entity, "render.Transform2D", "scale", { facing, 1 })

  local jump_pressed = loomis.action_pressed("jump") or touch_jump_pulse
  touch_jump_pulse = false
  if jump_pressed then
    local grounded = loomis.get_field(entity, "gameplay.Character2D", "grounded") == true
    if grounded then
      loomis.set_field(entity, "gameplay.Character2D", "jump_requested", true)
      loomis.audio_play("sfx_jump", "sfx", 0.5, false, 0)
    end
  end

  -- Keyboard/touch fire repeats while held (buster cooldown paces shots) and honors same-frame
  -- touch taps through the latched pulse.
  local fire_down = loomis.action_held("shoot") or touch_fire_held or touch_fire_pulse
  touch_fire_pulse = false
  if fire_down and shoot_timer <= 0 then
    local live = {}
    for _, handle in ipairs(shots) do
      if loomis.is_alive(handle) then live[#live + 1] = handle end
    end
    shots = live
    if #shots < Rules.MAX_SHOTS then
      local x, y = loomis.get_position2d(entity)
      if x ~= nil and y ~= nil then
        local shot = loomis.spawn_prefab("player_shot", x + facing * 0.65, y + 0.08, 0)
        if shot and shot > 0 then
          loomis.set_vector(shot, "render.Transform2D", "scale", { facing, 1 })
          shots[#shots + 1] = shot
          shoot_timer = Rules.SHOT_COOLDOWN
          shoot_anim = 0.18
          current_clip = nil
          loomis.log("player shoot")
          loomis.audio_play("sfx_shoot", "sfx", 0.45, false, 0)
        end
      end
    end
  end

  local grounded = loomis.get_field(entity, "gameplay.Character2D", "grounded") == true
  local velocity = loomis.get_vector(entity, "gameplay.Character2D", "velocity") or { 0, 0 }
  local vy = velocity[2] or 0
  local clip, loop = "player_idle", true
  if hurt_timer > 0 then
    clip, loop = "player_hurt", false
  elseif shoot_anim > 0 then
    if not grounded then
      clip, loop = "player_shoot_jump", true
    elseif math.abs(mx) > 0.1 then
      clip, loop = "player_shoot_run", true
    else
      clip, loop = "player_shoot", false
    end
  elseif not grounded then
    if vy > 0 then
      clip, loop = "player_jump", true
    else
      clip, loop = "player_fall", true
    end
  elseif math.abs(mx) > 0.1 then
    clip, loop = "player_run", true
  end
  play_clip(entity, clip, loop, false)
end

return { on_start = M_on_start, update = M_update }
