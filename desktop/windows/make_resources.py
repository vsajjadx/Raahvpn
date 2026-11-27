#!/usr/bin/env python3
"""Build one AMD64 COFF .rsrc object without a C compiler or network tooling.

The object contains an application manifest and the original ICO images. Its
resource RVA fields use IMAGE_REL_AMD64_ADDR32NB relocations to the .rsrc section.
Python's standard library is sufficient; resource data is copied unchanged.
"""

import argparse
from pathlib import Path
import struct


def resources(manifest: bytes, icon: bytes) -> bytes:
    reserved, kind, count = struct.unpack_from("<HHH", icon)
    if reserved != 0 or kind != 1 or not 0 < count <= 64:
        raise ValueError("Invalid application icon")
    images = {}
    group = bytearray(struct.pack("<HHH", 0, 1, count))
    for index in range(count):
        width, height, colors, unused, planes, bits, size, offset = struct.unpack_from("<BBBBHHII", icon, 6 + index * 16)
        data = icon[offset:offset + size]
        if len(data) != size or size == 0:
            raise ValueError("Invalid icon image range")
        images[index + 1] = {1033: data}
        group.extend(struct.pack("<BBBBHHIH", width, height, colors, unused, planes, bits, size, index + 1))
    tree = {3: images, 14: {1: {1033: bytes(group)}}, 24: {1: {1033: manifest}}}
    section = bytearray()
    leaves = []

    def directory(children):
        offset = len(section)
        section.extend(struct.pack("<IIHHHH", 0, 0, 0, 0, 0, len(children)))
        section.extend(bytes(8 * len(children)))
        for index, (key, value) in enumerate(sorted(children.items())):
            if isinstance(value, dict):
                target = directory(value) | 0x80000000
            else:
                target = len(section)
                section.extend(bytes(16))
                leaves.append((target, value))
            struct.pack_into("<II", section, offset + 16 + 8 * index, key, target)
        return offset

    assert directory(tree) == 0
    relocations = bytearray()
    for offset, data in leaves:
        while len(section) % 4:
            section.append(0)
        struct.pack_into("<IIII", section, offset, len(section), len(data), 0, 0)
        section.extend(data)
        relocations.extend(struct.pack("<IIH", offset, 0, 0x0003))
    # One initialized read-only resource section and one static section symbol.
    raw_offset = 20 + 40
    relocation_offset = raw_offset + len(section)
    symbol_offset = relocation_offset + len(relocations)
    header = struct.pack("<HHIIIHH", 0x8664, 1, 0, symbol_offset, 1, 0, 0)
    section_header = struct.pack("<8sIIIIIIHHI", b".rsrc\0\0\0", 0, 0, len(section), raw_offset, relocation_offset, 0, len(leaves), 0, 0x40300040)
    symbol = struct.pack("<8sIhHBB", b".rsrc\0\0\0", 0, 1, 0, 3, 0)
    return header + section_header + section + relocations + symbol + struct.pack("<I", 4)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--icon", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.write_bytes(resources(args.manifest.read_bytes(), args.icon.read_bytes()))
