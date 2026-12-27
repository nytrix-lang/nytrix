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

For a bounded C differential fuzz run, use `ny-fuzz run --gen builtin
--jobs 1 --memory-mib 1024 --strict`. The address-space cap is inherited by
the compiler, reference programs, and their children. It applies per process,
so keep the job count low when memory is shared with another build.

### Rerun changed cases

Use a directory and a pattern to select a file while retaining dependency
tracking. For example, run the following command twice without edits and
check the second run for `affected=0` and `skipped=2`.

```bash
ny test --changed --pattern scene.test.ny etc/labs/tests/code/probes/ui
```

Naming a file or case explicitly forces it to run even with `--changed`.
Use this form when reproducing a failure.

## The check gate

`./make check` is the full fail-closed gate: hygiene, format, parse and audit
reports, the C frontend and artifact CTests (overlapped with the fixtures),
the cold fixture suite with stdlib and replay coverage, then benchmarks. In
the gate, benchmarks check C/Ny/LLVM parity with one parallel sample each
and write `bench-parity.md` beside the check reports; `./make bench` takes
the real timings.

`./make check --quick` is budgeted local feedback, not a substitute for the
full gate. It runs fixtures you changed, fixtures whose paths share a word
with changed sources, the fastest fixture of every test directory, and then
the least recently run fixtures, until the estimated CPU time fills
`NYTRIX_CHECK_BUDGET` seconds (default 60) per job. Repeated quick checks
rotate through the whole suite. `./make test --files-from LIST` runs an
explicit list of fixture paths.

Suite runs lower their CPU and I/O priority (`NYTRIX_TEST_NO_NICE=1` keeps
the normal priority) and size parallelism from the host: three eighths of
the logical CPUs (at most 36), bounded by free memory, with at most
`min(16, CPUs / 6)` concurrent UI fixtures. 15% of RAM (1.5-10 GiB) stays
free for the host. Ask for more with `-j N` or `NYTRIX_TEST_JOBS`;
`NYTRIX_TEST_MEM_RESERVE_GIB` changes the reserve. Fixtures that take 20 s
or more and have several route rows run each row as its own job
(`NYTRIX_TEST_SPLIT_VARIANTS=0` turns that off), and `requires_tools` in a
shape skips a fixture when a tool such as `qemu-arm` is missing.

Keep fixtures cheap: one compile of the UI stack costs 10-30 CPU-seconds.
Add a route row only when the fixture checks route-specific behavior.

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

### Native analysis and protocol probes

Use the native SMT, emulator, and protocol shapes to test the supported
operations and their rejection paths:

```bash
./make test --cold --pattern native-smt-soundness-regression
./make test --cold --pattern native-emulator-architecture-matrix
./make test --cold --pattern protocols-regression
```

Protocol fixtures under `etc/labs/tests/code/probes/net/` cover local peers
and parser inputs. Cross-engine parity and external service interoperability
need separate checks. See [Networking](networking.md#protocol-coverage) for
the current evidence.

### Native decoders

Exercise each materially different stream layout with a small reference file.
For example, the JPEG fixtures under `etc/assets/images/tests`
include both noninterleaved scans and restart markers. Compare decoded samples
or pixels with the reference output. Add bounded malformed-input fixtures for
changes to framing, length validation, or allocation limits. An ordinary file
exercises the decoding path it uses, while each malformed input checks a
specific rejection boundary.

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
