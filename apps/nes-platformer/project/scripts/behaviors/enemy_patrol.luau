-- Reusable patrol enemy behavior. Each behavior instance has its own Luau context, so
-- module locals keep per-enemy patrol state.
local base_x, base_y, dir = 0, 0, 1

return loomis.behavior {
  name = "EnemyPatrol",
  label = "Patrol Enemy",
  params = {
    speed = { type = "number", default = 1.5, min = 0.1, max = 8, step = 0.1, label = "Patrol speed" },
    range = { type = "number", default = 1.5, min = 0.1, max = 8, step = 0.1, label = "Patrol half-range" },
    hp = { type = "number", default = 2, min = 1, max = 20, step = 1, label = "Hit points" },
  },

  on_start = function(self)
    base_x, base_y = loomis.get_position2d(self.entity)
    base_x = base_x or 0
    base_y = base_y or 0
    dir = 1
    local hp = tonumber(self.params.hp) or 2
    loomis.set_field(self.entity, "gameplay.Health", "max", hp)
    loomis.set_field(self.entity, "gameplay.Health", "current", hp)
    loomis.set_field(self.entity, "gameplay.Health", "dead", false)
    loomis.play_animation(self.entity, "enemy_walk", true)
  end,

  update = function(self, dt)
    if dt <= 0 then return end
    local dead = loomis.get_field(self.entity, "gameplay.Health", "dead")
    if dead == true then return end
    local x = loomis.get_position2d(self.entity)
    if x == nil then return end
    local speed = tonumber(self.params.speed) or 1.5
    local range = tonumber(self.params.range) or 1.5
    local nx = x + dir * speed * dt
    if nx >= base_x + range then
      nx = base_x + range
      dir = -1
    elseif nx <= base_x - range then
      nx = base_x - range
      dir = 1
    end
    loomis.set_position2d(self.entity, nx, base_y)
    loomis.set_vector(self.entity, "render.Transform2D", "scale", { dir, 1 })
  end,
}
