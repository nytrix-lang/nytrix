;; Keywords: net socket tcp udp os
;; Net Socket for Nytrix
;; Transport owns descriptors, deadlines, address racing, and partial-I/O loops.
;; Protocol parsers keep their state in bounded byte buffers and do not own sockets.
;; References:
;; - core.os.net
;; - core.os
module core.os.net.socket(htons, ipv4_parse, ipv4_format, ipv6_parse, gethostbyname, _make_sockaddr, socket_connect, socket_bind, socket_bound_port, socket_accept, socket_accept_info, read_socket, write_socket, socket_connect_async, socket_accept_async, read_socket_async, write_socket_part_async, write_socket_all_async, read_socket_until_async, socket_set_timeout_ms, socket_set_recv_timeout_ms, socket_set_send_timeout_ms, read_socket_exact, write_socket_part, write_socket_all, write_socket_line, read_socket_until, close_socket, write_socket_bytes, socket_set_nonblocking, socket_set_nodelay, socket_so_error, socket_poll_fds, socket_connect_ip, socket_connect_happy, tcp_connect_host, udp_socket, udp_bind, udp_sendto, udp_recvfrom, udp_recvfrom_info)
use core
use core.str (_substr)
use core.str
use core.reflect
use core.os
use core.os.sys
use core.os.path
use core.os.path as ospath
use core.mem as mem
use core.os.clock as sysclock

#windows {
   #link "ws2_32.lib"
   extern "" {
      fn _c_wsa_startup(u16 version, ptr data) i32 as "WSAStartup"
      fn _c_socket(i32 domain, i32 typ, i32 protocol) i64 as "socket"
      fn _c_connect(i64 fd, ptr addr, i32 addrlen) i32 as "connect"
      fn _c_bind(i64 fd, ptr addr, i32 addrlen) i32 as "bind"
      fn _c_listen(i64 fd, i32 backlog) i32 as "listen"
      fn _c_getsockname(i64 fd, ptr addr, ptr addrlen) i32 as "getsockname"
      fn _c_accept(i64 fd, ptr addr, ptr addrlen) i64 as "accept"
      fn _c_send(i64 fd, ptr buf, i32 len, i32 flags) i32 as "send"
      fn _c_recv(i64 fd, ptr buf, i32 len, i32 flags) i32 as "recv"
      fn _c_sendto(i64 fd, ptr buf, i32 len, i32 flags, ptr addr, i32 addrlen) i32 as "sendto"
      fn _c_recvfrom(i64 fd, ptr buf, i32 len, i32 flags, ptr addr, ptr addrlen) i32 as "recvfrom"
      fn _c_setsockopt(i64 fd, i32 level, i32 optname, ptr optval, i32 optlen) i32 as "setsockopt"
      fn _c_close_socket(i64 fd) i32 as "closesocket"
      fn _c_gethostbyname(ptr name) ptr as "gethostbyname"
   }
} #else {
   extern "" {
      fn _c_socket(i32 domain, i32 typ, i32 protocol) i32 as "socket"
      fn _c_connect(i32 fd, ptr addr, u32 addrlen) i32 as "connect"
      fn _c_bind(i32 fd, ptr addr, u32 addrlen) i32 as "bind"
      fn _c_listen(i32 fd, i32 backlog) i32 as "listen"
      fn _c_getsockname(i32 fd, ptr addr, ptr addrlen) i32 as "getsockname"
      fn _c_accept(i32 fd, ptr addr, ptr addrlen) i32 as "accept"
      fn _c_send(i32 fd, ptr buf, u64 len, i32 flags) i64 as "send"
      fn _c_recv(i32 fd, ptr buf, u64 len, i32 flags) i64 as "recv"
      fn _c_sendto(i32 fd, ptr buf, u64 len, i32 flags, ptr addr, u32 addrlen) i64 as "sendto"
      fn _c_recvfrom(i32 fd, ptr buf, u64 len, i32 flags, ptr addr, ptr addrlen) i64 as "recvfrom"
      fn _c_setsockopt(i32 fd, i32 level, i32 optname, ptr optval, u32 optlen) i32 as "setsockopt"
      fn _c_close_socket(i32 fd) i32 as "close"
      fn _c_gethostbyname(ptr name) ptr as "gethostbyname"
   }
} #endif
def AF_INET     = 2
def SOCK_STREAM = 1
#if windows || macos {
   def SOL_SOCKET = 65535
   def SO_REUSEADDR = 4
   def SO_SNDTIMEO = 0x1005
   def SO_RCVTIMEO = 0x1006
} #else {
   def SOL_SOCKET = 1
   def SO_REUSEADDR = 2
   def SO_RCVTIMEO = 20
   def SO_SNDTIMEO = 21
} #endif
mut _hosts_cache_loaded = false
mut _hosts_cache_txt = ""
mut _net_ready_done = false

fn _cptr(any s) any { to_int(mem.cstr(s)) }

fn _net_ready() bool {
   #windows {
      if _net_ready_done { return true }
      mut cleanup = [0]
      defer { if cleanup[0] { free(cleanup[0]) } }
      def data = malloc(512)
      if !data { return false }
      cleanup[0] = data
      def ok = _c_wsa_startup(0x0202, data) == 0
      _net_ready_done = ok
      return ok
   } #else {
      return true
   } #endif
}

fn _net_socket(int domain, int typ, int protocol) int {
   if !_net_ready() { return -1 }
   def fd = _c_socket(domain, typ, protocol)
   #windows { if fd == -1 { return -1 } } #endif
   return fd
}

fn _net_close(int fd) int {
   if fd < 0 { return -1 }
   return _c_close_socket(fd)
}

fn htons(int x) int {
   "Convert a 16-bit integer from host byte order to network byte order(big-endian)."
   def lo = x % 256
   def hi = (x / 256) % 256
   return lo*256 + hi
}

fn ipv4_parse(str s) int {
   "Parses an IPv4 address string(e.g., '127.0.0.1') into a 32-bit integer(little-endian)."
   mut p, val, oct, shift, parts, digits = 0, 0, 0, 0, 0, 0
   while p <= s.len {
      mut c = (p < s.len) ? load8(s, p) : 0
      if c==0 || c==46 {
         if digits == 0 || oct > 255 || parts >= 4 { return 0 }
         mut scale = 0
         if shift == 0 { scale = 1 }
         elif shift == 8 { scale = 256 }
         elif shift == 16 { scale = 65536 }
         elif shift == 24 { scale = 16777216 }
         else { return 0 }
         val = val + oct * scale
         parts += 1
         if c == 0 { return (parts == 4) ? val : 0 }
         oct = 0
         digits = 0
         shift = shift + 8
         p += 1
      } else {
         if c < 48 || c > 57 { return 0 }
         oct = oct * 10 + (c - 48)
         digits += 1
         p += 1
      }
   }
   return 0
}

fn ipv4_format(int ip) str {
   "Formats an IPv4 address integer returned by Ny socket helpers."
   def a = ip % 256
   def b = (ip / 256) % 256
   def c = (ip / 65536) % 256
   def d = (ip / 16777216) % 256
   to_str(a) + "." + to_str(b) + "." + to_str(c) + "." + to_str(d)
}

fn _hosts_file_path() str {
   #windows {
      mut root = env("SystemRoot")
      if !is_str(root) || root.len == 0 { root = env("SYSTEMROOT") }
      if is_str(root) && root.len > 0 { return ospath.normalize(root + "\\System32\\drivers\\etc\\hosts") }
      return ospath.normalize("C:\\Windows\\System32\\drivers\\etc\\hosts")
   } #else {
      return ospath.normalize("/etc/hosts")
   } #endif
}

fn _lookup_hosts(str name, any hosts) int {
   if !is_str(hosts) || hosts.len == 0 { return 0 }
   def lines = split(hosts, "\n")
   mut i = 0
   while i < lines.len {
      def line = strip(lines.get(i))
      if line.len > 0 && load8(line, 0) != 35 {
         def parts = split(line, " ")
         if parts.len >= 2 {
            def ip_str = strip(parts.get(0))
            mut j = 1
            while j < parts.len {
               def host_alias = strip(parts.get(j))
               if host_alias.len > 0 && host_alias == name { return ipv4_parse(ip_str) }
               j += 1
            }
         }
      }
      i += 1
   }
   0
}

fn gethostbyname(any name) int {
   "Resolves a hostname to an IPv4 address integer using hosts plus the OS resolver."
   if !is_str(name) || name.len == 0 { return 0 }
   def direct = ipv4_parse(name)
   if direct != 0 { return direct }
   match name {
      "localhost" -> { return ipv4_parse("127.0.0.1") }
      "127.0.0.1" -> { return ipv4_parse("127.0.0.1") }
      _ -> {}
   }
   def hosts_path = _hosts_file_path()
   if !_hosts_cache_loaded {
      match file_read(hosts_path) {
         ok(s) -> { _hosts_cache_txt = s }
         err(ignorederr) -> { ignorederr  _hosts_cache_txt = "" }
      }
      _hosts_cache_loaded = true
   }
   def host_ip = _lookup_hosts(name, _hosts_cache_txt)
   if host_ip != 0 { return host_ip }
   if !_net_ready() { return 0 }
   def h = _c_gethostbyname(_cptr(name))
   if !h { return 0 }
   def listp = load64(h, 24)
   if !listp { return 0 }
   def addrp = load64(listp, 0)
   if !addrp { return 0 }
   def ip = load32(addrp, 0)
   ip
}

fn _resolve_host(str host) int {
   mut ip = ipv4_parse(host)
   if ip == 0 { ip = gethostbyname(host) }
   return ip
}

fn _resolve_bind_host(str host) int {
   if host.len == 0 || host == "*" || host == "0.0.0.0" { return 0 }
   _resolve_host(host)
}

fn _make_sockaddr(int ip, int port) any {
   "Builds a 16-byte sockaddr_in for the compilation host's socket ABI."
   ;; One function with a runtime branch instead of two same-named
   ;; conditional definitions: duplicate names across a platform
   ;; conditional resolve ambiguously and the macOS layout won on Linux
   ;; (sa_family arrived as 0x210 and every bind failed with
   ;; EAFNOSUPPORT).
   mut cleanup = [0]
   defer { if cleanup[0] { free(cleanup[0]) } }
   def sa = malloc(16)
   if sa == 0 { return 0 }
   cleanup[0] = sa
   #if macos {
      store8(sa, 16, 0)
      store8(sa, AF_INET, 1)
   } #else {
      store16(sa, AF_INET, 0)
   } #endif
   store16(sa, htons(port), 2)
   store32(sa, ip, 4)
   store64(sa, 0, 8)
   cleanup[0] = 0
   return sa
}

fn socket_connect(str host, int port) int {
   "Connect to host:port(TCP) with a 30s deadline. Returns fd or -1."
   if port < 1 || port > 65535 { return -1 }
   if !is_str(host) || host.len == 0 { return -1 }
   ;; A literal address, including IPv6, goes straight to the non-blocking
   ;; connect; names resolve through the hosts file and the system resolver.
   mut ip = host
   if find(host, ":") < 0 && ipv4_parse(host) == 0 {
      def resolved = gethostbyname(host)
      if resolved == 0 { return -1 }
      ip = ipv4_format(resolved)
   }
   _wait_connect(_connect_start(ip, port), 30000)
}

fn socket_connect_async(str host, int port) any {
   "Starts a non-blocking TCP connect task. Await it for fd or -1."
   if port < 1 || port > 65535 { return __async_value(-1) }
   def ip = _resolve_host(host)
   if ip == 0 { return __async_value(-1) }
   mut fd_cleanup = [-1]
   defer { if fd_cleanup[0] >= 0 { _net_close(fd_cleanup[0]) } }
   def fd = _net_socket(AF_INET, SOCK_STREAM, 0)
   if fd < 0 { return __async_value(-1) }
   fd_cleanup[0] = fd
   mut sa_cleanup = [0]
   defer { if sa_cleanup[0] { free(sa_cleanup[0]) } }
   def sa = _make_sockaddr(ip, port)
   if sa == 0 {
      return __async_value(-1)
   }
   sa_cleanup[0] = sa
   def h = __async_connect(fd, sa, 16)
   if !h { return __async_value(-1) }
   fd_cleanup[0] = -1
   h
}

fn socket_bind(str host, int port) int {
   "Create a TCP socket, binds it to the specified host and port, and starts listening. Returns the file descriptor or -1 on error."
   if port < 0 || port > 65535 { return -1 }
   def ip = _resolve_bind_host(host)
   if ip == 0 && !(host.len == 0 || host == "*" || host == "0.0.0.0") { return -1 }
   mut fd_cleanup = [-1]
   defer { if fd_cleanup[0] >= 0 { _net_close(fd_cleanup[0]) } }
   def fd = _net_socket(AF_INET, SOCK_STREAM, 0)
   if fd < 0 {
      print("Socket create failed, errno:", __errno())
      return -1
   }
   fd_cleanup[0] = fd
   mut opt_cleanup = [0]
   defer { if opt_cleanup[0] { free(opt_cleanup[0]) } }
   def opt = malloc(4)
   if opt == 0 {
      print("Socket bind setup failed, errno:", __errno())
      return -1
   }
   opt_cleanup[0] = opt
   store32(opt, 1)
   _c_setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, opt, 4)
   mut sa_cleanup = [0]
   defer { if sa_cleanup[0] { free(sa_cleanup[0]) } }
   def sa = _make_sockaddr(ip, port)
   if sa == 0 {
      return -1
   }
   sa_cleanup[0] = sa
   def br = _c_bind(fd, sa, 16)
   if br < 0 {
      print("Socket bind failed, errno:", __errno())
      return -1
   }
   def lr = _c_listen(fd, 128)
   if lr < 0 {
      print("Socket listen failed, errno:", __errno())
      return -1
   }
   fd_cleanup[0] = -1
   return fd
}

fn socket_bound_port(int fd) int {
   "Return the local IP port chosen for a bound socket, or -1 on failure."
   if fd < 0 { return -1 }
   mut cleanup = [0, 0]
   defer {
      if cleanup[0] { free(cleanup[0]) }
      if cleanup[1] { free(cleanup[1]) }
   }
   def addr = malloc(16)
   cleanup[0] = addr
   def len = malloc(4)
   cleanup[1] = len
   if addr == 0 || len == 0 {
      return -1
   }
   store32(len, 16)
   if _c_getsockname(fd, addr, len) < 0 { return -1 }
   ;; `load16` returns a tagged dynamic integer on the native path.  Decode
   ;; the network-order bytes directly so an ephemeral port is not reinterpreted
   ;; as a tagged value before byte-order conversion.
   load8(addr, 2) * 256 + load8(addr, 3)
}

fn socket_accept(int server_fd) int {
   "Accepts an incoming connection on a listening socket. Returns the client file descriptor."
   if server_fd < 0 { return -1 }
   mut cleanup = [0, 0]
   defer {
      if cleanup[0] { free(cleanup[0]) }
      if cleanup[1] { free(cleanup[1]) }
   }
   def addr = malloc(16)
   cleanup[0] = addr
   def len = malloc(4)
   cleanup[1] = len
   if addr == 0 || len == 0 {
      return -1
   }
   store32(len, 16)
   def int res = _c_accept(server_fd, addr, len)
   res
}

fn socket_accept_info(int server_fd) dict {
   "Accepts an incoming connection and returns fd plus peer IPv4 metadata."
   mut cleanup = [0, 0]
   defer {
      if cleanup[0] { free(cleanup[0]) }
      if cleanup[1] { free(cleanup[1]) }
   }
   def addr = malloc(16)
   cleanup[0] = addr
   def len = malloc(4)
   cleanup[1] = len
   if addr == 0 || len == 0 {
      return {"ok": false, "fd": -1, "host": "", "ip": 0, "port": 0, "addr": ""}
   }
   store32(len, 16)
   mut fd_cleanup = [-1]
   defer { if fd_cleanup[0] >= 0 { _net_close(fd_cleanup[0]) } }
   def res = _c_accept(server_fd, addr, len)
   if res < 0 { return {"ok": false, "fd": -1, "host": "", "ip": 0, "port": 0, "addr": ""} }
   fd_cleanup[0] = res
   def ip = load32(addr, 4)
   def port = load8(addr, 2) * 256 + load8(addr, 3)
   def host = ipv4_format(ip)
   def out = {"ok": true, "fd": res, "host": host, "ip": ip, "port": port, "addr": host + ":" + to_str(port)}
   fd_cleanup[0] = -1
   return out
}

fn socket_accept_async(int server_fd) any {
   "Starts an accept task. Await it for the accepted client fd or -1."
   __async_accept(server_fd)
}

fn _socket_set_timeval_opt(int fd, int optname, int timeout_ms) int {
   if fd < 0 { return -1 }
   if timeout_ms < 0 { timeout_ms = 0 }
   #windows {
      mut cleanup = [0]
      defer { if cleanup[0] { free(cleanup[0]) } }
      def opt = malloc(4)
      if opt == 0 { return -1 }
      cleanup[0] = opt
      store32(opt, timeout_ms)
      def rc = _c_setsockopt(fd, SOL_SOCKET, optname, opt, 4)
      return rc
   } #else {
      mut cleanup = [0]
      defer { if cleanup[0] { free(cleanup[0]) } }
      def tv = malloc(16)
      if tv == 0 { return -1 }
      cleanup[0] = tv
      store64(tv, timeout_ms / 1000, 0)
      store64(tv, (timeout_ms % 1000) * 1000, 8)
      def rc = _c_setsockopt(fd, SOL_SOCKET, optname, tv, 16)
      return rc
   } #endif
}

fn socket_set_recv_timeout_ms(int fd, int timeout_ms) int {
   "Sets socket receive timeout in milliseconds. `0` asks the OS for blocking/default behavior."
   return _socket_set_timeval_opt(fd, SO_RCVTIMEO, timeout_ms)
}

fn socket_set_send_timeout_ms(int fd, int timeout_ms) int {
   "Sets socket send timeout in milliseconds. `0` asks the OS for blocking/default behavior."
   return _socket_set_timeval_opt(fd, SO_SNDTIMEO, timeout_ms)
}

fn socket_set_timeout_ms(int fd, int timeout_ms) int {
   "Sets both receive and send socket timeouts in milliseconds."
   def r1, r2 = socket_set_recv_timeout_ms(fd, timeout_ms), socket_set_send_timeout_ms(fd, timeout_ms)
   (r1 < 0 || r2 < 0) ? -1 : 0
}

fn read_socket(int fd, int max_len) str {
   "Reads up to `max_len` bytes from a socket. Returns the data as a string."
   mut int len = max_len
   if len <= 0 { return "" }
   if len > 1048576 { len = 1048576 }
   mut cleanup = [0]
   defer { if cleanup[0] { free(cleanup[0]) } }
   def ptr buf = malloc(len + 1)
   if buf == 0 { return "" }
   cleanup[0] = buf
   def n = _c_recv(fd, buf, len, 0)
   if n <= 0 {
      return ""
   }
   ;; store8(p, v, i): write the NUL terminator one past the payload.
   store8(buf, 0, n)
   def out = init_str(buf, n)
   cleanup[0] = 0
   return out
}

fn read_socket_async(int fd, any max_len) any {
   "Starts a socket read task returning a string when awaited."
   if !is_int(max_len) || max_len <= 0 { return __async_value("") }
   if max_len > 1048576 { max_len = 1048576 }
   __async_read_socket(fd, max_len)
}

fn write_socket(int fd, any data) int {
   "Writes all bytes in `data` to a socket."
   return write_socket_all(fd, data)
}

fn read_socket_exact(int fd, any want_len) str {
   "Reads until `want_len` bytes are collected, EOF happens, or the peer stops sending."
   if !is_int(want_len) || want_len <= 0 { return "" }
   if want_len > 1048576 { want_len = 1048576 }
   mut b = Builder(want_len + 1)
   defer { builder_free(b) }
   mut total = 0
   while total < want_len {
      def chunk = read_socket(fd, want_len - total)
      if chunk.len == 0 { break }
      b = builder_append(b, chunk)
      total += chunk.len
   }
   def out = builder_to_str(b)
   return out
}

fn write_socket_part(int fd, any data, any off, any size=-1) int {
   "Writes a string slice `[off, off+size)` to socket without allocating substrings."
   if !is_str(data) || !is_int(off) { return -1 }
   def n = data.len
   ;; Convert dynamic indices once before raw arithmetic and the C boundary.
   mut off_i = __any_to_i64(off)
   if off_i < 0 { off_i = 0 }
   if off_i >= n { return 0 }
   mut count_i = 0
   if !is_int(size) {
      count_i = n - off_i
   } else {
      count_i = __any_to_i64(size)
      if count_i < 0 || off_i + count_i > n { count_i = n - off_i }
   }
   if count_i <= 0 { return 0 }
   _c_send(fd, ptr_add(data, off_i), count_i, 0)
}

fn write_socket_part_async(int fd, any data, any off, any size=-1) any {
   "Starts a socket write task for a string slice. Await it for bytes written or -1."
   if !is_str(data) || !is_int(off) { return __async_value(-1) }
   def n = data.len
   if off < 0 { off = 0 }
   if off >= n { return __async_value(0) }
   mut count = size
   if !is_int(count) || count < 0 || off + count > n { count = n - off }
   if count <= 0 { return __async_value(0) }
   __async_write_socket_part(fd, data, off, count)
}

fn write_socket_bytes(int fd, any data) int {
   "Write a str or native bytes buffer completely; DNS/TLS framing needs bytes."
   if !(is_str(data) || is_bytes(data)) { return -1 }
   mut off = 0
   def n = data.len
   while off < n {
      def w = _c_send(fd, ptr_add(data, off), n - off, 0)
      if w <= 0 { return off == 0 ? -1 : off }
      off += w
   }
   off
}

fn write_socket_all(int fd, any data) int {
   "Writes all bytes in `data` unless the peer closes or send fails. Returns bytes written, or -1."
   if !is_str(data) { return -1 }
   mut off = 0
   def n = data.len
   while off < n {
      def wrote = write_socket_part(fd, data, off, n - off)
      if wrote <= 0 { return off == 0 ? -1 : off }
      off += wrote
   }
   return off
}

fn write_socket_all_async(int fd, any data) any {
   "Starts a socket write task that sends the whole string. Await it for bytes written or -1."
   if !is_str(data) { return __async_value(-1) }
   __async_write_socket_all(fd, data)
}

fn write_socket_line(int fd, any data) int {
   "Writes `data` plus a trailing newline."
   if !is_str(data) { return -1 }
   return write_socket_all(fd, data + "\n")
}

fn read_socket_until(int fd, any needle, any max_bytes=65536) str {
   "Reads from socket until `needle` appears, EOF, or `max_bytes` is reached."
   if !is_str(needle) { return "" }
   if !is_int(max_bytes) || max_bytes <= 0 { max_bytes = 65536 }
   mut buf = ""
   while buf.len < max_bytes {
      def at = find(buf, needle)
      if needle.len == 0 || at >= 0 {
         def end = at + needle.len
         return _substr(buf, 0, end)
      }
      def left = max_bytes - buf.len
      def want = (left < 4096) ? left : 4096
      def chunk = read_socket(fd, want)
      if !is_str(chunk) { break }
      if chunk.len == 0 { break }
      buf = buf + chunk
   }
   return buf
}

fn read_socket_until_async(int fd, any needle, any max_bytes=65536) any {
   "Starts a task that reads until `needle`, EOF, or `max_bytes`."
   if !is_str(needle) { return __async_value("") }
   if !is_int(max_bytes) || max_bytes <= 0 { max_bytes = 65536 }
   __async_read_socket_until(fd, needle, max_bytes)
}

fn close_socket(int fd) int {
   "Closes a socket file descriptor."
   return _net_close(fd)
}

;; IPv6 address handling, nonblocking connections, and UDP sockets.
;; References:
;; - RFC 4291 §2.2 (IPv6 text representation)
;; - RFC 8305 (Happy Eyeballs v2: interleave, 250 ms stagger, close losers)
;; - RFC 1122 §4.2.2.15 (TCP_NODELAY trade-off; enabled for handshakes)
def SOCK_DGRAM = 2
def IPPROTO_TCP = 6
def TCP_NODELAY = 1
def POLLIN = 1
def POLLOUT = 4
#if windows {
   def AF_INET6 = 23
   def SO_ERROR = 0x1007
   def FIONBIO = 0x8004667e
   def _EINPROGRESS = 10036
   def _EWOULDBLOCK = 10035
   def _POLL_STRIDE = 16
} #else {
   #if macos {
      def AF_INET6 = 30
      def SO_ERROR = 0x1007
      def _O_NONBLOCK = 4
      def _EINPROGRESS = 36
   } #else {
      def AF_INET6 = 10
      def SO_ERROR = 4
      def _O_NONBLOCK = 0x800
      def _EINPROGRESS = 115
   } #endif
   def _EWOULDBLOCK = 11
   def _POLL_STRIDE = 8
} #endif
#windows {
   extern "" {
      fn _c_poll(ptr fds, u32 nfds, i32 timeout) i32 as "WSAPoll"
      fn _c_getsockopt(i64 fd, i32 level, i32 optname, ptr optval, ptr optlen) i32 as "getsockopt"
      fn _c_ioctlsocket(i64 fd, i32 cmd, ptr arg) i32 as "ioctlsocket"
   }
} #else {
   extern "" {
      fn _c_poll(ptr fds, u64 nfds, i32 timeout) i32 as "poll"
      fn _c_getsockopt(i32 fd, i32 level, i32 optname, ptr optval, ptr optlen) i32 as "getsockopt"
      fn _c_fcntl(i32 fd, i32 cmd, i32 arg) i32 as "fcntl"
   }
} #endif

fn ipv6_parse(str s) list {
   "Parse RFC 4291 hex-group IPv6(with '::'), returning 16 bytes or [] on error."
   if !is_str(s) || s.len < 2 { return [] }
   mut head = s
   mut tail = ""
   def dc = find(s, "::")
   def has_dc = dc >= 0
   if has_dc {
      head = _substr(s, 0, dc)
      tail = _substr(s, dc + 2, s.len)
      if find(tail, "::") >= 0 { return [] }
   }
   mut hs = []
   mut ts = []
   if head.len > 0 { hs = split(head, ":") }
   if tail.len > 0 { ts = split(tail, ":") }
   if !has_dc && hs.len != 8 { return [] }
   if has_dc && hs.len + ts.len > 7 { return [] }
   mut groups = []
   mut i = 0
   while i < hs.len {
      def g = _ipv6_group(to_str(hs.get(i)))
      if g < 0 { return [] }
      groups = groups.append(g)
      i += 1
   }
   if has_dc {
      mut z = 8 - hs.len - ts.len
      while z > 0 { groups = groups.append(0)  z -= 1 }
   }
   i = 0
   while i < ts.len {
      def g2 = _ipv6_group(to_str(ts.get(i)))
      if g2 < 0 { return [] }
      groups = groups.append(g2)
      i += 1
   }
   if groups.len != 8 { return [] }
   mut out = []
   i = 0
   while i < 8 {
      def v = int(groups.get(i))
      out = out.append((v >> 8) & 255)
      out = out.append(v & 255)
      i += 1
   }
   out
}

fn _ipv6_group(str g) int {
   if g.len == 0 || g.len > 4 { return -1 }
   mut v = 0
   mut i = 0
   while i < g.len {
      def c = load8(g, i) & 255
      mut d = -1
      if c >= 48 && c <= 57 { d = c - 48 }
      elif c >= 97 && c <= 102 { d = c - 87 }
      elif c >= 65 && c <= 70 { d = c - 55 }
      if d < 0 { return -1 }
      v = (v << 4) | d
      i += 1
   }
   v
}

fn _make_sockaddr6(list addr16, int port) any {
   if addr16.len != 16 { return 0 }
   def sa = malloc(28)
   if sa == 0 { return 0 }
   #if macos {
      store8(sa, 28, 0)
      store8(sa, AF_INET6, 1)
   } #else {
      store16(sa, AF_INET6, 0)
   } #endif
   store16(sa, htons(port), 2)
   store32(sa, 0, 4)
   mut i = 0
   while i < 16 {
      store8(sa, int(addr16.get(i)) & 255, 8 + i)
      i += 1
   }
   store32(sa, 0, 24)
   sa
}

fn socket_set_nonblocking(int fd, bool on) int {
   if fd < 0 { return -1 }
   #windows {
      mut cleanup = [0]
      defer { if cleanup[0] { free(cleanup[0]) } }
      def arg = malloc(4)
      if arg == 0 { return -1 }
      cleanup[0] = arg
      store32(arg, on ? 1 : 0, 0)
      return _c_ioctlsocket(fd, FIONBIO, arg)
   } #else {
      def flags = _c_fcntl(fd, 3, 0) ;; F_GETFL
      if flags < 0 { return -1 }
      def next = on ? (flags | _O_NONBLOCK) : (flags & (0xffffffff ^ _O_NONBLOCK))
      _c_fcntl(fd, 4, next) ;; F_SETFL
   } #endif
}

fn socket_set_nodelay(int fd) int {
   if fd < 0 { return -1 }
   mut cleanup = [0]
   defer { if cleanup[0] { free(cleanup[0]) } }
   def opt = malloc(4)
   if opt == 0 { return -1 }
   cleanup[0] = opt
   store32(opt, 1, 0)
   _c_setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, opt, 4)
}

fn socket_so_error(int fd) int {
   if fd < 0 { return -1 }
   mut cleanup = [0, 0]
   defer {
      if cleanup[0] { free(cleanup[0]) }
      if cleanup[1] { free(cleanup[1]) }
   }
   def val = malloc(4)
   def len = malloc(4)
   if val == 0 || len == 0 { return -1 }
   cleanup[0] = val
   cleanup[1] = len
   store32(val, 0, 0)
   store32(len, 4, 0)
   if _c_getsockopt(fd, SOL_SOCKET, SO_ERROR, val, len) < 0 { return -1 }
   load32(val, 0)
}

fn socket_poll_fds(list fds, int events, int timeout_ms) list {
   "Wait on up to four descriptors; returns the indexes whose revents is non-zero."
   def n = fds.len
   if n <= 0 || n > 4 { return [] }
   mut cleanup = [0]
   defer { if cleanup[0] { free(cleanup[0]) } }
   def buf = malloc(n * _POLL_STRIDE)
   if buf == 0 { return [] }
   cleanup[0] = buf
   mut i = 0
   while i < n {
      #windows {
         store64(buf, int(fds.get(i)), i * _POLL_STRIDE)
         store16(buf, events, i * _POLL_STRIDE + 8)
         store16(buf, 0, i * _POLL_STRIDE + 10)
      } #else {
         store32(buf, int(fds.get(i)), i * _POLL_STRIDE)
         store16(buf, events, i * _POLL_STRIDE + 4)
         store16(buf, 0, i * _POLL_STRIDE + 6)
      } #endif
      i += 1
   }
   def rc = _c_poll(buf, n, timeout_ms)
   mut ready = []
   if rc > 0 {
      i = 0
      while i < n {
         mut rev = 0
         #windows {
            rev = load16(buf, i * _POLL_STRIDE + 10)
         } #else {
            rev = load16(buf, i * _POLL_STRIDE + 6)
         } #endif
         if rev != 0 { ready = ready.append(i) }
         i += 1
      }
   }
   ready
}

fn _connect_start(str ip, int port) int {
   "Start a non-blocking TCP connect; returns the fd even while EINPROGRESS."
   if !is_str(ip) || ip.len == 0 || port < 1 || port > 65535 { return -1 }
   mut fd = -1
   mut sa = 0
   mut salen = 16
   if find(ip, ":") >= 0 {
      def a6 = ipv6_parse(ip)
      if a6.len != 16 { return -1 }
      fd = _net_socket(AF_INET6, SOCK_STREAM, 0)
      if fd < 0 { return -1 }
      sa = _make_sockaddr6(a6, port)
      salen = 28
   } else {
      def nip = ipv4_parse(ip)
      if nip == 0 { return -1 }
      fd = _net_socket(AF_INET, SOCK_STREAM, 0)
      if fd < 0 { return -1 }
      sa = _make_sockaddr(nip, port)
   }
   if sa == 0 {
      _net_close(fd)
      return -1
   }
   socket_set_nonblocking(fd, true)
   socket_set_nodelay(fd)
   def rc = _c_connect(fd, sa, salen)
   free(sa)
   if rc < 0 {
      def e = __errno()
      if e != _EINPROGRESS && e != _EWOULDBLOCK {
         _net_close(fd)
         return -1
      }
   }
   fd
}

fn _wait_connect(int fd, int timeout_ms) int {
   if fd < 0 { return -1 }
   def ready = socket_poll_fds([fd], POLLOUT, timeout_ms)
   if ready.len == 0 {
      _net_close(fd)
      return -1
   }
   def err = socket_so_error(fd)
   if err != 0 {
      _net_close(fd)
      return -1
   }
   if socket_set_nonblocking(fd,false)<0 {
      _net_close(fd)
      return -1
   }
   fd
}

fn socket_connect_ip(str ip, int port, int timeout_ms=5000) int {
   "Blocking-with-deadline connect to a literal IPv4/IPv6 address."
   _wait_connect(_connect_start(ip, port), timeout_ms)
}

fn _fd_list(list fds, list slots) list {
   mut out = []
   mut i = 0
   while i < slots.len {
      out = out.append(int(fds.get(int(slots.get(i)))))
      i += 1
   }
   out
}

fn socket_connect_happy(list ips, int port, int timeout_ms=5000) int {
   "RFC 8305 §3: interleave address families, 250 ms stagger, at most 4 in flight."
   mut v6 = []
   mut v4 = []
   mut i = 0
   while i < ips.len {
      def ip = to_str(ips.get(i))
      if find(ip, ":") >= 0 { v6 = v6.append(ip) } else { v4 = v4.append(ip) }
      i += 1
   }
   mut ordered = []
   i = 0
   while i < v6.len || i < v4.len {
      if i < v6.len { ordered = ordered.append(v6.get(i)) }
      if i < v4.len { ordered = ordered.append(v4.get(i)) }
      i += 1
   }
   if ordered.len == 0 { return -1 }
   def deadline = sysclock.monotonic_ns() + timeout_ms * 1000000
   mut fds = [-1, -1, -1, -1]
   mut next = 0
   mut next_at = sysclock.monotonic_ns()
   mut winner = -1
   while winner < 0 {
      def now = sysclock.monotonic_ns()
      if now >= deadline { break }
      if next < ordered.len && now >= next_at {
         mut slot = -1
         mut k = 0
         while k < 4 {
            if int(fds.get(k)) < 0 && slot < 0 { slot = k }
            k += 1
         }
         if slot >= 0 {
            def fd = _connect_start(to_str(ordered.get(next)), port)
            if fd >= 0 { fds[slot] = fd }
            next += 1
            next_at = now + 250000000
         }
      }
      mut slots = []
      mut k2 = 0
      while k2 < 4 {
         if int(fds.get(k2)) >= 0 { slots = slots.append(k2) }
         k2 += 1
      }
      if slots.len == 0 {
         if next >= ordered.len { break }
         next_at = now
         continue
      }
      mut wait_ms = 250
      def left = (deadline - now) / 1000000
      if left < wait_ms { wait_ms = int(left) }
      if wait_ms < 0 { wait_ms = 0 }
      def ready = socket_poll_fds(_fd_list(fds, slots), POLLOUT, wait_ms)
      mut r = 0
      while r < ready.len {
         def slot2 = int(slots.get(int(ready.get(r))))
         def fd2 = int(fds.get(slot2))
         if socket_so_error(fd2) == 0 {
            winner = fd2
            fds[slot2] = -1
            break
         } else {
            _net_close(fd2)
            fds[slot2] = -1
            next_at = sysclock.monotonic_ns()
         }
         r += 1
      }
   }
   ;; RFC 8305: unconditional close of every losing descriptor.
   mut z = 0
   while z < 4 {
      if int(fds.get(z)) >= 0 {
         _net_close(int(fds.get(z)))
         fds[z] = -1
      }
      z += 1
   }
   if winner>=0 && socket_set_nonblocking(winner,false)<0 {
      _net_close(winner)
      winner=-1
   }
   winner
}

fn tcp_connect_host(str host, int port, int timeout_ms=5000) int {
   "Connect by literal address only; name resolution belongs to dns.ny."
   if !is_str(host) || host.len == 0 { return -1 }
   if find(host, ":") >= 0 || ipv4_parse(host) != 0 {
      return socket_connect_ip(host, port, timeout_ms)
   }
   #windows {
      def ip = gethostbyname(host)
      if ip == 0 { return -1 }
      return socket_connect_ip(ipv4_format(ip), port, timeout_ms)
   } #else {
      def ip = gethostbyname(host)
      if ip == 0 { return -1 }
      socket_connect_ip(ipv4_format(ip), port, timeout_ms)
   } #endif
}

fn udp_socket() int {
   _net_socket(AF_INET, SOCK_DGRAM, 0)
}

fn udp_bind(str ip, int port) int {
   "Bind one IPv4 datagram socket. Port zero requests a local ephemeral port."
   if port<0 || port>65535 { return -1 }
   def addr=ipv4_parse(ip)
   if addr==0 && ip!="0.0.0.0" { return -1 }
   def fd=udp_socket()
   if fd<0 { return -1 }
   def sa=_make_sockaddr(addr,port)
   if !sa { _=close_socket(fd) return -1 }
   def rc=_c_bind(fd,sa,16)
   free(sa)
   if rc!=0 { _=close_socket(fd) return -1 }
   fd
}

fn _udp_wait_readable(int fd,int timeout_ms) bool {
   if fd<0||timeout_ms<0 { return false }
   def deadline=sysclock.monotonic_ns()+timeout_ms*1000000
   mut first=true
   while first||sysclock.monotonic_ns()<deadline {
      first=false
      mut left=int((deadline-sysclock.monotonic_ns())/1000000)
      if left<0 { left=0 }
      def ready=socket_poll_fds([fd],POLLIN,left)
      if ready.len>0 { return true }
      if left==0 { return false }
   }
   false
}

fn udp_sendto(int fd, str ip, int port, any data) int {
   if fd < 0 || !is_str(ip) || port < 1 || port > 65535 || data.len > 65507 { return -1 }
   def nip = ipv4_parse(ip)
   if nip == 0 { return -1 }
   def sa = _make_sockaddr(nip, port)
   if sa == 0 { return -1 }
   mut cleanup = [sa]
   defer { if cleanup[0] { free(cleanup[0]) } }
   def rc = _c_sendto(fd, data, data.len, 0, sa, 16)
   rc
}

fn udp_recvfrom(int fd, int max_len, int timeout_ms) str {
   "Wait for a datagram and return its payload; empty string on timeout."
   if fd < 0 || max_len <= 0 { return "" }
   if max_len > 65535 { max_len = 65535 }
   if !_udp_wait_readable(fd,timeout_ms) { return "" }
   mut cleanup = [0, 0, 0]
   defer {
      if cleanup[0] { free(cleanup[0]) }
      if cleanup[1] { free(cleanup[1]) }
      if cleanup[2] { free(cleanup[2]) }
   }
   def buf = malloc(max_len + 1)
   def addr = malloc(16)
   def alen = malloc(4)
   if buf == 0 || addr == 0 || alen == 0 { return "" }
   cleanup[0] = buf
   cleanup[1] = addr
   cleanup[2] = alen
   store32(alen, 16, 0)
   def n = _c_recvfrom(fd, buf, max_len, 0, addr, alen)
   if n <= 0 { return "" }
   store8(buf, 0, n)
   def out = init_str(buf, n)
   cleanup[0] = 0
   out
}

fn udp_recvfrom_info(int fd, int max_len, int timeout_ms) dict {
   "Receive one IPv4 datagram with source address and port for transfer-ID validation."
   if fd < 0 || max_len <= 0 { return {"ok": false, "data": "", "ip": "", "port": 0} }
   if max_len > 65535 { max_len = 65535 }
   if !_udp_wait_readable(fd,timeout_ms) { return {"ok": false, "data": "", "ip": "", "port": 0} }
   mut cleanup = [0, 0, 0]
   defer {
      if cleanup[0] { free(cleanup[0]) }
      if cleanup[1] { free(cleanup[1]) }
      if cleanup[2] { free(cleanup[2]) }
   }
   def buf = malloc(max_len + 1)
   cleanup[0] = buf
   def addr = malloc(16)
   cleanup[1] = addr
   def alen = malloc(4)
   cleanup[2] = alen
   if buf == 0 || addr == 0 || alen == 0 { return {"ok": false, "data": "", "ip": "", "port": 0} }
   store32(alen, 16, 0)
   def n = _c_recvfrom(fd, buf, max_len, 0, addr, alen)
   if n <= 0 { return {"ok": false, "data": "", "ip": "", "port": 0} }
   store8(buf, 0, n)
   def data = init_str(buf, n)
   cleanup[0] = 0
   mut ip = ""
   mut i = 0
   while i < 4 {
      if i > 0 { ip = ip + "." }
      ip = ip + to_str(load8(addr, 4 + i) & 255)
      i += 1
   }
   def port = ((load8(addr, 2) & 255) << 8) | (load8(addr, 3) & 255)
   {"ok": true, "data": data, "ip": ip, "port": port}
}

#main {
   assert(htons(0x1234) == 0x3412, "socket htons")
   def loop = ipv4_parse("127.0.0.1")
   assert(loop != 0, "socket ipv4 parse")
   assert(ipv4_format(loop) == "127.0.0.1", "socket ipv4 format")
   assert(ipv4_parse("999.1.1.1") == 0, "socket invalid ipv4")
   assert(socket_set_timeout_ms(-1, 100) == -1, "socket invalid timeout")
   assert(close_socket(-1) == -1, "socket invalid close")
   print("✓ core.os.net.socket self-test passed")
}
