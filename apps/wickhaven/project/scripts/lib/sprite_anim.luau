-- Shared sprite-sheet clip playback for UV-driven Loomis sprites.
-- Clips are authored data: frames (0-based sheet-cell indices), fps, loop flag.
local SpriteAnim = {}

function SpriteAnim.new(clips, initial)
  local player = {
    clips = clips,
    current = nil,
    time = 0,
    frame_index = 0,
    done = false,
    speed = 1,
  }
  if initial then SpriteAnim.play(player, initial, true) end
  return player
end

function SpriteAnim.play(player, name, restart)
  local clip = player.clips[name]
  if not clip then return false end
  if player.current == name and not restart then return true end
  player.current = name
  player.time = 0
  player.frame_index = 0
  player.done = false
  return true
end

function SpriteAnim.set_speed(player, speed)
  if speed and speed > 0 then player.speed = speed end
end

function SpriteAnim.update(player, dt)
  local clip = player.current and player.clips[player.current]
  if not clip then return nil end
  local frames = clip.frames
  if #frames == 0 then return nil end
  if not player.done and dt and dt > 0 then
    local fps = (clip.fps or 8) * (player.speed or 1)
    player.time = player.time + dt
    local advance = math.floor(player.time * fps)
    if advance > 0 then
      player.time = player.time - advance / fps
      local next_index = player.frame_index + advance
      if clip.loop then
        player.frame_index = next_index % #frames
      else
        if next_index >= #frames - 1 then
          player.frame_index = #frames - 1
          player.done = true
        else
          player.frame_index = next_index
        end
      end
    end
  end
  return frames[player.frame_index + 1]
end

function SpriteAnim.finished(player)
  return player.done == true
end

function SpriteAnim.current_clip(player)
  return player.current
end

function SpriteAnim.frame_index(player)
  return player.frame_index
end

-- Convert a sheet cell index into a top-left-origin UV rect (u0, v_top, u1, v_bottom).
function SpriteAnim.uv_for_cell(cell, columns, rows)
  local col = cell % columns
  local row = math.floor(cell / columns)
  return { col / columns, row / rows, (col + 1) / columns, (row + 1) / rows }
end

return SpriteAnim
