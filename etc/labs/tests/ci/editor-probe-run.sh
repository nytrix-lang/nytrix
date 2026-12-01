#!/bin/sh
# Runs the editor probe (etc/labs/editor.ny) with the caller's environment.
# Every editor probe fixture of one test run shares a single AOT build (keyed by
# NYTRIX_TEST_TRACE_DIR) so the ~35 s compile happens once instead of once per
# probe. The first caller takes a mkdir lock and compiles; the others wait for
# the binary. When the AOT build is unavailable (for example no UI -dev
# libraries to link against) every probe falls back to running the editor
# straight from the compiler, exactly as before.
# usage: editor-probe-run.sh COMPILER
compiler=$1
[ -n "$compiler" ] || { echo "usage: editor-probe-run.sh COMPILER" >&2; exit 2; }
jit() { exec "$compiler" --native-only -O0 etc/labs/editor.ny; }
base=${NYTRIX_TEST_TRACE_DIR:-}
[ -n "$base" ] && mkdir -p "$base" 2>/dev/null || jit
bin=$base/editor-probe.bin
lock=$base/editor-probe.lock
waited=0
while [ ! -x "$bin" ]; do
  [ -f "$base/editor-probe.failed" ] && jit
  if mkdir "$lock" 2>/dev/null; then
    if "$compiler" --native-only -O0 --run=none --output="$bin.tmp" etc/labs/editor.ny >"$base/editor-probe.log" 2>&1; then
      mv "$bin.tmp" "$bin"
    else
      : >"$base/editor-probe.failed"
      jit
    fi
    break
  fi
  waited=$((waited + 1))
  [ "$waited" -gt 3000 ] && jit
  sleep 0.2
done
exec "$bin" etc/labs/editor.ny
