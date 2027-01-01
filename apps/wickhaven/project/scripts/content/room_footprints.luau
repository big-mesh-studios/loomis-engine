-- Shared entity collision footprint metadata for Wickhaven room grids.
-- Read by runtime content/room_grid.luau and mirrored offline by tools/room_layout_check.py
-- so prop footprint rules live in one place.
return {
  tree_kinds = {
    "tree_green", "tree_green2", "tree_leafy", "tree_big",
    "tree_dark", "tree_dark2", "tree_dead", "tree_sakura",
  },
  house_kinds = {
    "house_orange", "house_beige", "house_red", "house_shop", "house_green",
  },
  solid_prop_kinds = {
    "box", "box_red", "urn_blue", "urn_gold", "urn_red", "urn_orange",
    "crate", "pillar", "crystal",
  },
  decorative_prop_kinds = {
    "lantern_gate", "everflame", "brazier_lit", "crystal_white",
  },
  house_width = 4,
  house_height = 3,
  house_anchor_offset_x = 2,
}
