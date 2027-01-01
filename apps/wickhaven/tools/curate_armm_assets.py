#!/usr/bin/env python3
"""Curate the CC0 ArMM1998 16x16 adventure kit for Wickhaven (Living Slice art replacement).

Usage:
    python3 apps/wickhaven/tools/curate_armm_assets.py <path-to-gfx-folder> [--out DIR]

`<path-to-gfx-folder>` is the unpacked `gfx/` directory from ArMM1998's CC0 pack
(OpenGameArt: https://opengameart.org/content/zelda-like-tilesets-and-sprites, gfx_3.zip)
containing Overworld.png, cave.png, Inner.png, character.png, objects.png, NPC_test.png.

Writes the project's curated art interfaces:
  project/assets/{tiles_village,tiles_dungeon,hero_base,hero_sword,hero_shield,boss,objects}.png
  project/scripts/content/atlas.luau
  tools/generated_tiles.zig
  project/assets/curation_manifest.json (ArMM art + preserved OGG audio metadata)

The unpacked source pack is tiny and not committed; only curated outputs are shipped. Active
OGG audio is curated separately by `tools/curate_audio.py` (CC0 Ninja Adventure pack).
"""
from __future__ import annotations

import hashlib
import json
import math
import sys
from collections import deque
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]
PACK_SHA_SOURCES: dict[str, str] = {}

# ArMM palette colors sampled from the pack.
OUTLINE = (23, 23, 23, 255)
SKIN = (232, 212, 178, 255)
WHITE = (248, 248, 248, 255)
STEEL = (172, 193, 198, 255)
STEEL_DARK = (104, 132, 136, 255)
GOLD = (232, 180, 72, 255)
GOLD_LIGHT = (248, 220, 120, 255)
GOLD_DARK = (172, 116, 64, 255)
EMBER = (240, 150, 58, 255)
EMBER_DEEP = (190, 78, 44, 255)
WOOD = (106, 72, 52, 255)
WOOD_LIGHT = (149, 120, 93, 255)
WOOD_DARK = (67, 46, 39, 255)
STONE = (150, 159, 169, 255)
STONE_LIGHT = (198, 204, 211, 255)
STONE_DARK = (86, 94, 108, 255)
SLATE = (113, 125, 137, 255)
SLATE_DARK = (62, 72, 86, 255)
LEAF = (53, 165, 65, 255)
LEAF_LIGHT = (86, 205, 92, 255)
LEAF_DARK = (32, 112, 50, 255)
WATER = (32, 127, 188, 255)
WATER_DEEP = (22, 92, 136, 255)
WATER_LIGHT = (121, 184, 206, 255)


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

    def add(self, name: str, image: Image.Image) -> None:
        self.placements.append((name, image.convert("RGBA")))

    def pack(self, pad: int = 1):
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
        height += height % 2
        atlas = Image.new("RGBA", (self.width, height), (0, 0, 0, 0))
        for name, im in items:
            px, py, _, _ = rects[name]
            atlas.alpha_composite(im, (px, py))
        return atlas, rects


class TileAtlas:
    def __init__(self, cols: int = 16, rows: int = 8) -> None:
        self.cols = cols
        self.rows = rows
        self.image = Image.new("RGBA", (cols * 16, rows * 16), (0, 0, 0, 0))
        self.ids: dict[str, int] = {}

    def put(self, name: str, tile: Image.Image) -> int:
        if name in self.ids:
            return self.ids[name]
        index = len(self.ids)
        if index >= self.cols * self.rows:
            raise ValueError("tile atlas full")
        col, row = index % self.cols, index // self.cols
        self.image.alpha_composite(tile.convert("RGBA"), (col * 16, row * 16))
        tile_id = index + 1
        self.ids[name] = tile_id
        return tile_id


def load_pack(base: Path, name: str) -> Image.Image:
    path = base / name
    if not path.exists():
        raise FileNotFoundError(path)
    PACK_SHA_SOURCES[f"gfx/{name}"] = sha256(path)
    return Image.open(path).convert("RGBA")


def tile(sheet: Image.Image, c: int, r: int) -> Image.Image:
    return sheet.crop((c * 16, r * 16, c * 16 + 16, r * 16 + 16))


def recolor(tile_img: Image.Image, mapping: dict[tuple[int, int, int], tuple[int, int, int]]) -> Image.Image:
    arr = np.array(tile_img.convert("RGBA"))
    out = arr.copy()
    for old, new in mapping.items():
        m = (arr[:, :, 0] == old[0]) & (arr[:, :, 1] == old[1]) & (arr[:, :, 2] == old[2]) & (arr[:, :, 3] > 0)
        out[m, 0], out[m, 1], out[m, 2] = new
    return Image.fromarray(out, "RGBA")


def recolor_region(image: Image.Image, y0: int, y1: int, mapping: dict[tuple[int, int, int], tuple[int, int, int]]) -> Image.Image:
    arr = np.array(image.convert("RGBA"))
    out = arr.copy()
    region = arr[y0:y1]
    for old, new in mapping.items():
        m = (region[:, :, 0] == old[0]) & (region[:, :, 1] == old[1]) & (region[:, :, 2] == old[2]) & (region[:, :, 3] > 0)
        out[y0:y1][m, 0], out[y0:y1][m, 1], out[y0:y1][m, 2] = new
    return Image.fromarray(out, "RGBA")


def recolor_colors(image: Image.Image, mapping: dict[tuple[int, int, int], tuple[int, int, int]], y0: int | None = None, y1: int | None = None) -> Image.Image:
    arr = np.array(image.convert("RGBA"))
    out = arr.copy()
    region = arr if y0 is None else arr[y0:y1]
    target = out if y0 is None else out[y0:y1]
    for old, new in mapping.items():
        m = (region[:, :, 0] == old[0]) & (region[:, :, 1] == old[1]) & (region[:, :, 2] == old[2]) & (region[:, :, 3] > 0)
        target[m, 0], target[m, 1], target[m, 2] = new
    return Image.fromarray(out, "RGBA")


def shade_scale(image: Image.Image, factor: float) -> Image.Image:
    arr = np.array(image.convert("RGBA")).astype(np.float32)
    arr[:, :, :3] = np.clip(arr[:, :, :3] * factor, 0, 255)
    return Image.fromarray(arr.astype(np.uint8), "RGBA")


def make_water_9slice(fill: Image.Image, deep, mid, light, foam) -> dict[str, Image.Image]:
    fill_arr = np.array(fill.convert("RGBA"))
    out: dict[str, Image.Image] = {}
    # Use a clean copy of the fill for interior and build 3px rim bands (dark outline, foam, highlight).
    def rim(side: str) -> Image.Image:
        arr = fill_arr.copy()
        for i in range(16):
            if side in ("t", "b"):
                y = i if side == "t" else 15 - i
                edge = 0 if side == "t" else 15
                if abs(y - edge) == 0:
                    arr[y, :, :] = deep
                elif abs(y - edge) == 1:
                    arr[y, :, :] = foam
                elif abs(y - edge) == 2:
                    arr[y, :, :] = light
            else:
                x = i if side == "l" else 15 - i
                edge = 0 if side == "l" else 15
                if abs(x - edge) == 0:
                    arr[:, x, :] = deep
                elif abs(x - edge) == 1:
                    arr[:, x, :] = foam
                elif abs(x - edge) == 2:
                    arr[:, x, :] = light
        return Image.fromarray(arr, "RGBA")
    def corner(h: str, v: str) -> Image.Image:
        arr = fill_arr.copy()
        for i in range(16):
            y = i if h == "t" else 15 - i
            edge_y = 0 if h == "t" else 15
            x = i if v == "l" else 15 - i
            edge_x = 0 if v == "l" else 15
            for yy in range(16):
                dy = abs(yy - edge_y)
                if dy == 0: arr[yy, x, :] = deep
                elif dy == 1: arr[yy, x, :] = foam
                elif dy == 2: arr[yy, x, :] = light
            for xx in range(16):
                dx = abs(xx - edge_x)
                if dx == 0: arr[y, xx, :] = deep
                elif dx == 1: arr[y, xx, :] = foam
                elif dx == 2: arr[y, xx, :] = light
        # corner intersection pixel
        arr[edge_y, edge_x, :] = deep
        return Image.fromarray(arr, "RGBA")
    out["w_tl"] = corner("t", "l")
    out["w_t"] = rim("t")
    out["w_tr"] = corner("t", "r")
    out["w_l"] = rim("l")
    out["w_r"] = rim("r")
    out["w_fill"] = fill.copy()
    out["w_fill_b"] = fill.copy()
    out["w_bl"] = corner("b", "l")
    out["w_b"] = rim("b")
    out["w_br"] = corner("b", "r")
    return out


def make_details() -> dict[str, Image.Image]:
    """Small transparent detail overlays in the ArMM palette (project-original derived pixels)."""
    items: dict[str, Image.Image] = {}

    def canvas():
        im = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
        return im, ImageDraw.Draw(im)

    def tuft(kind: str) -> Image.Image:
        im, d = canvas()
        if kind == "tuft":
            d.line((5, 13, 4, 8), fill=LEAF_LIGHT); d.line((8, 13, 8, 7), fill=LEAF); d.line((11, 13, 12, 9), fill=LEAF_LIGHT)
            d.point((4, 11), fill=LEAF); d.point((12, 11), fill=LEAF)
        elif kind == "sprout":
            d.line((8, 13, 8, 9), fill=LEAF_DARK); d.ellipse((5, 6, 8, 10), fill=LEAF); d.ellipse((8, 5, 11, 9), fill=LEAF_LIGHT)
        elif kind == "fern":
            d.line((8, 13, 8, 5), fill=LEAF_DARK)
            for yy in (6, 8, 10):
                d.line((8, yy, 4, yy - 2), fill=LEAF); d.line((8, yy, 12, yy - 2), fill=LEAF_LIGHT)
        elif kind == "grass":
            for x0, x1, top in ((4, 3, 9), (6, 6, 7), (9, 9, 8), (11, 12, 10)):
                d.line((x0, 14, x1, top), fill=LEAF_LIGHT if x0 % 2 else LEAF)
        elif kind == "leaf":
            d.polygon([(5, 10), (7, 7), (11, 8), (8, 11)], fill=LEAF); d.line((5, 10, 9, 8), fill=LEAF_DARK)
        elif kind == "flower_white":
            d.line((8, 13, 8, 9), fill=LEAF_DARK)
            for dx, dy in ((0, -2), (-2, 0), (2, 0), (0, 2)):
                d.rectangle((8 + dx - 1, 8 + dy - 1, 8 + dx, 8 + dy), fill=WHITE)
            d.point((8, 8), fill=GOLD_LIGHT)
        elif kind == "flower_red":
            d.line((8, 13, 8, 9), fill=LEAF_DARK)
            d.rectangle((6, 6, 9, 9), fill=(196, 60, 60, 255)); d.point((8, 8), fill=GOLD_LIGHT)
        elif kind == "bush":
            d.ellipse((3, 6, 12, 13), fill=LEAF, outline=OUTLINE); d.ellipse((5, 5, 10, 9), fill=LEAF_LIGHT)
        return im

    for name, kind in (("green_tuft", "tuft"), ("green_sprout", "sprout"), ("green_fern", "fern"), ("green_grass", "grass"), ("green_leaf", "leaf"), ("green_sprout_b", "sprout"), ("green_bush", "bush")):
        items[name] = tuft(kind)
    items["green_flower_red"] = tuft("flower_red")
    for name in ("snow_tuft", "snow_sprout", "snow_fern", "snow_grass", "snow_leaf", "snow_sprout_b", "snow_bush"):
        items[name] = items["green_" + name.split("_", 1)[1]]
    items["snow_flower_red"] = tuft("flower_white")

    def dirt_detail(kind: str) -> Image.Image:
        im, d = canvas()
        if kind == "twig":
            d.line((4, 10, 11, 6), fill=WOOD_DARK); d.line((7, 8, 6, 5), fill=WOOD)
        elif kind == "leaves":
            d.polygon([(5, 9), (8, 6), (10, 9), (7, 11)], fill=EMBER_DEEP)
            d.polygon([(9, 11), (12, 9), (11, 12)], fill=LEAF_DARK)
        elif kind == "flower":
            d.line((8, 12, 8, 8), fill=LEAF_DARK); d.rectangle((6, 6, 9, 9), fill=GOLD_LIGHT); d.point((8, 8), fill=EMBER)
        elif kind == "pebbles":
            d.ellipse((4, 9, 7, 12), fill=WOOD_LIGHT, outline=WOOD_DARK); d.ellipse((9, 10, 12, 13), fill=STONE, outline=OUTLINE)
        elif kind == "pebble_a":
            d.rectangle((6, 8, 9, 11), fill=STONE, outline=STONE_DARK)
        return im

    items["dirt_twig"] = dirt_detail("twig")
    items["dirt_twig_a"] = dirt_detail("twig")
    items["dirt_twig_b"] = dirt_detail("twig")
    items["dirt_twig_c"] = dirt_detail("twig")
    items["dirt_leaves"] = dirt_detail("leaves")
    items["dirt_flower"] = dirt_detail("flower")
    items["dirt_pebbles"] = dirt_detail("pebbles")
    items["dirt_pebble_a"] = dirt_detail("pebble_a")
    return items


def build_tiles(base: Path) -> tuple[Image.Image, Image.Image, dict[str, int], dict[str, int]]:
    ov = load_pack(base, "Overworld.png")
    cave = load_pack(base, "cave.png")
    inner = load_pack(base, "Inner.png")

    # ---------------- village / overworld atlas ----------------
    v = TileAtlas()
    grass = tile(ov, 0, 0)
    dark_grass = shade_scale(grass, 0.70)
    dirt = tile(ov, 1, 30)
    dirt_dark = tile(ov, 13, 28)  # dark leafy foliage border / hedge
    border_alt = shade_scale(dirt_dark, 0.90)
    plaza = tile(ov, 23, 1)  # light stone pavers
    sand = tile(ov, 11, 36)
    wood = tile(inner, 13, 6)
    for name, img in (
        ("grass", grass), ("grass_a", grass), ("grass_b", grass), ("grass_c", grass), ("grass_d", grass),
        ("grass_dark", dark_grass), ("grass_dark_a", dark_grass), ("grass_dark_b", dark_grass),
        ("dirt", dirt), ("dirt_a", dirt), ("dirt_b", dirt), ("dirt_c", dirt),
        ("dirt_dark", dirt_dark), ("dirt_dark_a", border_alt),
        ("plaza", plaza), ("plaza_a", plaza), ("plaza_b", plaza),
        ("sand", sand), ("sand_a", sand), ("wood", wood),
    ):
        v.put(name, img)
    water_fill = tile(ov, 4, 4)
    for name, img in make_water_9slice(water_fill, (22, 92, 136, 255), WATER, WATER_LIGHT, (238, 248, 250, 255)).items():
        v.put(name, img)
    for name, img in make_details().items():
        v.put(name, img)
    canopy = ov.crop((80, 256, 112, 288))
    for dy in range(2):
        for dx in range(2):
            v.put(f"canopy_{dx}_{dy}", canopy.crop((dx * 16, dy * 16, dx * 16 + 16, dy * 16 + 16)))

    # ---------------- dungeon atlas ----------------
    d = TileAtlas()
    floor = tile(inner, 6, 7)  # calm blue-grey stone slabs
    floor_light = tile(ov, 23, 1)  # light stone pavers for paths/plazas
    brick = tile(ov, 23, 5)  # dark slate brick wall
    # derived wall top cap: lighten the top three rows of the slate brick tile
    cap_arr = np.array(brick).copy()
    cap_arr[0:3, :, :3] = np.clip(cap_arr[0:3, :, :3].astype(np.int32) + 42, 0, 255)
    cap_arr[3, :, :3] = np.clip(cap_arr[3, :, :3].astype(np.int32) + 18, 0, 255)
    brick_top = Image.fromarray(cap_arr.astype(np.uint8), "RGBA")
    for name, img in (
        ("floor", floor), ("floor_a", floor), ("floor_b", floor), ("floor_c", floor), ("floor_d", floor),
        ("floor_dark", floor), ("floor_moss", floor), ("floor_light", floor_light),
        ("brick", brick), ("brick_a", brick), ("brick_top", brick_top), ("brick_dark", brick), ("brick_wall", brick),
    ):
        d.put(name, img)
    cave_water = tile(cave, 6, 7)
    for name, img in make_water_9slice(cave_water, (16, 58, 92, 255), (26, 100, 146, 255), (92, 160, 196, 255), (224, 244, 248, 255)).items():
        d.put(name, img)
    # vent grate derived on the slate floor tile
    vent = floor.copy()
    vd = ImageDraw.Draw(vent)
    vd.rectangle((3, 3, 12, 12), outline=OUTLINE, fill=(52, 62, 76, 255))
    for x in range(5, 12, 2):
        vd.line((x, 5, x, 10), fill=STONE_DARK)
        vd.point((x, 5), fill=STONE_LIGHT)
    vd.rectangle((6, 6, 9, 9), fill=(190, 78, 44, 255))
    vd.point((7, 7), fill=GOLD_LIGHT)
    d.put("vent", vent)
    # detail overlays for dungeon (green moss/pebbles)
    det = make_details()
    for name in ("dirt_leaves", "dirt_pebbles", "green_fern", "green_sprout", "green_tuft"):
        d.put(name, det[name])
    # extra unused-by-generator but valid names for compatibility with earlier generated_tiles.zig
    for name, img in (
        ("floor_moss", floor), ("pillar", brick), ("pillar_top", brick), ("pillar_base", brick),
        ("arch_dark", brick), ("arch_step", brick), ("pipes", vent), ("water", cave_water),
        ("water_deep", shade_scale(cave_water, 0.82)), ("dark", TileAtlas().image.copy()), ("sand", tile(ov, 11, 36)),
        ("pond3_0_0", cave_water), ("pond3_1_0", cave_water), ("pond3_2_0", cave_water),
        ("pond3_0_1", cave_water), ("pond3_1_1", cave_water), ("pond3_2_1", cave_water),
        ("pond3_0_2", cave_water), ("pond3_1_2", cave_water), ("pond3_2_2", cave_water),
        ("pond4_0_0", cave_water), ("pond4_1_0", cave_water), ("pond4_2_0", cave_water), ("pond4_3_0", cave_water),
        ("pond4_0_1", cave_water), ("pond4_1_1", cave_water), ("pond4_2_1", cave_water), ("pond4_3_1", cave_water),
        ("pond4_0_2", cave_water), ("pond4_1_2", cave_water), ("pond4_2_2", cave_water), ("pond4_3_2", cave_water),
        ("pond4_0_3", cave_water), ("pond4_1_3", cave_water), ("pond4_2_3", cave_water), ("pond4_3_3", cave_water),
    ):
        if name not in d.ids:
            d.put(name, img)
    return v.image, d.image, v.ids, d.ids


def build_hero(base: Path):
    chars = load_pack(base, "character.png")
    # Base sheet: 4 cols x 4 rows of 16x32, rows = down, up, left, right.
    row_map = {"down": 0, "up": 2, "left": 3, "right": 1}
    hero = Image.new("RGBA", (64, 128), (0, 0, 0, 0))
    for dst_row, facing in enumerate(("down", "up", "left", "right")):
        src_row = row_map[facing]
        for f in range(4):
            hero.alpha_composite(chars.crop((f * 16, src_row * 32, f * 16 + 16, src_row * 32 + 32)), (f * 16, dst_row * 32))

    # Sword/swing overlay: extract blade + slash pixels from attack rows.
    attack_rows = {"down": 4, "up": 5, "right": 6, "left": 7}
    # Attack frames in the source sheet are 32x32 cells (body centred at x=16 with sword and
    # slash arc extending into the extra width); walk frames above are 16x32 cells.
    sword = Image.new("RGBA", (128, 128), (0, 0, 0, 0))
    bluegreys = {(172, 193, 198), (104, 132, 136)}
    for dst_row, facing in enumerate(("down", "up", "right", "left")):
        src_row = attack_rows[facing]
        for f in range(4):
            cell = np.array(chars.crop((f * 32, src_row * 32, f * 32 + 32, src_row * 32 + 32)))
            r, g, b, a = cell[:, :, 0], cell[:, :, 1], cell[:, :, 2], cell[:, :, 3]
            seed = np.zeros(a.shape, bool)
            for col in bluegreys:
                seed |= (r == col[0]) & (g == col[1]) & (b == col[2]) & (a > 0)
            whiteish = (r >= 235) & (g >= 235) & (b >= 235) & (a > 0)
            # A slash arc can be pure white with no blue-grey blade pixels; eye whites are
            # tiny 1-2 px components, so keep white components of size >= 3 too.
            H, W = seed.shape
            seen = np.zeros_like(whiteish)
            white_keep = np.zeros_like(whiteish)
            for sy in range(H):
                for sx in range(W):
                    if not whiteish[sy, sx] or seen[sy, sx]:
                        continue
                    comp = []
                    q0 = deque([(sy, sx)])
                    seen[sy, sx] = True
                    while q0:
                        cy, cx = q0.popleft()
                        comp.append((cy, cx))
                        for dy in (-1, 0, 1):
                            for dx in (-1, 0, 1):
                                ny, nx = cy + dy, cx + dx
                                if 0 <= ny < H and 0 <= nx < W and whiteish[ny, nx] and not seen[ny, nx]:
                                    seen[ny, nx] = True
                                    q0.append((ny, nx))
                    if len(comp) >= 3:
                        for cy, cx in comp:
                            white_keep[cy, cx] = True
            keep = seed | white_keep
            q = deque(zip(*np.where(seed | white_keep)))
            while q:
                y, x = q.popleft()
                for dy in (-1, 0, 1):
                    for dx in (-1, 0, 1):
                        ny, nx = y + dy, x + dx
                        if 0 <= ny < H and 0 <= nx < W and not keep[ny, nx] and (whiteish[ny, nx] or seed[ny, nx]):
                            # only grow into tiny white glints attached to retained pixels
                            is_glint = whiteish[ny, nx]
                            if is_glint:
                                keep[ny, nx] = True
                                q.append((ny, nx))
            out = cell.copy()
            out[~keep, 3] = 0
            sword.alpha_composite(Image.fromarray(out, "RGBA"), (f * 32, dst_row * 32))

    # Shield overlay: 2 cells (rest, raised/block), 16x32 each, original heater shield in ArMM palette.
    def shield_content(block: bool) -> Image.Image:
        im = Image.new("RGBA", (16, 32), (0, 0, 0, 0))
        d = ImageDraw.Draw(im)
        w, h = (12, 14) if block else (10, 12)
        x0 = (16 - w) // 2
        y0 = 13 if block else 15
        # dark outline + rim + face
        d.rectangle((x0, y0, x0 + w - 1, y0 + h - 4), fill=OUTLINE)
        d.rectangle((x0 + 1, y0 + 1, x0 + w - 2, y0 + h - 4), fill=GOLD_DARK)
        d.rectangle((x0 + 2, y0 + 2, x0 + w - 3, y0 + h - 5), fill=STEEL)
        d.polygon([(x0 + 1, y0 + h - 4), (x0 + w - 2, y0 + h - 4), (x0 + w // 2, y0 + h - 1)], fill=GOLD_DARK)
        d.polygon([(x0 + 2, y0 + h - 5), (x0 + w - 3, y0 + h - 5), (x0 + w // 2, y0 + h - 3)], fill=STEEL_DARK)
        # golden star/diamond emblem (non-triforce)
        cx = x0 + w // 2
        cy = y0 + (h - 4) // 2
        d.polygon([(cx, cy - 2), (cx + 1, cy), (cx, cy + 2), (cx - 1, cy)], fill=GOLD_LIGHT)
        d.point((cx, cy), fill=WHITE)
        if block:
            d.point((x0 + 2, y0 + 2), fill=WHITE)
            d.line((x0 + 1, y0 + 1, x0 + w - 2, y0 + 1), fill=GOLD_LIGHT)
        return im

    shield = Image.new("RGBA", (32, 32), (0, 0, 0, 0))
    shield.alpha_composite(shield_content(False), (0, 0))
    shield.alpha_composite(shield_content(True), (16, 0))
    return hero, sword, shield


def build_boss() -> Image.Image:
    """Original 'The Snuffer' ash-owl boss sheet (4 cols x 2 rows of 48x48) in the ArMM palette."""
    sheet = Image.new("RGBA", (192, 96), (0, 0, 0, 0))

    def draw_frame(canvas: Image.Image, ox: int, oy: int, wing: int, pose: str):
        d = ImageDraw.Draw(canvas)
        cx, cy = 24, 28
        if pose == "cocoon":
            cy = 30
        body_dark = (42, 32, 52, 255)
        body_mid = (76, 56, 84, 255)
        body_hi = (108, 82, 112, 255)
        wing_dark = (58, 42, 70, 255)
        wing_mid = (88, 66, 98, 255)
        wing_hi = (124, 100, 130, 255)
        # wings (left/right), flap offset per frame
        if pose in ("windup",):
            span_y = -12
            wing_pts = [(-2, -7), (-19, -19), (-14, -8), (-21, -4), (-12, 2), (-16, 8), (-4, 5)]
        elif pose in ("swoop",):
            wing_pts = [(-2, -3), (-20, -10), (-14, -3), (-22, 2), (-12, 5), (-15, 10), (-3, 6)]
        elif pose in ("landed", "cocoon"):
            wing_pts = [(-2, -3), (-15, -2), (-12, 4), (-15, 10), (-9, 13), (-6, 10), (-3, 6)]
        else:
            span_y = wing * 3
            wing_pts = [(-2, -5), (-20, -8 - span_y), (-13, -2 - span_y // 2), (-21, 2 - span_y), (-11, 5), (-15, 10 - span_y // 2), (-3, 5)]
        # draw both wings via mirrored polygon
        for side in (-1, 1):
            pts = [(cx + side * px, cy + py) for px, py in wing_pts]
            d.polygon(pts, fill=wing_mid, outline=OUTLINE)
            # tattered feather lines
            for i in range(1, len(pts) - 1, 2):
                d.line((pts[i][0], pts[i][1], pts[0][0], pts[0][1]), fill=wing_dark)
            d.line((pts[0][0], pts[0][1], pts[-1][0], pts[-1][1]), fill=OUTLINE)
        if pose == "cocoon":
            # wrap wings around body like an ash cloak
            d.ellipse((cx - 15, cy - 14, cx + 15, cy + 15), fill=wing_dark, outline=OUTLINE)
            d.ellipse((cx - 12, cy - 11, cx + 12, cy + 12), fill=wing_mid)
            for k in range(-2, 3):
                d.line((cx - 10, cy + k * 4, cx + 10, cy + k * 4 + 2), fill=wing_dark)
            d.line((cx - 5, cy - 10, cx + 2, cy + 10), fill=EMBER_DEEP)
            d.line((cx + 5, cy - 8, cx - 2, cy + 9), fill=EMBER)
        # body
        d.ellipse((cx - 11, cy - 12, cx + 11, cy + 12), fill=OUTLINE)
        d.ellipse((cx - 10, cy - 11, cx + 10, cy + 11), fill=body_mid)
        d.ellipse((cx - 8, cy - 9, cx + 8, cy + 6), fill=body_hi)
        # ear tufts / horns
        if pose not in ("cocoon",):
            d.polygon([(cx - 8, cy - 9), (cx - 12, cy - 17), (cx - 4, cy - 12)], fill=body_dark, outline=OUTLINE)
            d.polygon([(cx + 8, cy - 9), (cx + 12, cy - 17), (cx + 4, cy - 12)], fill=body_dark, outline=OUTLINE)
        # glowing ember belly lantern
        lantern_r = 6 if pose in ("landed", "cocoon") else 5
        d.ellipse((cx - lantern_r - 1, cy + 1, cx + lantern_r + 1, cy + 1 + lantern_r * 2 + 2), fill=OUTLINE)
        d.ellipse((cx - lantern_r, cy + 2, cx + lantern_r, cy + 2 + lantern_r * 2), fill=EMBER_DEEP)
        d.ellipse((cx - lantern_r + 2, cy + 4, cx + lantern_r - 2, cy + lantern_r * 2 - 1), fill=EMBER)
        d.ellipse((cx - 2, cy + 6, cx + 2, cy + 10), fill=GOLD_LIGHT)
        d.point((cx, cy + 8), fill=WHITE)
        # eyes
        eye_y = cy - 6
        if pose == "windup":
            d.rectangle((cx - 8, eye_y - 1, cx - 4, eye_y + 1), fill=(255, 110, 70, 255))
            d.rectangle((cx + 4, eye_y - 1, cx + 8, eye_y + 1), fill=(255, 110, 70, 255))
            d.point((cx - 6, eye_y), fill=WHITE); d.point((cx + 6, eye_y), fill=WHITE)
        elif pose == "landed":
            d.line((cx - 8, eye_y, cx - 4, eye_y + 2), fill=OUTLINE)
            d.line((cx + 8, eye_y, cx + 4, eye_y + 2), fill=OUTLINE)
            d.rectangle((cx - 7, eye_y - 1, cx - 5, eye_y), fill=(255, 170, 90, 255))
            d.rectangle((cx + 5, eye_y - 1, cx + 7, eye_y), fill=(255, 170, 90, 255))
        elif pose == "cocoon":
            d.line((cx - 7, eye_y, cx - 4, eye_y + 1), fill=EMBER)
            d.line((cx + 7, eye_y, cx + 4, eye_y + 1), fill=EMBER)
        else:
            d.rectangle((cx - 8, eye_y - 2, cx - 5, eye_y), fill=(255, 90, 60, 255))
            d.rectangle((cx + 5, eye_y - 2, cx + 8, eye_y), fill=(255, 90, 60, 255))
            d.point((cx - 7, eye_y - 2), fill=WHITE); d.point((cx + 6, eye_y - 2), fill=WHITE)
        # beak
        d.polygon([(cx - 2, eye_y + 3), (cx + 2, eye_y + 3), (cx, eye_y + 7)], fill=GOLD_DARK, outline=OUTLINE)
        if pose == "swoop":
            d.ellipse((cx - 4, cy + 12, cx + 4, cy + 15), fill=wing_mid, outline=OUTLINE)

    for i in range(4):
        frame = Image.new("RGBA", (48, 48), (0, 0, 0, 0))
        draw_frame(frame, 0, 0, wing=i % 2, pose="idle")
        sheet.alpha_composite(frame, (i * 48, 0))
    for i, pose in enumerate(("windup", "swoop", "swoop", "landed")):
        frame = Image.new("RGBA", (48, 48), (0, 0, 0, 0))
        draw_frame(frame, 0, 0, wing=0, pose=pose)
        sheet.alpha_composite(frame, (i * 48, 48))
    return sheet


def build_enemies() -> dict[str, Image.Image]:
    out: dict[str, Image.Image] = {}

    def crawler(step: int) -> Image.Image:
        im = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
        d = ImageDraw.Draw(im)
        d.ellipse((2, 5, 13, 12), fill=OUTLINE)
        d.ellipse((3, 6, 12, 11), fill=(26, 100, 146, 255))
        d.ellipse((4, 5, 11, 9), fill=(68, 153, 207, 255))
        d.rectangle((6, 4, 9, 6), fill=(121, 184, 206, 255))
        # eyes
        d.point((5, 8), fill=OUTLINE); d.point((10, 8), fill=OUTLINE)
        d.point((5, 7), fill=WHITE); d.point((10, 7), fill=WHITE)
        # legs alternate
        if step == 0:
            for x, y in ((2, 12), (5, 13), (10, 13), (13, 12)):
                d.line((x, y, x - 1 if x < 8 else x + 1, 15), fill=OUTLINE)
                d.point((x, y), fill=(26, 100, 146, 255))
        else:
            for x, y in ((1, 11), (4, 12), (11, 12), (14, 11)):
                d.line((x, y, x - 1 if x < 8 else x + 1, 14), fill=OUTLINE)
                d.point((x, y), fill=(68, 153, 207, 255))
        # little brine bubble
        d.point((12, 5), fill=(184, 220, 229, 255))
        return im

    def wisp(step: int) -> Image.Image:
        im = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
        d = ImageDraw.Draw(im)
        # outer dark flame silhouette
        d.polygon([(8, 1 + step), (11, 5), (13, 9), (11, 13), (8, 15), (4, 13), (2, 9), (4, 5)], fill=OUTLINE)
        d.polygon([(8, 2 + step), (10, 6), (12, 9), (10, 12), (8, 14), (5, 12), (4, 9), (6, 6)], fill=EMBER_DEEP)
        d.polygon([(8, 4 + step), (9, 8), (10, 10), (8, 12), (6, 10), (7, 8)], fill=EMBER)
        d.rectangle((7, 7 + step, 8, 9 + step), fill=GOLD_LIGHT)
        d.point((6, 9), fill=OUTLINE); d.point((9, 9), fill=OUTLINE)
        d.point((6, 8), fill=WHITE); d.point((9, 8), fill=WHITE)
        return im

    out["crawler_0"] = crawler(0)
    out["crawler_1"] = crawler(1)
    out["wisp_0"] = wisp(0)
    out["wisp_1"] = wisp(1)
    return out


def make_tree(canopy: Image.Image, tint: dict[tuple[int, int, int], tuple[int, int, int]] | None, flip: bool = False, trunk_color=WOOD_DARK) -> Image.Image:
    can = recolor(canopy, tint) if tint else canopy.copy()
    if flip:
        can = can.transpose(Image.FLIP_LEFT_RIGHT)
    out = Image.new("RGBA", (32, 42), (0, 0, 0, 0))
    d = ImageDraw.Draw(out)
    d.rectangle((13, 30, 18, 41), fill=OUTLINE)
    d.rectangle((14, 30, 17, 40), fill=trunk_color)
    d.line((15, 31, 15, 39), fill=WOOD)
    d.point((17, 38), fill=WOOD_DARK)
    out.alpha_composite(can, (0, 0))
    return out


def build_objects(base: Path) -> tuple[Image.Image, dict[str, tuple[int, int, int, int]]]:
    ov = load_pack(base, "Overworld.png")
    chars = load_pack(base, "character.png")
    objects = load_pack(base, "objects.png")
    atlas = Atlas(448)

    # --- NPCs: recolored hero front frame (16x32), four distinct villagers ---
    front = chars.crop((0, 0, 16, 32))
    tunic_map = {
        "maren": {(196, 60, 60): (70, 150, 160), (136, 46, 46): (42, 104, 120), (104, 28, 28): (26, 68, 84)},
        "old_pell": {(196, 60, 60): (132, 128, 108), (136, 46, 46): (94, 92, 78), (104, 28, 28): (64, 62, 54), (106, 72, 52): (150, 150, 145), (67, 46, 39): (104, 104, 102)},
        "june": {(196, 60, 60): (228, 178, 76), (136, 46, 46): (178, 124, 48), (104, 28, 28): (120, 80, 32)},
        "tobin": {(196, 60, 60): (86, 168, 86), (136, 46, 46): (52, 116, 60), (104, 28, 28): (32, 78, 44)},
    }
    for npc, mapping in tunic_map.items():
        atlas.add(f"npc_{npc}", recolor(front, mapping))

    # --- regular enemies (original sprites in ArMM palette) ---
    for name, img in build_enemies().items():
        atlas.add(name, img)

    # --- items and FX from ArMM objects sheet ---
    heart = tile(objects, 4, 0)
    atlas.add("heart", heart)
    # heart container: golden-rimmed heart
    th = heart.copy()
    d = ImageDraw.Draw(th)
    d.rectangle((0, 0, 15, 15), outline=(0, 0, 0, 0))
    # add gold border around heart via outline glow pixels
    arr = np.array(heart)
    mask = arr[:, :, 3] > 0
    gold_border = np.zeros_like(mask)
    for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
        shifted = np.roll(np.roll(mask, dy, 0), dx, 1)
        gold_border |= shifted & ~mask
    arr[gold_border] = GOLD_LIGHT
    atlas.add("tideheart", Image.fromarray(arr, "RGBA"))
    # chests from ArMM objects row0/row1 col0
    atlas.add("chest_closed", tile(objects, 0, 0))
    atlas.add("chest_open", tile(objects, 0, 1))
    # flare: golden orb
    atlas.add("flare", tile(objects, 0, 4))
    # pot / urns from objects urn
    pot_src = tile(objects, 14, 0)
    atlas.add("pot", pot_src)
    urn_maps = {
        "urn_blue": {(200, 184, 184): (124, 170, 206), (120, 104, 96): (76, 112, 150), (168, 144, 128): (184, 216, 232)},
        "urn_gold": {(200, 184, 184): (232, 180, 72), (120, 104, 96): (172, 116, 64), (168, 144, 128): (248, 220, 120)},
        "urn_red": {(200, 184, 184): (196, 84, 72), (120, 104, 96): (140, 54, 52), (168, 144, 128): (240, 150, 130)},
        "urn_orange": {(200, 184, 184): (230, 146, 64), (120, 104, 96): (172, 102, 50), (168, 144, 128): (250, 202, 120)},
    }
    # urns in rooms are 16x16 solid props; use the pot source/tinted variants
    for name, mapping in urn_maps.items():
        atlas.add(name, recolor(pot_src, mapping))
    atlas.add("pot_blue", recolor(pot_src, urn_maps["urn_blue"]))
    atlas.add("pot_red", recolor(pot_src, urn_maps["urn_red"]))

    # --- chests/items/props ---
    # key (original derived 12x8 gold key)
    key = Image.new("RGBA", (12, 8), (0, 0, 0, 0))
    kd = ImageDraw.Draw(key)
    kd.ellipse((0, 1, 4, 6), outline=OUTLINE, fill=GOLD)
    kd.point((2, 3), fill=OUTLINE)
    kd.rectangle((5, 3, 11, 4), fill=GOLD); kd.rectangle((9, 4, 10, 6), fill=GOLD); kd.rectangle((7, 4, 8, 5), fill=GOLD)
    kd.point((1, 1), fill=GOLD_LIGHT)
    atlas.add("key", key)

    # sign (original derived, ArMM wood palette)
    sign = Image.new("RGBA", (16, 20), (0, 0, 0, 0))
    sd = ImageDraw.Draw(sign)
    sd.rectangle((7, 9, 8, 19), fill=OUTLINE); sd.rectangle((7, 10, 8, 18), fill=WOOD)
    sd.rectangle((0, 2, 15, 11), fill=OUTLINE); sd.rectangle((1, 3, 14, 10), fill=WOOD_LIGHT)
    sd.rectangle((2, 4, 13, 4), fill=(198, 174, 138, 255))
    sd.line((4, 6, 11, 6), fill=WOOD_DARK); sd.line((4, 8, 9, 8), fill=WOOD_DARK)
    atlas.add("sign", sign)

    # save lamp (original derived lamp post with warm flame)
    lamp = Image.new("RGBA", (16, 30), (0, 0, 0, 0))
    ld = ImageDraw.Draw(lamp)
    ld.rectangle((7, 13, 8, 29), fill=OUTLINE); ld.rectangle((7, 14, 8, 28), fill=STONE_DARK)
    ld.rectangle((5, 27, 10, 29), fill=OUTLINE); ld.rectangle((6, 27, 9, 28), fill=STONE)
    ld.rectangle((3, 2, 12, 14), fill=OUTLINE); ld.rectangle((4, 3, 11, 13), fill=STONE_DARK)
    ld.rectangle((5, 5, 10, 12), fill=EMBER); ld.rectangle((6, 6, 9, 10), fill=GOLD_LIGHT); ld.point((7, 7), fill=WHITE)
    ld.polygon([(2, 2), (8, 0), (13, 2)], fill=OUTLINE)
    atlas.add("save_lamp", lamp)

    # brazier bowl (derived stone bowl in palette)
    brazier = Image.new("RGBA", (16, 14), (0, 0, 0, 0))
    bd = ImageDraw.Draw(brazier)
    bd.rectangle((4, 10, 11, 13), fill=OUTLINE); bd.rectangle((5, 10, 10, 12), fill=STONE_DARK)
    bd.rectangle((1, 5, 14, 11), fill=OUTLINE); bd.rectangle((2, 6, 13, 10), fill=STONE); bd.rectangle((3, 5, 12, 6), fill=STONE_LIGHT)
    bd.rectangle((4, 7, 11, 8), fill=SLATE_DARK)
    atlas.add("brazier_lit", brazier)
    atlas.add("brazier", brazier)

    # crate / boxes (original derived crate in wood palette)
    crate = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
    cd = ImageDraw.Draw(crate)
    cd.rectangle((2, 4, 13, 15), fill=OUTLINE); cd.rectangle((3, 5, 12, 14), fill=WOOD_LIGHT)
    cd.line((3, 5, 12, 14), fill=WOOD_DARK); cd.line((12, 5, 3, 14), fill=WOOD_DARK)
    cd.rectangle((3, 5, 12, 5), fill=(198, 174, 138, 255)); cd.rectangle((3, 14, 12, 14), fill=WOOD_DARK)
    atlas.add("crate", crate)
    atlas.add("box", crate)
    atlas.add("box_red", recolor_colors(crate, {(149, 120, 93): (178, 92, 74), (106, 72, 52): (120, 52, 46)}))
    atlas.add("cage", recolor_colors(crate, {(149, 120, 93): (150, 159, 169), (106, 72, 52): (86, 94, 108)}))
    atlas.add("grate_box", recolor_colors(crate, {(149, 120, 93): (113, 125, 137), (106, 72, 52): (62, 72, 86)}))

    # crystals (original derived gems)
    def crystal(palette):
        im = Image.new("RGBA", (16, 16), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
        base, light, dark = palette
        d.polygon([(8, 1), (13, 6), (11, 13), (5, 13), (3, 6)], fill=OUTLINE)
        d.polygon([(8, 2), (12, 6), (10, 12), (6, 12), (4, 6)], fill=base)
        d.polygon([(8, 3), (10, 6), (8, 10), (6, 6)], fill=light)
        d.line((8, 4, 8, 11), fill=dark); d.point((7, 3), fill=WHITE)
        return im
    atlas.add("crystal", crystal(((48, 160, 160, 255), (140, 226, 208, 255), (26, 100, 108, 255))))
    atlas.add("crystal_white", crystal(((172, 193, 198, 255), WHITE, STONE_DARK)))

    # bushes / rocks / pillar
    def make_bush() -> Image.Image:
        im = Image.new("RGBA", (22, 20), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
        d.ellipse((1, 4, 20, 18), fill=OUTLINE)
        for cx, cy, rx, ry, col in ((7, 11, 5, 5, LEAF_DARK), (14, 11, 5, 5, LEAF_DARK), (10, 8, 6, 6, LEAF), (13, 8, 4, 4, LEAF_LIGHT), (7, 8, 4, 4, LEAF)):
            d.ellipse((cx - rx, cy - ry, cx + rx, cy + ry), fill=col)
        d.point((10, 6), fill=(190, 236, 150, 255)); d.point((15, 8), fill=(190, 236, 150, 255))
        return im
    atlas.add("bush", make_bush())

    def make_rock(kind: str) -> Image.Image:
        im = Image.new("RGBA", (28, 24), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
        if kind == "brown":
            base, light, dark = (149, 120, 93, 255), (198, 168, 132, 255), (86, 64, 58, 255)
        else:
            base, light, dark = STONE, STONE_LIGHT, STONE_DARK
        d.polygon([(4, 22), (2, 13), (8, 5), (18, 4), (25, 11), (25, 20), (20, 23)], fill=OUTLINE)
        d.polygon([(5, 20), (4, 13), (9, 7), (18, 6), (23, 12), (23, 19), (19, 21)], fill=base)
        d.polygon([(9, 8), (17, 7), (20, 11), (12, 12)], fill=light)
        d.polygon([(5, 16), (10, 13), (13, 18), (8, 20)], fill=dark)
        d.line((15, 16, 20, 18), fill=dark); d.line((18, 9, 21, 14), fill=dark)
        return im
    atlas.add("rock_brown", make_rock("brown"))
    atlas.add("rock_grey", make_rock("grey"))
    atlas.add("rock_item", make_rock("grey"))
    atlas.add("stump", make_rock("brown"))

    pillar = Image.new("RGBA", (16, 40), (0, 0, 0, 0)); pd = ImageDraw.Draw(pillar)
    pd.rectangle((2, 2, 13, 38), fill=OUTLINE); pd.rectangle((3, 3, 12, 37), fill=STONE_DARK)
    for yy in range(5, 36, 6):
        pd.rectangle((3, yy, 12, yy + 4), fill=STONE); pd.line((3, yy, 12, yy), fill=STONE_LIGHT)
    pd.rectangle((1, 1, 14, 4), fill=OUTLINE); pd.rectangle((2, 2, 13, 3), fill=STONE_LIGHT)
    pd.rectangle((1, 36, 14, 39), fill=OUTLINE); pd.rectangle((2, 36, 13, 38), fill=STONE)
    atlas.add("pillar", pillar)

    # --- houses from ArMM Overworld sheet ---
    house1 = ov.crop((99, 0, 99 + 74, 80))
    # house2 spans x=179..252 on the Overworld sheet (74 px wide); cropping at 192/64
    # clipped its left wall and roof overhang, leaving an abrupt cut edge.
    house2 = ov.crop((179, 0, 179 + 74, 80))
    stall = ov.crop((288, 359, 288 + 80, 359 + 85))
    house_red = recolor_colors(house2, {
        (148, 120, 92): (176, 76, 62), (121, 88, 79): (140, 54, 52), (86, 58, 63): (100, 38, 46),
        (168, 144, 128): (212, 128, 104), (224, 202, 202): (248, 214, 196),
    }, 0, 48)
    house_green = recolor_colors(house1, {
        (148, 120, 92): (60, 142, 120), (121, 88, 79): (40, 108, 98), (86, 58, 63): (30, 76, 78),
        (168, 144, 128): (120, 188, 164), (224, 202, 202): (210, 238, 224),
    }, 0, 52)
    atlas.add("house_orange", house1)
    atlas.add("house_beige", house2)
    atlas.add("house_red", house_red)
    atlas.add("house_shop", stall)
    atlas.add("house_green", house_green)

    # gate arch for lighthouse/dungeon door
    gate = ov.crop((168, 504, 168 + 48, 504 + 40))
    atlas.add("lantern_gate", gate)

    # --- trees built from ArMM round canopy (32x32) + derived trunk ---
    canopy = ov.crop((80, 256, 112, 288))
    # figure out canopy green colors for tinting variants
    arr = np.array(canopy)
    cols, counts = np.unique(arr[arr[:, :, 3] > 0][:, :3].reshape(-1, 3), axis=0, return_counts=True)
    top_cols = [tuple(int(v) for v in cols[i]) for i in np.argsort(-counts)[:8]]
    # sort by luminance to map dark->light consistently
    top_cols.sort(key=lambda c: c[0] * 0.3 + c[1] * 0.59 + c[2] * 0.11)
    def ramp(colors):
        return {top_cols[i]: colors[min(i, len(colors) - 1)] for i in range(len(top_cols))}
    dark_ramp = ramp([(18, 72, 44), (24, 88, 48), (32, 108, 54), (42, 124, 60), (58, 142, 70), (72, 156, 80), (90, 170, 92), (110, 184, 104)])
    pink_ramp = ramp([(104, 44, 76), (140, 60, 92), (176, 80, 112), (204, 104, 132), (228, 136, 158), (240, 168, 184), (248, 196, 208), (252, 220, 228)])
    light_ramp = ramp([(24, 92, 48), (32, 112, 54), (42, 132, 60), (54, 150, 68), (68, 166, 76), (84, 180, 86), (104, 192, 98), (128, 204, 112)])
    atlas.add("tree_green", make_tree(canopy, None))
    atlas.add("tree_green2", make_tree(canopy, None, flip=True))
    atlas.add("tree_leafy", make_tree(canopy, light_ramp))
    atlas.add("tree_big", make_tree(canopy, None, flip=True))
    atlas.add("tree_dark", make_tree(canopy, dark_ramp))
    atlas.add("tree_dark2", make_tree(canopy, dark_ramp, flip=True))
    atlas.add("tree_sakura", make_tree(canopy, pink_ramp))
    # dead tree (original derived silhouette in ArMM wood palette)
    dead = Image.new("RGBA", (32, 42), (0, 0, 0, 0)); dd = ImageDraw.Draw(dead)
    dd.rectangle((14, 20, 18, 41), fill=OUTLINE); dd.rectangle((15, 21, 17, 40), fill=WOOD_DARK)
    for pts in ([(16, 28), (8, 18), (4, 8)], [(16, 26), (22, 16), (27, 6)], [(15, 30), (10, 24), (6, 22)], [(17, 24), (21, 18), (23, 14)]):
        dd.line(pts, fill=OUTLINE, width=3)
        dd.line(pts, fill=WOOD, width=1)
    atlas.add("tree_dead", dead)

    # --- crack wall / open floor / vent object sprites ---
    brick = tile(ov, 23, 5)
    slate_floor = tile(ov, 23, 4)
    light_floor = tile(ov, 23, 1)
    atlas.add("open_floor", light_floor)
    crack = brick.copy(); crd = ImageDraw.Draw(crack)
    for pts in ([(4, 0), (8, 5), (6, 9), (10, 13), (8, 16)], [(8, 5), (13, 4), (15, 7)], [(6, 9), (2, 12)], [(10, 13), (14, 11)]):
        crd.line(pts, fill=(14, 14, 18, 255))
    atlas.add("crack_wall", crack)
    vent_obj = slate_floor.copy(); vd = ImageDraw.Draw(vent_obj)
    vd.rectangle((2, 3, 13, 12), outline=OUTLINE, fill=(52, 62, 76, 255))
    for x in range(4, 13, 2):
        vd.line((x, 5, x, 10), fill=STONE_DARK)
    vd.rectangle((6, 6, 9, 9), fill=EMBER_DEEP); vd.point((7, 7), fill=GOLD_LIGHT)
    atlas.add("vent", vent_obj)

    # --- FX frames ---
    # flame frames from ArMM objects row3 cols 4-7; ember uses the same small fire frames
    for i in range(4):
        fl = tile(objects, 4 + i, 3)
        atlas.add(f"flame_{i}", fl)
        atlas.add(f"ember_{i}", fl)
    atlas.add("everflame", tile(objects, 8, 3))
    # sparkles from objects row3 cols 11/12
    atlas.add("spark_0", tile(objects, 11, 3))
    atlas.add("spark_1", tile(objects, 12, 3))

    # slash / spin / blast derived in ArMM palette at the same frame sizes the game expects
    def slash_frame(frame: int, size: int = 32, spin: bool = False) -> Image.Image:
        im = Image.new("RGBA", (size, size), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
        cx = cy = size // 2
        if spin:
            start = frame * 60 - 160
            for k in range(0, 100, 6):
                a = math.radians(start + k)
                r = 12.0 + k * 0.025
                x = int(round(cx + math.cos(a) * r)); y = int(round(cy + math.sin(a) * r))
                col = WHITE if k < 40 else STEEL
                d.rectangle((x - 1, y - 1, x + 1, y + 1), fill=col)
                if 16 <= k < 60:
                    x2 = int(round(cx + math.cos(a) * (r - 2))); y2 = int(round(cy + math.sin(a) * (r - 2)))
                    d.point((x2, y2), fill=STEEL_DARK)
        else:
            # crescent arc sweeping across the right/front, 4 phases
            start = -70 + frame * 28
            for k in range(0, 72, 3):
                a = math.radians(start + k)
                r = 10.5
                x = int(round(cx + 1 + math.cos(a) * r)); y = int(round(cy + math.sin(a) * r))
                w = 2 if k < 40 else 1
                d.rectangle((x - w, y - w, x + w, y + w), fill=WHITE if k < 30 else STEEL)
                if k < 20:
                    d.point((x + 1, y), fill=STEEL_DARK)
        return im

    for i in range(4):
        atlas.add(f"slash_{i}", slash_frame(i, 32, False))
        atlas.add(f"spin_{i}", slash_frame(i, 32, True))

    def blast_frame(frame: int) -> Image.Image:
        im = Image.new("RGBA", (40, 40), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
        cx = cy = 20
        r = (8, 13, 16, 12)[frame]
        alpha_ring = (OUTLINE, EMBER_DEEP, EMBER, GOLD_LIGHT)[frame]
        if frame < 3:
            d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=EMBER_DEEP if frame > 0 else EMBER)
            d.ellipse((cx - r + 3, cy - r + 3, cx + r - 3, cy + r - 3), fill=EMBER)
            d.ellipse((cx - r + 7, cy - r + 7, cx + r - 7, cy + r - 7), fill=GOLD_LIGHT)
            # puffs around edge
            for k in range(8):
                a = k * math.pi / 4 + frame * 0.3
                px = int(round(cx + math.cos(a) * r)); py = int(round(cy + math.sin(a) * r))
                d.ellipse((px - 2, py - 2, px + 2, py + 2), fill=EMBER_DEEP if k % 2 else GOLD_LIGHT)
        else:
            for k in range(8):
                a = k * math.pi / 4 + 0.4
                px = int(round(cx + math.cos(a) * 14)); py = int(round(cy + math.sin(a) * 14))
                d.ellipse((px - 3, py - 3, px + 3, py + 3), fill=STONE)
                d.ellipse((px - 2, py - 2, px + 1, py + 1), fill=STONE_LIGHT)
        return im

    for i in range(4):
        atlas.add(f"blast_{i}", blast_frame(i))

    def puff_frame(frame: int) -> Image.Image:
        im = Image.new("RGBA", (14, 14), (0, 0, 0, 0)); d = ImageDraw.Draw(im)
        r = (3, 5, 4)[frame]
        d.ellipse((7 - r, 7 - r, 7 + r, 7 + r), fill=STONE, outline=OUTLINE)
        d.ellipse((6 - r // 2, 5 - r // 2, 8 + r // 2, 8 + r // 2), fill=STONE_LIGHT)
        return im

    for i in range(3):
        atlas.add(f"puff_{i}", puff_frame(i))

    # Ensure all keys expected by game/validate exist; fill any missing with a safe placeholder sprite.
    required = [
        "npc_maren", "npc_pell", "npc_june", "npc_tobin", "crawler_0", "crawler_1", "wisp_0", "wisp_1",
        "chest_closed", "chest_open", "heart", "tideheart", "key", "flare", "sign", "save_lamp", "brazier",
        "brazier_lit", "vent", "crack_wall", "everflame", "open_floor", "pot", "bush", "crate", "box", "box_red",
        "pillar", "lantern_gate", "house_orange", "house_beige", "house_red", "house_shop", "house_green",
        "tree_green", "tree_green2", "tree_leafy", "tree_big", "tree_dark", "tree_dark2", "tree_dead", "tree_sakura",
        "rock_brown", "rock_grey", "rock_item", "stump", "crystal", "crystal_white",
        "urn_blue", "urn_gold", "urn_red", "urn_orange", "pot_blue", "pot_red", "cage", "grate_box",
        "flame_0", "flame_1", "flame_2", "flame_3", "ember_0", "ember_1", "ember_2", "ember_3",
        "slash_0", "slash_1", "slash_2", "slash_3", "spin_0", "spin_1", "spin_2", "spin_3",
        "blast_0", "blast_1", "blast_2", "blast_3", "puff_0", "puff_1", "puff_2", "spark_0", "spark_1",
    ]
    present = {name for name, _ in atlas.placements}
    for name in required:
        if name not in present:
            atlas.add(name, Image.new("RGBA", (16, 16), (0, 0, 0, 0)))
    return atlas.pack()


def collision_flags(ids: dict[str, int], biome: str) -> list[int]:
    """Per-tile collision flag bytes: 1=solid, 2=water, 4=hazard."""
    flags = [0] * 128
    for name, tile_id in ids.items():
        if name.startswith("w_"):
            flags[tile_id - 1] = 3  # solid|water
        elif biome == "village" and name in ("dirt_dark", "dirt_dark_a"):
            flags[tile_id - 1] = 1
        elif biome == "dungeon" and name in ("brick", "brick_a", "brick_top", "brick_dark", "brick_wall"):
            flags[tile_id - 1] = 1
        elif biome == "dungeon" and name == "vent":
            flags[tile_id - 1] = 4
    return flags


def encode_tileset_bytes(name: str, flags: list[int]) -> bytes:
    import struct
    out = bytearray(b"LSTILES1")
    out += struct.pack("<I", 2)  # tileset format v2: per-tile collision flags
    encoded = name.encode()
    out += struct.pack("<I", len(encoded)) + encoded
    out += struct.pack("<6I", 256, 128, 16, 16, 0, 0)
    out += struct.pack("<I", 0)  # no auto-tile sets
    out += bytes(flags)
    return bytes(out)


def luau_table(rects: dict[str, tuple[int, int, int, int]], atlas_w: int, atlas_h: int) -> str:
    lines = ["-- Generated by tools/curate_armm_assets.py. Do not edit by hand.", "return {", f"  width = {atlas_w},", f"  height = {atlas_h},", "  objects = {"]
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
    base = Path(sys.argv[1]).resolve()
    if (base / "gfx" / "Overworld.png").exists():
        base = base / "gfx"
    out_root = ROOT / "project" / "assets"
    if "--out" in sys.argv:
        out_root = Path(sys.argv[sys.argv.index("--out") + 1]).resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    # preserve previous audio manifest entries (audio is unchanged by the art swap)
    manifest_path = ROOT / "project" / "assets" / "curation_manifest.json"
    old_audio = {}
    if manifest_path.exists():
        try:
            old = json.loads(manifest_path.read_text())
            old_audio = old.get("audio", {})
        except Exception:
            old_audio = {}

    tiles_v, tiles_d, v_ids, d_ids = build_tiles(base)
    hero, sword, shield = build_hero(base)
    boss = build_boss()
    objects, rects = build_objects(base)

    tiles_v.save(out_root / "tiles_village.png", optimize=True)
    tiles_d.save(out_root / "tiles_dungeon.png", optimize=True)
    hero.save(out_root / "hero_base.png", optimize=True)
    sword.save(out_root / "hero_sword.png", optimize=True)
    shield.save(out_root / "hero_shield.png", optimize=True)
    boss.save(out_root / "boss.png", optimize=True)
    objects.save(out_root / "objects.png", optimize=True)
    objects.save(out_root / "objects.png", optimize=True)
    (out_root / "tiles_village.tileset").write_bytes(
        encode_tileset_bytes("tiles_village", collision_flags(v_ids, "village"))
    )
    (out_root / "tiles_dungeon.tileset").write_bytes(
        encode_tileset_bytes("tiles_dungeon", collision_flags(d_ids, "dungeon"))
    )

    if "--out" in sys.argv:
        atlas_path = out_root / "atlas.luau"
    else:
        atlas_path = ROOT / "project" / "scripts" / "content" / "atlas.luau"
    atlas_path.parent.mkdir(parents=True, exist_ok=True)
    atlas_path.write_text(luau_table(rects, objects.width, objects.height))

    zig_lines = ["// Generated by tools/curate_armm_assets.py. Do not edit by hand.", "pub const village = struct {"]
    for name, tid in v_ids.items():
        zig_lines.append(f"    pub const {name}: u32 = {tid};")
    zig_lines += ["};", "pub const dungeon = struct {"]
    for name, tid in d_ids.items():
        zig_lines.append(f"    pub const {name}: u32 = {tid};")
    zig_lines += ["};", ""]
    (ROOT / "tools" / "generated_tiles.zig").write_text("\n".join(zig_lines))

    manifest = {
        "pack": "ArMM1998 16x16 top-down adventure kit (OpenGameArt: zelda-like-tilesets-and-sprites)",
        "authors": "ArMM1998 (Armando Montero)",
        "license": "CC0 1.0 Universal",
        "source_url": "https://opengameart.org/content/zelda-like-tilesets-and-sprites",
        "source_files_sha256": PACK_SHA_SOURCES,
        "outputs": {
            "tiles_village.png": {"size": list(tiles_v.size), "sha256": sha256(out_root / "tiles_village.png"), "tiles": v_ids},
            "tiles_dungeon.png": {"size": list(tiles_d.size), "sha256": sha256(out_root / "tiles_dungeon.png"), "tiles": d_ids},
            "hero_base.png": {"size": list(hero.size), "sha256": sha256(out_root / "hero_base.png")},
            "hero_sword.png": {"size": list(sword.size), "sha256": sha256(out_root / "hero_sword.png")},
            "hero_shield.png": {"size": list(shield.size), "sha256": sha256(out_root / "hero_shield.png")},
            "boss.png": {"size": list(boss.size), "sha256": sha256(out_root / "boss.png")},
            "objects.png": {"size": list(objects.size), "sha256": sha256(out_root / "objects.png"), "entries": {k: list(v) for k, v in rects.items()}},
        },
        "audio": old_audio,
        "notes": "Characters/tiles/FX from ArMM1998 CC0 pack; shield, boss, enemies, utility props, and FX arcs/explosions are project-original pixel art in the ArMM palette. Audio is the preserved OGG set curated from the CC0 Ninja Adventure pack by tools/curate_audio.py.",
    }
    (out_root / "curation_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    total = sum(p.stat().st_size for p in out_root.rglob("*") if p.is_file())
    print(f"curated ArMM assets written to {out_root} ({total/1024:.0f} KiB total including manifest)")


if __name__ == "__main__":
    main()
