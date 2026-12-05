# M7 validation

## Committed snapshot `6e35f739`

- A fresh Release build passed all 157 selected decompiler and ownership fixtures, including both decompiler semantics cases that failed in the shared checkout.
- The live editor LSP fixture initially failed in the separate build directory. With the selected build directory on the test process's `PATH`, it passed alongside eight crypto, socket, and vectorization fixtures in a cold run.
- The formatter found zero files to update. Parse and header checks passed for 626 Ny and 1,294 C/header files. Source analysis reported 2,079 warnings, 6,756 notes, and zero errors.

All 110 fixtures passed the benchmark correctness sweep. For the timing table below, each fixture ran with five measured samples, two warmups, and one worker. All selected checksums agreed.

| Fixture | NYR/LLVM | NYR/GCC | NYR/C | NYC/C |
| --- | ---: | ---: | ---: | ---: |
| `binary` | 1.59× | 1.32× | 1.36× | 2.30× |
| `mandel` | 0.74× | 0.92× | 0.89× | 1.07× |
| `dgemm` | 1.57× | 2.10× | 2.10× | 2.19× |
| `native-oracle` | 1.37× | 2.29× | 2.22× | 0.94× |
| `repeat` | 0.97× | 1.07× | 1.10× | 1.29× |

A separate three-sample run pinned to one CPU reproduced `binary` at 1.59× LLVM and `native-oracle` above 2× GCC (2.52×). `dgemm` was 1.60× GCC in that run, crossing the 2× threshold between measurements.

The emitted `mandel` object still has YMM spill traffic. A warm `dgemm` run spent about 72 ms in parsing despite a native image cache hit, out of about 80 ms total. Full release checks, spill elimination, the remaining runtime outliers, and compile time improvements are open.
