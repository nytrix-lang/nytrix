;; Keywords: crypto encoding bytes base conversion math
;; Encoding routines for PEM, DER, ASN.1, and public-key encoding.
;; Reference:
;; - https://www.rfc-editor.org/rfc/rfc7468
;; References:
;; - core.math.crypto.encoding
;; - core.math.crypto
module core.math.crypto.encoding.encoding(asn1_parse, asn1_decode_length, asn1_to_json, asn1_get_integer, asn1_get_sequence, asn1_integers, pem_decode, hex_encode, hex_decode, base64_encode, base64_decode)
use core
use core.math.bin as bin
use core.math.nt
use core.str
use core.math.crypto.encoding.xor
use core.math.crypto.encoding.radix
use core.math.crypto.encoding.uu

@repr(c)
@pack(8)
struct shape Asn1Node derive(load) {
   int tag = 0,
   int len = 0
}

fn base64_encode(list b) str {
   "Encode bytes list to base64 string."
   b.base64
}

fn base64_decode(str s) list {
   "Decode base64 string to bytes list."
   s.base64_decode
}

fn hex_encode(list<int> b) str {
   "Encode bytes list to hex string."
   bin.bytes_to_hex(b)
}

fn hex_decode(str s) list {
   "Decode hex string to bytes list."
   bin.hex_to_bytes(s)
}

fn _asn1_byte(any data, int pos) int {
   is_str(data) ? load8(data, pos) : data[pos]
}

fn asn1_decode_length(any data, int offset) list {
   "Decode ASN.1 length field. Returns [length, bytes_read]."
   def b = _asn1_byte(data, offset)
   if b < 128 { return [b, 1] }
   def n = b & 0x7f
   mut len_val = 0
   mut i = 0
   while i < n {
      len_val = (len_val << 8) | _asn1_byte(data, offset + 1 + i)
      i += 1
   }
   [len_val, 1 + n]
}

fn asn1_parse(list data, int offset=0, any limit=nil) list {
   "Recursively parse DER encoded data. Returns list of {tag, len, val} nodes."
   if limit == nil { limit = data.len }
   mut results = []
   mut p = offset
   while p < limit {
      def tag = data.get(p)
      def len_res = asn1_decode_length(data, p + 1)
      def v_len = len_res.get(0)
      def l_len = len_res.get(1)
      def v_start = p + 1 + l_len
      mut value = nil
      def is_constructed = (tag & 0x20) != 0
      if is_constructed { value = asn1_parse(data, v_start, v_start + v_len) } else { value = slice(data, v_start, v_start + v_len) }
      results = results.append({"tag": tag, "len": v_len, "val": value})
      p = v_start + v_len
   }
   results
}

fn _asn1_append_value(ptr out, any v, str pad, int indent) ptr {
   if is_list(v) { return builder_append(out, asn1_to_json(v, indent + 1)) }
   if is_str(v) && v.len > 0 {
      out = builder_append(out, pad)
      out = builder_append(out, "  val=")
      out = builder_append(out, to_str(v))
      out = builder_append(out, "\n")
   }
   out
}

fn _asn1_append_node(ptr out, *Asn1Node child, any value, str pad, int indent) ptr {
   out = builder_append(out, pad)
   out = builder_append(out, "tag=0x")
   out = builder_append(out, [child.tag].hex)
   out = builder_append(out, " len=")
   out = builder_append(out, to_str(child.len))
   out = builder_append(out, "\n")
   _asn1_append_value(out, value, pad, indent)
}

fn asn1_to_json(any node, int indent=0) str {
   "Pretty-print ASN.1 parse tree as indented text."
   mut out = Builder(128)
   def pad = "  " * indent
   if is_list(node) {
      mut i = 0
      def node_n = node.len
      while i < node_n {
         def child = node.get(i)
         layout guard Asn1Node child_node = child else {
            i += 1
            continue
         }
         def dict child_dict = child
         out = _asn1_append_node(out, child_node, child_dict.get("val"), pad, indent)
         free(child_node)
         i += 1
      }
   }
   def text = builder_to_str(out)
   builder_free(out)
   text
}

fn asn1_get_integer(dict node) any {
   "Extract BigInt from ASN.1 integer node."
   if node.get("tag") != 0x02 { return nil }
   node.get("val").long
}

fn asn1_get_sequence(dict node) any {
   "Extract sequence content from ASN.1 sequence node."
   if node.get("tag") == 0x30 { return node.get("val") }
   nil
}

fn _asn1_bytes_to_bigint(any data, int start, int stop) bigint {
   mut i = start
   while i < stop && _asn1_byte(data, i) == 0 { i += 1 }
   mut out = Z(0)
   while i < stop {
      out = out * Z(256) + Z(_asn1_byte(data, i))
      i += 1
   }
   out
}

fn _asn1_collect_integers(any data, int start, int stop, list acc) list {
   mut out = acc
   mut pos = start
   while pos + 2 <= stop {
      def tag = _asn1_byte(data, pos)
      def len_res = asn1_decode_length(data, pos + 1)
      def body = pos + 1 + len_res[1]
      def next = body + len_res[0]
      if len_res[0] < 0 || len_res[1] <= 0 || body <= pos || next <= pos || next > stop { return out }
      if tag == 0x02 {
         out = out.append(_asn1_bytes_to_bigint(data, body, next))
      } elif tag == 0x30 || tag == 0x31 || (tag & 0x20) != 0 {
         out = _asn1_collect_integers(data, body, next, out)
      } elif tag == 0x03 && len_res[0] > 1 && _asn1_byte(data, body) == 0 && body + 1 < next && (_asn1_byte(data, body + 1) == 0x30 || _asn1_byte(data, body + 1) == 0x02) {
         out = _asn1_collect_integers(data, body + 1, next, out)
      }
      pos = next
   }
   out
}

fn asn1_integers(any der) list {
   "Return every ASN.1 INTEGER in DER order, recursing through SEQUENCE/SET and common public-key BIT STRING wrappers."
   _asn1_collect_integers(der, 0, der.len, [])
}

fn pem_decode(str s) list {
   "Extract and decode Base64 from PEM string."
   def lines = split(s, "\n")
   mut b64 = Builder(s.len + 8)
   mut recording = false
   mut i = 0
   def lines_n = lines.len
   while i < lines_n {
      def line = strip(lines.get(i))
      if startswith(line, "-----BEGIN") { recording = true }
      elif startswith(line, "-----END") { recording = false }
      elif recording { b64 = builder_append(b64, line) }
      i += 1
   }
   def b64_s = builder_to_str(b64)
   builder_free(b64)
   base64_decode(b64_s)
}

#main {
   def data = [72, 101, 108, 108, 111]
   def key = [0x1B]
   def masked = xor_with_repeating_key(data, key)
   assert(xor_with_repeating_key(masked, key) == data, "xor repeating round-trip")
   assert(hamming_distance([255], [0]) == 8, "hamming distance")
   assert(xor_bytes_hex("1c0111001f010100061a024b53535009181c", "686974207468652062756c6c277320657965") == "746865206b696420646f6e277420706c6179", "hex xor")
   assert(english_score("Hello World".to_bytes) > english_score([1, 2, 3, 255]), "english score")
   assert(crib_drag([72, 69, 76, 76, 79], [72, 69]).len == 4, "crib drag")
   assert(digit_value(ord("B")) == 11, "digit value")
   assert(parse_radix_int("152", 8) == 106, "parse radix")
   assert(parse_octal_int("141") == 97, "parse octal")
   assert(octal_chunks_to_text("101 142 143") == "Abc", "octal chunks")
   assert(keyed_alpha_decode("152 162", "nnj", 8) == "we", "keyed alpha")
   assert(base64_encode([65, 66, 67]) == "QUJD", "base64 encode")
   assert(base64_decode("QUJD") == [65, 66, 67], "base64 decode")
   assert(hex_encode([65, 66, 67]) == "414243", "hex encode")
   assert(hex_decode("414243") == [65, 66, 67], "hex decode")
   def nodes = asn1_parse([0x02, 0x01, 0x05])
   assert(nodes.len == 1, "asn1 parse count")
   assert(nodes[0].get("tag") == 0x02, "asn1 integer tag")
   assert(asn1_get_integer(nodes[0]) == Z(5), "asn1 integer value")
   def pem = "-----BEGIN TEST-----\nQUJD\n-----END TEST-----\n"
   assert(pem_decode(pem) == [65, 66, 67], "pem decode")
   assert(uu_decode_line("#06)C") == "Abc", "uu decode")
   print("✓ core.math.crypto.encoding.encoding self-test passed")
}
