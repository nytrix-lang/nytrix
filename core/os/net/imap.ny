;; Keywords: net imap rfc9051 mailbox mail secure
;; Tagged IMAP command sequencing and STARTTLS-capable native client.
;; References:
;; - core.os.net
;; - RFC 9051
module core.os.net.imap(imap_parse_line, imap_connect, imap_starttls, imap_command,
   imap_login, imap_select, imap_fetch, imap_store, imap_close)
use core
use core.str (_substr)
use core.os.net.text (net_has_ctl)
use core.str (strip, upper, find)
use core.os.net.line (netline_read, netline_write, netline_close)
use core.os.net.socket (socket_connect, socket_set_timeout_ms, close_socket)
use core.os.net.tls13 (tls13_client_handshake)
use core.os.net.err (NET_OK, NET_EINVAL, NET_EPROTO, NET_EIO, NET_EOVERFLOW)

def IMAP_MAX_RESPONSE = 1048576

fn imap_parse_line(str line) dict {
   if line.len == 0 || find(line,"\r")>=0 || find(line,"\n")>=0 { return {"ok":false,"error":NET_EPROTO} }
   def first = find(line," ")
   if first < 1 { return {"ok":false,"error":NET_EPROTO} }
   def token = _substr(line,0,first)
   def rest = strip(_substr(line,first+1,line.len))
   if token == "*" { return {"ok":true,"kind":"untagged","tag":"*","status":upper(_substr(rest,0,find(rest," ")<0?rest.len:find(rest," "))),"text":rest} }
   if token == "+" { return {"ok":true,"kind":"continuation","tag":"+","status":"","text":rest} }
   if rest.len == 0 { return {"ok":false,"error":NET_EPROTO} }
   def second = find(rest," ")
   if second == 0 { return {"ok":false,"error":NET_EPROTO} }
   if second < 0 {
      def status = upper(rest)
      if status != "OK" && status != "NO" && status != "BAD" && status != "PREAUTH" && status != "BYE" {
         return {"ok":false,"error":NET_EPROTO}
      }
      return {"ok":true,"kind":"tagged","tag":token,"status":status,"text":""}
   }
   {"ok":true,"kind":"tagged","tag":token,"status":upper(_substr(rest,0,second)),"text":strip(_substr(rest,second+1,rest.len))}
}

fn _imap_tag(int n) str {
   mut digits=to_str(n)
   while digits.len<6 { digits="0"+digits }
   "N"+digits
}

fn imap_connect(str host, int port=143, int timeout_ms=10000) dict {
   if host.len == 0 || port < 1 || port > 65535 { return {"ok":false,"error":NET_EINVAL,"fd":-1} }
   def fd=socket_connect(host,port)
   if fd<0 { return {"ok":false,"error":NET_EIO,"fd":-1} }
   _=socket_set_timeout_ms(fd,timeout_ms)
   mut session={"fd":fd,"host":host,"port":port,"timeout_ms":timeout_ms,"secure":false,"tls":{},"rxbuf":"","tag":0,"closed":false}
   def greet=netline_read(session)
   if !greet.get("ok",false) { _=netline_close(session) return {"ok":false,"error":NET_EPROTO,"fd":-1} }
   def parsed=imap_parse_line(to_str(greet.get("line","")))
   if !parsed.get("ok",false) || to_str(parsed.get("status",""))!="OK" { _=netline_close(session) return {"ok":false,"error":NET_EPROTO,"fd":-1} }
   session=greet.get("session",session)
   {"ok":true,"error":NET_OK,"session":session,"greeting":parsed}
}

fn imap_command(dict session, str command, int max_lines=4096) dict {
   if command.len==0 || net_has_ctl(command) || int(session.get("fd",-1))<0 || session.get("closed",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def upper_command=upper(command)
   mut verb=upper_command
   def verb_end=find(upper_command," ")
   if verb_end>=0 { verb=slice(upper_command,0,verb_end) }
   if !session.get("secure",false) && !session.get("allow_plaintext",false) &&
      verb!="STARTTLS" && verb!="CAPABILITY" && verb!="LOGOUT" {
      return {"ok":false,"error":NET_EPROTO,"session":session}
   }
   def n=int(session.get("tag",0))+1
   def tag=_imap_tag(n)
   def sent=netline_write(session,tag+" "+command)
   if !sent.get("ok",false) { _=netline_close(session) return {"ok":false,"error":NET_EIO,"session":session} }
   session=sent.get("session",session)
   session=session.set("tag",n)
   mut lines=[]
   mut total=0
   mut complete=false
   mut status=""
   while lines.len<max_lines && total<IMAP_MAX_RESPONSE {
      def row=netline_read(session)
      if !row.get("ok",false) { _=netline_close(session) return {"ok":false,"error":row.get("error",NET_EIO),"session":session,"lines":lines} }
      session=row.get("session",session)
      def line=to_str(row.get("line",""))
      total+=line.len+2
      def parsed=imap_parse_line(line)
      if !parsed.get("ok",false) { _=netline_close(session) return {"ok":false,"error":NET_EPROTO,"session":session,"lines":lines} }
      lines=lines.append(line)
      if parsed.get("kind","")=="tagged" {
         if to_str(parsed.get("tag",""))!=tag { _=netline_close(session) return {"ok":false,"error":NET_EPROTO,"session":session,"lines":lines} }
         complete=true
         status=to_str(parsed.get("status",""))
         break
      }
   }
   if !complete { _=netline_close(session) return {"ok":false,"error":NET_EOVERFLOW,"session":session,"lines":lines} }
   {"ok":status=="OK","error":status=="OK"?NET_OK:NET_EPROTO,"status":status,"tag":tag,"lines":lines,"session":session}
}

fn imap_starttls(dict session, list roots=[]) dict {
   if session.get("secure",false) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   def r=imap_command(session,"STARTTLS")
   if !r.get("ok",false) { return r }
   session=r.get("session",session)
   if to_str(session.get("rxbuf","")).len>0 { _=netline_close(session) return {"ok":false,"error":NET_EPROTO,"session":session.set("fd",-1)} }
   def hs=tls13_client_handshake(int(session.get("fd",-1)),to_str(session.get("host","")),roots,"none",int(session.get("timeout_ms",10000)))
   if !hs.get("ok",false) { return {"ok":false,"error":hs.get("error",NET_EPROTO),"session":session.set("fd",-1)} }
   {"ok":true,"error":NET_OK,"session":session.set("secure",true).set("tls",hs.get("session",{})).set("rxbuf","")}
}

fn imap_login(dict session,str user,str password) dict {
   if !session.get("secure",false) || user.len==0 || user.len>1024 || password.len>4096 || net_has_ctl(user) || net_has_ctl(password) || find(user,"\"")>=0 || find(user,"\\")>=0 || find(password,"\"")>=0 || find(password,"\\")>=0 {
      return {"ok":false,"error":NET_EINVAL,"session":session}
   }
   imap_command(session,"LOGIN \""+user+"\" \""+password+"\"")
}

fn _imap_safe_quoted(str value,int max_len=1024) bool {
   if value.len==0 || value.len>max_len { return false }
   mut i=0
   while i<value.len {
      def c=load8(value,i)
      if c<32 || c==127 || c==34 || c==92 { return false }
      i+=1
   }
   true
}

fn imap_select(dict session,str mailbox="INBOX") dict {
   if !_imap_safe_quoted(mailbox) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   imap_command(session,"SELECT \""+mailbox+"\"")
}

fn _imap_safe_sequence(str seq) bool {
   if seq.len == 0 || seq.len > 128 { return false }
   mut i = 0
   while i < seq.len {
      def c = load8(seq, i) & 255
      if !((c >= 48 && c <= 57) || c == 42 || c == 44 || c == 58) { return false }
      i += 1
   }
   true
}

fn _imap_safe_flags(str flags) bool {
   if flags.len == 0 || flags.len > 256 { return false }
   mut i = 0
   while i < flags.len {
      def c = load8(flags, i) & 255
      if !((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
         c == 32 || c == 36 || c == 45 || c == 46 || c == 92 || c == 95) { return false }
      i += 1
   }
   true
}

fn imap_fetch(dict session,str sequence="1:*",str items="(BODY.PEEK[])") dict {
   if !_imap_safe_sequence(sequence) || items.len==0 || items.len>512 || net_has_ctl(items) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   imap_command(session,"FETCH "+sequence+" "+items)
}

fn imap_store(dict session,str sequence,str flags) dict {
   if !_imap_safe_sequence(sequence) || !_imap_safe_flags(flags) { return {"ok":false,"error":NET_EINVAL,"session":session} }
   imap_command(session,"STORE "+sequence+" +FLAGS.SILENT("+flags+")")
}

fn imap_close(dict session) dict { netline_close(session) }

#main {
   def a=imap_parse_line("* OK [CAPABILITY IMAP4rev1] ready")
   def b=imap_parse_line("N000001 OK selected")
   def c=imap_parse_line("N000002 OK")
   assert(a.get("ok",false)&&to_str(a.get("kind",""))=="untagged","IMAP untagged line")
   assert(b.get("ok",false)&&to_str(b.get("status",""))=="OK","IMAP tagged line")
   assert(c.get("ok",false)&&to_str(c.get("status",""))=="OK"&&to_str(c.get("text",""))=="","IMAP tagged minimal line")
   assert(!imap_parse_line("N000002 GARBAGE").get("ok",false),"reject unknown tagged status without text")
   assert(!imap_parse_line("N000001 BAD\r\n").get("ok",false),"reject CRLF in parser line")
   print("✓ core.os.net.imap self-test passed")
}
