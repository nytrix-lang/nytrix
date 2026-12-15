<!-- nytrix-doc: {"audience":"user","featured":true,"group":"project","order":530,"summary":"Release highlights and notable changes for each version."} -->
# Changelog

All notable changes to Nytrix are documented in this file. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and release versions
follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html). Measurements
and local artifacts, where mentioned, describe validation performed for that
release rather than a fresh run of the current checkout.

## [0.11.0] - 2026-12-13

- **Compiler & NYR/x86-64:** faster `-O3` codegen and compilation across
  numeric, graph, string, and container benchmarks (`iv_elim` loop-invariant
  accumulator folding, guarded-scan & backward-shift AVX2 vectorization,
  16-word reductions, `loop_packetize` integration, post-vectorize/alloca
  LICM, write-only alloca DSE, cross-block SIB LEAs, callee-saved GPR
  promotion, 10-register SysV loop FPR pool, `FNMADD` fusion, real encoder bytes
  and disassembly in `--emit asm`).
- **Runtime & safety:** per-thread raw chunk/page caches, fast `rt_store64_idx`
  raw path, consolidated atomic allocator state + 16B zero fill, chunk0
  `bf_ptr` fast path, inline SHA-NI, and single-pass word hashing; fixed
  `--heap=safe` `free(NULL)` aborts, weak-reference GC pruning/relocation,
  bump-alloc negative-cache invalidation, GC exclusions in `free`/`realloc`,
  `rt_memset` bounds checking, `rt_store64_idx` `NY_MAGIC1` guards, and
  `/dev/urandom` fallback PRNG seeding.
- **Language & standard library:** added typed-ptr `f32` access, pure-Nytrix
  verified crypto with `@constant_time` NYIR verification, `ogg_page_crc`,
  modularized stdlib helpers, and fixes for comptime template-param
  assignment, shadowed/imported module globals, `%` sign semantics, and
  stdlib proof-policy gating (`NYTRIX_PROOF_STDLIB=1`).
- **Networking & TLS 1.3:** pure-Ny HTTPS client with connection pooling and
  unified redirect handling, bidirectional TLS 1.3 `KeyUpdate`, `_t_wipe`
  secret zeroization, and hardened HTTP/1.1, HTTP/2, HTTP/3, QUIC, QPACK,
  URI, and X.509 validation backed by strictness probes.
- **3D engine, render & Studio UI:** versioned geometry storage and spatial
  cuts, progressive diffuse tile rendering with AOV export, grounded physics rigs
  (seam crossing, head gaze aiming, ordered replay), expanded glTF
  mesh/animation/camera/scene loading, native Studio editor inside the render
  framework, Midnight Violet default theme + 4 shared themes, asset file
  finder, display-zoom scaling, and vterm scrollback. The animated museum scene
  went from about 0.25 to about 20 frames per second (headless Vulkan): morph,
  pose, visibility, light and draw work now touches only what animates.
- **Fuzzing, formatting & build:** migrated native fuzz kernel and grammar
  mutator suites, lossless Ny lexer and compiled `ny-fmt-structure` worker,
  shared `nyr_core` object library, on-demand `ny-backend-test` binary, and
  modular `src/cmd/tools/fmt/converters/c/` tools.

<details>
<summary>Details</summary>

- Development period: 2026-12-06–2026-12-13 (`4ae28c6a..24351b78`).
- 172 commits (57 perf, 54 fix, 26 feat, 13 refactor, 7 style, 5 chore, 4
  test, 4 docs, 1 build, 1 ci); 1045 files changed, +84865 / -25420 lines.
- Tests: 84 fixture files added, 11 removed; standard library: 66 modules
  added, 2 removed.
- Largest areas of change: backend: optimizer passes (57 files, +19468/-2936);
  stdlib: UI / render / engine (83 files, +15817/-1099); src: other (82 files,
  +9604/-2424); tests (275 files, +8034/-2654); etc: other (257 files,
  +1685/-8455); stdlib: math / crypto / parsers (79 files, +7595/-688); tools
  and CLI (28 files, +6340/-930); stdlib: networking (33 files, +2912/-1913).

### Added

- Pure-Nytrix verified cryptography suite (`core.math.cipher` / crypto probes)
  and `@constant_time` NYIR verification pass; `core.checksum.ogg_page_crc`.
- Native fuzz kernel, grammar mutator, and migrated compiler/runtime fuzz
  suites.
- Pure-Ny HTTPS client with connection pooling and unified redirect handling,
  bidirectional TLS 1.3 `KeyUpdate`, and strictness probes for HTTP, HTTP/2,
  HTTP/3, QUIC, QPACK, URI, and X.509 trust/EKU/KeyUsage validation.
- Versioned geometry storage, spatial cuts, progressive diffuse tile
  rendering with AOV export, expanded glTF mesh/animation/scene/camera loading,
  and grounded physics rig locomotion/gaze/replay controls.
- Native Studio editor integrated into the render framework, Midnight Violet
  default theme + 4 shared Studio themes, file manager/finder (`finder.ny`,
  `files.ny`), vterm scrollback, and UI/physics probes (`engine-finder`,
  `term-scrollback`, `museum-throughput`).
- Lossless Ny lexer (`ny-fmt`) and cached `ny-fmt-structure` source analysis
  worker; typed-ptr `f32` load/store support and real encoder byte +
  disassembly output under `--emit asm`.
- `NYTRIX_RUNTIME_FRAME_POINTERS=1` keeps frame pointers in the optimized
  AOT runtime (own runtime cache key) so `perf --call-graph=fp` attributes
  runtime samples to their Nytrix callers.
- `axpy_strided3_f32` strided multiply-add primitive (runtime raw/tagged
  pair, `core` wrapper) used for bulk morph-target application, alongside
  `copy_strided32`, `fill_strided32`, `normalize_strided3_f32` and
  `copy_uint_strided` for glTF vertex and index packing.
- `NYTRIX_REGALLOC_CERT=1` re-verifies the register assignment the x86-64
  encoder emits, after its own recoloring passes, in the spirit of certified
  graph colouring (Dold et al., CP 2026): legal colours, no two live values in
  one register, and loop homes checked by interference on the machine IR. It
  passes on every bench source; the `regalloc-certificate` fixture runs it.
- Bench report gates list per-fixture gaps and link per-fixture artifacts;
  `ny-lint` embeds optional C oracles and parses its database safely.
- Missing `NYIR_EFFECT_*` runtime summaries (`rt_ptr_add/sub/_i64`,
  `rt_load32_f64`/`rt_store32_f64`, `rt_str_*`, `rt_malloc_i64`,
  `rt_calloc_raw_i64`, `rt_zalloc_raw`, FENV/ALLOCATION alignment) gated by
  `NYTRIX_NO_RUNTIME_EFFECT_SUMMARIES`.

### Changed

- Moved the macOS Cocoa text input client from C into Ny, refactored stdlib
  helpers (`core/checksum.ny`, `core/str.ny`, `core/math/parse/data/`), and
  removed repeated module self-test duplication.
- Shared the neutral backend via `nyr_core` and split the ~170 backend C test
  units into the on-demand `ny-backend-test` executable (`ny-full
  --backend-test`).
- Gated standard-library proof solver runs behind `NYTRIX_PROOF_STDLIB=1` so
  user builds with `refine` do not re-prove `core` self-tests by default.
- Seeded the fallback PRNG once from OS CSPRNG (`/dev/urandom` / Windows
  entropy) on first use rather than a fixed compile-time seed while keeping
  deterministic `rt_srand()`.
- Unified environment flag parsing in `src/base`, typed the builtin
  attribute callbacks, shortened the rounded-rect shader filename, and
  reformatted C sources and comments repo-wide.
- Engine scroll zoom scales the field of view by a constant ratio per notch
  and eases toward it with frame-time-independent damping (`NY_UI_ZOOM_EASE=0`
  applies it at once); uncaptured mouse look clamps spikes in proportion to
  the frame time instead of dropping motion beyond 60 px on slow frames.
- The engine starts on the bare viewport with the F1 editor closed;
  `NY_UI_START_EDITOR=1` opens it at startup for scene-less runs.
- x86-64 register allocation: a carried value whose predecessor segment an
  encoder eviction recolored now reloads its home instead of trusting a
  register that no longer holds it (`sha256` in `bench/pbkdf2`; switch
  `NYTRIX_NO_CARRIED_COLOR_REPAIR`).
- `towers`, `call-chain`, `knucleotide` (algorithms) and `inline` take their
  seed from a runtime-opaque `NYTRIX_BENCH_*` value on both the Ny and C sides
  (defaults keep the checksums), so they measure runtime work instead of
  NYR/LLVM folding the whole program into a constant (`LOW` rows). Rows where
  a route finishes under the 100 ns timer floor beside a measurable reference
  with the same checksum show the bound `<0.01x` instead of `—`; gates and
  geomeans still exclude them.
- `ny-test bench-compare` / `bench-gate` key rows as `group/name`, so
  reports with same-named fixtures in two groups (`pbkdf2`) can be gated.
- The odd-residue native fixture compiles its nested program without shared
  core bytecode when run outside `./make check`.
- The measurements page (`spec/stats.md`) gained "Optimizer roadmap and measured status": how to
  split a gap between runtime, language and codegen, how to read the
  module-wide spill and vector counters, the vectorizer's measured value
  (1.129x geomean over 46 fixtures, concentrated in four) and rejection
  taxonomy, and the unscheduled allocator, alias and code-motion work with its
  switch names and the register-allocation certificate rule.
- The measurements page records three measured dead ends on `qrsyndrome` and
  `nqueens` (a wrapping counter for an invariant-offset modulo: 40.1M to 33.6M
  instructions but 9.4M to 10.4M cycles; a fallthrough layout for `x != 0`
  bodies: 1.6M fewer instructions, about 3% slower; dead literal and `not`
  encodings: no measurable change), and what remains of both gaps.
- Specified the sign of `%` for ints and BigInts; documented the public fuzz
  APIs; trimmed the README.
- Normalized `etc/labs/` benchmark scoreboards and overall gate reporting so
  serial confirmation medians update stored rows and `overall` reports the
  true worst `>=1ms` `NYR/LLVM` fixture.

### Fixed

Found by differential fuzzing (about 1,800 random loop programs compiled at `-O0`, `-O3` and both LLVM routes and compared); each has a fixture, a kill switch and a mutation check, and none changes the code of any benchmark.

- **Editor text layout matches the glyph atlas:** `gfx.font_cell_advance(font, cp)` returns the pen advance the Vulkan atlas actually draws (hinted glyphs snap to whole pixels, 10 px at 16 px JetBrains Mono versus 9.59 from `measure_text`). The editor body, small and modeline columns use it, so long syntax-highlighted lines no longer overprint at run boundaries; fixture `probes/ui/font-cell-advance`. `_draw_icon` reads sprite fields with typed `.get()` (no dynamic-fallback warnings).
- `loop_last_overwrite` collapsed a loop to its last trip but dropped the header's extra run, so a value computed from the loop variable in the header and read after the loop was one step stale (`t = i - 2` printed 28, not 29). It now declines such loops. Fixture `last-overwrite-header-exit`; `NYTRIX_NO_LAST_OVERWRITE_HEADER_CHECK=1` restores the old behaviour.
- `outer_loop_vectorize` inserted a branch into the vector prologue of a conditional preheader and so hijacked the fallthrough into the other copy of an unswitched loop; `-O3` always ran the wrong arm (523780 instead of 7). Fixture `unswitch-outer-vec-dispatch`; `NYTRIX_NO_OUTER_VEC_FALLTHROUGH_CHECK=1`.
- `phiopt` turned a phi into a copy of a value defined later in program order (the vectorizer appends its blocks at the end), so `-O3` failed to compile with `invalid unary value operand`. Fixture `phiopt-copy-program-order`; `NYTRIX_NO_PHIOPT_TEXT_ORDER=1`.
- Value-range analysis could creep one step per visit around a cyclic recurrence and never settle, so the LLVM route hung compiling a nine-line function. Ranges now widen after 1024 changes. Fixture `vrp-range-creep-terminates`; `NYTRIX_NO_VRP_CHANGE_CAP=1`.
- `polyhedral_nest` tagged the increment of a loop that never runs with the range `[start, last]`, which contradicts its operands and made the LLVM route fail to compile. Fixture `poly-nest-zero-trip-range`; `NYTRIX_NO_POLY_BODY_RANGES=1`.
- When the register-allocating encoder rejected the program entry, the direct encoder that took over never called `_ny_aot_set_args`, so `argc()` was 0 and `def int z = argc() - 1` was -1 in the built executable. Fixture `probes/entry/entry-fallback-argc`; `NYTRIX_NO_ENTRY_FALLBACK_ARGS=1`.
- `loop_vectorize` rewrote the loop counter's update `i + 1` to `i + vf`, but when `a[i + 1]` shared that value (the two sums are merged) the index read `i + vf` too, so `t += c[i + 1]` summed `c[i + 4]` and dropped three elements per lane at `-O3` (68128 instead of 68320). It now declines a loop whose counter update is read by code that is not rewritten for the vector form. Fixture `vec-iv-update-index`; `NYTRIX_NO_VEC_IV_UPDATE_USES=1`.

### Performance

- A `t % C` followed by `t / C` a few instructions later (a store between them) computes one quotient: `pidigits` 6.16 → 5.86 µs. `NYTRIX_NO_DIVREM_CONST_WINDOW=1` disables it.

- Signed `%` and `/` by a constant skip the sign fix-up, and use 32-bit division when it fits, for a value carried through a loop nest (`seed = (seed * a + b) % m`): `sha256` 596 → 525 µs, `havlak` 2.87 → 2.73 ms. `NYTRIX_NO_DIVIDEND_NONNEG_NEST=1` disables it.

- x64: `x*{3,5,9} + k` becomes a single `lea` also when only the low 32 bits of the sum are used (a sum feeding a mask): `currying` 19.51 → 15.67 µs, `mixed-static-island` 30.46 → 24.40 µs, both level with clang. `NYTRIX_NO_X64_MUL_ADD_LEA_NARROW=1` disables it.

- NYR x86-64: `a[i] = a[i] + x` with a loop-counter update between the add and the store now becomes one read-modify-write on memory; `string/knucleotide` 81 -> 77 µs (-4.7%, pinned, median of 15), checksum identical. `NYTRIX_NO_RMW_STORE_HOIST=1` disables it.

- NYR AVX2 vectorizer: a sum reduction with a long body (5-16 vector ops) unrolls 2x when the trip count splits into two-vector steps; `memory/bitcount` 2.26 -> 2.11 ms (-7%, the only bench fixture whose code changes), checksum identical. `NYTRIX_NO_VEC_UNROLL_WIDE_SUM=1` disables it.

- NYR AVX2 vectorizer: `i64` remainder by a constant vectorizes as `x - (x / C) * C`, including memory-free reductions over the induction variable (`r += (i + seed) % 501`); `call-chain` 630 -> 338 µs, `inline` 71 -> 36 µs (15 alternating runs), checksums identical; no other bench fixture moves. `NYTRIX_NO_VEC_CONST_MOD=1` disables it.

- NYR x86-64: the unsigned-compare fusion now follows single-predecessor block chains, so `x >= 0 && x < W && y >= 0 && y < H` drops the sign-bias XOR and its two pinned constants; `fhourstones` 1150 -> 1106 µs (the only bench fixture whose code changes), checksum identical. `NYTRIX_NO_UNSIGNED_CMP_CHAIN=1` disables it.

- **NYIR passes & loops:** `iv_elim` loop-invariant additive accumulator
  folding, single-trip loop collapse (`NYTRIX_NO_SINGLE_TRIP`),
  edge-dominated equality propagation (`nyr_loop_exit_eq_prop`), multi-block
  loop peeling, post-vectorize reassociated-address & unwritten-alloca LICM,
  write-only local alloca DSE, integrated `loop_packetize`, late
  `iv_merge` + `addr_const_sink`, dominating-guard comparison folding, tiny
  call-free loop-leaf inlining, and `strength_reduce` re-runs after in-place
  rewrites.
- **Vectorization & x86-64 codegen:** guarded-scan AVX2 vectorization
  (`argmin` / conditional relaxation), backward-shift loop vectorization,
  16-word reductions, `VPSRAD`/`VPBLENDD` `V256_I64` arithmetic shifts, cross-
  block SIB LEA folding, single-use loop temp demotion, callee-saved GPR
  promotion for call-crossing scalars, 10-register SysV scalar loop FPR pool,
  scalar VEX `vzeroupper` elimination, `FNMADD` encoding, memory add-imm RMW
  folding, scalarized AVX2 gather via `vpand`, and `NYIR_COPY` / value-table
  sizing speedups.
- **More NYIR passes:** `iv_merge` after `addr_reassoc` and `gvn_pre`;
  reassociation of `NO_OVERFLOW` adds on loop-carried chains; residue IVs for
  invariant-scaled remainders and odd-residue `%`; join-load folding and
  jump-threading fixes; switch-table arm sinking and compare-to-select
  sinking; CSE of identical vector splats and of unrolled address offsets onto
  a shared base; unrolling of call loops whose work is an IV-only slice; DSE
  through loop-PHI roots and packed i64 stores; LICM skipped without a
  backedge (`NYTRIX_LICM_HOLD_ADDR`); a size cap for `loop_unroll_ssa`.
- **More x86-64:** cold blocks sunk past `br_if` latches, no `vzeroupper` in
  VEX-encoded scalar float blocks, one-`mov` small literals, dead splat
  publishes skipped, frame bases folded into LEA with resident address reuse,
  a shared immediate-fold map with a reworked loop-GPR home policy, operand
  fusions with indexed RLE disjointness, and trimmed loop rotation, register
  allocation and encodings.
- **Compile speed:** slab-allocated CFG, pre-filtered loop clones and
  table-driven metadata, value-numbering tables sized per function, no AST
  clone for single-shot compiles, a lighter native prepare step, and exact
  string-builder reserves without dead `strlen` calls.
- **3D engine (museum scene, about 0.25 to 20 fps):** morph targets repack only
  the morphing primitives through a recorded plan, using bulk strided
  multiply-adds instead of per-vertex accessor reads; world matrices,
  visibility and light poses recompute only nodes under animated ones; only
  animated, skinned or material-animated parts are revisited each frame; part
  draw matrices and world boxes are cached per part and uploaded as raw f32;
  animation clips are sampled with channel-sized tables and an indexed
  merge. Vulkan mesh pipelines are cached again (they were rebuilt on every
  draw), pipeline binds skip diagnostics and known-pipeline scans when
  already bound, and the runtime dict registry grows instead of saturating at
  64k entries.
- **Engine draw and text (museum scene):** static glTF parts are drawn from a
  GPU part slab in opaque, optical and blended ranges, and only animated or
  skinned parts take the per-part CPU path; the performance HUD reports GPU,
  dynamic and culled part counts and simulation time. Plain ASCII labels are
  measured and drawn straight from the glyph atlas when the shaper leaves the
  string unchanged (decided once per font and string), so kerned pairs and
  ligatures still go through the shaper.
- **Vector functions keep their float loop registers, and repeated fills
  vectorize:** a function containing any vectorized loop used to allow one
  loop-pinned scalar float for the whole function, so a float accumulator in
  another loop lived in a stack slot (a store and reload per iteration); it
  now allows four (`NYTRIX_VEC_LOOP_FPR_MAX`, `1` restores the old limit; six
  measured slower). Stores of a loop-invariant value in a loop nested inside
  another loop now vectorize as splat stores (`NYTRIX_NO_VEC_INVARIANT_STORE`);
  one-off setup fills stay scalar because they gained nothing and shifted
  sssp and stringsearch. Across all 110 bench fixtures, the 10 whose code
  changed kept identical checksums: `dgemm` 38.4 to 27.0 us, `page-rank` 6.55
  to 5.01 us (now ahead of gcc's 4.97), `spectral` 43.4 to 36.9 us, the rest
  within 0.7%. Fixture `vec-invariant-store` (mutation-checked).
- **Shift-over-add reassociation in loop recurrences:** `ilp_reassociate`
  rewrites `((x + b) << k) + c` as `(x << k) + ((b << k) + c)` when `x` is the
  loop-carried leaf, folding nested constant shifts, so a bit-packing chain
  `acc = (acc << 1) + bit` repeated six times becomes `acc << 6` plus an
  independent tree of the bits. `float-cmp-oracle` 15.4 to 13.0 us (now ahead
  of clang's 13.7); it is the only bench fixture whose code changed.
  Switch `NYTRIX_NO_ILP_SHL_ADD`, fixture `ilp-shl-add` (mutation-checked,
  includes a chain that wraps past 2^64).
- **Scalar floats stay in registers in functions that call sin/cos:** any
  x87 `sin`/`cos` used to switch the whole function's floats to stack homes;
  the trig encoder now stages a register-resident operand through the
  result's home instead. `fft` 14.6 to 9.0 us (ahead of the LLVM route's 12.2
  and gcc's 12.0), the only bench fixture whose code changed. Switch
  `NYTRIX_NO_FP_TRIG_FAST`, fixture `x87-trig-fp-registers` (mutation-checked).
  Found by Neon from a pack of the fft source and both routes' assembly.
- **Invariant subtraction reassociation before post-vectorize LICM:**
  `inv1 + (inv2 - var)` becomes `(inv1 + inv2) - var` for scalar and packed
  i64 (and the packed `inv1 + (var + inv2)` form joins the scalar one), so the
  invariant sum is hoisted. `cd` 1.216 to 1.130 ms, `povray` 1.395 to 1.290 ms,
  `binary` and `viterbi` about 1% faster, identical checksums. Switch
  `NYTRIX_NO_LICM_INV_SUB_REASSOC`, fixture `licm-inv-sub-reassoc`
  (mutation-checked). Proposed by Neon from cd's vector loop.
- **Quotient and remainder share one division across stores:** the
  `strength_reduce` pairing of `n / d` with `n % d` stopped at any memory
  effect, so `store(a, i, cur / m); rem = cur % m` paid two `idiv`s. Both
  operations read only SSA values and the shared quotient sits where the first
  one trapped, so only control flow ends the window now. `pidigits` 8.2 to
  6.4 us (LLVM route 5.4), the only bench fixture whose code changed. Switch
  `NYTRIX_NO_DIVREM_ACROSS_EFFECTS`, fixture `divrem-share-across-stores`
  (mutation-checked).
- **Non-negative dividends drop the signed fix-up:** `overflow_check_elim`
  proves `x % C` and `x / C` (C > 1 constant) have `x` in [0, 2^63) with an
  interval evaluation that assumes a loop accumulator fed only by the
  remainder stays in [0, C-1] (the induction closes when the dividend cannot
  overflow), and feeds proven ranges into later remainders. Such operations
  skip `sar 63; sub` on the critical path, and take the existing U31 path when
  the bound fits. `licm-math` 4.38 to 4.06 ms, `loop` 1.10 to 1.02 ms,
  `float-cmp-oracle` 12.9 to 12.0 us, `time-profile` -6%, `statemate` -4%,
  identical checksums. Switch `NYTRIX_NO_DIVIDEND_NONNEG`, fixture
  `dividend-nonneg-accumulator` (mutation-checked). Suggested by Neon from
  statemate's checksum loop.
- **Selects between two constants fuse with their compare:** they used to
  materialize the predicate (`setcc; movzx; test; cmov`); now `cmp; mov; mov;
  cmov` with flag-neutral moves. `statemate` 1.255 to 1.163 ms, `dict` -3.5%,
  `radix-tree` -3%, `pbkdf2` -6%, `list-dynamic` -1%, others within noise on a
  15-run recheck. Switch `NYTRIX_NO_SELECT_TWO_CONST`, fixture
  `select-two-const-fuse` (mutation-checked).
- **Fused BigInt multiply-divide in loops** reuses the accumulator's dead
  buffer: `temp_recycle` now turns loop-carried `rt_bigint_mul_div` into the
  new `rt_bigint_mul_div_into_loop` (same ownership contract as
  `rt_bigint_div_into_loop`), removing an allocation and a free per
  iteration. `bigint-oracle` 6.24 to 5.92 ms with an identical checksum.
  Switch `NYTRIX_NO_BIGINT_MUL_DIV_INTO`, fixture `bigint-mul-div-into`
  (designed with Neon from a pack of the real runtime and pass sources).
- **Demanded bits through multiplies:** `((t & M) * n) & M` with `M = 2^k - 1`
  drops the inner mask when the product has no other use (`mont64` 2.54 to
  2.28 ms, level with the LLVM route; only `mont64` changes across the bench
  suite). Switch `NYTRIX_NO_AND_MUL_DEMANDED`, fixture `and-mul-demanded`.
- **Induction-variable merge:** in loops with six or more invariant
  `base + constant` address bases (unrolled accesses over the same arrays),
  merged streams address `(base + index) + constant` so the constants fold
  into displacements instead of each holding a base register. `sssp` 2.76 to
  2.14 ms, now ahead of the LLVM route (2.28 ms); every other bench binary is
  byte-identical. Switch `NYTRIX_NO_IV_MERGE_DISP`, fixture
  `iv-merge-displacement`.
- **Parameters that die before any call** may move straight from their
  argument register into a caller-saved register, skipping the stack home
  (functions without backward branches whose uses all precede the first
  call). `towers` 33.4 to 30.2 ms, now ahead of the LLVM route (31.7 ms);
  `radix-tree` and `list-any-append` 3-7% faster; 36 bench binaries change,
  all with identical checksums (`deltablue`/`json-parser` move by layout only:
  their hot code is instruction-identical). Switch
  `NYTRIX_NO_PARAM_DIRECT_CALLER`.
- **Entry parameters:** when a parameter's register is still another
  parameter's incoming argument register, that argument is copied out first,
  so the remaining parameters move register to register instead of through
  their stack homes (`towers` 37.3 to 33.4 ms, same checksum; switch
  `NYTRIX_NO_PARAM_PARALLEL_MOVE`, fixture `param-parallel-move`).
- **Large typed buffers:** buffers of 2 MiB and more start on a 2 MiB boundary
  so transparent huge pages cover them whole, and are zeroed with
  `MADV_DONTNEED` instead of `calloc` (Linux; `NYTRIX_NO_TBUF_HUGEPAGE=1`
  restores `calloc`). In a same-run bench, `records` went from 44.5 to
  22.6 ms, `graph-bfs` from 18.0 to 11.9 ms, `list-any-append` from 9.0 to
  3.1 ms and `gcbench` from 16.1 to 13.6 ms; NYR/C geomean over 46 fixtures
  0.96 of before.
- **Runtime & strings:** per-thread raw chunk/page caches, raw `rt_store64_idx`
  fast path, single `_Atomic uint32_t` fast-state init + 16-byte vector
  zeroing in `rt_calloc_raw_i64`, relaxed release store in `rt_free_raw`,
  chunk0 live-bitmap fast path in `bf_ptr`, inline SHA-NI block transform,
  single-pass word hashing with growing dict registry, `tbuf_copy` in
  Reed-Solomon, unboxed JPEG entropy reader, and `print(i64_to_cstr)`
  peephole folding into `rt_print_i64_raw`.

### Security

- Fixed `rt_free(NULL)` abort (`_exit(134)`) under `--heap=safe` in
  `sh_find`/`sh_owns`/`sh_release`/`sh_check_double_free`.
- Bounded `rt_memset` in the tagged ABI (`rt_check_oob`), bounded audited C
  string helpers, excluded GC-owned pointers from `rt_free_direct` /
  `rt_realloc` pool paths, and guarded `rt_store64_idx` header-fixup with
  `NY_MAGIC1`.
- Hardened TLS 1.3 secret zeroization (`_t_wipe`), X.509 `serverAuth` EKU /
  `digitalSignature` KeyUsage checks, HTTP/2 header/authority/path
  validation, and HTTP/3/QUIC/URI strictness.

### Fixed

- Vectorizer: after a vectorized loop with a scalar tail, the induction variable kept the vector loop's final value (`i < 1023` left `i == 1020`), on both the NYR and LLVM routes.
- Vectorizer: unrolling a vector body copied only the instructions before the induction update, so a store placed after it ran once per unrolled step (a copy loop wrote one element in four; LLVM route).
- Vectorizer: a loop with a second induction and a scalar tail read the same element in every tail iteration (wrong sum on the LLVM route). Such loops now stay scalar.

- Test runner: crash dumps are off unless `NYTRIX_TEST_CORE_DUMPS=1`, so the AArch64 bare fixture no longer leaves `qemu_*.core` files in the working directory.
- Loop dependence test (opt-in `NYTRIX_DEPTEST`): overlapping accesses whose addresses are never equal were reported independent, `(trip-1)*stride` could overflow, and the vectorizer passed a whole-loop span as the access width and compared offsets across unequal strides.

- NYR x86-64: float comparisons with a NaN operand no longer come out true. `v == v`, `<` and `<=` now answer false as the LLVM route does (`!(v < 5.0)` is true). `NYTRIX_NO_NAN_SAFE_FCMP=1` restores the old encoding.

- Pruned and relocated `g_weak_table` entries during minor and major GC
  cycles to eliminate dangling weak-reference reads; invalidated negative
  cache on bump allocation; wired `nyGcAllocFallback` into `nyGcAllocFast`.
- Initialized omitted operand slots (`a..f = -1`) in `strength_reduce.c` and
  `opt.h` (`nyr_opt_phi`) so `nyr_compact` succeeds after loop elimination.
- Normalized `NY_IMM_TRUE` / `NY_IMM_FALSE` to `1` / `0` in
  `rt_store8_idx` / `rt_store16_idx` / `rt_store32_idx`.
- Fixed comptime template-param assignment, return-assignment tails,
  shadowed/imported module globals, narrow extern integer sign/zero
  extension, `V256_I64` arithmetic shifts above 32, spilled-add `RAX` clobber
  handling in x64 codegen, audio mixer playback noise / IMA4 channel lists,
  CET landing-pad emulation in `core.os.dis`, and ASan fatal signal handler
  preservation.

- Calls placed before a same-file declaration that shadows an import now
  use the import consistently: function collection builds the import's body
  (no undefined `ny_fn_core.compiler.ast.code_expr` / `ny_fn_core.unwrap` at
  link), inference types the call from the import, and builtin calls such as
  `unwrap` keep their builtin lowering.
- An imported module's `#main` self-test, whose guard is false in the
  importing program, is no longer type-checked there; a program's own
  `fn sha256(ptr, ...)` broke `hkdf`/`pss` self-tests (`bench/pbkdf2`).
- `load32_f32`/`store32_f32` through a typed `ptr` lower to inline 4-byte
  accesses, and the LLVM emitter now emits f32-class loads and stores as
  4 bytes (an f32 store overwrote the next field); the per-frame
  `set_model_matrix_f32` no longer clears a pending model update.
- `list.append` on a typed global declared in another module file no longer
  drops its receiver (`undefined symbol 'list.append'`).
- x86-64: no stale home reads for resident operands, resident ALU sources,
  the GNU-stack note is emitted, and name fallbacks and two diagnostics are
  quieter; register allocation guards empty functions and recomputes nested
  loop depth; native parity restored with tighter compiler regressions.
- Lowering and runtime: six bugs found during the net overhaul; list slicing
  keeps element values; dynamic string metadata refreshes on reassignment;
  type checking preserves a dynamic index representation; `list<str>` is
  matched exactly when classifying indexed C strings; worker frames are read
  without unaligned loads; reflection validates frozen semantic envelopes.
- `ny-fmt`: overload-aware duplicate-function analysis, exact matching of
  unsafe C helper calls, corrected scan offsets, and released converter
  buffers.
- Studio docked cameras are centered and compact controls adapt; CI
  cross-platform failures resolved; the glTF catalog probe tolerates extra
  models.

### Removed

- Removed `etc/assets/models/test/README.md` (the model list now lives in the
  UI guide) and the duplicate Avocado camera model; `SheenChair.glb` is now
  `Chair.glb`.
- Dropped unused platform MIDI backends (`core/os/sound/midi/coremidi.ny`,
  `core/os/sound/midi/winmm.ny`), legacy `src/cmd/ny/repl/` dead helpers,
  and redundant backend cache env-key / static helpers.

</details>

## [0.10.0] - 2026-12-06

- Development period: 2026-09-09–2026-12-06.

- **Compiler latency:** eligible native runs reuse a cached executable image
  before parsing. Parser invariant checks are deferred until needed, and
  induction-variable rewrites reuse use-def information across changes.
  Compiler arenas clear used memory when reset, and NYIR passes reuse exact
  runtime call effect lookups within each compiler thread. Small optimizer
  jobs skip CPU topology discovery when their work cannot use two workers.
- **Native code generation:** x86-64 lowering keeps more AVX2 values in
  registers, removes repeated loads and broadcasts, and vectorizes eligible
  integer-to-double reductions while preserving addition order.
- **Compiler throughput:** carry-aware vector register assignment, bounded
  loop tiling, and improved narrowing extend the optimizer to more control-flow
  shapes. C finite-domain analysis now proves more eligible loop bounds. The
  launcher avoids a shell for compiler identity probes, and standard-library
  source metadata is reused instead of restatting the tree. See the latest
  [runtime measurements](spec/stats.md#native-and-c-runtime-comparison) for
  confirmed wins and the remaining NYC sorting gap.
- **Runtime and C interop:** improve allocation tracking for fallback heap
  buffers and native dictionaries. Fix sanitizer-reported leaks in compiler
  profiling and make GNU inline-assembly template scanning safe for empty
  inputs.
- **Solver and decompiler:** import native SAT and SMT through
  `core.math.smt`. Unsupported expressions cannot silently disappear from
  solver assertions. The native decompiler and emulator have expanded
  coverage with regression tests for instruction, memory, and API behavior.
  See [Status and execution routes](learn/status.md#native-analysis-tools).
- **Networking:** add protocol clients and parsing support, including native
  TLS 1.3 and HTTP/2, plus local QUIC and QPACK coverage. Correct multiline
  DICT replies, minimal tagged IMAP replies, TFTP transfer-port handling,
  and connection state updates in FTP, SSH, and SFTP. See [Networking](learn/networking.md).
- **Verification:** the serial 110-fixture benchmark matched every checksum
  and passed all performance budgets. Isolated repeats resolved two noisy
  results. The [recorded measurements](spec/stats.md#native-and-c-runtime-comparison)
  give the compiler comparisons and remaining gaps.

- **Native backend**: improved x86-64 code generation, register allocation,
  ABI handling, and runtime lowering across compiled programs and benchmarks.
- **Language and compiler**: expanded semantic checks, diagnostics, effects,
  templates, reflection, and compile-time capabilities with targeted correctness
  fixes.
- **Runtime and standard library**: reliability fixes across strings, lists,
  buffers, I/O, crypto, networking, audio, terminal UI, and platform bridges.
- **Cross-target support**: continued work on LLVM, NYR, NYC, and
  architecture-specific backends, with fail-closed behavior where a target does
  not support an operation.
- **Tooling and docs**: benchmark/reporting improvements, clearer contributor
  guides, and consolidated documentation.
- **UI and input**: `ytool` now provides an XDND source (`ytool x11 drop FILE
  WINDOW`) and replaces the Python Wayland seat driver;
  `x11-file-drop.nshape` verifies a real file drop into an X11 window.
- **UI rendering**: rounded-rect SDF outlines now have a shader stroke branch and
  a mock/OpenGL fallback; `rounded-sdf-outline.nshape` verifies the outline
  leaves its interior clear. SDF clipping now carries a per-instance clip rect
  through the vertex shader and discards outside pixels in the fragment shader,
  avoiding a scissor flush per clipped draw.
- **UI themes**: added 23 ported Glemax palettes under `etc/assets/themes`,
  including Nord, Modus, Kaolin, Molokai, and Monokai Ristretto variants. All
  theme files load through the versioned `gui.load_theme_file` schema.
- **Editor LSP**: code lenses are requested, rendered inline as clickable pills,
  and executed through `workspace/executeCommand`; process, debug, and message
  actions are handled. The live inlay probe now also verifies lens placement in
  a rendered frame.
- **Editor folding**: server folding ranges are requested and rendered as gutter
  markers. Folds collapse and reopen from the gutter, `C-SPC v t`/`c`/`o`, and
  the command palette, with cursor, find, diagnostics, code lenses, and the
  minimap mapped through the folded view.
- **Editor git annotations**: `C-SPC v b` toggles inline porcelain blame for the
  current line and added/modified/deleted hunk bars in the gutter. A headless
  probe verifies the annotation and the hunk bars against this repository's own
  history in a rendered frame.
- **Native debug info**: x86-64 ELF objects built with `-g` now emit DWARF
  subprogram DIEs with relocated code ranges, so debuggers name frames and
  resolve function source lines. `--debug-locals` adds base types, decl lines,
  frame-relative parameter/local DIEs (`DW_OP_fbreg`), and nested
  `DW_TAG_lexical_block` scopes whose pc ranges come from the line table.
  Frame-resident locals are described by `.debug_loc` location lists with pc
  ranges, and `any` locals get a 16-byte structure DIE (the same path handles
  other aggregate type names once the frontend records them).
  `debug-info.nshape` checks the tree with `readelf`, links the object against
  the runtime, and has gdb break on a source line and read parameters through
  their location lists; when `cc` or `gdb` is unavailable that half is skipped.
  Locals the optimizer folds away remain undescribed.

<details>
<summary>Details</summary>

### NYC C compiler

- Size builds apply a tighter inlining limit to helpers whose exported
  definitions must still be emitted.
- The i386 setup emitter uses a shorter encoding for signed-byte constants
  loaded into registers and for accumulator copies with dead sources.
- The i386 setup emitter folds constant offsets into symbol-relative memory
  operands for moves and comparisons while preserving 32-bit relocations.
  It also folds address arithmetic into relocations when the arithmetic
  flags are overwritten before use.
- The i386 setup emitter tests memory operands directly when the loaded
  register is dead.
- Volatile file-scope integer arrays retain observable element reads and
  writes through optimization.
- Real-mode setup size builds promote locals that need no PHI edge copies.
- SysV x86-64 PIC uses PC-relative addresses for declarations under
  GCC hidden visibility pragmas.
- Ordered comparisons of opaque C object pointers use unsigned address order.
- Comparisons of zero-extended unsigned 32-bit operands avoid widening
  the comparison with a sign-bit bias.
- Real-mode setup can store a pushed immediate directly into a frame
  home when the temporary register dies at the store.
- i386 size selection accounts for finalized frames and accumulator
  encodings. Real-mode size inlining keeps helpers that mix inline
  assembly and ordinary calls out of the optional inlining pass.
- x86-64 IRQ stack switches preserve the IRQ entry and exit calls
  surrounding the handler.
- Automatic scalar `_Bool` initialization and assignment canonicalize
  nonzero values to 1.
- Cross-target C tests require fresh build artifacts and match the expected
  diagnostic for rejected input. `bench-gcc` fails on missing checksums,
  failed runs, and unavailable instruction counts, and keeps fixtures with
  matching basenames isolated.
- NYIR verifier accepts an integer select as another select's condition when
  both arms are boolean; four Linux translation units now compile through the
  verifier and emit native dependency files.
- SysV x86-64 `va_arg` reads supported two-eightbyte and memory-class
  aggregates; an aggregate that does not fit in the remaining registers comes
  entirely from the stack and leaves both register cursors unchanged.
- `_Bool *` arguments, assignments, and returns retain the pointer instead of
  converting to a boolean; scalar returns from `_Bool` functions and explicit
  casts to `_Bool` normalize nonzero values to one instead of truncating to a
  byte.
- Multidimensional array and aggregate pointer indexing uses the pointee
  stride when taking a subobject's address; file-scope integer arrays retain
  dimensions from array typedefs, and subtraction counts complete rows rather
  than bytes.
- Completed file-scope pointer arrays retain their bound and reserve
  zero-initialized storage after an earlier incomplete declaration.
- GNU section and alignment attributes before `__typeof__` and trailing or
  inherited alignment on file-scope records are preserved; automatic record and
  record-array compound literals zero omitted fields and elements on each
  evaluation; block-local aggregates declared with `typeof` receive record
  storage, including inside GNU statement expressions.
- SysV x86-64 returns that mix INTEGER and SSE eightbytes work in both class
  orders; integer-only `-mno-sse` variadic functions preserve the `va_list`
  calling convention without touching SSE registers; scalar inlining and value
  numbering preserve calls that feed aggregate return registers and keep results
  from separate calls distinct.
- x86-64 GNU assembly handles narrow memory accesses, unsigned division and
  shifts, and GOT-relative `-fPIC` data references; fused bit tests keep their
  input live until it is read; ELF relocations use the correct symbol index
  after sorting definitions, including in vDSO objects.
- Peephole range inference at function-entry loops no longer lets backedge
  facts erase the exit guard on the initial iteration.
- Aggregate pointer loads and stores through GNU FS/GS-qualified addresses keep
  the segment override; Linux accesses both the per-CPU IRQ stack pointer and
  saved register pointer in the correct segment.
- Scalar increment and decrement stores and x86-64 single-precision memory
  moves keep FS/GS, with the read and write using the same segment.
- Named FS/GS scalar objects retain their segment on reads, writes, and
  address-of dereferences.
- Named GNU inline-assembly memory outputs keep FS/GS, including bitwise
  updates, decrement-and-test, and compare-exchange.
- Const ELF objects use read-only storage, with relocatable read-only sections
  for pointer-containing data in PIE and shared links.
- `lgdt` and `lidt` accept packed descriptor operands, and explicit
  RIP-relative inline assembly operands are preserved under PIC; inlined x86
  memory-capable asm outputs keep their destination and cannot return a stale C
  value, including when the output overwrites a formal parameter; required
  static-branch inlining runs before optional stackless inlining; scoped
  cleanups run on C and asm-goto exits without running a guard's destructor on
  a jump to a macro-generated label inside that same guard.
- i386 real-mode code size drops with fewer frame loads, stores, and copies,
  including for four-byte stack calls and wide integer arithmetic; low-stack
  real-mode code uses shorter fixed-frame prologues and folds one-use symbol
  addresses into loads and stores with 32-bit relocations, bringing the Linux
  setup replay within its sector limit, while the separate setup memory limit
  still prevents a `bzImage`.

See the [NYC compiler guide](spec/nyc.md#verification-evidence) for the
build and runtime evidence and its limits.

### Compiler and backends

- Compile-time pipeline optimization: demand-driven stdlib HM scheme inference
  (`NYTRIX_HM_EAGER_STD=1` overrides), O(1) hash indexes for module exports,
  active modules, use aliases, attached methods, layouts, and function
  reachability; cached FFI return-line checks; zero-allocation CFG reuse in
  range queries; stack-buffered CFG/RPO builders; fixed parallel fork lowering
  unclaimed-lambda handling and small-inliner change detection. Cold native
  `-O3` compiles drop on `etc/labs/pong.ny` (14.78 s to 8.50–9.20 s) and
  `etc/labs/editor.ny` (33.92 s to 21.00–28.03 s).
- Native NYR/x86-64 codegen and optimization: multi-hop loop-exit-flag
  preservation, `NYIR_SELECT_I64` arm conversion, inverted-AND short-circuit
  flattening, and trailing-branch handling in `if_convert`; pure `AND`/`OR`
  branch-tree evaluation, 1-incoming PHI collapse, and fallthrough edge
  threading in `jump_thread`; `int32_t`-scoped literal decoloring and a
  resident-base SIB addressing fast path in `object64`; improved tail-call,
  loop, vector, and scalar passes (`xz` 4.24 ms to 1.84–1.94 ms, `fhourstones`
  3.61 ms to 2.29–2.38 ms, `nussinov` 4.11 ms to 3.82 ms, `mandel` 335 µs to
  137 µs, `radix-tree` 6.30 ms).
- Safe mode: guard-page user heap + RC/RAII; LLVM ASan/TSan passes: required attrs; sanitizer compile fail-closed on unsupported native encoders/failed instrumentation; user-memory fuzz: deterministic alloc/byte-access mutations under native/LLVM safe heap + emitted ASan; LLVM literal-array symbols: valid ASan COMDAT sigs; numeric native string conversions: managed storage, no leaked uncached formatting buffers.
- Strict ownership: raw alloc identities via copied/interior local aliases + explicit releasing callees; contracts on every annotated parameter; owned factory results keep caller-side provenance; consuming raw owner invalidates copied/interior aliases; uncaught panics run active defers; managed dict alloc checks failure before dereferencing new storage.
- Indexed resource extraction: conservative invalidation of collection owner, incl. resource-bearing layout fields; ownership-rule errors fail shared type validation, no print-and-return-success; layout fields: common generic/alias grammar; nominal dict values keep layout on field read.
- Native dict/set ctors: >134,217,728 capacity rejected pre-alloc; growth: overflow reject + alloc-failure report, no silent insertion loss; stdlib bootstrap dicts skip user alloc-injection budget; tests: scoped-pointer fallthrough/return/loop exits/panic, emitted-code ASan heap/stack/global bounds.
- Safe-heap byte accesses: requested size, not rounded alloc capacity, incl. padding/underflow/interior pointers; top-level lexical defers collect environments before helper emission; resource cleanup + deferred local mutation work outside functions.
- Alias summaries: scalar param values vs address-taken param storage; checked dynamic indices in safe-profile stack byte reads w/o weakening borrow-escape rejection; explicitly bounded FFI + stack byte accesses: boundary/panic-cleanup tests on native/LLVM MCJIT/ORC; byte load/store APIs: explicit dynamic byte extent, stack/FFI bounds before access, defers unwound on failure; omitted extents keep raw compatibility contract.
- Substitution-table growth: moved allocs preserved if later realloc fails, enabling retry + safe destruction; failure injection on each growth alloc + capacity overflow.
- `--sanitize=memory`: emitted code + runtime MSan-instrumented; acceptance tests: initialized/uninitialized byte reads; TSan checks generated parent/worker writes, distinguishes join-ordered read; both lanes link PIE for shadow-memory compatibility.
- `--sanitize=ub`/`undefined`: emitted signed 64-bit arithmetic + null accesses, null checks precede LLVM optimization; saved executable tests: defined ops + eight failure modes at `-O0`/`-O2`; fuzz cmd runs all four emitted sanitizer lanes, valid-op controls + named failure reports.
- Bump allocators: byte offsets w/o tagged-integer corruption; overflowing/exhausted requests rejected w/o cursor change; pointer arithmetic keeps result across dynamic bounds; native precondition/refinement substitutions use builder-owned arena.
- NYC stack canaries: real SysV x86-64 for stack-protector options, option order/predefines/GNU function opt-outs preserved; both output routes detect corrupt cookies via FS/GS TLS, linker-resolved offsets, global guards; no spillable guard pointers.
- Single MOVS: both tied pointer outputs at every scalar width; locked/unlocked CMPXCHG16B: expected-value fields w/ or w/o condition output; values live across fixed-register asm not kept in clobbered caller-saved regs.
- PadLock SHA256 + repeated port-I/O: explicit operand lowering, not speculative passthrough; SHA256 hardware execution unverified; strict kernel SHA256 + iomap objects compile; both native routes run byte/word/dword REP INS/OUTS in ring-zero QEMU guest, checking input data, bounds, pointer/count outputs, zero counts, byte output via debug console.
- NYC: prefix `section` attrs on aggregate/int-array/pointer-array/callback globals; ELF keeps exact section names w/o leading dot, matching GNU asm + linker-generated bounds; C `section` attrs concat adjacent literals, preserving kernel registration sections like `__governor_thermal_table`; function section attrs survive param-type parsing, preserving `__init` on funcs with params.
- NYC emits inline helpers for static callback tables; `-O1` post-inline slot promotion drops disabled short-circuit branches before retaining unavailable linker symbols; section-attributed static helpers eligible for heuristic inlining, out-of-line defs retained; empty feature-disabled helpers no longer keep undefined arg symbols alive, arg side effects preserved; unreferenced `static inline` helpers pruned even when section-attributed, avoiding dead refs to feature-disabled impls.
- GNU `typeof` aggregate aliases keep target, incl. Linux startup PIC aliases; asm + direct ELF bind data aliases to target's original storage/section; GNU aggregate-array aliases keep local binding, incl. static Linux device-table aliases; file-scope asm local labels C-addressable w/o `.globl`, trampoline data + local binding preserved.
- Dominating equality/inequality branches drop contradictory tests w/o facts through joins or changed memory; private integer stack fields keep values across unrelated calls, incl. byte/word/signed-dword loads; NYIR const folding carries facts across unconditional branch only to immediately following label w/ unique predecessor, unknown at joins; NYIR jump threading leaves branch-only blocks intact when PHI results escape, preserving SSA dominance; memory SSA: real join PHI for differing constants, not one predecessor's non-dominating def.
- Nonvolatile C lvalue cast to `void`: read dropped, address-expression side effects kept; volatile reads observable; discarded void exprs valid comma operands, incl. DRM connector macros; `noreturn` calls terminate lowering w/o synthetic continuation code; Linux-compatible conditionals with void false arm keep both arms' side effects, no value store for void arm.
- Late inline cleanup refreshes instruction effects before verification; GNU C label-address funcs not inlined across function-local label symbols; DCE roots those symbols for target blocks; unreachable C code resumes at enclosing control-flow stmts when labels nested in loops/switches, `break`/`continue` targets preserved, externally reachable labels still compiled.
- Direct ELF: byte/word/dword/qword memory exchanges, incl. function-pointer operands + signed narrow return values; unsupported asm no longer substitutes GS offset zero or exchanges with uninitialized operands; both output routes reject those templates; NYC preserves signed 32-bit absolute relocations in C asm + ELF, fixing x86-64 kernel trampoline relocations.
- C const objects: read-only section flags; `.note.*`: ELF note type in both output routes; Linux build notes no longer trigger conflicting section-type/attribute assembler warnings; file-scope char arrays keep ELF section/alias attrs, incl. Linux exported-table aliases, no stale section attr from preceding static addressable anchor, ELF section test covers symbol placement; file-scope aggregates keep declarator + type `section` attrs for kernel init/setup tables; zero-bound aggregates stay complete zero-size objects after incomplete `extern` array.
- File-scope static/weak bindings: one name index, not whole-TU rescans per exported object; repeated ordinary + typedef callback declarations denote one object; weak ELF data + defining-unit reads/writes honor strong interposition in both native routes, fixing duplicate kernel reboot callbacks; C weak attrs survive repeated declarations/definitions, incl. suffix-form `__weak` in kernel version object; NYC keeps local static pointer tables referenced by data relocations; vector PHI classifier traverses shared copy chains iteratively.
- C storage bindings follow declarators, not refs in weak funcs/prototype params/typedef spellings/initializers; pointer + suffix attrs don't leak; mixed scalar/pointer initializer lists keep each declarator's type, relocations, initialized storage; function-pointer objects via function-type typedefs keep tentative defs + callback signatures, incl. prior `extern`; declaration-binding lookahead resets alias state between declarators, preserving distinct GNU weak aliases in VDSO clock objects; 32/64-bit strict VDSO compile + alias runtime tests pass.
- Opaque UD2 asm no longer implies C `noreturn` (signal/kernel handlers may resume); tests resume plain traps in both output routes + labelled, section-annotated traps in asm output; direct encoder still rejects annotated form; native x86-64 text emission omits next-label branches, removing dead zero-offset jump after Linux fatal BUG trap w/o guessing trap semantics or suppressing `objtool`; file-scope asm function symbols stay functions in C exprs, incl. address-taking + function-pointer init.
- NYC frame-pointer options obey command-line order: final `-fno-omit-frame-pointer` cancels earlier omission, restores single-function route; test runs eight-argument calls w/ ± values; called static-inline jump-label helpers kept when out-of-line emission needed; whole-unit asm honors `-fcf-protection=branch` with ENDBR; unsupported control-flow modes + direct-object branch protection fail explicitly.
- Private nonescaping C funcs propagate scalar param constants only when all direct calls agree, w/o signature changes, call removal, noinline bypass, or address-taken formals assumed unchanged; strict kernel `swap_state.o` no longer retains disabled THP helper; constant helper results propagate even when call must remain for effects/possible nontermination; late cleanup needs no lower call count; truncate/device-mapper objects no longer ref disabled DAX mapping helpers or `dm_zone_endio`; callback-table reachability + THP specialization remain open link blockers.
- Unreferenced private file-scope data no longer roots dead callback defs; explicit used defs, named sections, public objects, aliases, asm refs, function-owned statics keep lifetimes; both output routes pass callback retention/runtime tests; strict device-mapper object no longer refs `dax_get_private`.
- Physical x86-64 asm + object prologues materialize SysV aggregate params as addresses of actual by-value storage, incl. mixed integer/SSE classes, register-bank rollback, stack args; host-compiler interop tests run calls through both output routes; C frontend suite passes.
- Branch-protected C asm: ENDBR at address-taken labels + function entries; forward/backward label addresses: runtime landing-byte checks at O2/O3; all 256 BPF interpreter data-relocation targets pass strict-object byte check; branch compare fusion honors adjacency proof, not operands reloaded from reused stack homes.
- CPUID asm: omitted input/clobber sections, read-write reg operands, reordered numeric ties; x86-64 asm/direct-object + freestanding i386 tests compare real results w/ host compiler; encoders preserve EBX/RBX; preservation checks keep real RBX live across calls + live compiler values across instruction; asm restores RBX before loading output addresses; direct encoder avoids stack-home reads while temporary pushes change RSP.
- Raw RDMSR/WRMSR asm: explicit low/high-word lowering for 32-bit integer outputs, incl. struct members + reordered inputs; ring-zero QEMU verifies read/write/readback via x86-64 asm, direct objects, i386 asm; i386 probe reads/restores/rereads CR0; control-register writes accept omitted trailing asm sections; physical hardware execution unverified.
- Bit-string set/reset/complement: locked/unlocked semantics + signed indexing across memory words; carry-output bit tests accept omitted clobber sections w/o extra C memory read; both native routes + i386 run boundary tests; direct-object disassembly distinguishes actual LOCK prefix; x87 init/status asm marks output locals address-taken, not reused constants; i386 + direct-object emitters do real 16-bit status/control writes, neighboring high bytes preserved; fresh strict real-mode/compressed CPU probes + boot printf compile.
- Repeated byte comparisons: tied source/destination cursors, remaining native-width counts, final flag, incl. null zero-count inputs + backwards traversal; asm/direct-object + i386 runtime tests cover these; i386 local loads no longer write high word into four-byte home, corrupting live neighbor; unsigned 64-by-32 division: tied accumulator inputs, member/indirect quotient/remainder outputs, no extra output reads; two-stage REP word/byte copies keep cursors, consume actual tail count, incl. backwards traversal; native asm/direct-object + all i386 regparm tests pass w/ frozen compiler; boot string + compressed string Kbuild commands compile.
- Fixed R9 asm inputs evaluate real C operand + write actual register; both native routes pass protected-page fault/resume probe, return loaded 64-bit value via R9, observe later memory changes; strict decompressor identity-map object compiles; explicit FS/GS asm: real byte/word/dword accesses w/o ordinary C read at unsegmented address; probes use distinct real segment bases via both x86-64 routes + all i386 regparm settings; plain selector writes no longer get invented exception fixups; i386 selector/memory reads respect narrow value-home allocation; A20 boot object compiles; general C address-space qualifiers remain a separate incomplete requirement.
- i386 variadic defs: pointer-shaped lists, copies, mixed-width extraction, aggregate args, hidden-result returns; GCC interop at all four regparm settings, nonzero-regparm result-pointer popping differs from Clang default; x87 conversion keeps full-width integers, restores rounding control word after truncation toward zero; C frontend suite + IR effects roundtrip pass.
- NYIR use-def/value replacement keep asm-goto targets in label namespace, incl. labels overlapping SSA value IDs or exceeding value count; static-feature cleanup no longer fails on those valid inline-asm branches; descriptor-table `sldt %0` keeps no-result contract; focused test guards against spurious NYIR destination.
- x86-64 C asm lowers CRC32B/W/L/Q w/ 32-bit accumulators + 8/16/32/64-bit inputs; logical exprs skip dead right operands when constant left short-circuits, keeping Linux `__builtin_constant_p` guards around jump-label asm; `__builtin_strcmp` folds adjacent literals; constant-`if` straight-line arms checked in scratch IR before omitting unselected arm, supporting Linux scheduler guards at `-O0`; O0 safe const folding + const-branch cleanup let always-inline bitfield helpers drop compile-time error calls; constant-if pruning keeps `used` static locals from dead arms, incl. static-call anchors in `.discard.addressable`.
- NYC `-O0`: SSA promotion + unsigned right-shift folding eliminate Linux `GENMASK` `__bad_mask` checks even across joins; late CFG simplification skipped at `-O0` post-SSA because it produced verifier-invalid copies on kernel control flow; focused kernel rebuilds validate; x86-64 NYIR encoder accepts up to 65,536 value slots, covering 46,507-value Intel VDSC function; O1 whole-unit compile considers discardable static helpers ≤8 NYIR instructions for small inliner, letting tiny `static inline` predicates fold disabled kernel paths w/o general O2 inliner; O1 inliner resolves C-frontend `extern`-flagged calls against same-TU defs, foreign calls stay out of line.
- C `always_inline` helpers cloned at every optimization level before codegen, preserving constant specialization + eliminating out-of-line calls required to disappear; NYC keeps `.discard.addressable` relocations owned by live functions after optimization/inlining, frontend pruning removes anchors from unreachable statics, static-local addresses emitted on use, no runtime refs into linker-discarded sections.
- NYR jump threading accepts zero-value CFGs w/o incorrectly failing const collection; NYIR typed-value maps allocate only observed classes, one zeroed region for absent classes instead of 14 full-size arrays; native reachability trusts frontend builtin-operator facts, avoiding module/impl scans for ordinary arithmetic; selected overloads + unresolved expressions keep target discovery; operator tests include overloaded call-result operands.
- Incremental dependency inventories: cold/forced builds schedule inputs, removed providers invalidate surviving consumers, bare module names match `.ny`, ambiguous basenames keep all candidate deps; graph reload no longer reads freed pathname; cache roots follow config; alloc/publication failures reported; HM unification snapshots type-detail/deep tracing once per pass, no per-constraint debug-policy calls, verbose constraint/substitution output preserved.
- Native compile-time cleanup: verifier defs indexed once per verification, PHI/select/local-store analyses skipped when absent, immediate module imports indexed w/o re-export precedence change; isolated three-pair Pong object-compile comparison: median 40.840 s → 39.788 s (2.6%), byte-identical objects; x86-64 lowering improved reg allocation, call boundaries, signed arithmetic, address/base forwarding, immediate multiply encoding, several miscompile/crash cases from focused tests.
- Refinement lookup indexes main + generated trees, traversal precedence preserved, no repeated full-AST scans for distinct names; exported-member checks scan declarations directly, no temporary dedup export-name lists; module alias resolution writes bounded path copies + joins, no formatted I/O in recursive lookup; module-member caches compare stored key hash before member strings, no collision string scans, exact module/member verification kept; four-way cache 16,384 → 65,536 entries after cold Pong profiling found repeated imported-member scans; cache-disabled trace: 7.4% fewer scans, no total compile-time speedup established.
- x86-64 home DSE skips reference-buffer alloc + byte scanning when no scalar homes or no home stores from probe; probe encoder reused, emitted bytes unchanged; native list append gives f32/f64 precedence over stale raw-integer ABI facts, blocking float values at raw-i64 append entry; terminal/editor native fixtures + integer-append tests pass.
- HM env lookup caches +/− results, checks appended bindings before reuse to preserve shadowing + syntax-context behavior across cloned envs; HM unification skips constraint string formatting/allocation when type-detail tracing off, but `-vvvv --stop-after=hm` still emits constraint/substitution details; HM scheme inference reuses temp env buffer across sequential schemes; env clones reserve final capacity once + bulk-copy entries.
- Loop-phi reg coalescing recolors preheader source only when it dies at copy + candidate-color constraints pass; call-crossing/non-dying values keep reg/home behavior; NYR/LLVM paths got focused correctness/perf work on typed-buffer/store behavior, inlining/splice budgets, block layout guards, range/memory facts, runtime fast paths where safe; NYC/C frontend expanded accepted C constructs, fixed parser/preprocessor/declarator/initializer/typeof/array/asm cases, target-dependent optimization + instruction selection still limited; cross-target backends (AVR, ARM/AArch64, i386, RISC-V64, MIPS64, PowerPC64, Wasm/BPF-related paths, object/ABI handling) got focused ABI/lowering/fail-closed fixes with targeted tests.

### Language, diagnostics, and analysis

- Added and refined compile-time checks, effect handling, proof/refinement
  behavior, template/macro diagnostics, and type/ownership-related validation.
- Diagnostics for unsupported operations, invalid compile-time claims, and
  backend/target limits now fail explicitly rather than silently miscompiling.
- Fixed semantic/lowering issues in partial application and currying paths,
  callback/effect inference, dynamic indexing, and ABI-sensitive call lowering.
- Fixed NYR lowering for integer conversion of dynamic-list elements, tagged
  floating-point builtin returns, raw-integer `append` results, and list
  copy-on-write aliases mutated in loops; affected regression fixtures pass
  their configured execution variants.
- DCE unreachable-instruction removal now erases in reverse index order,
  preserving original CFG-to-instruction mappings while compacting SSA.
- Vectorized loop reductions initialize unused NYIR operands to the sentinel
  value so SSA compaction does not treat zero as live.

### Runtime and standard library

- Flex grids share track sizes across rows and support row spans, explicit
  overlaps, intrinsic track sizing, capped fractional tracks, and separate
  alignment for tracks and items. Tracks accept named and negative lines,
  automatic flow can run column-major or dense, items align on a shared text
  baseline, and `min-content` tracks size to the widest unbreakable content.
- Declarative XML layouts support dropdown `<menu>` widgets with `<item>`
  actions and shortcuts, plus reusable `<component>`/`<use>` markup with
  `<slot>` children and attribute overrides.
- Canvas fills and strokes can be captured into retained blocks with
  `vg.cache_begin`/`vg.cache_end`. Later frames replay the stored vertex
  streams, scissor and blend state until the caller's revision changes.
- Added a raw int64 arena fast path for simple flex layouts (`flex.fast_node`,
  `flex.fast_solve`, `flex.fast_solve_into`, `flex.fast_boxes`); it produces the
  same boxes as `solve`, allocates nothing while solving into a caller-owned
  arena, and lays out 111 nodes in about 0.2 ms.

- `elm.publish_window_event` now routes `EVENT_DATA_DROP` and `EVENT_DATA_DRAG`
  with their source window ID; verified by `elm-drop-routing.nshape`.
- Added `draw_rect_rounded_sdf_clipped`, which intersects a clip rectangle,
  scopes the scissor to one rounded-SDF draw and restores the previous state;
  verified by `rounded-sdf-clip.nshape`.
- `gui.overlay_offset` eases popovers from a pixel offset to their resting
  place; the editor palette, find bar, context menu and which-key panel use it
  so they slide in instead of popping.
- Added a standalone scrollable `gui.list_view` with click and Up/Down
  selection, stock `gui.message_dialog`/`gui.text_input_dialog` dialogs, a
  filesystem-backed open dialog (`gui.file_dialog`), and icon packs that load
  and save C-style `#define` or `NAME value` files.
- Declarative flex text honors `letter_spacing` in pixels. Pass
  `{"styled": gui.measure_flex_text}` to `flex.solve` to use the same spacing
  and font metrics for intrinsic widths and wrapping as the GUI uses to draw.
- XML flex layouts support sliders, editable text fields, numeric spin boxes,
  and combo boxes with ordered `<option>` children. Changes report a named
  action and a typed value; the application owns state keyed by widget ID.
- Rounded drop shadows use Vulkan SDF coverage or an interpolated feather
  mesh on OpenGL and the software renderer.
- Editor bindings in `NY_EDITOR_KEYS` can use
  `chord when selection && writable = command-id`. Flags include `editor`,
  `selection`, `writable`, `readonly`, `file`, and `scratch`; `!`, `&&`, and
  `||` combine flags. Dispatch and key help use the current buffer context.
- `Ctrl+Shift+F` searches all open editor buffers, including unsaved text.
  Results show the buffer and position; Enter jumps to and selects the match.
- GUI accessibility nodes defer dictionary construction until queried. The
  editor's docked layout now finishes warming up so idle frame reuse can resume.
- Large runtime allocations (`>= 2 MiB`) request `MADV_HUGEPAGE` on Linux and
  `rt_str_repeat_copy` uses a 32 KiB pattern buffer (`repeat` drops to 0.23–0.37×
  vs C, 0.95× vs LLVM); BigInt/BigFloat arithmetic and `core/math/big.ny`
  tightened (`bigint-oracle` 32.2 ms to 11.0–17.2 ms).
- Parallelized `./make bench` and `./make test` defaults for multi-core hosts,
  stabilized UI probe and AVR QEMU runtime timeouts, and refreshed the
  benchmark dashboard in `etc/docs/spec/stats.md` (110/110 fixtures OK, all
  per-class gates pass).
- Fixed correctness issues in string/list/buffer operations, hashing/crypto
  helpers, subprocess/process handling, terminal and UI behavior, audio
  resource loading, HTTP handling, and platform-specific bridges.
- Legacy crypt hash scratch-buffer size arithmetic and allocation are checked;
  streamed dictionary scans close their opened file before reporting
  scratch-buffer allocation failure.
- BMP decoding checks pixel-buffer size arithmetic and allocation before
  initializing output.
- GIF decode and encode paths check temporary pixel, frame, and image buffers
  before writing through them.
- Linux filesystem watcher polling fails clearly if its event buffer cannot be
  allocated.
- Sound-file decoding checks metadata/sample allocation sizes and closes native
  handles on failure; mixer buffers preserve prior allocation when `realloc`
  fails.
- Loader vectors, zlib output growth, and LZ4 frame sizing check arithmetic
  before allocation; UI glyph-page allocation stops before writing through null.
- PNG decode scratch allocations, JPEG result buffers, and TGA encode buffers
  fail closed on allocation errors instead of writing through null storage.
- Wayland window and optional protocol listeners stop before dereferencing
  failed allocations, destroying the corresponding proxies on failure.
- DirectInput GUID and data-format setup retry only missing allocations after
  partial OOM instead of treating partial state as initialized.
- EGL display/config/context setup checks every scratch allocation before
  passing or writing through its storage.
- Mock-renderer CPU surfaces are freed when switching to a hardware renderer,
  on failed hardware initialization, and on close/reinitialization.
- Mock fast-fill skips are disabled during auto-dump, frame-hash, and UI replay
  capture so captures retain the clear color and rendered pixels.
- Terminal renderer readback buffers are released through a deferred,
  type-checked cleanup helper, including when ANSI conversion exits early.
- Editor headless mock exit uses the render facade's exported `close_window`
  API.
- Editor line limits derive from the current measured body-font advance instead
  of a fixed 7.5-pixel cell width.
- Fixed AOT UI font registration by explicitly typing the module-level font
  counter, with O2 coverage and Pong font load verified on the native Vulkan
  path; cached exact-pointer SSO readability probes with lifecycle
  invalidation, reducing repeated runtime address checks.
- Added pure-Ny AU ADPCM (G.721/G.722/G.723), native FLAC/Ogg FLAC, and MPEG
  Layers I–III decoding; compressed streams support frame-range reads and
  seeking without libsndfile for those formats.
- Preserved runtime contracts for typed-buffer store return values and native
  lowering behavior on affected paths.
- Reduced avoidable overhead in hot paths (hashing/hex formatting, string
  building, targeted runtime lookups/caches) while keeping behavior and
  checksums stable.

### Projects, benchmarks, and tooling

- Decompiler defaults to Ny-style lifted statements without disassembly
  comments or raw-instruction fallbacks; it handles sectionless bare ELF
  executable segments, common x86 `INC`/`DEC` and `REP MOVSB` forms, and
  trailing return padding, and fails explicitly on unknown semantic lifts.
- Added an original Breakout game with capped consecutive-clear scoring,
  animated wall and serve entrances, ball trails, floating score popups, impact
  sparks, fading win/loss states, and pause/restart; a keyboard playthrough
  runs through a headless Vulkan compositor.
- Improved example projects and interactive demos (terminal graphics, audio,
  HTTP, small games/utilities) with focused correctness and rendering fixes.
- Benchmark harness output and reporting now give clearer per-fixture results,
  comparable ratios, and optional metric collection; benchmark gates and fixture
  checksums remain the source of truth for comparisons.
- Fixed Test/CI and build tooling reliability for worker isolation, cache reuse,
  platform differences, and focused regression coverage.

### Documentation

- Consolidated contributor guides, measurements, and implementation notes;
  removed obsolete scratch/TODO material from active docs.
- Editor compile-time investigation is closed; the validated 2026-10-22 editor
  compile comparison remains in `etc/docs/spec/stats.md`. Future editor
  compile-time regressions require a fresh reduced reproducer and validated
  baseline/candidate evidence (same source graph, build, target, flags, cache
  state, hashes/BuildID, inline-decision evidence, and validated CPU samples).
</details>

## [0.9] - 2026-08-21

- C header imports, subsystem reorganization, and native/runtime reliability.

<details>
<summary>Details</summary>

- Development period: 2026-07-21–2026-08-21.

### Added

- In-tree C header frontend replaces libclang for supported arrays, unions,
  packed structs, bitfields, extended numbers, function pointers, typedefs,
  macros, and variadics. Untrusted headers have parse deadlines, recursion
  limits, and bounded tables.
- Optional GMP with native BigInt fallbacks; `-Oz`, compile-time `#assert`,
  formatted `core.report` diagnostics, managed-heap `--zero-init`, and
  `core.os.rev` decompilation/symbolic-execution modules.
- Linux/x86-64 syscall restrictions on process creation and executable-memory
  remapping through `mprotect`/`clone`/`fork`/`vfork`.

### Changed

- Explicit subsystem boundaries under `src/base`, `src/cmd/ny/repl`, and
  `src/code/*`. Optional LLVM emission/JIT joins the native backend; direct
  AST-to-LLVM remains behind a semantic-parity gate.
- Native/self-build links default to the system linker; fast alternatives
  require explicit selection.
- Expanded diagnostics and measurements: register allocation, allocation
  sampling, native/C and native/LLVM budgets, emitted bytes, peak RSS,
  vectorization profitability, static-island quality, and inlining decisions
  including monomorphization rejection.
- Tagged-int bitwise operations, proven-safe shifts, and ordered comparisons
  use fast paths under `--profile=speed`.

### Fixed

- SSA: mem2reg parameter promotion, escape-SROA slots, and native allocation
  and bounds facts for `f64buf`/`i64buf`.
- Sockets: decode ephemeral ports from sockaddr bytes; return the raw
  descriptor from `socket_accept`.
- Unified loop analysis; repaired vector-tail preheaders, PHIs, and scalar
  induction remapping, syscall/`rdrand` assembly guards, AArch64 conditions,
  and BigInt heap corruption.

</details>

## [0.8] - 2026-07-13

- Proof witnesses, filesystem watching, cache integrity, and platform fixes.

<details>
<summary>Details</summary>

### Added

- Standalone `wasm-emscripten` output with `_ny_top_entry` and explicit
  `env.*` namespacing through aliases; existing declarations retain precedence.
- `prove(condition[, message]) -> proof` witnesses reject false/dynamic
  obligations and ordinary values in proof parameters. `core.math.logic`
  adds evaluation, simplification, certificates, bounded solvers, rewriting,
  and Prolog-style unification/backtracking.
- `core.os.fs.watch_*` and hot reload use inotify, kqueue, or Windows change
  notifications, with an mtime fallback.

### Changed

- NYIR coalesces copy/local chains, allocates scalar registers, selects
  immediates, indexes DCE labels once, and preserves floating types across
  collapsed equivalence classes.
- Precomputed x86-64 call boundaries and immediates reduce the measured call
  body and frame-relative accesses.
- Library sweeps stop after optimized IR rather than materializing MCJIT.
  Cache formats reject mixed library/user entries and sanitizer-tainted objects.
- `ny-fmt --cloc` reports tracked additions/deletions and per-file totals.
- Hot reload blocks on native events rather than busy polling.
- The opt-in JIT shared-object tier checks its bitcode-provenance sidecar;
  stale/interrupted entries return to normal compilation.

### Fixed

- REPL v2 snapshots bind source to a fingerprint and byte length; `:load`
  rejects corrupt payloads before rebuilding state. Older source-only snapshots
  remain accepted.
- One C lexical scanner serves formatter function ranges, rankings, and
  duplicate detection, excluding strings, comments, multiline macros,
  conditions, and call continuations.
- `ny-fmt --bugs` diagnoses discarded value-typed `list.append`/`extend`
  results (`NYAUD1120`) and `set()` on frozen `{}` dictionaries (`NYAUD1119`).
- Internal x86-64 JIT/object bundles support 1,024 relocations, up from 256.
  Live requests support 128 lowered user functions, up from 64, and reject
  larger requests before lowering; portable NYIP retains its separate
  4,096-function VM boundary.
- macOS libc imports materialize named aggregate parameter/return layouts
  without registering anonymous carriers as scalars. System headers recover
  supported declarations; project headers remain strict.
- Apple-arm64 compile-time MCJIT finalizes indirect callees through managed
  invocation. Native-only link discovery matches JIT and deduplicates annotations.
- Preserved x86-64 floating constants and typed f32/f64 locals, removing
  nondeterministic ELF results.
- Hardened sanitizer AOT output, cache isolation, cleanup, and UBSan handling.
- Repaired Windows JIT, target-width libc fixtures, variadic C imports,
  trace/debug progress suppression, ELF32 returns, watcher lifetime, parser
  recovery, and dictionary helper ambiguity.

</details>

## [0.7] - 2026-06-30

- LLVM-free native backends, object emission, and C interoperability.

<details>
<summary>Details</summary>

### Added

- Native emitters for x86-64 (default/primary), i386, ARM, AArch64, and
  RISC-V, with debug-scoped WASM, BPF, PowerPC, MIPS, and AVR support.
- In-process ELF64, ELF32, COFF, and Mach-O object writers with relocations
  and multi-function aggregation.
- Narrow internal ELF executable linker with runtime stubs for
  `malloc`/`free`/`realloc`/`calloc`, `memset`/`memcpy`/`memmove`/
  `memcmp`/`memchr`, and `strlen`/`strcmp`/`strchr`.
- `*p` dereference expressions parse as `NY_E_DEREF`, type-check as the
  pointed-to type, lower to `NYIR_LOAD_I64`, and support `*p += value`.
- `addr_of(local)` lowers to `NYIR_ADDR_LOCAL`, executes in the debug VM, and
  emits frame-relative `lea` on x86-64/i386; address-taken local facts are
  invalidated after raw pointer writes so later reads observe mutations.
- The wasm-emscripten web target emits standalone Wasm with `_ny_top_entry`;
  explicit aliases opt into namespacing while existing Nytrix declarations
  keep precedence.
- C frontend hardening: internal aggregate imports decline unsupported nested
  or by-value layouts without poisoning the fallback; strict no-libclang
  aggregate-return imports are covered through `load_layout`; non-positive
  array extents are rejected; unsupported C declarations produce recoverable
  diagnostics instead of hard aborts.
- Parser diagnostics no longer suggest C-style `for (;;)` and point to Nytrix
  iterator syntax instead.

</details>

## [0.6] - 2026-06-30

- Fuzzing, cryptography/math modules, rendering, and platform tooling.

<details>
<summary>Details</summary>

### Added

- Published fuzzer and tooling for local benchmarking and error-shape
  discovery.
- Radix helpers, stream/block ciphers, public-key helpers, and
  lattice/factorization modules.

### Changed

- SVG/UI rendering: 4x4 supersampling, stroke linecap/linejoin,
  gradient/`<use>` support, and terminal 256-color output.
- `--borrow-check` decoupled from `--ownership-strict`; Z3 enabled by default;
  proven-nonzero `f64` division checks elided.
- glTF hot paths moved from `src/code/lang/runtime/gltf.c` into Ny code.
- CMake dependency probing hardened for LLVM, libclang, Z3, Windows
  UCRT/MSYS2.

### Fixed

- Canvas UTF-8 buffer types, terminal rendering, lowercase type-first local
  bindings, and semicolon-comment diagnostics.
- Windows builds, joystick axes, SDK/toolchain probing, and zlib decompression
  capacity handling.

</details>

## [0.5] - 2026-06-05

- Editor/viewer framework, renderer layers, and initial WebAssembly support.

<details>
<summary>Details</summary>

### Added

- Editor and engine viewer (`core.os.ui.render.viewer`): asset browser,
  hierarchy, inspector, gizmos, transform tools, and runtime bootstrap.
- OpenGL, WebGL, and Vulkan renderer paths for the viewer.
- WebAssembly compiler backend foundation.
- RSS feed, Discord, and Mastodon integration.

### Changed

- Renderer/viewer split into distinct `render` and `viewer` layers.
- Function syntax moved from `fn foo(type: arg): ret` to
  `fn foo(type arg) ret`.
- Module self-checks moved into `#main` blocks.

### Fixed

- Vulkan UI mesh caching and startup text-fitting crashes; animated glTF
  index-buffer retention and texture reuse; GLSL syntax and redraw stability.

</details>

## [0.4] - 2026-05-30

- Ownership checks, typed compilation, and a unified CLI.

<details>
<summary>Details</summary>

### Added

- Cross-platform windowing/input: Win32, Cocoa, X11, Wayland, Vulkan.
- Typed compiler pipeline: Hindley-Milner inference, lambda/nested-collection
  inference, and monomorphic specialization.
- `&expr` shorthand for `borrow(expr)`, ownership contracts, `--safe-mode`.
- `handle`, `fnptr`, `seq` types; layout records/guards with compile-time
  reflection.
- Unified CLI: `ny fmt`, `ny test`, `ny doc`, `ny perf`, `ny make`, `ny pkg`,
  `ny new`.

### Changed

- Compiler/runtime/Vulkan internals standardized on raw integer
  representations.
- `-O2` became the default native optimization level.
- Bootstrap and dependency discovery reworked for cross-platform setup.

### Fixed

- Emit-only hangs in recursive raw-integer fast paths and macOS arm64
  compile-time evaluation of immutable collections.
- FFI header collisions, ownership diagnostics for returned values, and mutable
  closure captures across repeated calls.

</details>

## [0.3] - 2026-04-13

- Graphics, media assets, networking/audio, and platform expansion.

<details>
<summary>Details</summary>

### Added

- glTF loading, Meshopt integration, mesh/glTF parsers, and an image parser
  stack.
- Vulkan rendering, scene graph, sky/SDF shaders, and split Vulkan/GUI
  renderer paths.
- Terminal renderer integrated into `core.os.ui`; Win32 window backend added.
- IO and networking modules; JACK audio backend.
- Public fonts, dictionaries, website assets, and renderer shaders.
- Maintained sample programs, REPL import scenarios, and an updated learning
  guide.

### Changed

- Keep canonical stack homes current for dedicated loop GPRs, including
  non-resident CFG-exit consumers.
- Loop GPR homes are enabled by default; `NYTRIX_DISABLE_LOOP_GPR=1` disables
  them for backend diagnosis. Calls within loops remain conservative.
- Platform APIs moved into `core.os`; window backends moved into
  `core.os.ui.window`.
- Legacy native window backend path removed in favor of the new backend split.
- Cache management, bigint support, and shader generation improved for
  graphics workloads.

### Fixed

- Asset paths and shader generation during scene-coverage expansion; runtime
  fixture mismatches from moving platform code into `core.os`.

</details>

## [0.2] - 2026-03-09

- Compiler/runtime bootstrap, semantic analysis, REPL, library, and manuals.

<details>
<summary>Details</summary>

### Added

- Parser, lowering pipeline, AST node definitions, and visitor/function
  lowering.
- Semantic analysis, diagnostics, and statement/call/FFI lowering.
- JIT lowering state, module/JIT integration, and native value-runtime bridge.
- Interactive reader, REPL completion, and build/web launcher with LSP
  commands.
- Enums, packed layouts, `sizeof`, pointer dereference, `try`, reflection
  operators, effects, and the `#main {... }` entry guard.
- Core text, numeric, and cache modules; core IO and string helpers.
- Early UI facade, Vulkan renderer core, and native window/input backends.
- Network/audio backends; block cipher, factorization, RSA lattice, ECC/DLP,
  hash/PRNG, and public-key crypto helpers.
- Specification manuals, release notes, and initial benchmark/regression
  baselines.

### Changed

- Standard library moved to `lib/`, reducing prelude coupling.
- Parser, Vulkan renderer core, and UI renderer split into focused modules.
- Std module layout reorganized; numeric modules moved into `core.math`.
- Python build/bundle tooling replaced with native tools.

### Fixed

- Standard-library import coupling and module-path drift.
- x86-64 NYIR stack allocation overlapping spill homes when loop-register
  assignment expands the frame.
- Direct `return` expressions that call a `noreturn` function in switch arms.

</details>

## [0.1] - 2025-12-24

- Initial buildable launcher/runtime tree and smoke fixtures.

<details>
<summary>Details</summary>

### Added

- Launcher skeleton, build script, and CMake scaffold (`make`,
  `CMakeLists.txt`, `src/cmd/ny/main.c`).
- Runtime placeholders and smoke fixtures for a first compilable, testable
  tree.

</details>
