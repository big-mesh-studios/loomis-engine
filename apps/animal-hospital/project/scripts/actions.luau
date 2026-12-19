-- Journey actions ported from the reference project's actions.luau.
-- Used with ordinary Luau coroutines driven by main.luau.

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

return Actions
