#!/usr/bin/env python3
"""Loader fingerprint must not recurse through directory symlinks (Linux)."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    compiler = Path(sys.argv[1]).resolve()
    repo = Path(__file__).resolve().parents[4]
    with tempfile.TemporaryDirectory(prefix="loader-cycle-", dir=compiler.parent) as td:
        root = Path(td)
        overlay = root / "overlay"
        overlay.mkdir()
        cache = root / "cache"
        cache.mkdir()
        target = root / "target.ny"
        target.write_text("module core.worker1_probe(probe_value)\nfn probe_value() int { 42 }\n")
        (overlay / "probe.ny").symlink_to(target)
        # Two aliases to the same ancestor used to multiply traversal at
        # each depth until the kernel's symlink resolution limit.
        (overlay / "cycle_a").symlink_to(".", target_is_directory=True)
        (overlay / "cycle_b").symlink_to(".", target_is_directory=True)
        # Explicitly selected symlink roots and regular file links remain valid.
        alias = root / "overlay-alias"
        alias.symlink_to(overlay, target_is_directory=True)
        source = root / "main.ny"
        source.write_text("use core\nuse core.worker1_probe (probe_value)\nprint(probe_value())\n")
        env = dict(os.environ, NYTRIX_ROOT=str(repo), NYTRIX_STD_OVERLAY=str(alias),
                   NYTRIX_CACHE_DIR=str(cache), NYTRIX_STD_TRACE="1")
        def invoke(expected):
            p = subprocess.run([str(compiler), "-O0", "--native-only", "-run", str(source)],
                               cwd=root, env=env, capture_output=True, text=True, timeout=10)
            assert p.returncode == 0 and p.stdout.strip() == str(expected), (p.returncode, p.stdout, p.stderr[-2000:])
            return p.stderr
        assert "scanned " in invoke(42)
        assert "loaded module index from cache" in invoke(42)
        # The target's metadata and content must still affect cache identity.
        target.write_text("module core.worker1_probe(probe_value)\nfn probe_value() int { 12345 }\n")
        assert "scanned " in invoke(12345)
        print("loader: directory cycle bounded, symlinked module and root preserved, cache invalidation verified")


if __name__ == "__main__":
    main()
