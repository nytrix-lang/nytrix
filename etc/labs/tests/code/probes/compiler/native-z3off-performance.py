#!/usr/bin/env python3
"""Alternating compiler-latency/RSS comparison for a matched Z3-on/off build.

Run with:
  python3 etc/labs/tests/code/probes/compiler/native-z3off-performance.py \
      build/release/ny-full build/native-z3off-current/ny-full

The result measures equivalent Nytrix source compilation, not solver-theory
parity or native SMT throughput. The binaries must come from the same tree.
"""

import os
import random
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path


CASES = {
    "arithmetic": (
        ["-O2", "-std", "none", "--run=none", "-c"],
        "fn accumulate(int n) int { mut total=0 mut i=0 while i<n { total+=i*i+3 i+=1 } total }\n"
        "#main { print(accumulate(20)) }",
    ),
    "proof-auto": (
        ["-O2", "--run=none", "--type-solver=auto", "-c"],
        'use core\nassert_compile(5 < 6, "bound")\n'
        'assert_compile(5 >= 5, "equal")\n',
    ),
}


def compile_once(binary, flags, source):
    # wait4 returns resource usage for this exact child (RUSAGE_CHILDREN would
    # accumulate across warmups), without depending on GNU /usr/bin/time.
    with tempfile.TemporaryFile(mode="w+") as errors:
        start = time.perf_counter()
        process = subprocess.Popen(
            [str(binary), *flags, source], stdout=subprocess.DEVNULL, stderr=errors
        )
        _, status, usage = os.wait4(process.pid, 0)
        process.returncode = os.waitstatus_to_exitcode(status)
        seconds = time.perf_counter() - start
        errors.seek(0)
        diagnostic = errors.read()
    if process.returncode:
        raise RuntimeError(f"{binary}: exit={process.returncode} {diagnostic[-1200:]}")
    return seconds, int(usage.ru_maxrss)


def main(argv):
    if len(argv) != 3:
        raise SystemExit("usage: native-z3off-performance.py /path/to/linked-ny-full /path/to/no-z3-ny-full")
    binaries = {
        "linked": Path(argv[1]).resolve(),
        "no-z3": Path(argv[2]).resolve(),
    }
    rng = random.Random(21028)
    for case_name, (flags, source) in CASES.items():
        for binary in binaries.values():
            compile_once(binary, flags, source)
        order = list(binaries) * 5
        rng.shuffle(order)
        observed = {label: [] for label in binaries}
        for label in order:
            observed[label].append(compile_once(binaries[label], flags, source))
        print(f"CASE {case_name} 5 warmed samples per binary")
        for label, rows in observed.items():
            median_s = statistics.median(row[0] for row in rows)
            median_rss = statistics.median(row[1] for row in rows)
            print(f"  {label}: median_wall_s={median_s:.4f} median_peak_rss_kb={int(median_rss)} "
                  f"samples_s={[round(r[0], 4) for r in rows]}")
        t_linked = statistics.median(row[0] for row in observed["linked"])
        t_native = statistics.median(row[0] for row in observed["no-z3"])
        print(f"  no-z3/linked median compile latency ratio={t_native/t_linked:.3f}x")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
