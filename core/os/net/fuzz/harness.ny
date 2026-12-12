;; Pure Nytrix Grammar-Aware Network Fuzzing Harnesses (Phase 3).
;; Exercises all 16 core.os.net protocol parsers under native RFC-driven mutation
;; and corpus persistence via core.compiler.fuzz.kernel + core.compiler.fuzz.grammar.
module core.os.net.fuzz.harness(
   fuzz_tls13_record, fuzz_h2_frame, fuzz_h3_frame, fuzz_dns_message,
   fuzz_hpack_block, fuzz_qpack_block, fuzz_quic_packet, fuzz_x509_der,
   fuzz_ssh_packet, fuzz_ftp_reply, fuzz_imap_line, fuzz_smtp_reply,
   fuzz_mqtt_packet, fuzz_ws_frame, fuzz_ldap_ber, fuzz_gopher_menu,
   net_fuzz_targets, net_fuzz_run_suite
)

use core
use core.math.bin (bytes_to_str)
use core.compiler.fuzz.kernel (fuzz_target, corpus_dir, run_nightly, run_pr, emit_evidence, fnv1a64)
use core.compiler.fuzz.grammar (mutate_grammar, supported_grammars)
use core.os.net.tls13 (tls13_new_session, tls13_feed_bytes, tls13_parse_server_hello, tls13_parse_certificate)
use core.os.net.h2 (h2_connection_new, h2_feed, h2_frame_parse, h2_settings_parse, hpack_state_new, hpack_decode)
use core.os.net.h3 (h3_response_new, h3_response_feed, h3_parse_frame, h3_settings_parse)
use core.os.net.dns (dns_parse_reply)
use core.os.net.qpack (qpack_state_new, qpack_decode_field_section, qpack_huffman_decode)
use core.os.net.quic (quic_parse_long_header, quic_crypto_frame_parse, quic_stream_frame_parse, quic_transport_parameters_parse)
use core.os.net.x509 (x509_parse_der)
use core.os.net.ssh (ssh_parse_identification, ssh_parse_packet, ssh_parse_kexinit)
use core.os.net.ftp (ftp_parse_reply)
use core.os.net.imap (imap_parse_line)
use core.os.net.smtp (smtp_parse_reply)
use core.os.net.mqtt (mqtt_parse_packet)
use core.os.net.ws (ws_parse_frame, ws_new_decoder, ws_accept_frame)
use core.os.net.ldap (ldap_parse_message)
use core.os.net.gopher (gopher_parse_menu)
use core.os.net.h1 (h1_response_new, h1_response_feed)
use core.os.net.client (net_http_resolve_location, net_http_redirect_step)
use core.str (_substr, lower)
use core.os.net.http (http_parse_url_ex)

fn _as_bytes(any data) list<int> {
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

fn _as_str(any data) str {
   if is_str(data) { return data }
   bytes_to_str(_as_bytes(data))
}

fn _edge_mix(any data, dict r1, dict r2={}) int {
   def h0 = fnv1a64(data)
   def ok1 = r1.get("ok", false) ? 1 : 2
   def e1 = int(r1.get("error", 0)) & 255
   def ok2 = r2.get("ok", false) ? 3 : 5
   def e2 = int(r2.get("error", 0)) & 255
   ((h0 ^ (ok1 * 131) ^ (e1 * 17) ^ (ok2 * 257) ^ (e2 * 31)) & 65535)
}

@fuzz_target(grammar="tls13_record", corpus="tls13")
fn fuzz_tls13_record(any input_data) dict {
   def b = _as_bytes(input_data)
   def s = tls13_new_session()
   def r1 = tls13_feed_bytes(s, b)
   def r2 = tls13_parse_server_hello(b)
   _ = tls13_parse_certificate(b)
   {"ok": is_dict(r1) && is_dict(r2), "signature": "", "edge": _edge_mix(b, r1, r2)}
}

@fuzz_target(grammar="h2_frame", corpus="h2")
fn fuzz_h2_frame(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = h2_feed(h2_connection_new(), b)
   def r2 = h2_frame_parse(b, 0, 16384)
   _ = h2_settings_parse(b)
   {"ok": is_dict(r1) && is_dict(r2), "signature": "", "edge": _edge_mix(b, r1, r2)}
}

@fuzz_target(grammar="h3_frame", corpus="h3")
fn fuzz_h3_frame(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = h3_response_feed(h3_response_new(), s, false)
   def r2 = h3_parse_frame(s, 0, 65536)
   _ = h3_settings_parse(s)
   {"ok": is_dict(r1) && is_dict(r2), "signature": "", "edge": _edge_mix(s, r1, r2)}
}

@fuzz_target(grammar="dns_message", corpus="dns")
fn fuzz_dns_message(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = dns_parse_reply(b, 0x1234, "example.com", 1)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(b, r1)}
}

@fuzz_target(grammar="hpack_block", corpus="hpack")
fn fuzz_hpack_block(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = hpack_decode(hpack_state_new(), b, 65536)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(b, r1)}
}

@fuzz_target(grammar="qpack_block", corpus="qpack")
fn fuzz_qpack_block(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = qpack_decode_field_section(qpack_state_new(4096), 0, b, 256)
   def r2 = qpack_huffman_decode(b, 4096)
   {"ok": is_dict(r1) && is_dict(r2), "signature": "", "edge": _edge_mix(b, r1, r2)}
}

@fuzz_target(grammar="quic_packet", corpus="quic")
fn fuzz_quic_packet(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = quic_parse_long_header(b)
   def r2 = quic_crypto_frame_parse(b, 0)
   _ = quic_stream_frame_parse(b, 0)
   _ = quic_transport_parameters_parse(b, [1, 2, 3, 4], [1, 2, 3, 4])
   {"ok": is_dict(r1) && is_dict(r2), "signature": "", "edge": _edge_mix(b, r1, r2)}
}

@fuzz_target(grammar="x509_der", corpus="x509")
fn fuzz_x509_der(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = x509_parse_der(b)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(b, r1)}
}

@fuzz_target(grammar="ssh_packet", corpus="ssh")
fn fuzz_ssh_packet(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = ssh_parse_identification(s)
   def r2 = ssh_parse_packet(s, 8)
   _ = ssh_parse_kexinit(s)
   {"ok": is_dict(r1) && is_dict(r2), "signature": "", "edge": _edge_mix(s, r1, r2)}
}

@fuzz_target(grammar="ftp_reply", corpus="ftp")
fn fuzz_ftp_reply(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = ftp_parse_reply(s)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(s, r1)}
}

@fuzz_target(grammar="imap_line", corpus="imap")
fn fuzz_imap_line(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = imap_parse_line(s)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(s, r1)}
}

@fuzz_target(grammar="smtp_reply", corpus="smtp")
fn fuzz_smtp_reply(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = smtp_parse_reply(s)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(s, r1)}
}

@fuzz_target(grammar="mqtt_packet", corpus="mqtt")
fn fuzz_mqtt_packet(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = mqtt_parse_packet(s)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(s, r1)}
}

@fuzz_target(grammar="ws_frame", corpus="ws")
fn fuzz_ws_frame(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = ws_parse_frame(s, true, 65536)
   def r2 = ws_parse_frame(s, false, 65536)
   if r1.get("ok", false) {
      _ = ws_accept_frame(ws_new_decoder(65536), r1)
   }
   {"ok": is_dict(r1) && is_dict(r2), "signature": "", "edge": _edge_mix(s, r1, r2)}
}

@fuzz_target(grammar="ldap_ber", corpus="ldap")
fn fuzz_ldap_ber(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = ldap_parse_message(s)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(s, r1)}
}

@fuzz_target(grammar="gopher_menu", corpus="gopher")
fn fuzz_gopher_menu(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = gopher_parse_menu(s, 256)
   {"ok": is_dict(r1), "signature": "", "edge": _edge_mix(s, r1)}
}

fn _make_target(str name, any handler, str grammar, str corpus, list seeds) dict {
   mut t = fuzz_target(name, handler, grammar, corpus, "net")
   t["seeds"] = seeds
   t["mutator"] = fn(any seed_data, int fuel) any { mutate_grammar(grammar, seed_data, fuel, 0) }
   t
}

@fuzz_target(grammar="http1_response", corpus="http1")
fn fuzz_http1_response(any input_data) dict {
   ;; Differential: framing a response in three feeds must match one feed.
   ;; A decoder that double-buffered a chunk spanning reads diverged here.
   def s = _as_str(input_data)
   def whole = h1_response_feed(h1_response_new("GET", 8192, 65536), s, true)
   def a = s.len / 3
   def b = (s.len * 2) / 3
   mut st = h1_response_feed(h1_response_new("GET", 8192, 65536), _substr(s, 0, a), false)
   st = h1_response_feed(st, _substr(s, a, b), false)
   st = h1_response_feed(st, _substr(s, b, s.len), true)
   def same = bool(whole.get("ok", false)) == bool(st.get("ok", false)) &&
      (!whole.get("ok", false) || to_str(whole.get("body", "")) == to_str(st.get("body", "")))
   {"ok": same, "signature": same ? "" : "h1-split-divergence", "edge": _edge_mix(s, whole, st)}
}

@fuzz_target(grammar="http_location", corpus="http_location")
fn fuzz_http_location(any input_data) dict {
   ;; Redirect invariants: only http(s) results, no silent https -> http
   ;; downgrade, and no credentials carried to a different origin.
   def loc = _as_str(input_data)
   def base = "https://a.example/x/y?q=1"
   def creds = [["Authorization", "Basic eA=="], ["Cookie", "s=1"], ["X-Keep", "1"]]
   _ = net_http_resolve_location(base, loc)
   def dict opts = {"allow_downgrade": false}
   def step = net_http_redirect_step(base, "POST", "body", creds, 302, loc, opts)
   mut sound = true
   if step.get("ok", false) {
      def u = http_parse_url_ex(to_str(step.get("url", "")))
      sound = lower(to_str(u.get("scheme", ""))) == "https"
      def same = lower(to_str(u.get("host", ""))) == "a.example" && int(u.get("port", 0)) == 443
      ;; 302 after POST becomes GET and drops the body; credentials (2 of the
      ;; 3 headers) survive only on the same origin.
      if sound && !same { sound = step.get("headers", []).len == 1 }
   }
   {"ok": sound, "signature": sound ? "" : "redirect-invariant", "edge": _edge_mix(loc, step)}
}

fn net_fuzz_targets() list<dict> {
   [
      _make_target("tls13_record", fuzz_tls13_record, "tls13_record", "tls13", [
            [0x16, 0x03, 0x03, 0x00, 0x05, 0x02, 0x00, 0x00, 0x01, 0x00],
            [0x17, 0x03, 0x03, 0x00, 0x02, 0x00, 0x00]
         ]),
      _make_target("h2_frame", fuzz_h2_frame, "h2_frame", "h2", [
            [0x00, 0x00, 0x06, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x64],
            [0x00, 0x00, 0x08, 0x06, 0x01, 0x00, 0x00, 0x00, 0x00, 1, 2, 3, 4, 5, 6, 7, 8]
         ]),
      _make_target("h3_frame", fuzz_h3_frame, "h3_frame", "h3", [
            bytes_to_str([0x04, 0x02, 0x01, 0x00]),
            bytes_to_str([0x01, 0x02, 0xd1, 0xd7])
         ]),
      _make_target("dns_message", fuzz_dns_message, "dns_message", "dns", [
            [0x12, 0x34, 0x81, 0x80, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
               7, 101, 120, 97, 109, 112, 108, 101, 3, 99, 111, 109, 0, 0x00, 0x01, 0x00, 0x01,
               0xc0, 0x0c, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3c, 0x00, 0x04, 93, 184, 216, 34]
         ]),
      _make_target("hpack_block", fuzz_hpack_block, "hpack_block", "hpack", [
            [0x82, 0x86, 0x84, 0x41, 0x03, 0x66, 0x6f, 0x6f]
         ]),
      _make_target("qpack_block", fuzz_qpack_block, "qpack_block", "qpack", [
            [0x00, 0x00, 0xd1, 0xd7, 0xc0]
         ]),
      _make_target("quic_packet", fuzz_quic_packet, "quic_packet", "quic", [
            [0xc0, 0x00, 0x00, 0x00, 0x01, 0x04, 1, 2, 3, 4, 0x04, 5, 6, 7, 8, 0x00, 0x04, 0, 0, 0, 0]
         ]),
      _make_target("x509_der", fuzz_x509_der, "x509_der", "x509", [
            [0x30, 0x09, 0x30, 0x04, 0x02, 0x02, 0x00, 0x01, 0x03, 0x01, 0x00]
         ]),
      _make_target("ssh_packet", fuzz_ssh_packet, "ssh_packet", "ssh", [
            "SSH-2.0-Nytrix_1.0\r\n",
            bytes_to_str([0x00, 0x00, 0x00, 0x0c, 0x04, 0x14, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
         ]),
      _make_target("ftp_reply", fuzz_ftp_reply, "ftp_reply", "ftp", [
            "220 Nytrix FTP ready\r\n",
            "250-First line\r\n250 Last line\r\n"
         ]),
      _make_target("imap_line", fuzz_imap_line, "imap_line", "imap", [
            "* OK [CAPABILITY IMAP4rev1] ready\r\n",
            "A001 OK LOGIN completed\r\n"
         ]),
      _make_target("smtp_reply", fuzz_smtp_reply, "smtp_reply", "smtp", [
            "220 smtp.example.com ESMTP\r\n",
            "250-SIZE 1024\r\n250 PIPELINING\r\n"
         ]),
      _make_target("mqtt_packet", fuzz_mqtt_packet, "mqtt_packet", "mqtt", [
            bytes_to_str([0x20, 0x02, 0x00, 0x00]),
            bytes_to_str([0x30, 0x05, 0x00, 0x01, 97, 98, 99])
         ]),
      _make_target("ws_frame", fuzz_ws_frame, "ws_frame", "ws", [
            bytes_to_str([0x81, 0x05, 0x68, 0x65, 0x6c, 0x6c, 0x6f]),
            bytes_to_str([0x88, 0x02, 0x03, 0xe8])
         ]),
      _make_target("ldap_ber", fuzz_ldap_ber, "ldap_ber", "ldap", [
            bytes_to_str([0x30, 0x0c, 0x02, 0x01, 0x01, 0x61, 0x07, 0x0a, 0x01, 0x00, 0x04, 0x00, 0x04, 0x00])
         ]),
      _make_target("gopher_menu", fuzz_gopher_menu, "gopher_menu", "gopher", [
            "0About\t/about\tgopher.example\t70\r\n1Docs\t/docs\tgopher.example\t70\r\n.\r\n"
         ]),
      _make_target("http1_response", fuzz_http1_response, "http1_response", "http1", [
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n6\r\nh\u00e9llo\r\n3\r\n\u00f6!\r\n0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nh\u00e9llo"
         ]),
      _make_target("http_location", fuzz_http_location, "http_location", "http_location", [
            "/next?x=1", "//b.example/z", "http://a.example/", "../up#frag", "?only"
         ])
   ]
}

fn net_fuzz_run_suite(int iters=64) dict {
   def targets = net_fuzz_targets()
   run_nightly(targets, {
         "domain": "net",
         "iters": iters,
         "evidence": true,
         "evidence_path": "build/fuzz/evidence/net.json",
         "seed": 0x4e455431
      })
}

#main {
   def res = net_fuzz_run_suite(32)
   assert(res.get("ok", false), "net fuzz harnesses passed with zero crashes")
   assert_eq(int(res.get("targets", 0)), 16, "all 16 net protocol harnesses covered")
   print("✓ core.os.net.fuzz.harness passed " + to_str(res.get("total_execs", 0)) + " execs across " + to_str(res.get("targets", 0)) + " targets")
}
