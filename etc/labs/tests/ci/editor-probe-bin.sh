#!/bin/sh
# Prints the path of an AOT build of etc/labs/editor.ny that is shared by every
# editor probe fixture of one test run (keyed by NYTRIX_TEST_TRACE_DIR), so the
# ~35 s compile happens once instead of once per probe. The first caller takes
# a mkdir lock and compiles; the others wait for the binary or a failure marker.
# usage: editor-probe-bin.sh COMPILER
compiler=$1
[ -n "$compiler" ] || { echo "usage: editor-probe-bin.sh COMPILER" >&2; exit 2; }
base=${NYTRIX_TEST_TRACE_DIR:-${TMPDIR:-/tmp}/ny-editor-probe-$$}
mkdir -p "$base" 2>/dev/null || exit 1
bin=$base/editor-probe.bin
lock=$base/editor-probe.lock
log=$base/editor-probe.log
waited=0
while [ ! -x "$bin" ]; do
  if [ -f "$base/editor-probe.failed" ]; then cat "$log" >&2; exit 1; fi
  if mkdir "$lock" 2>/dev/null; then
    if "$compiler" --native-only -O0 --run=none --output="$bin.tmp" etc/labs/editor.ny >"$log" 2>&1; then
      mv "$bin.tmp" "$bin"
    else
      : >"$base/editor-probe.failed"
      cat "$log" >&2
      exit 1
    fi
    break
  fi
  waited=$((waited + 1))
  if [ "$waited" -gt 3000 ]; then echo "timed out waiting for the editor probe build" >&2; exit 1; fi
  sleep 0.2
done
echo "$bin"
