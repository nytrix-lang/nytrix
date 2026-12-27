<!-- nytrix-doc: {"audience":"user","featured":true,"group":"learn","order":440,"summary":"Build a browser app or Wasm artifact and check its browser host capabilities."} -->
# Browser and WebAssembly

The browser target has its own host API. It does not inherit native filesystem,
process, thread, audio, or Vulkan support merely because similarly named APIs
exist on native targets. Check the capability used by the program on the exact
browser route.

Prerequisites: a compiler checkout with browser tooling and a WebAssembly-capable browser.

## Build and test

```bash
./make web etc/labs/demo/pong.ny --out build/web/pong
./make web-check etc/labs/demo/pong.ny
./make web-test
./make wasm path/to/program.ny --out build/program.wasm
./make bench-wasm
./make web-demos
```

`web` builds a deployable browser app; `wasm` emits a Wasm artifact; `bench-wasm`
builds the freestanding Nytrix and C duel modules under `<build>/bench-wasm/`
and runs all 10 anti-cheat gates against the pinned fixtures in
`etc/assets/dict/corpus/wasm/`. Use the project command's help for options and
prerequisites:

```bash
./make help web
./make help wasm
./make help web-test
```

## Standalone and freestanding Wasm flags

For zero-import freestanding `wasm32-unknown-unknown` modules (no browser host
imports, no `--allow-undefined`, stripped symbol/`name` sections, `--stack-first`
linear memory layout, `--gc-sections`, `--merge-data-segments`, and LTO):

```bash
ny --wasm --wasm-freestanding -no-std \
   --opt-level=z \
   --wasm-stack-size=1048576 \
   --wasm-export=ny_alloc,ny_free,my_kernel \
   --emit-wasm=out.wasm kernel.ny
```

Flags:

- `--wasm-freestanding`: disallow unresolved imports (drops `--allow-undefined`),
  omits implicit `_ny_top_entry`/`main`/`ny_web_*` exports, emits
  `--export-table` only when indirect function values are rewritten, and lowers
  default initial linear memory to `2 MiB` (vs `16 MiB` browser default).
- `--opt-level=z` / `-Oz` (size) vs `-Os` vs `--opt-level=3` (speed): forwarded
  through `clang`, `wasm-ld --lto-O*`, and `wasm-opt`.
- `--no-wasm-opt`: skip the post-link Binaryen `wasm-opt` pass so the exact
  `clang`/`wasm-ld` output is emitted.
- `--wasm-simd` / `--no-wasm-simd`: toggle `simd128` (`-msimd128` /
  `-mno-simd128`, mirrored to `wasm-opt`).
- `--wasm-stack-size=<bytes>`: explicit `--stack-first -z stack-size=<bytes>`
  (default `1048576` = `1 MiB`).
- `--wasm-initial-memory=<bytes>`: override `--initial-memory` (rounded up to
  64 KiB pages, always >= stack + 64 KiB).
- `--wasm-export=<sym1,sym2,...>`: preserve and emit `ExternalLinkage` C-ABI
  wrappers (`u32`/`i32`/`i64`/`u64`/`f32`/`f64`/`void`) for the listed
  functions and pass `--export=<sym>` to `wasm-ld`.

Freestanding `-no-std` modules can declare the built-in compiler prelude
intrinsics `rt_wasm_heap_base() i64`, `rt_wasm_memory_size() i64`,
`rt_wasm_memory_grow(i64) i64`, and `rt_wasm_black_box(i64) i64` with zero
host imports.

## Host boundary

Browser code runs through explicit imports and browser capabilities. APIs that
need a user gesture, permission, secure context, WebSocket server, or live
browser lifecycle can fail or be unavailable even when the program compiles.
Handle those results rather than assuming desktop behavior.

The maintained browser path includes a WebGL2 runner and a minimal Wasm
runtime. The separate Emscripten adapter has its own build and import contract;
use it only when the project requires that toolchain. See [UI](ui.md) for
application code and [Networking](networking.md) for browser networking.

## Diagnose a failure

Record the full command, target, browser, host capability, and first failing
observable result. Separate a compile/link failure from a denied browser API or
and a missing service. See [Execution routes](status.md#execution-routes) for route differences and
[Testing](testing.md) for repository checks.

Next:

- [UI](ui.md) — build an application for the supported browser host.
- [Networking](networking.md) — browser fetch and WebSocket boundaries.
- [Implementation status](status.md) — compare route limits.
