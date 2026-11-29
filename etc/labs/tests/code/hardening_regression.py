#!/usr/bin/env python3
"""Linux package hardening regression: python3 hardening_regression.py /path/to/ny-full."""
import io
import random
import stat
import zlib
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import zipfile

ny = str(Path(sys.argv[1]).resolve())
with tempfile.TemporaryDirectory(prefix="ny-hardening-") as work:
    root = Path(work)
    env = dict(os.environ, NYTRIX_CACHE_DIR=str(root / "cache"))
    def run(*args, ok=True, no_path=False):
        run_env = dict(env, PATH="") if no_path else env
        result = subprocess.run([ny, *map(str, args)], cwd=root, env=run_env,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        assert (result.returncode == 0) == ok, (args, result.stdout.decode(errors="replace"))
    def git(*args):
        return subprocess.check_output(["git", *map(str, args)], cwd=root, stderr=subprocess.STDOUT)
    def archive(name, mode="safe", value=b"original"):
        path = root / name
        with tarfile.open(path, "w") as tar:
            item = tarfile.TarInfo("package/mod.ny")
            item.size = len(value)
            tar.addfile(item, io.BytesIO(value))
            if mode != "safe":
                item = tarfile.TarInfo("../escape" if mode == "parent" else "package/link")
                if mode in ("symlink", "hardlink"):
                    item.type = tarfile.SYMTYPE if mode == "symlink" else tarfile.LNKTYPE
                    item.linkname = str(root / "escape")
                tar.addfile(item)
        return path
    run("pkg", "init", "regression")
    run("pkg", "add", "example", archive("good.tar"))
    installed = root / "ny_modules/example/mod.ny"
    manifest = root / "ny.pkg.json"
    original_manifest = manifest.read_bytes()
    assert installed.read_bytes() == b"original"
    bad = [archive(mode + ".tar", mode) for mode in ("parent", "symlink", "hardlink")]
    corrupt = root / "corrupt.tar"
    corrupt.write_bytes(b"not an archive")
    bad.append(corrupt)
    zip_path = root / "unsafe.zip"
    with zipfile.ZipFile(zip_path, "w") as z:
        z.writestr("../escape", b"unsafe")
    bad.append(zip_path)
    for path in bad:
        run("pkg", "add", "example", path, "--force", ok=False)
        assert installed.read_bytes() == b"original"
        assert manifest.read_bytes() == original_manifest
        assert not (root / "escape").exists()
        assert not list((root / "ny_modules").glob(".ny-stage-*"))
    run("pkg", "add", "example", archive("replacement.tar", value=b"updated"), "--force")
    assert installed.read_bytes() == b"updated"
    # Exercise all three DEFLATE block encodings and both supported ZIP methods.
    blob = (b"Nytrix archive!" * 10000) + random.Random(42).randbytes(65536)
    raw = archive("native.tar", value=blob).read_bytes()
    gz_paths = []
    for name, level, strategy in (("stored", 0, zlib.Z_DEFAULT_STRATEGY),
                                  ("fixed", 6, zlib.Z_FIXED),
                                  ("dynamic", 9, zlib.Z_DEFAULT_STRATEGY)):
        path = root / (name + ".tar.gz")
        enc = zlib.compressobj(level, zlib.DEFLATED, 31, 8, strategy)
        path.write_bytes(enc.compress(raw) + enc.flush())
        run("pkg", "add", "example", path, "--force", no_path=True)
        assert installed.read_bytes() == blob
        gz_paths.append(path)
    for method in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
        path = root / (str(method) + ".zip")
        with zipfile.ZipFile(path, "w", compression=method) as z:
            z.writestr("package/", b"")
            z.writestr("package/mod.ny", blob)
        run("pkg", "add", "example", path, "--force", no_path=True)
        assert installed.read_bytes() == blob
    # ZIP writers on nonseekable streams use data descriptors.
    class Nonseekable(io.BytesIO):
        def seekable(self): return False
        def seek(self, *args): raise io.UnsupportedOperation("seek")
    sink = Nonseekable()
    with zipfile.ZipFile(sink, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr("package/mod.ny", blob)
    path = root / "descriptor.zip"
    path.write_bytes(sink.getvalue())
    run("pkg", "add", "example", path, "--force", no_path=True)
    assert installed.read_bytes() == blob
    # PAX and GNU extended names must be honored, including traversal rejection.
    for fmt in (tarfile.PAX_FORMAT, tarfile.GNU_FORMAT):
        path = root / (str(fmt) + "-long.tar")
        leaf = "x" * 180
        with tarfile.open(path, "w", format=fmt) as t:
            item = tarfile.TarInfo("package/" + leaf)
            item.size = 2
            t.addfile(item, io.BytesIO(b"ok"))
        run("pkg", "add", "longname", path, "--force", no_path=True)
        assert (root / "ny_modules/longname" / leaf).read_bytes() == b"ok"
        good_long = path.read_bytes()
        with tarfile.open(path, "w", format=fmt) as t:
            item = tarfile.TarInfo("package/" + leaf + "/../../escape")
            t.addfile(item)
        run("pkg", "add", "longname", path, "--force", ok=False, no_path=True)
        assert (root / "ny_modules/longname" / leaf).read_bytes() == b"ok"
        path.write_bytes(good_long)
    bad_crc = root / "badcrc.tar.gz"
    broken = bytearray(gz_paths[-1].read_bytes()); broken[-8] ^= 1
    bad_crc.write_bytes(broken)
    truncated = root / "truncated.tar.gz"
    truncated.write_bytes(gz_paths[-1].read_bytes()[:-12])
    zip_crc = root / "badcrc.zip"
    broken = bytearray(sink.getvalue())
    offset = broken.index(b"PK\x01\x02")
    broken[offset+16] ^= 1
    zip_crc.write_bytes(broken)
    zip_link = root / "link.zip"
    with zipfile.ZipFile(zip_link, "w") as z:
        item = zipfile.ZipInfo("package/link")
        item.create_system = 3
        item.external_attr = (stat.S_IFLNK | 0o777) << 16
        z.writestr(item, "../../escape")
    duplicate = root / "duplicate.tar"
    with tarfile.open(duplicate, "w") as t:
        t.addfile(tarfile.TarInfo("package/file"))
        t.addfile(tarfile.TarInfo("package/./file"))
    unsupported = root / "unsupported.tar.xz"
    with tarfile.open(unsupported, "w:xz") as t:
        t.addfile(tarfile.TarInfo("package/mod.ny"))
    original_manifest = manifest.read_bytes()
    for path in (bad_crc, truncated, zip_crc, zip_link, duplicate, unsupported):
        run("pkg", "add", "example", path, "--force", ok=False, no_path=True)
        assert installed.read_bytes() == blob and manifest.read_bytes() == original_manifest
        assert not list((root / "ny_modules").glob(".ny-stage-*"))
    assert not (root / "escape").exists()
    run("pkg", "install", "--offline", no_path=True)
    assert installed.read_bytes() == blob
    repo = root / "source.git"
    git("init", repo)
    git("-C", repo, "config", "user.name", "Regression")
    git("-C", repo, "config", "user.email", "regression@example.invalid")
    (repo / "mod.ny").write_text("first")
    git("-C", repo, "add", "mod.ny")
    git("-C", repo, "commit", "-m", "first")
    run("pkg", "add", "gitexample", repo)
    checkout = root / "ny_modules/gitexample/mod.ny"
    (repo / "mod.ny").write_text("second")
    git("-C", repo, "commit", "-am", "second")
    run("pkg", "update", "gitexample")
    assert checkout.read_text() == "second"
    original_manifest = manifest.read_bytes()
    run("pkg", "add", "gitexample", repo, "--ref", "missing-ref", "--force", ok=False)
    assert checkout.read_text() == "second"
    assert manifest.read_bytes() == original_manifest
    run("pkg", "init", "regression", "--manifest", "/dev/full", "--force", ok=False)
    target = root / "target.json"
    target.write_text("unchanged")
    link = root / "link.json"
    link.symlink_to(target)
    run("pkg", "init", "regression", "--manifest", link, "--force", ok=False)
    assert target.read_text() == "unchanged"
    run("--incremental-selftest")
print("Nytrix hardening regression passed")
