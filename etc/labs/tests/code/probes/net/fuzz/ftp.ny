;; Deterministic mutation harness for RFC 959 control replies and PORT syntax.
use core
use core.math.random (seed, rand)
use core.os.net.ftp (ftp_parse_reply, ftp_port_argument)
use core.math.bin (bytes_to_str)

fn _ftp_bytes(str s) bytes {
   def b = bytes(s.len)
   mut i = 0
   while i < s.len { b = bytes_set(b, i, load8(s, i) & 255) i += 1 }
   b
}

fn _ftp_text(any b) str {
   mut out = []
   mut i = 0
   while i < b.len { out = out.append(int(b.get(i, 0)) & 255) i += 1 }
   bytes_to_str(out)
}

fn fuzz_ftp_target(str input) int {
   _ = ftp_parse_reply(input)
   _ = ftp_port_argument(input, 21)
   0
}

#main {
   def base = _ftp_bytes("220-welcome\r\n220 ready\r\n")
   seed(0x46545031)
   mut runs = 1
   fuzz_ftp_target(_ftp_text(base))
   mut i = 0
   while i < 10000 {
      mut m = base
      if m.len > 0 {
         def pos = int(rand()) % m.len
         m = bytes_set(m, pos, (load8(m, pos) & 255) ^ (int(rand()) & 255))
      }
      fuzz_ftp_target(_ftp_text(m))
      runs += 1
      i += 1
   }
   print("fuzz_ftp completed " + to_str(runs) + " executions")
}
