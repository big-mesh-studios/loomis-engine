-- Deterministic fixed-step replay probe for Loomis Phase 4 parity checks.
-- Run with host fixed stepping: browser ?fixedStep=0.0166666667&fixedFrames=120
-- and native --fixed-step=0.0166666667 --fixed-frames=120.
local M = {}
local step = 0
local accumulator = 0
local digest = 12345
local event_total = 0
local coroutine_done = 0
local probe_entity = 0
local done = false

function M.on_start(entity)
  loomis.on("probe", function(value)
    event_total = (event_total + math.floor(value * 100 + 0.5)) % 1000003
  end)
  loomis.start(function()
    loomis.wait(0.5)
    coroutine_done = 1
    loomis.emit("probe", 0.25)
  end)
  probe_entity = loomis.spawn()
  loomis.insert(probe_entity, "render.Transform3D")
  loomis.set_position3d(probe_entity, 1.25, 2.5, -3.75)
end

function M.update(entity, dt)
  if done then return end
  accumulator += dt
  while accumulator >= 1 / 60 and step < 120 do
    accumulator -= 1 / 60
    step += 1
    digest = (digest * 31 + step * 17) % 2147483647
    if step % 20 == 0 and step < 120 then
      loomis.emit("probe", step / 10)
    end
  end
  if step >= 120 then
    done = true
    local x, y, z = loomis.get_position3d(probe_entity)
    loomis.log(string.format(
      "PARITY step=%d digest=%d events=%d coro=%d pos=%.2f,%.2f,%.2f alive=%s",
      step,
      digest,
      event_total,
      coroutine_done,
      x or 0,
      y or 0,
      z or 0,
      tostring(loomis.is_alive(probe_entity))
    ))
  end
end

return M
