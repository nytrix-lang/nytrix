;; Keywords: net pool keep-alive connection reuse http
;; Idle HTTP/1.1 connection pool keyed by origin (scheme, host, port).
;;
;; A pooled entry is {"fd", "secure", "session", "expires_ns"}; secure entries
;; carry their live TLS 1.3 session so record sequence numbers continue.
;; net_pool_take drops expired or readable entries (a readable idle socket
;; means the peer closed it or sent unsolicited bytes) before handing one out.
;; References:
;; - core.os.net
;; - RFC 9112 section 9 (persistence)
module core.os.net.pool(net_pool_key, net_pool_take, net_pool_put, net_pool_discard,
   net_pool_clear, net_pool_size, NET_POOL_IDLE_MS, NET_POOL_MAX_PER_ORIGIN)
use core
use core.str (lower)
use core.os.clock as sysclock
use core.os.net.socket (close_socket, socket_poll_fds)
use core.os.net.tls13 (tls13_close)

def NET_POOL_IDLE_MS = 30000
def NET_POOL_MAX_PER_ORIGIN = 4
def _NET_POOL_MAX_TOTAL = 32
def _NET_POLLIN = 1

mut _net_pool = dict(16)
mut _net_pool_total = 0

fn net_pool_key(str scheme, str host, int port) str {
   lower(scheme) + "://" + lower(host) + ":" + to_str(port)
}

;; Close one connection, TLS-aware. Safe on entries that never connected.
fn net_pool_discard(dict conn) int {
   def fd = int(conn.get("fd", -1))
   if fd < 0 { return 0 }
   if bool(conn.get("secure", false)) && is_dict(conn.get("session", nil)) {
      _=tls13_close(fd, conn.get("session"))
   } else {
      close_socket(fd)
   }
   0
}

fn _net_pool_alive(dict conn, int now) bool {
   if int(conn.get("fd", -1)) < 0 || now >= int(conn.get("expires_ns", 0)) { return false }
   socket_poll_fds([int(conn.get("fd", -1))], _NET_POLLIN, 0).len == 0
}

;; Pop a live idle connection for key, or {} when none is available.
fn net_pool_take(str key) dict {
   def idle = _net_pool.get(key, [])
   if !is_list(idle) || idle.len == 0 { return {} }
   def now = sysclock.monotonic_ns()
   mut found = {}
   mut keep = []
   mut i = idle.len - 1
   while i >= 0 {
      def conn = idle.get(i)
      if found.len == 0 && _net_pool_alive(conn, now) {
         found = conn
      } elif found.len == 0 {
         net_pool_discard(conn)
      } else {
         keep = keep.append(conn)
      }
      _net_pool_total -= 1
      i -= 1
   }
   ;; keep was filled newest-first; restore oldest-first order.
   mut ordered = []
   mut j = keep.len - 1
   while j >= 0 {
      ordered = ordered.append(keep.get(j))
      j -= 1
   }
   _net_pool_total += ordered.len
   _net_pool[key] = ordered
   found
}

;; Park conn for reuse; closes it instead when the origin or pool is full.
fn net_pool_put(str key, dict conn, int idle_ms=NET_POOL_IDLE_MS) bool {
   if int(conn.get("fd", -1)) < 0 { return false }
   def idle = _net_pool.get(key, [])
   def have = is_list(idle) ? idle : []
   if idle_ms <= 0 || have.len >= NET_POOL_MAX_PER_ORIGIN || _net_pool_total >= _NET_POOL_MAX_TOTAL {
      net_pool_discard(conn)
      return false
   }
   def parked = conn.set("expires_ns", sysclock.monotonic_ns() + idle_ms * 1000000)
   _net_pool[key] = have.append(parked)
   _net_pool_total += 1
   true
}

;; Close every idle connection; returns how many were closed.
fn net_pool_clear() int {
   def keys = _net_pool.keys()
   mut closed = 0
   mut i = 0
   while i < keys.len {
      def idle = _net_pool.get(keys.get(i), [])
      mut j = 0
      while j < idle.len {
         net_pool_discard(idle.get(j))
         closed += 1
         j += 1
      }
      i += 1
   }
   _net_pool = dict(16)
   _net_pool_total = 0
   closed
}

fn net_pool_size() int { _net_pool_total }
