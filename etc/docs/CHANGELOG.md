<!-- nytrix-doc: {"audience":"user","featured":true,"group":"project","order":530,"summary":"Release highlights and notable changes for each version."} -->
# Changelog

Major features, capabilities and performance improvements across Nytrix releases.
Expanded release notes cover the underlying engineering and correctness work.
Versions follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Performance figures are recorded release measurements, not fresh benchmarks.

## [0.11.0] - 2026-12-13

- **Loop optimization:** pointer induction preserves the original byte offset
  when the latch update also feeds stores, exit tests, or other consumers.

- **Ed25519:** typed limb indexing preserves RFC 8032 signing results in both
  default and LLVM standalone builds.

- **NYC** carries callback argument counts through array indexing and direct
  calls returning callbacks. The x86-64 encoder checks spill layout and call
  frames and validates physical call placement and return captures. Default
  x86-64 object emission uses the machine encoder for packed aggregate calls
  and returns, and sends units requiring text emission to GNU `as`. The atomic
  fuzzer covers both return conventions for bitwise operations. Calls with
  multiple by-value stack aggregates now copy each argument to its own
  outgoing slot.

- **Compiler:** faster native compilation and execution, with broader AVX2
  vectorization, improved loop optimization and more efficient x86-64 code generation.
- **Language and verification:** typed `f32` pointer access, pure-Nytrix
  cryptography with `@constant_time` verification, and optional verification of
  final register assignments.
- **Runtime:** lower allocation and hashing overhead, faster raw-memory access,
  SHA-NI acceleration and huge-page-backed large typed buffers on Linux.
- **Networking:** pure-Ny HTTPS with connection pooling and redirects,
  bidirectional TLS 1.3 key updates and expanded protocol validation.
- **Engine:** native Studio integration, versioned geometry, progressive diffuse
  rendering with AOV export, expanded glTF animation and physics capabilities.
  The animated museum scene increased from about 0.25 to 20 fps in headless Vulkan.
- **Tooling:** lossless source formatting, native fuzzing and actual machine-code
  bytes and disassembly in `--emit asm`.
- **NYC:** indirect calls through prototyped function pointers now diagnose
  argument-count mismatches, fused indexed stores keep their base pointer, and
  the pristine Linux 7.3 gate builds and boots with no objtool warnings.

<details>
<summary>Technical details</summary>

### Compiler and code generation

- **Loop optimization:** invariant accumulator folding (`iv_elim`), single-trip loop
  collapse, edge-dominated equality propagation, loop peeling, `loop_packetize`,
  post-vectorization LICM and write-only alloca DSE. Late induction merging and address
  reassociation reduce register pressure in unrolled loops.
- **AVX2:** guarded scans (`argmin` and conditional relaxation), backward-shift loops,
  16-word reductions, packed constant remainders, invariant stores in nested loops and
  two-way unrolling of wide sum reductions. Packed i64 arithmetic shifts and scalarized
  gathers receive improved lowering.
- **x86-64 register allocation:** cross-block SIB address folding, callee-saved GPR
  promotion across calls, a ten-register SysV scalar floating-point loop pool, and up to
  four pinned scalar floats in functions containing vector loops. Scalar floating-point
  values remain register-resident across x87 trigonometric operations.
- **Instruction selection:** fused `FNMADD`, narrower multiply-add LEAs, memory
  read-modify-write folding, flag-preserving compare/select fusion, unsigned
  bounds-check fusion, and removal of redundant `vzeroupper` instructions from VEX
  scalar code.
- **Arithmetic:** quotient/remainder sharing across stores, proven nonnegative dividend
  simplification, demanded-bit analysis through multiplication, and shift/add
  reassociation break long dependency chains. Loop-carried BigInt multiply/divide reuses
  dead accumulator buffers.
- **Call boundaries:** parameters that die before the first call can move directly into
  caller-saved registers; parallel entry moves avoid unnecessary stack homes.
- **Compilation latency:** slab-allocated CFGs, per-function value-numbering tables,
  prefiltered loop clones, shared backend objects (`nyr_core`), lighter native
  preparation and elimination of unnecessary AST cloning in single-shot compilation.
- **Verification:** `NYTRIX_REGALLOC_CERT=1` verifies final x86-64 register assignments,
  live-value interference and loop homes after encoder recoloring.
  `NYTRIX_RUNTIME_FRAME_POINTERS=1` retains AOT runtime frame pointers for profiling
  Nytrix callers.
- **Loop correctness:** prevented loop-last-overwrite from dropping the final header
  evaluation and outer-loop vectorization from hijacking a conditional preheader's
  fallthrough.
- **SSA and range analysis:** corrected PHI copy ordering and invalid range metadata for
  zero-trip polyhedral loops. Cyclic value ranges now widen to prevent nonterminating
  compilation. The fallback entry encoder initializes executable arguments.
- **Vectorization correctness:** preserve array indices that share the induction update,
  final induction values and stores after the update when unrolling; scalar tails with
  unsupported secondary induction remain scalar.
- **Machine-code correctness:** corrected NaN comparisons, x86-64 carried-register
  recoloring and stale home reads, spilled-add clobbering and packed i64 arithmetic
  shifts above 32 bits.
- **Dependence analysis:** corrected overlap tests, span-calculation overflow and
  access-width comparisons used to decide whether loops can vectorize.
- **NYC function-pointer arity:** indirect calls through prototyped function
  pointers (locals, parameters, typedefs, struct fields and file-scope pointers,
  including `(void)` and variadic prototypes) now reject argument counts that
  differ from the prototype, matching GCC and Clang instead of compiling.
  Unprototyped `()` stays unchecked. The registered `callbacks` conformance case
  exercises both accepted and rejected forms across `-O0`/`-O2` and the object,
  direct and assembly routes.
- **NYC stack homes and Linux boot:** exact-occupancy stack-home coloring now
  accounts for every value the emitter reads through an address, mask-test,
  delayed-compare or sign-extension fusion at its consumer, not only the
  instruction's explicit operands. A fused indexed store previously could
  reuse the base pointer's home for the stored value; in the pristine Linux 7.3
  build `net_assign_generic` wrote through `data` instead of `old_ng`, causing a
  boot panic in `netlink_tap_init_net`. With the fix, the pristine v7.3 gate
  builds 3002 units through NYC with no objtool or modpost warnings and boots
  both initramfs variants under QEMU TCG and KVM with one and four CPUs.
  See the [NYC verification evidence](spec/nyc.md#verification-evidence).

### Language, runtime and networking

- Pure-Nytrix cryptographic primitives, an NYIR `@constant_time` verifier and
  `core.checksum.ogg_page_crc`. Standard-library proof solving is opt-in
  (`NYTRIX_PROOF_STDLIB=1`); the sign of integer and BigInt remainder is now specified.
  Inactive imported `#main` self-tests no longer interfere with the importing program.
- Typed `f32` pointer loads and stores lower to four-byte accesses; LLVM now preserves
  the correct access width. Fixed compile-time template assignment, imported-symbol
  shadowing, return-assignment tails, narrow external integer extensions and
  cross-module typed list operations.
- Per-thread raw allocation caches, cheaper atomic allocator initialization, 16-byte
  zeroing, inline SHA-NI and single-pass word hashing. The dictionary registry can grow
  beyond 64k entries.
- On Linux, typed buffers of at least 2 MiB are huge-page aligned and zeroed with
  `MADV_DONTNEED` instead of `calloc` (`NYTRIX_NO_TBUF_HUGEPAGE=1` restores the previous
  behavior).
- Added strided bulk primitives for copying, filling, normalization and multiply-add
  (`axpy_strided3_f32`), used in glTF vertex packing and morph targets.
- Pure-Ny HTTPS connection pooling and redirects; bidirectional TLS 1.3 `KeyUpdate`,
  secret zeroization and stricter X.509 server authentication, HTTP/1.1, HTTP/2, HTTP/3,
  QUIC, QPACK and URI validation.
- Safe-heap fixes for `free(NULL)`, tagged memory-access bounds and GC ownership. Weak
  references are pruned and relocated during collection; bump allocations invalidate the
  negative lookup cache. The fallback PRNG seeds from OS entropy while `rt_srand()`
  remains deterministic.

### Engine and rendering

- Versioned geometry, spatial cuts, progressive diffuse tile rendering with AOV export,
  expanded glTF mesh/animation/camera/scene loading and grounded physics rigs with
  locomotion, gaze and ordered replay.
- Morph targets repack only affected primitives through cached plans and bulk strided
  operations. World transforms, visibility and light poses update only affected nodes;
  static geometry uses GPU part slabs and dynamic geometry keeps its per-part path.
- Restored Vulkan pipeline caching, removed redundant pipeline-bind work, cached draw
  matrices and world boxes, and reduced animation sampling to channel-sized tables.
  ASCII glyph-atlas rendering bypasses shaping only when the text is unchanged by the
  shaper.
- Studio is now integrated into the render framework. Native editor and terminal support
  are expanded, with corrected glyph-advance measurement to prevent syntax-highlighted
  text from overlapping.

### Performance and validation

Selected measurements recorded during the release:

| Workload | Before | After |
| --- | ---: | ---: |
| Animated museum scene (headless Vulkan) | ~0.25 fps | ~20 fps |
| `fft` | 14.6 µs | 9.0 µs |
| `dgemm` | 38.4 µs | 27.0 µs |
| `call-chain` | 630 µs | 338 µs |
| `sssp` | 2.76 ms | 2.14 ms |
| `records` | 44.5 ms | 22.6 ms |
| `list-any-append` | 9.0 ms | 3.1 ms |
| `inline` | 71 µs | 36 µs |
| `sha256` | 596 µs | 525 µs |
| `page-rank` | 6.55 µs | 5.01 µs |
| `graph-bfs` | 18.0 ms | 11.9 ms |
| `towers` (direct parameter moves) | 33.4 ms | 30.2 ms |
| `mont64` | 2.54 ms | 2.28 ms |
| `pidigits` (division sharing across stores) | 8.2 µs | 6.4 µs |
| `currying` | 19.51 µs | 15.67 µs |
| `mixed-static-island` | 30.46 µs | 24.40 µs |
| `memory/bitcount` | 2.26 ms | 2.11 ms |
| `spectral` | 43.4 µs | 36.9 µs |
| `float-cmp-oracle` (shift/add reassociation) | 15.4 µs | 13.0 µs |
| `cd` | 1.216 ms | 1.130 ms |
| `povray` | 1.395 ms | 1.290 ms |
| `licm-math` | 4.38 ms | 4.06 ms |
| `statemate` (compare/select fusion) | 1.255 ms | 1.163 ms |
| `bigint-oracle` | 6.24 ms | 5.92 ms |
| `gcbench` | 16.1 ms | 13.6 ms |

- Development period: 2026-12-06–2026-12-13 (`4ae28c6a..24351b78`), 172 commits,
  84 fixture files and 66 standard-library modules added.
- The vectorizer's recorded geometric-mean speedup was 1.129× across 46 fixtures,
  concentrated in four; individual measurements above come from separate experiments,
  not a single cumulative benchmark run.
- Runtime-opaque benchmark seeds prevent constant folding in `towers`, `call-chain`,
  `knucleotide` and `inline`; results below the 100 ns timer floor remain excluded from gates and geomeans.
- Differential fuzzing compared roughly 1,800 random loop programs across optimization
  levels and execution routes; discovered regressions received dedicated tests.
- Optional register-allocation verification passed on every benchmark source.
- Representative comparisons: `fft` reached 9.0 µs versus 12.2 µs on the LLVM route;
  `sssp` reached 2.14 ms versus 2.28 ms; `towers` reached 30.2 ms versus 31.7 ms.
  The reported `mont64` result is level with LLVM, and `currying` and
  `mixed-static-island` are level with clang.
- The measurements also record negative results: wrapping-counter modulo and
  fallthrough-layout experiments reduced instruction counts without improving
  runtime; they are not counted as performance wins.

See the [runtime measurements](spec/stats.md#native-and-c-runtime-comparison)
for broader benchmark results and remaining optimization gaps.

</details>

## [0.10.0] - 2026-12-06

- **Compiler:** lower compilation latency through cached native executables,
  demand-driven inference and faster compiler lookups, alongside improved
  vectorization and native code generation.
- **NYC:** broader GNU C compatibility, aggregate calling conventions, inline
  assembly and ELF support, advancing native Linux kernel compilation.
- **Language and safety:** stronger ownership contracts, guard-page heaps and
  emitted-code ASan, TSan, MSan and UBSan support on supported routes.
- **Native analysis and debugging:** SAT/SMT solving through `core.math.smt`,
  expanded decompilation and emulation, and x86-64 DWARF source and local-variable information.
- **Standard library:** native TLS 1.3 and HTTP/2, local QUIC/QPACK coverage,
  faster arbitrary-precision arithmetic and pure-Ny audio decoders.
- **UI framework:** declarative XML components, richer grid/flex layout and
  reusable rendering state.

<details>
<summary>Technical details</summary>

### NYC and native Linux compilation

- **GNU C semantics:** expanded `typeof`, compound literals, multidimensional arrays,
  function-pointer typedefs, weak aliases, named sections, alignment attributes and
  aggregate initializers. `_Bool` conversions normalize values to 0 or 1 without
  truncating pointers or wide scalars.
- **SysV ABI:** mixed INTEGER/SSE aggregate parameters and returns, register-bank
  rollback for aggregates, stack arguments and variadic extraction; integer-only
  `-mno-sse` variadics preserve the calling convention. i386 variadic definitions
  support mixed widths, aggregate arguments and hidden results across regparm settings.
- **Inline assembly:** improved tied operands, fixed-register inputs, condition outputs,
  FS/GS-qualified accesses, `asm goto`, local labels, stack switches, and preservation
  of live registers. Added lowering and targeted validation for CPUID,
  MSR/control-register access, CRC32, repeated string operations and bit-string
  instructions.
- **ELF and PIC:** correct weak interposition, symbol aliases, section flags, signed
  relocations, GOT/PC-relative addressing and read-only constant storage. Function and
  label address handling now preserves required symbols and control flow.
- **Hardening and debugging:** real SysV stack canaries, branch-protected assembly with
  ENDBR at indirect targets, DWARF subprograms and source-line mappings;
  `--debug-locals` adds frame-relative locals, lexical scopes and location lists.
  Optimized-away locals remain undescribed; unsupported direct-object protection modes
  fail explicitly.
- **Optimization:** required `always_inline` expansion at every optimization level,
  specialization of private functions with constant arguments, pruning of unreachable
  callbacks and static data, improved volatile handling, aggregate-return preservation
  and smaller i386/real-mode encodings.
- **Linux kernel progress:** strict builds of targeted kernel, vDSO, setup and
  decompressor translation units; ring-zero QEMU checks for supported privileged
  instructions. Real-mode setup fits its sector budget, but memory limits and remaining
  link blockers still prevent a full `bzImage`. Physical hardware execution of
  privileged probes was not established.

### Compiler, backends and analysis

- Demand-driven Hindley–Milner standard-library inference (`NYTRIX_HM_EAGER_STD=1`
  restores eager inference), indexed module exports and reachability, cached refinement
  and environment lookups, reusable CFG/RPO buffers and cheaper unification when
  diagnostic tracing is disabled.
- Eligible native runs reuse cached executable images before parsing; incremental
  dependency inventories track removed and ambiguous providers and invalidate affected
  consumers.
- Improved carry-aware vector register assignment, loop tiling, narrowing, select
  conversion, jump threading, tail calls and scalar/vector lowering. Integer-to-double
  reductions preserve floating-point addition order.
- More precise range and alias facts, private stack-field forwarding across unrelated
  calls and memory SSA at joins. Fixed escaping PHI values, instruction-effect metadata
  after inlining and operand initialization during SSA compaction.
- Expanded native instruction and object emission, with targeted ABI and lowering
  improvements across x86, ARM/AArch64, RISC-V, AVR, MIPS, PowerPC and experimental
  Wasm/BPF routes. Unsupported target operations fail explicitly.
- Native SAT/SMT via `core.math.smt`; solver assertions cannot silently drop unsupported
  expressions. Decompiler supports sectionless ELF executable segments, additional x86
  operations and Ny-style lifted statements, with explicit failure for unsupported
  semantic lifts.

### Language and memory safety

- Stronger ownership tracking through aliases, interior pointers, resource-bearing
  fields, owned factories and consuming calls. Borrow-escape checks and resource
  extraction now preserve conservative ownership rules.
- Scoped cleanup runs on normal exits and uncaught panics, including top-level lexical
  defers. Ownership errors fail shared type validation instead of returning success
  after a diagnostic.
- Guard-page heap protection checks the requested allocation size, not the rounded
  capacity. Explicitly bounded stack/FFI accesses validate dynamic byte extents before
  memory operations; unbounded raw APIs retain their compatibility contract.
- ASan, TSan, MSan and UBSan cover emitted code and runtime paths as supported;
  unsupported encoders or failed instrumentation reject compilation. Added checks for
  arithmetic overflow, null accesses, uninitialized bytes, races and allocation
  failures.
- Checked dictionary/set growth, substitution-table recovery after partial allocation
  failures, bump-allocator overflow and exhaustion, and resource cleanup under injected
  failures.
- Corrected currying, callback/effect inference, dynamic indexing, tagged float returns,
  integer conversions of dynamic-list elements and copy-on-write list aliases mutated
  inside loops.

### Standard library, UI and networking

- Native TLS 1.3 and HTTP/2 clients, local QUIC/QPACK coverage, and protocol handling
  fixes for DICT, IMAP, TFTP, FTP, SSH and SFTP.
- Large Linux allocations request transparent huge pages; string repetition uses a
  bounded pattern buffer. BigInt/BigFloat operations, typed buffers, hashing and text
  building receive runtime fast paths.
- Declarative XML components with slots, widgets and typed actions; grid/flex layout
  adds intrinsic tracks, spanning, alignment and dense flow. The raw int64 flex arena
  solves into caller-owned storage without allocation, laying out 111 nodes in about 0.2
  ms.
- Retained canvas draw blocks (`vg.cache_begin` / `vg.cache_end`) reuse vertex and
  render state across frames; per-instance SDF clipping avoids repeated scissor flushes.
- Pure-Ny AU ADPCM (G.721/G.722/G.723), native FLAC/Ogg FLAC and MPEG Layers I–III
  decoding with seeking and frame-range reads without libsndfile for these formats.
- Allocation arithmetic, buffer bounds and failure cleanup hardened across BMP, GIF,
  PNG, JPEG, TGA, zlib, LZ4, audio, filesystem watching and platform rendering backends.

### Performance and validation

Selected measurements recorded during the release:

| Workload | Before | After |
| --- | ---: | ---: |
| Pong cold native `-O3` compile | 14.78 s | 8.50–9.20 s |
| Editor cold native `-O3` compile | 33.92 s | 21.00–28.03 s |
| `xz` | 4.24 ms | 1.84–1.94 ms |
| `fhourstones` | 3.61 ms | 2.29–2.38 ms |
| `mandel` | 335 µs | 137 µs |
| `bigint-oracle` | 32.2 ms | 11.0–17.2 ms |
| `nussinov` | 4.11 ms | 3.82 ms |

- Development period: 2026-09-09–2026-12-06.
- The serial 110-fixture benchmark matched every checksum and passed all recorded
  performance budgets.
- Linux real-mode setup replay fits its sector limit, but the separate setup memory limit
  still prevents generation of a `bzImage`.

See the [runtime measurements](spec/stats.md#native-and-c-runtime-comparison) and
[NYC verification evidence](spec/nyc.md#verification-evidence) for results and limitations.

</details>

## [0.9] - 2026-08-21

- In-tree C header frontend for GNU C declarations, aggregates, macros and
  variadics, with bounded parsing of untrusted headers.
- Optional GMP acceleration, `-Oz`, compile-time `#assert`, `core.report`
  diagnostics, `--zero-init` and native decompilation and symbolic execution.
- Optional LLVM emission and JIT alongside the native backend; system linking
  becomes the default.
- Faster tagged-integer operations, SSA promotion and typed-buffer analysis,
  with expanded compiler and benchmark diagnostics.
- Linux/x86-64 syscall restrictions for process creation and executable-memory
  remapping.

## [0.8] - 2026-07-13

- Compile-time proof witnesses through `prove(condition[, message])`, backed by
  `core.math.logic` rewriting, certificates, bounded solvers and Prolog-style
  unification and backtracking.
- Native filesystem watching and event-driven hot reload on Linux, macOS and
  Windows.
- More efficient NYIR register allocation, copy elimination, immediate
  selection and x86-64 call lowering.
- Stronger JIT/AOT cache integrity, source-bound REPL snapshots and sanitizer isolation.

## [0.7] - 2026-06-30

- LLVM-free native backends for x86-64, i386, ARM, AArch64 and RISC-V;
  experimental paths for WebAssembly, BPF, PowerPC, MIPS and AVR.
- In-process ELF, COFF and Mach-O object emission and a limited internal ELF linker.
- Typed pointer dereferencing, compound assignments through pointers and
  `addr_of(local)`.
- Standalone WebAssembly output for `wasm-emscripten`, with `_ny_top_entry`
  and explicit import aliases.

## [0.6] - 2026-06-30

- Public fuzzing and benchmarking tools, radix helpers, stream and block
  ciphers, public-key cryptography and lattice/factorization modules.
- Expanded SVG rendering and terminal color support, with glTF hot paths
  implemented in Ny.
- Independent `--borrow-check` and `--ownership-strict` controls, Z3 enabled
  by default and elimination of proven-unnecessary floating-point division checks.

## [0.5] - 2026-06-05

- Native editor and engine viewer with asset browsing, scene inspection and
  transform tools.
- OpenGL, WebGL and Vulkan viewer paths, initial WebAssembly backend support
  and a standalone rendering framework.
- Function declarations adopt `fn foo(type arg) ret` instead of
  `fn foo(type: arg): ret`; module self-checks use `#main` blocks.

## [0.4] - 2026-05-30

- Hindley–Milner type inference, monomorphic specialization, ownership
  contracts, borrow syntax and `--safe-mode`.
- `handle`, `fnptr` and `seq` types, layout guards and compile-time reflection.
- Expanded cross-platform windowing and input support.
- Unified CLI through `ny fmt`, `ny test`, `ny doc`, `ny perf`, `ny make`,
  `ny pkg` and `ny new`.
- Standardized raw integer representations and default native optimization at `-O2`.

## [0.3] - 2026-04-13

- glTF and Meshopt support, image parsers, Vulkan scene rendering and shader
  infrastructure.
- Terminal rendering, Win32 windowing, networking and JACK audio support.
- Platform APIs organized under `core.os`, with window backends in
  `core.os.render.window`.
- Default loop register allocation, expanded BigInt support and faster graphics
  workloads.

## [0.2] - 2026-03-09

- Parser, AST, semantic analysis, lowering, JIT and native runtime bridge.
- Enums, packed layouts, `sizeof`, pointers, `try`, reflection, effects and
  `#main` entry guards.
- Interactive REPL, completion, LSP commands and build/web tooling.
- Standard-library numeric, text, I/O, cryptography, networking, audio and early
  UI/Vulkan capabilities.
- Standard library relocated to `lib/`, with native build and bundle tooling
  replacing Python implementations.

## [0.1] - 2025-12-24

- First buildable Nytrix launcher and runtime scaffold, with CMake, build tooling
  and smoke tests.
