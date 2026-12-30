#!/usr/bin/env python3
"""Curate the CC0 Ninja Adventure subset shipped by Wickhaven's Last Light.

Usage:
    python3 apps/wickhaven/tools/curate_ninja_assets.py <path-to-Ninja-Adventure-Asset-Pack> [--out DIR]

Reads only the selected source sprites/tiles/audio from the full pack (never committed),
packs compact project atlases, transcodes music and SFX to OGG Vorbis, and writes
`scripts/content/atlas.luau` (object UV table + tile ids) plus a provenance manifest
(`curation_manifest.json` next to the output root) for CREDITS.md.

Source pack: "Ninja Adventure - Asset Pack" by Pixel-Boy + AAA, CC0 1.0
https://pixel-boy.itch.io/ninja-adventure-asset-pack
"""
from __future__ import annotations

import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]
PACK_SHA_SOURCES: dict[str, str] = {}

TILE = 16
ATLAS_COLS = 16
ATLAS_ROWS = 8


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


class Atlas:
    def __init__(self, width: int = 448) -> None:
        self.width = width
        self.placements: list[tuple[str, Image.Image]] = []
        self._packed: dict[str, tuple[int, int, int, int]] = {}

    def add(self, name: str, image: Image.Image) -> None:
        if name in self._packed:
            raise ValueError(f"duplicate atlas entry {name}")
        self.placements.append((name, image.convert("RGBA")))

    def pack(self, pad: int = 1) -> tuple[Image.Image, dict[str, tuple[int, int, int, int]]]:
        # Sort by height then width for a compact shelf packing; order does not matter because
        # the Luau table records exact rectangles.
        items = sorted(self.placements, key=lambda kv: (-kv[1].height, -kv[1].width, kv[0]))
        x = y = pad
        row_h = 0
        rects: dict[str, tuple[int, int, int, int]] = {}
        for name, im in items:
            if x + im.width + pad > self.width:
                x = pad
                y += row_h + pad
                row_h = 0
            rects[name] = (x, y, im.width, im.height)
            x += im.width + pad
            row_h = max(row_h, im.height)
        height = y + row_h + pad
        # round height up to even for tidy PNG dimensions
        height += height % 2
        atlas = Image.new("RGBA", (self.width, height), (0, 0, 0, 0))
        for name, im in items:
            px, py, _, _ = rects[name]
            atlas.alpha_composite(im, (px, py))
        self._packed = rects
        return atlas, rects


class TileAtlas:
    def __init__(self, cols: int = ATLAS_COLS, rows: int = ATLAS_ROWS) -> None:
        self.cols = cols
        self.rows = rows
        self.image = Image.new("RGBA", (cols * TILE, rows * TILE), (0, 0, 0, 0))
        self.ids: dict[str, int] = {}

    def put(self, name: str, tile: Image.Image) -> int:
        if name in self.ids:
            return self.ids[name]
        index = len(self.ids)
        if index >= self.cols * self.rows:
            raise ValueError("tile atlas full")
        col, row = index % self.cols, index // self.cols
        self.image.alpha_composite(tile.convert("RGBA"), (col * TILE, row * TILE))
        tile_id = index + 1  # one-based plain tile id; 0 means empty
        self.ids[name] = tile_id
        return tile_id

    def block(self, prefix: str, sheet: Image.Image, col: int, row: int, w: int, h: int, names: list[list[str]], cell: int = TILE) -> dict[str, int]:
        result: dict[str, int] = {}
        for dy in range(h):
            for dx in range(w):
                tile = sheet.crop(((col + dx) * cell, (row + dy) * cell, (col + dx + 1) * cell, (row + dy + 1) * cell))
                result[names[dy][dx]] = self.put(names[dy][dx], tile)
        return result


def src_img(pack: Path, rel: str) -> Image.Image:
    path = pack / rel
    if not path.exists():
        raise FileNotFoundError(rel)
    PACK_SHA_SOURCES[rel] = sha256(path)
    return Image.open(path).convert("RGBA")


def crop(pack: Path, rel: str, x: int, y: int, w: int, h: int) -> Image.Image:
    return src_img(pack, rel).crop((x, y, x + w, y + h))


def frame(pack: Path, rel: str, cell_w: int, cell_h: int, col: int, row: int) -> Image.Image:
    return crop(pack, rel, col * cell_w, row * cell_h, cell_w, cell_h)


def recolor_tile(tile: Image.Image, mapping: dict[tuple[int, int, int], tuple[int, int, int]]) -> Image.Image:
    """Recolor exact opaque RGB values while keeping alpha and pixel layout untouched."""
    out = Image.new("RGBA", tile.size, (0, 0, 0, 0))
    src = tile.load()
    dst = out.load()
    for y in range(tile.height):
        for x in range(tile.width):
            r, g, b, a = src[x, y]
            if a == 0:
                dst[x, y] = (0, 0, 0, 0)
            else:
                nr, ng, nb = mapping.get((r, g, b), (r, g, b))
                dst[x, y] = (nr, ng, nb, a)
    return out


def build_tiles(pack: Path) -> tuple[Image.Image, Image.Image, dict[str, int], dict[str, int]]:
    floor = src_img(pack, "Backgrounds/Tilesets/TilesetFloor.png")
    nature = src_img(pack, "Backgrounds/Tilesets/TilesetNature.png")
    water = src_img(pack, "Backgrounds/Tilesets/TilesetWater.png")
    temple = src_img(pack, "Backgrounds/Tilesets/TilesetTemple.png")
    detail = src_img(pack, "Backgrounds/Tilesets/TilesetFloorDetail.png")
    house = src_img(pack, "Backgrounds/Tilesets/TilesetHouse.png")

    def t(sheet: Image.Image, col: int, row: int) -> Image.Image:
        return sheet.crop((col * TILE, row * TILE, (col + 1) * TILE, (row + 1) * TILE))

    # ---------------- village / overworld atlas ----------------
    v = TileAtlas()
    # Ground tiles use truly seamless base tiles; variation comes from the sparse Detail
    # overlay layer (flowers/tufts/pebbles) rather than mixing prefab edge fragments.
    grass_tile = t(floor, 0, 12)
    dark_grass_tile = t(floor, 11, 12)
    dirt_tile = t(floor, 1, 8)
    dark_dirt_tile = t(floor, 12, 8)
    stone_tile = t(temple, 0, 9)
    v.put("grass", grass_tile)
    v.put("grass_a", grass_tile)
    v.put("grass_b", grass_tile)
    v.put("grass_c", grass_tile)
    v.put("grass_d", grass_tile)
    v.put("grass_dark", dark_grass_tile)
    v.put("grass_dark_a", dark_grass_tile)
    v.put("grass_dark_b", dark_grass_tile)
    v.put("dirt", dirt_tile)
    v.put("dirt_a", dirt_tile)
    v.put("dirt_b", dirt_tile)
    v.put("dirt_c", dirt_tile)
    v.put("dirt_dark", dark_dirt_tile)
    v.put("dirt_dark_a", dark_dirt_tile)
    v.put("plaza", stone_tile)
    v.put("plaza_a", stone_tile)
    v.put("plaza_b", stone_tile)
    v.put("sand", t(floor, 1, 6))
    v.put("sand_a", t(floor, 2, 6))
    v.put("wood", t(house, 7, 16))

    # water pool stamps (3x3 and 4x4) copied from TilesetWater
    for dy in range(3):
        for dx in range(3):
            v.put(f"pond3_{dx}_{dy}", t(water, dx, dy))
    for dy in range(4):
        for dx in range(4):
            v.put(f"pond4_{dx}_{dy}", t(water, 4 + dx, dy))
    v.put("water", t(water, 1, 1))
    for name, (wc, wr) in {
        "w_tl": (0, 0), "w_t": (1, 0), "w_tr": (2, 0),
        "w_l": (0, 1), "w_r": (2, 1), "w_fill": (1, 1), "w_fill_b": (1, 1),
        "w_bl": (0, 2), "w_b": (1, 2), "w_br": (2, 2),
    }.items():
        v.put(name, t(water, wc, wr))

    # ground details from TilesetFloorDetail (transparent overlays for the Detail layer)
    detail_names = [
        "dirt_twig", "dirt_leaves", "dirt_flower", "dirt_pebbles", "dirt_pebble_a", "dirt_twig_a", "dirt_twig_b", "dirt_twig_c",
        "green_tuft", "green_sprout", "green_fern", "green_grass", "green_leaf", "green_flower_red", "green_sprout_b", "green_bush",
        "snow_tuft", "snow_sprout", "snow_fern", "snow_grass", "snow_leaf", "snow_flower_red", "snow_sprout_b", "snow_bush",
    ]
    for i, name in enumerate(detail_names[:8]):
        v.put(name, t(detail, i, 0))
    for i, name in enumerate(detail_names[8:16]):
        v.put(name, t(detail, i, 2))
    for i, name in enumerate(detail_names[16:24]):
        v.put(name, t(detail, i, 3))

    # foreground bush canopy 2x2 stamp from Nature (transparent corners kept as-is)
    for dy in range(2):
        for dx in range(2):
            v.put(f"canopy_{dx}_{dy}", t(nature, 0 + dx, 10 + dy))

    # ---------------- dungeon atlas ----------------
    d = TileAtlas()
    # The temple sheet's floor pieces are prefab panels (centres and border fragments), so
    # random use of those cells creates disjoint seams. Recolor the seamless swirl stone into
    # a cool slate Sunken Lantern floor and keep the warm original for paths/plazas.
    slate_floor = recolor_tile(
        t(temple, 0, 9),
        {
            (231, 220, 203): (86, 100, 116),
            (224, 196, 161): (72, 86, 102),
            (241, 236, 226): (110, 126, 140),
            (166, 133, 124): (52, 64, 78),
        },
    )
    warm_floor = t(temple, 0, 9)
    wall_brick = t(temple, 5, 7)
    d.put("floor", slate_floor)
    d.put("floor_a", slate_floor)
    d.put("floor_b", slate_floor)
    d.put("floor_c", slate_floor)
    d.put("floor_d", slate_floor)
    d.put("floor_dark", slate_floor)
    d.put("floor_moss", slate_floor)
    d.put("floor_light", warm_floor)
    d.put("brick", wall_brick)
    d.put("brick_a", wall_brick)
    d.put("brick_top", t(temple, 5, 6))
    d.put("brick_dark", wall_brick)
    d.put("brick_wall", wall_brick)
    d.put("pillar", t(temple, 11, 7))
    d.put("pillar_top", t(temple, 11, 6))
    d.put("pillar_base", t(temple, 11, 8))
    d.put("arch_dark", t(temple, 9, 7))
    d.put("arch_step", t(temple, 9, 8))
    d.put("vent", t(temple, 5, 13))
    d.put("pipes", t(temple, 6, 13))
    d.put("water", t(water, 1, 1))
    d.put("water_deep", t(water, 5, 2))
    for name, (wc, wr) in {
        "w_tl": (0, 0), "w_t": (1, 0), "w_tr": (2, 0),
        "w_l": (0, 1), "w_r": (2, 1), "w_fill": (1, 1), "w_fill_b": (1, 1),
        "w_bl": (0, 2), "w_b": (1, 2), "w_br": (2, 2),
    }.items():
        d.put(name, t(water, wc, wr))
    d.put("dark", Image.new("RGBA", (TILE, TILE), (17, 22, 26, 255)))
    d.put("sand", t(floor, 9, 12))
    for dy in range(3):
        for dx in range(3):
            d.put(f"pond3_{dx}_{dy}", t(water, dx, dy))
    for dy in range(4):
        for dx in range(4):
            d.put(f"pond4_{dx}_{dy}", t(water, 4 + dx, dy))
    # reuse ground details in dungeon for moss, pebbles and rubble
    d.put("dirt_twig", t(detail, 0, 0))
    d.put("dirt_leaves", t(detail, 1, 0))
    d.put("dirt_flower", t(detail, 2, 0))
    d.put("dirt_pebbles", t(detail, 3, 0))
    d.put("green_tuft", t(detail, 0, 2))
    d.put("green_sprout", t(detail, 1, 2))
    d.put("green_fern", t(detail, 2, 2))
    d.put("green_grass", t(detail, 3, 2))
    d.put("green_leaf", t(detail, 4, 2))
    d.put("green_flower_red", t(detail, 5, 2))
    d.put("green_sprout_b", t(detail, 6, 2))
    d.put("green_bush", t(detail, 7, 2))
    return v.image, d.image, v.ids, d.ids


def build_hero(pack: Path) -> tuple[Image.Image, Image.Image, Image.Image]:
    walk = src_img(pack, "Actor/CharacterAnimated/NinjaBlue/Separate/Walk.png")
    attack = src_img(pack, "Actor/CharacterAnimated/NinjaBlue/Separate/Attack.png")
    # Base sheet: 8 columns x 4 rows of 32x32. Rows = down, up, left, right.
    # Columns 0-3 = Walk frames, columns 4-7 = Attack frames. Source sheets are laid out
    # direction-major in columns and animation-frame-major in rows.
    base = Image.new("RGBA", (8 * 32, 4 * 32), (0, 0, 0, 0))
    for direction in range(4):
        for f in range(4):
            base.alpha_composite(frame(pack, "Actor/CharacterAnimated/NinjaBlue/Separate/Walk.png", 32, 32, direction, f), (f * 32, direction * 32))
            base.alpha_composite(frame(pack, "Actor/CharacterAnimated/NinjaBlue/Separate/Attack.png", 32, 32, direction, f), ((4 + f) * 32, direction * 32))
    _ = walk, attack

    # Sword overlay: 4 columns x 4 rows of 32x32 (frames 0-3 for rows down/up/left/right).
    # Build held-sword poses from the pack's Sword Sprite.png blade, rotated around the hero
    # cell and placed toward the facing swing arc.
    blade = src_img(pack, "Items/WeaponCharacter/Sword/Sprite.png")
    sword = Image.new("RGBA", (4 * 32, 4 * 32), (0, 0, 0, 0))
    swing_angles = {
        0: [30, 70, 110, 150],      # down: right -> left across the front
        1: [210, 250, 290, 330],    # up: right -> left across the top (screen angles)
        2: [120, 160, 200, 240],    # left: down -> up
        3: [-60, -20, 20, 60],      # right: up -> down
    }
    # Blade sprite points up (tip at top). PIL rotate is counter-clockwise for positive values.
    for row, angles in swing_angles.items():
        for col, angle in enumerate(angles):
            # rotate blade clockwise by (angle + 90) from "up" so its tip points at `angle`
            # (screen coordinates: 0=right, 90=down).
            rot = blade.rotate(-(angle + 90), resample=Image.NEAREST, expand=True)
            import math
            rad = math.radians(angle)
            cx = 16 + math.cos(rad) * 6.0
            cy = 16 + math.sin(rad) * 6.0
            px = int(round(cx - rot.width / 2))
            py = int(round(cy - rot.height / 2))
            cell_x = col * 32
            cell_y = row * 32
            # Clip into the 32x32 cell so neighbouring frames never bleed.
            sx0 = max(0, -px)
            sy0 = max(0, -py)
            sx1 = min(rot.width, 32 - px)
            sy1 = min(rot.height, 32 - py)
            if sx1 > sx0 and sy1 > sy0:
                sword.alpha_composite(rot.crop((sx0, sy0, sx1, sy1)), (cell_x + max(0, px), cell_y + max(0, py)))

    # Shield overlay: 64x32 (rest, block) using the pack's Shield icon, content centred.
    shield_icon = src_img(pack, "Items/Equipment/Weapon/Shield.png")
    bbox = shield_icon.getbbox() or (0, 0, shield_icon.width, shield_icon.height)
    content = shield_icon.crop(bbox)
    shield = Image.new("RGBA", (2 * 32, 32), (0, 0, 0, 0))
    # rest pose: slightly smaller/offset; block pose: raised and centred
    shield.alpha_composite(content, ((32 - content.width) // 2, (32 - content.height) // 2))
    raised = content.resize((content.width + 2, content.height + 2), Image.NEAREST)
    shield.alpha_composite(raised, ((64 - raised.width) // 2, (32 - raised.height) // 2))
    return base, sword, shield


def build_boss(pack: Path) -> Image.Image:
    sheet = Image.new("RGBA", (4 * 82, 2 * 82), (0, 0, 0, 0))
    for i in range(4):
        sheet.alpha_composite(frame(pack, "Actor/Boss/TenguRed/Idle.png", 82, 82, i, 0), (i * 82, 0))
    for i, src_frame in enumerate([1, 4, 6, 8]):
        sheet.alpha_composite(frame(pack, "Actor/Boss/TenguRed/Attack.png", 82, 82, src_frame, 0), (i * 82, 82))
    return sheet


def make_original_sign() -> Image.Image:
    # Small original signpost painted with the pack's wood palette (curated edit/derived prop).
    im = Image.new("RGBA", (16, 20), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rectangle((7, 10, 8, 19), fill=(92, 58, 40, 255))
    d.rectangle((1, 2, 14, 11), fill=(157, 104, 62, 255), outline=(74, 44, 34, 255))
    d.rectangle((2, 3, 13, 4), fill=(196, 140, 86, 255))
    d.line((4, 6, 11, 6), fill=(84, 52, 38, 255))
    d.line((4, 8, 9, 8), fill=(84, 52, 38, 255))
    return im


def make_original_lamp() -> Image.Image:
    im = Image.new("RGBA", (16, 30), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rectangle((7, 14, 8, 29), fill=(58, 58, 70, 255))
    d.rectangle((5, 27, 10, 29), fill=(42, 42, 52, 255))
    d.rectangle((4, 2, 11, 13), fill=(44, 46, 58, 255), outline=(24, 26, 34, 255))
    d.rectangle((5, 5, 10, 11), fill=(255, 205, 96, 255))
    d.rectangle((6, 6, 9, 9), fill=(255, 246, 190, 255))
    d.polygon([(3, 2), (8, 0), (13, 2)], fill=(36, 38, 48, 255))
    return im


def make_cracked_wall(pack: Path) -> Image.Image:
    # Temple brick tile with dark fracture lines so cracked walls read at a glance.
    base = src_img(pack, "Backgrounds/Tilesets/TilesetTemple.png").crop((5 * 16, 7 * 16, 6 * 16, 8 * 16)).copy()
    d = ImageDraw.Draw(base)
    crack = (42, 28, 28, 255)
    for pts in [((3, 0), (6, 5), (4, 9), (8, 13), (7, 16)), ((6, 5), (11, 4), (14, 7)), ((4, 9), (1, 12)), ((8, 13), (13, 12)), ((11, 4), (12, 1))]:
        d.line(pts, fill=crack)
    return base


def make_original_brazier() -> Image.Image:
    im = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    d.rectangle((4, 11, 11, 13), fill=(74, 74, 88, 255))
    d.rectangle((6, 13, 9, 15), fill=(52, 52, 64, 255))
    d.rectangle((2, 6, 13, 11), fill=(96, 98, 116, 255), outline=(42, 44, 56, 255))
    d.rectangle((3, 5, 12, 6), fill=(140, 142, 160, 255))
    return im


def build_objects(pack: Path) -> tuple[Image.Image, dict[str, tuple[int, int, int, int]]]:
    atlas = Atlas(448)
    # --- characters (standing/front frames) ---
    for name, folder in [("npc_maren", "Villager"), ("npc_pell", "OldMan"), ("npc_june", "Woman"), ("npc_tobin", "Village6")]:
        atlas.add(name, frame(pack, f"Actor/Character/{folder}/SpriteSheet.png", 16, 28, 0, 0))
    # --- regular enemies: Brine Crawler (lizard) and Cinder Wisp (bat) ---
    for i in range(2):
        atlas.add(f"crawler_{i}", frame(pack, "Actor/Monster/Lizard/Lizard.png", 16, 16, i, 0))
        atlas.add(f"wisp_{i}", frame(pack, "Actor/Monster/BlueBat/SpriteSheet.png", 16, 16, i, 0))
    # --- items ---
    chest = src_img(pack, "Items/Treasure/LittleTreasureChest.png")
    atlas.add("chest_closed", chest.crop((0, 0, 16, 16)))
    atlas.add("chest_open", chest.crop((16, 0, 32, 16)))
    atlas.add("key", src_img(pack, "Items/Treasure/GoldKey.png"))
    atlas.add("heart", src_img(pack, "Items/Potion/Heart.png"))
    atlas.add("tideheart", src_img(pack, "Items/Potion/LifePot.png"))
    atlas.add("flare", src_img(pack, "Items/Projectile/Bomb.png"))
    atlas.add("crate", src_img(pack, "Items/Object/CrateEmpty.png"))
    atlas.add("pot", src_img(pack, "Items/Object/Pot.png"))
    atlas.add("bush", src_img(pack, "Items/Resource/Bush.png"))
    atlas.add("rock_item", src_img(pack, "Items/Resource/Rock.png"))
    # --- props: trees from Nature 2x3 blocks ---
    atlas.add("tree_green", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 0, 0, 32, 32))
    atlas.add("tree_green2", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 32, 0, 32, 32))
    atlas.add("tree_dead", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 64, 0, 32, 32))
    atlas.add("tree_leafy", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 96, 0, 32, 32))
    atlas.add("tree_dark", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 0, 48, 32, 32))
    atlas.add("tree_dark2", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 32, 48, 32, 32))
    atlas.add("tree_big", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 64, 48, 32, 32))
    atlas.add("tree_sakura", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 224, 0, 32, 32))
    atlas.add("stump", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 192, 96, 32, 32))
    atlas.add("rock_brown", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 208, 128, 32, 32))
    atlas.add("rock_grey", crop(pack, "Backgrounds/Tilesets/TilesetNature.png", 256, 208, 48, 48))
    # --- houses from House sheet (4x3 tiles each = 64x48) ---
    house = "Backgrounds/Tilesets/TilesetHouse.png"
    atlas.add("house_orange", crop(pack, house, 0, 0, 64, 48))
    atlas.add("house_beige", crop(pack, house, 64, 0, 64, 48))
    atlas.add("house_red", crop(pack, house, 192, 0, 64, 48))
    atlas.add("house_shop", crop(pack, house, 256, 0, 64, 48))
    atlas.add("house_green", crop(pack, house, 320, 0, 64, 48))
    # --- dungeon gate arch (Temple 3x3 tiles) ---
    atlas.add("lantern_gate", crop(pack, "Backgrounds/Tilesets/TilesetTemple.png", 8 * 16, 6 * 16, 48, 48))
    atlas.add("pillar", crop(pack, "Backgrounds/Tilesets/TilesetTemple.png", 11 * 16, 6 * 16, 16, 48))
    atlas.add("open_floor", crop(pack, "Backgrounds/Tilesets/TilesetTemple.png", 3 * 16, 10 * 16, 16, 16))
    # --- dungeon props ---
    dungeon = "Backgrounds/Tilesets/TilesetDungeon.png"
    atlas.add("pot_blue", crop(pack, dungeon, 0, 16, 16, 16))
    atlas.add("pot_red", crop(pack, dungeon, 16, 16, 16, 16))
    atlas.add("box", crop(pack, dungeon, 32, 16, 16, 16))
    atlas.add("box_red", crop(pack, dungeon, 48, 16, 16, 16))
    atlas.add("cage", crop(pack, dungeon, 64, 16, 16, 16))
    atlas.add("grate_box", crop(pack, dungeon, 80, 16, 16, 16))
    atlas.add("crystal", crop(pack, dungeon, 0, 32, 16, 16))
    atlas.add("crystal_white", crop(pack, dungeon, 16, 32, 16, 16))
    atlas.add("brazier", crop(pack, dungeon, 48, 32, 16, 16))
    atlas.add("urn_blue", crop(pack, dungeon, 80, 32, 16, 16))
    atlas.add("urn_gold", crop(pack, dungeon, 96, 32, 16, 16))
    atlas.add("urn_red", crop(pack, dungeon, 112, 32, 16, 16))
    atlas.add("urn_orange", crop(pack, dungeon, 128, 32, 16, 16))
    atlas.add("vent", crop(pack, "Backgrounds/Tilesets/TilesetTemple.png", 5 * 16, 13 * 16, 16, 16))
    atlas.add("crack_wall", make_cracked_wall(pack))
    # --- original/derived utility props built with the pack palette ---
    sign = make_original_sign()
    atlas.add("sign", sign)
    atlas.add("save_lamp", make_original_lamp())
    brazier = make_original_brazier()
    atlas.add("brazier_lit", brazier)
    # --- FX frames ---
    slash = src_img(pack, "FX/Attack/SlashCurved/SpriteSheet.png")
    for i in range(4):
        atlas.add(f"slash_{i}", slash.crop((i * 32, 0, (i + 1) * 32, 32)))
    spin = src_img(pack, "FX/Attack/CircularSlash/SpriteSheet.png")
    for i in range(4):
        atlas.add(f"spin_{i}", spin.crop((i * 32, 0, (i + 1) * 32, 32)))
    blast = src_img(pack, "FX/Elemental/Explosion/SpriteSheet.png")
    for i in range(4):
        atlas.add(f"blast_{i}", blast.crop((i * 40, 0, (i + 1) * 40, 40)))
    flame = src_img(pack, "FX/Elemental/Flam/SpriteSheet.png")
    for i in range(4):
        atlas.add(f"flame_{i}", flame.crop((i * 20, 0, (i + 1) * 20, 30)))
    ember = src_img(pack, "FX/Projectile/Fireball.png")
    for i in range(4):
        atlas.add(f"ember_{i}", ember.crop((i * 16, 0, (i + 1) * 16, 16)))
    spark = src_img(pack, "FX/Particle/Spark.png")
    atlas.add("spark_0", spark.crop((0, 0, 7, 8)))
    atlas.add("spark_1", spark.crop((21, 0, 28, 8)))
    puff = src_img(pack, "FX/Particle/Vase.png")
    for i, f in enumerate([0, 2, 4]):
        atlas.add(f"puff_{i}", puff.crop((f * 14, 0, (f + 1) * 14, 14)))
    # everflame pickup uses a bright flame frame
    atlas.add("everflame", flame.crop((20, 0, 40, 30)))
    return atlas.pack()


def build_audio(pack: Path, audio_out: Path) -> tuple[dict[str, str], dict[str, str]]:
    """Transcode selected music and SFX to compact OGG Vorbis. Returns provenance maps."""
    audio_out.mkdir(parents=True, exist_ok=True)
    music_src = {
        "music_title": "Audio/Musics/26 - Lost Village.ogg",
        "music_village": "Audio/Musics/4 - Village.ogg",
        "music_field": "Audio/Musics/23 - Road.ogg",
        "music_dungeon": "Audio/Musics/21 - Dungeon.ogg",
        "music_boss": "Audio/Musics/17 - Fight.ogg",
        "music_ending": "Audio/Musics/8 - End Theme.ogg",
    }
    sfx_src = {
        "sfx_sword": "Audio/Sounds/Whoosh & Slash/Slash2.wav",
        "sfx_spin": "Audio/Sounds/Whoosh & Slash/Sword2.wav",
        "sfx_hit": "Audio/Sounds/Hit & Impact/Hit1.wav",
        "sfx_hurt": "Audio/Sounds/Hit & Impact/Hit3.wav",
        "sfx_break": "Audio/Sounds/Hit & Impact/Impact.wav",
        "sfx_shield_block": "Audio/Sounds/Hit & Impact/Hit5.wav",
        "sfx_parry": "Audio/Sounds/Hit & Impact/Hit6.wav",
        "sfx_pickup": "Audio/Sounds/Bonus/Coin.wav",
        "sfx_chest": "Audio/Sounds/Bonus/Bonus2.wav",
        "sfx_door": "Audio/Sounds/Menu/Accept3.wav",
        "sfx_locked": "Audio/Sounds/Menu/Cancel.wav",
        "sfx_menu": "Audio/Sounds/Menu/Menu6.wav",
        "sfx_flare_toss": "Audio/Sounds/Jump & Bounce/Bounce.wav",
        "sfx_flare_bounce": "Audio/Sounds/Jump & Bounce/Bounce2.wav",
        "sfx_flare_explode": "Audio/Sounds/Elemental/Explosion.wav",
        "sfx_brazier": "Audio/Sounds/Elemental/Fire2.wav",
        "sfx_heal": "Audio/Sounds/Magic & Skill/Heal.wav",
        "sfx_secret": "Audio/Jingles/Secret1.wav",
        "sfx_boss_defeat": "Audio/Sounds/Elemental/Explosion2.wav",
        "sfx_victory": "Audio/Jingles/Success1.wav",
        "sfx_alert": "Audio/Sounds/Alert/Alert.wav",
        "sfx_splash": "Audio/Sounds/Elemental/WaterDrop.wav",
        "sfx_gameover": "Audio/Jingles/GameOver.wav",
    }
    provenance: dict[str, str] = {}
    out_sizes: dict[str, str] = {}
    for name, rel in music_src.items():
        src = pack / rel
        if not src.exists():
            raise FileNotFoundError(rel)
        PACK_SHA_SOURCES[rel] = sha256(src)
        dst = audio_out / f"{name}.ogg"
        # Loop-friendly compact mono OGG: 32 kHz, Vorbis q1. Mono keeps six loops ~1.4 MB.
        subprocess.run([
            "ffmpeg", "-y", "-loglevel", "error", "-i", str(src),
            "-map_metadata", "-1", "-fflags", "+bitexact", "-flags:a", "+bitexact",
            "-ac", "1", "-ar", "32000", "-c:a", "libvorbis", "-q:a", "1",
            "-serial_offset", "1", str(dst),
        ], check=True)
        provenance[name] = rel
        out_sizes[name] = dst.stat().st_size
    for name, rel in sfx_src.items():
        src = pack / rel
        if not src.exists():
            raise FileNotFoundError(rel)
        PACK_SHA_SOURCES[rel] = sha256(src)
        dst = audio_out / f"{name}.ogg"
        args = ["ffmpeg", "-y", "-loglevel", "error", "-i", str(src), "-map_metadata", "-1", "-fflags", "+bitexact", "-flags:a", "+bitexact"]
        # Trim over-long brazier/secret/game-over stings to keep loops short and tiny.
        if name == "sfx_brazier":
            args += ["-t", "0.75"]
        elif name in ("sfx_secret", "sfx_gameover"):
            args += ["-t", "1.4"]
        args += ["-ac", "1", "-ar", "32000", "-c:a", "libvorbis", "-q:a", "1", "-serial_offset", "1", str(dst)]
        subprocess.run(args, check=True)
        provenance[name] = rel
        out_sizes[name] = dst.stat().st_size
    return provenance, out_sizes


def luau_table(rects: dict[str, tuple[int, int, int, int]], atlas_w: int, atlas_h: int) -> str:
    lines = ["-- Generated by tools/curate_ninja_assets.py. Do not edit by hand.", "return {", f"  width = {atlas_w},", f"  height = {atlas_h},", "  objects = {"]
    for name in sorted(rects):
        x, y, w, h = rects[name]
        lines.append(
            f'    ["{name}"] = {{ x = {x}, y = {y}, w = {w}, h = {h}, u0 = {x/atlas_w:.6f}, v0 = {y/atlas_h:.6f}, u1 = {(x+w)/atlas_w:.6f}, v1 = {(y+h)/atlas_h:.6f} }},'
        )
    lines += ["  },", "}"]
    return "\n".join(lines) + "\n"


def main() -> None:
    if len(sys.argv) < 2:
        print(__doc__)
        raise SystemExit(2)
    pack = Path(sys.argv[1]).resolve()
    out_root = ROOT / "project" / "assets"
    if "--out" in sys.argv:
        out_root = Path(sys.argv[sys.argv.index("--out") + 1]).resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    tiles_v, tiles_d, v_ids, d_ids = build_tiles(pack)
    base, sword, shield = build_hero(pack)
    boss = build_boss(pack)
    objects, rects = build_objects(pack)

    tiles_v.save(out_root / "tiles_village.png", optimize=True)
    tiles_d.save(out_root / "tiles_dungeon.png", optimize=True)
    base.save(out_root / "hero_base.png", optimize=True)
    sword.save(out_root / "hero_sword.png", optimize=True)
    shield.save(out_root / "hero_shield.png", optimize=True)
    boss.save(out_root / "boss.png", optimize=True)
    objects.save(out_root / "objects.png", optimize=True)

    audio_prov, audio_sizes = build_audio(pack, out_root / "audio")

    atlas_path = (out_root / "atlas.luau") if "--out" in sys.argv else (ROOT / "project" / "scripts" / "content" / "atlas.luau")
    atlas_path.parent.mkdir(parents=True, exist_ok=True)
    atlas_path.write_text(luau_table(rects, objects.width, objects.height))
    zig_lines = ["// Generated by tools/curate_ninja_assets.py. Do not edit by hand.", "pub const village = struct {"]
    for name, tid in v_ids.items():
        zig_lines.append(f"    pub const {name}: u32 = {tid};")
    zig_lines += ["};", "pub const dungeon = struct {"]
    for name, tid in d_ids.items():
        zig_lines.append(f"    pub const {name}: u32 = {tid};")
    zig_lines += ["};", ""]
    (ROOT / "tools" / "generated_tiles.zig").write_text("\n".join(zig_lines))
    manifest = {
        "pack": "Ninja Adventure - Asset Pack",
        "authors": "Pixel-Boy + AAA",
        "license": "CC0 1.0 Universal",
        "source_url": "https://pixel-boy.itch.io/ninja-adventure-asset-pack",
        "source_files_sha256": PACK_SHA_SOURCES,
        "outputs": {
            "tiles_village.png": {"size": list(tiles_v.size), "sha256": sha256(out_root / "tiles_village.png"), "tiles": v_ids},
            "tiles_dungeon.png": {"size": list(tiles_d.size), "sha256": sha256(out_root / "tiles_dungeon.png"), "tiles": d_ids},
            "hero_base.png": {"size": list(base.size), "sha256": sha256(out_root / "hero_base.png")},
            "hero_sword.png": {"size": list(sword.size), "sha256": sha256(out_root / "hero_sword.png")},
            "hero_shield.png": {"size": list(shield.size), "sha256": sha256(out_root / "hero_shield.png")},
            "boss.png": {"size": list(boss.size), "sha256": sha256(out_root / "boss.png")},
            "objects.png": {"size": list(objects.size), "sha256": sha256(out_root / "objects.png"), "entries": {k: list(v) for k, v in rects.items()}},
        },
        "audio": {name: {"source": rel, "bytes": audio_sizes[name], "sha256": sha256(out_root / "audio" / f"{name}.ogg")} for name, rel in audio_prov.items()},
    }
    (out_root / "curation_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    total = sum(p.stat().st_size for p in out_root.rglob("*") if p.is_file())
    print(f"curated assets written to {out_root} ({total/1024:.0f} KiB total including manifest)")


if __name__ == "__main__":
    main()
