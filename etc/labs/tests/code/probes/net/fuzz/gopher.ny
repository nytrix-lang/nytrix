;; Deterministic mutation harness for Gopher menu records and selectors.
use core
use core.math.random (seed, rand)
use core.os.net.gopher (gopher_parse_menu, gopher_selector)
use core.math.bin (bytes_to_str)

fn _gopher_bytes(str s) bytes {
   def b = bytes(s.len)
   mut i = 0
   while i < s.len { b = bytes_set(b, i, load8(s, i) & 255) i += 1 }
   b
}

fn _gopher_text(any b) str {
   mut out = []
   mut i = 0
   while i < b.len { out = out.append(int(b.get(i, 0)) & 255) i += 1 }
   bytes_to_str(out)
}

fn fuzz_gopher_target(str input) int {
   _ = gopher_parse_menu(input, 1024)
   _ = gopher_selector(input)
   0
}

#main {
   def base = _gopher_bytes("0Readme\t/readme\texample.org\t70\r\n.\r\n")
   seed(0x474f5031)
   mut runs = 1
   fuzz_gopher_target(_gopher_text(base))
   mut i = 0
   while i < 10000 {
      mut m = base
      if m.len > 0 {
         def pos = int(rand()) % m.len
         m = bytes_set(m, pos, (load8(m, pos) & 255) ^ (int(rand()) & 255))
      }
      fuzz_gopher_target(_gopher_text(m))
      runs += 1
      i += 1
   }
   print("fuzz_gopher completed " + to_str(runs) + " executions")
}
