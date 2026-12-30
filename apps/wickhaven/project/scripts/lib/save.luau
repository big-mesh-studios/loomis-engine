-- Versioned save-slot serialization for the Wickhaven slice (single Continue slot).
-- Uses a compact JSON-compatible object with deterministic field order. Flag/progress maps
-- are encoded as semicolon-separated `id=1` pairs inside JSON strings.
local Save = {}

local function encode_set(map)
  local keys = {}
  for key, value in pairs(map) do
    if value then keys[#keys + 1] = key end
  end
  table.sort(keys)
  local parts = {}
  for _, key in ipairs(keys) do parts[#parts + 1] = key .. "=1" end
  return table.concat(parts, ";")
end

local function decode_set(text)
  local result = {}
  if type(text) ~= "string" or text == "" then return result end
  for key in string.gmatch(text, "([^;]+=1)") do
    local name = string.sub(key, 1, #key - 2)
    if name ~= "" then result[name] = true end
  end
  return result
end

function Save.encode(state)
  local progress_parts = {}
  local room_ids = {}
  for room_id in pairs(state.progress) do room_ids[#room_ids + 1] = room_id end
  table.sort(room_ids)
  for _, room_id in ipairs(room_ids) do
    local encoded = encode_set(state.progress[room_id])
    if encoded ~= "" then
      progress_parts[#progress_parts + 1] = room_id .. ":" .. encoded
    end
  end
  local progress_text = table.concat(progress_parts, "|")
  return string.format(
    '{"format_version":%d,"content_version":%d,"play_time_seconds":%d,"health":%d,"max_health":%d,"flares":%d,"keys":%d,"has_shield":%s,"has_flares":%s,"flags":"%s","progress":"%s","room":"%s","entry":"%s","x":%.3f,"y":%.3f}',
    Save.format_version or 1,
    Save.content_version or 1,
    math.floor(state.play_time or 0),
    state.health,
    state.max_health,
    state.flares,
    state.keys,
    state.has_shield and "true" or "false",
    state.has_flares and "true" or "false",
    encode_set(state.flags),
    progress_text,
    tostring(state.room or "room.village"),
    tostring(state.entry or "start"),
    state.x or 3.0,
    state.y or 4.0
  )
end

function Save.decode(text)
  if type(text) ~= "string" or text == "" then return nil end
  local format_version = tonumber(string.match(text, '"format_version":(%d+)'))
  local content_version = tonumber(string.match(text, '"content_version":(%d+)'))
  if not format_version or format_version ~= 1 then return nil end
  if not content_version or content_version ~= 1 then return nil end
  local health = tonumber(string.match(text, '"health":(%d+)'))
  local max_health = tonumber(string.match(text, '"max_health":(%d+)'))
  local flares = tonumber(string.match(text, '"flares":(%d+)'))
  local keys = tonumber(string.match(text, '"keys":(%d+)'))
  local play_time = tonumber(string.match(text, '"play_time_seconds":(%d+)')) or 0
  local room = string.match(text, '"room":"([^"]*)"')
  local entry = string.match(text, '"entry":"([^"]*)"')
  if not health or not max_health or not flares or not keys or not room or not entry then
    return nil
  end
  local x = tonumber(string.match(text, '"x":([%-%d%.]+)'))
  local y = tonumber(string.match(text, '"y":([%-%d%.]+)'))
  if not x or not y then return nil end
  local has_shield = string.match(text, '"has_shield":(true)') ~= nil
  local has_flares = string.match(text, '"has_flares":(true)') ~= nil
  local flags_text = string.match(text, '"flags":"([^"]*)"') or ""
  local progress_text = string.match(text, '"progress":"([^"]*)"') or ""
  local progress = {}
  for segment in string.gmatch(progress_text, "([^|]+)") do
    local room_id, encoded = string.match(segment, "^([^:]+):(.*)$")
    if room_id and encoded then
      progress[room_id] = decode_set(encoded)
    end
  end
  return {
    format_version = format_version,
    content_version = content_version,
    health = health,
    max_health = max_health,
    flares = flares,
    keys = keys,
    play_time = play_time,
    has_shield = has_shield,
    has_flares = has_flares,
    flags = decode_set(flags_text),
    progress = progress,
    room = room,
    entry = entry,
    x = x,
    y = y,
  }
end

Save.format_version = 1
Save.content_version = 1

return Save
