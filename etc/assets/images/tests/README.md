# Image test fixtures

`ui-exr-hdr-ramp.exr` is a synthetic 64 × 32 RGB HALF OpenEXR image with
PIZ compression. It is decoder and renderer test data, not a production sky.
Each eight-pixel-wide column holds one linear exposure level:
`0, 0.125, 0.25, 0.5, 1, 2, 4, 8`. The four eight-pixel-high rows contain
the neutral, red, green and blue ramps respectively. Alpha is absent from
the source and must decode as one.

The paired `.rgba` file is the expected display RGBA8 output, using
`round((x / (1 + x)) ** (1 / 2.2) * 255)` for each color channel. HDR texture
decoding must retain the original HALF values, including values above one.

To regenerate both files, run from the repository root:

```sh
ny --run=aot -O2 etc/assets/images/tests/generate_hdr_ramp.ny
```

The generator is a self-contained Nytrix program: it encodes the OpenEXR
header and PIZ scanline block directly (value bitmap, 14-bit Haar wavelet and
reverse-canonical Huffman coding) and decodes its own output with Nytrix's
native EXR reader before writing the files. Regeneration needs no Python,
`OpenEXR` or `Imath` modules, and runtime decoding and the regression tests
also use Nytrix's own decoder.

The file-preview regression builds a temporary copy with a valid large
metadata attribute to exercise inputs above 8 MiB. No large image or
external panorama is required for that test.
