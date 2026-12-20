;; Keywords: net gopher rfc1436 menu retrieval
;; Native Gopher TCP client and defensive menu parser.
;; References:
;; - core.os.net
;; - RFC 1436
module core.os.net.gopher(gopher_parse_menu, gopher_fetch, gopher_fetch_item,
   gopher_selector)
use core
use core.str (_substr)
use core.str (find)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, write_socket_all, read_socket, close_socket)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EOVERFLOW)

def GOPHER_MAX_RESPONSE = 8388608
def GOPHER_MAX_ITEMS = 10000

fn _gopher_sub(str s, int a, int b) str { _substr(s, a, b) }

fn _gopher_fail(int code, str message) dict {
   {"ok": false, "error": code, "message": message, "items": [], "body": ""}
}

fn gopher_parse_menu(str raw, int max_items=GOPHER_MAX_ITEMS) dict {
   "Parse RFC 1436 menu records; terminal dot line is not exposed as an item."
   if raw.len > GOPHER_MAX_RESPONSE || max_items < 0 || max_items > GOPHER_MAX_ITEMS {
      return _gopher_fail(NET_EOVERFLOW, "menu input limit exceeded")
   }
   mut items = []
   mut pos = 0
   mut terminated = false
   while pos < raw.len {
      mut end = pos
      while end < raw.len && load8(raw, end) != 10 { end += 1 }
      if end == raw.len { return _gopher_fail(NET_EPROTO, "unterminated menu line") }
      mut line_end = end
      if line_end > pos && load8(raw, line_end - 1) == 13 { line_end -= 1 }
      def line = _gopher_sub(raw, pos, line_end)
      pos = end + 1
      if line == "." {
         terminated = true
         break
      }
      if line.len == 0 {
         pos = end + 1
      } else {
         if line.len < 2 { return _gopher_fail(NET_EPROTO, "short menu entry") }
         def kind = _gopher_sub(line, 0, 1)
         def first = find(_gopher_sub(line, 1, line.len), "\t")
         if first < 0 { return _gopher_fail(NET_EPROTO, "menu entry missing selector") }
         def display = _gopher_sub(line, 1, first + 1)
         def rest0 = _gopher_sub(line, first + 2, line.len)
         def second = find(rest0, "\t")
         if second < 0 { return _gopher_fail(NET_EPROTO, "menu entry missing host") }
         def selector = _gopher_sub(rest0, 0, second)
         def rest1 = _gopher_sub(rest0, second + 1, rest0.len)
         def third = find(rest1, "\t")
         if third < 0 { return _gopher_fail(NET_EPROTO, "menu entry missing port") }
         def host = _gopher_sub(rest1, 0, third)
         def port_s = _gopher_sub(rest1, third + 1, rest1.len)
         if find(port_s, "\t") >= 0 { return _gopher_fail(NET_EPROTO, "extra menu fields") }
         if host.len == 0 || port_s.len == 0 || port_s.len > 5 { return _gopher_fail(NET_EPROTO, "invalid menu destination") }
         mut port = 0
         mut i = 0
         while i < port_s.len {
            def c = load8(port_s, i)
            if c < 48 || c > 57 || port > 6553 { return _gopher_fail(NET_EPROTO, "invalid menu port") }
            port = port * 10 + c - 48
            i += 1
         }
         if port < 1 || port > 65535 { return _gopher_fail(NET_EPROTO, "menu port out of range") }
         if kind != "0" && kind != "1" && kind != "7" && kind != "9" && kind != "i" && kind != "3" && kind != "5" && kind != "h" {
            return _gopher_fail(NET_EPROTO, "unsupported menu item type")
         }
         items = items.append({"type": kind, "display": display, "selector": selector,
               "host": host, "port": port, "navigable": kind != "i" && kind != "3"})
         if items.len > max_items || items.len > GOPHER_MAX_ITEMS { return _gopher_fail(NET_EOVERFLOW, "menu item limit exceeded") }
      }
   }
   if !terminated { return _gopher_fail(NET_EPROTO, "menu lacks terminator") }
   {"ok": true, "error": NET_OK, "message": "", "items": items, "body": ""}
}

fn gopher_selector(str selector) str {
   "Reject line breaks and NUL in a selector before the CRLF request terminator is added."
   mut i = 0
   while i < selector.len {
      def c = load8(selector, i)
      if c == 0 || c == 10 || c == 13 { return "" }
      i += 1
   }
   selector
}

fn gopher_fetch(str host, str selector="", int port=70, int timeout_ms=10000, int max_bytes=GOPHER_MAX_RESPONSE) dict {
   "Fetch a Gopher selector over a bounded native TCP connection."
   def safe = gopher_selector(selector)
   if safe != selector || port < 1 || port > 65535 || max_bytes <= 0 || max_bytes > GOPHER_MAX_RESPONSE {
      return _gopher_fail(NET_EINVAL, "invalid Gopher request")
   }
   def fd = socket_connect(host, port)
   if fd < 0 { return _gopher_fail(NET_EIO, "Gopher connect failed") }
   _ = socket_set_timeout_ms(fd, timeout_ms)
   def wrote = write_socket_all(fd, safe + "\r\n")
   if wrote != safe.len + 2 { _ = close_socket(fd) return _gopher_fail(NET_EIO, "Gopher request write failed") }
   mut body = ""
   while body.len < max_bytes {
      def want = (max_bytes - body.len) < 4096 ? (max_bytes - body.len) : 4096
      def part = read_socket(fd, want)
      if part.len == 0 { break }
      body = body + part
   }
   _ = close_socket(fd)
   if body.len >= max_bytes { return _gopher_fail(NET_EOVERFLOW, "Gopher response limit reached") }
   {"ok": true, "error": NET_OK, "message": "", "body": body, "items": []}
}

fn gopher_fetch_item(dict item, int timeout_ms=10000, int max_bytes=GOPHER_MAX_RESPONSE) dict {
   if !item.get("navigable", false) { return _gopher_fail(NET_EINVAL, "menu item is not navigable") }
   gopher_fetch(to_str(item.get("host", "")), to_str(item.get("selector", "")),
      int(item.get("port", 70)), timeout_ms, max_bytes)
}

#main {
   def menu = gopher_parse_menu("0Readme\t/readme\texample.org\t70\r\n1Docs\t/docs\texample.org\t70\r\n.\r\n")
   assert(menu.get("ok", false) && menu.get("items", []).len == 2, "parse Gopher menu")
   assert(menu.get("items", []).get(0).get("type", "") == "0", "text item type")
   assert(!gopher_parse_menu("0bad\t/x\thost\t99999\r\n.\r\n").get("ok", false), "reject bad port")
   assert(!gopher_parse_menu("1bad\t/x\thost\t70\r\n").get("ok", false), "require menu terminator")
   assert(gopher_selector("/ok\r\nQUIT") == "", "reject selector injection")
   print("✓ core.os.net.gopher self-test passed")
}
