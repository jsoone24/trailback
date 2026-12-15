#!/usr/bin/env python3
"""Build a compact indexed local timezone lookup from timezone-boundary-builder.

No network and no user inputs. All vertices and holes are retained, quantized to
one microdegree (at most about0.08m rounding displacement), then delta encoded.
Source data is ODbL-1.0; this generator is part of
Journey. Usage: build_timezone_index.py public.zip output.jtz
"""
import argparse
import json
import math
import shutil
import struct
import tempfile
import zipfile
from pathlib import Path


def build(source, output):
    import io
    zones, offsets, cells = [], [0], [[] for _ in range(180 * 90)]
    polygon_count = 0
    with zipfile.ZipFile(source) as archive, tempfile.TemporaryFile() as polygons:
        names = [n for n in archive.namelist() if n.endswith(".json")]
        if len(names) != 1:
            raise ValueError("Expected one public timezone GeoJSON")
        with archive.open(names[0]) as raw:
            text = io.TextIOWrapper(raw, encoding="utf-8")
            for feature in text_features(text):
                zone = feature["properties"]["tzid"]
                if zone not in zones:
                    zones.append(zone)
                zone_index = zones.index(zone)
                geometry = feature["geometry"]
                if geometry["type"] == "Polygon":
                    shapes = [geometry["coordinates"]]
                elif geometry["type"] == "MultiPolygon":
                    shapes = geometry["coordinates"]
                else:
                    raise ValueError("Unsupported geometry")
                for rings in shapes:
                    xs = [p[0] for ring in rings for p in ring]
                    ys = [p[1] for ring in rings for p in ring]
                    bounds = min(xs), min(ys), max(xs), max(ys)
                    if not all(math.isfinite(v) for v in bounds) or not rings:
                        raise ValueError("Invalid polygon")
                    polygons.write(struct.pack("<HHiiii", zone_index, len(rings), *(round(v * 1000000) for v in bounds)))
                    for ring in rings:
                        polygons.write(struct.pack("<I", len(ring)))
                        previous_x, previous_y = 0, 0
                        for lon, lat, *rest in ring:
                            if not (-180 <= lon <= 180 and -90 <= lat <= 90):
                                raise ValueError("Invalid coordinate")
                            x, y = round(lon * 1000000), round(lat * 1000000)
                            polygons.write(struct.pack("<ii", x - previous_x, y - previous_y))
                            previous_x, previous_y = x, y
                    for y in range(max(0, int((bounds[1] + 90) // 2)), min(89, int((bounds[3] + 90) // 2)) + 1):
                        for x in range(max(0, int((bounds[0] + 180) // 2)), min(179, int((bounds[2] + 180) // 2)) + 1):
                            cells[y * 180 + x].append(polygon_count)
                    polygon_count += 1
                    offsets.append(polygons.tell())
        metadata = json.dumps({"version": "2026f", "license": "ODbL-1.0", "zones": zones,
            "source": "https://github.com/evansiroky/timezone-boundary-builder/releases/tag/2026f",
            "attribution": "OpenStreetMap contributors / timezone-boundary-builder",
            "method": "all-polygon-vertices-microdegree-delta-v2", "coordinateScale": 1000000,
            "maximumRoundingDisplacementMeters": 0.08}, separators=(",", ":")).encode()
        output.parent.mkdir(parents=True, exist_ok=True)
        temporary = output.with_suffix(output.suffix + ".partial")
        with temporary.open("wb") as target:
            target.write(b"JTZIDX02" + struct.pack("<I", len(metadata)) + metadata)
            target.write(struct.pack("<I", len(cells)))
            for cell in cells:
                target.write(struct.pack("<I", len(cell)))
                for index in cell:
                    target.write(struct.pack("<I", index))
            target.write(struct.pack("<I", polygon_count))
            for offset in offsets:
                target.write(struct.pack("<Q", offset))
            polygons.seek(0)
            shutil.copyfileobj(polygons, target)
        temporary.replace(output)
        print(json.dumps({"zones": len(zones), "polygons": polygon_count, "bytes": output.stat().st_size}))


def text_features(stream):
    decoder, buf = json.JSONDecoder(), ""
    while '"features"' not in buf:
        part = stream.read(1024 * 1024)
        if not part:
            raise ValueError("FeatureCollection is missing")
        buf += part
    pos = buf.index("[", buf.index('"features"')) + 1
    while True:
        buf = buf[pos:].lstrip(" \r\n\t,")
        pos = 0
        if buf.startswith("]"):
            return
        try:
            value, pos = decoder.raw_decode(buf)
        except json.JSONDecodeError:
            part = stream.read(1024 * 1024)
            if not part:
                raise ValueError("Incomplete public GeoJSON")
            buf += part
            continue
        yield value


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.source, args.output)
