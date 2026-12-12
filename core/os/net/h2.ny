;; Keywords: net http2 h2 rfc9113 hpack rfc7541 frames flow-control client
;; Native HTTP/2 client: bounded frame codec, HPACK, stream/flow-control state machine and a TLS 1.3 driver.
;; HPACK state is connection-scoped; stream state and flow-control windows are
;; updated only after complete validated frames, with protocol errors terminating
;; the affected connection or stream as required by the frame layer.
;; References:
;; - core.os.net
;; - RFC 9113 (HTTP/2)
;; - RFC 7541 (HPACK)
module core.os.net.h2(h2_frame_encode, h2_frame_parse, h2_settings_encode,
   h2_settings_parse, hpack_state_new, hpack_encode, hpack_decode,
   h2_connection_new, h2_client_preface, h2_request, h2_feed, h2_response,
   h2_ping, h2_goaway, h2_client_request, h2_client_request_fd, h2_error_name)
use core
use core.str (lower)
use core.math.bin (bytes_to_str)
use core.os.net.qpack (qpack_huffman_encode, qpack_huffman_decode, qpack_string_decode)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EOVERFLOW, NET_EAGAIN, NET_EBADRESP, NET_EUNSUP, NET_ETIMEDOUT)
use core.os.net.socket (gethostbyname, ipv4_format, socket_connect_ip, close_socket, socket_set_timeout_ms)
use core.os.clock as sysclock
use core.os.net.tls13 (tls13_client_handshake, tls13_write_application, tls13_read_application, tls13_close)

def H2_DATA = 0
def H2_HEADERS = 1
def H2_PRIORITY = 2
def H2_RST_STREAM = 3
def H2_SETTINGS = 4
def H2_PUSH_PROMISE = 5
def H2_PING = 6
def H2_GOAWAY = 7
def H2_WINDOW_UPDATE = 8
def H2_CONTINUATION = 9
def H2_NO_ERROR = 0
def H2_PROTOCOL_ERROR = 1
def H2_INTERNAL_ERROR = 2
def H2_FLOW_CONTROL_ERROR = 3
def H2_SETTINGS_TIMEOUT = 4
def H2_STREAM_CLOSED = 5
def H2_FRAME_SIZE_ERROR = 6
def H2_REFUSED_STREAM = 7
def H2_CANCEL = 8
def H2_COMPRESSION_ERROR = 9
def H2_ENHANCE_YOUR_CALM = 11
def H2_FLAG_END_STREAM = 1
def H2_FLAG_ACK = 1
def H2_FLAG_END_HEADERS = 4
def H2_FLAG_PADDED = 8
def H2_FLAG_PRIORITY = 32
def H2_DEFAULT_FRAME = 16384
def H2_MAX_FRAME_LIMIT = 16777215
def H2_MAX_WINDOW = 2147483647
def H2_DEFAULT_WINDOW = 65535
def H2_MAX_STREAMS = 256
def H2_MAX_HEADER_BLOCK = 262144
def H2_MAX_TOTAL_STREAMS = 4096
def H2_MAX_RST_FRAMES = 256
def H2_MAX_CTRL_FRAMES = 512
def H2_MAX_EMPTY_DATA = 64
def H2_MAX_CONT_FRAMES = 32
def H2_MAX_PINGS = 64
def H2_MAGIC = [80,82,73,32,42,32,72,84,84,80,47,50,46,48,13,10,13,10,83,77,13,10,13,10]

;; RFC 7541 Appendix A, index 1..61.
def HPACK_STATIC_NAMES = [":authority", ":method", ":method", ":path", ":path", ":scheme", ":scheme", ":status", ":status", ":status", ":status", ":status", ":status", ":status", "accept-charset", "accept-encoding", "accept-language", "accept-ranges", "accept", "access-control-allow-origin", "age", "allow", "authorization", "cache-control", "content-disposition", "content-encoding", "content-language", "content-length", "content-location", "content-range", "content-type", "cookie", "date", "etag", "expect", "expires", "from", "host", "if-match", "if-modified-since", "if-none-match", "if-range", "if-unmodified-since", "last-modified", "link", "location", "max-forwards", "proxy-authenticate", "proxy-authorization", "range", "referer", "refresh", "retry-after", "server", "set-cookie", "strict-transport-security", "transfer-encoding", "user-agent", "vary", "via", "www-authenticate"]
def HPACK_STATIC_VALUES = ["", "GET", "POST", "/", "/index.html", "http", "https", "200", "204", "206", "304", "400", "404", "500", "", "gzip, deflate", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", ""]

fn h2_error_name(int code) str {
   "Stable symbolic name for an HTTP/2 error code."
   if code == 0 { return "NO_ERROR" }
   if code == 1 { return "PROTOCOL_ERROR" }
   if code == 2 { return "INTERNAL_ERROR" }
   if code == 3 { return "FLOW_CONTROL_ERROR" }
   if code == 4 { return "SETTINGS_TIMEOUT" }
   if code == 5 { return "STREAM_CLOSED" }
   if code == 6 { return "FRAME_SIZE_ERROR" }
   if code == 7 { return "REFUSED_STREAM" }
   if code == 8 { return "CANCEL" }
   if code == 9 { return "COMPRESSION_ERROR" }
   if code == 10 { return "CONNECT_ERROR" }
   if code == 11 { return "ENHANCE_YOUR_CALM" }
   if code == 12 { return "INADEQUATE_SECURITY" }
   if code == 13 { return "HTTP_1_1_REQUIRED" }
   "UNKNOWN"
}

fn _h2_cat(list a, list b) list<int> {
   mut list<int> out = list(a.len + b.len)
   mut j = 0
   while j < a.len { out[j] = int(a[j]) & 255 j += 1 }
   mut i = 0
   while i < b.len { out[a.len + i] = int(b[i]) & 255 i += 1 }
   out
}

fn _h2_u32(list a, int x) list<int> {
   a.append((x >> 24) & 255).append((x >> 16) & 255).append((x >> 8) & 255).append(x & 255)
}

fn _h2_be32(list b, int p) int {
   ((int(b[p]) & 255) << 24) | ((int(b[p + 1]) & 255) << 16) | ((int(b[p + 2]) & 255) << 8) | (int(b[p + 3]) & 255)
}

fn _h2_be16(list b, int p) int { ((int(b[p]) & 255) << 8) | (int(b[p + 1]) & 255) }

fn _h2_str_bytes(str s) list<int> {
   mut list<int> out = list(s.len)
   mut i = 0
   while i < s.len { out[i] = load8(s, i) & 255 i += 1 }
   out
}

fn _h2_sub(list b, int start, int end) list<int> {
   if start < 0 || end < start || end > b.len { return [] }
   mut list<int> out = list(end-start)
   mut i = start
   while i < end { out[i-start] = int(b[i]) & 255 i += 1 }
   out
}

;; Frames
fn h2_frame_encode(int typ, int flags, int stream, list payload) list<int> {
   "Encode one HTTP/2 frame; empty list when a field is out of range."
   if typ < 0 || typ > 255 || flags < 0 || flags > 255 || stream < 0 || stream > H2_MAX_WINDOW { return [] }
   if payload.len > H2_MAX_FRAME_LIMIT { return [] }
   mut out = [(payload.len >> 16) & 255, (payload.len >> 8) & 255, payload.len & 255, typ, flags]
   out = _h2_u32(out, stream)
   _h2_cat(out, payload)
}

fn h2_frame_parse(list buf, int pos=0, int max_frame=16384) dict {
   "Parse one frame at pos. NET_EAGAIN when incomplete; FRAME_SIZE_ERROR code when above max_frame."
   if pos < 0 || max_frame < H2_DEFAULT_FRAME || max_frame > H2_MAX_FRAME_LIMIT { return {"ok": false, "error": NET_EINVAL} }
   if buf.len - pos < 9 { return {"ok": false, "error": NET_EAGAIN} }
   def n = ((int(buf[pos]) & 255) << 16) | ((int(buf[pos + 1]) & 255) << 8) | (int(buf[pos + 2]) & 255)
   if n > max_frame { return {"ok": false, "error": NET_EOVERFLOW, "h2_error": H2_FRAME_SIZE_ERROR} }
   if buf.len - pos < 9 + n { return {"ok": false, "error": NET_EAGAIN} }
   def stream = _h2_be32(buf, pos + 5) & H2_MAX_WINDOW
   {"ok": true, "error": NET_OK, "type": int(buf[pos + 3]) & 255, "flags": int(buf[pos + 4]) & 255,
      "stream": stream, "payload": _h2_sub(buf, pos + 9, pos + 9 + n), "consumed": pos + 9 + n}
}

fn h2_settings_encode(list pairs, bool ack=false) list<int> {
   "SETTINGS frame from [[id, value], ...]; ack ignores pairs."
   mut payload = []
   if !ack {
      mut i = 0
      while i < pairs.len {
         def id = int(pairs[i][0])
         def v = int(pairs[i][1])
         if id < 1 || id > 65535 || v < 0 || v > 4294967295 { return [] }
         payload = payload.append((id >> 8) & 255).append(id & 255)
         payload = _h2_u32(payload, v)
         i += 1
      }
   }
   h2_frame_encode(H2_SETTINGS, ack ? H2_FLAG_ACK : 0, 0, payload)
}

fn h2_settings_parse(list payload) dict {
   "Validate and decode a SETTINGS payload into {id: value} (RFC 9113 6.5.2)."
   if payload.len % 6 != 0 { return {"ok": false, "error": NET_EPROTO, "h2_error": H2_FRAME_SIZE_ERROR} }
   mut values = dict()
   mut ids = []
   mut p = 0
   while p < payload.len {
      def id = _h2_be16(payload, p)
      def v = ((int(payload[p + 2]) & 255) << 24) | ((int(payload[p + 3]) & 255) << 16) | ((int(payload[p + 4]) & 255) << 8) | (int(payload[p + 5]) & 255)
      if id == 2 && v > 1 { return {"ok": false, "error": NET_EPROTO, "h2_error": H2_PROTOCOL_ERROR} }
      if id == 4 && v > H2_MAX_WINDOW { return {"ok": false, "error": NET_EPROTO, "h2_error": H2_FLOW_CONTROL_ERROR} }
      if id == 5 && (v < H2_DEFAULT_FRAME || v > H2_MAX_FRAME_LIMIT) { return {"ok": false, "error": NET_EPROTO, "h2_error": H2_PROTOCOL_ERROR} }
      values[to_str(id)] = v
      ids = ids.append(id)
      p += 6
   }
   {"ok": true, "error": NET_OK, "settings": values, "ids": ids}
}

;; HPACK
fn _hp_int_encode(int value, int prefix, int high) list<int> {
   def maxp = (1 << prefix) - 1
   if value < maxp { return [high | value] }
   mut out = [high | maxp]
   mut v = value - maxp
   while v >= 128 {
      out = out.append((v & 127) | 128)
      v = v >> 7
   }
   out.append(v)
}

;; Returns {ok, value, next}; rejects truncation and values beyond 2^31.
fn _hp_int_decode(list data, int pos, int prefix) dict {
   if pos >= data.len { return {"ok": false} }
   def maxp = (1 << prefix) - 1
   mut v = int(data[pos]) & maxp
   mut p = pos + 1
   if v < maxp { return {"ok": true, "value": v, "next": p} }
   mut shift = 0
   while true {
      if p >= data.len || shift > 28 { return {"ok": false} }
      def b = int(data[p]) & 255
      p += 1
      v += (b & 127) << shift
      if v > H2_MAX_WINDOW { return {"ok": false} }
      if (b & 128) == 0 { break }
      shift += 7
   }
   {"ok": true, "value": v, "next": p}
}

fn _hp_str_encode(str s) list<int> {
   def enc = qpack_huffman_encode(s)
   if enc.len > 0 && enc.len < s.len {
      return _h2_cat(_hp_int_encode(enc.len, 7, 128), enc)
   }
   _h2_cat(_hp_int_encode(s.len, 7, 0), _h2_str_bytes(s))
}

fn hpack_state_new(int max_size=4096) dict {
   "HPACK context: dynamic table(newest first), current size and negotiated maximum."
   {"table": [], "size": 0, "max": max_size, "limit": max_size, "pending_update": -1}
}

fn _hp_entry_size(str name, str value) int { name.len + value.len + 32 }

fn _hp_evict(dict st, int room) dict {
   mut table = st["table"]
   mut size = int(st["size"])
   while size > room && table.len > 0 {
      def last = table[table.len - 1]
      size -= _hp_entry_size(to_str(last[0]), to_str(last[1]))
      mut nt = []
      mut i = 0
      while i < table.len - 1 { nt = nt.append(table[i]) i += 1 }
      table = nt
   }
   st["table"] = table
   st["size"] = size
   st
}

fn _hp_insert(dict st, str name, str value) dict {
   def sz = _hp_entry_size(name, value)
   st = _hp_evict(st, int(st["max"]) - sz)
   if sz > int(st["max"]) { st["table"] = [] st["size"] = 0 return st }
   mut nt = [[name, value]]
   def old = st["table"]
   mut i = 0
   while i < old.len { nt = nt.append(old[i]) i += 1 }
   st["table"] = nt
   st["size"] = int(st["size"]) + sz
   st
}

;; Resolve a 1-based HPACK index to [name, value], or [] when invalid.
fn _hp_lookup(dict st, int index) list {
   if index < 1 { return [] }
   if index <= 61 { return [HPACK_STATIC_NAMES[index - 1], HPACK_STATIC_VALUES[index - 1]] }
   def d = index - 62
   def table = st["table"]
   if d >= table.len { return [] }
   table[d]
}

;; Find best index: returns [exact_index, name_index] (0 when absent).
fn _hp_find(dict st, str name, str value) list<int> {
   mut exact = 0
   mut by_name = 0
   mut i = 0
   while i < 61 {
      if to_str(HPACK_STATIC_NAMES[i]) == name {
         if by_name == 0 { by_name = i + 1 }
         if to_str(HPACK_STATIC_VALUES[i]) == value { exact = i + 1 break }
      }
      i += 1
   }
   if exact == 0 {
      def table = st["table"]
      i = 0
      while i < table.len {
         if to_str(table[i][0]) == name {
            if by_name == 0 { by_name = 62 + i }
            if to_str(table[i][1]) == value { exact = 62 + i break }
         }
         i += 1
      }
   }
   [exact, by_name]
}

fn _hp_sensitive(str name) bool {
   name == "authorization" || name == "cookie" || name == "set-cookie" || name == "proxy-authorization"
}

fn hpack_encode(dict st, list fields) dict {
   "Encode [[name, value], ...] (or dicts with name/value). Names are lowercased. Returns {ok, block, state}."
   mut out = []
   if int(st["pending_update"]) >= 0 {
      out = _hp_int_encode(int(st["pending_update"]), 5, 32)
      st["pending_update"] = -1
   }
   mut i = 0
   while i < fields.len {
      def f = fields[i]
      mut name = ""
      mut value = ""
      if f.is_list() { name = lower(to_str(f[0])) value = to_str(f[1]) }
      else { name = lower(to_str(f.get("name", ""))) value = to_str(f.get("value", "")) }
      if name.len == 0 { return {"ok": false, "error": NET_EINVAL, "state": st} }
      def hit = _hp_find(st, name, value)
      if _hp_sensitive(name) {
         if int(hit[1]) > 0 { out = _h2_cat(out, _hp_int_encode(int(hit[1]), 4, 16)) }
         else { out = out.append(16) out = _h2_cat(out, _hp_str_encode(name)) }
         out = _h2_cat(out, _hp_str_encode(value))
      } elif int(hit[0]) > 0 {
         out = _h2_cat(out, _hp_int_encode(int(hit[0]), 7, 128))
      } else {
         if int(hit[1]) > 0 { out = _h2_cat(out, _hp_int_encode(int(hit[1]), 6, 64)) }
         else { out = out.append(64) out = _h2_cat(out, _hp_str_encode(name)) }
         out = _h2_cat(out, _hp_str_encode(value))
         st = _hp_insert(st, name, value)
      }
      i += 1
   }
   {"ok": true, "error": NET_OK, "block": out, "state": st}
}

fn _hp_fail(dict st) dict { {"ok": false, "error": NET_EPROTO, "h2_error": H2_COMPRESSION_ERROR, "state": st} }

fn hpack_decode(dict st, list block, int max_list=65536) dict {
   "Decode a complete header block into {fields: [[name, value]...]}; any malformed input is COMPRESSION_ERROR."
   mut fields = []
   mut p = 0
   mut total = 0
   mut seen_field = false
   while p < block.len {
      def b = int(block[p]) & 255
      if (b & 128) != 0 {
         def r = _hp_int_decode(block, p, 7)
         if !r["ok"] || int(r["value"]) == 0 { return _hp_fail(st) }
         def e = _hp_lookup(st, int(r["value"]))
         if e.len == 0 { return _hp_fail(st) }
         fields = fields.append([to_str(e[0]), to_str(e[1])])
         total += _hp_entry_size(to_str(e[0]), to_str(e[1]))
         p = int(r["next"])
         seen_field = true
      } elif (b & 224) == 32 {
         if seen_field { return _hp_fail(st) }
         def r = _hp_int_decode(block, p, 5)
         if !r["ok"] || int(r["value"]) > int(st["limit"]) { return _hp_fail(st) }
         st["max"] = int(r["value"])
         st = _hp_evict(st, int(r["value"]))
         p = int(r["next"])
      } else {
         def incr = (b & 192) == 64
         def prefix = incr ? 6 : 4
         def r = _hp_int_decode(block, p, prefix)
         if !r["ok"] { return _hp_fail(st) }
         p = int(r["next"])
         mut name = ""
         if int(r["value"]) == 0 {
            def s = qpack_string_decode(block, p, max_list)
            if !s.get("ok", false) { return _hp_fail(st) }
            name = to_str(s["value"])
            p = int(s["next"])
         } else {
            def e = _hp_lookup(st, int(r["value"]))
            if e.len == 0 { return _hp_fail(st) }
            name = to_str(e[0])
         }
         def vs = qpack_string_decode(block, p, max_list)
         if !vs.get("ok", false) { return _hp_fail(st) }
         def value = to_str(vs["value"])
         p = int(vs["next"])
         fields = fields.append([name, value])
         total += _hp_entry_size(name, value)
         if incr { st = _hp_insert(st, name, value) }
         seen_field = true
      }
      if total > max_list { return {"ok": false, "error": NET_EOVERFLOW, "h2_error": H2_ENHANCE_YOUR_CALM, "state": st} }
   }
   {"ok": true, "error": NET_OK, "fields": fields, "state": st}
}

;; Connection state
fn h2_connection_new(int max_body=67108864, int max_header_list=65536, int initial_window=H2_DEFAULT_WINDOW) dict {
   "Client connection state. Feed server bytes with h2_feed; send every returned `out` byte list."
   {"role": "client", "enc": hpack_state_new(4096), "dec": hpack_state_new(4096),
      "max_body": max_body, "max_header_list": max_header_list,
      "local_window": initial_window, "local_frame": H2_DEFAULT_FRAME,
      "peer_frame": H2_DEFAULT_FRAME, "peer_window": H2_DEFAULT_WINDOW,
      "peer_max_streams": 4294967295, "peer_table": 4096,
      "send_window": H2_DEFAULT_WINDOW, "recv_window": initial_window,
      "streams": dict(), "order": [], "next_stream": 1, "buffer": [],
      "settings_seen": false, "settings_acked": false, "goaway": false,
      "goaway_last": 0, "goaway_error": 0, "continuation": 0, "cont_block": [],
      "cont_flags": 0, "cont_frames": 0, "rst_count": 0, "ctrl_frames": 0,
      "empty_data": 0, "error": NET_OK, "h2_error": 0, "pings": [], "closed": false}
}

fn h2_client_preface(dict conn) list<int> {
   "Connection preface: magic plus our SETTINGS(push disabled, advertised stream window)."
   def settings = [[2, 0], [4, int(conn["local_window"])], [6, int(conn["max_header_list"])]]
   mut out = _h2_cat([], H2_MAGIC)
   out = _h2_cat(out, h2_settings_encode(settings))
   if int(conn["local_window"]) > H2_DEFAULT_WINDOW {
      ;; Raise the connection window to match the stream window.
      out = _h2_cat(out, h2_frame_encode(H2_WINDOW_UPDATE, 0, 0, _h2_u32([], int(conn["local_window"]) - H2_DEFAULT_WINDOW)))
   }
   out
}

fn _h2_goaway_frame(int last, int code) list<int> {
   h2_frame_encode(H2_GOAWAY, 0, 0, _h2_u32(_h2_u32([], last), code))
}

fn h2_goaway(dict conn, int code=0) dict {
   "Build a GOAWAY frame and mark the connection closed for new streams."
   conn["goaway"] = true
   {"ok": true, "conn": conn, "out": _h2_goaway_frame(int(conn["goaway_last"]), code)}
}

fn h2_ping(dict conn, list data=[0,0,0,0,0,0,0,0]) dict {
   "Build a PING request; the ACK is recorded in conn[\"pings\"]."
   if data.len != 8 { return {"ok": false, "error": NET_EINVAL, "conn": conn, "out": []} }
   {"ok": true, "conn": conn, "out": h2_frame_encode(H2_PING, 0, 0, data)}
}

fn _h2_new_stream(dict conn, int id) dict {
   {"id": id, "state": "open", "headers": [], "status": 0, "informational": 0,
      "headers_seen": false, "trailers": [], "body_chunks": [], "body_len": 0, "ended": false,
      "send_window": int(conn["peer_window"]), "recv_window": int(conn["local_window"]),
      "pending": [], "pending_end": false, "reset": -1, "refused": false, "overflow": false, "method": ""}
}

;; Emit HEADERS/CONTINUATION for an encoded block, honoring the peer's max frame size.
fn _h2_header_frames(int id, list block, int peer_frame, bool end_stream) list<int> {
   mut out = []
   mut pos = 0
   mut first = true
   while pos < block.len || first {
      mut n = block.len - pos
      if n > peer_frame { n = peer_frame }
      def last = pos + n >= block.len
      mut flags = 0
      if last { flags = flags | H2_FLAG_END_HEADERS }
      if first && end_stream { flags = flags | H2_FLAG_END_STREAM }
      out = _h2_cat(out, h2_frame_encode(first ? H2_HEADERS : H2_CONTINUATION, flags, id, _h2_sub(block, pos, pos + n)))
      pos += n
      first = false
   }
   out
}

;; Send as much pending DATA as stream and connection windows allow.
fn _h2_flush_stream(dict conn, dict s) dict {
   mut out = []
   if s["state"] == "closed" || s["state"] == "half-closed-local" {
      return {"out": out, "stream": s, "conn": conn}
   }
   mut pending = s["pending"]
   while pending.len > 0 {
      mut n = pending.len
      if n > int(conn["peer_frame"]) { n = int(conn["peer_frame"]) }
      if n > int(conn["send_window"]) { n = int(conn["send_window"]) }
      if n > int(s["send_window"]) { n = int(s["send_window"]) }
      if n <= 0 { break }
      def last = n == pending.len && bool(s["pending_end"])
      out = _h2_cat(out, h2_frame_encode(H2_DATA, last ? H2_FLAG_END_STREAM : 0, int(s["id"]), _h2_sub(pending, 0, n)))
      conn["send_window"] = int(conn["send_window"]) - n
      s["send_window"] = int(s["send_window"]) - n
      pending = _h2_sub(pending, n, pending.len)
      if last { s["pending_end"] = false s["state"] = "half-closed-local" }
   }
   if pending.len == 0 && bool(s["pending_end"]) {
      out = _h2_cat(out, h2_frame_encode(H2_DATA, H2_FLAG_END_STREAM, int(s["id"]), []))
      s["pending_end"] = false
      s["state"] = "half-closed-local"
   }
   s["pending"] = pending
   {"out": out, "stream": s, "conn": conn}
}

fn _h2_valid_name(str name) bool {
   if name.len == 0 { return false }
   mut i = 0
   while i < name.len {
      def c = load8(name, i) & 255
      if c == 58 && i == 0 { i += 1 continue }
      if !((c >= 97 && c <= 122) || (c >= 48 && c <= 57) ||
         c == 33 || c == 35 || c == 36 || c == 37 || c == 38 || c == 39 ||
         c == 42 || c == 43 || c == 45 || c == 46 || c == 94 || c == 95 ||
         c == 96 || c == 124 || c == 126) { return false }
      i += 1
   }
   true
}

fn _h2_valid_method(str method) bool {
   if method.len == 0 { return false }
   mut i = 0
   while i < method.len {
      def c = load8(method, i) & 255
      if !((c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
         (c >= 48 && c <= 57) || c == 33 || c == 35 || c == 36 ||
         c == 37 || c == 38 || c == 39 || c == 42 || c == 43 ||
         c == 45 || c == 46 || c == 94 || c == 95 || c == 96 ||
         c == 124 || c == 126) { return false }
      i += 1
   }
   true
}

fn _h2_valid_field_value(str value) bool {
   mut i = 0
   while i < value.len {
      def c = load8(value, i) & 255
      if (c < 32 && c != 9) || c == 127 { return false }
      i += 1
   }
   true
}

fn _h2_valid_authority(str authority) bool {
   if authority.len == 0 { return false }
   mut i = 0
   while i < authority.len {
      def c = load8(authority, i) & 255
      if c <= 32 || c == 127 || c == 35 || c == 47 || c == 63 || c == 64 { return false }
      i += 1
   }
   true
}

fn _h2_valid_path(str path) bool {
   if path.len == 0 || load8(path, 0) != 47 { return false }
   mut i = 0
   while i < path.len {
      def c = load8(path, i) & 255
      if c <= 32 || c == 127 || c == 35 { return false }
      i += 1
   }
   true
}

fn h2_request(dict conn, str method, str authority, str path, list headers=[], str body="", str scheme="https") dict {
   "Open a request stream. Returns {ok, conn, stream, out}; `out` must be written to the transport."
   if bool(conn["goaway"]) || bool(conn["closed"]) { return {"ok": false, "error": NET_EPROTO, "conn": conn, "out": []} }
   if !_h2_valid_method(method) || method == "CONNECT" || !_h2_valid_authority(authority) ||
   !_h2_valid_path(path) || (scheme != "http" && scheme != "https") {
      return {"ok": false, "error": NET_EINVAL, "conn": conn, "out": []}
   }
   def id = int(conn["next_stream"])
   if id > H2_MAX_WINDOW { return {"ok": false, "error": NET_EOVERFLOW, "conn": conn, "out": []} }
   mut active = 0
   mut list<int> order = conn["order"]
   if order.len >= H2_MAX_TOTAL_STREAMS { return {"ok": false, "error": NET_EOVERFLOW, "conn": conn, "out": []} }
   mut oi = 0
   while oi < order.len {
      def sx = conn["streams"][to_str(order[oi])]
      if sx["state"] != "closed" { active += 1 }
      oi += 1
   }
   if active >= int(conn["peer_max_streams"]) || active >= H2_MAX_STREAMS { return {"ok": false, "error": NET_EAGAIN, "conn": conn, "out": []} }
   mut fields = [[":method", method], [":scheme", scheme], [":authority", authority], [":path", path]]
   mut i = 0
   while i < headers.len {
      def h = headers[i]
      def name = lower(to_str(h[0]))
      def value = to_str(h[1])
      if !_h2_valid_name(name) || load8(name, 0) == 58 { return {"ok": false, "error": NET_EINVAL, "conn": conn, "out": []} }
      ;; Connection-specific fields are forbidden (RFC 9113 8.2.2); `te` only as "trailers".
      if name == "connection" || name == "keep-alive" || name == "proxy-connection" || name == "transfer-encoding" || name == "upgrade" || name == "host" { i += 1 continue }
      if name == "te" && lower(value) != "trailers" { i += 1 continue }
      if !_h2_valid_field_value(value) { return {"ok": false, "error": NET_EINVAL, "conn": conn, "out": []} }
      if name == "content-length" {
         if value.len == 0 || value.len > 18 {
            return {"ok": false, "error": NET_EINVAL, "conn": conn, "out": []}
         }
         mut declared = 0
         mut d = 0
         while d < value.len {
            def c = load8(value, d) & 255
            if c < 48 || c > 57 { return {"ok": false, "error": NET_EINVAL, "conn": conn, "out": []} }
            declared = declared * 10 + c - 48
            d += 1
         }
         if declared != body.len { return {"ok": false, "error": NET_EINVAL, "conn": conn, "out": []} }
      }
      fields = fields.append([name, value])
      i += 1
   }
   if body.len > 0 || method == "POST" || method == "PUT" {
      mut have_len = false
      mut j = 0
      while j < fields.len { if fields[j][0] == "content-length" { have_len = true } j += 1 }
      if !have_len { fields = fields.append(["content-length", to_str(body.len)]) }
   }
   def enc = hpack_encode(conn["enc"], fields)
   if !enc["ok"] { return {"ok": false, "error": int(enc["error"]), "conn": conn, "out": []} }
   conn["enc"] = enc["state"]
   def no_body = body.len == 0
   mut out = _h2_header_frames(id, enc["block"], int(conn["peer_frame"]), no_body)
   mut s = _h2_new_stream(conn, id)
   s["method"] = method
   if no_body { s["state"] = "half-closed-local" }
   else {
      s["pending"] = _h2_str_bytes(body)
      s["pending_end"] = true
      def fl = _h2_flush_stream(conn, s)
      out = _h2_cat(out, fl["out"])
      s = fl["stream"]
      conn = fl["conn"]
   }
   conn["streams"][to_str(id)] = s
   order = order.append(id)
   conn["order"] = order
   conn["next_stream"] = id + 2
   {"ok": true, "error": NET_OK, "conn": conn, "stream": id, "out": out}
}

fn _h2_conn_fail(dict conn, int code, int err) dict {
   conn["closed"] = true
   conn["error"] = err
   conn["h2_error"] = code
   {"ok": false, "error": err, "h2_error": code, "h2_error_name": h2_error_name(code), "conn": conn,
      "out": _h2_goaway_frame(0, code), "completed": []}
}

fn _h2_rst(int id, int code) list<int> { h2_frame_encode(H2_RST_STREAM, 0, id, _h2_u32([], code)) }

;; Validate a decoded response header block and merge it into the stream.
fn _h2_apply_headers(dict conn, dict s, list fields, bool end_stream) dict {
   mut pseudo_done = false
   mut status = -1
   mut regular = []
   mut i = 0
   while i < fields.len {
      def name = to_str(fields[i][0])
      def value = to_str(fields[i][1])
      if !_h2_valid_name(name) || !_h2_valid_field_value(value) { return {"ok": false} }
      if load8(name, 0) == 58 {
         if pseudo_done || name != ":status" || status >= 0 || bool(s["headers_seen"]) && s["status"] >= 200 { return {"ok": false} }
         if value.len != 3 { return {"ok": false} }
         mut st = 0
         mut k = 0
         while k < 3 {
            def c = load8(value, k) & 255
            if c < 48 || c > 57 { return {"ok": false} }
            st = st * 10 + c - 48
            k += 1
         }
         status = st
      } else {
         pseudo_done = true
         if name == "connection" || name == "keep-alive" || name == "proxy-connection" || name == "transfer-encoding" || name == "upgrade" { return {"ok": false} }
         if name == "te" { return {"ok": false} }
         regular = regular.append([name, value])
      }
      i += 1
   }
   if int(s["status"]) >= 200 {
      ;; Trailers: no pseudo-headers and must end the stream.
      if status >= 0 || !end_stream { return {"ok": false} }
      s["trailers"] = regular
      return {"ok": true, "stream": s}
   }
   if status < 100 || status > 599 || status == 101 { return {"ok": false} }
   if status < 200 {
      if end_stream { return {"ok": false} }
      s["informational"] = int(s["informational"]) + 1
      if int(s["informational"]) > 16 { return {"ok": false} }
      s["status"] = 0
      return {"ok": true, "stream": s}
   }
   s["status"] = status
   s["headers"] = regular
   s["headers_seen"] = true
   {"ok": true, "stream": s}
}

fn _h2_finish_stream(dict conn, dict s) dict {
   ;; Verify content-length framing at END_STREAM.
   mut i = 0
   mut declared = -1
   while i < s["headers"].len {
      def h = s["headers"][i]
      if h[0] == "content-length" {
         mut n = 0
         def v = to_str(h[1])
         if v.len == 0 || v.len > 18 { return {"ok": false} }
         mut k = 0
         while k < v.len {
            def c = load8(v, k) & 255
            if c < 48 || c > 57 { return {"ok": false} }
            n = n * 10 + c - 48
            k += 1
         }
         if declared >= 0 && n != declared { return {"ok": false} }
         declared = n
         def status = int(s["status"])
         ;; A HEAD response describes the GET representation but has no message body.
         if n != int(s["body_len"]) && status != 204 && status != 304 && s["method"] != "HEAD" { return {"ok": false} }
      }
      i += 1
   }
   s["ended"] = true
   s["state"] = s["state"] == "half-closed-local" ? "closed" : "half-closed-remote"
   {"ok": true, "stream": s}
}

fn _h2_stream_of(dict conn, int id) dict {
   def key = to_str(id)
   if !conn["streams"].has(key) { return {} }
   conn["streams"][key]
}

;; Handle a complete (possibly CONTINUATION-assembled) HEADERS block.
fn _h2_headers_done(dict conn, int id, list block, int flags) dict {
   mut s = _h2_stream_of(conn, id)
   def dec = hpack_decode(conn["dec"], block, int(conn["max_header_list"]))
   conn["dec"] = dec["state"]
   if !dec["ok"] { return _h2_conn_fail(conn, int(dec.get("h2_error", H2_COMPRESSION_ERROR)), int(dec["error"])) }
   def end_stream = (flags & H2_FLAG_END_STREAM) != 0
   def applied = _h2_apply_headers(conn, s, dec["fields"], end_stream)
   if !applied["ok"] {
      s["state"] = "closed"
      s["reset"] = H2_PROTOCOL_ERROR
      conn["streams"][to_str(id)] = s
      return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_PROTOCOL_ERROR), "completed": [id]}
   }
   s = applied["stream"]
   mut completed = []
   if end_stream {
      if int(s["status"]) < 200 && !bool(s["headers_seen"]) {
         s["state"] = "closed"
         s["reset"] = H2_PROTOCOL_ERROR
         conn["streams"][to_str(id)] = s
         return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_PROTOCOL_ERROR), "completed": [id]}
      }
      def fin = _h2_finish_stream(conn, s)
      if !fin["ok"] {
         s["state"] = "closed"
         s["reset"] = H2_PROTOCOL_ERROR
         conn["streams"][to_str(id)] = s
         return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_PROTOCOL_ERROR), "completed": [id]}
      }
      s = fin["stream"]
      completed = [id]
   }
   conn["streams"][to_str(id)] = s
   {"ok": true, "conn": conn, "out": [], "completed": completed}
}

fn _h2_handle_frame(dict conn, dict f) dict {
   def typ = int(f["type"])
   def flags = int(f["flags"])
   def id = int(f["stream"])
   def payload = f["payload"]
   if int(conn["continuation"]) != 0 && typ != H2_CONTINUATION {
      return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO)
   }
   if !bool(conn["settings_seen"]) && (typ != H2_SETTINGS || (flags & H2_FLAG_ACK) != 0) {
      return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO)
   }
   if typ == H2_SETTINGS {
      if id != 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      conn["ctrl_frames"] = int(conn.get("ctrl_frames", 0)) + 1
      if int(conn["ctrl_frames"]) > H2_MAX_CTRL_FRAMES { return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW) }
      if (flags & H2_FLAG_ACK) != 0 {
         if payload.len != 0 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
         conn["settings_acked"] = true
         return {"ok": true, "conn": conn, "out": [], "completed": []}
      }
      def ps = h2_settings_parse(payload)
      if !ps["ok"] { return _h2_conn_fail(conn, int(ps.get("h2_error", H2_PROTOCOL_ERROR)), int(ps["error"])) }
      conn["settings_seen"] = true
      def sv = ps["settings"]
      mut out = []
      if sv.has("1") {
         def t = int(sv["1"])
         mut cap = t
         if cap > 65536 { cap = 65536 }
         conn["peer_table"] = t
         def enc = conn["enc"]
         enc["limit"] = cap
         enc["max"] = cap
         enc["pending_update"] = cap
         conn["enc"] = _hp_evict(enc, cap)
      }
      if sv.has("3") { conn["peer_max_streams"] = int(sv["3"]) }
      if sv.has("5") { conn["peer_frame"] = int(sv["5"]) }
      if sv.has("4") {
         def delta = int(sv["4"]) - int(conn["peer_window"])
         conn["peer_window"] = int(sv["4"])
         def order = conn["order"]
         mut i = 0
         while i < order.len {
            mut s = conn["streams"][to_str(order[i])]
            def nw = int(s["send_window"]) + delta
            if nw > H2_MAX_WINDOW { return _h2_conn_fail(conn, H2_FLOW_CONTROL_ERROR, NET_EPROTO) }
            s["send_window"] = nw
            conn["streams"][to_str(order[i])] = s
            i += 1
         }
      }
      out = h2_settings_encode([], true)
      ;; New credit may unblock pending DATA.
      def fl = _h2_flush_all(conn)
      conn = fl["conn"]
      out = _h2_cat(out, fl["out"])
      return {"ok": true, "conn": conn, "out": out, "completed": []}
   }
   if typ == H2_PING {
      if id != 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      conn["ctrl_frames"] = int(conn.get("ctrl_frames", 0)) + 1
      if int(conn["ctrl_frames"]) > H2_MAX_CTRL_FRAMES { return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW) }
      if payload.len != 8 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
      if (flags & H2_FLAG_ACK) != 0 {
         mut pings = conn["pings"].append(payload)
         if pings.len > H2_MAX_PINGS {
            mut trimmed = []
            mut pi = pings.len - H2_MAX_PINGS
            while pi < pings.len { trimmed = trimmed.append(pings[pi]) pi += 1 }
            pings = trimmed
         }
         conn["pings"] = pings
         return {"ok": true, "conn": conn, "out": [], "completed": []}
      }
      return {"ok": true, "conn": conn, "out": h2_frame_encode(H2_PING, H2_FLAG_ACK, 0, payload), "completed": []}
   }
   if typ == H2_GOAWAY {
      if id != 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      if payload.len < 8 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
      conn["goaway"] = true
      conn["goaway_last"] = _h2_be32(payload, 0) & H2_MAX_WINDOW
      conn["goaway_error"] = _h2_be32(payload, 4)
      mut completed = []
      def order = conn["order"]
      mut i = 0
      while i < order.len {
         mut s = conn["streams"][to_str(order[i])]
         if int(order[i]) > int(conn["goaway_last"]) && s["state"] != "closed" {
            s["state"] = "closed"
            s["refused"] = true
            s["pending"] = []
            s["pending_end"] = false
            conn["streams"][to_str(order[i])] = s
            completed = completed.append(order[i])
         }
         i += 1
      }
      return {"ok": true, "conn": conn, "out": [], "completed": completed}
   }
   if typ == H2_WINDOW_UPDATE {
      if payload.len != 4 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
      def inc = _h2_be32(payload, 0) & H2_MAX_WINDOW
      if id == 0 {
         if inc == 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
         def nw = int(conn["send_window"]) + inc
         if nw > H2_MAX_WINDOW { return _h2_conn_fail(conn, H2_FLOW_CONTROL_ERROR, NET_EPROTO) }
         conn["send_window"] = nw
      } else {
         mut s = _h2_stream_of(conn, id)
         if s.len == 0 {
            if id >= int(conn["next_stream"]) { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
            return {"ok": true, "conn": conn, "out": [], "completed": []}
         }
         if s["state"] == "closed" { return {"ok": true, "conn": conn, "out": [], "completed": []} }
         if inc == 0 {
            s["state"] = "closed"
            s["reset"] = H2_PROTOCOL_ERROR
            conn["streams"][to_str(id)] = s
            return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_PROTOCOL_ERROR), "completed": [id]}
         }
         def nw = int(s["send_window"]) + inc
         if nw > H2_MAX_WINDOW {
            s["state"] = "closed"
            s["reset"] = H2_FLOW_CONTROL_ERROR
            conn["streams"][to_str(id)] = s
            return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_FLOW_CONTROL_ERROR), "completed": [id]}
         }
         s["send_window"] = nw
         conn["streams"][to_str(id)] = s
      }
      def fl = _h2_flush_all(conn)
      return {"ok": true, "conn": fl["conn"], "out": fl["out"], "completed": []}
   }
   if typ == H2_PRIORITY {
      if id == 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      conn["ctrl_frames"] = int(conn.get("ctrl_frames", 0)) + 1
      if int(conn["ctrl_frames"]) > H2_MAX_CTRL_FRAMES { return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW) }
      if payload.len != 5 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
      return {"ok": true, "conn": conn, "out": [], "completed": []}
   }
   if typ == H2_RST_STREAM {
      if id == 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      conn["rst_count"] = int(conn.get("rst_count", 0)) + 1
      if int(conn["rst_count"]) > H2_MAX_RST_FRAMES { return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW) }
      if payload.len != 4 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
      mut s = _h2_stream_of(conn, id)
      if s.len == 0 {
         if id >= int(conn["next_stream"]) { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
         return {"ok": true, "conn": conn, "out": [], "completed": []}
      }
      s["state"] = "closed"
      s["reset"] = _h2_be32(payload, 0)
      s["pending"] = []
      s["pending_end"] = false
      conn["streams"][to_str(id)] = s
      return {"ok": true, "conn": conn, "out": [], "completed": [id]}
   }
   if typ == H2_PUSH_PROMISE {
      ;; We advertise SETTINGS_ENABLE_PUSH=0, so any PUSH_PROMISE is a connection error.
      return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO)
   }
   if typ == H2_HEADERS {
      if id == 0 || (id & 1) == 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      mut s = _h2_stream_of(conn, id)
      if s.len == 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      mut p = 0
      mut end = payload.len
      if (flags & H2_FLAG_PADDED) != 0 {
         if payload.len < 1 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
         def pad = int(payload[0]) & 255
         p = 1
         if pad > payload.len - 1 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
         end = payload.len - pad
      }
      if (flags & H2_FLAG_PRIORITY) != 0 {
         if end - p < 5 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
         p += 5
      }
      if p > end { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
      if s["state"] == "closed" || s["state"] == "half-closed-remote" || bool(s["ended"]) {
         return _h2_conn_fail(conn, H2_STREAM_CLOSED, NET_EPROTO)
      }
      def frag = _h2_sub(payload, p, end)
      if (flags & H2_FLAG_END_HEADERS) == 0 {
         conn["continuation"] = id
         conn["cont_block"] = frag
         conn["cont_flags"] = flags
         conn["cont_frames"] = 1
         return {"ok": true, "conn": conn, "out": [], "completed": []}
      }
      return _h2_headers_done(conn, id, frag, flags)
   }
   if typ == H2_CONTINUATION {
      if id == 0 || id != int(conn["continuation"]) { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      conn["cont_frames"] = int(conn.get("cont_frames", 0)) + 1
      if int(conn["cont_frames"]) > H2_MAX_CONT_FRAMES { return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW) }
      def block = _h2_cat(conn["cont_block"], payload)
      if block.len > H2_MAX_HEADER_BLOCK { return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW) }
      if (flags & H2_FLAG_END_HEADERS) == 0 {
         conn["cont_block"] = block
         return {"ok": true, "conn": conn, "out": [], "completed": []}
      }
      def first_flags = int(conn["cont_flags"])
      conn["continuation"] = 0
      conn["cont_frames"] = 0
      conn["cont_block"] = []
      return _h2_headers_done(conn, id, block, first_flags)
   }
   if typ == H2_DATA {
      if id == 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      mut s = _h2_stream_of(conn, id)
      if s.len == 0 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
      def wire = payload.len
      mut p = 0
      mut end = payload.len
      if (flags & H2_FLAG_PADDED) != 0 {
         if payload.len < 1 { return _h2_conn_fail(conn, H2_FRAME_SIZE_ERROR, NET_EPROTO) }
         def pad = int(payload[0]) & 255
         if pad > payload.len - 1 { return _h2_conn_fail(conn, H2_PROTOCOL_ERROR, NET_EPROTO) }
         p = 1
         end = payload.len - pad
      }
      ;; Flow control counts the whole payload including padding.
      if wire > int(conn["recv_window"]) || wire > int(s["recv_window"]) { return _h2_conn_fail(conn, H2_FLOW_CONTROL_ERROR, NET_EPROTO) }
      conn["recv_window"] = int(conn["recv_window"]) - wire
      s["recv_window"] = int(s["recv_window"]) - wire
      if s["state"] == "closed" || s["state"] == "half-closed-remote" || bool(s["ended"]) {
         return _h2_conn_fail(conn, H2_STREAM_CLOSED, NET_EPROTO)
      }
      if !bool(s["headers_seen"]) {
         s["state"] = "closed"
         s["reset"] = H2_PROTOCOL_ERROR
         conn["streams"][to_str(id)] = s
         return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_PROTOCOL_ERROR), "completed": [id]}
      }
      if (s["method"] == "HEAD" || int(s["status"]) == 204 || int(s["status"]) == 304) && end > p {
         s["state"] = "closed"
         s["reset"] = H2_PROTOCOL_ERROR
         conn["streams"][to_str(id)] = s
         return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_PROTOCOL_ERROR), "completed": [id]}
      }
      if int(s["body_len"]) + (end - p) > int(conn["max_body"]) {
         s["state"] = "closed"
         s["reset"] = H2_CANCEL
         s["overflow"] = true
         conn["streams"][to_str(id)] = s
         return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_CANCEL), "completed": [id], "overflow": true}
      }
      if end > p {
         s["body_chunks"] = s["body_chunks"].append(_h2_sub(payload, p, end))
      } elif (flags & H2_FLAG_END_STREAM) == 0 {
         conn["empty_data"] = int(conn.get("empty_data", 0)) + 1
         if int(conn["empty_data"]) > H2_MAX_EMPTY_DATA { return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW) }
      }
      s["body_len"] = int(s["body_len"]) + (end - p)
      mut out = []
      mut completed = []
      if (flags & H2_FLAG_END_STREAM) != 0 {
         def fin = _h2_finish_stream(conn, s)
         if !fin["ok"] {
            s["state"] = "closed"
            s["reset"] = H2_PROTOCOL_ERROR
            conn["streams"][to_str(id)] = s
            return {"ok": true, "conn": conn, "out": _h2_rst(id, H2_PROTOCOL_ERROR), "completed": [id]}
         }
         s = fin["stream"]
         completed = [id]
      } elif int(s["recv_window"]) < int(conn["local_window"]) / 2 {
         def inc = int(conn["local_window"]) - int(s["recv_window"])
         out = _h2_cat(out, h2_frame_encode(H2_WINDOW_UPDATE, 0, id, _h2_u32([], inc)))
         s["recv_window"] = int(conn["local_window"])
      }
      conn["streams"][to_str(id)] = s
      ;; Replenish the connection window once half is consumed.
      def conn_target = int(conn["local_window"]) > H2_DEFAULT_WINDOW ? int(conn["local_window"]) : H2_DEFAULT_WINDOW
      if int(conn["recv_window"]) < conn_target / 2 {
         def inc = conn_target - int(conn["recv_window"])
         out = _h2_cat(out, h2_frame_encode(H2_WINDOW_UPDATE, 0, 0, _h2_u32([], inc)))
         conn["recv_window"] = conn_target
      }
      return {"ok": true, "conn": conn, "out": out, "completed": completed}
   }
   ;; Unknown frame types are ignored (RFC 9113 4.1).
   {"ok": true, "conn": conn, "out": [], "completed": []}
}

fn _h2_flush_all(dict conn) dict {
   mut out = []
   def order = conn["order"]
   mut i = 0
   while i < order.len {
      mut s = conn["streams"][to_str(order[i])]
      if s["state"] != "closed" && s["state"] != "half-closed-local" && (s["pending"].len > 0 || bool(s["pending_end"])) {
         def fl = _h2_flush_stream(conn, s)
         out = _h2_cat(out, fl["out"])
         conn = fl["conn"]
         conn["streams"][to_str(order[i])] = fl["stream"]
      }
      i += 1
   }
   {"conn": conn, "out": out}
}

fn h2_feed(dict conn, list data) dict {
   "Feed arbitrary server bytes. Returns {ok, conn, out, completed}; on failure `out` carries GOAWAY and the connection is closed."
   if bool(conn["closed"]) { return {"ok": false, "error": int(conn["error"]), "conn": conn, "out": [], "completed": []} }
   if int(conn["buffer"].len) + data.len > H2_MAX_HEADER_BLOCK + 4 * H2_DEFAULT_FRAME {
      return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW)
   }
   mut buf = _h2_cat(conn["buffer"], data)
   mut pos = 0
   mut out = []
   mut completed = []
   mut frames = 0
   while true {
      def f = h2_frame_parse(buf, pos, int(conn["local_frame"]))
      if !f["ok"] {
         if int(f["error"]) == NET_EAGAIN { break }
         return _h2_conn_fail(conn, int(f.get("h2_error", H2_PROTOCOL_ERROR)), int(f["error"]))
      }
      pos = int(f["consumed"])
      def r = _h2_handle_frame(conn, f)
      conn = r["conn"]
      out = _h2_cat(out, r["out"])
      if !r["ok"] { return {"ok": false, "error": int(r["error"]), "h2_error": int(r["h2_error"]), "conn": conn, "out": out, "completed": completed} }
      completed = _h2_cat(completed, r["completed"])
      frames += 1
      if frames > 100000 { return _h2_conn_fail(conn, H2_ENHANCE_YOUR_CALM, NET_EOVERFLOW) }
   }
   conn["buffer"] = _h2_sub(buf, pos, buf.len)
   {"ok": true, "error": NET_OK, "conn": conn, "out": out, "completed": completed}
}

fn h2_response(dict conn, int stream) dict {
   "Snapshot of a stream: status, lowercase headers dict(duplicates joined), header list, body string, trailers."
   def s = _h2_stream_of(conn, stream)
   if s.len == 0 { return {"ok": false, "error": NET_EINVAL} }
   mut headers = dict()
   mut i = 0
   while i < s["headers"].len {
      def h = s["headers"][i]
      def k = to_str(h[0])
      if headers.has(k) { headers[k] = to_str(headers[k]) + (k == "set-cookie" ? "\n" : ", ") + to_str(h[1]) }
      else { headers[k] = to_str(h[1]) }
      i += 1
   }
   mut list<int> body = list(int(s["body_len"]))
   mut offset = 0
   i = 0
   while i < s["body_chunks"].len {
      def chunk = s["body_chunks"][i]
      mut j = 0
      while j < chunk.len { body[offset] = int(chunk[j]) & 255 offset += 1 j += 1 }
      i += 1
   }
   {"ok": true, "stream": stream, "status": int(s["status"]), "headers": headers,
      "header_list": s["headers"], "trailers": s["trailers"], "body": bytes_to_str(body),
      "complete": bool(s["ended"]) || s["state"] == "closed", "ended": bool(s["ended"]),
      "reset": int(s["reset"]), "refused": bool(s["refused"]),
      "overflow": bool(s["overflow"]), "state": s["state"]}
}

;; TLS driver
;; Abort a TLS-carried exchange after a failed I/O step. TLS closes the fd and
;; wipes the session itself on its own record failures ("closed"); every
;; other failure still owes an explicit close.
fn _h2_tls_abort(int fd, dict session, dict io) {
   if !bool(io.get("closed", false)) { _=tls13_close(fd, session) }
}

fn _h2_tls_send(int fd, dict session, list bytes) dict {
   mut s = session
   mut pos = 0
   while pos < bytes.len {
      mut n = bytes.len - pos
      if n > 16384 { n = 16384 }
      def w = tls13_write_application(fd, s, _h2_sub(bytes, pos, pos + n))
      if !w["ok"] { return w }
      s = w["session"]
      pos += n
   }
   {"ok": true, "session": s}
}

fn _h2_remaining_ms(int deadline_ns) int {
   if deadline_ns <= 0 { return 0 }
   def left = deadline_ns - sysclock.monotonic_ns()
   if left <= 0 { return 0 }
   def ms = (left + 999999) / 1000000
   ms > 2147483647 ? 2147483647 : ms
}

fn h2_client_request_fd(int fd, dict session, str host, str method, str path, list headers=[], str body="", int max_body=67108864, int deadline_ns=0) dict {
   "Run one request over an established TLS 1.3 session that negotiated ALPN h2. Closes fd when done."
   if fd < 0 { return {"ok": false, "error": NET_EINVAL} }
   if session.get("alpn", "") != "h2" {
      _=tls13_close(fd, session)
      return {"ok": false, "error": NET_EUNSUP}
   }
   mut conn = h2_connection_new(max_body, 65536, 1048576)
   def req = h2_request(conn, method, host, path, headers, body, "https")
   if !req["ok"] { _=tls13_close(fd, session) return {"ok": false, "error": int(req["error"])} }
   conn = req["conn"]
   def sid = int(req["stream"])
   if deadline_ns > 0 {
      def left = _h2_remaining_ms(deadline_ns)
      if left <= 0 { _=tls13_close(fd, session) return {"ok": false, "error": NET_ETIMEDOUT} }
      if socket_set_timeout_ms(fd, left) < 0 { _=tls13_close(fd, session) return {"ok": false, "error": NET_EPROTO} }
   }
   mut sent = _h2_tls_send(fd, session, _h2_cat(h2_client_preface(conn), req["out"]))
   if !sent["ok"] {
      _h2_tls_abort(fd, session, sent)
      return {"ok": false, "error": deadline_ns > 0 && _h2_remaining_ms(deadline_ns) <= 0 ? NET_ETIMEDOUT : int(sent["error"])}
   }
   session = sent["session"]
   mut rounds = 0
   while rounds < 1000000 {
      if deadline_ns > 0 {
         def left = _h2_remaining_ms(deadline_ns)
         if left <= 0 { _=tls13_close(fd, session) return {"ok": false, "error": NET_ETIMEDOUT} }
         if socket_set_timeout_ms(fd, left) < 0 { _=tls13_close(fd, session) return {"ok": false, "error": NET_EPROTO} }
      }
      def rec = tls13_read_application(fd, session)
      if !rec["ok"] {
         _h2_tls_abort(fd, session, rec)
         return {"ok": false, "error": deadline_ns > 0 && _h2_remaining_ms(deadline_ns) <= 0 ? NET_ETIMEDOUT : int(rec["error"])}
      }
      session = rec["session"]
      def typ = int(rec["type"])
      if typ == 23 {
         def fed = h2_feed(conn, rec["content"])
         conn = fed["conn"]
         def s = _h2_stream_of(conn, sid)
         if fed["out"].len > 0 {
            sent = _h2_tls_send(fd, session, fed["out"])
            if !sent["ok"] {
               _h2_tls_abort(fd, session, sent)
               if !fed["ok"] { return {"ok": false, "error": int(fed["error"]), "h2_error": int(fed["h2_error"])} }
               return {"ok": false, "error": bool(s["overflow"]) ? NET_EOVERFLOW : deadline_ns > 0 && _h2_remaining_ms(deadline_ns) <= 0 ? NET_ETIMEDOUT : int(sent["error"])}
            }
            if sent["ok"] { session = sent["session"] }
         }
         if !fed["ok"] { _=tls13_close(fd, session) return {"ok": false, "error": int(fed["error"]), "h2_error": int(fed["h2_error"])} }
         ;; A response snapshot concatenates body chunks; only materialize the
         ;; final body once, after END_STREAM or a terminal stream error.
         if bool(s["refused"]) { _=tls13_close(fd, session) return {"ok": false, "error": NET_EPROTO, "h2_error": H2_REFUSED_STREAM} }
         if bool(s["overflow"]) { _=tls13_close(fd, session) return {"ok": false, "error": NET_EOVERFLOW, "h2_error": H2_CANCEL} }
         if int(s["reset"]) >= 0 { _=tls13_close(fd, session) return {"ok": false, "error": NET_EPROTO, "h2_error": int(s["reset"])} }
         if bool(s["ended"]) {
            _=tls13_close(fd, session)
            def r = h2_response(conn, sid)
            r["ok"] = true
            return r
         }
      } elif typ == 21 {
         _=tls13_close(fd, session)
         return {"ok": false, "error": NET_EBADRESP}
      }
      rounds += 1
   }
   _=tls13_close(fd, session)
   {"ok": false, "error": NET_ETIMEDOUT}
}

fn h2_client_request(str host, int port, str method, str path, list headers=[], str body="", list roots=[], int timeout_ms=10000, int max_body=67108864) dict {
   "HTTPS request over HTTP/2: TCP connect, TLS 1.3 handshake with ALPN h2, one request. Returns h2_response dict with ok."
   if host.len == 0 || port <= 0 || port > 65535 || timeout_ms <= 0 || max_body < 0 || max_body > 67108864 {
      return {"ok": false, "error": NET_EINVAL}
   }
   def deadline_ns = sysclock.monotonic_ns() + timeout_ms * 1000000
   def ip = gethostbyname(host)
   if ip == 0 { return {"ok": false, "error": NET_EINVAL, "stage": "resolve_host"} }
   def connect_left = _h2_remaining_ms(deadline_ns)
   if connect_left <= 0 { return {"ok": false, "error": NET_ETIMEDOUT} }
   def fd = socket_connect_ip(ipv4_format(ip), port, connect_left)
   if fd < 0 { return {"ok": false, "error": NET_ETIMEDOUT, "stage": "tcp_connect"} }
   def handshake_left = _h2_remaining_ms(deadline_ns)
   if handshake_left <= 0 { close_socket(fd) return {"ok": false, "error": NET_ETIMEDOUT} }
   if socket_set_timeout_ms(fd, handshake_left) < 0 { close_socket(fd) return {"ok": false, "error": NET_EPROTO} }
   def hs = tls13_client_handshake(fd, host, roots, "h2", handshake_left)
   if !hs["ok"] { return {"ok": false, "error": int(hs["error"]), "stage": hs.get("stage", "tls_handshake")} }
   if to_str(hs["alpn"]) != "h2" { _=tls13_close(fd, hs["session"]) return {"ok": false, "error": NET_EUNSUP} }
   if _h2_remaining_ms(deadline_ns) <= 0 { _=tls13_close(fd, hs["session"]) return {"ok": false, "error": NET_ETIMEDOUT} }
   mut authority = host
   if port != 443 { authority = host + ":" + to_str(port) }
   h2_client_request_fd(fd, hs["session"], authority, method, path, headers, body, max_body, deadline_ns)
}
