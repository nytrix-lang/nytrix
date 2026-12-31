<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":470,"summary":"Build, install, and diagnose Nytrix with the repository build driver."} -->
# Build Nytrix

Use the repository's `./make` driver for normal builds. It owns build
configuration, generated artifacts, and tool dependencies.

Prerequisites: the C compiler, build system, and dependencies reported by
`./make doctor`.

Skip this page if an installed compiler already meets your needs; begin with
[Start](start.md).

## Common commands

```bash
./make --help
./make all
./make bin
./make env
./make doctor
./make targets
./make install
./make docs
```

`all` builds the compiler, standard library, and tools; `bin` builds the Ny
executable. `env`, `doctor`, and `targets` report the active toolchain,
dependencies, and cross-target guidance. Use `./make help <command>` for the
options of a specific command.

## Build configuration

Keep separate build directories for different compilers, targets, or
instrumentation settings. Use the driver unless you need a CMake option that it
does not expose; in that case, record the exact configure arguments and build
directory so the result can be reproduced. Do not reuse a build tree after
changing toolchain or ABI settings without reconfiguring it.

Build output belongs under `build/`. Do not edit generated binaries, object
files, or cached compiler artifacts as source.

## Install and verify

Use the install command for a local installation and confirm the installed
compiler can find its core library:

```bash
./make install
ny --version
ny -c 'use core
print(1 + 1)'
```

For prefix selection, uninstall behavior, or cross-compilation options, check
`./make help install` and `./make help cross` rather than copying a command from
a different build configuration.

## Common failures

| Failure | Check |
| --- | --- |
| Missing compiler or linker | Run `./make doctor`, install the reported host development tools, and rebuild. |
| Wrong binary after a source change | Run `./make bin` from the repository root; use `./make env` to check `PATH`. |
| Target mismatch | Check `./make targets` and the native target matrix before changing ABI flags. |
| Unexpected cached result | Use the documented cache controls for the failing path; preserve unrelated build data. |

See [Tooling](tooling.md) for format/test commands and
[Troubleshooting](debugging.md#troubleshooting) for source and runtime diagnostics.

## Compiler builds and test binaries

The broader repository workflow also exposes `./make check`, the benchmark
commands `./make bench` and `./make bench NAME`, and direct fixture execution
with `build/release/ny-test PATH`. Use `./make help check` or `./make help bench` for the current options. `ny -time --run=none FILE.ny` separates
compiler phases without running the program.

When CMake has already configured a vendored LLVM build, a narrow rebuild can
use its `llvm-config` explicitly:

```bash
LLVM_CONFIG=$PWD/build/vendor/bin/llvm-config \
  ninja -C build/release ny ny-full nyc ny-test core
```

`./make check` snapshots compiler binaries when it starts and fingerprints the
generated core library. Do not rebuild those binaries or edit `core/` while
that check is running. When investigating a compiler change, cached native,
AOT, JIT, or stencil artifacts can reuse old output; disable the relevant
cache, and source/bitcode caches too for a cold frontend measurement. For an
alternate full compiler, pass `--bin PATH` and set
`NYTRIX_TEST_NY_FULL_BIN=PATH`; check the runner's `[bin]` line to confirm
which binary the fixture actually used.

Fixture timeouts are declared in each `.nshape`. UI fixtures need enough time
for their real setup. A replay that exits zero after reporting a failure may
have timed out under load, so inspect the log and timeout status before
counting it as a pass.

For shell pipelines in zsh, use `$pipestatus`; zsh does not apply Bash-style
word splitting to an unquoted variable. Avoid `pkill -f` for a process launched
from the current shell because its pattern may match that shell too.

Next:

- [Testing](debugging.md#testing) — run focused compiler and runtime checks.
- [Tooling](tooling.md) — use compiler and formatter commands.
- [Troubleshooting](debugging.md#troubleshooting) — diagnose a failing command.
