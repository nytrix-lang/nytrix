;; Keywords: net http https client fetch os
;; Generic HTTP/HTTPS fetch front end over the pure-Ny client engine.
;;
;; Every request runs through core.os.net.client: HTTP/1.1, HTTP/1.1 over
;; TLS 1.3, or HTTP/2 when ALPN selects it, with one redirect engine and one
;; deadline. No libcurl is loaded. Legacy NY_CURL_DISABLE and NY_CURL_DISABLE_LIBCURL
;; are still accepted and change nothing, since there is no other route.
;; References:
;; - core.os.net
;; - core.os.net.client
module core.os.net.fetch(fetch_available, fetch_request, fetch_request_raw, fetch_get, fetch_body)
use core
use core.str (upper, strip)
use core.os.net.text (net_has_ctl_header, net_opt_bool)
use core.os.net.context as netctx
use core.os.net.client (net_http_request)

;; The native client is always present; kept for callers that probed libcurl.
fn fetch_available() bool { true }

fn _timeout_sec(any v) int {
   if !is_int(v) { return 60 }
   if v < 1 { return 1 }
   if v > 3600 { return 3600 }
   v
}

fn _ua(any v) str {
   if !is_str(v) || v.len == 0 || net_has_ctl_header(v) { return "nytrix/1.0" }
   v
}

fn _method(any v) str {
   mut m = upper(strip(to_str(v)))
   if m.len == 0 || net_has_ctl_header(m) { return "GET" }
   m
}

fn _fetch_log(any options, str want, str msg) int {
   if !net_opt_bool(options, "fetch_log", true) || !net_opt_bool(options, "curl_log", true) { return 0 }
   netctx.log_line("fetch", want, msg, options)
}

fn fetch_request(any method, any url, any data=0, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) dict {
   "Performs an HTTP/HTTPS request and returns parsed status, headers, body, transport, tls, alpn and redirects."
   def m = _method(method)
   def label = m + " " + (is_str(url) ? url : to_str(url))
   _fetch_log(options, "info", label)
   def r = net_http_request(m, url, data, headers, _timeout_sec(timeout_sec), _ua(user_agent), options)
   def outcome = r.get("ok", false) ? "info" : "error"
   def tail = to_str(r.get("error", "")).len > 0 ? " (" + to_str(r.get("error", "")) + ")" : ""
   _fetch_log(options, outcome, label + " -> " + to_str(r.get("status", 0)) + " " + to_str(r.get("reason", "")) + " " +
      to_str(to_str(r.get("body", "")).len) + "B via " + to_str(r.get("transport", "")) + tail)
   r
}

fn fetch_request_raw(any method, any url, any data=0, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) str {
   "Performs a request and returns the final raw response (head + body)."
   def r = fetch_request(method, url, data, headers, timeout_sec, user_agent, options)
   if !is_dict(r) { return "" }
   to_str(r.get("raw", ""))
}

fn fetch_get(any url, any headers=0, any timeout_sec=60, any user_agent="nytrix/1.0", any options=0) dict {
   "Performs a GET request and returns parsed response metadata."
   fetch_request("GET", url, 0, headers, timeout_sec, user_agent, options)
}

fn fetch_body(any url, any timeout_sec=60, any user_agent="nytrix/1.0") any {
   "Fetches `url` and returns the body string. Returns 0 on failure or non-2xx status."
   def r = fetch_request("GET", url, 0, 0, timeout_sec, user_agent)
   if !is_dict(r) || !r.get("ok", false) { return 0 }
   r.get("body", "")
}
