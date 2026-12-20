;; Keywords: net pop3 rfc1939 mail retrieval stls
;; POP3 response parser, multiline dot unstuffing, and native STLS client.
;; References:
;; - core.os.net
;; - RFC 1939
module core.os.net.pop3(pop3_parse_status, pop3_connect, pop3_command, pop3_starttls,
   pop3_login, pop3_stat, pop3_retr, pop3_dele, pop3_quit, pop3_close)
use core
use core.str (_substr)
use core.os.net.text (net_has_ctl)
use core.str (strip, startswith, find, upper)
use core.os.net.line (netline_read, netline_write, netline_close)
use core.os.net.socket (socket_connect, socket_set_timeout_ms)
use core.os.net.tls13 (tls13_client_handshake)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EOVERFLOW)

def POP3_MAX_RESPONSE=16777216
;; RFC 1939 caps single-line responses at 512 octets including CRLF. This
;; parser receives the line without CRLF from netline_read.
def POP3_MAX_STATUS_LINE=510

fn pop3_parse_status(str line) dict {
   if line.len<3 || line.len>POP3_MAX_STATUS_LINE || find(line,"\r")>=0 || find(line,"\n")>=0 {
      return {"ok":false,"error":line.len>POP3_MAX_STATUS_LINE?NET_EOVERFLOW:NET_EPROTO}
   }
   if startswith(line,"+OK") && (line.len==3 || load8(line,3)==32) {
      return {"ok":true,"positive":true,"text":line.len>3?strip(_substr(line,4,line.len)):""}
   }
   if startswith(line,"-ERR") && (line.len==4 || load8(line,4)==32) {
      return {"ok":true,"positive":false,"text":line.len>4?strip(_substr(line,5,line.len)):""}
   }
   {"ok":false,"error":NET_EPROTO}
}

fn pop3_connect(str host,int port=110,int timeout_ms=10000) dict {
   if host.len == 0 || port < 1 || port > 65535 { return {"ok":false,"error":NET_EINVAL,"fd":-1} }
   def fd=socket_connect(host,port)
   if fd<0 { return {"ok":false,"error":NET_EIO,"fd":-1} }
   _=socket_set_timeout_ms(fd,timeout_ms)
   mut session={"fd":fd,"host":host,"port":port,"timeout_ms":timeout_ms,"secure":false,"tls":{},"rxbuf":"","closed":false}
   def row=netline_read(session)
   def parsed=pop3_parse_status(to_str(row.get("line","")))
   if !row.get("ok",false)||!parsed.get("ok",false)||!parsed.get("positive",false) { _=netline_close(session) return {"ok":false,"error":NET_EPROTO,"fd":-1} }
   session=row.get("session",session)
   {"ok":true,"error":NET_OK,"session":session,"greeting":parsed}
}

fn pop3_command(dict session,str command) dict {
   if command.len==0||net_has_ctl(command)||int(session.get("fd",-1))<0||session.get("closed",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def upper_command=upper(command)
   mut verb=upper_command
   def verb_end=find(upper_command," ")
   if verb_end>=0 { verb=slice(upper_command,0,verb_end) }
   if !session.get("secure",false) && !session.get("allow_plaintext",false) &&
      verb!="STLS" && verb!="CAPA" && verb!="QUIT" {
      return {"ok":false,"error":NET_EPROTO,"session":session}
   }
   def sent=netline_write(session,command)
   if !sent.get("ok",false) { _=netline_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   def row=netline_read(sent.get("session",session))
   if !row.get("ok",false) { _=netline_close(session) return {"ok":false,"error":row.get("error",NET_EIO),"session":session} }
   def parsed=pop3_parse_status(to_str(row.get("line","")))
   if !parsed.get("ok",false) { _=netline_close(session) return {"ok":false,"error":NET_EPROTO,"session":session} }
   {"ok":parsed.get("positive",false),"error":parsed.get("positive",false)?NET_OK:NET_EPROTO,
      "status":parsed,"line":row.get("line",""),"session":row.get("session",session)}
}

fn pop3_starttls(dict session, list roots=[]) dict {
   if session.get("secure",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def r=pop3_command(session,"STLS")
   if !r.get("ok",false) { return r }
   session=r.get("session",session)
   if to_str(session.get("rxbuf","")).len>0 { _=netline_close(session) return {"ok":false,"error":NET_EPROTO,"session":session.set("fd",-1)} }
   def hs=tls13_client_handshake(int(session.get("fd",-1)),to_str(session.get("host","")),roots,"none",int(session.get("timeout_ms",10000)))
   if !hs.get("ok",false) { return {"ok":false,"error":hs.get("error",NET_EPROTO),"session":session.set("fd",-1)} }
   {"ok":true,"error":NET_OK,"session":session.set("secure",true).set("tls",hs.get("session",{})).set("rxbuf","")}
}

fn pop3_login(dict session,str user,str password) dict {
   if !session.get("secure",false)||user.len==0||net_has_ctl(user)||find(user," ")>=0||net_has_ctl(password) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def u=pop3_command(session,"USER "+user)
   if !u.get("ok",false) { return u }
   pop3_command(u.get("session",session),"PASS "+password)
}

fn pop3_stat(dict session) dict { pop3_command(session,"STAT") }

fn pop3_dele(dict session,int message_id) dict {
   if message_id<1 { return {"ok":false,"error":NET_EINVAL,"session":session} }
   pop3_command(session,"DELE "+to_str(message_id))
}

fn pop3_retr(dict session,int message_id,int max_bytes=POP3_MAX_RESPONSE) dict {
   if message_id<1||max_bytes<1||max_bytes>POP3_MAX_RESPONSE { return {"ok":false,"error":NET_EINVAL,"session":session,"message":""} }
   def r=pop3_command(session,"RETR "+to_str(message_id))
   if !r.get("ok",false) { return r.set("message","") }
   session=r.get("session",session)
   mut body=""
   mut done=false
   while body.len<max_bytes {
      def row=netline_read(session,8192)
      if !row.get("ok",false) { _=netline_close(session) return {"ok":false,"error":row.get("error",NET_EIO),"session":session,"message":""} }
      session=row.get("session",session)
      mut line=to_str(row.get("line",""))
      if line=="." { done=true break }
      if startswith(line,"..") { line=_substr(line,1,line.len) }
      body=body+line+"\r\n"
   }
   if !done { _=netline_close(session) return {"ok":false,"error":NET_EOVERFLOW,"session":session,"message":""} }
   {"ok":true,"error":NET_OK,"session":session,"message":body}
}

fn pop3_quit(dict session) dict {
   def r=pop3_command(session,"QUIT")
   _=pop3_close(r.get("session",session))
   r
}

fn pop3_close(dict session) dict { netline_close(session) }

#main {
   def ok=pop3_parse_status("+OK maildrop ready")
   def bad=pop3_parse_status("-ERR no such user")
   assert(ok.get("positive",false)&&!bad.get("positive",true),"POP3 status signs")
   assert(!pop3_parse_status("+OK\r\n").get("ok",false),"POP3 line strictness")
   print("✓ core.os.net.pop3 self-test passed")
}
