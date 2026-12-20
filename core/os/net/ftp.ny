;; Keywords: net ftp rfc959 file-transfer passive
;; Minimal native RFC 959 control client with passive transfer support.
;; References:
;; - core.os.net
;; - RFC 959
module core.os.net.ftp(ftp_parse_reply, ftp_connect, ftp_command, ftp_login,
   ftp_starttls, ftp_pasv, ftp_active, ftp_port_argument, ftp_retr, ftp_stor, ftp_list, ftp_quit, ftp_close)
use core
use core.str (_substr)
use core.str (strip, split, find, upper)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, write_socket_all,
   read_socket_until, read_socket, close_socket, socket_bind, socket_bound_port,
   socket_poll_fds, socket_accept_info, gethostbyname, ipv4_format)
use core.os.net.line (netline_read, netline_write)
use core.os.net.tls13 (tls13_client_handshake, tls13_write_application, tls13_read_application, tls13_close)
use core.math.bin (str_to_bytes, bytes_to_str, zero_list)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EOVERFLOW, NET_ETIMEDOUT)
use core.os.net.text (net_has_ctl)

def FTP_MAX_REPLY = 32768
def FTP_MAX_FILE = 67108864

fn ftp_parse_reply(str raw) dict {
   "Parse a single or RFC 959 multiline reply; code and final line must agree."
   if raw.len < 5 || raw.len > FTP_MAX_REPLY { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} }
   mut lines = []
   mut pos = 0
   mut code = -1
   mut done = false
   while pos < raw.len {
      mut end = pos
      while end + 1 < raw.len && !(load8(raw, end) == 13 && load8(raw, end + 1) == 10) { end += 1 }
      if end + 1 >= raw.len { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} }
      ;; Keep direct parser calls consistent with _ftp_read_reply's 4096-byte
      ;; per-line input bound.
      if end - pos > 4096 { return {"ok": false, "error": NET_EOVERFLOW, "code": 0, "lines": []} }
      def line = _substr(raw, pos, end)
      if line.len < 4 { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} }
      mut current = 0
      mut i = 0
      while i < 3 {
         def c = load8(line, i)
         if c < 48 || c > 57 { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} }
         current = current * 10 + c - 48
         i += 1
      }
      def sep = load8(line, 3)
      if sep != 32 && sep != 45 { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} }
      if code < 0 { code = current }
      if current != code { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} }
      lines = lines.append(line)
      pos = end + 2
      if sep == 32 { done = true break }
      if lines.len > 128 { return {"ok": false, "error": NET_EOVERFLOW, "code": 0, "lines": []} }
   }
   if !done || pos != raw.len { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} }
   {"ok": true, "error": NET_OK, "code": code, "lines": lines, "text": strip(raw)}
}

fn _ftp_read_reply(dict session) dict {
   mut raw = ""
   mut count = 0
   mut first_code = -1
   mut multiline = false
   while count < 128 && raw.len < FTP_MAX_REPLY {
      def row = netline_read(session,4096)
      if !row.get("ok",false) { return {"ok":false,"error":row.get("error",NET_EIO),"code":0,"lines":[],"session":session} }
      session=row.get("session",session)
      def line = to_str(row.get("line",""))+"\r\n"
      if line.len < 5 || line.len > 4096 { return {"ok": false, "error": NET_EIO, "code": 0, "lines": []} }
      raw = raw + line
      mut code = 0
      mut i = 0
      while i < 3 { def c = load8(line, i) if c < 48 || c > 57 { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} } code = code * 10 + c - 48 i += 1 }
      if first_code < 0 { first_code = code multiline = load8(line, 3) == 45 }
      elif code != first_code { return {"ok": false, "error": NET_EPROTO, "code": 0, "lines": []} }
      count += 1
      if !multiline || (line.len >= 4 && load8(line, 3) == 32) {
         def parsed=ftp_parse_reply(raw)
         return parsed.set("session",session)
      }
   }
   {"ok": false, "error": NET_EOVERFLOW, "code": 0, "lines": []}
}

fn ftp_connect(str host, int port=21, int timeout_ms=10000, bool implicit_tls=false, list roots=[]) dict {
   "Connect to an FTP control channel and consume the 220 greeting."
   if host.len == 0 || port < 1 || port > 65535 { return {"ok": false, "error": NET_EINVAL, "fd": -1} }
   def fd = socket_connect(host, port)
   if fd < 0 { return {"ok": false, "error": NET_EIO, "fd": -1} }
   _ = socket_set_timeout_ms(fd, timeout_ms)
   mut session={"fd":fd,"host":host,"port":port,"timeout_ms":timeout_ms,"secure":false,"tls":{},"roots":roots,"rxbuf":"","closed":false,"logged_in":false,"data_fd":-1}
   if implicit_tls {
      def hs=tls13_client_handshake(fd,host,roots,"none",timeout_ms)
      if !hs.get("ok",false) { return {"ok":false,"error":hs.get("error",NET_EPROTO),"fd":-1} }
      session=session.set("secure",true).set("tls",hs.get("session",{}))
   }
   def greeting = _ftp_read_reply(session)
   if !greeting.get("ok", false) || (int(greeting.get("code", 0)) != 220 && int(greeting.get("code", 0)) != 120) {
      _ = ftp_close(session)
      return {"ok": false, "error": NET_EPROTO, "fd": -1, "reply": greeting}
   }
   session=greeting.get("session",session)
   if int(greeting.get("code", 0)) == 120 {
      def second = _ftp_read_reply(session)
      if !second.get("ok", false) || int(second.get("code", 0)) != 220 { _ = ftp_close(session) return {"ok": false, "error": NET_EPROTO, "fd": -1} }
      session=second.get("session",session)
   }
   {"ok": true, "error": NET_OK, "fd": fd, "host": host, "port": port,
      "timeout_ms": timeout_ms, "closed": false, "logged_in": false, "data_fd": -1,
      "secure":session.get("secure",false),"tls":session.get("tls",{}),"roots":roots,"rxbuf":session.get("rxbuf",""),
      "control_ip":gethostbyname(host)!=0?ipv4_format(gethostbyname(host)):host,"active":false,"data_listener":-1}
}

fn ftp_command(dict session, str command, str argument="") dict {
   "Send one safe FTP command and parse its complete reply."
   def fd = int(session.get("fd", -1))
   def verb = upper(strip(command))
   if fd < 0 || session.get("closed", false) || net_has_ctl(verb) || net_has_ctl(argument) ||
   (argument.len > 0 && verb == "QUIT") {
      return {"ok": false, "error": NET_EINVAL, "code": 0, "session": session}
   }
   if !session.get("secure",false) && !session.get("allow_plaintext",false) &&
      !(verb=="AUTH" && upper(strip(argument))=="TLS") && verb!="QUIT" {
      return {"ok":false,"error":NET_EPROTO,"code":0,"session":session}
   }
   def sent=netline_write(session,verb+(argument.len>0?" "+argument:""))
   if !sent.get("ok",false) { _ = ftp_close(session) return {"ok": false, "error": NET_EIO, "code": 0, "session": session} }
   def reply = _ftp_read_reply(sent.get("session",session))
   if !reply.get("ok", false) { _ = ftp_close(session) return {"ok": false, "error": reply.get("error", NET_EPROTO), "code": 0, "session": session} }
   session = reply.get("session",session)
   session = session.set("last_code", reply.get("code", 0))
   {"ok": true, "error": NET_OK, "code": reply.get("code", 0), "reply": reply, "session": session}
}

fn ftp_login(dict session, str user, str password) dict {
   "Authenticate with USER/PASS; password is not returned in the result."
   if !session.get("secure",false) && !session.get("allow_plaintext",false) {
      return {"ok":false,"error":NET_EPROTO,"session":session}
   }
   if net_has_ctl(user) || net_has_ctl(password) { return {"ok": false, "error": NET_EINVAL, "session": session} }
   def u = ftp_command(session, "USER", user)
   if !u.get("ok", false) { return u }
   def code = int(u.get("code", 0))
   if code == 230 {
      mut dict us = u.get("session", session)
      us = us.set("logged_in", true)
      return u.set("session", us)
   }
   if code != 331 { return u.set("ok", false).set("error", NET_EPROTO) }
   def p = ftp_command(u.get("session", session), "PASS", password)
   if p.get("ok", false) && int(p.get("code", 0)) == 230 {
      mut dict ps = p.get("session", session)
      ps = ps.set("logged_in", true)
      p = p.set("session", ps)
   }
   elif p.get("ok", false) { p = p.set("ok", false).set("error", NET_EPROTO) }
   p
}

fn ftp_starttls(dict session, list roots=[]) dict {
   "Upgrade an FTP control channel with AUTH TLS; caller must use passive FTPS data channels too."
   if session.get("secure",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def r=ftp_command(session,"AUTH","TLS")
   if !r.get("ok",false)||int(r.get("code",0))!=234 { return r.set("ok",false).set("error",NET_EPROTO) }
   session=r.get("session",session)
   if to_str(session.get("rxbuf","")).len>0 { _=ftp_close(session) return {"ok":false,"error":NET_EPROTO,"session":session.set("fd",-1)} }
   def use_roots=roots.len>0?roots:session.get("roots",[])
   def hs=tls13_client_handshake(int(session.get("fd",-1)),to_str(session.get("host","")),use_roots,"none",int(session.get("timeout_ms",10000)))
   if !hs.get("ok",false) { return {"ok":false,"error":hs.get("error",NET_EPROTO),"session":session.set("fd",-1)} }
   {"ok":true,"error":NET_OK,"session":session.set("secure",true).set("tls",hs.get("session",{})).set("roots",use_roots).set("rxbuf","")}
}

fn _ftp_pasv_tuple(str text) dict {
   def l = find(text, "(")
   def r = find(text, ")")
   if l < 0 || r <= l { return {"ok": false, "error": NET_EPROTO} }
   def fields = split(_substr(text, l + 1, r), ",")
   if fields.len != 6 { return {"ok": false, "error": NET_EPROTO} }
   mut vals = []
   mut i = 0
   while i < 6 {
      def part = strip(to_str(fields.get(i)))
      if part.len == 0 || part.len > 3 { return {"ok": false, "error": NET_EPROTO} }
      mut n = 0
      mut j = 0
      while j < part.len { def c = load8(part, j) if c < 48 || c > 57 { return {"ok": false, "error": NET_EPROTO} } n = n * 10 + c - 48 j += 1 }
      if n > 255 { return {"ok": false, "error": NET_EPROTO} }
      vals = vals.append(n)
      i += 1
   }
   def port = int(vals.get(4)) * 256 + int(vals.get(5))
   if port == 0 { return {"ok": false, "error": NET_EPROTO} }
   {"ok": true, "error": NET_OK, "ip": to_str(vals.get(0)) + "." + to_str(vals.get(1)) + "." + to_str(vals.get(2)) + "." + to_str(vals.get(3)), "port": port}
}

fn ftp_pasv(dict session) dict {
   "Open passive data socket; uses the control peer host to prevent PASV bounce attacks."
   def r = ftp_command(session, "PASV")
   if !r.get("ok", false) || int(r.get("code", 0)) != 227 { return r.set("ok", false).set("error", NET_EPROTO) }
   def parsed = _ftp_pasv_tuple(to_str(r.get("reply", {}).get("text", "")))
   if !parsed.get("ok",false) { return r.set("ok",false).set("error",NET_EPROTO) }
   def fd = socket_connect(to_str(session.get("host", "")), int(parsed.get("port", 0)))
   if fd < 0 { return r.set("ok", false).set("error", NET_EIO) }
   _ = socket_set_timeout_ms(fd, int(session.get("timeout_ms", 10000)))
   mut data_tls={}
   if session.get("secure",false) {
      def hs=tls13_client_handshake(fd,to_str(session.get("host","")),session.get("roots",[]),"none",int(session.get("timeout_ms",10000)))
      if !hs.get("ok",false) { return r.set("ok",false).set("error",hs.get("error",NET_EPROTO)) }
      data_tls=hs.get("session",{})
   }
   mut dict next_s = r.get("session", session)
   next_s = next_s.set("data_fd", fd).set("data_tls",data_tls).set("active",false)
   {"ok": true, "error": NET_OK, "session": next_s,
      "data_fd": fd, "advertised_ip": parsed.get("ip", ""), "port": parsed.get("port", 0)}
}

fn ftp_active(dict session,str local_ipv4,int port=0) dict {
   "Enable active mode on a caller-selected local IPv4 interface and ephemeral or fixed port."
   if ftp_port_argument(local_ipv4,1).len==0 { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def old_listener=int(session.get("data_listener",-1))
   if old_listener>=0 { _=close_socket(old_listener) session=session.set("data_listener",-1) }
   def listener=socket_bind(local_ipv4,port)
   if listener<0 { return {"ok":false,"error":NET_EIO,"session":session} }
   def bound=socket_bound_port(listener)
   def argument=ftp_port_argument(local_ipv4,bound)
   if argument.len==0 { _=close_socket(listener) return {"ok":false,"error":NET_EINVAL,"session":session} }
   def r=ftp_command(session,"PORT",argument)
   if !r.get("ok",false)||int(r.get("code",0))!=200 {
      _=close_socket(listener)
      return r.set("ok",false).set("error",NET_EPROTO)
   }
   mut dict next_s=r.get("session",session)
   next_s=next_s.set("active",true).set("data_listener",listener)
   {"ok":true,"error":NET_OK,"session":next_s,"port":bound}
}

fn ftp_port_argument(str ipv4, int port) str {
   "Format a PORT argument after validating an IPv4 literal and port."
   if port < 1 || port > 65535 { return "" }
   def octets = split(ipv4, ".")
   if octets.len != 4 { return "" }
   mut vals = []
   mut i = 0
   while i < 4 {
      def part = to_str(octets.get(i))
      if part.len == 0 || part.len > 3 { return "" }
      mut n = 0
      mut j = 0
      while j < part.len { def c = load8(part, j) if c < 48 || c > 57 { return "" } n = n * 10 + c - 48 j += 1 }
      if n > 255 { return "" }
      vals = vals.append(n)
      i += 1
   }
   to_str(vals.get(0)) + "," + to_str(vals.get(1)) + "," + to_str(vals.get(2)) + "," + to_str(vals.get(3)) + "," + to_str(port / 256) + "," + to_str(port % 256)
}

fn _ftp_transfer(dict session, str command, str name, str upload="", int max_bytes=FTP_MAX_FILE) dict {
   if max_bytes <= 0 || max_bytes > FTP_MAX_FILE { return {"ok": false, "error": NET_EINVAL, "session": session, "body": ""} }
   if !session.get("secure",false) && !session.get("allow_plaintext",false) {
      return {"ok":false,"error":NET_EPROTO,"session":session,"body":""}
   }
   if (command == "RETR" || command == "STOR") && (name.len == 0 || net_has_ctl(name)) { return {"ok": false, "error": NET_EINVAL, "session": session, "body": ""} }
   mut p={"ok":false,"session":session,"data_fd":-1}
   if session.get("active",false) { p={"ok":true,"session":session,"data_fd":-1} }
   else {
      p=ftp_pasv(session)
      if !p.get("ok", false) { return p }
      session = p.get("session", session)
   }
   def active=session.get("active",false)
   def c = ftp_command(session, command, name)
   if !c.get("ok", false) || (int(c.get("code", 0)) != 125 && int(c.get("code", 0)) != 150) {
      _=ftp_close(c.get("session",session))
      return c.set("ok", false).set("error", NET_EPROTO)
   }
   session=c.get("session",session)
   mut dfd=int(p.get("data_fd", -1))
   if active {
      def listener=int(session.get("data_listener",-1))
      if listener<0 { _=ftp_close(session) return {"ok":false,"error":NET_EINVAL,"session":session,"body":""} }
      if socket_poll_fds([listener],1,int(session.get("timeout_ms",10000))).len==0 {
         _=ftp_close(session)
         return {"ok":false,"error":NET_ETIMEDOUT,"session":session,"body":""}
      }
      def accepted=socket_accept_info(listener)
      _=close_socket(listener)
      if !accepted.get("ok",false)||to_str(accepted.get("host",""))!=to_str(session.get("control_ip","")) {
         if int(accepted.get("fd",-1))>=0 { _=close_socket(int(accepted.get("fd",-1))) }
         _=ftp_close(session)
         return {"ok":false,"error":NET_EPROTO,"session":session,"body":""}
      }
      dfd=int(accepted.get("fd",-1))
      session=session.set("data_listener",-1).set("data_fd",dfd)
      if session.get("secure",false) {
         def hs=tls13_client_handshake(dfd,to_str(session.get("host","")),session.get("roots",[]),"none",int(session.get("timeout_ms",10000)))
         if !hs.get("ok",false) { _=ftp_close(session) return {"ok":false,"error":hs.get("error",NET_EPROTO),"session":session,"body":""} }
         session=session.set("data_tls",hs.get("session",{}))
      }
   }
   mut data = ""
   if command == "STOR" {
      mut wrote=0
      mut ok=true
      if upload.len>max_bytes { ok=false }
      while ok && wrote<upload.len {
         def count=(upload.len-wrote)<16384?(upload.len-wrote):16384
         if session.get("secure",false) {
            mut payload=str_to_bytes(_substr(upload,wrote,wrote+count))
            def wr=tls13_write_application(dfd,session.get("data_tls",{}),payload)
            _=zero_list(payload)
            if !wr.get("ok",false) { ok=false }
            else { session=session.set("data_tls",wr.get("session",{})) wrote+=count }
         } else {
            def n=write_socket_all(dfd,_substr(upload,wrote,wrote+count))
            if n!=count { ok=false } else { wrote+=count }
         }
      }
      if !ok {
         _ = ftp_close(session)
         return {"ok": false, "error": NET_EIO, "session": session, "body": ""}
      }
   } else {
      while data.len < max_bytes {
         mut part=""
         if session.get("secure",false) {
            def rec=tls13_read_application(dfd,session.get("data_tls",{}))
            if !rec.get("ok",false) { break }
            if int(rec.get("type",0))==21 { break }
            if int(rec.get("type",0))!=23 { _=ftp_close(session) return {"ok":false,"error":NET_EPROTO,"session":session,"body":""} }
            session=session.set("data_tls",rec.get("session",{}))
            part=bytes_to_str(rec.get("content",[]))
         } else {
            def want = (max_bytes - data.len) < 4096 ? (max_bytes - data.len) : 4096
            part = read_socket(dfd, want)
         }
         if part.len == 0 { break }
         data = data + part
      }
      if data.len >= max_bytes {
         _ = ftp_close(session)
         return {"ok": false, "error": NET_EOVERFLOW, "session": session, "body": ""}
      }
   }
   if session.get("secure",false) { _=tls13_close(dfd,session.get("data_tls",{})) } else { _ = close_socket(dfd) }
   session=session.set("data_fd",-1).set("data_tls",{}).set("data_listener",-1)
   def final = _ftp_read_reply(session)
   if !final.get("ok", false) || int(final.get("code", 0)) != 226 {
      _ = ftp_close(session)
      return {"ok": false, "error": NET_EPROTO, "session": session, "body": ""}
   }
   session=final.get("session",session)
   {"ok": true, "error": NET_OK, "session": session, "body": data, "reply": final}
}

fn ftp_retr(dict session, str path, int max_bytes=FTP_MAX_FILE) dict { _ftp_transfer(session, "RETR", path, "", max_bytes) }

fn ftp_stor(dict session, str path, str data, int max_bytes=FTP_MAX_FILE) dict { _ftp_transfer(session, "STOR", path, data, max_bytes) }

fn ftp_list(dict session, str path="", int max_bytes=FTP_MAX_FILE) dict { _ftp_transfer(session, "LIST", path, "", max_bytes) }

fn ftp_quit(dict session) dict {
   if int(session.get("fd", -1)) < 0 { return {"ok": true, "error": NET_OK} }
   def r = ftp_command(session, "QUIT")
   _ = ftp_close(r.get("session", session))
   r
}

fn ftp_close(dict session) dict {
   def data_fd = int(session.get("data_fd", -1))
   if data_fd >= 0 {
      if session.get("secure",false) { _=tls13_close(data_fd,session.get("data_tls",{})) }
      else { _ = close_socket(data_fd) }
   }
   def listener=int(session.get("data_listener",-1))
   if listener>=0 { _=close_socket(listener) }
   def fd = int(session.get("fd", -1))
   if session.get("secure",false) { _=tls13_close(fd,session.get("tls",{})) }
   elif fd >= 0 { _ = close_socket(fd) }
   session = session.set("fd", -1).set("data_fd", -1).set("data_listener", -1).set("tls",{}).set("data_tls",{}).set("rxbuf", "").set("closed", true)
   {"ok": true, "error": NET_OK, "session": session}
}

#main {
   def one = ftp_parse_reply("220 ready\r\n")
   def multi = ftp_parse_reply("220-welcome\r\n220 ready\r\n")
   assert(one.get("ok", false) && one.get("code", 0) == 220, "single FTP reply")
   assert(multi.get("ok", false) && multi.get("lines", []).len == 2, "multiline FTP reply")
   assert(!ftp_parse_reply("220-welcome\r\n221 done\r\n").get("ok", false), "multiline code consistency")
   assert(ftp_port_argument("127.0.0.1", 2024) == "127,0,0,1,7,232", "PORT formatting")
   assert(ftp_port_argument("127.0.0.999", 21) == "", "PORT octet validation")
   print("✓ core.os.net.ftp self-test passed")
}
