#!/usr/bin/env python3
"""Generate original test-only SF2/SF3 banks (no third-party sample assets).

Python constructs the SoundFont RIFF tables. FFmpeg/libvorbis is only needed
to regenerate the checked-in compressed fixture, never to load or play it.
"""
import math
import pathlib
import struct
import subprocess


ROOT = pathlib.Path(__file__).parent
RATE = 48000
COUNT = 4800


def pack(fmt, *args):
    return struct.pack("<" + fmt, *args)


def name(text):
    return text.encode("ascii")[:20].ljust(20, b"\0")


def chunk(tag, data):
    return tag.encode("ascii") + pack("I", len(data)) + data + b"\0" * (len(data) % 2)


def group(tag, data):
    return chunk("LIST", tag.encode("ascii") + data)


def generate(compressed):
    raw = pack(str(COUNT) + "h", *(
        int(22000 * math.sin(2 * math.pi * i / 120)) for i in range(COUNT)
    ))
    if compressed:
        # A newly synthesized, original 400-Hz tone encoded directly as Ogg.
        sample = subprocess.run(
            ["ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "s16le",
             "-ar", str(RATE), "-ac", "1", "-i", "pipe:0",
             "-c:a", "libvorbis", "-q:a", "5", "-f", "ogg", "pipe:1"],
            input=raw, stdout=subprocess.PIPE, check=True,
        ).stdout
        sample_type, end, version = 17, len(sample), (3, 0)
    else:
        sample = raw + b"\0" * 92
        sample_type, end, version = 1, COUNT, (2, 1)

    phdr = b"".join(
        name(label) + pack("HHHIII", program, bank, i, 0, 0, 0)
        for i, (label, bank, program) in enumerate([
            ("Fixture Sine", 0, 0), ("Fixture Left", 3, 7),
            ("Fixture Drums", 128, 0), ("EOP", 0, 0),
        ])
    )
    pbag = b"".join(pack("HH", i, 0) for i in range(4))
    pgen = b"".join(pack("HH", 41, i) for i in range(3)) + pack("HH", 0, 0)
    inst = b"".join(
        name(label) + pack("H", i)
        for i, label in enumerate(["Fixture center", "Fixture left", "Fixture percussion", "EOI"])
    )
    ibag = b"".join(pack("HH", 4 * i, 0) for i in range(4))
    # Pan, 1-ms release, loop mode, sample ID (which must be last).
    igen = b"".join(
        pack("Hh", 17, pan) + pack("Hh", 38, -12000) +
        pack("HH", 54, 1) + pack("HH", 53, 0)
        for pan in [0, -450, 450]
    ) + pack("HH", 0, 0)
    shdr = (
        name("Generated tone") +
        pack("IIIIIBbHH", 0, end, 120, COUNT - 120, RATE, 60, 0, 0, sample_type) +
        name("EOS") + pack("IIIIIBbHH", end, end, end, end, RATE, 0, 0, 0, 1)
    )
    pdta = b"".join(chunk(tag, data) for tag, data in [
        ("phdr", phdr), ("pbag", pbag), ("pmod", b"\0" * 10), ("pgen", pgen),
        ("inst", inst), ("ibag", ibag), ("imod", b"\0" * 10), ("igen", igen),
        ("shdr", shdr),
    ])
    info = (
        chunk("ifil", pack("HH", *version)) + chunk("isng", b"EMU8000\0") +
        chunk("INAM", b"Nytrix original test tones\0\0")
    )
    payload = b"sfbk" + group("INFO", info) + group("sdta", chunk("smpl", sample)) + group("pdta", pdta)
    (ROOT / ("nytrix-tone.sf3" if compressed else "nytrix-tone.sf2")).write_bytes(chunk("RIFF", payload))


if __name__ == "__main__":
    generate(False)
    generate(True)
