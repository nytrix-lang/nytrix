;; Fuzz target for core.os.net.dns.dns_parse_reply.
;; ny-fuzz in this repository is the C compiler differential fuzzer (nyc vs a
;; reference C compiler); it has no ".ny fuzz_target" mode. This driver is the
;; in-process equivalent: deterministic seeds + structural mutation, no network.
;; Reproduce a crash with: FUZZ_SEED_FILE=<packet> ./build/release/ny etc/labs/tests/code/probes/net/fuzz/dns.ny
use core
use core.os.net.dns (dns_parse_reply, dns_build_query)
use core.math.random (seed, rand)

fn dup(any src) bytes {
   def b = bytes(src.len)
   mut i = 0
   while i < src.len {
      b = bytes_set(b, i, load8(src, i) & 255)
      i += 1
   }
   b
}

fn cut_to(any src, int n) bytes {
   if n < 0 { n = 0 }
   if n > src.len { n = src.len }
   def b = bytes(n)
   mut i = 0
   while i < n {
      b = bytes_set(b, i, load8(src, i) & 255)
      i += 1
   }
   b
}

fn load_file(str path) str {
   mut out = ""
   match file_read(path) {
      ok(s) -> { out = s }
      err(ignore) -> { ignore }
   }
   out
}

fn fuzz_target(any pkt) int {
   "Must never panic, loop, or read out of bounds for any input."
   if !(is_bytes(pkt) || is_str(pkt) || is_list(pkt)) { return 0 }
   mut txid = 0x1234
   if pkt.len >= 2 {
      txid = ((load8(pkt, 0) & 255) << 8) | (load8(pkt, 1) & 255)
   }
   def r = dns_parse_reply(pkt, txid, "example.com", 1)
   def n = int(r.get("count", 0))
   if n < 0 || n > 8 { panic("dns count out of range") }
   0
}

#main {
   ;; Flat binary packet seeds live in etc/assets/dict/corpus/net.
   mut corpus = []
   mut paths = [
      "etc/assets/dict/corpus/net/a.bin",
      "etc/assets/dict/corpus/net/aaaa.bin",
      "etc/assets/dict/corpus/net/cname.bin",
      "etc/assets/dict/corpus/net/nxdomain.bin",
      "etc/assets/dict/corpus/net/truncated.bin",
      "etc/assets/dict/corpus/net/cyclic.bin"
   ]
   mut i = 0
   while i < paths.len {
      def txt = load_file(paths.get(i))
      if txt.len > 0 { corpus = corpus.append(dup(txt)) }
      i += 1
   }
   def env_seed = env("FUZZ_SEED_FILE")
   if is_str(env_seed) && env_seed.len > 0 {
      def one = load_file(to_str(env_seed))
      if one.len > 0 { corpus = corpus.append(dup(one)) }
   }
   if corpus.len == 0 {
      corpus = [dns_build_query("example.com", 1, 0x1234)]
   }

   mut runs = 0
   i = 0
   while i < corpus.len {
      fuzz_target(corpus.get(i))
      runs += 1
      i += 1
   }

   seed(0xC0FFEE)
   def base = corpus.get(0)
   mut iter = 0
   while iter < 20000 {
      mut m = dup(base)
      def mode = int(rand()) % 4
      if mode == 0 && m.len > 0 {
         def pos = int(rand()) % m.len
         m = bytes_set(m, pos, (int(m.get(pos, 0)) & 255) ^ (int(rand()) & 255))
      } elif mode == 1 && m.len > 12 {
         def pos2 = 12 + int(rand()) % (m.len - 12)
         m = bytes_set(m, pos2, 0xC0 | (int(rand()) & 0x3F))
      } elif mode == 2 && m.len > 0 {
         def cut = int(rand()) % m.len
         m = cut_to(m, cut)
      } else if m.len >= 4 {
         def pos3 = int(rand()) % (m.len - 1)
         m = bytes_set(m, pos3, bytes_get(m, pos3 + 1))
      }
      fuzz_target(m)
      runs += 1
      iter += 1
   }
   print("✓ fuzz_dns completed " + to_str(runs) + " executions (0 crashes, 0 hangs)")
}
