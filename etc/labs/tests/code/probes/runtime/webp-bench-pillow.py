#!/usr/bin/env python3
"""Independent Pillow/libwebp size and reconstruction report for webp-bench.ny."""
from pathlib import Path
import time

from PIL import Image


KINDS = ("solid", "gradient", "photo", "noise", "stripes")
SIZES = ((96, 72), (320, 240))


def mae(a: bytes, b: bytes) -> float:
    return sum(abs(x - y) for x, y in zip(a, b)) / len(a)


def main():
    print("size/content codec native_bytes pillow_bytes ratio native_MAE pillow_MAE")
    for width, height in SIZES:
        for kind in KINDS:
            stem = Path(f"/tmp/ny-webp-bench-{width}x{height}-{kind}")
            source = stem.with_suffix(".rgba").read_bytes()
            image = Image.frombytes("RGBA", (width, height), source)
            for codec, suffix, method in (("VP8L", "lossless", 6), ("VP8", "lossy", 4)):
                native_path = Path(str(stem) + f"-{suffix}.webp")
                native_data = native_path.read_bytes()
                start = time.perf_counter()
                pillow_path = Path(f"/tmp/ny-webp-pillow-{width}x{height}-{kind}-{suffix}.webp")
                image.save(pillow_path, format="WEBP", lossless=(codec == "VP8L"),
                           quality=80, method=method, exact=True)
                pillow_seconds = time.perf_counter() - start
                with Image.open(native_path) as decoded:
                    decoded.load()
                    native_rgba = decoded.convert("RGBA").tobytes()
                    assert decoded.size == (width, height)
                    assert decoded.format == "WEBP"
                with Image.open(pillow_path) as decoded:
                    decoded.load()
                    pillow_rgba = decoded.convert("RGBA").tobytes()
                print(f"{width}x{height}/{kind} {codec} {len(native_data)} {pillow_path.stat().st_size} "
                      f"{len(native_data)/pillow_path.stat().st_size:.2f} "
                      f"{mae(source,native_rgba):.3f} {mae(source,pillow_rgba):.3f} "
                      f"pillow_encode_s={pillow_seconds:.6f}")


if __name__ == "__main__":
    main()
