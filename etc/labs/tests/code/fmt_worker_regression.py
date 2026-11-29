#!/usr/bin/env python3
"""Linux fault injection for the compiled ny-fmt audit worker pool."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    fmt = Path(sys.argv[1]).resolve() / "ny-fmt"
    # Keep the compiler and fixture artifacts under the caller's build tree.
    with tempfile.TemporaryDirectory(prefix="fmt-fault-", dir=fmt.parent) as td:
        root = Path(td)
        source = root / "fault.c"
        source.write_text(r'''#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static int armed;
static int starts;
static void hit(void) { (void)write(2, "injected worker failure\n", 24); }
long sysconf(int name) {
    long (*real)(int) = dlsym(RTLD_NEXT, "sysconf");
    if (name == _SC_NPROCESSORS_ONLN) { armed = 1; return 4; }
    return real(name);
}
void *calloc(size_t n, size_t s) {
    void *(*real)(size_t,size_t) = dlsym(RTLD_NEXT,"calloc");
    const char *mode = getenv("FMT_FAULT");
    if (armed && mode && !strcmp(mode,"calloc") && n == 4) {
        armed=0; hit(); errno=ENOMEM; return NULL;
    }
    return real(n,s);
}
void *malloc(size_t n) {
    void *(*real)(size_t) = dlsym(RTLD_NEXT,"malloc");
    const char *mode = getenv("FMT_FAULT");
    if (armed && mode && !strcmp(mode,"malloc") && n == 4*sizeof(pthread_t)) {
        armed=0; hit(); errno=ENOMEM; return NULL;
    }
    return real(n);
}
int pthread_create(pthread_t *t,const pthread_attr_t *a,
                   void *(*f)(void *),void *arg) {
    const char *mode = getenv("FMT_FAULT");
    if (mode && (!strcmp(mode,"thread") || (!strcmp(mode,"partial") && starts++ >= 2))) {
        hit(); return EAGAIN;
    }
    int (*real)(pthread_t *,const pthread_attr_t *,void *(*)(void *),void *) =
        dlsym(RTLD_NEXT,"pthread_create");
    return real(t,a,f,arg);
}
''')
        shim = root / "fault.so"
        subprocess.run(["cc", "-shared", "-fPIC", str(source), "-o", str(shim), "-ldl"], check=True)
        samples = root / "samples"
        samples.mkdir()
        for i in range(24):
            (samples / f"case{i:02}.ny").write_text(f"fn sample_{i}(x) {{ return x + 1 }}\n")
        def audit(mode):
            env = dict(os.environ, LD_PRELOAD=str(shim), FMT_FAULT=mode)
            p = subprocess.run([str(fmt), "--audit", "--json", str(samples)],
                               env=env, capture_output=True, text=True, timeout=30)
            assert p.returncode == 0, (mode, p.returncode, p.stderr)
            if mode != "none":
                assert "injected worker failure" in p.stderr, (mode, p.stderr)
            result = json.loads(p.stdout)
            assert result["files"] == 24 and result["findings"] > 0, result
            return result
        expected = audit("none")
        for mode in ("calloc", "malloc", "thread", "partial"):
            actual = audit(mode)
            assert actual == expected, (mode, actual, expected)
            print(f"{mode}: complete audit matches normal execution")


if __name__ == "__main__":
    main()
