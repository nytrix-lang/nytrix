;; Native Spec-Driven Protocol Grammar Mutator (protobuf-free, pure Nytrix).
;; Parses wire structures into lightweight AST dicts, applies typed structural
;; mutations bounded by `fuel`, and re-serializes — with byte bitflip/havoc
;; fallback on malformed inputs.
module core.compiler.fuzz.grammar(
   bitflip_mutate, havoc_mutate, splice_mutate,
   parse_tls13_record, serialize_tls13_record, mutate_tls13_record,
   parse_h2_frame, serialize_h2_frame, mutate_h2_frame,
   parse_h3_frame, serialize_h3_frame, mutate_h3_frame,
   mutate_grammar, supported_grammars, fuzz_grammar_selftest
)

use core
use core.str (slice, split, join, str_contains)
use core.math.bin (bytes_to_str)
use core.compiler.fuzz.kernel (fnv1a64)

fn _u8_bytes(any data) list<int> {
   mut out = []
   mut i = 0
   if is_str(data) {
      while i < data.len {
         out = out.append(load8(data, i) & 255)
         i += 1
      }
   } else {
      while i < data.len {
         out = out.append(int(data.get(i, 0)) & 255)
         i += 1
      }
   }
   out
}

fn _rng_next(int state) int {
   mut x = state & 0x7fffffff
   if x == 0 { x = 0x5e3779b9 }
   x = (x ^ ((x << 13) & 0x7fffffff)) & 0x7fffffff
   x = (x ^ (x >> 17)) & 0x7fffffff
   x = (x ^ ((x << 5) & 0x7fffffff)) & 0x7fffffff
   x
}

fn _pack_out(any proto, list<int> b) any {
   if is_str(proto) { return bytes_to_str(b) }
   b
}

fn bitflip_mutate(any seed_data, int fuel=4, int rng_seed=0) any {
   "Flips deterministic input bits while preserving the seed data representation."
   mut b = _u8_bytes(seed_data)
   if b.len == 0 { return _pack_out(seed_data, [0x16, 0x03, 0x03, 0x00, 0x01, 0x00]) }
   mut st = _rng_next(fnv1a64(seed_data) ^ rng_seed ^ (fuel * 0x27d4eb2d))
   mut steps = fuel > 0 ? fuel : 1
   mut k = 0
   while k < steps {
      st = _rng_next(st)
      def idx = (st >> 4) % b.len
      def bit = 1 << ((st >> 1) & 7)
      b[idx] = (b[idx] ^ bit) & 255
      k += 1
   }
   _pack_out(seed_data, b)
}

fn havoc_mutate(any seed_data, int fuel=4, int rng_seed=0) any {
   "Applies deterministic byte-level havoc mutations to a seed input."
   mut b = _u8_bytes(seed_data)
   mut st = _rng_next(fnv1a64(seed_data) ^ rng_seed ^ (fuel * 0x165667b1))
   mut steps = fuel > 0 ? fuel : 1
   mut k = 0
   while k < steps {
      st = _rng_next(st)
      def op = st & 3
      if op == 0 && b.len > 0 {
         def idx = (st >> 3) % b.len
         b[idx] = (st >> 16) & 255
      } elif op == 1 && b.len < 4096 {
         def val = (st >> 12) & 255
         b = b.append(val)
      } elif op == 2 && b.len > 1 {
         b = b.slice(0, b.len - 1)
      } elif b.len > 0 {
         def i0 = (st >> 5) % b.len
         def i1 = (st >> 11) % b.len
         def tmp = b[i0]
         b[i0] = b[i1]
         b[i1] = tmp
      }
      k += 1
   }
   _pack_out(seed_data, b)
}

fn splice_mutate(any a, any b, int rng_seed=0) any {
   "Combines two inputs at deterministic split points."
   def ba = _u8_bytes(a)
   def bb = _u8_bytes(b)
   if ba.len == 0 { return _pack_out(a, bb) }
   if bb.len == 0 { return _pack_out(a, ba) }
   def st = _rng_next(fnv1a64(a) ^ fnv1a64(b) ^ rng_seed)
   def cut_a = (st % ba.len) > 0 ? (st % ba.len) : 1
   def cut_b = (st >> 7) % bb.len
   mut out = []
   mut i = 0
   while i < cut_a { out = out.append(ba[i]) i += 1 }
   i = cut_b
   while i < bb.len { out = out.append(bb[i]) i += 1 }
   _pack_out(a, out)
}

fn parse_tls13_record(any data) any {
   "Parses a TLS 1.3 record header and payload into a record dictionary."
   def b = _u8_bytes(data)
   if b.len < 5 { return err("tls13_record too short") }
   def content_type = b[0]
   def legacy_ver = (b[1] << 8) | b[2]
   def rlen = (b[3] << 8) | b[4]
   if b.len < 5 + rlen { return err("tls13_record truncated") }
   mut frag = []
   mut i = 0
   while i < rlen {
      frag = frag.append(b[5 + i])
      i += 1
   }
   ok({"content_type": content_type, "legacy_version": legacy_ver, "fragment": frag})
}

fn serialize_tls13_record(dict rec) list<int> {
   "Serializes a TLS 1.3 record dictionary into bytes."
   def ct = int(rec.get("content_type", 23)) & 255
   def ver = int(rec.get("legacy_version", 0x0303)) & 0xffff
   def frag = rec.get("fragment", [])
   def n = frag.len & 0xffff
   mut out = [ct, (ver >> 8) & 255, ver & 255, (n >> 8) & 255, n & 255]
   mut i = 0
   while i < frag.len {
      out = out.append(int(frag[i]) & 255)
      i += 1
   }
   out
}

fn _mutate_tls13_ast(dict rec, int fuel, int st0) dict {
   def ctypes = [20, 21, 22, 23, 24]
   def vers = [0x0301, 0x0303, 0x0304]
   mut st = _rng_next(st0)
   mut out = rec
   mut frag = out.get("fragment", [])
   mut k = 0
   while k < (fuel > 0 ? fuel : 1) {
      st = _rng_next(st)
      def action = st % 4
      if action == 0 {
         out["content_type"] = ctypes[(st >> 4) % ctypes.len]
      } elif action == 1 {
         out["legacy_version"] = vers[(st >> 4) % vers.len]
      } elif action == 2 && frag.len > 0 {
         def pos = (st >> 5) % frag.len
         frag[pos] = (frag[pos] ^ ((st >> 12) & 255)) & 255
      } elif frag.len < 512 {
         frag = frag.append((st >> 8) & 255)
      }
      k += 1
   }
   out["fragment"] = frag
   out
}

fn mutate_tls13_record(any seed_data, int fuel=4, int rng_seed=0) any {
   "Parses, mutates, and serializes a TLS 1.3 record seed."
   def st = fnv1a64(seed_data) ^ rng_seed ^ fuel
   match parse_tls13_record(seed_data) {
      ok(rec) -> {
         def m = serialize_tls13_record(_mutate_tls13_ast(rec, fuel, st))
         return _pack_out(seed_data, m)
      }
      err(_) -> {
         return bitflip_mutate(seed_data, fuel, rng_seed)
      }
   }
}

fn parse_h2_frame(any data) any {
   "Parses an HTTP/2 frame header and payload into a frame dictionary."
   def b = _u8_bytes(data)
   if b.len < 9 { return err("h2_frame too short") }
   def length = (b[0] << 16) | (b[1] << 8) | b[2]
   def ftype = b[3]
   def flags = b[4]
   def sid = ((b[5] & 0x7f) << 24) | (b[6] << 16) | (b[7] << 8) | b[8]
   if b.len < 9 + length { return err("h2_frame truncated") }
   mut payload = []
   mut i = 0
   while i < length {
      payload = payload.append(b[9 + i])
      i += 1
   }
   ok({"type": ftype, "flags": flags, "stream_id": sid, "payload": payload})
}

fn serialize_h2_frame(dict frame) list<int> {
   "Serializes an HTTP/2 frame dictionary into bytes."
   def ftype = int(frame.get("type", 0)) & 255
   def flags = int(frame.get("flags", 0)) & 255
   def sid = int(frame.get("stream_id", 1)) & 0x7fffffff
   def payload = frame.get("payload", [])
   def n = payload.len & 0xffffff
   mut out = [
      (n >> 16) & 255, (n >> 8) & 255, n & 255,
      ftype, flags,
      (sid >> 24) & 0x7f, (sid >> 16) & 255, (sid >> 8) & 255, sid & 255
   ]
   mut i = 0
   while i < payload.len {
      out = out.append(int(payload[i]) & 255)
      i += 1
   }
   out
}

fn mutate_h2_frame(any seed_data, int fuel=4, int rng_seed=0) any {
   "Parses, mutates, and serializes an HTTP/2 frame seed."
   mut st = _rng_next(fnv1a64(seed_data) ^ rng_seed ^ fuel)
   match parse_h2_frame(seed_data) {
      ok(f) -> {
         mut payload = f.get("payload", [])
         mut k = 0
         while k < (fuel > 0 ? fuel : 1) {
            st = _rng_next(st)
            def act = st % 4
            if act == 0 { f["type"] = (st >> 4) % 10 }
            elif act == 1 { f["flags"] = (st >> 4) & 255 }
            elif act == 2 { f["stream_id"] = (st >> 3) & 127 }
            elif payload.len > 0 {
               def idx = (st >> 5) % payload.len
               payload[idx] = (payload[idx] ^ ((st >> 11) & 255)) & 255
            } else {
               payload = payload.append((st >> 8) & 255)
            }
            k += 1
         }
         f["payload"] = payload
         return _pack_out(seed_data, serialize_h2_frame(f))
      }
      err(_) -> {
         return havoc_mutate(seed_data, fuel, rng_seed)
      }
   }
}

fn _varint_decode(list<int> b, int pos) dict {
   if pos >= b.len { return {"ok": false, "value": 0, "next": pos} }
   def first = b[pos]
   def prefix = (first >> 6) & 3
   def blen = 1 << prefix
   if pos + blen > b.len { return {"ok": false, "value": 0, "next": pos} }
   mut val = first & 0x3f
   mut i = 1
   while i < blen {
      val = (val << 8) | (b[pos + i] & 255)
      i += 1
   }
   {"ok": true, "value": val, "next": pos + blen}
}

fn _varint_encode(int v) list<int> {
   if v < 64 { return [v & 0x3f] }
   if v < 16384 { return [0x40 | ((v >> 8) & 0x3f), v & 255] }
   if v < 1073741824 {
      return [0x80 | ((v >> 24) & 0x3f), (v >> 16) & 255, (v >> 8) & 255, v & 255]
   }
   [0x80, (v >> 24) & 0x3f, (v >> 16) & 255, (v >> 8) & 255]
}

fn parse_h3_frame(any data) any {
   "Parses an HTTP/3 frame type, length, and payload."
   def b = _u8_bytes(data)
   def tdec = _varint_decode(b, 0)
   if !tdec.get("ok", false) { return err("h3 invalid type varint") }
   def ldec = _varint_decode(b, int(tdec.get("next", 0)))
   if !ldec.get("ok", false) { return err("h3 invalid length varint") }
   def start = int(ldec.get("next", 0))
   def plen = int(ldec.get("value", 0))
   if plen < 0 || start + plen > b.len { return err("h3 truncated payload") }
   mut payload = []
   mut i = 0
   while i < plen {
      payload = payload.append(b[start + i])
      i += 1
   }
   ok({"type": int(tdec.get("value", 0)), "payload": payload})
}

fn serialize_h3_frame(dict frame) list<int> {
   "Serializes an HTTP/3 frame dictionary using QUIC varints."
   def t = int(frame.get("type", 0))
   def p = frame.get("payload", [])
   mut out = _varint_encode(t)
   def lenc = _varint_encode(p.len)
   mut i = 0
   while i < lenc.len { out = out.append(lenc[i]) i += 1 }
   i = 0
   while i < p.len { out = out.append(int(p[i]) & 255) i += 1 }
   out
}

fn mutate_h3_frame(any seed_data, int fuel=4, int rng_seed=0) any {
   "Parses, mutates, and serializes an HTTP/3 frame seed."
   def h3_types = [0, 1, 3, 4, 5, 7, 13]
   mut st = _rng_next(fnv1a64(seed_data) ^ rng_seed ^ fuel)
   match parse_h3_frame(seed_data) {
      ok(f) -> {
         mut p = f.get("payload", [])
         mut k = 0
         while k < (fuel > 0 ? fuel : 1) {
            st = _rng_next(st)
            if (st & 1) == 0 {
               f["type"] = h3_types[(st >> 4) % h3_types.len]
            } elif p.len > 0 {
               def idx = (st >> 5) % p.len
               p[idx] = (p[idx] ^ ((st >> 11) & 255)) & 255
            } else {
               p = p.append((st >> 8) & 255)
            }
            k += 1
         }
         f["payload"] = p
         return _pack_out(seed_data, serialize_h3_frame(f))
      }
      err(_) -> {
         return havoc_mutate(seed_data, fuel, rng_seed)
      }
   }
}

fn _mutate_tlv_bytes(any seed_data, int fuel, int st0) any {
   mut b = _u8_bytes(seed_data)
   if b.len < 2 { return havoc_mutate(seed_data, fuel, st0) }
   mut st = _rng_next(st0)
   mut k = 0
   while k < (fuel > 0 ? fuel : 1) {
      st = _rng_next(st)
      def act = st % 3
      if act == 0 {
         b[0] = [0x30, 0x31, 0x02, 0x03, 0x04, 0x06, 0x0c, 0x16, 0xa0][(st >> 3) % 9]
      } elif act == 1 && b.len > 2 {
         def idx = 2 + ((st >> 5) % (b.len - 2))
         b[idx] = (b[idx] ^ ((st >> 13) & 255)) & 255
      } elif b.len < 512 {
         b = b.append((st >> 9) & 255)
      }
      k += 1
   }
   if b.len >= 2 && b[1] < 0x80 {
      b[1] = (b.len - 2) & 0x7f
   }
   _pack_out(seed_data, b)
}

fn _mutate_dns_bytes(any seed_data, int fuel, int st0) any {
   mut b = _u8_bytes(seed_data)
   if b.len < 12 { return havoc_mutate(seed_data, fuel, st0) }
   mut st = _rng_next(st0)
   def act = st % 3
   if act == 0 {
      b[2] = (b[2] ^ ((st >> 3) & 255)) & 255
      b[3] = (b[3] ^ ((st >> 11) & 15)) & 255
   } elif act == 1 {
      b[5] = (b[5] + 1) & 3
   } elif b.len > 12 {
      def idx = 12 + ((st >> 5) % (b.len - 12))
      b[idx] = (b[idx] ^ ((st >> 13) & 255)) & 255
   }
   _pack_out(seed_data, b)
}

fn _mutate_line_protocol(any seed_data, int fuel, int st0, str default_verb) any {
   def s = is_str(seed_data) ? seed_data : bytes_to_str(_u8_bytes(seed_data))
   mut st = _rng_next(st0)
   if s.len == 0 { return default_verb }
   mut parts = split(s, " ")
   if parts.len >= 2 {
      def idx = ((st >> 4) % parts.len)
      def tok = to_str(parts[idx])
      if (st & 3) == 0 {
         parts[idx] = tok + to_str((st >> 8) % 999)
      } elif (st & 3) == 1 {
         parts[idx] = "FUZZ"
      } else {
         return to_str(bitflip_mutate(s, fuel, st))
      }
      return join(parts, " ")
   }
   bitflip_mutate(s, fuel, st)
}

fn _mutate_ws_bytes(any seed_data, int fuel, int st0) any {
   mut b = _u8_bytes(seed_data)
   if b.len < 2 { return havoc_mutate(seed_data, fuel, st0) }
   mut st = _rng_next(st0)
   if (st & 1) == 0 {
      b[0] = (b[0] & 0xf0) | [0x0, 0x1, 0x2, 0x8, 0x9, 0xa][(st >> 3) % 6]
   } else {
      b[1] = b[1] ^ 0x80
   }
   _pack_out(seed_data, bitflip_mutate(b, 1, st))
}

fn _mutate_mqtt_bytes(any seed_data, int fuel, int st0) any {
   mut b = _u8_bytes(seed_data)
   if b.len < 2 { return havoc_mutate(seed_data, fuel, st0) }
   mut st = _rng_next(st0)
   b[0] = (((((st >> 3) % 14) + 1) & 0x0f) << 4) | ((st >> 7) & 0x0f)
   _pack_out(seed_data, bitflip_mutate(b, 1, st))
}

fn _mutate_ssh_bytes(any seed_data, int fuel, int st0) any {
   def s = is_str(seed_data) ? seed_data : bytes_to_str(_u8_bytes(seed_data))
   if startswith(s, "SSH-") {
      return _mutate_line_protocol(s, fuel, st0, "SSH-2.0-Nytrix\r\n")
   }
   mut b = _u8_bytes(seed_data)
   if b.len < 6 { return havoc_mutate(seed_data, fuel, st0) }
   mut st = _rng_next(st0)
   b[5] = [1, 20, 21, 30, 31, 50, 51, 80, 90, 94][(st >> 4) % 10]
   _pack_out(seed_data, bitflip_mutate(b, 1, st))
}

fn supported_grammars() list<str> {
   "Returns the protocol grammar names supported by this mutator."
   [
      "tls13_record", "h2_frame", "h3_frame", "dns_message",
      "hpack_block", "qpack_block", "quic_packet", "x509_der",
      "ssh_packet", "ftp_reply", "imap_line", "smtp_reply",
      "mqtt_packet", "ws_frame", "ldap_ber", "gopher_menu",
      "http1_response", "http_location"
   ]
}

fn mutate_grammar(str grammar, any seed_data, int fuel=4, int rng_seed=0) any {
   "Applies the selected protocol-aware grammar mutator to a seed."
   def st = (fnv1a64(seed_data) ^ fnv1a64(grammar) ^ rng_seed ^ ((fuel * 0x13572468) & 0x7fffffff)) & 0x7fffffff
   if grammar == "tls13_record" { return mutate_tls13_record(seed_data, fuel, rng_seed) }
   if grammar == "h2_frame" { return mutate_h2_frame(seed_data, fuel, rng_seed) }
   if grammar == "h3_frame" { return mutate_h3_frame(seed_data, fuel, rng_seed) }
   if grammar == "dns_message" { return _mutate_dns_bytes(seed_data, fuel, st) }
   if grammar == "x509_der" || grammar == "ldap_ber" { return _mutate_tlv_bytes(seed_data, fuel, st) }
   if grammar == "ftp_reply" { return _mutate_line_protocol(seed_data, fuel, st, "220 ready\r\n") }
   if grammar == "smtp_reply" { return _mutate_line_protocol(seed_data, fuel, st, "250 OK\r\n") }
   if grammar == "imap_line" { return _mutate_line_protocol(seed_data, fuel, st, "* OK ready\r\n") }
   if grammar == "http1_response" { return _mutate_line_protocol(seed_data, fuel, st, "HTTP/1.1 200 OK\r\n") }
   if grammar == "http_location" { return _mutate_line_protocol(seed_data, fuel, st, "/next?x=1") }
   if grammar == "gopher_menu" { return _mutate_line_protocol(seed_data, fuel, st, "0Info\t/info\texample.org\t70\r\n.\r\n") }
   if grammar == "ws_frame" { return _mutate_ws_bytes(seed_data, fuel, st) }
   if grammar == "mqtt_packet" { return _mutate_mqtt_bytes(seed_data, fuel, st) }
   if grammar == "ssh_packet" { return _mutate_ssh_bytes(seed_data, fuel, st) }
   if grammar == "qpack_block" || grammar == "hpack_block" || grammar == "quic_packet" {
      return havoc_mutate(seed_data, fuel, rng_seed)
   }
   bitflip_mutate(seed_data, fuel, rng_seed)
}

fn fuzz_grammar_selftest() bool {
   "Runs deterministic parser, serializer, and grammar mutation selftests."
   def tls_seed = [0x16, 0x03, 0x03, 0x00, 0x04, 0x01, 0x00, 0x00, 0x00]
   match parse_tls13_record(tls_seed) {
      ok(r) -> {
         assert_eq(int(r.get("content_type", 0)), 22, "parse tls13 record ct")
         def ser = serialize_tls13_record(r)
         assert_eq(ser.len, tls_seed.len, "roundtrip tls13 record len")
      }
      err(e) -> { assert(false, "tls13 seed should parse: " + to_str(e)) }
   }
   def mut_tls = mutate_tls13_record(tls_seed, 3, 17)
   assert(mut_tls.len >= 5, "mutate_tls13_record preserves record header")
   def h2_seed = [0x00, 0x00, 0x02, 0x04, 0x01, 0x00, 0x00, 0x00, 0x01, 0xaa, 0xbb]
   def mut_h2 = mutate_h2_frame(h2_seed, 2, 19)
   assert(mut_h2.len >= 9, "mutate_h2_frame preserves header")
   def h3_seed = [0x04, 0x02, 0x01, 0x00]
   def mut_h3 = mutate_h3_frame(h3_seed, 2, 23)
   assert(mut_h3.len >= 2, "mutate_h3_frame produces frame")
   def gs = supported_grammars()
   assert_eq(gs.len, 16, "16 protocol grammars registered")
   mut i = 0
   while i < gs.len {
      def out = mutate_grammar(gs[i], "200 OK sample\r\n", 2, i + 1)
      assert(out.len > 0, "grammar mutator output non-empty for " + gs[i])
      i += 1
   }
   true
}

#main {
   assert(fuzz_grammar_selftest(), "fuzz_grammar_selftest")
   print("✓ core.compiler.fuzz.grammar checks passed (" + to_str(supported_grammars().len) + " grammars)")
}
