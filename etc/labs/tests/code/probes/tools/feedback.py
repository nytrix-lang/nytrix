"""Isolated integration probes for the semantic and fixture cache owners."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ny = Path(sys.argv[1]).resolve()
env = dict(os.environ, NO_COLOR="1", NY_UI_HEADLESS="1", NY_UI_BACKEND="none",
           NYTRIX_TEST_USE_STD_BC="0")


def run(*args, fail=False, contains="", **settings):
    start = time.perf_counter()
    r = subprocess.run([ny, *args], env={**env, **settings}, timeout=90,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    elapsed = (time.perf_counter() - start) * 1000
    assert (r.returncode > 0) == fail and r.returncode >= 0 and contains in r.stdout, (
        args, r.returncode, contains, r.stdout[-2200:])
    if args[0] == "check":
        print(f"{elapsed:.2f} ms wall", r.stdout.strip().splitlines()[-1])
    return r.stdout


def check(directory, modules, size):
    directory.mkdir()
    root = directory / "main.ny"
    root.write_text("".join(f'use "./m{i}.ny"\n' for i in range(modules))
                    + "fn root(int x) int { public0(x) }\n")
    for i in range(modules):
        (directory / f"m{i}.ny").write_text(
            "".join(f"fn _body{i}_{k}(int x) int {{ x + {k} }}\n" for k in range(size))
            + f"fn public{i}(int x) int {{ _body{i}_0(x) }}\n")
    leaf = directory / "m0.ny"
    original = leaf.read_text()
    run("check", root, contains="cache=miss")
    run("check", root, contains="cache=hit")
    leaf.write_text(original.replace("x + 0", "x + 42"))
    run("check", root, contains=f"hm-reused={modules}/{modules+1}")
    leaf.write_text(original + "fn added(int y) int { y }\n")
    run("check", root, contains=f"hm-reused=0/{modules+1}")
    if modules > 4:
        return
    run("check", "--warn=none", root, contains="cache=miss")
    run("check", root, NY_CHECK_TEST_FLAG="changed", contains="cache=miss")
    for p in (Path(env["NYTRIX_CACHE_DIR"]) / "check").glob("*.manifest"):
        p.write_bytes(b"ny-check-v1 deadbeef 0\ntruncated")
    run("check", root, contains="cache=miss")
    leaf.write_text(original + 'fn unused() int { "wrong" }\n')
    run("check", root, fail=True, contains="E1003")
    leaf.write_text(original)
    run("check", root, contains="cache=miss")
    leaf.rename(directory / "gone.ny")
    run("check", root, fail=True, contains="module not found")
    leaf.write_text(original)
    run("check", root)
    root.write_text('use "./m0"\nfn main() int { public0(1) }\n')
    run("check", root)
    (directory / "m0").mkdir()
    (directory / "m0/mod.ny").write_text(original)
    run("check", root, fail=True, contains="ambiguous")
    root.write_text('use core.os.services (Clock, now)\nfn sample(Clock c) int { now(c) }\nsample()\n')
    run("check", root, fail=True, contains="E1004")
    root.write_text("use core.os.services as s\ns.now(s.memory())\n")
    run("check", root, fail=True)
    root.write_text("use core.os.services as s\ns.now()\n")
    run("check", root, fail=True)
    root.write_text("use core.os.services as s\ns.manual()\n")
    run("check", root)
    provider = directory / "provider.ny"
    provider.write_text("use core.os.services (Clock, now)\nfn sample(Clock c) int { now(c) }\n")
    root.write_text('use "./provider.ny"\nuse core.os.services as s\nsample(s.manual())\n')
    run("check", root)
    provider.write_text("use core.os.services (Clock, now)\nfn sample(Clock c, int offset) int { now(c) + offset }\n")
    run("check", root, fail=True, contains="E1004")
    # A helper can gain a host dependency without changing its call sites.
    provider.write_text("@pure\nfn hidden() int { 1 }\n")
    contract = 'use "./provider.ny"\n@pure\nfn deterministic() int { BODY }\ndeterministic()\n'
    root.write_text(contract.replace("BODY", "hidden()"))
    run("check", root)
    provider.write_text("use core.os.time as time\nfn hidden() int { time.monotonic_ns() }\n")
    for call in ["hidden()", "def f=hidden f()", 'def d={"f":hidden} d["f"]()']:
        root.write_text(contract.replace("BODY", call))
        run("check", root, fail=True, contains="effect contract violation")
    root.write_text('fn identity(x) { x }\nfn unused() int { identity("bad") }\n')
    run("check", root, fail=True, contains="E1003")
    root.write_text('fn unused() int { "broken" }\n')
    run("check", leaf, root, fail=True, contains="E1003")


def shape(name, text):
    return f"""shape {name} {{
  family "runtime/compiler"
  generator "embedded"
  template ny-test-case
  expect compile_and_run
  source ny <<'NY'
{text}
NY
}}
"""


def fixtures(d):
    d.mkdir()
    helper = d / "helper.nshape"
    helper.write_text(shape("help", "fn answer() int { 7 }"))
    user = 'use "./helper.ny"\nassert(answer() == 7)'
    (d / "a.nshape").write_text(shape("first", user) + shape("other", "print(42)"))
    (d / "b.nshape").write_text(shape("second", user))

    def changed(count, skip, *args, **settings):
        run("test", "--changed", "--jobs", "3", *args, d,
            contains=f"affected={count} cached=0 skipped={skip}", **settings)

    changed(4, 0)
    changed(0, 4)
    helper.write_text(shape("help", "fn answer() int { 3+4 }"))
    changed(3, 1)
    (d / "unused.txt").write_text("no imports")
    changed(0, 4)
    changed(4, 0, NY_VERIFY_SEED="7")
    changed(4, 0, "--cold")
    (Path(env["NYTRIX_CACHE_DIR"]) / "test-results.tsv").write_text("corrupt\n")
    changed(4, 0)
    helper.write_text(shape("help", "fn answer() int { 8 }"))
    changed(3, 1, fail=True)
    helper.write_text(shape("help", "fn answer() int { 7 }"))
    changed(3, 1)
    helper.rename(d / "removed.nshape")
    run("test", "--changed", "--jobs", "2", d, fail=True)


def named(d):
    file = d / "quoted test.test.ny"
    file.write_text('use core\nuse core.os as os\ntest "scene" { assert(os.env("NYTRIX_TOOL_ENGINE")==nil) }\n')
    changed = ("test", "--changed", "--pattern", file.name)
    run(*changed, d, contains="affected=1 cached=0 skipped=0")
    run(*changed, d, contains="affected=0 cached=0 skipped=1")
    run("test", "--changed", file, contains="affected=1 cached=0 skipped=0")
    run("test", "--bin", ny, "--pattern", file.name, d, NYTRIX_TOOL_ENGINE="test", contains="1 passed")
    file.write_text('''use core
use core.verify as v
use core.os.time (sleep)
use core.verify.runner as vr
;{ ignored
test "comment" { }
};
fn planted(list t) bool { v.pick(t,100) < 13 }
test "prop" tag "bug" { _ = vr.check_property(planted) }
test "prop extra" skip "pending" { panic("not selected") }
test "budget" budget 0 { def p = malloc(42) free(p) }
test "slow" timeout 1 { _ = sleep(4) }
''')
    listing = run("test", "--list", file, contains="skipped: pending")
    assert ":comment" not in listing
    run("test", "-k", "missing", file, fail=True, contains="no matching")
    out = run("test", "--tag", "bug", "--seed", "3", "--seeds", "2", "--trials", "2",
              file, fail=True, contains="Replay: ny test --replay nv1.3.100.13")
    assert "prop extra" not in out
    run("test", "--replay", "nv1.3.100.13", str(file)+":prop", fail=True, contains="nv1.3.100.13")
    run("test", "--replay", "nv1.3.1.1", file, fail=True, contains="invalid replay")
    run("test", "-k", "budget", file, fail=True, contains="allocation budget")
    run("test", "-k", "slow", file, fail=True, contains="timeout=1s")
    for decl in ['test "dup" {} test "dup" {}', 'test "a" timeout 0 {}',
                 'test "a" budget -2 {}', 'test "a" tag "" {}', 'test "a" {']:
        file.write_text(decl)
        run("test", "--list", file, fail=True, contains="invalid or duplicate")


def runner_argv(d):
    dest = d / "output dir"
    run("test", "capture-matrix", "--dry-run", "--out", dest, "--theme", "blue green",
        contains="blue-green-640x480")
    run("test", "capture-matrix", "--dry-run", "--out", dest, "--theme", "../escape", fail=True)
    assert not dest.exists()
    atoms = d / "reader's atoms.nshape"
    args = ("test", "--bin", ny, "--reader-atoms", atoms)
    atoms.write_text("no block")
    run(*args, fail=True, contains="missing 'atoms {' block")
    atoms.write_text(r'''atoms {
    atom quote {
      source "use core\nprint(\"it's fine\")"
      expect "it's fine"
    }
    atom reject {
      source "1+*"
      diagnostic "expected expression after dereference"
    }
}''')
    run(*args, contains="2 passed")
    atoms.write_text(atoms.read_text().replace("expected expression", "wrong diagnostic"))
    run(*args, fail=True, contains="1 failed")


def pkg_caps(d):
    d.mkdir()
    def mk(name, manifest_extra, body):
        p = d / name
        p.mkdir()
        extra = f', "capabilities": {manifest_extra}' if manifest_extra is not None else ""
        (p / "ny.pkg.json").write_text(f'{{"schema": "ny.pkg.v1", "name": "{name}", "version": "0.1.0"{extra}}}')
        (p / "mod.ny").write_text(body)
        return p
    pure = mk("pure_pkg", "[]", ";; extern fn ignored()\nfn add(int a, int b) int { a + b }\n")
    ffi_ok = mk("ffi_ok", '["ffi"]', 'extern fn puts(str s) int\n')
    cb_ok = mk("cb_ok", '["ffi", "callback"]', 'extern fn reg(any f) int\n@callback\nfn cb() int { 1 }\n')
    ffi_bad = mk("ffi_bad", "[]", 'extern fn puts(str s) int\n')
    cb_bad = mk("cb_bad", '["ffi"]', '@callback\nfn cb() int { 1 }\n')
    legacy = mk("legacy_pkg", None, 'extern fn puts(str s) int\n')
    run("pkg", "audit", pure, contains="audit ok")
    run("pkg", "audit", ffi_ok, contains="audit ok")
    run("pkg", "audit", cb_ok, contains="audit ok")
    run("pkg", "audit", ffi_bad, fail=True, contains='"ffi"')
    run("pkg", "audit", cb_bad, fail=True, contains='"callback"')
    run("pkg", "audit", legacy, fail=True, contains='"ffi"')
    # Install checks: legacy allowed without --strict-caps, rejected with strict
    app = d / "app"
    app.mkdir()
    (app / "ny.pkg.json").write_text('{"schema": "ny.pkg.v1", "name": "app", "version": "0.1.0"}')
    run("pkg", "add", "--manifest", app / "ny.pkg.json", "--root", app / "mods", "legacy_pkg", legacy)
    run("pkg", "add", "--manifest", app / "ny.pkg.json", "--root", app / "mods2", "ffi_bad", ffi_bad, fail=True, contains='"ffi"')
    run("pkg", "add", "--manifest", app / "ny.pkg.json", "--root", app / "mods3", "legacy_pkg2", legacy,
        NYTRIX_PKG_STRICT_CAPS="1", fail=True, contains='"ffi"')
    run("pkg", "add", "--manifest", app / "ny.pkg.json", "--root", app / "mods4", "cb_ok", cb_ok,
        NYTRIX_PKG_STRICT_CAPS="1")


with tempfile.TemporaryDirectory() as work:
    tmp = Path(work)
    env["NYTRIX_CACHE_DIR"] = str(tmp / "cache")
    check(tmp / "small", 3, 3)
    check(tmp / "large", 48, 64)
    fixtures(tmp / "suite")
    (tmp / "named").mkdir()
    named(tmp / "named")
    runner_argv(tmp)
    pkg_caps(tmp / "pkgs")
    print("Feedback probes passed")
