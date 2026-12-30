-- Wickhaven's Last Light -- main game controller.
-- Persistent root-shell script: title/new/continue, exploration, combat, dialogue,
-- room transfers, save points, and the two-phase Snuffer boss.

local Rules = require("rules")
local Rooms = require("content/rooms")
local Dialogue = require("content/dialogue")
local Collision = require("lib/collision")
local Save = require("lib/save")
local Validate = require("content/validate")
local SpriteAnim = require("lib/sprite_anim")
local Animations = require("content/animations")

local M = {}

local state = nil
local refs = {}
local pool = {}
local prev_interact = false
local saved_ui_cache = {}

local function log(message)
  loomis.log(message)
end

local function find(name)
  return loomis.find(name)
end

local function play_music(track, volume, fade)
  local ok = loomis.audio_play(track, "music", volume or 0.35, true, fade or 0.35)
  if not ok then log("audio missing " .. tostring(track)) end
end

local function play_sfx(name, volume)
  loomis.audio_play(name, "sfx", volume or 0.5, false, 0)
end

local function set_text(entity, text)
  if entity then loomis.set_text(entity, "ui.Text", "text", text) end
end

local function set_visible(entity, visible)
  if entity then loomis.set_field(entity, "ui.Layout", "visible", visible) end
end

local function set_color(entity, r, g, b, a)
  loomis.set_vector(entity, "render.Sprite", "color", { r, g, b, a })
end

local function bind_refs()
  refs.player = find("Player")
  refs.stats = find("HUD Stats")
  refs.message_panel = find("HUD Message Panel")
  refs.message = find("HUD Message")
  refs.title_panel = find("Title Panel")
  refs.title_save = find("Title Save")
  refs.pause_panel = find("Pause Panel")
  refs.pause_text = find("Pause Text")
  refs.ending_panel = find("Ending Panel")
  refs.ending_text = find("Ending Text")
  refs.fade_panel = find("Fade Panel")
  refs.touch_joystick = find("Touch Joystick")
  refs.touch_attack = find("Touch Attack")
  refs.touch_use = find("Touch Use")
  refs.touch_item = find("Touch Item")
  refs.touch_pause = find("Touch Pause")
  pool = {}
  for index = 0, 47 do
    pool[#pool + 1] = find("Pool " .. tostring(index))
  end
  saved_ui_cache = {}
end

local function fresh_state()
  return {
    mode = "title",
    health = 3,
    max_health = 3,
    flares = 0,
    keys = 0,
    has_shield = false,
    has_flares = false,
    flags = {},
    progress = {},
    room = nil,
    entry = "start",
    x = 3.0,
    y = 4.0,
    fx = 0.0,
    fy = -1.0,
    attack_timer = 0.0,
    attack_hit = false,
    attack_cd = 0.0,
    invuln = 0.0,
    shield_flash = 0.0,
    knock_x = 0.0,
    knock_y = 0.0,
    play_time = 0.0,
    dialog = nil,
    transition = 0.0,
    pending_room = nil,
    pending_entry = "",
    restoring = false,
    restore_x = nil,
    restore_y = nil,
    enemies = {},
    projectiles = {},
    active_flares = {},
    hazards = {},
    boss = nil,
    pool_used = 0,
    walk_toggle = 0.0,
    hero_anim = SpriteAnim.new(Animations.hero_clips, "idle_down"),
    attack_anim_played = false,
    ending_index = 1,
    message_once = {},
    gameover_timer = 0.0,
    title_has_save = false,
    boss_banner_cd = 0.0,
    touch_attack = false,
    touch_interact = false,
    touch_item = false,
    touch_pause = false,
  }
end

local function room_def()
  if state.room then return Rooms[state.room] end
  return nil
end

local function has_flag(id)
  return state.flags[id] == true
end

local function set_flag(id)
  state.flags[id] = true
end

local function room_progress(room_id)
  local map = state.progress[room_id]
  if not map then
    map = {}
    state.progress[room_id] = map
  end
  return map
end

local function has_room_progress(room_id, id)
  local map = state.progress[room_id]
  return map ~= nil and map[id] == true
end

local function mark_room_progress(room_id, id)
  room_progress(room_id)[id] = true
end

local function refresh_stats()
  local text = string.format("HP %d/%d  KEYS %d  FLARES %d/%d", state.health, state.max_health, state.keys, state.flares, Rules.MAX_FLARES)
  set_text(refs.stats, text)
  if refs.stats then
    if state.health <= 1 then
      -- Readable low-health warning: the HUD text turns red when one hit remains.
      loomis.set_vector(refs.stats, "ui.Text", "color", { 1.0, 0.32, 0.28, 1.0 })
    else
      loomis.set_vector(refs.stats, "ui.Text", "color", { 0.96, 0.90, 0.76, 1.0 })
    end
  end
end

local function update_title_save_text()
  local text = loomis.storage_read(Rules.SAVE_KEY)
  state.title_has_save = type(text) == "string" and #text > 0
  if refs.title_save then
    if state.title_has_save then
      set_text(refs.title_save, "Continue: saved game found")
    else
      set_text(refs.title_save, "No save found")
    end
  end
end

local function apply_ui()
  local mode = state.mode
  set_visible(refs.title_panel, mode == "title")
  set_visible(refs.pause_panel, mode == "pause")
  set_visible(refs.ending_panel, mode == "ending")
  local message_visible = (state.dialog ~= nil) or mode == "gameover"
  set_visible(refs.message_panel, message_visible)
  set_visible(refs.fade_panel, state.transition > 0.0)
  if not message_visible then set_text(refs.message, "") end
  if mode == "pause" then
    local can_save = not state.room or (state.room ~= "room.lantern_boss" and state.room ~= "room.lantern_ending")
    set_text(refs.pause_text, can_save and "PAUSED\n[E] Resume   [Q] Save" or "PAUSED\n[E] Resume   (cannot save here)")
  end
end

local function show_message(pages, on_done, speaker)
  if type(pages) == "string" then pages = { pages } end
  if #pages == 0 then
    if on_done then on_done() end
    return
  end
  state.dialog = { pages = pages, index = 1, on_done = on_done, speaker = speaker }
  if state.mode == "play" or state.mode == "banner" then
    state.mode = "dialogue"
  end
  local text = pages[1]
  if speaker and speaker ~= "" then text = speaker .. ": " .. text end
  set_text(refs.message, text)
  apply_ui()
end

local function advance_dialog()
  local dialog = state.dialog
  if not dialog then return end
  if dialog.index < #dialog.pages then
    dialog.index = dialog.index + 1
    local text = dialog.pages[dialog.index]
    if dialog.speaker and dialog.speaker ~= "" then text = dialog.speaker .. ": " .. text end
    set_text(refs.message, text)
    return
  end
  local on_done = dialog.on_done
  local resume_mode = state.mode
  state.dialog = nil
  if state.mode == "dialogue" then state.mode = "play" end
  if resume_mode == "dialogue" or resume_mode == "banner" then
    if state.mode ~= "gameover" and state.mode ~= "ending" then state.mode = "play" end
  end
  set_text(refs.message, "")
  apply_ui()
  if on_done then on_done() end
end

local function show_banner(text_or_pages, on_done)
  local pages = type(text_or_pages) == "table" and text_or_pages or { text_or_pages }
  show_message(pages, on_done)
end

local function save_game()
  if state.room == nil then return false end
  if state.room == "room.lantern_boss" and not has_flag("flag.flame_saved_after_boss") then
    -- Auto-save on relic pickup happens through save_game_allow_boss below.
  end
  local text = Save.encode(state)
  local ok = loomis.storage_write(Rules.SAVE_KEY, text)
  if ok then
    log("progress saved " .. tostring(state.room) .. " " .. tostring(state.entry))
    update_title_save_text()
  else
    log("save failed")
  end
  return ok
end

local function save_game_now()
  return save_game()
end

local function start_new_game()
  local keep = { mode = state.mode }
  state = fresh_state()
  state.mode = "play"
  bind_refs()
  apply_ui()
  refresh_stats()
  set_visible(refs.title_panel, false)
  log("new game")
  play_sfx("sfx_menu", 0.5)
  state.pending_room = "room.village"
  state.pending_entry = "start"
  state.transition = 0.25
  local ok = loomis.enter_room(Rooms["room.village"].scene, "start")
  log("enter village " .. tostring(ok))
end

local function load_room_contents(room_id)
  local def = Rooms[room_id]
  state.enemies = {}
  state.projectiles = {}
  state.active_flares = {}
  state.hazards = {}
  state.boss = nil
  for index = 1, 48 do
    if pool[index] then loomis.set_field(pool[index], "render.Sprite", "layer_mask", 0) end
  end
  state.pool_used = 0
  for index, enemy in ipairs(def.enemies or {}) do
    local hp = enemy.kind == "crawler" and Rules.CRAWLER_HP or Rules.WISP_HP
    state.enemies[#state.enemies + 1] = {
      kind = enemy.kind,
      x = enemy.x,
      y = enemy.y,
      hp = hp,
      max_hp = hp,
      alive = true,
      cooldown = 0.4 + (index % 3) * 0.2,
      telegraph = 0.0,
      flash = 0.0,
    }
  end
  for index, hazard in ipairs(def.hazards or {}) do
    state.hazards[#state.hazards + 1] = {
      id = hazard.id,
      x = hazard.x,
      y = hazard.y,
      timer = (index * 0.7) % Rules.HAZARD_PERIOD,
    }
  end
  if def.boss and not has_flag("flag.boss_snuffer_defeated") then
    state.boss = {
      id = def.boss.id,
      x = def.boss.x,
      y = def.boss.y,
      home_x = def.boss.x,
      home_y = def.boss.y,
      hp = Rules.BOSS_HP,
      phase = 1,
      state = "air",
      timer = 1.6,
      stun = 0.0,
      expose = 0.0,
      vx = 0.0,
      vy = 0.0,
      contact_cd = 0.0,
      ring_timer = 1.4,
      add_timer = 3.0,
      flash = 0.0,
      banner_cd = 0.0,
    }
  end
  log("room loaded " .. room_id .. " " .. tostring(state.entry))
  if state.room then
    local def = room_def()
    local track = "music_overworld"
    if def and def.music == "dungeon" then track = "music_dungeon" elseif def and def.music == "boss" then track = "music_boss" end
    play_music(track, 0.35, 0.35)
  end
end

local function spawn_for(entry)
  if entry == "start" then
    local def = room_def()
    if def and def.spawn then return def.spawn.x, def.spawn.y end
    return 3.0, 4.0
  end
  local spawn = Rules.DOOR_SPAWN[entry]
  if spawn then return spawn.x, spawn.y end
  return 10.0, 6.0
end

local function start_ending()
  state.mode = "ending"
  state.ending_index = 1
  apply_ui()
  set_text(refs.ending_text, Dialogue.ending.pages[1])
end

local function room_entered(entry)
  local room_id = state.pending_room
  state.pending_room = nil
  if not room_id then return end
  state.room = room_id
  state.entry = entry
  local def = Rooms[room_id]
  if state.restoring and state.restore_x and state.restore_y then
    state.x = state.restore_x
    state.y = state.restore_y
    state.restoring = false
    state.restore_x = nil
    state.restore_y = nil
  else
    state.x, state.y = spawn_for(entry)
  end
  state.knock_x = 0
  state.knock_y = 0
  load_room_contents(room_id)
  log("entered room " .. room_id .. " " .. tostring(entry) .. " at " .. string.format("%.1f,%.1f", state.x, state.y))
  refresh_stats()
  if def.auto_save_flag and not has_flag(def.auto_save_flag) then
    set_flag(def.auto_save_flag)
    save_game_now()
  end
  if def.ending then
    start_ending()
  end
end

local function continue_game()
  local text = loomis.storage_read(Rules.SAVE_KEY)
  local data = Save.decode(text)
  if not data then
    log("continue failed: invalid or missing save")
    return false
  end
  if not Rooms[data.room] then
    log("continue failed: unknown room " .. tostring(data.room))
    return false
  end
  local previous_mode = state.mode
  local fresh = fresh_state()
  fresh.mode = "play"
  fresh.health = data.health
  fresh.max_health = data.max_health
  fresh.flares = data.flares
  fresh.keys = data.keys
  fresh.has_shield = data.has_shield
  fresh.has_flares = data.has_flares
  fresh.flags = data.flags
  fresh.progress = data.progress
  fresh.play_time = data.play_time
  fresh.restoring = true
  fresh.restore_x = data.x
  fresh.restore_y = data.y
  fresh.pending_room = data.room
  fresh.pending_entry = data.entry
  fresh.transition = 0.2
  state = fresh
  bind_refs()
  apply_ui()
  refresh_stats()
  set_visible(refs.title_panel, false)
  log("continue loaded " .. tostring(data.room))
  local ok = loomis.enter_room(Rooms[data.room].scene, data.entry)
  log("continue enter " .. tostring(ok))
  return ok
end

local function return_to_title()
  state.mode = "title"
  state.dialog = nil
  state.pending_room = nil
  state.transition = 0
  state.enemies = {}
  state.projectiles = {}
  state.active_flares = {}
  state.boss = nil
  apply_ui()
  update_title_save_text()
  log("title")
end

local function extra_blocked_fn()
  local room_id = state.room
  if room_id == "room.lantern_item_room" and not has_flag("flag.crack.item_boss_open") then
    return function(tx, ty) return ty == 11 and (tx == 9 or tx == 10) end
  end
  if room_id == "room.lantern_boss" and not has_flag("flag.everflame_recovered") then
    return function(tx, ty) return ty == 11 and (tx == 9 or tx == 10) end
  end
  return nil
end

local function collides_at(x, y)
  local def = room_def()
  if not def then return true end
  return Collision.collides(def.grid, x, y, Rules.PLAYER_HALF_W, Rules.PLAYER_HALF_H, extra_blocked_fn())
end

local function move_actor(x, y, dx, dy, hw, hh, extra)
  local def = room_def()
  if not def then return x, y end
  return Collision.move(def.grid, x, y, dx, dy, hw, hh, extra)
end

local function damage_player(amount, source_x, source_y)
  if state.invuln > 0 or state.mode ~= "play" then return end
  if state.has_shield and state.attack_timer <= 0 then
    local dx = source_x - state.x
    local dy = source_y - state.y
    local length = math.sqrt(dx * dx + dy * dy)
    if length > 0.001 then
      local dot = (dx / length) * state.fx + (dy / length) * state.fy
      if dot > 0.15 then
        state.shield_flash = 0.2
        log("shield blocked")
        play_sfx("sfx_shield_block", 0.6)
        return
      end
    end
  end
  state.health = state.health - amount
  play_sfx("sfx_hurt", 0.7)
  state.invuln = Rules.INVULN_TIME
  local dx = state.x - source_x
  local dy = state.y - source_y
  local length = math.sqrt(dx * dx + dy * dy)
  if length > 0.001 then
    state.knock_x = (dx / length) * Rules.KNOCKBACK_SPEED
    state.knock_y = (dy / length) * Rules.KNOCKBACK_SPEED
  end
  log("player hurt HP " .. tostring(state.health))
  refresh_stats()
  if state.health <= 0 then
    state.health = 0
    state.mode = "gameover"
    state.gameover_timer = 0.25
    state.dialog = nil
    refresh_stats()
    set_text(refs.message, Dialogue.banners.game_over .. "\n\n[E] Try Again    [Q] Title")
    apply_ui()
  end
end

local function collect_pickup(pickup)
  local room_id = state.room
  if pickup.kind == "heart" then
    if state.health >= state.max_health then return false end
    state.health = state.health + 1
    mark_room_progress(room_id, pickup.id)
    refresh_stats()
    log("pickup " .. pickup.id)
    return true
  elseif pickup.kind == "tideheart" then
    mark_room_progress(room_id, pickup.id)
    state.max_health = state.max_health + 1
    state.health = state.max_health
    refresh_stats()
    log("pickup " .. pickup.id)
    show_banner(Dialogue.banners.tideheart)
    return true
  elseif pickup.kind == "everflame" then
    mark_room_progress(room_id, pickup.id)
    set_flag("flag.everflame_recovered")
    log("pickup " .. pickup.id)
    play_sfx("sfx_pickup", 0.6)
    refresh_stats()
    show_banner(Dialogue.banners.everflame, function()
      if state.room == "room.lantern_boss" then
        -- Auto-save at the safe post-boss moment.
        local saved = save_game_now()
        log("ending ready save " .. tostring(saved))
      end
    end)
    return true
  end
  return false
end

local function add_projectile(x, y, vx, vy, kind)
  state.projectiles[#state.projectiles + 1] = { x = x, y = y, vx = vx, vy = vy, kind = kind or "ember" }
end

local function flare_explode(flare)
  local x, y = flare.x, flare.y
  log("flare explode")
  play_sfx("sfx_bomb_explode", 0.7)
  if state.room == "room.lantern_item_room" and not has_flag("flag.crack.item_boss_open") then
    local dx = x - 10.0
    local dy = y - 10.5
    if dx * dx + dy * dy <= 3.2 * 3.2 then
      set_flag("flag.crack.item_boss_open")
      log("cracked wall opened")
      show_banner(Dialogue.banners.crack_open)
    end
  end
  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then
      local dx = enemy.x - x
      local dy = enemy.y - y
      if dx * dx + dy * dy <= Rules.FLARE_RADIUS * Rules.FLARE_RADIUS then
        enemy.hp = enemy.hp - 2
        enemy.flash = 0.2
        if enemy.hp <= 0 then
          enemy.alive = false
          log("enemy defeated " .. enemy.kind)
        end
      end
    end
  end
  if state.boss then
    local dx = state.boss.x - x
    local dy = state.boss.y - y
    local radius = (state.boss.phase == 2 and 3.4 or 2.8)
    if dx * dx + dy * dy <= radius * radius then
      state.boss.stun = Rules.BOSS_STUN_TIME
      state.boss.expose = Rules.BOSS_STUN_TIME
      state.boss.state = "landed"
      state.boss.flash = 0.25
      log("boss flare hit hp " .. tostring(state.boss.hp))
    end
  end
  local dx = state.x - x
  local dy = state.y - y
  if dx * dx + dy * dy <= 0.85 * 0.85 then
    damage_player(1, x, y)
  end
end

local function damage_boss(amount, source)
  local boss = state.boss
  if not boss then return end
  if boss.phase == 1 then
    if boss.stun > 0 then
      boss.hp = boss.hp - amount
      boss.flash = 0.2
      log("boss hit hp " .. tostring(boss.hp))
    else
      log(Dialogue.banners.boss_coat)
    end
  else
    if boss.expose > 0 then
      boss.hp = boss.hp - amount
      boss.flash = 0.2
      log("boss hit hp " .. tostring(boss.hp))
    else
      log(Dialogue.banners.boss_cocoon)
    end
  end
  if boss.hp <= 0 then
    state.boss = nil
    set_flag("flag.boss_snuffer_defeated")
    state.projectiles = {}
    log("boss defeated")
    play_sfx("sfx_boss_defeat", 0.8)
    show_banner("The Snuffer dissolves into drifting ash. The Everflame is free.", function()
      save_game_now()
    end)
    return
  end
  if boss.phase == 1 and boss.hp <= Rules.BOSS_PHASE_TWO_HP then
    boss.phase = 2
    boss.state = "cocoon"
    boss.expose = 0.0
    boss.stun = 0.0
    boss.ring_timer = 1.5
    boss.add_timer = 2.5
    log("boss phase 2")
  end
end

local function perform_attack_hit()
  state.attack_hit = true
  local hit_any = false
  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then
      local dx = enemy.x - state.x
      local dy = enemy.y - state.y
      local distance = math.sqrt(dx * dx + dy * dy)
      if distance <= Rules.ATTACK_RANGE and distance > 0.001 then
        local dot = (dx / distance) * state.fx + (dy / distance) * state.fy
        if dot >= math.cos(Rules.ATTACK_HALF_ARC) then
          enemy.hp = enemy.hp - 1
          enemy.flash = 0.15
          hit_any = true
          if enemy.hp <= 0 then
            enemy.alive = false
            log("enemy defeated " .. enemy.kind)
          end
        end
      end
    end
  end
  if state.boss then
    local dx = state.boss.x - state.x
    local dy = state.boss.y - state.y
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= Rules.ATTACK_RANGE + 0.8 and distance > 0.001 then
      local dot = (dx / distance) * state.fx + (dy / distance) * state.fy
      if dot >= math.cos(Rules.ATTACK_HALF_ARC) then
        damage_boss(2)
        hit_any = true
      end
    end
  end
  if hit_any then
    log("attack hit")
    play_sfx("sfx_hit", 0.6)
  end
end

local function start_attack()
  state.attack_timer = Rules.ATTACK_DURATION
  state.attack_cd = Rules.ATTACK_COOLDOWN
  state.attack_hit = false
  play_sfx("sfx_sword", 0.5)
end

local function use_flare()
  if not state.has_flares then
    show_banner(Dialogue.banners.no_flares)
    return
  end
  if state.flares <= 0 then
    show_banner(Dialogue.banners.no_flares)
    return
  end
  if #state.active_flares >= Rules.FLARE_MAX_ACTIVE then return end
  state.flares = state.flares - 1
  local distance = 0.8
  local fx = state.x + state.fx * distance
  local fy = state.y + state.fy * distance
  if collides_at(fx, fy) then fx, fy = state.x, state.y end
  state.active_flares[#state.active_flares + 1] = { x = fx, y = fy, fuse = Rules.FLARE_FUSE }
  play_sfx("sfx_bomb_place", 0.5)
  refresh_stats()
  log("flare placed " .. tostring(state.flares))
end

local function open_chest(chest)
  local room_id = state.room
  if has_room_progress(room_id, chest.id) then return end
  mark_room_progress(room_id, chest.id)
  log("chest opened " .. chest.id)
  play_sfx("sfx_chest", 0.6)
  if chest.gives == "key" then
    state.keys = state.keys + 1
    refresh_stats()
    show_banner(Dialogue.banners.key)
  elseif chest.gives == "flares" then
    state.has_flares = true
    state.flares = math.min(Rules.MAX_FLARES, state.flares + 4)
    refresh_stats()
    show_banner(Dialogue.banners.flares)
  end
end

local function talk_to_npc(npc)
  local entry = Dialogue.npcs[npc.id]
  if not entry then return end
  local pages = entry.pages
  if entry.requires_flag_off and has_flag(entry.requires_flag_off) then
    pages = entry.repeat_pages or entry.pages
  elseif entry.after_flag and has_flag(entry.after_flag) then
    pages = entry.after_pages or entry.pages
  elseif entry.repeat_pages and entry.sets_flag and has_flag(entry.sets_flag) then
    pages = entry.repeat_pages
  end
  log("talk " .. npc.id)
  play_sfx("sfx_menu", 0.4)
  if entry.heal then
    state.health = state.max_health
    refresh_stats()
    log("healed")
    play_sfx("sfx_heal", 0.6)
  end
  local grants_shield = entry.gives_shield and not has_flag(entry.sets_flag)
  show_message(pages, function()
    if grants_shield then
      state.has_shield = true
      set_flag(entry.sets_flag)
      log("shield granted")
      show_banner(entry.banner_pages or Dialogue.banners.shield)
    end
  end, entry.name)
end

local function try_interact()
  local def = room_def()
  if not def then return end
  local best_kind, best_obj, best_dist = nil, nil, Rules.INTERACT_RANGE
  local function consider(kind, obj)
    local dx = obj.x - state.x
    local dy = obj.y - state.y
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= best_dist then
      best_dist = distance
      best_kind = kind
      best_obj = obj
    end
  end
  for _, npc in ipairs(def.npcs or {}) do consider("npc", npc) end
  for _, sign in ipairs(def.signs or {}) do consider("sign", sign) end
  for _, chest in ipairs(def.chests or {}) do
    if not has_room_progress(state.room, chest.id) then consider("chest", chest) end
  end
  for _, save_point in ipairs(def.save_points or {}) do consider("save", save_point) end
  for _, rack in ipairs(def.racks or {}) do consider("rack", rack) end
  if not best_kind then
    -- Near the cracked wall: show a hint.
    if state.room == "room.lantern_item_room" and not has_flag("flag.crack.item_boss_open") and state.y > 9.0 then
      show_banner(Dialogue.banners.crack_hint)
    end
    return
  end
  if best_kind == "npc" then
    talk_to_npc(best_obj)
  elseif best_kind == "sign" then
    local sign = Dialogue.signs[best_obj.id]
    if sign then show_message(sign.pages) end
  elseif best_kind == "chest" then
    open_chest(best_obj)
  elseif best_kind == "save" then
    if state.room == "room.lantern_boss" or state.room == "room.lantern_ending" then
      show_banner("Cannot save here.")
    else
      save_game_now()
      show_banner(Dialogue.banners.lamp_saved)
    end
  elseif best_kind == "rack" then
    state.has_flares = true
    state.flares = Rules.MAX_FLARES
    refresh_stats()
    log("flare rack refilled")
    show_banner(Dialogue.banners.rack)
  end
end

local function try_doors()
  local def = room_def()
  if not def or state.transition > 0 or state.pending_room then return end
  for _, door in ipairs(def.doors or {}) do
    local region = Rules.DOOR_TRIGGER[door.dir]
    if region and state.x >= region.min_x and state.x <= region.max_x and state.y >= region.min_y and state.y <= region.max_y then
      if door.requires_flag and not has_flag(door.requires_flag) then
        if door.to == "room.lantern_boss" then
          show_banner(Dialogue.banners.crack_hint)
        else
          show_banner("The way is sealed.")
        end
        return
      end
      if door.locked_key then
        if state.keys > 0 then
          state.keys = state.keys - 1
          set_flag("flag.door.hub_item_unlocked")
          refresh_stats()
          log("unlocked hub door")
        else
          play_sfx("sfx_locked", 0.6)
          show_banner(Dialogue.banners.hub_locked)
          return
        end
      end
      log("door " .. door.id .. " -> " .. door.to)
      play_sfx("sfx_door", 0.5)
      state.pending_room = door.to
      state.pending_entry = door.entry
      state.transition = 0.22
      local ok = loomis.enter_room(Rooms[door.to].scene, door.entry)
      if not ok then
        log("enter room failed " .. door.to)
        state.pending_room = nil
        state.transition = 0
      end
      return
    end
  end
end

local function update_enemies(dt)
  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then
      enemy.cooldown = math.max(0, enemy.cooldown - dt)
      enemy.flash = math.max(0, enemy.flash - dt)
      local dx = state.x - enemy.x
      local dy = state.y - enemy.y
      local distance = math.sqrt(dx * dx + dy * dy)
      if enemy.kind == "crawler" then
        -- Stop just outside contact range so the strike keeps a readable direction for
        -- the facing-based shield instead of overlapping the player.
        if distance < 6.5 and distance > 0.72 then
          local nx, ny = dx / distance, dy / distance
          local move = Rules.CRAWLER_SPEED * dt
          enemy.x, enemy.y = move_actor(enemy.x, enemy.y, nx * move, ny * move, 0.28, 0.22, extra_blocked_fn())
        end
        if distance < 0.8 and enemy.cooldown <= 0 then
          damage_player(1, enemy.x, enemy.y)
          enemy.cooldown = 0.9
        end
      elseif enemy.kind == "wisp" then
        if distance < 7.0 and distance > 0.001 then
          local nx, ny = dx / distance, dy / distance
          local drift = 0.0
          if distance < 3.2 then drift = -1 else if distance > 4.8 then drift = 1 end end
          if drift ~= 0 then
            enemy.x, enemy.y = move_actor(enemy.x, enemy.y, nx * drift * Rules.WISP_SPEED * dt, ny * drift * Rules.WISP_SPEED * dt, 0.24, 0.24, extra_blocked_fn())
          end
          if enemy.telegraph > 0 then
            enemy.telegraph = enemy.telegraph - dt
            if enemy.telegraph <= 0 then
              local speed = Rules.WISP_SHOT_SPEED
              add_projectile(enemy.x, enemy.y, nx * speed, ny * speed, "ember")
              enemy.cooldown = 1.8
            end
          elseif enemy.cooldown <= 0 then
            enemy.telegraph = Rules.WISP_TELEGRAPH
          end
        end
      end
    end
  end
  -- Remove dead enemies.
  local alive = {}
  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then alive[#alive + 1] = enemy end
  end
  state.enemies = alive
end

local function update_projectiles(dt)
  local kept = {}
  for _, projectile in ipairs(state.projectiles) do
    local nx = projectile.x + projectile.vx * dt
    local ny = projectile.y + projectile.vy * dt
    projectile.x, projectile.y = nx, ny
    local def = room_def()
    local blocked = false
    if def then
      local ch = Collision.cell(def.grid, math.floor(nx), math.floor(ny))
      blocked = Collision.solid(def.grid, math.floor(nx), math.floor(ny), extra_blocked_fn())
      if ch == "#" then blocked = true end
    end
    if not blocked and nx > -1 and nx < 21 and ny > -1 and ny < 13 then
      local dx = state.x - nx
      local dy = state.y - ny
      if dx * dx + dy * dy <= 0.5 * 0.5 then
        damage_player(1, nx, ny)
      else
        kept[#kept + 1] = projectile
      end
    end
  end
  state.projectiles = kept
end

local function update_flares(dt)
  local kept = {}
  for _, flare in ipairs(state.active_flares) do
    flare.fuse = flare.fuse - dt
    if flare.fuse <= 0 then
      flare_explode(flare)
    else
      kept[#kept + 1] = flare
    end
  end
  state.active_flares = kept
end

local function update_boss(dt)
  local boss = state.boss
  if not boss then return end
  boss.flash = math.max(0, boss.flash - dt)
  boss.contact_cd = math.max(0, boss.contact_cd - dt)
  boss.banner_cd = math.max(0, boss.banner_cd - dt)
  if boss.stun > 0 then boss.stun = math.max(0, boss.stun - dt) end
  if boss.expose > 0 then boss.expose = math.max(0, boss.expose - dt) end
  local dx = state.x - boss.x
  local dy = state.y - boss.y
  local distance = math.sqrt(dx * dx + dy * dy)
  if boss.phase == 1 then
    if boss.state == "air" then
      boss.timer = boss.timer - dt
      if boss.timer <= 0 then
        boss.state = "swoop"
        boss.timer = 0.55
        if distance > 0.001 then
          boss.vx = (dx / distance) * 5.5
          boss.vy = (dy / distance) * 5.5
        end
      end
    elseif boss.state == "swoop" then
      boss.x = boss.x + boss.vx * dt
      boss.y = boss.y + boss.vy * dt
      boss.x = math.max(2.0, math.min(18.0, boss.x))
      boss.y = math.max(2.0, math.min(10.0, boss.y))
      if distance < 1.0 and boss.contact_cd <= 0 then
        damage_player(1, boss.x, boss.y)
        boss.contact_cd = 0.9
      end
      boss.timer = boss.timer - dt
      if boss.timer <= 0 then
        boss.state = "landed"
        boss.timer = 1.5
        boss.vx = 0
        boss.vy = 0
      end
    else -- landed
      if distance < 1.0 and boss.contact_cd <= 0 then
        damage_player(1, boss.x, boss.y)
        boss.contact_cd = 0.9
      end
      if boss.stun <= 0 then
        boss.timer = boss.timer - dt
        if boss.timer <= 0 then
          boss.state = "air"
          boss.timer = 1.5
        end
      end
    end
  else
    -- Phase 2: cocoon at arena center, ember rings + Cinder Wisps.
    boss.x = boss.home_x
    boss.y = boss.home_y
    boss.ring_timer = boss.ring_timer - dt
    if boss.ring_timer <= 0 then
      boss.ring_timer = 2.1
      for index = 0, 5 do
        local angle = index * math.pi / 3 + (boss.ring_timer * 0.7)
        add_projectile(boss.x, boss.y, math.cos(angle) * 2.0, math.sin(angle) * 2.0, "ember")
      end
    end
    boss.add_timer = boss.add_timer - dt
    if boss.add_timer <= 0 then
      boss.add_timer = 4.5
      local adds = 0
      for _, enemy in ipairs(state.enemies) do if enemy.kind == "wisp" and enemy.alive then adds = adds + 1 end end
      if adds < 2 then
        state.enemies[#state.enemies + 1] = {
          kind = "wisp", x = 4.0 + adds * 12.0, y = 8.0, hp = Rules.WISP_HP, max_hp = Rules.WISP_HP,
          alive = true, cooldown = 1.0, telegraph = 0.0, flash = 0.0,
        }
      end
    end
    if distance < 1.2 and boss.contact_cd <= 0 then
      damage_player(1, boss.x, boss.y)
      boss.contact_cd = 1.0
    end
  end
  if boss.banner_cd <= 0 and boss.state == "landed" and boss.stun <= 0 and distance < 3.0 then
    -- One occasional hint is enough; do not spam.
  end
end

local function update_hazards(dt)
  for _, hazard in ipairs(state.hazards) do
    hazard.timer = (hazard.timer + dt) % Rules.HAZARD_PERIOD
    if hazard.timer >= Rules.HAZARD_WARN and hazard.timer <= Rules.HAZARD_WARN + Rules.HAZARD_ACTIVE then
      local dx = state.x - hazard.x
      local dy = state.y - hazard.y
      if dx * dx + dy * dy <= 0.65 * 0.65 then
        damage_player(1, hazard.x, hazard.y)
      end
    end
  end
end

local function collect_pickups()
  local def = room_def()
  if not def then return end
  for _, pickup in ipairs(def.pickups or {}) do
    if not has_room_progress(state.room, pickup.id) then
      if pickup.requires_flag and not has_flag(pickup.requires_flag) then
        -- not active yet
      elseif pickup.kind == "everflame" and state.boss ~= nil then
        -- only after boss defeated
      else
        local dx = pickup.x - state.x
        local dy = pickup.y - state.y
        if dx * dx + dy * dy <= Rules.HEART_PICKUP_RADIUS * Rules.HEART_PICKUP_RADIUS then
          collect_pickup(pickup)
        end
      end
    end
  end
end

local function icon_uv(index)
  local col = index % 8
  local row = math.floor(index / 8)
  return { col / 8, row / 2, (col + 1) / 8, (row + 1) / 2 }
end

local function draw_icon(slot, icon, x, y, size, r, g, b, a)
  local entity = pool[slot]
  if not entity then return slot end
  loomis.set_field(entity, "render.Sprite", "layer_mask", 1)
  loomis.set_vector(entity, "render.Sprite", "uv", icon_uv(icon))
  loomis.set_vector(entity, "render.Sprite", "size", { size, size })
  loomis.set_vector(entity, "render.Sprite", "color", { r, g, b, a or 1.0 })
  loomis.set_position2d(entity, x, y)
  return slot + 1
end

local function refresh_visuals()
  local def = room_def()
  local slot = 1
  if def then
    for _, npc in ipairs(def.npcs or {}) do
      slot = draw_icon(slot, 12, npc.x, npc.y, 1.0, 0.96, 0.82, 0.55)
    end
    for _, sign in ipairs(def.signs or {}) do
      slot = draw_icon(slot, 2, sign.x, sign.y, 1.0, 1, 1, 1)
    end
    for _, chest in ipairs(def.chests or {}) do
      local opened = has_room_progress(state.room, chest.id)
      slot = draw_icon(slot, opened and 1 or 0, chest.x, chest.y, 1.0, 1, 1, 1)
    end
    for _, pickup in ipairs(def.pickups or {}) do
      if not has_room_progress(state.room, pickup.id) then
        if pickup.requires_flag and not has_flag(pickup.requires_flag) then
          -- hidden until unlocked
        elseif pickup.kind == "everflame" and state.boss ~= nil then
          -- hidden until boss defeated
        elseif pickup.kind == "heart" then
          slot = draw_icon(slot, 3, pickup.x, pickup.y, 0.9, 1, 1, 1)
        elseif pickup.kind == "tideheart" then
          slot = draw_icon(slot, 3, pickup.x, pickup.y, 1.3, 1.0, 0.86, 0.4)
        elseif pickup.kind == "everflame" then
          slot = draw_icon(slot, 7, pickup.x, pickup.y, 1.4, 1.0, 0.9, 0.55)
        end
      end
    end
    for _, save_point in ipairs(def.save_points or {}) do
      slot = draw_icon(slot, 13, save_point.x, save_point.y, 1.0, 1.0, 0.9, 0.6)
    end
    for _, rack in ipairs(def.racks or {}) do
      slot = draw_icon(slot, 12, rack.x, rack.y, 1.0, 1.0, 0.65, 0.3)
    end
    for _, hazard in ipairs(state.hazards) do
      local active = hazard.timer >= Rules.HAZARD_WARN and hazard.timer <= Rules.HAZARD_WARN + Rules.HAZARD_ACTIVE
      local warn = hazard.timer >= Rules.HAZARD_WARN - 0.2 and hazard.timer < Rules.HAZARD_WARN
      if active then
        slot = draw_icon(slot, 6, hazard.x, hazard.y, 1.0, 1.0, 0.45, 0.3)
      elseif warn then
        slot = draw_icon(slot, 6, hazard.x, hazard.y, 1.0, 0.9, 0.9, 0.7)
      else
        slot = draw_icon(slot, 6, hazard.x, hazard.y, 1.0, 0.4, 0.5, 0.55, 0.8)
      end
    end
    for _, enemy in ipairs(state.enemies) do
      if enemy.alive then
        local flash = enemy.flash > 0
        if enemy.kind == "crawler" then
          slot = draw_icon(slot, 12, enemy.x, enemy.y, 0.85, flash and 1 or 0.85, flash and 1 or 0.45, flash and 1 or 0.35)
        else
          local telegraph = enemy.telegraph > 0
          slot = draw_icon(slot, 5, enemy.x, enemy.y, 0.8, telegraph and 1.0 or 0.9, telegraph and 1.0 or 0.65, telegraph and 0.8 or 0.25)
        end
      end
    end
    for _, projectile in ipairs(state.projectiles) do
      slot = draw_icon(slot, 5, projectile.x, projectile.y, 0.45, 1.0, 0.5, 0.3)
    end
    for _, flare in ipairs(state.active_flares) do
      local pulse = math.floor(flare.fuse * 12) % 2 == 0
      slot = draw_icon(slot, 5, flare.x, flare.y, 0.75, pulse and 1.0 or 0.7, pulse and 0.85 or 0.4, 0.3)
    end
    if state.boss then
      local boss = state.boss
      local size = boss.phase == 2 and 3.2 or 2.8
      local r, g, b = 0.75, 0.36, 0.45
      if boss.flash > 0 then r, g, b = 1.0, 1.0, 1.0 end
      if boss.stun > 0 or boss.expose > 0 then r, g, b = 1.0, 0.85, 0.35 end
      slot = draw_icon(slot, 7, boss.x, boss.y, size, r, g, b)
    end
  end
  local old_used = state.pool_used
  local last = slot - 1
  if old_used > last then
    for index = last + 1, old_used do
      local entity = pool[index + 1]
      if entity then loomis.set_field(entity, "render.Sprite", "layer_mask", 0) end
    end
  end
  state.pool_used = last
  if refs.player then
    local cell = SpriteAnim.update(state.hero_anim, state.anim_dt or 0)
    state.anim_dt = 0
    if not cell then cell = 0 end
    local rect = SpriteAnim.uv_for_cell(cell, Animations.hero_columns, Animations.hero_rows)
    loomis.set_vector(refs.player, "render.Sprite", "uv", rect)
    loomis.set_position2d(refs.player, state.x, state.y)
    local flash = state.invuln > 0 and math.floor(state.invuln * 16) % 2 == 0
    if state.shield_flash > 0 then
      set_color(refs.player, 1.0, 0.95, 0.6, 1)
    elseif flash then
      set_color(refs.player, 1.0, 0.4, 0.4, 1)
    else
      set_color(refs.player, 1, 1, 1, 1)
    end
  end
end

local function parse_axis_payload(payload)
  if type(payload) ~= "string" then return 0, 0 end
  local sx, sy = string.match(payload, "^([%-%d%.]+),([%-%d%.]+)$")
  local x = tonumber(sx)
  local y = tonumber(sy)
  if x == nil or y == nil then return 0, 0 end
  return math.max(-1, math.min(1, x)), math.max(-1, math.min(1, y))
end

local function consume_touch()
  local use = state.touch_attack
  local interact = state.touch_interact
  local item = state.touch_item
  local pause = state.touch_pause
  state.touch_attack = false
  state.touch_interact = false
  state.touch_item = false
  state.touch_pause = false
  return use, interact, item, pause
end

local function update_play(dt)
  state.play_time = state.play_time + dt
  state.attack_cd = math.max(0, state.attack_cd - dt)
  state.invuln = math.max(0, state.invuln - dt)
  state.shield_flash = math.max(0, state.shield_flash - dt)
  if state.transition > 0 then
    state.transition = math.max(0, state.transition - dt)
  end
  local mx = loomis.input_axis(0) or 0
  local my = loomis.input_axis(1) or 0
  local length = math.sqrt(mx * mx + my * my)
  if length > 1 then mx, my = mx / length, my / length end
  state.moving = length > 0.1
  if state.moving then
    state.fx, state.fy = mx / length, my / length
    state.walk_toggle = state.walk_toggle + dt * 9
  end
  local touch_use, touch_interact, touch_item, touch_pause = consume_touch()
  local use = ((loomis.input_axis(4) or 0) > 0.5) or touch_use
  if use and state.attack_cd <= 0 and state.transition <= 0 and state.attack_timer <= 0 then
    start_attack()
    log("attack")
  end
  if state.attack_timer > 0 then
    state.attack_timer = state.attack_timer - dt
    local elapsed = Rules.ATTACK_DURATION - state.attack_timer
    if not state.attack_hit and elapsed >= Rules.ATTACK_HIT_START and elapsed <= Rules.ATTACK_HIT_END then
      perform_attack_hit()
    end
    if state.attack_timer < 0 then state.attack_timer = 0 end
  end
  local speed = Rules.MOVE_SPEED
  if state.attack_timer > 0 then speed = speed * 0.45 end
  local move_x = mx * speed + state.knock_x
  local move_y = my * speed + state.knock_y
  if state.transition > 0 then move_x, move_y = state.knock_x, state.knock_y end
  local old_x, old_y = state.x, state.y
  state.x, state.y = move_actor(state.x, state.y, move_x * dt, move_y * dt, Rules.PLAYER_HALF_W, Rules.PLAYER_HALF_H, extra_blocked_fn())
  state.x = math.max(0.3, math.min(19.7, state.x))
  state.y = math.max(0.3, math.min(11.7, state.y))
  if state.x == old_x then state.knock_x = 0 end
  if state.y == old_y then state.knock_y = 0 end
  state.knock_x = state.knock_x * math.max(0, 1 - Rules.KNOCKBACK_DECAY * dt)
  state.knock_y = state.knock_y * math.max(0, 1 - Rules.KNOCKBACK_DECAY * dt)

  -- Modal interact handled outside update_play; here play-mode interactions.
  local interact = (loomis.input_axis(7) or 0) > 0.5
  local interact_edge = (interact and not prev_interact) or touch_interact
  if interact_edge and state.transition <= 0 then
    try_interact()
  end
  prev_interact = interact
  local item = ((loomis.input_axis(8) or 0) > 0.5) or touch_item
  if item and state.transition <= 0 then
    use_flare()
  end
  local pause = ((loomis.input_axis(9) or 0) > 0.5) or touch_pause
  if pause then
    state.mode = "pause"
    apply_ui()
    return
  end

  state.anim_dt = dt
  if state.attack_timer > 0 then
    local clip = (math.abs(state.fx) > math.abs(state.fy)) and "attack_side" or "attack_down"
    SpriteAnim.play(state.hero_anim, clip, not state.attack_anim_played)
    state.attack_anim_played = true
  else
    state.attack_anim_played = false
    local clip = "idle_down"
    if state.moving then
      if math.abs(state.fx) > math.abs(state.fy) then
        clip = "walk_side"
      elseif state.fy > 0.5 then
        clip = "walk_up"
      else
        clip = "walk_down"
      end
    end
    SpriteAnim.play(state.hero_anim, clip, false)
  end
  if state.transition <= 0 and state.mode == "play" then
    update_enemies(dt)
    update_projectiles(dt)
    update_flares(dt)
    update_boss(dt)
    update_hazards(dt)
    collect_pickups()
    try_doors()
  end
  refresh_visuals()
end

local function update_modal(dt)
  local touch_use, touch_interact, touch_item, touch_pause = consume_touch()
  _ = touch_use
  _ = touch_pause
  local interact = (loomis.input_axis(7) or 0) > 0.5
  local interact_edge = (interact and not prev_interact) or touch_interact
  prev_interact = interact
  local item = ((loomis.input_axis(8) or 0) > 0.5) or touch_item
  if state.transition > 0 then state.transition = math.max(0, state.transition - dt) end
  if state.mode == "dialogue" then
    if interact_edge then advance_dialog() end
  elseif state.mode == "pause" then
    if interact_edge then
      state.mode = "play"
      apply_ui()
    elseif item then
      if state.room ~= "room.lantern_boss" and state.room ~= "room.lantern_ending" then
        local saved = save_game_now()
        set_text(refs.pause_text, saved and "Saved! [E] Resume   [Q] Save" or "Save failed. [E] Resume")
      else
        set_text(refs.pause_text, "Cannot save here.\n[E] Resume")
      end
    end
  elseif state.mode == "gameover" then
    state.gameover_timer = math.max(0, state.gameover_timer - dt)
    if interact_edge then
      local data = Save.decode(loomis.storage_read(Rules.SAVE_KEY))
      if data then
        continue_game()
      else
        start_new_game()
      end
    elseif item then
      return_to_title()
    end
  elseif state.mode == "ending" then
    if interact_edge then
      state.ending_index = state.ending_index + 1
      if state.ending_index > #Dialogue.ending.pages then
        log("ending complete")
        return_to_title()
      else
        set_text(refs.ending_text, Dialogue.ending.pages[state.ending_index])
      end
    end
  end
  refresh_visuals()
end

local function update_title()
  local touch_use, touch_interact, touch_item, touch_pause = consume_touch()
  _ = touch_use
  _ = touch_pause
  local interact = (loomis.input_axis(7) or 0) > 0.5
  local interact_edge = (interact and not prev_interact) or touch_interact
  prev_interact = interact
  local item = ((loomis.input_axis(8) or 0) > 0.5) or touch_item
  if interact_edge then
    start_new_game()
  elseif item then
    if state.title_has_save then
      continue_game()
    else
      log("no save to continue")
    end
  end
  refresh_visuals()
end

local function handle_room_entered(entry)
  log("event room.entered " .. tostring(entry))
  room_entered(tostring(entry))
  refresh_visuals()
end

local function bind_events()
  loomis.on("ui.joystick", function(payload)
    local x, y = parse_axis_payload(payload)
    if refs.touch_joystick then
      loomis.set_field(refs.touch_joystick, "ui.Joystick", "x", x)
      loomis.set_field(refs.touch_joystick, "ui.Joystick", "y", y)
    end
    loomis.set_move_input(x, y)
  end)
  loomis.on("ui.press", function(entity)
    if entity == refs.touch_attack then state.touch_attack = true
    elseif entity == refs.touch_use then state.touch_interact = true
    elseif entity == refs.touch_item then state.touch_item = true
    elseif entity == refs.touch_pause then state.touch_pause = true
    end
  end)
  loomis.on("room.entered", function(entry)
    handle_room_entered(entry)
  end)
  loomis.on("room.failed", function(room)
    log("event room.failed " .. tostring(room))
    state.pending_room = nil
    state.transition = 0
    if state.mode == "title" then
      state.mode = "title"
    end
  end)
  -- Deterministic scenario setup hooks. Normal play never emits `test.*` events; headless
  -- scenarios use them only to jump to a room/flag combination before exercising real input.
  loomis.on("test.warp", function(payload)
    if not state then state = fresh_state() end
    local room_id, entry = string.match(tostring(payload), "^([^,]+),(.+)$")
    if not room_id or not Rooms[room_id] then return end
    log("test warp " .. room_id .. " " .. entry)
    state.mode = "play"
    state.dialog = nil
    state.transition = 0
    state.restoring = false
    state.restore_x = nil
    state.restore_y = nil
    state.pending_room = room_id
    state.pending_entry = entry
    apply_ui()
    set_visible(refs.title_panel, false)
    if not loomis.enter_room(Rooms[room_id].scene, entry) then
      state.pending_room = nil
      log("test warp failed " .. tostring(room_id))
    end
  end)
  loomis.on("test.set", function(payload)
    if not state then state = fresh_state() end
    for pair in string.gmatch(tostring(payload), "([^;]+)") do
      local key, value = string.match(pair, "^([^=]+)=(.+)$")
      if key == "health" then state.health = tonumber(value) or state.health
      elseif key == "max_health" then state.max_health = tonumber(value) or state.max_health
      elseif key == "flares" then state.flares = tonumber(value) or state.flares
      elseif key == "keys" then state.keys = tonumber(value) or state.keys
      elseif key == "has_flares" then state.has_flares = value == "true"
      elseif key == "has_shield" then state.has_shield = value == "true"
      elseif key == "x" then state.x = tonumber(value) or state.x
      elseif key == "y" then state.y = tonumber(value) or state.y
      elseif key == "fx" then state.fx = tonumber(value) or state.fx
      elseif key == "fy" then state.fy = tonumber(value) or state.fy
      elseif key == "flag" then set_flag(value)
      end
    end
    refresh_stats()
    refresh_visuals()
    log("test set " .. tostring(payload))
  end)
end

function M.on_start(entity)
  _ = entity
  state = fresh_state()
  bind_refs()
  bind_events()
  update_title_save_text()
  apply_ui()
  refresh_stats()
  Validate.run()
  log("wickhaven start")
end

function M.update(entity, dt)
  _ = entity
  if not state then
    state = fresh_state()
    bind_refs()
    bind_events()
  end
  if not refs.player then bind_refs() end
  if state.mode == "title" then
    update_title()
  elseif state.mode == "play" or state.mode == "dialogue" or state.mode == "pause" or state.mode == "gameover" or state.mode == "ending" then
    if state.mode == "play" then
      update_play(dt)
    else
      update_modal(dt)
    end
  end
end

function M.on_load_state(saved, entity)
  _ = entity
  bind_refs()
  bind_events()
  if type(saved) == "table" and saved.state then
    state = saved.state
  else
    state = fresh_state()
  end
  update_title_save_text()
  apply_ui()
  refresh_stats()
  refresh_visuals()
end

function M.on_save_state(entity)
  _ = entity
  return { state = state }
end

return M
