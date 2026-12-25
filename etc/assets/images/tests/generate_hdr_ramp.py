#!/usr/bin/env python3
"""Regenerate the small EXR decoder/render fixture (requires OpenEXR + Imath)."""

from pathlib import Path
import math
import struct

import Imath
import OpenEXR


WIDTH, HEIGHT = 64, 32
LEVELS = (0.0, 0.125, 0.25, 0.5, 1.0, 2.0, 4.0, 8.0)
DESTINATION = Path(__file__).resolve().parent


def pixel(x, y):
    level = LEVELS[x // 8]
    row = y // 8
    return tuple(level if row == 0 or row == channel + 1 else 0.0
                 for channel in range(3))


def display_byte(value):
    # Match the documented display conversion, independently of the decoder.
    return math.floor((value / (1.0 + value)) ** (1.0 / 2.2) * 255.0 + 0.5)


def main():
    header = OpenEXR.Header(WIDTH, HEIGHT)
    half = Imath.PixelType(Imath.PixelType.HALF)
    header["channels"] = {name: Imath.Channel(half) for name in "RGB"}
    header["compression"] = Imath.Compression(Imath.Compression.PIZ_COMPRESSION)
    pixels = [pixel(x, y) for y in range(HEIGHT) for x in range(WIDTH)]
    channels = {name: b"".join(struct.pack("<e", value[index]) for value in pixels)
                for index, name in enumerate("RGB")}
    output = OpenEXR.OutputFile(str(DESTINATION / "ui-exr-hdr-ramp.exr"), header)
    try:
        output.writePixels(channels)
    finally:
        output.close()
    rgba = bytes(component for value in pixels
                 for component in (*map(display_byte, value), 255))
    (DESTINATION / "ui-exr-hdr-ramp.rgba").write_bytes(rgba)


if __name__ == "__main__":
    main()
