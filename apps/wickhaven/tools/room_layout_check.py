#!/usr/bin/env python3
"""Validate Wickhaven room content authored as scene prefab marker instances.

Source of truth:
  - project/assets/maps/*.tilemap      (Ground/Detail/Foreground layers, editor-owned)
  - project/assets/*.tileset           (v2 per-tile collision flags)
  - project/scenes/room_*.scene        (prefab_instance markers; entity placement)
  - project/prefabs/*.lprefab          (marker/entity prefab sources)
  - project/scripts/content/rooms.luau (room metadata only)

The game derives room grids at runtime from tilemap collision flags + `gameplay.Marker`
entities in the active room scene (content/room_markers.luau + content/room_grid.luau). This
tool mirrors that derivation offline by expanding the authored prefab markers, validating
room-local ownership, required fields, doors, critical content, borders, and reachability.

Run after editing room scenes, marker prefabs, maps, or tilesets:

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
PREFABS = PROJ / "prefabs"
SCENES = PROJ / "scenes"
ROOMS = PROJ / "scripts" / "content" / "rooms.luau"
DIALOGUE = PROJ / "scripts" / "content" / "dialogue.luau"

TILE_FLAG_SOLID = 1
TILE_FLAG_WATER = 2
TILE_FLAG_HAZARD = 4

SOLID_CHARS = set("#wtrhx")
FOOTPRINTS_PATH = PROJ / "scripts" / "content" / "room_footprints.luau"
NODE_KIND_PREFAB_INSTANCE = 13
MARKER_TEXT_FIELDS = {
    "kind", "variant", "id", "group", "target", "entry", "flag", "requires_flag", "drop",
}
MARKER_INT_FIELDS = {"tx", "ty", "order"}
MARKER_BOOL_FIELDS = {"locked_key", "hint"}
DIRECTIONS = {"north", "south", "east", "west"}
OPPOSITE = {"north": "south", "south": "north", "east": "west", "west": "east"}
REQUIRED_ROOMS = [
    "room.village", "room.cliff_path", "room.pine_hollow", "room.lighthouse_approach",
    "room.lantern_entrance", "room.lantern_hub", "room.lantern_combat_a", "room.lantern_key_room",
    "room.lantern_combat_b", "room.lantern_item_room", "room.lantern_boss", "room.lantern_ending",
]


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


class Reader:
    def __init__(self, data: bytes, label: str = ""):
        self.data = data
        self.pos = 0
        self.label = label

    def take(self, count: int) -> bytes:
        if count < 0 or self.pos + count > len(self.data):
            raise ValueError(f"{self.label}: truncated data")
        out = self.data[self.pos:self.pos + count]
        self.pos += count
        return out

    def u8(self) -> int:
        return self.take(1)[0]

    def u32(self) -> int:
        return struct.unpack_from("<I", self.take(4))[0]

    def u64(self) -> int:
        return struct.unpack_from("<Q", self.take(8))[0]

    def f32(self) -> float:
        return struct.unpack_from("<f", self.take(4))[0]

    def f64(self) -> float:
        return struct.unpack_from("<d", self.take(8))[0]

    def bool(self) -> bool:
        value = self.u8()
        if value > 1:
            raise ValueError(f"{self.label}: invalid boolean")
        return value != 0

    def string_bytes(self) -> bytes:
        return self.take(self.u32())

    def string(self) -> str:
        return self.string_bytes().decode("utf-8", errors="replace")

    def id(self) -> bytes:
        return self.take(16)

    def transform(self):
        pos = [self.f32() for _ in range(3)]
        rot = [self.f32() for _ in range(3)]
        scale = [self.f32() for _ in range(3)]
        return {"position": pos, "rotation": rot, "scale": scale}

    def value(self):
        tag = self.u8()
        if tag == 0:
            return self.f32()
        if tag == 1:
            return self.f64()
        if tag == 2:
            raw = self.u64()
            return raw - (1 << 64) if raw >= (1 << 63) else raw
        if tag == 3:
            return self.u64()
        if tag == 4:
            return self.bool()
        if tag == 5:
            return self.string_bytes()
        raise ValueError(f"{self.label}: unknown value tag {tag}")

    def components(self):
        result = {}
        for _ in range(self.u32()):
            name = self.string()
            fields = {}
            for _ in range(self.u32()):
                field_name = self.string()
                fields[field_name] = self.value()
            result[name] = {"fields": fields}
        return result

    def behaviors(self):
        result = []
        for _ in range(self.u32()):
            name = self.string()
            params = {self.string(): self.value() for _ in range(self.u32())}
            data = {self.string(): self.value() for _ in range(self.u32())}
            result.append({"name": name, "params": params, "data": data})
        return result

    def node(self, version: int):
        node_id = self.id()
        parent = self.id() if self.u8() else None
        name = self.string()
        kind = self.u8()
        visible = self.bool()
        locked = self.bool() if version >= 4 else False
        transform = self.transform()
        script = self.string() if self.u8() else None
        model_instance = self.id() if self.u8() else None
        tilemap_asset = self.string() if version >= 2 and self.u8() else None
        prefab_asset = self.string() if version >= 5 and self.u8() else None
        level_asset = self.string() if version >= 6 and self.u8() else None
        components = self.components()
        behaviors = self.behaviors() if version >= 3 else []
        return {
            "id": node_id,
            "parent": parent,
            "name": name,
            "kind": kind,
            "visible": visible,
            "locked": locked,
            "transform": transform,
            "script": script,
            "model_instance": model_instance,
            "tilemap_asset": tilemap_asset,
            "prefab_asset": prefab_asset,
            "level_asset": level_asset,
            "components": components,
            "behaviors": behaviors,
        }


def read_scene_bytes(data: bytes, label: str):
    reader = Reader(data, label)
    if reader.take(8) != b"LMSCENE1":
        raise ValueError(f"{label}: bad scene magic")
    version = reader.u32()
    if version != 6:
        raise ValueError(f"{label}: unsupported scene version {version}")
    name = reader.string()
    nodes = [reader.node(version) for _ in range(reader.u32())]
    if reader.u8():
        _ = reader.string()
        for _ in range(6):
            _ = reader.f32()
        _ = reader.bool()
    model_length = reader.u32()
    reader.take(model_length)
    prefab_length = reader.u32()
    prefab_bytes = reader.take(prefab_length)
    if reader.pos != len(data):
        raise ValueError(f"{label}: trailing scene bytes")
    prefab_doc = read_prefab_document(prefab_bytes, label)
    return {"name": name, "nodes": nodes, "prefab_doc": prefab_doc}


def read_prefab_document(data: bytes, label: str):
    reader = Reader(data, label)
    if reader.take(8) != b"LMPFDOC2":
        raise ValueError(f"{label}: bad prefab document magic")
    version = reader.u32()
    if version != 1:
        raise ValueError(f"{label}: unsupported prefab document version {version}")
    instances = {}
    for _ in range(reader.u32()):
        instance_id = reader.id()
        asset_name = reader.string()
        overrides = {}
        for _ in range(reader.u32()):
            local_id = reader.id()
            transform = reader.transform() if reader.u8() else None
            visible = reader.bool() if reader.u8() else None
            removed = reader.bool()
            components = {}
            for _ in range(reader.u32()):
                comp_name = reader.string()
                comp_removed = reader.bool()
                fields = {}
                for _ in range(reader.u32()):
                    field_name = reader.string()
                    fields[field_name] = reader.value()
                components[comp_name] = {"removed": comp_removed, "fields": fields}
            behaviors = {}
            for _ in range(reader.u32()):
                behavior_name = reader.string()
                behavior_removed = reader.bool()
                params = {reader.string(): reader.value() for _ in range(reader.u32())}
                behaviors[behavior_name] = {"removed": behavior_removed, "params": params}
            overrides[local_id] = {
                "transform": transform,
                "visible": visible,
                "removed": removed,
                "components": components,
                "behaviors": behaviors,
            }
        additions = reader.u32()
        if additions != 0:
            raise ValueError(f"{label}: prefab additions are not supported by the validator")
        instances[instance_id] = {"asset_name": asset_name, "overrides": overrides}
    if reader.pos != len(data):
        raise ValueError(f"{label}: trailing prefab document bytes")
    return instances


def read_prefab_source(asset_name: str):
    path = PREFABS / f"{asset_name}.lprefab"
    if not path.exists():
        raise ValueError(f"missing marker prefab asset {asset_name} ({path.name})")
    reader = Reader(path.read_bytes(), path.name)
    if reader.take(9) != b"LMPREFAB1":
        raise ValueError(f"{path.name}: bad prefab magic")
    version = reader.u32()
    if version != 1:
        raise ValueError(f"{path.name}: unsupported prefab version {version}")
    name = reader.string()
    _description = reader.string()
    for _ in range(4):
        _ = reader.f32()
    doc_len = reader.u32()
    doc = read_scene_bytes(reader.take(doc_len), path.name)
    if reader.pos != len(reader.data):
        raise ValueError(f"{path.name}: trailing prefab bytes")
    if name != asset_name:
        raise ValueError(f"{path.name}: prefab name '{name}' does not match '{asset_name}'")
    return doc


_PREFAB_CACHE: dict[str, dict] = {}


def load_prefab_marker(asset_name: str):
    if asset_name in _PREFAB_CACHE:
        return _PREFAB_CACHE[asset_name]
    doc = read_prefab_source(asset_name)
    roots = [n for n in doc["nodes"] if n["parent"] is None]
    if len(roots) != 1:
        raise ValueError(f"prefab {asset_name}: expected one root node, found {len(roots)}")
    root = roots[0]
    if root["kind"] != 7:  # sprite
        raise ValueError(f"prefab {asset_name}: marker root must be a sprite node")
    if "render.Sprite" not in root["components"]:
        raise ValueError(f"prefab {asset_name}: marker root is missing render.Sprite")
    marker = root["components"].get("gameplay.Marker")
    if marker is None:
        raise ValueError(f"prefab {asset_name}: prefab is not a room marker (missing gameplay.Marker)")
    defaults = normalize_marker_fields(marker["fields"])
    _PREFAB_CACHE[asset_name] = {"doc": doc, "root": root, "defaults": defaults}
    return _PREFAB_CACHE[asset_name]


def text_value(value) -> str:
    if isinstance(value, (bytes, bytearray)):
        return bytes(value).split(b"\0", 1)[0].decode("utf-8", errors="replace")
    if isinstance(value, str):
        return value
    return ""


def normalize_marker_fields(fields: dict, fill_defaults: bool = True):
    out = {}
    for key in MARKER_TEXT_FIELDS:
        if key in fields:
            out[key] = text_value(fields[key])
        elif fill_defaults:
            out[key] = ""
    for key in MARKER_INT_FIELDS:
        if key in fields:
            value = fields[key]
            out[key] = int(value) if isinstance(value, (int, float)) else 0
        elif fill_defaults:
            out[key] = 0
    for key in MARKER_BOOL_FIELDS:
        if key in fields:
            out[key] = bool(fields[key])
        elif fill_defaults:
            out[key] = False
    return out


def load_room_markers(rid: str):
    slug = rid.removeprefix("room.")
    path = SCENES / f"room_{slug}.scene"
    if not path.exists():
        raise ValueError(f"{rid}: missing room scene {path.name}")
    doc = read_scene_bytes(path.read_bytes(), path.name)
    markers = []
    for node in doc["nodes"]:
        if node["kind"] != NODE_KIND_PREFAB_INSTANCE:
            continue
        if node["parent"] is not None:
            raise ValueError(
                f"{rid}: marker prefab '{node['name']}' must be a room-local root instance"
            )
        asset_name = node["prefab_asset"]
        if not asset_name:
            raise ValueError(f"{rid}: prefab instance '{node['name']}' has no prefab asset")
        prefab = load_prefab_marker(asset_name)
        root = prefab["root"]
        instance = doc["prefab_doc"].get(node["id"])
        fields = dict(prefab["defaults"])
        if instance is not None:
            if instance["asset_name"] != asset_name:
                raise ValueError(
                    f"{rid}: prefab instance '{node['name']}' asset name mismatches document"
                )
            for local_id, override in instance["overrides"].items():
                if local_id != root["id"]:
                    raise ValueError(
                        f"{rid}: prefab '{node['name']}' has an override for unknown local node"
                    )
                if override["removed"]:
                    raise ValueError(f"{rid}: marker '{node['name']}' root cannot be removed")
                marker_override = override["components"].get("gameplay.Marker")
                if marker_override is not None:
                    if marker_override["removed"]:
                        raise ValueError(f"{rid}: marker '{node['name']}' is missing gameplay.Marker")
                    fields.update(normalize_marker_fields(marker_override["fields"], fill_defaults=False))
        root_local = root["transform"]["position"]
        pos = node["transform"]["position"]
        marker = dict(fields)
        marker["x"] = pos[0] + root_local[0]
        marker["y"] = pos[1] + root_local[1]
        marker["_scene"] = path.name
        marker["_node_id"] = node["id"]
        marker["_node_name"] = node["name"]
        marker["_prefab"] = asset_name
        markers.append(marker)
    return markers


def parse_rooms(text: str):
    rooms = {}
    for match in re.finditer(r'\n  \["(room\.[a-z_]+)"\] = \{(.*?)\n  \},', text, re.S):
        rid, body = match.groups()
        rooms[rid] = body
    return rooms


def parse_simple_items(block: str, name: str):
    match = re.search(rf"\n    {name} = \{{(.*?)\n    \}},", block, re.S)
    if not match:
        return []
    body = match.group(1)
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


def markers_to_content(rid: str, markers: list[dict]):
    content = {
        "spawn": None, "doors": [], "npcs": [], "signs": [], "enemies": [], "chests": [],
        "pickups": [], "save_points": [], "racks": [], "hazards": [], "props": [],
        "breakables": [], "cracks": [], "secret_walls": [], "braziers": [], "boss": None,
    }
    secret_walls: dict[str, dict] = {}
    required_text = {
        "spawn": (),
        "door": ("id", "variant", "target", "entry"),
        "npc": ("id",),
        "sign": ("id",),
        "enemy": ("variant",),
        "chest": ("id", "variant"),
        "pickup": ("id", "variant"),
        "save_point": ("id",),
        "rack": ("id",),
        "hazard": ("id",),
        "prop": ("variant",),
        "breakable": ("id", "variant", "drop"),
        "crack": ("flag",),
        "secret_wall": ("flag",),
        "brazier": ("id",),
        "boss": ("id",),
    }
    for marker in markers:
        kind = marker["kind"]
        x, y = marker["x"], marker["y"]
        if kind not in required_text:
            raise ValueError(f"{rid}: marker '{marker['_node_name']}' has unknown kind {kind!r}")
        for field in required_text[kind]:
            if not marker[field]:
                raise ValueError(
                    f"{rid}: {kind} marker '{marker['_node_name']}' is missing required field {field!r}"
                )
        if kind == "spawn":
            if content["spawn"] is not None:
                raise ValueError(f"{rid}: multiple spawn markers")
            content["spawn"] = {"x": x, "y": y}
        elif kind == "door":
            if marker["variant"] not in DIRECTIONS:
                raise ValueError(f"{rid}: door {marker['id']} has invalid direction {marker['variant']!r}")
            door = {"id": marker["id"], "dir": marker["variant"], "to": marker["target"], "entry": marker["entry"]}
            if marker["requires_flag"]:
                door["requires_flag"] = marker["requires_flag"]
            if marker["locked_key"]:
                door["locked_key"] = True
            content["doors"].append(door)
        elif kind == "npc":
            content["npcs"].append({"id": marker["id"], "x": x, "y": y})
        elif kind == "sign":
            content["signs"].append({"id": marker["id"], "x": x, "y": y})
        elif kind == "enemy":
            content["enemies"].append({"kind": marker["variant"], "x": x, "y": y})
        elif kind == "chest":
            content["chests"].append({"id": marker["id"], "gives": marker["variant"], "x": x, "y": y})
        elif kind == "pickup":
            pickup = {"id": marker["id"], "kind": marker["variant"], "x": x, "y": y}
            if marker["requires_flag"]:
                pickup["requires_flag"] = marker["requires_flag"]
            content["pickups"].append(pickup)
        elif kind == "save_point":
            content["save_points"].append({"id": marker["id"], "x": x, "y": y})
        elif kind == "rack":
            content["racks"].append({"id": marker["id"], "x": x, "y": y})
        elif kind == "hazard":
            content["hazards"].append({"id": marker["id"], "x": x, "y": y})
        elif kind == "prop":
            content["props"].append({"kind": marker["variant"], "x": x, "y": y})
        elif kind == "breakable":
            content["breakables"].append({
                "id": marker["id"], "kind": marker["variant"], "x": x, "y": y, "drop": marker["drop"],
            })
        elif kind == "crack":
            if not (0 <= marker["tx"] or 0 <= marker["ty"]):
                pass
            content["cracks"].append({
                "group": marker["group"], "flag": marker["flag"], "tx": marker["tx"], "ty": marker["ty"],
                "x": x, "y": y, "hint": marker["hint"],
            })
        elif kind == "secret_wall":
            wall = secret_walls.get(marker["flag"])
            if wall is None:
                wall = {"flag": marker["flag"], "cells": []}
                secret_walls[marker["flag"]] = wall
                content["secret_walls"].append(wall)
            wall["cells"].append({"x": marker["tx"], "y": marker["ty"]})
        elif kind == "brazier":
            content["braziers"].append({"id": marker["id"], "x": x, "y": y, "flag": marker["flag"]})
        elif kind == "boss":
            if content["boss"] is not None:
                raise ValueError(f"{rid}: multiple boss markers")
            content["boss"] = {"id": marker["id"], "x": x, "y": y}
    return content


def load_room_content(rid: str):
    return markers_to_content(rid, load_room_markers(rid))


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
            if tid > len(tile_flags):
                raise ValueError(f"{path.name}: invalid Ground tile id {tid} at ({x},{row})")
            flags = tile_flags[tid - 1] if 0 < tid <= len(tile_flags) else 0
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


def derive_room(rid: str, content: dict):
    slug = rid.removeprefix("room.")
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

    for crack in content["cracks"]:
        set_cell(int(crack["tx"]), int(crack["ty"]), "c")
    for wall in content["secret_walls"]:
        for cell in wall["cells"]:
            set_cell(int(cell["x"]), int(cell["y"]), "s")
    for hazard in content["hazards"]:
        set_cell(int(hazard["x"]), height - 1 - int(hazard["y"]), "v")
    for br in content["breakables"]:
        ch = "b" if br.get("kind") == "bush" else "o"
        set_cell(int(br["x"]), height - 1 - int(br["y"]), ch)
    for prop in content["props"]:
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

    expected_open = set()
    for door in content["doors"]:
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

    return width, height, ["".join(r) for r in rows], slug, f"map_{slug}"


def check_reachability(rid: str, content: dict, width: int, height: int, rows: list[str]):
    spawn = content.get("spawn")
    doors = content["doors"]
    if spawn:
        sx = int(spawn["x"])
        sy = height - 1 - int(spawn["y"])
    elif doors:
        d = doors[0]["dir"]
        mx, my = width // 2, height // 2
        sx, sy = {
            "north": (mx, 1), "south": (mx, height - 3),
            "west": (2, my - 1), "east": (width - 3, my - 1),
        }[d]
    else:
        sx, sy = width // 2, height // 2
    if not (0 <= sx < width and 0 <= sy < height):
        raise ValueError(f"{rid}: start position outside map")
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
        items = content[field]
        if items is None:
            continue
        if isinstance(items, dict):
            items = [items]
        for item in items:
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


def dialogue_ids():
    text = DIALOGUE.read_text()

    def section(name: str):
        match = re.search(rf"\n  {name} = \{{(.*?)\n  \}},", text, re.S)
        if not match:
            return set()
        return set(re.findall(r"^    ([a-z_]+) = \{", match.group(1), re.M))

    return section("npcs"), section("signs")


def validate_ownership_and_duplicates(rooms: dict, contents: dict):
    # Check all scene files: marker prefab instances are only allowed in room scenes, and
    # scene/prefab node ownership is explicit (no stray marker prefab instances elsewhere).
    room_scene_paths = {f"room_{rid.removeprefix('room.')}.scene" for rid in rooms}
    seen_ids = set()
    for path in sorted(SCENES.glob("*.scene")):
        doc = read_scene_bytes(path.read_bytes(), path.name)
        scene_node_ids = set()
        for node in doc["nodes"]:
            if node["id"] in scene_node_ids:
                raise ValueError(f"{path.name}: duplicate node id")
            scene_node_ids.add(node["id"])
            if node["id"] in seen_ids:
                raise ValueError(f"{path.name}: node id collides with another scene")
            if node["kind"] == NODE_KIND_PREFAB_INSTANCE and path.name not in room_scene_paths:
                raise ValueError(
                    f"{path.name}: marker prefab '{node['name']}' is owned by a non-room scene"
                )
            if node["kind"] == NODE_KIND_PREFAB_INSTANCE and path.name in room_scene_paths:
                if node["parent"] is not None:
                    raise ValueError(f"{path.name}: marker prefab '{node['name']}' must be room-local root")
        seen_ids.update(scene_node_ids)

    # Per-room duplicate ids and names.
    for rid, content in contents.items():
        breakables_seen = set()
        local_ids = set()
        for field in ("doors", "npcs", "signs", "chests", "pickups", "save_points", "racks", "hazards", "braziers"):
            for item in content[field]:
                item_id = item.get("id")
                if item_id in local_ids:
                    raise ValueError(f"{rid}: duplicate marker id {item_id!r} in {field}")
                local_ids.add(item_id)
        for br in content["breakables"]:
            if br["id"] in breakables_seen:
                raise ValueError(f"duplicate breakable id {br['id']}")
            breakables_seen.add(br["id"])
            if br["id"] in local_ids:
                raise ValueError(f"{rid}: duplicate marker id {br['id']!r}")
            local_ids.add(br["id"])
        if content["boss"] and content["boss"]["id"] in local_ids:
            raise ValueError(f"{rid}: duplicate marker id {content['boss']['id']!r}")
        names = [m["_node_name"] for m in load_room_markers(rid)]
        if len(names) != len(set(names)):
            raise ValueError(f"{rid}: duplicate marker instance names")


def validate_room(rid: str, content: dict):
    width, height, rows, slug, map_name = derive_room(rid, content)
    check_reachability(rid, content, width, height, rows)
    for markers_key in ("props", "breakables", "cracks", "secret_walls", "braziers", "enemies", "pickups"):
        _ = markers_key
    return width, height, rows, slug, map_name


def derive_all():
    rooms_text = ROOMS.read_text()
    rooms = parse_rooms(rooms_text)
    if not rooms:
        raise ValueError("no rooms parsed from rooms.luau")
    ordered = sorted(rooms.items(), key=lambda kv: rooms_text.find(f'["{kv[0]}"]'))
    contents = {}
    markers_by_room = {}
    for rid, _block in ordered:
        markers = load_room_markers(rid)
        markers_by_room[rid] = markers
        contents[rid] = markers_to_content(rid, markers)
    validate_ownership_and_duplicates(rooms, contents)

    entries = []
    npc_ids, sign_ids = dialogue_ids()
    breakable_seen = set()
    for rid, block in ordered:
        content = contents[rid]
        width, height, rows, slug, map_name = derive_room(rid, content)
        check_reachability(rid, content, width, height, rows)
        for npc in content["npcs"]:
            if npc_ids and npc["id"] not in npc_ids:
                raise ValueError(f"{rid}: missing npc dialogue {npc['id']}")
        for sign in content["signs"]:
            if sign_ids and sign["id"] not in sign_ids:
                raise ValueError(f"{rid}: missing sign dialogue {sign['id']}")
        for br in content["breakables"]:
            if br["id"] in breakable_seen:
                raise ValueError(f"duplicate breakable id {br['id']}")
            breakable_seen.add(br["id"])
        entries.append((rid, slug, map_name, width, height, rows))

    # Doors: targets, reciprocity, and reachability graph.
    for rid, block in ordered:
        for door in contents[rid]["doors"]:
            target = door["to"]
            if target not in contents:
                raise ValueError(f"{rid}: door target missing {rid} -> {target}")
            paired = None
            for back in contents[target]["doors"]:
                if back["id"] == door["entry"]:
                    paired = back
                    break
            if paired is None:
                raise ValueError(f"{rid}: missing return door {rid}.{door['id']} -> {target}.{door['entry']}")
            if paired["to"] != rid:
                raise ValueError(f"{rid}: asymmetric door {rid}.{door['id']} -> {target}.{door['entry']}")
            if OPPOSITE[door["dir"]] != paired["dir"]:
                raise ValueError(f"{rid}: non-opposite door directions {rid}.{door['id']}")
    visited = {"room.village"}
    queue = deque(["room.village"])
    while queue:
        rid = queue.popleft()
        for door in contents[rid]["doors"]:
            if door["to"] in contents and door["to"] not in visited:
                visited.add(door["to"])
                queue.append(door["to"])
    for rid in REQUIRED_ROOMS:
        if rid not in contents:
            raise ValueError(f"missing room {rid}")
        if rid not in visited:
            raise ValueError(f"unreachable room {rid}")

    # Critical content parity with the living-slice acceptance checks.
    if not contents["room.lantern_key_room"]["chests"]:
        raise ValueError("missing key chest")
    if not contents["room.lantern_item_room"]["chests"]:
        raise ValueError("missing flare chest")
    if contents["room.lantern_boss"]["boss"] is None:
        raise ValueError("missing boss")
    if not any(p["kind"] == "everflame" for p in contents["room.lantern_boss"]["pickups"]):
        raise ValueError("missing everflame pickup")
    if "ending = true" not in rooms["room.lantern_ending"]:
        raise ValueError("missing ending room")
    heart_containers = sum(1 for rid in contents for p in contents[rid]["pickups"] if p["kind"] == "tideheart")
    if heart_containers != 1:
        raise ValueError(f"expected exactly one heart container, found {heart_containers}")
    if len(contents["room.lantern_item_room"]["cracks"]) < 2:
        raise ValueError("missing cracked wall in item room")
    if "brazier_reward" not in rooms["room.lantern_item_room"]:
        raise ValueError("missing brazier secret reward")
    if len(contents["room.lantern_item_room"]["braziers"]) < 4:
        raise ValueError("missing item room braziers")
    if len(contents["room.village"]["npcs"]) != 4:
        raise ValueError("expected 4 village NPCs")
    enemy_kinds = {e["kind"] for rid in contents for e in contents[rid]["enemies"]}
    if enemy_kinds != {"crawler", "wisp"}:
        raise ValueError(f"enemy archetypes must be exactly crawler and wisp, found {sorted(enemy_kinds)}")
    for rid, content in contents.items():
        for hazard in content["hazards"]:
            if not hazard.get("id"):
                raise ValueError(f"{rid}: hazard without id")
    return entries


def main(argv: list[str] | None = None) -> int:
    _ = argv
    try:
        entries = derive_all()
    except ValueError as err:
        print(f"room layout check failed: {err}", file=sys.stderr)
        return 1
    print(f"room maps + tileset flags + scene marker content validated ({len(entries)} rooms)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
