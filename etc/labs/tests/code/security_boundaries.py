#!/usr/bin/env python3
"""Linux integration checks for archive, compiler, CLI and docs boundaries.

Run: python3 etc/labs/tests/code/security_boundaries.py build/release
"""
import os
from pathlib import Path
import socket
import struct
import subprocess
import sys
import tempfile
import time
import zipfile


def run(argv, **kwargs):
    return subprocess.run([str(arg) for arg in argv], capture_output=True,
                          text=True, timeout=30, **kwargs)


def request(port, raw):
    with socket.create_connection(("127.0.0.1", port), timeout=3) as conn:
        conn.settimeout(12)
        conn.sendall(raw)
        chunks = []
        while True:
            data = conn.recv(65536)
            if not data:
                return b"".join(chunks)
            chunks.append(data)


def check_response(port, raw, status):
    response = request(port, raw)
    assert response.startswith(f"HTTP/1.1 {status} ".encode()), response[:300]
    return response


def check_archive(root, ny):
    archive = root / "base.zip"
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr("package/", b"")
        z.writestr("package/mod.ny", b"valid")
    data = archive.read_bytes()
    end = data.rfind(b"PK\x05\x06")
    central = struct.unpack_from("<I", data, end + 16)[0]
    record_len = 46 + sum(struct.unpack_from("<HHH", data, central + 28))
    records = data[central:end]
    # Repeating one compressed empty directory record must not multiply work.
    repeated = records[:record_len] * 200 + records[record_len:]
    footer = bytearray(data[end:])
    struct.pack_into("<HHI", footer, 8, 201, 201, len(repeated))
    replay = root / "replay.zip"
    replay.write_bytes(data[:central] + repeated + footer)
    env = dict(os.environ, NYTRIX_CACHE_DIR=str(root / "cache"))

    def pkg(*args):
        return run([ny, "pkg", *args], cwd=root, env=env)

    assert pkg("init", "security").returncode == 0
    assert pkg("add", "example", archive).returncode == 0
    manifest = (root / "ny.pkg.json").read_bytes()
    bad = pkg("add", "example", replay, "--force")
    assert bad.returncode != 0, bad.stdout
    assert (root / "ny_modules/example/mod.ny").read_bytes() == b"valid"
    assert (root / "ny.pkg.json").read_bytes() == manifest


def check_compiler(root, build):
    ny = build / "ny-full"
    result = run([build / "ny-make", "ny", *(["--x"] * 513)])
    assert result.returncode != 0 and "too many command line arguments" in result.stderr
    result = run([build / "ny-make", *(["test"] * 65)])
    assert result.returncode != 0 and "too many command line arguments" in result.stderr
    source = root / "index.ny"
    source.write_text("enum Vec<A, n> { Nil where n is 0, "
                      "Cons(A head, Vec<A, k> tail) where n is " + "k" * 300 + " + 1 }\n")
    result = run([ny, "--stop-after=parse", source])
    assert result.returncode != 0 and "index expression is too long" in result.stderr
    source.write_text("enum Vec<A, n> { Nil where n is 0, "
                      "Cons(A head, Vec<A, k> tail) where n is k + 1 }\n")
    result = run([ny, "--stop-after=parse", source])
    assert result.returncode == 0, result.stderr


def check_docs(root, build, repo):
    site = root / "site"
    site.mkdir()
    marker = root / "outside.txt"
    marker.write_text("OUTSIDE_SECRET_MARKER")
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    with (root / "server.log").open("w+") as log:
        proc = subprocess.Popen([str(build / "ny-doc"), "-o", str(site),
                                 "--serve", "-p", str(port), str(repo / "core")],
                                cwd=repo, stdout=log, stderr=subprocess.STDOUT)
        try:
            for _ in range(300):
                assert proc.poll() is None, "documentation server exited"
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=.25):
                        break
                except OSError:
                    time.sleep(.1)
            else:
                raise AssertionError("documentation server failed to start")
            (site / "safe.txt").write_text("SAFE_CONTENT")
            (site / "escape.txt").symlink_to(marker)
            (site / "escape-dir").symlink_to(root, target_is_directory=True)
            os.mkfifo(site / "blocked.txt")
            (site / "large.txt").touch()
            os.truncate(site / "large.txt", 64 * 1024 * 1024 + 1)
            for target, status in (("safe.txt", 200), ("escape.txt", 404),
                                   ("escape-dir/outside.txt", 404), ("blocked.txt", 404),
                                   ("large.txt", 404), ("../outside.txt", 403)):
                response = check_response(port, f"GET /{target} HTTP/1.1\r\n"
                                          "Host: localhost\r\n\r\n".encode(), status)
                assert b"OUTSIDE_SECRET_MARKER" not in response
            body = b'{"jsonrpc":"2.0","method":"ping","id":1}'
            length = f"Content-Length: {len(body)}"
            for header, status in ((length, 200), (length + "\r\n" + length, 400),
                                   (length + "\r\nTransfer-Encoding: chunked", 400),
                                   ("Content-Length: ", 400),
                                   ("Content-Length: 99999999999999999999999999", 400),
                                   ("Content-Length: 65537", 413)):
                check_response(port, b"POST /mcp HTTP/1.1\r\nHost: localhost\r\n" +
                               header.encode() + b"\r\n\r\n" + body, status)
            with socket.create_connection(("127.0.0.1", port), timeout=3) as stalled:
                stalled.settimeout(12)
                stalled.sendall(b"GET /safe.txt HTTP/1.1\r\n")
                assert stalled.recv(1) == b"", "incomplete request did not time out"
            assert b"SAFE_CONTENT" in check_response(
                port, b"GET /safe.txt HTTP/1.1\r\nHost: localhost\r\n\r\n", 200)
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()


if __name__ == "__main__":
    build = Path(sys.argv[1]).resolve()
    repo = Path(__file__).resolve().parents[4]
    with tempfile.TemporaryDirectory(prefix="ny-security-") as directory:
        root = Path(directory)
        check_compiler(root, build)
        check_archive(root, build / "ny-full")
        check_docs(root, build, repo)
    print("Nytrix security boundary regression passed")
