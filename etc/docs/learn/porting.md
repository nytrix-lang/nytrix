<!-- nytrix-doc: {"audience":"user","featured":false,"group":"learn","order":205,"summary":"Port C and Python references into Nytrix while preserving behavior and license terms."} -->
# Porting reference code

Use the C and Python converters to get a first translation, then treat the
result as source that still needs review. A successful conversion does not
establish that the Nytrix program behaves like its reference.

## Convert a starting point

```bash
./make c2ny input.c -o output.ny
./make py2ny input.py -o output.ny
```

The already-built formatter can run the same conversions with `--c2ny` or
`--py2ny`. If a conversion fails, read the relevant converter in
`src/cmd/tools/fmt/converters/` and reduce the input to the unsupported
construct. A failed conversion can still write an output file containing
`c2ny: unsupported:` or
`py2ny: unsupported:` markers; that file is a diagnostic, not a working port.

For macro-heavy C, select a portable configuration and preprocess only when
necessary. Keep the original source and its license, and put temporary
preprocessed input and generated output outside the repository. Do not replace
required behavior with stubs to make the conversion succeed.

## Preserve behavior

Check the translated program against the reference, including the parts that
are easy to lose in a syntactic conversion:

- integer widths, signedness, overflow, division, remainder, and shifts;
- evaluation order and whether a compound-assignment target is evaluated once;
- inferred dimensions, nested rows, and omitted zero elements in numeric tables;
- pointer and array layout, state changes, and error handling.

For codecs and similar stateful algorithms, compare decoded samples, frame
counts, corruption handling, seeking, and nonzero output ranges. Then run the
relevant Nytrix routes and fixtures. A passing conversion command alone is not
evidence of equivalence.

When real porting work exposes a general converter gap, reduce it to a focused
case, fix the conversion rule in `c2ny.c` or `py2ny.c`, and add a regression.
Avoid repeatedly repairing generated output by hand while leaving the same
converter defect behind.

For a deliverable that must be pure Nytrix, keep its implementation in `.ny`.
A C FFI wrapper, vendored C implementation, or optional system codec does not
meet that constraint. Remove a tracked TODO only after its stated acceptance
checks pass.
