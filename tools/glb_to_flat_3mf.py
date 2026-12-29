#!/usr/bin/env python3
"""Bake a single-mesh textured GLB into Loomis' flat-colour 3MF format.

Loomis' glTF loader does not sample base-colour textures yet, so this converter reads the
embedded base-colour image, samples it at each triangle centroid, quantises the mesh to a
small palette, and writes a 3MF whose per-triangle colours the existing importer supports.

Coordinates are converted from glTF Y-up metres to the Z-up millimetre 3MF convention that
Loomis converts back to the original glTF axes.
"""
from __future__ import annotations

import argparse
import io
import json
import struct
import zipfile
from pathlib import Path

from PIL import Image


def read_glb(path: Path):
    data = path.read_bytes()
    magic, _version, length = struct.unpack_from("<4sII", data, 0)
    if magic != b"glTF":
        raise ValueError("not a binary GLB")
    offset = 12
    json_doc = None
    binary = b""
    while offset < length:
        size, kind = struct.unpack_from("<II", data, offset)
        offset += 8
        chunk = data[offset : offset + size]
        offset += size
        if kind == 0x4E4F534A:
            json_doc = json.loads(chunk)
        elif kind == 0x004E4942:
            binary = chunk
    if json_doc is None or not binary:
        raise ValueError("GLB missing JSON or BIN chunk")
    return json_doc, binary


def read_accessor(doc, binary, index: int):
    acc = doc["accessors"][index]
    view = doc["bufferViews"][acc["bufferView"]]
    start = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
    count = acc["count"]
    components = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}[acc["type"]]
    fmt = {5126: "f", 5125: "I", 5123: "H", 5121: "B"}[acc["componentType"]]
    size = struct.calcsize("<" + fmt)
    stride = view.get("byteStride", components * size)
    values = []
    for i in range(count):
        base = start + i * stride
        values.append(struct.unpack_from("<" + fmt * components, binary, base))
    return values


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--colors", type=int, default=64)
    parser.add_argument("--title", default=None)
    args = parser.parse_args()

    doc, binary = read_glb(args.input)
    primitive = doc["meshes"][0]["primitives"][0]
    positions = read_accessor(doc, binary, primitive["attributes"]["POSITION"])
    uvs = read_accessor(doc, binary, primitive["attributes"]["TEXCOORD_0"])
    indices = [v[0] for v in read_accessor(doc, binary, primitive["indices"])]

    material = doc["materials"][primitive["material"]]
    pbr = material["pbrMetallicRoughness"]
    texture_index = pbr["baseColorTexture"]["index"]
    image_index = doc["textures"][texture_index]["source"]
    image_view = doc["images"][image_index]["bufferView"]
    view = doc["bufferViews"][image_view]
    image_bytes = binary[view.get("byteOffset", 0) : view.get("byteOffset", 0) + view["byteLength"]]
    image = Image.open(io.BytesIO(image_bytes)).convert("RGB")
    width, height = image.size
    factor = pbr.get("baseColorFactor", [1, 1, 1, 1])

    triangles = []
    raw_colors = []
    for t in range(0, len(indices), 3):
        a, b, c = indices[t : t + 3]
        u = (uvs[a][0] + uvs[b][0] + uvs[c][0]) / 3.0
        v = (uvs[a][1] + uvs[b][1] + uvs[c][1]) / 3.0
        u = u % 1.0 if not (0.0 <= u <= 1.0) else u
        v = v % 1.0 if not (0.0 <= v <= 1.0) else v
        px = min(width - 1, max(0, int(u * width)))
        py = min(height - 1, max(0, int(v * height)))
        r, g, b_ = image.getpixel((px, py))
        raw_colors.append((round(r * factor[0]), round(g * factor[1]), round(b_ * factor[2])))
        triangles.append((a, b, c))

    strip = Image.new("RGB", (len(raw_colors), 1))
    for i, color in enumerate(raw_colors):
        strip.putpixel((i, 0), color)
    quant = strip.quantize(colors=args.colors, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE)
    palette_flat = quant.getpalette()[: args.colors * 3]
    palette = [tuple(palette_flat[i : i + 3]) for i in range(0, len(palette_flat), 3)]
    color_index = list(quant.getdata())

    title = args.title or args.output.stem
    lines = [
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" xmlns:m="http://schemas.microsoft.com/3dmanufacturing/material/2015/02">',
        f'  <metadata name="Title">{title}</metadata>',
        '  <metadata name="Application">glb_to_flat_3mf.py</metadata>',
        '  <resources>',
        '    <m:colorgroup id="1">',
    ]
    for r, g, b_ in palette:
        lines.append(f'      <m:color color="#{r:02X}{g:02X}{b_:02X}FF" />')
    lines += ['    </m:colorgroup>', '    <object id="2" type="model" pid="1" pindex="0">', '      <mesh>', '        <vertices>']
    for x, y, z in positions:
        # glTF Y-up metres -> 3MF Z-up millimetres (Loomis converts this back to glTF axes).
        lines.append(f'          <vertex x="{x * 1000:.5f}" y="{-z * 1000:.5f}" z="{y * 1000:.5f}" />')
    lines += ['        </vertices>', '        <triangles>']
    for (a, b, c), color in zip(triangles, color_index):
        lines.append(f'          <triangle v1="{a}" v2="{b}" v3="{c}" pid="1" p1="{color}" />')
    lines += ['        </triangles>', '      </mesh>', '    </object>', '  </resources>', '  <build>', '    <item objectid="2" />', '  </build>', '</model>']

    content_types = '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>'
    rels = '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>'
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(args.output, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("[Content_Types].xml", content_types)
        archive.writestr("_rels/.rels", rels)
        archive.writestr("3D/3dmodel.model", "\n".join(lines))
    print(f"wrote {args.output}: {len(positions)} vertices, {len(triangles)} triangles, {len(palette)} colours")


if __name__ == "__main__":
    main()
