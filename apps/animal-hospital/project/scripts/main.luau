-- Loomis Animal Hospital proof slice.
-- Ported from spacescape-places/animal-hospital `main.luau`, `actions.luau`, and `navigation.luau`.
-- Edit this file by hand; save to hot reload (script-owned entities/round reset).

local WORLD_SCALE = 0.1
local ORIGIN_X, ORIGIN_Y, ORIGIN_Z = -290.9141, -56.4033, -25.3969
local TICKS_PER_SECOND = 30
local TICK = 1 / TICKS_PER_SECOND

local function wx(rx) return (rx - ORIGIN_X) * WORLD_SCALE end
local function wz(rz) return (rz - ORIGIN_Z) * WORLD_SCALE end
local function yaw_quat(yaw)
  local h = yaw * 0.5
  return { 0, math.sin(h), 0, math.cos(h) }
end
local function rgb(r, g, b) return { r / 255, g / 255, b / 255 } end

-- Wall centerlines copied from animal-hospital.json (`walls-107--291--36--25`).
local WALL_LINES = {
  { {-467.7711, -83.7998}, {-484.8851, -83.7998}, {-484.8851, -90.0437}, {-561.5439, -90.0437}, {-561.5439, -30.3369}, {-484.3894, -30.3369}, {-484.3894, -37.152}, {-467.7359, -37.152}, {-467.7359, 12.9512}, {-416.442, 12.9512}, {-416.442, -18.1483}, {-394.2318, -18.1483}, {-394.2318, 13.2404}, {-394.2318, 86.049}, {-215.0239, 86.049}, {-215.0239, 13.5182}, {-166.3916, 13.5182}, {-93.1078, 13.5182}, {-93.1078, -31.2145}, {-20.2843, -31.2145}, {-20.2843, -90.4516}, {-93.1274, -90.4516}, {-93.1274, -136.8428}, {-166.6292, -136.8428}, {-240.1991, -136.8428}, {-240.1991, -102.793}, {-300.9677, -102.793}, {-300.9677, -78.6723}, {-392.5523, -78.6723}, {-392.5523, -104.673}, {-414.4059, -104.673}, {-414.4059, -120.7453}, {-414.4059, -136.7092}, {-467.697, -136.7092}, {-467.697, -120.5354}, {-467.7711, -83.7998} },
  { {-467.697, -120.5354}, {-430.6854, -120.5354} },
  { {-414.4059, -120.7453}, {-416.3219, -120.7453} },
  { {-414.4059, -104.673}, {-414.4059, -97.6181} },
  { {-467.7711, -83.7998}, {-467.7711, -78.5498}, {-467.7711, -72.1066} },
  { {-467.7711, -78.5498}, {-414.4152, -78.5498}, {-414.4152, -84.8918} },
  { {-414.4152, -78.5498}, {-408.3937, -78.5498} },
  { {-392.5523, -78.6723}, {-398.7791, -78.6723} },
  { {-467.7359, -37.152}, {-467.7359, -44.0688}, {-467.7359, -49.5176} },
  { {-467.7359, -44.0688}, {-416.4511, -44.0688}, {-416.4511, -37.7945} },
  { {-416.4511, -44.0688}, {-410.25, -44.0688} },
  { {-416.442, -18.1483}, {-416.442, -24.3833} },
  { {-394.2318, -18.1483}, {-394.2318, -43.8347}, {-400.9173, -43.8347} },
  { {-394.2318, -43.8347}, {-300.9529, -43.8347}, {-300.9529, -51.0201} },
  { {-300.9529, -43.8347}, {-293.2942, -43.8347}, {-293.2942, 12.6408}, {-394.2318, 13.2404} },
  { {-215.0239, 13.5182}, {-240.1238, 13.5182}, {-240.1238, -42.9139}, {-214.512, -42.9139} },
  { {-300.9677, -78.6723}, {-300.9677, -70.555} },
  { {-300.9677, -78.6723}, {-294.7354, -78.6723} },
  { {-166.3916, 13.5182}, {-166.3916, -43.2112}, {-191.6374, -43.2112} },
  { {-166.3916, -43.2112}, {-141.4112, -43.2112} },
  { {-93.1078, -31.2145}, {-93.1078, -42.8558}, {-93.1078, -47.153} },
  { {-93.1078, -42.8558}, {-118.2586, -42.8558} },
  { {-93.1274, -90.4516}, {-93.1274, -77.2152}, {-118.2383, -77.2152} },
  { {-93.1274, -77.2152}, {-93.1274, -69.3173} },
  { {-166.6292, -136.8428}, {-166.6292, -77.5413}, {-191.1413, -77.5413} },
  { {-166.6292, -77.5413}, {-140.457, -77.5413} },
  { {-240.1991, -102.793}, {-240.1991, -77.177}, {-213.8854, -77.177} },
  { {-240.1991, -77.177}, {-240.1991, -69.8445} },
  { {-240.1991, -77.177}, {-246.0558, -77.177} },
}
local WALL_HEIGHT = 30 * WORLD_SCALE
local WALL_THICKNESS = 7 * WORLD_SCALE

-- Furniture placements from animal-hospital.json, in reference coordinates.
local CHAIRS = {
  { x = -227.5, z = 35.181, yaw = 3.028 },
  { x = -227.5, z = 41.5736, yaw = 3.028 },
  { x = -227.5, z = 48.6724, yaw = 3.028 },
  { x = -227.5, z = 56.0395, yaw = 3.028 },
  { x = -227.5, z = 62.9397, yaw = 3.028 },
  { x = -371.311, z = 62.9397, yaw = 0.028 },
  { x = -371.311, z = 57.9397, yaw = 0.028 },
  { x = -371.311, z = 52.9397, yaw = 0.028 },
  { x = -371.311, z = 47.9397, yaw = 0.028 },
  { x = -371.311, z = 42.9397, yaw = 0.028 },
  { x = -358.311, z = 42.9397, yaw = 0.028 },
  { x = -358.311, z = 47.9397, yaw = 0.028 },
  { x = -358.311, z = 52.9397, yaw = 0.028 },
  { x = -358.311, z = 57.9397, yaw = 0.028 },
  { x = -358.311, z = 62.9397, yaw = 0.028 },
  { x = -346.311, z = 62.9397, yaw = 0.028 },
  { x = -346.311, z = 57.9397, yaw = 0.028 },
  { x = -346.311, z = 52.9397, yaw = 0.028 },
  { x = -346.311, z = 47.9397, yaw = 0.028 },
  { x = -346.311, z = 42.9397, yaw = 0.028 },
}
local BEDS = {
  { x = -182.5908, z = -24.8973 },
  { x = -112.5908, z = -24.8973 },
  { x = -64.5908, z = -59.8973 },
  { x = -183.5908, z = -97.8973 },
  { x = -109.5908, z = -97.8973 },
}

-- Waypoints from navigation.luau (reference coordinates).
local WAYPOINTS = {
  ["corridor-junction"] = { -267, -62 },
  ["in-room-1-1"] = { -203, -110 },
  ["in-room-1-2"] = { -182, -110 },
  ["in-room-1-bed"] = { -182, -97 },
  ["in-room-2-1"] = { -203, -8 },
  ["in-room-2-2"] = { -184, -8 },
  ["in-room-2-bed"] = { -184, -24 },
  ["in-room-3-1"] = { -132, -112 },
  ["in-room-3-2"] = { -108, -112 },
  ["in-room-3-bed"] = { -108, -97 },
  ["in-room-4-1"] = { -132, -9 },
  ["in-room-4-2"] = { -113, -9 },
  ["in-room-4-bed"] = { -113, -25 },
  ["in-room-5-1"] = { -84, -62 },
  ["in-room-5-2"] = { -84, -79 },
  ["in-room-5-3"] = { -65, -79 },
  ["in-room-5-bed"] = { -65, -60 },
  ["in-room-6-1"] = { -405, -29 },
  ["in-room-6-2"] = { -439, -29 },
  ["in-room-7-1"] = { -405, -90 },
  ["in-room-7-2"] = { -339, -90 },
  ["in-room-8-bed"] = { -510, -60 },
  ["left-room-pair"] = { -405, -62 },
  ["right-room-pair-1"] = { -203, -62 },
  ["right-room-pair-2"] = { -132, -62 },
}
local ROOM_PATHS = {
  ["bed-1"] = { "corridor-junction", "right-room-pair-1", "in-room-1-1", "in-room-1-2", "in-room-1-bed" },
  ["bed-2"] = { "corridor-junction", "right-room-pair-1", "in-room-2-1", "in-room-2-2", "in-room-2-bed" },
  ["bed-3"] = { "corridor-junction", "right-room-pair-2", "in-room-3-1", "in-room-3-2", "in-room-3-bed" },
  ["bed-4"] = { "corridor-junction", "right-room-pair-2", "in-room-4-1", "in-room-4-2", "in-room-4-bed" },
  ["bed-5"] = { "corridor-junction", "right-room-pair-2", "in-room-5-1", "in-room-5-2", "in-room-5-3", "in-room-5-bed" },
}

local M = {}

local ROOMS = { "bed-1", "bed-2", "bed-3", "bed-4", "bed-5" }

-- Journey actions (actions.luau), using ordinary Luau coroutines.
local Actions = {}

function Actions.walkTo(x, z)
  return coroutine.yield("walkTo", x, z)
end

function Actions.waitAtCounter()
  return coroutine.yield("waitAtCounter")
end

function Actions.waitInBed()
  return coroutine.yield("waitInBed")
end

local PATIENT_ENTRY = { -267.0, -52.5, 85.0 }
local PATIENT_STEP = 0.3
local PATIENT_TURN_STEP = 0.1
local PHOTO_DISAPPEAR_TIMEOUT_TICKS = 1000

local NAG_LINES = {
  [0] = "Hello!",
  [300] = "I am here for an appointment.",
  [600] = "",
  [900] = "Hello! Is anybody there?",
  [1200] = "",
  [1500] = "Hello Hello Hello!!! Does anybody work here!!!",
}

local COLORS = {
  plaster = rgb(206, 210, 197),
  floor = rgb(92, 112, 116),
  timber = rgb(112, 78, 52),
  chair = rgb(176, 124, 86),
  bed = rgb(220, 226, 232),
  computer = rgb(150, 156, 164),
  printer = rgb(90, 96, 104),
  camera = rgb(66, 72, 80),
  forms = rgb(234, 214, 119),
  label = rgb(245, 245, 245),
  patient = rgb(226, 238, 128),
  lamp = rgb(255, 230, 178),
}
local MESH_CACHE = {}

local function mesh(name)
  local handle = MESH_CACHE[name]
  if handle == nil then
    handle = loomis.mesh(name)
    MESH_CACHE[name] = handle
  end
  if handle == 0 then error("missing mesh asset: " .. tostring(name)) end
  return handle
end

local function spawn_mesh(mesh_name, x, y, z, sx, sy, sz, yaw, color, collider_half)
  local entity = loomis.spawn()
  if entity == 0 then error("entity spawn failed") end
  if not loomis.insert(entity, "render.Transform3D") then error("insert Transform3D failed") end
  if not loomis.insert(entity, "render.Scale3D") then error("insert Scale3D failed") end
  if not loomis.insert(entity, "render.MeshInstance3D") then error("insert MeshInstance3D failed") end
  loomis.set_position3d(entity, x, y, z)
  loomis.set_vector(entity, "render.Transform3D", "rotation", yaw_quat(yaw or 0))
  loomis.set_vector(entity, "render.Scale3D", "scale", { sx, sy, sz })
  loomis.set_field(entity, "render.MeshInstance3D", "mesh", mesh(mesh_name))
  loomis.set_field(entity, "render.MeshInstance3D", "layer_mask", 2)
  loomis.set_vector(entity, "render.MeshInstance3D", "tint", { color[1], color[2], color[3], 1 })
  if collider_half ~= nil then
    if not loomis.insert(entity, "game.Collider3D") then error("insert Collider3D failed") end
    loomis.set_vector(entity, "game.Collider3D", "half_extents", collider_half)
  end
  return entity
end

local function add_box(x, y, z, hx, hy, hz, color, yaw, collider_half)
  return spawn_mesh("cube", x, y, z, hx, hy, hz, yaw or 0, color, collider_half)
end

local function build_level()
  add_box(0, -0.05, 0, 28.2, 0.05, 12.0, COLORS.floor, 0, nil)

  for _, line in ipairs(WALL_LINES) do
    for index = 1, #line - 1 do
      local pa, pb = line[index], line[index + 1]
      local open_reception_side = math.abs(pa[1] + 293) < 0.5 and math.abs(pb[1] + 293) < 0.5
      if not open_reception_side then
      local ax, az = wx(pa[1]), wz(pa[2])
      local bx, bz = wx(pb[1]), wz(pb[2])
      local dx, dz = bx - ax, bz - az
      local length = math.sqrt(dx * dx + dz * dz)
      if length > 0.01 then
        local yaw = math.atan2(dx, dz)
        local half_len = length * 0.5
        local abs_cos, abs_sin = math.abs(math.cos(yaw)), math.abs(math.sin(yaw))
        local hx = abs_cos * WALL_THICKNESS * 0.5 + abs_sin * half_len
        local hz = abs_sin * WALL_THICKNESS * 0.5 + abs_cos * half_len
        add_box(
          (ax + bx) * 0.5,
          WALL_HEIGHT * 0.5,
          (az + bz) * 0.5,
          WALL_THICKNESS * 0.5,
          WALL_HEIGHT * 0.5,
          half_len,
          COLORS.plaster,
          yaw,
          { hx, WALL_HEIGHT * 0.5, hz }
        )
      end
      end
    end
  end

  -- Reception counter under the camera, computer, and printer props.
  add_box(-1.13, 0.55, 1.55, 0.62, 0.55, 1.45, COLORS.timber, 0, { 0.62, 0.55, 1.45 })

  for _, chair in ipairs(CHAIRS) do
    spawn_mesh("chair", wx(chair.x), 0.0, wz(chair.z), 0.95, 0.95, 0.95, chair.yaw, COLORS.chair, nil)
  end
  for _, bed in ipairs(BEDS) do
    spawn_mesh("bed", wx(bed.x), 0.0, wz(bed.z), 0.92, 0.92, 0.92, 0.0, COLORS.bed, { 0.45, 0.45, 0.9 })
  end

  local LAMPS = {
    { -350, 60 }, { -250, 35 }, { -340, -10 }, { -180, -20 },
    { -100, -20 }, { -60, -60 }, { -200, -110 },
  }
  for _, lamp in ipairs(LAMPS) do
    add_box(wx(lamp[1]), 2.85, wz(lamp[2]), 0.22, 0.06, 0.22, COLORS.lamp, 0, nil)
  end
end

local player_entity = nil
local props = {}
local current_target = nil
local patients = {}
local next_patient_id = 0
local tick_accumulator = 0
local tick_count = 0
local pending_use = false
local last_use_frame = false
local photo_shown = false
local current_photo_timeout_ticks = 0
local forms_shown = false
local form_filled_out = false
local computer_processed_forms = false
local label_printed = false
local holding_label = false

local PATIENT_MESH = "patient"
local COMPUTER_PANEL_PERIOD_MS = 8000
local PHOTO_LABEL = "RECEPTION PHOTO"

local function add_prop(id, label, entity, x, z, range)
  props[id] = {
    id = id,
    label = label,
    entity = entity,
    x = x,
    z = z,
    range = range or 2.5,
  }
end

local function remove_prop(id)
  local prop = props[id]
  if prop ~= nil then
    if loomis.is_alive(prop.entity) then loomis.despawn(prop.entity) end
    props[id] = nil
  end
end

-- The reference props cluster within 0.2m at 0.1x scale; spread them along the counter so
-- each is individually reachable and selectable.
local PROP_X = -1.05
local PROP_Z = { camera = 0.75, forms = 1.25, computer = 1.80, printer = 2.35, label = 2.90 }

local function create_fixed_props()
  local camera = spawn_mesh("camera", PROP_X, 1.12, PROP_Z.camera, 0.95, 0.95, 0.95, 1.2, COLORS.camera, nil)
  add_prop("camera", "USE CAMERA", camera, PROP_X, PROP_Z.camera, 2.5)
  local computer = spawn_mesh("computer", PROP_X, 1.12, PROP_Z.computer, 0.95, 0.95, 0.95, -1.7, COLORS.computer, nil)
  add_prop("computer", "USE COMPUTER", computer, PROP_X, PROP_Z.computer, 2.5)
  local printer = spawn_mesh("printer", PROP_X, 1.12, PROP_Z.printer, 0.95, 0.95, 0.95, 3.6, COLORS.printer, nil)
  add_prop("printer", "USE PRINTER", printer, PROP_X, PROP_Z.printer, 2.5)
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
    loomis.set_hud(1, "")
  else
    loomis.set_hud(1, name .. ": " .. text)
  end
end

local function toast(text)
  loomis.set_hud(2, text)
end

local function photograph_reception()
  photo_shown = true
  current_photo_timeout_ticks = 0
  loomis.set_hud(3, PHOTO_LABEL)
end

local function clear_photo()
  loomis.set_hud(3, "")
  photo_shown = false
  current_photo_timeout_ticks = 0
end

local function update_photo_timeout()
  if not photo_shown then return end
  current_photo_timeout_ticks += 1
  if current_photo_timeout_ticks >= PHOTO_DISAPPEAR_TIMEOUT_TICKS then
    clear_photo()
  end
end

local function show_forms()
  if forms_shown then return end
  local entity = spawn_mesh("forms", PROP_X, 1.15, PROP_Z.forms, 0.9, 0.9, 0.9, 1.6, COLORS.forms, nil)
  add_prop("forms", "FILL OUT FORMS", entity, PROP_X, PROP_Z.forms, 2.5)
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

local function print_label()
  if label_printed or not computer_processed_forms then return end
  local entity = spawn_mesh("label", PROP_X, 1.15, PROP_Z.label, 0.9, 0.9, 0.9, 0.4, COLORS.label, nil)
  add_prop("label", "PICK UP LABEL", entity, PROP_X, PROP_Z.label, 2.5)
  label_printed = true
  toast("LABEL PRINTED FOR " .. patient_name_for_label())
  loomis.play_sound(0, 0.3, false)
end

local function take_label()
  if not label_printed then return end
  remove_prop("label")
  holding_label = true
  toast("LABEL IN HAND")
  loomis.play_sound(0, 0.3, false)
end

local function serve_patient(patient)
  if patient.running ~= nil and patient.running.type == "waitAtCounter" then
    patient.running.outcome = "served"
  end
end

local function give_label_to_patient(patient)
  serve_patient(patient)
  clear_photo()
  form_filled_out = false
  computer_processed_forms = false
  label_printed = false
  holding_label = false
  toast("LABEL GIVEN TO " .. patient.name)
  narrate(patient.name, "THANK YOU!")
  loomis.play_sound(0, 0.45, false)
end

local function interact_prop(id)
  if id == "camera" then
    photograph_reception()
    if not forms_shown and not form_filled_out then
      show_forms()
    end
    toast("PHOTOGRAPHED RECEPTION")
    loomis.play_sound(0, 0.2, false)
  elseif id == "forms" then
    fill_out_forms()
  elseif id == "computer" then
    computer_processed_forms = true
    toast("FORMS PROCESSED")
    loomis.play_sound(0, 0.25, false)
  elseif id == "printer" then
    if computer_processed_forms then
      print_label()
    else
      toast("COMPUTER HAS NOT PROCESSED FORMS YET")
    end
  elseif id == "label" then
    take_label()
  end
end

local function interact_patient(patient)
  if holding_label then
    give_label_to_patient(patient)
  else
    narrate(patient.name, "PLEASE HELP ME CHECK IN.")
  end
end

local function update_interaction()
  local px, _, pz = loomis.get_position3d(player_entity)
  if px == nil then return end
  local target = nil
  local best_distance = math.huge
  for id, prop in pairs(props) do
    local dx, dz = prop.x - px, prop.z - pz
    local distance = dx * dx + dz * dz
    if distance <= prop.range * prop.range and distance < best_distance then
      best_distance = distance
      target = { kind = "prop", id = id, label = prop.label }
    end
  end
  for _, patient in ipairs(patients) do
    if patient.running ~= nil and patient.running.type == "waitAtCounter" then
      local gx, gz = wx(patient.at[1]), wz(patient.at[3])
      local dx, dz = gx - px, gz - pz
      local distance = dx * dx + dz * dz
      if distance <= 2.6 * 2.6 and distance < best_distance then
        best_distance = distance
        local label = if holding_label then "GIVE LABEL TO " .. patient.name else "TALK TO " .. patient.name
        target = { kind = "patient", patient = patient, label = label }
      end
    end
  end
  current_target = target
  if target ~= nil then
    loomis.set_hud(0, "E / CLICK: " .. target.label)
  else
    loomis.set_hud(0, "")
  end
end

local function update_computer_panel()
  local now_ms = tick_count * (1000 / TICKS_PER_SECOND)
  local phase = (now_ms % COMPUTER_PANEL_PERIOD_MS) / COMPUTER_PANEL_PERIOD_MS
  local value = math.floor(phase * 100)
  local label = if value < 15 then "WAITING FOR FORMS" elseif value < 95 then "PROCESSING FORMS" else "FORMS READY"
  loomis.set_hud_panel("RECEPTION COMPUTER: " .. label, value, 100)
end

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
  loomis.set_position3d(patient.entity, gx, 0.02, gz)
  loomis.set_vector(patient.entity, "render.Transform3D", "rotation", yaw_quat(patient.yaw))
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
    return { type = name, ticks = 0, beingPatient = false }
  elseif name == "waitInBed" then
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
    local line = NAG_LINES[running.ticks]
    if line ~= nil then narrate(patient.name, line) end
    running.ticks += 1
    return false
  elseif running.type == "waitInBed" then
    return false
  end
  error("tickAction: unknown action")
end

local function finishValue(running)
  if running.type == "waitAtCounter" then return running.outcome end
  return nil
end

local function patientJourney()
  Actions.walkTo(-267.0, -15.0)
  Actions.walkTo(-276.0, -15.0)
  local outcome = Actions.waitAtCounter()
  if outcome == "served" then
    local room = ROOMS[math.random(1, #ROOMS)]
    for _, waypoint_id in ipairs(ROOM_PATHS[room]) do
      local waypoint = WAYPOINTS[waypoint_id]
      Actions.walkTo(waypoint[1], waypoint[2])
    end
    narrate("MELTY", "I WILL WAIT IN MY ROOM.")
  end
end

local function spawn_patient()
  local id = "patient:" .. tostring(next_patient_id)
  next_patient_id += 1
  local at = { PATIENT_ENTRY[1], PATIENT_ENTRY[2], PATIENT_ENTRY[3] }
  local gx, gz = wx(at[1]), wz(at[3])
  local entity = spawn_mesh(PATIENT_MESH, gx, 0.02, gz, 1.0, 1.0, 1.0, math.pi, COLORS.patient, nil)
  local co = coroutine.create(patientJourney)
  local patient = {
    id = id,
    name = "MELTY",
    entity = entity,
    at = at,
    yaw = math.pi,
    co = co,
    step = nil,
    running = nil,
  }
  patient.step = stepOf(coroutine.resume(co))
  table.insert(patients, patient)
  return patient
end

local function update_patient_journey(patient)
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

local function fixed_tick()
  tick_count += 1
  update_patients()
  update_interaction()
  if pending_use then
    pending_use = false
    if current_target ~= nil then
      if current_target.kind == "prop" then
        interact_prop(current_target.id)
      elseif current_target.kind == "patient" then
        interact_patient(current_target.patient)
      end
    end
  end
  update_photo_timeout()
  update_computer_panel()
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
  photo_shown = false
  current_photo_timeout_ticks = 0
  forms_shown = false
  form_filled_out = false
  computer_processed_forms = false
  label_printed = false
  holding_label = false
  loomis.set_hud(0, "")
  loomis.set_hud(1, "")
  loomis.set_hud(3, "")
  loomis.set_hud_panel("RECEPTION COMPUTER: WAITING FOR FORMS", 0, 100)

  build_level()
  create_fixed_props()
  spawn_patient()
  update_interaction()
  update_computer_panel()
end

function M.on_frame(dt)
  local use_now = loomis.input_axis(4) > 0.5
  if use_now and not last_use_frame then pending_use = true end
  last_use_frame = use_now

  tick_accumulator += dt
  local steps = 0
  while tick_accumulator >= TICK and steps < 6 do
    tick_accumulator -= TICK
    fixed_tick()
    steps += 1
  end
end

return M
