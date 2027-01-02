-- Navigation data ported from the reference project's navigation.luau.
-- Coordinates are in reference units (main.luau scales them by WORLD_SCALE).

local Navigation = {}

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
  ["in-room-7-bed"] = { -446, -103 },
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
  ["bed-6"] = { "corridor-junction", "left-room-pair", "in-room-6-1", "in-room-6-2" },
  ["bed-7"] = { "corridor-junction", "left-room-pair", "in-room-7-1", "in-room-7-bed" },
  ["bed-8"] = { "corridor-junction", "left-room-pair", "in-room-8-bed" },
}

Navigation.WAYPOINTS = WAYPOINTS
Navigation.ROOM_PATHS = ROOM_PATHS
Navigation.ROOMS = { "bed-1", "bed-2", "bed-3", "bed-4", "bed-5", "bed-6", "bed-7", "bed-8" }
Navigation.PATIENT_ENTRY = { -267.0, -52.5, 85.0 }

function Navigation.pathForRoom(room)
  return Navigation.ROOM_PATHS[room]
end

return Navigation
