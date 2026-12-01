#!/usr/bin/env python3
"""Generate independent libwebp VP8 RGB/RGBA fixtures for native decoder tests."""
from pathlib import Path
import random

from PIL import Image


ROOT = Path("etc/labs/tests/code/probes/ui/fixtures")
DIMENSIONS = [(3, 2), (15, 17), (17, 31), (31, 16), (65, 49)]
QUALITIES = [25, 60, 90]


def main():
    ROOT.mkdir(parents=True, exist_ok=True)
    count = 0
    for di, (width, height) in enumerate(DIMENSIONS):
        rng = random.Random(0x575038 + di)
        rgb = bytes(rng.randrange(256) for _ in range(width * height * 3))
        alpha = bytes((x * 17 + y * 31 + di * 23) & 255
                      for y in range(height) for x in range(width))
        rgba = b"".join(rgb[i:i + 3] + bytes([alpha[i // 3]])
                       for i in range(0, len(rgb), 3))
        for mode, raw, channels in (("rgb", rgb, 3), ("rgba", rgba, 4)):
            image = Image.frombytes("RGB" if channels == 3 else "RGBA",
                                    (width, height), raw)
            for quality in QUALITIES:
                stem = f"ui-vp8-pillow-{mode}-{width}x{height}-q{quality}"
                webp = ROOT / f"{stem}.webp"
                golden = ROOT / f"{stem}.rgba"
                image.save(webp, format="WEBP", quality=quality, method=6,
                           lossless=False, exact=True)
                with Image.open(webp) as decoded:
                    decoded.load()
                    assert decoded.format == "WEBP"
                    assert decoded.size == (width, height)
                    assert decoded.mode in ("RGB", "RGBA")
                    golden.write_bytes(decoded.convert("RGBA").tobytes())
                payload = webp.read_bytes()
                assert b"VP8 " in payload and b"VP8L" not in payload
                if channels == 4:
                    assert b"ALPH" in payload, "RGBA source must exercise WebP alpha chunk"
                count += 1
    print(f"Generated {count} independent Pillow/libwebp VP8 fixtures in {ROOT}")


if __name__ == "__main__":
    main()
