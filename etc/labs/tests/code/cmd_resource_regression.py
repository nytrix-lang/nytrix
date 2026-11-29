#!/usr/bin/env python3
"""Command resource-failure regression; run with directory containing nyr/ny-perf."""
import collections
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def run(args, **kw):
    return subprocess.run([str(a) for a in args], capture_output=True,
                          text=True, timeout=60, **kw)


def main():
    build = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory(prefix="ny-cmd-resource-") as temp:
        root = Path(temp)
        # Match only the specific CLI allocations by element count/size.
        # A one-function module requests 10 pointer slots for its linker argv.
        shim = root / "fault.c"
        shim.write_text(r'''#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
void *calloc(size_t n, size_t s) {
    void *(*real)(size_t,size_t) = dlsym(RTLD_NEXT,"calloc");
    const char *mode = getenv("NY_TEST_FAIL_ARGV");
    if (mode && n == 10 && s == sizeof(void *)) {
        unsetenv("NY_TEST_FAIL_ARGV"); errno = ENOMEM; return NULL;
    }
    return real(n,s);
}
int pthread_create(pthread_t *t, const pthread_attr_t *a,
                   void *(*f)(void *), void *arg) {
    if (getenv("NY_TEST_FAIL_THREAD")) return EAGAIN;
    int (*real)(pthread_t *,const pthread_attr_t *,void *(*)(void *),void *) =
        dlsym(RTLD_NEXT,"pthread_create");
    return real(t,a,f,arg);
}
''')
        so = root / "fault.so"
        subprocess.run(["cc", "-shared", "-fPIC", str(shim), "-o", str(so), "-ldl"], check=True)
        module = root / "main.nyr"
        module.write_text("fn main() int { return 0 }\n")
        normal = run([build / "nyr", "run", module])
        assert normal.returncode == 0, normal.stderr
        result = run([build / "nyr", "build", module, "-o", root / "out"],
                     env=dict(os.environ, LD_PRELOAD=str(so), NY_TEST_FAIL_ARGV="1"))
        assert result.returncode == 1 and "out of memory building argument list" in result.stderr, result
        # Long but valid paths exercise bounded command logging. Fake tools
        # avoid real compilation, while the actual worker/manifest path runs.
        fixtures = root / "etc/labs/tests/bench"
        fixtures.mkdir(parents=True)
        for i in range(40):
            (fixtures / f"fixture-{i:02}.nshape").write_text("source ny <<'NY'\nprint(1)\nNY\n")
        longdir = root
        for _ in range(6):
            longdir /= "x" * 180
        longdir.mkdir(parents=True)
        fake = longdir / "compiler"
        fake.write_text("#!/bin/sh\nexit 0\n")
        fake.chmod(0o755)
        for fault in (False, True):
            out = root / ("fallback" if fault else "parallel")
            env = dict(os.environ)
            if fault:
                env.update(LD_PRELOAD=str(so), NY_TEST_FAIL_THREAD="1")
            result = run([build / "ny-perf", "bench", "--root", root,
                          "--out", out, "--ny", fake, "--ny-test", fake,
                          "--nyc", fake, "--asm-all", "--asm-jobs", "12",
                          "--asm-refresh", "--timeout", "5"], env=env)
            assert result.returncode == 0, result.stderr
            commands = json.loads((out / "manifest.json").read_text())["commands"]
            counts = collections.Counter((c.get("fixture"), c["route"]) for c in commands)
            assert counts == collections.Counter({**{(f"fixture-{i:02}", route): 1 for i in range(40) for route in ("nyr", "llvm")}, (None, "native"): 1}), counts
        print("command resource regressions passed")


if __name__ == "__main__":
    main()
