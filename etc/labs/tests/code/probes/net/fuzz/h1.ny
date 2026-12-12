;; Deterministic parser mutator for HTTP/1.1 response and chunk framing.
use core
use core.math.random (seed, rand)
use core.os.net.h1 (h1_parse_response_head, h1_chunked_new, h1_chunked_feed, h1_response_new, h1_response_feed)
use core.math.bin (bytes_to_str)
use core.str (_substr)

fn _h1_bytes(str s) bytes {
   def b = bytes(s.len)
   mut i = 0
   while i < s.len { b = bytes_set(b, i, load8(s, i) & 255) i += 1 }
   b
}

fn _h1_text(any b) str {
   mut out = []
   mut i = 0
   while i < b.len { out = out.append(int(b.get(i, 0)) & 255) i += 1 }
   bytes_to_str(out)
}

fn fuzz_h1_target(str input) int {
   _ = h1_parse_response_head(input)
   _ = h1_chunked_feed(h1_chunked_new(65536), input, true)
   def whole = h1_response_feed(h1_response_new("GET", 8192, 65536), input, true)
   ;; Differential: the same bytes split over two feeds frame identically.
   def cut = input.len / 2
   mut st = h1_response_feed(h1_response_new("GET", 8192, 65536), _substr(input, 0, cut), false)
   st = h1_response_feed(st, _substr(input, cut, input.len), true)
   assert(bool(whole.get("ok", false)) == bool(st.get("ok", false)), "split feed agrees on validity")
   if whole.get("ok", false) {
      assert(to_str(whole.get("body", "")) == to_str(st.get("body", "")), "split feed agrees on the body")
   }
   0
}

#main {
   def base = _h1_bytes("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\ntest\r\n0\r\n\r\n")
   seed(0x48313131)
   mut runs = 1
   fuzz_h1_target(_h1_text(base))
   mut i = 0
   while i < 10000 {
      mut m = base
      def mode = int(rand()) % 3
      if m.len > 0 {
         def pos = int(rand()) % m.len
         if mode == 0 { m = bytes_set(m, pos, (load8(m, pos) & 255) ^ (int(rand()) & 255)) }
         elif mode == 1 { m = bytes_set(m, pos, int(rand()) & 255) }
         else {
            def at = int(rand()) % m.len
            m = bytes_set(m, at, (at + 1 < m.len) ? load8(m, at + 1) : 0)
         }
      }
      fuzz_h1_target(_h1_text(m))
      runs += 1
      i += 1
   }
   print("fuzz_h1 completed " + to_str(runs) + " executions")
}
