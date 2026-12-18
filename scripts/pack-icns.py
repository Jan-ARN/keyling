#!/usr/bin/env python3
"""Packs an .iconset into .icns. Fallback for iconutil, which reports "Invalid Iconset" for a
valid set when it runs inside Keyling's shell sandbox."""
import struct, sys
from pathlib import Path

TYPES = {"icon_16x16.png": b"icp4", "icon_16x16@2x.png": b"ic11", "icon_32x32.png": b"icp5",
         "icon_32x32@2x.png": b"ic12", "icon_128x128.png": b"ic07", "icon_128x128@2x.png": b"ic13",
         "icon_256x256.png": b"ic08", "icon_256x256@2x.png": b"ic14", "icon_512x512.png": b"ic09",
         "icon_512x512@2x.png": b"ic10"}

iconset, out = Path(sys.argv[1]), Path(sys.argv[2])
body = b""
for name, kind in TYPES.items():
    png = (iconset / name).read_bytes()
    if not png.startswith(b"\x89PNG"):
        sys.exit(f"{name} is not a PNG")
    body += kind + struct.pack(">I", len(png) + 8) + png
out.write_bytes(b"icns" + struct.pack(">I", len(body) + 8) + body)
