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
[Testing](debugging.md#testing).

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
NYTRIX_TOOL_ENGINE=doc ny doc search --symbols --input core/verify/mod.ny pick
NYTRIX_TOOL_ENGINE=test ny test --list --pattern scene.test.ny etc/labs/tests/code/probes/ui
NYTRIX_TOOL_ENGINE=perf ny perf bench-compare before.json after.json
NYTRIX_TOOL_ENGINE=fuzz ny-fuzz gen --profile va --seed 3
```

| Selector | What runs in Ny |
| --- | --- |
| `fmt` | Line counts, cloc JSON reports, Texinfo conversion, brace checks, brace diagnostics and verified source layout, constant analysis, JSON finding records, audit pattern line counts (methods, legacy helpers, receiver rewrites, eager defaults, env truthiness), type-suggestion probes, batched stateful bug-helper classifications (frozen dicts, discarded list updates, receiver set calls) and audit summaries, file and function tables, findings and limit notices |
| `fmt` with `--dupes` | Candidate groups, token extension, bounded alignment, near and structural family scores and recommendations, baseline counts and JSON occurrence records |
| `doc` | Single and directory metadata collection, search, page summaries, Markdown bodies, static page templates, main page template assembly, hero/project-example JSON, markdown-docs manifest JSON, API index/modules.txt, RSS feed, SEO head, sitemap, robots.txt, site.txt and manual.txt/manual-full.txt renderers, plus route, href and feed-category helpers |
| `test` | Path matching, fixture routing, signature inputs/prefixes, cache configuration hashing, dependency source scanning and graph fingerprint folding, timing order, profile JSON, fixture shape metadata reads (`--list-meta` and fixture metadata), generated-case and synth shape field extraction, program-shape validation errors, fixture declaration and shape-file classification, shape ranking, schedule selection and parameter derivation, fuzz failure classification, geomean table cells/rules/rows and full benchmark CSV/Markdown reports |
| `test` and `perf` benchmark parsing | Output markers and checksums, elapsed/phase timings, compiler-profile label timings, report size fields, perf counters and spill/reload splits |
| `test` or `perf` with `bench-compare` | Reading benchmark keys and saved environments from JSON, sorting, checking row status, configuration gates and rendering comparisons |
| `perf` comparison reports | Rendering matrix and executable comparison CSV/Markdown reports from validated row fields |
| `fuzz` where `ny-fuzz` is built | All builtin fixture generation profiles (int, struct, bits, va, atomic, alias, gnu, atomic-supported), synth print program-shape selection, reducer line splitting/joining/temporary-line prefixes, campaign summaries, failure reproduction reports, old Nytrix output-writer cmdline classification, old-path artifact kind/stale-reference classification and corpus case metadata (generator method, source kind, case prefix/name, emission shape, schedule) |

With `NYTRIX_TOOL_ENGINE=fmt`, `--fix` stages Ny output for ordinary files
when a second Ny pass is stable and the bytes match C. The host checks the
source again before replacing it. Explicit legacy operator migration also
checks Ny output against C for plain Ny files. C handles unsupported layouts,
linked files during formatting, shape file migration and C/H formatting. Brace diagnostics and
`--optimize --diff` previews must match native output byte for byte. Near and
structural matches use up to eight worker batches per scan. Each batch
contains up to 48 fragment pairs sharing a budget of 262,144 alignment
cells. C handles oversized pairs and remaining candidates. The host checks
family scores and recommendations against C before rendering the report.

With `NYTRIX_TOOL_ENGINE=fmt`, `--py2ny` translates Python source in the Ny
worker. For `--c2ny`, the native C frontend validates typed NYR and the worker
lowers scalar functions to Ny. The host accepts a translation only when its
bytes match the native converter. Unsupported cases such as C array programs
use the native path. Both commands accept text up to 16 MiB. On POSIX, the
host stages successful conversions beside the destination before renaming.
Review and compile generated code before using it.

With `NYTRIX_TOOL_ENGINE=doc`, the worker plans routes and orders asset and
publication paths. Use a dedicated output directory. On POSIX the host
builds a sibling directory, validates the completed tree and replaces the
previous export. An existing output directory must be empty or contain
both `index.html` and `manual.txt`. A successful rebuild replaces the entire
directory, including any extra files. HTTP, MCP and image processing run
in the native host.

Run `NYTRIX_TOOL_ENGINE=test ny test fuzz selftest compiler-cache-classifier`
to check how the Ny worker recognizes stale generated accessor symbols in
linker diagnostics. Actual cache cleanup and retries remain native.

The host checks rendered Markdown, static page templates, main page template
assembly, hero/project-example JSON, markdown-docs manifest JSON, API index
pages/modules.txt, RSS feeds, SEO heads, sitemap, robots.txt, site.txt,
manual.txt/manual-full.txt and summaries, static route/href results, Texinfo,
timing profiles, benchmark comparison and full benchmark
CSV/Markdown reports, geomean cells/table rows, benchmark markers/checksums,
timing and counter parsers, size fields and spill splits against C before
using them. It also checks fixture routes, shape metadata, generated-case shape fields,
shape rankings, schedules and parameter derivation, synth and program shape validation, fixture and file classification, synth shape fields and print shape selection, reducer line helpers, fuzz failure classifications, old-writer and artifact classifiers, corpus case metadata, formatter audit pattern counts, type suggestions, batched stateful bug-helper predicates and audit text/footer rendering, signature inputs and prefixes,
cache configuration hashes, dependency import scans and graph fingerprints. Validated shape metadata and import scans are cached for the run
so repeated fixture lookups do not spawn another worker.
Both saved-report commands work without running benchmark targets. C
validates report structure, checks sort order and decides regression gates.
The Ny reader decodes escaped sorting fields with the same byte limits as
the C reader. Both use the first duplicate field and map each four-digit
Unicode escape to `?` for compatibility with saved comparisons. File publication remains native.

On 64-bit Linux builds with the AOT workers enabled, the `perf`, `fuzz` and
`test` selectors also enable `ny-tool-exec`. The host sets up descriptors,
limits and process groups. Ny replaces the child process with the requested
program using an argument array. Unset `NYTRIX_TOOL_ENGINE` to return to C.
Use the same selector for both sides of a benchmark.

- `perf` plans benchmark commands, builds Linux perf arguments and processes
  compiler timings, reports and gate results. Recording collects user-space
  call chains. Successful timed runs subtract the measured Ny launcher interval
  when both timestamps are available. Timeouts still cover the whole launch.
- `fuzz` plans campaign order and worker counts, evaluates reducer trials and
  selects corpus files. The host stages promotions under a directory lock.
  Standalone runs limit each output file to 64 MiB by default. Change this
  with `--file-mib N`. On Linux, `--sandbox` runs generated programs in
  bubblewrap with private PID and network namespaces. The command stops if
  isolation is unavailable. Use trusted host compilers and generators.
- `test` orders paths, estimates fixture resources, formats cache rows and
  plans GDB and LLDB replays. On Linux it also checks socket availability
  and indexes ELF sections. The host verifies object and archive offsets,
  publishes cache files and supervises child process groups.

Run these checks from the repository root on Linux. Each probe uses
`ny-full` from the selected build to compile `parity_child.ny` in a temporary
directory. The process probe also uses `cc` and `readelf` and checks AArch64
objects when Clang is available.

```sh
build/release/ny etc/labs/tests/code/probes/tools/exec_parity.ny build/release
build/release/ny etc/labs/tests/code/probes/tools/process_parity.ny build/release
```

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
ny etc/labs/tests/code/probes/tools/worker_parity.ny build/release --site --bench
```

## Persistent project builds

Run the JSON-lines service from the repository root with `ny`.
A trusted project manifest maps each name to an entry point or a group of
inputs. Paths are relative to the manifest. For example, save this file as
`games/project.json` next to the named sources and asset index.

```json
{
  "assets": {"inputs": ["assets.json"]},
  "game": {"source": "game.ny", "deps": ["assets"], "lto": true},
  "editor": {"source": "editor.ny"}
}
```

```bash
ny core/comp/tools/project/serve.ny games/project.json --out build/game-server --jobs 2
```

Send one JSON object per line. `{}` builds all targets, `{"targets":["game"]}`
builds a subset, and `{"force":true}` bypasses reuse. Use `--once` to build
all targets and exit. Give each service a dedicated empty output directory.
One server owns it across requests. It keeps a separate C incremental graph
per target. Independent targets can compile concurrently. Use `--compiler`
to point to a compatible ny-full.

On Linux, declare a freestanding Ny kernel as an object to share it between
programs. The service builds the object once and links it into each dependent
program after its dependencies finish. Groups can forward objects. Multiple
paths to the same object produce one linker input.

```json
{
  "scale": {"source": "scale.ny", "object": true},
  "viewer": {"source": "viewer.ny", "deps": ["scale"]},
  "exporter": {"source": "exporter.ny", "deps": ["scale"]}
}
```

For example, define `fn scale(i32 x) i32 { return x * 3 }` in `scale.ny`.
Both programs can call the compiled kernel through its native symbol.

```ny
use core
extern "" {
   fn scale(i32 x) i32 as "ny_fn_scale"
}
print(scale(14))
```

Object targets use `-no-std`, `nm`, `objcopy` and an ELF linker supporting
`-l:filename`. Use top-level functions with native scalar signatures.
Object targets reject LTO. Ordinary `use` imports still compile with the
entry point. A changed object invalidates dependent programs, and a failed
link leaves the previous executable in place.

Stamps cover the compiler, nearby core artifacts, environment, manifest
settings, declared transitive inputs, reported module contents and executable.
The compiler reports its input list to a new exclusive file when both
`NYTRIX_INCREMENTAL=1` and `NYTRIX_INCREMENTAL_INPUTS` are set. Without that
report the server builds without reusing the executable. Declare generated
inputs and non-module files explicitly. Force a rebuild after changing
external tools or module search order. A failure leaves earlier successful
targets intact. Publication is per executable.

### Profiles and analysis workers

```bash
build/release/ny-full --nyr-run-profile=build/hot.nyp2 sample.ny
build/release/ny-full -O3 --native-backend=x86_64 --native-profile-use=build/hot.nyp2 sample.ny
NYTRIX_TOOL_ENGINE=test build/release/ny-test fuzz analyze-ir build/sample.ll
```

Train and consume a NyP2 profile on the same program. Block and edge indices
must be below 4,194,304. At most 2,097,152 edge records are accepted. The
optional native Ny worker classifies IR blockers from twelve counters. C
still collects the metrics, checks the result and supplies the default and
fallback. The standalone binary workbench uses the JIT decoder, for example
`build/release/ny-full --run=jit --warn=none -O1 etc/labs/tools/inspect.ny -- build/sample main CFG`.

### Wasm memory

Combine `--wasm` with `--wasm-simd` or `--no-wasm-simd`. Freestanding kernels
can use `--wasm-freestanding -no-std`. Use `--wasm-threads` for atomics and
shared linear memory. The host still needs to provide workers and support
shared memory. `--no-wasm-threads` selects ordinary memory. Set
`--wasm-max-memory=BYTES` to a multiple of 65,536 within wasm32 limits. The
default is 1 GiB. The Museum browser build allows growth to 2 GiB and uses a
640 × 360 software-renderer pixel budget.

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
[Troubleshooting](debugging.md#troubleshooting) to identify the next owner to inspect.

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
- [Testing](debugging.md#testing) — run a focused fixture.
- [Troubleshooting](debugging.md#troubleshooting) — follow a failure to its owner.
