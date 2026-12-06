#link "ssl"

use core
use core.os.args as cli
use core.os.fs as fs
use core.os.net.h2 as h2
use core.os.net.requests (requests_request)
use core.os.net.socket as net
use core.os.path as ospath
use core.os.subprocess (run_capture)
use core.os.thread as thread
use core.os.time as time
use core.os.net.x509 (x509_pem_certificates, x509_parse_der)
use core.math.bin (bytes_to_str, str_to_bytes)
use core.os.net.err (NET_EAGAIN)
use core.str as str

extern "" {
   fn _ssl_tls_server_method() ptr as "TLS_server_method"
   fn _ssl_ctx_new(ptr method) ptr as "SSL_CTX_new"
   fn _ssl_ctx_free(ptr context) as "SSL_CTX_free"
   fn _ssl_ctx_use_certificate_file(ptr context, str path, int kind) i32 as "SSL_CTX_use_certificate_file"
   fn _ssl_ctx_use_private_key_file(ptr context, str path, int kind) i32 as "SSL_CTX_use_PrivateKey_file"
   fn _ssl_ctx_check_private_key(ptr context) i32 as "SSL_CTX_check_private_key"
   fn _ssl_ctx_set_alpn_select_cb(ptr context, ptr callback, ptr arg) as "SSL_CTX_set_alpn_select_cb"
   fn _ssl_ctx_ctrl(ptr context, int command, int value, str groups) i64 as "SSL_CTX_ctrl"
   fn _ssl_new(ptr context) ptr as "SSL_new"
   fn _ssl_set_fd(ptr ssl, int fd) i32 as "SSL_set_fd"
   fn _ssl_accept(ptr ssl) i32 as "SSL_accept"
   fn _c_ssl_read(ptr ssl, ptr buffer, int length) i32 as "SSL_read"
   fn _c_ssl_write(ptr ssl, ptr buffer, int length) i32 as "SSL_write"
   fn _ssl_shutdown(ptr ssl) i32 as "SSL_shutdown"
   fn _ssl_free(ptr ssl) as "SSL_free"
}

fn _repeat(str value, int count) str {
   if count <= 0 { return "" }
   mut builder = Builder(count * value.len)
   mut i = 0
   while i < count { builder = builder_append(builder, value) i += 1 }
   def output = builder_to_str(builder)
   builder_free(builder)
   output
}

def _SSL_FILETYPE_PEM = 1
def _H2_PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
mut _client_result = dict()

fn _h2_alpn_select(ptr _ssl, ptr out, ptr out_len, ptr protocols, u32 protocols_len, ptr _arg) i32 {
   mut pos = 0
   while pos < protocols_len {
      def size = load8(protocols, pos) & 255
      pos += 1
      if size > 0 && pos + size <= protocols_len {
         if size == 2 && load8(protocols, pos) == 104 && load8(protocols, pos + 1) == 50 {
            store64(out, protocols + pos, 0)
            store8(out_len, 2, 0)
            return 0
         }
         pos += size
      } else {
         break
      }
   }
   3
}

fn _list_slice(list values, int start, int end) list {
   if start < 0 || end < start || end > values.len { return [] }
   mut out = list(end - start)
   mut i = start
   while i < end {
      out[i - start] = int(values[i]) & 255
      i += 1
   }
   out
}

fn _list_cat(list a, list b) list {
   mut out = list(a.len + b.len)
   mut i = 0
   while i < a.len { out[i] = int(a[i]) & 255 i += 1 }
   i = 0
   while i < b.len { out[a.len + i] = int(b[i]) & 255 i += 1 }
   out
}

fn _h2_u32_bytes(int value) list {
   [(value >> 24) & 255, (value >> 16) & 255, (value >> 8) & 255, value & 255]
}

fn _u32_at(list bytes, int pos) int {
   if pos < 0 || pos + 4 > bytes.len { return -1 }
   ((int(bytes[pos]) & 255) << 24) | ((int(bytes[pos + 1]) & 255) << 16) |
      ((int(bytes[pos + 2]) & 255) << 8) | (int(bytes[pos + 3]) & 255)
}

fn _ssl_write(ptr ssl, str data) bool {
   mut offset = 0
   while offset < data.len {
      def written = (int(_c_ssl_write(ssl, data + offset, data.len - offset)) << 32) >> 32
      if written <= 0 { return false }
      offset += written
   }
   true
}

fn _ssl_write_bytes(ptr ssl, list data) bool {
   _ssl_write(ssl, bytes_to_str(data))
}

fn _ssl_read(ptr ssl) str {
   mut cleanup = [0]
   defer { if cleanup[0] { free(cleanup[0]) } }
   def buffer = malloc(32768)
   if buffer == 0 { return "" }
   cleanup[0] = buffer
   def received = (int(_c_ssl_read(ssl, buffer, 32768)) << 32) >> 32
   if received <= 0 { return "" }
   mut bytes = list(received)
   mut i = 0
   while i < received {
      bytes[i] = load8(buffer, i) & 255
      i += 1
   }
   bytes_to_str(bytes)
}

fn _next_frame(ptr ssl, list buffer) dict {
   mut pending = buffer
   while true {
      def frame = h2.h2_frame_parse(pending)
      if frame.get("ok", false) {
         return {"ok": true, "frame": frame, "buffer": _list_slice(pending, int(frame["consumed"]), pending.len)}
      }
      if int(frame.get("error", 0)) != NET_EAGAIN {
         return {"ok": false, "error": int(frame.get("error", 0)), "buffer": pending}
      }
      def chunk = _ssl_read(ssl)
      if chunk.len == 0 { return {"ok": false, "eof": true, "buffer": pending} }
      pending = _list_cat(pending, str_to_bytes(chunk))
      if pending.len > 1048576 { return {"ok": false, "error": -1, "buffer": pending} }
   }
}

fn _read_preface(ptr ssl, list buffer) dict {
   mut pending = buffer
   while pending.len < 24 {
      def chunk = _ssl_read(ssl)
      if chunk.len == 0 { return {"ok": false, "buffer": pending} }
      pending = _list_cat(pending, str_to_bytes(chunk))
   }
   if bytes_to_str(_list_slice(pending, 0, 24)) != _H2_PREFACE {
      return {"ok": false, "buffer": pending}
   }
   {"ok": true, "buffer": _list_slice(pending, 24, pending.len)}
}

fn _write_window_update(ptr ssl, int stream, int increment) bool {
   if increment <= 0 || increment > 2147483647 { return false }
   _ssl_write_bytes(ssl, h2.h2_frame_encode(8, 0, stream, _h2_u32_bytes(increment)))
}

fn _request_headers(dict decoded) dict {
   mut out = dict()
   def fields = decoded.get("fields", [])
   mut i = 0
   while i < fields.len {
      def field = fields[i]
      if field.len >= 2 { out[to_str(field[0])] = to_str(field[1]) }
      i += 1
   }
   out
}

@effects(all)
fn _receive_request(ptr ssl) dict {
   if !_ssl_write_bytes(ssl, h2.h2_settings_encode([])) {
      return {"ok": false, "error": "could not send server SETTINGS"}
   }
   mut buffer = []
   def preface = _read_preface(ssl, buffer)
   if !preface["ok"] { return {"ok": false, "error": "invalid or missing client preface"} }
   buffer = preface["buffer"]
   mut decoder = h2.hpack_state_new()
   mut headers = dict()
   mut header_block = []
   mut body = ""
   mut stream = 0
   mut complete = false
   mut server_send_window = 65535
   mut server_stream_window = 65535
   mut rounds = 0
   while !complete && rounds < 10000 {
      def next = _next_frame(ssl, buffer)
      buffer = next["buffer"]
      if !next["ok"] {
         return {"ok": false, "error": next.get("eof", false) ? "client closed before request END_STREAM" : "invalid client frame"}
      }
      def frame = next["frame"]
      def typ = int(frame["type"])
      def flags = int(frame["flags"])
      def id = int(frame["stream"])
      def payload = frame["payload"]
      if typ == 4 {
         if id != 0 { return {"ok": false, "error": "SETTINGS on nonzero stream"} }
         if (flags & 1) == 0 {
            def settings = h2.h2_settings_parse(payload)
            if !settings["ok"] { return {"ok": false, "error": "invalid client SETTINGS"} }
            if settings["settings"].has("4") {
               server_stream_window = int(settings["settings"]["4"])
            }
            if !_ssl_write_bytes(ssl, h2.h2_settings_encode([], true)) {
               return {"ok": false, "error": "could not acknowledge client SETTINGS"}
            }
         }
      } elif typ == 8 {
         def increment = _u32_at(payload, 0) & 2147483647
         if increment <= 0 { return {"ok": false, "error": "invalid WINDOW_UPDATE"} }
         if id == 0 { server_send_window += increment }
         elif id == stream || stream == 0 { server_stream_window += increment }
      } elif typ == 6 {
         if id != 0 || payload.len != 8 { return {"ok": false, "error": "invalid PING"} }
         if (flags & 1) == 0 && !_ssl_write_bytes(ssl, h2.h2_frame_encode(6, 1, 0, payload)) {
            return {"ok": false, "error": "could not acknowledge PING"}
         }
      } elif typ == 1 {
         if id <= 0 || (flags & 4) == 0 { return {"ok": false, "error": "unsupported request HEADERS framing"} }
         stream = id
         mut start = 0
         mut end = payload.len
         if (flags & 8) != 0 {
            if end == 0 { return {"ok": false, "error": "invalid padded HEADERS"} }
            def padding = int(payload[0]) & 255
            start = 1
            end -= padding
         }
         if (flags & 32) != 0 { start += 5 }
         if end < start { return {"ok": false, "error": "invalid HEADERS padding"} }
         header_block = _list_slice(payload, start, end)
         def decoded = h2.hpack_decode(decoder, header_block)
         if !decoded["ok"] { return {"ok": false, "error": "invalid request HPACK"} }
         decoder = decoded["state"]
         headers = _request_headers(decoded)
         if (flags & 1) != 0 { complete = true }
      } elif typ == 0 {
         if id <= 0 || id != stream || stream == 0 { return {"ok": false, "error": "DATA before request headers"} }
         body += bytes_to_str(payload)
         if payload.len > 0 {
            if !_write_window_update(ssl, 0, payload.len) || !_write_window_update(ssl, id, payload.len) {
               return {"ok": false, "error": "could not replenish request flow-control windows"}
            }
         }
         if (flags & 1) != 0 { complete = true }
      } elif typ == 9 {
         return {"ok": false, "error": "unexpected CONTINUATION"}
      }
      rounds += 1
   }
   if !complete { return {"ok": false, "error": "request frame limit exceeded"} }
   {"ok": true, "headers": headers, "body": body, "stream": stream,
      "send_window": server_send_window, "stream_window": server_stream_window}
}

fn _response_headers(ptr ssl, dict state, list fields, bool end_stream) dict {
   def encoded = h2.hpack_encode(state, fields)
   if !encoded.get("ok", false) { return {"ok": false, "state": state} }
   def flags = 4 | (end_stream ? 1 : 0)
   def sent = _ssl_write_bytes(ssl, h2.h2_frame_encode(1, flags, 1, encoded["block"]))
   {"ok": sent, "state": encoded["state"]}
}

fn _send_body(ptr ssl, str body, int conn_window, int stream_window) bool {
   mut offset = 0
   mut buffer = []
   mut rounds = 0
   while offset < body.len && rounds < 100000 {
      if conn_window <= 0 || stream_window <= 0 {
         def next = _next_frame(ssl, buffer)
         buffer = next["buffer"]
         if !next["ok"] { return false }
         def frame = next["frame"]
         def typ = int(frame["type"])
         def id = int(frame["stream"])
         if typ == 8 {
            def increment = _u32_at(frame["payload"], 0) & 2147483647
            if increment <= 0 { return false }
            if id == 0 { conn_window += increment }
            elif id == 1 { stream_window += increment }
         } elif typ == 3 && id == 1 {
            return false
         }
      } else {
         mut amount = body.len - offset
         if amount > 16384 { amount = 16384 }
         if amount > conn_window { amount = conn_window }
         if amount > stream_window { amount = stream_window }
         if amount <= 0 { return false }
         def last = offset + amount == body.len
         def data = str.str_slice(body, offset, offset + amount)
         if !_ssl_write_bytes(ssl, h2.h2_frame_encode(0, last ? 1 : 0, 1, str_to_bytes(data))) { return false }
         conn_window -= amount
         stream_window -= amount
         offset += amount
      }
      rounds += 1
   }
   offset == body.len
}

fn _serve_response(ptr ssl, str scenario, dict request, int body_bytes) bool {
   def stream = int(request.get("stream", 1))
   if scenario == "no-reply" { return true }
   if scenario == "reset" {
      return _ssl_write_bytes(ssl, h2.h2_frame_encode(3, 0, stream, _h2_u32_bytes(8)))
   }
   if scenario == "goaway" {
      return _ssl_write_bytes(ssl, h2.h2_frame_encode(7, 0, 0, _h2_u32_bytes(0) + _h2_u32_bytes(2)))
   }
   if scenario == "bad-compression" {
      return _ssl_write_bytes(ssl, h2.h2_frame_encode(1, 5, stream, [128]))
   }
   mut state = h2.hpack_state_new()
   if scenario == "head" {
      def head = _response_headers(ssl, state, [[":status", "200"], ["content-length", "123"]], true)
      return head["ok"]
   }
   if scenario == "bad-length" {
      def bad = _response_headers(ssl, state, [[":status", "200"], ["content-length", "6"]], false)
      if !bad["ok"] { return false }
      state = bad["state"]
      return _send_body(ssl, "hello", int(request["send_window"]), int(request["stream_window"]))
   }
   if scenario == "trailers" {
      def start = _response_headers(ssl, state, [[":status", "200"], ["content-type", "text/plain"]], false)
      if !start["ok"] { return false }
      state = start["state"]
      if !_ssl_write_bytes(ssl, h2.h2_frame_encode(0, 0, stream, str_to_bytes("hello"))) { return false }
      def trailers = h2.hpack_encode(state, [["x-finish", "yes"]])
      return trailers.get("ok", false) &&
         _ssl_write_bytes(ssl, h2.h2_frame_encode(1, 5, stream, trailers["block"]))
   }
   mut response = "hello"
   if scenario == "post" { response = "received:" + to_str(to_str(request["body"]).len) }
   elif scenario == "post-large" { response = "received:" + to_str(to_str(request["body"]).len) }
   elif scenario == "large" || scenario == "limit" {
      response = _repeat("r", body_bytes)
   }
   def headers = _response_headers(ssl, state,
      [[":status", "200"], ["content-length", to_str(response.len)], ["x-peer", "nytrix-test"]], false)
   if !headers["ok"] { return false }
   _send_body(ssl, response, int(request["send_window"]), int(request["stream_window"]))
}

@effects(all)
fn _tls_context(str cert, str key, bool retry_group) ptr {
   def context = _ssl_ctx_new(_ssl_tls_server_method())
   if context == 0 { return 0 }
   if _ssl_ctx_use_certificate_file(context, cert, _SSL_FILETYPE_PEM) != 1 ||
      _ssl_ctx_use_private_key_file(context, key, _SSL_FILETYPE_PEM) != 1 ||
      _ssl_ctx_check_private_key(context) != 1 {
      _ssl_ctx_free(context)
      return 0
   }
   _ssl_ctx_set_alpn_select_cb(context, _h2_alpn_select, 0)
   if retry_group && _ssl_ctx_ctrl(context, 92, 0, "P-256") != 1 {
      _ssl_ctx_free(context)
      return 0
   }
   context
}

@effects(all)
fn _client_call(str cert, str scenario, int port, int timeout, int post_bytes, int body_bytes) dict {
   def loaded = file_read(cert)
   if is_err(loaded) { return {"ok": false, "error": "could not read local certificate"} }
   def ders = x509_pem_certificates(unwrap(loaded))
   if ders.len != 1 { return {"ok": false, "error": "local certificate parse count"} }
   def anchor = x509_parse_der(ders.get(0))
   if !anchor.get("ok", false) { return {"ok": false, "error": "local trust anchor parse"} }

   mut host = "localhost"
   if scenario == "wrong-host" { host = "127.0.0.1" }
   mut method = "GET"
   if scenario == "head" { method = "HEAD" }
   elif scenario == "post" || scenario == "post-large" { method = "POST" }
   mut path = "/" + scenario
   if scenario == "get" { path = "/check?x=1" }
   mut any data = 0
   if scenario == "post" { data = "payload" }
   elif scenario == "post-large" { data = _repeat("z", post_bytes) }
   mut options = {"transport": "h2", "timeout_sec": timeout, "roots": [anchor]}
   if scenario == "limit" { options["max_body"] = 10 }
   def response = requests_request(method, "https://" + host + ":" + to_str(port) + path,
      data, 0, options)
   mut passed = false
   if scenario == "wrong-host" || scenario == "wrong-purpose" || scenario == "reset" ||
      scenario == "goaway" || scenario == "bad-length" || scenario == "bad-compression" ||
      scenario == "limit" || scenario == "no-reply" {
      passed = !response.get("ok", false)
      if scenario == "limit" { passed = passed && int(response.get("error_code", 0)) == 13 }
      if scenario == "no-reply" { passed = passed && int(response.get("error_code", 0)) == 3 }
   } else {
      mut expected = 5
      if scenario == "head" { expected = 0 }
      elif scenario == "large" { expected = body_bytes }
      elif scenario == "post" { expected = 10 }
      elif scenario == "post-large" { expected = ("received:" + to_str(post_bytes)).len }
      passed = response.get("ok", false) && int(response.get("status", 0)) == 200 &&
         to_str(response.get("body", "")).len == expected
      if scenario == "trailers" { passed = passed && response.get("trailers", []).len == 1 }
   }
   {"ok": passed, "response": response, "body": is_str(data) ? data : "",
      "summary": "H2_RESULT ok=" + to_str(response.get("ok", false)) +
         " status=" + to_str(response.get("status", 0)) +
         " protocol=" + to_str(response.get("protocol", "")) +
         " body_len=" + to_str(to_str(response.get("body", "")).len) +
         " code=" + to_str(response.get("error_code", 0)) +
         " stage=" + to_str(response.get("stage", ""))}
}

@effects(all)
fn _client_worker(any arg) int {
   def scenario = to_str(arg[0])
   def cert = to_str(arg[1])
   def port = int(arg[2])
   def timeout = int(arg[3])
   def post_bytes = int(arg[4])
   def body_bytes = int(arg[5])
   if scenario != "cleanup" {
      _client_result = _client_call(cert, scenario, port, timeout, post_bytes, body_bytes)
      return 0
   }
   def initial_fds = fs.list_dir("/proc/self/fd").len
   mut okay = true
   mut output = ""
   mut i = 0
   while i < 4 {
      def got = _client_call(cert, "get", port, 8, post_bytes, body_bytes)
      okay = okay && got.get("ok", false)
      output = to_str(got.get("summary", ""))
      i += 1
   }
   i = 0
   while i < 2 {
      def rejected = _client_call(cert, "wrong-host", port, 8, post_bytes, body_bytes)
      okay = okay && rejected.get("ok", false)
      i += 1
   }
   def final_fds = fs.list_dir("/proc/self/fd").len
   okay = okay && final_fds <= initial_fds + 1
   _client_result = {"ok": okay, "summary": "H2_FDS before=" + to_str(initial_fds) +
      " after=" + to_str(final_fds), "initial_fds": initial_fds, "final_fds": final_fds}
   0
}

@effects(all)
fn _tls_serve(ptr context, int fd, str scenario, int body_bytes) dict {
   if net.socket_set_timeout_ms(fd, 10000) < 0 { return {"ok": false, "error": "could not set socket timeout"} }
   def ssl = _ssl_new(context)
   if ssl == 0 { return {"ok": false, "error": "SSL_new failed"} }
   mut ssl_cleanup = [ssl]
   defer { if ssl_cleanup[0] { _ssl_free(ssl_cleanup[0]) } }
   if _ssl_set_fd(ssl, fd) != 1 { return {"ok": false, "error": "SSL_set_fd failed"} }
   if _ssl_accept(ssl) != 1 { return {"ok": false, "handshake": false, "error": "TLS handshake rejected"} }
   def request = _receive_request(ssl)
   if !request["ok"] { return {"ok": false, "handshake": true, "error": request["error"]} }
   if scenario != "no-reply" && !_serve_response(ssl, scenario, request, body_bytes) {
      return {"ok": false, "handshake": true, "request": request, "error": "could not complete HTTP/2 response"}
   }
   def drain_timeout = scenario == "no-reply" ? 3000 : 250
   if net.socket_set_timeout_ms(fd, drain_timeout) < 0 {
      return {"ok": false, "handshake": true, "request": request, "error": "could not bound TLS drain"}
   }
   mut drained = 0
   while drained < 8 {
      if _ssl_read(ssl).len == 0 { break }
      drained += 1
   }
   {"ok": true, "handshake": true, "request": request}
}

fn _file_remove_if_present(str path) {
   if fs.is_file(path) && is_err(file_remove(path)) {
      eprint("H2 test: could not remove " + path)
   }
}

fn _make_cert(str cert, str key, bool client_only) bool {
   mut args = ["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt",
      "ec_paramgen_curve:prime256v1", "-nodes", "-keyout", key, "-out", cert,
      "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
      "-addext", "basicConstraints=critical,CA:TRUE", "-days", "1"]
   if client_only { args = args.append("-addext").append("extendedKeyUsage=clientAuth") }
   def result = run_capture(args, [], nil, false)
   if int(result.get("code", 127)) != 0 {
      eprint("H2 test: openssl certificate generation failed: " + to_str(result.get("stdout", "")))
      return false
   }
   true
}

@effects(all)
fn _run_case(str cert, str key, str scenario, int timeout, int post_bytes, int body_bytes) dict {
   def listener = net.socket_bind("127.0.0.1", 0)
   if listener < 0 { return {"ok": false, "error": "could not bind loopback listener"} }
   def port = net.socket_bound_port(listener)
   if port <= 0 { net.close_socket(listener) return {"ok": false, "error": "could not select loopback port"} }
   if net.socket_set_timeout_ms(listener, 60000) < 0 {
      net.close_socket(listener)
      return {"ok": false, "error": "could not set listener timeout"}
   }
   def context = _tls_context(cert, key, scenario == "hrr")
   if context == 0 { net.close_socket(listener) return {"ok": false, "error": "could not initialize TLS server"} }
   mut context_cleanup = [context]
   defer {
      if context_cleanup[0] {
         _ssl_ctx_free(context_cleanup[0])
         context_cleanup[0] = 0
      }
      net.close_socket(listener)
   }
   _client_result = dict()
   def worker = thread.thread_spawn(_client_worker, [scenario, cert, port, timeout, post_bytes, body_bytes])
   if !worker { return {"ok": false, "error": "could not start Nytrix client thread"} }
   def fd = net.socket_accept(listener)
   if fd < 0 {
      def joined = thread.thread_join(worker)
      joined
      return {"ok": false, "error": "loopback accept failed", "client": _client_result}
   }
   def peer = _tls_serve(context, fd, scenario, body_bytes)
   net.close_socket(fd)
   def joined = thread.thread_join(worker)
   joined
   def client = _client_result
   mut peer_ok = peer.get("ok", false)
   if (scenario == "wrong-host" || scenario == "wrong-purpose") && !peer.get("handshake", false) {
      peer_ok = true
   }
   if scenario == "limit" && peer.get("handshake", false) &&
      peer.get("request", {}).get("body", "") == "" {
      peer_ok = true
   }
   {"ok": peer_ok && client.get("ok", false), "peer": peer,
      "output": client.get("summary", client.get("error", "")),
      "client_code": client.get("ok", false) ? 0 : 1, "port": port}
}

@effects(all)
fn _run_cleanup(str cert, str key, int post_bytes, int body_bytes) dict {
   def listener = net.socket_bind("127.0.0.1", 0)
   if listener < 0 { return {"ok": false, "error": "could not bind cleanup listener"} }
   def port = net.socket_bound_port(listener)
   if port <= 0 { net.close_socket(listener) return {"ok": false, "error": "could not select cleanup port"} }
   if net.socket_set_timeout_ms(listener, 60000) < 0 {
      net.close_socket(listener)
      return {"ok": false, "error": "could not set cleanup listener timeout"}
   }
   def context = _tls_context(cert, key, false)
   if context == 0 { net.close_socket(listener) return {"ok": false, "error": "could not initialize cleanup TLS"} }
   mut context_cleanup = [context]
   defer {
      if context_cleanup[0] { _ssl_ctx_free(context_cleanup[0]) }
      net.close_socket(listener)
   }
   _client_result = dict()
   def worker = thread.thread_spawn(_client_worker, ["cleanup", cert, port, 8, post_bytes, body_bytes])
   if !worker { return {"ok": false, "error": "could not start cleanup client thread"} }
   mut served = 0
   mut errors = []
   while served < 6 {
      def fd = net.socket_accept(listener)
      if fd < 0 { errors = errors.append("accept failed") break }
      def peer = _tls_serve(context, fd, "get", 90000)
      net.close_socket(fd)
      if served < 4 && !peer.get("ok", false) {
         errors = errors.append(to_str(peer.get("error", "peer failed")))
      }
      served += 1
   }
   def joined = thread.thread_join(worker)
   joined
   def client = _client_result
   {"ok": served == 6 && errors.len == 0 && client.get("ok", false),
      "output": client.get("summary", client.get("error", "")),
      "client_code": client.get("ok", false) ? 0 : 1, "served": served, "errors": errors}
}

fn _env_int(str name, int fallback, int maximum) int {
   def value = env(name)
   if !is_str(value) || value.len == 0 { return fallback }
   def parsed = str.atoi(value)
   if parsed <= 0 || parsed > maximum { return fallback }
   parsed
}

fn _cleanup_files(str folder, str cert, str key, str purpose_folder, str purpose_cert, str purpose_key) {
   _file_remove_if_present(cert)
   _file_remove_if_present(key)
   if purpose_cert.len > 0 {
      _file_remove_if_present(purpose_cert)
      _file_remove_if_present(purpose_key)
      if fs.is_dir(purpose_folder) && is_err(fs.remove_dir(purpose_folder)) {
         eprint("H2 test: could not remove " + purpose_folder)
      }
   }
   if fs.is_dir(folder) && is_err(fs.remove_dir(folder)) {
      eprint("H2 test: could not remove " + folder)
   }
}

#main {
   def argv = cli.positionals()
   if argv.len != 0 {
      eprint("usage: h2-integration.ny (requires OpenSSL CLI and libssl)")
      exit(2)
   }
   def folder = ospath.join(ospath.temp_dir(), "nytrix-h2-" + to_str(pid()) + "-" + to_str(time.ticks()))
   match fs.make_dir(folder) {
      ok(_) -> { }
      err(_) -> { eprint("H2 test: could not create temporary directory " + folder) exit(1) }
   }
   def cert = ospath.join(folder, "local.pem")
   def key = ospath.join(folder, "local-key.pem")
   mut purpose_folder = ""
   mut purpose_cert = ""
   mut purpose_key = ""
   mut cases = ["get", "hrr", "head", "post", "post-large", "trailers", "large", "limit",
      "reset", "goaway", "bad-length", "bad-compression", "wrong-host", "wrong-purpose", "no-reply", "cleanup"]
   def selected = env("NYTRIX_H2_CASE")
   if is_str(selected) && selected.len > 0 { cases = [selected] }
   def post_bytes = _env_int("NYTRIX_H2_POST_BYTES", 130000, 1048576)
   def body_bytes = _env_int("NYTRIX_H2_BODY_BYTES", 90000, 1048576)
   if !_make_cert(cert, key, false) {
      _cleanup_files(folder, cert, key, purpose_folder, purpose_cert, purpose_key)
      exit(1)
   }
   if cases.contains("wrong-purpose") {
      purpose_folder = ospath.join(folder, "client-only")
      match fs.make_dir(purpose_folder) {
         ok(_) -> { }
         err(_) -> {
            eprint("H2 test: could not create certificate directory " + purpose_folder)
            _cleanup_files(folder, cert, key, purpose_folder, purpose_cert, purpose_key)
            exit(1)
         }
      }
      purpose_cert = ospath.join(purpose_folder, "local.pem")
      purpose_key = ospath.join(purpose_folder, "local-key.pem")
      if !_make_cert(purpose_cert, purpose_key, true) {
         _cleanup_files(folder, cert, key, purpose_folder, purpose_cert, purpose_key)
         exit(1)
      }
   }
   mut passed = 0
   mut i = 0
   while i < cases.len {
      def str scenario = to_str(cases[i])
      def start = time.monotonic_ns()
      mut result = dict()
      if scenario == "cleanup" {
         result = _run_cleanup(cert, key, post_bytes, body_bytes)
      } else {
         def case_cert = scenario == "wrong-purpose" ? purpose_cert : cert
         def case_key = scenario == "wrong-purpose" ? purpose_key : key
         mut timeout = 5
         if scenario == "no-reply" { timeout = 2 }
         elif (scenario == "large" && body_bytes > 262144) ||
            (scenario == "post-large" && post_bytes > 262144) { timeout = 20 }
         elif scenario == "post-large" { timeout = 15 }
         result = _run_case(case_cert, case_key, scenario, timeout, post_bytes, body_bytes)
      }
      def elapsed = (time.monotonic_ns() - start) / 1000000
      def output = to_str(result.get("output", ""))
      if !result.get("ok", false) || int(result.get("client_code", result.get("status", 0))) != 0 {
         eprint("FAIL " + scenario + ": " + to_str(result.get("error", result.get("peer", {}))) +
            " output=" + str.str_slice(output, output.len > 1200 ? output.len - 1200 : 0, output.len))
         _cleanup_files(folder, cert, key, purpose_folder, purpose_cert, purpose_key)
         exit(1)
      }
      if scenario == "post" && result.get("peer", {}).get("request", {}).get("body", "") != "payload" {
         eprint("FAIL post: received body=" + to_str(result["peer"]["request"]["body"]))
         _cleanup_files(folder, cert, key, purpose_folder, purpose_cert, purpose_key)
         exit(1)
      }
      if scenario == "post-large" && result.get("peer", {}).get("request", {}).get("body", "").len != post_bytes {
         eprint("FAIL post-large: received " +
            to_str(result.get("peer", {}).get("request", {}).get("body", "").len) + " bytes")
         _cleanup_files(folder, cert, key, purpose_folder, purpose_cert, purpose_key)
         exit(1)
      }
      if scenario == "get" && result.get("peer", {}).get("request", {}).get("headers", {}).get(":path", "") != "/check?x=1" {
         eprint("FAIL get: target=" + to_str(result.get("peer", {}).get("request", {}).get("headers", {})))
         _cleanup_files(folder, cert, key, purpose_folder, purpose_cert, purpose_key)
         exit(1)
      }
      print("PASS " + scenario + ": elapsed=" + to_str(elapsed) + "ms " +
         str.str_slice(output, output.len > 180 ? output.len - 180 : 0, output.len))
      passed += 1
      i += 1
   }
   print("Native HTTP/2 controlled TLS/ALPN: " + to_str(passed) + "/" + to_str(cases.len) + " passed")
   _cleanup_files(folder, cert, key, purpose_folder, purpose_cert, purpose_key)
}
