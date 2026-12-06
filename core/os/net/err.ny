;; Keywords: net error errno network
;; Unified network error codes shared by err/uri/dns/socket and later TLS/HTTP.
;; References:
;; - core.os.net
;; - RFC 1035 (DNS rcodes are mapped onto these codes by dns.ny)
;; - RFC 9110 (transport failures surface as NET_* values)
module core.os.net.err(NET_OK, NET_EINVAL, NET_ENOMEM, NET_ETIMEDOUT,
   NET_ECONNREFUSED, NET_EHOSTUNREACH, NET_ENETUNREACH, NET_EPROTO,
   NET_EIO, NET_ENOTFOUND, NET_ENXDOMAIN, NET_EBADRESP, NET_EAGAIN,
   NET_EOVERFLOW, NET_EUNSUP, NET_ECANCELED,
   net_err_name, net_err_str, net_is_ok)
use core

def NET_OK           = 0
def NET_EINVAL       = 1
def NET_ENOMEM       = 2
def NET_ETIMEDOUT    = 3
def NET_ECONNREFUSED = 4
def NET_EHOSTUNREACH = 5
def NET_ENETUNREACH  = 6
def NET_EPROTO       = 7
def NET_EIO          = 8
def NET_ENOTFOUND    = 9
def NET_ENXDOMAIN    = 10
def NET_EBADRESP     = 11
def NET_EAGAIN       = 12
def NET_EOVERFLOW    = 13
def NET_EUNSUP       = 14
def NET_ECANCELED    = 15

fn net_is_ok(int code) bool { code == NET_OK }

fn net_err_name(int code) str {
   "Stable symbolic name for a NET_* code(logs and test assertions)."
   if code == NET_OK { return "NET_OK" }
   if code == NET_EINVAL { return "NET_EINVAL" }
   if code == NET_ENOMEM { return "NET_ENOMEM" }
   if code == NET_ETIMEDOUT { return "NET_ETIMEDOUT" }
   if code == NET_ECONNREFUSED { return "NET_ECONNREFUSED" }
   if code == NET_EHOSTUNREACH { return "NET_EHOSTUNREACH" }
   if code == NET_ENETUNREACH { return "NET_ENETUNREACH" }
   if code == NET_EPROTO { return "NET_EPROTO" }
   if code == NET_EIO { return "NET_EIO" }
   if code == NET_ENOTFOUND { return "NET_ENOTFOUND" }
   if code == NET_ENXDOMAIN { return "NET_ENXDOMAIN" }
   if code == NET_EBADRESP { return "NET_EBADRESP" }
   if code == NET_EAGAIN { return "NET_EAGAIN" }
   if code == NET_EOVERFLOW { return "NET_EOVERFLOW" }
   if code == NET_EUNSUP { return "NET_EUNSUP" }
   if code == NET_ECANCELED { return "NET_ECANCELED" }
   "NET_UNKNOWN"
}

fn net_err_str(int code) str {
   "Human-readable message for a NET_* code; never includes peer data."
   if code == NET_OK { return "ok" }
   if code == NET_EINVAL { return "invalid argument" }
   if code == NET_ENOMEM { return "out of memory" }
   if code == NET_ETIMEDOUT { return "timed out" }
   if code == NET_ECONNREFUSED { return "connection refused" }
   if code == NET_EHOSTUNREACH { return "host unreachable" }
   if code == NET_ENETUNREACH { return "network unreachable" }
   if code == NET_EPROTO { return "protocol error" }
   if code == NET_EIO { return "i/o error" }
   if code == NET_ENOTFOUND { return "host not found" }
   if code == NET_ENXDOMAIN { return "dns name does not exist" }
   if code == NET_EBADRESP { return "malformed response" }
   if code == NET_EAGAIN { return "would block" }
   if code == NET_EOVERFLOW { return "value out of range" }
   if code == NET_EUNSUP { return "unsupported" }
   if code == NET_ECANCELED { return "canceled" }
   "unknown network error"
}

#main {
   assert(NET_OK == 0, "ok is zero")
   assert(net_is_ok(NET_OK), "ok predicate")
   assert(!net_is_ok(NET_EINVAL), "non-ok predicate")
   assert(net_err_name(NET_ENXDOMAIN) == "NET_ENXDOMAIN", "name")
   assert(net_err_str(NET_ETIMEDOUT) == "timed out", "message")
   assert(net_err_str(9999) == "unknown network error", "unknown code")
   print("✓ core.os.net.err self-test passed")
}
