-- Loomis Animal Hospital proof slice.
-- Ported from spacescape-places/animal-hospital `main.luau`, `actions.luau`, and `navigation.luau`.
-- Edit this file (or its required modules) by hand; save to hot reload while preserving state.

local Actions = require("actions")
local Navigation = require("navigation")

local WORLD_SCALE = 0.1
local ORIGIN_X, ORIGIN_Y, ORIGIN_Z = -290.9141, -56.4033, -25.3969
local TICKS_PER_SECOND = 30
local TICK = 1 / TICKS_PER_SECOND

local function wx(rx) return (rx - ORIGIN_X) * WORLD_SCALE end
local function wy(ry) return (ry - ORIGIN_Y) * WORLD_SCALE end
local function wz(rz) return (rz - ORIGIN_Z) * WORLD_SCALE end
local function yaw_quat(yaw)
  local h = yaw * 0.5
  return { 0, math.sin(h), 0, math.cos(h) }
end

local function x_quat(angle)
  local h = angle * 0.5
  return { math.sin(h), 0, 0, math.cos(h) }
end

local function quat_mul(a, b)
  local ax, ay, az, aw = a[1], a[2], a[3], a[4]
  local bx, by, bz, bw = b[1], b[2], b[3], b[4]
  return {
    aw * bx + ax * bw + ay * bz - az * by,
    aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw,
    aw * bw - ax * bx - ay * by - az * bz,
  }
end

local WAYPOINTS = Navigation.WAYPOINTS
local ROOM_PATHS = Navigation.ROOM_PATHS

local M = {}

local ROOMS = Navigation.ROOMS

local PATIENT_ENTRY = Navigation.PATIENT_ENTRY
local PATIENT_STEP = 0.3
local PATIENT_TURN_STEP = 0.1

local NAG_LINES = {
  [0] = "Hello!",
  [300] = "I am here for an appointment.",
  [600] = "",
  [900] = "Hello! Is anybody there?",
  [1200] = "",
  [1500] = "Hello Hello Hello!!! Does anybody work here!!!",
}

local ANOMALY_PROFILES = {
  {
    id = "mouth",
    weight = 1,
    photo_chance = 0.65,
    photo_text = "RECEPTION PHOTO: THE PATIENT CASTS TWO SHADOWS.",
    drain = 1,
    lines = {
      [0] = "Hello... it is cold inside my mouth.",
      [240] = "Do you like my new teeth?",
      [600] = "",
      [780] = "We have been waiting for a very long time.",
      [1140] = "Please do not take my picture.",
      [1500] = "Open the shutter. Let us in. Let us in.",
    },
  },
  {
    id = "watcher",
    weight = 1,
    photo_chance = 0.75,
    photo_text = "RECEPTION PHOTO: IT IS STARING AT THE CAMERA FROM THE WRONG ANGLE.",
    drain = 2,
    lines = {
      [0] = "I can see you from here.",
      [300] = "Do not turn your back on me.",
      [600] = "",
      [780] = "I know where you are standing.",
      [1140] = "Why are you moving away?",
      [1500] = "Look at me. Look at me.",
    },
  },
  {
    id = "stretcher",
    weight = 1,
    photo_chance = 0.75,
    photo_text = "RECEPTION PHOTO: THE PATIENT IS MUCH TALLER IN THE PHOTOGRAPH.",
    drain = 1,
    lines = {
      [0] = "I am not tall enough yet.",
      [300] = "Do you have a taller chair?",
      [600] = "",
      [780] = "My bones feel too short.",
      [1140] = "Let me stretch for a moment.",
      [1500] = "I can almost reach the ceiling.",
    },
  },
  {
    id = "mimic",
    weight = 0.8,
    min_shift = 3,
    photo_chance = 0.8,
    photo_text = "RECEPTION PHOTO: THE FACE DOES NOT MATCH THE PATIENT.",
    drain = 2,
    lines = {
      [0] = "Do I look familiar to you?",
      [300] = "I borrowed this face for the night.",
      [600] = "",
      [780] = "You blinked. I changed.",
      [1140] = "Please do not look too closely.",
      [1500] = "I can wear your face too.",
    },
  },
  {
    id = "extra_limb",
    weight = 1,
    min_shift = 2,
    photo_chance = 0.75,
    photo_text = "RECEPTION PHOTO: THE PATIENT HAS AN EXTRA LIMB.",
    drain = 1,
    lines = {
      [0] = "I brought an extra hand.",
      [300] = "It has a mind of its own.",
      [600] = "",
      [780] = "Do not stare at the arm.",
      [1140] = "It keeps reaching for you.",
      [1500] = "Hold still. It wants to say hello.",
    },
  },
}

local MESH_CACHE = {}
local WHITE_TINT = { 1, 1, 1, 1 }

local function mesh(name)
  local handle = MESH_CACHE[name]
  if handle == nil then
    handle = loomis.mesh(name)
    MESH_CACHE[name] = handle
  end
  if handle == 0 then error("missing mesh asset: " .. tostring(name)) end
  return handle
end

local function spawn_mesh(mesh_name, x, y, z, scale, yaw)
  local entity = loomis.spawn()
  if entity == 0 then error("entity spawn failed") end
  if not loomis.insert(entity, "render.Transform3D") then error("insert Transform3D failed") end
  if not loomis.insert(entity, "render.Scale3D") then error("insert Scale3D failed") end
  if not loomis.insert(entity, "render.MeshInstance3D") then error("insert MeshInstance3D failed") end
  if not loomis.insert(entity, "render.Material3D") then error("insert Material3D failed") end
  loomis.set_vector(entity, "render.Material3D", "tint", WHITE_TINT)
  loomis.set_field(entity, "render.Material3D", "simple", 1)
  loomis.set_position3d(entity, x, y, z)
  loomis.set_vector(entity, "render.Transform3D", "rotation", yaw_quat(yaw or 0))
  loomis.set_vector(entity, "render.Scale3D", "scale", { scale, scale, scale })
  loomis.set_field(entity, "render.MeshInstance3D", "mesh", mesh(mesh_name))
  -- Layer 2 is rendered; layer 4 marks interactive props/characters for the crosshair ray.
  loomis.set_field(entity, "render.MeshInstance3D", "layer_mask", 6)
  loomis.set_vector(entity, "render.MeshInstance3D", "tint", WHITE_TINT)
  return entity
end

-- Shared UI HUD entities authored in the scene. Scripts update these through the normal
-- ui.Text / ui.Range components so the HUD is visible in editor Play and in standalone hosts.
local ui = {
  hud_prompt = 0,
  hud_narration = 0,
  hud_toast = 0,
  hud_patience = 0,
  hud_wallet = 0,
  hud_emergency = 0,
  sanity_overlay = 0,
  shift_report_emergency = 0,
  inventory_slots = { 0, 0, 0 },
  inventory_labels = { 0, 0, 0 },
  shift_report_overlay = 0,
  shift_report_title = 0,
  shift_report_treated = 0,
  shift_report_walked = 0,
  shift_report_died = 0,
  shift_report_rejected = 0,
  shift_report_anomalies = 0,
  shift_report_reward = 0,
  shift_report_next_button = 0,
  perks_overlay = 0,
  perks_balance = 0,
  perk_fast_forms_button = 0,
  perk_fast_dna_button = 0,
  perk_fast_recovery_button = 0,
  perk_fast_forms_label = 0,
  perk_fast_dna_label = 0,
  perk_fast_recovery_label = 0,
  perks_close_button = 0,
  shutter_entity = 0,
  shutter_button = 0,
  camera_entity = 0,
  computer_screen_status = 0,
  computer_screen_detail = 0,
  computer_screen_progress = 0,
  operating_header = 0,
  operating_prompt = 0,
  operating_detail = 0,
  minigame_overlay = 0,
  minigame_xray_panel = 0,
  minigame_xray_status = 0,
  minigame_xray_detail = 0,
  minigame_xray_buttons = { 0, 0, 0, 0 },
  minigame_xray_labels = { 0, 0, 0, 0 },
  minigame_heart_panel = 0,
  minigame_heart_status = 0,
  minigame_heart_progress = 0,
  minigame_heart_buttons = { 0, 0, 0, 0, 0, 0, 0, 0, 0 },
  minigame_heart_labels = { 0, 0, 0, 0, 0, 0, 0, 0, 0 },
  minigame_cancel_button = 0,
  game_over_overlay = 0,
  game_over_stats = 0,
  game_over_restart_button = 0,
  debug_overlay = 0,
  debug_toggle_button = 0,
  debug_buttons = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
  class_overlay = 0,
  class_balance = 0,
  class_buttons = { 0, 0, 0, 0 },
  class_labels = { 0, 0, 0, 0 },
  class_close_button = 0,
}

local function bind_hud()
  ui.camera_entity = loomis.find("Player Camera")
  ui.hud_prompt = loomis.find("HUD Prompt")
  ui.hud_narration = loomis.find("HUD Narration")
  ui.hud_toast = loomis.find("HUD Toast")
  ui.computer_screen_status = loomis.find("Computer Screen Status")
  ui.computer_screen_detail = loomis.find("Computer Screen Detail")
  ui.computer_screen_progress = loomis.find("Computer Screen Progress")
  ui.operating_header = loomis.find("Operating Screen Header")
  ui.operating_prompt = loomis.find("Operating Screen Prompt")
  ui.operating_detail = loomis.find("Operating Screen Detail")
  ui.minigame_overlay = loomis.find("Minigame Overlay")
  ui.minigame_xray_panel = loomis.find("Minigame Xray Panel")
  ui.minigame_xray_status = loomis.find("Minigame Xray Status")
  ui.minigame_xray_detail = loomis.find("Minigame Xray Detail")
  ui.minigame_heart_panel = loomis.find("Minigame Heart Panel")
  ui.minigame_heart_status = loomis.find("Minigame Heart Status")
  ui.minigame_heart_progress = loomis.find("Minigame Heart Progress")
  ui.minigame_cancel_button = loomis.find("Minigame Cancel Button")
  for i = 1, 4 do
    ui.minigame_xray_buttons[i] = loomis.find("Minigame Xray Button " .. i)
    ui.minigame_xray_labels[i] = loomis.find("Minigame Xray Button " .. i .. " Label")
  end
  for i = 1, 9 do
    ui.minigame_heart_buttons[i] = loomis.find("Minigame Heart Button " .. i)
    ui.minigame_heart_labels[i] = loomis.find("Minigame Heart Button " .. i .. " Label")
  end
  ui.game_over_overlay = loomis.find("Game Over Overlay")
  ui.game_over_stats = loomis.find("Game Over Stats")
  ui.game_over_restart_button = loomis.find("Game Over Restart Button")
  ui.debug_overlay = loomis.find("Debug Overlay")
  ui.debug_toggle_button = loomis.find("Debug Menu Button")
  for i = 1, 18 do
    ui.debug_buttons[i] = loomis.find("Debug Action " .. i)
  end
  ui.class_overlay = loomis.find("Class Overlay")
  ui.class_balance = loomis.find("Class Balance")
  ui.class_close_button = loomis.find("Class Close Button")
  for i = 1, 4 do
    ui.class_buttons[i] = loomis.find("Class Action " .. i)
    ui.class_labels[i] = loomis.find("Class Action " .. i .. " Label")
  end
  ui.hud_patience = loomis.find("HUD Patience")
  ui.hud_wallet = loomis.find("HUD Wallet")
  ui.hud_emergency = loomis.find("HUD Emergency")
  ui.sanity_overlay = loomis.find("Sanity Overlay")
  for i = 1, 3 do
    ui.inventory_slots[i] = loomis.find("Inventory Slot " .. i)
    ui.inventory_labels[i] = loomis.find("Inventory Slot " .. i .. " Label")
  end
  ui.shift_report_overlay = loomis.find("Shift Report Overlay")
  ui.shift_report_title = loomis.find("Shift Report Title")
  ui.shift_report_treated = loomis.find("Shift Report Treated")
  ui.shift_report_walked = loomis.find("Shift Report Walked Out")
  ui.shift_report_died = loomis.find("Shift Report Died")
  ui.shift_report_emergency = loomis.find("Shift Report Emergency")
  ui.shift_report_rejected = loomis.find("Shift Report Rejected")
  ui.shift_report_anomalies = loomis.find("Shift Report Anomalies")
  ui.shift_report_reward = loomis.find("Shift Report Reward")
  ui.shift_report_next_button = loomis.find("Shift Report Next Button")
  ui.perks_overlay = loomis.find("Perks Overlay")
  ui.perks_balance = loomis.find("Perks Balance")
  ui.perk_fast_forms_button = loomis.find("Perk Fast Forms")
  ui.perk_fast_dna_button = loomis.find("Perk Fast DNA")
  ui.perk_fast_recovery_button = loomis.find("Perk Fast Recovery")
  ui.perk_fast_forms_label = loomis.find("Perk Fast Forms Label")
  ui.perk_fast_dna_label = loomis.find("Perk Fast DNA Label")
  ui.perk_fast_recovery_label = loomis.find("Perk Fast Recovery Label")
  ui.perks_close_button = loomis.find("Perks Close")
  ui.shutter_entity = loomis.find("Reception Shutter")
  ui.shutter_button = loomis.find("Shutter Button")
end

-- Touch controls are authored HUD entities: a shared ui.Joystick and two round ui.Button
-- entities. All game-specific meaning lives here: the joystick feeds movement axes, Use
-- pulses the interaction edge, and Jump requests an edge-triggered hop. The joystick's
-- authoritative x/y fields are updated so the shared renderer moves the knob.
local touch_use = false
local pending_use = false
local touch_jump_entity = 0
local touch_joystick = 0
local start_next_shift = function() end
local toggle_perks_shop = function() end
local close_perks_shop = function() end
local buy_perk = function(_: string) end
local select_inventory_slot = function(_: number) end
local active_item = function() return nil end
local add_inventory_item = function(_: any) return false end
local remove_active_item = function() return nil end
local buy_consumable = function(_: string) end
local update_wallet_hud = function() end
local update_sanity_feedback = function() end
local change_sanity = function(_: number) end
local handle_emergency_use = function() end
local trigger_sanity_collapse = function() end
local restart_game = function() end
local sh = {
  phase = "active",
  number = 1,
  target = 0,
  spawned = 0,
  resolved = 0,
  treated = 0,
  walked_out = 0,
  died = 0,
  rejected = 0,
  anomalies_prevented = 0,
  anomalies_admitted = 0,
  normal_rejected = 0,
  normal_walked_out = 0,
  grade = "",
  cash_earned = 0,
  coins_earned = 0,
  ambulance = false,
  ambulance_arrived = false,
}

local dbg = {
  open = false,
  force_profile = nil,
  hide = function() end,
  handle_click = function(_: any) return false end,
  action = function(_: number) end,
  test_room = function(_: string, _: number, _: number) end,
}

local prog = {
  stock = {},
  open = false,
  class_id = "intern",
  unlocked = { intern = true },
  perk_nerves = false,
  classes = {
    { id = "intern", cost = 0 },
    { id = "nurse", cost = 40 },
    { id = "surgeon", cost = 70 },
    { id = "paramedic", cost = 55 },
  },
  handle_click = function(_: any) return false end,
  close = function() end,
  open_menu = function() end,
  update_ui = function() end,
  roll_stock = function() end,
}

local mg = {
  kind = nil,
  patient = nil,
  stage = nil,
  sequence = nil,
  seq_pos = 1,
  input_pos = 1,
  flash_button = nil,
  flash_until = 0,
  next_event = 0,
  cells = {},
  progress = 0,
  next_spawn = 0,
  decay_ticks = 0,
  handle_click = function(_: any) return false end,
  close = function() end,
  start_xray = function(_: any) end,
  start_heart = function(_: any) end,
  update = function() end,
}

local function set_joystick_axis(entity, x, y)
  if entity == nil or entity == 0 or not loomis.is_alive(entity) then return end
  loomis.set_field(entity, "ui.Joystick", "x", x)
  loomis.set_field(entity, "ui.Joystick", "y", y)
  loomis.set_move_input(x, y)
end

local function parse_axis_payload(payload)
  if type(payload) ~= "string" then return 0, 0 end
  local sx, sy = string.match(payload, "^([%-%d%.]+),([%-%d%.]+)$")
  local x = tonumber(sx)
  local y = tonumber(sy)
  if x == nil or y == nil then return 0, 0 end
  return math.max(-1, math.min(1, x)), math.max(-1, math.min(1, y))
end

local function bind_touch_controls()
  local use_entity = loomis.find("Touch Use")
  touch_jump_entity = loomis.find("Touch Jump")
  touch_joystick = loomis.find("Touch Joystick")

  loomis.on("ui.joystick", function(payload)
    local x, y = parse_axis_payload(payload)
    set_joystick_axis(touch_joystick, x, y)
  end)

  loomis.on("ui.press", function(entity)
    if entity == use_entity then
      touch_use = true
      -- Pulse the interaction edge here rather than only sampling touch_use in on_frame:
      -- a quick tap can deliver ui.press and ui.release in the same frame (for example when
      -- Android drains several queued motion events before the next render tick).
      pending_use = true
    elseif entity == touch_jump_entity then
      loomis.jump()
    end
  end)

  loomis.on("ui.release", function(entity)
    if entity == use_entity then
      touch_use = false
    end
  end)

  loomis.on("ui.click", function(entity)
    if prog.handle_click(entity) then
      return
    end
    if dbg.handle_click(entity) then
      return
    end
    if mg.handle_click(entity) then
      return
    end
    if entity == ui.game_over_restart_button then
      restart_game()
    elseif entity == ui.shift_report_next_button and sh.phase == "report" then
      start_next_shift()
    elseif entity == ui.inventory_slots[1] then
      select_inventory_slot(1)
    elseif entity == ui.inventory_slots[2] then
      select_inventory_slot(2)
    elseif entity == ui.inventory_slots[3] then
      select_inventory_slot(3)
    elseif entity == ui.perks_close_button then
      close_perks_shop()
    elseif entity == ui.perk_fast_forms_button then
      buy_perk("forms")
    elseif entity == ui.perk_fast_dna_button then
      buy_perk("dna")
    elseif entity == ui.perk_fast_recovery_button then
      buy_perk("recovery")
    end
  end)

  loomis.on("ui.confirm", function()
    if sh.phase == "report" then
      start_next_shift()
    elseif sh.phase == "gameover" then
      restart_game()
    end
  end)
end

local function set_text(entity, slot, text)
  if entity ~= nil and entity ~= 0 and loomis.is_alive(entity) then
    loomis.set_text(entity, slot, "text", text or "")
  end
end

local function set_hud(slot, text)
  if slot == 0 then
    set_text(ui.hud_prompt, "ui.Text", text)
  elseif slot == 1 then
    set_text(ui.hud_narration, "ui.Text", text)
  elseif slot == 2 then
    set_text(ui.hud_toast, "ui.Text", text)
  end
end

local player_entity = nil
local props = {}
local prop_by_entity = {}
local current_target = nil
local patients = {}
local next_patient_id = 0
local tick_accumulator = 0
local tick_count = 0
local last_use_frame = false
local forms_shown = false
local form_filled_out = false
local computer_processed_forms = false
local computer_processing = false
local computer_process_elapsed = 0
local computer_process_progress = 0
local label_printed = false
local holding_label = false
local label_ui_root = 0
local label_ui_text = 0
local update_computer_screen = function() end

local inventory = {}
local active_slot = 1
local INVENTORY_CAPACITY = 3
local player_sanity = 100
local energy_boost_ticks = 0
local em = {
  current = nil,
  spawned = false,
  counter = 0,
  next_tick = 0,
  drain_ticks = 0,
  whisper_tick = 0,
  helped = 0,
  failed = 0,
  collapse = false,
  extinguisher_mounted = true,
  duration_ticks = 60 * TICKS_PER_SECOND,
  first_delay_ticks = 18 * TICKS_PER_SECOND,
  locations = {
    { waypoint = "corridor-junction", name = "MAIN CORRIDOR" },
    { waypoint = "right-room-pair-1", name = "WARD HALL" },
    { waypoint = "right-room-pair-2", name = "WARD HALL" },
    { waypoint = "left-room-pair", name = "PERKS CORRIDOR" },
  },
}
local wards = {}
local next_patient_index = 0
local spawn_patient = nil
local finish_patient = nil

local wallet_cash = 0
local wallet_coins = 0
local perks_open = false
local perk_fast_forms = false
local perk_fast_dna = false
local perk_fast_recovery = false
local PERK_PRICES = { forms = 80, dna = 110, recovery = 115, nerves = 140 }
local CONSUMABLE_PRICES = { energy = 35, chocolate = 25, coffee = 45 }
sh.phase = "active"
local counter_patient = nil
local next_arrival_tick = 0
local shutter_closed = false
local shutter_progress = 0
local SHUTTER_OPEN_Y = 2.60
local SHUTTER_CLOSED_Y = 1.35
local patience_hud_visible = false
local patience_hud_text = ""
local SHIFT_PATIENT_COUNTS = { 2, 3, 4, 5 }
local PATIENCE_TICKS = 75 * TICKS_PER_SECOND
local SURGERY_TICKS = 45 * TICKS_PER_SECOND
local SURGERY_ITEMS = { "IV Drops", "Medkit", "Bandages", "Medicine", "Scalpel", "Scissors", "Organ", "Transplant", "Antibiotics" }
local SURGERY_POOL = { "Medkit", "Bandages", "Medicine", "Scalpel", "Scissors", "Organ", "Transplant", "Antibiotics" }

local PATIENT_TYPES = {
  {
    mesh = "patient",
    name = "MELTY",
    stand_scale = 0.35,
    stand_y = 0.39,
    lie_scale = 0.28,
    half_depth = 0.6372 * 0.28,
    mouth_pos = { 0, 0.25, 0.62 },
    mouth_scale = 1.0,
  },
  {
    mesh = "solid",
    name = "SOLID",
    stand_scale = 0.28,
    stand_y = 1.02,
    lie_scale = 0.28,
    half_depth = 0.7100 * 0.28,
    mouth_pos = { 0, 0.80, 0.55 },
    mouth_scale = 0.80,
  },
}

local COMPUTER_PROCESS_TICKS = 5 * TICKS_PER_SECOND
local DNA_PROCESS_TICKS = 9 * TICKS_PER_SECOND
local RECOVERY_TICKS = 60 * TICKS_PER_SECOND
local VENDING_MEDICINES = {
  "Eye Drops",
  "IV Drops",
  "Medkit",
  "Thermo",
  "Ointment",
  "Bandages",
  "Medicine",
  "Herbs",
  "Maple Syrup",
  "Cough Syrup",
}

-- Diagnoses and treatments from the Roblox Animal Hospital treatment table.
local DIAGNOSES = {
  { problem = "Dried Eyes", treatment = "Eye Drops" },
  { problem = "Dehydration", treatment = "IV Drops" },
  { problem = "Bruises", treatment = "Medkit" },
  { problem = "Fever", treatment = "Thermo" },
  { problem = "Rash", treatment = "Ointment" },
  { problem = "Bleeding", treatment = "Bandages" },
  { problem = "Headache", treatment = "Medicine" },
  { problem = "Stomach Ache", treatment = "Herbs" },
  { problem = "Low Sugar", treatment = "Maple Syrup" },
  { problem = "Flu", treatment = "Cough Syrup" },
}

local WARD_DEFS = {
  { number = 1, room = "bed-1", bed = "Ward 1 Bed", computer = "Ward 1 Computer", machine = "Ward 1 DNA Machine" },
  { number = 2, room = "bed-2", bed = "Ward 2 Bed", computer = "Ward 2 Computer", machine = "Ward 2 DNA Machine" },
  { number = 3, room = "bed-3", bed = "Ward 3 Bed", computer = "Ward 3 Computer", machine = "Ward 3 DNA Machine" },
  { number = 4, room = "bed-4", bed = "Ward 4 Bed", computer = "Ward 4 Computer", machine = "Ward 4 DNA Machine" },
  { number = 5, room = "bed-5", bed = "Ward 5 Bed", computer = "Ward 5 Computer", machine = "Ward 5 DNA Machine" },
  { number = 6, room = "bed-6", bed = "Ward 6 Bed", computer = "", machine = "" },
  { number = 7, room = "bed-7", bed = "Ward 7 Bed", computer = "", machine = "" },
  { number = 8, room = "bed-8", bed = "Operating Table", computer = "", machine = "" },
}

local function add_prop(id, label, entity)
  local prop = {
    id = id,
    label = label,
    entity = entity,
  }
  props[id] = prop
  prop_by_entity[entity] = prop
end

local function remove_prop(id)
  local prop = props[id]
  if prop ~= nil then
    prop_by_entity[prop.entity] = nil
    if loomis.is_alive(prop.entity) then loomis.despawn(prop.entity) end
    props[id] = nil
  end
end

local FORMS_LOCATION = { -301.29, -48.54, -14.02 }
local FORMS_YAW = 1.6
local FORMS_SCALE = 0.355
local LABEL_LOCATION = { -304.0, -48.8, -3.0 }
local LABEL_YAW = 0.4
local LABEL_SCALE = 0.175

local function bind_fixed_props()
  local fixed = {
    { id = "camera", label = "USE CAMERA", node = "Reception Camera Prop" },
    { id = "computer", label = "USE COMPUTER", node = "Reception Computer" },
    { id = "printer", label = "USE PRINTER", node = "Reception Printer" },
    { id = "shutter", label = "USE SHUTTER", node = "Shutter Button" },
    { id = "xray-machine", label = "USE X-RAY MACHINE", node = "Ward 6 X-Ray Machine" },
    { id = "heart-monitor", label = "USE HEART MONITOR", node = "Ward 7 Heart Monitor" },
    { id = "class-terminal", label = "USE CLASS TERMINAL", node = "Class Terminal" },
  }
  for _, entry in ipairs(fixed) do
    local entity = loomis.find(entry.node)
    if entity ~= nil and entity ~= 0 and loomis.is_alive(entity) then
      local x, _, z = loomis.get_position3d(entity)
      if x ~= nil then
        add_prop(entry.id, entry.label, entity)
      end
    end
  end
end

local function find_alive(name)
  local entity = loomis.find(name)
  if entity ~= nil and entity ~= 0 and loomis.is_alive(entity) then return entity end
  return 0
end

local function set_extinguisher_mounted(mounted)
  em.extinguisher_mounted = mounted
  local mount = find_alive("Fire Extinguisher Mount")
  local bracket = find_alive("Fire Extinguisher Bracket")
  local old_extinguisher = props["extinguisher"]
  if old_extinguisher ~= nil then
    prop_by_entity[old_extinguisher.entity] = nil
    props["extinguisher"] = nil
  end
  local old_bracket = props["bracket"]
  if old_bracket ~= nil then
    prop_by_entity[old_bracket.entity] = nil
    props["bracket"] = nil
  end
  if mount ~= 0 then
    local mount_mask = if mounted then 6 else 0
    loomis.set_field(mount, "render.MeshInstance3D", "layer_mask", mount_mask)
    if mounted then add_prop("extinguisher", "TAKE FIRE EXTINGUISHER (FREE)", mount) end
  end
  if bracket ~= 0 then
    local bracket_mask = if mounted then 2 else 6
    loomis.set_field(bracket, "render.MeshInstance3D", "layer_mask", bracket_mask)
    if not mounted then add_prop("bracket", "EMPTY FIRE EXTINGUISHER BRACKET", bracket) end
  end
end

local function bind_wards()
  wards = {}
  for _, def in ipairs(WARD_DEFS) do
    local ward = {
      number = def.number,
      room = def.room,
      bed = find_alive(def.bed),
      computer = if def.computer ~= "" then find_alive(def.computer) else 0,
      machine = if def.machine ~= "" then find_alive(def.machine) else 0,
      screen_percent = find_alive("Ward " .. def.number .. " DNA Screen Percent"),
      screen_problem = find_alive("Ward " .. def.number .. " Computer Screen Problem"),
      wall_treatment = find_alive("Ward " .. def.number .. " Wall Treatment"),
      wall_detail = find_alive("Ward " .. def.number .. " Wall Detail"),
    }
    wards[def.number] = ward
    if ward.machine ~= 0 then
      -- Authored machines only have the render bit set; add the interaction ray layer so
      -- the Use action can target them (layer 2 = rendered, layer 4 = interactive).
      loomis.set_field(ward.machine, "render.MeshInstance3D", "layer_mask", 6)
      add_prop("ward-machine-" .. def.number, "USE DNA MACHINE", ward.machine)
    end
    if ward.computer ~= 0 then add_prop("ward-computer-" .. def.number, "USE WARD COMPUTER", ward.computer) end
  end
end

local DOOR_HINGE_LOCAL_X = -0.43
local DOOR_SWING_RADIANS = math.rad(96)
local DOOR_OPEN_SPEED = 2.6
local DOOR_CLOSE_SPEED = 2.0
local DOOR_AUTO_CLOSE_SECONDS = 4.0
local DOOR_PATIENT_TRIGGER_DISTANCE = 1.35
local DOOR_LIGHT_VACANT = { 0.12, 0.85, 0.32, 1 }
local DOOR_LIGHT_OCCUPIED = { 0.92, 0.16, 0.14, 1 }
local DOOR_DEFS = {
  { name = "Ward 1 Door", ward = 1, x = 8.8400, z = -5.1960, yaw_deg = 0.91, swing = -1 },
  { name = "Ward 2 Door", ward = 2, x = 8.7840, z = -1.7665, yaw_deg = 0.73, swing = 1 },
  { name = "Ward 3 Door", ward = 3, x = 16.1570, z = -5.1980, yaw_deg = -0.83, swing = -1 },
  { name = "Ward 4 Door", ward = 4, x = 16.1080, z = -1.7635, yaw_deg = -0.87, swing = 1 },
  { name = "Ward 5 Door", ward = 5, x = 19.7800, z = -3.2840, yaw_deg = -89.95, swing = -1 },
  { name = "Ward 6 Entry Door", ward = 6, x = -11.4670, z = -1.8555, yaw_deg = -1.41, swing = 1 },
  { name = "Ward 6 Door", ward = 6, x = -12.5535, z = -0.5695, yaw_deg = -89.96, swing = 1 },
  { name = "Ward 7 Door", ward = 7, x = -12.3495, z = -6.5855, yaw_deg = -90.05, swing = 1 },
  { name = "Ward 7 Rear Door", ward = 7, x = -13.2590, z = -9.5245, yaw_deg = 0.84, swing = -1 },
  { name = "Ward 8 Surgery Door", ward = 8, x = -17.6840, z = -3.5415, yaw_deg = -89.90, swing = 1 },
}
local room_doors = {}
local door_by_entity = {}

local function set_door_light(door, occupied)
  if door.light_entity == nil or door.light_entity == 0 or not loomis.is_alive(door.light_entity) then return end
  if door.light_occupied == occupied then return end
  door.light_occupied = occupied
  local color = if occupied then DOOR_LIGHT_OCCUPIED else DOOR_LIGHT_VACANT
  loomis.set_vector(door.light_entity, "render.MeshInstance3D", "tint", color)
end

local function apply_door_pose(door)
  if not loomis.is_alive(door.entity) then return end
  local eased = door.progress * door.progress * (3 - 2 * door.progress)
  local yaw = door.base_yaw + door.swing_sign * DOOR_SWING_RADIANS * eased
  local hinge_x = door.center_x + DOOR_HINGE_LOCAL_X * math.cos(door.base_yaw)
  local hinge_z = door.center_z - DOOR_HINGE_LOCAL_X * math.sin(door.base_yaw)
  local offset_x = -DOOR_HINGE_LOCAL_X
  local cx = hinge_x + offset_x * math.cos(yaw)
  local cz = hinge_z - offset_x * math.sin(yaw)
  loomis.set_position3d(door.entity, cx, door.center_y, cz)
  loomis.set_vector(door.entity, "render.Transform3D", "rotation", yaw_quat(yaw))
end

local function bind_room_doors(saved_states)
  room_doors = {}
  door_by_entity = {}
  for _, def in ipairs(DOOR_DEFS) do
    local entity = find_alive(def.name)
    if entity ~= 0 then
      local px, py, pz = loomis.get_position3d(entity)
      local door = {
        name = def.name,
        ward = def.ward,
        entity = entity,
        light_entity = find_alive(def.name .. " Light"),
        light_occupied = nil,
        center_x = px or def.x,
        center_y = py or 1.03,
        center_z = pz or def.z,
        base_yaw = math.rad(def.yaw_deg),
        swing_sign = def.swing,
        target_open = false,
        progress = 0,
        hold_ticks = 0,
      }
      local saved = saved_states and saved_states[def.name]
      if saved ~= nil then
        door.target_open = saved.target_open == true
        door.progress = math.max(0, math.min(1, saved.progress or 0))
        door.hold_ticks = saved.hold_ticks or 0
      end
      loomis.set_field(entity, "render.MeshInstance3D", "layer_mask", 6)
      set_door_light(door, false)
      apply_door_pose(door)
      table.insert(room_doors, door)
      door_by_entity[entity] = door
    end
  end
end

local function save_door_states()
  local out = {}
  for _, door in ipairs(room_doors) do
    out[door.name] = {
      target_open = door.target_open,
      progress = door.progress,
      hold_ticks = door.hold_ticks,
    }
  end
  return out
end

local function reset_room_doors()
  for _, door in ipairs(room_doors) do
    door.target_open = false
    door.progress = 0
    door.hold_ticks = 0
    apply_door_pose(door)
  end
end

local function open_door(door, hold_seconds)
  if door == nil then return end
  local hold_ticks = math.floor((hold_seconds or DOOR_AUTO_CLOSE_SECONDS) * TICKS_PER_SECOND)
  if not door.target_open then
    door.target_open = true
    door.hold_ticks = hold_ticks
    loomis.play_sound(0, 0.18, false)
  else
    door.hold_ticks = math.max(door.hold_ticks, hold_ticks)
  end
end

local function close_door(door)
  if door == nil then return end
  door.target_open = false
  door.hold_ticks = 0
end

local function interact_door(door)
  if door == nil then return end
  if door.target_open then
    close_door(door)
  else
    open_door(door, DOOR_AUTO_CLOSE_SECONDS)
  end
end

local function update_room_doors()
  for _, patient in ipairs(patients) do
    if not patient.dead and not patient.departed and patient.running ~= nil and patient.running.type == "walkTo" then
      local px, pz = wx(patient.at[1]), wz(patient.at[3])
      for _, door in ipairs(room_doors) do
        local dx = px - door.center_x
        local dz = pz - door.center_z
        if dx * dx + dz * dz <= DOOR_PATIENT_TRIGGER_DISTANCE * DOOR_PATIENT_TRIGGER_DISTANCE then
          open_door(door, DOOR_AUTO_CLOSE_SECONDS)
        end
      end
    end
  end
  for _, door in ipairs(room_doors) do
    local ward = wards[door.ward]
    set_door_light(door, ward ~= nil and ward.patient ~= nil)
    if door.target_open then
      door.hold_ticks = math.max(0, door.hold_ticks - 1)
      if door.hold_ticks <= 0 then door.target_open = false end
    end
    local target = if door.target_open then 1 else 0
    if door.progress ~= target then
      local speed = if target > door.progress then DOOR_OPEN_SPEED else DOOR_CLOSE_SPEED
      local step = speed / TICKS_PER_SECOND
      if door.progress < target then
        door.progress = math.min(target, door.progress + step)
      else
        door.progress = math.max(target, door.progress - step)
      end
      apply_door_pose(door)
    end
  end
end

local function bind_vending_medicines()
  for _, medicine in ipairs(VENDING_MEDICINES) do
    for row = 1, 3 do
      for col = 1, 4 do
        local name = "Vending Machine " .. medicine .. " Stock " .. row .. "-" .. col
        local entity = find_alive(name)
        if entity ~= 0 then
          -- Make the visible stock item itself the crosshair target; the model is never
          -- removed, so every vending machine has an unlimited supply.
          loomis.set_field(entity, "render.MeshInstance3D", "layer_mask", 6)
          add_prop("medicine:" .. medicine .. ":" .. row .. "-" .. col, "TAKE " .. string.upper(medicine), entity)
        end
      end
    end
  end
end

local function bind_surgery_items()
  for _, item_name in ipairs(SURGERY_ITEMS) do
    local entity = find_alive("Surgery Item " .. item_name)
    if entity ~= 0 then
      loomis.set_field(entity, "render.MeshInstance3D", "layer_mask", 6)
      add_prop("surgery-item:" .. item_name, "TAKE " .. string.upper(item_name), entity)
    end
  end
end

local function ward_for_room(room)
  for _, def in ipairs(WARD_DEFS) do
    if def.room == room then return wards[def.number] end
  end
  return nil
end

local function bind_perk_items()
  local old_ids = {}
  for prop_id in pairs(props) do
    if string.match(prop_id, "^perk%-") or string.match(prop_id, "^consumable%-") then
      table.insert(old_ids, prop_id)
    end
  end
  for _, prop_id in ipairs(old_ids) do
    local prop = props[prop_id]
    if prop ~= nil then
      prop_by_entity[prop.entity] = nil
      props[prop_id] = nil
    end
  end
  local items = {
    { id = "forms", kind = "perk", owned = perk_fast_forms, node = "Perk Item Fast Forms", label = "BUY FAST FORMS - $80" },
    { id = "dna", kind = "perk", owned = perk_fast_dna, node = "Perk Item Fast DNA", label = "BUY FAST DNA - $110" },
    { id = "recovery", kind = "perk", owned = perk_fast_recovery, node = "Perk Item Fast Recovery", label = "BUY FAST RECOVERY - $115" },
    { id = "nerves", kind = "perk", owned = prog.perk_nerves, node = "Perk Item Steady Nerves", label = "BUY STEADY NERVES - $140" },
    { id = "energy", kind = "consumable", owned = false, node = "Perk Item Energy Drink", label = "BUY ENERGY DRINK - $35" },
    { id = "chocolate", kind = "consumable", owned = false, node = "Perk Item Chocolate", label = "BUY CHOCOLATE - $25" },
    { id = "coffee", kind = "consumable", owned = false, node = "Perk Item Coffee", label = "BUY COFFEE - $45" },
  }
  local stock_empty = true
  for _ in pairs(prog.stock) do
    stock_empty = false
    break
  end
  for _, item in ipairs(items) do
    local entity = find_alive(item.node)
    if entity ~= 0 then
      local in_stock = stock_empty or prog.stock[item.id] == true
      if item.owned or not in_stock then
        loomis.set_field(entity, "render.MeshInstance3D", "layer_mask", 0)
      else
        loomis.set_field(entity, "render.MeshInstance3D", "layer_mask", 6)
        local prefix = if item.kind == "perk" then "perk-" else "consumable-"
        add_prop(prefix .. item.id, item.label, entity)
      end
    end
  end
end

prog.roll_stock = function()
  local pool = {}
  local owned = {
    forms = perk_fast_forms,
    dna = perk_fast_dna,
    recovery = perk_fast_recovery,
    nerves = prog.perk_nerves,
  }
  for _, id in ipairs({ "forms", "dna", "recovery", "nerves", "energy", "chocolate", "coffee" }) do
    if not owned[id] then table.insert(pool, id) end
  end
  for i = #pool, 2, -1 do
    local j = math.random(1, i)
    pool[i], pool[j] = pool[j], pool[i]
  end
  prog.stock = {}
  for i = 1, math.min(5, #pool) do
    prog.stock[pool[i]] = true
  end
end

local function patient_name_for_label()
  local fallback = nil
  for _, patient in ipairs(patients) do
    if patient.running ~= nil and patient.running.type == "waitAtCounter" then
      if patient.running.beingPatient then return patient.name end
      fallback = fallback or patient.name
    end
  end
  return fallback or "PATIENT"
end

local function narrate(name, text)
  if text == nil or text == "" then
    set_hud(1, "")
  else
    set_hud(1, name .. ": " .. text)
  end
end

local function toast(text)
  set_hud(2, text)
end

finish_patient = function(patient, outcome)
  if patient.outcome ~= nil then return end
  patient.outcome = outcome
  sh.resolved += 1
  if outcome == "treated" then
    sh.treated += 1
  elseif outcome == "walked_out" then
    sh.walked_out += 1
    if patient.is_anomaly then
      sh.anomalies_prevented += 1
    else
      sh.normal_walked_out += 1
    end
  elseif outcome == "rejected" then
    sh.rejected += 1
    if patient.is_anomaly then
      sh.anomalies_prevented += 1
    else
      sh.normal_rejected += 1
    end
  elseif outcome == "died" then
    sh.died += 1
  end
end

local function create_mouth_overlay(patient, kind)
  local profile = patient.anomaly_profile
  local mesh_name = "anomaly-mouth"
  local position = kind.mouth_pos
  local base_scale = kind.mouth_scale
  local rotation = { 0, 0, 0, 1 }
  if profile ~= nil and profile.id == "mimic" then
    mesh_name = "anomaly-extra-eye"
    if kind.name == "SOLID" then
      position = { 0, 1.02, 0.54 }
      base_scale = 1.15
    else
      position = { 0, 0.52, 0.60 }
      base_scale = 0.9
    end
  elseif profile ~= nil and profile.id == "extra_limb" then
    mesh_name = "anomaly-extra-limb"
    if kind.name == "SOLID" then
      position = { 0.55, 0.38, 0.05 }
    else
      position = { 0.55, 0.12, 0.05 }
    end
    base_scale = 1.3
    rotation = yaw_quat(math.pi / 2)
  end
  local entity = spawn_mesh(mesh_name, 0, 0, 0, 0.0001, 0)
  if entity == 0 then return end
  loomis.set_field(entity, "render.MeshInstance3D", "layer_mask", 2)
  loomis.insert(entity, "render.LocalTransform3D")
  loomis.set_vector(entity, "render.LocalTransform3D", "position", position)
  loomis.set_vector(entity, "render.LocalTransform3D", "rotation", rotation)
  loomis.set_vector(entity, "render.LocalTransform3D", "scale", { 0.0001, 0.0001, 0.0001 })
  loomis.set_parent(entity, patient.entity)
  patient.mouth_entity = entity
  patient.mouth_base_scale = base_scale
  patient.mouth_open = 0
end

local function despawn_patient_entity(patient)
  if patient.mouth_entity ~= nil and patient.mouth_entity ~= 0 and loomis.is_alive(patient.mouth_entity) then
    loomis.despawn(patient.mouth_entity)
  end
  patient.mouth_entity = 0
  if loomis.is_alive(patient.entity) then loomis.despawn(patient.entity) end
end

local function apply_mouth_scale(patient)
  if patient.mouth_entity == nil or patient.mouth_entity == 0 or not loomis.is_alive(patient.mouth_entity) then return end
  local open = math.max(patient.mouth_open or 0, 0.0001)
  local base = patient.mouth_base_scale / math.max(patient.current_scale or 1, 0.0001)
  local sx = base * open
  local sy = base * open
  local sz = base * open
  loomis.set_vector(patient.mouth_entity, "render.LocalTransform3D", "scale", { sx, sy, sz })
end

local function reveal_anomaly(patient)
  if not patient.is_anomaly then return end
  patient.anomaly_revealed = true
  patient.mouth_until = tick_count + 1000000000
end

local function update_patient_mouth(patient)
  if patient.mouth_entity ~= nil and patient.mouth_entity ~= 0 then
    local target = 0.0
    if patient.anomaly_revealed or (patient.mouth_until or 0) > tick_count then target = 1.0 end
    local open = patient.mouth_open or 0.0
    if open ~= target then
      open += (target - open) * 0.35
      if math.abs(open - target) < 0.01 then open = target end
      patient.mouth_open = open
      apply_mouth_scale(patient)
    end
  end
  if not patient.is_anomaly or patient.anomaly_profile == nil then return end
  local profile = patient.anomaly_profile
  local waiting_at_counter = not patient.dead and not patient.departed and patient.at_counter and patient.running ~= nil and
    patient.running.type == "waitAtCounter" and patient.running.outcome == nil
  if profile.id == "watcher" then
    if waiting_at_counter and player_entity ~= nil and loomis.is_alive(player_entity) then
      local px, pz = wx(patient.at[1]), wz(patient.at[3])
      local plx, _, plz = loomis.get_position3d(player_entity)
      if plx ~= nil then
        local target_yaw = math.atan2(plx - px, plz - pz)
        local current_yaw = patient.track_yaw or patient.yaw
        local delta = target_yaw - current_yaw
        while delta > math.pi do delta -= math.pi * 2 end
        while delta < -math.pi do delta += math.pi * 2 end
        local next_yaw = current_yaw + delta * 0.06
        patient.track_yaw = next_yaw
        local tilt = math.sin(tick_count * 0.05) * 0.10
        loomis.set_vector(patient.entity, "render.Transform3D", "rotation", quat_mul(yaw_quat(next_yaw), x_quat(tilt)))
      end
    end
  elseif profile.id == "stretcher" then
    local target = 1.0
    if waiting_at_counter and tick_count < (patient.stretch_until or 0) then target = 1.45 end
    local factor = patient.stretch_factor or 1.0
    if factor ~= target then
      factor += (target - factor) * 0.22
      if math.abs(factor - target) < 0.01 then factor = target end
      patient.stretch_factor = factor
      if patient.running == nil or patient.running.type ~= "waitInBed" then
        local base = patient.current_scale or patient.pose.stand_scale
        local thin = base / math.sqrt(factor)
        loomis.set_vector(patient.entity, "render.Scale3D", "scale", { thin, base * factor, thin })
      end
    end
  end
end

local function update_anomaly_clues()
  local patient = counter_patient
  if patient == nil or not patient.is_anomaly or patient.anomaly_revealed then return end
  if not patient.at_counter or patient.running == nil or patient.running.type ~= "waitAtCounter" or patient.running.outcome ~= nil then return end
  local profile = patient.anomaly_profile
  if profile == nil then return end
  patient.next_clue_tick = patient.next_clue_tick or (tick_count + 120)
  if tick_count >= patient.next_clue_tick then
    if profile.id == "mouth" then
      patient.mouth_until = tick_count + 14
      patient.next_clue_tick = tick_count + math.random(150, 270)
    elseif profile.id == "stretcher" then
      patient.stretch_until = tick_count + 42
      patient.next_clue_tick = tick_count + math.random(180, 300)
    elseif profile.id == "mimic" then
      patient.mouth_until = tick_count + 18
      patient.next_clue_tick = tick_count + math.random(170, 280)
    elseif profile.id == "extra_limb" then
      patient.mouth_until = tick_count + 24
      patient.next_clue_tick = tick_count + math.random(160, 260)
    else
      patient.next_clue_tick = tick_count + math.random(150, 270)
    end
  end
end

local function ward_patient(ward_number)
  local ward = wards[ward_number]
  return if ward ~= nil then ward.patient else nil
end

mg.set_xray_button = function(index, active)
  local button = ui.minigame_xray_buttons[index]
  if button == nil or button == 0 then return end
  local colors = {
    { 0.85, 0.18, 0.18 },
    { 0.92, 0.72, 0.12 },
    { 0.18, 0.5, 0.9 },
    { 0.18, 0.78, 0.4 },
  }
  local color = colors[index]
  loomis.set_vector(button, "ui.Style", "background", { color[1], color[2], color[3], if active then 1.0 else 0.35 })
end

mg.clear_xray_buttons = function()
  for i = 1, 4 do mg.set_xray_button(i, false) end
end

mg.set_heart_cell = function(index, kind)
  local button = ui.minigame_heart_buttons[index]
  local label = ui.minigame_heart_labels[index]
  if button == nil or button == 0 then return end
  if kind == "good" then
    loomis.set_vector(button, "ui.Style", "background", { 0.12, 0.62, 0.32, 0.95 })
    set_text(label, "ui.Text", "HEART")
  elseif kind == "bad" then
    loomis.set_vector(button, "ui.Style", "background", { 0.72, 0.12, 0.14, 0.95 })
    set_text(label, "ui.Text", "SKULL")
  else
    loomis.set_vector(button, "ui.Style", "background", { 0.10, 0.12, 0.16, 0.95 })
    set_text(label, "ui.Text", "")
  end
end

mg.close = function()
  mg.kind = nil
  mg.patient = nil
  mg.stage = nil
  mg.sequence = nil
  mg.seq_pos = 1
  mg.input_pos = 1
  mg.flash_button = nil
  mg.flash_until = 0
  mg.next_event = 0
  mg.cells = {}
  mg.progress = 0
  mg.next_spawn = 0
  mg.decay_ticks = 0
  if ui.minigame_overlay ~= 0 then loomis.set_field(ui.minigame_overlay, "ui.Layout", "visible", false) end
  if ui.minigame_xray_panel ~= 0 then loomis.set_field(ui.minigame_xray_panel, "ui.Layout", "visible", false) end
  if ui.minigame_heart_panel ~= 0 then loomis.set_field(ui.minigame_heart_panel, "ui.Layout", "visible", false) end
  mg.clear_xray_buttons()
  for i = 1, 9 do mg.set_heart_cell(i, nil) end
end

mg.start_xray = function(patient)
  if patient == nil then
    toast("NO PATIENT IN ROOM 6")
    return
  end
  if patient.xray_done then
    toast("X-RAY ALREADY COMPLETE")
    return
  end
  if patient.recovery_running or patient.recovery_done then
    toast("PATIENT IS RECOVERING")
    return
  end
  mg.kind = "xray"
  mg.patient = patient
  mg.stage = "show"
  mg.sequence = {}
  for i = 1, 4 do mg.sequence[i] = math.random(1, 4) end
  mg.seq_pos = 1
  mg.input_pos = 1
  mg.flash_button = nil
  mg.flash_until = 0
  mg.next_event = tick_count + 20
  if ui.minigame_overlay ~= 0 then loomis.set_field(ui.minigame_overlay, "ui.Layout", "visible", true) end
  if ui.minigame_xray_panel ~= 0 then loomis.set_field(ui.minigame_xray_panel, "ui.Layout", "visible", true) end
  if ui.minigame_heart_panel ~= 0 then loomis.set_field(ui.minigame_heart_panel, "ui.Layout", "visible", false) end
  set_text(ui.minigame_xray_status, "ui.Text", "WATCH THE SEQUENCE")
  set_text(ui.minigame_xray_detail, "ui.Text", "REPEAT THE 4-COLOR SEQUENCE")
  mg.clear_xray_buttons()
  loomis.play_sound(5, 0.35, false)
end

mg.start_heart = function(patient)
  if patient == nil then
    toast("NO PATIENT IN ROOM 7")
    return
  end
  if patient.cardio_done then
    toast("HEART SCAN ALREADY COMPLETE")
    return
  end
  if patient.recovery_running or patient.recovery_done then
    toast("PATIENT IS RECOVERING")
    return
  end
  mg.kind = "heart"
  mg.patient = patient
  mg.stage = "active"
  mg.cells = {}
  for i = 1, 9 do mg.cells[i] = nil end
  mg.progress = 0
  mg.next_spawn = tick_count + 12
  mg.decay_ticks = tick_count + 20
  if ui.minigame_overlay ~= 0 then loomis.set_field(ui.minigame_overlay, "ui.Layout", "visible", true) end
  if ui.minigame_xray_panel ~= 0 then loomis.set_field(ui.minigame_xray_panel, "ui.Layout", "visible", false) end
  if ui.minigame_heart_panel ~= 0 then loomis.set_field(ui.minigame_heart_panel, "ui.Layout", "visible", true) end
  set_text(ui.minigame_heart_status, "ui.Text", "TAP HEART TARGETS - AVOID SKULLS")
  set_text(ui.minigame_heart_progress, "ui.Text", "HEART RATE 0%")
  for i = 1, 9 do mg.set_heart_cell(i, nil) end
  loomis.play_sound(5, 0.35, false)
end

mg.finish_room = function(patient, kind)
  mg.close()
  if patient == nil then return end
  patient.minigame_done = true
  patient.diagnosis_shown = true
  if kind == "xray" then
    patient.xray_done = true
    toast(patient.name .. " - X-RAY READY: " .. patient.problem .. " - " .. patient.treatment)
    narrate(patient.name, "Diagnosis: " .. patient.problem .. ". Please bring " .. patient.treatment .. ".")
  else
    patient.cardio_done = true
    toast(patient.name .. " - HEART SCAN READY: " .. patient.problem .. " - " .. patient.treatment)
    narrate(patient.name, "Diagnosis: " .. patient.problem .. ". Please bring " .. patient.treatment .. ".")
  end
  loomis.play_sound(6, 0.45, false)
end

mg.update = function()
  if mg.kind == "xray" then
    if mg.flash_button ~= nil and tick_count >= mg.flash_until then
      mg.set_xray_button(mg.flash_button, false)
      mg.flash_button = nil
    end
    if mg.stage == "show" and mg.flash_button == nil and tick_count >= mg.next_event then
      if mg.seq_pos <= #mg.sequence then
        local idx = mg.sequence[mg.seq_pos]
        mg.seq_pos += 1
        mg.flash_button = idx
        mg.flash_until = tick_count + 16
        mg.next_event = tick_count + 24
        mg.set_xray_button(idx, true)
        loomis.play_sound(5, 0.25, false)
      else
        mg.stage = "input"
        mg.input_pos = 1
        set_text(ui.minigame_xray_status, "ui.Text", "YOUR TURN - REPEAT THE SEQUENCE")
      end
    end
  elseif mg.kind == "heart" and mg.stage == "active" then
    for i = 1, 9 do
      local cell = mg.cells[i]
      if cell ~= nil and cell.expires <= tick_count then
        mg.cells[i] = nil
        mg.set_heart_cell(i, nil)
      end
    end
    if tick_count >= mg.next_spawn then
      local empty = {}
      for i = 1, 9 do
        if mg.cells[i] == nil then table.insert(empty, i) end
      end
      if #empty > 0 then
        local idx = empty[math.random(1, #empty)]
        local kind = if math.random() < 0.25 then "bad" else "good"
        mg.cells[idx] = { kind = kind, expires = tick_count + 50 }
        mg.set_heart_cell(idx, kind)
      end
      mg.next_spawn = tick_count + math.random(16, 24)
    end
    if tick_count >= mg.decay_ticks then
      mg.decay_ticks = tick_count + 20
      if mg.progress > 0 then
        mg.progress = math.max(0, mg.progress - 1)
        set_text(ui.minigame_heart_progress, "ui.Text", string.format("HEART RATE %d%%", math.floor(mg.progress)))
      end
    end
  end
end

mg.handle_click = function(entity)
  if mg.kind == nil then return false end
  if entity == ui.minigame_cancel_button then
    mg.close()
    toast("MINIGAME CANCELLED")
    return true
  end
  if mg.kind == "xray" then
    local idx = nil
    for i = 1, 4 do
      if ui.minigame_xray_buttons[i] == entity then
        idx = i
        break
      end
    end
    if idx == nil then return false end
    if mg.stage ~= "input" then return true end
    local expected = mg.sequence[mg.input_pos]
    if idx == expected then
      loomis.play_sound(0, 0.3, false)
      mg.flash_button = idx
      mg.flash_until = tick_count + 6
      mg.set_xray_button(idx, true)
      mg.input_pos += 1
      if mg.input_pos > #mg.sequence then
        mg.finish_room(mg.patient, "xray")
      end
    else
      mg.flash_button = nil
      mg.clear_xray_buttons()
      mg.sequence = {}
      for i = 1, 4 do mg.sequence[i] = math.random(1, 4) end
      mg.stage = "show"
      mg.seq_pos = 1
      mg.input_pos = 1
      mg.next_event = tick_count + 20
      set_text(ui.minigame_xray_status, "ui.Text", "WRONG - WATCH AGAIN")
      toast("WRONG SEQUENCE - WATCH AGAIN")
      loomis.play_sound(0, 0.25, false)
    end
    return true
  elseif mg.kind == "heart" then
    local idx = nil
    for i = 1, 9 do
      if ui.minigame_heart_buttons[i] == entity then
        idx = i
        break
      end
    end
    if idx == nil then return false end
    local cell = mg.cells[idx]
    if cell == nil then return true end
    mg.cells[idx] = nil
    mg.set_heart_cell(idx, nil)
    if cell.kind == "good" then
      mg.progress = math.min(100, mg.progress + 14)
      loomis.play_sound(0, 0.3, false)
    else
      mg.progress = math.max(0, mg.progress - 12)
      loomis.play_sound(1, 0.3, false)
    end
    set_text(ui.minigame_heart_progress, "ui.Text", string.format("HEART RATE %d%%", math.floor(mg.progress)))
    if mg.progress >= 100 then
      mg.finish_room(mg.patient, "heart")
    end
    return true
  end
  return false
end

local function make_surgery_sequence()
  local seq = { "IV Drops" }
  for _ = 1, 3 do
    table.insert(seq, SURGERY_POOL[math.random(1, #SURGERY_POOL)])
  end
  local pool = {}
  for _, item_name in ipairs(SURGERY_ITEMS) do table.insert(pool, item_name) end
  local combo = {}
  for _ = 1, 3 do
    table.insert(combo, table.remove(pool, math.random(1, #pool)))
  end
  seq[5] = combo
  return seq
end

local function update_surgery_screen(patient)
  if ui.operating_header == 0 then return end
  if patient == nil then
    set_text(ui.operating_header, "ui.Text", "OPERATING THEATER - ROOM 8")
    set_text(ui.operating_prompt, "ui.Text", "WAITING FOR SURGERY PATIENT")
    set_text(ui.operating_detail, "ui.Text", "SURGERY ITEMS ARE ARRANGED AROUND THE TABLE")
    return
  end
  if patient.recovery_running then
    local seconds = math.max(0, math.ceil(patient.recovery_ticks_left / TICKS_PER_SECOND))
    set_text(ui.operating_header, "ui.Text", "SURGERY COMPLETE")
    set_text(ui.operating_prompt, "ui.Text", "PATIENT RECOVERING")
    set_text(ui.operating_detail, "ui.Text", string.format("Recovery  %02d:%02d", math.floor(seconds / 60), seconds % 60))
    return
  end
  if patient.recovery_done then
    set_text(ui.operating_header, "ui.Text", "SURGERY COMPLETE")
    set_text(ui.operating_prompt, "ui.Text", "PATIENT RECOVERED")
    set_text(ui.operating_detail, "ui.Text", "ROOM 8 READY FOR THE NEXT PATIENT")
    return
  end
  if not patient.surgery_started then
    set_text(ui.operating_header, "ui.Text", "OPERATING THEATER - ROOM 8")
    set_text(ui.operating_prompt, "ui.Text", "GIVE IV DROPS TO START SURGERY")
    set_text(ui.operating_detail, "ui.Text", "45 SECOND LIMIT STARTS AFTER IV DROPS")
    return
  end
  local seconds = math.max(0, math.ceil((patient.surgery_ticks_left or 0) / TICKS_PER_SECOND))
  set_text(ui.operating_header, "ui.Text", string.format("SURGERY IN PROGRESS  %02d:%02d", math.floor(seconds / 60), seconds % 60))
  local stage = patient.surgery_stage or 2
  if stage <= 4 then
    local sequence = patient.surgery_sequence or {}
    local required = sequence[stage] or "IV Drops"
    set_text(ui.operating_prompt, "ui.Text", "GIVE " .. string.upper(required))
    set_text(ui.operating_detail, "ui.Text", string.format("STEP %d / 5  -  MATCH THE SEQUENCE", stage))
  else
    local parts = {}
    for _, item_name in ipairs(patient.surgery_remaining or {}) do
      table.insert(parts, string.upper(item_name))
    end
    set_text(ui.operating_prompt, "ui.Text", "FINAL: " .. table.concat(parts, " + "))
    set_text(ui.operating_detail, "ui.Text", "GIVE ALL THREE ITEMS - ANY ORDER")
  end
end

local function fail_surgery(patient, reason)
  if patient.dead or patient.departed then return end
  patient.surgery_done = false
  patient.recovery_running = false
  patient.recovery_ticks_left = 0
  patient.dead = true
  patient.running = nil
  finish_patient(patient, "died")
  change_sanity(player_sanity - 20)
  set_hud(1, patient.name .. " DIED ON THE OPERATING TABLE.")
  toast("SURGERY FAILED - " .. reason)
  local ward = wards[patient.ward_number]
  if ward ~= nil then ward.patient = nil end
  despawn_patient_entity(patient)
  loomis.play_sound(0, 0.2, false)
  if ui.operating_header ~= 0 then
    set_text(ui.operating_header, "ui.Text", "SURGERY FAILED")
    set_text(ui.operating_prompt, "ui.Text", "PATIENT DECEASED")
    set_text(ui.operating_detail, "ui.Text", reason)
  end
end

local function complete_surgery(patient)
  patient.surgery_done = true
  patient.surgery_stage = 6
  patient.surgery_ticks_left = 0
  local recovery_total = RECOVERY_TICKS
  if prog.class_id == "nurse" then recovery_total = 45 * TICKS_PER_SECOND end
  if perk_fast_recovery then recovery_total = 40 * TICKS_PER_SECOND end
  patient.recovery_running = true
  patient.recovery_ticks_left = recovery_total
  patient.recovery_last_second = math.ceil(recovery_total / TICKS_PER_SECOND)
  patient.recovery_done = false
  change_sanity(player_sanity + 1)
  narrate(patient.name, "I FEEL BETTER ALREADY!")
  toast("SURGERY COMPLETE - RECOVERY STARTED - 1 MINUTE")
  loomis.play_sound(6, 0.45, false)
  update_surgery_screen(patient)
end

local function handle_surgery_patient(patient)
  if patient.recovery_running or patient.recovery_done then
    narrate(patient.name, "I am starting to feel better.")
    return
  end
  local item = active_item()
  if item == nil or item.kind ~= "medicine" then
    toast("SELECT A SURGERY ITEM FIRST")
    narrate(patient.name, "Please hurry, doctor...")
    return
  end
  local item_name = item.label
  if not patient.surgery_started then
    if item_name ~= "IV Drops" then
      fail_surgery(patient, "WRONG FIRST ITEM: " .. string.upper(item_name))
      return
    end
    remove_active_item()
    patient.surgery_started = true
    patient.surgery_stage = 2
    local surgery_total = SURGERY_TICKS
    if prog.class_id == "surgeon" then surgery_total += 15 * TICKS_PER_SECOND end
    patient.surgery_ticks_left = surgery_total
    patient.surgery_last_second = math.ceil(surgery_total / TICKS_PER_SECOND)
    toast("SURGERY STARTED - 45 SECONDS")
    narrate(patient.name, "Start quickly, doctor!")
    loomis.play_sound(3, 0.4, false)
    update_surgery_screen(patient)
    return
  end
  local stage = patient.surgery_stage or 2
  if stage <= 4 then
    local sequence = patient.surgery_sequence or {}
    local required = sequence[stage]
    if item_name ~= required then
      fail_surgery(patient, "WRONG ITEM: " .. string.upper(item_name))
      return
    end
    remove_active_item()
    stage += 1
    patient.surgery_stage = stage
    if stage == 5 then
      patient.surgery_remaining = {}
      for _, name in ipairs(sequence[5] or {}) do table.insert(patient.surgery_remaining, name) end
    end
    toast(string.upper(item_name) .. " APPLIED")
    loomis.play_sound(0, 0.25, false)
    if stage > 5 then complete_surgery(patient) else update_surgery_screen(patient) end
    return
  end
  local remaining = patient.surgery_remaining or {}
  local found = nil
  for index, name in ipairs(remaining) do
    if name == item_name then
      found = index
      break
    end
  end
  if found == nil then
    fail_surgery(patient, "WRONG ITEM: " .. string.upper(item_name))
    return
  end
  remove_active_item()
  table.remove(remaining, found)
  patient.surgery_remaining = remaining
  toast(string.upper(item_name) .. " APPLIED - " .. tostring(#remaining) .. " LEFT")
  loomis.play_sound(0, 0.25, false)
  if #remaining == 0 then complete_surgery(patient) else update_surgery_screen(patient) end
end

local function refresh_ward_ui(ward_number)
  local ward = wards[ward_number]
  if ward == nil then return end
  local patient = ward.patient
  if ward.number == 8 then
    update_surgery_screen(patient)
    return
  end
  if ward.screen_percent ~= 0 then
    local progress = if patient ~= nil then patient.dna_progress else 0
    set_text(ward.screen_percent, "ui.Text", tostring(progress) .. "%")
  end
  if ward.screen_problem ~= 0 then
    local problem_text
    if patient == nil then
      problem_text = "WAITING FOR SAMPLE"
    elseif patient.diagnosis_shown and patient.problem ~= nil then
      problem_text = patient.problem
    elseif patient.dna_done then
      problem_text = "READY FOR DIAGNOSIS"
    elseif patient.dna_running then
      problem_text = "ANALYZING DNA..."
    elseif patient.blood_taken then
      problem_text = "SAMPLE RECEIVED"
    else
      problem_text = "WAITING FOR SAMPLE"
    end
    set_text(ward.screen_problem, "ui.Text", problem_text)
  end
  if ward.wall_treatment ~= 0 then
    local wall_problem = if patient ~= nil and patient.diagnosis_shown and patient.problem ~= nil then patient.problem else "AWAITING DIAGNOSIS"
    set_text(ward.wall_treatment, "ui.Text", wall_problem)
  end
  if ward.wall_detail ~= 0 then
    local wall_detail
    if patient ~= nil and patient.recovery_running then
      local seconds = math.max(0, math.ceil(patient.recovery_ticks_left / TICKS_PER_SECOND))
      wall_detail = string.format("Recovering  %02d:%02d", math.floor(seconds / 60), seconds % 60)
    elseif patient ~= nil and patient.diagnosis_shown and patient.treatment ~= nil then
      wall_detail = "Treatment: " .. patient.treatment
    else
      wall_detail = "Treatment plan pending."
    end
    set_text(ward.wall_detail, "ui.Text", wall_detail)
  end
end

local function begin_patient_care(patient, room)
  local ward = ward_for_room(room)
  if ward == nil or ward.bed == 0 then return end
  patient.room = room
  patient.ward_number = ward.number
  ward.patient = patient
  patient.blood_taken = false
  patient.dna_running = false
  patient.dna_elapsed = 0
  patient.dna_progress = 0
  patient.dna_done = false
  patient.diagnosis_shown = false
  patient.recovery_running = false
  patient.recovery_ticks_left = 0
  patient.recovery_last_second = -1
  patient.recovery_done = false
  patient.dead = false
  patient.departed = false
  patient.is_surgery = ward.number == 8
  patient.surgery_started = false
  patient.surgery_stage = 1
  patient.surgery_sequence = if patient.is_surgery then make_surgery_sequence() else nil
  patient.surgery_remaining = nil
  patient.surgery_ticks_left = 0
  patient.surgery_last_second = -1
  patient.surgery_done = false
  patient.minigame_done = false
  patient.xray_done = false
  patient.cardio_done = false
  patient.stretch_factor = 1
  patient.stretch_until = 0
  patient.track_yaw = nil
  if patient.is_surgery then
    patient.problem = "Surgery"
    patient.treatment = nil
  else
    local diagnosis = DIAGNOSES[math.random(1, #DIAGNOSES)]
    patient.problem = diagnosis.problem
    patient.treatment = diagnosis.treatment
  end

  local bed_x, bed_y, bed_z = loomis.get_position3d(ward.bed)
  if bed_x ~= nil then
    local rotation = quat_mul(yaw_quat(-math.pi / 2), x_quat(-math.pi / 2))
    local mattress_top = if patient.is_surgery then bed_y + 0.35 else bed_y + 0.11 * 0.7
    local pose = patient.pose
    loomis.set_position3d(patient.entity, bed_x, mattress_top + pose.half_depth, bed_z)
    loomis.set_vector(patient.entity, "render.Transform3D", "rotation", rotation)
    loomis.set_vector(patient.entity, "render.Scale3D", "scale", { pose.lie_scale, pose.lie_scale, pose.lie_scale })
    patient.current_scale = pose.lie_scale
  end
  if patient.is_anomaly then
    reveal_anomaly(patient)
    apply_mouth_scale(patient)
  end
  refresh_ward_ui(ward.number)
  if patient.is_surgery then
    toast(patient.name .. " IS IN THE OPERATING THEATER")
  else
    toast(patient.name .. " IS IN WARD " .. ward.number)
  end
end

local function use_dna_machine(ward_number)
  local patient = ward_patient(ward_number)
  if patient == nil then
    toast("NO PATIENT IN THIS WARD")
    return
  end
  if patient.dna_done then
    toast("DNA ANALYSIS COMPLETE")
  elseif patient.dna_running then
    toast("DNA ANALYSIS IN PROGRESS")
  elseif not patient.blood_taken then
    toast("TAKE A BLOOD SAMPLE FIRST")
  else
    patient.dna_running = true
    patient.dna_elapsed = 0
    patient.dna_progress = 0
    refresh_ward_ui(ward_number)
    toast("ANALYZING DNA...")
    loomis.play_sound(5, 0.35, false)
  end
end

local function use_ward_computer(ward_number)
  local patient = ward_patient(ward_number)
  if patient == nil then
    toast("NO PATIENT IN THIS WARD")
    return
  end
  if patient.diagnosis_shown then
    toast("DIAGNOSIS ALREADY SHOWN")
  elseif not patient.dna_done then
    toast(if patient.dna_running then "DNA ANALYSIS STILL RUNNING" else "DNA ANALYSIS NOT READY")
  else
    patient.diagnosis_shown = true
    refresh_ward_ui(ward_number)
    toast("DIAGNOSIS READY")
    loomis.play_sound(4, 0.4, false)
  end
end

local function apply_medicine_to_patient(patient, medicine)
  if patient.treatment ~= nil and medicine == patient.treatment then
    local recovery_total = RECOVERY_TICKS
    if prog.class_id == "nurse" then recovery_total = 45 * TICKS_PER_SECOND end
    if perk_fast_recovery then recovery_total = 40 * TICKS_PER_SECOND end
    patient.recovery_running = true
    patient.recovery_ticks_left = recovery_total
    patient.recovery_last_second = math.ceil(recovery_total / TICKS_PER_SECOND)
    refresh_ward_ui(patient.ward_number)
    narrate(patient.name, "I FEEL BETTER ALREADY!")
    toast("RECOVERY STARTED - 1 MINUTE")
    loomis.play_sound(0, 0.3, false)
    return
  end

  patient.recovery_running = false
  patient.recovery_ticks_left = 0
  patient.dead = true
  patient.running = nil
  finish_patient(patient, "died")
  change_sanity(player_sanity - 20)
  set_hud(1, patient.name .. " DIED AFTER RECEIVING THE WRONG MEDICINE.")
  toast("PATIENT DIED")
  local ward = wards[patient.ward_number]
  if ward ~= nil then
    ward.patient = nil
    if ward.wall_treatment ~= 0 then set_text(ward.wall_treatment, "ui.Text", "PATIENT DECEASED") end
    if ward.wall_detail ~= 0 then set_text(ward.wall_detail, "ui.Text", "Wrong medicine: " .. medicine) end
  end
  despawn_patient_entity(patient)
  loomis.play_sound(0, 0.2, false)
end

local function show_forms()
  if forms_shown then return end
  local x, y, z = wx(FORMS_LOCATION[1]), wy(FORMS_LOCATION[2]), wz(FORMS_LOCATION[3])
  local entity = spawn_mesh("forms", x, y, z, FORMS_SCALE, FORMS_YAW)
  add_prop("forms", "FILL OUT FORMS", entity)
  forms_shown = true
end

local function hide_forms()
  remove_prop("forms")
  forms_shown = false
end

local function make_patient_wait_patiently(patient)
  if patient.running ~= nil and patient.running.type == "waitAtCounter" then
    patient.running.beingPatient = true
    patient.running.ticks = 0
    narrate(patient.name, "")
  end
end

local function fill_out_forms()
  if not forms_shown or form_filled_out then return end
  form_filled_out = true
  hide_forms()
  for _, patient in ipairs(patients) do
    if patient.running ~= nil and patient.running.type == "waitAtCounter" then
      make_patient_wait_patiently(patient)
      break
    end
  end
  toast("FORMS FILLED OUT")
  loomis.play_sound(0, 0.25, false)
end

local function clear_label_ui()
  if label_ui_text ~= 0 and loomis.is_alive(label_ui_text) then loomis.despawn(label_ui_text) end
  if label_ui_root ~= 0 and loomis.is_alive(label_ui_root) then loomis.despawn(label_ui_root) end
  label_ui_root = 0
  label_ui_text = 0
end

-- A floating 3D UI attached to the printed label through a local transform. The label mesh is
-- authored at scale LABEL_SCALE, so the UI root counter-scales to keep a readable physical
-- size, and lies flat on the paper facing local +Y.
local function spawn_label_ui(label_entity, patient_name)
  local root = loomis.spawn()
  if root == 0 then return end
  loomis.insert(root, "ui.Root3D")
  -- insert() zero-initialises components, so explicitly enable the root and layout node.
  loomis.set_field(root, "ui.Root3D", "enabled", true)
  loomis.set_field(root, "ui.Root3D", "width", 0.18)
  loomis.set_field(root, "ui.Root3D", "height", 0.06)
  loomis.set_field(root, "ui.Root3D", "pixels_per_unit", 700)
  loomis.insert(root, "render.LocalTransform3D")
  local inverse_scale = 1 / LABEL_SCALE
  -- label.3mf's white paper area spans local x [-0.533, 0.5606], z [-0.2968, 0.2968]
  -- and its top surface is at y = 0.0961. Centre the panel over the white area and
  -- float it just above that top surface so it is not buried inside the paper mesh.
  loomis.set_vector(root, "render.LocalTransform3D", "position", { 0.0138, 0.0990, 0 })
  loomis.set_vector(root, "render.LocalTransform3D", "rotation", { -0.70710678, 0, 0, 0.70710678 })
  loomis.set_vector(root, "render.LocalTransform3D", "scale", { inverse_scale, inverse_scale, inverse_scale })
  loomis.set_parent(root, label_entity)

  local text = loomis.spawn()
  if text == 0 then return end
  loomis.insert(text, "ui.Layout")
  loomis.set_field(text, "ui.Layout", "visible", true)
  loomis.insert(text, "ui.Text")
  loomis.set_field(text, "ui.Text", "pixel_size", 24)
  loomis.set_vector(text, "ui.Text", "color", { 0.03, 0.07, 0.08, 1 })
  loomis.set_text(text, "ui.Text", "text", patient_name)
  loomis.set_parent(text, root)
  label_ui_root = root
  label_ui_text = text
end

local function print_label()
  if label_printed or not computer_processed_forms then return end
  local x, y, z = wx(LABEL_LOCATION[1]), wy(LABEL_LOCATION[2]), wz(LABEL_LOCATION[3])
  local entity = spawn_mesh("label", x, y, z, LABEL_SCALE, LABEL_YAW)
  add_prop("label", "PICK UP LABEL", entity)
  spawn_label_ui(entity, patient_name_for_label())
  label_printed = true
  toast("LABEL PRINTED FOR " .. patient_name_for_label())
  loomis.play_sound(0, 0.3, false)
end

local function take_label()
  if not label_printed then return end
  clear_label_ui()
  remove_prop("label")
  holding_label = true
  toast("LABEL IN HAND")
  loomis.play_sound(0, 0.3, false)
end

local function assign_patient_room(patient)
  local used = {}
  for _, other in ipairs(patients) do
    if other ~= patient and not other.dead and not other.departed and other.room ~= nil then
      used[other.room] = true
    end
  end
  if sh.number >= 3 then
    local has_surgery = false
    for _, other in ipairs(patients) do
      if other.shift == sh.number and other.room == "bed-8" then has_surgery = true end
    end
    if not has_surgery and not used["bed-8"] then
      patient.room = "bed-8"
      return true
    end
  end
  local available = {}
  for _, room in ipairs(ROOMS) do
    local emergency_room = room == "bed-6" or room == "bed-7" or room == "bed-8"
    if not (emergency_room and sh.number < 3) and not used[room] then table.insert(available, room) end
  end
  if #available == 0 then return false end
  patient.room = available[math.random(1, #available)]
  return true
end

local function serve_patient(patient)
  if patient.running ~= nil and patient.running.type == "waitAtCounter" then
    assign_patient_room(patient)
    patient.running.outcome = "served"
  end
end

local function give_label_to_patient(patient)
  serve_patient(patient)
  if patient.is_anomaly then
    sh.anomalies_admitted += 1
    patient.admitted_anomaly = true
    change_sanity(player_sanity - 10)
    reveal_anomaly(patient)
    apply_mouth_scale(patient)
  end
  form_filled_out = false
  computer_processed_forms = false
  computer_processing = false
  computer_process_elapsed = 0
  computer_process_progress = 0
  label_printed = false
  holding_label = false
  update_computer_screen()
  if counter_patient == patient then
    counter_patient = nil
    next_arrival_tick = tick_count + 15
  end
  toast("LABEL GIVEN TO " .. patient.name)
  narrate(patient.name, "THANK YOU!")
  loomis.play_sound(0, 0.45, false)
end

local function reset_reception_flow()
  if forms_shown then hide_forms() end
  if label_printed then
    clear_label_ui()
    remove_prop("label")
  else
    clear_label_ui()
  end
  form_filled_out = false
  computer_processed_forms = false
  computer_processing = false
  computer_process_elapsed = 0
  computer_process_progress = 0
  label_printed = false
  holding_label = false
  update_computer_screen()
end

local function reject_counter_patient()
  local patient = counter_patient
  if patient == nil or patient.dead or patient.departed then return false end
  if not patient.at_counter or patient.running == nil or patient.running.type ~= "waitAtCounter" or patient.running.outcome ~= nil then
    return false
  end
  patient.running.outcome = "rejected"
  finish_patient(patient, "rejected")
  counter_patient = nil
  next_arrival_tick = tick_count + 30
  reset_reception_flow()
  if patient.is_anomaly then
    reveal_anomaly(patient)
    apply_mouth_scale(patient)
    narrate(patient.name, "WE WILL FIND ANOTHER WAY IN.")
    toast("ANOMALY TURNED AWAY")
  else
    narrate(patient.name, "I WILL GO SOMEWHERE ELSE.")
    toast("PATIENT TURNED AWAY")
  end
  loomis.play_sound(0, 0.25, false)
  return true
end

local function toggle_shutter()
  shutter_closed = not shutter_closed
  if shutter_closed then
    toast("SHUTTER CLOSED")
  else
    next_arrival_tick = tick_count + 15
    toast("SHUTTER OPEN")
  end
  if ui.shutter_button ~= 0 then
    if shutter_closed then
      loomis.set_vector(ui.shutter_button, "render.MeshInstance3D", "tint", { 0.20, 0.72, 0.34, 1 })
    else
      loomis.set_vector(ui.shutter_button, "render.MeshInstance3D", "tint", { 0.86, 0.16, 0.13, 1 })
    end
  end
  loomis.play_sound(0, 0.2, false)
end

local function interact_prop(id)
  if id == "emergency" then
    handle_emergency_use()
    return
  end
  if id == "extinguisher" then
    if add_inventory_item({ kind = "extinguisher", label = "Fire Extinguisher", short = "Extinguisher" }) then
      set_extinguisher_mounted(false)
      toast("TOOK FIRE EXTINGUISHER FROM THE BRACKET")
      loomis.play_sound(0, 0.2, false)
    end
    return
  end
  if id == "bracket" then
    local extinguisher_slot = nil
    for index, item in ipairs(inventory) do
      if item.kind == "extinguisher" then
        extinguisher_slot = index
        break
      end
    end
    if extinguisher_slot == nil then
      toast("NOTHING TO PUT BACK")
      return
    end
    active_slot = extinguisher_slot
    remove_active_item()
    set_extinguisher_mounted(true)
    toast("RETURNED FIRE EXTINGUISHER - SLOT FREED")
    loomis.play_sound(0, 0.2, false)
    return
  end
  if id == "xray-machine" then
    mg.start_xray(ward_patient(6))
    return
  end
  if id == "heart-monitor" then
    mg.start_heart(ward_patient(7))
    return
  end
  if id == "class-terminal" then
    prog.open_menu()
    return
  end
  local machine_ward = tonumber(string.match(id, "^ward%-machine%-(%d+)$"))
  if machine_ward ~= nil then
    use_dna_machine(machine_ward)
    return
  end
  local computer_ward = tonumber(string.match(id, "^ward%-computer%-(%d+)$"))
  if computer_ward ~= nil then
    use_ward_computer(computer_ward)
    return
  end
  local perk_id = string.match(id, "^perk%-(.+)$")
  if perk_id ~= nil and PERK_PRICES[perk_id] ~= nil then
    buy_perk(perk_id)
    return
  end
  local surgery_item = string.match(id, "^surgery%-item:(.+)$")
  if surgery_item ~= nil then
    local short = if surgery_item == "Antibiotics" then "Antibiotic" else surgery_item
    if add_inventory_item({ kind = "medicine", label = surgery_item, short = short }) then
      toast("TOOK " .. string.upper(surgery_item))
      loomis.play_sound(0, 0.2, false)
    end
    return
  end
  local picked_medicine = string.match(id, "^medicine:(.+):%d+%-%d+$")
  if picked_medicine ~= nil then
    if add_inventory_item({ kind = "medicine", label = picked_medicine, short = picked_medicine }) then
      toast("PICKED UP " .. string.upper(picked_medicine))
      loomis.play_sound(0, 0.2, false)
    end
    return
  end
  local consumable_id = string.match(id, "^consumable%-(.+)$")
  if consumable_id ~= nil and CONSUMABLE_PRICES[consumable_id] ~= nil then
    buy_consumable(consumable_id)
    return
  end
  if id == "camera" then
    local waiting = counter_patient ~= nil and not counter_patient.dead and not counter_patient.departed and
      counter_patient.at_counter and counter_patient.running ~= nil and counter_patient.running.type == "waitAtCounter" and
      counter_patient.running.outcome == nil
    if not waiting then
      toast("NO PATIENT AT THE COUNTER")
      loomis.play_sound(0, 0.2, false)
      return
    end
    if not forms_shown and not form_filled_out then
      show_forms()
    end
    if counter_patient.photo_clue then
      set_hud(1, counter_patient.photo_text or "RECEPTION PHOTO: THE PATIENT CASTS TWO SHADOWS.")
    else
      set_hud(1, "RECEPTION PHOTO: NOTHING UNUSUAL.")
    end
    toast("PHOTOGRAPHED RECEPTION")
    loomis.play_sound(7, 0.55, false)
  elseif id == "forms" then
    fill_out_forms()
  elseif id == "computer" then
    if computer_processed_forms then
      toast("FORMS ALREADY PROCESSED")
    elseif computer_processing then
      toast("FORMS ARE STILL PROCESSING")
    elseif not form_filled_out then
      toast("FILL OUT THE FORMS FIRST")
    else
      computer_processing = true
      computer_process_elapsed = 0
      computer_process_progress = 0
      update_computer_screen()
      toast("PROCESSING FORMS...")
      loomis.play_sound(3, 0.4, false)
    end
  elseif id == "printer" then
    if computer_processed_forms then
      print_label()
    elseif computer_processing then
      toast("FORMS ARE STILL PROCESSING")
    else
      toast("COMPUTER HAS NOT PROCESSED FORMS YET")
    end
  elseif id == "label" then
    take_label()
  elseif id == "shutter" then
    toggle_shutter()
  end
end

local function interact_patient(patient)
  if patient.running ~= nil and patient.running.type == "waitInBed" then
    if patient.is_surgery then
      handle_surgery_patient(patient)
    elseif patient.ward_number == 6 or patient.ward_number == 7 then
      if patient.recovery_running or patient.recovery_done then
        narrate(patient.name, "I am starting to feel better.")
      elseif not patient.minigame_done then
        if patient.ward_number == 6 then
          narrate(patient.name, "Please run the X-ray first.")
          toast("USE THE X-RAY MACHINE")
        else
          narrate(patient.name, "Please connect the heart monitor first.")
          toast("USE THE HEART MONITOR")
        end
      elseif active_item() ~= nil and active_item().kind == "medicine" then
        local item = remove_active_item()
        apply_medicine_to_patient(patient, item.label)
      else
        narrate(patient.name, "Please bring me " .. (patient.treatment or "my treatment") .. ".")
      end
    elseif patient.recovery_running or patient.recovery_done then
      narrate(patient.name, "I am starting to feel better.")
    elseif active_item() ~= nil and active_item().kind == "medicine" then
      local item = remove_active_item()
      apply_medicine_to_patient(patient, item.label)
    elseif not patient.blood_taken then
      patient.blood_taken = true
      refresh_ward_ui(patient.ward_number)
      narrate(patient.name, "Ouch")
      toast("BLOOD SAMPLE TAKEN")
      loomis.play_sound(1, 0.55, false)
    else
      narrate(patient.name, "Please help me, doctor.")
    end
  elseif holding_label then
    give_label_to_patient(patient)
  else
    narrate(patient.name, "PLEASE HELP ME CHECK IN.")
  end
end

local INTERACT_LAYER = 4
local INTERACT_REACH = 4.0

local function camera_ray()
  if ui.camera_entity == 0 or not loomis.is_alive(ui.camera_entity) then
    ui.camera_entity = loomis.find("Player Camera")
  end
  if ui.camera_entity == 0 or not loomis.is_alive(ui.camera_entity) then return nil end
  local eye = loomis.get_vector(ui.camera_entity, "render.Camera3D", "eye")
  local target = loomis.get_vector(ui.camera_entity, "render.Camera3D", "target")
  if eye == nil or target == nil then return nil end
  local dx = target[1] - eye[1]
  local dy = target[2] - eye[2]
  local dz = target[3] - eye[3]
  local length = math.sqrt(dx * dx + dy * dy + dz * dz)
  if length <= 0.0001 then return nil end
  return { eye[1], eye[2], eye[3], dx / length, dy / length, dz / length }
end

local function update_interaction()
  if sh.phase ~= "active" or perks_open or mg.kind ~= nil or dbg.open or prog.open then
    current_target = nil
    set_hud(0, "")
    return
  end
  local target = nil
  local ray = camera_ray()
  if ray ~= nil then
    local hit = loomis.raycast3d(ray[1], ray[2], ray[3], ray[4], ray[5], ray[6], INTERACT_REACH, INTERACT_LAYER)
    if hit ~= nil then
      local entity = hit.entity
      local prop = prop_by_entity[entity]
      if prop ~= nil and loomis.is_alive(entity) then
        local label = prop.label
        if prop.id == "emergency" and em.current ~= nil and (em.current.kind == "fire" or em.current.kind == "burning") then
          local has_extinguisher = false
          for _, item in ipairs(inventory) do
            if item.kind == "extinguisher" then has_extinguisher = true break end
          end
          if em.current.kind == "burning" then
            label = if has_extinguisher then "EXTINGUISH BURNING PATIENT" else "BURNING PATIENT - TAKE EXTINGUISHER"
          else
            label = if has_extinguisher then "EXTINGUISH FIRE" else "FIRE - TAKE WALL EXTINGUISHER"
          end
        elseif prop.id == "bracket" and not em.extinguisher_mounted then
          local has_extinguisher = false
          for _, item in ipairs(inventory) do
            if item.kind == "extinguisher" then has_extinguisher = true break end
          end
          label = if has_extinguisher then "PUT BACK FIRE EXTINGUISHER (FREE SLOT)" else "EMPTY FIRE EXTINGUISHER BRACKET"
        end
        target = { kind = "prop", id = prop.id, label = label }
      else
        for _, patient in ipairs(patients) do
          if patient.entity == entity and patient.running ~= nil then
            if patient.running.type == "waitAtCounter" then
              local label = if holding_label then "GIVE LABEL TO " .. patient.name else "TALK TO " .. patient.name
              target = { kind = "patient", patient = patient, label = label }
              break
            elseif patient.running.type == "waitInBed" then
              local label
              if patient.is_surgery then
                local item = active_item()
                if patient.recovery_running or patient.recovery_done then
                  label = "PATIENT RECOVERING"
                elseif item ~= nil and item.kind == "medicine" then
                  label = "GIVE " .. string.upper(item.label) .. " TO " .. patient.name
                elseif not patient.surgery_started then
                  label = "START SURGERY WITH IV DROPS"
                elseif (patient.surgery_stage or 2) <= 4 then
                  local required = (patient.surgery_sequence or {})[patient.surgery_stage or 2] or "ITEM"
                  label = "SURGERY: GIVE " .. string.upper(required)
                else
                  local parts = {}
                  for _, name in ipairs(patient.surgery_remaining or {}) do table.insert(parts, string.upper(name)) end
                  label = "SURGERY FINAL: " .. table.concat(parts, " + ")
                end
              elseif patient.recovery_running or patient.recovery_done then
                label = "PATIENT RECOVERING"
              elseif patient.ward_number == 6 or patient.ward_number == 7 then
                local item = active_item()
                if not patient.minigame_done then
                  if patient.ward_number == 6 then
                    label = "X-RAY REQUIRED - USE MACHINE"
                  else
                    label = "HEART SCAN REQUIRED - USE MONITOR"
                  end
                elseif item ~= nil and item.kind == "medicine" then
                  label = "GIVE " .. string.upper(item.label) .. " TO " .. patient.name
                else
                  label = "TREAT " .. string.upper(patient.problem or "PATIENT")
                end
              elseif active_item() ~= nil and active_item().kind == "medicine" then
                label = "GIVE " .. string.upper(active_item().label) .. " TO " .. patient.name
              elseif patient.blood_taken then
                label = "TALK TO " .. patient.name
              else
                label = "TAKE BLOOD FROM " .. patient.name
              end
              target = { kind = "patient", patient = patient, label = label }
              break
            end
          end
        end
      end
      if target == nil then
        local door = door_by_entity[entity]
        if door ~= nil and loomis.is_alive(entity) then
          target = {
            kind = "door",
            door = door,
            label = if door.target_open then "CLOSE DOOR" else "OPEN DOOR",
          }
        end
      end
    end
  end
  if target == nil and ray ~= nil then
    -- Perk counter items are thin voxel sprites sitting just in front of the counter;
    -- if the ray clips the counter behind them, fall back to a small cone around the item.
    local best_dist = 0.28
    for _, prop in pairs(props) do
      if string.match(prop.id, "^perk%-") or string.match(prop.id, "^consumable%-") or string.match(prop.id, "^surgery%-item:") then
        if loomis.is_alive(prop.entity) then
          local px, py, pz = loomis.get_position3d(prop.entity)
          if px ~= nil then
            local vx, vy, vz = px - ray[1], py - ray[2], pz - ray[3]
            local along = vx * ray[4] + vy * ray[5] + vz * ray[6]
            if along > 0 and along <= INTERACT_REACH then
              local dx = vx - along * ray[4]
              local dy = vy - along * ray[5]
              local dz = vz - along * ray[6]
              local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
              if dist < best_dist then
                best_dist = dist
                target = { kind = "prop", id = prop.id, label = prop.label }
              end
            end
          end
        end
      end
    end
  end
  current_target = target
  if target ~= nil then
    set_hud(0, "E / CLICK: " .. target.label)
  else
    local item = active_item()
    if item ~= nil and (item.kind == "energy" or item.kind == "chocolate" or item.kind == "coffee") then
      set_hud(0, "E / CLICK: USE " .. string.upper(item.label))
    else
      set_hud(0, "")
    end
  end
end

local function update_computer_panel()
  local label, detail, value
  if computer_processed_forms then
    label = "FORMS READY"
    detail = "Use the label printer."
    value = 100
  elseif computer_processing then
    label = "PROCESSING FORMS"
    detail = "Please wait..."
    value = computer_process_progress
  elseif form_filled_out then
    label = "READY TO PROCESS"
    detail = "Press E on the computer."
    value = 0
  else
    label = "WAITING FOR FORMS"
    detail = "Fill out the forms at reception."
    value = 0
  end
  set_text(ui.computer_screen_status, "ui.Text", label)
  set_text(ui.computer_screen_detail, "ui.Text", detail)
  if ui.computer_screen_progress ~= nil and ui.computer_screen_progress ~= 0 and loomis.is_alive(ui.computer_screen_progress) then
    loomis.set_field(ui.computer_screen_progress, "ui.Range", "value", value)
  end
end

update_computer_screen = update_computer_panel

local function stepOf(ok, first, ...)
  if not ok then error("journey threw: " .. tostring(first), 0) end
  if first == nil then return nil end
  return { first, ... }
end

local function wrapAngle(angle)
  while angle > math.pi do angle -= 2 * math.pi end
  while angle < -math.pi do angle += 2 * math.pi end
  return angle
end

local function patient_world_position(patient)
  return wx(patient.at[1]), wz(patient.at[3])
end

local function move_patient(patient)
  local gx, gz = patient_world_position(patient)
  loomis.set_position3d(patient.entity, gx, patient.pose.stand_y, gz)
  loomis.set_vector(patient.entity, "render.Transform3D", "rotation", yaw_quat(patient.yaw))
  if patient.current_scale ~= patient.pose.stand_scale then
    local scale = patient.pose.stand_scale
    patient.current_scale = scale
    loomis.set_vector(patient.entity, "render.Scale3D", "scale", { scale, scale, scale })
    apply_mouth_scale(patient)
  end
end

local function turnToward(patient, target_yaw)
  local remaining = wrapAngle(target_yaw - patient.yaw)
  if math.abs(remaining) <= PATIENT_TURN_STEP then
    patient.yaw = target_yaw
    move_patient(patient)
    return true
  end
  patient.yaw += (if remaining < 0 then -1 else 1) * PATIENT_TURN_STEP
  move_patient(patient)
  return false
end

local function beginAction(patient, step)
  local name = step[1]
  if name == "walkTo" then
    return { type = name, x = step[2], z = step[3], facing = false }
  elseif name == "waitAtCounter" then
    patient.at_counter = true
    patient.patience_ticks_left = if patient.is_ambulance then 45 * TICKS_PER_SECOND else PATIENCE_TICKS
    return { type = name, ticks = 0, beingPatient = false }
  elseif name == "waitInBed" then
    begin_patient_care(patient, step[2])
    return { type = name }
  end
  error("journey asked for an unknown action " .. tostring(name))
end

local function tickAction(patient, running)
  if running.type == "walkTo" then
    local dx = running.x - patient.at[1]
    local dz = running.z - patient.at[3]
    local distance = math.sqrt(dx * dx + dz * dz)
    if distance <= PATIENT_STEP then
      patient.at[1] = running.x
      patient.at[3] = running.z
      move_patient(patient)
      return true
    end
    if not running.facing then
      running.facing = turnToward(patient, math.atan2(dx, dz))
      return false
    end
    patient.at[1] += (dx / distance) * PATIENT_STEP
    patient.at[3] += (dz / distance) * PATIENT_STEP
    move_patient(patient)
    return false
  elseif running.type == "waitAtCounter" then
    if running.outcome ~= nil then return true end
    if running.beingPatient then
      if running.ticks == 0 then narrate(patient.name, "") end
      running.ticks += 1
      if running.ticks > 2000 then
        running.beingPatient = false
        running.ticks = 0
      end
      return false
    end
    local lines = NAG_LINES
    if patient.is_anomaly and patient.anomaly_profile ~= nil then lines = patient.anomaly_profile.lines end
    local line = lines[running.ticks]
    if line ~= nil then narrate(patient.name, line) end
    running.ticks += 1
    return false
  elseif running.type == "waitInBed" then
    return patient.recovery_done == true
  end
  error("tickAction: unknown action")
end

local function finishValue(running)
  if running.type == "waitAtCounter" then return running.outcome end
  if running.type == "waitInBed" then return "recovered" end
  return nil
end

local function patientJourney(patient)
  Actions.walkTo(-267.0, -15.0)
  Actions.walkTo(-276.0, -15.0)
  local outcome = Actions.waitAtCounter()
  if outcome == "served" and patient.room ~= nil then
    local room = patient.room
    narrate(patient.name, "I WILL WAIT IN MY ROOM.")
    for _, waypoint_id in ipairs(ROOM_PATHS[room]) do
      local waypoint = WAYPOINTS[waypoint_id]
      Actions.walkTo(waypoint[1], waypoint[2])
    end
    local recovery = Actions.waitInBed(room)
    if recovery == "recovered" then
      -- Walk the room path backwards, then retrace check-in and leave the hospital.
      local path = ROOM_PATHS[room]
      for index = #path, 1, -1 do
        local waypoint = WAYPOINTS[path[index]]
        Actions.walkTo(waypoint[1], waypoint[2])
      end
      Actions.walkTo(-276.0, -15.0)
      Actions.walkTo(-267.0, -15.0)
      Actions.walkTo(PATIENT_ENTRY[1], PATIENT_ENTRY[3])
      narrate(patient.name, "THANK YOU! GOODBYE!")
      patient.departed = true
      despawn_patient_entity(patient)
    end
  elseif outcome == "walked_out" or outcome == "rejected" then
    Actions.walkTo(-267.0, -15.0)
    Actions.walkTo(PATIENT_ENTRY[1], PATIENT_ENTRY[3])
    patient.departed = true
    despawn_patient_entity(patient)
  end
end

spawn_patient = function()
  local id = "patient:" .. tostring(next_patient_id)
  next_patient_id += 1
  local kind = PATIENT_TYPES[(next_patient_index % #PATIENT_TYPES) + 1]
  next_patient_index += 1
  local at = { PATIENT_ENTRY[1], PATIENT_ENTRY[2], PATIENT_ENTRY[3] }
  local gx, gz = wx(at[1]), wz(at[3])
  local pose = {
    stand_scale = kind.stand_scale,
    stand_y = kind.stand_y,
    lie_scale = kind.lie_scale,
    half_depth = kind.half_depth,
  }
  local entity = spawn_mesh(kind.mesh, gx, pose.stand_y, gz, pose.stand_scale, math.pi)
  local is_ambulance = sh.ambulance and not sh.ambulance_arrived and sh.spawned >= 1
  if is_ambulance then sh.ambulance_arrived = true end
  local anomaly_chance = if sh.number <= 1 then 0.0 else 0.45
  local is_anomaly = math.random() < anomaly_chance
  if dbg.force_profile ~= nil then is_anomaly = true end
  local profile = nil
  if is_anomaly then
    if dbg.force_profile ~= nil then
      for _, candidate in ipairs(ANOMALY_PROFILES) do
        if candidate.id == dbg.force_profile then
          profile = candidate
          break
        end
      end
      dbg.force_profile = nil
    end
    if profile == nil then
      local total_weight = 0
      for _, candidate in ipairs(ANOMALY_PROFILES) do
        if (candidate.min_shift or 1) <= sh.number then total_weight += candidate.weight or 1 end
      end
      local roll = math.random() * total_weight
      for _, candidate in ipairs(ANOMALY_PROFILES) do
        if (candidate.min_shift or 1) <= sh.number then
          roll -= candidate.weight or 1
          if roll <= 0 then
            profile = candidate
            break
          end
        end
      end
      profile = profile or ANOMALY_PROFILES[1]
    end
  end
  local patient = {
    id = id,
    name = kind.name,
    entity = entity,
    pose = pose,
    at = at,
    yaw = math.pi,
    room = nil,
    ward_number = 0,
    co = nil,
    step = nil,
    running = nil,
    blood_taken = false,
    dna_running = false,
    dna_elapsed = 0,
    dna_progress = 0,
    dna_done = false,
    diagnosis_shown = false,
    problem = nil,
    treatment = nil,
    recovery_running = false,
    recovery_ticks_left = 0,
    recovery_last_second = -1,
    recovery_done = false,
    dead = false,
    departed = false,
    shift = sh.number,
    outcome = nil,
    at_counter = false,
    is_ambulance = is_ambulance,
    patience_ticks_left = if is_ambulance then 45 * TICKS_PER_SECOND else PATIENCE_TICKS,
    is_anomaly = is_anomaly,
    anomaly_profile = profile,
    anomaly_drain = if profile ~= nil then (profile.drain or 1) else 1,
    photo_clue = profile ~= nil and math.random() < (profile.photo_chance or 0.65),
    photo_text = if profile ~= nil then profile.photo_text else nil,
    anomaly_revealed = false,
    stretch_factor = 1,
    stretch_until = 0,
    track_yaw = nil,
    mouth_entity = 0,
    mouth_base_scale = kind.mouth_scale,
    mouth_open = 0,
    mouth_until = 0,
    next_clue_tick = nil,
    current_scale = pose.stand_scale,
  }
  if is_anomaly and profile ~= nil and (profile.id == "mouth" or profile.id == "mimic" or profile.id == "extra_limb") then
    create_mouth_overlay(patient, kind)
  end
  sh.spawned += 1
  counter_patient = patient
  patient.co = coroutine.create(function() patientJourney(patient) end)
  patient.step = stepOf(coroutine.resume(patient.co))
  table.insert(patients, patient)
  if is_ambulance then
    toast("AMBULANCE ARRIVAL: CRITICAL PATIENT")
    loomis.play_sound(2, 0.5, false)
  end
  return patient
end

local function update_patient_journey(patient)
  if patient.dead or patient.departed then return end
  if coroutine.status(patient.co) == "dead" then return end
  if patient.running == nil then
    patient.running = beginAction(patient, patient.step)
  end
  if not tickAction(patient, patient.running) then return end
  local finished = patient.running
  patient.running = nil
  patient.step = stepOf(coroutine.resume(patient.co, finishValue(finished)))
end

local function update_patients()
  for _, patient in ipairs(patients) do
    update_patient_journey(patient)
  end
end

local function update_patience_hud()
  local patient = counter_patient
  local waiting = sh.phase == "active" and patient ~= nil and not patient.dead and not patient.departed and
    patient.at_counter and patient.running ~= nil and patient.running.type == "waitAtCounter" and patient.running.outcome == nil
  if not waiting then
    if patience_hud_visible then
      patience_hud_visible = false
      patience_hud_text = ""
      if ui.hud_patience ~= 0 then loomis.set_field(ui.hud_patience, "ui.Layout", "visible", false) end
      set_text(ui.hud_patience, "ui.Text", "")
    end
    return
  end
  local seconds = math.max(0, math.ceil(patient.patience_ticks_left / TICKS_PER_SECOND))
  local text = string.format("%s IS WAITING  %02d:%02d", patient.name, math.floor(seconds / 60), seconds % 60)
  if not patience_hud_visible then
    patience_hud_visible = true
    loomis.set_field(ui.hud_patience, "ui.Layout", "visible", true)
  end
  if text ~= patience_hud_text then
    patience_hud_text = text
    set_text(ui.hud_patience, "ui.Text", text)
  end
end

local function update_inventory_hud()
  for slot = 1, INVENTORY_CAPACITY do
    local label = ui.inventory_labels[slot]
    if label ~= nil and label ~= 0 then
      local item = inventory[slot]
      local text
      if item == nil then
        text = tostring(slot) .. " EMPTY"
      else
        text = (if slot == active_slot then "*" else "") .. tostring(slot) .. " " .. item.short
      end
      set_text(label, "ui.Text", text)
    end
  end
end

active_item = function()
  return inventory[active_slot]
end

add_inventory_item = function(item)
  if #inventory >= INVENTORY_CAPACITY then
    toast("INVENTORY FULL")
    return false
  end
  table.insert(inventory, item)
  active_slot = #inventory
  update_inventory_hud()
  return true
end

remove_active_item = function()
  local item = inventory[active_slot]
  if item == nil then return nil end
  table.remove(inventory, active_slot)
  if active_slot > #inventory then active_slot = math.max(1, #inventory) end
  update_inventory_hud()
  return item
end

select_inventory_slot = function(slot)
  active_slot = math.max(1, math.min(INVENTORY_CAPACITY, slot))
  update_inventory_hud()
end

update_wallet_hud = function()
  if ui.hud_wallet ~= 0 then
    set_text(ui.hud_wallet, "ui.Text", string.format("$%d  AC %d  SAN %d", wallet_cash, wallet_coins, player_sanity))
  end
end

update_sanity_feedback = function()
  if ui.sanity_overlay ~= 0 and loomis.is_alive(ui.sanity_overlay) then
    if sh.phase ~= "active" or player_sanity >= 60 then
      loomis.set_field(ui.sanity_overlay, "ui.Layout", "visible", false)
    else
      local intensity = math.min(1, (60 - player_sanity) / 60)
      local pulse = 0.5 + 0.5 * math.sin(tick_count * 0.008)
      local alpha = 0.05 + intensity * (0.14 + pulse * 0.12)
      loomis.set_field(ui.sanity_overlay, "ui.Layout", "visible", true)
      loomis.set_vector(ui.sanity_overlay, "ui.Style", "background", { 0.32, 0.02, 0.12, alpha })
    end
  end
end

change_sanity = function(value)
  player_sanity = math.max(0, math.min(100, value))
  update_wallet_hud()
  update_sanity_feedback()
  if player_sanity <= 0 then trigger_sanity_collapse() end
end

local function update_emergency_hud()
  if ui.hud_emergency == 0 or not loomis.is_alive(ui.hud_emergency) then return end
  if em.current == nil then
    loomis.set_field(ui.hud_emergency, "ui.Layout", "visible", false)
    set_text(ui.hud_emergency, "ui.Text", "")
    return
  end
  local seconds = math.max(0, math.ceil(em.current.ticks_left / TICKS_PER_SECOND))
  local kind_label = "FAINTED PATIENT"
  if em.current.kind == "fire" then
    kind_label = "FIRE"
  elseif em.current.kind == "burning" then
    kind_label = "BURNING PATIENT"
  end
  local text = string.format("EMERGENCY: %s - %s  %02d:%02d", kind_label, em.current.location, math.floor(seconds / 60), seconds % 60)
  loomis.set_field(ui.hud_emergency, "ui.Layout", "visible", true)
  set_text(ui.hud_emergency, "ui.Text", text)
end

local function clear_emergency()
  if em.current == nil then return end
  if em.current.fire_entities ~= nil then
    for _, fire in ipairs(em.current.fire_entities) do
      if loomis.is_alive(fire) then loomis.despawn(fire) end
    end
  end
  remove_prop("emergency")
  em.current = nil
  update_emergency_hud()
end

local function spawn_emergency(forced_kind)
  if em.current ~= nil or sh.phase ~= "active" then return end
  em.counter += 1
  local location = em.locations[math.random(1, #em.locations)]
  local waypoint = WAYPOINTS[location.waypoint]
  local gx, gz = wx(waypoint[1]), wz(waypoint[2])
  local emergency_extra = if prog.class_id == "paramedic" then 15 * TICKS_PER_SECOND else 0
  local emergency_kind = forced_kind or "fainted"
  if forced_kind == nil then
    if sh.number == 2 then
      emergency_kind = "fire"
    elseif sh.number >= 3 then
      local roll = math.random(1, 3)
      if roll == 2 then
        emergency_kind = "fire"
      elseif roll == 3 then
        emergency_kind = "burning"
      end
    end
  end
  if emergency_kind == "burning" then
    local kind = PATIENT_TYPES[math.random(1, #PATIENT_TYPES)]
    local start_x, start_z = wx(PATIENT_ENTRY[1]), wz(PATIENT_ENTRY[3])
    local target_x, target_z = wx(-276), wz(-15)
    local entity = spawn_mesh(kind.mesh, start_x, kind.stand_y, start_z, kind.stand_scale, math.pi)
    local fires = {}
    local fire_scale = 8.0 / math.max(kind.stand_scale, 0.01)
    for i = 0, 1 do
      local fire = spawn_mesh("fire", 0, 0, 0, 0.0001, 0)
      loomis.set_field(fire, "render.MeshInstance3D", "layer_mask", 2)
      loomis.insert(fire, "render.LocalTransform3D")
      loomis.set_vector(fire, "render.LocalTransform3D", "position", { 0, 0.7, 0 })
      loomis.set_vector(fire, "render.LocalTransform3D", "rotation", yaw_quat(i * math.pi / 2))
      loomis.set_vector(fire, "render.LocalTransform3D", "scale", { fire_scale, fire_scale, fire_scale })
      loomis.set_parent(fire, entity)
      table.insert(fires, fire)
    end
    local label = "EXTINGUISH PATIENT"
    add_prop("emergency", label, entity)
    em.current = {
      entity = entity,
      fire_entities = fires,
      label = label,
      location = "LOBBY",
      ticks_left = 30 * TICKS_PER_SECOND + emergency_extra,
      kind = "burning",
      base_y = kind.stand_y,
      start_x = start_x,
      start_z = start_z,
      target_x = target_x,
      target_z = target_z,
      travel_ticks = 190,
      travel_elapsed = 0,
    }
    em.spawned = true
    toast("EMERGENCY: BURNING PATIENT RAN IN!")
    narrate("", "Use the fire extinguisher on the burning patient!")
    loomis.play_sound(2, 0.6, false)
    update_emergency_hud()
    return
  end
  if emergency_kind == "fire" then
    local entity = spawn_mesh("fire", gx, -0.02, gz, 12.0, math.pi / 2)
    local label = "EXTINGUISH FIRE"
    add_prop("emergency", label, entity)
    em.current = {
      entity = entity,
      label = label,
      location = location.name,
      ticks_left = em.duration_ticks + emergency_extra,
      kind = "fire",
    }
    em.spawned = true
    toast("EMERGENCY: FIRE IN " .. location.name)
    narrate("", "Grab the wall-mounted fire extinguisher and put out the fire!")
    loomis.play_sound(2, 0.6, false)
    update_emergency_hud()
    return
  end
  local kind = PATIENT_TYPES[math.random(1, #PATIENT_TYPES)]
  local pose = {
    stand_scale = kind.stand_scale,
    stand_y = kind.stand_y,
    lie_scale = kind.lie_scale,
    half_depth = kind.half_depth,
  }
  local entity = spawn_mesh(kind.mesh, gx, 0.03 + pose.half_depth, gz, pose.lie_scale, 0)
  local yaw = if math.random() < 0.5 then 0 else math.pi
  loomis.set_vector(entity, "render.Transform3D", "rotation", quat_mul(yaw_quat(yaw), x_quat(-math.pi / 2)))
  local label = "HELP FAINTED PATIENT"
  add_prop("emergency", label, entity)
  em.current = {
    entity = entity,
    label = label,
    location = location.name,
    ticks_left = em.duration_ticks + emergency_extra,
    kind = "fainted",
  }
  em.spawned = true
  toast("EMERGENCY: FAINTED PATIENT IN " .. location.name)
  narrate("", "Reach the fainted patient before time runs out!")
  loomis.play_sound(2, 0.6, false)
  update_emergency_hud()
end

handle_emergency_use = function()
  if em.current == nil then return end
  local where = em.current.location
  local current_kind = em.current.kind or "fainted"
  if current_kind == "fire" or current_kind == "burning" then
    local extinguisher_slot = nil
    for index, item in ipairs(inventory) do
      if item.kind == "extinguisher" then
        extinguisher_slot = index
        break
      end
    end
    if extinguisher_slot == nil then
      toast("NEED FIRE EXTINGUISHER - TAKE THE WALL ONE")
      loomis.play_sound(0, 0.2, false)
      return
    end
    select_inventory_slot(extinguisher_slot)
    clear_emergency()
    em.helped += 1
    if current_kind == "burning" then
      wallet_cash += 30
      change_sanity(player_sanity + 5)
      toast("BURNING PATIENT EXTINGUISHED  +$30")
      narrate("", "The burning patient is safe. Return the extinguisher when done.")
    else
      wallet_cash += 25
      change_sanity(player_sanity + 5)
      toast("FIRE EXTINGUISHED IN " .. where .. "  +$25")
      narrate("", "Fire out. Return the extinguisher to the wall bracket when done.")
    end
    loomis.play_sound(3, 0.5, false)
    return
  end
  clear_emergency()
  em.helped += 1
  wallet_cash += 20
  change_sanity(player_sanity + 5)
  toast("FAINTED PATIENT STABILIZED IN " .. where .. "  +$20")
  narrate("", "The fainted patient is stable now. Nice work.")
  loomis.play_sound(3, 0.5, false)
end

local function update_emergency()
  if sh.phase ~= "active" then
    if em.current ~= nil then clear_emergency() end
    return
  end
  if not em.spawned and tick_count >= em.next_tick and sh.spawned >= 1 then
    spawn_emergency()
  end
  if em.current ~= nil then
    if em.current.kind == "burning" then
      em.current.travel_elapsed = (em.current.travel_elapsed or 0) + 1
      local t = math.min(1, em.current.travel_elapsed / math.max(1, em.current.travel_ticks or 1))
      local x = em.current.start_x + (em.current.target_x - em.current.start_x) * t
      local z = em.current.start_z + (em.current.target_z - em.current.start_z) * t
      if em.current.entity ~= nil and loomis.is_alive(em.current.entity) then
        loomis.set_position3d(em.current.entity, x, em.current.base_y, z)
        local yaw = math.atan2(em.current.target_x - em.current.start_x, em.current.target_z - em.current.start_z)
        loomis.set_vector(em.current.entity, "render.Transform3D", "rotation", yaw_quat(yaw))
      end
    end
    em.current.ticks_left -= 1
    if em.current.ticks_left <= 0 then
      local timed_out_kind = em.current.kind or "fainted"
      clear_emergency()
      em.failed += 1
      if timed_out_kind == "fire" then
        toast("FIRE OUT OF CONTROL")
        narrate("", "You were too late. The fire spread through the room.")
        loomis.play_sound(0, 0.25, false)
        change_sanity(player_sanity - 30)
      elseif timed_out_kind == "burning" then
        toast("BURNING PATIENT COLLAPSED")
        narrate("", "You were too late. The burning patient did not survive.")
        loomis.play_sound(0, 0.25, false)
        change_sanity(player_sanity - 30)
      else
        toast("FAINTED PATIENT LOST")
        narrate("", "You were too late. The fainted patient was lost.")
        loomis.play_sound(0, 0.25, false)
        change_sanity(player_sanity - 25)
      end
    else
      update_emergency_hud()
    end
  end
end

local function update_perks_ui()
  if ui.perks_balance ~= 0 then set_text(ui.perks_balance, "ui.Text", string.format("Cash: $%d   Animal Coins: %d", wallet_cash, wallet_coins)) end
  local rows = {
    { id = "forms", owned = perk_fast_forms, button = ui.perk_fast_forms_button, label = ui.perk_fast_forms_label, text = "Fast Forms - $80" },
    { id = "dna", owned = perk_fast_dna, button = ui.perk_fast_dna_button, label = ui.perk_fast_dna_label, text = "Fast DNA - $110" },
    { id = "recovery", owned = perk_fast_recovery, button = ui.perk_fast_recovery_button, label = ui.perk_fast_recovery_label, text = "Fast Recovery - $115" },
  }
  for _, row in ipairs(rows) do
    if row.label ~= 0 then set_text(row.label, "ui.Text", if row.owned then "OWNED" else row.text) end
    if row.button ~= 0 then loomis.set_field(row.button, "ui.Button", "disabled", row.owned) end
  end
end

toggle_perks_shop = function()
end

close_perks_shop = function()
  if not perks_open then return end
  perks_open = false
  if ui.perks_overlay ~= 0 then loomis.set_field(ui.perks_overlay, "ui.Layout", "visible", false) end
end

buy_perk = function(id)
  local price = PERK_PRICES[id] or 0
  local owned = (id == "forms" and perk_fast_forms) or (id == "dna" and perk_fast_dna) or
    (id == "recovery" and perk_fast_recovery) or (id == "nerves" and prog.perk_nerves)
  if owned then return end
  if wallet_cash < price then
    toast("NOT ENOUGH CASH")
    loomis.play_sound(0, 0.2, false)
    return
  end
  wallet_cash -= price
  if id == "forms" then perk_fast_forms = true end
  if id == "dna" then perk_fast_dna = true end
  if id == "recovery" then perk_fast_recovery = true end
  if id == "nerves" then prog.perk_nerves = true end
  local perk_prop = props["perk-" .. id]
  if perk_prop ~= nil then
    prop_by_entity[perk_prop.entity] = nil
    props["perk-" .. id] = nil
    if loomis.is_alive(perk_prop.entity) then
      loomis.set_field(perk_prop.entity, "render.MeshInstance3D", "layer_mask", 0)
    end
  end
  update_wallet_hud()
  update_perks_ui()
  toast("PERK PURCHASED")
  loomis.play_sound(3, 0.4, false)
end

buy_consumable = function(id)
  local price = CONSUMABLE_PRICES[id] or 0
  if wallet_cash < price then
    toast("NOT ENOUGH CASH")
    loomis.play_sound(0, 0.2, false)
    return
  end
  if #inventory >= INVENTORY_CAPACITY then
    toast("INVENTORY FULL")
    loomis.play_sound(0, 0.2, false)
    return
  end
  local item
  if id == "energy" then
    item = { kind = "energy", label = "Energy Drink", short = "Energy" }
  elseif id == "coffee" then
    item = { kind = "coffee", label = "Coffee", short = "Coffee" }
  else
    item = { kind = "chocolate", label = "Chocolate", short = "Chocolate" }
  end
  wallet_cash -= price
  add_inventory_item(item)
  update_wallet_hud()
  toast("BOUGHT " .. string.upper(item.label))
  loomis.play_sound(3, 0.4, false)
end

local function consume_active_item()
  local item = active_item()
  if item == nil or (item.kind ~= "energy" and item.kind ~= "chocolate" and item.kind ~= "coffee") then return end
  remove_active_item()
  if item.kind == "energy" then
    energy_boost_ticks = (if prog.class_id == "paramedic" then 30 else 20) * TICKS_PER_SECOND
    if player_entity ~= nil then
      loomis.insert(player_entity, "first_person.SpeedModifier")
      loomis.set_field(player_entity, "first_person.SpeedModifier", "multiplier", 1.6)
    end
    toast("ENERGY DRINK - SPEED BOOST!")
    loomis.play_sound(6, 0.4, false)
  elseif item.kind == "chocolate" then
    change_sanity(player_sanity + 25)
    toast("CHOCOLATE - SANITY RESTORED")
    loomis.play_sound(3, 0.35, false)
  elseif item.kind == "coffee" then
    change_sanity(player_sanity + 30)
    toast("COFFEE - SANITY RESTORED")
    loomis.play_sound(3, 0.35, false)
  end
end

local function compute_shift_grade()
  if em.collapse then return "Critical" end
  if sh.died >= 2 then return "Critical" end
  if sh.died >= 1 or sh.normal_rejected > 0 or sh.normal_walked_out > 0 then return "Poor" end
  if sh.anomalies_admitted > 0 then return "Good" end
  return "Excellent"
end

local function update_report_texts()
  set_text(ui.shift_report_title, "ui.Text", "SHIFT " .. sh.number .. " COMPLETE")
  set_text(ui.shift_report_treated, "ui.Text", "Patients treated: " .. sh.treated)
  set_text(ui.shift_report_walked, "ui.Text", "Walked out: " .. sh.walked_out .. "   Turned away: " .. sh.rejected)
  set_text(ui.shift_report_rejected, "ui.Text", "Anomalies prevented: " .. sh.anomalies_prevented .. "   admitted: " .. sh.anomalies_admitted)
  set_text(ui.shift_report_anomalies, "ui.Text", "Diagnosis failures / deaths: " .. sh.died)
  set_text(ui.shift_report_died, "ui.Text", "Grade: " .. sh.grade)
  local emergency_text
  if em.collapse then
    emergency_text = "Sanity collapse: you blacked out"
  else
    emergency_text = "Emergencies handled: " .. em.helped .. "   failed: " .. em.failed
  end
  set_text(ui.shift_report_emergency, "ui.Text", emergency_text)
  set_text(ui.shift_report_reward, "ui.Text", "Reward: $" .. sh.cash_earned .. " + " .. sh.coins_earned .. " AC")
end

local function show_shift_report()
  close_perks_shop()
  prog.close()
  mg.close()
  clear_emergency()
  sh.phase = "report"
  counter_patient = nil
  sh.grade = compute_shift_grade()
  local grade_bonus = if sh.grade == "Excellent" then 50 elseif sh.grade == "Good" then 25 elseif sh.grade == "Poor" then 10 else 0
  sh.coins_earned = if sh.grade == "Excellent" then 5 elseif sh.grade == "Good" then 3 else 1
  sh.cash_earned = math.max(1, sh.treated * 30 + sh.anomalies_prevented * 10 + grade_bonus)
  wallet_cash += sh.cash_earned
  wallet_coins += sh.coins_earned
  update_wallet_hud()
  update_report_texts()
  loomis.set_field(ui.shift_report_overlay, "ui.Layout", "visible", true)
  set_hud(0, "")
  set_hud(1, "")
  set_hud(2, "")
  set_joystick_axis(touch_joystick, 0, 0)
  update_patience_hud()
  loomis.play_sound(2, 0.5, false)
end

trigger_sanity_collapse = function()
  if sh.phase ~= "active" then return end
  em.collapse = true
  sh.phase = "gameover"
  close_perks_shop()
  prog.close()
  mg.close()
  clear_emergency()
  reset_reception_flow()
  for _, patient in ipairs(patients) do
    if not patient.dead and not patient.departed then
      patient.dead = true
      patient.running = nil
      despawn_patient_entity(patient)
    end
  end
  player_sanity = 0
  update_wallet_hud()
  update_sanity_feedback()
  update_patience_hud()
  current_target = nil
  if ui.shift_report_overlay ~= 0 then loomis.set_field(ui.shift_report_overlay, "ui.Layout", "visible", false) end
  if ui.game_over_stats ~= 0 then
    set_text(ui.game_over_stats, "ui.Text", string.format("SHIFT %d   |   TREATED: %d   |   EMERGENCIES: %d", sh.number, sh.treated, em.helped))
  end
  if ui.game_over_overlay ~= 0 then loomis.set_field(ui.game_over_overlay, "ui.Layout", "visible", true) end
  set_hud(0, "")
  set_hud(1, "")
  set_hud(2, "")
  set_joystick_axis(touch_joystick, 0, 0)
  loomis.play_sound(1, 0.5, false)
end

prog.close = function()
  prog.open = false
  if ui.class_overlay ~= 0 then loomis.set_field(ui.class_overlay, "ui.Layout", "visible", false) end
end

prog.update_ui = function()
  if ui.class_balance ~= 0 then
    set_text(ui.class_balance, "ui.Text", "ANIMAL COINS: " .. tostring(wallet_coins))
  end
  for i, class in ipairs(prog.classes) do
    local label = ui.class_labels[i]
    if label ~= 0 then
      local text
      if prog.class_id == class.id then
        text = "EQUIPPED"
      elseif prog.unlocked[class.id] then
        text = "SELECT"
      else
        text = "UNLOCK " .. tostring(class.cost) .. " AC"
      end
      set_text(label, "ui.Text", text)
    end
  end
end

prog.open_menu = function()
  if sh.phase ~= "active" then
    toast("FINISH THE SHIFT FIRST")
    return
  end
  close_perks_shop()
  mg.close()
  dbg.hide()
  prog.open = true
  if ui.class_overlay ~= 0 then loomis.set_field(ui.class_overlay, "ui.Layout", "visible", true) end
  prog.update_ui()
  set_hud(0, "")
  set_joystick_axis(touch_joystick, 0, 0)
end

prog.handle_click = function(entity)
  if not prog.open then return false end
  if entity == ui.class_close_button then
    prog.close()
    return true
  end
  for i, class in ipairs(prog.classes) do
    if ui.class_buttons[i] == entity then
      if prog.class_id == class.id then return true end
      if prog.unlocked[class.id] then
        prog.class_id = class.id
        toast("CLASS SELECTED: " .. string.upper(class.id))
        loomis.play_sound(3, 0.35, false)
        prog.update_ui()
      elseif wallet_coins >= class.cost then
        wallet_coins -= class.cost
        prog.unlocked[class.id] = true
        prog.class_id = class.id
        update_wallet_hud()
        toast("UNLOCKED CLASS: " .. string.upper(class.id))
        loomis.play_sound(3, 0.45, false)
        prog.update_ui()
      else
        toast("NOT ENOUGH ANIMAL COINS")
        loomis.play_sound(0, 0.2, false)
      end
      return true
    end
  end
  return false
end

restart_game = function()
  local keep_coins = wallet_coins
  local keep_class = prog.class_id
  local keep_unlocked = prog.unlocked
  local keep_nerves = prog.perk_nerves
  local keep_forms = perk_fast_forms
  local keep_dna = perk_fast_dna
  local keep_recovery = perk_fast_recovery
  if ui.game_over_overlay ~= 0 then loomis.set_field(ui.game_over_overlay, "ui.Layout", "visible", false) end
  prog.close()
  reset_reception_flow()
  clear_emergency()
  mg.close()
  if player_entity ~= nil and loomis.is_alive(player_entity) then
    loomis.set_position3d(player_entity, -1.90, 0.50, 1.80)
  end
  M.on_start(player_entity)
  wallet_coins = keep_coins
  prog.class_id = keep_class
  prog.unlocked = keep_unlocked
  prog.perk_nerves = keep_nerves
  perk_fast_forms = keep_forms
  perk_fast_dna = keep_dna
  perk_fast_recovery = keep_recovery
  prog.roll_stock()
  bind_perk_items()
  update_wallet_hud()
  prog.update_ui()
end

local function check_shift_complete()
  if sh.phase ~= "active" then return end
  if em.current ~= nil then return end
  if sh.spawned < sh.target or sh.resolved < sh.target then return end
  for _, patient in ipairs(patients) do
    if not patient.dead and not patient.departed then return end
  end
  show_shift_report()
end

local function begin_shift(number)
  mg.close()
  prog.close()
  sh.number = number
  sh.target = SHIFT_PATIENT_COUNTS[math.min(number, #SHIFT_PATIENT_COUNTS)]
  sh.spawned = 0
  sh.resolved = 0
  sh.treated = 0
  sh.walked_out = 0
  sh.died = 0
  sh.rejected = 0
  sh.anomalies_prevented = 0
  sh.anomalies_admitted = 0
  sh.normal_rejected = 0
  sh.normal_walked_out = 0
  sh.ambulance = number >= 3 and number % 3 == 0
  sh.ambulance_arrived = false
  em.helped = 0
  em.failed = 0
  em.collapse = false
  sh.grade = ""
  sh.cash_earned = 0
  sh.coins_earned = 0
  em.current = nil
  em.spawned = false
  em.next_tick = tick_count + em.first_delay_ticks
  em.drain_ticks = 0
  em.whisper_tick = tick_count + 5 * TICKS_PER_SECOND
  update_emergency_hud()
  sh.phase = "active"
  counter_patient = nil
  next_arrival_tick = 0
  shutter_closed = false
  shutter_progress = 0
  if ui.shutter_entity ~= 0 then loomis.set_position3d(ui.shutter_entity, -0.43, SHUTTER_OPEN_Y, 1.27) end
  if ui.shutter_button ~= 0 then
    loomis.set_vector(ui.shutter_button, "render.MeshInstance3D", "tint", { 0.86, 0.16, 0.13, 1 })
  end
  patience_hud_visible = false
  patience_hud_text = ""
  patients = {}
  next_patient_id = 0
  next_patient_index = 0
  current_target = nil
  reset_room_doors()
  if ui.shift_report_overlay ~= 0 then loomis.set_field(ui.shift_report_overlay, "ui.Layout", "visible", false) end
  if ui.hud_patience ~= 0 then loomis.set_field(ui.hud_patience, "ui.Layout", "visible", false) end
  set_text(ui.hud_patience, "ui.Text", "")
  reset_reception_flow()
  prog.roll_stock()
  bind_perk_items()
  for _, def in ipairs(WARD_DEFS) do
    local ward = wards[def.number]
    if ward ~= nil then
      ward.patient = nil
      refresh_ward_ui(def.number)
    end
  end
  update_surgery_screen(nil)
  set_hud(0, "")
  set_hud(1, "")
  set_hud(2, "")
  spawn_patient()
  if sh.ambulance then
    toast("AMBULANCE SHIFT - CRITICAL PATIENT INBOUND")
    loomis.play_sound(2, 0.5, false)
  end
  update_patience_hud()
end

start_next_shift = function()
  if sh.phase ~= "report" then return end
  begin_shift(sh.number + 1)
end

local function fixed_tick()
  tick_count += 1
  if sh.phase == "active" and not shutter_closed and counter_patient == nil and sh.spawned < sh.target and tick_count >= next_arrival_tick then
    spawn_patient()
  end
  update_patients()
  update_room_doors()
  if sh.phase == "active" and shutter_closed then
    reject_counter_patient()
  end
  update_anomaly_clues()
  for _, patient in ipairs(patients) do
    if not patient.dead and not patient.departed then
      update_patient_mouth(patient)
      if patient.is_surgery and patient.surgery_started and not patient.surgery_done and not patient.recovery_running then
        patient.surgery_ticks_left = math.max(0, (patient.surgery_ticks_left or 0) - 1)
        local seconds = math.ceil(patient.surgery_ticks_left / TICKS_PER_SECOND)
        if seconds ~= patient.surgery_last_second then
          patient.surgery_last_second = seconds
          update_surgery_screen(patient)
        end
        if patient.surgery_ticks_left <= 0 then
          fail_surgery(patient, "TIME RAN OUT")
        end
      end
      if patient.dna_running then
        local dna_ticks = if perk_fast_dna then 4 * TICKS_PER_SECOND else DNA_PROCESS_TICKS
        patient.dna_elapsed += 1
        local next_progress = math.floor((patient.dna_elapsed / dna_ticks) * 100)
        if patient.dna_elapsed >= dna_ticks then
          patient.dna_elapsed = dna_ticks
          patient.dna_progress = 100
          patient.dna_running = false
          patient.dna_done = true
          refresh_ward_ui(patient.ward_number)
          toast(patient.name .. "'S DNA ANALYSIS COMPLETE")
          loomis.play_sound(6, 0.45, false)
        elseif next_progress ~= patient.dna_progress then
          patient.dna_progress = next_progress
          refresh_ward_ui(patient.ward_number)
        end
      end
      if patient.recovery_running then
        patient.recovery_ticks_left = math.max(0, patient.recovery_ticks_left - 1)
        local seconds = math.ceil(patient.recovery_ticks_left / TICKS_PER_SECOND)
        if seconds ~= patient.recovery_last_second then
          patient.recovery_last_second = seconds
          refresh_ward_ui(patient.ward_number)
          if patient.is_surgery then update_surgery_screen(patient) end
        end
        if patient.recovery_ticks_left <= 0 then
          patient.recovery_running = false
          patient.recovery_done = true
          finish_patient(patient, "treated")
          local ward = wards[patient.ward_number]
          if ward ~= nil then
            if ward.wall_detail ~= 0 then set_text(ward.wall_detail, "ui.Text", "RECOVERED!") end
            ward.patient = nil
          end
          if patient.is_surgery then update_surgery_screen(patient) end
          toast(patient.name .. " HAS RECOVERED")
          narrate(patient.name, "I FEEL BETTER! THANK YOU!")
          loomis.play_sound(0, 0.35, false)
        end
      end
    end
  end
  if sh.phase == "active" and counter_patient ~= nil then
    local patient = counter_patient
    if not patient.dead and not patient.departed and patient.at_counter and patient.running ~= nil and
      patient.running.type == "waitAtCounter" and patient.running.outcome == nil then
      patient.patience_ticks_left = math.max(0, patient.patience_ticks_left - 1)
      if patient.patience_ticks_left <= 0 then
        patient.running.outcome = "walked_out"
        finish_patient(patient, "walked_out")
        if patient.is_anomaly then
          reveal_anomaly(patient)
          apply_mouth_scale(patient)
        end
        counter_patient = nil
        next_arrival_tick = tick_count + 30
        reset_reception_flow()
        narrate(patient.name, "I CAN'T WAIT ANY LONGER!")
        toast(patient.name .. " LEFT THE WAITING ROOM")
        loomis.play_sound(0, 0.2, false)
      end
    end
  end
  local shutter_target = if shutter_closed then 1.0 else 0.0
  if shutter_progress ~= shutter_target then
    shutter_progress += (shutter_target - shutter_progress) * 0.28
    if math.abs(shutter_progress - shutter_target) < 0.005 then shutter_progress = shutter_target end
    if ui.shutter_entity ~= 0 then
      local y = SHUTTER_OPEN_Y + (SHUTTER_CLOSED_Y - SHUTTER_OPEN_Y) * shutter_progress
      loomis.set_position3d(ui.shutter_entity, -0.43, y, 1.27)
    end
  end
  if energy_boost_ticks > 0 then
    energy_boost_ticks -= 1
    if energy_boost_ticks == 0 and player_entity ~= nil then
      loomis.set_field(player_entity, "first_person.SpeedModifier", "multiplier", 1.0)
      toast("SPEED BOOST ENDED")
    end
  end
  local admitted_anomalies = 0
  for _, patient in ipairs(patients) do
    if patient.admitted_anomaly and not patient.dead and not patient.departed and not patient.recovery_done then
      admitted_anomalies += (patient.anomaly_drain or 1) * (if prog.perk_nerves then 0.5 else 1)
    end
  end
  if sh.phase == "active" and admitted_anomalies > 0 then
    em.drain_ticks += admitted_anomalies
    if em.drain_ticks >= 8 * TICKS_PER_SECOND then
      em.drain_ticks -= 8 * TICKS_PER_SECOND
      change_sanity(player_sanity - 1)
    end
  else
    em.drain_ticks = 0
  end
  if sh.phase == "active" and player_sanity <= 35 and tick_count >= em.whisper_tick then
    em.whisper_tick = tick_count + 9 * TICKS_PER_SECOND
    local whispers = {
      "YOU HEAR WHISPERING...",
      "THE LIGHTS SEEM TO FLICKER...",
      "SOMETHING IS WATCHING YOU.",
      "STAY CALM. EAT SOMETHING SWEET.",
    }
    toast(whispers[math.random(1, #whispers)])
    loomis.play_sound(0, 0.18, false)
  end
  update_sanity_feedback()
  update_emergency()
  mg.update()
  update_patience_hud()
  update_interaction()
  if pending_use then
    pending_use = false
    if sh.phase == "report" then
      start_next_shift()
    elseif sh.phase == "active" and not perks_open and mg.kind == nil and not dbg.open and not prog.open and current_target ~= nil then
      if current_target.kind == "prop" then
        interact_prop(current_target.id)
      elseif current_target.kind == "patient" then
        interact_patient(current_target.patient)
      elseif current_target.kind == "door" then
        interact_door(current_target.door)
      end
    elseif sh.phase == "active" and not perks_open and mg.kind == nil and not dbg.open and not prog.open and current_target == nil then
      local item = active_item()
      if item ~= nil and (item.kind == "energy" or item.kind == "chocolate" or item.kind == "coffee") then consume_active_item() end
    end
  end
  if computer_processing then
    local form_ticks = if perk_fast_forms then 2 * TICKS_PER_SECOND else COMPUTER_PROCESS_TICKS
    computer_process_elapsed += 1
    computer_process_progress = math.floor((computer_process_elapsed / form_ticks) * 100)
    if computer_process_elapsed >= form_ticks then
      computer_process_elapsed = form_ticks
      computer_process_progress = 100
      computer_processing = false
      computer_processed_forms = true
      toast("FORMS PROCESSED")
      loomis.play_sound(3, 0.45, false)
    end
  end
  update_computer_panel()
  check_shift_complete()
end

function M.on_save_state(entity)
  return {
    player_entity = player_entity,
    props = props,
    current_target = current_target,
    patients = patients,
    next_patient_id = next_patient_id,
    tick_accumulator = tick_accumulator,
    tick_count = tick_count,
    pending_use = pending_use,
    last_use_frame = last_use_frame,
    forms_shown = forms_shown,
    form_filled_out = form_filled_out,
    computer_processed_forms = computer_processed_forms,
    computer_processing = computer_processing,
    computer_process_elapsed = computer_process_elapsed,
    computer_process_progress = computer_process_progress,
    label_printed = label_printed,
    holding_label = holding_label,
    label_ui_root = label_ui_root,
    label_ui_text = label_ui_text,
    next_patient_index = next_patient_index,
    inventory = inventory,
    active_slot = active_slot,
    player_sanity = player_sanity,
    energy_boost_ticks = energy_boost_ticks,
    emergency_state = {
      current = em.current,
      spawned = em.spawned,
      counter = em.counter,
      next_tick = em.next_tick,
      drain_ticks = em.drain_ticks,
      whisper_tick = em.whisper_tick,
      helped = em.helped,
      failed = em.failed,
      collapse = em.collapse,
      extinguisher_mounted = em.extinguisher_mounted,
    },
    shift_state = {
      phase = sh.phase,
      number = sh.number,
      target = sh.target,
      spawned = sh.spawned,
      resolved = sh.resolved,
      treated = sh.treated,
      walked_out = sh.walked_out,
      died = sh.died,
      rejected = sh.rejected,
      anomalies_prevented = sh.anomalies_prevented,
      anomalies_admitted = sh.anomalies_admitted,
      normal_rejected = sh.normal_rejected,
      normal_walked_out = sh.normal_walked_out,
      grade = sh.grade,
      cash_earned = sh.cash_earned,
      coins_earned = sh.coins_earned,
      ambulance = sh.ambulance,
      ambulance_arrived = sh.ambulance_arrived,
    },
    wallet_cash = wallet_cash,
    wallet_coins = wallet_coins,
    perk_fast_forms = perk_fast_forms,
    perk_fast_dna = perk_fast_dna,
    perk_fast_recovery = perk_fast_recovery,
    progression_state = {
      class_id = prog.class_id,
      unlocked = prog.unlocked,
      stock = prog.stock,
      perk_nerves = prog.perk_nerves,
    },
    shutter_closed = shutter_closed,
    shutter_progress = shutter_progress,
    door_states = save_door_states(),
    next_arrival_tick = next_arrival_tick,
    counter_patient_id = if counter_patient ~= nil then counter_patient.id else nil,
  }
end

function M.on_load_state(state, entity)
  if state == nil or state.player_entity == nil then
    M.on_start(entity)
    return
  end
  player_entity = entity
  ui.camera_entity = loomis.find("Player Camera")
  props = state.props or {}
  prop_by_entity = {}
  for _, prop in pairs(props) do
    if prop.entity ~= nil then prop_by_entity[prop.entity] = prop end
  end
  current_target = state.current_target
  patients = state.patients or {}
  next_patient_id = state.next_patient_id or 0
  tick_accumulator = state.tick_accumulator or 0
  tick_count = state.tick_count or 0
  pending_use = state.pending_use or false
  last_use_frame = state.last_use_frame or false
  forms_shown = state.forms_shown or false
  form_filled_out = state.form_filled_out or false
  computer_processed_forms = state.computer_processed_forms or false
  computer_processing = state.computer_processing or false
  computer_process_elapsed = state.computer_process_elapsed or 0
  computer_process_progress = state.computer_process_progress or 0
  label_printed = state.label_printed or false
  holding_label = state.holding_label or false
  label_ui_root = state.label_ui_root or 0
  label_ui_text = state.label_ui_text or 0
  next_patient_index = state.next_patient_index or 0
  inventory = state.inventory or {}
  active_slot = state.active_slot or 1
  player_sanity = state.player_sanity or 100
  energy_boost_ticks = state.energy_boost_ticks or 0
  local saved_prog = state.progression_state or {}
  prog.class_id = saved_prog.class_id or "intern"
  prog.unlocked = saved_prog.unlocked or { intern = true }
  if prog.unlocked.intern == nil then prog.unlocked.intern = true end
  prog.stock = saved_prog.stock or {}
  prog.perk_nerves = saved_prog.perk_nerves or false
  local saved_emergency = state.emergency_state or {}
  em.current = saved_emergency.current or state.emergency
  em.spawned = saved_emergency.spawned or state.emergency_spawned or false
  em.counter = saved_emergency.counter or state.emergency_counter or 0
  em.next_tick = saved_emergency.next_tick or state.next_emergency_tick or (tick_count + em.first_delay_ticks)
  em.drain_ticks = saved_emergency.drain_ticks or state.sanity_drain_ticks or 0
  em.whisper_tick = saved_emergency.whisper_tick or state.sanity_whisper_tick or (tick_count + 5 * TICKS_PER_SECOND)
  local saved_shift = state.shift_state or {}
  sh.phase = saved_shift.phase or state.shift_phase or "active"
  sh.number = saved_shift.number or state.shift_number or 1
  sh.target = saved_shift.target or state.shift_target or SHIFT_PATIENT_COUNTS[math.min(sh.number, #SHIFT_PATIENT_COUNTS)]
  sh.spawned = saved_shift.spawned or state.shift_spawned or #patients
  sh.resolved = saved_shift.resolved or state.shift_resolved or 0
  sh.treated = saved_shift.treated or state.shift_treated or 0
  sh.walked_out = saved_shift.walked_out or state.shift_walked_out or 0
  sh.died = saved_shift.died or state.shift_died or 0
  sh.rejected = saved_shift.rejected or state.shift_rejected or 0
  sh.anomalies_prevented = saved_shift.anomalies_prevented or state.shift_anomalies_prevented or 0
  sh.anomalies_admitted = saved_shift.anomalies_admitted or state.shift_anomalies_admitted or 0
  sh.normal_rejected = saved_shift.normal_rejected or state.shift_normal_rejected or 0
  sh.normal_walked_out = saved_shift.normal_walked_out or state.shift_normal_walked_out or 0
  em.helped = saved_emergency.helped or state.shift_emergency_helped or 0
  em.failed = saved_emergency.failed or state.shift_emergency_failed or 0
  em.collapse = saved_emergency.collapse or state.shift_sanity_collapse or false
  local saved_mounted = saved_emergency.extinguisher_mounted
  em.extinguisher_mounted = if saved_mounted == nil then true else saved_mounted
  sh.grade = saved_shift.grade or state.shift_grade or ""
  sh.cash_earned = saved_shift.cash_earned or state.shift_cash_earned or 0
  sh.coins_earned = saved_shift.coins_earned or state.shift_coins_earned or 0
  sh.ambulance = saved_shift.ambulance or false
  sh.ambulance_arrived = saved_shift.ambulance_arrived or false
  next_arrival_tick = state.next_arrival_tick or 0
  counter_patient = nil
  if state.counter_patient_id ~= nil then
    for _, patient in ipairs(patients) do
      if patient.id == state.counter_patient_id then
        counter_patient = patient
        break
      end
    end
  end
  bind_hud()
  mg.close()
  prog.close()
  dbg.hide()
  if ui.shutter_entity ~= 0 then
    local y = SHUTTER_OPEN_Y + (SHUTTER_CLOSED_Y - SHUTTER_OPEN_Y) * shutter_progress
    loomis.set_position3d(ui.shutter_entity, -0.43, y, 1.27)
  end
  if ui.shutter_button ~= 0 then
    if shutter_closed then
      loomis.set_vector(ui.shutter_button, "render.MeshInstance3D", "tint", { 0.20, 0.72, 0.34, 1 })
    else
      loomis.set_vector(ui.shutter_button, "render.MeshInstance3D", "tint", { 0.86, 0.16, 0.13, 1 })
    end
  end
  bind_wards()
  bind_room_doors(state.door_states)
  bind_vending_medicines()
  bind_perk_items()
  bind_surgery_items()
  set_extinguisher_mounted(em.extinguisher_mounted)
  update_surgery_screen(nil)
  if em.current ~= nil and em.current.entity ~= nil and loomis.is_alive(em.current.entity) then
    add_prop("emergency", em.current.label or "HELP FAINTED PATIENT", em.current.entity)
  elseif em.current ~= nil then
    em.current = nil
  end
  for _, patient in ipairs(patients) do
    if not patient.dead and not patient.departed and patient.running ~= nil and patient.running.type == "waitInBed" then
      local ward = wards[patient.ward_number]
      if ward ~= nil then
        ward.patient = patient
        refresh_ward_ui(patient.ward_number)
      end
    end
  end
  patience_hud_visible = false
  patience_hud_text = ""
  if sh.phase == "report" then
    update_report_texts()
    loomis.set_field(ui.shift_report_overlay, "ui.Layout", "visible", true)
  else
    loomis.set_field(ui.shift_report_overlay, "ui.Layout", "visible", false)
  end
  if ui.perks_overlay ~= 0 then loomis.set_field(ui.perks_overlay, "ui.Layout", "visible", false) end
  update_wallet_hud()
  update_perks_ui()
  update_inventory_hud()
  update_sanity_feedback()
  update_emergency_hud()
  if energy_boost_ticks > 0 and player_entity ~= nil then
    loomis.insert(player_entity, "first_person.SpeedModifier")
    loomis.set_field(player_entity, "first_person.SpeedModifier", "multiplier", 1.6)
  end
  update_patience_hud()
  update_interaction()
  update_computer_panel()
end

dbg.hide = function()
  dbg.open = false
  if ui.debug_overlay ~= 0 then loomis.set_field(ui.debug_overlay, "ui.Layout", "visible", false) end
end

dbg.handle_click = function(entity)
  if entity == ui.debug_toggle_button then
    dbg.open = not dbg.open
    if ui.debug_overlay ~= 0 then loomis.set_field(ui.debug_overlay, "ui.Layout", "visible", dbg.open) end
    return true
  end
  if not dbg.open then return false end
  for i = 1, #ui.debug_buttons do
    if ui.debug_buttons[i] == entity then
      dbg.action(i)
      return true
    end
  end
  return false
end

dbg.test_room = function(room, px, pz)
  dbg.hide()
  if sh.phase ~= "active" then
    if ui.game_over_overlay ~= 0 then loomis.set_field(ui.game_over_overlay, "ui.Layout", "visible", false) end
    sh.phase = "active"
    em.collapse = false
  end
  close_perks_shop()
  mg.close()
  clear_emergency()
  reset_reception_flow()
  for _, p in ipairs(patients) do
    if not p.dead and not p.departed then
      p.dead = true
      p.running = nil
      despawn_patient_entity(p)
    end
  end
  patients = {}
  counter_patient = nil
  for _, def in ipairs(WARD_DEFS) do
    local ward = wards[def.number]
    if ward ~= nil then
      ward.patient = nil
      refresh_ward_ui(def.number)
    end
  end
  local patient = spawn_patient()
  if counter_patient == patient then counter_patient = nil end
  patient.at_counter = false
  patient.running = nil
  patient.step = nil
  patient.co = coroutine.create(function()
    local recovery = Actions.waitInBed(room)
    if recovery == "recovered" then
      patient.departed = true
      despawn_patient_entity(patient)
    end
  end)
  patient.step = stepOf(coroutine.resume(patient.co))
  patient.running = beginAction(patient, patient.step)
  if player_entity ~= nil and loomis.is_alive(player_entity) then
    loomis.set_position3d(player_entity, px, 0.50, pz)
  end
  toast("DEBUG: " .. string.upper(room))
end

dbg.action = function(index)
  if index == 1 then
    wallet_cash += 500
    update_wallet_hud()
    toast("DEBUG: +$500")
  elseif index == 2 then
    change_sanity(50)
    toast("DEBUG: SANITY 50")
  elseif index == 3 then
    change_sanity(20)
    toast("DEBUG: SANITY 20")
  elseif index == 4 then
    dbg.hide()
    change_sanity(0)
  elseif index == 5 then
    dbg.hide()
    if sh.phase == "active" then
      clear_emergency()
      spawn_emergency("fire")
    else
      toast("DEBUG: START A SHIFT FIRST")
    end
  elseif index == 6 then
    dbg.hide()
    if sh.phase == "active" then
      clear_emergency()
      spawn_emergency("fainted")
    else
      toast("DEBUG: START A SHIFT FIRST")
    end
  elseif index == 7 then
    dbg.hide()
    if em.current ~= nil then clear_emergency() end
    for _, p in ipairs(patients) do
      if not p.dead and not p.departed then
        p.dead = true
        p.running = nil
        despawn_patient_entity(p)
      end
    end
    if ui.game_over_overlay ~= 0 then loomis.set_field(ui.game_over_overlay, "ui.Layout", "visible", false) end
    player_sanity = 100
    begin_shift(3)
    update_wallet_hud()
    update_sanity_feedback()
    toast("DEBUG: SHIFT 3")
  elseif index == 8 then
    dbg.test_room("bed-6", -14.8, 0.6)
  elseif index == 9 then
    dbg.test_room("bed-7", -14.8, -7.6)
  elseif index == 10 then
    dbg.test_room("bed-8", -21.5, -3.45)
  elseif index == 11 then
    dbg.hide()
    if sh.phase == "active" then
      for _, p in ipairs(patients) do
        if not p.dead and not p.departed then
          p.dead = true
          p.running = nil
          despawn_patient_entity(p)
        end
      end
      patients = {}
      counter_patient = nil
      show_shift_report()
    end
  elseif index == 12 then
    if add_inventory_item({ kind = "extinguisher", label = "Fire Extinguisher", short = "Extinguisher" }) then
      set_extinguisher_mounted(false)
      toast("DEBUG: EXTINGUISHER")
    end
  elseif index == 13 then
    dbg.hide()
    if sh.phase == "active" then
      clear_emergency()
      spawn_emergency("burning")
    else
      toast("DEBUG: START A SHIFT FIRST")
    end
  elseif index == 14 then
    dbg.hide()
    restart_game()
  elseif index == 15 or index == 16 then
    dbg.hide()
    if sh.phase ~= "active" then
      if ui.game_over_overlay ~= 0 then loomis.set_field(ui.game_over_overlay, "ui.Layout", "visible", false) end
      if ui.shift_report_overlay ~= 0 then loomis.set_field(ui.shift_report_overlay, "ui.Layout", "visible", false) end
      sh.phase = "active"
      em.collapse = false
    end
    close_perks_shop()
    mg.close()
    clear_emergency()
    reset_reception_flow()
    for _, p in ipairs(patients) do
      if not p.dead and not p.departed then
        p.dead = true
        p.running = nil
        despawn_patient_entity(p)
      end
    end
    patients = {}
    counter_patient = nil
    for _, def in ipairs(WARD_DEFS) do
      local ward = wards[def.number]
      if ward ~= nil then
        ward.patient = nil
        refresh_ward_ui(def.number)
      end
    end
    local profile_to_spawn = if index == 15 then "mimic" else "extra_limb"
    dbg.force_profile = profile_to_spawn
    local patient = spawn_patient()
    patient.at = { -267.4, PATIENT_ENTRY[2], -15.4 }
    move_patient(patient)
    if player_entity ~= nil and loomis.is_alive(player_entity) then
      loomis.set_position3d(player_entity, -1.90, 0.50, 1.80)
    end
    toast("DEBUG: " .. string.upper(profile_to_spawn))
  elseif index == 17 then
    wallet_coins += 100
    update_wallet_hud()
    prog.update_ui()
    toast("DEBUG: +100 ANIMAL COINS")
  elseif index == 18 then
    prog.roll_stock()
    bind_perk_items()
    toast("DEBUG: SHOP STOCK REROLLED")
  end
end

function M.on_start(entity)
  player_entity = entity
  props = {}
  current_target = nil
  patients = {}
  next_patient_id = 0
  tick_accumulator = 0
  tick_count = 0
  pending_use = false
  last_use_frame = false
  forms_shown = false
  form_filled_out = false
  computer_processed_forms = false
  computer_processing = false
  computer_process_elapsed = 0
  computer_process_progress = 0
  label_printed = false
  holding_label = false
  label_ui_root = 0
  label_ui_text = 0
  next_patient_index = 0
  inventory = {}
  active_slot = 1
  player_sanity = 100
  energy_boost_ticks = 0
  em.current = nil
  em.spawned = false
  em.counter = 0
  em.next_tick = em.first_delay_ticks
  em.drain_ticks = 0
  em.whisper_tick = 0
  em.helped = 0
  em.failed = 0
  em.collapse = false
  em.extinguisher_mounted = true
  wallet_cash = 0
  wallet_coins = 0
  perks_open = false
  perk_fast_forms = false
  perk_fast_dna = false
  perk_fast_recovery = false
  prog.open = false
  prog.class_id = "intern"
  prog.unlocked = { intern = true }
  prog.stock = {}
  prog.perk_nerves = false
  wards = {}
  bind_hud()
  mg.close()
  prog.close()
  dbg.hide()
  if ui.game_over_overlay ~= 0 then loomis.set_field(ui.game_over_overlay, "ui.Layout", "visible", false) end
  bind_touch_controls()
  props = {}
  prop_by_entity = {}
  touch_use = false
  set_joystick_axis(touch_joystick, 0, 0)
  set_hud(0, "")
  set_hud(1, "")
  set_hud(2, "")

  bind_fixed_props()
  bind_wards()
  bind_room_doors(nil)
  bind_vending_medicines()
  bind_perk_items()
  bind_surgery_items()
  set_extinguisher_mounted(true)
  if ui.perks_overlay ~= 0 then loomis.set_field(ui.perks_overlay, "ui.Layout", "visible", false) end
  begin_shift(1)
  if player_entity ~= nil then
    loomis.set_field(player_entity, "first_person.SpeedModifier", "multiplier", 1.0)
  end
  update_wallet_hud()
  update_perks_ui()
  update_inventory_hud()
  update_sanity_feedback()
  update_emergency_hud()
  update_interaction()
  update_computer_panel()
end

function M.on_frame(dt)
  local use_now = loomis.input_axis(4) > 0.5 or touch_use
  if use_now and not last_use_frame then pending_use = true end
  last_use_frame = use_now
  local selected_slot = loomis.input_axis(5)
  if selected_slot >= 1 and selected_slot <= INVENTORY_CAPACITY then select_inventory_slot(selected_slot) end
  if loomis.input_axis(6) > 0.5 then select_inventory_slot((active_slot % INVENTORY_CAPACITY) + 1) end

  tick_accumulator += dt
  local steps = 0
  while tick_accumulator >= TICK and steps < 6 do
    tick_accumulator -= TICK
    fixed_tick()
    steps += 1
  end
end

return M
