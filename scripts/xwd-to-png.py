#!/usr/bin/env python3
"""Turns the screen that Xvfb keeps in a file into a PNG, without an image tool.

Usage: xwd-to-png.py <Xvfb's screen file> <new.png>
"""

import struct
import sys
import zlib


def main() -> None:
    with open(sys.argv[1], "rb") as file:
        data = file.read()
    # The header of X Window Dump, version 7: numbers with 32 bits, big-endian.
    head = struct.unpack(">25I", data[:100])
    size, version, width, height = head[0], head[1], head[4], head[5]
    little, bits, line, colors = head[7] == 0, head[11], head[12], head[19]
    if version != 7 or bits != 32 or not little:
        sys.exit(f"unknown form: version {version}, {bits} bits, little-endian: {little}")
    start = size + colors * 12
    rows = bytearray()
    for y in range(height):
        row = data[start + y * line : start + y * line + width * 4]
        rgb = bytearray(width * 3)
        # Blue, green, red, unused.
        rgb[0::3], rgb[1::3], rgb[2::3] = row[2::4], row[1::4], row[0::4]
        rows += b"\0" + rgb

    def chunk(kind: bytes, body: bytes) -> bytes:
        check = zlib.crc32(kind + body)
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", check)

    with open(sys.argv[2], "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n")
        file.write(chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)))
        file.write(chunk(b"IDAT", zlib.compress(bytes(rows), 9)))
        file.write(chunk(b"IEND", b""))


main()
