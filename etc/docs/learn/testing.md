<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":190,"summary":"Write executable checks and run the fixture that covers the behavior and target you need."} -->
# Testing

A Nytrix test is a program that checks an observable result and exits nonzero
when the result is wrong. Keep the smallest useful assertion close to the
behavior under test.

Prerequisites: a Nytrix compiler; repository fixture commands require the
project checkout and build tools.

Skip this guide if you only need to run one program; begin with
[Start](start.md). Use this page for reproducible assertions and repository
fixtures.

## A focused program check

```ny
use core

fn sum(int a, int b) int { a + b }

assert_eq(sum(19, 23), 42, "sum")
```

Run it directly while developing:

```bash
ny path/to/check.ny
```

## Run repository fixtures

Use the fixture runner for compiler, runtime, and standard-library regressions:

```bash
./make test --pattern path-or-name
./make test --with-stdlib --pattern module-or-path
```

`./make help test` lists suite options. A focused pattern avoids an unrelated
full-suite run; the fixture itself declares expected compile/run behavior and
any required flags. Use the fixture path linked from the relevant specification
when checking a language boundary.

For a route-specific behavior, run the fixture with the same backend and
options your program will use. `ny` on the default route does not prove
`--native-only`, Wasm, or browser behavior. Browser changes use
`./make web-test`; C frontend and target-link checks have their own registered
tests.

## The check gate

`./make check` is the full fail-closed gate: hygiene, format, parse and audit
reports, the C frontend CTests (in parallel, overlapped with the fixtures),
the cold fixture suite with stdlib and replay coverage, then benchmarks.

`./make check --quick` is budgeted local feedback, not a substitute for the
full gate. It runs fixtures you changed, fixtures whose paths share a word
with changed sources, the fastest fixture of every test directory, and then
the least recently run fixtures, until the estimated CPU time fills
`NYTRIX_CHECK_BUDGET` seconds (default 60) per job. Repeated quick checks
rotate through the whole suite.

Both runs lower their CPU and I/O priority and size parallelism from free
memory (about a quarter of the logical CPUs, at most 12 jobs, and at most 6
concurrent UI fixtures), so a suite run does not freeze the desktop. Ask for
more with `-j N` or `NYTRIX_TEST_JOBS`; `NYTRIX_TEST_MEM_RESERVE_GIB` changes
how much memory stays free for the host.

Keep fixtures cheap: one compile of the UI stack costs 10-30 CPU-seconds.
Most UI probes run only `--native-only -O0`; a small representative set
(`cpu-scissor`, `fontstash-layout`, `gui-layout-route-parity`,
`gui-toolkit-widgets`, `render-terminal`, `vg-golden`, `vk-rounded-shadow`)
keeps the full `-O0`/`-O3`/MCJIT route matrix. Add a route row only when the
fixture checks route-specific behavior.

## Add a regression

- Put language and runtime fixtures under `etc/labs/tests/` using the existing
  `.nshape` conventions.
- Make the fixture assert the user-visible result or expected diagnostic, not
  an implementation detail that does not affect the contract.
- Add a negative case when the change defines a rejection boundary.
- Keep generated inputs deterministic and bounded.
- Run the exact new fixture first, then the appropriate surrounding suite.

A fixture pass proves only its declared source, flags, executor, and assertions.
See [Implementation status](status.md) for current coverage limits and
[Contributing](../CONTRIBUTE.md) for compiler change workflow.

## Run one fixture directly

The built test runner accepts a file or directory path:

```bash
build/release/ny-test etc/labs/tests/path/to/case.nshape
```

For bench fixtures, `./make bench NAME` runs the repository benchmark path.
Compiler-phase timing is separate: `build/release/ny -time --run=none
FILE.ny` compiles without executing the program. Keep the compiler binary and
core inputs fixed while a suite is running; the standard check snapshots
binaries at startup. If testing a relocated full compiler, supply `--bin PATH`
and set `NYTRIX_TEST_NY_FULL_BIN=PATH`, then confirm the runner's `[bin]`
record.

A timeout is not a successful result. Check a fixture's declared timeout and
its replay log, especially for UI or compositor tests where setup time varies.

Next:

- [Tooling](tooling.md) — compiler and formatter commands.
- [Troubleshooting](troubleshooting.md) — classify failures.
- [Implementation status](status.md) — check route-specific coverage.
