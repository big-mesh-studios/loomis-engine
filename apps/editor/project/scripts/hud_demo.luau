-- Sample script-driven HUD for apps/editor/project/scenes/ui_demo.scene.
-- Play-mode UI input arrives as named script events; the script updates the
-- authoritative ECS UI components through the normal set_field/set_text commands.

local health = 100

local function set_label(text)
  local label = loomis.find("HUD Label")
  if label and loomis.is_alive(label) then
    loomis.set_text(label, "ui.Text", "text", text)
  end
end

loomis.on("ui.click", function(_entity)
  health = health - 10
  if health <= 0 then health = 100 end
  set_label("Health " .. tostring(health))
end)

loomis.on("ui.toggle", function(checked)
  local toggle = loomis.find("HUD Toggle")
  if toggle and loomis.is_alive(toggle) then
    loomis.set_field(toggle, "ui.Toggle", "checked", checked)
  end
  set_label(checked and "Sound on" or "Sound off")
end)

loomis.on("ui.range", function(value)
  local range = loomis.find("HUD Range")
  if range and loomis.is_alive(range) then
    loomis.set_field(range, "ui.Range", "value", value)
  end
  set_label(string.format("Volume %.2f", value))
end)

loomis.on("ui.commit", function(text)
  local input = loomis.find("HUD Input")
  if input and loomis.is_alive(input) then
    loomis.set_text(input, "ui.TextInput", "value", text)
  end
  set_label("Text: " .. tostring(text))
end)

local M = {}

function M.on_start(_entity)
  set_label("Health " .. tostring(health))
end

function M.update(_entity, _dt)
  -- Text input focus/caret/preedit are transient; committed values arrive via ui.commit.
end

return M
