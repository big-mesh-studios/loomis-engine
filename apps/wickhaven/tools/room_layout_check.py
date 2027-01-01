#!/usr/bin/env python3
"""Validate Wickhaven room collision derivation from authored tilemaps + room content.

Source of truth:
  - project/assets/maps/*.tilemap      (Ground/Detail/Foreground layers, editor-owned)
  - project/assets/*.tileset           (v2 per-tile collision flags)
  - project/scripts/content/rooms.luau (room graph, props, doors, interactables)

The game derives the same grid at runtime in Luau (`content/room_grid.luau`) using the engine
tilemap API (`loomis.tilemap_info` + `loomis.tilemap_collision`). This tool mirrors that
derivation offline to fail fast on map/entity mistakes: unknown tile IDs, border openings that
do not match doors, solid content cells, and unreachable interactables.

Run after editing maps, tilesets, or rooms.luau:

    python3 apps/wickhaven/tools/room_layout_check.py
"""
from __future__ import annotations

import re
import struct
import sys
from collections import deque
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
PROJ = ROOT / "apps" / "wickhaven" / "project"
MAPS = PROJ / "assets" / "maps"
ASSETS = PROJ / "assets"
ROOMS = PROJ / "scripts" / "content" / "rooms.luau"

TILE_FLAG_SOLID = 1
TILE_FLAG_WATER = 2
TILE_FLAG_HAZARD = 4

SOLID_CHARS = set("#wtrhx")
FOOTPRINTS_PATH = PROJ / "scripts" / "content" / "room_footprints.luau"


def load_footprints():
    text = FOOTPRINTS_PATH.read_text()

    def string_list(name):
        match = re.search(rf"{name} = \{{(.*?)\}}", text, re.S)
        if not match:
            raise ValueError(f"room_footprints.luau: missing {name}")
        return set(re.findall(r'"([^"]+)"', match.group(1)))

    def number(name):
        match = re.search(rf"{name} = (\d+)", text)
        if not match:
            raise ValueError(f"room_footprints.luau: missing {name}")
        return int(match.group(1))

    return {
        "tree_kinds": string_list("tree_kinds"),
        "house_kinds": string_list("house_kinds"),
        "solid_prop_kinds": string_list("solid_prop_kinds"),
        "decorative_prop_kinds": string_list("decorative_prop_kinds"),
        "house_width": number("house_width"),
        "house_height": number("house_height"),
        "house_anchor_offset_x": number("house_anchor_offset_x"),
    }


FOOTPRINTS = load_footprints()
TREE_KINDS = FOOTPRINTS["tree_kinds"]
HOUSE_KINDS = FOOTPRINTS["house_kinds"]
SOLID_PROP_KINDS = FOOTPRINTS["solid_prop_kinds"]
DECORATIVE_PROP_KINDS = FOOTPRINTS["decorative_prop_kinds"]


def read_tilemap(path: Path):
    data = path.read_bytes()
    if not data.startswith(b"LTMAP001"):
        raise ValueError(f"not a tilemap: {path}")
    offset = 8
    (version,) = struct.unpack_from("<I", data, offset)
    offset += 4
    if version != 1:
        raise ValueError(f"unsupported tilemap version {version} in {path}")
    (ts_len,) = struct.unpack_from("<I", data, offset)
    offset += 4
    tileset = data[offset:offset + ts_len].decode()
    offset += ts_len
    width, height = struct.unpack_from("<II", data, offset)
    offset += 8
    (tile_size,) = struct.unpack_from("<f", data, offset)
    offset += 4
    (layer_count,) = struct.unpack_from("<I", data, offset)
    offset += 4
    layers = {}
    for _ in range(layer_count):
        kind = data[offset]
        offset += 1
        (name_len,) = struct.unpack_from("<I", data, offset)
        offset += 4
        name = data[offset:offset + name_len].decode()
        offset += name_len
        visible, locked = data[offset], data[offset + 1]
        offset += 2
        if kind != 0:
            raise ValueError(f"unsupported non-plain layer {name!r} in {path}")
        tiles = list(struct.unpack_from(f"<{width * height}I", data, offset))
        offset += 4 * width * height
        layers[name] = {"visible": bool(visible), "locked": bool(locked), "tiles": tiles}
    return tileset, width, height, tile_size, layers


def read_tileset_flags(path: Path):
    data = path.read_bytes()
    if not data.startswith(b"LSTILES1"):
        raise ValueError(f"not a tileset: {path}")
    offset = 8
    (version,) = struct.unpack_from("<I", data, offset)
    offset += 4
    if version != 2:
        raise ValueError(f"tileset {path.name}: expected format v2 with tile collision flags, found v{version}")
    (tex_len,) = struct.unpack_from("<I", data, offset)
    offset += 4 + tex_len
    aw, ah, tw, th, margin, spacing = struct.unpack_from("<6I", data, offset)
    offset += 24
    (auto_count,) = struct.unpack_from("<I", data, offset)
    offset += 4
    for _ in range(auto_count):
        (name_len,) = struct.unpack_from("<I", data, offset)
        offset += 4 + name_len + 64
    cols = (aw - 2 * margin + spacing) // (tw + spacing)
    rows = (ah - 2 * margin + spacing) // (th + spacing)
    count = cols * rows
    flags = list(data[offset:offset + count])
    if len(flags) != count:
        raise ValueError(f"tileset {path.name}: truncated tile collision flags")
    return flags


def parse_rooms(text: str):
    rooms = {}
    for match in re.finditer(r'\n  \["(room\.[a-z_]+)"\] = \{(.*?)\n  \},', text, re.S):
        rid, body = match.groups()
        rooms[rid] = body
    return rooms


def parse_field_block(block: str, name: str) -> str:
    match = re.search(rf"\n    {name} = \{{(.*?)\n    \}},", block, re.S)
    return match.group(1) if match else ""


def parse_simple_items(block: str, name: str):
    body = parse_field_block(block, name)
    items = []
    for raw in re.findall(r"\{ ([^{}]*) \}", body):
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


def parse_secret_walls(block: str):
    body = parse_field_block(block, "secret_walls")
    walls = []
    for line in body.splitlines():
        if "flag =" not in line or "cells =" not in line:
            continue
        flag_match = re.search(r'flag = "([^"]+)"', line)
        cells = [(int(x), int(y)) for x, y in re.findall(r"\{ x = (\d+), y = (\d+) \}", line)]
        if flag_match and cells:
            walls.append({"flag": flag_match.group(1), "cells": cells})
    return walls


def terrain_rows(tileset: str, width: int, height: int, ground: list[int], path: Path):
    tileset_path = ASSETS / f"{tileset}.tileset"
    if not tileset_path.exists():
        raise ValueError(f"{path.name}: missing tileset asset {tileset_path.name}")
    tile_flags = read_tileset_flags(tileset_path)
    rows = []
    for row in range(height):
        tile_y = height - 1 - row
        chars = []
        for x in range(width):
            tid = ground[tile_y * width + x]
            flags = tile_flags[tid - 1] if 0 < tid <= len(tile_flags) else 0
            if tid > len(tile_flags):
                raise ValueError(f"{path.name}: invalid Ground tile id {tid} at ({x},{row})")
            if flags & TILE_FLAG_WATER:
                chars.append("w")
            elif flags & TILE_FLAG_SOLID:
                chars.append("#")
            elif flags & TILE_FLAG_HAZARD:
                chars.append("v")
            else:
                chars.append(".")
        rows.append(chars)
    return rows


def derive_room(rid: str, block: str):
    slug = rid.removeprefix("room.")
    map_name = f"map_{slug}"
    map_path = MAPS / f"{slug}.tilemap"
    if not map_path.exists():
        raise ValueError(f"{rid}: missing tilemap {map_path}")
    tileset, width, height, _tile_size, layers = read_tilemap(map_path)
    if "Ground" not in layers:
        raise ValueError(f"{map_path.name}: missing Ground layer")
    rows = terrain_rows(tileset, width, height, layers["Ground"]["tiles"], map_path)

    def set_cell(cx: int, cy: int, ch: str):
        if 0 <= cx < width and 0 <= cy < height:
            rows[cy][cx] = ch

    for crack in parse_simple_items(block, "cracks"):
        set_cell(int(crack["tx"]), int(crack["ty"]), "c")
    for wall in parse_secret_walls(block):
        for cx, cy in wall["cells"]:
            set_cell(cx, cy, "s")
    for hazard in parse_simple_items(block, "hazards"):
        set_cell(int(hazard["x"]), height - 1 - int(hazard["y"]), "v")
    for br in parse_simple_items(block, "breakables"):
        ch = "b" if br.get("kind") == "bush" else "o"
        set_cell(int(br["x"]), height - 1 - int(br["y"]), ch)
    for prop in parse_simple_items(block, "props"):
        kind = prop.get("kind")
        px = int(prop["x"])
        py = height - 1 - int(prop["y"])
        if kind in TREE_KINDS:
            set_cell(px, py, "t")
        elif kind == "rock_brown":
            set_cell(px, py, "r")
        elif kind in HOUSE_KINDS:
            x0 = int(prop["x"]) - FOOTPRINTS["house_anchor_offset_x"]
            y0 = height - FOOTPRINTS["house_height"] - int(prop["y"])
            for cy in range(y0, y0 + FOOTPRINTS["house_height"]):
                for cx in range(x0, x0 + FOOTPRINTS["house_width"]):
                    set_cell(cx, cy, "h")
        elif kind in SOLID_PROP_KINDS:
            set_cell(px, py, "x")
        elif kind not in DECORATIVE_PROP_KINDS:
            raise ValueError(f"{rid}: unclassified prop kind {kind!r}; add its collision footprint")

    def border_cells(direction: str):
        mx, my = width // 2, height // 2
        if direction == "north":
            return [(mx - 1, 0), (mx, 0)]
        if direction == "south":
            return [(mx - 1, height - 1), (mx, height - 1)]
        if direction == "west":
            return [(0, my - 1), (0, my)]
        return [(width - 1, my - 1), (width - 1, my)]

    doors = parse_simple_items(block, "doors")
    expected_open = set()
    for door in doors:
        expected_open.update(border_cells(door["dir"]))
    actual_open = set()
    for x in range(width):
        for y in (0, height - 1):
            if rows[y][x] not in SOLID_CHARS:
                actual_open.add((x, y))
    for y in range(1, height - 1):
        for x in (0, width - 1):
            if rows[y][x] not in SOLID_CHARS:
                actual_open.add((x, y))
    if actual_open != expected_open:
        missing = sorted(expected_open - actual_open)
        extra = sorted(actual_open - expected_open)
        raise ValueError(f"{rid}: border openings do not match doors (missing {missing}, extra {extra})")

    return width, height, ["".join(r) for r in rows], slug, map_name


def check_reachability(rid: str, block: str, width: int, height: int, rows: list[str]):
    spawn = re.search(r"spawn = \{ x = ([\d.]+), y = ([\d.]+) \}", block)
    doors = parse_simple_items(block, "doors")
    if spawn:
        sx = int(float(spawn.group(1)))
        sy = height - 1 - int(float(spawn.group(2)))
    elif doors:
        d = doors[0]["dir"]
        mx, my = width // 2, height // 2
        sx, sy = {
            "north": (mx, 1), "south": (mx, height - 3),
            "west": (2, my - 1), "east": (width - 3, my - 1),
        }[d]
    else:
        sx, sy = width // 2, height // 2
    if rows[sy][sx] in SOLID_CHARS:
        raise ValueError(f"{rid}: start cell ({sx},{sy}) is solid")
    seen = {(sx, sy)}
    queue = deque([(sx, sy)])
    while queue:
        x, y = queue.popleft()
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            nx, ny = x + dx, y + dy
            if 0 <= nx < width and 0 <= ny < height and (nx, ny) not in seen:
                if rows[ny][nx] in SOLID_CHARS:
                    continue
                seen.add((nx, ny))
                queue.append((nx, ny))
    labels = [
        ("npcs", "id"), ("signs", "id"), ("chests", "id"), ("pickups", "id"),
        ("save_points", "id"), ("racks", "id"), ("hazards", "id"), ("braziers", "id"),
        ("breakables", "id"), ("enemies", "kind"), ("boss", "id"),
    ]
    for field, key in labels:
        for item in parse_simple_items(block, field):
            if "x" not in item or "y" not in item:
                continue
            cx = int(item["x"])
            cy = height - 1 - int(item["y"])
            if not (0 <= cx < width and 0 <= cy < height):
                raise ValueError(f"{rid}: {field} {item.get(key)} outside map at ({cx},{cy})")
            if rows[cy][cx] in SOLID_CHARS:
                raise ValueError(f"{rid}: {field} {item.get(key)} on solid cell ({cx},{cy})")
            if (cx, cy) not in seen:
                raise ValueError(f"{rid}: {field} {item.get(key)} unreachable at ({cx},{cy})")


def derive_all():
    rooms_text = ROOMS.read_text()
    rooms = parse_rooms(rooms_text)
    if not rooms:
        raise ValueError("no rooms parsed from rooms.luau")
    ordered = sorted(rooms.items(), key=lambda kv: rooms_text.index(f'["{kv[0]}"]'))
    entries = []
    for rid, block in ordered:
        width, height, rows, slug, map_name = derive_room(rid, block)
        check_reachability(rid, block, width, height, rows)
        entries.append((rid, slug, map_name, width, height, rows))
    return entries


def main(argv: list[str] | None = None) -> int:
    _ = argv
    try:
        entries = derive_all()
    except ValueError as err:
        print(f"room layout check failed: {err}", file=sys.stderr)
        return 1
    print(f"room maps + tileset flags + room content validated ({len(entries)} rooms)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
