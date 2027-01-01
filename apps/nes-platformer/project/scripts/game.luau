-- Stage controller: HUD, health pickups, checkpoints, respawn, and stage clear.
local Rules = require("rules")

local player = nil
local hud_hp = nil
local hud_score = nil
local message_panel = nil
local message_text = nil
local state = nil

local function play_music(asset, volume, loop, fade)
  loomis.audio_play(asset, "music", volume or 0.32, loop == true, fade or 0)
end

local function play_sfx(asset, volume)
  loomis.audio_play(asset, "sfx", volume or 0.5, false, 0)
end

local function set_visible(entity, visible)
  if entity then loomis.set_field(entity, "ui.Layout", "visible", visible) end
end

local function player_health()
  return tonumber(loomis.get_field(player, "gameplay.Health", "current") or 0)
end

local function player_max_health()
  return tonumber(loomis.get_field(player, "gameplay.Health", "max") or Rules.PLAYER_MAX_HP)
end

local function refresh_hud(hp_override, max_override)
  if hud_hp then
    local hp = hp_override or player_health()
    local max_hp = max_override or player_max_health()
    loomis.set_text(hud_hp, "ui.Text", "text", string.format("HP %d/%d", math.floor(hp + 0.5), math.floor(max_hp + 0.5)))
  end
  if hud_score then
    loomis.set_text(hud_score, "ui.Text", "text", string.format("SCORE %d", state.score))
  end
end

local function show_message(text, duration)
  if not message_panel or not message_text then return end
  loomis.set_text(message_text, "ui.Text", "text", text)
  set_visible(message_panel, true)
  state.message_timer = duration or 0
end

local function hide_message()
  set_visible(message_panel, false)
end

local function start_respawn(reason)
  if state.done or state.respawn_timer > 0 then return end
  state.dead = true
  state.respawn_timer = Rules.RESPAWN_DELAY
  loomis.set_field(player, "gameplay.Character2D", "enabled", false)
  loomis.set_field(player, "gameplay.Character2D", "input_x", 0)
  loomis.log(reason or "player down")
end

local function respawn_player()
  state.dead = false
  state.respawn_timer = 0
  local max_hp = math.max(player_max_health(), Rules.PLAYER_MAX_HP)
  loomis.set_position2d(player, state.checkpoint_x, state.checkpoint_y)
  loomis.set_field(player, "gameplay.Character2D", "input_x", 0)
  loomis.set_field(player, "gameplay.Character2D", "jump_requested", false)
  loomis.set_field(player, "gameplay.Character2D", "enabled", true)
  loomis.set_vector(player, "gameplay.Character2D", "velocity", { 0, 0 })
  loomis.set_field(player, "gameplay.Health", "max", max_hp)
  loomis.set_field(player, "gameplay.Health", "current", max_hp)
  loomis.set_field(player, "gameplay.Health", "invulnerable", 0)
  loomis.set_field(player, "gameplay.Health", "dead", false)
  loomis.log(string.format("player respawn at %.2f,%.2f", state.checkpoint_x, state.checkpoint_y))
  refresh_hud(max_hp, max_hp)
end

local function on_pickup(kind)
  if type(kind) ~= "string" then kind = tostring(kind) end
  if kind == "health" then
    local hp = player_health()
    local max_hp = player_max_health()
    hp = math.min(max_hp, hp + 1)
    loomis.set_field(player, "gameplay.Health", "current", hp)
    refresh_hud(hp, max_hp)
    play_sfx("sfx_pickup", 0.55)
    loomis.log(string.format("pickup health hp=%d/%d", math.floor(hp + 0.5), math.floor(max_hp + 0.5)))
  else
    loomis.log("pickup " .. kind)
  end
end

local function on_hit(target)
  if target == player then
    refresh_hud()
    play_sfx("sfx_player_hurt", 0.65)
    loomis.log(string.format("player hit hp=%d/%d", math.floor(player_health() + 0.5), math.floor(player_max_health() + 0.5)))
  else
    play_sfx("sfx_enemy_hit", 0.5)
    loomis.log("enemy hit")
  end
end

local function on_dead(target)
  if target == player then
    refresh_hud()
    start_respawn("player down")
    return
  end
  state.score = state.score + 100
  play_sfx("sfx_enemy_down", 0.6)
  loomis.log(string.format("enemy defeated score=%d", state.score))
  loomis.despawn(target)
  refresh_hud()
end


local function on_test_set(payload)
  if not state then return end
  if type(payload) ~= "string" then return end
  local px, py = loomis.get_position2d(player)
  px = px or 0
  py = py or 0
  local moved = false
  local set_health = nil
  for pair in string.gmatch(payload, "([^;]+)") do
    local key, value = string.match(pair, "^([^=]+)=(.+)$")
    if key == "x" then
      px = tonumber(value) or px
      moved = true
    elseif key == "y" then
      py = tonumber(value) or py
      moved = true
    elseif key == "health" then
      local hp = math.max(0, math.min(player_max_health(), tonumber(value) or 0))
      set_health = hp
      loomis.set_field(player, "gameplay.Health", "current", hp)
      loomis.set_field(player, "gameplay.Health", "dead", false)
      loomis.set_field(player, "gameplay.Health", "invulnerable", 0)
      loomis.set_field(player, "gameplay.Character2D", "enabled", true)
      state.dead = false
      state.respawn_timer = 0
    elseif key == "checkpoint" then
      if value == "reset" then
        state.checkpoint_x, state.checkpoint_y = 3.0, 2.56
      end
    end
  end
  if moved then
    loomis.set_position2d(player, px, py)
    loomis.set_vector(player, "gameplay.Character2D", "velocity", { 0, 0 })
  end
  refresh_hud(set_health)
  loomis.log("test set " .. tostring(payload))
end

local function on_test_probe(_payload)
  if not state then return end
  local x, y = loomis.get_position2d(player)
  local cam = loomis.find("Main Camera 2D")
  local center = cam and loomis.get_vector(cam, "render.Camera2D", "center") or { -1, -1 }
  loomis.log(string.format("probe player=%.2f,%.2f cam=%.2f,%.2f hp=%d/%d score=%d done=%s",
    x or -1, y or -1, center[1] or -1, center[2] or -1,
    math.floor(player_health() + 0.5), math.floor(player_max_health() + 0.5),
    state.score, tostring(state.done)))
end

local function on_trigger(id)
  if type(id) ~= "string" then id = tostring(id) end
  if id == "checkpoint" then
    state.checkpoint_x = 42.5
    state.checkpoint_y = 2.56
    play_sfx("sfx_checkpoint", 0.55)
    loomis.log("checkpoint saved")
    show_message("CHECKPOINT", 0.8)
  elseif id == "goal" and not state.done then
    state.done = true
    state.respawn_timer = 0
    loomis.set_field(player, "gameplay.Character2D", "enabled", false)
    loomis.set_field(player, "gameplay.Character2D", "input_x", 0)
    play_music("music_stage_clear", 0.55, false, 0.15)
    loomis.log(string.format("stage clear score=%d", state.score))
    show_message(string.format("STAGE CLEAR\nSCORE %d", state.score), 0)
  end
end

function M_on_start(entity)
  _ = entity
  player = loomis.find("Player")
  hud_hp = loomis.find("HUD HP")
  hud_score = loomis.find("HUD Score")
  message_panel = loomis.find("HUD Message Panel")
  message_text = loomis.find("HUD Message")
  state = {
    score = 0,
    checkpoint_x = 3.0,
    checkpoint_y = 2.56,
    respawn_timer = 0,
    message_timer = 0,
    dead = false,
    done = false,
  }
  loomis.on("pickup.collected", on_pickup)
  loomis.on("gameplay.hit", on_hit)
  loomis.on("gameplay.dead", on_dead)
  loomis.on("trigger.entered", on_trigger)
  loomis.on("test.set", on_test_set)
  loomis.on("test.probe", on_test_probe)
  refresh_hud()
  play_music("music_stage1", 0.32, true, 0.25)
  show_message("STAGE 1", 1.2)
  loomis.log("level1 start")
end

function M_update(_entity, dt)
  if not state then return end
  if dt <= 0 then return end
  if state.message_timer > 0 then
    state.message_timer = math.max(0, state.message_timer - dt)
    if state.message_timer <= 0 and not state.done then
      hide_message()
    end
  end
  if state.respawn_timer > 0 then
    state.respawn_timer = state.respawn_timer - dt
    if state.respawn_timer <= 0 then
      respawn_player()
    end
    return
  end
  if state.done then return end
  if player then
    local enabled = loomis.get_field(player, "gameplay.Character2D", "enabled")
    if enabled ~= false then
      local _, y = loomis.get_position2d(player)
      if y ~= nil and y < -0.5 then
        start_respawn("player fell")
      end
    end
  end
end

return { on_start = M_on_start, update = M_update }
