# Independent external file drag regression (Linux)

Run the native Ny harness from the repository root using a built Ny compiler:

```sh
build/release/ny-full --native-only -O0 --no-progress \
  etc/labs/tests/code/probes/ui/external-file-drag.ny -- \
  --backend x11 --mode copy
```

The harness builds the actual public-window source, independent GTK3 receiver,
and optional XRecord tracer as native executables. Wayland also builds the
existing native ytool seat driver. The helpers are built sequentially before
the private display is started. Supply `--ny PATH` to choose another compiler,
`--opt -O2` to build optimized helpers, or `--source-bin PATH` to reuse an
already linked public-window source.

Requirements: Linux, X11/XTest and GTK3 libraries, Xvfb and xwininfo for X11,
Sway and swaymsg for Wayland; the actual Manager variants additionally use
ImageMagick import (X11) or grim (Wayland) for diagnostic screenshots.
Run Sway as an ordinary user. No desktop display or actual user files are used.

## Coverage

Run each backend with `--mode copy`, `--mode metadata`, and
`--mode move-only`. The latter requires rejection without a destructive
drop; the metadata mode requires a selection read before the drop.
Exercise the public source's per-window polling path with
`--app-like-poll`, and release without a second target motion with
`--stationary`. X11 also supports `--unmapped-cover` and `--x11-trace`;
Wayland supports `--wayland-trace`.

To exercise the actual Manager gesture instead of the public-window source,
pass `--manager PATH` to its linked executable and choose
`--manager-layout standalone` (default) or `--manager-layout sidebar`.
The fixture directory is supplied as the Manager root. Use `--row X Y`
for a client-local row coordinate, or `--preselect` to select the file
before dragging. Actual Wayland Manager runs additionally support
`--repeat COUNT` and `--rapid`.

Every successful run independently checks the offered MIME/actions, GTK
negotiation, exact URI-list bytes and the original source file's contents.
The output contains the receiver event/result logs, the original fixture,
and `source-unchanged.json`. X11 checks that the Xdnd selection owner has
been released; Wayland checks the seat driver's exit. Public-window runs
also require a clean source exit. Successful runs end with
`EXTERNAL-FILE-DRAG-OK BACKEND MODE`.

Artifacts are kept in a fresh directory below
`build/manager-power/finish-external-drag` (override with `--output DIR`).
The compositor runtime directory is private and removed on completion.
