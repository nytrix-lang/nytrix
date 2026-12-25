;; Keywords: net dns rfc1035 udp resolver
;; Pure-Nytrix DNS wire codec and (below) UDP/TCP resolver.
;; The codec is decoupled from sockets: dns_parse_reply() only reads the packet,
;; so ny-fuzz can drive it with mutated buffers and no network I/O.
;; Resolver callers must respect returned TTL/lifetime information and keep DNS
;; parsing independent from connection and protocol-session state.
;; References:
;; - RFC 1035 §4.1 (message format), §4.1.2 (question), §4.1.3 (resource records)
;; - RFC 1035 §4.1.4 (name compression; pointers must point to prior data)
;; - RFC 3596 §2.1 (AAAA), RFC 6891 (EDNS is intentionally not used)
;; - RFC 2181 §8 (TTL values), RFC 2308 §8 (negative caching bounds)
module core.os.net.dns(dns_build_query, dns_skip_name, dns_parse_reply,
   dns_rcode_name, dns_type_name, dns_resolve, dns_resolve_a, dns_resolve_aaaa,
   dns_cache_clear, dns_cache_size, dns_set_servers, dns_servers)
use core
use core.str (_substr)
use core.str (lower, strip, split, find, chr)
use core.os
use core.os.clock as sysclock
use core.os.net.socket (ipv4_parse, ipv6_parse, udp_socket, udp_sendto, udp_recvfrom_info,
   socket_connect_ip, socket_set_timeout_ms, read_socket_exact, write_socket_bytes, close_socket)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EBADRESP, NET_ENXDOMAIN,
   NET_ETIMEDOUT, NET_ENOTFOUND, NET_EIO, NET_ENOMEM, NET_EAGAIN)

def DNS_A = 1
def DNS_CNAME = 5
def DNS_AAAA = 28
def DNS_CLASS_IN = 1

fn _lower(int c) int {
   if c >= 65 && c <= 90 { return c + 32 }
   c
}

fn _be16(any p, int off) int {
   ((load8(p, off) & 255) << 8) | (load8(p, off + 1) & 255)
}

fn _be32(any p, int off) int {
   ((load8(p, off) & 255) << 24) | ((load8(p, off + 1) & 255) << 16) |
   ((load8(p, off + 2) & 255) << 8) | (load8(p, off + 3) & 255)
}

fn _put16(bytes b, int off, int v) bytes {
   b = bytes_set(b, off, (v >> 8) & 255)
   bytes_set(b, off + 1, v & 255)
}

fn _hex16(int v) str {
   "Four lowercase hex digits; full-form IPv6 groups stay RFC 4291 valid."
   def digits = "0123456789abcdef"
   mut out = ""
   mut shift = 12
   while shift >= 0 {
      def nib = (v >> shift) & 15
      out = out + _substr(digits, nib, nib + 1)
      shift -= 4
   }
   out
}

fn _ipv4_str(any p, int off) str {
   to_str(load8(p, off) & 255) + "." + to_str(load8(p, off + 1) & 255) + "." +
   to_str(load8(p, off + 2) & 255) + "." + to_str(load8(p, off + 3) & 255)
}

fn _ipv6_str(any p, int off) str {
   mut out = ""
   mut i = 0
   while i < 8 {
      def g = ((load8(p, off + i * 2) & 255) << 8) | (load8(p, off + i * 2 + 1) & 255)
      if i > 0 { out = out + ":" }
      out = out + _hex16(g)
      i += 1
   }
   out
}

fn _name_eq(any pkt, int pos, str qname) bool {
   "Compare a(possibly compressed) packet name with a dotted query name."
   mut q = qname
   if q.len > 0 && load8(q, q.len - 1) == 46 { q = _substr(q, 0, q.len - 1) }
   def parts = split(q, ".")
   mut cur = pos
   mut hops = 0
   mut idx = 0
   while true {
      if cur < 0 || cur >= pkt.len { return false }
      def l = load8(pkt, cur) & 255
      if (l & 0xC0) == 0xC0 {
         if cur + 1 >= pkt.len { return false }
         hops += 1
         if hops > 16 { return false }
         def ptr = ((l & 0x3F) << 8) | (load8(pkt, cur + 1) & 255)
         if ptr >= cur { return false }
         cur = ptr
      } elif (l & 0xC0) != 0 {
         return false
      } elif l == 0 {
         return idx == parts.len
      } else {
         if idx >= parts.len { return false }
         def part = to_str(parts.get(idx))
         if part.len != l { return false }
         mut j = 0
         while j < l {
            if _lower(load8(pkt, cur + 1 + j) & 255) != _lower(load8(part, j) & 255) {
               return false
            }
            j += 1
         }
         idx += 1
         cur += 1 + l
      }
   }
   false
}

fn _dns_decode_name(any pkt, int pos) str {
   def n = pkt.len
   mut cur = pos
   mut hops = 0
   mut out = ""
   while true {
      if cur < 0 || cur >= n { return "" }
      def l = load8(pkt, cur) & 255
      if l == 0 { return out }
      if (l & 0xC0) == 0xC0 {
         if cur + 1 >= n { return "" }
         hops += 1
         if hops > 16 { return "" }
         def ptr = ((l & 0x3F) << 8) | (load8(pkt, cur + 1) & 255)
         if ptr >= cur || ptr >= n { return "" }
         cur = ptr
      } elif (l & 0xC0) != 0 {
         return ""
      } else {
         if l > 63 || cur + 1 + l > n { return "" }
         if out.len > 0 { out = out + "." }
         if out.len + l > 253 { return "" }
         mut j = 0
         while j < l {
            def c = _lower(load8(pkt, cur + 1 + j) & 255)
            if c <= 32 || c >= 127 { return "" }
            out = out + chr(c)
            j += 1
         }
         cur += 1 + l
      }
   }
   ""
}

fn _dns_name_allowed(list allowed, str name) bool {
   mut i = 0
   while i < allowed.len { if to_str(allowed.get(i)) == name { return true } i += 1 }
   false
}

fn dns_skip_name(any pkt, int pos) int {
   "Return the offset just past a name, or -1 on a malformed/cyclic name."
   def n = pkt.len
   mut cur = pos
   mut end = -1
   mut hops = 0
   mut expanded = 0
   while true {
      if cur < 0 || cur >= n { return -1 }
      def l = load8(pkt, cur) & 255
      if l == 0 {
         if expanded + 1 > 255 { return -1 }
         if end >= 0 { return end }
         return cur + 1
      }
      if (l & 0xC0) == 0xC0 {
         if cur + 1 >= n { return -1 }
         hops += 1
         ;; RFC 1035 §4.1.4: a pointer references prior data only. The hard cap
         ;; makes self/forward pointer cycles unreachable even if a future
         ;; parser relaxation changed the backward check.
         if hops > 16 { return -1 }
         def ptr = ((l & 0x3F) << 8) | (load8(pkt, cur + 1) & 255)
         if ptr >= cur || ptr >= n { return -1 }
         if end < 0 { end = cur + 2 }
         cur = ptr
      } elif (l & 0xC0) != 0 {
         return -1
      } else {
         if l > 63 { return -1 }
         ;; RFC 1035 limits the expanded wire name, including the root label,
         ;; to 255 octets. Count labels across compression targets as well as
         ;; the uncompressed prefix, so a short pointer cannot hide an
         ;; oversized expanded name.
         expanded += 1 + l
         if expanded > 254 { return -1 }
         cur += 1 + l
         if cur > n { return -1 }
      }
   }
   -1
}

fn dns_build_query(str name, int qtype, int txid) bytes {
   "Build a single-question recursive query(RFC 1035 §4.1.2)."
   if !is_str(name) || name.len == 0 || name.len > 253 { return bytes(0) }
   mut q = name
   if load8(q, q.len - 1) == 46 { q = _substr(q, 0, q.len - 1) }
   def labels = split(q, ".")
   mut total = 12 + q.len + 2 + 4
   mut buf = bytes(total)
   buf = _put16(buf, 0, txid & 0xFFFF)
   buf = _put16(buf, 2, 0x0100) ;; RD=1, opcode=QUERY
   buf = _put16(buf, 4, 1) ;; QDCOUNT
   buf = _put16(buf, 6, 0)
   buf = _put16(buf, 8, 0)
   buf = _put16(buf, 10, 0)
   mut pos = 12
   mut i = 0
   while i < labels.len {
      def label = to_str(labels.get(i))
      if label.len == 0 || label.len > 63 { return bytes(0) }
      buf = bytes_set(buf, pos, label.len)
      pos += 1
      mut j = 0
      while j < label.len {
         def ch = load8(label, j) & 255
         if ch <= 32 || ch >= 127 { return bytes(0) }
         buf = bytes_set(buf, pos, ch)
         pos += 1
         j += 1
      }
      i += 1
   }
   buf = bytes_set(buf, pos, 0)
   pos += 1
   buf = _put16(buf, pos, qtype & 0xFFFF)
   buf = _put16(buf, pos + 2, DNS_CLASS_IN)
   pos += 4
   ;; core.slice() does not accept bytes; copy into an exact-size buffer.
   def out = bytes(pos)
   memcpy(out, buf, pos)
   out
}

fn dns_rcode_name(int rcode) str {
   if rcode == 0 { return "NOERROR" }
   if rcode == 1 { return "FORMERR" }
   if rcode == 2 { return "SERVFAIL" }
   if rcode == 3 { return "NXDOMAIN" }
   if rcode == 4 { return "NOTIMP" }
   if rcode == 5 { return "REFUSED" }
   "RCODE" + to_str(rcode)
}

fn dns_type_name(int t) str {
   if t == DNS_A { return "A" }
   if t == DNS_AAAA { return "AAAA" }
   if t == DNS_CNAME { return "CNAME" }
   "TYPE" + to_str(t)
}

fn _bad(dict out, int code) dict {
   out = out.set("ok", false)
   out.set("error", code)
}

fn dns_parse_reply(any pkt, int txid, str qname, int qtype) dict {
   "Strictly verify and parse a DNS reply; no sockets, no allocation of packet copies."
   mut out = {"ok": false, "error": NET_EBADRESP, "rcode": -1,
      "addrs": [], "ttl": 0, "truncated": false, "count": 0}
   ;; Accept bytes, str, or an int list (unhex fixtures and fuzz seeds), all
   ;; read through load8(); the packet is never copied.
   if !(is_bytes(pkt) || is_str(pkt) || is_list(pkt)) { return out }
   def n = pkt.len
   if n < 12 || n > 65535 { return out }
   if _be16(pkt, 0) != (txid & 0xFFFF) { return _bad(out, NET_EBADRESP) }
   def flags = _be16(pkt, 2)
   if (flags & 0x8000) == 0 { return _bad(out, NET_EBADRESP) } ;; QR must be set
   if (flags & 0x7800) != 0 { return _bad(out, NET_EBADRESP) } ;; standard QUERY only
   def rcode = flags & 15
   out = out.set("rcode", rcode)
   out = out.set("truncated", (flags & 0x0200) != 0)
   def qd = _be16(pkt, 4)
   def an = _be16(pkt, 6)
   if qd != 1 { return _bad(out, NET_EBADRESP) }
   if an > 64 { return _bad(out, NET_EBADRESP) }
   def qpos = dns_skip_name(pkt, 12)
   if qpos < 0 || qpos + 4 > n { return _bad(out, NET_EBADRESP) }
   if !_name_eq(pkt, 12, qname) { return _bad(out, NET_EBADRESP) }
   if _be16(pkt, qpos) != (qtype & 0xFFFF) { return _bad(out, NET_EBADRESP) }
   if _be16(pkt, qpos + 2) != DNS_CLASS_IN { return _bad(out, NET_EBADRESP) }
   if rcode == 3 {
      out = out.set("ok", false)
      out = out.set("error", NET_ENXDOMAIN)
      return out
   }
   if rcode != 0 { return _bad(out, NET_EBADRESP) }
   mut qnorm = lower(qname)
   if qnorm.len > 0 && load8(qnorm, qnorm.len - 1) == 46 { qnorm = _substr(qnorm, 0, qnorm.len - 1) }
   mut allowed = [qnorm]
   mut cname_hops = 0
   mut pos = qpos + 4
   mut addrs = []
   mut count = 0
   mut ttl_min = 3600
   mut i = 0
   while i < an {
      def np = dns_skip_name(pkt, pos)
      if np < 0 || np + 10 > n { return _bad(out, NET_EBADRESP) }
      def owner = _dns_decode_name(pkt, pos)
      if owner.len == 0 { return _bad(out, NET_EBADRESP) }
      def rtype = _be16(pkt, np)
      def rclass = _be16(pkt, np + 2)
      def ttl = _be32(pkt, np + 4)
      def rdlen = _be16(pkt, np + 8)
      def rd = np + 10
      if rd + rdlen > n { return _bad(out, NET_EBADRESP) }
      if rclass == DNS_CLASS_IN {
         if rtype == DNS_CNAME {
            def cend = dns_skip_name(pkt, rd)
            if cend != rd + rdlen { return _bad(out, NET_EBADRESP) }
            if _dns_name_allowed(allowed, owner) {
               if cname_hops >= 8 { return _bad(out, NET_EBADRESP) }
               def target = _dns_decode_name(pkt, rd)
               if target.len == 0 { return _bad(out, NET_EBADRESP) }
               ;; A repeated target closes a CNAME cycle. Do not turn a
               ;; malformed loop or an overlong alias chain into a successful
               ;; empty answer after silently stopping the traversal.
               if _dns_name_allowed(allowed, target) { return _bad(out, NET_EBADRESP) }
               allowed = allowed.append(target)
               cname_hops += 1
            }
         } elif rtype == DNS_A {
            if rdlen != 4 { return _bad(out, NET_EBADRESP) }
            if _dns_name_allowed(allowed, owner) && count < 8 {
               addrs = addrs.append({"family": 4, "ip": _ipv4_str(pkt, rd), "ttl": ttl})
               count += 1
               if ttl < ttl_min { ttl_min = ttl }
            }
         } elif rtype == DNS_AAAA {
            if rdlen != 16 { return _bad(out, NET_EBADRESP) }
            if _dns_name_allowed(allowed, owner) && count < 8 {
               addrs = addrs.append({"family": 6, "ip": _ipv6_str(pkt, rd), "ttl": ttl})
               count += 1
               if ttl < ttl_min { ttl_min = ttl }
            }
         }
      }
      pos = rd + rdlen
      i += 1
   }
   if ttl_min < 10 { ttl_min = 10 }
   if ttl_min > 3600 { ttl_min = 3600 }
   out = out.set("ok", true)
   out = out.set("error", NET_OK)
   out = out.set("addrs", addrs)
   out = out.set("ttl", ttl_min)
   out = out.set("count", count)
   ;; A TC-marked UDP answer is only a signal to retry over TCP. Never expose
   ;; its partial answer set as a successful DNS result.
   if out.get("truncated",false) { return out.set("ok",false).set("error",NET_EAGAIN) }
   out
}

;; Host configuration, TTL caching, and UDP resolution with TCP fallback.
;; References:
;; - RFC 1035 §4.2.1 (UDP), §4.2.2 (TCP two-byte length prefix), §6.1.1 (resolv.conf)
;; - RFC 8305 §3 (Happy Eyeballs is used for the TCP fallback and callers' connects)
;; - RFC 2181 §8, RFC 2308 §8 (TTL clamping for positive/negative reuse)
mut _dns_cache = []
mut _dns_servers = []
def DNS_MAX_CACHE = 64
def DNS_PORT = 53

fn dns_cache_clear() int {
   _dns_cache = []
   0
}

fn dns_cache_size() int { _dns_cache.len }

fn dns_set_servers(list servers) int {
   "Override nameservers(IPv4 literals) for tests or embedded use."
   mut out = []
   mut i = 0
   while i < servers.len {
      def s = to_str(servers.get(i))
      if ipv4_parse(s) != 0 { out = out.append(s) }
      i += 1
   }
   _dns_servers = out
   out.len
}

fn dns_servers() list {
   if _dns_servers.len == 0 { return _resolv_conf() }
   mut out = []
   mut i = 0
   while i < _dns_servers.len {
      out = out.append(to_str(_dns_servers.get(i)))
      i += 1
   }
   out
}

fn _hosts_path() str {
   #windows {
      def root = env("SystemRoot")
      if is_str(root) && root.len > 0 { return to_str(root) + "\\System32\\drivers\\etc\\hosts" }
      return "C:\\Windows\\System32\\drivers\\etc\\hosts"
   } #else {
      return "/etc/hosts"
   } #endif
}

fn _hosts_lookup(str host) list {
   "RFC 1035 §6.1.1-style hosts file: IP followed by aliases; '#' comments."
   mut out = []
   mut txt = ""
   match file_read(_hosts_path()) {
      ok(s) -> { txt = s }
      err(ignore) -> { ignore }
   }
   if txt.len == 0 { return out }
   def want = lower(host)
   def lines = split(txt, "\n")
   mut i = 0
   while i < lines.len {
      def line = strip(lines.get(i))
      if line.len > 0 && load8(line, 0) != 35 {
         def parts = split(line, " ")
         if parts.len >= 2 {
            def ip = strip(to_str(parts.get(0)))
            mut j = 1
            while j < parts.len {
               def alias = strip(to_str(parts.get(j)))
               if alias.len > 0 && lower(alias) == want {
                  if find(ip, ":") >= 0 {
                     if ipv6_parse(ip).len == 16 { out = out.append({"family": 6, "ip": ip, "ttl": 3600}) }
                  } elif ipv4_parse(ip) != 0 {
                     out = out.append({"family": 4, "ip": ip, "ttl": 3600})
                  }
               }
               j += 1
            }
         }
      }
      i += 1
   }
   out
}

fn _resolv_conf() list {
   mut out = []
   mut txt = ""
   #windows {
      txt = ""
   } #else {
      match file_read("/etc/resolv.conf") {
         ok(s) -> { txt = s }
         err(ignore) -> { ignore }
      }
   } #endif
   if txt.len > 0 {
      def lines = split(txt, "\n")
      mut i = 0
      while i < lines.len && out.len < 3 {
         def line = strip(lines.get(i))
         if line.len > 0 && load8(line, 0) != 35 && load8(line, 0) != 59 {
            def parts = split(line, " ")
            if parts.len >= 2 && to_str(parts.get(0)) == "nameserver" {
               def ip = strip(to_str(parts.get(1)))
               if ipv4_parse(ip) != 0 { out = out.append(ip) }
            }
         }
         i += 1
      }
   }
   if out.len == 0 { out = ["1.1.1.1", "8.8.8.8"] }
   out
}

fn _cache_get(str host) list {
   def now = sysclock.monotonic_ns()
   mut i = 0
   while i < _dns_cache.len {
      def e = _dns_cache.get(i)
      if to_str(e.get("host", "")) == host {
         if int(e.get("expires", 0)) > now { return e.get("addrs", []) }
      }
      i += 1
   }
   []
}

fn _cache_put(str host, list addrs, int ttl) int {
   if addrs.len == 0 { return 0 }
   def now = sysclock.monotonic_ns()
   mut kept = []
   mut i = 0
   while i < _dns_cache.len {
      def e = _dns_cache.get(i)
      if int(e.get("expires", 0)) > now && to_str(e.get("host", "")) != host {
         kept = kept.append(e)
      }
      i += 1
   }
   if kept.len >= DNS_MAX_CACHE {
      mut trimmed = []
      mut j = 1
      while j < kept.len { trimmed = trimmed.append(kept.get(j))  j += 1 }
      kept = trimmed
   }
   _dns_cache = kept.append({"host": host, "addrs": addrs, "ttl": ttl,
         "expires": now + ttl * 1000000000})
   1
}

fn _append_addrs(list dst, list src) list {
   mut out = dst
   mut i = 0
   while i < src.len { out = out.append(src.get(i))  i += 1 }
   out
}

fn _query_tcp(str server, str qname, int qtype, int txid, int timeout_ms) dict {
   mut out = {"ok": false, "error": NET_EIO, "rcode": -1, "addrs": [], "ttl": 0, "truncated": false, "count": 0}
   def fd = socket_connect_ip(server, DNS_PORT, timeout_ms)
   if fd < 0 {
      out = out.set("error", NET_ETIMEDOUT)
      return out
   }
   mut guard = [fd]
   defer { if guard[0] >= 0 { close_socket(guard[0]) } }
   def q = dns_build_query(qname, qtype, txid)
   if q.len == 0 { return out }
   def wire = bytes(q.len + 2)
   wire = bytes_set(wire, 0, (q.len >> 8) & 255)
   wire = bytes_set(wire, 1, q.len & 255)
   memcpy(ptr_add(wire, 2), q, q.len)
   if write_socket_bytes(fd, wire) != wire.len { return out }
   def hdr = read_socket_exact(fd, 2)
   if hdr.len != 2 { return out }
   def want = ((load8(hdr, 0) & 255) << 8) | (load8(hdr, 1) & 255)
   if want <= 0 { return out }
   def pkt = read_socket_exact(fd, want)
   if pkt.len != want { return out }
   out = dns_parse_reply(pkt, txid, qname, qtype)
   guard[0] = -1
   close_socket(fd)
   out
}

fn _query_udp(str server, str qname, int qtype, int txid, int timeout_ms) dict {
   mut out = {"ok": false, "error": NET_EIO, "rcode": -1, "addrs": [], "ttl": 0, "truncated": false, "count": 0}
   def q = dns_build_query(qname, qtype, txid)
   if q.len == 0 { out = out.set("error", NET_EINVAL)  return out }
   def fd = udp_socket()
   if fd < 0 { out = out.set("error", NET_EIO)  return out }
   mut guard = [fd]
   defer { if guard[0] >= 0 { close_socket(guard[0]) } }
   def sent = udp_sendto(fd, server, DNS_PORT, q)
   if sent != q.len { out = out.set("error", NET_EIO)  return out }
   def deadline = sysclock.monotonic_ns() + max(1, timeout_ms) * 1000000
   mut attempts = 0
   mut matched = false
   while attempts < 16 {
      def now = sysclock.monotonic_ns()
      if now >= deadline {
         out = out.set("error", NET_ETIMEDOUT)
         break
      }
      mut left_ms = int((deadline - now) / 1000000)
      if left_ms < 1 { left_ms = 1 }
      def info = udp_recvfrom_info(fd, 4096, left_ms)
      if !info.get("ok", false) {
         out = out.set("error", NET_ETIMEDOUT)
         break
      }
      attempts += 1
      if to_str(info.get("ip", "")) != server || int(info.get("port", 0)) != DNS_PORT { continue }
      def cand = dns_parse_reply(to_str(info.get("data", "")), txid, qname, qtype)
      if cand.get("ok", false) || int(cand.get("error", 0)) == NET_ENXDOMAIN || cand.get("truncated", false) == true {
         out = cand
         matched = true
         break
      }
   }
   if !matched && int(out.get("error", 0)) == NET_EIO { out = out.set("error", NET_ETIMEDOUT) }
   if matched && out.get("truncated", false) == true {
      def fallback_now=sysclock.monotonic_ns()
      if fallback_now>=deadline { return out.set("ok",false).set("error",NET_ETIMEDOUT) }
      def fallback_ms=max(1,int((deadline-fallback_now)/1000000))
      def t = _query_tcp(server, qname, qtype, txid, fallback_ms)
      if t.get("ok", false) { return t }
      return t.set("truncated",true)
   }
   guard[0] = -1
   close_socket(fd)
   out
}

fn _query_any(str qname, int qtype, int timeout_ms) dict {
   mut out = {"ok": false, "error": NET_ENOTFOUND, "rcode": -1, "addrs": [], "ttl": 0, "truncated": false, "count": 0}
   def servers = dns_servers()
   mut i = 0
   while i < servers.len {
      def txid = int(__rand64()) & 0xFFFF
      def r = _query_udp(to_str(servers.get(i)), qname, qtype, txid, timeout_ms)
      out = r
      if r.get("ok", false) == true { return r }
      if int(r.get("error", 0)) == NET_ENXDOMAIN { return r }
      i += 1
   }
   out
}

fn dns_resolve_a(str host, int timeout_ms=2000) list {
   dns_resolve(host, timeout_ms).get("addrs", [])
}

fn dns_resolve_aaaa(str host, int timeout_ms=2000) list {
   mut out = []
   def r = dns_resolve(host, timeout_ms)
   mut i = 0
   while i < r.get("addrs", []).len {
      def a = r.get("addrs", []).get(i)
      if int(a.get("family", 0)) == 6 { out = out.append(a) }
      i += 1
   }
   out
}

fn dns_resolve(str host, int timeout_ms=2000) dict {
   "Resolve a name: literal -> hosts -> cache -> UDP A/AAAA(TCP on TC=1)."
   mut out = {"ok": false, "error": NET_ENOTFOUND, "addrs": [], "ttl": 0,
      "source": "none", "rcode": -1, "truncated": false}
   if !is_str(host) || host.len == 0 { out = out.set("error", NET_EINVAL)  return out }
   def h = lower(strip(host))
   if h.len == 0 { out = out.set("error", NET_EINVAL)  return out }
   if ipv4_parse(h) != 0 {
      out = out.set("ok", true)
      out = out.set("addrs", [{"family": 4, "ip": h, "ttl": 3600}])
      out = out.set("ttl", 3600)
      out = out.set("source", "literal")
      return out
   }
   if find(h, ":") >= 0 && ipv6_parse(h).len == 16 {
      out = out.set("ok", true)
      out = out.set("addrs", [{"family": 6, "ip": h, "ttl": 3600}])
      out = out.set("ttl", 3600)
      out = out.set("source", "literal")
      return out
   }
   def cached = _cache_get(h)
   if cached.len > 0 {
      out = out.set("ok", true)
      out = out.set("addrs", cached)
      out = out.set("ttl", int(cached.get(0).get("ttl", 60)))
      out = out.set("source", "cache")
      return out
   }
   def hosted = _hosts_lookup(h)
   if hosted.len > 0 {
      _cache_put(h, hosted, 3600)
      out = out.set("ok", true)
      out = out.set("addrs", hosted)
      out = out.set("ttl", 3600)
      out = out.set("source", "hosts")
      return out
   }
   def a = _query_any(h, DNS_A, timeout_ms)
   def aaaa = _query_any(h, DNS_AAAA, timeout_ms)
   mut addrs = []
   mut ttl = 3600
   if a.get("ok", false) == true {
      addrs = _append_addrs(addrs, a.get("addrs", []))
      def at = int(a.get("ttl", 3600))
      if at < ttl { ttl = at }
   }
   if aaaa.get("ok", false) == true {
      addrs = _append_addrs(addrs, aaaa.get("addrs", []))
      def at2 = int(aaaa.get("ttl", 3600))
      if at2 < ttl { ttl = at2 }
   }
   if addrs.len == 0 {
      if int(a.get("error", 0)) == NET_ENXDOMAIN || int(aaaa.get("error", 0)) == NET_ENXDOMAIN {
         out = out.set("error", NET_ENXDOMAIN)
      } else {
         out = out.set("error", int(a.get("error", NET_ENOTFOUND)))
      }
      out = out.set("rcode", int(a.get("rcode", -1)))
      return out
   }
   _cache_put(h, addrs, ttl)
   out = out.set("ok", true)
   out = out.set("error", NET_OK)
   out = out.set("addrs", addrs)
   out = out.set("ttl", ttl)
   out = out.set("source", "dns")
   out = out.set("rcode", 0)
   out
}

#main {
   def q = dns_build_query("example.com", DNS_A, 0x1234)
   assert(is_bytes(q), "query is bytes")
   assert(load8(q, 0) == 0x12 && load8(q, 1) == 0x34, "txid")
   assert(load8(q, 12) == 7 && load8(q, 13) == 101, "first label")
   print("✓ core.os.net.dns codec self-test passed")
}
