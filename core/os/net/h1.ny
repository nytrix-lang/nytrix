;; Keywords: net http http1 framing chunked keep-alive pipeline
;; Strict HTTP/1.1 response framing and incremental Transfer-Encoding decoder.
;; Feed bounded fragments; keep body framing and pipelining state independent of
;; sockets so truncation, malformed headers, and persistent responses are testable.
;; References:
;; - core.os.net
;; - RFC 9110
;; - RFC 9112
module core.os.net.h1(h1_parse_response_head, h1_chunked_new, h1_chunked_feed,
   h1_response_new, h1_response_feed, h1_pipeline_enqueue, h1_pipeline_pending,
   h1_pipeline_pop, h1_keep_alive)
use core
use core.str (_substr)
use core.os.net.text (net_is_tchar)
use core.str (lower, strip, find, upper, split)
use core.dict as _d
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EOVERFLOW, NET_EAGAIN)

def H1_MAX_HEADER = 65536
def H1_MAX_LINE = 8192
def H1_MAX_BODY = 67108864

fn _h1_sub(str s, int a, int b) str { _substr(s, a, b) }

fn _h1_crlf(str s, int start) int {
   mut i = start
   while i + 1 < s.len {
      if load8(s, i) == 13 && load8(s, i + 1) == 10 { return i }
      if load8(s, i) == 13 && i + 1 < s.len { return -1 }
      if load8(s, i) == 10 { return -1 }
      i += 1
   }
   if start < s.len && load8(s, s.len - 1) == 10 { return -1 }
   -2
}

fn _h1_trim_ows(str s) str {
   mut a = 0
   mut b = s.len
   while a < b && (load8(s, a) == 32 || load8(s, a) == 9) { a += 1 }
   while b > a && (load8(s, b - 1) == 32 || load8(s, b - 1) == 9) { b -= 1 }
   _h1_sub(s, a, b)
}

fn _h1_head_fail(int code, str why) dict {
   {"ok": false, "error": code, "message": why, "protocol": "", "status": 0,
      "reason": "", "headers": _d.dict(16), "consumed": 0, "remainder": ""}
}

fn h1_parse_response_head(str raw) dict {
   "Parse one strict HTTP response head, including CRLFCRLF; leaves following bytes untouched."
   mut end = -1
   mut i = 0
   ;; Scan at most one header block: bytes after CRLFCRLF are body.
   def scan = raw.len > H1_MAX_HEADER + 4 ? H1_MAX_HEADER + 4 : raw.len
   while i < scan {
      if i + 3 < raw.len && load8(raw, i) == 13 && load8(raw, i + 1) == 10 &&
      load8(raw, i + 2) == 13 && load8(raw, i + 3) == 10 { end = i + 4 break }
      if load8(raw, i) == 10 && (i == 0 || load8(raw, i - 1) != 13) {
         return _h1_head_fail(NET_EPROTO, "bare LF in headers")
      }
      i += 1
   }
   if end < 0 {
      if raw.len > H1_MAX_HEADER { return _h1_head_fail(NET_EOVERFLOW, "header block too large") }
      return _h1_head_fail(NET_EAGAIN, "incomplete response head")
   }
   if end > H1_MAX_HEADER { return _h1_head_fail(NET_EOVERFLOW, "header block too large") }
   def head = _h1_sub(raw, 0, end - 2)
   def first_end = _h1_crlf(head, 0)
   if first_end <= 0 || first_end > H1_MAX_LINE { return _h1_head_fail(NET_EPROTO, "bad status line") }
   def line = _h1_sub(head, 0, first_end)
   if line.len < 13 { return _h1_head_fail(NET_EPROTO, "short status line") }
   def proto = _h1_sub(line, 0, 8)
   if proto != "HTTP/1.0" && proto != "HTTP/1.1" { return _h1_head_fail(NET_EPROTO, "unsupported HTTP version") }
   if load8(line, 8) != 32 || load8(line, 12) != 32 { return _h1_head_fail(NET_EPROTO, "malformed status line") }
   mut status = 0
   mut j = 9
   while j < 12 {
      def c = load8(line, j)
      if c < 48 || c > 57 { return _h1_head_fail(NET_EPROTO, "invalid status code") }
      status = status * 10 + c - 48
      j += 1
   }
   if status < 100 || status > 599 { return _h1_head_fail(NET_EPROTO, "status out of range") }
   def reason = _h1_sub(line, 13, line.len)
   j=0
   while j<reason.len {
      def c=load8(reason,j)&255
      if (c<32&&c!=9)||c==127 { return _h1_head_fail(NET_EPROTO,"invalid reason phrase") }
      j+=1
   }
   mut headers = _d.dict(16)
   mut pos = first_end + 2
   mut count = 0
   while pos < head.len {
      def eol = _h1_crlf(head, pos)
      if eol < 0 || eol - pos > H1_MAX_LINE { return _h1_head_fail(NET_EPROTO, "malformed header line") }
      if eol == pos { break }
      if load8(head, pos) == 32 || load8(head, pos) == 9 { return _h1_head_fail(NET_EPROTO, "obsolete folded header") }
      def colon = find(_h1_sub(head, pos, eol), ":")
      if colon <= 0 { return _h1_head_fail(NET_EPROTO, "header missing colon") }
      def name0 = _h1_sub(head, pos, pos + colon)
      mut k = 0
      while k < name0.len {
         if !net_is_tchar(load8(name0, k)) { return _h1_head_fail(NET_EPROTO, "invalid header name") }
         k += 1
      }
      def name = lower(name0)
      def value = _h1_trim_ows(_h1_sub(head, pos + colon + 1, eol))
      k = 0
      while k < value.len {
         def c = load8(value, k)
         if (c < 32 && c != 9) || c == 127 { return _h1_head_fail(NET_EPROTO, "control byte in header value") }
         k += 1
      }
      if headers.has(name) {
         def old = to_str(headers.get(name, ""))
         if name == "content-length" && old != value { return _h1_head_fail(NET_EPROTO, "conflicting content-length") }
         if name == "content-length" { return _h1_head_fail(NET_EPROTO, "duplicate content-length") }
         if name == "transfer-encoding" { return _h1_head_fail(NET_EPROTO, "duplicate transfer-encoding") }
         headers = headers.set(name, old + (name == "set-cookie" ? "\n" : ", ") + value)
      } else { headers = headers.set(name, value) }
      count += 1
      if count > 256 { return _h1_head_fail(NET_EOVERFLOW, "too many headers") }
      pos = eol + 2
   }
   if headers.has("transfer-encoding") && headers.has("content-length") {
      return _h1_head_fail(NET_EPROTO, "transfer-encoding with content-length")
   }
   {"ok": true, "error": NET_OK, "message": "", "protocol": proto, "status": status,
      "reason": reason, "headers": headers, "consumed": end,
      "remainder": _h1_sub(raw, end, raw.len)}
}

fn _h1_chunk_fail(dict s, int code, str why) dict {
   s = s.set("ok", false).set("done", false).set("error", code).set("message", why)
   s.set("buffer", "")
}

fn h1_chunked_new(int max_body=H1_MAX_BODY) dict {
   "Create an incremental chunked body decoder."
   if max_body<0 || max_body>H1_MAX_BODY {
      return {"ok":false,"done":false,"error":NET_EINVAL,"message":"body limit out of range",
         "state":"failed","buffer":"","remaining":0,"total":0,"max_body":max_body,
         "trailers":_d.dict(1)}
   }
   {"ok": true, "done": false, "error": NET_OK, "message": "", "state": "size",
      "buffer": "", "remaining": 0, "total": 0, "max_body": max_body,
      "trailers": _d.dict(8)}
}

fn _h1_parse_chunk_size(str line) int {
   def semi = find(line, ";")
   def digits = _h1_trim_ows(semi < 0 ? line : _h1_sub(line, 0, semi))
   if digits.len == 0 || digits.len > 16 { return -1 }
   mut n = 0
   mut i = 0
   while i < digits.len {
      def c = load8(digits, i)
      mut v = -1
      if c >= 48 && c <= 57 { v = c - 48 }
      elif c >= 65 && c <= 70 { v = c - 55 }
      elif c >= 97 && c <= 102 { v = c - 87 }
      if v < 0 || n > (2147483647 - v) / 16 { return -1 }
      n = n * 16 + v
      i += 1
   }
   if semi >= 0 {
      def ext = _h1_sub(line, semi + 1, line.len)
      i = 0
      while i < ext.len {
         def c = load8(ext, i)
         if c < 32 || c == 127 { return -1 }
         i += 1
      }
   }
   n
}

fn h1_chunked_feed(dict decoder, str data, bool eof=false) dict {
   "Feed arbitrary body fragments; returns only newly decoded data. NET_EPROTO on malformed/truncated framing."
   if !decoder.get("ok", false) || decoder.get("done", false) { return decoder.set("output", "") }
   def old_buffer=to_str(decoder.get("buffer", ""))
   if old_buffer.len+data.len>max(int(decoder.get("max_body",H1_MAX_BODY))+H1_MAX_LINE,H1_MAX_HEADER) {
      return _h1_chunk_fail(decoder,NET_EOVERFLOW,"chunk input buffer too large").set("output","")
   }
   mut buf = old_buffer + data
   mut state = to_str(decoder.get("state", "size"))
   mut remaining = int(decoder.get("remaining", 0))
   mut total = int(decoder.get("total", 0))
   def max_body = int(decoder.get("max_body", H1_MAX_BODY))
   mut trailers = decoder.get("trailers", _d.dict(8))
   mut output = ""
   mut finished = false
   while !finished {
      if state == "size" || state == "trailer" {
         def eol = _h1_crlf(buf, 0)
         if eol == -2 { break }
         if eol < 0 || eol > H1_MAX_LINE { return _h1_chunk_fail(decoder, NET_EPROTO, "malformed chunk line").set("output", "") }
         def line = _h1_sub(buf, 0, eol)
         buf = _h1_sub(buf, eol + 2, buf.len)
         if state == "size" {
            def size = _h1_parse_chunk_size(line)
            if size < 0 { return _h1_chunk_fail(decoder, NET_EPROTO, "invalid or overflowing chunk size").set("output", "") }
            if size == 0 { state = "trailer" }
            else {
               if size > max_body - total { return _h1_chunk_fail(decoder, NET_EOVERFLOW, "chunk body too large").set("output", "") }
               remaining = size
               state = "data"
            }
         } else {
            if line.len == 0 { state = "done" finished = true }
            else {
               if load8(line, 0) == 32 || load8(line, 0) == 9 { return _h1_chunk_fail(decoder, NET_EPROTO, "folded trailer").set("output", "") }
               def colon = find(line, ":")
               if colon <= 0 { return _h1_chunk_fail(decoder, NET_EPROTO, "invalid trailer").set("output", "") }
               def name = lower(_h1_sub(line, 0, colon))
               mut k = 0
               while k < name.len { if !net_is_tchar(load8(name, k)) { return _h1_chunk_fail(decoder, NET_EPROTO, "invalid trailer name").set("output", "") } k += 1 }
               if name == "content-length" || name == "transfer-encoding" || name == "host" {
                  return _h1_chunk_fail(decoder, NET_EPROTO, "forbidden framing trailer").set("output", "")
               }
               def tval = _h1_trim_ows(_h1_sub(line, colon + 1, line.len))
               k = 0
               while k < tval.len {
                  def tc = load8(tval, k) & 255
                  if (tc < 32 && tc != 9) || tc == 127 { return _h1_chunk_fail(decoder, NET_EPROTO, "control byte in trailer").set("output", "") }
                  k += 1
               }
               trailers = trailers.set(name, tval)
               if trailers.len > 64 { return _h1_chunk_fail(decoder, NET_EOVERFLOW, "too many trailers").set("output", "") }
            }
         }
      } elif state == "data" {
         if buf.len < remaining { break }
         output = output + _h1_sub(buf, 0, remaining)
         total += remaining
         buf = _h1_sub(buf, remaining, buf.len)
         remaining = 0
         state = "data_crlf"
      } elif state == "data_crlf" {
         if buf.len < 2 { break }
         if load8(buf, 0) != 13 || load8(buf, 1) != 10 {
            return _h1_chunk_fail(decoder, NET_EPROTO, "chunk missing CRLF").set("output", "")
         }
         buf = _h1_sub(buf, 2, buf.len)
         state = "size"
      } else { finished = true }
   }
   if eof && !finished { return _h1_chunk_fail(decoder, NET_EPROTO, "truncated chunked body").set("output", "") }
   decoder.set("state", state).set("buffer", buf).set("remaining", remaining)
   .set("total", total).set("trailers", trailers).set("done", finished)
   .set("output", output).set("error", NET_OK)
}

fn h1_response_new(str method="GET", int max_header=H1_MAX_HEADER, int max_body=H1_MAX_BODY) dict {
   "Create an incremental response framing state, with method used for HEAD semantics."
   if max_header<1 || max_header>H1_MAX_HEADER || max_body<0 || max_body>H1_MAX_BODY {
      return {"ok":false,"error":NET_EINVAL,"message":"response limits out of range",
         "method":upper(method),"buffer":"","headers":_d.dict(1),"body":"","phase":"failed",
         "max_header":max_header,"max_body":max_body,"remaining":0,"chunked":h1_chunked_new(0),
         "response":{},"done":false}
   }
   {"ok": true, "error": NET_OK, "method": upper(method), "buffer": "", "headers": _d.dict(16),
      "body": "", "phase": "head", "max_header": max_header, "max_body": max_body,
      "remaining": 0, "chunked": h1_chunked_new(max_body), "response": {}, "done": false}
}

fn h1_response_feed(dict state, str data, bool eof=false) dict {
   "Incrementally frame one response and preserve pipelined bytes in remainder."
   if !state.get("ok", false) { return state.set("output", "") }
   def prev_buf = to_str(state.get("buffer", ""))
   def max_buf = int(state.get("max_body", H1_MAX_BODY)) + int(state.get("max_header", H1_MAX_HEADER))
   if prev_buf.len + data.len > max_buf {
      return state.set("ok", false).set("error", NET_EOVERFLOW).set("message", "response buffer too large").set("output", "")
   }
   mut buf = prev_buf + data
   mut phase = to_str(state.get("phase", "head"))
   mut body = to_str(state.get("body", ""))
   mut rem = int(state.get("remaining", 0))
   mut response = state.get("response", {})
   mut done = false
   if phase == "head" {
      ;; Bound the head, not the buffer: one read may carry the whole head
      ;; plus a large body.
      def head_end = find(buf, "\r\n\r\n")
      def max_header = int(state.get("max_header", H1_MAX_HEADER))
      if (head_end < 0 && buf.len > max_header) || head_end + 4 > max_header { return state.set("ok", false).set("error", NET_EOVERFLOW).set("message", "header too large") }
      def parsed = h1_parse_response_head(buf)
      if !parsed.get("ok", false) {
         if int(parsed.get("error", NET_EPROTO)) != NET_EAGAIN { return state.set("ok", false).set("error", parsed.get("error", NET_EPROTO)).set("message", parsed.get("message", "bad response")) }
         if eof { return state.set("ok", false).set("error", NET_EPROTO).set("message", "EOF in response head") }
         return state.set("buffer", buf).set("output", "").set("done", false)
      }
      response = parsed
      buf = to_str(parsed.get("remainder", ""))
      def headers = parsed.get("headers", _d.dict(1))
      def code = int(parsed.get("status", 0))
      if to_str(state.get("method", "GET")) == "HEAD" || (code >= 100 && code < 200) || code == 204 || code == 304 {
         done = true
      } elif headers.has("transfer-encoding") {
         if lower(strip(to_str(headers.get("transfer-encoding", "")))) != "chunked" {
            return state.set("ok", false).set("error", NET_EPROTO).set("message", "unsupported transfer coding")
         }
         phase = "chunked"
      } elif headers.has("content-length") {
         def text_len = strip(to_str(headers.get("content-length", "")))
         if text_len.len == 0 || text_len.len > 10 { return state.set("ok", false).set("error", NET_EPROTO).set("message", "invalid content-length") }
         mut n = 0
         mut q = 0
         while q < text_len.len {
            def c = load8(text_len, q)
            if c < 48 || c > 57 || n > (2147483647 - (c - 48)) / 10 {
               return state.set("ok", false).set("error", NET_EPROTO).set("message", "invalid content-length")
            }
            n = n * 10 + c - 48
            q += 1
         }
         if n > int(state.get("max_body", H1_MAX_BODY)) { return state.set("ok", false).set("error", NET_EOVERFLOW).set("message", "body too large") }
         rem = n
         if rem == 0 { done = true } else { phase = "length" }
      } else { phase = "eof" }
   }
   if !done && phase == "length" {
      def take = buf.len < rem ? buf.len : rem
      body = body + _h1_sub(buf, 0, take)
      buf = _h1_sub(buf, take, buf.len)
      rem -= take
      if rem == 0 { done = true }
      elif eof { return state.set("ok", false).set("error", NET_EPROTO).set("message", "truncated fixed-length body") }
   } elif !done && phase == "chunked" {
      ;; buf already holds the decoder's pending bytes (state "buffer" mirrors
      ;; them), so clear its copy: feeding both duplicated any chunk that
      ;; spanned two reads and broke framing on real servers.
      ;; Two statements on purpose: a chained `.get(...).set(...)` evaluates
      ;; to nil (compiler bug), which silently failed every chunked body.
      def dict pending_decoder = state.get("chunked", h1_chunked_new())
      def chunked = h1_chunked_feed(pending_decoder.set("buffer", ""), buf, eof)
      if !chunked.get("ok", false) { return state.set("ok", false).set("error", chunked.get("error", NET_EPROTO)).set("message", chunked.get("message", "chunk error")) }
      body = body + to_str(chunked.get("output", ""))
      buf = to_str(chunked.get("buffer", ""))
      done = chunked.get("done", false)
      state = state.set("chunked", chunked)
   } elif !done && phase == "eof" {
      body = body + buf
      buf = ""
      if body.len > int(state.get("max_body", H1_MAX_BODY)) { return state.set("ok", false).set("error", NET_EOVERFLOW).set("message", "body too large") }
      if eof { done = true }
   }
   if eof && !done { return state.set("ok", false).set("error", NET_EPROTO).set("message", "truncated response") }
   def connection = lower(to_str(response.get("headers", _d.dict(1)).get("connection", "")))
   def keep = h1_keep_alive(to_str(response.get("protocol", "HTTP/1.1")), connection)
   state.set("phase", phase).set("body", body).set("remaining", rem).set("buffer", buf)
   .set("response", response).set("done", done).set("keep_alive", keep).set("output", body)
}

fn h1_keep_alive(str protocol, str connection="") bool {
   "Apply HTTP/1.0 and HTTP/1.1 persistence defaults."
   def c = split(lower(connection),",")
   mut i=0
   mut close=false
   mut keep=false
   while i<c.len {
      def token=strip(to_str(c.get(i)))
      if token=="close" { close=true }
      if token=="keep-alive" { keep=true }
      i+=1
   }
   if close { return false }
   if protocol == "HTTP/1.0" { return keep }
   protocol == "HTTP/1.1"
}

fn h1_pipeline_enqueue(dict state, str method) dict {
   "Track request methods in wire order for pipelined response framing."
   mut pending = state.get("pending", [])
   if pending.len >= 16 { return state.set("ok", false).set("error", NET_EOVERFLOW) }
   state.set("pending", pending.append(upper(method)))
}

fn h1_pipeline_pending(dict state) int { state.get("pending", []).len }

fn h1_pipeline_pop(dict state) dict {
   "Consume the next pipelined request method in response wire order."
   def pending = state.get("pending", [])
   if pending.len == 0 { return {"ok": false, "method": "", "state": state} }
   mut rest = []
   mut i = 1
   while i < pending.len { rest = rest.append(pending.get(i)) i += 1 }
   {"ok": true, "method": to_str(pending.get(0)), "state": state.set("pending", rest)}
}

#main {
   def head = h1_parse_response_head("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nX-Test: yes\r\n\r\nbody")
   assert(head.get("ok", false) && head.get("status", 0) == 200, "parse response head")
   assert(head.get("headers", {}).get("x-test", "") == "yes" && head.get("remainder", "") == "body", "normalized response fields")
   assert(!h1_parse_response_head("HTTP/1.1 200 OK\n\n").get("ok", false), "reject bare LF")
   def c0 = h1_chunked_feed(h1_chunked_new(), "4;ext=x\r\nWi")
   def c1 = h1_chunked_feed(c0, "ki\r\n5\r\npedia\r\n0\r\n\r\n")
   assert(c1.get("ok", false) && c1.get("done", false) && c1.get("output", "") == "Wikipedia", "incremental chunks")
   def c2 = h1_chunked_feed(h1_chunked_new(), "2\r\nxz", true)
   assert(!c2.get("ok", false) && c2.get("error", 0) == NET_EPROTO, "reject missing chunk CRLF")
   def r0 = h1_response_feed(h1_response_new(), "HTTP/1.1 200 OK\r\nContent-Length: 3\r\n\r\na")
   def r1 = h1_response_feed(r0, "bcNEXT")
   assert(r1.get("done", false) && r1.get("body", "") == "abc" && r1.get("buffer", "") == "NEXT", "fixed body and pipeline remainder")
   assert(h1_keep_alive("HTTP/1.1") && !h1_keep_alive("HTTP/1.1", "close"), "persistence")
   print("✓ core.os.net.h1 self-test passed")
}
