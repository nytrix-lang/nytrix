#!/bin/sh
# Resolves NYTRIX-CRASH "MODULE+0xOFFSET" lines (printed by the runtime when
# NYTRIX_CRASH_BACKTRACE=1) to the nearest preceding symbol with nm.
# Native AOT binaries are not PIE and load at their link address, so a frame
# is tried both as a load-relative offset and as offset + 0x400000.
# usage: crash-symbolize.sh < crash-output
grep 'NYTRIX-CRASH' | while IFS= read -r line; do
  echo "$line"
  ref=$(printf '%s\n' "$line" | grep -oE '[^ ]+\+0x[0-9a-f]+' | head -n 1)
  [ -n "$ref" ] || continue
  mod=${ref%+0x*}
  off=${ref##*+}
  [ -f "$mod" ] || continue
  nm -n --defined-only "$mod" 2>/dev/null | awk -v off="$off" '
    function hex(s,   i, c, v) {
      v = 0; s = tolower(s); sub(/^0x/, "", s)
      for (i = 1; i <= length(s); i++) {
        c = index("0123456789abcdef", substr(s, i, 1)) - 1
        v = v * 16 + c
      }
      return v
    }
    BEGIN { o = hex(off); best = ""; bestd = -1 }
    {
      a = hex($1)
      for (k = 0; k < 2; k++) {
        t = k ? o + 4194304 : o
        if (a <= t && (bestd < 0 || t - a < bestd)) { bestd = t - a; best = $3 }
      }
    }
    END { if (best != "") printf "    -> %s+%d\n", best, bestd }'
done
