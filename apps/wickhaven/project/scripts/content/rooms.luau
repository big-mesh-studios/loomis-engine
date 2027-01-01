-- Authored room content for Wickhaven's Last Light: room graph, doors, spawns, props,
-- interactables, hazards, broken walls, and braziers. Tilemaps live in assets/maps/*.tilemap;
-- collision/occupancy grids are derived at runtime from those maps + this file.
local RoomGrid = require("content/room_grid")

local defs = {
  ["room.village"] = {
    name = "Wickhaven",
    music = "village",
    spawn = { x = 12.50, y = 8.50 },
    doors = {
      { id = "east", dir = "east", to = "room.cliff_path", entry = "west" },
    },
    npcs = {
      { id = "maren", x = 14.50, y = 14.50 },
      { id = "old_pell", x = 8.50, y = 12.50 },
      { id = "june", x = 21.50, y = 8.50 },
      { id = "tobin", x = 31.50, y = 11.50 },
    },
    signs = {
      { id = "village_notice", x = 13.50, y = 11.50 },
    },
    enemies = {
    },
    chests = {
    },
    pickups = {
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
    },
    props = {
      { kind = "house_orange", x = 13.00, y = 15.04 },
      { kind = "house_beige", x = 18.00, y = 16.04 },
      { kind = "house_shop", x = 24.00, y = 8.04 },
      { kind = "house_red", x = 7.00, y = 8.04 },
      { kind = "house_green", x = 29.00, y = 17.04 },
      { kind = "tree_green2", x = 19.50, y = 24.22 },
      { kind = "tree_leafy", x = 22.50, y = 24.22 },
      { kind = "tree_green", x = 24.50, y = 24.22 },
      { kind = "tree_green", x = 11.50, y = 23.22 },
      { kind = "tree_green2", x = 26.50, y = 22.22 },
      { kind = "tree_green", x = 34.50, y = 22.22 },
      { kind = "tree_green", x = 9.50, y = 21.22 },
      { kind = "tree_leafy", x = 39.50, y = 21.22 },
      { kind = "tree_green2", x = 12.50, y = 20.22 },
      { kind = "tree_green", x = 20.50, y = 20.22 },
      { kind = "tree_green", x = 33.50, y = 20.22 },
      { kind = "tree_green", x = 36.50, y = 20.22 },
      { kind = "tree_green", x = 1.50, y = 19.22 },
      { kind = "tree_leafy", x = 40.50, y = 19.22 },
      { kind = "tree_green", x = 5.50, y = 18.22 },
      { kind = "tree_leafy", x = 21.50, y = 18.22 },
      { kind = "tree_leafy", x = 2.50, y = 17.22 },
      { kind = "tree_green", x = 38.50, y = 17.22 },
      { kind = "tree_green", x = 24.50, y = 16.22 },
      { kind = "tree_green", x = 1.50, y = 15.22 },
      { kind = "tree_green", x = 33.50, y = 10.22 },
      { kind = "tree_green", x = 29.50, y = 8.22 },
      { kind = "tree_green2", x = 1.50, y = 7.22 },
      { kind = "tree_green", x = 22.50, y = 6.22 },
      { kind = "tree_leafy", x = 29.50, y = 6.22 },
      { kind = "tree_green", x = 24.50, y = 5.22 },
      { kind = "tree_leafy", x = 39.50, y = 5.22 },
      { kind = "tree_green2", x = 4.50, y = 4.22 },
      { kind = "tree_leafy", x = 8.50, y = 4.22 },
      { kind = "tree_green", x = 15.50, y = 4.22 },
      { kind = "tree_green2", x = 29.50, y = 4.22 },
      { kind = "tree_leafy", x = 20.50, y = 3.22 },
      { kind = "tree_leafy", x = 39.50, y = 3.22 },
      { kind = "tree_green2", x = 6.50, y = 2.22 },
      { kind = "tree_green", x = 14.50, y = 2.22 },
      { kind = "tree_leafy", x = 29.50, y = 2.22 },
      { kind = "tree_leafy", x = 34.50, y = 18.22 },
      { kind = "tree_sakura", x = 41.50, y = 9.22 },
      { kind = "tree_sakura", x = 26.50, y = 3.22 },
      { kind = "tree_green2", x = 2.50, y = 11.22 },
      { kind = "tree_green2", x = 36.50, y = 22.22 },
      { kind = "tree_leafy", x = 41.50, y = 21.22 },
      { kind = "rock_brown", x = 29.50, y = 10.16 },
      { kind = "rock_brown", x = 40.50, y = 5.16 },
      { kind = "rock_brown", x = 3.50, y = 15.16 },
    },
    breakables = {
      { id = "break.village.1", kind = "bush", x = 9.50, y = 15.50, drop = "heart" },
      { id = "break.village.2", kind = "pot", x = 21.50, y = 9.50, drop = "flares" },
      { id = "break.village.3", kind = "pot", x = 15.50, y = 16.50, drop = "flares" },
      { id = "break.village.4", kind = "bush", x = 35.50, y = 10.50, drop = "flares" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
    },
  },
  ["room.cliff_path"] = {
    name = "Cliff Path",
    music = "field",
    doors = {
      { id = "west", dir = "west", to = "room.village", entry = "east" },
      { id = "east", dir = "east", to = "room.pine_hollow", entry = "west" },
    },
    npcs = {
    },
    signs = {
      { id = "cliff_trail", x = 6.50, y = 16.50 },
    },
    enemies = {
      { kind = "crawler", x = 15.50, y = 14.50 },
      { kind = "crawler", x = 36.50, y = 7.50 },
      { kind = "wisp", x = 32.50, y = 22.50 },
      { kind = "wisp", x = 25.50, y = 7.50 },
    },
    chests = {
    },
    pickups = {
      { id = "pickup.cliff_heart", kind = "heart", x = 8.50, y = 21.50 },
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
    },
    props = {
      { kind = "tree_green", x = 5.50, y = 26.22 },
      { kind = "tree_green", x = 24.50, y = 26.22 },
      { kind = "tree_green", x = 28.50, y = 26.22 },
      { kind = "tree_green", x = 36.50, y = 26.22 },
      { kind = "tree_green", x = 9.50, y = 25.22 },
      { kind = "tree_green", x = 44.50, y = 25.22 },
      { kind = "tree_green", x = 47.50, y = 25.22 },
      { kind = "tree_green", x = 1.50, y = 23.22 },
      { kind = "tree_green", x = 7.50, y = 23.22 },
      { kind = "tree_green", x = 9.50, y = 23.22 },
      { kind = "tree_green", x = 17.50, y = 23.22 },
      { kind = "tree_green", x = 20.50, y = 22.22 },
      { kind = "tree_green", x = 5.50, y = 21.22 },
      { kind = "tree_green", x = 47.50, y = 21.22 },
      { kind = "tree_green", x = 3.50, y = 20.22 },
      { kind = "tree_green", x = 15.50, y = 20.22 },
      { kind = "tree_green", x = 50.50, y = 20.22 },
      { kind = "tree_green", x = 26.50, y = 19.22 },
      { kind = "tree_green", x = 38.50, y = 19.22 },
      { kind = "tree_green", x = 45.50, y = 19.22 },
      { kind = "tree_green", x = 28.50, y = 18.22 },
      { kind = "tree_green", x = 30.50, y = 18.22 },
      { kind = "tree_green", x = 33.50, y = 18.22 },
      { kind = "tree_green", x = 47.50, y = 18.22 },
      { kind = "tree_green", x = 12.50, y = 17.22 },
      { kind = "tree_green", x = 27.50, y = 16.22 },
      { kind = "tree_green", x = 34.50, y = 16.22 },
      { kind = "tree_green", x = 29.50, y = 15.22 },
      { kind = "tree_green", x = 38.50, y = 12.22 },
      { kind = "tree_green", x = 3.50, y = 11.22 },
      { kind = "tree_green", x = 18.50, y = 11.22 },
      { kind = "tree_green", x = 40.50, y = 11.22 },
      { kind = "tree_green", x = 8.50, y = 10.22 },
      { kind = "tree_green", x = 13.50, y = 10.22 },
      { kind = "tree_green", x = 27.50, y = 10.22 },
      { kind = "tree_green", x = 34.50, y = 10.22 },
      { kind = "tree_green", x = 50.50, y = 10.22 },
      { kind = "tree_green", x = 3.50, y = 9.22 },
      { kind = "tree_green", x = 16.50, y = 9.22 },
      { kind = "tree_green", x = 7.50, y = 8.22 },
      { kind = "tree_green", x = 19.50, y = 8.22 },
      { kind = "tree_green", x = 11.50, y = 7.22 },
      { kind = "tree_green", x = 17.50, y = 17.22 },
      { kind = "tree_green", x = 44.50, y = 17.22 },
      { kind = "tree_green2", x = 42.50, y = 11.22 },
      { kind = "tree_green", x = 17.50, y = 7.22 },
      { kind = "tree_leafy", x = 5.50, y = 10.22 },
      { kind = "tree_green", x = 12.50, y = 21.22 },
      { kind = "tree_green2", x = 49.50, y = 24.22 },
      { kind = "rock_brown", x = 11.50, y = 11.16 },
      { kind = "rock_brown", x = 44.50, y = 19.16 },
      { kind = "rock_brown", x = 35.50, y = 16.16 },
    },
    breakables = {
      { id = "break.cliff_path.1", kind = "bush", x = 7.50, y = 21.50, drop = "heart" },
      { id = "break.cliff_path.2", kind = "bush", x = 11.50, y = 21.50, drop = "flares" },
      { id = "break.cliff_path.3", kind = "pot", x = 39.50, y = 18.50, drop = "heart" },
      { id = "break.cliff_path.4", kind = "bush", x = 16.50, y = 11.50, drop = "flares" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
    },
  },
  ["room.pine_hollow"] = {
    name = "Pine Hollow",
    music = "field",
    doors = {
      { id = "west", dir = "west", to = "room.cliff_path", entry = "east" },
      { id = "north", dir = "north", to = "room.lighthouse_approach", entry = "south" },
    },
    npcs = {
    },
    signs = {
      { id = "pine_hollow", x = 5.50, y = 18.50 },
    },
    enemies = {
      { kind = "crawler", x = 15.50, y = 16.50 },
      { kind = "crawler", x = 33.50, y = 19.50 },
      { kind = "crawler", x = 28.50, y = 8.50 },
      { kind = "wisp", x = 24.50, y = 23.50 },
      { kind = "wisp", x = 39.50, y = 11.50 },
    },
    chests = {
    },
    pickups = {
      { id = "pickup.pine_heart", kind = "heart", x = 8.50, y = 24.50 },
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
    },
    props = {
      { kind = "tree_dark", x = 2.50, y = 30.22 },
      { kind = "tree_big", x = 8.50, y = 30.22 },
      { kind = "tree_dark", x = 11.50, y = 30.22 },
      { kind = "tree_dark", x = 16.50, y = 30.22 },
      { kind = "tree_dark2", x = 22.50, y = 30.22 },
      { kind = "tree_dark", x = 42.50, y = 30.22 },
      { kind = "tree_dark", x = 52.50, y = 30.22 },
      { kind = "tree_big", x = 4.50, y = 29.22 },
      { kind = "tree_dark2", x = 18.50, y = 29.22 },
      { kind = "tree_dark2", x = 20.50, y = 29.22 },
      { kind = "tree_big", x = 45.50, y = 29.22 },
      { kind = "tree_dead", x = 49.50, y = 29.22 },
      { kind = "tree_big", x = 2.50, y = 28.22 },
      { kind = "tree_dark", x = 6.50, y = 28.22 },
      { kind = "tree_dark", x = 8.50, y = 28.22 },
      { kind = "tree_dark2", x = 11.50, y = 28.22 },
      { kind = "tree_big", x = 22.50, y = 28.22 },
      { kind = "tree_big", x = 42.50, y = 28.22 },
      { kind = "tree_dark", x = 51.50, y = 28.22 },
      { kind = "tree_big", x = 13.50, y = 27.22 },
      { kind = "tree_dark", x = 16.50, y = 27.22 },
      { kind = "tree_dark2", x = 18.50, y = 27.22 },
      { kind = "tree_dead", x = 20.50, y = 27.22 },
      { kind = "tree_dark", x = 4.50, y = 26.22 },
      { kind = "tree_dark", x = 8.50, y = 26.22 },
      { kind = "tree_big", x = 24.50, y = 26.22 },
      { kind = "tree_dead", x = 1.50, y = 25.22 },
      { kind = "tree_dark", x = 52.50, y = 25.22 },
      { kind = "tree_big", x = 13.50, y = 24.22 },
      { kind = "tree_dark", x = 48.50, y = 24.22 },
      { kind = "tree_dark2", x = 2.50, y = 23.22 },
      { kind = "tree_dark", x = 15.50, y = 23.22 },
      { kind = "tree_big", x = 51.50, y = 23.22 },
      { kind = "tree_dead", x = 12.50, y = 22.22 },
      { kind = "tree_big", x = 2.50, y = 21.22 },
      { kind = "tree_dark", x = 6.50, y = 21.22 },
      { kind = "tree_dark", x = 16.50, y = 21.22 },
      { kind = "tree_big", x = 47.50, y = 21.22 },
      { kind = "tree_dead", x = 50.50, y = 21.22 },
      { kind = "tree_dark", x = 11.50, y = 20.22 },
      { kind = "tree_dead", x = 22.50, y = 20.22 },
      { kind = "tree_dead", x = 25.50, y = 20.22 },
      { kind = "tree_dark", x = 29.50, y = 20.22 },
      { kind = "tree_dark2", x = 42.50, y = 20.22 },
      { kind = "tree_dark", x = 52.50, y = 20.22 },
      { kind = "tree_dark", x = 2.50, y = 19.22 },
      { kind = "tree_dark", x = 4.50, y = 19.22 },
      { kind = "tree_dark", x = 44.50, y = 19.22 },
      { kind = "tree_dark", x = 47.50, y = 19.22 },
      { kind = "tree_big", x = 22.50, y = 18.22 },
      { kind = "tree_dark2", x = 24.50, y = 18.22 },
      { kind = "tree_big", x = 30.50, y = 18.22 },
      { kind = "tree_dark", x = 44.50, y = 17.22 },
      { kind = "tree_dark", x = 48.50, y = 17.22 },
      { kind = "tree_dead", x = 51.50, y = 17.22 },
      { kind = "tree_dark", x = 42.50, y = 16.22 },
      { kind = "tree_dead", x = 46.50, y = 16.22 },
      { kind = "tree_dark2", x = 30.50, y = 15.22 },
      { kind = "tree_big", x = 36.50, y = 15.22 },
      { kind = "tree_big", x = 50.50, y = 15.22 },
      { kind = "tree_dark", x = 45.50, y = 14.22 },
      { kind = "tree_dark2", x = 2.50, y = 13.22 },
      { kind = "tree_dark", x = 4.50, y = 13.22 },
      { kind = "tree_big", x = 8.50, y = 13.22 },
      { kind = "tree_dark2", x = 11.50, y = 13.22 },
      { kind = "tree_dark2", x = 14.50, y = 13.22 },
      { kind = "tree_dark", x = 17.50, y = 13.22 },
      { kind = "tree_dark2", x = 30.50, y = 13.22 },
      { kind = "tree_dark", x = 49.50, y = 13.22 },
      { kind = "tree_dead", x = 6.50, y = 12.22 },
      { kind = "tree_dead", x = 19.50, y = 12.22 },
      { kind = "tree_dead", x = 3.50, y = 11.22 },
      { kind = "tree_dark", x = 29.50, y = 11.22 },
      { kind = "tree_dark", x = 36.50, y = 11.22 },
      { kind = "tree_dark", x = 51.50, y = 11.22 },
      { kind = "tree_dark2", x = 6.50, y = 10.22 },
      { kind = "tree_dark", x = 10.50, y = 10.22 },
      { kind = "tree_dark", x = 2.50, y = 9.22 },
      { kind = "tree_dark2", x = 52.50, y = 9.22 },
      { kind = "tree_dead", x = 8.50, y = 8.22 },
      { kind = "tree_dark2", x = 10.50, y = 8.22 },
      { kind = "tree_dark", x = 50.50, y = 8.22 },
      { kind = "tree_big", x = 4.50, y = 7.22 },
      { kind = "tree_dark", x = 6.50, y = 7.22 },
      { kind = "tree_dead", x = 1.50, y = 6.22 },
      { kind = "tree_dead", x = 10.50, y = 6.22 },
      { kind = "tree_dark", x = 43.50, y = 6.22 },
      { kind = "tree_dark", x = 45.50, y = 6.22 },
      { kind = "tree_dark", x = 48.50, y = 6.22 },
      { kind = "tree_dead", x = 51.50, y = 6.22 },
      { kind = "tree_dark2", x = 3.50, y = 5.22 },
      { kind = "tree_big", x = 6.50, y = 5.22 },
      { kind = "tree_dark", x = 11.50, y = 4.22 },
      { kind = "tree_dark", x = 1.50, y = 3.22 },
      { kind = "tree_dark", x = 5.50, y = 3.22 },
      { kind = "tree_big", x = 42.50, y = 3.22 },
      { kind = "tree_dark2", x = 46.50, y = 3.22 },
      { kind = "tree_dark", x = 48.50, y = 3.22 },
      { kind = "tree_dead", x = 52.50, y = 3.22 },
      { kind = "tree_big", x = 11.50, y = 2.22 },
      { kind = "tree_big", x = 16.50, y = 1.22 },
      { kind = "tree_big", x = 19.50, y = 1.22 },
      { kind = "tree_dark", x = 22.50, y = 1.22 },
      { kind = "tree_dark2", x = 33.50, y = 1.22 },
      { kind = "tree_dead", x = 40.50, y = 1.22 },
      { kind = "tree_dark", x = 45.50, y = 1.22 },
      { kind = "tree_dark", x = 49.50, y = 1.22 },
      { kind = "tree_dead", x = 22.50, y = 26.22 },
      { kind = "tree_big", x = 36.50, y = 18.22 },
      { kind = "tree_dark2", x = 36.50, y = 7.22 },
      { kind = "tree_dark", x = 4.50, y = 9.22 },
      { kind = "rock_brown", x = 41.50, y = 13.16 },
      { kind = "rock_brown", x = 35.50, y = 1.16 },
      { kind = "rock_brown", x = 12.50, y = 26.16 },
    },
    breakables = {
      { id = "break.pine_hollow.1", kind = "bush", x = 6.50, y = 24.50, drop = "heart" },
      { id = "break.pine_hollow.2", kind = "bush", x = 11.50, y = 24.50, drop = "flares" },
      { id = "break.pine_hollow.3", kind = "pot", x = 22.50, y = 23.50, drop = "heart" },
      { id = "break.pine_hollow.4", kind = "bush", x = 6.50, y = 13.50, drop = "heart" },
      { id = "break.pine_hollow.5", kind = "pot", x = 36.50, y = 21.50, drop = "flares" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
    },
  },
  ["room.lighthouse_approach"] = {
    name = "Lighthouse Approach",
    music = "field",
    doors = {
      { id = "south", dir = "south", to = "room.pine_hollow", entry = "north" },
      { id = "north", dir = "north", to = "room.lantern_entrance", entry = "south" },
    },
    npcs = {
    },
    signs = {
      { id = "lighthouse_door", x = 20.50, y = 12.50 },
    },
    enemies = {
      { kind = "crawler", x = 18.50, y = 14.50 },
      { kind = "crawler", x = 28.50, y = 6.50 },
      { kind = "wisp", x = 34.50, y = 19.50 },
      { kind = "wisp", x = 16.50, y = 21.50 },
    },
    chests = {
    },
    pickups = {
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
    },
    props = {
      { kind = "house_beige", x = 11.00, y = 9.04 },
      { kind = "lantern_gate", x = 24.00, y = 25.45 },
      { kind = "tree_green", x = 3.50, y = 26.22 },
      { kind = "tree_green", x = 9.50, y = 26.22 },
      { kind = "tree_green", x = 16.50, y = 26.22 },
      { kind = "tree_green", x = 41.50, y = 26.22 },
      { kind = "tree_green", x = 45.50, y = 26.22 },
      { kind = "tree_green", x = 26.50, y = 25.22 },
      { kind = "tree_green", x = 28.50, y = 25.22 },
      { kind = "tree_green", x = 38.50, y = 25.22 },
      { kind = "tree_green", x = 43.50, y = 25.22 },
      { kind = "tree_green", x = 16.50, y = 24.22 },
      { kind = "tree_green", x = 40.50, y = 24.22 },
      { kind = "tree_green", x = 4.50, y = 23.22 },
      { kind = "tree_green", x = 6.50, y = 23.22 },
      { kind = "tree_green", x = 10.50, y = 23.22 },
      { kind = "tree_green", x = 13.50, y = 22.22 },
      { kind = "tree_green", x = 1.50, y = 21.22 },
      { kind = "tree_green", x = 5.50, y = 21.22 },
      { kind = "tree_green", x = 12.50, y = 20.22 },
      { kind = "tree_green", x = 17.50, y = 20.22 },
      { kind = "tree_green", x = 20.50, y = 19.22 },
      { kind = "tree_green", x = 46.50, y = 19.22 },
      { kind = "tree_green", x = 8.50, y = 18.22 },
      { kind = "tree_green", x = 10.50, y = 18.22 },
      { kind = "tree_green", x = 12.50, y = 18.22 },
      { kind = "tree_green", x = 15.50, y = 18.22 },
      { kind = "tree_green", x = 28.50, y = 18.22 },
      { kind = "tree_green", x = 3.50, y = 17.22 },
      { kind = "tree_green", x = 26.50, y = 17.22 },
      { kind = "tree_green", x = 38.50, y = 17.22 },
      { kind = "tree_green", x = 40.50, y = 17.22 },
      { kind = "tree_green", x = 5.50, y = 16.22 },
      { kind = "tree_green", x = 43.50, y = 16.22 },
      { kind = "tree_green", x = 41.50, y = 15.22 },
      { kind = "tree_green", x = 6.50, y = 14.22 },
      { kind = "tree_green", x = 45.50, y = 14.22 },
      { kind = "tree_green", x = 8.50, y = 13.22 },
      { kind = "tree_green", x = 39.50, y = 13.22 },
      { kind = "tree_green", x = 2.50, y = 12.22 },
      { kind = "tree_green", x = 25.50, y = 11.22 },
      { kind = "tree_green", x = 18.50, y = 10.22 },
      { kind = "tree_green", x = 16.50, y = 9.22 },
      { kind = "tree_green", x = 26.50, y = 9.22 },
      { kind = "tree_green", x = 34.50, y = 8.22 },
      { kind = "tree_green", x = 9.50, y = 7.22 },
      { kind = "tree_green", x = 11.50, y = 7.22 },
      { kind = "tree_green", x = 14.50, y = 7.22 },
      { kind = "tree_green", x = 29.50, y = 7.22 },
      { kind = "tree_green", x = 37.50, y = 7.22 },
      { kind = "tree_green", x = 9.50, y = 5.22 },
      { kind = "tree_green", x = 11.50, y = 5.22 },
      { kind = "tree_green", x = 16.50, y = 5.22 },
      { kind = "tree_green", x = 26.50, y = 3.22 },
      { kind = "tree_green", x = 37.50, y = 3.22 },
      { kind = "tree_green", x = 33.50, y = 2.22 },
      { kind = "tree_green", x = 35.50, y = 2.22 },
      { kind = "tree_green", x = 1.50, y = 1.22 },
      { kind = "tree_green", x = 4.50, y = 1.22 },
      { kind = "tree_green", x = 17.50, y = 1.22 },
      { kind = "tree_green", x = 21.50, y = 1.22 },
      { kind = "tree_green", x = 27.50, y = 1.22 },
      { kind = "tree_green2", x = 8.50, y = 16.22 },
      { kind = "tree_leafy", x = 4.50, y = 19.22 },
      { kind = "tree_green", x = 18.50, y = 24.22 },
      { kind = "tree_green2", x = 30.50, y = 10.22 },
      { kind = "rock_brown", x = 12.50, y = 17.16 },
      { kind = "rock_brown", x = 29.50, y = 12.16 },
      { kind = "rock_brown", x = 37.50, y = 10.16 },
      { kind = "rock_brown", x = 8.50, y = 5.16 },
      { kind = "rock_brown", x = 18.50, y = 22.16 },
    },
    breakables = {
      { id = "break.lighthouse_approach.1", kind = "bush", x = 12.50, y = 14.50, drop = "heart" },
      { id = "break.lighthouse_approach.2", kind = "pot", x = 29.50, y = 16.50, drop = "flares" },
      { id = "break.lighthouse_approach.3", kind = "pot", x = 24.50, y = 9.50, drop = "heart" },
      { id = "break.lighthouse_approach.4", kind = "bush", x = 16.50, y = 8.50, drop = "flares" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
      { id = "brazier.lighthouse_approach.1", x = 20.50, y = 15.50, flag = "" },
      { id = "brazier.lighthouse_approach.2", x = 25.50, y = 15.50, flag = "" },
    },
  },
  ["room.lantern_entrance"] = {
    name = "Sunken Lantern: Entry",
    music = "dungeon",
    auto_save_flag = "save.dungeon_entrance",
    doors = {
      { id = "south", dir = "south", to = "room.lighthouse_approach", entry = "north" },
      { id = "north", dir = "north", to = "room.lantern_hub", entry = "south" },
    },
    npcs = {
    },
    signs = {
    },
    enemies = {
      { kind = "wisp", x = 24.50, y = 8.50 },
    },
    chests = {
    },
    pickups = {
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
      { id = "hazard.lantern_entrance.1", x = 15.50, y = 14.50 },
      { id = "hazard.lantern_entrance.2", x = 20.50, y = 14.50 },
      { id = "hazard.lantern_entrance.3", x = 11.50, y = 11.50 },
      { id = "hazard.lantern_entrance.4", x = 24.50, y = 11.50 },
    },
    props = {
      { kind = "box", x = 6.50, y = 16.08 },
      { kind = "urn_blue", x = 29.50, y = 16.08 },
      { kind = "crate", x = 6.50, y = 5.08 },
      { kind = "urn_gold", x = 29.50, y = 5.08 },
    },
    breakables = {
      { id = "break.lantern_entrance.1", kind = "pot", x = 8.50, y = 14.50, drop = "heart" },
      { id = "break.lantern_entrance.2", kind = "pot", x = 27.50, y = 14.50, drop = "flares" },
      { id = "break.lantern_entrance.3", kind = "pot", x = 8.50, y = 9.50, drop = "heart" },
      { id = "break.lantern_entrance.4", kind = "pot", x = 27.50, y = 9.50, drop = "flares" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
      { id = "brazier.lantern_entrance.1", x = 13.50, y = 13.50, flag = "" },
      { id = "brazier.lantern_entrance.2", x = 22.50, y = 13.50, flag = "" },
    },
  },
  ["room.lantern_hub"] = {
    name = "Sunken Lantern: Cistern Hub",
    music = "dungeon",
    doors = {
      { id = "south", dir = "south", to = "room.lantern_entrance", entry = "north" },
      { id = "west", dir = "west", to = "room.lantern_combat_a", entry = "east" },
      { id = "east", dir = "east", to = "room.lantern_combat_b", entry = "west" },
      { id = "north", dir = "north", to = "room.lantern_item_room", entry = "south", locked_key = true },
    },
    npcs = {
    },
    signs = {
    },
    enemies = {
    },
    chests = {
    },
    pickups = {
    },
    save_points = {
      { id = "save.hub_lamp", x = 13.50, y = 12.50 },
    },
    racks = {
    },
    hazards = {
      { id = "hazard.lantern_hub.1", x = 26.50, y = 20.50 },
      { id = "hazard.lantern_hub.2", x = 14.50, y = 16.50 },
      { id = "hazard.lantern_hub.3", x = 29.50, y = 11.50 },
      { id = "hazard.lantern_hub.4", x = 17.50, y = 7.50 },
    },
    props = {
      { kind = "pillar", x = 5.50, y = 18.08 },
      { kind = "pillar", x = 38.50, y = 18.08 },
      { kind = "pillar", x = 5.50, y = 9.08 },
      { kind = "pillar", x = 38.50, y = 9.08 },
    },
    breakables = {
      { id = "break.lantern_hub.1", kind = "pot", x = 8.50, y = 18.50, drop = "heart" },
      { id = "break.lantern_hub.2", kind = "pot", x = 35.50, y = 18.50, drop = "flares" },
      { id = "break.lantern_hub.3", kind = "pot", x = 8.50, y = 9.50, drop = "flares" },
      { id = "break.lantern_hub.4", kind = "pot", x = 35.50, y = 9.50, drop = "heart" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
      { id = "brazier.lantern_hub.1", x = 15.50, y = 19.50, flag = "" },
      { id = "brazier.lantern_hub.2", x = 28.50, y = 19.50, flag = "" },
      { id = "brazier.lantern_hub.3", x = 15.50, y = 7.50, flag = "" },
      { id = "brazier.lantern_hub.4", x = 28.50, y = 7.50, flag = "" },
    },
  },
  ["room.lantern_combat_a"] = {
    name = "Sunken Lantern: Cistern Landing",
    music = "dungeon",
    doors = {
      { id = "east", dir = "east", to = "room.lantern_hub", entry = "west" },
      { id = "north", dir = "north", to = "room.lantern_key_room", entry = "south" },
    },
    npcs = {
    },
    signs = {
    },
    enemies = {
      { kind = "crawler", x = 16.50, y = 14.50 },
      { kind = "crawler", x = 27.50, y = 14.50 },
      { kind = "wisp", x = 25.50, y = 18.50 },
      { kind = "wisp", x = 18.50, y = 9.50 },
    },
    chests = {
    },
    pickups = {
      { id = "pickup.combat_a_heart", kind = "heart", x = 36.50, y = 15.50 },
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
      { id = "hazard.lantern_combat_a.1", x = 21.50, y = 17.50 },
      { id = "hazard.lantern_combat_a.2", x = 10.50, y = 16.50 },
      { id = "hazard.lantern_combat_a.3", x = 14.50, y = 14.50 },
      { id = "hazard.lantern_combat_a.4", x = 28.50, y = 13.50 },
      { id = "hazard.lantern_combat_a.5", x = 33.50, y = 11.50 },
      { id = "hazard.lantern_combat_a.6", x = 21.50, y = 10.50 },
    },
    props = {
      { kind = "crate", x = 10.50, y = 13.08 },
      { kind = "urn_red", x = 33.50, y = 13.08 },
      { kind = "box_red", x = 20.50, y = 7.08 },
      { kind = "box", x = 23.50, y = 20.08 },
    },
    breakables = {
      { id = "break.lantern_combat_a.1", kind = "pot", x = 6.50, y = 14.50, drop = "heart" },
      { id = "break.lantern_combat_a.2", kind = "pot", x = 37.50, y = 14.50, drop = "flares" },
      { id = "break.lantern_combat_a.3", kind = "pot", x = 17.50, y = 21.50, drop = "flares" },
      { id = "break.lantern_combat_a.4", kind = "pot", x = 26.50, y = 7.50, drop = "heart" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
      { id = "brazier.lantern_combat_a.1", x = 13.50, y = 20.50, flag = "" },
      { id = "brazier.lantern_combat_a.2", x = 30.50, y = 20.50, flag = "" },
      { id = "brazier.lantern_combat_a.3", x = 13.50, y = 7.50, flag = "" },
      { id = "brazier.lantern_combat_a.4", x = 30.50, y = 7.50, flag = "" },
    },
  },
  ["room.lantern_key_room"] = {
    name = "Sunken Lantern: Lamp Room",
    music = "dungeon",
    doors = {
      { id = "south", dir = "south", to = "room.lantern_combat_a", entry = "north" },
    },
    npcs = {
    },
    signs = {
    },
    enemies = {
      { kind = "wisp", x = 12.50, y = 12.50 },
      { kind = "wisp", x = 23.50, y = 16.50 },
      { kind = "crawler", x = 18.50, y = 10.50 },
    },
    chests = {
      { id = "chest.key_room", gives = "key", x = 18.50, y = 17.50 },
    },
    pickups = {
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
      { id = "hazard.lantern_key_room.1", x = 12.50, y = 10.50 },
      { id = "hazard.lantern_key_room.2", x = 23.50, y = 10.50 },
      { id = "hazard.lantern_key_room.3", x = 15.50, y = 7.50 },
      { id = "hazard.lantern_key_room.4", x = 20.50, y = 7.50 },
    },
    props = {
      { kind = "urn_gold", x = 6.50, y = 11.08 },
      { kind = "urn_gold", x = 29.50, y = 11.08 },
    },
    breakables = {
      { id = "break.lantern_key_room.1", kind = "pot", x = 9.50, y = 14.50, drop = "heart" },
      { id = "break.lantern_key_room.2", kind = "pot", x = 26.50, y = 14.50, drop = "flares" },
      { id = "break.lantern_key_room.3", kind = "pot", x = 11.50, y = 7.50, drop = "heart" },
      { id = "break.lantern_key_room.4", kind = "pot", x = 24.50, y = 7.50, drop = "flares" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
      { id = "brazier.lantern_key_room.1", x = 14.50, y = 17.50, flag = "" },
      { id = "brazier.lantern_key_room.2", x = 21.50, y = 17.50, flag = "" },
      { id = "brazier.lantern_key_room.3", x = 10.50, y = 8.50, flag = "" },
      { id = "brazier.lantern_key_room.4", x = 25.50, y = 8.50, flag = "" },
    },
  },
  ["room.lantern_combat_b"] = {
    name = "Sunken Lantern: Pump Room",
    music = "dungeon",
    doors = {
      { id = "west", dir = "west", to = "room.lantern_hub", entry = "east" },
    },
    npcs = {
    },
    signs = {
    },
    enemies = {
      { kind = "crawler", x = 16.50, y = 12.50 },
      { kind = "crawler", x = 25.50, y = 12.50 },
      { kind = "wisp", x = 30.50, y = 14.50 },
      { kind = "wisp", x = 12.50, y = 10.50 },
    },
    chests = {
    },
    pickups = {
      { id = "pickup.combat_b_heart_container", kind = "tideheart", x = 34.50, y = 12.50 },
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
      { id = "hazard.lantern_combat_b.1", x = 18.50, y = 16.50 },
      { id = "hazard.lantern_combat_b.2", x = 13.50, y = 14.50 },
      { id = "hazard.lantern_combat_b.3", x = 27.50, y = 14.50 },
      { id = "hazard.lantern_combat_b.4", x = 22.50, y = 12.50 },
      { id = "hazard.lantern_combat_b.5", x = 18.50, y = 7.50 },
    },
    props = {
      { kind = "crate", x = 15.50, y = 13.08 },
      { kind = "crate", x = 21.50, y = 11.08 },
      { kind = "crystal", x = 35.50, y = 19.08 },
      { kind = "urn_orange", x = 5.50, y = 20.08 },
    },
    breakables = {
      { id = "break.lantern_combat_b.1", kind = "pot", x = 6.50, y = 15.50, drop = "heart" },
      { id = "break.lantern_combat_b.2", kind = "pot", x = 34.50, y = 15.50, drop = "flares" },
      { id = "break.lantern_combat_b.3", kind = "pot", x = 6.50, y = 9.50, drop = "flares" },
      { id = "break.lantern_combat_b.4", kind = "pot", x = 34.50, y = 9.50, drop = "heart" },
      { id = "break.lantern_combat_b.5", kind = "pot", x = 22.50, y = 19.50, drop = "heart" },
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
      { id = "brazier.lantern_combat_b.1", x = 9.50, y = 17.50, flag = "" },
      { id = "brazier.lantern_combat_b.2", x = 30.50, y = 17.50, flag = "" },
      { id = "brazier.lantern_combat_b.3", x = 9.50, y = 7.50, flag = "" },
      { id = "brazier.lantern_combat_b.4", x = 30.50, y = 7.50, flag = "" },
    },
  },
  ["room.lantern_item_room"] = {
    name = "Sunken Lantern: Flare Vault",
    music = "dungeon",
    crack_hint = true,
    doors = {
      { id = "south", dir = "south", to = "room.lantern_hub", entry = "north" },
      { id = "north", dir = "north", to = "room.lantern_boss", entry = "south", requires_flag = "flag.crack.item_boss_open" },
    },
    npcs = {
    },
    signs = {
    },
    enemies = {
    },
    chests = {
      { id = "chest.item_room", gives = "flares", x = 7.50, y = 17.50 },
    },
    pickups = {
      { id = "pickup.item_secret_heart", kind = "heart", x = 37.50, y = 14.50 },
    },
    save_points = {
    },
    racks = {
      { id = "supply.flare_rack", x = 31.50, y = 15.50 },
    },
    hazards = {
      { id = "hazard.lantern_item_room.1", x = 18.50, y = 12.50 },
      { id = "hazard.lantern_item_room.2", x = 21.50, y = 12.50 },
    },
    props = {
      { kind = "crystal", x = 6.50, y = 12.08 },
      { kind = "urn_gold", x = 33.50, y = 7.08 },
      { kind = "crate", x = 31.50, y = 6.08 },
    },
    breakables = {
      { id = "break.lantern_item_room.1", kind = "pot", x = 7.50, y = 15.50, drop = "flares" },
      { id = "break.lantern_item_room.2", kind = "pot", x = 7.50, y = 9.50, drop = "heart" },
      { id = "break.lantern_item_room.3", kind = "pot", x = 31.50, y = 19.50, drop = "flares" },
      { id = "break.lantern_item_room.4", kind = "pot", x = 11.50, y = 7.50, drop = "heart" },
      { id = "break.lantern_item_room.5", kind = "pot", x = 28.50, y = 7.50, drop = "flares" },
    },
    cracks = {
      { group = "crack.item_boss", flag = "flag.crack.item_boss_open", tx = 19, ty = 0, x = 19.50, y = 25.50, hint = true },
      { group = "crack.item_boss", flag = "flag.crack.item_boss_open", tx = 20, ty = 0, x = 20.50, y = 25.50, hint = true },
    },
    secret_walls = {
      { flag = "flag.secret.item_room_open", cells = {{ x = 34, y = 11 }, { x = 34, y = 12 } } },
    },
    braziers = {
      { id = "brazier.lantern_item_room.1", x = 10.50, y = 11.50, flag = "flag.brazier.lantern_item_room.1" },
      { id = "brazier.lantern_item_room.2", x = 29.50, y = 11.50, flag = "flag.brazier.lantern_item_room.2" },
      { id = "brazier.lantern_item_room.3", x = 13.50, y = 17.50, flag = "" },
      { id = "brazier.lantern_item_room.4", x = 26.50, y = 17.50, flag = "" },
    },
    brazier_reward = { lit_flags = {"flag.brazier.lantern_item_room.1", "flag.brazier.lantern_item_room.2"}, opens_flag = "flag.secret.item_room_open", banner = "Both braziers flare! A hidden cache opens to the east." },
  },
  ["room.lantern_boss"] = {
    name = "Sunken Lantern: Snuffer's Nest",
    music = "boss",
    doors = {
      { id = "south", dir = "south", to = "room.lantern_item_room", entry = "north" },
      { id = "north", dir = "north", to = "room.lantern_ending", entry = "south", requires_flag = "flag.everflame_recovered" },
    },
    npcs = {
    },
    signs = {
    },
    enemies = {
    },
    chests = {
    },
    pickups = {
      { id = "pickup.everflame", kind = "everflame", x = 16.50, y = 11.50, requires_flag = "flag.boss_snuffer_defeated" },
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
      { id = "hazard.lantern_boss.1", x = 16.50, y = 16.50 },
      { id = "hazard.lantern_boss.2", x = 7.50, y = 10.50 },
      { id = "hazard.lantern_boss.3", x = 24.50, y = 10.50 },
    },
    props = {
      { kind = "pillar", x = 5.50, y = 11.08 },
      { kind = "pillar", x = 26.50, y = 11.08 },
      { kind = "urn_red", x = 13.50, y = 3.08 },
      { kind = "urn_red", x = 18.50, y = 3.08 },
    },
    breakables = {
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
      { id = "brazier.lantern_boss.1", x = 8.50, y = 14.50, flag = "" },
      { id = "brazier.lantern_boss.2", x = 23.50, y = 14.50, flag = "" },
      { id = "brazier.lantern_boss.3", x = 8.50, y = 6.50, flag = "" },
      { id = "brazier.lantern_boss.4", x = 23.50, y = 6.50, flag = "" },
    },
    boss = { id = "boss.snuffer", x = 16.50, y = 11.50 },
  },
  ["room.lantern_ending"] = {
    name = "Sunken Lantern: Beacon Chamber",
    music = "ending",
    ending = true,
    doors = {
      { id = "south", dir = "south", to = "room.lantern_boss", entry = "north" },
    },
    npcs = {
    },
    signs = {
    },
    enemies = {
    },
    chests = {
    },
    pickups = {
    },
    save_points = {
    },
    racks = {
    },
    hazards = {
    },
    props = {
      { kind = "lantern_gate", x = 16.00, y = 15.05 },
      { kind = "everflame", x = 16.00, y = 13.60 },
      { kind = "brazier_lit", x = 12.50, y = 13.60 },
      { kind = "brazier_lit", x = 19.50, y = 13.60 },
      { kind = "crystal_white", x = 11.00, y = 15.20 },
      { kind = "crystal_white", x = 21.00, y = 15.20 },
    },
    breakables = {
    },
    cracks = {
    },
    secret_walls = {
    },
    braziers = {
      { id = "brazier.lantern_ending.1", x = 11.50, y = 11.50, flag = "" },
      { id = "brazier.lantern_ending.2", x = 20.50, y = 11.50, flag = "" },
    },
  },
}

for id, def in pairs(defs) do
  local slug = string.sub(id, 6)
  def.id = id
  def.scene = "scenes/room_" .. slug .. ".scene"
  def.map = "map_" .. slug
  -- Resolve tilemap-backed fields lazily: script validation loads modules in a probe
  -- context without engine host callbacks, so top-level module code must stay pure data.
  setmetatable(def, {
    __index = function(self, key)
      if key == "grid" then
        local grid = RoomGrid.build(self)
        rawset(self, "grid", grid)
        return grid
      elseif key == "width" or key == "height" then
        local info = loomis.tilemap_info(self.map)
        if not info then return nil end
        rawset(self, "width", info.width)
        rawset(self, "height", info.height)
        return rawget(self, key)
      end
      return nil
    end,
  })
end

return defs
