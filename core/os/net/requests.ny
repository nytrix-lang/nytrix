;; Keywords: net socket requests http-client request os
;; High-level HTTP requests for Nytrix.
;; This facade owns request policy and transport selection; framing, TLS identity,
;; and connection protocol state remain in their respective net modules.
;; If redirects or connection reuse are added, policy belongs here: key reuse by
;; origin and TLS/ALPN configuration, and strip origin-bound credentials when a
;; redirect crosses origins. These comments are design constraints, not a claim
;; that redirect following or pooling is currently implemented.
;; References:
;; - core.os.net
;; - core.os
module core.os.net.requests(
   request, request_raw, prepare_request, requests_prepare,
   requests_get, requests_get_host, requests_get_parsed, requests_get_host_parsed,
   requests_post, requests_put, requests_delete, requests_post_raw,
   requests_put_raw, requests_delete_raw, requests_request, requests_request_raw,
   requests, requests_parse_url, requests_parse_url_ex, requests_parse_query, requests_parse_response
)

use core.os.net.http
use core.os.net.curl as curl
use core.os.net.h2 as h2
use core.os.net.uri (uri_parse, uri_part)
use core.os.net.context as netctx
use core
use core.dict as _d
use core.str
use core.math.parse.data.json as jsonlib
use core.encoding as codec

fn _requests_empty_response(any url, any method, str transport="requests", str error="") dict {
   mut out = _d.dict(12)
   out["ok"] = false
   out["status"] = 0
   out["protocol"] = ""
   out["reason"] = ""
   out["headers"] = _d.dict(4)
   out["raw_headers"] = ""
   out["body"] = ""
   out["raw"] = ""
   out["method"] = upper(to_str(method))
   out["url"] = is_str(url) ? url : ""
   out["transport"] = transport
   out["error"] = error
   out
}

fn _has(any d, str key) bool { is_dict(d) && !__is_nil(d.get(key, nil)) }

fn _missing(any value) bool {
   if __is_nil(value) { return true }
   if is_int(value) { return int(value) == 0 }
   false
}

fn _truthy(any v, bool fallback=false) bool {
   if v == nil { return fallback }
   if is_int(v) { return v != 0 }
   if is_str(v) {
      def s = lower(strip(v))
      return !(s == "" || s == "0" || s == "false" || s == "off" || s == "no")
   }
   v ? true : false
}

fn _int_opt(any d, str key, int fallback) int {
   if !_has(d, key) { return fallback }
   def v = d.get(key)
   is_int(v) ? v : atoi(to_str(v))
}

fn _log_enabled(any opts, str want) bool { netctx.log_enabled(opts, want) }

fn _req_log(any opts, str want, str msg) int { netctx.log_line("http", want, msg, opts) }

fn _str_opt(any d, str key, str fallback="") str {
   if !_has(d, key) { return fallback }
   def v = d.get(key)
   is_str(v) ? v : to_str(v)
}

fn _header_name_eq(any a, str b) bool { is_str(a) && lower(strip(a)) == lower(strip(b)) }

fn _header_has(any headers, str name) bool {
   if !is_dict(headers) { return false }
   def items = _d.dict_items(headers)
   mut i = 0
   while i < items.len {
      if _header_name_eq(items.get(i).get(0), name) { return true }
      i += 1
   }
   false
}

fn _header_get(any headers, str name, str fallback="") str {
   if !is_dict(headers) { return fallback }
   def items = _d.dict_items(headers)
   mut i = 0
   while i < items.len {
      def pair = items.get(i)
      if _header_name_eq(pair.get(0), name) { return to_str(pair.get(1)) }
      i += 1
   }
   fallback
}

fn _header_set_default(dict headers, str name, any value) dict {
   if !_header_has(headers, name) { headers[name] = is_str(value) ? value : to_str(value) }
   headers
}

fn _merge_headers(any a, any b) dict {
   mut out = _d.dict(16)
   if is_dict(a) { out = _d.dict_merge(out, a) }
   if is_dict(b) { out = _d.dict_merge(out, b) }
   out
}

fn _quote(any value, bool plus=false) str {
   mut s = ""
   if is_str(value) { s = str(value) }
   elif is_int(value) { s = to_str(int(value)) }
   else { s = to_str(value) }
   plus ? codec.url_encode(s) : codec.percent_encode(s)
}

fn _append_pair(any builder, any key, any value, bool plus, bool prepend) any {
   if prepend { builder = builder_append(builder, "&") }
   builder = builder_append(builder, _quote(key, plus) + "=" + _quote(value, plus))
   builder
}

fn _encode_pairs(any params, bool plus=true) str {
   if _missing(params) { return "" }
   if is_str(params) {
      def p = strip(params)
      startswith(p, "?") ? slice(p, 1, p.len) : p
   } elif is_dict(params) {
      mut b = Builder(128)
      def items = _d.dict_items(params)
      mut int i = 0
      mut int pair_count = 0
      while i < items.len {
         def pair = items.get(i)
         def k = pair.get(0)
         def v = pair.get(1)
         if is_list(v) || is_tuple(v) {
            mut int j = 0
            while j < v.len {
               b = _append_pair(b, k, v.get(j), plus, pair_count > 0)
               pair_count += 1
               j += 1
            }
         } else {
            b = _append_pair(b, k, v, plus, pair_count > 0)
            pair_count += 1
         }
         i += 1
      }
      def out = builder_to_str(b)
      builder_free(b)
      out
   } elif is_list(params) || is_tuple(params) {
      mut b = Builder(128)
      mut int i = 0
      mut int pair_count = 0
      while i < params.len {
         def p = params.get(i)
         if (is_list(p) || is_tuple(p)) && p.len >= 2 {
            b = _append_pair(b, p.get(0), p.get(1), plus, pair_count > 0)
            pair_count += 1
         }
         i += 1
      }
      def out = builder_to_str(b)
      builder_free(b)
      out
   } else {
      ""
   }
}

fn _append_query(str url, any params) str {
   def q = _encode_pairs(params, true)
   if q.len == 0 { return url }
   def hash_i = find(url, "#")
   mut base = url
   mut frag = ""
   if hash_i >= 0 {
      base = slice(url, 0, hash_i)
      frag = slice(url, hash_i, url.len)
   }
   def sep = find(base, "?") >= 0 ? (endswith(base, "?") || endswith(base, "&") ? "" : "&") : "?"
   base + sep + q + frag
}

fn _cookie_string(any cookies) str {
   if _missing(cookies) { return "" }
   if is_str(cookies) { return cookies }
   if !is_dict(cookies) { return "" }
   def items = _d.dict_items(cookies)
   mut b, i = Builder(128), 0
   while i < items.len {
      def pair = items.get(i)
      if i > 0 { b = builder_append(b, "; ") }
      b = builder_append(b, _quote(pair.get(0), false) + "=" + _quote(pair.get(1), false))
      i += 1
   }
   def out = builder_to_str(b)
   builder_free(b)
   out
}

fn _b64(str s) str {
   codec.base64_encode(ptr_add(s, 0), s.len)
}

fn _strip_ctl(str s, bool strip_quotes=false) str {
   mut b = Builder(s.len)
   mut i = 0
   while i < s.len {
      def c = load8(s, i) & 255
      if c >= 32 && c != 127 && (!strip_quotes || (c != 34 && c != 92)) {
         b = builder_append(b, slice(s, i, i + 1))
      }
      i += 1
   }
   def out = builder_to_str(b)
   builder_free(b)
   out
}

fn _has_auth_ctl(str s) bool {
   mut i = 0
   while i < s.len {
      def c = load8(s, i) & 255
      if c < 32 || c == 127 { return true }
      i += 1
   }
   false
}

fn _multipart_contains(any fields, any files, str needle) bool {
   if is_dict(fields) {
      def items = _d.dict_items(fields)
      mut i = 0
      while i < items.len {
         if find(to_str(items.get(i).get(1)), needle) >= 0 { return true }
         i += 1
      }
   }
   if is_dict(files) {
      def items = _d.dict_items(files)
      mut i = 0
      while i < items.len {
         def fv = items.get(i).get(1)
         def content = is_dict(fv) ? _str_opt(fv, "content", "") : (is_str(fv) ? fv : to_str(fv))
         if find(content, needle) >= 0 { return true }
         i += 1
      }
   }
   false
}

fn _multipart_body(any fields, any files, str boundary) str {
   mut b = Builder(1024)
   if is_dict(fields) {
      def items = _d.dict_items(fields)
      mut i = 0
      while i < items.len {
         def pair = items.get(i)
         def safe_name = _strip_ctl(to_str(pair.get(0)), true)
         b = builder_append(b, "--" + boundary + "\r\n")
         b = builder_append(b, "Content-Disposition: form-data; name=\"" + safe_name + "\"\r\n\r\n")
         b = builder_append(b, to_str(pair.get(1)) + "\r\n")
         i += 1
      }
   }
   if is_dict(files) {
      def items = _d.dict_items(files)
      mut i = 0
      while i < items.len {
         def pair = items.get(i)
         def name = _strip_ctl(to_str(pair.get(0)), true)
         def fv = pair.get(1)
         mut filename = name
         mut ctype = "application/octet-stream"
         mut content = ""
         if is_dict(fv) {
            filename = _strip_ctl(_str_opt(fv, "filename", filename), true)
            def raw_ct = _strip_ctl(_str_opt(fv, "content_type", _str_opt(fv, "type", ctype)), false)
            ctype = raw_ct.len > 0 ? raw_ct : "application/octet-stream"
            content = _str_opt(fv, "content", "")
         } else {
            content = is_str(fv) ? fv : to_str(fv)
         }
         b = builder_append(b, "--" + boundary + "\r\n")
         b = builder_append(b, "Content-Disposition: form-data; name=\"" + name + "\"; filename=\"" + filename + "\"\r\n")
         b = builder_append(b, "Content-Type: " + ctype + "\r\n\r\n")
         b = builder_append(b, content + "\r\n")
         i += 1
      }
   }
   b = builder_append(b, "--" + boundary + "--\r\n")
   def out = builder_to_str(b)
   builder_free(b)
   out
}

fn _apply_auth(dict spec, dict headers, dict curl_opts) list {
   def bearer = _str_opt(spec, "bearer", _str_opt(spec, "token", ""))
   if bearer.len > 0 && !_has_auth_ctl(bearer) {
      headers = _header_set_default(headers, "Authorization", "Bearer " + bearer)
      curl_opts["auth_type"] = "bearer"
      return [headers, curl_opts]
   }
   def auth_spec = spec.get("auth", nil)
   if auth_spec == nil { return [headers, curl_opts] }
   if is_dict(auth_spec) {
      def typ = lower(_str_opt(auth_spec, "type", "basic"))
      def user = _str_opt(auth_spec, "username", _str_opt(auth_spec, "user", ""))
      def password = _str_opt(auth_spec, "password", _str_opt(auth_spec, "pass", ""))
      def token = _str_opt(auth_spec, "token", "")
      if token.len > 0 && !_has_auth_ctl(token) {
         headers = _header_set_default(headers, "Authorization", "Bearer " + token)
         curl_opts["auth_type"] = "bearer"
         return [headers, curl_opts]
      }
      if (user.len > 0 || password.len > 0) && !_has_auth_ctl(user) && !_has_auth_ctl(password) {
         curl_opts["username"] = user
         curl_opts["password"] = password
         curl_opts["auth_type"] = typ
         if typ == "basic" { headers = _header_set_default(headers, "Authorization", "Basic " + _b64(user + ":" + password)) }
      }
      return [headers, curl_opts]
   }
   if is_list(auth_spec) || is_tuple(auth_spec) {
      mut user = ""
      mut password = ""
      if auth_spec.len >= 1 { user = to_str(auth_spec.get(0)) }
      if auth_spec.len >= 2 { password = to_str(auth_spec.get(1)) }
      if (user.len > 0 || password.len > 0) && !_has_auth_ctl(user) && !_has_auth_ctl(password) {
         curl_opts["username"] = user
         curl_opts["password"] = password
         curl_opts["auth_type"] = "basic"
         headers = _header_set_default(headers, "Authorization", "Basic " + _b64(user + ":" + password))
      }
      return [headers, curl_opts]
   }
   if is_str(auth_spec) {
      mut user = auth_spec
      mut password = ""
      def c = find(auth_spec, ":")
      if c >= 0 {
         user = slice(auth_spec, 0, c)
         password = slice(auth_spec, c + 1, auth_spec.len)
      }
      if (user.len > 0 || password.len > 0) && !_has_auth_ctl(user) && !_has_auth_ctl(password) {
         curl_opts["username"] = user
         curl_opts["password"] = password
         curl_opts["auth_type"] = "basic"
         headers = _header_set_default(headers, "Authorization", "Basic " + _b64(user + ":" + password))
      }
      return [headers, curl_opts]
   }
   [headers, curl_opts]
}

fn _basic_auth_spec(str user, str password) dict {
   {
      "type": "basic",
      "username": user,
      "password": password
   }
}

fn _normalize_auth_spec(dict spec) dict {
   def auth_raw = spec.get("auth", nil)
   if is_list(auth_raw) || is_tuple(auth_raw) {
      def user = auth_raw.len >= 1 ? to_str(auth_raw.get(0)) : ""
      def password = auth_raw.len >= 2 ? to_str(auth_raw.get(1)) : ""
      spec["auth"] = _basic_auth_spec(user, password)
   } elif is_str(auth_raw) {
      def c = find(auth_raw, ":")
      def user = c >= 0 ? slice(auth_raw, 0, c) : auth_raw
      def password = c >= 0 ? slice(auth_raw, c + 1, auth_raw.len) : ""
      spec["auth"] = _basic_auth_spec(user, password)
   }
   spec
}

fn _apply_context_defaults(dict opts, dict ctx) dict {
   if !_has(opts, "log_level") { opts["log_level"] = ctx.get("log_level", "quiet") }
   if !_has(opts, "color") { opts["color"] = ctx.get("color", true) }
   if !_has(opts, "curl_log") { opts["curl_log"] = false }
   opts
}

fn _apply_named_headers(dict headers, dict spec) dict {
   if _has(spec, "user_agent") { _header_set_default(headers, "User-Agent", spec.get("user_agent")) }
   if _has(spec, "accept") { _header_set_default(headers, "Accept", spec.get("accept")) }
   if _has(spec, "referer") { _header_set_default(headers, "Referer", spec.get("referer")) }
   if _has(spec, "referrer") { _header_set_default(headers, "Referer", spec.get("referrer")) }
   headers
}

fn _prepare_body(dict spec, dict headers, str req_url) list {
   mut body = ""
   mut has_body = false
   if _has(spec, "json") {
      body = jsonlib.json_encode(spec.get("json"))
      has_body = true
      _header_set_default(headers, "Content-Type", "application/json")
   } elif _has(spec, "form") {
      body = _encode_pairs(spec.get("form"), true)
      has_body = true
      _header_set_default(headers, "Content-Type", "application/x-www-form-urlencoded")
   } elif _has(spec, "multipart") || _has(spec, "files") {
      def mp_fields = spec.get("multipart", spec.get("fields", 0))
      def mp_files = spec.get("files", 0)
      mut boundary = "----nytrix-" + to_hex(__rand64() & 0x7fffffffffffffff, 16) + to_hex(__rand64() & 0x7fffffffffffffff, 16)
      mut tries = 0
      while tries < 8 && _multipart_contains(mp_fields, mp_files, boundary) {
         boundary = "----nytrix-" + to_hex(__rand64() & 0x7fffffffffffffff, 16) + to_hex(__rand64() & 0x7fffffffffffffff, 16)
         tries += 1
      }
      body = _multipart_body(mp_fields, mp_files, boundary)
      has_body = true
      _header_set_default(headers, "Content-Type", "multipart/form-data; boundary=" + boundary)
   } elif _has(spec, "body") {
      body = to_str(spec.get("body"))
      has_body = true
   } elif _has(spec, "data") {
      def d = spec.get("data")
      if is_dict(d) || is_list(d) || is_tuple(d) {
         body = _encode_pairs(d, true)
         _header_set_default(headers, "Content-Type", "application/x-www-form-urlencoded")
      } else {
         body = is_str(d) ? d : to_str(d)
      }
      has_body = true
   }
   [body, has_body, headers]
}

fn prepare_request(any method, any url=0, any data=0, any headers=0, any options=0) dict {
   "Normalizes request options into `{method,url,body,headers,options}` without sending it."
   def ctx = netctx.context()
   mut spec = _d.dict(32)
   if is_dict(method) && _missing(url) {
      spec = _d.dict_clone(method)
      if is_dict(options) { spec = _d.dict_merge(spec, options) }
   } else {
      if is_dict(options) { spec = _d.dict_clone(options) }
      spec["method"] = method
      spec["url"] = url
      if !_missing(data) { spec["data"] = data }
      if is_dict(headers) { spec["headers"] = headers }
   }
   mut req_url = _str_opt(spec, "url", _str_opt(spec, "uri", ""))
   req_url = _append_query(req_url, spec.get("params", spec.get("query", 0)))
   mut out_headers = _merge_headers(spec.get("headers", 0), spec.get("extra_headers", 0))
   out_headers = _apply_named_headers(out_headers, spec)
   def body_state = _prepare_body(spec, out_headers, req_url)
   mut body, has_body = body_state.get(0, ""), body_state.get(1, false)
   out_headers = body_state.get(2, out_headers)
   if _has(spec, "content_type") { _header_set_default(out_headers, "Content-Type", spec.get("content_type")) }
   def cookie = _cookie_string(spec.get("cookies", spec.get("cookie", 0)))
   if cookie.len > 0 {
      _header_set_default(out_headers, "Cookie", cookie)
      spec["cookie"] = cookie
   }
   spec = _normalize_auth_spec(spec)
   mut curl_opts = _d.dict_clone(spec)
   def auth_state = _apply_auth(spec, out_headers, curl_opts)
   out_headers, curl_opts = auth_state.get(0, out_headers), auth_state.get(1, curl_opts)
   curl_opts = _apply_context_defaults(curl_opts, ctx)
   mut m = upper(strip(_str_opt(spec, "method", "")))
   if m.len == 0 { m = has_body ? "POST" : "GET" }
   def ua = _header_get(out_headers, "User-Agent", _str_opt(spec, "user_agent", "nytrix/1.0"))
   def ctx_timeout = ctx.get("timeout_ms", -1)
   def timeout_fallback = ctx_timeout > 0 ? max(1, ctx_timeout / 1000) : 60
   def timeout_sec = _int_opt(spec, "timeout_sec", _int_opt(spec, "timeout", timeout_fallback))
   mut parsed = _truthy(spec.get("parsed", true), true)
   if _truthy(spec.get("raw", false), false) { parsed = false }
   return {
      "method": m, "url": req_url, "body": has_body ? body : 0,
      "headers": out_headers, "options": curl_opts, "timeout_sec": timeout_sec,
      "user_agent": ua, "parsed": parsed, "has_body": has_body
   }
}

fn requests_prepare(any method, any url=0, any data=0, any headers=0, any options=0) dict {
   "Runs the requests prepare operation."
   prepare_request(method, url, data, headers, options)
}

fn _requests_is_https(any url) bool {
   is_str(url) && startswith(lower(strip(url)), "https://")
}

fn _requests_is_http_url(any url) bool {
   if !is_str(url) { return false }
   def u = lower(strip(url))
   startswith(u, "http://") || startswith(u, "https://")
}

fn _requests_native_h2(dict p) dict {
   def url = to_str(p.get("url", ""))
   def method = to_str(p.get("method", "GET"))
   def u = uri_parse(url)
   if !u["ok"] || u["scheme"] != "https" || !u["has_authority"] || u["host"].len == 0 ||
   int(u["port"]) <= 0 || u["ipv6"] || int(u["userinfo_len"]) > 0 {
      return _requests_empty_response(url, method, "native-h2", "HTTP/2 requires a valid HTTPS URL with a DNS or IPv4 host")
   }
   mut target = uri_part(url, u, "path")
   if target.len == 0 { target = "/" }
   if u["has_query"] { target += "?" + uri_part(url, u, "query") }
   def hdr = p.get("headers", 0)
   mut fields = []
   if is_dict(hdr) {
      def pairs = _d.dict_items(hdr)
      mut i = 0
      while i < pairs.len {
         fields = fields.append([to_str(pairs[i][0]), to_str(pairs[i][1])])
         i += 1
      }
   }
   def opts = p.get("options", 0)
   def body = p.get("has_body", false) ? to_str(p.get("body", "")) : ""
   def roots = is_list(opts.get("roots", 0)) ? opts.get("roots") : []
   def seconds = max(1, min(3600, int(p.get("timeout_sec", 60))))
   def max_body = max(0, min(67108864, _int_opt(opts, "max_body", 67108864)))
   def r = h2.h2_client_request(to_str(u["host"]), int(u["port"]), method, target, fields,
      body, roots, seconds * 1000, max_body)
   if !r.get("ok", false) {
      mut failed = _requests_empty_response(url, method, "native-h2", "HTTP/2 request failed")
      failed["error_code"] = r.get("error", 0)
      failed["h2_error"] = r.get("h2_error", 0)
      failed["stage"] = r.get("stage", "")
      return failed
   }
   {"ok": true, "status": r.get("status", 0), "protocol": "HTTP/2", "reason": "",
      "headers": r.get("headers", _d.dict(4)), "raw_headers": "", "body": r.get("body", ""),
      "raw": "", "trailers": r.get("trailers", []), "stream": r.get("stream", 0),
      "transport": "native-h2", "error": ""}
}

fn _finish(dict r, dict p, str transport) dict {
   r["method"] = p.get("method", "GET")
   r["url"] = p.get("url", "")
   if r.get("transport", "").len == 0 { r["transport"] = transport }
   r["request"] = _request_summary(p)
   r
}

fn _redacted_headers(any headers) dict {
   mut out = _d.dict(16)
   if !is_dict(headers) { return out }
   def items = _d.dict_items(headers)
   mut i = 0
   while i < items.len {
      def pair = items.get(i)
      def k = to_str(pair.get(0))
      def kl = lower(strip(k))
      def sensitive = kl == "authorization" || kl == "proxy-authorization" || kl == "cookie" || kl == "x-api-key"
      out[k] = sensitive ? "[REDACTED]" : pair.get(1)
      i += 1
   }
   out
}

fn _request_summary(dict p) dict {
   {
      "method": p.get("method", "GET"),
      "url": p.get("url", ""),
      "headers": _redacted_headers(p.get("headers", 0)),
      "body_len": p.get("has_body", false) ? to_str(p.get("body", "")).len : 0
   }
}

fn _request_label(str method, str url) str { method + " " + url }

fn _log_prepared_debug(dict opts, dict p, bool prefer_curl) int {
   def body = p.get("body", 0)
   def headers = p.get("headers", 0)
   def blen = p.get("has_body", false) ? to_str(body).len : 0
   def timeout = " timeout=" + to_str(p.get("timeout_sec", 60)) + "s"
   def transport = " transport=" + (prefer_curl ? "curl" : "socket")
   _req_log(opts, "debug", "headers=" + to_str(headers.len) + " body=" + to_str(blen) + "B" + timeout + transport)
}

fn _log_parsed_result(dict opts, str method, str url, dict r) int {
   def status = to_str(r.get("status", 0)) + " " + r.get("reason", "")
   def size = to_str(r.get("body", "").len) + "B"
   _req_log(opts, r.get("ok", false) ? "info" : "error", _request_label(method, url) + " -> " + status + " " + size)
}

fn _log_raw_result(dict opts, str method, str url, any raw) int {
   _req_log(opts, "info", _request_label(method, url) + " -> raw " + to_str(raw.len) + "B")
}

fn _send_prepared(dict p) any {
   def method = p.get("method", "GET")
   def url = p.get("url", "")
   def body = p.get("body", 0)
   def headers = p.get("headers", 0)
   def opts = p.get("options", 0)
   def parsed = p.get("parsed", true)
   def native_h2 = lower(to_str(opts.get("transport", ""))) == "h2"
   def prefer_curl = _truthy(opts.get("curl", true), true) && lower(to_str(opts.get("transport", ""))) != "socket"
   _req_log(opts, "info", _request_label(method, url))
   if _log_enabled(opts, "debug") {
      _log_prepared_debug(opts, p, prefer_curl && !native_h2)
   }
   if native_h2 {
      ;; Raw HTTP/1.x wire responses cannot represent HTTP/2 binary frames.
      if !parsed { return "" }
      def r = _finish(_requests_native_h2(p), p, "native-h2")
      _log_parsed_result(opts, method, url, r)
      return r
   }
   if _requests_is_http_url(url) && prefer_curl && curl.curl_available() {
      if parsed {
         def r = _finish(curl.curl_request(method, url, body, headers, p.get("timeout_sec", 60), p.get("user_agent", "nytrix/1.0"), opts), p, "curl")
         _log_parsed_result(opts, method, url, r)
         return r
      }
      def raw = curl.curl_request_raw(method, url, body, headers, p.get("timeout_sec", 60), p.get("user_agent", "nytrix/1.0"), opts)
      _log_raw_result(opts, method, url, raw)
      return raw
   }
   if _requests_is_https(url) {
      return parsed ? _requests_empty_response(url, method, "curl-unavailable", "HTTPS requires libcurl") : ""
   }
   if parsed {
      def r = _finish(http_request_url_parsed(method, url, body, headers), p, "socket")
      _log_parsed_result(opts, method, url, r)
      return r
   }
   def raw = http_request_url(method, url, body, headers)
   _log_raw_result(opts, method, url, raw)
   raw
}

fn requests_request(any method, any url=0, any data=0, any headers=0, any options=0) dict {
   "Performs an HTTP request and returns a parsed response. `method` may also be a full options dict."
   def p = prepare_request(method, url, data, headers, options)
   p["parsed"] = true
   _send_prepared(p)
}

fn requests_request_raw(any method, any url=0, any data=0, any headers=0, any options=0) str {
   "Performs an HTTP request and returns the final raw response string."
   def p = prepare_request(method, url, data, headers, options)
   p["parsed"] = false
   _send_prepared(p)
}

fn request(any method, any url=0, any data=0, any headers=0, any options=0) dict {
   "Alias for `requests_request`; accepts positional args or one options dict."
   requests_request(method, url, data, headers, options)
}

fn request_raw(any method, any url=0, any data=0, any headers=0, any options=0) str {
   "Alias for `requests_request_raw`; accepts positional args or one options dict."
   requests_request_raw(method, url, data, headers, options)
}

fn requests(any url, any method="GET", any data=0, any headers=0, bool parsed=true, any options=0) any {
   "Unified requests entrypoint. Pass either `(url, method, data, headers, parsed, options)` or one dict."
   if is_dict(url) {
      def p = prepare_request(url)
      p["parsed"] = _truthy(url.get("parsed", parsed), parsed) && !_truthy(url.get("raw", false), false)
      return _send_prepared(p)
   }
   def p = prepare_request(method, url, data, headers, options)
   p["parsed"] = parsed
   _send_prepared(p)
}

fn _requests_host(any method, any host, int port, any path, any headers=0, any data=0, bool parsed=false) any {
   if parsed { return http_request(method, host, port, path, data, headers) }
   http_request_raw(method, host, port, path, data, headers)
}

fn requests_get(any url) str {
   "Performs a raw HTTP GET request by URL."
   requests_request_raw("GET", url)
}

fn requests_get_host(any host, int port, any path) str {
   "Performs a raw HTTP GET request using host/port/path."
   _requests_host("GET", host, port, path)
}

fn requests_get_parsed(any url, any headers=0, any options=0) dict {
   "Performs HTTP GET request by URL and returns parsed response."
   requests_request("GET", url, 0, headers, options)
}

fn requests_get_host_parsed(any host, int port, any path, any headers=0) dict {
   "Performs HTTP GET request using host/port/path and returns parsed response."
   _requests_host("GET", host, port, path, headers, 0, true)
}

fn requests_post_raw(any url, any data, any headers=0, any options=0) str {
   "Performs a raw HTTP POST request by URL."
   requests_request_raw("POST", url, data, headers, options)
}

fn requests_put_raw(any url, any data, any headers=0, any options=0) str {
   "Performs a raw HTTP PUT request by URL."
   requests_request_raw("PUT", url, data, headers, options)
}

fn requests_delete_raw(any url, any headers=0, any options=0) str {
   "Performs a raw HTTP DELETE request by URL."
   requests_request_raw("DELETE", url, 0, headers, options)
}

fn requests_post(any url, any data, any headers=0, any options=0) dict {
   "Performs an HTTP POST request by URL and returns parsed response."
   requests_request("POST", url, data, headers, options)
}

fn requests_put(any url, any data, any headers=0, any options=0) dict {
   "Performs an HTTP PUT request by URL and returns parsed response."
   requests_request("PUT", url, data, headers, options)
}

fn requests_delete(any url, any headers=0, any options=0) dict {
   "Performs an HTTP DELETE request by URL and returns parsed response."
   requests_request("DELETE", url, 0, headers, options)
}

fn requests_parse_url(any url) list {
   "Parses URL string into `[host, port, target]`."
   http_parse_url(url)
}

fn requests_parse_url_ex(any url) dict {
   "Parses URL string into detailed response map."
   http_parse_url_ex(url)
}

fn requests_parse_query(any query) dict {
   "Parses URL query into a dictionary."
   http_parse_query(query)
}

fn requests_parse_response(any raw) dict {
   "Parses raw HTTP response into structured map."
   http_parse_response(raw)
}

#main {
   def p = prepare_request({
         "url": "http://example.test/path",
         "method": "POST",
         "params": {"q": "ny request", "page": 2},
         "json": {"ok": true, "n": 7},
         "headers": {"X-Test": "yes"},
         "cookies": {"sid": "abc 123"},
         "auth": ["u", "p"],
         "timeout": 5,
         "follow": false,
         "proxy": "http://127.0.0.1:9"
      })
   assert_eq(p.get("method", ""), "POST", "prepared method")
   assert(str_contains(p.get("url", ""), "q=ny+request"), "prepared query")
   assert_eq(_header_get(p.get("headers", 0), "content-type", ""), "application/json", "json content type")
   assert(str_contains(_header_get(p.get("headers", 0), "cookie", ""), "sid=abc%20123"), "cookie header")
   assert(startswith(_header_get(p.get("headers", 0), "authorization", ""), "Basic "), "basic auth header")
   assert_eq(p.get("timeout_sec", 0), 5, "timeout prepared")
   assert_eq(p.get("options", 0).get("follow", true), false, "curl options preserved")
   def f = prepare_request({"url": "http://example.test/upload", "form": {"a": "b c"}})
   assert_eq(f.get("body", ""), "a=b+c", "form body")
   def parts = requests_parse_url("http://example.com:8080/foo/bar")
   assert_eq(parts.get(0), "example.com", "parse host")
   assert_eq(parts.get(1), 8080, "parse port")
   assert_eq(parts.get(2), "/foo/bar", "parse path")
   def ex = requests_parse_url_ex("https://user:pw@example.org/a/b?x=1#f")
   assert(ex.get("ok", false), "url_ex ok")
   assert_eq(ex.get("scheme", ""), "https", "url_ex scheme")
   assert_eq(ex.get("userinfo", ""), "user:pw", "url_ex userinfo")
   assert_eq(ex.get("host", ""), "example.org", "url_ex host")
   assert_eq(ex.get("port", 0), 443, "url_ex default port")
   assert_eq(ex.get("target", ""), "/a/b?x=1", "url_ex target")
   def q = requests_parse_query("a=1&b=hello&c")
   assert_eq(q.get("a"), "1", "query a")
   assert_eq(q.get("b"), "hello", "query b")
   assert_eq(q.get("c"), 1, "query c flag")
   def parsed = requests_parse_response("HTTP/1.1 404 Not Found\r\nContent-Length: 3\r\n\r\nbad")
   assert_eq(parsed.get("status", 0), 404, "parse response status")
   assert_eq(parsed.get("reason", ""), "Not Found", "parse response reason")
   assert_eq(parsed.get("body", ""), "bad", "parse response body")
   def raw_meta = "HTTP/1.1 201 Created\r\nContent-Length: 5\r\nX-Test: ok\r\n\r\nhelloignored"
   def meta = requests_parse_response(raw_meta)
   assert_eq(meta.get("ok", false), true, "parse response metadata ok")
   assert_eq(meta.get("status", 0), 201, "parse response metadata status")
   assert_eq(meta.get("reason", ""), "Created", "parse response metadata reason")
   assert_eq(meta.get("body", ""), "hello", "parse response content length")
   assert_eq(meta.get("headers", 0).get("x-test", ""), "ok", "parse response header lookup")
   print("✓ core.os.net.requests self-test passed")
}
