#!/usr/bin/env ny
;; Keywords: overview comptime pattern matching collections
fn decode(i32 op) str = match op {
  0x10..0x1f -> "load"
  0x20..0x2f -> "add"
  0x00 -> "halt"
  _ -> "trap"
}
def trace = comptime {
  [0x12, 0x24, 0].map(decode)
}
print(trace.join(" → "))
