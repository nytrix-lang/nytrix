;; Keywords: net http https client tls alpn redirect keep-alive happy-eyeballs
;; Pure-Ny HTTP client engine: http:// and https:// over HTTP/1.1, and HTTP/2
;; when ALPN selects it, with one deadline across every phase.
;;
;; Connection: names resolve through dns_resolve (literal, hosts, cache,
;; A + AAAA) with the OS resolver as a fallback, then socket_connect_happy
;; races the addresses (RFC 8305). HTTPS runs a verified TLS 1.3 handshake
;; offering h2 and http/1.1 (or only the one `http_version` names).
;;
;; Redirects: one engine (net_http_redirect_step) resolves Location against
;; the current URL, refuses non-HTTP schemes and https -> http downgrades,
;; strips Authorization, Proxy-Authorization and Cookie on a cross-origin
;; hop, and rewrites the method for 303 (and 301/302 after POST).
;;
;; Options (all optional): follow, max_redirects, timeout_ms,
;; connect_timeout_ms (or connect_timeout seconds), http_version
;; ("1.1" or "2"), roots (parsed certificates), ca / ca_info / cainfo (PEM
;; bundle path), ca_dir, max_body (or max_filesize), pool (keep-alive reuse),
;; range, referer, cookie, userpwd or username + password. The legacy
;; allow_downgrade option is accepted but cannot override downgrade blocking.
;; Certificate verification cannot be disabled: verify=false is an error,
;; and so are libcurl-only options (proxy, unix_socket, client cert/key,
;; cookie files, interface, resolve) rather than being silently ignored.
;; References:
;; - core.os.net
;; - RFC 9110 section 15.4 (redirection), RFC 9112, RFC 8305, RFC 7301
module core.os.net.client(net_http_request, net_http_redirect_step, net_http_resolve_location,
   net_http_options, NET_HTTP_MAX_REDIRECTS)
use core
use core.str (_substr)
use core.str (lower, upper, strip, find, startswith)
use core.dict as _d
use core.math.bin (str_to_bytes, bytes_to_str)
use core.encoding as codec
use core.os.clock as sysclock
use core.os.net.http as http
use core.os.net.h1 (h1_response_new, h1_response_feed)
use core.os.net.h2 (h2_client_request_fd)
use core.os.net.tls13 (tls13_client_handshake, tls13_client_handshake_with_crls, tls13_write_application, tls13_read_application,
   tls13_close)
use core.os.net.x509 (x509_load_roots)
use core.os.net.dns (dns_resolve)
use core.os.net.socket (gethostbyname, ipv4_format, ipv4_parse, socket_connect_happy,
   socket_set_timeout_ms, write_socket_all, read_socket, close_socket)
use core.os.net.pool (net_pool_key, net_pool_take, net_pool_put, net_pool_discard)
use core.os.net.text (net_has_ctl_header, net_is_token, net_opt_bool)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EIO, NET_EPROTO, NET_ETIMEDOUT, NET_EUNSUP)

;; One redirect limit for every front end (curl, requests).
def NET_HTTP_MAX_REDIRECTS = 10
def _NET_HTTP_MAX_BODY = 67108864
def _NET_HTTP_MAX_HEADER = 65536
def _NET_HTTP_UNSUPPORTED = ["proxy", "proxy_userpwd", "proxy_username", "proxy_user", "proxy_password",
   "unix_socket", "unix_socket_path", "cert", "ssl_cert", "key", "ssl_key", "cookie_jar",
   "cookie_file", "interface", "bind_interface", "resolve", "dns_servers", "local_port"]

fn _now() int { sysclock.monotonic_ns() }

fn _left_ms(int deadline_ns) int {
   def left = (deadline_ns - _now()) / 1000000
   left > 0 ? int(left) : 0
}

fn _opt(any options, str key, any fallback) any {
   if !is_dict(options) || !options.contains(key) { return fallback }
   def v = options.get(key)
   v == nil ? fallback : v
}

fn _opt_int(any options, str key, int fallback, int lo, int hi) int {
   def v = _opt(options, key, nil)
   if v == nil { return fallback }
   mut n = fallback
   if is_int(v) { n = v } elif is_str(v) && strip(v).len > 0 { n = atoi(strip(v)) }
   if n < lo { return lo }
   if n > hi { return hi }
   n
}

fn _opt_str(any options, str key) str {
   def v = _opt(options, key, "")
   is_str(v) ? v : ""
}

fn _fail(str method, str url, int code, str stage, str msg) dict {
   {"ok": false, "status": 0, "protocol": "", "reason": "", "headers": _d.dict(4),
      "raw_headers": "", "raw_all_headers": "", "body": "", "raw": "", "method": method,
      "url": url, "transport": "", "tls": startswith(lower(url), "https://"), "alpn": "",
      "curl_code": code == NET_OK ? 1 : code, "error_code": code, "stage": stage,
      "error": msg, "redirects": 0}
}

;; Normalize the option dict once: every front end shares these meanings.
fn net_http_options(any options, int timeout_sec=60) dict {
   "Validate and normalize client options into {ok, error, follow, max_redirects, timeout_ms, ...}."
   mut i = 0
   while i < _NET_HTTP_UNSUPPORTED.len {
      def key = to_str(_NET_HTTP_UNSUPPORTED.get(i))
      if _opt_str(options, key).len > 0 || (key == "local_port" && _opt_int(options, key, 0, 0, 65535) > 0) {
         return {"ok": false, "error": "option " + key + " is not supported by the native HTTP client"}
      }
      i += 1
   }
   if !net_opt_bool(options, "verify", true) {
      return {"ok": false, "error": "verify=false is not supported; pass ca or roots for private trust anchors"}
   }
   mut timeout_ms = (timeout_sec > 0 ? timeout_sec : 60) * 1000
   timeout_ms = _opt_int(options, "timeout_ms", _opt_int(options, "read_timeout_ms", timeout_ms, 1, 86400000), 1, 86400000)
   mut connect_ms = _opt_int(options, "connect_timeout", 0, 0, 86400) * 1000
   connect_ms = _opt_int(options, "connect_timeout_ms", connect_ms, 0, 86400000)
   if connect_ms <= 0 || connect_ms > timeout_ms { connect_ms = timeout_ms }
   def version = lower(strip(to_str(_opt(options, "http_version", ""))))
   mut alpn = "h2,http/1.1"
   if version == "1.1" || version == "http/1.1" || version == "1" || version == "1.0" { alpn = "http/1.1" }
   elif version == "2" || version == "h2" || version == "2.0" || version == "http/2" { alpn = "h2" }
   mut roots = []
   def given = _opt(options, "roots", nil)
   if is_list(given) { roots = given }
   mut ca = _opt_str(options, "ca")
   if ca.len == 0 { ca = _opt_str(options, "ca_info") }
   if ca.len == 0 { ca = _opt_str(options, "cainfo") }
   def ca_dir = _opt_str(options, "ca_dir")
   if ca.len > 0 || ca_dir.len > 0 {
      def loaded = x509_load_roots(ca, ca_dir)
      if loaded.len == 0 { return {"ok": false, "error": "no certificates loaded from ca/ca_dir"} }
      mut merged = roots
      mut j = 0
      while j < loaded.len {
         merged = merged.append(loaded.get(j))
         j += 1
      }
      roots = merged
   }
   def max_body = _opt_int(options, "max_body", _opt_int(options, "max_filesize", _NET_HTTP_MAX_BODY, 0, _NET_HTTP_MAX_BODY), 0, _NET_HTTP_MAX_BODY)
   {"ok": true, "error": "", "follow": net_opt_bool(options, "follow", true),
      "max_redirects": _opt_int(options, "max_redirects", NET_HTTP_MAX_REDIRECTS, 0, 100),
      "timeout_ms": timeout_ms, "connect_ms": connect_ms, "alpn": alpn, "roots": roots,
      "max_body": max_body, "pool": net_opt_bool(options, "pool", net_opt_bool(options, "keep_alive", false)),
      ;; Kept in the normalized result for compatibility; redirect handling
      ;; always rejects HTTPS-to-HTTP transitions, even when requested.
      "allow_downgrade": false,
      "range": _opt_str(options, "range"), "referer": _opt_str(options, "referer"),
      "cookie": _opt_str(options, "cookie"), "userpwd": _opt_str(options, "userpwd"),
      "username": _opt_str(options, "username"), "password": _opt_str(options, "password")}
}

fn _header_is_reserved(str lname) bool {
   lname == "host" || lname == "content-length" || lname == "transfer-encoding" ||
   lname == "connection" || lname == "keep-alive" || lname == "upgrade" || lname == "te" ||
   lname == "proxy-connection"
}

;; Validated [name, value] pairs from a dict or "Name: value" lines. Framing
;; and connection headers belong to the transport and are dropped.
fn _header_pairs(any headers) list {
   mut out = []
   if is_dict(headers) {
      def items = _d.dict_items(headers)
      mut i = 0
      while i < items.len {
         def pair = items.get(i)
         def k = strip(to_str(pair.get(0)))
         def v = strip(to_str(pair.get(1)))
         if k.len > 0 && net_is_token(k) && !net_has_ctl_header(v) && !_header_is_reserved(lower(k)) {
            out = out.append([k, v])
         }
         i += 1
      }
   } elif is_list(headers) || is_tuple(headers) {
      mut j = 0
      while j < headers.len {
         def line = strip(to_str(headers.get(j)))
         def colon = find(line, ":")
         if colon > 0 && !net_has_ctl_header(line) {
            def k = strip(_substr(line, 0, colon))
            def v = strip(_substr(line, colon + 1, line.len))
            if net_is_token(k) && !_header_is_reserved(lower(k)) { out = out.append([k, v]) }
         }
         j += 1
      }
   }
   out
}

fn _pairs_have(list pairs, str lname) bool {
   mut i = 0
   while i < pairs.len {
      if lower(to_str(pairs.get(i).get(0))) == lname { return true }
      i += 1
   }
   false
}

fn _pairs_without(list pairs, list lnames) list {
   mut out = []
   mut i = 0
   while i < pairs.len {
      def p = pairs.get(i)
      if !contains(lnames, lower(to_str(p.get(0)))) { out = out.append(p) }
      i += 1
   }
   out
}

;; Option-driven headers (range, referer, cookie, basic credentials) that the
;; caller did not already set explicitly.
fn _option_headers(list pairs, dict opts, str userinfo) list {
   mut out = pairs
   def range = to_str(opts.get("range", ""))
   if range.len > 0 && !net_has_ctl_header(range) && !_pairs_have(out, "range") {
      out = out.append(["Range", startswith(range, "bytes=") ? range : "bytes=" + range])
   }
   def referer = to_str(opts.get("referer", ""))
   if referer.len > 0 && !net_has_ctl_header(referer) && !_pairs_have(out, "referer") { out = out.append(["Referer", referer]) }
   def cookie = to_str(opts.get("cookie", ""))
   if cookie.len > 0 && !net_has_ctl_header(cookie) && !_pairs_have(out, "cookie") { out = out.append(["Cookie", cookie]) }
   mut cred = to_str(opts.get("userpwd", ""))
   if cred.len == 0 && (to_str(opts.get("username", "")).len > 0 || to_str(opts.get("password", "")).len > 0) {
      cred = to_str(opts.get("username", "")) + ":" + to_str(opts.get("password", ""))
   }
   if cred.len == 0 { cred = userinfo }
   if cred.len > 0 && !net_has_ctl_header(cred) && !_pairs_have(out, "authorization") {
      out = out.append(["Authorization", "Basic " + codec.base64_encode(ptr_add(cred, 0), cred.len)])
   }
   out
}

fn _authority(str scheme, str host, int port) str {
   mut h = host
   if find(h, ":") >= 0 && !startswith(h, "[") { h = "[" + h + "]" }
   def default_port = scheme == "https" ? 443 : 80
   port == default_port ? h : h + ":" + to_str(port)
}

fn _origin(str url) str {
   def u = http.http_parse_url_ex(url)
   if !u.get("ok", false) { return "" }
   net_pool_key(to_str(u.get("scheme", "")), to_str(u.get("host", "")), int(u.get("port", 0)))
}

fn net_http_resolve_location(str base, str location) str {
   "Resolve a Location value against base (RFC 3986 section 5.2, fragments dropped)."
   mut l = strip(location)
   def hash = find(l, "#")
   if hash >= 0 { l = _substr(l, 0, hash) }
   def ll = lower(l)
   ;; Any URI scheme marker makes Location absolute, even when it is an
   ;; opaque URI without `//` (for example javascript: or data:). Preserve it
   ;; for the redirect step's scheme allowlist to reject it instead of
   ;; accidentally appending it to the current HTTP path.
   def colon0 = find(ll, ":")
   def slash0 = find(ll, "/")
   def query0 = find(ll, "?")
   def fragment0 = find(ll, "#")
   if colon0 > 0 && (slash0 < 0 || colon0 < slash0) &&
   (query0 < 0 || colon0 < query0) && (fragment0 < 0 || colon0 < fragment0) {
      mut valid_scheme = ascii_is_alpha(load8(ll,0))
      mut si=1
      while si<colon0 {
         def sc=load8(ll,si)
         if !((sc>=97&&sc<=122)||(sc>=48&&sc<=57)||sc==43||sc==45||sc==46) { valid_scheme=false }
         si+=1
      }
      if valid_scheme { return l }
   }
   if find(ll, "://") > 0 {
      def colon = find(ll, ":")
      mut alpha = colon > 0
      mut i = 0
      while i < colon {
         def c = load8(ll, i)
         if !((c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 43 || c == 45 || c == 46) { alpha = false }
         i += 1
      }
      if alpha { return l }
   }
   def u = http.http_parse_url_ex(base)
   def scheme = to_str(u.get("scheme", "http"))
   if startswith(l, "//") { return scheme + ":" + l }
   def root = scheme + "://" + _authority(scheme, to_str(u.get("host", "")), int(u.get("port", 80)))
   if startswith(l, "/") { return root + l }
   def path = to_str(u.get("path", "/"))
   if l.len == 0 { return root + to_str(u.get("target", "/")) }
   if startswith(l, "?") { return root + path + l }
   mut cut = 0
   mut j = 0
   while j < path.len {
      if load8(path, j) == 47 { cut = j + 1 }
      j += 1
   }
   root + _substr(path, 0, cut) + l
}

fn net_http_redirect_step(str url, str method, any body, list headers, int status, str location, dict opts) dict {
   "Apply one redirect hop: {ok, url, method, body, headers, error}. Blocks downgrades and strips credentials cross-origin."
   if net_has_ctl_header(location) || strip(location).len == 0 {
      return {"ok": false, "error": "invalid redirect location"}
   }
   def base_url=strip(url)
   def base_low=lower(base_url)
   if net_has_ctl_header(base_url)||
   (!startswith(base_low,"http://")&&!startswith(base_low,"https://")) {
      return {"ok":false,"error":"invalid redirect base URL"}
   }
   def next_url = net_http_resolve_location(base_url, location)
   def next_low = lower(next_url)
   if !startswith(next_low, "http://") && !startswith(next_low, "https://") {
      return {"ok": false, "error": "redirect to an unsupported scheme"}
   }
   if startswith(base_low, "https://") && startswith(next_low, "http://") {
      return {"ok": false, "error": "redirect downgrades https to http"}
   }
   mut next_headers = headers
   if _origin(base_url) != _origin(next_url) {
      next_headers = _pairs_without(next_headers, ["authorization", "proxy-authorization", "cookie"])
   }
   mut next_method = method
   mut next_body = body
   if (status == 303 && method != "HEAD") || ((status == 301 || status == 302) && method == "POST") {
      next_method = "GET"
      next_body = nil
      next_headers = _pairs_without(next_headers, ["content-type"])
   }
   {"ok": true, "error": "", "url": next_url, "method": next_method, "body": next_body,
      "headers": next_headers}
}

fn _resolve_ips(str host, int deadline_ns) list {
   if ipv4_parse(host) != 0 || find(host, ":") >= 0 { return [host] }
   mut wait = _left_ms(deadline_ns)
   if wait > 2000 { wait = 2000 }
   if wait <= 0 { return [] }
   def r = dns_resolve(host, wait)
   mut ips = []
   if r.get("ok", false) {
      def addrs = r.get("addrs", [])
      mut i = 0
      while i < addrs.len {
         def ip = to_str(addrs.get(i).get("ip", ""))
         if ip.len > 0 { ips = ips.append(ip) }
         i += 1
      }
   }
   if ips.len == 0 {
      def v4 = gethostbyname(host)
      if v4 != 0 { ips = ips.append(ipv4_format(v4)) }
   }
   ips
}

;; {ok, fd, secure, session, alpn, reused} or {ok: false, code, stage, error}.
fn _connect(str scheme, str host, int port, dict opts, int deadline_ns) dict {
   def secure = scheme == "https"
   def key = net_pool_key(scheme, host, port)
   if bool(opts.get("pool", false)) {
      def idle = net_pool_take(key)
      if idle.len > 0 { return idle.set("ok", true).set("reused", true).set("key", key) }
   }
   def ips = _resolve_ips(host, deadline_ns)
   if ips.len == 0 { return {"ok": false, "code": NET_EIO, "stage": "resolve", "error": "could not resolve " + host} }
   mut connect_ms = _left_ms(deadline_ns)
   def cap = int(opts.get("connect_ms", connect_ms))
   if cap > 0 && cap < connect_ms { connect_ms = cap }
   if connect_ms <= 0 { return {"ok": false, "code": NET_ETIMEDOUT, "stage": "connect", "error": "timed out before connecting"} }
   def fd = socket_connect_happy(ips, port, connect_ms)
   if fd < 0 { return {"ok": false, "code": NET_EIO, "stage": "connect", "error": "connect to " + host + " failed"} }
   def left = _left_ms(deadline_ns)
   if left <= 0 || socket_set_timeout_ms(fd, left) < 0 {
      close_socket(fd)
      return {"ok": false, "code": NET_ETIMEDOUT, "stage": "connect", "error": "timed out after connecting"}
   }
   if !secure { return {"ok": true, "fd": fd, "secure": false, "session": nil, "alpn": "http/1.1", "reused": false, "key": key} }
   ;; tls13_client_handshake closes fd itself on every failure.
   def hs = opts.has("crls")?
   tls13_client_handshake_with_crls(fd,host,opts.get("roots",[]),opts.get("crls",[]),to_str(opts.get("alpn","h2,http/1.1")),left):
   tls13_client_handshake(fd, host, opts.get("roots", []), to_str(opts.get("alpn", "h2,http/1.1")), left)
   if !hs.get("ok", false) {
      return {"ok": false, "code": int(hs.get("error", NET_EPROTO)), "stage": to_str(hs.get("stage", "tls_handshake")),
         "error": "TLS handshake with " + host + " failed (" + to_str(hs.get("stage", "tls_handshake")) + ")"}
   }
   {"ok": true, "fd": fd, "secure": true, "session": hs.get("session"), "alpn": to_str(hs.get("alpn", "")),
      "reused": false, "key": key}
}

;; Send one string; TLS splits it into records of at most 16 KiB.
fn _send(dict conn, str data) dict {
   def fd = int(conn.get("fd", -1))
   if !bool(conn.get("secure", false)) {
      if write_socket_all(fd, data) != data.len { return {"ok": false, "closed": false} }
      return {"ok": true, "conn": conn}
   }
   mut session = conn.get("session")
   def bytes = str_to_bytes(data)
   mut pos = 0
   while pos < bytes.len {
      mut n = bytes.len - pos
      if n > 16384 { n = 16384 }
      def w = tls13_write_application(fd, session, slice(bytes, pos, pos + n, 1))
      if !w.get("ok", false) { return {"ok": false, "closed": bool(w.get("closed", false))} }
      session = w.get("session")
      pos += n
   }
   {"ok": true, "conn": conn.set("session", session)}
}

fn _close(dict conn, bool tls_closed) int {
   if tls_closed { return 0 }
   net_pool_discard(conn)
}

fn _h1_exchange(dict conn, str method, str host_header, str target, list pairs, any body, dict opts, int deadline_ns, str url) dict {
   def keep = bool(opts.get("pool", false))
   mut req = method + " " + target + " HTTP/1.1\r\nHost: " + host_header + "\r\n"
   mut i = 0
   while i < pairs.len {
      def p = pairs.get(i)
      req = req + to_str(p.get(0)) + ": " + to_str(p.get(1)) + "\r\n"
      i += 1
   }
   req = req + (keep ? "Connection: keep-alive\r\n" : "Connection: close\r\n")
   mut body_str = ""
   if body != nil {
      body_str = is_str(body) ? body : to_str(body)
      req = req + "Content-Length: " + to_str(body_str.len) + "\r\n"
   } elif method == "POST" || method == "PUT" || method == "PATCH" {
      req = req + "Content-Length: 0\r\n"
   }
   req = req + "\r\n" + body_str
   def sent = _send(conn, req)
   if !sent.get("ok", false) {
      _close(conn, bool(sent.get("closed", false)))
      return {"ok": false, "retry": bool(conn.get("reused", false)), "code": NET_EIO, "stage": "write", "error": "HTTP write failed"}
   }
   mut c = sent.get("conn")
   def fd = int(c.get("fd", -1))
   def secure = bool(c.get("secure", false))
   mut st = h1_response_new(method, _NET_HTTP_MAX_HEADER, int(opts.get("max_body", _NET_HTTP_MAX_BODY)))
   mut head_raw = ""
   mut got = 0
   mut tls_closed = false
   mut eof = false
   while !bool(st.get("done", false)) {
      def left = _left_ms(deadline_ns)
      if left <= 0 {
         _close(c, tls_closed)
         return {"ok": false, "code": NET_ETIMEDOUT, "stage": "read", "error": "HTTP read timed out"}
      }
      socket_set_timeout_ms(fd, left)
      mut chunk = ""
      if secure {
         def rec = tls13_read_application(fd, c.get("session"))
         if !rec.get("ok", false) {
            ;; TLS closed the fd. A peer that drops TCP without close_notify is
            ;; treated as EOF; h1 framing still rejects a truncated body.
            tls_closed = bool(rec.get("closed", true))
            eof = true
         } else {
            c = c.set("session", rec.get("session"))
            def typ = int(rec.get("type", 0))
            if typ == 23 {
               chunk = bytes_to_str(rec.get("content", []))
            } elif typ == 21 {
               eof = true
            }
         }
      } else {
         chunk = read_socket(fd, 16384)
         if !is_str(chunk) || chunk.len == 0 {
            chunk = ""
            eof = true
         }
      }
      if eof {
         ;; The socket timeout is set to the time left, so an empty read at
         ;; the deadline is the deadline, not the peer closing.
         if _left_ms(deadline_ns) <= 5 {
            _close(c, tls_closed)
            return {"ok": false, "code": NET_ETIMEDOUT, "stage": "read", "error": "HTTP read timed out"}
         }
         if got == 0 && bool(c.get("reused", false)) {
            _close(c, tls_closed)
            return {"ok": false, "retry": true, "code": NET_EIO, "stage": "read", "error": "pooled connection closed"}
         }
         st = h1_response_feed(st, "", true)
         break
      }
      if chunk.len == 0 { continue }
      got += chunk.len
      if head_raw.len < _NET_HTTP_MAX_HEADER && find(head_raw, "\r\n\r\n") < 0 { head_raw = head_raw + chunk }
      st = h1_response_feed(st, chunk, false)
      if !st.get("ok", false) { break }
   }
   if !st.get("ok", false) || !st.get("done", false) {
      _close(c, tls_closed)
      return {"ok": false, "code": NET_EPROTO, "stage": "response", "error": to_str(st.get("message", "invalid HTTP response"))}
   }
   def reusable = keep && !eof && !tls_closed && bool(st.get("keep_alive", false)) &&
   to_str(st.get("phase", "")) != "eof" && to_str(st.get("buffer", "")).len == 0
   if reusable { net_pool_put(to_str(c.get("key", "")), c) } else { _close(c, tls_closed) }
   def resp = st.get("response", _d.dict(4))
   def body_out = to_str(st.get("body", ""))
   def head_end = find(head_raw, "\r\n\r\n")
   def raw_headers = head_end >= 0 ? _substr(head_raw, 0, head_end) : ""
   def status = int(resp.get("status", 0))
   {"ok": status >= 200 && status < 300, "protocol": to_str(resp.get("protocol", "HTTP/1.1")),
      "status": status, "reason": to_str(resp.get("reason", "")),
      "headers": resp.get("headers", _d.dict(16)), "raw_headers": raw_headers,
      "raw_all_headers": raw_headers, "body": body_out,
      "raw": raw_headers.len > 0 ? raw_headers + "\r\n\r\n" + body_out : body_out,
      "method": method, "url": url, "transport": "http1", "tls": secure,
      "alpn": secure ? "http/1.1" : "", "reused": bool(c.get("reused", false)),
      "curl_code": 0, "error_code": NET_OK, "stage": "", "error": "", "redirects": 0}
}

fn _h2_exchange(dict conn, str method, str authority, str target, list pairs, any body, dict opts, int deadline_ns, str url) dict {
   mut fields = []
   mut i = 0
   while i < pairs.len {
      def p = pairs.get(i)
      fields = fields.append([lower(to_str(p.get(0))), to_str(p.get(1))])
      i += 1
   }
   def body_str = body == nil ? "" : (is_str(body) ? body : to_str(body))
   ;; h2_client_request_fd owns the connection from here and closes it.
   def r = h2_client_request_fd(int(conn.get("fd", -1)), conn.get("session"), authority, method, target,
      fields, body_str, int(opts.get("max_body", _NET_HTTP_MAX_BODY)), deadline_ns)
   if !r.get("ok", false) {
      def code = int(r.get("error", NET_EPROTO))
      mut failed = _fail(method, url, code, "h2", code == NET_ETIMEDOUT ? "HTTP/2 request timed out" : "HTTP/2 request failed")
      return failed.set("h2_error", r.get("h2_error", 0)).set("transport", "h2").set("alpn", "h2")
   }
   def status = int(r.get("status", 0))
   def headers = r.get("headers", _d.dict(4))
   mut raw_headers = "HTTP/2 " + to_str(status)
   if is_dict(headers) {
      def items = _d.dict_items(headers)
      mut j = 0
      while j < items.len {
         raw_headers = raw_headers + "\r\n" + to_str(items.get(j).get(0)) + ": " + to_str(items.get(j).get(1))
         j += 1
      }
   }
   def body_out = to_str(r.get("body", ""))
   {"ok": status >= 200 && status < 300, "protocol": "HTTP/2", "status": status, "reason": "",
      "headers": headers, "raw_headers": raw_headers, "raw_all_headers": raw_headers,
      "body": body_out, "raw": raw_headers + "\r\n\r\n" + body_out, "trailers": r.get("trailers", []),
      "method": method, "url": url, "transport": "h2", "tls": true, "alpn": "h2", "reused": false,
      "curl_code": 0, "error_code": NET_OK, "stage": "", "error": "", "redirects": 0}
}

fn _exchange(str method, str url, any body, list headers, str ua, dict opts, int deadline_ns) dict {
   def u = http.http_parse_url_ex(url)
   if !u.get("ok", false) { return _fail(method, url, NET_EINVAL, "url", "invalid HTTP URL") }
   def scheme = lower(to_str(u.get("scheme", "")))
   def host = to_str(u.get("host", ""))
   def port = int(u.get("port", 0))
   if scheme != "http" && scheme != "https" { return _fail(method, url, NET_EUNSUP, "url", "unsupported URL scheme") }
   if host.len == 0 || net_has_ctl_header(host) || find(host, " ") >= 0 { return _fail(method, url, NET_EINVAL, "url", "missing or invalid HTTP host") }
   if port <= 0 || port > 65535 { return _fail(method, url, NET_EINVAL, "url", "invalid port") }
   def authority = _authority(scheme, host, port)
   mut pairs = headers
   if !_pairs_have(pairs, "user-agent") && ua.len > 0 && !net_has_ctl_header(ua) { pairs = pairs.append(["User-Agent", ua]) }
   def target = to_str(u.get("target", "/"))
   mut attempt = 0
   while attempt < 2 {
      def conn = _connect(scheme, host, port, opts, deadline_ns)
      if !conn.get("ok", false) {
         return _fail(method, url, int(conn.get("code", NET_EIO)), to_str(conn.get("stage", "connect")), to_str(conn.get("error", "connect failed")))
      }
      if to_str(conn.get("alpn", "")) == "h2" {
         return _h2_exchange(conn, method, authority, target, pairs, body, opts, deadline_ns, url)
      }
      def r = _h1_exchange(conn, method, authority, target, pairs, body, opts, deadline_ns, url)
      if r.contains("status") { return r }
      ;; A stale pooled connection is retried once on a fresh one, but only
      ;; for methods that are safe to repeat.
      def idempotent = method == "GET" || method == "HEAD" || method == "OPTIONS" || method == "PUT" || method == "DELETE"
      if !bool(r.get("retry", false)) || !idempotent || attempt > 0 {
         return _fail(method, url, int(r.get("code", NET_EIO)), to_str(r.get("stage", "")), to_str(r.get("error", "request failed")))
      }
      attempt += 1
   }
   _fail(method, url, NET_EIO, "connect", "request failed")
}

fn net_http_request(any method, any url, any data=0, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) dict {
   "Perform an HTTP or HTTPS request with redirects; returns {ok, status, headers, body, raw, transport, tls, alpn, redirects, error}."
   mut m = is_str(method) ? upper(strip(method)) : "GET"
   if m.len == 0 || !net_is_token(m) { m = "GET" }
   if !is_str(url) || url.len == 0 || net_has_ctl_header(url) { return _fail(m, is_str(url) ? url : "", NET_EINVAL, "url", "invalid URL") }
   def low = lower(strip(url))
   if !startswith(low, "http://") && !startswith(low, "https://") {
      return _fail(m, url, NET_EUNSUP, "url", "unsupported URL scheme (http:// and https:// only)")
   }
   def secs = is_int(timeout_sec) && timeout_sec > 0 ? int(timeout_sec) : 60
   def opts = net_http_options(options, secs)
   if !opts.get("ok", false) { return _fail(m, url, NET_EINVAL, "options", to_str(opts.get("error", "invalid options"))) }
   def ua = is_str(user_agent) ? user_agent : "nytrix/1.0"
   def deadline_ns = _now() + int(opts.get("timeout_ms", 60000)) * 1000000
   mut current_url = strip(url)
   mut current_method = m
   mut current_body = (data == nil || data == 0) ? nil : data
   def original_url = http.http_parse_url_ex(current_url)
   def original_userinfo = original_url.get("ok", false) ? to_str(original_url.get("userinfo", "")) : ""
   ;; Resolve credentials and other option headers once. Rebuilding these on
   ;; every hop would restore cookies/authentication after a cross-origin
   ;; redirect deliberately removed them from current_headers.
   mut current_headers = _option_headers(_header_pairs(headers), opts, original_userinfo)
   mut redirects = 0
   mut chain = ""
   while true {
      mut r = _exchange(current_method, current_url, current_body, current_headers, ua, opts, deadline_ns)
      def status = int(r.get("status", 0))
      if to_str(r.get("raw_headers", "")).len > 0 {
         chain = chain.len > 0 ? chain + "\r\n\r\n" + to_str(r.get("raw_headers", "")) : to_str(r.get("raw_headers", ""))
      }
      r = r.set("raw_all_headers", chain)
      def redirect = status == 301 || status == 302 || status == 303 || status == 307 || status == 308
      def location = is_dict(r.get("headers", nil)) ? to_str(r.get("headers").get("location", "")) : ""
      if !redirect || !bool(opts.get("follow", true)) || location.len == 0 {
         return r.set("redirects", redirects)
      }
      if redirects >= int(opts.get("max_redirects", NET_HTTP_MAX_REDIRECTS)) {
         return r.set("ok", false).set("error", "too many redirects").set("redirects", redirects)
      }
      def step = net_http_redirect_step(current_url, current_method, current_body, current_headers, status, location, opts)
      if !step.get("ok", false) {
         return r.set("ok", false).set("error", to_str(step.get("error", "redirect refused"))).set("redirects", redirects)
      }
      redirects += 1
      current_url = to_str(step.get("url"))
      current_method = to_str(step.get("method"))
      current_body = step.get("body")
      current_headers = step.get("headers")
   }
   _fail(m, url, NET_EIO, "", "request failed")
}
