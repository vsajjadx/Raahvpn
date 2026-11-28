#!/usr/bin/env python3
"""Build Raah's offline IP and map assets from the pinned data sources."""
import argparse
import csv
import gzip
import json
import math
import socket
import struct
import zlib
from pathlib import Path

BLOCK_SIZE = 65536
TILE_SIZE = 4
MISSING = (-32768, -32768, b"ZZ")


def write_ip_assets(source, destination):
    """Store sorted inclusive range starts and coordinates in compressed blocks."""
    index = {"v4": [], "v6": []}
    block = []
    family, width, previous_end, previous_point = None, 0, -1, MISSING

    def flush():
        if not block:
            return
        first = block[0][0].to_bytes(width, "big")
        last = block[-1][0].to_bytes(width, "big")
        shared = 0
        while shared + 1 < width and first[shared] == last[shared]:
            shared += 1
        starts = index[family]
        name = f"{family}-{len(starts):03}.z"
        starts.append([first.hex(), shared])
        payload = bytearray()
        for key, point in block:
            payload.extend(key.to_bytes(width, "big")[shared:])
            payload.extend(struct.pack(">hh2s", *point))
        (destination / name).write_bytes(zlib.compress(payload, level=9))
        block.clear()

    def add(start, point):
        nonlocal previous_point
        if point != previous_point or (not index[family] and not block):
            block.append((start, point))
            previous_point = point
            if len(block) >= BLOCK_SIZE:
                flush()

    with gzip.open(source, mode="rt", encoding="utf-8", newline="") as csv_file:
        for start_ip, end_ip, _, country, _, city, lat, lon in csv.reader(csv_file):
            next_family = "v6" if ":" in start_ip else "v4"
            if next_family != family:
                if family is not None and previous_end < (1 << (width * 8)) - 1:
                    add(previous_end + 1, MISSING)
                flush()
                family = next_family
                width = 4 if family == "v4" else 16
                previous_end, previous_point = -1, MISSING
            if family == "v4":
                start, end = (int.from_bytes(socket.inet_aton(ip), "big") for ip in (start_ip, end_ip))
            else:
                start, end = (int.from_bytes(socket.inet_pton(socket.AF_INET6, ip), "big") for ip in (start_ip, end_ip))
            if not previous_end < start <= end:
                raise ValueError("Expected sorted, non-overlapping IP ranges")
            if start > previous_end + 1:
                add(previous_end + 1, MISSING)
            # Country-only estimates and 0,0 placeholders cannot support a city pin.
            point = MISSING
            if country != "ZZ" and city and lat and lon:
                latitude, longitude = float(lat), float(lon)
                if -85 <= latitude <= 85 and -180 <= longitude <= 180 and (latitude or longitude):
                    point = (round(latitude * 100), round(longitude * 100), country.encode("ascii"))
            add(start, point)
            previous_end = end
    if previous_end < (1 << (width * 8)) - 1:
        add(previous_end + 1, MISSING)
    flush()
    (destination / "ip-index.json").write_text(json.dumps(index, separators=(",", ":")) + "\n")
    print("IP blocks:", {family: len(blocks) for family, blocks in index.items()})


def write_map_assets(source, destination):
    from shapely import STRtree, make_valid
    from shapely.geometry import box, shape

    def features(name):
        path = source / f"ne_10m_{name}.geojson"
        return json.loads(path.read_bytes())["features"]

    def flattened(geom, kind):
        if geom.is_empty:
            return
        if geom.geom_type == kind:
            yield geom
        elif hasattr(geom, "geoms"):
            for part in geom.geoms:
                yield from flattened(part, kind)

    layers = []
    for name, kind, rank in [
        ("admin_0_countries", "Polygon", 12),
        ("lakes", "Polygon", 9),
        ("admin_1_states_provinces_lines", "LineString", 7),
        ("rivers_lake_centerlines", "LineString", 8),
        ("roads", "LineString", 6),
    ]:
        geoms = []
        for feature in features(name):
            props = feature["properties"]
            if props.get("scalerank", props.get("SCALERANK", 0)) > rank:
                continue
            if feature["geometry"] is None:
                continue
            geometry = shape(feature["geometry"]).simplify(0.012)
            if not geometry.is_valid:
                geometry = make_valid(geometry)
            geoms.extend(flattened(geometry, kind))
        layers.append((geoms, STRtree(geoms), kind))
        print(name, len(geoms))

    # The small world overview stays visible while the camera travels between tiles.
    overview = []
    for land in layers[0][0]:
        for polygon in flattened(land.simplify(0.42), "Polygon"):
            if polygon.area >= 0.35:
                overview.append([round(value * 100) for coord in polygon.exterior.coords for value in coord[:2]])
    (destination / "overview.z").write_bytes(zlib.compress(
        json.dumps(overview, separators=(",", ":")).encode(), level=9
    ))

    cities, city_geoms = [], []
    for feature in features("populated_places"):
        props = feature["properties"]
        if props["SCALERANK"] > 8 or not props["NAMEASCII"] or feature["geometry"] is None:
            continue
        cities.append([props["NAMEASCII"], props["SCALERANK"]])
        city_geoms.append(shape(feature["geometry"]))
    city_tree = STRtree(city_geoms)

    def points(coords, west, south):
        return [round((value - origin) * 1000) for lon, lat, *_ in coords
                for value, origin in ((lon, west), (lat, south))]

    segments = bytearray()
    offsets = [0]
    for south in range(-90, 90, TILE_SIZE):
        for west in range(-180, 180, TILE_SIZE):
            tile = box(west, south, west + TILE_SIZE, south + TILE_SIZE)
            data = []
            for geoms, tree, kind in layers:
                shapes = []
                for index in sorted(tree.query(tile)):
                    for piece in flattened(geoms[index].intersection(tile), kind):
                        if kind == "Polygon":
                            shapes.append([
                                points(piece.exterior.coords, west, south),
                                *[points(ring.coords, west, south) for ring in piece.interiors],
                            ])
                        else:
                            shapes.append(points(piece.coords, west, south))
                data.append(shapes)
            data.append([
                [*points(city_geoms[i].coords, west, south), *cities[i]]
                for i in sorted(city_tree.query(tile, predicate="intersects"))
            ])
            if any(data):
                segments.extend(zlib.compress(json.dumps(data, separators=(",", ":")).encode(), level=9))
            offsets.append(len(segments))
    header = struct.pack(f">{len(offsets)}I", *offsets)
    (destination / "terrain.bin").write_bytes(header + segments)
    print("Map bytes:", len(header) + len(segments))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Directory with dbip.csv.gz and Natural Earth GeoJSON")
    parser.add_argument("destination", type=Path)
    parser.add_argument("--only", choices=["ip", "map"])
    args = parser.parse_args()
    args.destination.mkdir(parents=True, exist_ok=True)
    if args.only != "map":
        write_ip_assets(args.source / "dbip.csv.gz", args.destination)
    if args.only != "ip":
        write_map_assets(args.source, args.destination)
