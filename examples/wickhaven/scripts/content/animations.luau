-- Authored composed-hero clips for the ArMM1998 16x16 kit.
-- hero_base.png: 4 columns x 4 rows of 16x32 frames, rows = down, up, left, right; all four
-- columns are walk frames (the attack base reuses the standing frame while the sword overlay
-- supplies the swing and slash arc).
-- hero_sword.png: 4 columns x 4 rows of 32x32 frames, rows = down, up, right, left; each
-- frame contains only the blade/slash pixels extracted from the source attack animation.
-- Left-facing attacks reuse the right-facing sword row mirrored via negative X scale.
-- hero_shield.png: 2 columns x 1 row of 16x32 frames (rest, raised block).
return {
  hero_columns = 4,
  hero_rows = 4,
  hero_clips = {
    idle_down = { frames = { 0 }, fps = 1, loop = true },
    idle_up = { frames = { 4 }, fps = 1, loop = true },
    idle_left = { frames = { 8 }, fps = 1, loop = true },
    idle_right = { frames = { 12 }, fps = 1, loop = true },
    walk_down = { frames = { 0, 1, 2, 3 }, fps = 9, loop = true },
    walk_up = { frames = { 4, 5, 6, 7 }, fps = 9, loop = true },
    walk_left = { frames = { 8, 9, 10, 11 }, fps = 9, loop = true },
    walk_right = { frames = { 12, 13, 14, 15 }, fps = 9, loop = true },
    attack_down = { frames = { 0 }, fps = 1, loop = false },
    attack_up = { frames = { 4 }, fps = 1, loop = false },
    attack_left = { frames = { 8 }, fps = 1, loop = false },
    attack_right = { frames = { 12 }, fps = 1, loop = false },
  },
  sword_columns = 4,
  sword_rows = 4,
  sword_clips = {
    attack_down = { frames = { 0, 1, 2, 3 }, fps = 17, loop = false },
    attack_up = { frames = { 4, 5, 6, 7 }, fps = 17, loop = false },
    attack_right = { frames = { 8, 9, 10, 11 }, fps = 17, loop = false },
    attack_left = { frames = { 12, 13, 14, 15 }, fps = 17, loop = false },
  },
  shield_columns = 2,
  shield_rows = 1,
  shield_rest = 0,
  shield_block = 1,
  -- Facing offsets (tiles) for the overlay sprites relative to the player foot.
  -- Negative Y draws in front of the base (lower/nearer Y sorts later); positive Y draws behind.
  sword_offsets = {
    down = { 0.0, -0.03 },
    up = { 0.0, 0.03 },
    left = { 0.0, -0.03 },
    right = { 0.0, -0.03 },
  },
  shield_offsets = {
    down = { 0.24, -0.08 },
    up = { -0.24, 0.12 },
    left = { -0.24, -0.04 },
    right = { 0.24, -0.04 },
  },
  shield_block_offsets = {
    down = { 0.0, -0.12 },
    up = { 0.0, 0.10 },
    left = { -0.16, -0.05 },
    right = { 0.16, -0.05 },
  },
}
