-- Wickhaven's Last Light -- main game controller (Living Slice).
-- Persistent root-shell script: title/new/continue, enlarged scrolling maps with camera
-- follow/clamp/shake, composed hero layers, combo/spin/parry combat, Signal Flare tool
-- puzzles, destructibles, braziers, the two-phase Snuffer boss, save points, and ending.

local Rules = require("rules")
local Rooms = require("content/rooms")
local RoomMarkers = require("content/room_markers")
local Dialogue = require("content/dialogue")
local Collision = require("lib/collision")
local Save = require("lib/save")
local Validate = require("content/validate")
local SpriteAnim = require("lib/sprite_anim")
local Animations = require("content/animations")
local Atlas = require("content/atlas")

local M = {}

local state = nil
local refs = {}
local pool = {}
local prev_interact = false
local saved_ui_cache = {}
local POOL_SIZE = 192
local pool_flip = {}
local last_pool_visible_end = 0

local FACING_CLIP = { down = "down", up = "up", left = "left", right = "right" }
local FACING_VEC = { down = { 0, -1 }, up = { 0, 1 }, left = { -1, 0 }, right = { 1, 0 } }
local NPC_ATLAS = { maren = "npc_maren", old_pell = "npc_pell", june = "npc_june", tobin = "npc_tobin" }

local function log(message)
  loomis.log(message)
end

local function find(name)
  return loomis.find(name)
end

local function play_music(track, volume, fade)
  local ok = loomis.audio_play(track, "music", volume or 0.32, true, fade or 0.35)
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

local function set_sprite_color(entity, r, g, b, a)
  loomis.set_vector(entity, "render.Sprite", "color", { r, g, b, a })
end

local function bind_refs()
  refs.camera = find("Main Camera 2D")
  refs.boss = find("Boss")
  refs.player = find("Player")
  refs.sword = find("Player Sword")
  refs.shield = find("Player Shield")
  refs.stats = find("HUD Stats")
  refs.boss_panel = find("HUD Boss Panel")
  refs.boss_text = find("HUD Boss")
  refs.room_title = find("HUD Room Title")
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
  pool_flip = {}
  for index = 0, POOL_SIZE - 1 do
    pool[index + 1] = find("Pool " .. tostring(index))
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
    facing = "down",
    attack_timer = 0.0,
    attack_cd = 0.0,
    attack_hit = false,
    attack_step = 0,
    combo_step = 0,
    combo_timer = 0.0,
    spin_timer = 0.0,
    spin_hit = false,
    guarding = false,
    guard_time = 0.0,
    guard_charged = false,
    prev_use_held = false,
    attack_anim_played = false,
    invuln = 0.0,
    shield_flash = 0.0,
    parry_flash = 0.0,
    knock_x = 0.0,
    knock_y = 0.0,
    moving = false,
    play_time = 0.0,
    dialog = nil,
    transition = 0.0,
    pending_room = nil,
    pending_entry = "",
    pending_spawn = nil,
    restoring = false,
    restore_x = nil,
    restore_y = nil,
    enemies = {},
    projectiles = {},
    active_flares = {},
    hazards = {},
    braziers = {},
    effects = {},
    boss = nil,
    boss_hud_cache = "",
    breakables = {},
    blocked_cells = {},
    cracks = {},
    static_slots = 0,
    dynamic_end = 0,
    static_dirty = true,
    pool_stale = false,
    walk_toggle = 0.0,
    hero_clip = nil,
    sword_anim = SpriteAnim.new(Animations.sword_clips, "attack_down"),
    anim_dt = 0.0,
    ending_index = 1,
    message_once = {},
    gameover_timer = 0.0,
    title_has_save = false,
    joy_x = 0.0,
    joy_y = 0.0,
    touch_attack = false,
    touch_attack_hold = false,
    touch_interact = false,
    touch_item = false,
    touch_pause = false,
    cam_x = 10.0,
    cam_y = 6.0,
    cam_snap = true,
    shake_time = 0.0,
    shake_mag = 0.0,
    shake_seed = 0.0,
    hitstop = 0.0,
    time = 0.0,
    room_title = "",
    room_title_time = 0.0,
    music_track = "",
    probe_requested = false,
    last_sword_flip = nil,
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

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function refresh_stats()
  local text = string.format("HP %d/%d  KEYS %d  FLARES %d/%d", state.health, state.max_health, state.keys, state.flares, Rules.MAX_FLARES)
  set_text(refs.stats, text)
  if refs.stats then
    if state.health <= 1 then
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

local function refresh_boss_panel()
  local boss = state.boss
  local visible = boss ~= nil and (state.mode == "play" or state.mode == "dialogue" or state.mode == "pause")
  set_visible(refs.boss_panel, visible)
  if visible and refs.boss_text then
    local text = string.format("THE SNUFFER  %d/%d  PHASE %d", math.max(0, boss.hp), boss.max_hp or Rules.BOSS_HP, boss.phase)
    if state.boss_hud_cache ~= text then
      state.boss_hud_cache = text
      set_text(refs.boss_text, text)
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
  refresh_boss_panel()
end

local function show_message(pages, on_done, speaker)
  if type(pages) == "string" then pages = { pages } end
  if #pages == 0 then
    if on_done then on_done() end
    return
  end
  state.dialog = { pages = pages, index = 1, on_done = on_done, speaker = speaker }
  if state.mode == "play" then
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
  state.dialog = nil
  if state.mode == "dialogue" then
    state.mode = "play"
    state.hitstop = 0.0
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

-- ---------------------------------------------------------------------------
-- Camera
-- ---------------------------------------------------------------------------

local function camera_apply(cx, cy, shake_x, shake_y)
  state.cam_x = cx
  state.cam_y = cy
  if refs.camera then
    loomis.set_vector(refs.camera, "render.Camera2D", "center", { cx + (shake_x or 0), cy + (shake_y or 0) })
  end
end

local function snap_camera(reason)
  local def = room_def()
  local cx, cy = Rules.camera_clamp(def, state.x, state.y)
  state.shake_time = 0.0
  state.shake_mag = 0.0
  camera_apply(cx, cy, 0, 0)
  log(string.format("camera snap %s %s x=%.1f y=%.1f", tostring(state.room), tostring(reason), cx, cy))
end

local function add_shake(mag, time)
  if mag <= 0 or time <= 0 then return end
  state.shake_mag = math.min(Rules.CAM_SHAKE_MAX * 2.5, math.max(state.shake_mag, mag))
  state.shake_time = math.max(state.shake_time, time)
  state.shake_seed = state.shake_seed + 1.37
end

local function update_camera(dt)
  local def = room_def()
  if not def then return end
  local look_x, look_y = 0.0, 0.0
  if state.moving or state.attack_timer > 0 or state.spin_timer > 0 then
    look_x = state.fx * Rules.CAM_LOOKAHEAD
    look_y = state.fy * Rules.CAM_LOOKAHEAD
  end
  local tx = state.x + look_x
  local ty = state.y + look_y
  local nx, ny = Rules.camera_clamp(def, tx, ty)
  -- Small dead zone around the current camera centre.
  local dz = Rules.CAM_DEADZONE
  if math.abs(nx - state.cam_x) <= dz then nx = state.cam_x end
  if math.abs(ny - state.cam_y) <= dz then ny = state.cam_y end
  local alpha = 1.0 - math.exp(-Rules.CAM_SMOOTH * dt)
  local cx = state.cam_x + (nx - state.cam_x) * alpha
  local cy = state.cam_y + (ny - state.cam_y) * alpha
  cx, cy = Rules.camera_clamp(def, cx, cy)
  local sx, sy = 0.0, 0.0
  if state.shake_time > 0 then
    state.shake_time = math.max(0, state.shake_time - dt)
    local t = state.shake_time
    local dur = math.max(0.05, t + dt)
    local mag = state.shake_mag * math.min(1.0, t / 0.25) * math.min(1.0, dur / 0.25)
    local seed = state.shake_seed
    sx = math.sin(t * 97.0 + seed * 11.0) * mag
    sy = math.cos(t * 83.0 + seed * 7.0) * mag
    if state.shake_time <= 0 then
      state.shake_mag = 0.0
    end
  end
  camera_apply(cx, cy, sx, sy)
end

-- ---------------------------------------------------------------------------
-- Atlas / pool drawing
-- ---------------------------------------------------------------------------

local function uv_for_object(name)
  local entry = Atlas.objects[name]
  if not entry then return nil end
  return { entry.u0, entry.v0, entry.u1, entry.v1 }, entry.w / 16.0, entry.h / 16.0
end

local function draw_obj(slot, name, x, y, scale, r, g, b, a, flip_x)
  local entity = pool[slot]
  if not entity then return slot end
  local uv, w, h = uv_for_object(name)
  if not uv then return slot end
  local s = scale or 1.0
  local want_scale_x = flip_x and -1 or 1
  if pool_flip[slot] ~= want_scale_x then
    loomis.set_vector(entity, "render.Transform2D", "scale", { want_scale_x, 1 })
    pool_flip[slot] = want_scale_x
  end
  loomis.set_field(entity, "render.Sprite", "layer_mask", 1)
  loomis.set_vector(entity, "render.Sprite", "uv", uv)
  loomis.set_vector(entity, "render.Sprite", "size", { w * s, h * s })
  loomis.set_vector(entity, "render.Sprite", "color", { r or 1.0, g or 1.0, b or 1.0, a or 1.0 })
  loomis.set_position2d(entity, x, y)
  return slot + 1
end

local function hide_pool(slot)
  local entity = pool[slot]
  if entity then loomis.set_field(entity, "render.Sprite", "layer_mask", 0) end
end

local function hide_all_pool()
  -- Only touch slots that could have been drawn; respawning resets state counters, so the
  -- module-level high-water mark keeps stale map sprites from surviving a fresh state.
  for slot = 1, math.min(POOL_SIZE, math.max(last_pool_visible_end, 0)) do
    hide_pool(slot)
  end
  last_pool_visible_end = 0
end

local function brazier_is_lit(bz)
  if bz.flag and bz.flag ~= "" then return has_flag(bz.flag) end
  return has_room_progress(state.room, "brazier." .. bz.id)
end

local function rebuild_static()
  local def = room_def()
  local slot = 1
  if def then
    for _, p in ipairs(def.props or {}) do slot = draw_obj(slot, p.kind, p.x, p.y, 1, 1, 1, 1, 1) end
    for _, npc in ipairs(def.npcs or {}) do
      slot = draw_obj(slot, NPC_ATLAS[npc.id] or "npc_maren", npc.x, npc.y - 0.44, 1, 1, 1, 1, 1)
    end
    for _, sign in ipairs(def.signs or {}) do
      slot = draw_obj(slot, "sign", sign.x, sign.y - 0.44, 1, 1, 1, 1, 1)
    end
    for _, chest in ipairs(def.chests or {}) do
      local opened = has_room_progress(state.room, chest.id)
      slot = draw_obj(slot, opened and "chest_open" or "chest_closed", chest.x, chest.y - 0.40, 1.2, 1, 1, 1, 1)
    end
    for _, pickup in ipairs(def.pickups or {}) do
      local visible = not has_room_progress(state.room, pickup.id)
      if pickup.requires_flag and not has_flag(pickup.requires_flag) then visible = false end
      if pickup.kind == "everflame" and state.boss ~= nil then visible = false end
      if visible then
        if pickup.kind == "heart" then
          slot = draw_obj(slot, "heart", pickup.x, pickup.y - 0.25, 1.25, 1, 1, 1, 1)
        elseif pickup.kind == "tideheart" then
          slot = draw_obj(slot, "tideheart", pickup.x, pickup.y - 0.30, 1.4, 1.0, 0.9, 0.5, 1)
        elseif pickup.kind == "everflame" then
          slot = draw_obj(slot, "everflame", pickup.x, pickup.y - 0.55, 1.5, 1.0, 0.95, 0.7, 1)
        end
      end
    end
    for _, sp in ipairs(def.save_points or {}) do
      slot = draw_obj(slot, "save_lamp", sp.x, sp.y - 0.44, 1.0, 1, 1, 1, 1)
    end
    for _, rack in ipairs(def.racks or {}) do
      slot = draw_obj(slot, "crate", rack.x, rack.y - 0.44, 1.0, 1, 1, 1, 1)
      slot = draw_obj(slot, "flare", rack.x + 0.04, rack.y - 0.10, 1.35, 1.0, 0.85, 0.5, 1)
    end
    for _, bz in ipairs(def.braziers or {}) do
      local lit = brazier_is_lit(bz)
      slot = draw_obj(slot, "brazier_lit", bz.x, bz.y - 0.42, 1.0, lit and 1.0 or 0.72, lit and 0.95 or 0.74, lit and 0.85 or 0.82, 1)
    end
    for _, crack in ipairs(def.cracks or {}) do
      if not has_flag(crack.flag) then
        slot = draw_obj(slot, "crack_wall", crack.x, crack.y - 0.45, 1.0, 1, 1, 1, 1)
      else
        -- Open passages show a floor patch so the wall reads as broken through.
        local floor_y = def.height - 1 - crack.ty
        slot = draw_obj(slot, "open_floor", crack.x, floor_y + 0.01, 1.0, 0.92, 0.86, 0.82, 1)
      end
    end
    for _, sw in ipairs(def.secret_walls or {}) do
      if has_flag(sw.flag) then
        for _, c in ipairs(sw.cells or {}) do
          local floor_y = def.height - 1 - c.y
          slot = draw_obj(slot, "open_floor", c.x + 0.5, floor_y + 0.01, 1.0, 0.92, 0.86, 0.82, 1)
        end
      end
    end
    for _, br in ipairs(def.breakables or {}) do
      if not has_room_progress(state.room, br.id) then
        if br.kind == "bush" then
          slot = draw_obj(slot, "bush", br.x, br.y - 0.48, 1.05, 1, 1, 1, 1)
        else
          slot = draw_obj(slot, "pot", br.x, br.y - 0.48, 1.0, 1, 1, 1, 1)
        end
      end
    end
  end
  local old_static = state.static_slots
  local old_dynamic = state.dynamic_end
  -- Hide stale pool entries (rebuilt only when room state changes).
  local upto = math.max(old_static, old_dynamic, last_pool_visible_end)
  for idx = slot, upto do hide_pool(idx) end
  if old_dynamic > upto then
    for idx = slot, old_dynamic do hide_pool(idx) end
  end
  state.static_slots = slot - 1
  state.dynamic_end = 0
  state.static_dirty = false
  state.pool_stale = false
end

local function hide_dynamic_from(slot)
  if state.dynamic_end >= slot then
    for idx = slot, state.dynamic_end do hide_pool(idx) end
  end
end

-- ---------------------------------------------------------------------------
-- Effects
-- ---------------------------------------------------------------------------

local function add_effect(kind, x, y, opts)
  local e = opts or {}
  e.kind = kind
  e.x = x
  e.y = y
  e.timer = e.timer or 0.25
  e.duration = e.timer
  e.scale = e.scale or 1.0
  e.r = e.r or 1.0
  e.g = e.g or 1.0
  e.b = e.b or 1.0
  e.a = e.a or 1.0
  e.frame0 = e.frame0 or 0
  state.effects[#state.effects + 1] = e
  return e
end

local function update_effects(dt)
  local kept = {}
  for _, eff in ipairs(state.effects) do
    eff.timer = eff.timer - dt
    if eff.vx then eff.x = eff.x + eff.vx * dt end
    if eff.vy then eff.y = eff.y + eff.vy * dt end
    if eff.timer > 0 then kept[#kept + 1] = eff end
  end
  state.effects = kept
end

-- ---------------------------------------------------------------------------
-- Room content
-- ---------------------------------------------------------------------------

local function build_blocked_cells(def)
  local map = {}
  for _, br in ipairs(def.breakables or {}) do
    local tx = math.floor(br.x)
    local ty = math.floor(br.y)
    map[tx .. "," .. ty] = { kind = "break", id = br.id }
  end
  for _, crack in ipairs(def.cracks or {}) do
    map[crack.tx .. "," .. crack.ty] = { kind = "flag", flag = crack.flag }
  end
  for _, sw in ipairs(def.secret_walls or {}) do
    for _, c in ipairs(sw.cells or {}) do
      map[c.x .. "," .. c.y] = { kind = "flag", flag = sw.flag }
    end
  end
  return map
end

local function music_for(def)
  local key = def and def.music or "field"
  if key == "village" then return "music_village" end
  if key == "field" then return "music_field" end
  if key == "dungeon" then return "music_dungeon" end
  if key == "boss" then return "music_boss" end
  if key == "ending" then return "music_ending" end
  return "music_field"
end

local function load_room_contents(room_id)
  local def = Rooms[room_id]
  -- Fresh room load: clear every pooled sprite so a respawn/transition can never leave
  -- props from the previous map visible (state slots are reset by fresh-state respawns).
  hide_all_pool()
  state.enemies = {}
  state.projectiles = {}
  state.active_flares = {}
  state.effects = {}
  state.hazards = {}
  state.braziers = {}
  state.boss = nil
  state.boss_hud_cache = ""
  state.breakables = def.breakables or {}
  state.cracks = def.cracks or {}
  state.blocked_cells = build_blocked_cells(def)
  state.effects = {}
  for index, enemy in ipairs(def.enemies or {}) do
    local hp = enemy.kind == "crawler" and Rules.CRAWLER_HP or Rules.WISP_HP
    state.enemies[#state.enemies + 1] = {
      kind = enemy.kind,
      x = enemy.x,
      y = enemy.y,
      home_x = enemy.x,
      home_y = enemy.y,
      hp = hp,
      max_hp = hp,
      alive = true,
      state = "approach",
      timer = 0.0,
      cooldown = 0.35 + (index % 3) * 0.18,
      telegraph = 0.0,
      aim_x = 0.0,
      aim_y = 0.0,
      vx = 0.0,
      vy = 0.0,
      kx = 0.0,
      ky = 0.0,
      stun = 0.0,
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
  for _, bz in ipairs(def.braziers or {}) do
    state.braziers[#state.braziers + 1] = { id = bz.id, x = bz.x, y = bz.y, flag = bz.flag or "" }
  end
  if def.boss and not has_flag("flag.boss_snuffer_defeated") then
    state.boss = {
      id = def.boss.id,
      x = def.boss.x,
      y = def.boss.y,
      home_x = def.boss.x,
      home_y = def.boss.y,
      hp = Rules.BOSS_HP,
      max_hp = Rules.BOSS_HP,
      phase = 1,
      state = "air",
      timer = Rules.BOSS_AIR_TIME,
      wind_x = 0.0,
      wind_y = 0.0,
      stun = 0.0,
      expose = 0.0,
      vx = 0.0,
      vy = 0.0,
      contact_cd = 0.0,
      ring_timer = 1.35,
      ring_angle = 0.0,
      add_timer = 2.6,
      flash = 0.0,
      time = 0.0,
      banner_cd = 0.0,
    }
  end
  state.static_dirty = true
  state.pool_stale = true
  log("room loaded " .. room_id .. " " .. tostring(state.entry))
  local track = music_for(def)
  state.music_track = track
  play_music(track, def.music == "boss" and 0.34 or 0.30, 0.35)
end

local function spawn_for(entry)
  local def = room_def()
  local x, y = Rules.door_spawn(def, entry)
  local w = def and def.width or 20
  local h = def and def.height or 12
  return clamp(x, 0.3, w - 0.3), clamp(y, 0.3, h - 0.3)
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
  RoomMarkers.apply(def)
  if state.restoring and state.restore_x and state.restore_y then
    state.x = clamp(state.restore_x, 0.3, def.width - 0.3)
    state.y = clamp(state.restore_y, 0.3, def.height - 0.3)
    state.restoring = false
    state.restore_x = nil
    state.restore_y = nil
  elseif state.pending_spawn then
    state.x, state.y = state.pending_spawn[1], state.pending_spawn[2]
    state.pending_spawn = nil
  else
    state.x, state.y = spawn_for(entry)
  end
  state.knock_x = 0
  state.knock_y = 0
  state.attack_timer = 0
  state.spin_timer = 0
  state.guarding = false
  state.guard_time = 0
  state.guard_charged = false
  state.combo_step = 0
  state.combo_timer = 0
  state.attack_cd = 0
  state.hitstop = 0
  state.room_title = def.name or ""
  state.room_title_time = 2.6
  load_room_contents(room_id)
  snap_camera("enter")
  log("entered room " .. room_id .. " " .. tostring(entry) .. " at " .. string.format("%.1f,%.1f", state.x, state.y))
  refresh_stats()
  if def.auto_save_flag and not has_flag(def.auto_save_flag) then
    set_flag(def.auto_save_flag)
    save_game_now()
  end
  if def.ending then
    start_ending()
  end
  refresh_boss_panel()
end

local function start_new_game()
  state = fresh_state()
  state.mode = "play"
  bind_refs()
  hide_all_pool()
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
  hide_all_pool()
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
  hide_all_pool()
  state.pending_room = nil
  state.transition = 0
  state.enemies = {}
  state.projectiles = {}
  state.active_flares = {}
  state.effects = {}
  state.boss = nil
  state.boss_hud_cache = ""
  state.room_title = ""
  state.room_title_time = 0
  state.guarding = false
  state.touch_attack_hold = false
  state.joy_x = 0
  state.joy_y = 0
  state.static_dirty = true
  state.music_track = "music_title"
  play_music("music_title", 0.30, 0.35)
  apply_ui()
  update_title_save_text()
  log("title")
end

-- ---------------------------------------------------------------------------
-- Collision & shield
-- ---------------------------------------------------------------------------

local function extra_blocked_fn()
  local blocked = state.blocked_cells
  if not blocked then return nil end
  return function(tx, ty)
    local entry = blocked[tx .. "," .. ty]
    if not entry then return false end
    if entry.kind == "break" then
      return not has_room_progress(state.room, entry.id)
    end
    return not has_flag(entry.flag)
  end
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

local function spawn_flash(x, y, r, g, b, scale)
  add_effect("spark", x, y, { timer = 0.28, scale = scale or 1.3, r = r or 1, g = g or 1, b = b or 1 })
end

local function try_shield(source_x, source_y, is_projectile)
  if not state.has_shield then return nil end
  if state.attack_timer > 0 or state.spin_timer > 0 then return nil end
  local dx = source_x - state.x
  local dy = source_y - state.y
  local length = math.sqrt(dx * dx + dy * dy)
  if length <= 0.001 then return nil end
  local dot = (dx / length) * state.fx + (dy / length) * state.fy
  if dot <= 0.15 then return nil end
  local fx = state.x + state.fx * 0.55
  local fy = state.y + state.fy * 0.55
  if state.guarding and state.guard_time <= Rules.PARRY_WINDOW then
    state.shield_flash = 0.32
    state.parry_flash = 0.32
    state.hitstop = math.max(state.hitstop, 0.05)
    add_shake(0.12, 0.2)
    play_sfx("sfx_parry", 0.7)
    spawn_flash(fx, fy, 1.0, 0.95, 0.6, 1.6)
    log("shield parried")
    -- Timed parries stun nearby melee enemies.
    for _, enemy in ipairs(state.enemies) do
      if enemy.alive then
        local ex = enemy.x - state.x
        local ey = enemy.y - state.y
        local d = math.sqrt(ex * ex + ey * ey)
        if d <= 2.6 then
          enemy.stun = Rules.PARRY_STUN_TIME
          enemy.state = "recover"
          enemy.timer = Rules.PARRY_STUN_TIME
          enemy.cooldown = Rules.PARRY_STUN_TIME
          enemy.vx = 0
          enemy.vy = 0
          log("enemy stunned " .. enemy.kind)
        end
      end
    end
    if state.boss and state.boss.phase == 1 then
      local bx = state.boss.x - state.x
      local by = state.boss.y - state.y
      if bx * bx + by * by <= 3.2 * 3.2 then
        state.boss.stun = math.max(state.boss.stun, 1.0)
        state.boss.expose = math.max(state.boss.expose, 1.0)
        log("boss staggered")
      end
    end
    return "parry"
  end
  state.shield_flash = 0.2
  play_sfx("sfx_shield_block", 0.6)
  spawn_flash(fx, fy, 0.75, 0.9, 1.0, 1.0)
  log("shield blocked")
  return "block"
end

local function damage_player(amount, source_x, source_y)
  if state.invuln > 0 or state.mode ~= "play" then return false end
  local shield_result = try_shield(source_x, source_y, false)
  if shield_result then return true end
  state.health = state.health - amount
  play_sfx("sfx_hurt", 0.7)
  add_shake(0.16, 0.22)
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
    state.guarding = false
    state.touch_attack_hold = false
    refresh_stats()
    play_sfx("sfx_gameover", 0.6)
    set_text(refs.message, Dialogue.banners.game_over .. "\n\n[E] Try Again    [Q] Title")
    apply_ui()
  end
  return false
end

-- ---------------------------------------------------------------------------
-- Pickups, chests, breakables, braziers, cracks
-- ---------------------------------------------------------------------------

local function collect_pickup(pickup)
  local room_id = state.room
  if pickup.kind == "heart" then
    if state.health >= state.max_health then return false end
    state.health = state.health + 1
    mark_room_progress(room_id, pickup.id)
    refresh_stats()
    play_sfx("sfx_pickup", 0.55)
    spawn_flash(pickup.x, pickup.y, 0.9, 0.4, 0.4, 1.2)
    log("pickup " .. pickup.id)
    state.static_dirty = true
    return true
  elseif pickup.kind == "tideheart" then
    mark_room_progress(room_id, pickup.id)
    state.max_health = state.max_health + 1
    state.health = state.max_health
    refresh_stats()
    play_sfx("sfx_pickup", 0.65)
    spawn_flash(pickup.x, pickup.y, 1.0, 0.85, 0.4, 1.8)
    log("pickup " .. pickup.id)
    state.static_dirty = true
    show_banner(Dialogue.banners.tideheart)
    return true
  elseif pickup.kind == "everflame" then
    mark_room_progress(room_id, pickup.id)
    set_flag("flag.everflame_recovered")
    log("pickup " .. pickup.id)
    play_sfx("sfx_pickup", 0.65)
    play_sfx("sfx_victory", 0.6)
    spawn_flash(pickup.x, pickup.y, 1.0, 0.9, 0.5, 2.0)
    refresh_stats()
    state.static_dirty = true
    show_banner(Dialogue.banners.everflame, function()
      if state.room == "room.lantern_boss" then
        local saved = save_game_now()
        log("ending ready save " .. tostring(saved))
      end
    end)
    return true
  end
  return false
end

local function open_chest(chest)
  local room_id = state.room
  if has_room_progress(room_id, chest.id) then return end
  mark_room_progress(room_id, chest.id)
  log("chest opened " .. chest.id)
  play_sfx("sfx_chest", 0.6)
  spawn_flash(chest.x, chest.y, 1.0, 0.85, 0.45, 1.5)
  add_effect("spark", chest.x, chest.y + 0.2, { timer = 0.45, scale = 1.0, r = 1.0, g = 0.9, b = 0.5, vy = 0.6 })
  state.static_dirty = true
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

local function check_brazier_reward()
  local def = room_def()
  if not def or not def.brazier_reward then return end
  local reward = def.brazier_reward
  if has_flag(reward.opens_flag) then return end
  for _, flag in ipairs(reward.lit_flags or {}) do
    if not has_flag(flag) then return end
  end
  set_flag(reward.opens_flag)
  state.static_dirty = true
  log("secret opened " .. tostring(reward.opens_flag))
  play_sfx("sfx_secret", 0.65)
  add_shake(0.12, 0.3)
  -- Sparkle on the secret wall cells.
  for _, crack in ipairs(def.cracks or {}) do
    if crack.flag == reward.opens_flag then
      add_effect("spark", crack.x, crack.y, { timer = 0.5, scale = 1.6, r = 0.8, g = 1.0, b = 0.9 })
    end
  end
  for _, sw in ipairs(def.secret_walls or {}) do
    if sw.flag == reward.opens_flag then
      for _, c in ipairs(sw.cells or {}) do
        add_effect("spark", c.x + 0.5, c.y + 0.5, { timer = 0.5, scale = 1.6, r = 0.8, g = 1.0, b = 0.9 })
      end
    end
  end
  show_banner(reward.banner or Dialogue.banners.secret_open)
end

local function light_brazier(bz)
  if brazier_is_lit(bz) then return false end
  if bz.flag and bz.flag ~= "" then
    set_flag(bz.flag)
  else
    mark_room_progress(state.room, "brazier." .. bz.id)
  end
  state.static_dirty = true
  play_sfx("sfx_brazier", 0.55)
  spawn_flash(bz.x, bz.y, 1.0, 0.7, 0.3, 1.4)
  log("brazier lit " .. bz.id)
  check_brazier_reward()
  return true
end

local function apply_breakable_drop(br)
  if br.drop == "heart" then
    if state.health < state.max_health then
      state.health = state.health + 1
      refresh_stats()
      play_sfx("sfx_pickup", 0.5)
      log("drop heart " .. tostring(state.health))
    end
  elseif br.drop == "flares" then
    if state.has_flares and state.flares < Rules.MAX_FLARES then
      state.flares = math.min(Rules.MAX_FLARES, state.flares + 2)
      refresh_stats()
      play_sfx("sfx_pickup", 0.5)
      log("drop flares " .. tostring(state.flares))
    end
  end
end

local function break_breakable(br)
  if has_room_progress(state.room, br.id) then return false end
  mark_room_progress(state.room, br.id)
  state.static_dirty = true
  play_sfx("sfx_break", 0.55)
  add_effect("puff", br.x, br.y - 0.35, { timer = 0.32, scale = 1.3 })
  log("breakable broken " .. br.id .. " " .. br.kind)
  apply_breakable_drop(br)
  return true
end

-- ---------------------------------------------------------------------------
-- Combat: sword combo, spin, projectiles, flares, enemies
-- ---------------------------------------------------------------------------

local function add_projectile(x, y, vx, vy, kind, friendly)
  state.projectiles[#state.projectiles + 1] = {
    x = x,
    y = y,
    vx = vx,
    vy = vy,
    kind = kind or "ember",
    friendly = friendly == true,
    life = 4.0,
  }
end

local function damage_boss(amount, source)
  local boss = state.boss
  if not boss then return false end
  local applied = false
  if boss.phase == 1 then
    if boss.stun > 0 then
      boss.hp = boss.hp - amount
      boss.flash = 0.2
      applied = true
      log("boss hit hp " .. tostring(boss.hp))
    else
      log(Dialogue.banners.boss_coat)
    end
  else
    if boss.expose > 0 then
      boss.hp = boss.hp - amount
      boss.flash = 0.2
      applied = true
      log("boss hit hp " .. tostring(boss.hp))
    else
      log(Dialogue.banners.boss_cocoon)
    end
  end
  if applied then
    add_effect("spark", boss.x, boss.y, { timer = 0.25, scale = 1.8, r = 1, g = 0.9, b = 0.6 })
    add_shake(0.1, 0.14)
  end
  if boss.hp <= 0 then
    state.boss = nil
    state.boss_hud_cache = ""
    set_flag("flag.boss_snuffer_defeated")
    state.projectiles = {}
    state.enemies = {}
    state.static_dirty = true
    log("boss defeated")
    play_sfx("sfx_boss_defeat", 0.8)
    play_sfx("sfx_victory", 0.65)
    add_shake(0.3, 0.45)
    add_effect("blast", boss.x, boss.y - 0.6, { timer = 0.5, scale = 3.2, r = 1.0, g = 0.8, b = 0.5 })
    show_banner("The Snuffer dissolves into drifting ash. The Everflame is free.", function()
      save_game_now()
    end)
    return true
  end
  if boss.phase == 1 and boss.hp <= Rules.BOSS_PHASE_TWO_HP then
    boss.phase = 2
    boss.state = "cocoon"
    boss.x = boss.home_x
    boss.y = boss.home_y
    boss.expose = 0.0
    boss.stun = 0.0
    boss.ring_timer = 1.35
    boss.ring_angle = 0.0
    boss.add_timer = 2.4
    boss.contact_cd = 0.8
    boss.hp = Rules.BOSS_PHASE_TWO_HP
    log("boss phase 2")
    play_sfx("sfx_alert", 0.5)
    add_shake(0.24, 0.4)
    add_effect("blast", boss.x, boss.y - 0.6, { timer = 0.42, scale = 2.8, r = 1.0, g = 0.5, b = 0.4 })
    show_banner(Dialogue.banners.boss_phase_two)
  end
  return applied
end

local function perform_attack_hit()
  state.attack_hit = true
  local step = state.attack_step or 1
  local damage = Rules.COMBO_DAMAGE[step] or 1
  local range = Rules.COMBO_RANGE[step] or Rules.ATTACK_RANGE
  local arc = Rules.COMBO_ARC[step] or Rules.ATTACK_HALF_ARC
  local min_dot = math.cos(arc)
  local hit_any = false
  local hit_enemy = false

  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then
      local dx = enemy.x - state.x
      local dy = enemy.y - state.y
      local distance = math.sqrt(dx * dx + dy * dy)
      if distance <= range and distance > 0.001 then
        local dot = (dx / distance) * state.fx + (dy / distance) * state.fy
        if dot >= min_dot then
          enemy.hp = enemy.hp - damage
          enemy.flash = 0.18
          local kb = (step >= 3) and 7.0 or 4.2
          enemy.kx = (dx / distance) * kb
          enemy.ky = (dy / distance) * kb
          hit_any = true
          hit_enemy = true
          add_effect("spark", enemy.x, enemy.y, { timer = 0.2, scale = 1.0, r = 1, g = 0.9, b = 0.6 })
          if enemy.hp <= 0 then
            enemy.alive = false
            log("enemy defeated " .. enemy.kind)
            add_effect("puff", enemy.x, enemy.y - 0.2, { timer = 0.34, scale = 1.3 })
          end
        end
      end
    end
  end

  if state.boss then
    local dx = state.boss.x - state.x
    local dy = state.boss.y - state.y
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= range + 1.1 and distance > 0.001 then
      local dot = (dx / distance) * state.fx + (dy / distance) * state.fy
      if dot >= min_dot - 0.1 then
        if damage_boss(damage) then
          hit_any = true
          hit_enemy = true
        end
      end
    end
  end

  for _, br in ipairs(state.breakables or {}) do
    if not has_room_progress(state.room, br.id) then
      local dx = br.x - state.x
      local dy = br.y - state.y
      local distance = math.sqrt(dx * dx + dy * dy)
      if distance <= range + 0.35 and distance > 0.001 then
        local dot = (dx / distance) * state.fx + (dy / distance) * state.fy
        if dot >= 0.1 then
          if break_breakable(br) then hit_any = true end
        end
      end
    end
  end

  if hit_any then
    log("attack hit")
    play_sfx("sfx_hit", 0.6)
    state.hitstop = math.max(state.hitstop, step >= 3 and 0.055 or 0.03)
    if step >= 3 then add_shake(0.12, 0.18) end
  end
end

local function start_attack()
  local step = 1
  if state.combo_step > 0 and state.combo_step < 3 and state.combo_timer > 0 then
    step = state.combo_step + 1
  end
  state.combo_timer = 0
  state.combo_step = step
  state.attack_step = step
  state.attack_timer = Rules.ATTACK_DURATION
  state.attack_cd = Rules.ATTACK_COOLDOWN
  state.attack_hit = false
  state.attack_anim_played = false
  state.guarding = false
  state.guard_time = 0
  state.guard_charged = false
  local sword_clip = state.facing == "left" and "attack_right" or ("attack_" .. state.facing)
  SpriteAnim.play(state.sword_anim, sword_clip, true)
  play_sfx("sfx_sword", step >= 3 and 0.62 or 0.5)
  local fx = state.fx
  local fy = state.fy
  local slash_scale = (step >= 3) and 2.7 or 2.15
  add_effect("slash", state.x + fx * 0.55, state.y - 0.35 + fy * 0.35, {
    timer = 0.17,
    scale = slash_scale,
    r = step >= 3 and 1.0 or 0.95,
    g = step >= 3 and 0.92 or 0.98,
    b = step >= 3 and 0.65 or 1.0,
    flip_x = state.facing == "left",
  })
  log("attack step " .. tostring(step))
end

local function start_spin()
  state.spin_timer = Rules.SPIN_DURATION
  state.spin_hit = false
  state.attack_timer = 0
  state.attack_cd = 0.5
  state.guarding = false
  state.guard_time = 0
  state.guard_charged = false
  state.attack_anim_played = false
  local sword_clip = state.facing == "left" and "attack_right" or ("attack_" .. state.facing)
  SpriteAnim.play(state.sword_anim, sword_clip, true)
  play_sfx("sfx_spin", 0.65)
  add_effect("spin", state.x, state.y - 0.15, { timer = 0.32, scale = 2.9, r = 1.0, g = 0.95, b = 0.72 })
  log("spin attack")
end

local function perform_spin_hit()
  state.spin_hit = true
  local hit_any = false
  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then
      local dx = enemy.x - state.x
      local dy = enemy.y - state.y
      local distance = math.sqrt(dx * dx + dy * dy)
      if distance <= Rules.SPIN_RADIUS then
        enemy.hp = enemy.hp - Rules.SPIN_DAMAGE
        enemy.flash = 0.2
        if distance > 0.001 then
          enemy.kx = (dx / distance) * 8.0
          enemy.ky = (dy / distance) * 8.0
        end
        add_effect("spark", enemy.x, enemy.y, { timer = 0.22, scale = 1.1, r = 1, g = 0.9, b = 0.6 })
        hit_any = true
        if enemy.hp <= 0 then
          enemy.alive = false
          log("enemy defeated " .. enemy.kind)
          add_effect("puff", enemy.x, enemy.y - 0.2, { timer = 0.34, scale = 1.3 })
        end
      end
    end
  end
  if state.boss then
    local dx = state.boss.x - state.x
    local dy = state.boss.y - state.y
    if dx * dx + dy * dy <= (Rules.SPIN_RADIUS + 1.2) * (Rules.SPIN_RADIUS + 1.2) then
      if damage_boss(Rules.SPIN_DAMAGE) then hit_any = true end
    end
  end
  for _, br in ipairs(state.breakables or {}) do
    if not has_room_progress(state.room, br.id) then
      local dx = br.x - state.x
      local dy = br.y - state.y
      if dx * dx + dy * dy <= (Rules.SPIN_RADIUS + 0.3) * (Rules.SPIN_RADIUS + 0.3) then
        if break_breakable(br) then hit_any = true end
      end
    end
  end
  if hit_any then
    play_sfx("sfx_hit", 0.7)
    state.hitstop = math.max(state.hitstop, 0.06)
    add_shake(0.16, 0.22)
    log("spin hit")
  end
end

local function open_crack_group(crack)
  local def = room_def()
  if not def then return end
  if has_flag(crack.flag) then return end
  set_flag(crack.flag)
  state.static_dirty = true
  play_sfx("sfx_break", 0.7)
  add_shake(0.2, 0.28)
  local any_banner = false
  for _, c in ipairs(def.cracks or {}) do
    if c.flag == crack.flag then
      add_effect("puff", c.x, c.y, { timer = 0.4, scale = 1.8, r = 0.9, g = 0.85, b = 0.75 })
      if c.hint then any_banner = true end
    end
  end
  log("cracked wall opened " .. tostring(crack.group))
  if any_banner then
    show_banner(Dialogue.banners.crack_open)
  end
end

local function flare_explode(flare)
  local x, y = flare.x, flare.y
  log("flare explode")
  play_sfx("sfx_flare_explode", 0.7)
  add_shake(0.28, 0.3)
  state.hitstop = math.max(state.hitstop, 0.035)
  add_effect("blast", x, y - 0.4, { timer = 0.4, scale = 1.9 })

  -- Chain-detonate nearby active flares.
  for _, other in ipairs(state.active_flares) do
    if other ~= flare and other.fuse > 0.09 then
      local dx = other.x - x
      local dy = other.y - y
      if dx * dx + dy * dy <= Rules.FLARE_CHAIN_RADIUS * Rules.FLARE_CHAIN_RADIUS then
        other.fuse = 0.07
        log("flare chain")
      end
    end
  end

  -- Breakables.
  for _, br in ipairs(state.breakables or {}) do
    if not has_room_progress(state.room, br.id) then
      local dx = br.x - x
      local dy = br.y - y
      if dx * dx + dy * dy <= (Rules.FLARE_RADIUS + 0.25) * (Rules.FLARE_RADIUS + 0.25) then
        break_breakable(br)
      end
    end
  end

  -- Cracked walls.
  for _, crack in ipairs(state.cracks or {}) do
    if not has_flag(crack.flag) then
      local dx = crack.x - x
      local dy = crack.y - y
      if dx * dx + dy * dy <= (Rules.FLARE_RADIUS + 0.35) * (Rules.FLARE_RADIUS + 0.35) then
        open_crack_group(crack)
      end
    end
  end

  -- Braziers.
  for _, bz in ipairs(state.braziers or {}) do
    if not brazier_is_lit(bz) then
      local dx = bz.x - x
      local dy = bz.y - y
      if dx * dx + dy * dy <= (Rules.FLARE_RADIUS + 0.35) * (Rules.FLARE_RADIUS + 0.35) then
        light_brazier(bz)
      end
    end
  end

  -- Enemies and boss.
  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then
      local dx = enemy.x - x
      local dy = enemy.y - y
      if dx * dx + dy * dy <= Rules.FLARE_RADIUS * Rules.FLARE_RADIUS then
        enemy.hp = enemy.hp - 2
        enemy.flash = 0.22
        if enemy.hp <= 0 then
          enemy.alive = false
          log("enemy defeated " .. enemy.kind)
          add_effect("puff", enemy.x, enemy.y - 0.2, { timer = 0.34, scale = 1.3 })
        end
      end
    end
  end
  if state.boss then
    local dx = state.boss.x - x
    local dy = state.boss.y - y
    local radius = (state.boss.phase == 2 and 3.6 or 3.0)
    if dx * dx + dy * dy <= radius * radius then
      state.boss.stun = Rules.BOSS_STUN_TIME
      state.boss.expose = Rules.BOSS_STUN_TIME
      state.boss.state = "landed"
      state.boss.timer = Rules.BOSS_LAND_TIME
      state.boss.vx = 0
      state.boss.vy = 0
      state.boss.flash = 0.25
      add_effect("spark", state.boss.x, state.boss.y, { timer = 0.32, scale = 2.0, r = 1, g = 0.85, b = 0.5 })
      log("boss flare hit hp " .. tostring(state.boss.hp))
    end
  end

  -- Player self-damage.
  local dx = state.x - x
  local dy = state.y - y
  if dx * dx + dy * dy <= Rules.FLARE_SELF_RADIUS * Rules.FLARE_SELF_RADIUS then
    damage_player(1, x, y)
  end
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
  local fx, fy = state.fx, state.fy
  local sx = state.x + fx * Rules.FLARE_TOSS_OFFSET
  local sy = state.y + fy * Rules.FLARE_TOSS_OFFSET
  if collides_at(sx, sy) then sx, sy = state.x, state.y end
  state.active_flares[#state.active_flares + 1] = {
    x = sx,
    y = sy,
    vx = fx * Rules.FLARE_TOSS_SPEED,
    vy = fy * Rules.FLARE_TOSS_SPEED,
    fuse = Rules.FLARE_FUSE,
  }
  play_sfx("sfx_flare_toss", 0.55)
  refresh_stats()
  log("flare placed " .. tostring(state.flares))
end

local function update_flares(dt)
  local def = room_def()
  local kept = {}
  for _, flare in ipairs(state.active_flares) do
    -- Tossed slide with wall bounces and friction.
    local nx = flare.x + flare.vx * dt
    if collides_at(nx, flare.y) then
      flare.vx = -flare.vx * Rules.FLARE_BOUNCE
      play_sfx("sfx_flare_bounce", 0.35)
    else
      flare.x = nx
    end
    local ny = flare.y + flare.vy * dt
    if collides_at(flare.x, ny) then
      flare.vy = -flare.vy * Rules.FLARE_BOUNCE
      play_sfx("sfx_flare_bounce", 0.35)
    else
      flare.y = ny
    end
    local decay = math.max(0.0, 1.0 - Rules.FLARE_FRICTION * dt)
    flare.vx = flare.vx * decay
    flare.vy = flare.vy * decay
    if math.abs(flare.vx) < 0.25 then flare.vx = 0 end
    if math.abs(flare.vy) < 0.25 then flare.vy = 0 end
    if def then
      flare.x = clamp(flare.x, 0.2, def.width - 0.2)
      flare.y = clamp(flare.y, 0.2, def.height - 0.2)
    end
    flare.fuse = flare.fuse - dt
    if flare.fuse <= 0 then
      flare_explode(flare)
    else
      kept[#kept + 1] = flare
    end
  end
  state.active_flares = kept
end

local function update_projectiles(dt)
  local kept = {}
  local def = room_def()
  for _, projectile in ipairs(state.projectiles) do
    local nx = projectile.x + projectile.vx * dt
    local ny = projectile.y + projectile.vy * dt
    projectile.x, projectile.y = nx, ny
    projectile.life = projectile.life - dt
    local remove = false
    if projectile.life <= 0 or not def then
      remove = true
    else
      local tx = math.floor(nx)
      local ty = math.floor(ny)
      if nx < 0 or ny < 0 or nx >= def.width or ny >= def.height then
        remove = true
      elseif Collision.solid(def.grid, tx, ty, extra_blocked_fn()) then
        remove = true
        add_effect("spark", nx, ny, { timer = 0.18, scale = 0.8, r = 1, g = 0.7, b = 0.4 })
      end
    end
    if not remove and projectile.friendly then
      for _, enemy in ipairs(state.enemies) do
        if enemy.alive then
          local dx = enemy.x - nx
          local dy = enemy.y - ny
          if dx * dx + dy * dy <= 0.62 * 0.62 then
            enemy.hp = enemy.hp - 2
            enemy.flash = 0.2
            add_effect("spark", nx, ny, { timer = 0.2, scale = 1.0, r = 1, g = 0.95, b = 0.7 })
            play_sfx("sfx_hit", 0.55)
            if enemy.hp <= 0 then
              enemy.alive = false
              log("enemy defeated " .. enemy.kind)
              add_effect("puff", enemy.x, enemy.y - 0.2, { timer = 0.34, scale = 1.3 })
            end
            remove = true
            break
          end
        end
      end
      if not remove and state.boss then
        local dx = state.boss.x - nx
        local dy = state.boss.y - ny
        if dx * dx + dy * dy <= 1.45 * 1.45 then
          damage_boss(2)
          add_effect("spark", nx, ny, { timer = 0.2, scale = 1.2, r = 1, g = 0.95, b = 0.7 })
          remove = true
        end
      end
    elseif not remove then
      local dx = state.x - nx
      local dy = state.y - ny
      if dx * dx + dy * dy <= 0.52 * 0.52 then
        local res = try_shield(nx, ny, true)
        if res == "parry" and projectile.kind == "ember" then
          -- Reflect the ember back at the enemies.
          projectile.friendly = true
          projectile.vx = -projectile.vx * 1.75
          projectile.vy = -projectile.vy * 1.75
          projectile.life = 3.0
          projectile.x = nx - (dx / 0.52) * 0.0
          log("ember reflected")
        elseif res == "block" then
          remove = true
        else
          if state.invuln <= 0 then
            damage_player(1, nx, ny)
          end
          remove = true
        end
      end
    end
    if not remove then kept[#kept + 1] = projectile end
  end
  state.projectiles = kept
end

local function update_enemies(dt)
  local def = room_def()
  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then
      enemy.flash = math.max(0, enemy.flash - dt)
      enemy.cooldown = math.max(0, enemy.cooldown - dt)
      local was_telegraphing = enemy.telegraph > 0 and enemy.stun <= 0
      enemy.telegraph = math.max(0, enemy.telegraph - dt)
      -- Knockback movement/decay.
      if math.abs(enemy.kx) > 0.01 or math.abs(enemy.ky) > 0.01 then
        enemy.x, enemy.y = move_actor(enemy.x, enemy.y, enemy.kx * dt, enemy.ky * dt, 0.26, 0.22, extra_blocked_fn())
        local decay = math.max(0.0, 1.0 - 10.0 * dt)
        enemy.kx = enemy.kx * decay
        enemy.ky = enemy.ky * decay
      end
      if enemy.stun > 0 then
        enemy.stun = math.max(0, enemy.stun - dt)
        if enemy.state == "recover" then enemy.timer = enemy.stun end
      else
        local dx = state.x - enemy.x
        local dy = state.y - enemy.y
        local distance = math.sqrt(dx * dx + dy * dy)
        if enemy.kind == "crawler" then
          local st = enemy.state or "approach"
          if st == "approach" then
            if distance < Rules.CRAWLER_NOTICE and distance > 0.78 then
              local nx, ny = dx / distance, dy / distance
              local move = Rules.CRAWLER_SPEED * dt
              enemy.x, enemy.y = move_actor(enemy.x, enemy.y, nx * move, ny * move, 0.26, 0.22, extra_blocked_fn())
            end
            if distance < Rules.CRAWLER_LUNGE_RANGE and distance > 0.001 and enemy.cooldown <= 0 then
              enemy.state = "windup"
              enemy.timer = Rules.CRAWLER_WINDUP
              enemy.aim_x = dx / distance
              enemy.aim_y = dy / distance
            elseif distance < 0.8 and enemy.cooldown <= 0 then
              damage_player(1, enemy.x, enemy.y)
              enemy.cooldown = 0.9
            end
          elseif st == "windup" then
            enemy.timer = enemy.timer - dt
            if enemy.timer <= 0 then
              enemy.state = "lunge"
              enemy.timer = Rules.CRAWLER_LUNGE_TIME
              enemy.vx = enemy.aim_x * Rules.CRAWLER_LUNGE_SPEED
              enemy.vy = enemy.aim_y * Rules.CRAWLER_LUNGE_SPEED
            end
          elseif st == "lunge" then
            enemy.x, enemy.y = move_actor(enemy.x, enemy.y, enemy.vx * dt, enemy.vy * dt, 0.26, 0.22, extra_blocked_fn())
            if distance < 0.85 then
              local before = state.health
              damage_player(1, enemy.x, enemy.y)
              if state.health < before then enemy.timer = 0 end
            end
            enemy.timer = enemy.timer - dt
            if enemy.timer <= 0 then
              enemy.state = "recover"
              enemy.timer = Rules.CRAWLER_RECOVER
              enemy.cooldown = Rules.CRAWLER_RECOVER
            end
          else -- recover
            enemy.timer = enemy.timer - dt
            if enemy.timer <= 0 then
              enemy.state = "approach"
              enemy.cooldown = 0.15
            end
          end
        elseif enemy.kind == "wisp" then
          if distance < 7.5 and distance > 0.001 then
            local nx, ny = dx / distance, dy / distance
            local drift = 0.0
            if distance < 3.2 then drift = -1 elseif distance > 4.8 then drift = 1 end
            if drift ~= 0 then
              enemy.x, enemy.y = move_actor(enemy.x, enemy.y, nx * drift * Rules.WISP_SPEED * dt, ny * drift * Rules.WISP_SPEED * dt, 0.24, 0.24, extra_blocked_fn())
            end
            if was_telegraphing then
              if enemy.telegraph <= 0 then
                local speed = Rules.WISP_SHOT_SPEED
                add_projectile(enemy.x, enemy.y, enemy.aim_x * speed, enemy.aim_y * speed, "ember", false)
                enemy.cooldown = Rules.WISP_COOLDOWN
              end
            elseif enemy.cooldown <= 0 and enemy.telegraph <= 0 then
              enemy.telegraph = Rules.WISP_TELEGRAPH
              enemy.aim_x = nx
              enemy.aim_y = ny
              play_sfx("sfx_alert", 0.22)
              add_effect("aim", enemy.x + nx * 0.9, enemy.y + ny * 0.9, {
                timer = Rules.WISP_TELEGRAPH,
                scale = 0.45,
                r = 1.0,
                g = 0.55,
                b = 0.3,
                vx = nx * 1.2,
                vy = ny * 1.2,
              })
            end
          end
        end
      end
    end
  end
  local alive = {}
  for _, enemy in ipairs(state.enemies) do
    if enemy.alive then alive[#alive + 1] = enemy end
  end
  state.enemies = alive
end

local function boss_in_bounds(x, y)
  local def = room_def()
  if not def then return false end
  if x < 4.4 or x > def.width - 4.4 or y < 3.5 or y > def.height - 3.5 then return false end
  return not Collision.solid(def.grid, math.floor(x), math.floor(y), extra_blocked_fn())
end

local function boss_move(dx, dy)
  local boss = state.boss
  if not boss then return end
  local nx = boss.x + dx
  if boss_in_bounds(nx, boss.y) then boss.x = nx end
  local ny = boss.y + dy
  if boss_in_bounds(boss.x, ny) then boss.y = ny end
end

local function update_boss(dt)
  local boss = state.boss
  if not boss then return end
  boss.time = boss.time + dt
  boss.flash = math.max(0, boss.flash - dt)
  boss.contact_cd = math.max(0, boss.contact_cd - dt)
  if boss.stun > 0 then boss.stun = math.max(0, boss.stun - dt) end
  if boss.expose > 0 then boss.expose = math.max(0, boss.expose - dt) end
  local dx = state.x - boss.x
  local dy = state.y - boss.y
  local distance = math.sqrt(dx * dx + dy * dy)
  if boss.phase == 1 then
    local st = boss.state
    if st == "air" then
      boss.timer = boss.timer - dt
      -- Gentle hover drift while circling the arena centre.
      local hx = boss.home_x + math.sin(boss.time * 1.3) * 1.2
      local hy = boss.home_y + math.cos(boss.time * 1.1) * 0.7
      boss.x = boss.x + (hx - boss.x) * math.min(1, dt * 2.0)
      boss.y = boss.y + (hy - boss.y) * math.min(1, dt * 2.0)
      if boss.timer <= 0 then
        boss.state = "windup"
        boss.timer = Rules.BOSS_WINDUP_TIME
        if distance > 0.001 then
          boss.wind_x = dx / distance
          boss.wind_y = dy / distance
        end
        play_sfx("sfx_alert", 0.35)
      end
    elseif st == "windup" then
      boss.timer = boss.timer - dt
      if boss.timer <= 0 then
        boss.state = "swoop"
        boss.timer = Rules.BOSS_SWOOP_TIME
        boss.vx = boss.wind_x * Rules.BOSS_SWOOP_SPEED
        boss.vy = boss.wind_y * Rules.BOSS_SWOOP_SPEED
      end
    elseif st == "swoop" then
      boss_move(boss.vx * dt, boss.vy * dt)
      if distance < 1.15 and boss.contact_cd <= 0 then
        damage_player(1, boss.x, boss.y)
        boss.contact_cd = 0.7
      end
      boss.timer = boss.timer - dt
      if boss.timer <= 0 then
        boss.state = "landed"
        boss.timer = Rules.BOSS_LAND_TIME
        boss.vx = 0
        boss.vy = 0
        add_shake(0.1, 0.18)
        add_effect("puff", boss.x, boss.y - 0.4, { timer = 0.34, scale = 2.2 })
      end
    else -- landed / stunned
      if distance < 1.1 and boss.contact_cd <= 0 and boss.stun <= 0 then
        damage_player(1, boss.x, boss.y)
        boss.contact_cd = 0.9
      end
      if boss.stun <= 0 then
        boss.timer = boss.timer - dt
        if boss.timer <= 0 then
          boss.state = "air"
          boss.timer = Rules.BOSS_AIR_TIME
          boss.expose = 0
        end
      else
        boss.state = "landed"
        boss.timer = math.max(boss.timer, 0.2)
      end
    end
  else
    -- Phase 2: rooted ash cocoon at the arena centre, ember rings + Cinder Wisps.
    boss.x = boss.home_x
    boss.y = boss.home_y
    if boss.expose > 0 then boss.state = "landed" else boss.state = "cocoon" end
    boss.ring_timer = boss.ring_timer - dt
    if boss.ring_timer <= 0 then
      boss.ring_timer = 1.9
      boss.ring_angle = boss.ring_angle + 0.45
      for index = 0, Rules.BOSS_EMBER_COUNT - 1 do
        local angle = index * (math.pi * 2 / Rules.BOSS_EMBER_COUNT) + boss.ring_angle
        add_projectile(boss.x, boss.y, math.cos(angle) * Rules.BOSS_EMBER_SPEED, math.sin(angle) * Rules.BOSS_EMBER_SPEED, "ember", false)
      end
      play_sfx("sfx_alert", 0.28)
    end
    boss.add_timer = boss.add_timer - dt
    if boss.add_timer <= 0 then
      boss.add_timer = 4.8
      local adds = 0
      for _, enemy in ipairs(state.enemies) do
        if enemy.kind == "wisp" and enemy.alive then adds = adds + 1 end
      end
      if adds < 2 then
        local def = room_def()
        local sx = (adds == 0) and (boss.home_x - 3.5) or (boss.home_x + 3.5)
        local sy = boss.home_y + 1.5
        if def then
          sx = clamp(sx, 2.5, def.width - 2.5)
          sy = clamp(sy, 2.5, def.height - 2.5)
        end
        state.enemies[#state.enemies + 1] = {
          kind = "wisp", x = sx, y = sy, home_x = sx, home_y = sy,
          hp = Rules.WISP_HP, max_hp = Rules.WISP_HP, alive = true,
          state = "approach", timer = 0.0, cooldown = 1.1, telegraph = 0.0,
          aim_x = 0.0, aim_y = 0.0, vx = 0.0, vy = 0.0, kx = 0.0, ky = 0.0, stun = 0.0, flash = 0.0,
        }
        add_effect("puff", sx, sy - 0.3, { timer = 0.34, scale = 1.4, r = 0.8, g = 0.4, b = 0.3 })
        log("boss add wisp")
      end
    end
    if distance < 1.25 and boss.contact_cd <= 0 and boss.expose <= 0 then
      damage_player(1, boss.x, boss.y)
      boss.contact_cd = 1.0
    end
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
      local active = true
      if pickup.requires_flag and not has_flag(pickup.requires_flag) then active = false end
      if pickup.kind == "everflame" and state.boss ~= nil then active = false end
      if active then
        local dx = pickup.x - state.x
        local dy = pickup.y - state.y
        if dx * dx + dy * dy <= Rules.HEART_PICKUP_RADIUS * Rules.HEART_PICKUP_RADIUS then
          collect_pickup(pickup)
        end
      end
    end
  end
end

local function nearest_target()
  local def = room_def()
  if not def then return nil, nil, nil end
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
  for _, bz in ipairs(state.braziers or {}) do
    if not brazier_is_lit(bz) then consider("brazier", bz) end
  end
  return best_kind, best_obj, best_dist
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
    spawn_flash(state.x, state.y, 0.9, 1.0, 0.7, 1.4)
  end
  local grants_shield = entry.gives_shield and not has_flag(entry.sets_flag)
  show_message(pages, function()
    if grants_shield then
      state.has_shield = true
      set_flag(entry.sets_flag)
      log("shield granted")
      play_sfx("sfx_pickup", 0.6)
      show_banner(entry.banner_pages or Dialogue.banners.shield)
    end
  end, entry.name)
end

local function try_interact()
  local def = room_def()
  if not def then return end
  local best_kind, best_obj = nearest_target()
  if not best_kind then
    -- Near the cracked wall in the Flare Vault, explain the obstacle.
    if def.crack_hint then
      for _, crack in ipairs(def.cracks or {}) do
        if crack.hint and not has_flag(crack.flag) then
          local dx = crack.x - state.x
          local dy = crack.y - state.y
          if dx * dx + dy * dy <= 2.6 * 2.6 then
            show_banner(Dialogue.banners.crack_hint)
            return
          end
        end
      end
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
    play_sfx("sfx_pickup", 0.5)
    show_banner(Dialogue.banners.rack)
  elseif best_kind == "brazier" then
    if state.has_flares and state.flares > 0 then
      show_banner("Hold Q/ITEM away from the brazier to toss a flare into it.")
    else
      show_banner("A cold brazier. A Signal Flare blast would wake it.")
    end
  end
end

local function try_doors()
  local def = room_def()
  if not def or state.transition > 0 or state.pending_room then return end
  for _, door in ipairs(def.doors or {}) do
    if Rules.door_triggered(def, door.dir, state.x, state.y) then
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
          play_sfx("sfx_menu", 0.5)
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
      state.guarding = false
      state.touch_attack_hold = false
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

-- ---------------------------------------------------------------------------
-- Input / dialogue helpers
-- ---------------------------------------------------------------------------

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

-- ---------------------------------------------------------------------------
-- Play update
-- ---------------------------------------------------------------------------

local function play_hero_clip(name, loop, force)
  if not refs.player then return end
  if not force and state.hero_clip == name then return end
  if loomis.play_animation(refs.player, "hero_" .. name, loop) then
    state.hero_clip = name
  end
end

local function update_play(dt)
  state.time = state.time + dt
  if state.hitstop > 0 then
    state.hitstop = math.max(0, state.hitstop - dt)
    update_camera(dt)
    refresh_boss_panel()
    return
  end
  state.play_time = state.play_time + dt
  state.attack_cd = math.max(0, state.attack_cd - dt)
  state.invuln = math.max(0, state.invuln - dt)
  state.shield_flash = math.max(0, state.shield_flash - dt)
  state.parry_flash = math.max(0, state.parry_flash - dt)
  if state.transition > 0 then
    state.transition = math.max(0, state.transition - dt)
  end

  local def = room_def()
  local w = def and def.width or 20
  local h = def and def.height or 12

  local mx = (loomis.action_axis("move_left", "move_right") or 0) + (state.joy_x or 0)
  local my = (loomis.action_axis("move_up", "move_down") or 0) + (state.joy_y or 0)
  local length = math.sqrt(mx * mx + my * my)
  if length > 1 then mx, my = mx / length, my / length end
  state.moving = length > 0.1
  if state.moving then
    if math.abs(mx) > math.abs(my) then
      state.facing = mx > 0 and "right" or "left"
      state.fx, state.fy = (mx > 0 and 1 or -1), 0
    else
      state.facing = my > 0 and "up" or "down"
      state.fx, state.fy = 0, (my > 0 and 1 or -1)
    end
    state.walk_toggle = state.walk_toggle + dt * 9
  else
    local fv = FACING_VEC[state.facing]
    state.fx, state.fy = fv[1], fv[2]
  end

  local touch_use, touch_interact, touch_item, touch_pause = consume_touch()
  local use_held = loomis.action_held("shoot") or state.touch_attack_hold
  local use_edge = (use_held and not state.prev_use_held) or touch_use
  local can_act = state.transition <= 0

  -- Guard release after a full charge triggers the spin finisher.
  if state.guarding and state.guard_charged and not use_held and can_act and state.attack_timer <= 0 and state.spin_timer <= 0 then
    start_spin()
  end

  if use_edge and can_act and state.attack_cd <= 0 and state.attack_timer <= 0 and state.spin_timer <= 0 then
    start_attack()
  end

  -- Guard state: hold Attack while the shield is equipped and no swing is active.
  local want_guard = state.has_shield and use_held and not use_edge and state.attack_timer <= 0 and state.spin_timer <= 0 and can_act
  if want_guard then
    if not state.guarding then
      state.guarding = true
      state.guard_time = 0.0
      state.guard_charged = false
    end
    state.guard_time = state.guard_time + dt
    if state.guard_time >= Rules.SPIN_CHARGE_TIME then
      if not state.guard_charged then
        log("guard charged")
        spawn_flash(state.x, state.y - 0.3, 1.0, 0.9, 0.5, 1.2)
      end
      state.guard_charged = true
    end
  else
    state.guarding = false
    state.guard_time = 0.0
    state.guard_charged = false
  end
  -- Holding after an attack ends should raise the guard: allow a held press that began as
  -- an attack to transition into guarding once the swing completes.
  if state.has_shield and use_held and state.attack_timer <= 0 and state.spin_timer <= 0 and can_act and not state.guarding then
    state.guarding = true
    state.guard_time = 0.0
    state.guard_charged = false
  end
  state.prev_use_held = use_held

  if state.attack_timer > 0 then
    state.attack_timer = state.attack_timer - dt
    local elapsed = Rules.ATTACK_DURATION - state.attack_timer
    if not state.attack_hit and elapsed >= Rules.ATTACK_HIT_START and elapsed <= Rules.ATTACK_HIT_END then
      perform_attack_hit()
    end
    if state.attack_timer <= 0 then
      state.attack_timer = 0
      state.combo_timer = Rules.COMBO_WINDOW
    end
  elseif state.combo_timer > 0 then
    state.combo_timer = state.combo_timer - dt
    if state.combo_timer <= 0 then
      state.combo_timer = 0
      state.combo_step = 0
    end
  end

  if state.spin_timer > 0 then
    state.spin_timer = state.spin_timer - dt
    if not state.spin_hit and state.spin_timer <= Rules.SPIN_DURATION - 0.05 then
      perform_spin_hit()
    end
    if state.spin_timer <= 0 then
      state.spin_timer = 0
      state.attack_cd = math.max(state.attack_cd, 0.12)
    end
  end

  local speed = Rules.MOVE_SPEED
  if state.attack_timer > 0 then
    speed = speed * 0.45
  elseif state.spin_timer > 0 then
    speed = speed * 0.65
  elseif state.guarding then
    speed = speed * 0.55
  end
  local move_x = mx * speed + state.knock_x
  local move_y = my * speed + state.knock_y
  if state.transition > 0 then move_x, move_y = state.knock_x, state.knock_y end
  local old_x, old_y = state.x, state.y
  state.x, state.y = move_actor(state.x, state.y, move_x * dt, move_y * dt, Rules.PLAYER_HALF_W, Rules.PLAYER_HALF_H, extra_blocked_fn())
  state.x = clamp(state.x, 0.3, w - 0.3)
  state.y = clamp(state.y, 0.3, h - 0.3)
  if state.x == old_x then state.knock_x = 0 end
  if state.y == old_y then state.knock_y = 0 end
  state.knock_x = state.knock_x * math.max(0, 1 - Rules.KNOCKBACK_DECAY * dt)
  state.knock_y = state.knock_y * math.max(0, 1 - Rules.KNOCKBACK_DECAY * dt)

  local interact = loomis.action_held("use")
  local interact_edge = (interact and not prev_interact) or touch_interact
  if interact_edge and state.transition <= 0 and state.mode == "play" then
    try_interact()
  end
  prev_interact = interact

  local item = loomis.action_pressed("item") or touch_item
  if item and state.transition <= 0 and state.mode == "play" then
    use_flare()
  end

  local pause = loomis.action_pressed("pause") or touch_pause
  if pause then
    state.mode = "pause"
    state.guarding = false
    state.touch_attack_hold = false
    apply_ui()
    return
  end

  state.anim_dt = dt
  if state.attack_timer > 0 or state.spin_timer > 0 then
    local clip = "attack_" .. state.facing
    local sword_clip = state.facing == "left" and "attack_right" or clip
    if not state.attack_anim_played then
      play_hero_clip(clip, false, true)
      SpriteAnim.play(state.sword_anim, sword_clip, true)
      state.attack_anim_played = true
    else
      SpriteAnim.play(state.sword_anim, sword_clip, false)
    end
  else
    state.attack_anim_played = false
    local clip = "idle_" .. state.facing
    if state.moving then
      clip = "walk_" .. state.facing
    end
    play_hero_clip(clip, true, false)
  end

  if state.mode == "play" and state.transition <= 0 then
    update_enemies(dt)
    update_projectiles(dt)
    update_flares(dt)
    update_boss(dt)
    update_hazards(dt)
    collect_pickups()
    try_doors()
  end
  update_effects(dt)
  update_camera(dt)
  refresh_stats()
  refresh_boss_panel()
  refresh_visuals()
end

-- ---------------------------------------------------------------------------
-- Modal / title updates
-- ---------------------------------------------------------------------------

local function update_modal(dt)
  local touch_use, touch_interact, touch_item, touch_pause = consume_touch()
  _ = touch_use
  _ = touch_pause
  local interact = loomis.action_held("use")
  local interact_edge = (interact and not prev_interact) or touch_interact
  prev_interact = interact
  local item = loomis.action_pressed("item") or touch_item
  if state.transition > 0 then state.transition = math.max(0, state.transition - dt) end
  if state.shake_time > 0 then state.shake_time = math.max(0, state.shake_time - dt) end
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
  local interact = loomis.action_held("use")
  local interact_edge = (interact and not prev_interact) or touch_interact
  prev_interact = interact
  local item = loomis.action_pressed("item") or touch_item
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

-- ---------------------------------------------------------------------------
-- Visual refresh
-- ---------------------------------------------------------------------------

local function update_room_title(dt)
  if not refs.room_title then return end
  if state.room_title_time > 0 then
    state.room_title_time = math.max(0, state.room_title_time - dt)
    local t = state.room_title_time
    local alpha = math.min(1.0, t / 0.5) * math.min(1.0, (2.6 - t) / 0.35)
    set_text(refs.room_title, state.room_title or "")
    loomis.set_vector(refs.room_title, "ui.Text", "color", { 1.0, 0.92, 0.72, alpha })
    if state.room_title_time <= 0 then
      set_text(refs.room_title, "")
    end
  end
end

function refresh_visuals()
  if not state then return end
  local def = room_def()
  if state.static_dirty or state.pool_stale then
    rebuild_static()
  end

  -- Dynamic pool draw.
  local slot = state.static_slots + 1
  if def then
    local t = state.time
    -- Lit brazier flames.
    for index, bz in ipairs(state.braziers or {}) do
      if brazier_is_lit(bz) then
        local frame = math.floor(t * 9 + index) % 4
        slot = draw_obj(slot, "flame_" .. tostring(frame), bz.x, bz.y - 0.15, 1.05, 1.0, 0.95, 0.78, 1)
      end
    end
    -- Vent flames / warnings.
    for _, hz in ipairs(state.hazards or {}) do
      local timer = hz.timer
      local active = timer >= Rules.HAZARD_WARN and timer <= Rules.HAZARD_WARN + Rules.HAZARD_ACTIVE
      local warn = timer >= Rules.HAZARD_WARN - 0.22 and timer < Rules.HAZARD_WARN
      if active then
        local frame = math.floor(t * 16) % 4
        slot = draw_obj(slot, "flame_" .. tostring(frame), hz.x, hz.y - 0.75, 1.55, 1.0, 0.55, 0.35, 1)
      elseif warn then
        local pulse = 0.5 + 0.5 * math.sin(t * 30)
        slot = draw_obj(slot, "ember_0", hz.x, hz.y - 0.15, 0.55, 1.0, 0.8, 0.4, 0.55 + 0.35 * pulse)
      end
    end
    -- Enemies.
    for index, enemy in ipairs(state.enemies or {}) do
      if enemy.alive then
        local frame = math.floor(t * 6 + index) % 2
        local kind = (enemy.kind == "crawler" and "crawler_" or "wisp_") .. tostring(frame)
        local r, g, b, a = 1, 1, 1, 1
        if enemy.flash > 0 then
          r, g, b = 1.0, 1.0, 1.0
        elseif enemy.stun > 0 then
          r, g, b = 1.0, 0.9, 0.45
        elseif enemy.kind == "crawler" and enemy.state == "windup" then
          local pulse = 0.5 + 0.5 * math.sin(t * 36)
          r, g, b = 1.0, 0.55 + 0.25 * pulse, 0.35
        elseif enemy.kind == "crawler" and enemy.state == "lunge" then
          r, g, b = 1.0, 0.85, 0.65
        elseif enemy.kind == "crawler" and enemy.state == "recover" then
          r, g, b = 0.65, 0.62, 0.7
        elseif enemy.kind == "wisp" and enemy.telegraph > 0 then
          local pulse = 0.5 + 0.5 * math.sin(t * 34)
          r, g, b = 1.0, 0.65 + 0.3 * pulse, 0.35
        end
        slot = draw_obj(slot, kind, enemy.x, enemy.y - 0.5, 1.35, r, g, b, a)
      end
    end
    -- Enemy projectiles.
    for index, pr in ipairs(state.projectiles or {}) do
      local frame = math.floor(t * 12 + index) % 4
      if pr.friendly then
        slot = draw_obj(slot, "ember_" .. tostring(frame), pr.x, pr.y - 0.5, 1.25, 0.55, 0.9, 1.0, 1)
      else
        slot = draw_obj(slot, "ember_" .. tostring(frame), pr.x, pr.y - 0.5, 1.15, 1.0, 0.8, 0.55, 1)
      end
    end
    -- Active flares (blinking fuse).
    for _, flare in ipairs(state.active_flares or {}) do
      local rate = flare.fuse < 0.35 and 22 or 10
      local pulse = math.floor(flare.fuse * rate) % 2 == 0
      local scale = pulse and 1.0 or 0.82
      slot = draw_obj(slot, "flare", flare.x, flare.y - 0.4, scale, pulse and 1.0 or 0.85, pulse and 0.85 or 0.45, pulse and 0.4 or 0.3, 1)
    end
    -- Effects.
    for _, eff in ipairs(state.effects or {}) do
      local duration = eff.duration or 0.25
      local progress = 1.0 - math.max(0.0, eff.timer) / duration
      local frame = clamp(math.floor(progress * 4), 0, 3)
      local alpha = 1.0 - math.max(0.0, (progress - 0.65) / 0.35) * 0.7
      if eff.kind == "slash" then
        slot = draw_obj(slot, "slash_" .. tostring(frame), eff.x, eff.y, eff.scale, eff.r, eff.g, eff.b, alpha, eff.flip_x)
      elseif eff.kind == "spin" then
        slot = draw_obj(slot, "spin_" .. tostring(frame), eff.x, eff.y, eff.scale, eff.r, eff.g, eff.b, alpha)
      elseif eff.kind == "blast" then
        slot = draw_obj(slot, "blast_" .. tostring(frame), eff.x, eff.y, eff.scale, eff.r, eff.g, eff.b, alpha)
      elseif eff.kind == "puff" then
        slot = draw_obj(slot, "puff_" .. tostring(math.min(2, frame)), eff.x, eff.y, eff.scale, eff.r, eff.g, eff.b, alpha)
      elseif eff.kind == "spark" then
        local spark_frame = math.floor(progress * 2) % 2
        slot = draw_obj(slot, "spark_" .. tostring(spark_frame), eff.x, eff.y, eff.scale, eff.r, eff.g, eff.b, alpha)
      elseif eff.kind == "aim" then
        local scale = eff.scale * (0.7 + 0.3 * math.sin(progress * math.pi * 4))
        slot = draw_obj(slot, "ember_0", eff.x, eff.y, scale, eff.r, eff.g, eff.b, 0.75)
      end
    end
  end
  hide_dynamic_from(slot)
  state.dynamic_end = slot - 1
  last_pool_visible_end = state.dynamic_end

  -- Room presence: hide hero layers entirely on the title screen.
  local in_room = state.room ~= nil
  local anim_dt = state.anim_dt or 0
  state.anim_dt = 0
  if refs.player then
    local layer = in_room and 1 or 0
    loomis.set_field(refs.player, "render.Sprite", "layer_mask", layer)
    if in_room and state.hero_clip == nil then
      play_hero_clip("idle_" .. state.facing, true, true)
    end
    local bob = 0.0
    if state.mode == "title" then
      bob = 0.0
    end
    loomis.set_position2d(refs.player, state.x, state.y + bob)
    local flash = state.invuln > 0 and math.floor(state.invuln * 16) % 2 == 0
    if state.shield_flash > 0 then
      set_sprite_color(refs.player, 1.0, 0.95, 0.7, 1)
    elseif flash then
      set_sprite_color(refs.player, 1.0, 0.45, 0.45, 1)
    else
      set_sprite_color(refs.player, 1, 1, 1, 1)
    end
  end

  -- Sword overlay (visible only during attacks / spin).
  if refs.sword then
    local show_sword = in_room and (state.attack_timer > 0 or state.spin_timer > 0)
    loomis.set_field(refs.sword, "render.Sprite", "layer_mask", show_sword and 1 or 0)
    if show_sword then
      local cell
      if state.spin_timer > 0 then
        local sp = 1.0 - state.spin_timer / Rules.SPIN_DURATION
        cell = math.floor(sp * 16) % 16
      else
        cell = SpriteAnim.update(state.sword_anim, anim_dt)
        if not cell then cell = 0 end
      end
      local rect = SpriteAnim.uv_for_cell(cell, Animations.sword_columns, Animations.sword_rows)
      loomis.set_vector(refs.sword, "render.Sprite", "uv", rect)
      local off = Animations.sword_offsets[state.facing] or Animations.sword_offsets.down
      local flip = state.facing == "left"
      loomis.set_vector(refs.sword, "render.Transform2D", "scale", { flip and -1 or 1, 1 })
      if state.last_sword_flip ~= flip then
        state.last_sword_flip = flip
        log("sword flip " .. tostring(flip))
      end
      loomis.set_position2d(refs.sword, state.x + off[1], state.y + off[2])
      local step = state.attack_step or 1
      if step >= 3 then
        set_sprite_color(refs.sword, 1.0, 0.93, 0.7, 1)
      else
        set_sprite_color(refs.sword, 1, 1, 1, 1)
      end
    end
  end

  -- Shield overlay (visible while equipped during idle/walk/guard).
  if refs.shield then
    local show_shield = in_room and state.has_shield and state.attack_timer <= 0 and state.spin_timer <= 0
    loomis.set_field(refs.shield, "render.Sprite", "layer_mask", show_shield and 1 or 0)
    if show_shield then
      local cell = state.guarding and Animations.shield_block or Animations.shield_rest
      local rect = SpriteAnim.uv_for_cell(cell, Animations.shield_columns, Animations.shield_rows)
      loomis.set_vector(refs.shield, "render.Sprite", "uv", rect)
      local table_off = state.guarding and Animations.shield_block_offsets or Animations.shield_offsets
      local off = table_off[state.facing] or table_off.down
      loomis.set_position2d(refs.shield, state.x + off[1], state.y + off[2])
      if state.shield_flash > 0 then
        set_sprite_color(refs.shield, 1.0, 0.95, 0.6, 1)
      elseif state.guarding and state.guard_charged then
        local pulse = 0.75 + 0.25 * math.sin(state.time * 18)
        set_sprite_color(refs.shield, 1.0, 0.92, 0.6 + 0.2 * pulse, 1)
      elseif state.guarding then
        set_sprite_color(refs.shield, 0.86, 0.96, 1.0, 1)
      else
        set_sprite_color(refs.shield, 1, 1, 1, 1)
      end
    end
  end

  -- Dedicated boss sprite.
  if refs.boss then
    local boss = state.boss
    local show_boss = in_room and boss ~= nil
    loomis.set_field(refs.boss, "render.Sprite", "layer_mask", show_boss and 1 or 0)
    if show_boss then
      local cell = 0
      local r, g, b = 1, 1, 1
      if boss.phase == 2 then
        r, g, b = 1.0, 0.72, 0.78
      end
      if boss.state == "windup" then
        cell = 4
        local pulse = 0.5 + 0.5 * math.sin(boss.time * 34)
        r, g, b = 1.0, 0.75 + 0.2 * pulse, 0.65
      elseif boss.state == "swoop" then
        cell = 5 + math.floor(boss.time * 14) % 2
        r, g, b = 1.0, 0.9, 0.8
      elseif boss.state == "landed" or boss.stun > 0 or boss.expose > 0 then
        cell = 7
      else
        cell = math.floor(boss.time * 7) % 4
      end
      if boss.flash > 0 then r, g, b = 1.0, 1.0, 1.0 end
      if boss.stun > 0 or boss.expose > 0 then r, g, b = 1.0, 0.9, 0.5 end
      local rect = SpriteAnim.uv_for_cell(cell, 4, 2)
      loomis.set_vector(refs.boss, "render.Sprite", "uv", rect)
      loomis.set_position2d(refs.boss, boss.x, boss.y - 0.9)
      set_sprite_color(refs.boss, r, g, b, 1)
    end
  end

  refresh_boss_panel()
end

-- ---------------------------------------------------------------------------
-- Events / lifecycle
-- ---------------------------------------------------------------------------

local function handle_room_entered(entry)
  log("event room.entered " .. tostring(entry))
  room_entered(tostring(entry))
  refresh_visuals()
end

local function log_probe()
  if not state then return end
  log(string.format("probe cam=%.2f,%.2f camcell=%d,%d player=%.2f,%.2f",
    state.cam_x, state.cam_y, math.floor(state.cam_x + 0.5), math.floor(state.cam_y + 0.5), state.x, state.y))
  log(string.format("probe stats hp=%d max=%d flares=%d keys=%d", state.health, state.max_health, state.flares, state.keys))
  if state.boss then
    log(string.format("probe boss hp=%d phase=%d state=%s", state.boss.hp, state.boss.phase, tostring(state.boss.state)))
  else
    log("probe boss none")
  end
  if refs.sword then
    local scale = loomis.get_vector(refs.sword, "render.Transform2D", "scale")
    if scale then
      log(string.format("probe sword_scale=%.1f,%.1f shield_layer=%d sword_layer=%d",
        scale[1] or 0, scale[2] or 0,
        refs.shield and (loomis.get_field(refs.shield, "render.Sprite", "layer_mask") or 0) or 0,
        loomis.get_field(refs.sword, "render.Sprite", "layer_mask") or 0))
    end
  end
end

local function bind_events()
  loomis.on("ui.joystick", function(payload)
    local x, y = parse_axis_payload(payload)
    if state then
      state.joy_x = x
      state.joy_y = y
    end
    if refs.touch_joystick then
      loomis.set_field(refs.touch_joystick, "ui.Joystick", "x", x)
      loomis.set_field(refs.touch_joystick, "ui.Joystick", "y", y)
    end
    loomis.set_move_input(x, y)
  end)
  loomis.on("ui.press", function(entity)
    if not state then return end
    if entity == refs.touch_attack then
      state.touch_attack = true
      state.touch_attack_hold = true
    elseif entity == refs.touch_use then state.touch_interact = true
    elseif entity == refs.touch_item then state.touch_item = true
    elseif entity == refs.touch_pause then state.touch_pause = true
    end
  end)
  loomis.on("ui.release", function(entity)
    if not state then return end
    if entity == refs.touch_attack then state.touch_attack_hold = false end
  end)
  loomis.on("room.entered", function(entry)
    handle_room_entered(entry)
  end)
  loomis.on("room.failed", function(room)
    log("event room.failed " .. tostring(room))
    state.pending_room = nil
    state.transition = 0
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
    local moved = false
    for pair in string.gmatch(tostring(payload), "([^;]+)") do
      local key, value = string.match(pair, "^([^=]+)=(.+)$")
      if key == "health" then state.health = tonumber(value) or state.health
      elseif key == "max_health" then state.max_health = tonumber(value) or state.max_health
      elseif key == "flares" then state.flares = tonumber(value) or state.flares
      elseif key == "keys" then state.keys = tonumber(value) or state.keys
      elseif key == "has_flares" then state.has_flares = value == "true"
      elseif key == "has_shield" then state.has_shield = value == "true"
      elseif key == "x" then state.x = tonumber(value) or state.x; moved = true
      elseif key == "y" then state.y = tonumber(value) or state.y; moved = true
      elseif key == "fx" then state.fx = tonumber(value) or state.fx
      elseif key == "fy" then state.fy = tonumber(value) or state.fy
      elseif key == "facing" then
        if FACING_VEC[value] then
          state.facing = value
          state.fx, state.fy = FACING_VEC[value][1], FACING_VEC[value][2]
        end
      elseif key == "flag" then set_flag(value)
      end
    end
    if moved then
      local def = room_def()
      if def then
        state.x = clamp(state.x, 0.3, def.width - 0.3)
        state.y = clamp(state.y, 0.3, def.height - 0.3)
      end
    end
    refresh_stats()
    refresh_visuals()
    log("test set " .. tostring(payload))
  end)
  loomis.on("test.probe", function(payload)
    _ = payload
    if not state then return end
    state.probe_requested = true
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
  state.music_track = "music_title"
  play_music("music_title", 0.30, 0.2)
  refresh_visuals()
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
  update_room_title(dt)
  if state.mode == "title" then
    update_title()
  elseif state.mode == "play" then
    update_play(dt)
  elseif state.mode == "dialogue" or state.mode == "pause" or state.mode == "gameover" or state.mode == "ending" then
    update_modal(dt)
  end
  if state.probe_requested then
    state.probe_requested = false
    log_probe()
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
