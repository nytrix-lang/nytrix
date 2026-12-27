# WebAssembly Duel Benchmark (Nytrix vs C, freestanding `wasm32-unknown-unknown`)

Six real workloads, one C ABI, both halves compiled to freestanding
`wasm32-unknown-unknown` with **zero host imports**, stripped symbol/name
sections, explicit 1 MiB `--stack-first` stack, bulk memory, and optional
SIMD128.

Methodology, deterministic fixture definitions, FNV-1a 64-bit checksum fold,
and anti-cheat gates are adapted from **Blood** (`anomalyco/blood`, MIT
License). Attribution is preserved for the duel design and fixture
specification; all Nytrix and C implementations here are written for Nytrix.

## Reproduce

```sh
# Via the repository build command (uses BUILD_DIR=build/agent-web or active build dir):
./make bench-wasm

# Or directly with Node.js after building both modules:
node etc/labs/tests/bench/wasm/run.mjs \
  --ny build/agent-web/bench-wasm/ny_o3.wasm \
  --c  build/agent-web/bench-wasm/c_o3.wasm \
  --json build/agent-web/bench-wasm/duel-o3.json
```

Pass `--freeze` when intentionally updating `expected.tsv` after verifying a
new workload parity run.

## ABI (identical on both sides)

```text
export memory
<prefix>_bench_<workload>(ptr: i32, len: i32, seed: i32, iters: i32) -> i64
<prefix>_alloc(len: i32, align: i32) -> i32
<prefix>_free(ptr: i32, len: i32)
```

Every kernel runs `iters` passes over the fixture bytes already loaded in
linear memory and folds each pass's 64-bit payload checksum with `seed` and
the iteration index:

```text
P = 0x100000001b3
outer: h = 0; for i in 0..iters: h = (h * P) ^ (call_checksum ^ seed ^ i)
```

All integer arithmetic in the checksum fold uses wrapping 64-bit semantics.

## Workloads

| # | Workload | Fixture (`etc/assets/dict/corpus/wasm/`) | Bytes | Description |
|---|---|---|---|---|
| 1 | `csv_parse` | `csv_18k.csv` | `881,124` | RFC 4180 span parse (quoted commas, doubled quotes, CRLF) |
| 2 | `csv_count` | `csv_18k.csv` | `881,124` | Single-pass row & field count validation |
| 3 | `regex_multi` | `regex_corpus.txt` | `4,670,098` | 16-literal leftmost-longest non-overlapping search |
| 4 | `json_ndjson` | `ndjson_64k.ndjson` | `6,143,230` | 64,000-record NDJSON field parse |
| 5 | `blake3_4mb` | `rand_4mb.bin` | `4,194,304` | BLAKE3 digest over 4 MiB xorshift64* corpus |
| 6 | `sha256_4mb` | `rand_4mb.bin` | `4,194,304` | SHA-256 digest over 4 MiB xorshift64* corpus |

## Anti-cheat gates (all hard failures — no table is printed on violation)

1. Every fixture matches its pinned SHA-256 and byte length (`etc/assets/dict/corpus/wasm/SHA256SUMS`).
2. `WebAssembly.Module.imports(mod).length === 0` on both modules.
3. `WebAssembly.Module.customSections(mod, "name").length === 0` on both modules.
4. Both modules export `memory`, all six kernels, and `alloc`/`free`.
5. The two binaries are distinct (different SHA-256s).
6. Both modules' payload checksums match each other **and** `expected.tsv`.
7. Every warmup and timed sample matches the fold recomputed from the pinned payload.
8. ABBA interleaving (`ny, c, c, ny`) over 21 samples of >= 25 ms after 5 warmups.
9. Independent liveness check: `T(10 × iters) / T(iters) ∈ [8.5, 11.5]` per module.
10. Sizes are reported for the exact executed bytes (`raw` and `gzip -9 -n`), with optional `wasm-opt` rows labeled separately.

## Compiler & linker flags

- **Nytrix (`ny --wasm --wasm-freestanding`):**
  - Speed (`-O3`): `--opt-level=3 --no-wasm-opt --wasm-stack-size=1048576` (`-O3 -msimd128 -mbulk-memory -mnontrapping-fptoint -msign-ext -mmutable-globals --lto-O3 --gc-sections --merge-data-segments --stack-first -z stack-size=1048576 --strip-all`)
  - Size (`-Oz`): `--opt-level=z --no-wasm-opt --wasm-stack-size=1048576`
  - Scalar (`--no-wasm-simd`): disables `simd128` for direct SIMD-vs-scalar comparison
- **C reference (`clang --target=wasm32-unknown-unknown`):**
  - Speed (`-O3`): `-O3 -flto -msimd128 -mbulk-memory -mnontrapping-fptoint -msign-ext -mmutable-globals -nostdlib -Wl,--no-entry,--gc-sections,--merge-data-segments,--stack-first,-z,stack-size=1048576,--export-memory,--strip-all,--lto-O3`
  - Size (`-Oz`): same with `-Oz` and `--lto-O2`
- **Optional `wasm-opt` rows:** reported separately from the raw duel ledger.
