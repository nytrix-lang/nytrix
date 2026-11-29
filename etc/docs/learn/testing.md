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
