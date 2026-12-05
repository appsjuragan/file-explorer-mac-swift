#!/usr/bin/env python3
"""Packs PNG renders into an .icns file (the same entries `iconutil` writes).

Usage: make_icns.py <png-dir> <output.icns>
The directory must hold p16.png, p32.png, p64.png, p128.png, p256.png, p512.png, p1024.png.
"""
import struct
import sys
from pathlib import Path

# OSType -> pixel size. icp4/icp5 are 16/32 px; ic11..ic14 are the @2x variants.
ENTRIES = [
    (b"icp4", 16), (b"icp5", 32), (b"ic07", 128), (b"ic08", 256), (b"ic09", 512),
    (b"ic10", 1024), (b"ic11", 32), (b"ic12", 64), (b"ic13", 256), (b"ic14", 512),
]
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    source, output = Path(sys.argv[1]), Path(sys.argv[2])
    body = b""
    for ostype, pixels in ENTRIES:
        data = (source / f"p{pixels}.png").read_bytes()
        if not data.startswith(PNG_MAGIC):
            raise SystemExit(f"p{pixels}.png is not a PNG")
        width, height = struct.unpack(">II", data[16:24])
        if (width, height) != (pixels, pixels):
            raise SystemExit(f"p{pixels}.png is {width}x{height}, expected {pixels}x{pixels}")
        body += ostype + struct.pack(">I", len(data) + 8) + data
    output.write_bytes(b"icns" + struct.pack(">I", len(body) + 8) + body)
    return 0


if __name__ == "__main__":
    sys.exit(main())
