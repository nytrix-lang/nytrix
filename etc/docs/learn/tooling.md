<!-- nytrix-doc: {"audience":"user","featured":false,"group":"learn","order":170,"summary":"Use the compiler, formatter, test runner, library lookup, and target checks."} -->
# Tooling

Use `./make` for repository builds and test suites; use `ny` for source-level
commands. Start with these help commands when you need the installed options.

Prerequisites: an installed Nytrix compiler; `./make` commands also require the
repository checkout.

Skip the sections for workflows you do not use. [Start](start.md) covers the
minimal compile-and-run path.

```bash
./make --help
ny --help
ny --help all
ny --help short
ny --help emit
ny doc --help
```

`ny --help` is the short overview. The full canonical flag list, accepted
values, and option groups come from the registry via `ny --help all`; focused
references use `ny --help TOPIC`. `ny --help short` documents global
shortcuts and option-family clusters.

## CLI configuration

Nytrix reads options in this order: built-in defaults, the user file at
`~/.config/nytrix/ny.toml`, the project file `./ny.toml`,
`NYTRIX_FLAGS` (or `NY_FLAGS` when the primary variable is unset or empty), and
then explicit CLI arguments. `-n` / `--print-flags=json` shows canonical
arguments, per-source provenance, and the program-argument boundary.

These files use a limited TOML-compatible syntax: `[options]` (or `[flags]`)
uses option names without dashes; `[alias]` is supported only in the user file.
For example:

```toml
[options]
run = "none"
opt-level = 2

[alias]
dbg = "-Dnv -Ea -vv"
```

Use `ny +dbg file.ny` to expand a user alias. Built-in presets cannot be
overridden by aliases. Project configuration cannot set registry-marked
code-execution or path-injection flags unless `--trust-config` appears on the
CLI before the program input. `NYTRIX_FLAGS` and `NY_FLAGS` are quoted
option-only argument lists; they cannot carry program arguments or `--`.

## Run and inspect

```bash
ny file.ny
ny -c 'print(1 + 1)'
ny --run=aot file.ny
ny --output=app file.ny
ny --native-only file.ny
```

These commands exercise different paths. See [Execution routes](status.md#execution-routes)
before treating a successful run as evidence for another backend.
Successful executable, object, bitcode, and assembly saves report the output
path and size; larger files include both KB/MB and the exact byte count.
Ordinary compilation defaults to `-O2` with size-oriented native code
generation. Use `-O0` to disable optimization explicitly; the interactive REPL
keeps its unoptimized startup behavior.

For a compact ELF/Linux executable with host LTO and stripping, use:

```bash
ny --release --opt=lto --output=app file.ny
```

On ELF/Linux, `--release` selects size-oriented native code generation,
compiles the Nytrix runtime with `-Os`, omits its frame pointers and unwind
tables, requests section garbage collection at link time, disables the build
ID, and strips the result. `-flto` also enables host LTO for runtime
compilation and the final link on non-Windows hosts. LTO can increase compile
time and does not remove the CRT or libc. Size-optimized ELF links also remove
the remaining `.eh_frame`, `.eh_frame_hdr`, `.sframe`, and `.comment` sections;
this disables native stack unwinding/debug frame inspection for those outputs.

For AOT output, `--mode=bare` supports inline source and source files on Linux
x86-64 and AArch64. String and signed-integer `print` calls encode `write` syscalls
directly into the bare ELF and link without a host assembler; simple constant
`print`/`eprint`/no-op programs use direct syscalls, and dependency-free native
programs use the in-process ELF linker and encoded startup. Native signed
integer output formats values directly into a stack buffer; typed-buffer
allocation, length, signed index reads, and typed `pop` also use direct
machine-code lowering in supported x86-64 bare programs. Raw `memcpy`,
`memset`, and `memcmp` also use direct byte loops. Invalid typed-list
indexes exit with status 1 rather than entering libc bounds handling. Other runtime-backed x86-64 programs can still use an
assembled syscall-only startup and runtime shim. On Linux AArch64,
constant-output programs use direct `write` syscalls, and dependency-free NyR
programs use the in-process ELF linker with an AArch64 entry stub.
Runtime-backed AArch64 code can also print signed
64-bit integers and constant booleans, using per-function stack scratch and
direct `write` syscalls, and `ticks()` uses the `clock_gettime` syscall. Bare
output has no CRT, libc, or interpreter.
Integer/boolean conversion, string/integer/boolean `print`/`eprint` output,
monotonic nanosecond ticks, typed buffers, and basic `malloc`/`free` use
syscall shims backed by anonymous `mmap` on x86-64; allocations are
zero-filled. AArch64 additionally supports signed integer and constant-boolean
formatting, `ticks()`, and basic `malloc`/`free` via `mmap`/`munmap`, alongside
constant output, dependency-free NyR programs, and typed `i64buf_new`
allocation with direct memory loads/stores. Bare AArch64 `print` borrows static
C-string literals directly, without constructing managed strings. Bare AArch64
`eprint` supports
string, integer, and boolean arguments; its C-string length and fd-write helpers
are emitted as Linux syscalls. Raw AArch64 byte copy, fill, and compare helpers
are emitted directly. Numeric list literals can be
cloned into bare mappings, with positive/negative scalar index reads without
the managed handle registry. Native-list length and raw `pop` lower to shared
NYIR memory/control-flow operations; pop updates the count and returns the
removed value. An invalid index exits with status 1. Dynamic-list operations
that still require managed runtime helpers remain unsupported in bare mode.
Among managed-string operations, bare mode supports C-string conversion,
concatenation, equality, comparison, `str.chr`, and `str.repeat`. The embedded
payload supports floating-point conversion and output on Linux x86-64 and
AArch64. External libraries and operations without a bare runtime
implementation remain unsupported. Other execution routes
retain the bare runtime policy and are not freestanding.

## NYR instruction listing

Use `--vm-disasm` to inspect NYR instructions produced for a source program or
loaded from an NYR bundle. Function names are sorted; each instruction line
includes its operation and available ABI/source annotations.

```bash
ny --vm-disasm file.ny
ny --vm-disasm=helper file.ny
ny --mode=bare --vm-disasm file.ny
```

The optional filter matches part of a function name. This is an instruction
listing, not native machine-code disassembly or a trace of the branches taken
at runtime.

For source inspection without execution, use `ny --dump-ast file.ny` or
`ny --dump-ast=typed,filter=name file.ny`.
The [debugging guide](debugging.md#ast-inspection) explains the tree and checks.

## Format and test

```bash
ny fmt --check file.ny
ny fmt --fix file.ny
./make test --pattern path-or-name
./make web-test
```

`--check` is read-only; `--fix` writes formatting changes. Use the narrowest
fixture pattern that covers the behavior, then run broader tests as required by
the change. For C and header files, `--check` reports missing file-purpose
comments and continued-macro backslashes that are not column-aligned;
`--fix` aligns those backslashes. `ny fmt --align-macros src` applies only the
macro alignment pass to C and header files under `src`. See
[Testing](testing.md).

Optional C oracle adapters in `src/cmd/tools/fmt/` embed their tool profiles;
no root-level Clang configuration files are required. Run
`ny fmt --c-check` to verify C/H formatting or `ny fmt --c-format` to apply it.
`ny fmt --c-lint` runs clang-tidy, cppcheck, and GCC `-fanalyzer` using
`build/release/compile_commands.json`; `--c-build-dir DIR` selects another
build. `ny fmt --c-tidy` runs only clang-tidy. These modes also work through
`./make fmt`. These oracle modes require the corresponding external executables.
The shared lossless lexer is implemented in Nytrix in
`core/comp/tools/fmt/lex.ny`; migration of the primary formatting and
semantic analysis passes to that module stack is still in progress.

`ny fmt --analyze-source [--json] PATH...` runs shared C/Ny source safety
checks implemented in Ny. It diagnoses embedded NUL bytes, hidden Unicode bidi
controls, delimiter errors, and trailing whitespace outside comments/literals.
JSON uses `ny-fmt.analysis.v1`, exact byte spans, and explicit coverage fields;
`types` and `dataflow` remain false. C preprocessing requires a separate compiler
pass. Findings and incomplete analysis return a failing exit status. The native
worker is built alongside `ny-fmt`; external analyzer tools are optional oracles.

`ny fmt --structure [--json] PATH...` runs the Ny-owned lexical and delimiter
analysis in `core/comp/tools/fmt/`. It reports byte spans, one-based byte
columns, expected and actual delimiters, and recovery hints. JSON output is
one `ny-fmt.structure.v1` record per source file. Each result includes `ok`
and `complete`; budget exhaustion and inputs requiring preprocessing cannot
claim a pass. Without paths, it scans Ny sources under `core/` and
`etc/labs/tests/`, excluding declared error fixtures.

This checks delimiter structure, rather than the complete grammar or types.
It protects literal and comment contents, handles Ny block comments, and
recovers from conflicting delimiters without repeated derived errors. C
sources containing directives or line splices require preprocessing with their
compilation flags first. The command uses the sibling native Ny worker, with
`ny-full` as a development fallback. `./make bin` builds the tools. External
analyzers are not required for this mode.

Add C/H paths to select sources. GCC analyzes each matching compile entry;
clang-tidy analyzes the selected translation units and their headers; cppcheck
checks the complete database. GCC commands are decoded without invoking a
shell and write their object output to the host null device. Unsupported
command quoting or malformed databases fail the check. Findings return a
nonzero status. Run `./make check --with-c-analysis` to include the C
analyzers in the quality gate. This opt-in phase runs the three analyzers
sequentially with one cppcheck worker, writes a separate report, and propagates
any failure. Install clang-tidy, cppcheck, and GCC before enabling it.

## Try the native Ny workers

Native Unix builds with LLVM can run selected operations through the
adjacent `ny-tool-read` executable. Set `NYTRIX_TOOL_ENGINE` to one tool name
for a single invocation. Leave it unset to use C. The build compiles the
worker once with `ny-full`. Commands can run with an empty `PATH`.

```bash
NYTRIX_TOOL_ENGINE=fmt ny fmt --check core/comp/tools
NYTRIX_TOOL_ENGINE=fmt ny fmt --dupes --dupes-match all --json core/verify
NYTRIX_TOOL_ENGINE=doc ny doc search --symbols --input core/verify.ny pick
NYTRIX_TOOL_ENGINE=test ny test --list --pattern scene.test.ny etc/labs/tests/code/probes/ui
NYTRIX_TOOL_ENGINE=perf ny perf bench-compare before.json after.json
NYTRIX_TOOL_ENGINE=fuzz ny-fuzz gen --profile va --seed 3
```

| Selector | What runs in Ny |
| --- | --- |
| `fmt` | Line counts, Texinfo conversion, brace checks, basic source layout previews, constant analysis and JSON finding records |
| `fmt` with `--dupes` | Candidate groups, token extension, bounded alignment, baseline counts and JSON occurrence records |
| `doc` | Metadata, search and Markdown bodies for static pages |
| `test` | Path matching, fixture routing, signature prefixes, timing order and profile JSON |
| `test` or `perf` with `bench-compare` | Reading benchmark keys from saved JSON arrays, sorting, checking row status and rendering comparisons |
| `fuzz` where `ny-fuzz` is built | Varargs fixture generation and campaign summaries |

The formatter keeps diagnostics, C/H handling and source edits in C. For
`--optimize --diff` it accepts only a byte-identical preview. Near and
structural matches use at most eight worker alignments per scan, each with
at most 262,144 cells. C handles larger alignments and remaining candidates.

The host checks rendered Markdown, Texinfo and timing profiles against C
before writing. It also checks fixture routes and signature prefixes.
Both saved-report commands work without running benchmark targets. C
validates report structure, checks sort order and decides regression gates.
The Ny reader decodes escaped sorting fields with the same byte limits as
the C reader. Both use the first duplicate field and map each four-digit
Unicode escape to `?` for compatibility with saved comparisons. Profiling, child processes and file publication
stay in C.

The host clears the selector before starting children. Missing workers,
requests over 16 MiB and worker timeouts after five seconds fall back to C.
Use `-DNYTRIX_READ_WORKER=OFF` to omit the shared helper. Cross builds and
builds without LLVM skip it automatically. The formatter's structure worker
has its own `NYTRIX_FMT_NATIVE_WORKER` build option.

Run the parity suite from the repository root with the build directory
that contains the tools. Add `--site` to compare routes, file bytes and
permissions in two fresh output trees. Add `--bench` to measure median and
p95 time. Process startup can outweigh the work for small inputs.

```bash
python3 etc/labs/tests/code/probes/tools/worker_parity.py build/release --site --bench
```

## Find API documentation

Search before guessing a module or function name. `ny doc` indexes generated
API documentation and source documentation from the current checkout.

```bash
ny doc search --symbols print
ny doc search --docs socket
ny doc get core.os.net
```

Use `--symbols` when you know the operation you want; use `--docs` for a topic
or behavior. `get` prints the best matching documented item. Run `ny doc
--help` for input, output, and site-generation options.

### Start with the owning module

| Need | First place to search |
| --- | --- |
| Strings, collections, assertions, and common values | `core` and its focused modules |
| Files, processes, time, threads, and host services | `core.os` |
| Numeric algorithms, parsers, data formats, and cryptography | `core.math` |
| Windowing, input, and rendering | `core.os.render.viewer.ui` |
| HTTP, sockets, and related transports | `core.os.net` |

These are starting namespaces, not guarantees that every API works on every
target. Check the symbol documentation and the matching platform guide before
relying on a host capability.

### Read an API entry

Check the documented signature, argument order, return type, effects, ownership,
and failure result. Prefer the narrowest module that owns the behavior. If an
entry is missing or its contract is unclear, inspect the defining module under
`core/` and add or improve its source documentation; do not duplicate an
unverified signature in a tutorial.

Related guides: [Networking](networking.md), [Native interfaces](native.md),
[UI](ui.md), and [Comptime](comptime.md).

## Parse command-line arguments

Use `core.os.args` for direct access to `argv`, positional arguments, and
simple value/flag lookups. Use `core.os.cli` when a script needs a declared
interface with generated help, typed options, short clusters, families,
subcommands, or response files.

`core.os.cli` builds a specification from descriptors and returns a result
dictionary. On success, `values` contains named options and positional fields;
`provided` identifies which options were explicitly present (including options
given an empty value);
`help` and `text` carry generated help, version, or completion output. On
failure, `format_error(result)` produces a one-line `program: message` string.
The parser does not terminate the process, so the script controls whether to
print help or how to handle errors.

Options support string/path, integer, float, and comma-separated list values,
plus repeatable values and environment defaults. Response files split on
spaces; shell quotes and escapes are not interpreted.
The parser's `--` boundary is consumed. Arguments after it are preserved in a
declared `rest` field. A response-file argument such as `@flags.txt` expands
before the boundary; `@...` after `--` remains program data.

See the executable regression example in
[`cli-parser.nshape`](../../labs/tests/code/intermediate/ny/cli-parser.nshape)
for short clusters, families, `--no-` booleans, value validation, generated
help/completions, subcommands, repeatable options, conflicts, and response
file boundaries.

In the generated website, **Contents** links open any containing disclosure
before scrolling to a heading. Long outlines scroll within their own panel.
Release highlights are visible in the [changelog](../CHANGELOG.md); each
version's **Details** contains its development record.

The sidebar separates folder groups from page links with disclosure arrows,
indentation, and tree guides. Click an API namespace or module name to open its
page; use its arrow to expand children without navigating. Folder and arrow
buttons support Enter and Space. The selected page stays visible in the tree.
Typing outside interactive controls starts a search; focused navigation
controls keep their normal keyboard behavior.

## Editor navigation

`ny-lsp` provides symbols, definitions, references, rename, and
`textDocument/prepareRename`. Reference/rename discovery excludes line comments
and quoted strings, avoiding edits to those lexical lookalikes. Clients can
preview the selected name and range before applying a workspace edit. This does
not yet provide interactive move-declaration or change-signature refactors.

## Diagnose a failure

First rerun the failing command without changing its route or flags. Then
separate parse/type errors from runtime, linker, and host-capability failures.
Use `ny --help` for diagnostics and NYIR options; use
[Troubleshooting](troubleshooting.md) to identify the next owner to inspect.

## Compiler analysis tools

For source-level Nytrix symbols, use `ny-lsp` for definitions, references,
rename, and diagnostics. In `.nshape`, those diagnostics apply to embedded
`source ny` blocks; the fixture runner remains responsible for fixture
metadata and execution mode. Use `ny doc` for exported API documentation and
read the owning module when a public contract is unclear.

For C-level memory or threading faults, Valgrind can help:

```bash
valgrind --tool=memcheck --leak-check=full --track-origins=yes \
  --error-exitcode=99 build/release/ny-test PATH
valgrind --tool=massif --stacks=yes build/release/ny-test PATH
valgrind --tool=helgrind --error-exitcode=99 build/release/ny-test PATH
```

Memcheck finds invalid accesses and uninitialized values, Massif tracks heap
use, and Helgrind checks threading behavior. These tools change execution cost
substantially; use them to diagnose correctness, not to compare frame or
startup timings. Check whether `valgrind` is installed before planning a run.

For compiler internals, incremental analysis currently refreshes a dependency
inventory; it does not restore saved type schemes or checked AST facts. HM
inference also shares mutable pass state, arenas, diagnostics, and AST writes,
so do not parallelize it without independent ownership and deterministic
merging. Preserve diagnostics in unused functions unless the language contract
explicitly changes. `ny_dbg_is_enabled` checks a bitmask rather than parsing
environment variables, and each HM pass captures its constraint-trace policy;
check both quiet mode and the expected `HM_CONSTRAINT`/`HM_SUBST` output after
changing that path. Existing caches preserve exact hygienic syntax contexts,
and lowering already indexes refinement roots and immediate module imports;
inspect those indexes before adding another cache. See
[Compiler debugging](debugging.md) for trace and pass investigation.

Next:

- [Build](build.md) — build and install the checkout.
- [Testing](testing.md) — run a focused fixture.
- [Troubleshooting](troubleshooting.md) — follow a failure to its owner.
