<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":20,"summary":"Choose an execution route and assess Nytrix's current feature and target limits."} -->
# Status and execution routes

Nytrix is a working compiler with native, LLVM, and browser routes; it is still
under active development. Parsing and semantic checks are shared across those
routes, so source generally behaves consistently, while code generation and
host APIs keep route-specific limits. For a project, check the features, ABI
signatures, and host services it needs on the target it will use.

Prerequisites: none; check the compiler revision and target before using this
status information.

## Where Nytrix fits

Small tools, native experiments, and compiler research are good fits today:
C interop, compiler inspection, and executable checks are available. APIs,
package support, and target coverage are still evolving, so pin a commit for
reproducible builds and expect to adapt to compiler changes.

The bounded proof, ownership, and effect analyses are useful local checks, not
general formal verification. A program that runs through LLVM may need a
different source shape or flag set for the owned native backend or a browser.

## Execution routes

| Goal | Command | Boundary |
| --- | --- | --- |
| Run a file during development | `ny file.ny` | Default route; LLVM JIT on supported builds. |
| Build and run an executable | `ny --run=aot file.ny` | AOT compilation followed by execution. |
| Save an executable | `ny --output=app file.ny` | AOT compilation without execution; needs a compatible target to run. |
| Require the owned native path | `ny --native-only file.ny` | NYIR and native JIT; unsupported shapes fail without LLVM fallback. |
| Emit WebAssembly | `ny --native-backend=wasm --emit=wasm=app.wasm file.ny` | Wasm target with explicit imports and its supported runtime surface. |
| Test browser behavior | `./make web-test` | Browser host contract and browser-specific fixtures. |
| Inspect interpreted NYR | `ny --nyr-run file.ny` | Diagnostic VM, not native or LLVM execution. |

`--output` implies compile-only. Combine `--native-only` with `--run=aot` or
`--output` when
checking an AOT artifact rather than native JIT execution. Command defaults
and available backends depend on the build; `ny --help` reports its options.
See [Native](../spec/native.md) for target and ABI rules, [REPL](repl.md) for
interactive execution, and [Browser](rendering.md#browser-and-webassembly) for browser capabilities.

## Feature boundaries

| Area | Current boundary | Reference |
| --- | --- | --- |
| Memory safety checks | `--heap=safe` checks Nytrix-managed raw allocations. LLVM routes also support emitted-code ASan, UBSan, MSan, and TSan lanes. Static ownership checking remains opt-in and covers documented local shapes; these checks do not prove safety of every FFI buffer, alias graph, or control-flow path. | [Safety](debugging.md#safety), [Ownership](debugging.md#ownership) |
| Types, traits, and overloads | Shared semantic checks precede backend selection; lowering still has target- and shape-specific limits. | [Types](../spec/types.md), [Traits](../spec/traits.md) |
| Refinements and proofs | A bounded calculus; false and unknown proof obligations are not evidence. | [Types](../spec/types.md#proof-and-refinement-types), [Proofs](proofs.md) |
| Dependent types and indexed data | Value-indexed `Fin`, dependent parameters and returns with call-site substitution, Sigma pairs, GADT evidence, first-class `Type` values, type-level functions, and runtime-index checks are implemented within the spec's boundaries. | [Dependent types](../spec/dependent.md), [Types](../spec/types.md#proof-and-refinement-types) |
| Preconditions and termination | `requires`, `decreases`, and `@total` have distinct checks; a measure alone is not a termination proof. | [Function contracts](../spec/functions.md#preconditions-and-termination-measures) |
| Trait laws | Checked in shared trait validation with the proof solver and compile-time Boolean evaluation. | [Law blocks](../spec/traits.md#law-blocks) |
| Effects | Declared masks and bounded callback-row propagation; not arbitrary callback provenance or resource authorization. | [Effects](effect.md), [Effect rows](../spec/functions.md#effect-rows) |
| Ownership | Opt-in borrow, move, and allowance checks; aggregate and alias tracking is partial. Cleanup policy is separate. | [Ownership](../spec/ownership.md), [Heap policy](../spec/runtime.md#heap-policy) |
| Compile-time generation | Bounded evaluation and syntax insertion; generated declarations pass through normal checks. | [Comptime](../spec/comptime.md) |
| C interop | Declaration import and aggregate ABI support depend on frontend, target, and signature. | [Native](../spec/native.md) |
| UI, audio, and networking | Host capabilities differ between native and browser routes. | [UI](ui.md), [Networking](networking.md), [Browser](rendering.md#browser-and-webassembly) |
| Audio decoders | Native: WAV, AIFF/AIFC, AU, FLAC/Ogg FLAC, Ogg Vorbis, CELT-only Opus (5-20 ms), MP1/MP2/MP3. SILK and hybrid Opus need optional libsndfile; AAC, WMA, AMR, Speex are unsupported. `NY_SNDFILE_DISABLE=1` forces the native route. | `core/os/sound/res.ny` |

## Native analysis tools

Use `core.math.smt` for native SAT and SMT, including the supported
quantifier-free bit-vector operations. Update imports from
`core.math.sat` and `core.math.smt_native` to `core.math.smt`.
Check solver outcomes before using a model. Unsupported or malformed input
does not establish satisfiability.

`core.os.dis` provides the decompiler and symbolic-analysis facade. The native
emulator implements a tested subset of x86, AArch64, and RV32 instructions and
emulator APIs. See the header of `core.os.dis.symbolic` for instruction and API
coverage. Unsupported instructions return an error. The focused acceptance
build ran without linking Z3, Unicorn, or libcrypto into the compiler tools.

## Evaluate a project

1. List its required targets, ABI signatures, host services, and language features.
2. Read their contracts in the [specification](../spec/index.md), including
   unsupported cases.
3. Compile and run a small representative program through the route you will ship.
4. Keep checks for the boundaries the application relies on, including expected
   failures and cleanup.

[Testing](debugging.md#testing) explains focused fixtures. A fixture covers its declared
inputs and execution routes, not every member of a feature family. Changelog
results are historical evidence, not a test of the current checkout.

## Previously observed smoke findings

A manual smoke on 2026-10-22 (`0.10.0+git.60f30d2f0220`, default route,
library caches disabled) found four source-shape failures. Later fixes cover
the dictionary setter reassignment, top-level `is_nil` folding, atomic
tagged-word updates, and deferred mutation of captured locals. The defer and
loop-capture fixtures now check LIFO mutation, integer and floating-point
slots, panic unwinding, null callbacks, and registration-time snapshots across
native JIT, native-only, LLVM MCJIT/ORC, and the diagnostic VM.

These are historical observations, not current route limitations. See the
[changelog](../CHANGELOG.md#compiler-backends-and-analysis) for the
defer fix and its focused test command.

Next:

- [Testing](debugging.md#testing) — run a target-specific fixture.
- [Troubleshooting](debugging.md#troubleshooting) — investigate an unsupported path.
- [Execution pipeline](../spec/pipeline.md) — identify backend boundaries.
