;; Keywords: net dict rfc2229 dictionary text protocol
;; RFC 2229 response parser and bounded synchronous client.
;; References:
;; - core.os.net
;; - RFC 2229
module core.os.net.dict(dict_parse_reply, dict_connect, dict_define, dict_match, dict_close)
use core
use core.str (_substr)
use core.str (strip, find)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, write_socket_all, read_socket, close_socket)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EOVERFLOW)

def DICT_MAX_REPLY = 1048576
def DICT_MAX_LINES = 20000

fn _dict_starts_text_block(int code) bool {
   code == 110 || code == 111 || code == 112 || code == 113 || code == 114 || code == 151 || code == 152
}

fn _dict_parse_status_code(str line) int {
   if line.len < 3 { return -1 }
   def d0 = load8(line, 0)
   def d1 = load8(line, 1)
   def d2 = load8(line, 2)
   if d0 < 48 || d0 > 57 || d1 < 48 || d1 > 57 || d2 < 48 || d2 > 57 { return -1 }
   if line.len > 3 {
      def d3 = load8(line, 3)
      if d3 != 32 && d3 != 13 && d3 != 10 { return -1 }
   }
   (d0 - 48) * 100 + (d1 - 48) * 10 + (d2 - 48)
}

fn dict_parse_reply(str raw) dict {
   "Parse a bounded sequence of RFC 2229 status/data lines."
   if raw.len < 5 || raw.len > DICT_MAX_REPLY { return {"ok": false, "error": NET_EPROTO, "code": 0} }
   mut lines = []
   mut pos = 0
   mut first_code = -1
   mut last_code = -1
   mut in_text = false
   mut done = false
   while pos < raw.len {
      mut end = pos
      while end + 1 < raw.len && !(load8(raw, end) == 13 && load8(raw, end + 1) == 10) { end += 1 }
      if end + 1 >= raw.len { return {"ok": false, "error": NET_EPROTO, "code": 0} }
      def line = _substr(raw, pos, end)
      if in_text {
         if line == "." { in_text = false }
         lines = lines.append(line)
         if lines.len > DICT_MAX_LINES { return {"ok": false, "error": NET_EOVERFLOW, "code": 0} }
         pos = end + 2
         continue
      }
      if line.len < 3 { return {"ok": false, "error": NET_EPROTO, "code": 0} }
      mut code = 0
      mut i = 0
      while i < 3 {
         def c = load8(line, i)
         if c < 48 || c > 57 { return {"ok": false, "error": NET_EPROTO, "code": 0} }
         code = code * 10 + c - 48
         i += 1
      }
      if line.len > 3 && load8(line, 3) != 32 { return {"ok": false, "error": NET_EPROTO, "code": 0} }
      if first_code < 0 { first_code = code }
      last_code = code
      if _dict_starts_text_block(code) {
         in_text = true
         done = false
      } elif code >= 200 && code < 600 {
         done = true
      }
      lines = lines.append(line)
      if lines.len > DICT_MAX_LINES { return {"ok": false, "error": NET_EOVERFLOW, "code": 0} }
      pos = end + 2
      if done && pos == raw.len { break }
   }
   if !done || in_text { return {"ok": false, "error": NET_EPROTO, "code": 0} }
   {"ok": true, "error": NET_OK, "code": first_code, "terminal_code": last_code, "lines": lines, "text": strip(raw)}
}

fn _dict_read_line(dict session, int max_line=8192) dict {
   def fd = int(session.get("fd", -1))
   if fd < 0 { return {"ok": false, "line": "", "session": session} }
   mut buf = to_str(session.get("rxbuf", ""))
   mut at = find(buf, "\r\n")
   while at < 0 {
      if buf.len >= max_line { return {"ok": false, "line": "", "session": session.set("rxbuf", "")} }
      def chunk = read_socket(fd, 4096)
      if !is_str(chunk) || chunk.len == 0 {
         return {"ok": false, "line": "", "session": session.set("rxbuf", "")}
      }
      buf = buf + chunk
      at = find(buf, "\r\n")
   }
   def end = at + 2
   if end > max_line { return {"ok": false, "line": "", "session": session.set("rxbuf", "")} }
   {"ok": true, "line": _substr(buf, 0, end),
      "session": session.set("rxbuf", _substr(buf, end, buf.len))}
}

fn dict_connect(str host, int port=2628, int timeout_ms=10000) dict {
   if host.len == 0 || port < 1 || port > 65535 { return {"ok": false, "error": NET_EINVAL, "fd": -1} }
   def fd = socket_connect(host, port)
   if fd < 0 { return {"ok": false, "error": NET_EIO, "fd": -1} }
   _ = socket_set_timeout_ms(fd, timeout_ms)
   mut session = {"ok": true, "error": NET_OK, "fd": fd, "host": host, "port": port,
      "timeout_ms": timeout_ms, "closed": false, "rxbuf": ""}
   def row = _dict_read_line(session)
   if !row.get("ok", false) {
      _ = close_socket(fd)
      return {"ok": false, "error": NET_EPROTO, "fd": -1}
   }
   session = row.get("session", session)
   def parsed = dict_parse_reply(to_str(row.get("line", "")))
   if !parsed.get("ok", false) || int(parsed.get("code", 0)) != 220 {
      _ = close_socket(fd)
      return {"ok": false, "error": NET_EPROTO, "fd": -1}
   }
   session
}

fn _dict_quote(str s) str {
   if s.len == 0 || s.len > 255 || find(s, "\r") >= 0 || find(s, "\n") >= 0 { return "" }
   mut out = "\""
   mut i = 0
   while i < s.len {
      def c = load8(s, i)
      if c<32||c==127 { return "" }
      if c == 34 || c == 92 { out = out + "\\" }
      out = out + _substr(s, i, i + 1)
      i += 1
   }
   out + "\""
}

fn _dict_query(dict session, str command, str word, str db="*") dict {
   def fd = int(session.get("fd", -1))
   def qword = _dict_quote(word)
   def qdb = _dict_quote(db)
   if fd < 0 || qword.len == 0 || qdb.len == 0 { return {"ok": false, "error": NET_EINVAL, "session": session} }
   def wire = command + " " + qdb + " " + qword + "\r\n"
   if write_socket_all(fd, wire) != wire.len { _ = dict_close(session) return {"ok": false, "error": NET_EIO, "session": session} }
   mut cur = session
   mut response = ""
   mut total = 0
   mut lines = 0
   mut in_text = false
   mut terminal = false
   while total < DICT_MAX_REPLY && lines < DICT_MAX_LINES {
      def row = _dict_read_line(cur)
      if !row.get("ok", false) { break }
      cur = row.get("session", cur)
      def line = to_str(row.get("line", ""))
      if line.len == 0 { break }
      response = response + line
      total += line.len
      lines += 1
      if in_text {
         if line == ".\r\n" { in_text = false }
      } else {
         def c = _dict_parse_status_code(line)
         if _dict_starts_text_block(c) { in_text = true }
         elif c == 250 || c == 552 || c == 550 || c == 500 || c == 501 || c == 502 || c == 503 || c == 420 || c == 421 {
            terminal = true
            break
         }
      }
   }
   if !terminal { _ = dict_close(cur) return {"ok": false, "error": NET_EPROTO, "session": cur} }
   def parsed = dict_parse_reply(response)
   {"ok": parsed.get("ok", false), "error": parsed.get("error", NET_EPROTO),
      "code": parsed.get("code", 0), "response": response, "session": cur}
}

fn dict_define(dict session, str word, str database="*") dict { _dict_query(session, "DEFINE", word, database) }

fn dict_match(dict session, str word, str database="*", str strategy="exact") dict {
   if strategy.len == 0 || strategy.len > 64 { return {"ok": false, "error": NET_EINVAL, "session": session} }
   mut si = 0
   while si < strategy.len {
      def sc = load8(strategy, si)
      if sc <= 32 || sc == 127 { return {"ok": false, "error": NET_EINVAL, "session": session} }
      si += 1
   }
   ;; RFC 2229 MATCH takes strategy before database and word.
   def fd = int(session.get("fd", -1))
   def qword = _dict_quote(word)
   def qdb = _dict_quote(database)
   if fd < 0 || qword.len == 0 || qdb.len == 0 { return {"ok": false, "error": NET_EINVAL, "session": session} }
   def wire = "MATCH " + strategy + " " + qdb + " " + qword + "\r\n"
   if write_socket_all(fd, wire) != wire.len { _ = dict_close(session) return {"ok": false, "error": NET_EIO, "session": session} }
   mut cur = session
   mut response = ""
   mut lines = 0
   mut in_text = false
   mut terminal = false
   while response.len < DICT_MAX_REPLY && lines < DICT_MAX_LINES {
      def row = _dict_read_line(cur)
      if !row.get("ok", false) { break }
      cur = row.get("session", cur)
      def line = to_str(row.get("line", ""))
      if line.len == 0 { break }
      response = response + line
      lines += 1
      if in_text {
         if line == ".\r\n" { in_text = false }
      } else {
         def c = _dict_parse_status_code(line)
         if _dict_starts_text_block(c) { in_text = true }
         elif c == 250 || c == 552 || c == 550 || c == 500 || c == 501 || c == 502 || c == 503 || c == 420 || c == 421 {
            terminal = true
            break
         }
      }
   }
   if !terminal { _ = dict_close(cur) return {"ok": false, "error": NET_EPROTO, "session": cur} }
   def parsed = dict_parse_reply(response)
   {"ok": parsed.get("ok", false), "error": parsed.get("error", NET_EPROTO),
      "code": parsed.get("code", 0), "response": response, "session": cur}
}

fn dict_close(dict session) dict {
   def fd = int(session.get("fd", -1))
   if fd >= 0 {
      _ = write_socket_all(fd, "QUIT\r\n")
      _ = close_socket(fd)
   }
   session.set("fd", -1).set("closed", true)
}

#main {
   def r = dict_parse_reply("220 dict ready\r\n")
   assert(r.get("ok", false) && int(r.get("code", 0)) == 220, "DICT status parser")
   def m = dict_parse_reply("150 1 definitions retrieved\r\n151 \"ny\" gcide \"GCIDE\"\r\nny (defn)\r\n.\r\n250 ok\r\n")
   assert(m.get("ok", false) && int(m.get("code", 0)) == 150 && int(m.get("terminal_code", 0)) == 250, "DICT multiline parser")
   assert(!dict_parse_reply("151 \"ny\" gcide \"GCIDE\"\r\nmissing dot\r\n250 ok\r\n").get("ok", false), "reject unterminated DICT text")
   assert(!dict_parse_reply("22x bad\r\n").get("ok", false), "reject malformed DICT code")
   print("✓ core.os.net.dict self-test passed")
}
