;; Pure Nytrix Grammar-Aware Network Fuzzing Harnesses (Phase 3).
;; Exercises 18 grammar targets plus the adjacent HTTP request, URI, query,
;; POP3, TFTP, DICT, and SFTP parsers under native mutation and corpus
;; persistence via core.comp.fuzz.kernel + core.comp.fuzz.grammar.
module core.os.net.fuzz.harness(
   fuzz_tls13_record, fuzz_h2_frame, fuzz_h3_frame, fuzz_dns_message,
   fuzz_hpack_block, fuzz_qpack_block, fuzz_quic_packet, fuzz_x509_der,
   fuzz_ssh_packet, fuzz_ftp_reply, fuzz_imap_line, fuzz_smtp_reply,
   fuzz_mqtt_packet, fuzz_ws_frame, fuzz_ldap_ber, fuzz_gopher_menu,
   net_fuzz_targets, net_fuzz_run_suite
)

use core
use core.math.bin (bytes_to_str)
use core.comp.fuzz.kernel (fuzz_target, corpus_dir, run_nightly, run_pr, emit_evidence, fnv1a64)
use core.comp.fuzz.grammar (mutate_grammar, supported_grammars)
use core.os.net.tls13 (tls13_new_session, tls13_feed_bytes, tls13_parse_server_hello,
   tls13_parse_client_hello, tls13_parse_encrypted_extensions, tls13_parse_certificate,
   tls13_parse_certificate_verify, tls13_parse_finished, tls13_handshake_message)
use core.os.net.h2 (h2_connection_new, h2_feed, h2_frame_parse, h2_settings_parse, hpack_state_new, hpack_decode)
use core.os.net.h2server (h2server_new, h2server_feed)
use core.os.net.h3 (h3_response_new, h3_response_feed, h3_parse_frame, h3_settings_parse,
   h3_qpack_decode_headers)
use core.os.net.dns (dns_parse_reply)
use core.os.net.qpack (qpack_state_new, qpack_decode_field_section, qpack_huffman_decode,
   qpack_string_decode, qpack_apply_encoder_stream, qpack_apply_decoder_stream)
use core.os.net.quic (quic_parse_long_header, quic_crypto_frame_parse, quic_crypto_frames_parse,
   quic_stream_frame_parse, quic_ack_parse, quic_varint_decode, quic_varint_decode_bytes,
   quic_parse_header, quic_transport_parameters_parse, quic_datagram_split,
   quic_retry_validate, quic_retry_packet, quic_retry_token_issue,
   quic_retry_token_validate)
use core.os.net.x509 (x509_der_tlv, x509_parse_der, x509_pem_certificates,
   x509_verify_chain_with_roots)
use core.os.net.x509_crl (x509_crl_parse_der, x509_crl_parse_pem)
use core.os.net.ssh (ssh_parse_identification, ssh_parse_packet, ssh_parse_kexinit)
use core.os.net.ftp (ftp_parse_reply)
use core.os.net.imap (imap_parse_line)
use core.os.net.smtp (smtp_parse_reply)
use core.os.net.mqtt (mqtt_parse_packet)
use core.os.net.ws (ws_parse_frame, ws_new_decoder, ws_accept_frame)
use core.os.net.ldap (ldap_parse_message, ldap_parse_result, ldap_parse_search_entry)
use core.os.net.gopher (gopher_parse_menu)
use core.os.net.h1 (h1_response_new, h1_response_feed, h1_parse_response_head,
   h1_chunked_new, h1_chunked_feed)
use core.os.net.client (net_http_resolve_location, net_http_redirect_step)
use core.os.net.http (http_parse_url_ex, http_parse_response, http_parse_query)
use core.os.net.uri (uri_parse)
use core.os.net.server (parse_request)
use core.os.net.pop3 (pop3_parse_status)
use core.os.net.tftp (tftp_parse_packet)
use core.os.net.dict (dict_parse_reply)
use core.os.net.sftp (sftp_parse_packet, sftp_parse_status, sftp_parse_handle, sftp_parse_data)
use core.os.net.socket (ipv4_parse, ipv6_parse)
use core.math.public_key.ecc.ecdsa (ecdsa_parse_der_signature, ecdsa_sec1_decode_point)
use core.str (_substr, lower)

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
   ;; Exercise the stateful handshake reassembler at a deterministic split
   ;; boundary as well as with the original whole-buffer input.
   def split_at=b.len/2
   mut first_chunk=[]
   mut second_chunk=[]
   mut chunk_i=0
   while chunk_i<b.len {
      if chunk_i<split_at { first_chunk=first_chunk.append(int(b[chunk_i])&255) }
      else { second_chunk=second_chunk.append(int(b[chunk_i])&255) }
      chunk_i+=1
   }
   def split_first=tls13_feed_bytes(tls13_new_session(),first_chunk)
   def split_second=tls13_feed_bytes(split_first.get("session",tls13_new_session()),second_chunk)
   def r2 = tls13_parse_server_hello(b)
   def r3 = tls13_handshake_message(b)
   def r4 = tls13_parse_client_hello(b)
   def r5 = tls13_parse_encrypted_extensions(b)
   def r6 = tls13_parse_certificate(b)
   def r7 = tls13_parse_certificate_verify(b)
   def r8 = tls13_parse_finished(b, 0x1301)
   def valid = is_dict(r1) && is_dict(split_first) && is_dict(split_second) &&
   is_dict(r2) && is_dict(r3) && is_dict(r4) &&
   is_dict(r5) && is_dict(r6) && is_dict(r7) && is_dict(r8)
   {"ok": valid, "signature": valid ? "" : "tls-parser-result-type",
      "edge": _edge_mix(b, r1, r2) ^ _edge_mix(first_chunk, split_first, split_second) ^
      _edge_mix(b, r3, r4) ^ _edge_mix(b, r5, r6) ^ _edge_mix(b, r7, r8)}
}

@fuzz_target(grammar="h2_frame", corpus="h2")
fn fuzz_h2_frame(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = h2_feed(h2_connection_new(), b)
   def split_at=b.len/2
   mut first_chunk=[]
   mut second_chunk=[]
   mut chunk_i=0
   while chunk_i<b.len {
      if chunk_i<split_at { first_chunk=first_chunk.append(int(b[chunk_i])&255) }
      else { second_chunk=second_chunk.append(int(b[chunk_i])&255) }
      chunk_i+=1
   }
   def split_first=h2_feed(h2_connection_new(),first_chunk)
   def split_second=h2_feed(split_first.get("conn",h2_connection_new()),second_chunk)
   def server_first=h2server_feed(h2server_new(),first_chunk)
   def server_second=h2server_feed(server_first.get("state",h2server_new()),second_chunk)
   def server_all=h2server_feed(h2server_new(),b)
   def r2 = h2_frame_parse(b, 0, 16384)
   def r3 = h2_settings_parse(b)
   {"ok": is_dict(r1) && is_dict(split_first) && is_dict(split_second) && is_dict(r2) && is_dict(r3) &&
      is_dict(server_first)&&is_dict(server_second)&&is_dict(server_all), "signature": "",
      "edge": _edge_mix(b, r1, r2) ^ _edge_mix(first_chunk, split_first, split_second) ^
      _edge_mix(b, r3, server_all) ^ _edge_mix(first_chunk, server_first, server_second)}
}

@fuzz_target(grammar="h3_frame", corpus="h3")
fn fuzz_h3_frame(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = h3_response_feed(h3_response_new(), s, false)
   def r2 = h3_parse_frame(s, 0, 65536)
   _ = h3_settings_parse(s)
   def b=_as_bytes(input_data)
   def split_at=b.len/2
   mut first_chunk=[]
   mut second_chunk=[]
   mut chunk_i=0
   while chunk_i<b.len {
      if chunk_i<split_at { first_chunk=first_chunk.append(int(b[chunk_i])&255) }
      else { second_chunk=second_chunk.append(int(b[chunk_i])&255) }
      chunk_i+=1
   }
   def split_first=h3_response_feed(h3_response_new(),bytes_to_str(first_chunk),false)
   def split_second=h3_response_feed(split_first.get("state",h3_response_new()),bytes_to_str(second_chunk),false)
   {"ok": is_dict(r1) && is_dict(r2) && is_dict(split_first) && is_dict(split_second),
      "signature": "", "edge": _edge_mix(s, r1, r2) ^
      _edge_mix(first_chunk, split_first, split_second)}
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
   def r3 = qpack_string_decode(b, 0, 4096)
   def r4 = qpack_apply_encoder_stream(qpack_state_new(4096), b)
   def r5 = qpack_apply_decoder_stream(qpack_state_new(4096), b)
   def r6 = h3_qpack_decode_headers(bytes_to_str(b), 65536)
   {"ok": is_dict(r1) && is_dict(r2) && is_dict(r3) && is_dict(r4) && is_dict(r5) && is_dict(r6),
      "signature": "", "edge": _edge_mix(b, r1, r2) ^ _edge_mix(b, r3, r4) ^ _edge_mix(b, r5, r6)}
}

@fuzz_target(grammar="quic_packet", corpus="quic")
fn fuzz_quic_packet(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = quic_parse_long_header(b)
   def r2 = quic_crypto_frame_parse(b, 0)
   def r3 = quic_stream_frame_parse(b, 0)
   def r4 = quic_crypto_frames_parse(b)
   def r5 = quic_ack_parse(b)
   def r6 = quic_varint_decode_bytes(b, 0)
   def r7 = quic_varint_decode(bytes_to_str(b), 0)
   def r8 = quic_parse_header(bytes_to_str(b))
   def r9 = quic_transport_parameters_parse(b, [1, 2, 3, 4], [1, 2, 3, 4])
   def r10 = quic_datagram_split(b)
   def r11 = quic_retry_validate([1, 2, 3, 4], b)
   def r12 = quic_retry_token_validate([0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,
         16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31], b, "192.0.2.1", 443, 1800000000)
   {"ok": is_dict(r1) && is_dict(r2) && is_dict(r3) && is_dict(r4) && is_dict(r5) &&
      is_dict(r6) && is_dict(r7) && is_dict(r8) && is_dict(r9) && is_dict(r10) &&
      is_dict(r11) && is_dict(r12), "signature": "",
      "edge": _edge_mix(b, r1, r2) ^ _edge_mix(b, r3, r4) ^ _edge_mix(b, r5, r6) ^
      _edge_mix(b, r7, r8) ^ _edge_mix(b, r9, r10) ^ _edge_mix(b, r11, r12)}
}

@fuzz_target(grammar="x509_der", corpus="x509")
fn fuzz_x509_der(any input_data) dict {
   def b = _as_bytes(input_data)
   def r1 = x509_parse_der(b)
   def r2 = x509_der_tlv(b, 0, b.len)
   def r3 = x509_pem_certificates(bytes_to_str(b))
   def crl_der=x509_crl_parse_der(b)
   def crl_pem=x509_crl_parse_pem(bytes_to_str(b))
   ;; Feed the untrusted byte stream directly to the bounded ECDSA signature
   ;; parser; valid certificate structure is not required for this entry point.
   def signature=ecdsa_parse_der_signature(b)
   def point=ecdsa_sec1_decode_point(b,"p521")
   def r4 = r1.get("ok",false) ?
   x509_verify_chain_with_roots([r1], [r1], "localhost", 1800000000, "tls_server") : {"ok":false}
   {"ok": is_dict(r1) && is_dict(r2) && is_list(r3) && is_dict(crl_der) && is_list(crl_pem) && is_dict(r4), "signature": "",
      "edge": _edge_mix(b, r1, r2) ^ _edge_mix(b, r3, r4) ^ _edge_mix(b, crl_der, {"ok":crl_pem.len>0}) ^ (signature.len*4099) ^ (point.len*65537)}
}

@fuzz_target(grammar="ssh_packet", corpus="ssh")
fn fuzz_ssh_packet(any input_data) dict {
   def s = _as_str(input_data)
   def r1 = ssh_parse_identification(s)
   def r2 = ssh_parse_packet(s, 8)
   def r3 = ssh_parse_kexinit(s)
   ;; SFTP replies travel inside SSH channels but have their own untrusted
   ;; framing and status/handle/data decoders. Feed all four parsers the same
   ;; mutation stream and seed each successful reply shape below.
   def r4 = sftp_parse_packet(s)
   def r5 = sftp_parse_status(r4)
   def r6 = sftp_parse_handle(r4)
   def r7 = sftp_parse_data(r4)
   {"ok": is_dict(r1) && is_dict(r2) && is_dict(r3) && is_dict(r4) &&
      is_dict(r5) && is_dict(r6) && is_dict(r7), "signature": "",
      "edge": _edge_mix(s, r1, r2) ^ _edge_mix(s, r3, r4) ^ _edge_mix(s, r5, r6) ^ _edge_mix(s, r7, {})}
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
   def r2 = ldap_parse_result(r1)
   def r3 = ldap_parse_search_entry(r1)
   {"ok": is_dict(r1) && is_dict(r2) && is_dict(r3), "signature": "",
      "edge": _edge_mix(s, r1, r2) ^ _edge_mix(s, r3, {})}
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
   def head = h1_parse_response_head(s)
   def chunked = h1_chunked_feed(h1_chunked_new(65536), s, true)
   def a = s.len / 3
   def b = (s.len * 2) / 3
   mut st = h1_response_feed(h1_response_new("GET", 8192, 65536), _substr(s, 0, a), false)
   st = h1_response_feed(st, _substr(s, a, b), false)
   st = h1_response_feed(st, _substr(s, b, s.len), true)
   def same = bool(whole.get("ok", false)) == bool(st.get("ok", false)) &&
   (!whole.get("ok", false) || to_str(whole.get("body", "")) == to_str(st.get("body", "")))
   ;; Feed the same hostile bytes through adjacent request/URI and response
   ;; parsers. This keeps every HTTP entry point on the untrusted-byte corpus.
   def url = http_parse_url_ex(s)
   def response = http_parse_response(s, "GET")
   def query = http_parse_query(s)
   def uri = uri_parse(s)
   def request = parse_request(s)
   def pop3 = pop3_parse_status(s)
   def tftp = tftp_parse_packet(s)
   def dict_reply = dict_parse_reply(s)
   def sftp = sftp_parse_packet(s)
   def parsers_ok = is_dict(url) && is_dict(response) && is_dict(query) && is_dict(uri) &&
   is_dict(request) && is_dict(pop3) && is_dict(tftp) && is_dict(dict_reply) && is_dict(sftp)
   def h1_parsers_ok = is_dict(head) && is_dict(chunked)
   {"ok": same && parsers_ok && h1_parsers_ok,
      "signature": same && parsers_ok && h1_parsers_ok ? "" : "http-parser-invariant",
      "edge": _edge_mix(s, whole, st) ^ _edge_mix(s, head, chunked)}
}

@fuzz_target(grammar="http_location", corpus="http_location")
fn fuzz_http_location(any input_data) dict {
   ;; Redirect invariants: only http(s) results, no silent https -> http
   ;; downgrade, and no credentials carried to a different origin.
   def loc = _as_str(input_data)
   def base = "https://a.example/x/y?q=1"
   def creds = [["Authorization", "Basic eA=="], ["Cookie", "s=1"], ["X-Keep", "1"]]
   _ = net_http_resolve_location(base, loc)
   def step = net_http_redirect_step(base, "POST", "body", creds, 302, loc, {})
   ;; Host and URL input also reaches the standalone address parsers.
   def ip4 = ipv4_parse(loc)
   def ip6 = ipv6_parse(loc)
   def addr4 = {"ok":is_int(ip4),"error":ip4}
   def addr6 = {"ok":is_list(ip6),"error":ip6.len}
   mut sound = true
   if step.get("ok", false) {
      def u = http_parse_url_ex(to_str(step.get("url", "")))
      sound = lower(to_str(u.get("scheme", ""))) == "https"
      def same = lower(to_str(u.get("host", ""))) == "a.example" && int(u.get("port", 0)) == 443
      ;; 302 after POST becomes GET and drops the body; credentials (2 of the
      ;; 3 headers) survive only on the same origin.
      if sound && !same { sound = step.get("headers", []).len == 1 }
   }
   {"ok": sound && is_int(ip4) && is_list(ip6), "signature": sound ? "" : "redirect-invariant",
      "edge": _edge_mix(loc, step) ^ _edge_mix(loc, addr4, addr6)}
}

fn net_fuzz_targets() list<dict> {
   def x509_crl_pem_seed=unwrap(file_read("etc/assets/dict/corpus/net/x509_crl.pem"))
   def x509_crl_der_seed=unwrap(file_read("etc/assets/dict/corpus/net/x509_crl.bin"))
   def quic_retry_odcid=[1,2,3,4]
   mut quic_retry_seed=quic_retry_packet([1,2,3],[4,5,6],[9,8,7],quic_retry_odcid)
   mut quic_bad_retry_seed=clone(quic_retry_seed)
   if quic_bad_retry_seed.len>0 {
      quic_bad_retry_seed[quic_bad_retry_seed.len-1]=int(quic_bad_retry_seed[quic_bad_retry_seed.len-1])^1
   }
   def quic_fuzz_token_key=[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,
      16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31]
   def quic_token_seed=quic_retry_token_issue(quic_fuzz_token_key,"192.0.2.1",443,
      quic_retry_odcid,1800000000)
   mut quic_bad_token_seed=clone(quic_token_seed)
   mut quic_short_token_seed=[]
   mut quic_seed_index=0
   while quic_seed_index<quic_token_seed.len {
      def b=int(quic_token_seed.get(quic_seed_index,0))&255
      if quic_seed_index<quic_token_seed.len-1 { quic_short_token_seed=quic_short_token_seed.append(b) }
      else { quic_bad_token_seed[quic_seed_index]=b^1 }
      quic_seed_index+=1
   }
   [
      _make_target("tls13_record", fuzz_tls13_record, "tls13_record", "tls13", [
            [0x16, 0x03, 0x03, 0x00, 0x05, 0x02, 0x00, 0x00, 0x01, 0x00],
            [0x17, 0x03, 0x03, 0x00, 0x02, 0x00, 0x00]
         ]),
      _make_target("h2_frame", fuzz_h2_frame, "h2_frame", "h2", [
            [80,82,73,32,42,32,72,84,84,80,47,50,46,48,13,10,13,10,83,77,13,10,13,10,
               0,0,0,4,0,0,0,0,0],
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
            [0xc0, 0x00, 0x00, 0x00, 0x01, 0x04, 1, 2, 3, 4, 0x04, 5, 6, 7, 8, 0x00, 0x04, 0, 0, 0, 0],
            quic_retry_seed, quic_bad_retry_seed, quic_token_seed,
            quic_short_token_seed, quic_bad_token_seed
         ]),
      _make_target("x509_der", fuzz_x509_der, "x509_der", "x509", [
            [0x30, 0x09, 0x30, 0x04, 0x02, 0x02, 0x00, 0x01, 0x03, 0x01, 0x00],
            "308201243081d7a003020102020101300506032b657030143112301006035504030c096c6f63616c686f7374301e170d3230303130313030303030305a170d3430303130313030303030305a30143112301006035504030c096c6f63616c686f7374302a300506032b6570032100d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511aa34e304c30140603551d11040d300b82096c6f63616c686f7374300f0603551d130101ff040530030101ff300e0603551d0f0101ff04040302018630130603551d25040c300a06082b06010505070301300506032b65700341006057b9fe013b52c43d7f2e34fc28131b6330a6c96b1002c191f89421c9d7796f76706f9d4ba127da9032d9fd0df5499c05d20aa62e2b41118bbaba2d9ca01303".unhex(),
            x509_crl_pem_seed,
            x509_crl_der_seed
         ]),
      _make_target("ssh_packet", fuzz_ssh_packet, "ssh_packet", "ssh", [
            "SSH-2.0-Nytrix_1.0\r\n",
            bytes_to_str([0x00, 0x00, 0x00, 0x0c, 0x04, 0x14, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
            bytes_to_str([0, 0, 0, 17, 101, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
            bytes_to_str([0, 0, 0, 10, 102, 0, 0, 0, 1, 0, 0, 0, 1, 65]),
            bytes_to_str([0, 0, 0, 12, 103, 0, 0, 0, 1, 0, 0, 0, 3, 65, 66, 67])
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
            "HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\nh\u00e9llo",
            "GET /safe?q=1 HTTP/1.1\r\nHost: example.test\r\n\r\n",
            "https://example.test/a?b=c#d",
            "+OK mailbox ready\r\n",
            "220 dict.example.test dictd ready\r\n",
            bytes_to_str([0, 1, 0, 1, 0, 4, 97, 98, 99, 100]),
            bytes_to_str([0, 0, 0, 5, 1, 0, 0, 0, 1])
         ]),
      _make_target("http_location", fuzz_http_location, "http_location", "http_location", [
            "/next?x=1", "//b.example/z", "http://a.example/", "../up#frag", "?only",
            "127.0.0.1", "2001:db8::1", "2001:db8::g", "256.0.0.1",
            "https://a.example/%", "https://a.example/%G0", "https://a.example/%2F"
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
   assert_eq(int(res.get("targets", 0)), 18, "all 18 net protocol harnesses covered")
   print("✓ core.os.net.fuzz.harness passed " + to_str(res.get("total_execs", 0)) + " execs across " + to_str(res.get("targets", 0)) + " targets")
}
