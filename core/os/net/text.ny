;; Keywords: net text token ctl options
;; Wire-text checks and option parsing shared by the protocol modules.
;;
;; Control characters: net_has_ctl is the strict form (CR, LF, TAB and DEL
;; all count) for command arguments; net_has_ctl_header allows TAB, as field
;; values do (RFC 9110), and treats a non-string as unsafe.
;; References:
;; - core.os.net
;; - RFC 9110 (token, tchar)
module core.os.net.text(net_has_ctl, net_has_ctl_header, net_is_tchar, net_is_token,
   net_truthy, net_opt_bool)
use core
use core.str (lower, strip)

fn net_has_ctl(str s) bool {
   mut i = 0
   while i < s.len {
      def c = load8(s, i) & 255
      if c < 32 || c == 127 { return true }
      i += 1
   }
   false
}

fn net_has_ctl_header(any s) bool {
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

;; RFC 9110 tchar: ALPHA, DIGIT and !#$%&'*+-.^_`|~
fn net_is_tchar(int c) bool {
   ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
      c == 33 || c == 35 || c == 36 || c == 37 || c == 38 || c == 39 ||
      c == 42 || c == 43 || c == 45 || c == 46 || c == 94 || c == 95 ||
      c == 96 || c == 124 || c == 126)
}

;; A non-empty string of tchars (method names, header field names).
fn net_is_token(any s) bool {
   if !is_str(s) || s.len == 0 { return false }
   mut i = 0
   while i < s.len {
      if !net_is_tchar(load8(s, i) & 255) { return false }
      i += 1
   }
   true
}

;; Option truthiness: nil keeps `fallback`; ints are nonzero; strings are true
;; unless empty, "0", "false", "off", "no" or "never" (any case, trimmed).
fn net_truthy(any v, bool fallback=false) bool {
   if v == nil { return fallback }
   ;; A stored bool is `any` here, and dynamic `!= 0` treats `false` as
   ;; unequal to 0, so falsiness is tested first (keeps `follow: false` off).
   if !v { return false }
   if is_str(v) {
      def s = lower(strip(v))
      return !(s == "" || s == "0" || s == "false" || s == "off" || s == "no" || s == "never")
   }
   v ? true : false
}

;; options[key] through net_truthy; a missing key or non-dict keeps `fallback`.
fn net_opt_bool(any options, str key, bool fallback) bool {
   if !is_dict(options) || !options.contains(key) { return fallback }
   net_truthy(options.get(key), fallback)
}
