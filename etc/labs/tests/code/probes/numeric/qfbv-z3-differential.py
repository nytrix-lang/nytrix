#!/usr/bin/env python3
"""Manual external Z3 4.x timing oracle for native-smt-qfbv-benchmark.nshape.

Run with `python3 etc/labs/tests/code/probes/numeric/qfbv-z3-differential.py`.
Requires the separately installed `z3-solver` Python package.  No networking
or repository build step is needed; this is intentionally not an .nshape CI
test, and all SAT models and UNSAT statuses are checked below.
"""

import resource
import time

import z3


def ns() -> int:
    return time.perf_counter_ns()


def run_fixed() -> tuple[float, float, float, float]:
    start = ns()
    x, y = z3.BitVec("x", 12), z3.BitVec("y", 12)
    solver = z3.Solver()
    solver.add(x == 731, y == 19, x * y == 1601)
    sat_setup = ns()
    assert solver.check() == z3.sat
    model = solver.model()
    assert model.eval(x).as_long() == 731 and model.eval(y).as_long() == 19
    sat_check = ns()
    impossible = z3.Solver()
    impossible.add(x == 731, y == 19, x * y == 1602)
    unsat_setup = ns()
    assert impossible.check() == z3.unsat
    unsat_check = ns()
    return tuple(
        (b - a) / 1e6
        for a, b in (
            (start, sat_setup),
            (sat_setup, sat_check),
            (sat_check, unsat_setup),
            (unsat_setup, unsat_check),
        )
    )


def run_symbolic() -> tuple[float, float, float, float]:
    start = ns()
    x, y = z3.BitVec("free_x", 12), z3.BitVec("free_y", 12)
    solver = z3.Solver()
    solver.add(x * y == 1601)
    sat_setup = ns()
    assert solver.check() == z3.sat
    model = solver.model()
    xv = model.eval(x, model_completion=True).as_long()
    yv = model.eval(y, model_completion=True).as_long()
    assert (xv * yv) % 4096 == 1601
    sat_check = ns()
    impossible = z3.Solver()
    impossible.add(x * y == 1601, (x & z3.BitVecVal(1, 12)) == 0)
    unsat_setup = ns()
    assert impossible.check() == z3.unsat
    unsat_check = ns()
    return tuple(
        (b - a) / 1e6
        for a, b in (
            (start, sat_setup),
            (sat_setup, sat_check),
            (sat_check, unsat_setup),
            (unsat_setup, unsat_check),
        )
    )


if __name__ == "__main__":
    print(f"[z3-version] {z3.get_version_string()}")
    for iteration in range(5):
        for name, run in (("fixed", run_fixed), ("symbolic", run_symbolic)):
            setup_sat, check_sat, setup_unsat, check_unsat = run()
            rss_kib = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
            print(
                f"QFBV_BENCH z3 mode={name} iter={iteration} "
                f"sat_setup_ms={setup_sat:.3f} sat_check_ms={check_sat:.3f} "
                f"unsat_setup_ms={setup_unsat:.3f} "
                f"unsat_check_ms={check_unsat:.3f} rss_kib={rss_kib}"
            )
