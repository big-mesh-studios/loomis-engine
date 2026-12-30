-- Authored composed-hero clips.
-- hero_base.png: 8 columns x 4 rows of 32x32 frames, rows = down, up, left, right;
-- columns 0-3 = walk frames, columns 4-7 = attack frames.
-- hero_sword.png: 4 columns x 4 rows of 32x32 frames, rows = down, up, left, right.
-- hero_shield.png: 2 columns x 1 row of 32x32 frames (rest, raised block).
return {
  hero_columns = 8,
  hero_rows = 4,
  hero_clips = {
    idle_down = { frames = { 0 }, fps = 1, loop = true },
    idle_up = { frames = { 8 }, fps = 1, loop = true },
    idle_left = { frames = { 16 }, fps = 1, loop = true },
    idle_right = { frames = { 24 }, fps = 1, loop = true },
    walk_down = { frames = { 0, 1, 2, 3 }, fps = 10, loop = true },
    walk_up = { frames = { 8, 9, 10, 11 }, fps = 10, loop = true },
    walk_left = { frames = { 16, 17, 18, 19 }, fps = 10, loop = true },
    walk_right = { frames = { 24, 25, 26, 27 }, fps = 10, loop = true },
    attack_down = { frames = { 4, 5, 6, 7 }, fps = 17, loop = false },
    attack_up = { frames = { 12, 13, 14, 15 }, fps = 17, loop = false },
    attack_left = { frames = { 20, 21, 22, 23 }, fps = 17, loop = false },
    attack_right = { frames = { 28, 29, 30, 31 }, fps = 17, loop = false },
  },
  sword_columns = 4,
  sword_rows = 4,
  sword_clips = {
    attack_down = { frames = { 0, 1, 2, 3 }, fps = 17, loop = false },
    attack_up = { frames = { 4, 5, 6, 7 }, fps = 17, loop = false },
    attack_left = { frames = { 8, 9, 10, 11 }, fps = 17, loop = false },
    attack_right = { frames = { 12, 13, 14, 15 }, fps = 17, loop = false },
  },
  shield_columns = 2,
  shield_rows = 1,
  shield_rest = 0,
  shield_block = 1,
  -- Facing offsets (tiles) for the overlay sprites. Base sprite sits at the player foot.
  -- Negative Y draws in front of the base (lower/nearer Y sorts later); positive Y draws behind.
  shield_offsets = {
    down = { 0.36, -0.06 },
    up = { -0.36, 0.24 },
    left = { -0.38, -0.04 },
    right = { 0.38, -0.04 },
  },
  shield_block_offsets = {
    down = { 0.0, -0.10 },
    up = { 0.0, 0.16 },
    left = { -0.22, -0.06 },
    right = { 0.22, -0.06 },
  },
  sword_offsets = {
    down = { 0.0, -0.05 },
    up = { 0.0, 0.05 },
    left = { 0.0, -0.05 },
    right = { 0.0, -0.05 },
  },
}
