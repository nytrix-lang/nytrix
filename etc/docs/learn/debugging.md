<!-- nytrix-doc: {"audience":"contributor","featured":false,"group":"learn","order":490,"summary":"Debug compiler and runtime failures, choose safety checks, and write focused tests and fixtures."} -->
# Debugging, testing and safety

Start with one failing source file or fixture and retain its command, route,
flags, expected output, and first useful diagnostic. A trace explains a
compiler decision; it does not replace an executed correctness check.

Prerequisites: an in-tree compiler and a minimal reproducer.

## Command lookup

Run these from the repository root with the in-tree compiler. `case.ny` denotes
the reduced reproducer, not an included example file.

| Question | Command or control |
| --- | --- |
| What source shape was parsed? | `ny --dump-ast case.ny` |
| What tokens came from the source file? | `ny --dump-tokens case.ny` |
| What types were established? | `ny --dump-ast=typed case.ny` |
| Can the tree be narrowed to one declaration? | `--dump-ast=typed,filter=my_function` |
| Why did typing or trait selection fail? | `ny -vvvvvv --unify-trace --trait-resolve case.ny` |
| Which pass grew or changed IR? | `ny --native-only --inspect case.ny` |
| How do I inspect optimized IR? | `ny --inspect[=program|runtime] case.ny` |
| Where does IR first become invalid? | `--native-only --nyr-check=verify,rollback` |
| Does native execution disagree with the VM? | `--native-only --nyr-check=oracle` |
| Which pass introduces a native disagreement? | `--native-only --nyr-check=oracle-per-pass` |
| Which pass should be isolated? | `--nyr-pass=disable:NAME`, `--nyr-pass=stop-after:NAME`, or `--nyr-check=bisect` |
| Can I keep NYR bytecode and inspect LLVM IR from one compile? | `--native-only --emit=ir=build/program.ll,nyr=build/program.nyr --run=none case.ny` |
| Where are register pressure and frame costs? | `--native-only --abi --stack-frame --regalloc-heat` |
| What object metadata was emitted? | `--native-only --elf-dump` on an ELF target |
| How much work does the compiler do? | `-time`, `--nyr-dump=stats`, and a compile-only profile |
| Where does generated code spend time? | `--perf=compact`, `--perf=verbose`, or a validated execution-only profile |

`--native-only` runs shared semantic checks before native lowering; it does
not bypass type or trait validation. Its supported diagnostics and ABI path
still differ from LLVM. Use the failing route first and compare routes only
when investigating a disagreement. The [pipeline reference](../spec/pipeline.md)
describes stage ordering and cache behavior.

`--inspect` prints optimized program NYIR and pass statistics;
`--inspect=runtime` includes the runtime. The old overlapping `--dump` and
`--inspect-runtime` spellings are no longer accepted.

`--emit=ir=PATH` lowers the in-memory NYIR module to LLVM IR. Pair it with
`--emit=nyr=PATH` to retain the versioned NYR bundle from the same
compile. `--nyr-run-bin=PATH` loads that bundle into the diagnostic NYR VM;
it does not convert a saved bundle back to LLVM IR. The bundle contains
function IR, not a complete serialized LLVM module with source global data.

At deep verbosity, symbol resolution emits one compact path/result record per
lookup. Set `NYTRIX_TRACE_RESOLVE_VERBOSE=1` to include candidate attempts,
alias decisions, and cache details.

## AST inspection

`--dump-ast` prints the expanded/desugared source tree and stops before type
checking, code generation, or execution. Nodes show readable kinds, source
file/line/column, names, operators, literal values, and child roles. Terminal
colors follow Nytrix color detection and `--color`; redirected output stays
plain by default. Kinds are cyan, names green, types blue, operators yellow,
literals magenta, and source positions muted. Parameters, defaults, fields,
enum payloads, attributes, and function-expression bodies appear beneath their
owners.
Generated nodes include expansion origins when available. Strings are escaped,
and addresses are omitted so repeated dumps are comparable.

`--dump-ast=typed` runs shared type/trait validation first, then prints available
inferred types, resolved representations, and callees. It also stops without
executing the program, on both ordinary and `--native-only` routes. A failed
check returns nonzero instead of printing a successful typed tree.

`filter=NAME` selects source declarations by case-sensitive name substring,
including members of modules, layouts, structs, implementations, and traits.
Use it alone or after `typed`; keep it last. A missing match produces only the
program heading. Dumps inspect the requested source, not every imported library.
`--dump-tokens` excludes compiler-preloaded library source.
These inspection options also apply to inline `-c` input, for example
`ny --dump-ast -c 'print("hello")'`; the AST is printed and the code is not run.

```bash
ny --dump-ast case.ny
ny --dump-ast=typed,filter=my_function case.ny
ny --native-only --dump-ast=typed case.ny
```

Use `--expand` for specialization/desugaring explanations,
`--expand-json` for its raw AST appendix, or `--stop-after=STAGE` with
`--emit-artifact=PATH` for versioned machine-readable stage artifacts.
AST inspection is not a timing run.

## Verbosity and filtering

| Flag | Additional information |
| --- | --- |
| `-v` | Phase and pass summaries |
| `-vv` | IR changes, CFG/value summaries, effects, verification, rollback |
| `-vvv` | Instruction decisions, parsing, lowering, ABI, escape information |
| `-vvvv` | Full IR snapshots, detailed typing, allocation, object/frame data |
| `-vvvvv` | Deep optimizer detail for source code; imported-library internals stay hidden |
| `-vvvvvv` | Includes imported-library debug, phase timing, process resources, and failure artifacts |

Imported-library type constraints are summarized by default, even at `-vvvv`.
Set `NYTRIX_TRACE_STDLIB=1` to include their full HM trace. Level five keeps
other imported-library internals out of the trace; level six includes them and
can produce very large output. Filter the relevant function or category before
capturing a large program:

```bash
NYTRIX_TRACE_STDLIB=1 build/release/ny-full -vvvv case.ny
build/release/ny-full -vvvvvv --dbg-filter=func:my_function case.ny
build/release/ny-full -vvvvvv --dbg-filter=cat:PASS,LOWER case.ny
build/release/ny-full -vvvvvv --delta-only case.ny
build/release/ny-full -vvvvvv --nyr-track-value=42 case.ny
build/release/ny-full -vvvvvv --dbg-format=json case.ny
```

Structured diagnostic records go to stderr; program output remains on stdout.
`--delta-only` suppresses unchanged IR. `--nyr-track-value=N` follows one SSA
value. `--callgraph=DEPTH` changes the bounded graph depth; the deep profile
caps its displayed edges. Process CPU time and peak RSS describe the compiler
process, including in-process execution, not individual function costs.
The deep trace reports enabled/disabled trace-tag counts by default. Set
`NYTRIX_TRACE_CONFIG_VERBOSE=1` to include the tag names.
Symbol-resolution records use compact key-value fields for lookup steps,
cache state, aliases, and final results. Repeated verbose records are folded
by default: heuristic events are grouped by numeric/symbol-normalized shape
with context samples, identical memory/ABI/regalloc-block records carry a
`(×N)` count, and contiguous vreg homes or register allocations print as
ranges and summaries. `IR_FINGERPRINT` and `OPT REGRESSION CANDIDATE` records
aggregate per pass, unchanged full-IR pass dumps report one total, and IR diffs
show the first few changes plus `+N more`. Large functions print one-line IR
summaries (`insts/values/blocks loads/stores/branches/calls`) instead of full
listings once a run is large; functions with many pass-stat rows collapse to a
moved-pass summary. Set `NYTRIX_VERBOSE_RAW=1` to disable all compaction,
`NYTRIX_FULL_NYIR_DUMP=1` for full IR listings and diffs,
`NYTRIX_TRACE_FINGERPRINT_FULL=1` for per-pass fingerprint hashes,
`NYTRIX_PASS_STATS_FULL=1` for complete pass-stat tables,
`NYTRIX_DBG_REGALLOC_FULL=1` to restore the complete register-assignment map,
or `NYTRIX_TRACE_FUNCTION_MEMORY=1` for per-function memory-boundary lines.
Use `--dbg-filter=func:NAME` to keep full IR listings for one function.

Explicit `NY_TRACE_<FEATURE>=0` settings can disable a centralized trace.
A master switch bypasses per-category defaults: `NYTRIX_TRACE=all` enables
every known trace category, and `NYTRIX_TRACE_DEEP=1` (or `NY_TRACE_DEEP=1`)
forces all traces on regardless of the default heuristics.
The high-volume import alias trace remains opt-in with
`NYTRIX_TRACE_IMPORTS=1`. `NYTRIX_TRACE_FILTER` narrows trace categories.
The in-tree executable's `--help` is the authority for build-specific options.

## Miscompilation and verifier failures

1. Reproduce the result with the original optimization and backend settings.
2. Enable verification and inspect the earliest invalid or behavior-changing
   pass, not just final IR.
3. Compare the pass input, accepted/rejected candidates, output, and verifier
   result. Use pass-disable or stop-after controls to isolate the candidate.
4. Exercise the corrected source on the same route. Include nearby boundary,
   alias, trap, effect, and control-flow cases relevant to the transform.

A rollback preserves the last valid IR for diagnosis; it does not establish
that the rejected transform was semantically correct. `--nyr-fingerprint` and
`--nyr-flaky-check` help investigate unexpected or nondeterministic changes.

## Types, traits, and effects

Read the first source-located failure. Follow its concrete constraints,
substitutions, selected implementation, and containing function's effect
summary. A value becoming unknown earlier in the pipeline can explain a later
conversion or ABI failure. Use `--explain=types`, `--explain=signatures`,
`--explain=fallbacks`, or `--explain=any` for a focused view.

An inconclusive proof, callback row, or ownership shape is not established
safety. See [Types](../spec/types.md), [Functions](../spec/functions.md), and
[Ownership](../spec/ownership.md) for their distinct contracts.

## Native lowering and register allocation

Follow one value through NYIR representation, machine selection, ABI argument
classification, allocated registers/stack homes, and final relocations. Typed
integers and dynamic tagged values are different representations; a pointer
must not accidentally cross an integer tagging boundary.

Select controls for the failing stage:

- `NY_DUMP_OBJ_NYIR=1`: object-path NYIR.
- `NY_DUMP_MACH=1`: machine lowering and form.
- `NY_KEEP_ASM=1`: preserve temporary assembly.
- `NY_DUMP_REGALLOC=FUNCTION`: segment and frame/home information for a selected
  function; verify the exact supported filter spelling in the current build.
- `NY_DUMP_REGALLOC_CONFLICTS=1`: loop-edge retained/evicted segments, blocks,
  physical colors, and reasons.
- `NY_TRACE_X64_SIB_FILTER=FUNCTION`: x86-64 indexed-address folding decisions,
  used with deep tracing and a matching function filter.

Disassemble the object or executable used by the measurement. The readable
text-assembly emitter and linked object encoder are distinct paths; a frame
or load in one is not automatically present in the other.

For editor debugging, compile with `-g` and use the same target and flags as
the failing run. Native x86-64 source breakpoints depend on instruction
offsets surviving machine encoding into the DWARF line table; a GDB DAP
breakpoint reported as pending means the requested source line has no
executable row in that table. To inspect LLVM debug locations independently,
emit IR with `ny --emit=ir=build/program.ll -g --run=none case.ny`, then run
`opt -passes=verify -disable-output build/program.ll`.

## Crashes, hangs, and runtime failures

Separate compile time from execution time before classifying a timeout.
Retain exit status, stderr, source stack, and output. For a runtime failure,
use `-trace`; for a compiler crash, run `ny-full` under the debugger so the
launcher does not obscure the failing process:

```bash
gdb -q -batch -ex run -ex 'bt 20' --args \
  build/release/ny-full --no-progress case.ny
```

Failure bundles from `--dump-on-error` and the pipeline's deeper dump options
contain only artifacts produced before failure. A parse failure cannot supply
valid post-optimization IR. For memory faults, use the separate sanitizer builds
in [Contributing](../CONTRIBUTE.md#sanitizers-and-memory-tools).

If file execution and the REPL differ, compare parsing, expansion, typing,
resolution, and execution before changing the REPL display layer. For terminal
failures, retain raw output and terminal state; for graphics, see
[UI verification](ui.md#verification).

## Adding useful diagnostics

Add a trace at the decision you need to inspect. Use `ny_dbg_*`
or the centralized `ny_trace_*` gate and include inputs, selected/rejected
operation, reason, function/pass, and source or IR position where available.
Test the gate before formatting strings, walking IR, allocating, or collecting
expensive statistics. Deduplicate repeated events and summarize suppression.
Keep text and JSON fields equivalent and escape source text through the logger.

Build and run the smallest reproducer with the trace enabled and disabled.
The enabled record must answer the missing question; the disabled path must
remain quiet. Remove one-off print probes. Record the operands and rule that
ran; a plausible explanation or profile percentage is not sufficient.

## Compare generated code and isolate a miscompile

For a C frontend mismatch, first compare a stable checksum with GCC or a
trusted Nytrix route, and check the reduced input for undefined behavior. Then
separate optimizer output from object emission. `NYC_NO_MACH_OBJECT=1` selects
the direct NYIR encoder for C; if that route is also wrong, investigate the
IR before the machine object writer. Disable one pass at a time with
`NYC_DISABLE_PASS=NAME` or `--nyr-pass=disable:NAME`; the pass whose removal
hides the failure is a lead, not proof of fault. Add checkpoints and find the
first wrong value before changing the compiler.

`NYTRIX_DUMP_FINAL_NYIR=1` prints final C NYIR;
`NYTRIX_DUMP_PREVEC_NYIR=1` prints the pre-vectorization form. `NYC_PP_TRACE=1`
and `nyc -E` help inspect preprocessing and modeled headers. For machine
output, inspect the object or linked executable with `objdump`; readable
`--emit=asm` output can take a different route from the bytes written to an
object. Compare instruction counts before timing on a loaded host.

For a frontend or encoder hypothesis, `NYTRIX_NO_HOME_DSE=1` and
`NYTRIX_FORCE_STACK_GPR=1` can remove risky lowering layers. Use them to narrow
a reproducer, then verify the fix with normal settings and a regression.

## Source-level gotchas

- `;` begins a comment and consumes the remainder of the line, including text
  that might look like a string literal.
- `nil` is distinct from integer zero; for example, an absent environment
  variable returned by `__env_get` is `nil`.
- Inside a method, calling the method's own bare name is recursive.
- Tagged integers use `(n << 1) | 1`; raw odd values and tagged values cannot
  be distinguished at runtime solely by that bit pattern.
- When scratch code cannot selectively import a private name, import the
  containing module and qualify or use the name there.

## Safety

Nytrix does not make every program memory-safe by default. This page shows the
checks you can turn on, what each one catches, and what it costs. Start with
[ownership contracts](#ownership) for the opt-in static checks.

Prerequisites: [Start tour](start.md#tour) for bindings and function calls.

### Ownership

Ownership contracts say whether a callee borrows a value temporarily or takes
responsibility for it. Analysis is opt-in and bounded; see the
[specification](../spec/ownership.md) for supported rules.

#### Borrow a value

The borrowed value remains available through its owner:

```ny
use core

def source = [1, 2, 3]
def view = borrow(source)
assert_eq(len(view), 3, "borrowed length")
assert_eq(len(source), 3, "owner remains available")
```

This behavior is also covered by
[`ownership.nshape`](../../labs/tests/lang/memory/ownership.nshape).

#### Choose the contract

| Situation | Contract |
| --- | --- |
| The callee reads a value without keeping it | `@borrows(value)` |
| A returned view refers to an argument | `@returns_borrow(value)` |
| The callee takes responsibility for an argument | `@consumes(value)` |
| The callee releases an owned resource | `@releases(value)` |
| A fresh result belongs to the caller | `@returns_owned` |
| The callee changes a supported argument | `@mutates(value)` |

Declare the contract on the function that owns the boundary. Keep foreign
resource cleanup in a small wrapper, and use `with` when the resource must be
released at scope exit. A borrow must not outlive its owner; clone or return an
owned value when the lifetime cannot be tied to an argument.

#### Static checks

```bash
ny --borrow-check file.ny
ny --borrow-check --ownership-check=strict file.ny
ny --mode=safe file.ny
```

`--borrow-check` reports supported issues without selecting RAII cleanup.
`--ownership-check=strict` promotes those diagnostics to errors.
`--heap=raii` selects ownership-aware cleanup; `--mode=safe` enables the broader safety
profile. These modes do not turn unsupported source shapes into proven-safe
ones.

`@allowance(parameter, [lower, upper])` can constrain how often a parameter is
used on supported control-flow paths. Use it only when the count is part of the
API contract; the checker rejects an allowance it cannot validate.

#### Verify the boundary

Test both valid and invalid use for the resource and control-flow shape you
rely on. A pass on one backend does not prove every alias or aggregate form.
See [Testing](#testing) for focused fixture commands and
[Implementation status](status.md) for known limits.

Related ownership references:

- [Ownership specification](../spec/ownership.md) — checker rules and limits.
- [Runtime](../spec/runtime.md#ownership) — ownership modes and cleanup.
- [Testing](#testing) — exercise the exact source shape.

### The safe heap

`--heap=safe` puts the allocations your program makes itself (`malloc`,
`zalloc`, `realloc`, and the raw heap) on guard pages. It uses virtual-memory
protection on both POSIX and Windows:

- Each block is rounded to 16-byte alignment and ends at an inaccessible
  page. An access beyond that rounded payload traps.
- Compiling with `--heap=safe` or `--mode=safe` also instruments Nytrix
  `load8`/`store8` accesses against the requested payload size. This catches
  accesses into alignment padding, negative offsets, and out-of-range
  interior-pointer accesses. Other raw access widths and foreign C accesses
  do not receive those byte-intrinsic checks.
- `free` makes the whole block inaccessible and keeps it quarantined, so a
  later read or write traps instead of silently using recycled memory.
- Freeing the same block twice is reported.
- Blocks that are never freed are listed when the program exits.

```ny
fn run() int {
   mut p = malloc(16)
   store8(p, 1, 15)   // last byte: fine
   store8(p, 2, 16)   // one past the end
   0
}
run()
```

```text
$ ny --heap=safe overflow.ny
Nytrix safe-heap: heap-buffer-overflow at 0x7f...000 (block 0x7f...ff0, 16 byte(s))
```

The process exits with status 134. The other messages are
`use-after-free`, `double free`, and, at exit with status unchanged,
`leak: N allocation(s), M byte(s) never freed`.

The runtime's own objects (strings, lists, dictionaries) keep the normal
allocator, so only blocks the program allocates pay the cost: every allocation
maps its own pages (several microseconds and at least two pages of address
space) and quarantined blocks are kept until 512 MiB or 8191 blocks are held.
Instrumented byte accesses add metadata lookup and synchronization;
interior pointers can require a registry scan.
Use it for tests and debugging, not for production runs.

`--heap=safe` is a compile-time choice. It also applies to executables you save
with `--output`. A program that was built without it can still be checked by
running it with `NYTRIX_SAFE_HEAP=1` in its environment; do not set that
variable for the compiler itself.
Runtime opt-in enables the guard-page allocator but does not retroactively
insert requested-size byte checks; recompile for that instrumentation.

`NYTRIX_SAFE_HEAP_TRACE=1` adds the faulting instruction address to each trap.

### Dynamic indices into stack and foreign buffers

For memory outside the safe heap, pass its byte extent directly to
`load8(address, index, extent)` or `store8(address, value, index, extent)`:

```ny
fn stack_byte(int index) int {
   mut int cell = 73
   def address = addr_of(cell)
   load8(address, index, 8)
}
```

An explicit nonnegative extent checks `0 <= index < extent` before either
access, including zero-sized buffers. Extents below `-1` are rejected.
The default `-1` retains the existing raw-access contract; it is not a checked
extent. Range failures panic and run registered defers. These checks work
under the safe profile and independently of the safe-heap allocator.

`assert_compile_range` remains a compile-time proof operation, not a runtime
test. `checked_fin(index, extent)` is an alternative when a bounded index
must cross an API boundary; it requires a positive extent and retains its
`Fin<extent>` type. Scalar index parameters are values, not reference-alias
roots; taking a scalar parameter's address still makes it an alias-analysis root.

A `requires` contract can prove a numeric index range at a raw-memory function
boundary when the caller discharges that precondition. This proves only the
index expression; it does not establish that the supplied extent matches the
actual allocation or that the pointer is still live.

The supplied extent must match the actual buffer. A checked access does not
discover a foreign allocation's size, prove a pointer is still live, or make
an unsafe C binding safe. The checked foreign-buffer regression uses
foreign `calloc`, observes writes through C `memcmp`, and frees the buffer
on both normal and failing checks. Its native, LLVM MCJIT, and LLVM ORC
matrix covers checked-index and direct-extent forms, negative indices, both
valid boundary bytes, the first invalid byte, and empty/negative extents.

### Allocation failure

`malloc`, `malloc_raw`, `calloc_raw`, `zalloc`, and `realloc` return `0` when
they cannot allocate. Check the result before using it. On a failed `realloc`,
the original block remains valid and must still be freed or retained:

```ny
mut buffer = malloc(4096)
if !buffer {
   print("out of memory")
   return 1
}
```

To prove those paths run, set `NYTRIX_FAIL_ALLOC_AFTER=N`: the (N+1)th and later
`malloc`, `zalloc`, raw-heap, and raw `realloc` allocation requests return `0`.
A failed `realloc` keeps its input block valid.

```text
$ NYTRIX_FAIL_ALLOC_AFTER=3 ny program.ny
```

For allocation-failure testing of a saved program, compile first and inject
only when running the executable. This keeps compiler/tool allocations out of
the program's allocation budget:

```text
$ ny --native-backend=llvm --output=app program.ny
$ NYTRIX_FAIL_ALLOC_AFTER=3 ./app
```

The null-return contract belongs to raw allocation APIs, not every
constructor. Dictionary and set constructors/growth reject capacities above
134,217,728 with a capacity-overflow panic before allocating; allocation
failures report an out-of-memory panic. They do not return an invalid object
or silently discard an insertion. Panic executes registered `defer` cleanup,
including when the panic is uncaught. `core.alloc.bump_new` also panics if its
initial buffer allocation fails; `bump_alloc` and `ctx_alloc` return `0` on
exhaustion. `core.bytes` panics on allocation failure, while `zalloc` returns
`0` like `malloc` because it is a raw buffer helper.

Native dictionary and set growth participate in the injected allocation
budget. Runtime-owned dictionary initialization and stdlib bootstrap caches
do not consume that budget. Use `with ptr` for owned raw allocations that
must be released on fallthrough, return, break, continue, or panic; a
registered `defer` provides explicit cleanup for other resources.

Internal fixed-size scratch buffers that have no failure path use the
`core` conventions `malloc_or_panic(n, what)`, `zalloc_or_panic(n, what)`, and
`realloc_or_panic(p, n, what)`. They panic with `out of memory: <what>`
instead of returning `0`, so the allocation failure is still reported and
registered `defer` cleanup runs. A failed `realloc_or_panic` leaves its input
block valid, matching `realloc`. These helpers are for implementation buffers
that are written immediately (kernel structs, hash padding, FFI scratch
space, window-system listener tables and other fixed-size platform glue);
public APIs that can report failure keep the raw `malloc`/`zalloc`
null-return contract. Platform bridges that allocate command/event scratch use
them so an OOM panic is reported instead of a null dereference inside native
code.

Every allocation path in the standard library and compiler follows one of
these contracts:

| API category | Failure contract |
| --- | --- |
| Raw `malloc`, `malloc_raw`, `calloc_raw`, `zalloc`, `realloc` | Return `0`. The caller checks before writing through the pointer; a failed `realloc` leaves the input block valid. |
| Dictionary and set constructors/growth | Panic with `out of memory: ...`; capacities above 134,217,728 panic as a capacity overflow before allocating. No invalid container is returned. |
| `core.alloc` bump/context helpers | `bump_new` panics when its initial buffer fails; `bump_alloc`, `ctx_alloc`, `ctx_realloc`, and `ctx_zalloc` return `0` on exhaustion or a missing realloc. |
| Internal fixed-size scratch (`*_or_panic`) | Panic with `out of memory: <what>` so registered `defer` cleanup runs. |
| Checked high-level fallbacks | `core.str` padding, slicing, joining, and hex formatting return `""`; `str_replace` keeps the input; `core.general.uuid` returns `""`; the Base64/Base32/Base16 encoders return `""` when their checked capacity arithmetic overflows. |

Allocation sizes are checked arithmetic, not just the allocation result:
mul/sub/add extents are validated with `core.math.checked` (or equivalent
bounds) before multiplying them into a byte count, so an overflowing element
count reports a failure instead of requesting an undersized block. This
applies to the standard library's encoded output, string, image, mesh, scene
merge, atlas, and platform buffer paths.

### Choosing a safety profile

The default reclamation policy is `--heap=manual`, with ownership checks
disabled. This preserves existing programs and adds no safety-profile checks
or inserted cleanup.
`--borrow-check` and `--ownership-check=strict` add compile-time analysis;
`--heap=raii` and `--mode=safe` also insert cleanup for supported resources,
including implicit release of provably local raw allocations (see
[Allocation failure](#allocation-failure)). Those profiles add analysis and
cleanup work; their runtime cost depends on the program and has not been
quantified here.

`--mode=safe` also enables the guard-page heap for user allocations, while
retaining its RC/RAII cleanup policy. `--heap=safe` enables the guard-page heap
without selecting strict ownership analysis. Both map and quarantine user
allocations, with substantial per-allocation overhead and retained address
space as described above. Neither is a zero-cost production profile.

### AddressSanitizer

`ny --sanitize=address file.ny` instruments emitted user code through LLVM
and links an AddressSanitizer-instrumented runtime. The command builds and
runs an executable; `--output=app` saves that executable instead. ASan reports
invalid accesses with a stack trace and terminates the program. Its shadow
memory, redzones, and access checks add runtime and memory overhead.
The `sanitizer-user-access` regression covers heap, stack, and global
buffer overflows in emitted Nytrix code.

Sanitizer requests require the LLVM backend. Explicit requests for the owned
native encoder are rejected rather than silently producing an uninstrumented
program. Instrumentation failure is a compilation error.

### UndefinedBehaviorSanitizer

`ny --sanitize=ub file.ny` (also `--sanitize=undefined`) checks emitted signed
64-bit addition, subtraction, multiplication, division, remainder, unary
negation, and null memory accesses. Checked arithmetic calls the instrumented
C runtime; null checks precede LLVM optimization so a constant null access
cannot disappear before instrumentation. Reports name the failing operation
and include generated Nytrix frames. Unsigned wrapping arithmetic is not
treated as signed overflow.

The regression runs saved executables at `-O0` and `-O2`, checking defined
boundary operations and each overflow/null mutation. Like the other lanes,
this requires a compatible host sanitizer runtime. It does not make arbitrary
foreign dependencies instrumented.

### MemorySanitizer and ThreadSanitizer

`ny --sanitize=memory file.ny` instruments emitted LLVM code and the C runtime
with MemorySanitizer. It detects use of uninitialized raw allocation bytes;
the initialization regression checks both an unwritten read and a byte written
before use. The safe heap's `0xA5` fill is initialized memory, not a substitute
for this check.

`ny --sanitize=thread file.ny` instruments emitted code and the C runtime with
ThreadSanitizer. Its regression distinguishes unsynchronized byte writes in a
worker and parent from a parent read ordered after `thread_join`. The reported
race includes the generated worker and parent functions.

Both lanes link PIE executables for sanitizer shadow-memory compatibility.
They require a supported host sanitizer runtime and compatible dependencies;
uninstrumented foreign code can hide accesses. Instrumented execution is not
a proof of initialization or race freedom for every path.

### Seeded memory fuzzing

Run the user-memory lane independently:

```sh
./make fuzz sanitizers run --user-only
```

It builds saved executables for native safe heap, LLVM safe heap, and emitted
AddressSanitizer. Four deterministic seeds exercise changing allocation sizes,
byte writes/reads, C `memchr` observations, and normal release. Mutated extents
must produce a named heap-buffer-overflow report rather than merely a nonzero
exit. The valid runs must complete without safe-heap leaks or ASan errors.
Saved ASan executables run with leak detection and abort-on-error enabled.

The same command also runs emitted UBSan arithmetic/null mutations, MSan
initialized/uninitialized reads, and TSan join-ordered/racing writes. Each
lane includes valid executions and requires a named sanitizer report for its
invalid execution; a generic crash is not success.

Without `--user-only`, the same command also runs the compiler's ASan and
UBSan lanes. `--dry-run` records the selected commands without running them.
This is a bounded reproducible campaign, not exhaustive fuzz coverage.

### What this does not cover

- The safe-heap registry does not check pointers it did not allocate (FFI
  buffers, the stack, runtime objects). Such raw byte accesses need an
  explicit checked index and a correct extent, or emitted-code sanitizer
  coverage.
- The safe heap alone does not detect uninitialized reads; raw-heap blocks
  are filled with `0xA5`. Use MemorySanitizer for uninitialized-value checks.
- Strict ownership rejects raw-pointer use after a local free or an explicit
  `@releases` call, including copied and interior aliases in supported local
  flows. `@returns_owned` factory results retain an ownership identity, and
  `@consumes` invalidates the transferred raw owner's aliases. Call contracts
  apply to every annotated parameter, not just the first. This is not general
  interprocedural inference: unknown calls, dynamic aggregate provenance, and
  unsupported control-flow shapes do not receive a safety certificate.
- Implicit RAII covers raw owners, not arbitrary handle types.
  `--heap=raii` and `--mode=safe` release a local raw allocation at the end of
  the block that holds it (fallthrough, return, break, continue, and panic).
  A declaration qualifies only when it binds one name to
  `malloc`/`zalloc`/`calloc_raw`/`__malloc` and every later use in that block
  is a raw access through a known intrinsic (`load*`/`store*`, `memset`,
  `memcpy`, `__copy_mem`, `ptr_add`/`ptr_sub`), an index into the pointer, or
  a nil test. Returning the pointer, storing or passing it anywhere, aliasing
  it into another binding, capturing it in a closure, taking its address,
  exposing it to a `defer`, or freeing it explicitly all keep manual
  ownership, so an escaping owner is never released at scope exit. File,
  socket, and other handle types still need `with`, an explicit `close`/`free`,
  or a registered `defer`; stdlib modules keep their own explicit contracts.
- `requires`/`@proves` contracts are checked for their numeric or boolean
expression, not for allocation size. A `requires index < 8` on a raw-memory
function does not prove that the caller's extent matches the real allocation,
and no contract form proves release-once for an allocation. Strict ownership
tracking rejects supported use-after-free, double-free, and alias shapes, but
it is not an extent or lifetime theorem over unknown calls.
- Worker threads release their own small-string arena and intern table when
they exit; strings created on a worker are not a shared, thread-safe pool.
Copy a worker result into a caller-owned value before sharing it across
threads.
- `./make asan` sanitizes the compiler itself; it is distinct from
  `ny --sanitize=address`, which instruments the emitted program.

### Related

- [Runtime and heap policy](../spec/runtime.md)
- [Status and execution routes](status.md)

## Testing

A Nytrix test is a program that checks an observable result and exits nonzero
when the result is wrong. Keep the smallest useful assertion close to the
behavior under test.

Prerequisites: a Nytrix compiler; repository fixture commands require the
project checkout and build tools.

Skip this guide if you only need to run one program; begin with
[Start](start.md). Use this page for reproducible assertions and repository
fixtures.

### A focused program check

```ny
use core

fn sum(int a, int b) int { a + b }

assert_eq(sum(19, 23), 42, "sum")
```

Run it directly while developing:

```bash
ny path/to/check.ny
```

### Run repository fixtures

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

#### Rerun changed cases

Use a directory and a pattern to select a file while retaining dependency
tracking. For example, run the following command twice without edits and
check the second run for `affected=0` and `skipped=2`.

```bash
ny test --changed --pattern scene.test.ny etc/labs/tests/code/probes/ui
```

Naming a file or case explicitly forces it to run even with `--changed`.
Use this form when reproducing a failure.

### The check gate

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

### Add a regression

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

#### Native analysis and protocol probes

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

#### Native decoders

Exercise each materially different stream layout with a small reference file.
For example, the JPEG fixtures under `etc/assets/images/tests`
include both noninterleaved scans and restart markers. Compare decoded samples
or pixels with the reference output. Add bounded malformed-input fixtures for
changes to framing, length validation, or allocation limits. An ordinary file
exercises the decoding path it uses, while each malformed input checks a
specific rejection boundary.

### Run one fixture directly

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

## Troubleshooting

Keep the failing command, source, flags, and first useful diagnostic. Reduce the
input until one import, type, runtime service, or native boundary owns the
failure.

Prerequisites: the failing command and its expected result.

### Triage

1. Rerun the command without changing its route or flags.
2. Use compact diagnostics to collect failures; use rich diagnostics to inspect
   source context.
3. Search the current API docs for unresolved names.
4. Separate compile-time errors from runtime and host-capability failures.
5. Reduce the input and add an assertion or focused fixture for the result.

```bash
ny --diag-compact --collect-errors file.ny
ny --diag-rich file.ny
ny doc search --symbols missing_name
```

### Imports and methods

Check that the module exports the exact name and that the import is in scope.
Receiver syntax is available only when the owning module documents it; otherwise
call the exported function directly. Use `ny doc get module.name` to inspect an
entry.

### Type and contract failures

Read the first source-located diagnostic. If a value is dynamic, add the
required type annotation or use a checked conversion. Use `--check=types` to
reject supported dynamic type cliffs. For proof, effect, or ownership
boundaries, read the corresponding spec; an unknown obligation is not evidence
that the program is safe.

### Collections and strings

`list(n)` reserves capacity but starts empty. Keep the returned value from
`append` or another operation that may replace the list:

```ny
use core

mut xs = list(4)
xs = xs.append("first")
assert_eq(xs[0], "first", "retained list update")
```

Strings have byte length; string indexing/slicing uses the documented
code-point rules. Use bytes APIs for binary protocols and explicit length-based
FFI calls when the native contract requires them.

### Ownership and native failures

Run borrow checking when values cross resource or FFI boundaries:

```bash
ny --borrow-check --ownership-check=strict file.ny
ny --mode=safe file.ny
```

For native failures, check ABI layout, pointer lifetime, handle ownership, and
text-versus-byte conversion. Verify the same target and backend that the
application uses; a successful default route does not establish native-only or
Wasm support.

### External services and packages

Set explicit timeouts and check returned status/error values for network calls.
Prefer local services in tests. For an import failure, compare the import name
with the manifest dependency, then inspect `ny pkg path` and the lockfile.

See [Native](native.md), [Networking](networking.md), [Packages](packages.md),
[Execution routes](status.md#execution-routes), and [Testing](#testing).

Next:

- [Pipeline](../spec/pipeline.md) — map a trace to its compiler stage.
- [Architecture](../spec/architecture.md) — find the owning subsystem.
- [Implementation status](status.md) — check known limitations.
