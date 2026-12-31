<!-- nytrix-doc: {"audience":"user","featured":false,"group":"learn","order":460,"summary":"Measure compile time, startup, runtime, and contention with reproducible workloads and validated profiles."} -->
# Performance

Hold the workload and its result fixed when comparing performance. Separate
compilation, startup/linking, execution, and memory before choosing a profiler.
Timing identifies a slow workload; profiling and code inspection locate its cost.

Prerequisites: a workload with a correctness check and a stable execution route.

## Separate the costs

- Use `-time` for compiler phase timings or `--profile-time` for repeated
  compilation samples.
- Compare the default run path with `--run=aot` when startup dominates.
  `--run=aot` builds a native executable before executing it.
- For steady-state execution, repeat the same workload and verify its result.
  Different algorithms or input sizes do not isolate compiler performance.

`--perf=compact` gives a short runtime profile; `--perf=verbose` includes more
detail. Check the in-tree compiler's `--help` for available profile controls.
Repository benchmarks measure compiler-generated workloads, not necessarily
the application cost you need to improve.

## Establish a comparison

Record source and compiler identities, target, backend, optimization/profile,
cache state, input, checksum, sample count, and timed region. Build baseline
and candidate from the same source except for the intended change. Measure
quiet runs on an otherwise idle host; tracing and sampling are attribution
runs, not timing baselines.

```bash
./make bench binary --bench-run 7 --bench-warmup 2 \
  --bench-opt O3 --bench-compile-profile peak --bench-compare-llvm
```

Use the fixture stem reported by `./make bench --list-bench`. Run the same
source and result check on each route. The benchmark runner executes comparison
routes sequentially within a fixture and runs fixtures serially by default;
explicit fixture workers prioritize throughput and can contaminate latency
comparisons. Keep unrelated builds, tests, and benchmarks out of the
measurement interval.

For an isolated NYR/LLVM/Clang comparison with repeated hardware counters,
use the integrated C benchmark runner through the usual build command:

```bash
./make bench --bench-isolate --pattern radix-tree
```

The isolated preset runs one fixture with warm-ups and repeated samples, then
captures linked executable instruction, branch, cache and cycle counters.
Read the self-timed kernel numbers separately from whole-process `perf stat`
events, which also include executable startup and reporting.

The default `NYC` column measures execution of the fixture's C workload
compiled by NYC. NYC emits assembly; the selected host C driver assembles and
links that assembly without compiling the workload's C source. Source
extraction, compilation, linking, process startup, and discarded warm-ups are
outside the reported kernel time. `C` and `NYC` use the same source, timing
wrapper, arguments, requested sample counts, fixture flags, and libraries.
NYC uses its supported optimization flags; the host reference additionally
uses `-march=native`. Both compiler identities and base flags are recorded.
The compile-time table reports a separate measurement. For NYR and LLVM,
it uses the compiler's total pipeline time minus its JIT execution time. It
includes source loading, compiler-cache lookup and artifact preparation. It
excludes process startup outside the timed pipeline. For the C toolchains the
table uses elapsed build time, including the compiler process and any
assembler and linker steps. Compare NYR and LLVM with the same cache setting.
Use a separate end-to-end wall-clock test for comparisons with C toolchains.

Run the same selection with `--jobs=1 --bench-cache cold` and
`--jobs=1 --bench-cache warm`. Cold disables the JIT and AOT caches. Record
whether the runner supplies a shared standard-library artifact. Filesystem
caching remains under the operating system's control. On an eligible
warm NYR hit for a single-file run, `-time` reports `Native image load` before
parsing. Sources with external link directives or compiler diagnostics retain
the parse path. Report median, geomean, p95, and sample spread separately for
each cache state.

The `linpack` and `dict-oracle` fixtures also declare peak NYR compiler
RSS budgets of 640 MiB and 768 MiB. Check them with
`--jobs 1 --bench-cache cold --budget-fail`. The JSON report gives the
measured RSS, whether it was captured, and the budget in KiB. On Linux
and macOS a declared budget fails if the runner cannot capture the
measurement.

NYC checksums participate in correctness checks. Build failures, execution
errors, missing checksums, and mismatches remain visible and fail the run;
there is no fallback to host-compiled C for NYC. JSON and CSV expose
`nyc_ms`, sample count, checksum, exit status, timing source, spread, and
diagnostics. No compile-time fields masquerade as runtime.
`NYC/C` is NYC execution time divided by host-C execution time: below `1.00×`
means NYC is faster. Its colors use that lower-is-better direction. As with
the other runtime ratios, timer controls, mismatched checksums, failed routes,
low-signal samples, and unstable measurements are not comparable.

For a fast correctness/CLI smoke, use one measured run and no warm-up; partial
reports are advisory, not performance-gate evidence:

```bash
./make bench string --bench-run 1 --bench-warmup 0
```

For a C reference, match the measured work and representation: allocation size,
zero-initialization, retained-object lifetime, and input layout must agree with
the Ny workload. Otherwise a ratio may measure different allocation or memory
traffic rather than backend performance.

For suite throughput rather than isolated timings, opt into fixture workers:

```bash
./make bench --jobs 4
```

Parallel fixture workers can add contention and produce `NOISY` rows. Use the
serial default for comparisons and gate verdicts.

A fixture's `bench_elapsed_ns=`, `elapsed_ns=`, and `elapsed_ms=` output markers
are explicit self-timed samples. A mismatch, timeout, unavailable sample,
fallback marker, or `LOW` timer-floor row is not a speed result. The empty
`startup` fixture is the timer-floor control and is labeled `FLOOR`; it must
remain empty and is not a runtime workload. A partial-set geomean does not
establish a full-suite gate. Keep short C-reference rows separate from gated
ratios when the runner's cutoff excludes them; do not change thresholds or
checksums to hide a regression.
The table retains sub-1µs measurements in nanoseconds and marks workload rows
`LOW`; the empty `startup` floor control is labeled `FLOOR`. Its workload
ratios are `n/a`, even if scheduling delays push a timer sample above 1µs.
Other ratios remain unavailable until every route in that comparison clears
the 1µs signal floor. JSON and CSV retain nanosecond precision in millisecond
fields; Markdown uses the same unit-aware timing text as the terminal.
`NOISY` remains a separate status for unstable samples.
Report median, spread, and sample count, not only the fastest run. The bench
noise verdict uses scaled median absolute deviation, so an isolated scheduler
pause remains visible in the sample range without discarding a stable median.
Persistent spread still marks the row `NOISY` and excludes its ratios.

## Bound compiler cache storage

`NYTRIX_CACHE_DIR` selects the cache root. Its managed `std-src`, `jit`, and
`modules` directories each default to a 256 MiB budget and 4096 published-file
limit. `NYTRIX_CACHE_MAX_MB` accepts a positive integer in MiB and changes the
byte budget, not the entry limit. Eviction uses publication-file modification
times, not access times; it is not an LRU policy.

Completed artifacts publish atomically under a directory lock. Core/module
bitcode selected for an in-flight compilation holds a read lease until linking
consumes it. A busy publication lock declines optional persistence instead of
stalling another compilation. Missing or evicted optional artifacts are rebuilt;
an artifact larger than the budget is used without being cached. Writers also
reclaim recognized temporaries whose owning process has exited. Files outside the
managed cache formats, symlinks, and subdirectories are not eviction targets.
Active temporary output, package downloads, profiles, and diagnostic reports
are outside these published-artifact limits.

Bitcode stays binary by default. A failed bitcode write does not print and
reparse the entire module to retry the same disk operation. Frozen compiler
snapshots with preserved build timestamps reuse the same standard-source key
instead of partitioning that cache by PID-specific executable names.

Suite wrappers retain profiles and diagnostics but release frozen `core.ny`,
`core.bc`, and metadata snapshots after use, including interpreter error exits.
On POSIX, a later wrapper invocation also releases these inputs for dead suite
owners. The functional runner's second bitcode name hard-links its already
frozen snapshot where supported; it never hard-links the mutable build output.

## Choose the measurement

| Symptom | Evidence | Interpretation |
| --- | --- | --- |
| Slow cold compile | Phase/pass times and a compile-only CPU profile | Match the source graph and disabled caches. |
| Slow warm compile | Cache-hit/miss records and repeated phase times | Distinguish lookup/validation from code generation. |
| Native runtime gap | Matching checksums, timed linked object, and LLVM/native code | Locate calls, checks, conversions, homes, and loop/vector differences. |
| High RSS | Per-process/per-fixture peak and allocation or retained-IR evidence | A child-process high-water mark is not a sum or per-function attribution. |
| Poor thread scaling | Fixed worker/affinity matrix and cache-line contention evidence | Distinguish true sharing, false sharing, serial work, and bandwidth. |
| Wrong benchmark result | Exact output, checksum, route, and first divergence | Resolve correctness before interpreting time. |

### Built-in compiler profiling

```sh
ny perf compile etc/labs/tests/bench/numeric/bigint-oracle.nshape --samples 3 -- --threads=1
```

`ny perf compile` accepts `.ny` files and Ny benchmark `.nshape` fixtures. It
runs native O3/peak with the native compilation caches disabled by default;
`--warm` leaves caching as configured. Compiler flags can follow `--`.
Every sample keeps its stdout and stderr in the reported session directory.
The report includes frontend and native-build phases, aggregate pass invocation
counts, inclusive pass time, input instruction counts, compiler-reported JIT
compile latency, process wall/CPU time and child-process resource statistics.
It does not require `perf`, root privileges, ptrace, or another profiler.

Pass totals are sums across workers, and nested work can overlap; they are
not disjoint wall-clock phases. The process wall and resource measurements
include the execution of the compiled program. Peak child RSS is the high-water
mark across children, not an allocation profile or an individual sample's RSS.
Use uninstrumented `./make bench --bench-cache cold` for final latency gates;
profiled runs are diagnostic. `ny perf profile` remains the hardware sampling
route when an external profiler is available.

`--bench-show-ir`, `--bench-show-asm`, `--bench-show-passes`, and
`--bench-profile` are diagnostic controls. The last reports compiler phases,
not a generated-loop runtime profile. A single selected benchmark prints an
AOT machine-code listing automatically **after** the measurement summary.
Suite runs are timing-only by default; pass `--bench-show-asm` to audit every
selected fixture. Use `--no-bench-show-asm` to suppress automatic assembly.
Focus, isolate and correctness-only runs do not enable it automatically.
The listing reports
actual function bytes and relocation targets; an external decoder is used on
the same object if the internal decoder cannot cover it. Oracle comparison
checks addresses, mnemonics and operands (NOP alignment excluded). Inline
vector constants are not counted as instructions. Set
`NYTRIX_BENCH_MIXED_ASM=1` to also show the NYIR/MIR/native correlation.
For bounded terminal logs, `NYTRIX_BENCH_ASM_MAX_LINES=180` keeps the start
and end of each assembly listing and reports the exact omitted line count.
Unset it (or use `0`) for full listings. The oracle and `--bench-report-md`
retain the uncapped assembly, so display limits cannot improve agreement.
On x86-64, AVX cleanup tracks potentially dirty upper YMM state across
machine control-flow edges. Scalar calls and returns in mixed vector/scalar
functions omit `vzeroupper` when the state is known clean. Wide vector work,
unknown foreign or indirect calls, and inline assembly remain conservative.
Set `NYTRIX_X64_STRICT_VZEROUPPER=1` to retain unconditional call/return
cleanup in functions using YMM (subject to the existing vector-return ABI
rules). Compare with the default using cold-cache runs. The setting is an
emitter diagnostic, not a workload change.

Ordinary integer stack arguments in signed imm32 range can be written
straight to outgoing slots; values outside that range retain the full-width
materialization. Native regressions check the exact encoding, both signed
boundaries, executed ABI results and the AVX cleanup count across joins.

Use [Compiler debugging](debugging.md) for pass, value, ABI, and allocator filters.

`--bench-focus` runs the complete suite and prints only the rows worth acting
on: fixtures whose kernel is at least 10% slower than the fastest available
reference (C, GCC, LLVM, or NYC). Failures, budget regressions, unstable and
low-signal rows always stay visible; hidden rows still contribute to status
counts, per-class geomeans, and budget gates. `--bench-focus-pct N` changes the
threshold (0 prints every row). Focus implies `--bench-show-ir` plus the
hardware and runtime counters, and suppresses the automatic assembly dump, so a
single run carries the timings, counters, and NYIR a reviewer needs to explain
the remaining gap.

The written report keeps itself small. Full compiler artifacts are captured
only for ranked gaps, budget misses and correctness failures; every other
fixture is listed with its classification while its measurements stay in the
embedded JSON. Each embedded NYIR capture keeps only the final pipeline
snapshot per function and is truncated past a byte budget (target one fixture
with `NYTRIX_BENCH_DEBUG_FILTER` for the untruncated dump), and the LLVM-route
and host C/GCC assembly are not embedded at all - the optimized LLVM IR plus
the NYR pass trace explain a gap at a fraction of the size. Gaps whose medians
carry double-digit noise are re-measured once with a single worker before
ranking: if the isolated pair lands under the focus threshold the row is
adjudicated as parallel noise, otherwise the isolated medians replace the
skewed ones so the ranked loss reports what a serial machine actually loses.
The same isolated re-run adjudicates a `max_native_c_ratio` budget miss, the
way the LLVM budget has always been confirmed.

`--copy` puts the same report on the system clipboard as soon as the run
finishes: `wl-copy` under Wayland, `xclip`/`xsel` on X11, `pbcopy` on macOS,
`clip.exe` on Windows/WSL, `tmux load-buffer` inside tmux, and an OSC 52 escape
when no native tool answers (so it also works over SSH). Colour and control
sequences are stripped on the way, `NYTRIX_COPY_CMD` overrides the writer, and
the whole captured run is copied - table, counters and NYIR - not just the
visible screen. Pair it with `--bench-focus` for a paste-ready report.

## Optimizer profiles

One profile name drives the whole optimization pipeline: `speed`, `peak`,
`balanced`, `compile`, `none`, and `size`. The CLI form is
`--opt-profile=MODE`; `peak` favors native benchmark speed over compile
latency, `compile` and `none` minimize compiler work, and `size` targets
smaller output. The CLI validates the name; tools and child processes
inherit the choice through `NYTRIX_OPT_PROFILE`, which accepts the same
names and treats unrecognized values as the custom profile. The in-tree
executable's `--help` is the authority for the modes in the current build.

## Compile-only profiling

An explicit output path prevents an early emit-only exit from being mistaken
for completed native code generation. This example requires an existing
`case.ny` and a task-owned output directory:

```bash
NYTRIX_STD_CACHE=0 NYTRIX_STD_BC_CACHE_AUTO=0 \
  perf record -e cpu-clock:u -F 99 --call-graph dwarf,4096 \
  -o build/compile-profile.data -- \
  build/release/ny-full --no-progress --native-only --opt-level=3 \
  --run=none --output=build/profile-output.o case.ny
perf report --stdio --input build/compile-profile.data --sort=symbol --no-children
```

Check the exit status and emitted artifact. Keep cold/warm measurements distinct;
record the standard-library inputs and source byte count. Deep verbosity can
emit megabytes of logs and materially change compile time.

With `-time`, `Core parse` breaks out standard-library parsing from `Parsing`.
Native compilation also reports `Native prepare` and `Native semantics`.
`NYTRIX_TRACE_PREPARE_TIMING=1` breaks out signature collection,
use-import processing, and export processing. `NYTRIX_TRACE_NYIR_EMIT_TIMING=1` and
`NYTRIX_TRACE_NATIVE_JIT_TIMING=1` add lowering and JIT emission details. Use
`NYC_TIME=1` for the C frontend's translation-unit phase and pass timings.

Pass statistics help attribute growth before a later expensive phase. Compare
function instruction/value/block counts as well as time. Repeated name lookup,
CFG construction, type-map building, or inline-summary scans are hypotheses
only after the matching profile identifies them.

## Runtime attribution

Compile the intended executable first and profile that executable directly.
Profiling a compile-and-run wrapper can attribute compiler work instead of the
kernel. Whole-process counters include startup and reporting unless the capture
is explicitly restricted to a marked interval.

```bash
perf stat -e cycles,instructions,branches,branch-misses -- ./program
perf record -e cpu-clock:u -F 99 -g -o build/runtime.data -- ./program
perf report --stdio --input build/runtime.data
```

### Native kernel loop

This loop attributes a native fixture kernel to instructions. It uses only
user-space counters, which `kernel.perf_event_paranoid=2` permits.
`--native-only --output` writes a relocatable object, not an executable, so
link through the default driver while still selecting the native backend:

```bash
awk "/source ny <<'NY'/{f=1;next} /^NY$/{f=0} f" \
  etc/labs/tests/bench/algorithms/binary.nshape > /tmp/nytrix-probes/binary.ny
build/release/ny -O3 --native-backend x86_64 --run=none \
  --output=/tmp/nytrix-probes/binary /tmp/nytrix-probes/binary.ny
/tmp/nytrix-probes/binary                          # checksum and elapsed_ns
perf stat -r 5 -e cycles:u,instructions:u,branch-misses:u /tmp/nytrix-probes/binary
objdump -d -M intel --no-show-raw-insn --disassemble=main /tmp/nytrix-probes/binary
```

Startup is a fixed cost in whole-process counters. To get per-iteration
cycles and instructions, scale only the probe copy's trip count, for example
10x `rounds`, and divide by the iteration count; never edit the fixture.
Compare instructions per iteration and IPC before and after a change. At IPC
near the core's sustained width, removing instructions matters more than
shortening latency chains. Check that the disassembled loop is the one the
counters measured, and confirm the checksum on every build.

For JIT captures, enable `--jit-perf-map` and confirm that the process's
`/tmp/perf-<pid>.map` contains the hot function. `NYTRIX_JIT_CODE_DUMP=1`
retains relocated code and its range sidecar. Match sampled addresses to that
image or the exact executable's MMAP records and BuildID.

Validate the same event/profiler combination on a known-code control. A report
assigning all samples to one symbol is not trustworthy if raw IPs lie outside
that symbol's mapping. Record lost samples and sample count; zero loss alone
does not prove correct attribution. Unknown or unresolvable addresses make
sample-derived percentages inconclusive. Aggregate counters, disassembly, and
quiet timings remain separate evidence with their own limits.

A readable `.s` file is not necessarily the linked encoder's output. Match
allocator vregs, frame slots, and code bytes to the artifact actually timed.
Frame size alone does not identify a runtime bottleneck; a frame can contain
large source buffers rather than spills.

## Cache-line contention

Use `perf c2c` for a thread-scaling or shared-line question, not ordinary
single-thread instruction cost. PMU events and HITM categories depend on CPU,
kernel, and perf version. Record `perf --version`, `uname -r`, `lscpu`, CPU
placement, and the available events before capturing.

```bash
perf c2c record -e list
perf c2c record -v -e mem-ldst -o build/contention.data -- ./threaded-program
perf c2c report --stdio --input build/contention.data
perf c2c report --stdio --input build/contention.data \
  --show-all --full-symbols --double-cl -d tot,lcl,rmt,peer -N
perf c2c report --stdio --input build/contention.data \
  --coalesce pid,tid,iaddr,dso --full-symbols
```

Select an event the host exposes. Failure to open an event is an access
or support limitation, not zero contention. Do not change system-wide profiling
permissions as part of a benchmark run without authorization.

Read the report in this order:

1. Rank contended cache lines by local/remote HITM and total activity.
2. Record each hot line's address, offsets, participating threads/CPUs, reads,
   writes, and instruction addresses.
3. Resolve instructions against the exact binary and derive the owning field
   from object layout. A source line alone may touch several fields.
4. Distinguish writers to the same logical state from independent fields sharing
   a line. Padding cannot remove true-sharing handoffs.
5. Compare single-thread, normal-worker, and topology-separated placements with
   fixed input/checksum. High HITM without a corresponding throughput effect is
   not sufficient reason to change layout.

The recorded EPYC 7642 environment exposed `mem-ldst` as `ibs_op//u`, but capture
was denied under its profiling permissions. That was an unavailable measurement,
not evidence of zero HITM. Rerun quiet benchmarks after any attribution capture.

## Editor compile investigation

The [2026-10-22 validated comparison](../spec/stats.md#validated-editor-compile)
identified repeated CFG construction in peephole range queries. Reusing topology
and definition positions within that pass preserved the complete object and
inline logs. The profiled interval fell from 4,180.842 to 1,423.179 seconds;
the archive records input hashes, BuildIDs, commands, validation, and limits.

A performance-only candidate must preserve input/object hashes and inline
decisions while measuring the same build configuration, route, target, and caches.
Prefer bounded `cpu-clock:u` captures validated against the matching binary;
the prior oversized DWARF recording lost samples.

A recorded 2026-10-21 comparison on revision `2f25b3ac` plus local changes
emitted the same 25,226,512-byte object before and after a single-segment lookup
fast path in `nyr_mach_regalloc_segment_at`. The inclusive bounds check matched
the previous binary search. The 62,710-line inline logs and object SHA-256
matched across builds:

```text
8fbe6319f7ce15508f8eddb16c210fa789bf0b48242d1dd99efd2517d2824b9f
```

The before/after sampled shares for segment lookup were 22.35% and 19.43%, with
zero lost samples; some other raw IP frames remained unresolved. Those shares
were directional, not exact time accounting or a current speed claim. The
recorded compiler BuildIDs were
`b21ef392c90bcea1bad92991a88447db0186492c` and
`de14b7480c4feacbd9dc6969786bc482d369baed`.
The [measurement archive](../spec/stats.md) retains the full record and rejected
allocator/inliner experiments. Those earlier unresolved instruction addresses
keep their sampled shares provisional.

## Compare compiler and backend changes

For an optimizer change, start with the relevant `.nshape` under
`etc/labs/tests/bench/`. Use `./make bench NAME` for the scored fixture path;
for a separate build, select its `ny-test` and compiler with `--bin`. Freeze
the baseline and candidate revision, runtime objects, core inputs, workload,
flags, cache state, and expected checksum. The ordinary NYR benchmark measures
in-process native JIT; inspect an AOT executable to isolate generated code,
then confirm the change on the fixture route too. Measure compile time
separately with `ny -time --run=none` or `--stats`.

Use `perf stat` for counters such as instructions, cycles, and branch misses;
use a profile to find the hot function, and confirm attribution against the
exact executable and emitted code. A lower instruction count is a clue, not a
speedup by itself. Compare medians and spread, and keep compile, startup, and
kernel time separate.

For compiler investigation, the pipeline is in
`src/code/backend/passes/pipeline.c`; control-flow passes are under
`src/code/backend/passes/flow/`, loop transforms under `loops/`, and value
transforms including vectorization under `value/`. `NYTRIX_DUMP_PREVEC_NYIR=1`
and `NY_TRACE_VECTORIZE=1` expose vectorization input and decisions. Use
`NY_DUMP_MACH=1` or `NY_DUMP_REGALLOC=1` for machine form and register homes.
When function-list or verbose diagnostics force serial NYIR construction,
compare with `NYTRIX_SERIAL_NYIR_BUILD=1` before trusting a route-sensitive
dump.

IR edits must preserve instruction-indexed definition/block maps, PHI edges,
block reachability, and runtime function collection. Parallel NYIR builds must
retain the post-inline optimization stage, and runtime reachability must match
lowering, including bigint dispatch for untyped arithmetic. When changing
function collection, use `NY_TRACE_NATIVE_REACHABLE_MISSES=1` to find omitted
reachable functions. Verify native IR with
`ny --native-only --nyr-verify`; when changing shared passes, rerun the target,
neighboring fixtures, and broad gates. Diagnostic output can perturb timing,
so repeat the quiet measurement after explaining the mechanism.

For small C frontend probes, use the repository driver
`src/code/test/lang/bench.cmake`. It builds matching host-C and NYC binaries
from `src/code/test/lang/c/benchmarks/` into a build directory. For example:

```sh
cmake -DNYC=build/release/nyc -DCC=clang \
  -DPROBES=branch-misprediction -DRUN=ON \
  -P src/code/test/lang/bench.cmake
```

Omit `PROBES` to build every probe; omit `RUN=ON` to build without executing
them. Confirm code-generation hypotheses with a matching Nytrix fixture before
calling a result a compiler performance claim. These probes do not replace
`./make bench` for scored results.

## Optimizer roadmap and rejected experiments

The measured status of the remaining native-backend work, the vectorizer and register
allocation notes, and the rejected experiments are recorded in
[Recorded measurements](../spec/stats.md#optimizer-roadmap-and-measured-status).

## Recording a result

Keep the exact command, identities, checksum, time/memory samples, spread,
attribution validity, changed invariant, and relevant correctness checks.
Separate an accepted change from a rejected or provisional experiment. A new
hypothesis should name an observable code/profile change and a discriminating
check, not repeat an old unsuccessful budget increase.

Run the bench with clang, as `./make bench` does: with `CC` unset,
`ny-test --bench` falls back to `cc` (GCC), which reports no host-C time for
`collatz`, `euler9`, `knight`, and `queen`. Put concise verified
release-facing changes under the latest existing changelog version; changing
that version is a separate user decision. Preserve large capture files outside
source control and document their limitations when results are summarized.

See [Testing](debugging.md#testing) for repeatable fixtures and
[Status and execution routes](status.md#execution-routes) for backend selection.

Next:

- [Testing](debugging.md#testing) — run the workload's correctness check.
- [Recorded measurements](../spec/stats.md) — dated results and limits.
- [Status](status.md) — select the route being measured.
