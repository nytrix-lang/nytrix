;; Keywords: net uri url rfc3986 parse redirect
;; Zero-copy RFC 3986 URI reference parser.
;; All components are returned as (offset, length) pairs into the input string;
;; uri_part() materialises a slice only when a caller asks for one. No socket
;; or DNS work happens here, so ny-fuzz can drive uri_parse directly.
;; Resolution, deadlines, TLS identity, and request redirects belong to callers;
;; preserve the original authority separately when resolving relative references.
;; References:
;; - RFC 3986 §3 (syntax components), §5.2 (reference resolution), §5.4 (examples)
;; - RFC 3986 §3.2.2 (host), §3.2.3 (port), §6.2.2.1 (case normalization)
module core.os.net.uri(uri_parse, uri_part, uri_port, uri_has_authority,
   uri_default_port, uri_remove_dot_segments, uri_resolve)
use core
use core.str (_substr)
use core.str (startswith, split)
use core.os.net.err (NET_OK, NET_EINVAL)
use core.str (ascii_is_digit, ascii_is_alpha)

fn _is_scheme_char(int c) bool {
   ascii_is_alpha(c) || ascii_is_digit(c) || c == 43 || c == 45 || c == 46
}

fn _has_ctl(str s) bool {
   mut i = 0
   while i < s.len {
      def c = load8(s, i) & 255
      if c <= 32 || c == 127 { return true }
      i += 1
   }
   false
}

fn _uri_hex(int c) bool {
   (c>=48 && c<=57) || (c>=65 && c<=70) || (c>=97 && c<=102)
}

fn _uri_percent_encoding_valid(str s) bool {
   mut i=0
   while i<s.len {
      if load8(s,i)==37 {
         if i+2>=s.len || !_uri_hex(load8(s,i+1)) || !_uri_hex(load8(s,i+2)) { return false }
         i+=3
      } else { i+=1 }
   }
   true
}

fn uri_default_port(str scheme) int {
   "Default port for a scheme(RFC 3986 §3.2.3); 0 when unknown."
   if scheme == "http" || scheme == "ws" { return 80 }
   if scheme == "https" || scheme == "wss" { return 443 }
   if scheme == "ftp" { return 21 }
   0
}

fn _new_uri() dict {
   {
      "ok": false, "error": NET_EINVAL,
      "scheme_off": -1, "scheme_len": 0,
      "auth_off": -1, "auth_len": 0,
      "userinfo_off": -1, "userinfo_len": 0,
      "host_off": -1, "host_len": 0,
      "path_off": -1, "path_len": 0,
      "query_off": -1, "query_len": 0,
      "fragment_off": -1, "fragment_len": 0,
      "port": 0, "explicit_port": false,
      "has_authority": false, "has_query": false, "has_fragment": false,
      "ipv6": false, "scheme": "", "host": ""
   }
}

fn uri_parse(str s) dict {
   "Parse an RFC 3986 URI-reference into offset/length components."
   mut u = _new_uri()
   if !is_str(s) || s.len == 0 { return u }
   if _has_ctl(s) || !_uri_percent_encoding_valid(s) { return u }
   def n = s.len
   mut p = 0
   mut scheme_len = 0
   ;; scheme = ALPHA *( ALPHA / DIGIT / "+" / "-" / "." ) ":"
   if ascii_is_alpha(load8(s, 0)) {
      mut q = 1
      while q < n && _is_scheme_char(load8(s, q)) { q += 1 }
      if q < n && load8(s, q) == 58 {
         scheme_len = q
         p = q + 1
      }
   }
   ;; A relative-path reference may not carry a colon in its first segment
   ;; (RFC 3986 §4.2 path-noscheme). This rejects "1http://host/" apart from
   ;; the scheme-without-alpha case handled above.
   if scheme_len == 0 {
      mut seg = 0
      while seg < n && load8(s, seg) != 47 && load8(s, seg) != 63 && load8(s, seg) != 35 {
         if load8(s, seg) == 58 { return u }
         seg += 1
      }
   }
   mut auth_off = -1
   mut auth_len = 0
   mut uinfo_off = -1
   mut uinfo_len = 0
   mut host_off = -1
   mut host_len = 0
   mut port = 0
   mut explicit_port = false
   mut ipv6 = false
   mut has_auth = false
   ;; authority = "//" [ userinfo "@" ] host [ ":" port ]
   if p + 1 < n && load8(s, p) == 47 && load8(s, p + 1) == 47 {
      has_auth = true
      auth_off = p + 2
      mut b = auth_off
      while b < n {
         def c = load8(s, b)
         if c == 47 || c == 63 || c == 35 { break }
         b += 1
      }
      auth_len = b - auth_off
      mut hp = auth_off
      mut at = -1
      mut i = auth_off
      while i < b {
         if load8(s, i) == 64 { at = i }
         i += 1
      }
      if at >= 0 {
         ;; RFC 3986 userinfo may be empty in the grammar, but an empty
         ;; userinfo marker is ambiguous for network clients and commonly
         ;; hides the real host in security checks. Reject it fail-closed.
         if at == auth_off { return u }
         uinfo_off = auth_off
         uinfo_len = at - auth_off
         hp = at + 1
      }
      if hp < b && load8(s, hp) == 91 {
         ;; IP-literal: "[" 1*( ... ) "]"
         mut close = hp + 1
         while close < b && load8(s, close) != 93 { close += 1 }
         if close >= b { return u }
         host_off = hp + 1
         host_len = close - hp - 1
         if host_len == 0 { return u }
         ipv6 = true
         if close + 1 < b {
            if load8(s, close + 1) != 58 { return u }
            mut j = close + 2
            if j >= b { return u }
            mut pv = 0
            while j < b {
               def c = load8(s, j)
               if !ascii_is_digit(c) { return u }
               def digit = c - 48
               if pv > 6553 || (pv == 6553 && digit > 5) { return u }
               pv = pv * 10 + digit
               j += 1
            }
            port = pv
            explicit_port = true
         }
      } else {
         mut colon = -1
         mut i2 = hp
         while i2 < b {
            if load8(s, i2) == 58 {
               if colon >= 0 { return u }
               colon = i2
            }
            i2 += 1
         }
         if colon >= 0 {
            host_off = hp
            host_len = colon - hp
            if host_len == 0 { return u }
            mut j2 = colon + 1
            if j2 >= b { return u }
            mut pv2 = 0
            while j2 < b {
               def c2 = load8(s, j2)
               if !ascii_is_digit(c2) { return u }
               def digit2 = c2 - 48
               if pv2 > 6553 || (pv2 == 6553 && digit2 > 5) { return u }
               pv2 = pv2 * 10 + digit2
               j2 += 1
            }
            port = pv2
            explicit_port = true
         } else {
            host_off = hp
            host_len = b - hp
         }
      }
      p = b
   }
   mut path_off = p
   mut q2 = p
   while q2 < n && load8(s, q2) != 63 && load8(s, q2) != 35 { q2 += 1 }
   def path_len = q2 - p
   p = q2
   mut has_query = false
   mut query_off = -1
   mut query_len = 0
   if p < n && load8(s, p) == 63 {
      has_query = true
      p += 1
      mut q3 = p
      while q3 < n && load8(s, q3) != 35 { q3 += 1 }
      query_off = p
      query_len = q3 - p
      p = q3
   }
   mut has_fragment = false
   mut fragment_off = -1
   mut fragment_len = 0
   if p < n && load8(s, p) == 35 {
      has_fragment = true
      p += 1
      fragment_off = p
      fragment_len = n - p
   }
   def scheme = (scheme_len > 0) ? _substr(s, 0, scheme_len) : ""
   def host = (host_off >= 0 && host_len > 0) ? _substr(s, host_off, host_off + host_len) : ""
   ;; A network URI with an empty authority ("http:///path") names no host;
   ;; callers that dial it would resolve an empty name. `file:///path` and
   ;; other non-network schemes keep their empty-host form.
   if has_auth && host_len == 0 &&
   (scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss" || scheme == "ftp") {
      return u
   }
   if !explicit_port { port = uri_default_port(scheme) }
   u = u.set("ok", true)
   u = u.set("error", NET_OK)
   u = u.set("scheme_off", 0)
   u = u.set("scheme_len", scheme_len)
   u = u.set("auth_off", auth_off)
   u = u.set("auth_len", auth_len)
   u = u.set("userinfo_off", uinfo_off)
   u = u.set("userinfo_len", uinfo_len)
   u = u.set("host_off", host_off)
   u = u.set("host_len", host_len)
   u = u.set("path_off", path_off)
   u = u.set("path_len", path_len)
   u = u.set("query_off", query_off)
   u = u.set("query_len", query_len)
   u = u.set("fragment_off", fragment_off)
   u = u.set("fragment_len", fragment_len)
   u = u.set("port", port)
   u = u.set("explicit_port", explicit_port)
   u = u.set("has_authority", has_auth)
   u = u.set("has_query", has_query)
   u = u.set("has_fragment", has_fragment)
   u = u.set("ipv6", ipv6)
   u = u.set("scheme", scheme)
   u = u.set("host", host)
   u
}

fn uri_part(str s, dict u, str field) str {
   "Slice one parsed component out of `s` without re-parsing."
   if !is_str(s) || !is_dict(u) { return "" }
   def off = int(u.get(field + "_off", -1))
   def len = int(u.get(field + "_len", 0))
   if off < 0 || len <= 0 || off + len > s.len { return "" }
   _substr(s, off, off + len)
}

fn uri_port(dict u) int { int(u.get("port", 0)) }

fn uri_has_authority(dict u) bool { u.get("has_authority", false) == true }

fn _remove_last_segment(str out) str {
   if out.len == 0 { return "" }
   mut i = out.len - 1
   while i > 0 && load8(out, i) != 47 { i -= 1 }
   if load8(out, i) == 47 { return _substr(out, 0, i) }
   ""
}

fn uri_remove_dot_segments(str path) str {
   "RFC 3986 §5.2.4 remove_dot_segments; no decoding is performed."
   mut inp = path
   mut out = ""
   while inp.len > 0 {
      if startswith(inp, "../") {
         inp = _substr(inp, 3, inp.len)
      } elif startswith(inp, "./") {
         inp = _substr(inp, 2, inp.len)
      } elif startswith(inp, "/./") {
         inp = "/" + _substr(inp, 3, inp.len)
      } elif inp == "/." {
         inp = "/"
      } elif startswith(inp, "/../") {
         inp = "/" + _substr(inp, 4, inp.len)
         out = _remove_last_segment(out)
      } elif inp == "/.." {
         inp = "/"
         out = _remove_last_segment(out)
      } elif inp == "." || inp == ".." {
         inp = ""
      } else {
         mut i = 0
         if load8(inp, 0) == 47 { i = 1 }
         while i < inp.len && load8(inp, i) != 47 { i += 1 }
         out = out + _substr(inp, 0, i)
         inp = _substr(inp, i, inp.len)
      }
   }
   out
}

fn _uri_build(str scheme, bool has_auth, str auth, str path,
   bool has_query, str query, bool has_frag, str frag) str {
   mut out = ""
   if scheme.len > 0 { out = scheme + ":" }
   if has_auth { out = out + "//" + auth }
   out = out + path
   if has_query { out = out + "?" + query }
   if has_frag { out = out + "#" + frag }
   out
}

fn _last_slash(str path) int {
   mut i = path.len - 1
   while i >= 0 && load8(path, i) != 47 { i -= 1 }
   i
}

fn uri_resolve(str base, str ref) str {
   "Resolve a reference against a base URI(RFC 3986 §5.2.2)."
   if !is_str(ref) { return "" }
   if ref.len == 0 {
      def bb = uri_parse(base)
      if !bb.get("ok", false) { return "" }
      return _uri_build(uri_part(base, bb, "scheme"),
         bb.get("has_authority", false) == true, uri_part(base, bb, "auth"),
         uri_part(base, bb, "path"), bb.get("has_query", false) == true,
         uri_part(base, bb, "query"), false, "")
   }
   def b = uri_parse(base)
   def r = uri_parse(ref)
   if !b.get("ok", false) || !r.get("ok", false) { return "" }
   def b_scheme = uri_part(base, b, "scheme")
   def b_auth = uri_part(base, b, "auth")
   def b_path = uri_part(base, b, "path")
   def b_query = uri_part(base, b, "query")
   def r_scheme = uri_part(ref, r, "scheme")
   def r_auth = uri_part(ref, r, "auth")
   def r_path = uri_part(ref, r, "path")
   def r_query = uri_part(ref, r, "query")
   def r_frag = uri_part(ref, r, "fragment")
   def r_has_auth = r.get("has_authority", false) == true
   def r_has_query = r.get("has_query", false) == true
   def r_has_frag = r.get("has_fragment", false) == true
   ;; A reference with its own scheme is already absolute.
   if r_scheme.len > 0 {
      return _uri_build(r_scheme, r_has_auth, r_auth,
         uri_remove_dot_segments(r_path), r_has_query, r_query, r_has_frag, r_frag)
   }
   if r_has_auth {
      return _uri_build(b_scheme, true, r_auth,
         uri_remove_dot_segments(r_path), r_has_query, r_query, r_has_frag, r_frag)
   }
   if r_path.len == 0 {
      mut q = b_query
      mut hq = b.get("has_query", false) == true
      if r_has_query { q = r_query  hq = true }
      return _uri_build(b_scheme, b.get("has_authority", false) == true, b_auth,
         b_path, hq, q, r_has_frag, r_frag)
   }
   mut merged = r_path
   if load8(r_path, 0) != 47 {
      if b.get("has_authority", false) == true && b_path.len == 0 {
         merged = "/" + r_path
      } else {
         def k = _last_slash(b_path)
         if k >= 0 { merged = _substr(b_path, 0, k + 1) + r_path }
      }
   }
   _uri_build(b_scheme, b.get("has_authority", false) == true, b_auth,
      uri_remove_dot_segments(merged), r_has_query, r_query, r_has_frag, r_frag)
}

#main {
   def u = uri_parse("https://user:pw@[::1]:8443/a/b?x=1#f")
   assert(u.get("ok", false), "parse absolute")
   assert(uri_part("https://user:pw@[::1]:8443/a/b?x=1#f", u, "host") == "::1", "ipv6 host")
   assert(uri_port(u) == 8443, "explicit port")
   assert(uri_part("https://user:pw@[::1]:8443/a/b?x=1#f", u, "path") == "/a/b", "path")
   assert(uri_resolve("http://a/b/c/d;p?q", "../g") == "http://a/b/g", "resolve dotdot")
   print("✓ core.os.net.uri self-test passed")
}
