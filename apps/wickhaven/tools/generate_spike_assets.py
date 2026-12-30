#!/usr/bin/env python3
"""Generate original placeholder pixel-art assets for the Wickhaven pipeline spike.

Run from anywhere:
    python3 apps/wickhaven/tools/generate_spike_assets.py

Outputs (16-color original palette, 16x16 tiles, 1x source pixels):
    apps/wickhaven/project/assets/tiles_village.png   (8x2 tiles = 128x32)
    apps/wickhaven/project/assets/hero.png            (4 frames of 16x24 = 64x24)
    apps/wickhaven/project/assets/objects.png         (8x2 tiles = 128x32)

These are temporary programmer-art placeholders; final original art replaces them and
updates CREDITS.md. Tile 14 is a 1px checker and tile 15 is a 1px stripe ruler: use them
in the spike room to verify nearest-neighbor sampling and integer pixel scaling.
"""

from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "project" / "assets"

PALETTE = {
    "ink": (0x14, 0x1B, 0x2B, 255),
    "slate": (0x23, 0x30, 0x4A, 255),
    "slate_light": (0x3F, 0x50, 0x68, 255),
    "sea_deep": (0x12, 0x3F, 0x4A, 255),
    "sea": (0x1F, 0x6F, 0x78, 255),
    "sea_light": (0x4F, 0xB3, 0xA8, 255),
    "foam": (0xB8, 0xE6, 0xD9, 255),
    "fog": (0xC9, 0xD4, 0xD1, 255),
    "cream": (0xF4, 0xE4, 0xC1, 255),
    "amber": (0xF0, 0xA3, 0x3C, 255),
    "flame": (0xFF, 0xD1, 0x66, 255),
    "ember": (0xD9, 0x5D, 0x39, 255),
    "rust": (0x8C, 0x3B, 0x2A, 255),
    "moss": (0x5D, 0x7A, 0x4E, 255),
    "pine": (0x2E, 0x4A, 0x3A, 255),
    "wood": (0x7A, 0x5A, 0x3A, 255),
}
TRANSPARENT = (0, 0, 0, 0)


def new_sheet(width: int, height: int) -> Image.Image:
    return Image.new("RGBA", (width, height), TRANSPARENT)


def px(img: Image.Image, x: int, y: int, color: str) -> None:
    img.putpixel((x, y), PALETTE[color])


def rect(img: Image.Image, x: int, y: int, w: int, h: int, color: str) -> None:
    for yy in range(y, y + h):
        for xx in range(x, x + w):
            if 0 <= xx < img.width and 0 <= yy < img.height:
                img.putpixel((xx, yy), PALETTE[color])


def tile_grass_a(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "moss")
    # 1px speckles and tufts so filtering/non-integer scaling is visible.
    for x, y in [(2, 3), (7, 2), (11, 5), (4, 9), (9, 11), (13, 13), (6, 14)]:
        px(img, ox + x, oy + y, "pine")
    for x, y in [(3, 2), (8, 1), (12, 4)]:
        px(img, ox + x, oy + y, "amber")


def tile_grass_b(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "moss")
    for x, y in [(1, 6), (5, 4), (10, 3), (14, 8), (7, 11), (12, 14), (3, 14)]:
        px(img, ox + x, oy + y, "pine")
    for x, y in [(2, 1), (15, 2), (6, 8)]:
        px(img, ox + x, oy + y, "cream")


def tile_path(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "slate")
    # 1px cobble mortar lines with lit top edges.
    for y in (0, 8):
        rect(img, ox, oy + y, 16, 1, "ink")
        rect(img, ox, oy + y + 1, 16, 1, "slate_light")
    for x0, y0, y1 in [(7, 1, 8), (15, 1, 8), (3, 9, 16), (11, 9, 16)]:
        rect(img, ox + x0, oy + y0, 1, y1 - y0, "ink")
    for x, y in [(2, 3), (9, 4), (5, 12), (13, 11)]:
        px(img, ox + x, oy + y, "cream")


def tile_wood(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "wood")
    for x in (0, 4, 8, 12):
        rect(img, ox + x, oy, 1, 16, "ink")
        rect(img, ox + x + 1, oy, 1, 16, "amber")
    for x, y in [(2, 5), (6, 10), (10, 3), (14, 12)]:
        px(img, ox + x, oy + y, "rust")


def tile_water(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "sea")
    for y in (2, 7, 12):
        for x in range(1, 15, 4):
            px(img, ox + ((x + y) % 15) + 1, oy + y, "foam")
            px(img, ox + ((x + y + 1) % 15) + 1, oy + y, "sea_light")
    for x, y in [(4, 4), (12, 10), (7, 15)]:
        px(img, ox + x, oy + y, "sea_deep")


def tile_brick(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "slate")
    for y in (0, 8):
        rect(img, ox, oy + y, 16, 1, "ink")
        rect(img, ox, oy + y + 1, 16, 1, "slate_light")
    for x, y in [(8, 0), (0, 8), (8, 8)]:
        rect(img, ox + x, oy + y, 1, 8, "ink")
    for x, y in [(2, 3), (10, 4), (4, 11), (12, 12)]:
        px(img, ox + x, oy + y, "sea_light")


def tile_flowers(img: Image.Image, ox: int, oy: int) -> None:
    for cx, cy, c in [(3, 4, "flame"), (11, 7, "cream"), (6, 12, "amber")]:
        px(img, ox + cx, oy + cy, c)
        px(img, ox + cx + 1, oy + cy, c)
        px(img, ox + cx, oy + cy + 1, c)
        px(img, ox + cx + 1, oy + cy + 1, "ember")
    px(img, ox + 4, oy + 5, "pine")
    px(img, ox + 12, oy + 8, "pine")


def tile_pebbles(img: Image.Image, ox: int, oy: int) -> None:
    for x, y in [(2, 5), (9, 2), (12, 11), (5, 13)]:
        px(img, ox + x, oy + y, "fog")
        px(img, ox + x + 1, oy + y, "slate_light")


def tile_door(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "slate")
    rect(img, ox + 3, oy + 1, 10, 14, "wood")
    rect(img, ox + 3, oy + 1, 10, 1, "ink")
    rect(img, ox + 3, oy + 1, 1, 14, "ink")
    rect(img, ox + 12, oy + 1, 1, 14, "ink")
    for x in (6, 9):
        rect(img, ox + x, oy + 2, 1, 12, "ink")
    px(img, ox + 10, oy + 8, "amber")
    px(img, ox + 7, oy + 8, "amber")


def tile_cracked_wall(img: Image.Image, ox: int, oy: int) -> None:
    tile_brick(img, ox, oy)
    for x, y in [(7, 1), (8, 2), (8, 3), (7, 4), (6, 5), (7, 6), (8, 7), (9, 8), (8, 9), (9, 10), (10, 11), (9, 12), (8, 13), (9, 14)]:
        px(img, ox + x, oy + y, "ink")
    for x, y in [(6, 4), (8, 6), (9, 9), (10, 12)]:
        px(img, ox + x, oy + y, "ember")


def tile_pillar(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "slate_light")
    rect(img, ox, oy, 2, 16, "ink")
    rect(img, ox + 14, oy, 2, 16, "slate")
    for y in (0, 5, 10, 15):
        rect(img, ox, oy + y, 16, 1, "slate")
    for x, y in [(5, 2), (9, 3), (4, 7), (10, 8), (6, 12), (11, 13)]:
        px(img, ox + x, oy + y, "cream")


def tile_pine_canopy(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "pine")
    for y in range(16):
        for x in range(16):
            if (x + y) % 4 == 0:
                px(img, ox + x, oy + y, "moss")
            if (x * 2 + y) % 7 == 0:
                px(img, ox + x, oy + y, "ink")
    for x, y in [(3, 3), (11, 5), (7, 11)]:
        px(img, ox + x, oy + y, "sea_light")


def tile_cliff_edge(img: Image.Image, ox: int, oy: int) -> None:
    rect(img, ox, oy, 16, 16, "slate_light")
    rect(img, ox, oy, 16, 3, "moss")
    rect(img, ox, oy + 3, 16, 1, "ink")
    for x, y in [(2, 6), (8, 5), (13, 7), (5, 10), (11, 11), (3, 13), (9, 14)]:
        px(img, ox + x, oy + y, "slate")
    for x, y in [(1, 4), (7, 4), (14, 4), (6, 13)]:
        px(img, ox + x, oy + y, "sea_light")


def tile_checker(img: Image.Image, ox: int, oy: int) -> None:
    for y in range(16):
        for x in range(16):
            px(img, ox + x, oy + y, "cream" if (x + y) % 2 == 0 else "ink")


def tile_ruler(img: Image.Image, ox: int, oy: int) -> None:
    colors = ["flame", "ember", "sea_light", "sea", "cream", "slate_light", "amber", "moss"]
    for x in range(16):
        c = colors[(x // 2) % len(colors)]
        for y in range(16):
            px(img, ox + x, oy + y, "ink" if (x % 2 == 0 and y % 2 == 0) else c)


def make_tile_atlas() -> Image.Image:
    img = new_sheet(128, 32)
    draw = [
        tile_grass_a,
        tile_grass_b,
        tile_path,
        tile_wood,
        tile_water,
        tile_brick,
        tile_flowers,
        tile_pebbles,
        tile_door,
        tile_cracked_wall,
        tile_pillar,
        tile_pine_canopy,
        tile_cliff_edge,
        tile_checker,
        tile_ruler,
        tile_grass_a,
    ]
    for index, fn in enumerate(draw):
        fn(img, (index % 8) * 16, (index // 8) * 16)
    return img


def make_hero_sheet() -> Image.Image:
    img = new_sheet(64, 24)

    def hero_frame(ox: int, step: int, back: bool = False, side: bool = False) -> None:
        # 16x24 Tavi placeholder: amber rain cap/coat, lamp at belt, ink outline.
        head_y = 2
        body_y = 9
        # legs
        rect(img, ox + 4, body_y + 8, 3, 6 + step, "ink")
        rect(img, ox + 9, body_y + 8, 3, 6 - step, "ink")
        rect(img, ox + 5, body_y + 10, 1, 3, "wood")
        rect(img, ox + 10, body_y + 10, 1, 3, "wood")
        # coat/body
        rect(img, ox + 3, body_y, 10, 10, "amber")
        rect(img, ox + 2, body_y + 2, 12, 5, "amber")
        rect(img, ox + 3, body_y, 10, 1, "ink")
        rect(img, ox + 3, body_y + 9, 10, 1, "ink")
        rect(img, ox + 2, body_y + 1, 1, 7, "ink")
        rect(img, ox + 13, body_y + 1, 1, 7, "ink")
        # satchel / belt lamp
        rect(img, ox + 11, body_y + 5, 2, 2, "ink")
        px(img, ox + 11, body_y + 5, "flame")
        # head
        if back:
            rect(img, ox + 4, head_y, 8, 7, "amber")
            rect(img, ox + 3, head_y + 2, 10, 2, "amber")
            rect(img, ox + 3, head_y + 4, 10, 1, "ink")
        else:
            rect(img, ox + 4, head_y, 8, 7, "cream")
            rect(img, ox + 4, head_y, 8, 1, "ink")
            rect(img, ox + 3, head_y - 1, 10, 3, "amber")
            rect(img, ox + 2, head_y + 1, 2, 1, "amber")
            rect(img, ox + 12, head_y + 1, 2, 1, "amber")
            rect(img, ox + 3, head_y + 2, 10, 1, "ink")
            px(img, ox + 6, head_y + 4, "ink")
            px(img, ox + 9, head_y + 4, "ink")
            px(img, ox + 7, head_y + 5, "ember")
        if side:
            # facing right: single eye + side nose to make direction readable
            rect(img, ox + 4, head_y, 7, 7, "cream")
            rect(img, ox + 3, head_y - 1, 10, 3, "amber")
            px(img, ox + 10, head_y + 4, "ink")
            px(img, ox + 12, head_y + 4, "ink")

    hero_frame(0, 0)
    hero_frame(16, 1)
    hero_frame(32, 0, back=True)
    hero_frame(48, 1, side=True)
    return img


def make_objects_sheet() -> Image.Image:
    img = new_sheet(128, 32)

    # 1: chest closed (16x16)
    rect(img, 0, 0, 16, 16, "wood")
    rect(img, 0, 0, 16, 2, "ink")
    rect(img, 0, 6, 16, 1, "ink")
    rect(img, 0, 7, 16, 1, "amber")
    rect(img, 0, 14, 16, 2, "ink")
    rect(img, 14, 0, 2, 16, "ink")
    rect(img, 7, 8, 2, 3, "flame")

    # 2: chest open
    ox = 16
    rect(img, ox, 4, 16, 12, "wood")
    rect(img, ox, 4, 16, 1, "ink")
    rect(img, ox, 14, 16, 2, "ink")
    rect(img, ox + 14, 4, 2, 12, "ink")
    rect(img, ox + 2, 1, 12, 3, "amber")
    rect(img, ox, 3, 16, 1, "ink")
    rect(img, ox + 4, 8, 8, 5, "flame")
    rect(img, ox + 5, 9, 6, 3, "cream")

    # 3: signpost (32..47)
    ox = 32
    rect(img, ox + 7, 4, 2, 12, "ink")
    rect(img, ox + 8, 4, 1, 12, "wood")
    rect(img, ox + 2, 6, 12, 6, "wood")
    rect(img, ox + 2, 6, 12, 1, "ink")
    rect(img, ox + 2, 11, 12, 1, "ink")
    rect(img, ox + 2, 6, 1, 6, "ink")
    rect(img, ox + 13, 6, 1, 6, "ink")
    px(img, ox + 4, 8, "cream")
    px(img, ox + 6, 8, "cream")
    px(img, ox + 8, 8, "cream")
    px(img, ox + 10, 8, "cream")

    # 4: recovery heart (48..63)
    ox = 48
    for x, y in [
        (4, 4), (5, 4), (10, 4), (11, 4),
        (3, 5), (6, 5), (9, 5), (12, 5),
        (3, 6), (12, 6), (4, 7), (11, 7), (5, 8), (6, 8), (9, 8), (10, 8),
        (7, 9), (8, 9), (7, 10), (8, 10), (7, 11), (8, 11),
    ]:
        px(img, ox + x, y, "ember")
    px(img, ox + 5, 5, "cream")
    px(img, ox + 10, 5, "cream")
    px(img, ox + 7, 9, "flame")
    px(img, ox + 8, 10, "flame")

    # 5: small key (64..79)
    ox = 64
    rect(img, ox + 3, 6, 6, 6, "flame")
    rect(img, ox + 4, 7, 4, 4, "amber")
    rect(img, ox + 9, 7, 4, 2, "amber")
    rect(img, ox + 11, 9, 1, 3, "amber")
    rect(img, ox + 9, 9, 1, 2, "amber")
    px(img, ox + 6, 8, "ink")
    px(img, ox + 5, 7, "flame")

    # 6: signal flare (80..95)
    ox = 80
    rect(img, ox + 5, 6, 6, 7, "ember")
    rect(img, ox + 4, 7, 1, 5, "ink")
    rect(img, ox + 11, 7, 1, 5, "ink")
    rect(img, ox + 5, 12, 6, 1, "ink")
    rect(img, ox + 6, 5, 4, 1, "amber")
    rect(img, ox + 8, 2, 1, 3, "flame")
    px(img, ox + 7, 3, "flame")
    px(img, ox + 9, 4, "ember")
    px(img, ox + 7, 8, "flame")
    px(img, ox + 8, 9, "flame")

    # 7: steam vent (96..111)
    ox = 96
    rect(img, ox + 2, 11, 12, 4, "slate_light")
    rect(img, ox + 2, 11, 12, 1, "ink")
    rect(img, ox + 2, 14, 12, 1, "ink")
    rect(img, ox + 1, 12, 1, 2, "ink")
    rect(img, ox + 14, 12, 1, 2, "ink")
    for x, y in [(5, 8), (7, 6), (9, 5), (10, 8), (6, 4)]:
        px(img, ox + x, y, "foam")
    px(img, ox + 8, 9, "sea_light")

    # 8: Everflame relic (112..127)
    ox = 112
    rect(img, ox + 5, 9, 6, 4, "wood")
    rect(img, ox + 6, 8, 4, 1, "amber")
    rect(img, ox + 6, 3, 4, 6, "flame")
    rect(img, ox + 7, 1, 2, 3, "amber")
    px(img, ox + 7, 2, "cream")
    px(img, ox + 8, 4, "cream")
    px(img, ox + 7, 6, "ember")
    px(img, ox + 4, 5, "amber")
    px(img, ox + 11, 5, "amber")

    # Second row: door/cracked-wall/keys aren't all needed as sprites; fill with small props.
    # 9: locked door (row 2, col 0)
    ox, oy = 0, 16
    rect(img, ox + 3, oy, 10, 16, "wood")
    rect(img, ox + 2, oy, 1, 16, "ink")
    rect(img, ox + 13, oy, 1, 16, "ink")
    rect(img, ox + 3, oy, 10, 1, "ink")
    for x in (6, 9):
        rect(img, ox + x, oy + 1, 1, 15, "ink")
    rect(img, ox + 7, oy + 7, 4, 4, "flame")
    rect(img, ox + 8, oy + 8, 2, 2, "ink")

    # 10: cracked wall (row 2, col 1)
    tile_cracked_wall(img, 16, 16)

    # 11: foot marker (row 2, col 2) - 16x16 ring with center pixel
    ox, oy = 32, 16
    for x in range(4, 12):
        px(img, ox + x, oy + 4, "flame")
        px(img, ox + x, oy + 11, "flame")
    for y in range(4, 12):
        px(img, ox + 4, oy + y, "flame")
        px(img, ox + 11, oy + y, "flame")
    rect(img, ox + 7, oy + 7, 2, 2, "ember")

    # 12: hero-scale 1x reference bar (row 2, col 3)
    ox, oy = 48, 16
    rect(img, ox + 2, oy + 3, 1, 10, "cream")
    rect(img, ox + 4, oy + 3, 1, 10, "amber")
    rect(img, ox + 6, oy + 3, 1, 10, "ember")
    rect(img, ox + 8, oy + 3, 1, 10, "sea_light")
    rect(img, ox + 12, oy + 3, 2, 10, "ink")

    # 13..16: spare simple props (rope, lamp, crate, lid)
    ox, oy = 64, 16
    rect(img, ox + 2, oy + 4, 12, 8, "wood")
    rect(img, ox + 2, oy + 4, 12, 1, "ink")
    rect(img, ox + 2, oy + 11, 12, 1, "ink")
    rect(img, ox + 2, oy + 4, 1, 8, "ink")
    rect(img, ox + 13, oy + 4, 1, 8, "ink")
    rect(img, ox + 6, oy + 7, 4, 2, "amber")

    ox, oy = 80, 16
    rect(img, ox + 5, oy + 5, 6, 8, "slate_light")
    rect(img, ox + 5, oy + 5, 6, 1, "ink")
    rect(img, ox + 7, oy + 2, 2, 3, "ink")
    rect(img, ox + 6, oy + 8, 4, 4, "flame")
    px(img, ox + 7, oy + 9, "cream")

    ox, oy = 96, 16
    for x in range(2, 14):
        px(img, ox + x, oy + 8, "fog")
        px(img, ox + x, oy + 9, "slate_light")
    for x in range(4, 12):
        px(img, ox + x, oy + 6, "sea_light")
        px(img, ox + x, oy + 11, "sea")
    return img


def main() -> None:
    ASSETS.mkdir(parents=True, exist_ok=True)
    make_tile_atlas().save(ASSETS / "tiles_village.png")
    make_hero_sheet().save(ASSETS / "hero.png")
    make_objects_sheet().save(ASSETS / "objects.png")
    print(f"wrote {ASSETS / 'tiles_village.png'} (128x32)")
    print(f"wrote {ASSETS / 'hero.png'} (64x24)")
    print(f"wrote {ASSETS / 'objects.png'} (128x32)")


if __name__ == "__main__":
    main()
