-- Demo authored behavior for Phase 1b vertical slice.
-- Declares a Pickup behavior with stable typed params and lifecycle hooks.

local base_y = nil

return loomis.behavior {
  name = "Pickup",
  params = {
    amount = { type = "number", default = 1, min = 0, step = 1, label = "Amount" },
    sound = { type = "sound", default = "blip", label = "Sound" },
    use_item = { type = "data", schema = "item", default = "health_pack", label = "Item" },
  },

  on_start = function(self)
    local _, y = loomis.get_position3d(self.entity)
    base_y = y or 0
    local item_name = "?"
    if self.params.use_item and self.params.use_item.name then item_name = tostring(self.params.use_item.name) end
    loomis.log("Pickup start amount=" .. tostring(self.params.amount) .. " sound=" .. tostring(self.params.sound) .. " item=" .. item_name)
  end,

  update = function(self, _dt)
    if base_y == nil then
      local _, y = loomis.get_position3d(self.entity)
      base_y = y or 0
    end
    local x, _, z = loomis.get_position3d(self.entity)
    if x == nil then return end
    -- Make the authored amount visible in play smokes.
    loomis.set_position3d(self.entity, x, base_y + tonumber(self.params.amount), z)
  end,

  on_destroy = function(self)
    loomis.log("Pickup destroy amount=" .. tostring(self.params.amount))
  end,
}
