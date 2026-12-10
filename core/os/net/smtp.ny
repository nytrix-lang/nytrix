;; Keywords: net smtp rfc5321 starttls auth mail submission
;; SMTP reply codec and native client with STARTTLS through the TLS 1.3 transport.
;; References:
;; - core.os.net
;; - RFC 5321
module core.os.net.smtp(smtp_parse_reply, smtp_connect, smtp_command, smtp_starttls,
   smtp_auth_plain, smtp_auth_login, smtp_send_mail, smtp_quit, smtp_close)
use core
use core.str (strip, find, split)
use core.math.bin (str_to_bytes, bytes_to_base64, bytes_to_str, zero_list)
use core.os.net.tls13 (tls13_client_handshake, tls13_write_application, tls13_read_application, tls13_close)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, write_socket_all, read_socket_exact, close_socket)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EOVERFLOW)

def SMTP_MAX_REPLY = 32768
def SMTP_MAX_LINE = 8192

fn _smtp_has_ctl(str s) bool {
   mut i = 0
   while i < s.len {
      def c = load8(s, i) & 255
      if c < 32 || c == 127 { return true }
      i += 1
   }
   false
}

fn smtp_parse_reply(str raw) dict {
   "Parse a single or multiline SMTP reply and require matching codes on continuation lines."
   if raw.len < 5 || raw.len > SMTP_MAX_REPLY { return {"ok": false, "error": NET_EPROTO, "code": 0} }
   mut lines = []
   mut pos = 0
   mut code = -1
   mut done = false
   while pos < raw.len {
      mut end = pos
      while end + 1 < raw.len && !(load8(raw,end)==13 && load8(raw,end+1)==10) { end += 1 }
      if end + 1 >= raw.len || end - pos > SMTP_MAX_LINE { return {"ok": false, "error": NET_EPROTO, "code": 0} }
      def line = slice(raw,pos,end,1)
      if line.len < 4 { return {"ok": false, "error": NET_EPROTO, "code": 0} }
      mut c = 0
      mut i = 0
      while i < 3 { def b=load8(line,i) if b<48 || b>57 { return {"ok":false,"error":NET_EPROTO,"code":0} } c=c*10+b-48 i+=1 }
      def sep = load8(line,3)
      if sep != 32 && sep != 45 { return {"ok": false, "error": NET_EPROTO, "code": 0} }
      if code < 0 { code = c }
      if c != code { return {"ok": false, "error": NET_EPROTO, "code": 0} }
      lines = lines.append(line)
      pos = end + 2
      if sep == 32 { done = true break }
      if lines.len > 128 { return {"ok": false, "error": NET_EOVERFLOW, "code": 0} }
   }
   if !done || pos != raw.len { return {"ok": false, "error": NET_EPROTO, "code": 0} }
   {"ok": true, "error": NET_OK, "code": code, "lines": lines, "text": strip(raw)}
}

fn _smtp_read_line(dict session) dict {
   def fd = int(session.get("fd", -1))
   if session.get("secure", false) {
      mut buf = to_str(session.get("rxbuf", ""))
      mut i = find(buf, "\r\n")
      while i < 0 {
         if buf.len >= SMTP_MAX_LINE { return {"ok": false, "error": NET_EOVERFLOW, "session": session} }
         def rec = tls13_read_application(fd, session.get("tls", {}))
         if !rec.get("ok", false) || int(rec.get("type", 0)) != 23 { return {"ok": false, "error": NET_EIO, "session": session} }
         session = session.set("tls", rec.get("session", {}))
         buf = buf + bytes_to_str(rec.get("content", []))
         i = find(buf, "\r\n")
         if i >= 0 { break }
      }
      def at = find(buf, "\r\n")
      if at < 0 { return {"ok": false, "error": NET_EPROTO, "session": session} }
      {"ok": true, "line": slice(buf,0,at+2,1), "session": session.set("rxbuf", slice(buf,at+2,buf.len,1))}
   } else {
      mut line = ""
      while line.len < SMTP_MAX_LINE {
         def one = read_socket_exact(fd, 1)
         if one.len != 1 { return {"ok": false, "error": NET_EIO, "session": session} }
         line = line + one
         if line.len >= 2 && load8(line,line.len-2)==13 && load8(line,line.len-1)==10 { return {"ok": true, "line": line, "session": session} }
      }
      {"ok": false, "error": NET_EOVERFLOW, "session": session}
   }
}

fn _smtp_reply(dict session) dict {
   mut raw = ""
   mut code = -1
   mut multiline = false
   mut lines = []
   while lines.len < 128 && raw.len < SMTP_MAX_REPLY {
      def row = _smtp_read_line(session)
      if !row.get("ok", false) { return {"ok": false, "error": row.get("error", NET_EIO), "session": row.get("session", session)} }
      session = row.get("session", session)
      def line = to_str(row.get("line", ""))
      if line.len < 6 { return {"ok": false, "error": NET_EPROTO, "session": session} }
      mut c = 0
      mut i = 0
      while i < 3 { def b=load8(line,i) if b<48 || b>57 { return {"ok": false, "error": NET_EPROTO, "session": session} } c=c*10+b-48 i+=1 }
      if code < 0 { code = c multiline = load8(line,3)==45 }
      elif c != code { return {"ok": false, "error": NET_EPROTO, "session": session} }
      raw = raw + line
      lines = lines.append(line)
      if !multiline || load8(line,3)==32 { return {"ok": true, "error": NET_OK, "code": code, "lines": lines, "text": raw, "session": session} }
   }
   {"ok": false, "error": NET_EOVERFLOW, "session": session}
}

fn _smtp_send(dict session, str data) dict {
   def fd = int(session.get("fd", -1))
   if session.get("secure", false) {
      mut payload=str_to_bytes(data)
      def wr = tls13_write_application(fd, session.get("tls", {}), payload)
      _=zero_list(payload)
      if !wr.get("ok", false) { return {"ok": false, "error": NET_EIO, "session": session} }
      {"ok": true, "error": NET_OK, "session": session.set("tls", wr.get("session", {}))}
   } else {
      if write_socket_all(fd, data) != data.len { return {"ok": false, "error": NET_EIO, "session": session} }
      {"ok": true, "error": NET_OK, "session": session}
   }
}

fn smtp_connect(str host, int port=25, int timeout_ms=10000) dict {
   if host.len == 0 || port < 1 || port > 65535 { return {"ok": false, "error": NET_EINVAL, "fd": -1} }
   def fd = socket_connect(host, port)
   if fd < 0 { return {"ok": false, "error": NET_EIO, "fd": -1} }
   _ = socket_set_timeout_ms(fd, timeout_ms)
   mut session = {"fd": fd, "host": host, "port": port, "timeout_ms": timeout_ms,
      "secure": false, "tls": {}, "rxbuf": "", "closed": false}
   def greeting = _smtp_reply(session)
   if !greeting.get("ok", false) || int(greeting.get("code", 0)) != 220 { _ = smtp_close(session) return {"ok": false, "error": NET_EPROTO, "fd": -1} }
   session = greeting.get("session", session)
   {"ok": true, "error": NET_OK, "session": session, "reply": greeting}
}

fn smtp_command(dict session, str command) dict {
   if command.len == 0 || _smtp_has_ctl(command) || int(session.get("fd", -1)) < 0 || session.get("closed", false) {
      return {"ok": false, "error": NET_EINVAL, "session": session}
   }
   def sent = _smtp_send(session, command + "\r\n")
   if !sent.get("ok", false) { _ = smtp_close(session) return sent }
   def reply = _smtp_reply(sent.get("session", session))
   if !reply.get("ok", false) { _ = smtp_close(reply.get("session", session)) }
   reply
}

fn smtp_starttls(dict session, list roots=[]) dict {
   if session.get("secure", false) { return {"ok": false, "error": NET_EINVAL, "session": session} }
   def r = smtp_command(session, "STARTTLS")
   if !r.get("ok", false) || int(r.get("code", 0)) != 220 { return r.set("ok", false).set("error", NET_EPROTO) }
   session = r.get("session", session)
   if to_str(session.get("rxbuf", "")).len > 0 { _ = smtp_close(session) return {"ok": false, "error": NET_EPROTO, "session": session.set("fd", -1)} }
   def hs = tls13_client_handshake(int(session.get("fd", -1)), to_str(session.get("host", "")), roots, "none", int(session.get("timeout_ms", 10000)))
   if !hs.get("ok", false) { return {"ok": false, "error": hs.get("error", NET_EPROTO), "session": session.set("fd", -1)} }
   {"ok": true, "error": NET_OK, "session": session.set("secure", true).set("tls", hs.get("session", {})).set("rxbuf", "")}
}

fn smtp_auth_plain(dict session, str user, str password) dict {
   if !session.get("secure",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   if user.len == 0 || _smtp_has_ctl(user) || _smtp_has_ctl(password) {
      return {"ok": false, "error": NET_EINVAL, "session": session}
   }
   mut credentials=str_to_bytes(chr(0)+user+chr(0)+password)
   def encoded = bytes_to_base64(credentials)
   _=zero_list(credentials)
   smtp_command(session, "AUTH PLAIN " + encoded)
}

fn smtp_auth_login(dict session, str user, str password) dict {
   if !session.get("secure",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   if user.len == 0 || _smtp_has_ctl(user) || _smtp_has_ctl(password) { return {"ok": false, "error": NET_EINVAL, "session": session} }
   def first = smtp_command(session, "AUTH LOGIN")
   if !first.get("ok", false) || int(first.get("code",0)) != 334 { return first.set("ok", false).set("error", NET_EPROTO) }
   mut user_bytes=str_to_bytes(user)
   def user64=bytes_to_base64(user_bytes)
   _=zero_list(user_bytes)
   def u = smtp_command(first.get("session",session), user64)
   if !u.get("ok",false) || int(u.get("code",0)) != 334 { return u.set("ok",false).set("error",NET_EPROTO) }
   mut pass_bytes=str_to_bytes(password)
   def pass64=bytes_to_base64(pass_bytes)
   _=zero_list(pass_bytes)
   smtp_command(u.get("session",session), pass64)
}

fn _smtp_safe_address(str s) bool {
   if s.len == 0 || s.len > 320 { return false }
   mut i = 0
   while i < s.len {
      def c = load8(s, i) & 255
      if c <= 32 || c == 127 || c == 60 || c == 62 { return false }
      i += 1
   }
   true
}

fn smtp_send_mail(dict session, str from, str recipient, str body) dict {
   if !_smtp_safe_address(from) || !_smtp_safe_address(recipient) { return {"ok": false, "error": NET_EINVAL, "session": session} }
   def a = smtp_command(session, "MAIL FROM:<"+from+">")
   if !a.get("ok",false) || int(a.get("code",0)) != 250 { return a }
   def b = smtp_command(a.get("session",session), "RCPT TO:<"+recipient+">")
   if !b.get("ok",false) || (int(b.get("code",0)) != 250 && int(b.get("code",0)) != 251) { return b }
   def c = smtp_command(b.get("session",session), "DATA")
   if !c.get("ok",false) || int(c.get("code",0)) != 354 { return c }
   mut normalized = ""
   mut i = 0
   while i < body.len {
      def ch = load8(body,i)
      if ch == 13 {
         normalized = normalized + "\r\n"
         if i + 1 < body.len && load8(body,i+1) == 10 { i += 2 continue }
      } elif ch == 10 {
         normalized = normalized + "\r\n"
      } else {
         normalized = normalized + slice(body,i,i+1,1)
      }
      i += 1
   }
   mut stuffed = ""
   if normalized.len > 0 {
      if normalized.len < 2 || !(load8(normalized,normalized.len-2)==13 && load8(normalized,normalized.len-1)==10) {
         normalized = normalized + "\r\n"
      }
      def lines = split(slice(normalized,0,normalized.len-2,1),"\r\n")
      i = 0
      while i < lines.len {
         def line = to_str(lines.get(i))
         if line.len > 0 && load8(line,0) == 46 { stuffed = stuffed + "." }
         stuffed = stuffed + line + "\r\n"
         i += 1
      }
   }
   def data_session = c.get("session",session)
   def sent = _smtp_send(data_session, stuffed + ".\r\n")
   if !sent.get("ok",false) { _=smtp_close(data_session) return sent }
   def final = _smtp_reply(sent.get("session",session))
   if !final.get("ok",false) || int(final.get("code",0)) != 250 { return final.set("ok",false).set("error",NET_EPROTO) }
   final
}

fn smtp_quit(dict session) dict {
   def r = smtp_command(session,"QUIT")
   _ = smtp_close(r.get("session",session))
   r
}

fn smtp_close(dict session) dict {
   if session.get("secure",false) {
      _ = tls13_close(int(session.get("fd",-1)),session.get("tls",{}))
   } else {
      def fd=int(session.get("fd",-1))
      if fd>=0 { _=close_socket(fd) }
   }
   session.set("fd",-1).set("tls",{}).set("rxbuf","").set("closed",true)
}

#main {
   def r = smtp_parse_reply("250-example\r\n250 STARTTLS\r\n")
   assert(r.get("ok",false) && int(r.get("code",0))==250, "SMTP multiline response")
   assert(!smtp_parse_reply("250-example\r\n550 bad\r\n").get("ok",false), "SMTP code consistency")
   print("✓ core.os.net.smtp self-test passed")
}
