"""CLI parity, including file publication, rollback and native worker I/O."""
import concurrent.futures
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

bin_dir = Path(sys.argv[1]).resolve()
worker = bin_dir / "ny-tool-read"


def tree(root):
    def entry(p):
        if p.is_symlink():
            return os.readlink(p)
        if p.is_file():
            return hashlib.sha256(p.read_bytes()).digest()
    return {str(p.relative_to(root)): (p.lstat().st_mode, entry(p))
            for p in root.rglob("*")}


def invoke(tool, args, engine="", binary=None, **extra):
    env = dict(os.environ, NO_COLOR="1", NYTRIX_TOOL_ENGINE=engine)
    env.update(extra)
    r = subprocess.run([binary or bin_dir / ("ny-" + tool), *args],
                       env=env, capture_output=True, timeout=30)
    assert r.returncode >= 0, (tool, args, r)
    return r.returncode, r.stdout, r.stderr


def parity(tool, *args, **env):
    before = tree(corpus)
    expected = invoke(tool, args, **env)
    assert before == tree(corpus)
    actual = invoke(tool, args, tool, **env)
    assert actual == expected, (tool, args, expected[0], actual[0],
                                [(a[:450], b[:450]) for a, b in zip(expected[1:], actual[1:]) if a != b])
    assert before == tree(corpus)
    return expected


def direct(mode, values, expected):
    data = b"".join(v + b"\0" for v in values)
    result = subprocess.run([worker, mode, str(len(data))], input=data,
                            capture_output=True, timeout=10)
    assert (result.returncode, result.stdout, result.stderr) == (0, expected, b""), result


def benchmark(tool, args, n=20):
    for engine in ("", tool):
        durations = []
        for _ in range(n):
            start = time.perf_counter()
            assert invoke(tool, args, engine)[0] == 0
            durations.append((time.perf_counter()-start)*1000)
        exe = bin_dir / ("ny-" + tool)
        print(tool, args[0], engine or "C", f"median={statistics.median(durations):.2f}ms",
              f"p95={sorted(durations)[math.ceil(.95*n)-1]:.2f}ms",
              f"executable={exe.stat().st_size}B")


with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    corpus = root / "files with spaces"
    corpus.mkdir()
    a, b, c = [ch * 16 for ch in (b"a", b"b", b"c")]
    direct("clone-align", [a+b+c, a+c+c], b"2\n30\n0\n0\n0\n0\n0\n")
    direct("clone-align", [a+b+c, b+c], b"2\n11\n0\n0\n0\n0\n0\n")
    direct("clone-baseline", [a, b, b"", a, c], b"1\n1\n1\n")
    # Seed is an identifier. Verify both extensions and reject many-to-one renames.
    tape = (b"K"+a+b"R"+b+b"K"+c+b"K"+a+b"R"+c+b"K"+c)
    direct("clone-extend", [tape, b"1", b"4", b"1", b"1", b"1"], b"2\n2\n")
    for x, y in [(a+b, c+c), (a+a, b+c)]:
        tape = b"".join(b"R"+z[i:i+16] for z in [x, y] for i in [0, 16])
        direct("clone-extend", [tape, b"0", b"2", b"2", b"0", b"0"], b"0\n0\n")
    for width in [192, 193]:
        tape = b"".join(b"R%016x" % i for i in range(2*width))
        n = str(width).encode()
        direct("clone-extend", [tape, b"0", n, n, b"0", b"0"],
               b"1\n1\n" if width == 192 else b"0\n0\n")
    direct("clone-occ", [b'file"1', b"1", b"2", b"3", b"8", b'f\n'],
           json.dumps(dict(file='file"1', start_line=1, end_line=2,
                           byte_start=3, byte_end=8, function='f\n')).encode()+b"\n")
    direct("test-domain", [b"compiler/interop/c", b"runtime-sanitize", b"runtime/vm",
                           b"probe-suite", b"x/repl", b"verification/errors/a", b"stdlib",
                           b"benchmark/fixtures", b""], b"4\n3\n2\n6\n7\n5\n8\n1\n0\n")
    routes = [
        ("etc/labs/tests/bench/f.ny", "0", "", "", "", "", 1),
        ("x/etc/labs/tests/lang/memory/f.ny", "0", "", "", "", "", 2),
        ("etc/labs/tests/code/f.nshape", "1", "", "", "", "aot", 3),
        ("etc/labs/tests/lang/interop/f.ny", "0", "", "", "", "", 4),
        (r"etc\labs\tests\lang\errors\f.ny", "0", "", "", "", "", 5),
        ("etc/labs/tests/code/probes/f.ny", "0", "", "", "", "", 6),
        ("test.nshape", "1", "unknown", "foo/repl", "", "", 7),
        ("core/verify.ny", "0", "", "", "", "", 8),
        ("etc/labs/tests/code/probes/f.nshape", "1", "native", "", "", "", 3),
        ("etc/labs/tests/code/f.test.ny:example", "0", "", "", "", "", 2),
    ]
    direct("test-route", [x.encode() for row in routes for x in row[:-1]],
           b"".join(f"{row[-1]}\n".encode() for row in routes))
    for mode in [b"default", b"native:x86_64"]:
        data = bytes(range(224, 256)) + mode
        key = 1469598103934665603
        for byte in data:
            key = ((key ^ byte) * 1099511628211) % (1 << 64)
        direct("test-signature", [data.hex().encode()],
               b"".join(f"{key >> i & 65535}\n".encode() for i in [48, 32, 16, 0]))
    direct("timing-order", [b"5", b"0", b"10", b"5"], b"2\n0\n3\n1\n")
    names = ["Benchmark", "Runtime", "Native", "Interop", "Repl", "Probe", "Error", "Std"]
    suites = {name: dict(tests=1, passed=1, sum_ms=5, max_ms=5) for name in names}
    for statuses in [[], ["pass", "fail", "skip", "timeout", "pass"]]:
        counts = {k: statuses.count(k) for k in ["pass", "fail", "timeout", "skip"]}
        timings = [dict(path=f"case {i}", ms=5, suite="Probe", status=k) for i, k in enumerate(statuses)]
        expected = ('{\n  "version": 1,\n  "counts": ' + json.dumps(counts) + ',\n  "suites": {\n' +
                    ",\n".join(f'    "{name}": {json.dumps(row)}' for name, row in suites.items()) +
                    '\n  },\n  "timings": [\n' + ",\n".join("    "+json.dumps(t) for t in timings) +
                    ("\n" if timings else "") + "  ]\n}\n")
        direct("timing-profile", [str(x).encode() for row in [*suites.values(), *timings]
                                  for x in row.values()], expected.encode())
    direct("markdown", [b"# hello", b"abc"], b'26\n<h1 id="hello">hello</h1>\n\n')
    direct("constants", [b'def DEAD = 1\ndef LIVE = 1\nprint(LIVE)\ndef KEY_A = 9\ndef BUTTON_A = 2\n'
                         b'fn f() {\ndef INNER = 3\n}\n'], b'8\nU---K---\n')
    direct("braces", [b"fn a() { ; }", b"} {", b'";{" ;{ } };', b"({;})"], b"1\n2\n0\n0\n")
    source = b'use core\r\nfn f() {\n print("test }")   ; end\n}\n'
    rendered = b'use core\n\nfn f() {\n   print("test }") ; end\n}\n'
    for text in [source, rendered]:
        direct("format-source", [text], str(len(rendered)).encode()+b"\n"+rendered+b"\n")
    direct("fuzz-summary", [str(i).encode() for i in [21, 1, 2, 3, 4, 5, 6, 7, 8, 9]],
           b"21 cases: 1 ok, 2 invalid, 3 unsupported by NYC, 4 oracle disputes, "
           b"5 miscompiled, 6 link failures\nnyc compile cost: 7 compiles, 8 ms CPU each, peak RSS 9 MB\n")
    if (bin_dir / "ny-fuzz").exists():
        for seed in [0, 3, 33, -1, 2**31-1, -(2**31)]:
            expected = parity("fuzz", "gen", "--profile", "va", "--seed", str(seed), PATH="")
            assert expected[0] == 0
            direct("fuzz-va", [f"{seed % (1 << 64):016x}".encode()], expected[1]+b"\n")
        parity("fuzz", "gen", "--seed", "3", PATH="")
        parity("fuzz", "gen", "--profile", "int", "--small", "--seed", "1")
    direct("clone-groups", [b"f"*16,b"0"*16,b"f"*16,b""], b"65\n130\n128\n")
    direct("clone-groups", [b"1"*16]*64+[b""],
           b"".join(f"{63*64+i}\n".encode() for i in reversed(range(64))))
    for mode, data, size in [("clone-groups",b"bad\0\0",5),
                             ("clone-groups",(b"1"*16+b"\0")*65+b"\0",1106),
                             ("timing-profile", b"a\0", 2), ("clone-align", b"a\0b\0", 4), ("test-signature", b"abcd\0", 5),
                             ("audit-issue", b"id\0", 3), ("fuzz-va", b"abc\0", 4),
                             ("clone-extend", b"x\00\0", 3), ("conv",b"short",10), ("cloc",b"",16777217),
                             ("unknown",b"bad\0",4)]:
        result = subprocess.run([worker, mode, str(size)], input=data,
                                capture_output=True, timeout=10)
        assert result.returncode == 2, result
    direct("pattern", [b"lang\\foo", b"", b"lang/foo", b"other"], b"1\n0\n")
    direct("bench-order", [b"z", b"", b"", b"", b"a", b"", b"", b""], b"1\n0\n")
    direct("cloc-order", [b"2", b"1", b"30", b"a", b"3", b"2", b"10", b"b"], b"1\n0\n")
    base, candidate = corpus / "base.json", corpus / "candidate.json"
    rows = [dict(name=name, backend="native", engine="a", cache="cold", status="ok",
                 checksum_ok=True, checksum="1", ny_checksum="1", llvm_checksum="", c_checksum="",
                 ny_native_ms=1) for name in ("z", "a", "m")]
    base.write_text(json.dumps(dict(environment={}, benchmarks=rows)))
    def compare(status):
        args = ("bench-compare", base, candidate)
        expected = parity("test", *args, PATH="")
        assert expected[0] == status and parity("perf", *args, PATH="") == expected
        return expected
    payload = json.dumps(rows).encode()
    direct("bench-index", [payload, payload], b"1\n4\n2\n5\n0\n3\n")
    nested = [dict(name="a", path="test/z/a", data=[{"name": "a"}]), dict(name="b")]
    direct("bench-index", [json.dumps(nested).encode()], b"1\n0\n")
    # Exercise the native worker directly, so a C fallback cannot hide a bad decoder.
    direct("bench-index", [br'[{"name":"a\\b"},{"name":"a\"b"}]'], b"1\n0\n")
    direct("bench-index", [br'[{"name":"a\tb","name":"z"},{"name":"a a"}]'], b"0\n1\n")
    direct("bench-index", [br'[{"name":"z","path":"a\/b.nshape"},{"name":"b"}]'], b"0\n1\n")
    direct("bench-index", [br'[{"name":"\u1234"},{"name":"a"}]'], b"0\n1\n")
    direct("bench-index", [br'[{"name":"a\q"},{"name":"b"}]'], b"")
    escaped = [dict(r, name=n) for r, n in zip(rows, ['a"b', "c\\d", "e\tf"])]
    base.write_text(json.dumps(dict(environment={"os": "a\\b"}, benchmarks=escaped)))
    candidate.write_text(json.dumps(dict(environment={"os": "a\\b"}, benchmarks=escaped[::-1])))
    compare(0)
    base.write_text(json.dumps(dict(environment={}, benchmarks=rows)))
    direct("bench-row", [b"example", b"pair", b"ok", b"ok", b"1", b"1", b"", b"",
                         b"1", b"1", b"", b"", b"", b"", b"1", b"2", b"+100.00%", b"1"],
           b"%-28s %12s %12s %10s  REGRESSION\n" % (b"example", b"1", b"2", b"+100.00%"))
    candidate.write_bytes(base.read_bytes())
    compare(0)
    for changes, text, rc in [({"status": "unsupported"}, b"status ok", 1),
                              ({"checksum_ok": False}, b"checksum/status failure", 1),
                              ({"ny_static_metrics_seen": False}, b"metric unavailable", 1),
                              ({"ny_native_ms": 1.01}, b"pass", 0)]:
        candidate.write_text(json.dumps(dict(environment={}, benchmarks=[dict(r, **changes) for r in rows])))
        assert text in compare(rc)[1]
    rows.reverse()
    rows[1]["ny_native_ms"] = 2
    candidate.write_text(json.dumps(dict(environment={}, benchmarks=rows)))
    assert b"REGRESSION" in compare(1)[1]
    rows[1]["name"] = "new"
    candidate.write_text(json.dumps(dict(environment={}, benchmarks=rows)))
    assert compare(1)[1].count(b"missing row") == 2
    candidate.write_text(json.dumps(dict(environment={}, benchmarks=rows+rows)))
    assert b"duplicate benchmark key" in compare(2)[2]
    # Report the first repeated row in source order, even after key sorting.
    repeated = [rows[2], rows[0], rows[2], rows[0]]
    candidate.write_text(json.dumps(dict(environment={}, benchmarks=repeated)))
    assert b"duplicate benchmark key z" in compare(2)[2]
    candidate.write_text("{}")
    compare(2)
    direct("cloc", [b"", b"/*a\n*/ code\n; ignored\n", b"a\r\nb"], b"0\n1\n2\n")
    direct("conv", [b"@code{abc}", b"t", b"md", b"1"], b"# t\n\n`abc`\n")
    direct("meta", [b";; Header\n;; Keywords: A B\n"], b"Header\na\nb\n")
    direct("sections", [b"# First\ntext\n## Second ###"], b"1 First\n3 Second\n")
    direct("rank", [b"alpha", b"mod.alpha", b"alpha"]+[b""]*5+[b"function"], b"950000\n")
    for i, data in enumerate([
        b"", b"\r\n; only\r\n/*\n*/ a\n// z\n", b"\x00\xffbinary", b"\xff\xfe",
        b";; Keywords: Test, COMPILER\r\n;; Header  \r\n", b";; Keywords: A\n;; Keywords: B\n",
        b"@section Heading\n@code{value}\n", b"\"unterminated\n/*",
        b";; " + b"a"*256 + b"\n;; OK\n", b";; Keywords: " + b"q"*900,
        ";; café\n;; Keywords: Foo, é\n@chapter π".encode(), b"("*4097,
        b";; Keywords: q\t x\n;; Title \"quoted\"\n", b";;Keywords: title\n;; next\n",
    ]):
        file = corpus / f"case {i}.ny"
        file.write_bytes(data)
        file.chmod(0o440)
        parity("doc", "meta", file)
        for fmt in ["md", "man"]:
            parity("fmt", "--conv", "--format", fmt, "--input", file, "--name", "a b",
                   "--section", "5", PATH="")
    (corpus / "link.ny").symlink_to(file)
    nested = corpus.joinpath(*(["dir"]*12))
    nested.mkdir(parents=True)
    (nested / "deep.ny").write_text("f()\n")
    clones = corpus / "duplicates"
    clones.mkdir()
    for i, body in enumerate(["x+123", "x+123", "x+456", "y+123"]):
        (clones / f"{i}.ny").write_text(f"fn f{i}(int {body[0]}) int {{ {body} }}\r\n")
    (clones / "cap.ny").write_text("print(123)\n"*80)
    for mode in ["exact", "renamed", "literal", "near", "structural", "all"]:
        report = parity("fmt", "--dupes", "--dupes-match", mode, "--dupes-min-tokens",
                        "4", "--top", "2", "--json", clones)
        assert report[0] == 0 and json.loads(report[1])["profile"] == mode, report
    (clones / "sample.c").write_text("int foo(int x) { return x + 123; }\n")
    parity("fmt", "--dupes", "--dupes-cross-lang", "--dupes-match", "structural",
           "--dupes-min-tokens", "2", "--json", clones)
    parity("fmt", "--dupes", "--dupes-fail-on-new", "--json", corpus)
    for i in range(3):
        (clones / f"long{i}.ny").write_text(f"fn method{i}(int x) int {{ (x+123)*4+678-x*67 }}\n")
    scan = ("--dupes", "--dupes-match", "exact", "--dupes-min-tokens", "4",
            "--json", "--dupes-emit")
    baseline = corpus / "clone baseline.json"
    baseline.write_bytes(parity("fmt", *scan, clones)[1])
    assert json.loads(baseline.read_bytes())["clone_families"] > 0
    gate = (*scan, "--dupes-baseline", baseline, "--dupes-fail-on-new", clones)
    assert parity("fmt", *gate)[0] == 0
    baseline.write_text('{"stable_id": "cf-0000000000000000"}')
    new = parity("fmt", *gate)
    assert new[0] == 1 and json.loads(new[1])["baseline"]["new"] > 0
    target = corpus / "manual page"
    link = corpus / "manual link"
    link.symlink_to(target)
    source = corpus / "chapter.texi"
    source.write_bytes(b"@chapter Test\r\n@section Overview\n@code{title}")
    for dest in [target, link, corpus / "missing" / "manual"]:
        args = ["--conv", "--input", source, "--name", "a b", "-o", dest]
        def convert(engine):
            target.write_bytes(b"prior")
            target.chmod(0o640)
            result = invoke("fmt", args, engine, PATH="")
            return result, tree(corpus)
        assert convert("") == convert("fmt")
        assert link.is_symlink() and (target.stat().st_mode & 0o777) == 0o640
    target.unlink()
    args = ["--conv", "--input", source, "--name", "a b", "-o", target]
    expected_write = invoke("fmt", args)
    created = tree(corpus)
    target.unlink()
    assert invoke("fmt", args, "fmt") == expected_write and tree(corpus) == created
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        assert all(r == expected_write for r in pool.map(lambda _: invoke("fmt", args, "fmt"), range(8)))
    assert tree(corpus) == created
    parity("fmt", "--cloc", "--json", "--top", "2", corpus)
    parity("fmt", "--cloc", "--json", "core/verify")
    parity("fmt", "--cloc", file, "--color", "always", NO_COLOR="")
    parity("fmt", "--conv", "--input", corpus / "missing", "--name", "test")
    parity("doc", "meta", corpus / "missing")
    for q in ["pick", "seed tape", "tape|draw", "core.verify.pick", "π"]:
        parity("doc", "search", "--symbols", "--input", "core/verify.ny", q)
    out = parity("doc", "get", "--symbols", "--input", "core/verify.ny", "core.verify.pick")
    assert b"fn core.verify.pick(list t, int width) int" in out[1] and b"Draws in" in out[1], out
    parity("doc", "search", "--docs", "language")
    script = corpus / "script.ny"
    script.write_text("print(1)\n")
    parity("doc", "search", "--symbols", "--input", script, "absent")
    audit = corpus / 'audit "file".ny'
    audit.write_bytes(b'def DEAD = 1\nfn bad(x) {\n  def n = 2 / 0\n  return n\n}\n')
    for family in ["--types", "--bugs", "--constants", "--audit"]:
        parity("fmt", family, audit, PATH="")
        report = parity("fmt", family, "--json", audit, PATH="")
        assert json.loads(report[1])["schema"] == "ny-fmt.audit.v1"
    parity("fmt", "--check", "--verbose", corpus, PATH="")
    parity("fmt", "--check", "core/comp/tools", PATH="")
    parity("fmt", "--optimize", "--diff", clones, PATH="")
    parity("fmt", "--selftest")
    if (bin_dir / "ny").exists():
        for tool, args in [("fmt", ["--check", script]), ("doc", ["meta", script]),
                           ("test", ["bench-compare", base, candidate])]:
            assert invoke(tool, [tool, *args], tool, binary=bin_dir / "ny", PATH="") == invoke(tool, args, PATH="")
    if "--site" in sys.argv:
        dest = root / "site"
        site_args = ["-o", dest, "core/verify.ny"]
        expected = invoke("doc", site_args)
        assert expected[0] == 0 and (dest / "index.html").exists()
        reference = tree(dest)
        dest.rename(root / "reference")
        assert invoke("doc", site_args, "doc") == expected and tree(dest) == reference
        assert all(p.resolve().is_relative_to(dest) for p in dest.rglob("*"))
    for tool, args in [("fmt", ["--conv", "--input", file, "--name", "Demo"]),
                       ("doc", ["meta", file])]:
        isolated = root / ("ny-" + tool)
        shutil.copy2(bin_dir / isolated.name, isolated)
        expected = invoke(tool, args, binary=isolated, PATH="")
        assert invoke(tool, args, tool, binary=isolated, PATH="") == expected
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            assert all(x == expected for x in pool.map(
                lambda _: invoke(tool, args, tool, PATH=""), range(8)))
    # A successful worker exit with corrupt output must never publish it.
    created = tree(corpus)
    fake = root / "ny-tool-read"
    fake.write_text(f"#!{sys.executable}\nprint('corrupt')\n")
    fake.chmod(0o700)
    assert invoke("fmt", args=["--conv", "--input", source, "--name", "a b", "-o", target],
                  engine="fmt", binary=root / "ny-fmt") == expected_write
    assert tree(corpus) == created
    for tool, args in [("fmt", ["--check", corpus]), ("fmt", [*gate]),
                       ("test", ["bench-compare", base, candidate]),
                       ("perf", ["bench-compare", base, candidate])]:
        isolated = root / ("ny-" + tool)
        if not isolated.exists():
            shutil.copy2(bin_dir / isolated.name, isolated)
        assert invoke(tool, args, tool, binary=isolated, PATH="") == invoke(tool, args, PATH="")
    fake.write_text(f"#!{sys.executable}\nimport time\ntime.sleep(20)\n")
    start = time.monotonic()
    assert invoke("fmt", ["--check", corpus], "fmt", binary=root / "ny-fmt") == invoke("fmt", ["--check", corpus])
    assert 4.5 <= time.monotonic()-start < 12
    print("Worker parity passed")
    if "--bench" in sys.argv:
        print(f"shared worker={worker.stat().st_size}B")
        benchmark("fmt", ["--conv", "--input", file, "--name", "Demo"])
        benchmark("fmt", ["--cloc", "--json", "core/verify"])
        benchmark("doc", ["search", "--symbols", "--input", "core/verify.ny", "pick"])
        benchmark("fmt", ["--check", "core/comp/tools"])
        benchmark("perf", ["bench-compare", base, base])
        if (bin_dir / "ny-fuzz").exists():
            benchmark("fuzz", ["gen", "--profile", "va", "--seed", "3"])
