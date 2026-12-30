-- Authored sprite-sheet clips. Frame indices refer to cells in hero.png (4 columns x 1 row,
-- 16x24 each): 0 front idle/step, 1 front step, 2 back, 3 side.
return {
  hero_clips = {
    idle_down = { frames = { 0 }, fps = 1, loop = true },
    walk_down = { frames = { 0, 1 }, fps = 8, loop = true },
    walk_up = { frames = { 2 }, fps = 1, loop = true },
    walk_side = { frames = { 3 }, fps = 1, loop = true },
    attack_down = { frames = { 0, 1, 0 }, fps = 14, loop = false },
    attack_side = { frames = { 1, 3, 3 }, fps = 14, loop = false },
  },
  hero_columns = 4,
  hero_rows = 1,
}
