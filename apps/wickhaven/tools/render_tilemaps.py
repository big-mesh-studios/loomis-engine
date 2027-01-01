#!/usr/bin/env python3
"""Render every generated Wickhaven room tilemap (plus static props) to a PNG for review.

Usage:
    python3 apps/wickhaven/tools/render_tilemaps.py [--out DIR] [room ...]

Reads the built project files directly:
  - project/assets/maps/*.tilemap (Ground, Detail, Foreground plain layers)
  - project/assets/tiles_*.png + curation_manifest.json (tile atlases)
  - project/scripts/content/rooms.luau (room metadata + static room content)
  - project/assets/objects.png + atlas rects (props, NPCs, enemies, items, FX)

The renderer is review-only (no engine rendering / shader work); it composites tiles and
y-sorted sprites in the same order as the runtime scene renderer. Default output is
`docs/tilemap-review/<room-slug>.png` from the repository root.
"""
from __future__ import annotations

import json
import math
import re
import struct
import sys
from pathlib import Path

from PIL import Image

# Review renders must match the runtime-derived collision rules; fail fast on border/door/
# reachability/tileset issues before rendering.
import room_layout_check

ROOT = Path(__file__).resolve().parents[3]
PROJ = ROOT / "apps" / "wickhaven" / "project"
MANIFEST = PROJ / "assets" / "curation_manifest.json"


def read_string(data: bytes, offset: int) -> tuple[str, int]:
    (length,) = struct.unpack_from("<I", data, offset)
    offset += 4
    return data[offset : offset + length].decode(), offset + length


def read_tilemap(path: Path):
    data = path.read_bytes()
    offset = 8  # "LTMAP001"
    (version,) = struct.unpack_from("<I", data, offset)
    offset += 4
    _ = version
    tileset, offset = read_string(data, offset)
    width, height = struct.unpack_from("<II", data, offset)
    offset += 8
    (tile_size,) = struct.unpack_from("<f", data, offset)
    offset += 4
    layer_count, = struct.unpack_from("<I", data, offset)
    offset += 4
    layers = {}
    for _ in range(layer_count):
        kind = data[offset]
        offset += 1
        name, offset = read_string(data, offset)
        offset += 2  # visible, locked
        if kind != 0:
            raise ValueError(f"unsupported non-plain layer in {path}")
        tiles = list(struct.unpack_from(f"<{width * height}I", data, offset))
        offset += 4 * width * height
        layers[name] = tiles
    return tileset, width, height, tile_size, layers


def room_blocks(text: str, room_ids):
    blocks = {}
    for rid in room_ids:
        start = text.find(f'["{rid}"] = {{')
        if start < 0:
            continue
        end = text.find('\n  ["room.', start + 10)
        if end < 0:
            end = text.find("\n}\n", start)
        blocks[rid] = text[start:end]
    return blocks


def parse_list(block: str, name: str):
    match = re.search(rf"    {name} = \{{(.*?)\n    \}},", block, re.S)
    if not match:
        return []
    items = []
    for raw in re.findall(r"\{ (.*?) \}", match.group(1)):
        item = {}
        for key, value in re.findall(r'(\w+) = ("[^"]*"|[-\d.]+|true|false)', raw):
            if value.startswith('"'):
                item[key] = value.strip('"')
            elif value in ("true", "false"):
                item[key] = value == "true"
            else:
                item[key] = float(value)
        items.append(item)
    return items


def blit_foot(canvas: Image.Image, src: Image.Image, x: float, y: float, map_h: int):
    """Draw a top-left-origin sprite with bottom-center foot anchor at world (x, y)."""
    px = int(round(x * 16.0 - src.width / 2.0))
    py = int(round((map_h - y) * 16.0 - src.height))
    canvas.alpha_composite(src, (px, py))


def render_room(rid: str, layout: dict, block: str, out_path: Path, manifest: dict, tile_images: dict, objects: Image.Image):
    map_file = PROJ / "assets" / "maps" / (layout["map"].replace("map_", "") + ".tilemap")
    tileset, width, height, _tile_size, layers = read_tilemap(map_file)
    tiles_image = tile_images[tileset]
    canvas = Image.new("RGBA", (width * 16, height * 16), (30, 34, 44, 255))

    def draw_layer(name: str, image: Image.Image):
        tiles = layers.get(name)
        if not tiles:
            return
        for y_up in range(height):
            row_start = y_up * width
            dest_y = (height - 1 - y_up) * 16
            for x in range(width):
                tid = tiles[row_start + x]
                if tid == 0:
                    continue
                idx = tid - 1
                cx, cy = idx % 16, idx // 16
                tile = image.crop((cx * 16, cy * 16, cx * 16 + 16, cy * 16 + 16))
                canvas.alpha_composite(tile, (x * 16, dest_y))

    draw_layer("Ground", tiles_image)
    draw_layer("Detail", tiles_image)

    rects = manifest["outputs"]["objects.png"]["entries"]

    def draw_object(kind: str, x: float, y: float):
        rect = rects.get(kind)
        if not rect:
            return
        rx, ry, rw, rh = rect
        blit_foot(canvas, objects.crop((rx, ry, rx + rw, ry + rh)), x, y, height)

    objects_to_draw = []
    for prop in parse_list(block, "props"):
        objects_to_draw.append((prop["kind"], prop["x"], prop["y"]))
    npc_map = {"maren": "npc_maren", "old_pell": "npc_pell", "june": "npc_june", "tobin": "npc_tobin"}
    for npc in parse_list(block, "npcs"):
        objects_to_draw.append((npc_map.get(npc["id"], "npc_maren"), npc["x"], npc["y"] - 0.44))
    for sign in parse_list(block, "signs"):
        objects_to_draw.append(("sign", sign["x"], sign["y"] - 0.44))
    for chest in parse_list(block, "chests"):
        objects_to_draw.append(("chest_closed", chest["x"], chest["y"] - 0.40))
    for pickup in parse_list(block, "pickups"):
        kind = pickup.get("kind")
        if kind == "heart":
            objects_to_draw.append(("heart", pickup["x"], pickup["y"] - 0.25))
        elif kind == "tideheart":
            objects_to_draw.append(("tideheart", pickup["x"], pickup["y"] - 0.30))
        elif kind == "everflame":
            objects_to_draw.append(("everflame", pickup["x"], pickup["y"] - 0.55))
    for save in parse_list(block, "save_points"):
        objects_to_draw.append(("save_lamp", save["x"], save["y"] - 0.44))
    for rack in parse_list(block, "racks"):
        objects_to_draw.append(("crate", rack["x"], rack["y"] - 0.44))
        objects_to_draw.append(("flare", rack["x"] + 0.04, rack["y"] - 0.10))
    for brazier in parse_list(block, "braziers"):
        objects_to_draw.append(("brazier_lit", brazier["x"], brazier["y"] - 0.42))
    for crack in parse_list(block, "cracks"):
        objects_to_draw.append(("crack_wall", crack["x"], crack["y"] - 0.45))
    for breakable in parse_list(block, "breakables"):
        objects_to_draw.append((breakable["kind"], breakable["x"], breakable["y"] - 0.48))
    for enemy in parse_list(block, "enemies"):
        kind = "crawler_0" if enemy["kind"] == "crawler" else "wisp_0"
        objects_to_draw.append((kind, enemy["x"], enemy["y"] - 0.50))
    for boss in parse_list(block, "boss"):
        rect = rects.get("boss")
        if rect:
            _ = rect
    # Y-sort by foot Y (farther/higher first), matching the runtime renderer.
    objects_to_draw.sort(key=lambda entry: -entry[2])
    for kind, x, y in objects_to_draw:
        draw_object(kind, x, y)
    draw_layer("Foreground", tiles_image)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(out_path)
    return canvas


def main():
    if room_layout_check.main() != 0:
        raise SystemExit(1)
    args = sys.argv[1:]
    out_dir = ROOT / "docs" / "tilemap-review"
    rooms = []
    i = 0
    while i < len(args):
        if args[i] == "--out" and i + 1 < len(args):
            out_dir = Path(args[i + 1]).resolve()
            i += 2
            continue
        rooms.append(args[i])
        i += 1
    manifest = json.loads(MANIFEST.read_text())
    rooms_text = (PROJ / "scripts/content/rooms.luau").read_text()
    blocks = room_layout_check.parse_rooms(rooms_text)
    layouts = {}
    for rid in blocks:
        slug = rid.removeprefix("room.")
        map_path = PROJ / "assets" / "maps" / f"{slug}.tilemap"
        _ts, width, height, _tile_size, _layers = read_tilemap(map_path)
        layouts[rid] = {
            "scene": f"scenes/room_{slug}.scene",
            "map": f"map_{slug}",
            "width": width,
            "height": height,
        }
    tile_images = {
        "tiles_village": Image.open(PROJ / "assets/tiles_village.png").convert("RGBA"),
        "tiles_dungeon": Image.open(PROJ / "assets/tiles_dungeon.png").convert("RGBA"),
    }
    objects = Image.open(PROJ / "assets/objects.png").convert("RGBA")
    wanted = [f"room.{r}" if not r.startswith("room.") else r for r in rooms] or list(layouts)
    for rid in wanted:
        if rid not in layouts:
            print(f"skip unknown room {rid}", file=sys.stderr)
            continue
        out = out_dir / (rid.replace("room.", "") + ".png")
        render_room(rid, layouts[rid], blocks.get(rid, ""), out, manifest, tile_images, objects)
        print(out)


if __name__ == "__main__":
    main()
