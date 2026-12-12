;; Keywords: net stream line tls text-protocol
;; Bounded CRLF line I/O adapter for TCP and established TLS 1.3 sessions.
;; References:
;; - core.os.net
module core.os.net.line(netline_read, netline_write, netline_close)
use core
use core.str (_substr)
use core.str (find)
use core.math.bin (str_to_bytes, bytes_to_str, zero_list)
use core.os.net.tls13 (tls13_write_application, tls13_read_application, tls13_close)
use core.os.net.socket (read_socket_exact, write_socket_all, close_socket)
use core.os.net.err (NET_OK, NET_EIO, NET_EOVERFLOW)

;; One CRLF-terminated line from a plain or TLS session; keep_crlf returns
;; the terminator too (SMTP and DICT replies keep it). Plain sockets are read
;; one byte at a time so nothing past the line is consumed (STARTTLS).
fn netline_read(dict session, int max_line=8192, bool keep_crlf=false) dict {
   def fd = int(session.get("fd", -1))
   if fd < 0 || max_line < 2 { return {"ok": false, "error": NET_EIO, "session": session} }
   mut buffer = to_str(session.get("rxbuf", ""))
   mut end = find(buffer, "\r\n")
   while end < 0 {
      if buffer.len >= max_line { return {"ok": false, "error": NET_EOVERFLOW, "session": session.set("rxbuf", "")} }
      if session.get("secure", false) {
         def rec = tls13_read_application(fd, session.get("tls", {}))
         if !rec.get("ok", false) { return {"ok": false, "error": NET_EIO, "session": session} }
         session = session.set("tls", rec.get("session", {}))
         ;; Post-handshake records (NewSessionTicket, KeyUpdate) carry no
         ;; line data; an alert ends the stream.
         def typ = int(rec.get("type", 0))
         if typ == 21 { return {"ok": false, "error": NET_EIO, "session": session} }
         if typ == 23 { buffer = buffer + bytes_to_str(rec.get("content", [])) }
      } else {
         def one = read_socket_exact(fd, 1)
         if one.len != 1 { return {"ok": false, "error": NET_EIO, "session": session} }
         buffer = buffer + one
      }
      end = find(buffer, "\r\n")
   }
   if end > max_line { return {"ok": false, "error": NET_EOVERFLOW, "session": session.set("rxbuf", "")} }
   {"ok": true, "error": NET_OK, "line": _substr(buffer, 0, keep_crlf ? end + 2 : end),
      "session": session.set("rxbuf", _substr(buffer, end + 2, buffer.len))}
}

fn netline_write(dict session, str line) dict {
   def fd = int(session.get("fd", -1))
   if fd < 0 || find(line, "\r") >= 0 || find(line, "\n") >= 0 { return {"ok": false, "error": NET_EIO, "session": session} }
   def data = line + "\r\n"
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

fn netline_close(dict session) dict {
   def fd=int(session.get("fd",-1))
   if session.get("secure",false) { _ = tls13_close(fd,session.get("tls",{})) }
   elif fd>=0 { _=close_socket(fd) }
   session.set("fd",-1).set("tls",{}).set("rxbuf","").set("closed",true)
}
