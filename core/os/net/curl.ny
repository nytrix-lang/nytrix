;; Keywords: net socket curl http-client os
;; libcurl-backed HTTP client transport for requests that need curl features.
;; Pure-Ny HTTP/1.1 fallback for plaintext http:// when libcurl is unavailable.
;; References:
;; - core.os.net
;; - core.os
module core.os.net.curl(curl_available, curl_request, curl_request_raw, curl_get, curl_fetch)
use core
use core.error
use core.dict as _d
use core.str
use core.os (temp_dir, file_read, file_remove, file_write)
use core.os.clock (ticks)
use core.os.path as ospath
use core.os.net.context as netctx
use core.os.net.http as http
use core.os.net.h1 (h1_response_new, h1_response_feed)
use core.os.ffi (dlsym, cstr, cptr)
use core.os.ffi as ffi
use core.os.ffi as calls
use core.os.net.socket as socket

#windows {
   extern "" {
      fn _fopen(ptr path, ptr mode) ptr as "fopen"
      fn _fclose(ptr fp) i32 as "fclose"
   }
} #else {
   extern "" {
      fn _fopen(ptr path, ptr mode) ptr as "fopen"
      fn _fclose(ptr fp) i32 as "fclose"
      fn _mkstemp(ptr tmpl) i32 as "mkstemp"
      fn _fdopen(i32 fd, ptr mode) ptr as "fdopen"
      fn _close_fd(i32 fd) i32 as "close"
   }
} #endif

def _CURLOPT_PROTOCOLS      = 181
def _CURLOPT_REDIR_PROTOCOLS = 182
def _CURLOPT_PROTOCOLS_STR  = 10318
def _CURLOPT_REDIR_PROTOCOLS_STR = 10319
def _CURLPROTO_HTTP_HTTPS   = 3

def _CURLOPT_URL            = 10002
def _CURLOPT_WRITEDATA      = 10001
def _CURLOPT_HEADERDATA     = 10029
def _CURLOPT_FOLLOWLOCATION = 52
def _CURLOPT_USERAGENT      = 10018
def _CURLOPT_FAILONERROR    = 45
def _CURLOPT_TIMEOUT        = 13
def _CURLOPT_TIMEOUT_MS     = 155
def _CURLOPT_CONNECTTIMEOUT = 78
def _CURLOPT_CONNECTTIMEOUT_MS = 156
def _CURLOPT_CUSTOMREQUEST  = 10036
def _CURLOPT_POSTFIELDS     = 10015
def _CURLOPT_POSTFIELDSIZE  = 60
def _CURLOPT_HTTPHEADER     = 10023
def _CURLOPT_MAXREDIRS      = 68
def _CURLOPT_COOKIE         = 10022
def _CURLOPT_COOKIEFILE     = 10031
def _CURLOPT_COOKIEJAR      = 10082
def _CURLOPT_PROXY          = 10004
def _CURLOPT_REFERER        = 10016
def _CURLOPT_AUTOREFERER    = 58
def _CURLOPT_ACCEPT_ENCODING = 10102
def _CURLOPT_USERPWD        = 10005
def _CURLOPT_USERNAME       = 10173
def _CURLOPT_PASSWORD       = 10174
def _CURLOPT_HTTPAUTH       = 107
def _CURLOPT_PROXYUSERPWD   = 10006
def _CURLOPT_PROXYUSERNAME  = 10175
def _CURLOPT_PROXYPASSWORD  = 10176
def _CURLOPT_PROXYAUTH      = 111
def _CURLOPT_SSL_VERIFYPEER = 64
def _CURLOPT_SSL_VERIFYHOST = 81
def _CURLOPT_CAINFO         = 10065
def _CURLOPT_SSLCERT        = 10025
def _CURLOPT_SSLKEY         = 10087
def _CURLOPT_SSLCERTTYPE    = 10086
def _CURLOPT_SSLKEYTYPE     = 10088
def _CURLOPT_HTTP_VERSION   = 84
def _CURLOPT_NOBODY         = 44
def _CURLOPT_HTTPGET        = 80
def _CURLOPT_POST           = 47
def _CURLOPT_POSTREDIR      = 161
def _CURLOPT_IPRESOLVE      = 113
def _CURLOPT_INTERFACE      = 10062
def _CURLOPT_LOCALPORT      = 139
def _CURLOPT_LOCALPORTRANGE = 140
def _CURLOPT_RANGE          = 10007
def _CURLOPT_RESUME_FROM    = 21
def _CURLOPT_MAXFILESIZE    = 114
def _CURLOPT_LOW_SPEED_LIMIT = 19
def _CURLOPT_LOW_SPEED_TIME = 20
def _CURLOPT_TCP_KEEPALIVE  = 213
def _CURLOPT_UNIX_SOCKET_PATH = 10231
def _CURLOPT_RESOLVE        = 10203
def _CURLOPT_DNS_SERVERS    = 10211
def _CURLOPT_VERBOSE        = 41
def _CURLOPT_NOSIGNAL       = 99
def _CURL_GLOBAL_ALL = 3

;; libcurl is optional: bound through dlopen so hosts without it can still
;; make plaintext HTTP/1.1 requests via the pure-Ny socket fallback.
mut _curl = 0
mut _p_global_init = 0
mut _p_easy_init = 0
mut _p_easy_setopt = 0
mut _p_easy_perform = 0
mut _p_easy_cleanup = 0
mut _p_easy_strerror = 0
mut _p_slist_append = 0
mut _p_slist_free_all = 0
mut _curl_inited = false
mut _tmp_seq = 0

fn _load() bool {
   if _curl { return true }
   mut lib = 0
   if __os_name() == "linux" {
      lib = ffi.dlopen_checked("libcurl.so.4", "curl_global_init", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("libcurl.so", "curl_global_init", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   } elif __os_name() == "macos" {
      lib = ffi.dlopen_checked("libcurl.4.dylib", "curl_global_init", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("libcurl.dylib", "curl_global_init", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   } else {
      lib = ffi.dlopen_checked("libcurl-4.dll", "curl_global_init", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL())
      if !lib { lib = ffi.dlopen_checked("libcurl.dll", "curl_global_init", ffi.RTLD_NOW() | ffi.RTLD_GLOBAL()) }
   }
   if !lib { return false }
   _p_global_init = ffi.dlsym(lib, "curl_global_init")
   _p_easy_init = ffi.dlsym(lib, "curl_easy_init")
   _p_easy_setopt = ffi.dlsym(lib, "curl_easy_setopt")
   _p_easy_perform = ffi.dlsym(lib, "curl_easy_perform")
   _p_easy_cleanup = ffi.dlsym(lib, "curl_easy_cleanup")
   _p_easy_strerror = ffi.dlsym(lib, "curl_easy_strerror")
   _p_slist_append = ffi.dlsym(lib, "curl_slist_append")
   _p_slist_free_all = ffi.dlsym(lib, "curl_slist_free_all")
   _curl = (_p_easy_init && _p_easy_setopt && _p_easy_perform && _p_easy_cleanup) ? 1 : 0
   _curl != 0
}

fn curl_available() bool { _load() }

fn _env_on(str name) bool {
   def v = lower(to_str(__env_get(name)))
   v == "1" || v == "true" || v == "on" || v == "yes"
}

fn _curl_disable() bool {
   ;; Keep this uncached: route toggles must be observable when a process
   ;; flips them between requests. Both the short name and the canonical
   ;; NY_<MODULE>_DISABLE_<LIB> form select the pure-Ny path.
   _env_on("NY_CURL_DISABLE") || _env_on("NY_CURL_DISABLE_LIBCURL")
}

fn _rand_hex16() str {
   def a = __rand64() & 0x7fffffffffffffff
   def b = __rand64() & 0x7fffffffffffffff
   to_hex(a, 16) + to_hex(b, 16)
}

fn _open_private_tmp(str tag="curl") dict {
   def t = temp_dir()
   if !is_str(t) || t.len == 0 { return {"ok": false, "path": "", "fp": 0} }
   #windows {
      mut attempt = 0
      while attempt < 16 {
         _tmp_seq += 1
         def p = ospath.join(t, "nycurl_" + tag + "_" + _rand_hex16() + "_" + to_str(_tmp_seq) + ".tmp")
         mut fp = _fopen(cptr(p), cptr("wbx"))
         if fp == 0 { fp = _fopen(cptr(p), cptr("wb")) }
         if fp != 0 { return {"ok": true, "path": p, "fp": fp} }
         attempt += 1
      }
      return {"ok": false, "path": "", "fp": 0}
   } #else {
      _tmp_seq += 1
      def tmpl = ospath.join(t, "nycurl_" + tag + "_" + _rand_hex16() + "_XXXXXX")
      def buf = malloc(tmpl.len + 1)
      if buf == 0 { return {"ok": false, "path": "", "fp": 0} }
      memcpy(buf, tmpl, tmpl.len)
      store8(buf, 0, tmpl.len)
      def fd = _mkstemp(buf)
      if fd < 0 {
         free(buf)
         return {"ok": false, "path": "", "fp": 0}
      }
      def actual_path = cstr_to_str(buf)
      free(buf)
      def fp = _fdopen(fd, cptr("wb"))
      if fp == 0 {
         _close_fd(fd)
         match file_remove(actual_path) { ok(ignoredok) -> { ignoredok } err(ignorederr) -> { ignorederr } }
         return {"ok": false, "path": "", "fp": 0}
      }
      return {"ok": true, "path": actual_path, "fp": fp}
   } #endif
}

fn _timeout_sec(any v) int {
   if !is_int(v) { return 60 }
   if v < 1 { return 1 }
   if v > 3600 { return 3600 }
   v
}

fn _has_ctl(any s) bool {
   if !is_str(s) { return true }
   mut i = 0
   def n = s.len
   while i < n {
      def c = load8(s, i) & 255
      if (c < 32 && c != 9) || c == 127 { return true }
      i += 1
   }
   false
}

fn _ua(any v) str {
   if !is_str(v) || v.len == 0 || _has_ctl(v) { return "nytrix/1.0" }
   v
}

fn _method(any v) str {
   mut m = upper(strip(to_str(v)))
   if m.len == 0 || _has_ctl(m) { return "GET" }
   m
}

fn _opt_bool(any options, str name, bool fallback) bool {
   if !is_dict(options) || !options.contains(name) { return fallback }
   def v = options.get(name)
   ;; A stored bool is `any` here. Dynamic `!= 0` treats `false` as unequal
   ;; to 0, so truthiness is the test that keeps `follow: false` off.
   if !v { return false }
   if is_str(v) {
      def s = lower(strip(v))
      return !(s == "" || s == "0" || s == "false" || s == "off" || s == "no")
   }
   true
}

fn _opt_has(any options, str name) bool {
   is_dict(options) && options.get(name, nil) != nil
}

fn _opt_int(any options, str name, int fallback, int min_v, int max_v) int {
   if !is_dict(options) { return fallback }
   def v = options.get(name, fallback)
   mut out = is_int(v) ? v : int(v)
   if out < min_v { out = min_v }
   if out > max_v { out = max_v }
   out
}

fn _opt_int_any(any options, list names, int fallback, int min_v, int max_v) int {
   mut i = 0
   while i < names.len {
      def k = to_str(names.get(i))
      if _opt_has(options, k) { return _opt_int(options, k, fallback, min_v, max_v) }
      i += 1
   }
   fallback
}

fn _opt_str(any options, str name, str fallback="") str {
   if !is_dict(options) { return fallback }
   def v = options.get(name, fallback)
   if !is_str(v) || _has_ctl(v) { return fallback }
   v
}

fn _opt_str_any(any options, list names, str fallback="") str {
   mut i = 0
   while i < names.len {
      def k = to_str(names.get(i))
      if _opt_has(options, k) { return _opt_str(options, k, fallback) }
      i += 1
   }
   fallback
}

fn _curl_error(int code) str {
   if code == 0 { return "" }
   if _p_easy_strerror != 0 {
      def p = calls.pointer1(_p_easy_strerror, code)
      if p != 0 { return cstr_to_str(p) }
   }
   "curl error " + to_str(code)
}

fn _curl_auth_mask(any v, int fallback=1) int {
   if is_int(v) { return v }
   def s = lower(strip(to_str(v)))
   match s {
      "", "basic" -> 1
      "digest" -> 2
      "negotiate", "gssapi", "spnego" -> 4
      "ntlm" -> 8
      "digest-ie", "digest_ie" -> 16
      "bearer" -> 64
      "any" -> 4294967279
      "anysafe", "safe" -> 4294967278
      _ -> fallback
   }
}

fn _curl_http_version(any v) int {
   if is_int(v) { return v }
   def s = lower(strip(to_str(v)))
   match s {
      "", "auto", "none" -> 0
      "1", "1.0", "http/1.0" -> 1
      "1.1", "http/1.1" -> 2
      "2", "2.0", "h2", "http/2" -> 3
      "2tls", "h2tls" -> 4
      "2-prior", "h2c", "prior" -> 5
      "3", "h3", "http/3" -> 30
      "3only", "h3only" -> 31
      _ -> 0
   }
}

fn _curl_ip_resolve(any v) int {
   if is_int(v) { return v }
   def s = lower(strip(to_str(v)))
   match s {
      "4", "v4", "ipv4" -> 1
      "6", "v6", "ipv6" -> 2
      _ -> 0
   }
}

fn _curl_postredir(any v) int {
   if is_int(v) { return v }
   if v ? false : true { return 0 }
   def s = lower(strip(to_str(v)))
   match s {
      "all", "true", "1", "yes", "on" -> 7
      "301" -> 1
      "302" -> 2
      "303" -> 4
      _ -> 0
   }
}

fn _log_enabled(any options, str want) bool {
   _opt_bool(options, "curl_log", true) && netctx.log_enabled(options, want)
}

fn _curl_log(any options, str want, str msg) int {
   if !_opt_bool(options, "curl_log", true) { return 0 }
   netctx.log_line("curl", want, msg, options)
}

fn _headers_slist(any headers) any {
   if _p_slist_append == 0 { return 0 }
   if is_list(headers) || is_tuple(headers) {
      mut sl0 = 0
      mut j = 0
      while j < headers.len {
         def line = to_str(headers.get(j))
         if line.len > 0 && !_has_ctl(line) { sl0 = calls.pointer2(_p_slist_append, sl0, cstr(line)) }
         j += 1
      }
      return sl0
   }
   if !is_dict(headers) { return 0 }
   mut sl = 0
   def items = _d.dict_items(headers)
   mut i = 0
   while i < items.len {
      def pair = items.get(i)
      def k = pair.get(0)
      def v = pair.get(1)
      if is_str(k) && strip(k).len > 0 && !_has_ctl(k) {
         def vv = is_str(v) ? v : to_str(v)
         if !_has_ctl(vv) { sl = calls.pointer2(_p_slist_append, sl, cstr(strip(k) + ": " + vv)) }
      }
      i += 1
   }
   sl
}

fn _string_slist(any values) any {
   if _p_slist_append == 0 || !(is_list(values) || is_tuple(values)) { return 0 }
   mut sl = 0
   mut i = 0
   while i < values.len {
      def v = to_str(values.get(i))
      if v.len > 0 && !_has_ctl(v) { sl = calls.pointer2(_p_slist_append, sl, cstr(v)) }
      i += 1
   }
   sl
}

fn _count_header_blocks(str headers) int {
   mut count = 0
   if startswith(headers, "HTTP/") { count += 1 }
   mut pos = 0
   while true {
      def cr = find_from(headers, "\r\nHTTP/", pos)
      def lf = find_from(headers, "\nHTTP/", pos)
      mut hit = -1
      if cr >= 0 && (lf < 0 || cr <= lf) { hit = cr + 2 }
      elif lf >= 0 { hit = lf + 1 }
      if hit < 0 { break }
      count += 1
      pos = hit + 5
   }
   count
}

fn _last_headers(str headers) str {
   if headers.len == 0 { return "" }
   mut start = 0
   def cr = find_last(headers, "\r\nHTTP/")
   def lf = find_last(headers, "\nHTTP/")
   if cr >= 0 && cr >= lf { start = cr + 2 }
   elif lf >= 0 { start = lf + 1 }
   strip(slice(headers, start, headers.len))
}

fn _curl_result(str headers, str body, str method, any url, int curl_code) dict {
   def last_head = _last_headers(headers)
   def raw = last_head.len > 0 ? (last_head + "\r\n\r\n" + body) : body
   mut out = http.http_parse_response(raw)
   out = out.set("body", body)
   out = out.set("raw", raw)
   out = out.set("raw_all_headers", headers)
   out = out.set("method", method)
   out = out.set("url", is_str(url) ? url : "")
   out = out.set("transport", "curl")
   out = out.set("tls", is_str(url) && startswith(lower(url), "https://"))
   out = out.set("curl_code", curl_code)
   out = out.set("error", _curl_error(curl_code))
   out = out.set("redirects", max(0, _count_header_blocks(headers) - 1))
   def status = out.get("status", 0)
   out = out.set("ok", curl_code == 0 && status >= 200 && status < 300)
   out
}

fn _http1_result(str headers, str body, str method, any url, int code) dict {
   def raw = headers + "\r\n\r\n" + body
   mut out = http.http_parse_response(raw)
   out = out.set("raw", raw)
   out = out.set("raw_all_headers", headers)
   out = out.set("method", method)
   out = out.set("url", is_str(url) ? url : "")
   out = out.set("transport", "http1")
   out = out.set("tls", is_str(url) && startswith(lower(url), "https://"))
   out = out.set("curl_code", code)
   out = out.set("error", code == 0 ? "" : "http1 error " + to_str(code))
   out = out.set("redirects", 0)
   out
}

fn _http1_fail(any method, any url, str msg) dict {
   mut out = _http1_result("", "", _method(method), url, 1)
   out = out.set("error", msg)
   out = out.set("ok", false)
   out
}

fn _http1_authority(str host, int port) str {
   mut h = host
   if find(h, ":") >= 0 && !startswith(h, "[") { h = "[" + h + "]" }
   if port == 80 { h } else { h + ":" + to_str(port) }
}

fn _http1_valid_token(str s) bool {
   if s.len == 0 { return false }
   mut i = 0
   while i < s.len {
      def c = load8(s, i) & 255
      if !((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
         c == 33 || c == 35 || c == 36 || c == 37 || c == 38 || c == 39 ||
         c == 42 || c == 43 || c == 45 || c == 46 || c == 94 || c == 95 ||
         c == 96 || c == 124 || c == 126) { return false }
      i += 1
   }
   true
}

fn _http1_same_origin(str url_a, str url_b) bool {
   def a = http.http_parse_url_ex(url_a)
   def b = http.http_parse_url_ex(url_b)
   if !a.get("ok", false) || !b.get("ok", false) { return false }
   lower(to_str(a.get("scheme", ""))) == lower(to_str(b.get("scheme", ""))) &&
   lower(to_str(a.get("host", ""))) == lower(to_str(b.get("host", ""))) &&
   int(a.get("port", 0)) == int(b.get("port", 0))
}

fn _http1_is_sensitive_header(str name) bool {
   def n = lower(strip(name))
   n == "authorization" || n == "proxy-authorization" || n == "cookie"
}

fn _http1_strip_sensitive_headers(any headers) any {
   if is_dict(headers) {
      mut out = _d.dict(16)
      def items = _d.dict_items(headers)
      mut i = 0
      while i < items.len {
         def pair = items.get(i)
         def k = to_str(pair.get(0))
         if !_http1_is_sensitive_header(k) { out[k] = pair.get(1) }
         i += 1
      }
      return out
   }
   if is_list(headers) || is_tuple(headers) {
      mut out = []
      mut i = 0
      while i < headers.len {
         def line = to_str(headers.get(i))
         def colon = find(line, ":")
         def name = colon > 0 ? slice(line, 0, colon) : ""
         if !_http1_is_sensitive_header(name) { out = out.append(line) }
         i += 1
      }
      return out
   }
   headers
}

fn _http1_resolve(str base, str loc) str {
   def l = strip(loc)
   def ll = lower(l)
   if startswith(ll, "http://") || startswith(ll, "https://") { return l }
   if startswith(l, "//") { return "http:" + l }
   def parsed = http.http_parse_url_ex(base)
   def scheme = is_str(parsed.get("scheme", "http")) ? parsed.get("scheme", "http") : "http"
   def host = is_str(parsed.get("host", "")) ? parsed.get("host", "") : ""
   def port = is_int(parsed.get("port", 80)) ? parsed.get("port", 80) : 80
   def auth = _http1_authority(host, port)
   if startswith(l, "/") { return scheme + "://" + auth + l }
   def path = is_str(parsed.get("path", "/")) ? parsed.get("path", "/") : "/"
   mut cut = 0
   mut i = 0
   while i < path.len {
      if load8(path, i) == 47 { cut = i + 1 }
      i += 1
   }
   scheme + "://" + auth + slice(path, 0, cut) + l
}

fn _http1_exchange(str method, str url, any data, any headers, int timeout_sec, str ua, any options) dict {
   if !startswith(lower(url), "http://") { return _http1_fail(method, url, "plaintext fallback requires http://") }
   def parsed_url = http.http_parse_url_ex(url)
   if !parsed_url.get("ok", false) { return _http1_fail(method, url, "invalid HTTP URL") }
   def host = to_str(parsed_url.get("host", ""))
   def port = int(parsed_url.get("port", 80))
   def target = to_str(parsed_url.get("target", "/"))
   if host.len == 0 { return _http1_fail(method, url, "missing HTTP host") }
   def sock = socket.socket_connect(host, port)
   if sock < 0 { return _http1_fail(method, url, "HTTP connect failed") }
   defer { socket.close_socket(sock) }
   socket.socket_set_timeout_ms(sock, timeout_sec * 1000)
   def authority = _http1_authority(host, port)
   def request_line = method + " " + target + " HTTP/1.1\r\n"
   mut headers_str = "Host: " + authority + "\r\n" + "User-Agent: " + ua + "\r\n" + "Connection: close\r\n"
   mut extra_headers = ""
   if is_dict(headers) {
      def items = _d.dict_items(headers)
      mut i = 0
      while i < items.len {
         def pair = items.get(i)
         def k = strip(to_str(pair.get(0)))
         def v = strip(to_str(pair.get(1)))
         if k.len > 0 && v.len > 0 && _http1_valid_token(k) && !_has_ctl(v) { extra_headers = extra_headers + k + ": " + v + "\r\n" }
         i += 1
      }
   } elif is_list(headers) || is_tuple(headers) {
      mut j = 0
      while j < headers.len {
         def line = strip(to_str(headers.get(j)))
         def colon = find(line, ":")
         if colon > 0 && !_has_ctl(line) {
            def k = strip(slice(line, 0, colon))
            if _http1_valid_token(k) { extra_headers = extra_headers + line + "\r\n" }
         }
         j += 1
      }
   }
   mut body_str = ""
   if data != nil && data != 0 {
      body_str = is_str(data) ? data : to_str(data)
      headers_str = headers_str + "Content-Length: " + to_str(body_str.len) + "\r\n"
   }
   def full_request = request_line + headers_str + extra_headers + "\r\n" + body_str
   if socket.write_socket_all(sock, full_request) != full_request.len { return _http1_fail(method, url, "HTTP write failed") }
   mut st = h1_response_new(method, 65536, 10485760)
   mut head_raw = ""
   mut head_done = false
   def deadline = ticks() + timeout_sec * 1000000000
   while !st.get("done", false) {
      if ticks() >= deadline { return _http1_fail(method, url, "HTTP read timeout") }
      def chunk = socket.read_socket(sock, 8192)
      if chunk.len == 0 {
         st = h1_response_feed(st, "", true)
         break
      }
      if !head_done && head_raw.len < 65536 {
         head_raw = head_raw + chunk
         if find(head_raw, "\r\n\r\n") >= 0 { head_done = true }
      }
      st = h1_response_feed(st, chunk, false)
      if !st.get("ok", false) { break }
   }
   if !st.get("ok", false) || !st.get("done", false) {
      return _http1_fail(method, url, to_str(st.get("message", "invalid HTTP response")))
   }
   def resp = st.get("response", _d.dict(4))
   def body = to_str(st.get("body", ""))
   def status = int(resp.get("status", 0))
   def head_end = find(head_raw, "\r\n\r\n")
   def raw_headers = head_end >= 0 ? slice(head_raw, 0, head_end) : ""
   def raw_wire = raw_headers.len > 0 ? (raw_headers + "\r\n\r\n" + body) : body
   {
      "ok": status >= 200 && status < 300,
      "protocol": to_str(resp.get("protocol", "HTTP/1.1")),
      "status": status,
      "reason": to_str(resp.get("reason", "")),
      "headers": resp.get("headers", _d.dict(16)),
      "raw_headers": raw_headers,
      "body": body,
      "raw": raw_wire,
      "raw_all_headers": raw_headers,
      "method": method,
      "url": url,
      "transport": "http1",
      "tls": false,
      "curl_code": 0,
      "error": "",
      "redirects": 0
   }
}

fn _http1_request(any method, any url, any data=0, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) dict {
   "Performs a plaintext HTTP/1.1 request via socket and returns parsed status, headers, and body."
   def m = _method(method)
   if !is_str(url) || url.len == 0 || _has_ctl(url) { return _http1_fail(m, url, "invalid URL") }
   def low = lower(url)
   if startswith(low, "https://") { return _http1_fail(m, url, "https requires libcurl(TLS)") }
   if !startswith(low, "http://") { return _http1_fail(m, url, "unsupported URL scheme; plaintext fallback supports http://") }
   def timeout_v = _timeout_sec(timeout_sec)
   def ua_v = _ua(user_agent)
   _curl_log(options, "info", "HTTP1 " + m + " " + url)
   mut current_url = url
   mut current_method = m
   mut current_data = data
   mut current_headers = headers
   mut redirects = 0
   mut final = _http1_fail(m, url, "request failed")
   def follow = _opt_bool(options, "follow", true)
   def max_redirects = _opt_int(options, "max_redirects", 10, 0, 100)
   while true {
      def parsed = _http1_exchange(current_method, current_url, current_data, current_headers, timeout_v, ua_v, options)
      final = parsed
      def status = int(parsed.get("status", 0))
      if !follow { break }
      if !(status == 301 || status == 302 || status == 303 || status == 307 || status == 308) { break }
      def response_headers = parsed.get("headers", dict(0))
      def location = is_dict(response_headers) ? response_headers.get("location", "") : ""
      if !is_str(location) || strip(location).len == 0 { break }
      if _has_ctl(location) { final = _http1_fail(current_method, current_url, "invalid redirect location") break }
      if redirects >= max_redirects {
         final = final.set("error", "too many redirects")
         final = final.set("ok", false)
         break
      }
      redirects += 1
      def next_url = _http1_resolve(current_url, location)
      if !_http1_same_origin(current_url, next_url) { current_headers = _http1_strip_sensitive_headers(current_headers) }
      current_url = next_url
      def next_low = lower(current_url)
      if startswith(next_low, "https://") {
         final = _http1_fail(current_method, current_url, "https requires libcurl(TLS)")
         break
      }
      if !startswith(next_low, "http://") {
         final = _http1_fail(current_method, current_url, "redirect left plaintext HTTP")
         break
      }
      if status == 303 || ((status == 301 || status == 302) && current_method != "GET" && current_method != "HEAD") {
         current_method = "GET"
         current_data = 0
      }
   }
   final = final.set("redirects", redirects)
   final
}

fn _curl_request_impl(any method, any url, any data=0, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) dict {
   "Performs an HTTP/HTTPS request via libcurl and returns parsed status, headers, and body."
   def m = _method(method)
   _curl_log(options, "info", m + " " + (is_str(url) ? url : to_str(url)))
   if !_load() { return _curl_result("", "", m, url, 1) }
   if !_curl_inited && _p_global_init {
      calls.any1(_p_global_init, _CURL_GLOBAL_ALL)
      _curl_inited = true
   }
   if !is_str(url) || url.len == 0 || _has_ctl(url) { return _curl_result("", "", m, url, 1) }
   def low = lower(url)
   if !(startswith(low, "http://") || startswith(low, "https://")) { return _curl_result("", "", m, url, 1) }
   def timeout_v = _timeout_sec(timeout_sec)
   def ua_v = _ua(user_agent)
   mut remove_tmp = true
   mut body_path = ""
   mut header_path = ""
   mut body_fp = 0
   mut header_fp = 0
   mut curl = 0
   mut slist = 0
   mut resolve_list = 0
   defer {
      if curl != 0 { calls.any1(_p_easy_cleanup, curl) }
      if slist != 0 && _p_slist_free_all != 0 { calls.any1(_p_slist_free_all, slist) }
      if resolve_list != 0 && _p_slist_free_all != 0 { calls.any1(_p_slist_free_all, resolve_list) }
      if body_fp != 0 { _fclose(body_fp) }
      if header_fp != 0 { _fclose(header_fp) }
      if remove_tmp {
         if body_path.len > 0 { match file_remove(body_path) { ok(ignoredok) -> { ignoredok } err(ignorederr) -> { ignorederr } } }
         if header_path.len > 0 { match file_remove(header_path) { ok(ignoredok) -> { ignoredok } err(ignorederr) -> { ignorederr } } }
      }
   }
   def body_tmp = _open_private_tmp("body")
   def header_tmp = _open_private_tmp("headers")
   body_path = to_str(body_tmp.get("path", ""))
   header_path = to_str(header_tmp.get("path", ""))
   body_fp = body_tmp.get("fp", 0)
   header_fp = header_tmp.get("fp", 0)
   if body_fp == 0 || header_fp == 0 { return _curl_result("", "", m, url, 1) }
   curl = calls.pointer0(_p_easy_init)
   if curl == 0 { return _curl_result("", "", m, url, 1) }
   mut body = ""
   def has_body = !(data == nil || data == 0)
   if has_body { body = is_str(data) ? data : to_str(data) }
   def body_c = has_body ? cstr(body) : 0
   slist = _headers_slist(headers)
   def ok_url  = calls.any3(_p_easy_setopt, curl, _CURLOPT_URL, cstr(url)) == 0
   def ok_wr   = calls.any3(_p_easy_setopt, curl, _CURLOPT_WRITEDATA, body_fp) == 0
   def ok_hdr  = calls.any3(_p_easy_setopt, curl, _CURLOPT_HEADERDATA, header_fp) == 0
   def ok_meth = calls.any3(_p_easy_setopt, curl, _CURLOPT_CUSTOMREQUEST, cstr(m)) == 0
   def ok_foll = calls.any3(_p_easy_setopt, curl, _CURLOPT_FOLLOWLOCATION, _opt_bool(options, "follow", true) ? 1 : 0) == 0
   def ok_maxr = calls.any3(_p_easy_setopt, curl, _CURLOPT_MAXREDIRS, _opt_int(options, "max_redirects", 20, 0, 100)) == 0
   def ok_fail = calls.any3(_p_easy_setopt, curl, _CURLOPT_FAILONERROR, _opt_bool(options, "fail_on_error", false) ? 1 : 0) == 0
   def ok_to   = calls.any3(_p_easy_setopt, curl, _CURLOPT_TIMEOUT, timeout_v) == 0
   def ok_ua   = calls.any3(_p_easy_setopt, curl, _CURLOPT_USERAGENT, cstr(ua_v)) == 0
   def ok_sig  = calls.any3(_p_easy_setopt, curl, _CURLOPT_NOSIGNAL, 1) == 0
   ;; Restrict libcurl to http/https on initial request and redirects to prevent SSRF via file://, gopher://, etc.
   if calls.any3(_p_easy_setopt, curl, _CURLOPT_PROTOCOLS_STR, cstr("http,https")) != 0 {
      _ = calls.any3(_p_easy_setopt, curl, _CURLOPT_PROTOCOLS, _CURLPROTO_HTTP_HTTPS)
   }
   if calls.any3(_p_easy_setopt, curl, _CURLOPT_REDIR_PROTOCOLS_STR, cstr("http,https")) != 0 {
      _ = calls.any3(_p_easy_setopt, curl, _CURLOPT_REDIR_PROTOCOLS, _CURLPROTO_HTTP_HTTPS)
   }
   mut ok_extra = true
   def timeout_ms = _opt_int_any(options, ["timeout_ms", "read_timeout_ms"], 0, 0, 2147483647)
   if timeout_ms > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_TIMEOUT_MS, timeout_ms) == 0 }
   def connect_timeout = _opt_int_any(options, ["connect_timeout", "connect_timeout_sec"], 0, 0, 3600)
   if connect_timeout > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_CONNECTTIMEOUT, connect_timeout) == 0 }
   def connect_timeout_ms = _opt_int(options, "connect_timeout_ms", 0, 0, 2147483647)
   if connect_timeout_ms > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_CONNECTTIMEOUT_MS, connect_timeout_ms) == 0 }
   if m == "HEAD" || _opt_bool(options, "nobody", false) { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_NOBODY, 1) == 0 }
   if m == "GET" && _opt_bool(options, "force_get", false) { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_HTTPGET, 1) == 0 }
   if m == "POST" && _opt_bool(options, "force_post", false) { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_POST, 1) == 0 }
   def referer = _opt_str_any(options, ["referer", "referrer"], "")
   if referer.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_REFERER, cstr(referer)) == 0 }
   if _opt_bool(options, "auto_referer", false) { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_AUTOREFERER, 1) == 0 }
   if _opt_has(options, "accept_encoding") {
      ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_ACCEPT_ENCODING, cstr(_opt_str(options, "accept_encoding", ""))) == 0
   } elif _opt_bool(options, "decompress", false) {
      ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_ACCEPT_ENCODING, cstr("")) == 0
   }
   def userpwd = _opt_str(options, "userpwd", "")
   if userpwd.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_USERPWD, cstr(userpwd)) == 0 }
   def username = _opt_str_any(options, ["username", "user"], "")
   if username.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_USERNAME, cstr(username)) == 0 }
   def password = _opt_str(options, "password", "")
   if password.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_PASSWORD, cstr(password)) == 0 }
   if _opt_has(options, "auth") || _opt_has(options, "auth_type") || userpwd.len > 0 || username.len > 0 {
      ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_HTTPAUTH, _curl_auth_mask(options.get("auth_type", options.get("auth", "basic")), 1)) == 0
   }
   def proxy_userpwd = _opt_str(options, "proxy_userpwd", "")
   if proxy_userpwd.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_PROXYUSERPWD, cstr(proxy_userpwd)) == 0 }
   def proxy_username = _opt_str_any(options, ["proxy_username", "proxy_user"], "")
   if proxy_username.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_PROXYUSERNAME, cstr(proxy_username)) == 0 }
   def proxy_password = _opt_str(options, "proxy_password", "")
   if proxy_password.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_PROXYPASSWORD, cstr(proxy_password)) == 0 }
   if _opt_has(options, "proxy_auth") || proxy_userpwd.len > 0 || proxy_username.len > 0 {
      ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_PROXYAUTH, _curl_auth_mask(options.get("proxy_auth", "basic"), 1)) == 0
   }
   def verify = _opt_bool(options, "verify", true)
   ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_SSL_VERIFYPEER, verify ? 1 : 0) == 0
   ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_SSL_VERIFYHOST, verify ? 2 : 0) == 0
   def ca = _opt_str_any(options, ["ca", "ca_info", "cainfo"], "")
   if ca.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_CAINFO, cstr(ca)) == 0 }
   def cert = _opt_str_any(options, ["cert", "ssl_cert"], "")
   if cert.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_SSLCERT, cstr(cert)) == 0 }
   def key = _opt_str_any(options, ["key", "ssl_key"], "")
   if key.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_SSLKEY, cstr(key)) == 0 }
   def cert_type = _opt_str(options, "cert_type", "")
   if cert_type.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_SSLCERTTYPE, cstr(cert_type)) == 0 }
   def key_type = _opt_str(options, "key_type", "")
   if key_type.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_SSLKEYTYPE, cstr(key_type)) == 0 }
   if _opt_has(options, "http_version") {
      ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_HTTP_VERSION, _curl_http_version(options.get("http_version"))) == 0
   }
   if _opt_has(options, "ip_resolve") {
      ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_IPRESOLVE, _curl_ip_resolve(options.get("ip_resolve"))) == 0
   }
   def iface = _opt_str_any(options, ["interface", "bind_interface"], "")
   if iface.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_INTERFACE, cstr(iface)) == 0 }
   def local_port = _opt_int(options, "local_port", 0, 0, 65535)
   if local_port > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_LOCALPORT, local_port) == 0 }
   def local_range = _opt_int(options, "local_port_range", 0, 0, 65535)
   if local_range > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_LOCALPORTRANGE, local_range) == 0 }
   def range_v = _opt_str(options, "range", "")
   if range_v.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_RANGE, cstr(range_v)) == 0 }
   def resume_from = _opt_int(options, "resume_from", -1, -1, 2147483647)
   if resume_from >= 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_RESUME_FROM, resume_from) == 0 }
   def max_filesize = _opt_int(options, "max_filesize", -1, -1, 2147483647)
   if max_filesize >= 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_MAXFILESIZE, max_filesize) == 0 }
   def low_speed_limit = _opt_int(options, "low_speed_limit", 0, 0, 2147483647)
   if low_speed_limit > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_LOW_SPEED_LIMIT, low_speed_limit) == 0 }
   def low_speed_time = _opt_int(options, "low_speed_time", 0, 0, 2147483647)
   if low_speed_time > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_LOW_SPEED_TIME, low_speed_time) == 0 }
   if _opt_bool(options, "tcp_keepalive", false) { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_TCP_KEEPALIVE, 1) == 0 }
   def unix_socket = _opt_str_any(options, ["unix_socket", "unix_socket_path"], "")
   if unix_socket.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_UNIX_SOCKET_PATH, cstr(unix_socket)) == 0 }
   if _opt_has(options, "resolve") {
      resolve_list = _string_slist(options.get("resolve"))
      if resolve_list != 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_RESOLVE, resolve_list) == 0 }
   }
   def dns = _opt_str_any(options, ["dns_servers", "dns"], "")
   if dns.len > 0 { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_DNS_SERVERS, cstr(dns)) == 0 }
   if _opt_has(options, "post_redirects") {
      ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_POSTREDIR, _curl_postredir(options.get("post_redirects"))) == 0
   }
   if _opt_bool(options, "verbose", false) { ok_extra = ok_extra && calls.any3(_p_easy_setopt, curl, _CURLOPT_VERBOSE, 1) == 0 }
   if _log_enabled(options, "debug") {
      _curl_log(options, "debug", "timeout=" + to_str(timeout_v) + "s connect_timeout_ms=" + to_str(connect_timeout_ms) + " follow=" + to_str(_opt_bool(options, "follow", true)) + " redirects=" + to_str(_opt_int(options, "max_redirects", 20, 0, 100)))
   }
   mut ok_body = true
   if has_body {
      ok_body = (calls.any3(_p_easy_setopt, curl, _CURLOPT_POSTFIELDS, body_c) == 0) &&
      (calls.any3(_p_easy_setopt, curl, _CURLOPT_POSTFIELDSIZE, body.len) == 0)
   }
   mut ok_head = true
   if slist != 0 { ok_head = calls.any3(_p_easy_setopt, curl, _CURLOPT_HTTPHEADER, slist) == 0 }
   def cookie = _opt_str(options, "cookie", "")
   mut ok_cookie = true
   if cookie.len > 0 { ok_cookie = calls.any3(_p_easy_setopt, curl, _CURLOPT_COOKIE, cstr(cookie)) == 0 }
   def cookie_file = _opt_str(options, "cookie_file", "")
   if cookie_file.len > 0 { ok_cookie = ok_cookie && calls.any3(_p_easy_setopt, curl, _CURLOPT_COOKIEFILE, cstr(cookie_file)) == 0 }
   def cookie_jar = _opt_str(options, "cookie_jar", "")
   if cookie_jar.len > 0 { ok_cookie = ok_cookie && calls.any3(_p_easy_setopt, curl, _CURLOPT_COOKIEJAR, cstr(cookie_jar)) == 0 }
   def proxy = _opt_str(options, "proxy", "")
   mut ok_proxy = true
   if proxy.len > 0 { ok_proxy = calls.any3(_p_easy_setopt, curl, _CURLOPT_PROXY, cstr(proxy)) == 0 }
   if !(ok_url && ok_wr && ok_hdr && ok_meth && ok_foll && ok_maxr && ok_fail && ok_to && ok_ua && ok_sig && ok_extra && ok_body && ok_head && ok_cookie && ok_proxy) {
      return _curl_result("", "", m, url, 1)
   }
   def res = calls.any1(_p_easy_perform, curl)
   _fclose(body_fp)
   body_fp = 0
   _fclose(header_fp)
   header_fp = 0
   def br = file_read(body_path)
   def hr = file_read(header_path)
   def out_body = is_ok(br) ? unwrap(br) : ""
   def out_headers = is_ok(hr) ? unwrap(hr) : ""
   if res != 0 {
      def er = _curl_result(out_headers, out_body, m, url, res)
      _curl_log(options, "error", m + " " + url + " -> curl " + to_str(res) + " " + er.get("error", ""))
      return er
   }
   def okr = _curl_result(out_headers, out_body, m, url, 0)
   _curl_log(options, okr.get("ok", false) ? "info" : "error", m + " " + url + " -> " + to_str(okr.get("status", 0)) + " " + okr.get("reason", "") + " " + to_str(out_body.len) + "B")
   okr
}

fn curl_request(any method, any url, any data=0, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) dict {
   "Performs an HTTP/HTTPS request, preferring libcurl and falling back to plaintext HTTP/1.1."
   if !_curl_disable() && _load() {
      return _curl_request_impl(method, url, data, headers, timeout_sec, user_agent, options)
   }
   return _http1_request(method, url, data, headers, timeout_sec, user_agent, options)
}

fn curl_request_raw(any method, any url, any data=0, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) str {
   "Performs a libcurl request and returns the final raw HTTP response."
   def r = curl_request(method, url, data, headers, timeout_sec, user_agent, options)
   if !is_dict(r) { return "" }
   r.get("raw", "")
}

fn curl_get(any url, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) dict {
   "Performs a libcurl GET request and returns parsed response metadata."
   curl_request("GET", url, 0, headers, timeout_sec, user_agent, options)
}

fn curl_fetch(any url, any timeout_sec=60, any user_agent="nytrix/1.0") any {
   "Fetches `url` via libcurl and returns the body string. Returns 0 on failure or non-2xx status."
   def r = curl_request("GET", url, 0, 0, timeout_sec, user_agent)
   if !is_dict(r) || !r.get("ok", false) { return 0 }
   r.get("body", "")
}
